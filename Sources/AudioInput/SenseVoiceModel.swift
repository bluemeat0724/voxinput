import CryptoKit
import Foundation
import os

enum SenseVoiceModel {
    private static let release = "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17"
    private static let archiveURL = URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/\(release).tar.bz2")!
    private static let checksum = "7d1efa2138a65b0b488df37f8b89e3d91a60676e416f515b952358d83dfd347e"
    private static let files = ["model.int8.onnx", "tokens.txt"]

    static func isInstalled(in directory: URL) -> Bool {
        files.allSatisfy { isUsable(directory.appendingPathComponent($0)) }
    }

    private static func isUsable(_ file: URL) -> Bool {
        let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        return info?.isRegularFile == true && (info?.fileSize ?? 0) > 0
            && FileManager.default.isReadableFile(atPath: file.path)
    }

    static func download(to destination: URL,
                         progress: @escaping @MainActor @Sendable (Double?, Int64) -> Void) async throws {
        let archive = try await fetchArchive { fraction, bytes in
            Task { @MainActor in progress(fraction, bytes) }
        }
        defer { try? FileManager.default.removeItem(at: archive) }
        await progress(nil, 0)
        try Task.checkCancellation()
        try install(archive, to: destination)
    }

    private static func fetchArchive(from url: URL = archiveURL, configuration: URLSessionConfiguration = .ephemeral,
                                     progress: @escaping @Sendable (Double, Int64) -> Void) async throws -> URL {
        let activeTask = OSAllocatedUnfairLock<URLSessionDownloadTask?>(initialState: nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { completion in
                let delegate = ArchiveDownload(progress: progress, completion: completion)
                let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
                let task = session.downloadTask(with: url)
                activeTask.withLock { active in
                    active = task
                    if Task.isCancelled { task.cancel() }
                    else { task.resume() }
                }
            }
        } onCancel: {
            activeTask.withLock { $0?.cancel() }
        }
    }

    // Only extract these files from the verified archive. Stage on the destination volume.
    static func install(_ archive: URL, to destination: URL) throws {
        let handle = try FileHandle(forReadingFrom: archive)
        defer { try? handle.close() }
        var sha = SHA256()
        while let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty {
            sha.update(data: bytes)
        }
        guard sha.finalize().map({ String(format: "%02x", $0) }).joined() == checksum else {
            throw AudioInputError("模型校验失败。请重新下载。")
        }

        let manager = FileManager.default
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        let staging = destination.appendingPathComponent(".sensevoice-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xf", archive.path, "-C", staging.path, "--strip-components", "1"]
            + files.map { "\(release)/\($0)" }
        tar.standardOutput = FileHandle.nullDevice
        tar.standardError = FileHandle.nullDevice
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0, isInstalled(in: staging) else {
            throw AudioInputError("模型解压失败。请检查磁盘空间后重试。")
        }
        try installFiles(from: staging, to: destination)
    }

    private static func installFiles(from staging: URL, to destination: URL) throws {
        for name in files {
            let target = destination.appendingPathComponent(name)
            if isUsable(target) { continue }
            do { try FileManager.default.moveItem(at: staging.appendingPathComponent(name), to: target) }
            catch let error as CocoaError where error.code == .fileWriteFileExists {
                throw AudioInputError("现有的 \(name) 无法使用。请移走该文件或选择其他目录后重试。")
            }
        }
    }

    static func selfCheck() async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("sensevoice-check-\(UUID().uuidString)")
        let staging = directory.appendingPathComponent("staging")
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        for name in files { try Data("downloaded".utf8).write(to: staging.appendingPathComponent(name)) }
        let existing = Data("existing".utf8)
        let model = directory.appendingPathComponent("model.int8.onnx")
        let unrelated = directory.appendingPathComponent("notes.txt")
        try existing.write(to: model)
        try existing.write(to: unrelated)
        try installFiles(from: staging, to: directory)
        guard isInstalled(in: directory), try Data(contentsOf: model) == existing,
              try Data(contentsOf: unrelated) == existing else {
            throw AudioInputError("Model installation did not preserve existing files.")
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ArchiveFixture.self]
        let (updates, progress) = AsyncStream<(Double, Int64)>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let archive = try await fetchArchive(configuration: configuration) { progress.yield(($0, $1)) }
        defer { try? manager.removeItem(at: archive) }
        progress.finish()
        var fractions = updates.makeAsyncIterator()
        guard let (fraction, bytes) = await fractions.next(), fraction == 1, bytes == ArchiveFixture.data.count,
              try Data(contentsOf: archive) == ArchiveFixture.data else {
            throw AudioInputError("Model download did not report progress or keep the downloaded file.")
        }

        let (inFlight, started) = AsyncStream<Double>.makeStream()
        let pending = Task {
            try await fetchArchive(from: archiveURL.appendingPathComponent("cancel"), configuration: configuration) { fraction, _ in
                started.yield(fraction)
            }
        }
        var firstUpdate = inFlight.makeAsyncIterator()
        _ = await firstUpdate.next()
        pending.cancel()
        started.finish()
        switch await pending.result {
        case .failure(let error as URLError) where error.code == .cancelled:
            break
        case .success(let archive):
            try? manager.removeItem(at: archive)
            throw AudioInputError("Model download completed after cancellation.")
        case .failure(let error):
            throw error
        }
    }

    private final class ArchiveDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let progress: @Sendable (Double, Int64) -> Void
        let completion: CheckedContinuation<URL, Error>
        // URLSession delivers both completion callbacks on its serial delegate queue.
        private var result: Result<URL, Error>?

        init(progress: @escaping @Sendable (Double, Int64) -> Void, completion: CheckedContinuation<URL, Error>) {
            self.progress = progress
            self.completion = completion
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            // Pinned archive size also gives progress when the CDN omits Content-Length.
            let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : 163_002_883
            progress(min(1, Double(totalBytesWritten) / Double(expected)), totalBytesWritten)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                result = .failure(AudioInputError("模型下载失败（HTTP \(status)）。请重试。"))
                return
            }
            let manager = FileManager.default
            let archive = manager.temporaryDirectory.appendingPathComponent("sensevoice-\(UUID().uuidString).tar.bz2")
            result = Result {
                // URLSession removes its temporary file when this callback returns.
                try manager.moveItem(at: location, to: archive)
                return archive
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            session.finishTasksAndInvalidate()
            if let error {
                if case .success(let archive) = result { try? FileManager.default.removeItem(at: archive) }
                completion.resume(throwing: error)
            } else {
                completion.resume(with: result ?? .failure(URLError(.cannotCreateFile)))
            }
        }
    }

    private final class ArchiveFixture: URLProtocol, @unchecked Sendable {
        static let data = Data(count: 65_536)

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Length": String(Self.data.count)])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if request.url?.lastPathComponent == "cancel" {
                client?.urlProtocol(self, didLoad: Self.data.prefix(Self.data.count / 2))
                return
            }
            client?.urlProtocol(self, didLoad: Self.data)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }
}

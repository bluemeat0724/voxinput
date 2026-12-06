import CryptoKit
import Foundation
import os

enum LocalModel: String, CaseIterable {
    case senseVoiceCoreML = "sensevoice-small-coreml-int8"
    case senseVoice = "sensevoice-small"
    case qwen3 = "qwen3-asr-0.6b-int8"

    var title: String {
        switch self {
        case .senseVoiceCoreML: "SenseVoice Small · Core ML INT8"
        case .senseVoice: "SenseVoice Small · ONNX INT8"
        case .qwen3: "Qwen3-ASR 0.6B INT8"
        }
    }

    var defaultDirectory: URL {
        Configuration.dataDirectory.appendingPathComponent("models/\(rawValue)", isDirectory: true)
    }

    static var preferred: Self {
        if #available(macOS 14, *) { return .senseVoiceCoreML }
        return .senseVoice
    }

    static var supported: [Self] {
        if #available(macOS 14, *) { return allCases }
        return [.senseVoice, .qwen3]
    }

    var supportsITN: Bool { self != .qwen3 }

    var directoryKey: String {
        switch self {
        case .senseVoiceCoreML: "senseVoiceCoreMLModelDirectory"
        case .senseVoice: "senseVoiceModelDirectory"
        case .qwen3: "qwen3ASRModelDirectory"
        }
    }

    private var archiveName: String? {
        switch self {
        case .senseVoiceCoreML: nil
        case .senseVoice: "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17"
        case .qwen3: "sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25"
        }
    }

    private var archiveURL: URL? {
        archiveName.map { URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/\($0).tar.bz2")! }
    }

    private var archiveChecksum: String? {
        switch self {
        case .senseVoiceCoreML: nil
        case .senseVoice: "7d1efa2138a65b0b488df37f8b89e3d91a60676e416f515b952358d83dfd347e"
        case .qwen3: "393f8a14e2f5fb96746aaab342997a40641001fbd5bf9592a080a8329178ee96"
        }
    }

    var downloadBytes: Int64 {
        switch self {
        case .senseVoiceCoreML: Self.coreMLFiles.reduce(0) { $0 + $1.bytes }
        case .senseVoice: 163_002_883
        case .qwen3: 878_702_423
        }
    }

    private static let coreMLFiles: [(path: String, bytes: Int64, sha256: String)] = [
        ("SenseVoicePreprocessor.mlmodelc/analytics/coremldata.bin", 243, "5bdb0b132e48c7e852ec18eeba7e217b6cb7153e6a939ce76b5ed17242e956dd"),
        ("SenseVoicePreprocessor.mlmodelc/coremldata.bin", 330, "e64cc73b2a9b01bad799a23874bc20dba3cf3342c23e3f60012c3e884f682944"),
        ("SenseVoicePreprocessor.mlmodelc/model.mil", 15_008, "1b9b18be0a35b11165269b1ca071a30af736deb314d8bd82d9540c769137a70e"),
        ("SenseVoicePreprocessor.mlmodelc/weights/weight.bin", 3_037_504, "69c630a115da5e4db36ec41662f0b776c0ef33ec6776d86f8cdaaba022518396"),
        ("SenseVoiceSmall_int8.mlmodelc/analytics/coremldata.bin", 243, "ab5e9ee0d49e1f88838f1c2178cbe58a20dac12b50c4da803a75a54c6229845a"),
        ("SenseVoiceSmall_int8.mlmodelc/coremldata.bin", 436, "55ef1c194e641418817d7d07f6bfbd8032571e800b81264caba37eb63a95335b"),
        ("SenseVoiceSmall_int8.mlmodelc/model.mil", 1_134_696, "015fe7242a15eeb2fc0ca7f908ca3a09a5826b36e7d7f704803c8bbe60c1a148"),
        ("SenseVoiceSmall_int8.mlmodelc/weights/weight.bin", 235_373_118, "dab122c65d5043cba5b47561d5c1d3a049dd123c662e802d9dbce8fdd0505a38"),
        ("vocab.json", 352_064, "a2594fc1474e78973149cba8cd1f603ebed8c39c7decb470631f66e70ce58e97"),
    ]

    private var files: [String] {
        switch self {
        case .senseVoiceCoreML: Self.coreMLFiles.map(\.path)
        case .senseVoice: ["model.int8.onnx", "tokens.txt"]
        case .qwen3: ["conv_frontend.onnx", "encoder.int8.onnx", "decoder.int8.onnx",
                      "tokenizer/merges.txt", "tokenizer/tokenizer_config.json", "tokenizer/vocab.json"]
        }
    }

    func directory(in preferences: UserDefaults) -> URL {
        guard let path = preferences.string(forKey: directoryKey), path.hasPrefix("/") else {
            return defaultDirectory
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func isInstalled(in directory: URL) -> Bool {
        files.allSatisfy { isUsable(directory.appendingPathComponent($0)) }
    }

    private func isUsable(_ file: URL) -> Bool {
        let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        return info?.isRegularFile == true && (info?.fileSize ?? 0) > 0
            && FileManager.default.isReadableFile(atPath: file.path)
    }

    func download(to destination: URL,
                  progress: @escaping @MainActor @Sendable (Double?, Int64) -> Void) async throws {
        if let archiveURL, let archiveName, let archiveChecksum {
            let archive = try await fetchFile(from: archiveURL, expectedBytes: downloadBytes) { fraction, bytes in
                Task { @MainActor in progress(fraction, bytes) }
            }
            defer { try? FileManager.default.removeItem(at: archive) }
            await progress(nil, 0)
            try Task.checkCancellation()
            try Self.verify(archive, sha256: archiveChecksum)
            try installArchive(archive, named: archiveName, to: destination)
            return
        }

        let manager = FileManager.default
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        let staging = destination.appendingPathComponent(".model-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        let base = URL(string: "https://huggingface.co/FluidInference/sensevoice-small-coreml/resolve/74bdbe7/")!
        let total = downloadBytes
        var completed: Int64 = 0
        for file in Self.coreMLFiles {
            try Task.checkCancellation()
            let target = destination.appendingPathComponent(file.path)
            if isUsable(target) {
                do {
                    try Self.verify(target, sha256: file.sha256)
                    completed += file.bytes
                    continue
                } catch is AudioInputError {
                    try manager.removeItem(at: target)
                }
            }
            let offset = completed
            let downloaded = try await fetchFile(from: base.appendingPathComponent(file.path),
                                                 expectedBytes: file.bytes) { _, bytes in
                let received = offset + min(bytes, file.bytes)
                Task { @MainActor in progress(Double(received) / Double(total), received) }
            }
            defer { try? manager.removeItem(at: downloaded) }
            try Self.verify(downloaded, sha256: file.sha256)
            let staged = staging.appendingPathComponent(file.path)
            try manager.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.moveItem(at: downloaded, to: staged)
            completed += file.bytes
        }
        await progress(nil, 0)
        try Task.checkCancellation()
        try installFiles(from: staging, to: destination)
    }

    private func fetchFile(from url: URL, expectedBytes: Int64, configuration: URLSessionConfiguration = .ephemeral,
                           progress: @escaping @Sendable (Double, Int64) -> Void) async throws -> URL {
        let activeTask = OSAllocatedUnfairLock<URLSessionDownloadTask?>(initialState: nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { completion in
                let delegate = ModelDownload(expectedBytes: expectedBytes, progress: progress, completion: completion)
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

    private static func verify(_ file: URL, sha256: String) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var sha = SHA256()
        while try autoreleasepool(invoking: {
            try Task.checkCancellation()
            guard let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty else { return false }
            sha.update(data: bytes)
            return true
        }) {}
        guard sha.finalize().map({ String(format: "%02x", $0) }).joined() == sha256 else {
            throw AudioInputError("模型校验失败。请重新下载。")
        }
    }

    // Only extract these files from the verified archive. Stage on the destination volume.
    private func installArchive(_ archive: URL, named release: String, to destination: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        let staging = destination.appendingPathComponent(".model-\(UUID().uuidString)", isDirectory: true)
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

    private func installFiles(from staging: URL, to destination: URL) throws {
        for name in files {
            let target = destination.appendingPathComponent(name)
            if isUsable(target) { continue }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            do { try FileManager.default.moveItem(at: staging.appendingPathComponent(name), to: target) }
            catch let error as CocoaError where error.code == .fileWriteFileExists {
                if isUsable(target) { continue }
                throw AudioInputError("现有的 \(name) 无法使用。请移走该文件或选择其他目录后重试。")
            }
        }
    }

    static func selfCheck() async throws {
        for model in allCases { try model.checkInstall() }
        try await checkVerify()
        let model = Self.senseVoice
        let manager = FileManager.default
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ArchiveFixture.self]
        let (updates, progress) = AsyncStream<(Double, Int64)>.makeStream()
        let archive = try await model.fetchFile(from: model.archiveURL!, expectedBytes: model.downloadBytes, configuration: configuration) { progress.yield(($0, $1)) }
        defer { try? manager.removeItem(at: archive) }
        progress.finish()
        var reported: [(Double, Int64)] = []
        for await item in updates { reported.append(item) }
        guard let last = reported.last, last.0 == 1, last.1 == ArchiveFixture.data.count,
              reported.count < ArchiveFixture.chunks,
              try Data(contentsOf: archive) == ArchiveFixture.data else {
            throw AudioInputError("Model download did not throttle or report final progress.")
        }

        let (inFlight, started) = AsyncStream<Double>.makeStream()
        let pending = Task {
            try await model.fetchFile(from: model.archiveURL!.appendingPathComponent("cancel"),
                                      expectedBytes: model.downloadBytes, configuration: configuration) { fraction, _ in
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

    private func checkInstall() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("asr-model-check-\(UUID().uuidString)")
        let staging = directory.appendingPathComponent("staging")
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        for name in files {
            let file = staging.appendingPathComponent(name)
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("downloaded".utf8).write(to: file)
        }
        let existing = Data("existing".utf8)
        let model = directory.appendingPathComponent(files[0])
        let unrelated = directory.appendingPathComponent("notes.txt")
        try manager.createDirectory(at: model.deletingLastPathComponent(), withIntermediateDirectories: true)
        try existing.write(to: model)
        try existing.write(to: unrelated)
        try installFiles(from: staging, to: directory)
        try installFiles(from: staging, to: directory)
        guard isInstalled(in: directory), try Data(contentsOf: model) == existing,
              try Data(contentsOf: unrelated) == existing else {
            throw AudioInputError("Model installation did not preserve existing files.")
        }
    }

    private static func checkVerify() async throws {
        let manager = FileManager.default
        let file = manager.temporaryDirectory.appendingPathComponent("asr-verify-check-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: file) }
        // Span multiple 1 MiB read chunks to exercise the chunked autoreleasepool loop.
        let payload = Data((0..<(2 * 1_048_576 + 137)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try payload.write(to: file)
        let expected = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        try verify(file, sha256: expected)
        do {
            try verify(file, sha256: String(repeating: "0", count: 64))
            throw AudioInputError("Model checksum verification accepted a mismatched digest.")
        } catch let error as AudioInputError where error.message.contains("校验失败") {
        }
        let cancelled = Task {
            try verify(file, sha256: expected)
        }
        cancelled.cancel()
        do {
            try await cancelled.value
            throw AudioInputError("Model checksum verification ignored task cancellation.")
        } catch is CancellationError {
        }
    }

    private final class ModelDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let expectedBytes: Int64
        let progress: @Sendable (Double, Int64) -> Void
        let completion: CheckedContinuation<URL, Error>
        private let minProgressInterval: Duration = .milliseconds(50)
        // URLSession delivers delegate callbacks on its serial delegate queue.
        private var lastProgressTime: ContinuousClock.Instant?
        private var result: Result<URL, Error>?

        init(expectedBytes: Int64, progress: @escaping @Sendable (Double, Int64) -> Void, completion: CheckedContinuation<URL, Error>) {
            self.expectedBytes = expectedBytes
            self.progress = progress
            self.completion = completion
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            // Pinned download size also gives progress when the CDN omits Content-Length.
            let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedBytes
            let now = ContinuousClock.now
            let isFirst = lastProgressTime == nil
            let isComplete = totalBytesWritten >= expected
            if !isFirst, !isComplete, let last = lastProgressTime, now - last < minProgressInterval {
                return
            }
            lastProgressTime = now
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
            let archive = manager.temporaryDirectory.appendingPathComponent("asr-model-\(UUID().uuidString)")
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
        static let chunks = 16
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
            let chunkSize = Self.data.count / Self.chunks
            for index in 0..<Self.chunks {
                let start = index * chunkSize
                let end = index == Self.chunks - 1 ? Self.data.count : start + chunkSize
                client?.urlProtocol(self, didLoad: Self.data[start..<end])
            }
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }
}

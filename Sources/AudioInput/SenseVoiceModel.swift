import CryptoKit
import Foundation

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

    static func download(to destination: URL, progress: @escaping @Sendable (Double?) -> Void) async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (archive, response) = try await session.download(from: archiveURL, delegate: DownloadProgress(progress))
        defer { try? FileManager.default.removeItem(at: archive) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw AudioInputError("模型下载失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）。请重试。")
        }
        progress(nil)
        try install(archive, to: destination)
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

    static func selfCheck() throws {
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
    }

    private final class DownloadProgress: NSObject, URLSessionDownloadDelegate {
        let progress: @Sendable (Double?) -> Void

        init(_ progress: @escaping @Sendable (Double?) -> Void) { self.progress = progress }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            // Pinned archive size also gives progress when the CDN omits Content-Length.
            let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : 163_002_883
            progress(min(1, Double(totalBytesWritten) / Double(expected)))
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {}
    }
}

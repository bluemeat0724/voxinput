import CryptoKit
import Foundation
import os

struct AppInfo: Equatable, Sendable {
    enum Channel: String, Equatable, Sendable {
        case release
        case development
        case unbundled

        var title: InterfaceText {
            switch self {
            case .release: "正式版"
            case .development: "开发版"
            case .unbundled: "命令行构建"
            }
        }
    }

    let appName: String
    let shortVersion: String?
    let semanticVersion: SemanticVersion?
    let buildVersion: String?
    let bundleIdentifier: String?
    let bundleURL: URL
    let isAppBundle: Bool
    let channel: Channel
    let architecture: String
    let osVersionDescription: String

    static func current(bundle: Bundle = .main, isDevBuild: Bool = Self.compiledForDevelopment) -> Self {
        let info = bundle.infoDictionary ?? [:]
        let isApp = bundle.bundleURL.pathExtension.lowercased() == "app"
        let bundleID = bundle.bundleIdentifier ?? (info["CFBundleIdentifier"] as? String)
        let short = (info["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedShort = short?.isEmpty == false ? short : nil
        let build = (info["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedBuild = build?.isEmpty == false ? build : nil
        let name = (info["CFBundleName"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let appName = (name?.isEmpty == false ? name : nil) ?? (isDevBuild ? "VoxInput 开发版" : "VoxInput")
        let channel: Channel
        if isDevBuild {
            channel = .development
        } else if isApp {
            channel = .release
        } else {
            channel = .unbundled
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osText = os.patchVersion > 0
            ? "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
            : "macOS \(os.majorVersion).\(os.minorVersion)"
        return Self(
            appName: appName,
            shortVersion: normalizedShort,
            semanticVersion: normalizedShort.flatMap(SemanticVersion.init),
            buildVersion: normalizedBuild,
            bundleIdentifier: bundleID,
            bundleURL: bundle.bundleURL.standardizedFileURL,
            isAppBundle: isApp,
            channel: channel,
            architecture: Self.currentArchitecture,
            osVersionDescription: osText
        )
    }

    static var compiledForDevelopment: Bool {
        #if VOXINPUT_DEV
        true
        #else
        false
        #endif
    }

    static var currentArchitecture: String {
        #if arch(arm64)
        "Apple Silicon (arm64)"
        #elseif arch(x86_64)
        "Intel (x86_64)"
        #else
        "Unknown"
        #endif
    }

    var displayName: InterfaceText {
        appName == "VoxInput 开发版" ? "VoxInput 开发版" : .verbatim(appName)
    }

    var versionDisplay: String { versionText.string }

    private var versionText: InterfaceText {
        switch (shortVersion, buildVersion) {
        case let (short?, build?): "\(short)（Build \(build)）"
        case let (short?, nil): .verbatim(short)
        case let (nil, build?): "未打包（Build \(build)）"
        case (nil, nil): "未打包构建"
        }
    }

    var subtitleText: InterfaceText {
        "版本 \(versionText) · \(channel.title)"
    }

    var installPathDisplay: String {
        (bundleURL.path as NSString).abbreviatingWithTildeInPath
    }

    var diagnosticsSummary: String {
        var lines = [
            "\(displayName.string) \(versionDisplay)",
            localized("通道：\(channel.title)"),
        ]
        if let bundleIdentifier {
            lines.append(localized("Bundle ID：\(bundleIdentifier)"))
        }
        lines.append(localized("系统：\(osVersionDescription) · \(architecture)"))
        lines.append(localized("路径：\(installPathDisplay)"))
        return lines.joined(separator: "\n")
    }
}

struct SemanticVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int
    let prerelease: [String]

    var isPrerelease: Bool { !prerelease.isEmpty }

    var description: String {
        let core = "\(major).\(minor).\(patch)"
        return prerelease.isEmpty ? core : "\(core)-\(prerelease.joined(separator: "."))"
    }

    init(major: Int, minor: Int, patch: Int, prerelease: [String] = []) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.first == "v" || text.first == "V" {
            text.removeFirst()
        }
        if let plus = text.firstIndex(of: "+") {
            let metadata = text[text.index(after: plus)...]
            guard !metadata.isEmpty else { return nil }
            text = String(text[..<plus])
        }
        let corePart: Substring
        let prereleasePart: Substring?
        if let dash = text.firstIndex(of: "-") {
            corePart = text[..<dash]
            prereleasePart = text[text.index(after: dash)...]
        } else {
            corePart = text[...]
            prereleasePart = nil
        }

        let corePieces = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard corePieces.count == 2 || corePieces.count == 3 else { return nil }
        var numbers: [Int] = []
        for piece in corePieces {
            guard !piece.isEmpty, piece.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(piece), value >= 0 else { return nil }
            numbers.append(value)
        }
        let prereleaseIdentifiers: [String]
        if let prereleasePart {
            guard !prereleasePart.isEmpty else { return nil }
            let pieces = prereleasePart.split(separator: ".", omittingEmptySubsequences: false)
            var parsed: [String] = []
            for piece in pieces {
                guard !piece.isEmpty,
                      piece.utf8.allSatisfy({
                          (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
                      }) else { return nil }
                parsed.append(String(piece))
            }
            prereleaseIdentifiers = parsed
        } else {
            prereleaseIdentifiers = []
        }

        self.major = numbers[0]
        self.minor = numbers[1]
        self.patch = numbers.count == 3 ? numbers[2] : 0
        self.prerelease = prereleaseIdentifiers
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty { return false }
        if lhs.prerelease.isEmpty { return false }
        if rhs.prerelease.isEmpty { return true }

        for (left, right) in zip(lhs.prerelease, rhs.prerelease) where left != right {
            let leftNumeric = left.utf8.allSatisfy { (48...57).contains($0) }
            let rightNumeric = right.utf8.allSatisfy { (48...57).contains($0) }
            switch (leftNumeric, rightNumeric) {
            case (true, true):
                if let l = UInt64(left), let r = UInt64(right) { return l < r }
                let lTrim = left.drop(while: { $0 == "0" })
                let rTrim = right.drop(while: { $0 == "0" })
                if lTrim.count != rTrim.count { return lTrim.count < rTrim.count }
                return lTrim < rTrim
            case (true, false):
                return true
            case (false, true):
                return false
            case (false, false):
                return left < right
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }
}

struct UpdateRelease: Equatable, Sendable {
    let tagName: String
    let name: String
    let version: SemanticVersion
    let isPrerelease: Bool
    let publishedAt: String?
    let releaseNotes: String
    let htmlURL: URL
    let dmgName: String
    let dmgURL: URL
    let dmgSize: Int64
    let checksumURL: URL?
    let apiDigestSHA256: String?

    var hasChecksumSource: Bool {
        checksumURL != nil || apiDigestSHA256 != nil
    }
}

enum UpdateCheckResult: Equatable, Sendable {
    case updateAvailable(UpdateRelease)
    case upToDate(latest: UpdateRelease?)
}

enum AppUpdateClient {
    static let repository = "bluemeat0724/voxinput"
    static let releasesPageURL = URL(string: "https://github.com/\(repository)/releases")!
    static let releasesAPIURL = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=20")!
    static let includePrereleasesKey = "updateIncludePrereleases"
    static let productionBundleIdentifier = "local.audio-input"

    private static let maxChecksumBytes = 4096

    private struct GitHubReleaseRecord: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: String
            let size: Int64
            let digest: String?

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
                case size
                case digest
            }
        }

        let tagName: String
        let name: String?
        let draft: Bool
        let prerelease: Bool
        let publishedAt: String?
        let htmlURL: String
        let body: String?
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case draft
            case prerelease
            case publishedAt = "published_at"
            case htmlURL = "html_url"
            case body
            case assets
        }
    }

    static func isTrustedDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        return host == "github.com"
            || host == "api.github.com"
            || host == "objects.githubusercontent.com"
            || host == "release-assets.githubusercontent.com"
            || host.hasSuffix(".githubusercontent.com")
    }

    static func parseSHA256Digest(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        if value.lowercased().hasPrefix("sha256:") {
            value = String(value.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let lower = value.lowercased()
        guard lower.count == 64,
              lower.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            return nil
        }
        return lower
    }

    static func parseChecksumFile(_ text: String, expectedFileName: String) -> String? {
        var bareDigest: String?
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard let first = parts.first, let digest = parseSHA256Digest(String(first)) else { continue }
            if parts.count == 1 {
                if bareDigest == nil { bareDigest = digest }
                continue
            }
            var fileToken = String(parts[1]).trimmingCharacters(in: .whitespaces)
            if fileToken.hasPrefix("*") { fileToken.removeFirst() }
            let fileName = URL(fileURLWithPath: fileToken).lastPathComponent
            if fileName == expectedFileName {
                return digest
            }
        }
        return bareDigest
    }

    static func selectLatestRelease(from data: Data, includePrereleases: Bool) throws -> UpdateRelease? {
        let records: [GitHubReleaseRecord]
        do {
            records = try JSONDecoder().decode([GitHubReleaseRecord].self, from: data)
        } catch {
            throw AudioInputError("无法解析 GitHub 发布信息。请稍后重试或前往发布页查看。")
        }

        var best: UpdateRelease?
        for record in records {
            guard !record.draft else { continue }
            guard let version = SemanticVersion(record.tagName) else { continue }
            let isPre = record.prerelease || version.isPrerelease
            if isPre && !includePrereleases { continue }
            guard let htmlURL = URL(string: record.htmlURL), isTrustedDownloadURL(htmlURL) else { continue }
            guard let dmgAsset = matchDMGAsset(in: record.assets, version: version),
                  let dmgURL = URL(string: dmgAsset.browserDownloadURL),
                  isTrustedDownloadURL(dmgURL) else { continue }

            let expectedChecksumName = "\(dmgAsset.name).sha256".lowercased()
            let checksumURL: URL? = record.assets
                .first { $0.name.lowercased() == expectedChecksumName }
                .flatMap { URL(string: $0.browserDownloadURL) }
                .flatMap { isTrustedDownloadURL($0) ? $0 : nil }

            let displayName = record.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let release = UpdateRelease(
                tagName: record.tagName,
                name: (displayName?.isEmpty == false ? displayName : nil) ?? "VoxInput \(record.tagName)",
                version: version,
                isPrerelease: isPre,
                publishedAt: record.publishedAt,
                releaseNotes: (record.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                htmlURL: htmlURL,
                dmgName: dmgAsset.name,
                dmgURL: dmgURL,
                dmgSize: max(0, dmgAsset.size),
                checksumURL: checksumURL,
                apiDigestSHA256: parseSHA256Digest(dmgAsset.digest)
            )
            if let currentBest = best {
                if release.version > currentBest.version {
                    best = release
                }
            } else {
                best = release
            }
        }
        return best
    }

    private static func matchDMGAsset(in assets: [GitHubReleaseRecord.Asset],
                                      version: SemanticVersion) -> GitHubReleaseRecord.Asset? {
        let preferred = "voxinput-\(version.description)-macos-arm64.dmg"
        if let exact = assets.first(where: { $0.name.lowercased() == preferred }) {
            return exact
        }
        return assets.first { asset in
            let lower = asset.name.lowercased()
            return lower.hasSuffix(".dmg") && lower.contains("voxinput") && lower.contains("arm64")
        }
    }

    static func checkForUpdates(currentVersion: SemanticVersion?,
                                includePrereleases: Bool,
                                apiURL: URL = releasesAPIURL,
                                session: URLSession? = nil,
                                userAgentVersion: String? = nil) async throws -> UpdateCheckResult {
        var request = URLRequest(url: apiURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let agentVersion = userAgentVersion ?? currentVersion?.description ?? "dev"
        request.setValue("VoxInput/\(agentVersion)", forHTTPHeaderField: "User-Agent")

        let ownsSession = session == nil
        let activeSession = session ?? URLSession(configuration: .ephemeral)
        defer { if ownsSession { activeSession.finishTasksAndInvalidate() } }

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await activeSession.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw AudioInputError("检查更新失败，无法连接 GitHub。请检查网络后重试。")
        }

        guard let http = response as? HTTPURLResponse else {
            throw AudioInputError("检查更新失败：收到无效的服务器响应。")
        }
        if http.statusCode == 429 || (http.statusCode == 403 && http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0") {
            throw AudioInputError("GitHub API 请求频率受限，请稍后再试或直接打开发布页查看。")
        }
        guard http.statusCode == 200 else {
            throw AudioInputError("检查更新失败（HTTP \(http.statusCode)）。请稍后重试。")
        }

        guard let latest = try selectLatestRelease(from: data, includePrereleases: includePrereleases) else {
            return .upToDate(latest: nil)
        }
        guard let currentVersion else {
            return .updateAvailable(latest)
        }
        return latest.version > currentVersion ? .updateAvailable(latest) : .upToDate(latest: latest)
    }

    static func resolveExpectedSHA256(for release: UpdateRelease, session: URLSession? = nil) async throws -> String {
        var fileDigest: String?
        if let checksumURL = release.checksumURL {
            guard isTrustedDownloadURL(checksumURL) else {
                throw AudioInputError("校验文件地址不受信任，已中止更新。")
            }
            var request = URLRequest(url: checksumURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue("VoxInput-Updater", forHTTPHeaderField: "User-Agent")

            let ownsSession = session == nil
            let activeSession = session ?? URLSession(configuration: .ephemeral)
            defer { if ownsSession { activeSession.finishTasksAndInvalidate() } }

            let (data, response): (Data, URLResponse)
            do {
                (data, response) = try await activeSession.data(for: request)
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                throw AudioInputError("无法下载校验文件，请检查网络后重试。")
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                throw AudioInputError("校验文件下载失败（HTTP \(code)）。")
            }
            guard data.count <= maxChecksumBytes,
                  let text = String(data: data, encoding: .utf8),
                  let parsed = parseChecksumFile(text, expectedFileName: release.dmgName) else {
                throw AudioInputError("无法解析该版本的 SHA-256 校验文件，已中止更新。")
            }
            fileDigest = parsed
        }

        if let fileDigest, let apiDigest = release.apiDigestSHA256 {
            guard fileDigest == apiDigest else {
                throw AudioInputError("该版本的 SHA-256 校验信息不一致，已中止更新。请前往发布页手动核对。")
            }
            return fileDigest
        }
        if let resolved = fileDigest ?? release.apiDigestSHA256 {
            return resolved
        }
        throw AudioInputError("该版本未提供 SHA-256 校验信息，无法自动验证。请前往 GitHub 发布页手动下载。")
    }

    static func downloadDMG(for release: UpdateRelease,
                            configuration: URLSessionConfiguration = .ephemeral,
                            progress: @escaping @Sendable (Double, Int64) -> Void) async throws -> URL {
        guard isTrustedDownloadURL(release.dmgURL) else {
            throw AudioInputError("更新包下载地址不受信任，已中止下载。")
        }
        let activeTask = OSAllocatedUnfairLock<URLSessionDownloadTask?>(initialState: nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { completion in
                let delegate = UpdateDownloadDelegate(
                    expectedBytes: release.dmgSize,
                    progress: progress,
                    completion: completion
                )
                let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
                var request = URLRequest(url: release.dmgURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
                request.setValue("VoxInput-Updater", forHTTPHeaderField: "User-Agent")
                let task = session.downloadTask(with: request)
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

    static func verifySHA256(of file: URL, expected: String) throws {
        guard let normalized = parseSHA256Digest(expected) else {
            throw AudioInputError("预期的 SHA-256 校验值格式无效。")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var sha = SHA256()
        while try autoreleasepool(invoking: {
            try Task.checkCancellation()
            guard let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty else { return false }
            sha.update(data: bytes)
            return true
        }) {}
        let actual = sha.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == normalized else {
            throw AudioInputError("更新包 SHA-256 校验失败，文件可能已损坏。请重新下载。")
        }
    }

    private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let expectedBytes: Int64
        let progress: @Sendable (Double, Int64) -> Void
        let completion: CheckedContinuation<URL, Error>
        private let minProgressInterval: Duration = .milliseconds(50)
        private var lastProgressTime: ContinuousClock.Instant?
        private var result: Result<URL, Error>?

        init(expectedBytes: Int64,
             progress: @escaping @Sendable (Double, Int64) -> Void,
             completion: CheckedContinuation<URL, Error>) {
            self.expectedBytes = expectedBytes
            self.progress = progress
            self.completion = completion
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            guard let url = request.url, AppUpdateClient.isTrustedDownloadURL(url) else {
                result = .failure(AudioInputError("更新下载跳转到了不受信任的地址，已中止。"))
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedBytes
            let now = ContinuousClock.now
            let isFirst = lastProgressTime == nil
            let isComplete = expected > 0 && totalBytesWritten >= expected
            if !isFirst, !isComplete, let last = lastProgressTime, now - last < minProgressInterval {
                return
            }
            lastProgressTime = now
            let fraction = expected > 0 ? min(1, Double(totalBytesWritten) / Double(expected)) : 0
            progress(fraction, totalBytesWritten)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                result = .failure(AudioInputError("更新包下载失败（HTTP \(status)）。请重试。"))
                return
            }
            let manager = FileManager.default
            let downloaded = manager.temporaryDirectory.appendingPathComponent("voxinput-update-\(UUID().uuidString).dmg")
            result = Result {
                try manager.moveItem(at: location, to: downloaded)
                return downloaded
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            session.finishTasksAndInvalidate()
            if let error {
                if case .success(let file) = result { try? FileManager.default.removeItem(at: file) }
                if case .failure(let existing) = result {
                    completion.resume(throwing: existing)
                } else {
                    completion.resume(throwing: error)
                }
            } else {
                completion.resume(with: result ?? .failure(URLError(.cannotCreateFile)))
            }
        }
    }
}

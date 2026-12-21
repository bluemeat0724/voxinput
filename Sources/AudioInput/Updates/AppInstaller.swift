import AppKit
import CryptoKit
import Foundation
import Security

enum InstallCapability: Equatable, Sendable {
    case automatic(targetApp: URL)
    case manualDMG(reason: InterfaceText)

    var supportsAutomaticInstall: Bool {
        if case .automatic = self { return true }
        return false
    }

    var manualReason: InterfaceText? {
        if case .manualDMG(let reason) = self { return reason }
        return nil
    }
}

struct PreparedAppUpdate: Sendable {
    let version: SemanticVersion
    let targetAppURL: URL
    let stagedAppURL: URL
    let stagingDirectoryURL: URL
    let signerMatchesCurrent: Bool

    func cleanup() {
        try? FileManager.default.removeItem(at: stagingDirectoryURL)
    }
}

struct CodeSigningIdentity: Equatable, Sendable {
    let teamIdentifier: String?
    let leafCertificateSHA256: String?

    func matches(_ other: Self) -> Bool {
        if let lhsCert = leafCertificateSHA256, let rhsCert = other.leafCertificateSHA256 {
            return lhsCert == rhsCert
        }
        if let lhsTeam = teamIdentifier, let rhsTeam = other.teamIdentifier, !lhsTeam.isEmpty {
            return lhsTeam == rhsTeam
        }
        return false
    }
}

enum AppInstaller {
    static let expectedAppName = "VoxInput.app"
    static let expectedExecutableName = "VoxInput"

    static func evaluateCapability(for appInfo: AppInfo = .current(),
                                   fileManager: FileManager = .default) -> InstallCapability {
        if appInfo.channel == .development {
            return .manualDMG(reason: "当前为开发版，为避免覆盖开发版，更新将下载并打开 DMG 供手动安装。")
        }
        guard appInfo.isAppBundle else {
            return .manualDMG(reason: "当前为命令行构建，更新将下载并打开 DMG 供手动安装。")
        }
        guard appInfo.bundleIdentifier == AppUpdateClient.productionBundleIdentifier else {
            return .manualDMG(reason: "当前应用标识与正式版不同，更新将下载并打开 DMG 供手动安装。")
        }
        let path = appInfo.bundleURL.standardizedFileURL.path
        if path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/") {
            return .manualDMG(reason: "当前应用运行在只读或临时路径，更新将下载并打开 DMG 供手动拖入「应用程序」。")
        }
        let parent = appInfo.bundleURL.deletingLastPathComponent()
        guard fileManager.isWritableFile(atPath: parent.path),
              fileManager.isWritableFile(atPath: appInfo.bundleURL.path) else {
            return .manualDMG(reason: "当前安装目录无写入权限，更新将下载并打开 DMG 供手动安装。")
        }
        return .automatic(targetApp: appInfo.bundleURL.standardizedFileURL)
    }

    static func validateAppBundle(at appURL: URL,
                                  expectedVersion: SemanticVersion,
                                  verifyCodeSignature: Bool = true) throws {
        let manager = FileManager.default
        let values = try? appURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values?.isDirectory == true, values?.isSymbolicLink != true else {
            throw AudioInputError("更新镜像中的 VoxInput.app 格式异常，已中止安装。")
        }

        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else {
            throw AudioInputError("无法读取新版应用的 Info.plist，已中止安装。")
        }

        let bundleID = plist["CFBundleIdentifier"] as? String
        guard bundleID == AppUpdateClient.productionBundleIdentifier else {
            throw AudioInputError("新版应用的 Bundle ID 不匹配（\(bundleID.map(InterfaceText.verbatim) ?? "未知")），已中止安装。")
        }

        let executableName = plist["CFBundleExecutable"] as? String
        guard executableName == expectedExecutableName else {
            throw AudioInputError("新版应用的可执行文件名异常，已中止安装。")
        }

        let executableURL = appURL.appendingPathComponent("Contents/MacOS/\(expectedExecutableName)")
        let execValues = try? executableURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard execValues?.isRegularFile == true, execValues?.isSymbolicLink != true,
              manager.isExecutableFile(atPath: executableURL.path) else {
            throw AudioInputError("新版应用缺少有效可执行文件，已中止安装。")
        }

        guard let rawVersion = plist["CFBundleShortVersionString"] as? String,
              let bundleVersion = SemanticVersion(rawVersion),
              bundleVersion == expectedVersion else {
            throw AudioInputError("更新镜像内的版本号与目标版本 v\(expectedVersion) 不一致，已中止安装。")
        }

        if verifyCodeSignature {
            try verifyCodesign(at: appURL)
        }
    }

    static func verifyCodesign(at appURL: URL) throws {
        let requirement = "identifier \"\(AppUpdateClient.productionBundleIdentifier)\""
        let (status, _, stderr) = try runProcess(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--strict", "-R=\(requirement)", appURL.path]
        )
        guard status == 0 else {
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.isEmpty {
                throw AudioInputError("新版应用的代码签名验证失败，已中止安装。")
            }
            throw AudioInputError("新版应用的代码签名验证失败：\(detail)")
        }
    }

    static func signingIdentity(of appURL: URL) -> CodeSigningIdentity? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else {
            return nil
        }
        var infoRef: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &infoRef) == errSecSuccess,
              let info = infoRef as? [String: Any] else {
            return nil
        }
        let team = info[kSecCodeInfoTeamIdentifier as String] as? String
        var certSHA256: String?
        if let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certs.first {
            let der = SecCertificateCopyData(leaf) as Data
            certSHA256 = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        }
        guard team != nil || certSHA256 != nil else { return nil }
        return CodeSigningIdentity(teamIdentifier: team, leafCertificateSHA256: certSHA256)
    }

    static func prepareAutomaticInstall(dmgURL: URL,
                                        expectedVersion: SemanticVersion,
                                        targetAppURL: URL) throws -> PreparedAppUpdate {
        try Task.checkCancellation()
        let mountPoint = try mountDMG(at: dmgURL)
        defer { detachDMG(at: mountPoint) }

        try Task.checkCancellation()
        let sourceApp = mountPoint.appendingPathComponent(expectedAppName, isDirectory: true)
        try validateAppBundle(at: sourceApp, expectedVersion: expectedVersion, verifyCodeSignature: true)

        try Task.checkCancellation()
        let parentDir = targetAppURL.deletingLastPathComponent()
        let stagingDir = parentDir.appendingPathComponent(".VoxInput-update-\(UUID().uuidString)", isDirectory: true)
        let stagedApp = stagingDir.appendingPathComponent(targetAppURL.lastPathComponent, isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: stagingDir, withIntermediateDirectories: false)
        do {
            let (dittoStatus, _, dittoStderr) = try runProcess(
                executable: "/usr/bin/ditto",
                arguments: [sourceApp.path, stagedApp.path]
            )
            guard dittoStatus == 0 else {
                let detail = dittoStderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw AudioInputError(detail.isEmpty ? "无法解压新版应用到目标目录，请检查磁盘空间和权限。" : "复制新版应用失败：\(detail)")
            }
            try Task.checkCancellation()
            try verifyCodesign(at: stagedApp)

            let currentIdentity = signingIdentity(of: targetAppURL)
            let newIdentity = signingIdentity(of: stagedApp)
            let signerMatches: Bool
            if let currentIdentity, let newIdentity {
                signerMatches = currentIdentity.matches(newIdentity)
            } else {
                signerMatches = false
            }

            return PreparedAppUpdate(
                version: expectedVersion,
                targetAppURL: targetAppURL,
                stagedAppURL: stagedApp,
                stagingDirectoryURL: stagingDir,
                signerMatchesCurrent: signerMatches
            )
        } catch {
            try? manager.removeItem(at: stagingDir)
            throw error
        }
    }

    static let swapHelperScript = """
    #!/bin/sh
    set -eu
    pid="$1"
    target="$2"
    staged="$3"
    staging_dir="$4"
    backup="$5"
    relaunch="$6"

    if [ "$pid" -gt 0 ] 2>/dev/null; then
        i=0
        while /bin/kill -0 "$pid" 2>/dev/null; do
            if [ "$i" -ge 150 ]; then
                /bin/rm -rf "$staging_dir" || true
                exit 1
            fi
            i=$((i + 1))
            /bin/sleep 0.1
        done
    fi

    cleanup() {
        if [ -d "$backup" ]; then
            [ ! -e "$target" ] && /bin/mv "$backup" "$target" || return 1
        fi
        /bin/rm -rf "$staging_dir" || true
    }
    trap cleanup EXIT

    if [ ! -d "$staged" ]; then
        exit 1
    fi
    if [ -d "$target" ]; then
        /bin/mv "$target" "$backup"
    fi
    /bin/mv "$staged" "$target"
    /usr/bin/touch "$target" || true
    if [ "$relaunch" = "1" ] && ! /usr/bin/open "$target"; then
        /bin/mv "$target" "$staged"
        exit 1
    fi
    trap - EXIT
    /bin/rm -rf "$staging_dir" || true
    """

    static func launchSwapAndRelaunch(_ prepared: PreparedAppUpdate,
                                      currentPID: Int32 = ProcessInfo.processInfo.processIdentifier) throws {
        let backup = prepared.stagingDirectoryURL.appendingPathComponent("previous.app", isDirectory: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            swapHelperScript,
            "voxinput-updater",
            String(currentPID),
            prepared.targetAppURL.path,
            prepared.stagedAppURL.path,
            prepared.stagingDirectoryURL.path,
            backup.path,
            "1",
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            prepared.cleanup()
            throw AudioInputError("无法启动更新安装程序：\(error.localizedDescription)")
        }
    }

    static func saveManualDMG(from downloadedURL: URL,
                              suggestedFileName: String,
                              expectedSHA256: String,
                              downloadsDirectory: URL? = nil) throws -> URL {
        let manager = FileManager.default
        let trimmedName = suggestedFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedName.hasSuffix("/"),
              trimmedName != ".", trimmedName != ".." else {
            throw AudioInputError("更新包文件名无效。")
        }
        let rawLast = trimmedName.split(separator: "/").last.map(String.init) ?? ""
        let safeName = URL(fileURLWithPath: rawLast).lastPathComponent
        guard !rawLast.isEmpty, rawLast != ".", rawLast != "..",
              !safeName.isEmpty, safeName != ".", safeName != "..", safeName != "/" else {
            throw AudioInputError("更新包文件名无效。")
        }
        let baseDir = downloadsDirectory
            ?? manager.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? manager.temporaryDirectory
        try manager.createDirectory(at: baseDir, withIntermediateDirectories: true)

        let preferred = baseDir.appendingPathComponent(safeName)
        if manager.fileExists(atPath: preferred.path) {
            if (try? AppUpdateClient.verifySHA256(of: preferred, expected: expectedSHA256)) != nil {
                try? manager.removeItem(at: downloadedURL)
                return preferred
            }
            let stem = preferred.deletingPathExtension().lastPathComponent
            let ext = preferred.pathExtension
            for index in 1...99 {
                let candidateName = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
                let candidate = baseDir.appendingPathComponent(candidateName)
                if !manager.fileExists(atPath: candidate.path) {
                    try manager.moveItem(at: downloadedURL, to: candidate)
                    return candidate
                }
            }
            throw AudioInputError("下载目录中已存在过多同名更新文件，请清理后重试。")
        }

        try manager.moveItem(at: downloadedURL, to: preferred)
        return preferred
    }

    @MainActor
    static func openManualDMG(at dmgURL: URL) -> Bool {
        NSWorkspace.shared.open(dmgURL)
    }

    private static func mountDMG(at dmgURL: URL) throws -> URL {
        let (status, stdout, stderr) = try runProcess(
            executable: "/usr/bin/hdiutil",
            arguments: ["attach", dmgURL.path, "-nobrowse", "-readonly", "-noautoopen", "-plist"]
        )
        guard status == 0 else {
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AudioInputError(detail.isEmpty ? "无法挂载更新镜像，请重试或前往发布页手动下载。" : "无法挂载更新镜像：\(detail)")
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: stdout, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let mountPath = entities.compactMap({ $0["mount-point"] as? String }).first,
              !mountPath.isEmpty else {
            throw AudioInputError("更新镜像已挂载，但未找到有效的卷目录。")
        }
        return URL(fileURLWithPath: mountPath, isDirectory: true)
    }

    private static func detachDMG(at mountPoint: URL) {
        let normal = try? runProcess(executable: "/usr/bin/hdiutil", arguments: ["detach", mountPoint.path])
        if normal?.0 != 0 {
            _ = try? runProcess(executable: "/usr/bin/hdiutil", arguments: ["detach", mountPoint.path, "-force"])
        }
    }

    static func runProcess(executable: String, arguments: [String]) throws -> (Int32, Data, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()

        final class Box: @unchecked Sendable { var data = Data() }
        let outBox = Box()
        let errBox = Box()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        process.waitUntilExit()
        group.wait()
        let errText = String(data: errBox.data, encoding: .utf8) ?? ""
        return (process.terminationStatus, outBox.data, errText)
    }
}

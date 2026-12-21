import CryptoKit
import Foundation

extension AppUpdateClient {
    static func selfCheck() async throws {
        try checkSemanticVersion()
        try checkTrustedURLs()
        try checkReleaseSelection()
        try await checkNetworkFixtures()
        try await checkChecksumAndDownloadFixtures()
    }

    private static func checkSemanticVersion() throws {
        guard let v050 = SemanticVersion("v0.5.0"),
              let plain050 = SemanticVersion("0.5.0"),
              let short05 = SemanticVersion("0.5"),
              let build050 = SemanticVersion("0.5.0+20261207"),
              v050 == plain050, v050 == short05, v050 == build050, !v050.isPrerelease else {
            throw AudioInputError("SemanticVersion normalization failed.")
        }
        let ordered = [
            "0.5.0-1",
            "0.5.0-alpha",
            "0.5.0-alpha.1",
            "0.5.0-beta.2",
            "0.5.0-beta.10",
            "0.5.0",
            "0.5.1",
            "0.6.0-rc.1",
            "0.6.0",
            "1.0.0",
        ].compactMap(SemanticVersion.init)
        guard ordered.count == 10 else {
            throw AudioInputError("SemanticVersion failed to parse valid ordering fixtures.")
        }
        for index in 0..<(ordered.count - 1) {
            guard ordered[index] < ordered[index + 1], !(ordered[index + 1] < ordered[index]) else {
                throw AudioInputError("SemanticVersion ordering failed between \(ordered[index]) and \(ordered[index + 1]).")
            }
        }
        for invalid in ["", "v", "1", "1.2.3.4", "1.2.3-", "1.2.3+", "1.2.3-beta..1", "abc"] {
            guard SemanticVersion(invalid) == nil else {
                throw AudioInputError("SemanticVersion accepted invalid input: \(invalid)")
            }
        }
    }

    private static func checkTrustedURLs() throws {
        let trusted = [
            "https://github.com/bluemeat0724/voxinput/releases/download/v0.6.0/VoxInput-0.6.0-macOS-arm64.dmg",
            "https://api.github.com/repos/bluemeat0724/voxinput/releases",
            "https://objects.githubusercontent.com/github-production-release-asset-123/asset",
            "https://release-assets.githubusercontent.com/github-production-release-asset-123/asset",
        ]
        for raw in trusted {
            guard let url = URL(string: raw), isTrustedDownloadURL(url) else {
                throw AudioInputError("Trusted GitHub URL was rejected: \(raw)")
            }
        }
        let untrusted = [
            "http://github.com/bluemeat0724/voxinput/releases",
            "https://evilgithub.com/bluemeat0724/voxinput/releases/download/v0.6.0/VoxInput-0.6.0-macOS-arm64.dmg",
            "https://github.com.evil.example/file.dmg",
            "file:///tmp/VoxInput.dmg",
        ]
        for raw in untrusted {
            guard let url = URL(string: raw), !isTrustedDownloadURL(url) else {
                throw AudioInputError("Untrusted URL was accepted: \(raw)")
            }
        }
    }

    private static func checkReleaseSelection() throws {
        let hash060 = String(repeating: "a", count: 64)
        let hash050 = String(repeating: "b", count: 64)
        let json = """
        [
          {
            "tag_name": "v9.9.9",
            "name": "Draft Release",
            "draft": true,
            "prerelease": false,
            "html_url": "https://github.com/bluemeat0724/voxinput/releases/tag/v9.9.9",
            "body": "draft",
            "assets": [
              {
                "name": "VoxInput-9.9.9-macOS-arm64.dmg",
                "browser_download_url": "https://github.com/bluemeat0724/voxinput/releases/download/v9.9.9/VoxInput-9.9.9-macOS-arm64.dmg",
                "size": 100,
                "digest": "sha256:\(hash060)"
              }
            ]
          },
          {
            "tag_name": "v0.7.0",
            "name": "Untrusted Asset Release",
            "draft": false,
            "prerelease": false,
            "html_url": "https://github.com/bluemeat0724/voxinput/releases/tag/v0.7.0",
            "body": "bad host",
            "assets": [
              {
                "name": "VoxInput-0.7.0-macOS-arm64.dmg",
                "browser_download_url": "https://evil.example/VoxInput-0.7.0-macOS-arm64.dmg",
                "size": 100
              }
            ]
          },
          {
            "tag_name": "v0.5.0",
            "name": "VoxInput v0.5.0",
            "draft": false,
            "prerelease": false,
            "html_url": "https://github.com/bluemeat0724/voxinput/releases/tag/v0.5.0",
            "body": "stable",
            "assets": [
              {
                "name": "VoxInput-0.5.0-macOS-arm64.dmg",
                "browser_download_url": "https://github.com/bluemeat0724/voxinput/releases/download/v0.5.0/VoxInput-0.5.0-macOS-arm64.dmg",
                "size": 1024,
                "digest": "sha256:\(hash050)"
              }
            ]
          },
          {
            "tag_name": "v0.6.0",
            "name": "VoxInput v0.6.0",
            "draft": false,
            "prerelease": true,
            "html_url": "https://github.com/bluemeat0724/voxinput/releases/tag/v0.6.0",
            "body": "prerelease notes",
            "assets": [
              {
                "name": "VoxInput-0.6.0-macOS-arm64.dmg",
                "browser_download_url": "https://github.com/bluemeat0724/voxinput/releases/download/v0.6.0/VoxInput-0.6.0-macOS-arm64.dmg",
                "size": 2048,
                "digest": "sha256:\(hash060)"
              },
              {
                "name": "VoxInput-0.6.0-macOS-arm64.dmg.sha256",
                "browser_download_url": "https://github.com/bluemeat0724/voxinput/releases/download/v0.6.0/VoxInput-0.6.0-macOS-arm64.dmg.sha256",
                "size": 97
              }
            ]
          }
        ]
        """
        let data = Data(json.utf8)

        guard let withPre = try selectLatestRelease(from: data, includePrereleases: true),
              withPre.version == SemanticVersion("0.6.0"),
              withPre.isPrerelease,
              withPre.checksumURL != nil,
              withPre.apiDigestSHA256 == hash060 else {
            throw AudioInputError("Release selection with prereleases did not choose v0.6.0.")
        }

        guard let stableOnly = try selectLatestRelease(from: data, includePrereleases: false),
              stableOnly.version == SemanticVersion("0.5.0"),
              !stableOnly.isPrerelease,
              stableOnly.apiDigestSHA256 == hash050 else {
            throw AudioInputError("Release selection excluding prereleases did not choose v0.5.0.")
        }

        let checksumText = "\(hash060)  VoxInput-0.6.0-macOS-arm64.dmg\n"
        guard parseChecksumFile(checksumText, expectedFileName: "VoxInput-0.6.0-macOS-arm64.dmg") == hash060,
              parseChecksumFile(checksumText, expectedFileName: "Other.dmg") == nil else {
            throw AudioInputError("Checksum file parsing did not enforce expected filename.")
        }
    }

    private static func checkNetworkFixtures() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UpdateFixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let available = try await checkForUpdates(
            currentVersion: SemanticVersion("0.5.0"),
            includePrereleases: true,
            apiURL: URL(string: "https://api.github.com/repos/bluemeat0724/voxinput/releases?fixture=ok")!,
            session: session
        )
        guard case .updateAvailable(let release) = available, release.version == SemanticVersion("0.6.0") else {
            throw AudioInputError("Update check fixture did not report v0.6.0 as available.")
        }

        let upToDate = try await checkForUpdates(
            currentVersion: SemanticVersion("0.6.0"),
            includePrereleases: true,
            apiURL: URL(string: "https://api.github.com/repos/bluemeat0724/voxinput/releases?fixture=ok")!,
            session: session
        )
        guard case .upToDate(let latest) = upToDate, latest?.version == SemanticVersion("0.6.0") else {
            throw AudioInputError("Update check fixture did not report v0.6.0 as up to date.")
        }

        do {
            _ = try await checkForUpdates(
                currentVersion: SemanticVersion("0.5.0"),
                includePrereleases: true,
                apiURL: URL(string: "https://api.github.com/repos/bluemeat0724/voxinput/releases?fixture=ratelimit")!,
                session: session
            )
            throw AudioInputError("Rate-limited GitHub API response should fail.")
        } catch let error as AudioInputError where error.message.contains("频率受限") {}
    }

    private static func checkChecksumAndDownloadFixtures() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UpdateFixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let expectedHash = UpdateFixtureProtocol.dmgSHA256
        let matchingRelease = UpdateRelease(
            tagName: "v0.6.0",
            name: "VoxInput v0.6.0",
            version: SemanticVersion(major: 0, minor: 6, patch: 0),
            isPrerelease: true,
            publishedAt: nil,
            releaseNotes: "notes",
            htmlURL: URL(string: "https://github.com/bluemeat0724/voxinput/releases/tag/v0.6.0")!,
            dmgName: "VoxInput-0.6.0-macOS-arm64.dmg",
            dmgURL: URL(string: "https://github.com/bluemeat0724/voxinput/releases/download/v0.6.0/VoxInput-0.6.0-macOS-arm64.dmg")!,
            dmgSize: Int64(UpdateFixtureProtocol.dmgData.count),
            checksumURL: URL(string: "https://github.com/bluemeat0724/voxinput/releases/download/v0.6.0/VoxInput-0.6.0-macOS-arm64.dmg.sha256")!,
            apiDigestSHA256: expectedHash
        )
        let resolved = try await resolveExpectedSHA256(for: matchingRelease, session: session)
        guard resolved == expectedHash else {
            throw AudioInputError("Resolved SHA-256 did not match expected fixture digest.")
        }

        let conflictingRelease = UpdateRelease(
            tagName: matchingRelease.tagName,
            name: matchingRelease.name,
            version: matchingRelease.version,
            isPrerelease: matchingRelease.isPrerelease,
            publishedAt: nil,
            releaseNotes: "",
            htmlURL: matchingRelease.htmlURL,
            dmgName: matchingRelease.dmgName,
            dmgURL: matchingRelease.dmgURL,
            dmgSize: matchingRelease.dmgSize,
            checksumURL: matchingRelease.checksumURL,
            apiDigestSHA256: String(repeating: "0", count: 64)
        )
        do {
            _ = try await resolveExpectedSHA256(for: conflictingRelease, session: session)
            throw AudioInputError("Conflicting .sha256 file and API digest must be rejected.")
        } catch let error as AudioInputError where error.message.contains("不一致") {}

        // Download progress + verify + cancellation
        let (updates, progress) = AsyncStream<(Double, Int64)>.makeStream()
        let downloaded = try await downloadDMG(for: matchingRelease, configuration: config) {
            progress.yield(($0, $1))
        }
        defer { try? FileManager.default.removeItem(at: downloaded) }
        progress.finish()
        var reported: [(Double, Int64)] = []
        for await item in updates { reported.append(item) }
        guard let last = reported.last, last.0 == 1, last.1 == UpdateFixtureProtocol.dmgData.count,
              try Data(contentsOf: downloaded) == UpdateFixtureProtocol.dmgData else {
            throw AudioInputError("Update DMG download did not report completion or preserve bytes.")
        }
        try verifySHA256(of: downloaded, expected: expectedHash)
        do {
            try verifySHA256(of: downloaded, expected: String(repeating: "f", count: 64))
            throw AudioInputError("SHA-256 verification accepted a mismatched digest.")
        } catch let error as AudioInputError where error.message.contains("校验失败") {}

        // Untrusted redirect rejection
        let redirectRelease = UpdateRelease(
            tagName: "v0.6.0",
            name: "Redirect",
            version: SemanticVersion(major: 0, minor: 6, patch: 0),
            isPrerelease: false,
            publishedAt: nil,
            releaseNotes: "",
            htmlURL: matchingRelease.htmlURL,
            dmgName: matchingRelease.dmgName,
            dmgURL: URL(string: "https://github.com/bluemeat0724/voxinput/releases/download/v0.6.0/redirect-bad.dmg")!,
            dmgSize: 64,
            checksumURL: nil,
            apiDigestSHA256: expectedHash
        )
        do {
            let file = try await downloadDMG(for: redirectRelease, configuration: config) { _, _ in }
            try? FileManager.default.removeItem(at: file)
            throw AudioInputError("Untrusted download redirect must be rejected.")
        } catch let error as AudioInputError where error.message.contains("不受信任") {}

        // Cancellation cleanup
        let cancelRelease = UpdateRelease(
            tagName: "v0.6.0",
            name: "Cancel",
            version: SemanticVersion(major: 0, minor: 6, patch: 0),
            isPrerelease: false,
            publishedAt: nil,
            releaseNotes: "",
            htmlURL: matchingRelease.htmlURL,
            dmgName: matchingRelease.dmgName,
            dmgURL: URL(string: "https://github.com/bluemeat0724/voxinput/releases/download/v0.6.0/cancel.dmg")!,
            dmgSize: Int64(UpdateFixtureProtocol.dmgData.count),
            checksumURL: nil,
            apiDigestSHA256: expectedHash
        )
        let (inFlight, started) = AsyncStream<Double>.makeStream()
        let pending = Task {
            try await downloadDMG(for: cancelRelease, configuration: config) { fraction, _ in
                started.yield(fraction)
            }
        }
        var first = inFlight.makeAsyncIterator()
        _ = await first.next()
        pending.cancel()
        started.finish()
        switch await pending.result {
        case .failure(let error as URLError) where error.code == .cancelled:
            break
        case .failure(is CancellationError):
            break
        case .success(let file):
            try? FileManager.default.removeItem(at: file)
            throw AudioInputError("Cancelled update download must not succeed.")
        case .failure(let error):
            throw error
        }
    }

    private final class UpdateFixtureProtocol: URLProtocol, @unchecked Sendable {
        static let dmgData = Data((0..<(1_048_576 + 512)).map { UInt8(truncatingIfNeeded: $0 &* 17) })
        static let dmgSHA256 = SHA256.hash(data: dmgData).map { String(format: "%02x", $0) }.joined()

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url else { return }
            if url.query == "fixture=ratelimit" {
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 403,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["X-RateLimit-Remaining": "0"]
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data("{}".utf8))
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            if url.query == "fixture=ok" {
                let json = """
                [
                  {
                    "tag_name": "v0.6.0",
                    "name": "VoxInput v0.6.0",
                    "draft": false,
                    "prerelease": true,
                    "html_url": "https://github.com/bluemeat0724/voxinput/releases/tag/v0.6.0",
                    "body": "fixture release notes",
                    "assets": [
                      {
                        "name": "VoxInput-0.6.0-macOS-arm64.dmg",
                        "browser_download_url": "https://github.com/bluemeat0724/voxinput/releases/download/v0.6.0/VoxInput-0.6.0-macOS-arm64.dmg",
                        "size": \(Self.dmgData.count),
                        "digest": "sha256:\(Self.dmgSHA256)"
                      },
                      {
                        "name": "VoxInput-0.6.0-macOS-arm64.dmg.sha256",
                        "browser_download_url": "https://github.com/bluemeat0724/voxinput/releases/download/v0.6.0/VoxInput-0.6.0-macOS-arm64.dmg.sha256",
                        "size": 97
                      }
                    ]
                  }
                ]
                """
                let payload = Data(json.utf8)
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: payload)
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            if url.lastPathComponent.hasSuffix(".sha256") {
                let payload = Data("\(Self.dmgSHA256)  VoxInput-0.6.0-macOS-arm64.dmg\n".utf8)
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: payload)
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            if url.lastPathComponent == "redirect-bad.dmg" {
                let target = URL(string: "http://evil.example/malicious.dmg")!
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 302,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Location": target.absoluteString]
                )!
                client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
                return
            }
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": String(Self.dmgData.count)]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if url.lastPathComponent == "cancel.dmg" {
                client?.urlProtocol(self, didLoad: Self.dmgData.prefix(Self.dmgData.count / 4))
                return
            }
            let chunks = 8
            let chunkSize = Self.dmgData.count / chunks
            for index in 0..<chunks {
                let start = index * chunkSize
                let end = index == chunks - 1 ? Self.dmgData.count : start + chunkSize
                client?.urlProtocol(self, didLoad: Self.dmgData[start..<end])
            }
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }
}

extension AppInstaller {
    static func selfCheck() throws {
        try checkInstallCapabilities()
        try checkBundleValidation()
        try checkManualDMGSave()
        try checkSwapHelperScript()
    }

    private static func checkInstallCapabilities() throws {
        let manager = FileManager.default
        let tempRoot = manager.temporaryDirectory.appendingPathComponent("voxinput-cap-check-\(UUID().uuidString)")
        try manager.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: tempRoot) }

        let writableApp = tempRoot.appendingPathComponent("VoxInput.app", isDirectory: true)
        try manager.createDirectory(at: writableApp, withIntermediateDirectories: true)

        let devInfo = AppInfo(
            appName: "VoxInput 开发版",
            shortVersion: "0.5.0",
            semanticVersion: SemanticVersion("0.5.0"),
            buildVersion: "5",
            bundleIdentifier: "local.audio-input.phase1-check",
            bundleURL: writableApp,
            isAppBundle: true,
            channel: .development,
            architecture: AppInfo.currentArchitecture,
            osVersionDescription: "macOS 15.0"
        )
        guard !evaluateCapability(for: devInfo).supportsAutomaticInstall else {
            throw AudioInputError("Development build must not allow automatic in-place overwrite.")
        }

        let volumeInfo = AppInfo(
            appName: "VoxInput",
            shortVersion: "0.5.0",
            semanticVersion: SemanticVersion("0.5.0"),
            buildVersion: "5",
            bundleIdentifier: AppUpdateClient.productionBundleIdentifier,
            bundleURL: URL(fileURLWithPath: "/Volumes/VoxInput 0.5.0/VoxInput.app"),
            isAppBundle: true,
            channel: .release,
            architecture: AppInfo.currentArchitecture,
            osVersionDescription: "macOS 15.0"
        )
        guard !evaluateCapability(for: volumeInfo).supportsAutomaticInstall else {
            throw AudioInputError("Mounted /Volumes app must fall back to manual DMG.")
        }

        let translocatedInfo = AppInfo(
            appName: "VoxInput",
            shortVersion: "0.5.0",
            semanticVersion: SemanticVersion("0.5.0"),
            buildVersion: "5",
            bundleIdentifier: AppUpdateClient.productionBundleIdentifier,
            bundleURL: URL(fileURLWithPath: "/private/var/folders/xx/AppTranslocation/1234/d/VoxInput.app"),
            isAppBundle: true,
            channel: .release,
            architecture: AppInfo.currentArchitecture,
            osVersionDescription: "macOS 15.0"
        )
        guard !evaluateCapability(for: translocatedInfo).supportsAutomaticInstall else {
            throw AudioInputError("App Translocation bundle must fall back to manual DMG.")
        }

        let releaseInfo = AppInfo(
            appName: "VoxInput",
            shortVersion: "0.5.0",
            semanticVersion: SemanticVersion("0.5.0"),
            buildVersion: "5",
            bundleIdentifier: AppUpdateClient.productionBundleIdentifier,
            bundleURL: writableApp,
            isAppBundle: true,
            channel: .release,
            architecture: AppInfo.currentArchitecture,
            osVersionDescription: "macOS 15.0"
        )
        guard evaluateCapability(for: releaseInfo) == .automatic(targetApp: writableApp.standardizedFileURL) else {
            throw AudioInputError("Writable release bundle should support automatic install.")
        }
    }

    private static func checkBundleValidation() throws {
        let manager = FileManager.default
        let tempRoot = manager.temporaryDirectory.appendingPathComponent("voxinput-bundle-check-\(UUID().uuidString)")
        try manager.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: tempRoot) }

        func makeFakeApp(name: String, bundleID: String, version: String, executable: Bool) throws -> URL {
            let app = tempRoot.appendingPathComponent(name, isDirectory: true)
            let macOS = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
            try manager.createDirectory(at: macOS, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "CFBundleIdentifier": bundleID,
                "CFBundleExecutable": expectedExecutableName,
                "CFBundleShortVersionString": version,
                "CFBundleVersion": "6",
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
            let bin = macOS.appendingPathComponent(expectedExecutableName)
            try Data("#!/bin/sh\n".utf8).write(to: bin)
            try manager.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: bin.path)
            return app
        }

        let valid = try makeFakeApp(name: "Valid.app", bundleID: "local.audio-input", version: "0.6.0", executable: true)
        try validateAppBundle(at: valid, expectedVersion: SemanticVersion(major: 0, minor: 6, patch: 0), verifyCodeSignature: false)

        let symlink = tempRoot.appendingPathComponent("Link.app")
        try manager.createSymbolicLink(at: symlink, withDestinationURL: valid)
        do {
            try validateAppBundle(at: symlink, expectedVersion: SemanticVersion(major: 0, minor: 6, patch: 0), verifyCodeSignature: false)
            throw AudioInputError("Symlinked .app bundle must be rejected.")
        } catch is AudioInputError {}

        let wrongID = try makeFakeApp(name: "WrongID.app", bundleID: "com.other.app", version: "0.6.0", executable: true)
        do {
            try validateAppBundle(at: wrongID, expectedVersion: SemanticVersion(major: 0, minor: 6, patch: 0), verifyCodeSignature: false)
            throw AudioInputError("Mismatched Bundle ID must be rejected.")
        } catch is AudioInputError {}

        let wrongVersion = try makeFakeApp(name: "WrongVersion.app", bundleID: "local.audio-input", version: "0.5.0", executable: true)
        do {
            try validateAppBundle(at: wrongVersion, expectedVersion: SemanticVersion(major: 0, minor: 6, patch: 0), verifyCodeSignature: false)
            throw AudioInputError("Mismatched bundle version must be rejected.")
        } catch is AudioInputError {}

        let notExecutable = try makeFakeApp(name: "NoExec.app", bundleID: "local.audio-input", version: "0.6.0", executable: false)
        do {
            try validateAppBundle(at: notExecutable, expectedVersion: SemanticVersion(major: 0, minor: 6, patch: 0), verifyCodeSignature: false)
            throw AudioInputError("Non-executable binary must be rejected.")
        } catch is AudioInputError {}
    }

    private static func checkManualDMGSave() throws {
        let manager = FileManager.default
        let tempRoot = manager.temporaryDirectory.appendingPathComponent("voxinput-dmg-save-\(UUID().uuidString)")
        let downloads = tempRoot.appendingPathComponent("Downloads", isDirectory: true)
        try manager.createDirectory(at: downloads, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: tempRoot) }

        let content = Data("fake-dmg-v0.6.0".utf8)
        let hash = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
        let firstDownload = tempRoot.appendingPathComponent("tmp1.dmg")
        try content.write(to: firstDownload)
        let saved1 = try saveManualDMG(
            from: firstDownload,
            suggestedFileName: "VoxInput-0.6.0-macOS-arm64.dmg",
            expectedSHA256: hash,
            downloadsDirectory: downloads
        )
        guard saved1.lastPathComponent == "VoxInput-0.6.0-macOS-arm64.dmg" else {
            throw AudioInputError("Manual DMG did not save with expected filename.")
        }

        // Identical SHA-256 reuses existing file.
        let secondDownload = tempRoot.appendingPathComponent("tmp2.dmg")
        try content.write(to: secondDownload)
        let saved2 = try saveManualDMG(
            from: secondDownload,
            suggestedFileName: "VoxInput-0.6.0-macOS-arm64.dmg",
            expectedSHA256: hash,
            downloadsDirectory: downloads
        )
        guard saved2 == saved1, !manager.fileExists(atPath: secondDownload.path) else {
            throw AudioInputError("Identical existing manual DMG should be reused cleanly.")
        }

        // Different content avoids overwriting existing file.
        let otherContent = Data("different-dmg".utf8)
        let otherHash = SHA256.hash(data: otherContent).map { String(format: "%02x", $0) }.joined()
        let thirdDownload = tempRoot.appendingPathComponent("tmp3.dmg")
        try otherContent.write(to: thirdDownload)
        let saved3 = try saveManualDMG(
            from: thirdDownload,
            suggestedFileName: "VoxInput-0.6.0-macOS-arm64.dmg",
            expectedSHA256: otherHash,
            downloadsDirectory: downloads
        )
        guard saved3.lastPathComponent == "VoxInput-0.6.0-macOS-arm64-1.dmg",
              try Data(contentsOf: saved1) == content else {
            throw AudioInputError("Manual DMG save must not overwrite a different existing file.")
        }
    }

    private static func checkSwapHelperScript() throws {
        // Verify shell syntax.
        let (syntaxStatus, _, syntaxErr) = try runProcess(
            executable: "/bin/sh",
            arguments: ["-n", "-c", swapHelperScript]
        )
        guard syntaxStatus == 0 else {
            throw AudioInputError("Swap helper script syntax error: \(syntaxErr)")
        }

        let manager = FileManager.default
        let tempRoot = manager.temporaryDirectory.appendingPathComponent("voxinput-swap-check-\(UUID().uuidString)")
        try manager.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: tempRoot) }

        let target = tempRoot.appendingPathComponent("VoxInput.app", isDirectory: true)
        let stagingDir = tempRoot.appendingPathComponent(".staging", isDirectory: true)
        let staged = stagingDir.appendingPathComponent("VoxInput.app", isDirectory: true)
        let backup = stagingDir.appendingPathComponent("previous.app", isDirectory: true)
        try manager.createDirectory(at: target, withIntermediateDirectories: true)
        try manager.createDirectory(at: staged, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: target.appendingPathComponent("marker.txt"))
        try Data("new".utf8).write(to: staged.appendingPathComponent("marker.txt"))

        let (swapStatus, _, swapErr) = try runProcess(
            executable: "/bin/sh",
            arguments: ["-c", swapHelperScript, "voxinput-updater", "0", target.path, staged.path, stagingDir.path, backup.path, "0"]
        )
        guard swapStatus == 0,
              try Data(contentsOf: target.appendingPathComponent("marker.txt")) == Data("new".utf8),
              !manager.fileExists(atPath: stagingDir.path) else {
            throw AudioInputError("Swap helper script failed to replace bundle cleanly: \(swapErr)")
        }

        // Simulate a failed open without launching anything on the desktop.
        let failedOpen = swapHelperScript.replacingOccurrences(of: #"/usr/bin/open "$target""#, with: "false")
        guard failedOpen != swapHelperScript else { throw AudioInputError("Missing relaunch command in swap fixture.") }
        for restore in [true, false] {
            try manager.createDirectory(at: staged, withIntermediateDirectories: true)
            let script = restore ? failedOpen : failedOpen.replacingOccurrences(of: #"/bin/mv "$backup" "$target""#, with: "false")
            let (status, _, _) = try runProcess(
                executable: "/bin/sh",
                arguments: ["-c", script, "voxinput-updater", "0", target.path, staged.path, stagingDir.path, backup.path, "1"]
            )
            let previous = restore ? target : backup
            guard status != 0, try Data(contentsOf: previous.appendingPathComponent("marker.txt")) == Data("new".utf8) else {
                throw AudioInputError("Relaunch or rollback failure lost the previous bundle.")
            }
            if !restore { try manager.moveItem(at: backup, to: target) }
        }

        // Missing staged directory must fail without deleting target.
        let failedStaging = tempRoot.appendingPathComponent(".staging-missing", isDirectory: true)
        try manager.createDirectory(at: failedStaging, withIntermediateDirectories: true)
        let (failStatus, _, _) = try runProcess(
            executable: "/bin/sh",
            arguments: [
                "-c", swapHelperScript, "voxinput-updater", "0",
                target.path,
                failedStaging.appendingPathComponent("VoxInput.app").path,
                failedStaging.path,
                failedStaging.appendingPathComponent("previous.app").path,
                "0",
            ]
        )
        guard failStatus != 0,
              try Data(contentsOf: target.appendingPathComponent("marker.txt")) == Data("new".utf8) else {
            throw AudioInputError("Swap helper script must preserve target when staged bundle is missing.")
        }
    }
}

import AppKit

@MainActor
final class AboutSettingsView: NSStackView {
    private enum UpdateState {
        case idle
        case checking
        case upToDate(latest: UpdateRelease?, checkedAt: Date)
        case available(UpdateRelease)
        case downloading(UpdateRelease, fraction: Double, bytes: Int64, bytesPerSecond: Int64)
        case verifying(UpdateRelease)
        case preparing(UpdateRelease)
        case manualDMGReady(UpdateRelease, dmgURL: URL)
        case failed(InterfaceText, release: UpdateRelease?)
    }

    private let appInfo: AppInfo
    private let capability: InstallCapability
    private let preferences: UserDefaults
    private let onPrepareTerminateForUpdate: () -> Bool

    private let copyInfoButton = NSButton(localizedTitle: "复制版本信息", target: nil, action: nil)
    private let openReleasesButton = NSButton(localizedTitle: "GitHub 发布页", target: nil, action: nil)
    private let copyFeedbackLabel = NSTextField(labelWithString: "")

    private let includePrereleases = NSButton(localizedCheckbox: "包含预发行版（Pre-release）", target: nil, action: nil)
    private let updateStatusLabel = NSTextField(wrappingLabelWithString: "")
    private let capabilityNoteLabel = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let primaryActionButton = NSButton(localizedTitle: "检查更新", target: nil, action: nil)
    private let recheckButton = NSButton(localizedTitle: "重新检查", target: nil, action: nil)
    private let viewReleaseButton = NSButton(localizedTitle: "在浏览器中查看", target: nil, action: nil)
    private let releaseNotesTitle = NSTextField(localizedLabel: "更新说明")
    private let releaseNotesScroll = NSScrollView()
    private let releaseNotesView = NSTextView()

    private var state: UpdateState = .idle
    private var editable = true
    private var activeTask: Task<Void, Never>?
    private var activeTaskID: UUID?
    private var copyFeedbackTask: Task<Void, Never>?

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    init(appInfo: AppInfo = .current(),
         capability: InstallCapability? = nil,
         preferences: UserDefaults,
         onPrepareTerminateForUpdate: @escaping () -> Bool) {
        self.appInfo = appInfo
        self.capability = capability ?? AppInstaller.evaluateCapability(for: appInfo)
        self.preferences = preferences
        self.onPrepareTerminateForUpdate = onPrepareTerminateForUpdate
        super.init(frame: .zero)

        orientation = .vertical
        alignment = .leading
        spacing = 12

        // Header: icon + app title + version + architecture/OS
        let iconView = NSImageView()
        iconView.image = Self.resolveAppIcon()
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setAccessibilityElement(false)

        let titleLabel = NSTextField(localizedLabel: appInfo.displayName)
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.isSelectable = true

        let versionLabel = NSTextField(localizedLabel: appInfo.subtitleText)
        versionLabel.textColor = .secondaryLabelColor
        versionLabel.isSelectable = true
        versionLabel.setLocalizedAccessibilityLabel("当前版本，\(appInfo.subtitleText)")

        let systemLabel = NSTextField(labelWithString: "\(appInfo.osVersionDescription) · \(appInfo.architecture)")
        systemLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        systemLabel.textColor = .secondaryLabelColor
        systemLabel.isSelectable = true

        let identityText = NSStackView(views: [titleLabel, versionLabel, systemLabel])
        identityText.orientation = .vertical
        identityText.alignment = .leading
        identityText.spacing = 3

        let headerRow = NSStackView(views: [iconView, identityText])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 14

        // Compact metadata grid
        let bundleIDValue = NSTextField(localizedLabel: appInfo.bundleIdentifier.map(InterfaceText.verbatim) ?? "无")
        bundleIDValue.textColor = .secondaryLabelColor
        bundleIDValue.isSelectable = true
        bundleIDValue.usesSingleLineMode = true
        bundleIDValue.lineBreakMode = .byTruncatingMiddle

        let pathValue = NSTextField(wrappingLabelWithString: appInfo.installPathDisplay)
        pathValue.textColor = .secondaryLabelColor
        pathValue.isSelectable = true
        pathValue.lineBreakMode = .byCharWrapping
        pathValue.toolTip = appInfo.bundleURL.path
        pathValue.setLocalizedAccessibilityLabel("安装路径：\(appInfo.installPathDisplay)")

        let infoFields: [(InterfaceText, NSTextField)] = [("Bundle ID", bundleIDValue), ("安装路径", pathValue)]
        let infoGrid = NSGridView(views: infoFields.map { [NSTextField(localizedLabel: $0.0), $0.1] })
        infoGrid.sizeLabelColumn(for: infoFields.map(\.0))
        infoGrid.rowSpacing = 6
        bundleIDValue.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathValue.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // Info actions
        copyInfoButton.target = self
        copyInfoButton.action = #selector(copyVersionInfo)
        copyInfoButton.setLocalizedAccessibilityHelp("复制当前版本号、构建通道与系统环境信息到剪贴板。")
        openReleasesButton.target = self
        openReleasesButton.action = #selector(openReleasesPage)
        openReleasesButton.setLocalizedAccessibilityHelp("在浏览器中打开 VoxInput 的 GitHub 发布页。")
        copyFeedbackLabel.textColor = .secondaryLabelColor
        copyFeedbackLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        copyFeedbackLabel.isHidden = true

        let infoActionsRow = NSStackView(views: [copyInfoButton, openReleasesButton, copyFeedbackLabel])
        infoActionsRow.spacing = 8
        infoActionsRow.alignment = .centerY

        // Separator
        let separator = NSBox()
        separator.boxType = .separator

        // Update section
        let updateHeading = NSTextField(localizedLabel: "应用更新")
        updateHeading.font = .systemFont(ofSize: 13, weight: .semibold)

        let includePre = preferences.object(forKey: AppUpdateClient.includePrereleasesKey) as? Bool ?? true
        includePrereleases.state = includePre ? .on : .off
        includePrereleases.target = self
        includePrereleases.action = #selector(toggleIncludePrereleases)
        includePrereleases.setLocalizedAccessibilityHelp("开启后，检查更新时会包含 GitHub 上标记为 Pre-release 的预发行版本。")

        updateStatusLabel.textColor = .secondaryLabelColor
        updateStatusLabel.isSelectable = true

        capabilityNoteLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        capabilityNoteLabel.textColor = .secondaryLabelColor
        capabilityNoteLabel.isSelectable = true
        if let reason = self.capability.manualReason {
            capabilityNoteLabel.setText(reason)
            capabilityNoteLabel.isHidden = false
        } else {
            capabilityNoteLabel.isHidden = true
        }

        progress.style = .bar
        progress.minValue = 0
        progress.maxValue = 1
        progress.isHidden = true
        progress.setLocalizedAccessibilityLabel("更新进度")

        primaryActionButton.target = self
        primaryActionButton.action = #selector(handlePrimaryAction)
        recheckButton.target = self
        recheckButton.action = #selector(checkForUpdates)
        viewReleaseButton.target = self
        viewReleaseButton.action = #selector(openCurrentReleasePage)

        let updateActionsRow = NSStackView(views: [primaryActionButton, recheckButton, viewReleaseButton])
        updateActionsRow.spacing = 8
        updateActionsRow.alignment = .centerY

        releaseNotesTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        releaseNotesTitle.textColor = .secondaryLabelColor
        releaseNotesTitle.isHidden = true

        releaseNotesScroll.documentView = releaseNotesView
        releaseNotesScroll.borderType = .bezelBorder
        releaseNotesScroll.hasVerticalScroller = true
        releaseNotesScroll.autohidesScrollers = true
        releaseNotesScroll.isHidden = true

        releaseNotesView.isEditable = false
        releaseNotesView.isSelectable = true
        releaseNotesView.isRichText = false
        releaseNotesView.autoresizingMask = [.width]
        releaseNotesView.isVerticallyResizable = true
        releaseNotesView.textContainer?.widthTracksTextView = true
        releaseNotesView.textContainerInset = NSSize(width: 6, height: 6)
        releaseNotesView.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        releaseNotesView.setLocalizedAccessibilityLabel("版本更新说明")

        let views: [NSView] = [
            headerRow,
            infoGrid,
            infoActionsRow,
            separator,
            updateHeading,
            includePrereleases,
            updateStatusLabel,
            capabilityNoteLabel,
            progress,
            updateActionsRow,
            releaseNotesTitle,
            releaseNotesScroll,
        ]
        for view in views { addArrangedSubview(view) }
        setCustomSpacing(16, after: infoActionsRow)
        setCustomSpacing(16, after: separator)
        setCustomSpacing(6, after: releaseNotesTitle)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 56),
            iconView.heightAnchor.constraint(equalToConstant: 56),
            headerRow.widthAnchor.constraint(equalTo: widthAnchor),
            infoGrid.widthAnchor.constraint(equalTo: widthAnchor),
            separator.widthAnchor.constraint(equalTo: widthAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
            updateStatusLabel.widthAnchor.constraint(equalTo: widthAnchor),
            capabilityNoteLabel.widthAnchor.constraint(equalTo: widthAnchor),
            progress.widthAnchor.constraint(equalTo: widthAnchor),
            releaseNotesScroll.widthAnchor.constraint(equalTo: widthAnchor),
            releaseNotesScroll.heightAnchor.constraint(equalToConstant: 112),
        ])

        refreshUI()
    }

    required init?(coder: NSCoder) { fatalError("AboutSettingsView is initialized in code.") }

    func update(editable: Bool) {
        self.editable = editable
        refreshUI()
    }

    private static func resolveAppIcon() -> NSImage? {
        if let appIcon = NSApp?.applicationIconImage, appIcon.isValid {
            return appIcon
        }
        if let url = Bundle.main.url(forResource: "VoxInput", withExtension: "icns"),
           let image = NSImage(contentsOf: url), image.isValid {
            return image
        }
        return NSImage(systemSymbolName: "waveform.circle", accessibilityDescription: nil)
    }

    private var currentRelease: UpdateRelease? {
        switch state {
        case .available(let release),
             .downloading(let release, _, _, _),
             .verifying(let release),
             .preparing(let release),
             .manualDMGReady(let release, _):
            return release
        case .upToDate(let latest, _):
            return latest
        case .failed(_, let release):
            return release
        case .idle, .checking:
            return nil
        }
    }

    private var isBusy: Bool {
        switch state {
        case .checking, .downloading, .verifying, .preparing:
            return true
        case .idle, .upToDate, .available, .manualDMGReady, .failed:
            return false
        }
    }

    @objc private func copyVersionInfo() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(appInfo.diagnosticsSummary, forType: .string) else {
            copyFeedbackLabel.setText("复制失败")
            copyFeedbackLabel.isHidden = false
            return
        }
        copyFeedbackLabel.setText("已复制")
        copyFeedbackLabel.isHidden = false
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.copyFeedbackLabel.isHidden = true
        }
    }

    @objc private func openReleasesPage() {
        NSWorkspace.shared.open(AppUpdateClient.releasesPageURL)
    }

    @objc private func openCurrentReleasePage() {
        let url = currentRelease?.htmlURL ?? AppUpdateClient.releasesPageURL
        NSWorkspace.shared.open(url)
    }

    @objc private func toggleIncludePrereleases() {
        preferences.set(includePrereleases.state == .on, forKey: AppUpdateClient.includePrereleasesKey)
        state = .idle
        refreshUI()
    }

    @objc private func handlePrimaryAction() {
        switch state {
        case .idle, .upToDate:
            checkForUpdates()
        case .checking, .downloading:
            cancelActiveTask()
        case .available(let release):
            startUpdate(for: release)
        case .manualDMGReady(let release, let dmgURL):
            if FileManager.default.fileExists(atPath: dmgURL.path) {
                if !AppInstaller.openManualDMG(at: dmgURL) {
                    state = .failed("无法打开更新镜像，请在「下载」文件夹中手动打开 \(dmgURL.lastPathComponent)。", release: release)
                    refreshUI()
                }
            } else {
                startUpdate(for: release)
            }
        case .failed(_, let release):
            if let release {
                startUpdate(for: release)
            } else {
                checkForUpdates()
            }
        case .verifying, .preparing:
            break
        }
    }

    @objc private func checkForUpdates() {
        guard !isBusy else { return }
        let taskID = UUID()
        activeTaskID = taskID
        let includePre = includePrereleases.state == .on
        let currentVersion = appInfo.semanticVersion
        state = .checking
        refreshUI()

        activeTask = Task { [weak self] in
            do {
                let result = try await AppUpdateClient.checkForUpdates(
                    currentVersion: currentVersion,
                    includePrereleases: includePre,
                    userAgentVersion: self?.appInfo.shortVersion
                )
                guard let self, self.activeTaskID == taskID else { return }
                switch result {
                case .updateAvailable(let release):
                    self.state = .available(release)
                case .upToDate(let latest):
                    self.state = .upToDate(latest: latest, checkedAt: Date())
                }
            } catch is CancellationError {
                guard let self, self.activeTaskID == taskID else { return }
                self.state = .idle
            } catch {
                guard let self, self.activeTaskID == taskID else { return }
                self.state = .failed(InterfaceText(error: error), release: nil)
            }
            if let self, self.activeTaskID == taskID {
                self.activeTask = nil
                self.activeTaskID = nil
                self.refreshUI()
            }
        }
    }

    private func cancelActiveTask() {
        activeTask?.cancel()
        if case .checking = state {
            activeTaskID = nil
            activeTask = nil
            state = .idle
            refreshUI()
        }
    }

    func checkUpdateCancellation() throws {
        state = .checking
        activeTaskID = UUID()
        activeTask = Task {}
        refreshUI()
        handlePrimaryAction()
        guard case .idle = state, activeTaskID == nil, activeTask == nil,
              primaryActionButton.isEnabled, primaryActionButton.title == localized("检查更新"), progress.isHidden else {
            throw AudioInputError("Cancelling an update check must immediately allow a new check.")
        }
    }

    private func startUpdate(for release: UpdateRelease) {
        guard !isBusy else { return }
        guard editable || !capability.supportsAutomaticInstall else {
            state = .failed("请等当前听写结束后再安装更新。", release: release)
            refreshUI()
            return
        }
        guard release.hasChecksumSource else {
            state = .failed("该版本缺少 SHA-256 校验信息，无法自动验证。请点击「在浏览器中查看」手动下载。", release: release)
            refreshUI()
            return
        }

        let taskID = UUID()
        activeTaskID = taskID
        state = .downloading(release, fraction: 0, bytes: 0, bytesPerSecond: 0)
        refreshUI()

        activeTask = Task { [weak self, capability] in
            let speedTask = Task { [weak self] in
                var previousBytes: Int64 = 0
                var sampledAt = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(1))
                    guard let self, self.activeTaskID == taskID else { return }
                    guard case .downloading(let rel, let fraction, let bytes, _) = self.state else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    let elapsed = now - sampledAt
                    let delta = max(0, bytes - previousBytes)
                    let rawRate = elapsed > 0 ? Double(delta) / elapsed : 0
                    let bps = rawRate.isFinite && rawRate >= 0 && rawRate <= Double(Int64.max) ? Int64(rawRate) : 0
                    sampledAt = now
                    previousBytes = bytes
                    self.state = .downloading(rel, fraction: fraction, bytes: bytes, bytesPerSecond: bps)
                    self.refreshUI()
                }
            }
            defer { speedTask.cancel() }

            var tempDMG: URL?
            defer {
                if let tempDMG { try? FileManager.default.removeItem(at: tempDMG) }
            }

            do {
                let expectedSHA256 = try await AppUpdateClient.resolveExpectedSHA256(for: release)
                try Task.checkCancellation()

                let downloaded = try await AppUpdateClient.downloadDMG(for: release) { [weak self] fraction, bytes in
                    Task { @MainActor in
                        guard let self, self.activeTaskID == taskID else { return }
                        if case .downloading(let rel, let oldFraction, let oldBytes, let bps) = self.state {
                            self.state = .downloading(
                                rel,
                                fraction: max(oldFraction, fraction),
                                bytes: max(oldBytes, bytes),
                                bytesPerSecond: bps
                            )
                            self.refreshUI()
                        }
                    }
                }
                tempDMG = downloaded
                speedTask.cancel()
                try Task.checkCancellation()

                guard let self, self.activeTaskID == taskID else { return }
                self.state = .verifying(release)
                self.refreshUI()

                try await Task.detached(priority: .userInitiated) {
                    try AppUpdateClient.verifySHA256(of: downloaded, expected: expectedSHA256)
                }.value
                try Task.checkCancellation()

                switch capability {
                case .manualDMG:
                    let savedDMG = try await Task.detached(priority: .userInitiated) {
                        try AppInstaller.saveManualDMG(
                            from: downloaded,
                            suggestedFileName: release.dmgName,
                            expectedSHA256: expectedSHA256
                        )
                    }.value
                    tempDMG = nil
                    guard self.activeTaskID == taskID else { return }
                    let opened = AppInstaller.openManualDMG(at: savedDMG)
                    self.state = .manualDMGReady(release, dmgURL: savedDMG)
                    if !opened {
                        self.state = .failed(
                            "更新镜像已保存至「下载」文件夹（\(savedDMG.lastPathComponent)），请手动打开安装。",
                            release: release
                        )
                    }

                case .automatic(let targetApp):
                    self.state = .preparing(release)
                    self.refreshUI()

                    let prepared = try await Task.detached(priority: .userInitiated) {
                        try AppInstaller.prepareAutomaticInstall(
                            dmgURL: downloaded,
                            expectedVersion: release.version,
                            targetAppURL: targetApp
                        )
                    }.value

                    if Task.isCancelled {
                        prepared.cleanup()
                        throw CancellationError()
                    }
                    guard self.activeTaskID == taskID else {
                        prepared.cleanup()
                        return
                    }

                    if !prepared.signerMatchesCurrent {
                        let confirmed = await self.confirmSignerChange(for: release)
                        guard confirmed else {
                            prepared.cleanup()
                            self.state = .available(release)
                            self.activeTask = nil
                            self.activeTaskID = nil
                            self.refreshUI()
                            return
                        }
                    }

                    guard self.onPrepareTerminateForUpdate() else {
                        prepared.cleanup()
                        self.state = .failed("当前正在听写或写入，请等待完成后重试更新。", release: release)
                        self.activeTask = nil
                        self.activeTaskID = nil
                        self.refreshUI()
                        return
                    }

                    try AppInstaller.launchSwapAndRelaunch(prepared)
                    if let dmg = tempDMG {
                        try? FileManager.default.removeItem(at: dmg)
                        tempDMG = nil
                    }
                    NSApp.terminate(nil)
                }
            } catch is CancellationError {
                guard let self, self.activeTaskID == taskID else { return }
                self.state = .failed("已取消下载。", release: release)
            } catch let error as URLError where error.code == .cancelled {
                guard let self, self.activeTaskID == taskID else { return }
                self.state = .failed("已取消下载。", release: release)
            } catch {
                guard let self, self.activeTaskID == taskID else { return }
                self.state = .failed(InterfaceText(error: error), release: release)
            }

            if let self, self.activeTaskID == taskID {
                self.activeTask = nil
                self.activeTaskID = nil
                self.refreshUI()
            }
        }
    }

    private func confirmSignerChange(for release: UpdateRelease) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = localized("新版应用的签名证书与当前版本不同")
        alert.informativeText = localized("VoxInput \(release.version) 已通过 SHA-256 与代码签名验证，但签名证书与当前安装的版本不一致。继续安装并重启后，可能需要在「系统设置 → 隐私与安全」重新确认麦克风、辅助功能或输入监控权限。")
        alert.addButton(withTitle: localized("继续安装并重启"))
        alert.addButton(withTitle: localized("取消"))
        if let window {
            let response = await alert.beginSheetModal(for: window)
            return response == .alertFirstButtonReturn
        }
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func refreshUI() {
        includePrereleases.isEnabled = !isBusy
        primaryActionButton.toolTip = nil

        switch state {
        case .idle:
            if let version = appInfo.shortVersion {
                updateStatusLabel.stringValue = localized("当前版本 \(version)。点击「检查更新」查看 GitHub 最新版本。")
            } else {
                updateStatusLabel.stringValue = localized("当前为未打包构建。点击「检查更新」查看 GitHub 最新版本。")
            }
            progress.isHidden = true
            progress.stopAnimation(nil)
            primaryActionButton.title = localized("检查更新")
            primaryActionButton.isEnabled = true
            recheckButton.isHidden = true
            viewReleaseButton.isHidden = true

        case .checking:
            updateStatusLabel.stringValue = localized("正在向 GitHub 检查更新…")
            progress.isHidden = false
            progress.isIndeterminate = true
            progress.startAnimation(nil)
            primaryActionButton.title = localized("取消检查")
            primaryActionButton.isEnabled = true
            recheckButton.isHidden = true
            viewReleaseButton.isHidden = true

        case .upToDate(let latest, let checkedAt):
            let time = Self.timeFormatter.string(from: checkedAt)
            if let latest {
                updateStatusLabel.stringValue = localized("当前已是最新版本（最新为 \(latest.tagName) · 上次检查 \(time)）。")
            } else if includePrereleases.state == .off {
                updateStatusLabel.stringValue = localized("未找到可用的正式发行版（上次检查 \(time)）。若需获取预发行版，请勾选「包含预发行版」。")
            } else {
                updateStatusLabel.stringValue = localized("未找到可用的更新版本（上次检查 \(time)）。")
            }
            progress.isHidden = true
            progress.stopAnimation(nil)
            primaryActionButton.title = localized("检查更新")
            primaryActionButton.isEnabled = true
            recheckButton.isHidden = true
            viewReleaseButton.isHidden = latest == nil

        case .available(let release):
            let tag = release.isPrerelease ? localized("\(release.tagName)（预发行版）") : release.tagName
            let sizeText = release.dmgSize > 0
                ? localized(" · 约 \(ByteCountFormatter.string(fromByteCount: release.dmgSize, countStyle: .file))")
                : ""
            updateStatusLabel.stringValue = localized("发现新版本 \(tag)\(sizeText)。")
            progress.isHidden = true
            progress.stopAnimation(nil)
            primaryActionButton.title = localized(capability.supportsAutomaticInstall ? "下载并安装更新" : "下载更新 DMG")
            primaryActionButton.isEnabled = editable || !capability.supportsAutomaticInstall
            primaryActionButton.toolTip = primaryActionButton.isEnabled ? nil : localized("请等待当前听写完成后再安装更新。")
            recheckButton.isHidden = false
            recheckButton.isEnabled = true
            viewReleaseButton.isHidden = false

        case .downloading(let release, let fraction, _, let bps):
            let percent = Int((fraction * 100).rounded())
            if bps > 0 {
                let rate = ByteCountFormatter.string(fromByteCount: bps, countStyle: .decimal)
                updateStatusLabel.stringValue = localized("正在下载 VoxInput \(release.version)… \(percent)% · \(rate)/s")
            } else {
                updateStatusLabel.stringValue = localized("正在下载 VoxInput \(release.version)… \(percent)%")
            }
            progress.isHidden = false
            progress.isIndeterminate = false
            progress.stopAnimation(nil)
            progress.doubleValue = fraction
            primaryActionButton.title = localized("取消下载")
            primaryActionButton.isEnabled = true
            recheckButton.isHidden = true
            viewReleaseButton.isHidden = false

        case .verifying(let release):
            updateStatusLabel.stringValue = localized("正在校验 VoxInput \(release.version) 的 SHA-256…")
            progress.isHidden = false
            progress.isIndeterminate = true
            progress.startAnimation(nil)
            primaryActionButton.title = localized("正在校验…")
            primaryActionButton.isEnabled = false
            recheckButton.isHidden = true
            viewReleaseButton.isHidden = false

        case .preparing(let release):
            updateStatusLabel.stringValue = localized("正在验证签名并准备替换 VoxInput \(release.version)…")
            progress.isHidden = false
            progress.isIndeterminate = true
            progress.startAnimation(nil)
            primaryActionButton.title = localized("正在准备安装…")
            primaryActionButton.isEnabled = false
            recheckButton.isHidden = true
            viewReleaseButton.isHidden = false

        case .manualDMGReady(let release, let dmgURL):
            updateStatusLabel.stringValue = localized("已校验并打开 \(dmgURL.lastPathComponent)。请先退出 VoxInput，再将 VoxInput.app 拖入「应用程序」替换旧版。")
            progress.isHidden = true
            progress.stopAnimation(nil)
            primaryActionButton.title = localized("打开更新 DMG")
            primaryActionButton.isEnabled = true
            recheckButton.isHidden = false
            recheckButton.isEnabled = true
            viewReleaseButton.isHidden = false
            _ = release

        case .failed(let message, let release):
            updateStatusLabel.stringValue = message.string
            progress.isHidden = true
            progress.stopAnimation(nil)
            if release != nil {
                primaryActionButton.title = localized(capability.supportsAutomaticInstall ? "重试更新" : "重试下载")
                primaryActionButton.isEnabled = editable || !capability.supportsAutomaticInstall
                recheckButton.isHidden = false
                recheckButton.isEnabled = true
                viewReleaseButton.isHidden = false
            } else {
                primaryActionButton.title = localized("重试检查")
                primaryActionButton.isEnabled = true
                recheckButton.isHidden = true
                viewReleaseButton.isHidden = true
            }
        }

        if let release = currentRelease, !release.releaseNotes.isEmpty {
            if releaseNotesView.string != release.releaseNotes {
                releaseNotesView.string = release.releaseNotes
            }
            releaseNotesTitle.isHidden = false
            releaseNotesScroll.isHidden = false
        } else {
            releaseNotesTitle.isHidden = true
            releaseNotesScroll.isHidden = true
        }
    }
}

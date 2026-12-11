import AppKit
import SwiftUI
import Theme
import ToolService
import UniformTypeIdentifiers

@MainActor
private enum LaunchAtLoginStatusCache {
    static var latest: LaunchAtLoginStatus?
}

struct GeneralSettingsView: View {
    @Bindable var app: AppModel
    @State private var loginStatus: LaunchAtLoginStatus = LaunchAtLoginStatusCache.latest ?? .enabled
    @State private var loginRefreshTask: Task<Void, Never>?
    @State private var pendingImportPreview: ConfigurationImportPreview?
    @State private var importMode: ConfigurationImportMode = .replace
    @State private var backupErrorTitle = ""
    @State private var backupErrorMessage = ""
    @State private var showingBackupError = false

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.general.title)
        } content: {
            ScrollViewReader { proxy in
                SettingsForm {
                    Section(NSLocalizedString("启动", comment: "")) {
                        Toggle(NSLocalizedString("显示菜单栏图标", comment: ""), isOn: $app.preferences.showMenuBarIcon)
                        Toggle(NSLocalizedString("在 Dock 栏显示", comment: ""), isOn: $app.preferences.showDockIcon)
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(isOn: Binding(
                                get: { loginStatus == .enabled },
                                set: { on in
                                    do { try ToolService.setLaunchAtLogin(on) }
                                    catch { app.settingsToast.showError(error.localizedDescription) }
                                    loginStatus = ToolService.launchAtLoginStatus
                                }
                            )) {
                                SettingsRowLabel(
                                    title: NSLocalizedString("登录时启动", comment: ""),
                                    subtitle: loginStatusSubtitle?.text,
                                    subtitleColor: loginStatusSubtitle?.color ?? .kTextSubtlest
                                )
                            }
                            if showsLoginItemSettingsButton {
                                SettingsButton(NSLocalizedString("打开登录项设置…", comment: "")) {
                                    ToolService.openLoginItemSettings()
                                }
                            }
                        }
                        .settingsHighlightTarget("general-launch", router: app.settingsRouter)
                    }

                    Section(NSLocalizedString("外观", comment: "")) {
                        LabeledContent(NSLocalizedString("应用主题", comment: "")) {
                            SettingsChoice(selection: $app.preferences.appearance, options: [
                                ("system", NSLocalizedString("跟随系统", comment: "")),
                                ("light", NSLocalizedString("浅色", comment: "")),
                                ("dark", NSLocalizedString("深色", comment: ""))
                            ]).fixedSize()
                        }
                        .settingsHighlightTarget("general-appearance", router: app.settingsRouter)

                        LabeledContent(NSLocalizedString("品牌色", comment: "")) {
                            BrandColorPicker(selection: $app.brandColor)
                        }
                        if SurfaceCompatibility.supportsLiquidGlass {
                            Toggle(NSLocalizedString("液态玻璃", comment: ""), isOn: $app.preferences.liquidGlass)
                        }
                        LauncherWindowModeSetting(selection: $app.preferences.launcherWindowMode)
                            .settingsHighlightTarget("general-window-mode", router: app.settingsRouter)
                        LabeledContent {
                            SettingsChoice(selection: $app.preferences.language, options: [
                                (ApplicationLanguage.system, NSLocalizedString("跟随系统", comment: "")),
                                (ApplicationLanguage.simplifiedChinese, "简体中文"),
                                (ApplicationLanguage.traditionalChinese, "繁體中文"),
                                (ApplicationLanguage.english, "English"),
                                (ApplicationLanguage.japanese, "日本語"),
                                (ApplicationLanguage.korean, "한국어"),
                                (ApplicationLanguage.spanish, "Español"),
                                (ApplicationLanguage.french, "Français"),
                                (ApplicationLanguage.portuguese, "Português")
                            ]).fixedSize()
                        } label: {
                            SettingsRowLabel(
                                title: NSLocalizedString("应用语言", comment: ""),
                                subtitle: app.preferences.language != app.launchLanguage
                                    ? NSLocalizedString("已保存，下次启动生效。", comment: "")
                                    : nil
                            )
                        }
                        .settingsHighlightTarget("general-language", router: app.settingsRouter)
                    }

                    Section(NSLocalizedString("配置备份", comment: "")) {
                        LabeledContent {
                            HStack(spacing: 8) {
                                SettingsButton(NSLocalizedString("导出配置", comment: "")) {
                                    exportConfiguration()
                                }
                                .accessibilityIdentifier("general-export-configuration")
                                SettingsButton(NSLocalizedString("导入配置", comment: "")) {
                                    beginImportConfiguration()
                                }
                                .accessibilityIdentifier("general-import-configuration")
                            }
                        } label: {
                            SettingsRowLabel(
                                title: NSLocalizedString("导出与导入配置", comment: ""),
                                subtitle: NSLocalizedString("备份外观、快捷键、指令、快速链接、文本片段、窗口布局与模型元数据，不包含钥匙串中的 API Key 与本机权限书签", comment: "")
                            )
                        }
                        .settingsHighlightTarget("general-backup", router: app.settingsRouter)
                    }
                }
                .onChange(of: app.settingsRouter.highlightNonce) { _, _ in
                    if let target = app.settingsRouter.highlightTargetID {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
            }
        }
        .settingsDialog(isPresented: pendingImportPreview != nil) {
            if let preview = pendingImportPreview {
                ConfigurationImportConfirmDialog(
                    preview: preview,
                    mode: $importMode,
                    onConfirm: { confirmImportConfiguration(preview) },
                    close: { pendingImportPreview = nil }
                )
            }
        }
        .appDialog(
            backupErrorTitle,
            isPresented: $showingBackupError,
            message: backupErrorMessage,
            buttons: [NSLocalizedString("好", comment: "")]
        ) { _ in }
        .onAppear { refreshLoginStatus() }
        .onDisappear { loginRefreshTask?.cancel(); loginRefreshTask = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLoginStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refreshLoginStatus()
        }
    }

    private var loginStatusSubtitle: (text: String, color: ThemeColor)? {
        switch loginStatus {
        case .requiresApproval:
            return (NSLocalizedString("请在系统设置中允许 Asky 登录时启动。", comment: ""), .kTextSubtlest)
        case .notFound, .unknown:
            return (NSLocalizedString("无法确认登录项状态，请在系统设置中检查。", comment: ""), .kWarning)
        case .enabled, .notRegistered:
            return nil
        }
    }

    private var showsLoginItemSettingsButton: Bool {
        loginStatus == .requiresApproval || loginStatus == .notFound || loginStatus == .unknown
    }

    private func refreshLoginStatus() {
        loginRefreshTask?.cancel()
        loginRefreshTask = Task { @MainActor in
            let current = await Task.detached(priority: .userInitiated) {
                ToolService.queryLaunchAtLoginStatus()
            }.value
            guard !Task.isCancelled else { return }
            LaunchAtLoginStatusCache.latest = current
            loginStatus = current
        }
    }

    private func exportConfiguration() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = ConfigurationBackupCodec.defaultExportFileName()
        panel.title = NSLocalizedString("导出配置", comment: "")
        panel.message = NSLocalizedString("导出内容不含钥匙串中的 API Key 及本机权限书签", comment: "")

        let handleURL: (URL) -> Void = { url in
            do {
                let data = try ConfigurationBackupService.exportData(from: app)
                try data.write(to: url, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                app.settingsToast.showSuccess(NSLocalizedString("配置已导出", comment: ""))
            } catch {
                presentBackupError(
                    title: NSLocalizedString("导出配置失败", comment: ""),
                    message: error.localizedDescription
                )
            }
        }

        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window) { response in
                guard response == .OK, let url = panel.url else { return }
                handleURL(url)
            }
        } else if panel.runModal() == .OK, let url = panel.url {
            handleURL(url)
        }
    }

    private func beginImportConfiguration() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = NSLocalizedString("导入配置", comment: "")

        let handleURL: (URL) -> Void = { url in
            do {
                let values = try url.resourceValues(forKeys: [.fileSizeKey])
                if let size = values.fileSize, size > AskyConfigurationBackup.maxImportFileBytes {
                    throw ConfigurationBackupError.fileTooLarge(
                        maxMegabytes: AskyConfigurationBackup.maxImportFileBytes / (1024 * 1024)
                    )
                }
                let data = try Data(contentsOf: url)
                let preview = try ConfigurationBackupService.previewImport(
                    from: data,
                    sourceFileName: url.lastPathComponent,
                    currentApp: app
                )
                importMode = .replace
                pendingImportPreview = preview
            } catch {
                presentBackupError(
                    title: NSLocalizedString("无法导入配置", comment: ""),
                    message: error.localizedDescription
                )
            }
        }

        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window) { response in
                guard response == .OK, let url = panel.url else { return }
                handleURL(url)
            }
        } else if panel.runModal() == .OK, let url = panel.url {
            handleURL(url)
        }
    }

    private func confirmImportConfiguration(_ preview: ConfigurationImportPreview) {
        let selectedMode = importMode
        pendingImportPreview = nil
        do {
            let result = try ConfigurationBackupService.applyImport(preview.backup, mode: selectedMode, into: app)
            if result.languageChanged {
                app.settingsToast.showSuccess(
                    NSLocalizedString("配置已导入，语言变更将在下次启动后生效", comment: ""),
                    duration: .seconds(4)
                )
            } else {
                app.settingsToast.showSuccess(NSLocalizedString("配置已导入并立即生效", comment: ""))
            }
        } catch {
            presentBackupError(
                title: NSLocalizedString("导入配置失败", comment: ""),
                message: error.localizedDescription
            )
        }
    }

    private func presentBackupError(title: String, message: String) {
        backupErrorTitle = title
        backupErrorMessage = message
        showingBackupError = true
    }
}

private struct ConfigurationImportConfirmDialog: View {
    let preview: ConfigurationImportPreview
    @Binding var mode: ConfigurationImportMode
    let onConfirm: () -> Void
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private var metadataLine: String {
        let versionPart = preview.backup.appVersion.isEmpty
            ? "v\(preview.backup.schemaVersion)"
            : "Asky \(preview.backup.appVersion) · schema v\(preview.backup.schemaVersion)"
        if preview.backup.exportedAt.timeIntervalSince1970 > 0 {
            return "\(Self.dateFormatter.string(from: preview.backup.exportedAt)) · \(versionPart)"
        }
        return versionPart
    }

    var body: some View {
        SettingsDialogScaffold(
            title: NSLocalizedString("确认导入配置", comment: ""),
            width: 480,
            primaryTitle: NSLocalizedString("确认导入", comment: ""),
            primaryAction: onConfirm,
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: close
        ) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(preview.sourceFileName)
                        .font(.system(size: SettingsMetrics.rowTitleSize, weight: .medium))
                        .foregroundStyle(ThemeColor.kText)
                        .fileNameLineLimit(1)
                    Text(metadataLine)
                        .font(.system(size: SettingsMetrics.rowSubtitleSize))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    SolidWindowPalette.cardBackground(scheme),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )

                LabeledContent(NSLocalizedString("恢复方式", comment: "")) {
                    SettingsChoice(selection: $mode, options: [
                        (ConfigurationImportMode.replace, NSLocalizedString("覆盖当前配置", comment: "")),
                        (ConfigurationImportMode.merge, NSLocalizedString("合并保留本机现有项", comment: "")),
                    ]).fixedSize()
                }
                .labeledContentStyle(SettingsLabelStyle())

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(preview.summaryItems.enumerated()), id: \.element.id) { index, item in
                            if index > 0 {
                                Rectangle()
                                    .fill(SettingsPalette.separator(scheme))
                                    .frame(height: 1)
                                    .padding(.horizontal, 12)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.system(size: SettingsMetrics.rowTitleSize, weight: .medium))
                                    .foregroundStyle(ThemeColor.kText)
                                Text(item.detail)
                                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                    .foregroundStyle(ThemeColor.kTextSubtle)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .background(
                        SolidWindowPalette.cardBackground(scheme),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }
                .frame(maxHeight: 240)

                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        mode == .replace
                            ? NSLocalizedString("确认后将替换当前配置，系统会先自动保留本地回滚快照；钥匙串中的 API Key 与本机书签权限不会被清空", comment: "")
                            : NSLocalizedString("确认后将与本机配置合并，系统会先自动保留本地回滚快照；钥匙串中的 API Key 与本机书签权限不会被清空", comment: "")
                    )
                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .fixedSize(horizontal: false, vertical: true)

                    if preview.languageWillChange {
                        Text(NSLocalizedString("检测到应用语言变更，导入后需要重启 Asky 使新语言生效", comment: ""))
                            .font(.system(size: SettingsMetrics.rowSubtitleSize))
                            .foregroundStyle(ThemeColor.kWarning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

private struct LauncherWindowModeSetting: View {
    @Binding var selection: LauncherWindowMode

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            Text(NSLocalizedString("窗口模式", comment: ""))
            Spacer(minLength: 16)
            HStack(spacing: 14) {
                LauncherWindowModeCard(mode: .compact, selected: selection == .compact) {
                    selection = .compact
                }
                LauncherWindowModeCard(mode: .expanded, selected: selection == .expanded) {
                    selection = .expanded
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct LauncherWindowModeCard: View {
    let mode: LauncherWindowMode
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var title: String {
        switch mode {
        case .compact: NSLocalizedString("简洁", comment: "")
        case .expanded: NSLocalizedString("展开", comment: "")
        }
    }

    private var borderColor: Color {
        if selected {
            return SettingsPalette.brandTint(scheme).opacity(contrast == .increased ? 1 : 0.85)
        }
        if hovered {
            return SettingsPalette.focusBorder(scheme, contrast: contrast)
        }
        return ThemeColor.kBorder.color(for: scheme)
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(assetName)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 138, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .inset(by: scheme == .light && (selected || hovered) ? -3 : 0)
                            .strokeBorder(borderColor, lineWidth: selected ? (contrast == .increased ? 2 : 1.5) : 1)
                    }
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : 0.08), radius: selected ? 6 : 3, y: 2)
                Text(title)
                    .font(.system(size: SettingsMetrics.rowTitleSize, weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? ThemeColor.kText.color(for: scheme) : ThemeColor.kTextSubtle.color(for: scheme))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("launcher-window-mode-\(mode.rawValue)")
    }

    private var assetName: String {
        switch mode {
        case .compact: scheme == .dark ? "LauncherModeCompactDark" : "LauncherModeCompactLight"
        case .expanded: scheme == .dark ? "LauncherModeExpandedDark" : "LauncherModeExpandedLight"
        }
    }
}

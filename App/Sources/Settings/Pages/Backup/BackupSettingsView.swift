import AppKit
import SwiftUI
import Theme
import UniformTypeIdentifiers

struct BackupSettingsView: View {
    @Bindable var app: AppModel
    @State private var exportSections = BackupSection.all
    @State private var backupErrorTitle = ""
    @State private var backupErrorMessage = ""
    @State private var showingBackupError = false
    @State private var pinnedExclusion: String?

    var body: some View {
        SettingsPageScaffold(tab: .backup) {
            SettingsForm {
                Section(L10n.text("导出")) {
                    HStack {
                        SettingsRowLabel(title: L10n.text("导出备份"), subtitle: L10n.text("将所选项目保存到一个 JSON 文件"))
                        Spacer()
                        SettingsButton(L10n.text("导出…"), action: exportConfiguration)
                            .disabled(exportSections.isEmpty)
                            .accessibilityIdentifier("general-export-configuration")
                    }
                    .settingsHighlightTarget("general-backup", router: app.settingsRouter)

                    VStack(alignment: .leading, spacing: 14) {
                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: 40), GridItem(.flexible())],
                            alignment: .leading,
                            spacing: 12
                        ) {
                            ForEach(BackupSection.allCases) { section in
                                BackupToggle(section: section, selection: $exportSections)
                            }
                        }
                        BackupSelectAll(selection: $exportSections, available: BackupSection.all)
                    }
                }

                Section(L10n.text("导入")) {
                    HStack {
                        SettingsRowLabel(title: L10n.text("导入备份"), subtitle: L10n.text("选择 Asky 备份文件，预览并选择要恢复的项目"))
                        Spacer()
                        BackupImportButton(app: app, title: L10n.text("选择文件…"))
                            .accessibilityIdentifier("general-import-configuration")
                    }
                }

                Section(L10n.text("不包含")) {
                    BackupExclusion(asset: "Settings-clipboard", title: "剪贴板历史",
                                    detail: "仅备份剪贴板设置，复制过的内容留在本机",
                                    pinnedTitle: $pinnedExclusion)
                    BackupExclusion(asset: "MingCute-chat_2", title: "对话历史与记忆",
                                    detail: "对话、附件、人设与记忆文件留在本机",
                                    pinnedTitle: $pinnedExclusion)
                    BackupExclusion(asset: "Settings-plugins", title: "已安装的插件",
                                    detail: "换机后需重新安装插件",
                                    pinnedTitle: $pinnedExclusion)
                    BackupExclusion(asset: "Settings-mcp", title: "MCP 授权",
                                    detail: "新设备需重新授权 MCP 客户端",
                                    pinnedTitle: $pinnedExclusion)
                    BackupExclusion(asset: "Settings-permissions", title: "系统权限",
                                    detail: "系统权限和文件夹访问授权仅在本机有效",
                                    pinnedTitle: $pinnedExclusion)
                    BackupExclusion(asset: "MingCute-lock", title: "密码与 API 密钥",
                                    detail: "备份不读取钥匙串。换机后需重新填写模型密钥",
                                    pinnedTitle: $pinnedExclusion)
                }
            }
        }
        .backupExclusionDetailTooltip()
        .appDialog(
            backupErrorTitle,
            isPresented: $showingBackupError,
            message: backupErrorMessage,
            buttons: [NSLocalizedString("好", comment: "")]
        ) { _ in }
    }

    private func exportConfiguration() {
        let selection = exportSections
        guard !selection.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = ConfigurationBackupCodec.defaultExportFileName()
        panel.title = NSLocalizedString("导出配置", comment: "")
        panel.message = NSLocalizedString("不含 API Key 与本机权限", comment: "")

        let handleURL: (URL) -> Void = { url in
            do {
                let data = try ConfigurationBackupService.exportData(from: app, sections: selection)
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

    private func presentBackupError(title: String, message: String) {
        backupErrorTitle = title
        backupErrorMessage = message
        showingBackupError = true
    }
}

struct BackupImportButton: View {
    let app: AppModel
    let title: String
    var onboarding = false
    @State private var importSections = Set<BackupSection>()
    @State private var pendingImportPreview: ConfigurationImportPreview?
    @State private var importMode: ConfigurationImportMode = .replace
    @State private var backupErrorTitle = ""
    @State private var backupErrorMessage = ""
    @State private var showingBackupError = false

    @ViewBuilder private var importButton: some View {
        if onboarding {
            Button(action: beginImportConfiguration) {
                HStack(spacing: 6) {
                    Image(mingCute: "arrow.down.to.line", size: 16).accessibilityHidden(true)
                    Text(title)
                }
                .padding(.horizontal, 14)
                .frame(height: 38)
            }
            .buttonStyle(OnboardingButtonStyle())
        } else {
            SettingsButton(title, action: beginImportConfiguration)
        }
    }

    var body: some View {
        importButton
            .settingsDialog(isPresented: pendingImportPreview != nil) {
                if let preview = pendingImportPreview {
                    ConfigurationImportConfirmDialog(
                        preview: preview,
                        mode: $importMode,
                        selection: $importSections,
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
                importSections = preview.backup.availableSections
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
            let result = try ConfigurationBackupService.applyImport(preview.backup, mode: selectedMode, into: app, selection: importSections)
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

struct ConfigurationImportConfirmDialog: View {
    let preview: ConfigurationImportPreview
    @Binding var mode: ConfigurationImportMode
    @Binding var selection: Set<BackupSection>
    let onConfirm: () -> Void
    let close: () -> Void

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private var metadataLine: String {
        let versionPart = preview.backup.appVersion.isEmpty ? "" : "Asky \(preview.backup.appVersion)"
        if preview.backup.exportedAt.timeIntervalSince1970 > 0 {
            let dateText = Self.dateFormatter.string(from: preview.backup.exportedAt)
            return versionPart.isEmpty ? dateText : "\(dateText) · \(versionPart)"
        }
        return versionPart
    }

    var body: some View {
        SettingsDialogScaffold(
            title: NSLocalizedString("确认导入配置", comment: ""),
            width: 480,
            primaryTitle: NSLocalizedString("确认导入", comment: ""),
            primaryDisabled: selection.isEmpty,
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
                    if !metadataLine.isEmpty {
                        Text(metadataLine)
                            .font(.system(size: SettingsMetrics.rowSubtitleSize))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .lineLimit(1)
                    }
                }
                .settingsCardRow()
                .settingsCardSurface()

                LabeledContent(NSLocalizedString("恢复方式", comment: "")) {
                    SettingsChoice(selection: $mode, options: [
                        (ConfigurationImportMode.replace, L10n.text("覆盖所选项目")),
                        (ConfigurationImportMode.merge, NSLocalizedString("合并保留本机现有项", comment: "")),
                    ]).fixedSize()
                }
                .labeledContentStyle(SettingsLabelStyle())

                BackupSelectAll(selection: $selection, available: preview.backup.availableSections)
                SettingsDialogCard {
                    SettingsScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(preview.summaryItems.enumerated()), id: \.element.id) { index, item in
                                if index > 0 { SettingsCardDivider() }
                                BackupToggle(section: item.id, selection: $selection, detail: item.detail)
                                    .settingsCardRow()
                            }
                        }
                    }
                }
                .frame(maxHeight: 196)

                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("不会影响已保存的 API Key 与系统权限", comment: ""))
                        .font(.system(size: SettingsMetrics.rowSubtitleSize))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .fixedSize(horizontal: false, vertical: true)

                    if selection.contains(.general), preview.languageWillChange {
                        Text(NSLocalizedString("导入后需重启 Asky 使语言生效", comment: ""))
                            .font(.system(size: SettingsMetrics.rowSubtitleSize))
                            .foregroundStyle(ThemeColor.kWarning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

private struct BackupToggle: View {
    let section: BackupSection
    @Binding var selection: Set<BackupSection>
    var detail: String?

    var body: some View {
        let selected = Binding(
            get: { selection.contains(section) },
            set: { enabled in
                if enabled { selection.insert(section) } else { selection.remove(section) }
            }
        )
        Toggle(isOn: selected) {
            HStack(spacing: 8) {
                BackupTile(asset: section.tab.iconAsset)
                SettingsRowLabel(title: section.title, subtitle: detail)
                Spacer(minLength: 0)
            }
        }
        .toggleStyle(SettingsCheckboxStyle(showsLabel: true))
        .accessibilityLabel(section.title)
        .accessibilityHint(Text(detail ?? ""))
        .accessibilityIdentifier("backup-section-" + section.rawValue)
    }
}

private struct BackupSelectAll: View {
    @Binding var selection: Set<BackupSection>
    let available: Set<BackupSection>

    var body: some View {
        let all = selection == available
        let select = L10n.text("全选")
        let deselect = L10n.text("取消全选")
        let width = [select, deselect].map {
            ceil(($0 as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14)]).width) + 24
        }.max()
        SettingsButton(all ? deselect : select, minimumWidth: width) {
            selection = all ? [] : available
        }
        .accessibilityIdentifier("backup-select-all")
    }
}

private struct BackupExclusion: View {
    let asset: String
    let title: String
    let detail: String
    @Binding var pinnedTitle: String?

    var body: some View {
        HStack(spacing: SettingsMetrics.listIconSpacing) {
            BackupTile(asset: asset)
                .settingsListIcon()
            Text(L10n.text(title))
            Spacer()
            BackupInfoButton(title: L10n.text(title), detail: L10n.text(detail),
                             identifier: "backup-exclusion-info-" + asset,
                             pinnedTitle: $pinnedTitle)
        }
    }
}

/// In-window hover tip instead of an AppKit tooltip: native tooltips wait ~1.6 s before appearing
/// and their registered rects go stale inside SwiftUI's scrolling settings card.
private struct BackupInfoButton: View {
    let title: String
    let detail: String
    let identifier: String
    @Binding var pinnedTitle: String?

    @State private var hovering = false
    @State private var hoverVisible = false
    @State private var showTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isPinned: Bool { pinnedTitle == identifier }
    private var showsDetail: Bool { isPinned || hoverVisible }

    var body: some View {
        SettingsIconButton(systemImage: "info.circle") {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                pinnedTitle = isPinned ? nil : identifier
            }
        }
        .onHover { inside in
            hovering = inside
            showTask?.cancel()
            showTask = nil
            if inside {
                if let pinned = pinnedTitle, pinned != identifier {
                    pinnedTitle = nil
                }
                showTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled, hovering else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                        hoverVisible = true
                    }
                }
            } else {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.1)) {
                    hoverVisible = false
                }
            }
        }
        .onDisappear {
            showTask?.cancel()
            showTask = nil
            hoverVisible = false
        }
        .anchorPreference(key: BackupExclusionDetailTip.self, value: .bounds) { anchor in
            showsDetail ? BackupExclusionDetailTip.Tip(text: detail, icon: anchor) : nil
        }
        .accessibilityLabel(title)
        .accessibilityHint(detail)
        .accessibilityValue(isPinned ? detail : "")
        .accessibilityIdentifier(identifier)
    }
}

private struct BackupExclusionDetailTip: PreferenceKey {
    struct Tip {
        let text: String
        let icon: Anchor<CGRect>
    }

    static let defaultValue: Tip? = nil
    static func reduce(value: inout Tip?, nextValue: () -> Tip?) {
        value = nextValue() ?? value
    }
}

private extension View {
    /// Draw above the scroll view so the card's clip shape and scrolling never cut the bubble.
    func backupExclusionDetailTooltip() -> some View {
        overlayPreferenceValue(BackupExclusionDetailTip.self) { tip in
            if let tip {
                GeometryReader { geometry in
                    let icon = geometry[tip.icon]
                    if icon.midY >= SettingsPageLayout.headerHeight, icon.midY <= geometry.size.height {
                        BackupExclusionDetailBubble(text: tip.text, icon: icon, size: geometry.size)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

private struct BackupExclusionDetailBubble: View {
    let text: String
    let icon: CGRect
    let size: CGSize

    var body: some View {
        Color.clear.frame(maxWidth: 320).overlay(alignment: .topLeading) {
            TooltipBubble(text: text)
                .alignmentGuide(.leading) { hint in
                    -max(8, min(icon.midX - hint.width / 2, size.width - hint.width - 8))
                }
                .alignmentGuide(.top) { hint in
                    let above = icon.minY - hint.height - 6
                    return above >= SettingsPageLayout.headerHeight ? -above : -(icon.maxY + 6)
                }
        }
    }
}

private struct BackupTile: View {
    let asset: String

    private var tint: Color {
        switch asset {
        case "Settings-data", "Settings-mcp", "Settings-model", "MingCute-chat_2": ToolIconPalette.purple
        case "Settings-snippets": .brown
        case "Settings-terminal", "MingCute-lock": .gray
        case "Settings-windows", "Settings-sources": ToolIconPalette.teal
        case "Settings-plugins": ToolIconPalette.green
        case "Settings-systemActions", "Calculator": ToolIconPalette.orange
        case "Settings-clipboard", "Settings-hotkey": ToolIconPalette.indigo
        case "MingCute-layers": ToolIconPalette.pink
        case "Settings-advanced", "Settings-about", "Settings-keywords": .gray
        default: ToolIconPalette.blue
        }
    }

    var body: some View {
        Image(asset)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: 16, height: 16)
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .accessibilityHidden(true)
    }
}

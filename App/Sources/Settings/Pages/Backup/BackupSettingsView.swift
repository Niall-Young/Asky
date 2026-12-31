import AppKit
import DirectActions
import SwiftUI
import Theme
import UniformTypeIdentifiers

struct BackupSettingsView: View {
    @Bindable var app: AppModel
    @State private var exporting = false
    @State private var exportSections = BackupSection.exportableAll
    @State private var pinnedExclusion: String?

    var body: some View {
        ScrollViewReader { proxy in
            DSSettingsPageTemplate(tab: .backup) {
                DSFormCardBlock(heading: L10n.text("导出"), followsHero: true) {
                    BackupExportHeader(selection: $exportSections, exporting: exporting, export: exportConfiguration)
                        .settingsHighlightTarget("general-backup", router: app.settingsRouter)

                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: DSSpacing.xl), GridItem(.flexible())],
                        alignment: .leading,
                        spacing: DSSpacing.none
                    ) {
                        ForEach(BackupSection.exportable) { section in
                            BackupToggle(section: section, selection: $exportSections)
                        }
                    }
                    .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
                    .padding(.vertical, DSSpacing.accessoryGap)
                    .dsRowBoundary()
                }

                DSFormCardBlock(heading: L10n.text("导入")) {
                    BackupImportRow(app: app, raycastOnly: false)
                    BackupImportRow(app: app, raycastOnly: true)
                        .settingsHighlightTarget("backup-raycast", router: app.settingsRouter)
                }

                DSFormCardBlock(heading: L10n.text("不包含"), inset: DSSpacing.cardRowHorizontalPadding) {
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
            .environment(\.settingsScrollProxy, proxy)
        }
        .backupExclusionDetailTooltip()
    }

    private func exportConfiguration() {
        let selection = exportSections
        guard !exporting, !selection.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = ConfigurationBackupCodec.defaultExportFileName()
        panel.title = NSLocalizedString("导出配置", comment: "")
        panel.message = NSLocalizedString("不含 API Key 与本机权限", comment: "")

        panel.beginSettingsSelection { url in
            guard !exporting else { return }
            exporting = true
            let backup = ConfigurationBackupService.makeBackup(from: app)
            Task {
                defer { exporting = false }
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try ConfigurationBackupService.writeBackup(backup, to: url, sections: selection)
                    }.value
                    app.settingsToast.showSuccess(NSLocalizedString("配置已导出", comment: ""))
                } catch {
                    app.settingsToast.showError(NSLocalizedString("导出配置失败", comment: "") + " " + error.localizedDescription)
                }
            }
        }
    }

}

struct BackupImportRow: View {
    let app: AppModel
    let raycastOnly: Bool

    var body: some View {
        HStack {
            SettingsIconLabel(spacing: DSSpacing.sm) {
                if raycastOnly {
                    Image("Raycast")
                        .renderingMode(.original)
                        .resizable()
                        .frame(width: DSSizing.cellIconSize, height: DSSizing.cellIconSize)
                        .accessibilityHidden(true)
                } else {
                    SettingsSidebarIcon(tab: .settingsPages, size: DSSizing.cellIconSize)
                }
                DSLabel(raycastOnly ? L10n.text("从 Raycast 导入") : L10n.text("导入备份"))
                    .dsTextStyle(.cellTitle).settingsRowTitle()
            }
            Spacer()
            BackupImportButton(app: app, raycastOnly: raycastOnly) { begin in
                DSButton(title: L10n.text("选择文件…"), action: begin)
            }
            .accessibilityIdentifier(raycastOnly ? "backup-import-raycast" : "general-import-configuration")
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
        .frame(height: DSSizing.cellSingleHeight)
        .dsRowBoundary()
    }
}

struct RaycastPasswordDialog: View {
    let busy: Bool
    let unlock: (String) -> Void
    let close: () -> Void
    @State private var password = ""
    @FocusState private var focused: Bool
    @State private var hovered = false

    var body: some View {
        DSAlertInput(title: L10n.text("从 Raycast 导入"), primaryTitle: L10n.text("解锁"),
                     primaryDisabled: password.isEmpty, busy: busy, submit: { unlock(password) }, close: close) {
            // Keep focus for retries while the import task blocks repeat submissions.
            let title = L10n.text("导出密码")
            SecureField(title, text: $password, prompt: Text(title)).labelsHidden()
                .textFieldStyle(.plain).focused($focused).focusEffectDisabled()
                .font(Font(DSTypography.Token.control.font))
                .offset(y: DSTypography.editorOffset)
                .padding(.horizontal, DSSpacing.sm)
                .frame(maxWidth: .infinity).frame(height: DSSizing.formInputHeight)
                .fieldChrome(.settings, focused: focused, hovered: hovered)
                .onHover { hovered = $0 }
        }
        .onDisappear { password.removeAll() }
    }
}

@MainActor
final class BackupFileFilter: NSObject, NSOpenSavePanelDelegate {
    static let shared = BackupFileFilter()

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        url.hasDirectoryPath || ["json", "rayconfig"].contains(url.pathExtension.lowercased())
    }
}

struct BackupImportButton<Label: View>: View {
    let app: AppModel
    var listMaxHeight: CGFloat = ConfigurationImportConfirmDialog.defaultListMaxHeight
    var raycastOnly = false
    var reviewing: Binding<Bool>?
    var onImported: (() -> Void)?
    @State private var errorID: UUID?
    @State private var fileName = ""
    @State private var locked: PendingRaycast?
    @State private var raycast: RaycastImport?
    @State private var operation: Task<Void, Never>?
    @ViewBuilder let label: (@escaping () -> Void) -> Label
    @State private var importSections = Set<BackupSection>()
    @State private var pendingImportPreview: ConfigurationImportPreview?
    @State private var importMode: ConfigurationImportMode = .replace

    var body: some View {
        let presented = pendingImportPreview != nil || locked != nil || raycast != nil
        HStack(spacing: DSSpacing.sm) {
            // The onboarding action group is leading-aligned. Reserve progress outside the pair.
            let progress = DSActivitySlot(busy: operation != nil && !presented)
            if reviewing == nil { progress }
            label(beginImportConfiguration)
            if reviewing != nil { progress }
        }
            .onChange(of: presented) { _, value in reviewing?.wrappedValue = value }
            .dsInteractionLocked(operation != nil && locked == nil)
            .onDisappear(perform: cancelImport)
            .settingsDialog(isPresented: presented) {
                if let locked {
                    RaycastPasswordDialog(busy: operation != nil, unlock: { password in
                        process { try await locked.unlock(password) }
                    }, close: cancelImport)
                } else if let raycast {
                    let rows = BackupSection.allCases.compactMap { section -> ConfigurationBackupSummaryItem? in
                        guard raycast.readCounts[section, default: 0] > 0 else { return nil }
                        return .init(id: section, detail: raycast.summary(section))
                    }
                    // Raycast has at most four sections and no export or language metadata.
                    // Tighten the gaps on the tour so all four choices remain visible.
                    BackupReviewDialog(fileName: fileName, items: rows, raycastSections: Set(raycast.counts.keys),
                        compact: listMaxHeight < ConfigurationImportConfirmDialog.defaultListMaxHeight,
                        mode: $importMode, selection: $importSections, listMaxHeight: CGFloat(rows.count * 60),
                        applying: operation != nil,
                        onConfirm: { prepareImport { confirmRaycast(raycast, rollback: $0) } }, close: cancelImport)
                } else if let preview = pendingImportPreview {
                    ConfigurationImportConfirmDialog(
                        preview: preview,
                        mode: $importMode,
                        selection: $importSections,
                        listMaxHeight: listMaxHeight,
                        applying: operation != nil,
                        onConfirm: { prepareImport { confirmImportConfiguration(preview, rollback: $0) } },
                        close: cancelImport
                    )
                }
            }
    }

    private func beginImportConfiguration() {
        guard operation == nil, locked == nil, raycast == nil, pendingImportPreview == nil else { return }
        let panel = NSOpenPanel()
        // LaunchServices may assign a different dynamic type to an unregistered .rayconfig.
        panel.delegate = BackupFileFilter.shared
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = raycastOnly ? L10n.text("从 Raycast 导入") : L10n.text("导入配置")

        let requiresRaycast = raycastOnly
        panel.beginSettingsSelection { url in
            fileName = url.lastPathComponent
            process { try BackupImportFile.read(url, raycastOnly: requiresRaycast) }
        }
    }

    private func cancelImport() {
        operation?.cancel()
        operation = nil
        locked = nil
        raycast = nil
        pendingImportPreview = nil
        importSections = []
        fileName = ""
        if let errorID { app.settingsToast.dismiss(id: errorID) }
        errorID = nil
    }

    private func process(_ read: @escaping @Sendable () async throws -> BackupImportFile) {
        guard operation == nil else { return }
        if let errorID { app.settingsToast.dismiss(id: errorID) }
        errorID = nil
        operation = Task { @MainActor in
            defer { if !Task.isCancelled { operation = nil } }
            do {
                let result = try await Task.detached(priority: .userInitiated, operation: read).value
                guard !Task.isCancelled else { return }
                app.settingsToast.dismissNonLoading()
                switch result {
                case .native(let backup):
                    importSections = backup.availableSections
                    importMode = .replace
                    pendingImportPreview = ConfigurationBackupService.previewImport(
                        backup: backup, sourceFileName: fileName, currentApp: app)
                case .locked(let archive): locked = PendingRaycast(archive)
                case .assets(let assets):
                    locked = nil
                    guard !assets.counts.isEmpty else {
                        let read = assets.readCounts.values.reduce(0, +)
                        app.settingsToast.showError(read == 0 ? L10n.text("没有可导入的项目")
                            : L10n.format("已读取 %d 条，可导入 %d 条，跳过 %d 条", read, 0, read))
                        return
                    }
                    importMode = .merge
                    importSections = Set(assets.counts.keys).subtracting([.clipboard])
                    raycast = assets
                }
            } catch {
                guard !Task.isCancelled else { return }
                if error is ConfigurationBackupError || error is CocoaError {
                    app.settingsToast.showError(L10n.text("无法导入配置") + " " + error.localizedDescription)
                    return
                }
                let message = switch error as? RaycastArchive.Failure {
                case .shortPassword: L10n.text("密码至少需要 8 个字符")
                case .authentication: L10n.text("密码错误或文件已损坏")
                case .tooLarge: L10n.text("Raycast 文件过大")
                case .unsupportedVersion(let version): L10n.format("暂不支持 Raycast 导出版本 %d", version)
                case .invalidHeader: L10n.text("Raycast 文件头无效或缺少加密信息")
                case .headerCompression: L10n.text("无法解压 Raycast 文件头")
                case .payloadCompression: L10n.text("无法解压 Raycast 数据")
                case .invalidJSON: L10n.text("Raycast 配置的 JSON 格式无效")
                case .malformed, nil: L10n.text("无法识别 Raycast 文件格式")
                }
                if let failure = error as? RaycastArchive.Failure, failure != .authentication, failure != .shortPassword {
                    locked = nil
                }
                errorID = app.settingsToast.showError(message)
            }
        }
    }

    private func prepareImport(_ commit: @escaping @MainActor (ConfigurationBackupService.PreparedRollback?) -> Void) {
        guard operation == nil, !importSections.isEmpty else { return }
        operation = Task { @MainActor in
            let rollback = await ConfigurationBackupService.prepareRollback(from: app)
            guard !Task.isCancelled else { return }
            operation = nil
            commit(rollback)
        }
    }

    private func confirmRaycast(_ assets: RaycastImport, rollback: ConfigurationBackupService.PreparedRollback?) {
        guard raycast != nil, !importSections.isEmpty else { return }
        do {
            let result = try ConfigurationBackupService.applyRaycast(assets, mode: importMode,
                                                                      into: app, selection: importSections, preparedRollback: rollback)
            cancelImport()
            app.settingsToast.showSuccess(result.message, duration: .seconds(5))
            onImported?()
        } catch {
            app.settingsToast.showError(L10n.text("导入配置失败") + " " + error.localizedDescription)
        }
    }

    private func confirmImportConfiguration(_ preview: ConfigurationImportPreview,
                                            rollback: ConfigurationBackupService.PreparedRollback?) {
        guard pendingImportPreview != nil, !importSections.isEmpty else { return }
        let selectedMode = importMode
        pendingImportPreview = nil
        do {
            let result = try ConfigurationBackupService.applyImport(preview.backup, mode: selectedMode, into: app,
                                                                    selection: importSections, preparedRollback: rollback)
            app.cloudSync.notifyLocalChange(.snippets)
            app.cloudSync.notifyLocalChange(.settings)
            if result.languageChanged {
                app.settingsToast.showSuccess(
                    NSLocalizedString("配置已导入，语言变更将在下次启动后生效", comment: ""),
                    duration: .seconds(4)
                )
            } else {
                app.settingsToast.showSuccess(NSLocalizedString("配置已导入并立即生效", comment: ""))
            }
            onImported?()
        } catch {
            app.settingsToast.showError(NSLocalizedString("导入配置失败", comment: "") + " " + error.localizedDescription)
        }
    }

}

struct ConfigurationImportConfirmDialog: View {
    static let defaultListMaxHeight: CGFloat = 196

    let preview: ConfigurationImportPreview
    @Binding var mode: ConfigurationImportMode
    @Binding var selection: Set<BackupSection>
    var listMaxHeight: CGFloat = Self.defaultListMaxHeight
    var applying = false
    let onConfirm: () -> Void
    let close: () -> Void

    var body: some View {
        BackupReviewDialog(fileName: preview.sourceFileName, items: preview.summaryItems,
                           exportedAt: preview.backup.exportedAt, appVersion: preview.backup.appVersion,
                           languageWillChange: preview.languageWillChange,
                           mode: $mode, selection: $selection, listMaxHeight: listMaxHeight,
                           applying: applying, onConfirm: onConfirm, close: close)
    }
}

private struct BackupReviewDialog: View {
    let fileName: String
    let items: [ConfigurationBackupSummaryItem]
    var exportedAt = Date(timeIntervalSince1970: 0)
    var appVersion = ""
    var languageWillChange = false
    var raycastSections: Set<BackupSection>?
    private var raycast: Bool { raycastSections != nil }
    var compact = false
    @Binding var mode: ConfigurationImportMode
    @Binding var selection: Set<BackupSection>
    let listMaxHeight: CGFloat
    var applying = false
    let onConfirm: () -> Void
    let close: () -> Void

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private var fileSummary: some View {
        VStack(alignment: .leading, spacing: DSSpacing.cellTextGap) {
            DSLabel(fileName).dsTextStyle(.cellTitle)
                .fileNameLineLimit(1)
            if exportedAt.timeIntervalSince1970 > 0 || !appVersion.isEmpty {
                HStack(spacing: DSSpacing.md) {
                    if exportedAt.timeIntervalSince1970 > 0 {
                        DSLabel(Self.dateFormatter.string(from: exportedAt))
                        Spacer(minLength: 0)
                    }
                    if !appVersion.isEmpty {
                        DSLabel("Asky \(appVersion)")
                    }
                }
                .dsTextStyle(.cellSubtitle, color: DSColor.Text.tertiary)
                .lineLimit(1)
            }
        }
    }

    var body: some View {
        DSFormDialog(
            title: raycast ? L10n.text("从 Raycast 导入") : L10n.text("确认导入配置"),
            width: SettingsMetrics.dialogWidthCompact,
            primaryTitle: NSLocalizedString("确认导入", comment: ""),
            primaryDisabled: applying || selection.isEmpty, primaryLoading: applying,
            destructivePrimary: mode == .replace, primaryAction: onConfirm,
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: close,
            leadingLink: applying ? nil : .backupSelectAll(selection: $selection, available: raycastSections ?? Set(items.map(\.id)))
        ) {
            VStack(alignment: .leading, spacing: compact ? DSSpacing.sm : DSSpacing.md) {
                if compact {
                    fileSummary
                } else {
                    DSFormCardBlock {
                        fileSummary.padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
                            .padding(.vertical, DSSpacing.sm)
                            .frame(minHeight: DSSizing.cellSingleHeight)
                    }
                }

                LabeledContent(NSLocalizedString("恢复方式", comment: "")) {
                    DSSelect(selection: $mode, options: [
                        (ConfigurationImportMode.replace, L10n.text("覆盖所选项目")),
                        (ConfigurationImportMode.merge, NSLocalizedString("合并保留本机现有项", comment: "")),
                    ])
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }

                SettingsScrollView {
                    DSFormCardBlock {
                        ForEach(items, id: \.id) { item in
                            BackupToggle(section: item.id, selection: $selection, detail: item.detail,
                                         title: raycast ? RaycastImport.title(item.id) : nil)
                                .disabled(raycastSections?.contains(item.id) == false)
                                .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
                                .dsRowBoundary()
                        }
                    }
                }
                .frame(maxHeight: listMaxHeight)

                VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                    DSLabel(NSLocalizedString("不会影响已保存的 API Key 与系统权限", comment: ""))
                        .dsTextStyle(.cellSubtitle, color: DSColor.Text.tertiary)
                        .fixedSize(horizontal: false, vertical: true)

                    if languageWillChange {
                        DSLabel(NSLocalizedString("导入后需重启 Asky 使语言生效", comment: ""))
                            .dsTextStyle(.cellSubtitle, color: DSColor.Text.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .opacity(selection.contains(.general) ? 1 : 0)
                            .accessibilityHidden(!selection.contains(.general))
                    }
                }
            }
            .disabled(applying)
        }
    }
}

struct BackupToggle: View {
    let section: BackupSection
    @Binding var selection: Set<BackupSection>
    var detail: String?
    var title: String?

    var body: some View {
        let label = title ?? section.title
        let checked = Binding<DSCheckboxValue>(
            get: { selection.contains(section) ? .on : .off },
            set: { value in
                if value == .on { selection.insert(section) } else { selection.remove(section) }
            }
        )
        HStack(spacing: DSSpacing.xs) {
            DSCheckbox(title: label, value: checked)
                .accessibilityHint(Text(detail ?? ""))
                .accessibilityIdentifier("backup-section-" + section.rawValue)
            Button { checked.wrappedValue = checked.wrappedValue.toggled } label: {
                SettingsIconLabel(spacing: DSSpacing.sm) {
                    if section == .scriptCommands {
                        SettingsSidebarIcon(tab: section.tab, size: DSSizing.cellIconSize)
                    } else {
                        BackupTile(asset: section.tab.iconAsset)
                    }
                    VStack(alignment: .leading, spacing: DSSpacing.cellTextGap) {
                        DSLabel(label).dsTextStyle(.body).settingsRowTitle()
                        if let detail, !detail.isEmpty {
                            DSLabel(detail).dsTextStyle(.cellSubtitle, color: DSColor.Text.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.pressless).focusable(false).accessibilityHidden(true)
        }
        .padding(.vertical, detail == nil ? DSSpacing.none : DSSpacing.sm)
        .frame(minHeight: detail == nil ? DSSizing.cellCompactRowHeight : DSSizing.cellSingleHeight)
    }
}

struct BackupExportHeader: View {
    @Binding var selection: Set<BackupSection>
    var exporting = false
    let export: () -> Void

    var body: some View {
        DSCell(title: L10n.text("导出备份")) {
            // Reserve both localized widths so changing selection keeps the export controls aligned.
            ZStack(alignment: .trailing) {
                Text(L10n.text("全选")).hidden()
                Text(L10n.text("取消全选")).hidden()
                SettingsDialogLink.backupSelectAll(selection: $selection, available: BackupSection.exportableAll)
            }
            .font(Font(DSTypography.Token.body.font))
            .fixedSize()
            DSButton(title: L10n.text("导出…"), loading: exporting, action: export)
                .disabled(selection.isEmpty)
                .accessibilityIdentifier("general-export-configuration")
        }
    }
}

extension SettingsDialogLink {
    static func backupSelectAll(selection: Binding<Set<BackupSection>>, available: Set<BackupSection>) -> Self {
        let all = selection.wrappedValue == available
        return Self(title: all ? L10n.text("取消全选") : L10n.text("全选"), identifier: "backup-select-all") {
            selection.wrappedValue = all ? [] : available
        }
    }
}

struct BackupExclusion: View {
    let asset: String
    let title: String
    let detail: String
    @Binding var pinnedTitle: String?

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            BackupTile(asset: asset)
            DSLabel(L10n.text(title)).dsTextStyle(.compactRow)
            Spacer()
            BackupInfoButton(title: L10n.text(title), detail: L10n.text(detail),
                             identifier: "backup-exclusion-info-" + asset,
                             pinnedTitle: $pinnedTitle)
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
        .frame(height: DSSizing.cellCompactRowHeight)
        .dsRowBoundary()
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
        DSButton(title: title, style: .iconOnly, icon: "info.circle") {
            withAnimation(reduceMotion ? nil : DSSizing.feedback) {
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
                    withAnimation(reduceMotion ? nil : DSSizing.feedback) {
                        hoverVisible = true
                    }
                }
            } else {
                withAnimation(reduceMotion ? nil : DSSizing.feedback) {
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
        DSColor.Border.none.frame(maxWidth: 320).overlay(alignment: .topLeading) {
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
        case "Settings-snippets": ToolIconPalette.orange
        case "Settings-terminal", "MingCute-lock": DSColor.Icon.secondary
        case "Settings-windows", "Settings-sources": ToolIconPalette.teal
        case "Settings-plugins": ToolIconPalette.green
        case "Settings-systemActions", "Calculator": ToolIconPalette.orange
        case "Settings-clipboard", "Settings-hotkey": ToolIconPalette.indigo
        case "MingCute-layers": ToolIconPalette.pink
        case "Settings-advanced", "Settings-about", "Settings-keywords": DSColor.Icon.secondary
        default: ToolIconPalette.blue
        }
    }

    var body: some View {
        let size = DSSizing.cellIconSize
        Image(asset)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size * 0.8, height: size * 0.8)
            .foregroundStyle(DSColor.Surface.thumb)
            .frame(width: size, height: size)
            .background(tint.gradient, in: DSRadius.shape(DSRadius.xs))
            .accessibilityHidden(true)
    }
}

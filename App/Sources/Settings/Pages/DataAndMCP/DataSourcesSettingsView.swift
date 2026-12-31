import Adapters
import Contracts
import LocalStore
import SwiftUI
import ToolService

struct DataSourcesSettingsView: View {
    @Bindable var app: AppModel
    @State private var availableFolders: [NotesFolder] = []
    @State private var loadingFolders = false
    @State private var foldersLoaded = false

    var body: some View {
        @Bindable var router = app.settingsRouter
        SettingsSubpageStack(path: $router.dataAndMCPPath) {
            DSSettingsPageTemplate(tab: .dataAndMCP) { sourcesSections }
        } detail: { route in
            if route == .notesFolders { notesFoldersSubpage }
        }
    }

    private func back() {
        guard app.settingsRouter.dataAndMCPPath.last == .notesFolders else { return }
        app.settingsRouter.dataAndMCPPath.removeLast()
    }

    private static let dataSourcesTabExclusions: Set<DataSourceID> = [.plugins, .web]

    private var notesFoldersSummary: String {
        if app.settings.notesFolders.isEmpty {
            return NSLocalizedString("未选文件夹", comment: "")
        }
        return String(format: NSLocalizedString("已选 %d 个文件夹", comment: ""), app.settings.notesFolders.count)
    }

    @ViewBuilder
    private var sourcesSections: some View {
        DSFormCardBlock(heading: NSLocalizedString("AI 与工具可使用的来源", comment: ""), followsHero: true) {
            ForEach(DataAndMCPSettingsView.sourceLabels.filter {
                !Self.dataSourcesTabExclusions.contains($0.0)
                    && ($0.0 != .chrome || app.preferences.browserSearchEnabled)
            }, id: \.0) { id, label in
                HStack(spacing: DSSizing.cellIconSpacing) {
                    DataAndMCPSettingsView.sourceIcon(id).dsRowIcon(size: DSSizing.cellIconSize)
                    DSLabel(label).dsTextStyle(.cellTitle).lineLimit(1)
                    Spacer(minLength: DSSpacing.none)
                    DSSwitch(title: label, isOn: Binding(
                        get: { app.settings.enabledSources.contains(id) },
                        set: { on in
                            if on { app.settings.enabledSources.insert(id) }
                            else { app.settings.enabledSources.remove(id) }
                        }
                    ))
                }
                .padding(.horizontal, DSSpacing.cardRowHorizontalPadding).frame(height: DSSizing.cellSingleHeight).dsRowBoundary()
            }
        }

        DSFormCardBlock(heading: NSLocalizedString("联网搜索", comment: "")) {
            FeatureSwitchRow(title: NSLocalizedString("允许 AI 搜索公开网页", comment: ""), isOn: Binding(
                get: { app.settings.webSearchEnabled != false },
                set: { app.settings.webSearchEnabled = $0 }
            ))
        }

        DSFormCardBlock(heading: NSLocalizedString("备忘录", comment: "")) {
            DSNavigationCell(title: L10n.text("授权的备忘录文件夹"), detail: notesFoldersSummary) {
                app.settingsRouter.dataAndMCPPath.append(.notesFolders)
            }
            .accessibilityIdentifier("settings-notes-folders")
        }

        DSFormCardBlock(heading: NSLocalizedString("情境提醒", comment: "")) {
            FeatureSwitchRow(title: NSLocalizedString("主动提醒", comment: ""), isOn: $app.settings.proactiveReminders)
            FeatureSwitchRow(title: NSLocalizedString("后台 AI 判断", comment: ""), isOn: $app.settings.backgroundAI)
        }

        DSFormCardBlock(heading: NSLocalizedString("短信读取", comment: "")) {
            FeatureSwitchRow(title: NSLocalizedString("让 AI 读取短信与 iMessage", comment: ""), isOn: Binding(
                get: { app.settings.advisorReadsMessages ?? false },
                set: { app.settings.advisorReadsMessages = $0 }
            ))
            if app.settings.advisorReadsMessages == true {
                DSCell(title: NSLocalizedString("读取时间范围", comment: "")) {
                    DSSelect(
                        selection: Binding(
                            get: { app.settings.messagesLookback },
                            set: { app.settings.messagesLookbackDays = $0 }
                        ),
                        options: AppSettings.messagesLookbackChoices.map {
                            ($0, String(format: NSLocalizedString("最近 %d 天", comment: ""), $0))
                        }
                    ).fixedSize()
                }
            }
        }
    }

    private var isNotesConnected: Bool {
        foldersLoaded || !app.settings.notesFolders.isEmpty
    }

    private var displayedFolders: [NotesFolder] {
        availableFolders + app.settings.notesFolders.filter { !availableFolders.contains($0) }
    }

    private func connectNotes(enableSource: Bool = true, userInitiated: Bool = false) async {
        guard !loadingFolders else { return }
        let wasConnected = isNotesConnected
        loadingFolders = true
        let wasEnabled = app.settings.enabledSources.contains(.notes)
        defer { loadingFolders = false }
        if enableSource {
            app.settings.enabledSources.insert(.notes)
        }
        let result = await app.tools.submit(ActionRequest(tool: "notes_list_folders", arguments: .object([:]),
                                                         origin: .launcher, intent: .explicitRequest))
        guard !Task.isCancelled, app.settings.enabledSources.contains(.notes) else { return }
        guard result.status == .completed, let output = result.output else {
            if enableSource && !wasEnabled { app.settings.enabledSources.remove(.notes) }
            if userInitiated {
                let message = result.error?.message ?? NSLocalizedString("无法读取备忘录文件夹，请重试", comment: "")
                app.settingsToast.show(message, kind: .error,
                                       actionTitle: NSLocalizedString("打开自动化权限设置", comment: "")) { [weak app] in
                    do { try SystemPermissions.openSettings(.automation) }
                    catch { app?.settingsToast.showError(error.localizedDescription) }
                }
            }
            return
        }
        do {
            availableFolders = try JSONDecoder().decode([NotesFolder].self, from: output.canonicalData())
            foldersLoaded = true
            app.settings.notesFolders = app.settings.notesFolders.map { saved in
                availableFolders.first(where: { $0.matchesLocation(saved) }) ?? saved
            }
            if userInitiated {
                app.settingsToast.showSuccess(NSLocalizedString(wasConnected ? "已刷新" : "已连接", comment: ""))
            }
        } catch {
            if enableSource && !wasEnabled { app.settings.enabledSources.remove(.notes) }
            if userInitiated { app.settingsToast.showError(NSLocalizedString("无法读取备忘录文件夹，请重试", comment: "")) }
        }
    }

    private var notesFoldersSubpage: some View {
        let title = L10n.text("授权的备忘录文件夹")
        let refresh = DataAndMCPSettingsView.foldersRefreshButton(loading: loadingFolders) {
            Task { await connectNotes(userInitiated: true) }
        }
        return SettingsPageScaffold(iconAction: isNotesConnected ? refresh : nil) {
            SettingsSubpageHeader(title: title, onBack: back)
        } content: {
            SettingsPageScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.sectionGap) {
                    let groups = Dictionary(grouping: displayedFolders, by: \.account)
                    if groups.isEmpty {
                        DSFormCardBlock {
                            DSCell(title: isNotesConnected ? L10n.text("未找到文件夹") : L10n.text("尚未连接备忘录")) {
                                if !isNotesConnected {
                                    DSButton(title: L10n.text("连接"), loading: loadingFolders, action: refresh.action)
                                        .accessibilityLabel(L10n.text("连接备忘录"))
                                }
                            }
                        }
                    }
                    ForEach(groups.keys.sorted(), id: \.self) { account in
                        DSFormCardBlock(heading: account.isEmpty ? title : account) {
                            ForEach(groups[account] ?? [], id: \.self) { folder in
                                folderRow(folder)
                            }
                        }
                    }
                }
                .frame(maxWidth: DSSizing.readingWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .task {
            if !foldersLoaded && !app.settings.notesFolders.isEmpty && app.settings.enabledSources.contains(.notes) {
                await connectNotes(enableSource: false)
            }
        }
    }

    private func folderRow(_ folder: NotesFolder) -> some View {
        HStack(spacing: DSSpacing.sm) {
            Image(mingCute: "folder", size: DSSizing.compactIcon)
                .foregroundStyle(DSColor.Icon.primary).accessibilityHidden(true)
            DSLabel(folder.folder).dsTextStyle(.cellTitle).fileNameLineLimit(1).help(folder.folder)
            if foldersLoaded && !availableFolders.contains(folder) {
                DSTag(title: L10n.text("未找到"), tone: .warning).fixedSize()
            }
            Spacer(minLength: DSSpacing.none)
            DSSwitch(title: [folder.account, folder.folder].filter { !$0.isEmpty }.joined(separator: " › "),
                     isOn: Binding(
                        get: { app.settings.notesFolders.contains(folder) },
                        set: { selected in
                            app.settings.notesFolders.removeAll { $0 == folder }
                            if selected { app.settings.notesFolders.append(folder) }
                        }
                     ))
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding).frame(height: DSSizing.cellSingleHeight).dsRowBoundary()
    }
}

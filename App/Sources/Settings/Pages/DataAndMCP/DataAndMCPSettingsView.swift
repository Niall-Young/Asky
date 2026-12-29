import Adapters
import Contracts
import LocalStore
import MCPGateway
import SwiftUI
import Theme
import ToolService

func mcpEnabledSummary(_ enabled: Bool) -> String {
    enabled ? L10n.text("已启用") : L10n.text("未启用")
}

func mcpServerSummary(enabled: Bool, status: ExternalMCPServerStatus, authorizing: Bool) -> String {
    guard enabled else { return L10n.text("未启用") }
    if authorizing { return L10n.text("授权中") }
    switch status {
    case .needsAuthorization: return L10n.text("需授权")
    case .connecting: return L10n.text("连接中")
    case .failed: return L10n.text("连接失败")
    case .disabled: return L10n.text("未启用")
    case .connected, .disconnected: return L10n.text("已启用")
    }
}

struct NotesFoldersHeader: View {
    var account = ""
    var showsAction = true
    let connected: Bool
    let loading: Bool
    let action: () -> Void

    var body: some View {
        SettingsListHeader(title: account.isEmpty ? L10n.text("授权的备忘录文件夹") : account) {
            if showsAction && connected {
                SettingsRefreshButton(isLoading: loading, action: action)
                    .accessibilityLabel(L10n.text("刷新文件夹"))
                    .settingsTrailingIcon()
            } else if showsAction {
                SettingsButton(L10n.text("连接"), systemImage: "link", isLoading: loading, action: action)
                    .accessibilityLabel(L10n.text("连接备忘录"))
            }
        }
    }
}

/// Data sources and MCP share the connection editors.
struct DataAndMCPSettingsView: View {
    @Bindable var app: AppModel
    @State private var availableFolders: [NotesFolder] = []
    @State private var loadingFolders = false
    @State private var foldersLoaded = false

    @State private var external = ExternalMCPSnapshot()
    @State private var credentialIDs: Set<String> = []
    @State private var instances: [MCPInstance] = []
    @State private var applicationPaths: [String: String] = [:]
    @State private var pageHeight = SettingsMetrics.windowInitialSize.height
    @State private var showingConnectDialog = false
    @State private var inspection: (id: String, credential: String?)?
    private var inspectingInstanceID: String? { inspection?.id }

    var body: some View {
        @Bindable var router = app.settingsRouter
        SettingsSubpageStack(path: $router.dataAndMCPPath) {
            rootView
        } detail: { route in
            switch route {
            case .notesFolders:
                notesFoldersSubpage
            case .askyMCP:
                SettingsPageScaffold {
                    SettingsSubpageHeader(title: L10n.text("Asky MCP"), onBack: back)
                } content: {
                    SettingsForm { mcpSections }
                }
            case .addExternalMCP:
                ExternalMCPEditor(app: app) {
                    if router.dataAndMCPPath.last == .addExternalMCP { back() }
                }
            case .editExternalMCP(let id):
                ExternalMCPDetail(app: app, id: id, state: serverState(external.servers.first { $0.id == id }), back: back)
            }
        }
        .environment(\.mcpApplicationPaths, applicationPaths)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
    }

    private func back() {
        if !app.settingsRouter.dataAndMCPPath.isEmpty { app.settingsRouter.dataAndMCPPath.removeLast() }
    }

    private func serverState(_ server: ExternalMCPServerConfig?) -> MCPServerState {
        guard let server else { return .init() }
        let id = server.id
        let status = external.statuses[id] ?? .disconnected
        return MCPServerState(server: server, status: status, challenged: external.challengedIDs.contains(id),
                              hasCredential: credentialIDs.contains(id), authorizing: external.authorizingIDs.contains(id))
    }

    private var rootView: some View {
        SettingsPageScaffold(tab: app.settingsRouter.dataAndMCPSection == .mcp ? .mcp : .dataAndMCP) {
            SettingsForm {
                if app.settingsRouter.dataAndMCPSection == .sources {
                    sourcesSections
                } else {
                    Section(L10n.text("外部 MCP 服务")) {
                        SettingsListAddRow(L10n.text("添加 MCP 服务"), identifier: "add-external-mcp") {
                            app.settingsRouter.dataAndMCPPath.append(.addExternalMCP)
                        }
                        if external.servers.isEmpty {
                            Text(L10n.text("添加服务后，Asky 的 AI 即可使用它提供的工具"))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                        }
                        ForEach(external.servers) { server in
                            let state = serverState(server)
                            ExternalMCPRow(server: server,
                                           summary: mcpServerSummary(enabled: server.enabled, status: state.status,
                                                                     authorizing: state.authorizing)) {
                                app.settingsRouter.dataAndMCPPath.append(.editExternalMCP(id: server.id))
                            }
                            .accessibilityIdentifier("edit-external-mcp-" + server.id)
                        }
                    }
                    Section {
                        SettingsNavigationRow(L10n.text("Asky MCP"), value: mcpEnabledSummary(mcpEnabledBinding().wrappedValue),
                                              statusTone: .neutral) {
                            app.settingsRouter.dataAndMCPPath.append(.askyMCP)
                        } leading: {
                            Image("AskyLogo").renderingMode(.original).resizable().scaledToFit()
                                .frame(width: SettingsMetrics.listIconSize, height: SettingsMetrics.listIconSize)
                                .accessibilityHidden(true)
                        }
                        .accessibilityIdentifier("settings-asky-mcp")
                    }
                }
            }
            .task(id: app.settingsRouter.dataAndMCPSection) {
                guard app.settingsRouter.dataAndMCPSection == .mcp else { return }
                reloadMCP()
                let manager = app.tools.externalMCP
                for await update in await manager.updates() {
                    var ids = Set<String>()
                    for server in update.servers where server.oauth != nil {
                        if await manager.hasOAuthCredential(id: server.id) { ids.insert(server.id) }
                    }
                    guard !Task.isCancelled else { return }
                    credentialIDs = ids
                    external = update
                }
            }
            .task(id: app.settingsRouter.dataAndMCPSection == .mcp ? app.applicationIndexRevision : nil) {
                guard app.settingsRouter.dataAndMCPSection == .mcp else { return }
                let provider = app.launcherApps
                let paths = await Task.detached(priority: .userInitiated) {
                    Dictionary(provider.applicationCatalog().map { ($0.name.lowercased(), $0.path) },
                               uniquingKeysWith: { first, _ in first })
                }.value
                if !Task.isCancelled { applicationPaths = paths }
            }
        }
    }

    // MARK: - Data Sources

    static let sourceLabels: [(DataSourceID, String)] = [
        (.notepad, NSLocalizedString("记事本", comment: "")),
        (.snippets, NSLocalizedString("文本片段", comment: "")),
        (.quicklinks, NSLocalizedString("快速链接", comment: "")),
        (.windowManagement, NSLocalizedString("窗口管理", comment: "")),
        (.systemActions, NSLocalizedString("系统动作", comment: "")),
        (.launcher, NSLocalizedString("启动器与界面操控", comment: "")),
        (.askySettings, NSLocalizedString("设置与计算换算", comment: "")),
        (.memory, NSLocalizedString("个人记忆", comment: "")),
        (.clipboard, NSLocalizedString("剪贴板历史", comment: "")),
        (.conversations, NSLocalizedString("对话历史与 AI", comment: "")),
        (.plugins, NSLocalizedString("插件与技能", comment: "")),
        (.web, NSLocalizedString("联网搜索", comment: "")),
        (.maps, NSLocalizedString("路线时间", comment: "")),
        (.calendar, NSLocalizedString("日历", comment: "")),
        (.reminders, NSLocalizedString("提醒事项", comment: "")),
        (.notes, NSLocalizedString("备忘录", comment: "")),
        (.contacts, NSLocalizedString("通讯录", comment: "")),
        (.messages, NSLocalizedString("信息", comment: "")),
        (.chrome, NSLocalizedString("Chrome 标签与书签", comment: "")),
        (.shortcuts, NSLocalizedString("快捷指令", comment: "")),
    ]

    private static let dataSourcesTabExclusions: Set<DataSourceID> = [.plugins, .web]

    private var notesFoldersSummary: String {
        if app.settings.notesFolders.isEmpty {
            return NSLocalizedString("未选文件夹", comment: "")
        }
        return String(format: NSLocalizedString("已选 %d 个文件夹", comment: ""), app.settings.notesFolders.count)
    }

    @ViewBuilder
    private var sourcesSections: some View {
        Section(NSLocalizedString("AI 与工具可使用的来源", comment: "")) {
            ForEach(Self.sourceLabels.filter {
                !Self.dataSourcesTabExclusions.contains($0.0)
                    && ($0.0 != .chrome || app.preferences.browserSearchEnabled)
            }, id: \.0) { id, label in
                Toggle(isOn: Binding(
                    get: { app.settings.enabledSources.contains(id) },
                    set: { on in
                        if on { app.settings.enabledSources.insert(id) }
                        else { app.settings.enabledSources.remove(id) }
                    }
                )) {
                    SettingsIconLabel {
                        Self.sourceIcon(id).settingsListIcon()
                        Text(label).settingsRowTitle()
                    }
                }
            }
        }

        Section(NSLocalizedString("联网搜索", comment: "")) {
            Toggle(NSLocalizedString("允许 AI 搜索公开网页", comment: ""), isOn: Binding(
                get: { app.settings.webSearchEnabled != false },
                set: { app.settings.webSearchEnabled = $0 }
            ))
        }

        Section(NSLocalizedString("备忘录", comment: "")) {
            SettingsNavigationRow(
                NSLocalizedString("授权的备忘录文件夹", comment: ""),
                value: notesFoldersSummary
            ) {
                app.settingsRouter.dataAndMCPPath.append(.notesFolders)
            }
            .accessibilityIdentifier("settings-notes-folders")
        }

        Section(NSLocalizedString("情境提醒", comment: "")) {
            Toggle(NSLocalizedString("主动提醒", comment: ""), isOn: $app.settings.proactiveReminders)
            Toggle(NSLocalizedString("后台 AI 判断", comment: ""), isOn: $app.settings.backgroundAI)
        }

        Section(NSLocalizedString("短信读取", comment: "")) {
            Toggle(NSLocalizedString("让 AI 读取短信与 iMessage", comment: ""), isOn: Binding(
                get: { app.settings.advisorReadsMessages ?? false },
                set: { app.settings.advisorReadsMessages = $0 }
            ))
            if app.settings.advisorReadsMessages == true {
                LabeledContent(NSLocalizedString("读取时间范围", comment: "")) {
                    SettingsChoice(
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
        let feedback = userInitiated ? SettingsRefreshFeedback() : nil
        let wasConnected = isNotesConnected
        loadingFolders = true
        let wasEnabled = app.settings.enabledSources.contains(.notes)
        defer { loadingFolders = false }
        if enableSource {
            app.settings.enabledSources.insert(.notes)
        }
        let result = await app.tools.submit(ActionRequest(tool: "notes_list_folders", arguments: .object([:]),
                                                         origin: .launcher, intent: .explicitRequest))
        await feedback?.waitIfNeeded()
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
        SettingsPageScaffold {
            SettingsSubpageHeader(
                title: NSLocalizedString("授权的备忘录文件夹", comment: ""),
                onBack: {
                    if !app.settingsRouter.dataAndMCPPath.isEmpty {
                        app.settingsRouter.dataAndMCPPath.removeLast()
                    }
                }
            )
        } content: {
            SettingsForm {
                let groups = Dictionary(grouping: displayedFolders, by: \.account)
                let accounts = groups.keys.sorted()
                if accounts.isEmpty {
                    Section {
                        Text(NSLocalizedString(foldersLoaded ? "未找到文件夹" : "尚未连接备忘录", comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    } header: {
                        notesHeader(account: "", showsAction: true)
                    }
                }
                ForEach(accounts, id: \.self) { account in
                    Section {
                        ForEach(groups[account] ?? [], id: \.self) { folder in
                            Toggle(isOn: Binding(
                                get: { app.settings.notesFolders.contains(folder) },
                                set: { selected in
                                    app.settings.notesFolders.removeAll { $0 == folder }
                                    if selected { app.settings.notesFolders.append(folder) }
                                }
                            )) {
                                HStack(spacing: 8) {
                                    SettingsFolderLabel(title: folder.folder, deleted: Self.isRecentlyDeleted(folder.folder))
                                    if foldersLoaded && !availableFolders.contains(folder) {
                                        SettingsStatusBadge(title: NSLocalizedString("未找到", comment: ""),
                                                            tone: .warning, placement: .inline)
                                            .fixedSize()
                                    }
                                }
                            }
                            .toggleStyle(.settingsSwitch)
                            .controlSize(.small)
                            .accessibilityLabel([account, folder.folder].filter { !$0.isEmpty }.joined(separator: " › "))
                        }
                    } header: {
                        notesHeader(account: account, showsAction: account == accounts.first)
                    }
                }
            }
        }
        .task {
            if !foldersLoaded && !app.settings.notesFolders.isEmpty && app.settings.enabledSources.contains(.notes) {
                await connectNotes(enableSource: false)
            }
        }
    }

    // Notes exposes the full folder path but no trash role. Match only root names.
    static func isRecentlyDeleted(_ name: String) -> Bool {
        ["recently deleted", "最近删除", "最近刪除", "最近削除した項目", "최근 삭제된 항목",
         "suppressions récentes", "eliminado recientemente", "apagadas recentemente"].contains(name.lowercased())
    }

    private func notesHeader(account: String, showsAction: Bool) -> some View {
        NotesFoldersHeader(account: account, showsAction: showsAction, connected: isNotesConnected, loading: loadingFolders) {
            Task { await connectNotes(userInitiated: true) }
        }
        .lineLimit(1)
    }

    static func sourceIcon(_ source: DataSourceID) -> some View {
        DataSourceIcon(source: source, placement: .settings)
    }

    // MARK: - Asky MCP

    struct MCPCapabilityGroup: Identifiable {
        let id: String
        let titleKey: String
        let detailKey: String?
        let isSensitive: Bool
        let sources: [DataSourceID]
    }

    static let capabilityGroups: [MCPCapabilityGroup] = [
        MCPCapabilityGroup(
            id: "askyContent",
            titleKey: "Asky 内容与效率",
            detailKey: nil,
            isSensitive: false,
            sources: [.notepad, .snippets, .quicklinks, .windowManagement, .systemActions]
        ),
        MCPCapabilityGroup(
            id: "askyControl",
            titleKey: "Asky 操控与状态",
            detailKey: nil,
            isSensitive: false,
            sources: [.launcher, .askySettings]
        ),
        MCPCapabilityGroup(
            id: "personalSensitive",
            titleKey: "个人敏感数据",
            detailKey: "默认关闭，按需为该实例单独开启",
            isSensitive: true,
            sources: [.memory, .clipboard, .conversations]
        ),
        MCPCapabilityGroup(
            id: "extensions",
            titleKey: "扩展与联网",
            detailKey: nil,
            isSensitive: false,
            sources: [.plugins, .web, .maps]
        ),
        MCPCapabilityGroup(
            id: "appleNative",
            titleKey: "Apple 与系统原生",
            detailKey: nil,
            isSensitive: false,
            sources: [.calendar, .reminders, .notes, .contacts, .messages, .chrome, .shortcuts]
        ),
    ]

    static let exposableSources: [DataSourceID] = capabilityGroups.flatMap(\.sources)

    private static func label(for source: DataSourceID) -> String {
        sourceLabels.first(where: { $0.0 == source })?.1 ?? source.rawValue
    }

    private func visibleSources(in group: MCPCapabilityGroup) -> [DataSourceID] {
        group.sources.filter { $0 != .chrome || app.chromeEnabled }
    }

    private func allVisibleSources() -> [DataSourceID] {
        Self.capabilityGroups.flatMap { visibleSources(in: $0) }
    }

    private func mcpEnabledBinding() -> Binding<Bool> {
        Binding(
            get: { app.settings.mcpEnabled ?? instances.contains(where: \.enabled) },
            set: { on in
                let previous = app.settings.mcpEnabled
                app.settings.mcpEnabled = on
                if app.settings.mcpCapabilities == nil {
                    app.settings.mcpCapabilities = initialMCPCapabilities()
                }
                app.syncMCPInstancesWithSettings()
                if on, let error = app.mcpServerError {
                    app.settings.mcpEnabled = previous
                    app.syncMCPInstancesWithSettings()
                    app.settingsToast.showError(error)
                }
                instances = MCPInstanceStore(app.store).all()
            }
        )
    }

    private func mcpCapabilityBinding(_ source: DataSourceID) -> Binding<Bool> {
        Binding(
            get: { activeMCPCapabilities.contains(source) },
            set: { on in
                var caps = activeMCPCapabilities
                if on { caps.insert(source) } else { caps.remove(source) }
                app.settings.mcpCapabilities = caps
                app.syncMCPInstancesWithSettings()
                reloadMCP()
            }
        )
    }

    private var activeMCPCapabilities: Set<DataSourceID> {
        app.settings.mcpCapabilities ?? initialMCPCapabilities()
    }

    private func exampleCapabilities(for instance: MCPInstance) -> Set<DataSourceID> {
        guard app.isMCPListening, instance.enabled else { return [] }
        var enabled = app.settings.enabledSources
        if app.settings.webSearchEnabled != false { enabled.insert(.web) }
        return activeMCPCapabilities.intersection(instance.sources)
            .intersection(app.preferences.activeSources(in: enabled))
    }

    private func initialMCPCapabilities() -> Set<DataSourceID> {
        let existing = Set(instances.flatMap(\.sources))
        return existing.isEmpty ? AppSettings.defaultSafeMCPCapabilities : existing
    }

    @ViewBuilder
    private var mcpSections: some View {
        Section(NSLocalizedString("Asky MCP", comment: "")) {
            Toggle(isOn: mcpEnabledBinding()) {
                HStack(spacing: SettingsMetrics.rowSpacing) {
                    Text(NSLocalizedString("启用 Asky MCP", comment: ""))
                    SettingsStatusBadge(
                        title: app.isMCPListening ? NSLocalizedString("监听中", comment: "") : NSLocalizedString("未监听", comment: ""),
                        tone: app.isMCPListening ? .positive : .neutral, placement: .inline
                    )
                }
            }
            .onAppear(perform: reloadMCP)
        }

        Section {
            SettingsListAddRow(NSLocalizedString("连接应用", comment: ""), identifier: "mcp-connect") {
                showingConnectDialog = true
            }
            .settingsDialog(isPresented: showingConnectDialog) {
                MCPConnectClientDialog(
                    app: app,
                    connectedNames: Set(instances.map(\.name)),
                    onConnectPreset: connectPreset,
                    onConnectCustom: connectCustomClient,
                    close: { showingConnectDialog = false }
                )
            }
            .settingsDialog(isPresented: inspectingInstanceID != nil) {
                if let inst = instances.first(where: { $0.id == inspectingInstanceID }) {
                    MCPConnectedAppDetailDialog(
                        app: app,
                        instance: inst,
                        capabilities: exampleCapabilities(for: inst),
                        credential: inspection?.credential,
                        allowWrite: Binding(
                            get: { !inst.readOnly },
                            set: { allowed in saveMCP(inst, reportFailure: allowed) { $0.readOnly = !allowed } }
                        ),
                        onRewrite: { rewriteConfig(for: inst) },
                        onReissue: { regenerateConfig(for: inst) },
                        onDisconnect: { disconnect(inst) },
                        close: { inspection = nil },
                        availableHeight: pageHeight
                    )
                }
            }
            .onDisappear { inspection = nil }

            ForEach(instances) { inst in
                MCPConnectedAppRow(
                    instance: inst,
                    onInspect: { inspection = (inst.id, nil) },
                    onToggleReadOnly: {
                        saveMCP(inst) { $0.readOnly.toggle() }
                    },
                    onReconnect: MCPClientPreset.match(instanceName: inst.name).map { _ in
                        { rewriteConfig(for: inst) }
                    },
                    onReissue: { regenerateConfig(for: inst) },
                    onDisconnect: {
                        disconnect(inst)
                    }
                )
            }
        } header: {
            Text(NSLocalizedString("已连接的应用", comment: ""))
        } footer: {
            Text(NSLocalizedString("每个应用拥有独立凭据，可单独切换只读或断开连接；写入操作始终需要原生确认", comment: ""))
                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                .foregroundStyle(ThemeColor.kTextSubtle)
        }

        ForEach(Self.capabilityGroups) { group in
            let groupSources = visibleSources(in: group)
            if !groupSources.isEmpty {
                Section {
                    ForEach(groupSources, id: \.self) { source in
                        Toggle(isOn: mcpCapabilityBinding(source)) {
                            SettingsIconLabel {
                                Self.sourceIcon(source).settingsListIcon()
                                Text(Self.label(for: source)).settingsRowTitle()
                            }
                            #if DEBUG
                            .background(ChatFormControlMarker(id: "asky-mcp-source-" + source.rawValue))
                            #endif
                        }
                    }
                } header: {
                    Text(NSLocalizedString(group.titleKey, comment: ""))
                } footer: {
                    if let detailKey = group.detailKey {
                        Text(NSLocalizedString(detailKey, comment: ""))
                            .font(.system(size: SettingsMetrics.rowSubtitleSize))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    }
                }
            }
        }
    }

    private func connectPreset(_ preset: MCPClientPreset) {
        do {
            let existing = instances.filter { MCPClientPreset.match(instanceName: $0.name) == preset }
            _ = try connectClient(
                draft: MCPClientDraft(name: preset.displayName),
                allowWrite: !(existing.first?.readOnly ?? false), replacing: existing
            )
            showingConnectDialog = false
            guard app.mcpServerError == nil else { return }
            app.settingsToast.showSuccess(
                String(format: NSLocalizedString("已自动连接 %@", comment: ""), preset.displayName)
            )
        } catch {
            app.settingsToast.showError(error.localizedDescription)
        }
    }

    private func connectCustomClient(draft: MCPClientDraft, allowWrite: Bool) throws -> (MCPInstance, String) {
        try connectClient(draft: draft, allowWrite: allowWrite, replacing: [])
    }

    private func connectClient(
        draft: MCPClientDraft, allowWrite: Bool, replacing existing: [MCPInstance]
    ) throws -> (MCPInstance, String) {
        let caps = activeMCPCapabilities
        let template = draft.instance(allowWrite: allowWrite, sources: Array(caps))
        let result = try registerClient(template, replacing: existing)
        if app.settings.mcpCapabilities == nil { app.settings.mcpCapabilities = caps }
        app.settings.mcpEnabled = true
        app.syncMCPInstancesWithSettings()
        if let error = app.mcpServerError { app.settingsToast.showError(error) }
        instances = MCPInstanceStore(app.store).all()
        return result
    }

    // Roll back the old credential if registration or the preset file write fails.
    func registerClient(
        _ template: MCPInstance, replacing existing: [MCPInstance]
    ) throws -> (MCPInstance, String) {
        let store = MCPInstanceStore(app.store)
        return try app.store.db.transaction {
            for old in existing { try store.delete(old.id) }
            var (instance, credential) = try app.gateway.register(name: template.name)
            instance.appPath = template.appPath
            instance.bundleIdentifier = template.bundleIdentifier
            instance.enabled = template.enabled
            instance.readOnly = template.readOnly
            instance.sources = template.sources
            try store.update(instance)
            if let preset = MCPClientPreset.match(instanceName: instance.name) {
                try MCPClientConnector.install(
                    preset: preset, bridgePath: AppModel.bridgeExecutablePath, credential: credential
                )
            }
            return (instance, credential)
        }
    }

    private func reissueCredential(for inst: MCPInstance) throws -> (MCPInstance, String) {
        let (replacement, credential) = try registerClient(inst, replacing: [inst])
        if inspectingInstanceID == inst.id { inspection = (replacement.id, nil) }
        reloadMCP()
        return (replacement, credential)
    }

    private func rewriteConfig(for inst: MCPInstance) {
        do {
            _ = try reissueCredential(for: inst)
            app.settingsToast.showSuccess(NSLocalizedString("已重新写入配置", comment: ""))
        } catch {
            app.settingsToast.showError(error.localizedDescription)
        }
    }

    private func regenerateConfig(for inst: MCPInstance) {
        do {
            let (replacement, credential) = try reissueCredential(for: inst)
            inspection = (replacement.id, credential)
        } catch {
            app.settingsToast.showError(error.localizedDescription)
        }
    }

    private func disconnect(_ inst: MCPInstance) {
        do {
            if let preset = MCPClientPreset.match(instanceName: inst.name) {
                try? MCPClientConnector.uninstall(preset: preset)
            }
            try MCPInstanceStore(app.store).delete(inst.id)
            if inspectingInstanceID == inst.id { inspection = nil }
            reloadMCP()
            app.settingsToast.showSuccess(NSLocalizedString("已断开连接", comment: ""))
        } catch {
            app.settingsToast.showError(error.localizedDescription)
        }
    }

    private func saveMCP(_ instance: MCPInstance, reportFailure: Bool = true, edit: (inout MCPInstance) -> Void) {
        guard let index = instances.firstIndex(where: { $0.id == instance.id }) else { return }
        var updated = instances[index]
        edit(&updated)
        do {
            try MCPInstanceStore(app.store).update(updated)
            instances[index] = updated
            app.refreshMCPServer()
        } catch {
            if reportFailure { app.settingsToast.showError(error.localizedDescription) }
            reloadMCP()
        }
    }

    private func reloadMCP() {
        instances = MCPInstanceStore(app.store).all()
        app.refreshMCPServer()
    }

    static func mcpConfigSnippet(credential: String) -> String {
        MCPClientConnector.jsonConfigSnippet(bridgePath: AppModel.bridgeExecutablePath, credential: credential)
    }
}

struct MCPConnectedAppRow: View {
    let instance: MCPInstance
    let onInspect: () -> Void
    let onToggleReadOnly: () -> Void
    let onReconnect: (() -> Void)?
    let onReissue: () -> Void
    let onDisconnect: () -> Void

    private var menuItems: [SettingsMoreMenuItem] {
        var items: [SettingsMoreMenuItem] = [
            .action(NSLocalizedString("查看详情", comment: ""), icon: "info.circle", onInspect),
            .action(
                instance.readOnly
                    ? NSLocalizedString("允许写入（需确认）", comment: "")
                    : NSLocalizedString("切换为只读", comment: ""),
                icon: "lock",
                onToggleReadOnly
            )
        ]
        if let onReconnect {
            items.append(.action(NSLocalizedString("重新写入配置", comment: ""), icon: "gearshape", onReconnect))
        }
        items.append(.action(NSLocalizedString("重新生成配置", comment: ""), icon: "arrow.clockwise", onReissue))
        items.append(.divider)
        items.append(.action(NSLocalizedString("断开连接", comment: ""), icon: "trash", onDisconnect))
        return items
    }

    var body: some View {
        HStack(spacing: SettingsMetrics.listIconSpacing) {
            MCPClientIcon(name: instance.name, appPath: instance.appPath, bundleIdentifier: instance.bundleIdentifier)
            Text(instance.name)
                .lineLimit(1)
                .truncationMode(.middle)
            if instance.readOnly {
                SettingsTag(title: NSLocalizedString("只读", comment: ""))
            }
            Spacer(minLength: 0)
            SettingsRowActions(items: menuItems, rowTitle: instance.name, alwaysUseMenu: true)
                .settingsTrailingIcon()
        }
        .frame(minHeight: SettingsMetrics.controlHeight)
    }
}

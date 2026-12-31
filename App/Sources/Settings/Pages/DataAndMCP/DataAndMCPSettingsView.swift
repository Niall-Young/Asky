import Adapters
import Contracts
import LocalStore
import MCPGateway
import SwiftUI
import Theme
import ToolService

func mcpServerSummary(enabled: Bool, status: ExternalMCPServerStatus, authorizing: Bool) -> String? {
    guard enabled else { return nil }
    if authorizing { return L10n.text("授权中") }
    switch status {
    case .needsAuthorization: return L10n.text("需授权")
    case .connecting: return L10n.text("连接中")
    case .failed: return L10n.text("连接失败")
    case .disabled, .connected, .disconnected: return nil
    }
}

struct DataAndMCPSettingsView: View {
    @Bindable var app: AppModel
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
        // An add route opens over the current page. Keep the original path for
        // deep links and for replacing the route after an OAuth challenge.
        let pages = Binding(get: { router.dataAndMCPPath.filter { $0 != .addExternalMCP } },
                            set: { router.dataAndMCPPath = $0 })
        SettingsSubpageStack(path: pages) {
            rootView
        } detail: { route in
            switch route {
            case .notesFolders, .addExternalMCP:
                EmptyView()
            case .askyMCP:
                DSSettingsSubpageTemplate(title: L10n.text("Asky MCP"), back: back) {
                    mcpSections
                }
            case .editExternalMCP(let id):
                ExternalMCPDetail(app: app, id: id, state: serverState(external.servers.first { $0.id == id }), back: back)
            }
        }
        .settingsDialog(isPresented: router.dataAndMCPPath.last == .addExternalMCP) {
            ExternalMCPEditor(app: app) {
                if router.dataAndMCPPath.last == .addExternalMCP { back() }
            }
        }
        .environment(\.mcpApplicationPaths, applicationPaths)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            guard pageHeight != height else { return }
            pageHeight = height
        }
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

    @ViewBuilder private var rootView: some View {
        DSSettingsPageTemplate(tab: .mcp) {
            DSFormCardBlock(heading: L10n.text("外部 MCP 服务"), followsHero: true) {
                DSAddActionCell(title: L10n.text("添加 MCP 服务")) {
                    app.settingsRouter.dataAndMCPPath.append(.addExternalMCP)
                }.accessibilityIdentifier("add-external-mcp")
                if external.servers.isEmpty {
                    LauncherCatalogEmpty(message: L10n.text("添加服务后，Asky 的 AI 即可使用它提供的工具"), symbol: .plugin)
                }
                ForEach(external.servers) { server in
                    let state = serverState(server)
                    DSActivitySnapshot(value: state, busy: state.busy, fallback: MCPServerState()) { sample, visible in
                        ExternalMCPRow(server: server, summary: mcpServerSummary(
                            enabled: server.enabled, status: sample.status, authorizing: sample.authorizing)) {
                            app.settingsRouter.dataAndMCPPath.append(.editExternalMCP(id: server.id))
                        }.dsActivityFade(visible)
                    }
                    .accessibilityIdentifier("edit-external-mcp-" + server.id)
                }
            }
            DSFormCardBlock {
                AskyMCPRow { app.settingsRouter.dataAndMCPPath.append(.askyMCP) }
                    .accessibilityIdentifier("settings-asky-mcp")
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

    static func foldersRefreshButton(loading: Bool, action: @escaping () -> Void) -> SettingsPageIconAction {
        SettingsPageIconAction(image: Image(mingCute: "arrow.clockwise"), title: L10n.text("刷新文件夹"),
                               identifier: "notes-folders-refresh", isLoading: loading, action: action)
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
        DSFormCardBlock {
            let title = L10n.text("启用 Asky MCP")
            DSCell(title: title) {
                HStack(spacing: DSSpacing.sm) {
                    DSTag(title: app.isMCPListening ? L10n.text("监听中") : L10n.text("未监听"),
                          tone: app.isMCPListening ? .success : .neutral)
                    DSSwitch(title: title, isOn: mcpEnabledBinding())
                }
            }.onAppear(perform: reloadMCP)
        }

        DSFormCardBlock(heading: L10n.text("已连接的应用")) {
            DSAddActionCell(title: L10n.text("连接应用")) {
                showingConnectDialog = true
            }.accessibilityIdentifier("mcp-connect")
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
        }

        ForEach(Self.capabilityGroups) { group in
            let groupSources = visibleSources(in: group)
            if !groupSources.isEmpty {
                DSFormCardBlock(heading: NSLocalizedString(group.titleKey, comment: "")) {
                    ForEach(groupSources, id: \.self) { source in
                        let title = Self.label(for: source)
                        HStack(spacing: DSSizing.cellIconSpacing) {
                            Self.sourceIcon(source).dsRowIcon(size: DSSizing.cellIconSize)
                            DSLabel(title).dsTextStyle(.cellTitle).lineLimit(1)
                            Spacer(minLength: DSSpacing.sm)
                            DSSwitch(title: title, isOn: mcpCapabilityBinding(source))
                        }
                        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
                        .frame(height: DSSizing.cellSingleHeight).dsRowBoundary()
                        #if DEBUG
                        .background(ChatFormControlMarker(id: "asky-mcp-source-" + source.rawValue))
                        #endif
                    }
                }
                if let detailKey = group.detailKey {
                    mcpFootnote(NSLocalizedString(detailKey, comment: ""))
                }
            }
        }
    }

    private func mcpFootnote(_ text: String) -> some View {
        DSLabel(text).dsTextStyle(.caption, color: DSColor.Text.secondary)
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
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
        HStack(spacing: DSSizing.cellIconSpacing) {
            MCPClientIcon(name: instance.name, appPath: instance.appPath, bundleIdentifier: instance.bundleIdentifier)
            DSLabel(instance.name).dsTextStyle(.body)
                .lineLimit(1)
                .truncationMode(.middle)
            if instance.readOnly {
                DSTag(title: NSLocalizedString("只读", comment: ""))
            }
            Spacer(minLength: 0)
            SettingsRowActions(items: menuItems, rowTitle: instance.name, alwaysUseMenu: true)
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
        .frame(height: DSSizing.cellSingleHeight).dsRowBoundary()
    }
}

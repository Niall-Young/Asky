import Adapters
import Contracts
import LocalStore
import MCPGateway
import SwiftUI
import Theme
import ToolService

/// Data sources and MCP share the connection editors.
struct DataAndMCPSettingsView: View {
    @Bindable var app: AppModel
    @State private var availableFolders: [NotesFolder] = []
    @State private var loadingFolders = false
    @State private var foldersLoaded = false
    @State private var folderError: String?

    @State private var instances: [MCPInstance] = []
    @State private var showingConnectDialog = false
    @State private var issued: (name: String, credential: String)?

    var body: some View {
        @Bindable var router = app.settingsRouter
        SettingsSubpageStack(path: $router.dataAndMCPPath) {
            rootView
        } detail: { route in
            switch route {
            case .notesFolders:
                notesFoldersSubpage
            }
        }
    }

    private var rootView: some View {
        SettingsPageScaffold(tab: app.settingsRouter.dataAndMCPSection == .mcp ? .mcp : .dataAndMCP) {
            SettingsForm {
                if app.settingsRouter.dataAndMCPSection == .sources {
                    sourcesSections
                } else {
                    mcpSections
                }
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
        (.terminal, NSLocalizedString("授权命令行", comment: "")),
        (.calendar, NSLocalizedString("日历", comment: "")),
        (.reminders, NSLocalizedString("提醒事项", comment: "")),
        (.notes, NSLocalizedString("备忘录", comment: "")),
        (.contacts, NSLocalizedString("通讯录", comment: "")),
        (.messages, NSLocalizedString("信息", comment: "")),
        (.chrome, NSLocalizedString("Chrome 标签与书签", comment: "")),
        (.shortcuts, NSLocalizedString("快捷指令", comment: "")),
    ]

    private static let dataSourcesTabExclusions: Set<DataSourceID> = [.plugins, .web, .terminal]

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
                    HStack(spacing: SettingsMetrics.listIconSpacing) {
                        Self.sourceIcon(id).settingsListIcon()
                        Text(label)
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
        folderError = nil
        defer { loadingFolders = false }
        if enableSource {
            app.settings.enabledSources.insert(.notes)
        }
        let result = await app.tools.submit(ActionRequest(tool: "notes_list_folders", arguments: .object([:]),
                                                         origin: .launcher, intent: .explicitRequest))
        await feedback?.waitIfNeeded()
        guard !Task.isCancelled else { return }
        guard result.status == .completed, let output = result.output else {
            folderError = result.error?.message ?? NSLocalizedString("无法读取备忘录文件夹，请重试", comment: "")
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
            folderError = NSLocalizedString("无法读取备忘录文件夹，请重试", comment: "")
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
                Section {
                    if displayedFolders.isEmpty {
                        Text(NSLocalizedString(foldersLoaded ? "未找到文件夹" : "尚未连接备忘录", comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    }
                    let accounts = Array(Set(displayedFolders.map(\.account))).sorted()
                    ForEach(accounts, id: \.self) { account in
                        ForEach(displayedFolders.filter { $0.account == account }, id: \.self) { folder in
                            Toggle(isOn: Binding(
                                get: { app.settings.notesFolders.contains(folder) },
                                set: { selected in
                                    app.settings.notesFolders.removeAll { $0 == folder }
                                    if selected { app.settings.notesFolders.append(folder) }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        SettingsListLabel(symbol: "folder", title: folder.folder)
                                        if foldersLoaded && !availableFolders.contains(folder) {
                                            Text(NSLocalizedString("未找到", comment: ""))
                                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                                .foregroundStyle(ThemeColor.kTextSubtlest)
                                        }
                                    }
                                    if !account.isEmpty {
                                        Text(account)
                                            .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                            .foregroundStyle(ThemeColor.kTextSubtlest)
                                    }
                                }
                            }
                            .toggleStyle(.settingsSwitch)
                            .controlSize(.small)
                        }
                    }
                    if let folderError {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(folderError)
                                .font(.system(size: SettingsMetrics.errorTextSize))
                                .foregroundStyle(ThemeColor.kTextNegative)
                            SettingsButton(NSLocalizedString("打开自动化权限设置…", comment: "")) {
                                do { try SystemPermissions.openSettings(.automation) }
                                catch { app.settingsToast.showError(error.localizedDescription) }
                            }
                        }
                    }
                } header: {
                    SettingsListHeader(title: NSLocalizedString("授权的备忘录文件夹", comment: "")) {
                        SettingsButton(NSLocalizedString(isNotesConnected ? "刷新" : "连接", comment: ""),
                                       systemImage: isNotesConnected ? "arrow.clockwise" : "link",
                                       isLoading: loadingFolders) {
                            Task { await connectNotes(userInitiated: true) }
                        }
                        .accessibilityLabel(NSLocalizedString(isNotesConnected ? "刷新文件夹" : "连接备忘录", comment: ""))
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

    @ViewBuilder
    static func sourceIcon(_ source: DataSourceID) -> some View {
        if source == .chrome || source == .memory {
            DataSourceIcon(source: source)
                .shadow(color: .black.opacity(source == .memory ? 0.22 : 0), radius: 1, x: 0, y: 1)
                .overlay {
                    DataSourceIcon(source: source)
                        .frame(width: 24, height: 24)
                        .scaleEffect(source == .chrome ? 1.14 : 1.4)
                        .frame(width: 18, height: 18)
                        .clipShape(Circle())
                }
        } else if source == .calendar {
            LauncherFunctionIcon(kind: .calendar)
        } else if let command = AgentCapabilityCatalog.commandIcon(for: source) {
            LauncherFunctionIcon(kind: command)
        } else {
            DataSourceIcon(source: source)
        }
    }

    // MARK: - External MCP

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
            titleKey: "扩展、联网与命令行",
            detailKey: nil,
            isSensitive: false,
            sources: [.plugins, .web, .maps, .terminal]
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
                app.settings.mcpEnabled = on
                if app.settings.mcpCapabilities == nil {
                    app.settings.mcpCapabilities = initialMCPCapabilities()
                }
                app.syncMCPInstancesWithSettings()
                reloadMCP()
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
                        tone: app.isMCPListening ? .positive : .neutral
                    )
                }
            }
            .onAppear(perform: reloadMCP)
            if let error = app.mcpServerError {
                Text(error)
                    .font(.system(size: SettingsMetrics.errorTextSize))
                    .foregroundStyle(ThemeColor.kTextNegative)
            }
        }

        Section {
            SettingsListAddRow(NSLocalizedString("连接应用", comment: "")) {
                showingConnectDialog = true
            }
            .settingsDialog(isPresented: showingConnectDialog) {
                MCPConnectClientDialog(
                    connectedNames: Set(instances.map(\.name)),
                    onConnectPreset: { preset in
                        connectPreset(preset)
                    },
                    onConnectCustom: { customName in
                        connectCustomClient(name: customName)
                    },
                    close: { showingConnectDialog = false }
                )
            }

            ForEach(instances) { inst in
                MCPConnectedAppRow(
                    instance: inst,
                    onToggleReadOnly: {
                        saveMCP(inst) { $0.readOnly.toggle() }
                    },
                    onReconnect: MCPClientPreset.match(instanceName: inst.name).map { preset in
                        { connectPreset(preset) }
                    },
                    onCopyConfig: {
                        reissueAndCopyConfig(for: inst)
                    },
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

        if let issued {
            Section(String(format: NSLocalizedString("新实例“%@”的配置（凭据只显示这一次）", comment: ""), issued.name)) {
                Text(Self.mcpConfigSnippet(credential: issued.credential))
                    .font(.system(size: 13, design: .monospaced))
                    .textSelection(.enabled)
                HStack(spacing: 12) {
                    SettingsButton(NSLocalizedString("复制配置", comment: "")) {
                        ClipboardAccess.copyConcealed(Self.mcpConfigSnippet(credential: issued.credential))
                        app.settingsToast.showSuccess(NSLocalizedString("已复制", comment: ""))
                    }
                    SettingsButton(NSLocalizedString("我已保存", comment: "")) { self.issued = nil }
                    Spacer()
                }
            }
        }

        ForEach(Self.capabilityGroups) { group in
            let groupSources = visibleSources(in: group)
            if !groupSources.isEmpty {
                Section {
                    ForEach(groupSources, id: \.self) { source in
                        Toggle(isOn: mcpCapabilityBinding(source)) {
                            HStack(spacing: SettingsMetrics.listIconSpacing) {
                                Self.sourceIcon(source).settingsListIcon()
                                Text(Self.label(for: source))
                            }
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
            let store = MCPInstanceStore(app.store)
            let existing = store.all().filter {
                $0.name.caseInsensitiveCompare(preset.displayName) == .orderedSame
            }
            let preserveReadOnly = existing.first?.readOnly ?? false
            for old in existing {
                try store.delete(old.id)
            }
            var (inst, cred) = try app.gateway.register(name: preset.displayName)
            let caps = activeMCPCapabilities
            if app.settings.mcpCapabilities == nil {
                app.settings.mcpCapabilities = caps
            }
            app.settings.mcpEnabled = true
            inst.enabled = true
            inst.readOnly = preserveReadOnly
            inst.sources = Array(caps)
            try store.update(inst)
            try MCPClientConnector.install(
                preset: preset,
                bridgePath: AppModel.bridgeExecutablePath,
                credential: cred
            )
            showingConnectDialog = false
            reloadMCP()
            app.settingsToast.showSuccess(
                String(format: NSLocalizedString("已自动连接 %@", comment: ""), preset.displayName)
            )
        } catch {
            app.settingsToast.showError(error.localizedDescription)
        }
    }

    private func connectCustomClient(name: String) {
        do {
            let store = MCPInstanceStore(app.store)
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = trimmed.isEmpty ? NSLocalizedString("自定义 MCP 客户端", comment: "") : trimmed
            var (inst, cred) = try app.gateway.register(name: resolvedName)
            let caps = activeMCPCapabilities
            if app.settings.mcpCapabilities == nil {
                app.settings.mcpCapabilities = caps
            }
            app.settings.mcpEnabled = true
            inst.enabled = true
            inst.readOnly = false
            inst.sources = Array(caps)
            try store.update(inst)
            issued = (inst.name, cred)
            showingConnectDialog = false
            reloadMCP()
            app.settingsToast.showSuccess(NSLocalizedString("已创建 MCP 实例", comment: ""))
        } catch {
            app.settingsToast.showError(error.localizedDescription)
        }
    }

    private func reissueAndCopyConfig(for inst: MCPInstance) {
        do {
            let store = MCPInstanceStore(app.store)
            try store.delete(inst.id)
            var (replacement, cred) = try app.gateway.register(name: inst.name)
            replacement.enabled = app.settings.mcpEnabled ?? true
            replacement.readOnly = inst.readOnly
            replacement.sources = Array(activeMCPCapabilities)
            try store.update(replacement)
            if let preset = MCPClientPreset.match(instanceName: inst.name) {
                try? MCPClientConnector.install(
                    preset: preset,
                    bridgePath: AppModel.bridgeExecutablePath,
                    credential: cred
                )
            }
            ClipboardAccess.copyConcealed(Self.mcpConfigSnippet(credential: cred))
            reloadMCP()
            app.settingsToast.showSuccess(NSLocalizedString("已复制", comment: ""))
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
            reloadMCP()
            app.settingsToast.showSuccess(NSLocalizedString("已断开连接", comment: ""))
        } catch {
            app.settingsToast.showError(error.localizedDescription)
        }
    }

    private func saveMCP(_ instance: MCPInstance, edit: (inout MCPInstance) -> Void) {
        guard let index = instances.firstIndex(where: { $0.id == instance.id }) else { return }
        var updated = instances[index]
        edit(&updated)
        do {
            try MCPInstanceStore(app.store).update(updated)
            instances[index] = updated
            app.refreshMCPServer()
        } catch {
            app.settingsToast.showError(error.localizedDescription)
            reloadMCP()
        }
    }

    private func reloadMCP() {
        instances = MCPInstanceStore(app.store).all()
        app.refreshMCPServer()
    }

    static func mcpConfigSnippet(credential: String) -> String {
        """
        {
          "mcpServers": {
            "asky": {
              "command": "\(AppModel.bridgeExecutablePath)",
              "env": { "ASKY_MCP_CREDENTIAL": "\(credential)" }
            }
          }
        }
        """
    }
}

private struct MCPConnectedAppRow: View {
    let instance: MCPInstance
    let onToggleReadOnly: () -> Void
    let onReconnect: (() -> Void)?
    let onCopyConfig: () -> Void
    let onDisconnect: () -> Void

    private var preset: MCPClientPreset? {
        MCPClientPreset.match(instanceName: instance.name)
    }

    private var menuItems: [SettingsMoreMenuItem] {
        var items: [SettingsMoreMenuItem] = [
            .action(
                instance.readOnly
                    ? NSLocalizedString("允许写入（需确认）", comment: "")
                    : NSLocalizedString("切换为只读", comment: ""),
                icon: "lock",
                onToggleReadOnly
            )
        ]
        if let onReconnect {
            items.append(.action(NSLocalizedString("重新写入配置", comment: ""), icon: "arrow.clockwise", onReconnect))
        }
        items.append(.action(NSLocalizedString("复制配置", comment: ""), icon: "copy", onCopyConfig))
        items.append(.divider)
        items.append(.action(NSLocalizedString("断开连接", comment: ""), icon: "trash", destructive: true, onDisconnect))
        return items
    }

    var body: some View {
        HStack(spacing: SettingsMetrics.listIconSpacing) {
            if let preset, let icon = NSImage(named: "ModelProvider-\(preset.providerAssetID)") {
                ModelProviderIcon(image: icon, size: SettingsMetrics.listIconSize)
                    .foregroundStyle(ThemeColor.kIconSubtle)
            } else {
                SettingsListGlyph(symbol: "link")
            }
            Text(instance.name)
                .lineLimit(1)
                .truncationMode(.middle)
            if instance.readOnly {
                SettingsStatusBadge(title: NSLocalizedString("只读", comment: ""), tone: .neutral)
            }
            Spacer(minLength: 0)
            SettingsRowActions(items: menuItems, rowTitle: instance.name, alwaysUseMenu: true)
                .settingsTrailingIcon()
        }
        .frame(minHeight: SettingsMetrics.controlHeight)
    }
}

private struct MCPConnectClientDialog: View {
    let connectedNames: Set<String>
    let onConnectPreset: (MCPClientPreset) -> Void
    let onConnectCustom: (String) -> Void
    let close: () -> Void

    @State private var showingCustomInput = false
    @State private var customName = ""

    private func isConnected(_ preset: MCPClientPreset) -> Bool {
        connectedNames.contains { $0.caseInsensitiveCompare(preset.displayName) == .orderedSame }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsDialogHeader(title: NSLocalizedString("连接应用", comment: ""), close: close)
            Text(NSLocalizedString("选择外部 Agent，Asky 将自动写入对应 MCP 配置并完成连接", comment: ""))
                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .padding(.top, 8)

            VStack(spacing: 0) {
                ForEach(Array(MCPClientPreset.allCases.enumerated()), id: \.element.id) { index, preset in
                    if index > 0 {
                        Divider().padding(.leading, SettingsMetrics.listIconSize + SettingsMetrics.listIconSpacing)
                    }
                    HStack(spacing: SettingsMetrics.listIconSpacing) {
                        if let icon = NSImage(named: "ModelProvider-\(preset.providerAssetID)") {
                            ModelProviderIcon(image: icon, size: SettingsMetrics.listIconSize)
                                .foregroundStyle(ThemeColor.kIconSubtle)
                        } else {
                            SettingsListGlyph(symbol: "link")
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(preset.displayName)
                                if isConnected(preset) {
                                    SettingsStatusBadge(title: NSLocalizedString("已连接", comment: ""), tone: .positive)
                                }
                            }
                            Text(preset.displayConfigPath)
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        SettingsButton(
                            isConnected(preset)
                                ? NSLocalizedString("重新连接", comment: "")
                                : NSLocalizedString("连接", comment: "")
                        ) {
                            onConnectPreset(preset)
                        }
                    }
                    .padding(.vertical, 10)
                }
            }
            .padding(.top, 12)

            Divider().padding(.top, 4)

            if showingCustomInput {
                HStack(alignment: .settingsInput, spacing: 8) {
                    SettingsTextField(
                        NSLocalizedString("自定义客户端", comment: ""),
                        text: $customName,
                        prompt: Text(NSLocalizedString("输入客户端名称", comment: ""))
                    )
                    SettingsButton(NSLocalizedString("创建", comment: "")) {
                        onConnectCustom(customName)
                    }
                }
                .padding(.top, 12)
            } else {
                HStack {
                    SettingsListGlyph(symbol: "link")
                    Text(NSLocalizedString("其他 MCP 客户端", comment: ""))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                    Spacer()
                    SettingsButton(NSLocalizedString("手动配置", comment: "")) {
                        showingCustomInput = true
                    }
                }
                .padding(.top, 12)
            }
        }
        .settingsDialogSurface(width: 460)
        .onExitCommand(perform: close)
    }
}

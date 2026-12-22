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
    @State private var newInstanceName = ""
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

    @ViewBuilder
    private var mcpSections: some View {
        Section(NSLocalizedString("Asky MCP", comment: "")) {
            LabeledContent(NSLocalizedString("本地连接", comment: "")) {
                SettingsStatusBadge(
                    title: app.isMCPListening ? NSLocalizedString("监听中", comment: "") : NSLocalizedString("未监听", comment: ""),
                    tone: app.isMCPListening ? .positive : .neutral
                )
            }
            .onAppear(perform: reloadMCP)
            Text(NSLocalizedString("允许外部 Agent 通过本地 MCP 协议查询与操作 Asky，所有能力均按实例独立开关，写入操作均需原生确认", comment: ""))
                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                .foregroundStyle(ThemeColor.kTextSubtle)
            if let error = app.mcpServerError {
                Text(error)
                    .font(.system(size: SettingsMetrics.errorTextSize))
                    .foregroundStyle(ThemeColor.kTextNegative)
            }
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

        Section(NSLocalizedString("MCP 实例", comment: "")) {
            ForEach(instances) { inst in
                let available = allVisibleSources()
                let enabledCount = available.filter { inst.sources.contains($0) }.count
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Text(inst.name).textStyle(.button)
                        SettingsStatusBadge(
                            title: String(format: NSLocalizedString("已开启 %d/%d", comment: ""), enabledCount, available.count),
                            tone: enabledCount > 0 && inst.enabled ? .positive : .neutral
                        )
                        Spacer()
                        SettingsButton(NSLocalizedString("撤销 MCP 授权", comment: ""), role: .destructive) {
                            do {
                                try MCPInstanceStore(app.store).delete(inst.id)
                                reloadMCP()
                                app.settingsToast.showSuccess(NSLocalizedString("已撤销 MCP 授权", comment: ""))
                            } catch {
                                app.settingsToast.showError(error.localizedDescription)
                            }
                        }
                    }
                    Toggle(NSLocalizedString("启用", comment: ""), isOn: mcpBinding(inst, \.enabled))
                    Toggle(NSLocalizedString("只读", comment: ""), isOn: mcpBinding(inst, \.readOnly))

                    ForEach(Self.capabilityGroups) { group in
                        mcpCapabilityGroupView(for: inst, group: group)
                    }
                }
            }

            HStack(alignment: .settingsInput) {
                SettingsTextField(
                    NSLocalizedString("实例名称", comment: ""),
                    text: $newInstanceName,
                    prompt: Text(String(format: NSLocalizedString("留空则命名为“%@”", comment: ""), NSLocalizedString("MCP 客户端", comment: "")))
                )
                SettingsButton(NSLocalizedString("创建", comment: "")) {
                    do {
                        let name = newInstanceName.isEmpty ? NSLocalizedString("MCP 客户端", comment: "") : newInstanceName
                        let (inst, cred) = try app.gateway.register(name: name)
                        issued = (inst.name, cred)
                        newInstanceName = ""
                        reloadMCP()
                        app.settingsToast.showSuccess(NSLocalizedString("已创建 MCP 实例", comment: ""))
                    } catch {
                        app.settingsToast.showError(error.localizedDescription)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func mcpCapabilityGroupView(for inst: MCPInstance, group: MCPCapabilityGroup) -> some View {
        let groupSources = visibleSources(in: group)
        if !groupSources.isEmpty {
            let activeInGroup = groupSources.filter { inst.sources.contains($0) }.count
            let allSelected = activeInGroup == groupSources.count
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(NSLocalizedString(group.titleKey, comment: ""))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(group.isSensitive ? ThemeColor.kTextNegative : ThemeColor.kTextSubtle)
                    Text("\(activeInGroup)/\(groupSources.count)")
                        .font(.system(size: SettingsMetrics.rowSubtitleSize))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                    if let detailKey = group.detailKey {
                        Text(NSLocalizedString(detailKey, comment: ""))
                            .font(.system(size: SettingsMetrics.rowSubtitleSize))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                    }
                    Spacer()
                    SettingsButton(
                        allSelected
                            ? NSLocalizedString("全部关闭", comment: "")
                            : NSLocalizedString("全部开启", comment: "")
                    ) {
                        saveMCP(inst) { current in
                            if allSelected {
                                current.sources.removeAll { groupSources.contains($0) }
                            } else {
                                for source in groupSources where !current.sources.contains(source) {
                                    current.sources.append(source)
                                }
                            }
                        }
                    }
                    .controlSize(.small)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), alignment: .leading)],
                          alignment: .leading, spacing: 10) {
                    ForEach(groupSources, id: \.self) { source in
                        SettingsCheckbox(title: Self.label(for: source), isOn: Binding(
                            get: { inst.sources.contains(source) },
                            set: { on in
                                saveMCP(inst) { current in
                                    current.sources.removeAll { $0 == source }
                                    if on { current.sources.append(source) }
                                }
                            }
                        ))
                        .fixedSize()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.top, 4)
        }
    }

    private func mcpBinding(_ instance: MCPInstance, _ key: WritableKeyPath<MCPInstance, Bool>) -> Binding<Bool> {
        Binding(get: { instance[keyPath: key] }, set: { value in
            saveMCP(instance) { $0[keyPath: key] = value }
        })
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

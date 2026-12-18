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
        SettingsPageScaffold {
            SettingsPageHeader(title: app.settingsRouter.dataAndMCPSection.title)
        } content: {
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
        (.calendar, NSLocalizedString("日历", comment: "")),
        (.reminders, NSLocalizedString("提醒事项", comment: "")),
        (.notes, NSLocalizedString("备忘录", comment: "")),
        (.contacts, NSLocalizedString("通讯录", comment: "")),
        (.chrome, NSLocalizedString("Chrome 标签与书签", comment: "")),
        (.shortcuts, NSLocalizedString("快捷指令", comment: "")),
        (.messages, NSLocalizedString("信息", comment: "")),
        (.memory, NSLocalizedString("个人记忆", comment: "")),
        (.maps, NSLocalizedString("路线时间", comment: "")),
        (.snippets, NSLocalizedString("文本片段", comment: "")),
        (.quicklinks, NSLocalizedString("快速链接", comment: "")),
        (.windowManagement, NSLocalizedString("窗口管理", comment: "")),
        (.systemActions, NSLocalizedString("系统动作", comment: "")),
        (.askySettings, NSLocalizedString("设置与计算换算", comment: "")),
        (.clipboard, NSLocalizedString("剪贴板历史", comment: "")),
    ]

    private var notesFoldersSummary: String {
        if app.settings.notesFolders.isEmpty {
            return NSLocalizedString("未选文件夹", comment: "")
        }
        return String(format: NSLocalizedString("已选 %d 个文件夹", comment: ""), app.settings.notesFolders.count)
    }

    @ViewBuilder
    private var sourcesSections: some View {
        Section(NSLocalizedString("AI 与工具可使用的来源", comment: "")) {
            ForEach(Self.sourceLabels.filter { $0.0 != .chrome || app.preferences.browserSearchEnabled }, id: \.0) { id, label in
                Toggle(isOn: Binding(
                    get: { app.settings.enabledSources.contains(id) },
                    set: { on in
                        if on { app.settings.enabledSources.insert(id) }
                        else { app.settings.enabledSources.remove(id) }
                    }
                )) {
                    HStack(spacing: 10) {
                        Self.sourceIcon(id)
                            .frame(width: 24, height: 24)
                            .accessibilityHidden(true)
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
                                        Label { Text(folder.folder) } icon: { Image(mingCute: "folder") }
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
        } else if let command = AgentCapabilityCatalog.commandIcon(for: source) {
            LauncherFunctionIcon(kind: command)
        } else {
            DataSourceIcon(source: source)
        }
    }

    // MARK: - External MCP

    static let exposableSources: [DataSourceID] = [
        .calendar, .reminders, .notes, .contacts, .chrome, .shortcuts, .messages,
        .snippets, .quicklinks, .windowManagement, .systemActions
    ]

    @ViewBuilder
    private var mcpSections: some View {
        Section(NSLocalizedString("外部 MCP", comment: "")) {
            LabeledContent(NSLocalizedString("本地连接", comment: "")) {
                SettingsStatusBadge(
                    title: app.isMCPListening ? NSLocalizedString("监听中", comment: "") : NSLocalizedString("未监听", comment: ""),
                    tone: app.isMCPListening ? .positive : .neutral
                )
            }
            .onAppear(perform: reloadMCP)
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
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(inst.name).textStyle(.button)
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
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), alignment: .leading)],
                              alignment: .leading, spacing: 12) {
                        ForEach(Self.sourceLabels.filter {
                            Self.exposableSources.contains($0.0) && ($0.0 != .chrome || app.chromeEnabled)
                        }, id: \.0) { source, label in
                            SettingsCheckbox(title: label, isOn: Binding(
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

import SwiftUI
import Contracts
import LocalStore
import MCPGateway
import Theme
import ToolService

enum MCPSettingsTab: String, CaseIterable, Identifiable {
    case client, server
    var id: String { rawValue }
    var title: String {
        switch self {
        case .client: NSLocalizedString("AI 工具", comment: "")
        case .server: NSLocalizedString("外部接入", comment: "")
        }
    }
}

private struct MCPServerEditorTarget: Identifiable {
    let id = UUID()
    let server: MCPServerConfig?
}

struct MCPSettings: View {
    @Bindable var app: AppModel
    @State private var selectedTab: MCPSettingsTab = .client

    // MCP Client state
    @State private var servers: [MCPServerConfig] = []
    @State private var syncingIDs: Set<String> = []
    @State private var expandedIDs: Set<String> = []
    @State private var editorTarget: MCPServerEditorTarget?
    @State private var showingImportDialog = false
    @State private var pendingDelete: MCPServerConfig?

    // External MCP Server state
    @State private var instances: [MCPInstance] = []
    @State private var newName = ""
    @State private var issued: (name: String, credential: String)?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    /// Never exposed externally regardless of instance settings.
    static let exposable: [DataSourceID] = [.calendar, .reminders, .notes, .contacts, .chrome, .shortcuts, .messages]

    private var selectedTabIndex: Int? {
        MCPSettingsTab.allCases.firstIndex(of: selectedTab)
    }

    private func label(_ key: String) -> String {
        NSLocalizedString(key, comment: "")
    }

    var body: some View {
        SettingsForm(slideIndex: selectedTabIndex) {
            HStack(spacing: 16) {
                SettingsSegmentedControl(
                    selection: $selectedTab,
                    options: MCPSettingsTab.allCases.map { ($0, $0.title) },
                    identifier: "mcp-tabs",
                    accessibilityLabel: "MCP"
                )
                .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 16)
            }
        } content: {
            switch selectedTab {
            case .client:
                clientSections
            case .server:
                externalServerSections
            }
        }
        .task {
            await reloadServers()
            reloadInstances()
        }
        .settingsDialog(isPresented: editorTarget != nil) {
            if let target = editorTarget {
                MCPServerEditorDialog(
                    initialServer: target.server,
                    onSave: { draft in
                        let saved: MCPServerConfig
                        if target.server != nil {
                            saved = try await app.tools.mcpClients.update(draft)
                        } else {
                            saved = try await app.tools.mcpClients.add(draft)
                        }
                        editorTarget = nil
                        await reloadServers()
                        app.settingsToast.showSuccess(label("已保存 MCP 服务"))
                        syncServer(saved.id, announceSuccess: false)
                    },
                    close: { editorTarget = nil }
                )
                .id(target.id)
            }
        }
        .settingsDialog(isPresented: showingImportDialog) {
            MCPJSONImportDialog(
                onImport: { rawJSON in
                    let imported = try await app.tools.mcpClients.importJSON(rawJSON)
                    showingImportDialog = false
                    await reloadServers()
                    app.settingsToast.showSuccess(
                        String(format: label("已导入 %d 个 MCP 服务"), imported.count)
                    )
                    for server in imported {
                        syncServer(server.id, announceSuccess: false)
                    }
                },
                close: { showingImportDialog = false }
            )
        }
        .appDialog(
            label("删除此 MCP 服务？"),
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            message: pendingDelete.map {
                String(format: label("将移除「%@」及其缓存的工具列表"), $0.name)
            } ?? "",
            buttons: [label("删除"), label("取消")],
            destructive: true
        ) { response in
            let target = pendingDelete
            pendingDelete = nil
            if response == 0, let target {
                Task {
                    await app.tools.mcpClients.delete(target.id)
                    expandedIDs.remove(target.id)
                    await reloadServers()
                    app.settingsToast.showSuccess(label("已删除"))
                }
            }
        }
    }

    // MARK: - MCP Client (AI Tools)

    @ViewBuilder
    private var clientSections: some View {
        Section {
            if servers.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(label("尚未添加 MCP 服务"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(ThemeColor.kText)
                    Text(label("支持本地 stdio 命令和远程 Streamable HTTP / SSE 服务，也可直接粘贴标准 mcpServers JSON 导入"))
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            } else {
                ForEach(servers) { server in
                    serverRow(server)
                }
            }

            HStack(spacing: 12) {
                Spacer(minLength: 12)
                SettingsButton(label("JSON 导入")) {
                    showingImportDialog = true
                }
                .accessibilityIdentifier("mcp-import-json")
                SettingsButton(label("添加 MCP 服务"), systemImage: "plus") {
                    editorTarget = MCPServerEditorTarget(server: nil)
                }
                .accessibilityIdentifier("mcp-add-server")
            }
        } header: {
            Text(label("MCP 服务"))
        } footer: {
            Text(label("只读工具（readOnlyHint）可直接执行；写入或未声明权限的工具在自动审批模式下会请求确认，在完全访问模式下直通"))
                .font(.system(size: 13))
                .foregroundStyle(ThemeColor.kTextSubtlest)
        }
    }

    private func serverRow(_ server: MCPServerConfig) -> some View {
        let isSyncing = syncingIDs.contains(server.id)
        let isExpanded = expandedIDs.contains(server.id)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(SolidWindowPalette.settingsButtonBackground(scheme))
                    Image(mingCute: "link")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                        .foregroundStyle(server.enabled ? ThemeColor.kText : ThemeColor.kTextSubtlest)
                }
                .frame(width: 34, height: 34)
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(SolidWindowPalette.settingsButtonBorder(scheme, contrast: contrast), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(server.name)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(ThemeColor.kText)
                            .lineLimit(1)
                        transportBadge(server.transport)
                    }

                    if !server.connectionSummary.isEmpty {
                        Text(server.connectionSummary)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(server.connectionSummary)
                    }

                    serverStatusLine(server, isSyncing: isSyncing, isExpanded: isExpanded)
                }

                Spacer(minLength: 12)

                HStack(spacing: 6) {
                    Toggle(label("启用"), isOn: Binding(
                        get: { server.enabled },
                        set: { value in
                            Task {
                                await app.tools.mcpClients.setEnabled(server.id, value)
                                await reloadServers()
                                if value && server.lastSyncedAt == nil {
                                    syncServer(server.id, announceSuccess: false)
                                }
                            }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.settingsSwitch(showsLabel: false))
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityLabel(label("启用"))
                    .help(label("启用"))

                    SettingsIconButton(systemImage: "arrow.clockwise") {
                        syncServer(server.id, announceSuccess: true)
                    }
                    .disabled(isSyncing)
                    .help(label("刷新工具列表"))
                    .accessibilityLabel(label("刷新工具列表"))

                    serverMoreMenu(server, isSyncing: isSyncing, isExpanded: isExpanded)
                }
            }

            if isExpanded && !server.cachedTools.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(server.cachedTools) { tool in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(tool.name)
                                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(ThemeColor.kText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                toolAccessBadge(isReadOnly: tool.isReadOnly)
                            }
                            if !tool.description.isEmpty && tool.description != tool.name {
                                Text(tool.description)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(ThemeColor.kTextSubtlest)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    SolidWindowPalette.settingsButtonBackground(scheme),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(SolidWindowPalette.settingsButtonBorder(scheme, contrast: contrast), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mcp-server-\(server.key)")
    }

    @ViewBuilder
    private func serverStatusLine(_ server: MCPServerConfig, isSyncing: Bool, isExpanded: Bool) -> some View {
        if isSyncing {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(label("正在同步工具…"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(ThemeColor.kTextSubtle)
            }
        } else if let error = server.lastError, !error.isEmpty {
            Text(error)
                .font(.system(size: 12.5))
                .foregroundStyle(ThemeColor.kTextNegative)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        } else if server.lastSyncedAt != nil {
            if server.cachedTools.isEmpty {
                Text(label("已连接 · 0 个工具"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
            } else {
                Button {
                    if isExpanded {
                        expandedIDs.remove(server.id)
                    } else {
                        expandedIDs.insert(server.id)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(String(format: label("已发现 %d 个工具"), server.cachedTools.count))
                            .font(.system(size: 12.5))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                        Image(mingCute: isExpanded ? "chevron.down" : "chevron.right")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 11, height: 11)
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
            }
        } else {
            Text(label("尚未同步工具"))
                .font(.system(size: 12.5))
                .foregroundStyle(ThemeColor.kTextSubtlest)
        }
    }

    private func transportBadge(_ transport: MCPServerTransport) -> some View {
        Text(transport == .stdio ? "stdio" : "HTTP")
            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            .foregroundStyle(ThemeColor.kTextSubtle)
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(SolidWindowPalette.settingsButtonBackground(scheme), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(SolidWindowPalette.settingsButtonBorder(scheme, contrast: contrast), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }

    private func toolAccessBadge(isReadOnly: Bool) -> some View {
        Text(label(isReadOnly ? "只读" : "需确认"))
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(isReadOnly ? ThemeColor.kTextSubtle : ThemeColor.kWarning)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(SolidWindowPalette.cardBackground(scheme), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(SolidWindowPalette.settingsButtonBorder(scheme, contrast: contrast), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }

    private func serverMoreMenu(_ server: MCPServerConfig, isSyncing: Bool, isExpanded: Bool) -> some View {
        var items: [SettingsMoreMenuItem] = [
            .action(label("编辑")) {
                editorTarget = MCPServerEditorTarget(server: server)
            },
            .action(label("刷新工具列表"), disabled: isSyncing) {
                syncServer(server.id, announceSuccess: true)
            },
        ]
        if !server.cachedTools.isEmpty {
            items.append(.action(label(isExpanded ? "收起工具列表" : "查看工具列表")) {
                if isExpanded {
                    expandedIDs.remove(server.id)
                } else {
                    expandedIDs.insert(server.id)
                }
            })
        }
        items.append(.divider)
        items.append(.action(label("删除"), destructive: true) {
            pendingDelete = server
        })
        return SettingsMoreMenu(items: items)
            .accessibilityLabel(label("更多操作"))
            .help(label("更多操作"))
    }

    private func reloadServers() async {
        servers = await app.tools.mcpClients.servers()
    }

    private func syncServer(_ id: String, announceSuccess: Bool) {
        guard !syncingIDs.contains(id) else { return }
        syncingIDs.insert(id)
        Task {
            defer { syncingIDs.remove(id) }
            do {
                let updated = try await app.tools.mcpClients.syncTools(id)
                await reloadServers()
                if announceSuccess {
                    app.settingsToast.showSuccess(
                        String(format: label("已同步 %d 个工具"), updated.cachedTools.count)
                    )
                }
            } catch {
                await reloadServers()
                app.settingsToast.showError(error.localizedDescription)
            }
        }
    }

    // MARK: - External MCP Server (Existing)

    @ViewBuilder
    private var externalServerSections: some View {
        Section(label("外部 MCP")) {
            LabeledContent(
                label("本地连接"),
                value: app.isMCPListening ? label("监听中") : label("未监听")
            )
            .onAppear(perform: reloadInstances)
            if let e = app.mcpServerError {
                Text(e).foregroundStyle(ThemeColor.kTextNegative)
            }
        }
        if let issued {
            Section(String(format: label("新实例“%@”的配置（凭据只显示这一次）"), issued.name)) {
                Text(Self.configSnippet(credential: issued.credential))
                    .font(.system(size: 14, design: .monospaced))
                    .textSelection(.enabled)
                HStack(spacing: 12) {
                    SettingsButton(label("复制配置")) {
                        ClipboardAccess.copyConcealed(Self.configSnippet(credential: issued.credential))
                        app.settingsToast.showSuccess(label("已复制"))
                    }
                    SettingsButton(label("我已保存")) { self.issued = nil }
                    Spacer()
                }
            }
        }
        Section(label("MCP 实例")) {
            ForEach($instances) { $inst in
                VStack(alignment: .leading) {
                    HStack {
                        Text(inst.name).textStyle(.button)
                        Spacer()
                        SettingsButton(label("撤销 MCP 授权"), role: .destructive) {
                            do {
                                try MCPInstanceStore(app.store).delete(inst.id)
                                reloadInstances()
                                app.settingsToast.showSuccess(label("已撤销 MCP 授权"))
                            } catch {
                                app.settingsToast.showError(error.localizedDescription)
                            }
                        }
                    }
                    Toggle(label("启用"), isOn: $inst.enabled).onChange(of: inst.enabled) { saveInstance(inst) }
                    Toggle(label("只读"), isOn: $inst.readOnly).onChange(of: inst.readOnly) { saveInstance(inst) }
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 132), alignment: .leading)],
                        alignment: .leading,
                        spacing: 12
                    ) {
                        ForEach(Self.exposable, id: \.self) { s in
                            SettingsCheckbox(title: s.rawValue, isOn: Binding(
                                get: { inst.sources.contains(s) },
                                set: { on in
                                    if on { inst.sources.append(s) } else { inst.sources.removeAll { $0 == s } }
                                    saveInstance(inst)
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
                    label("实例名称"),
                    text: $newName,
                    prompt: Text(String(format: label("留空则命名为“%@”"), label("MCP 客户端")))
                )
                SettingsButton(label("创建")) {
                    do {
                        let (inst, cred) = try app.gateway.register(
                            name: newName.isEmpty ? label("MCP 客户端") : newName
                        )
                        issued = (inst.name, cred)
                        newName = ""
                        reloadInstances()
                        app.settingsToast.showSuccess(label("已创建 MCP 实例"))
                    } catch {
                        app.settingsToast.showError(error.localizedDescription)
                    }
                }
            }
        }
    }

    private func saveInstance(_ inst: MCPInstance) {
        try? MCPInstanceStore(app.store).update(inst)
        app.refreshMCPServer()
    }

    private func reloadInstances() {
        instances = MCPInstanceStore(app.store).all()
        app.refreshMCPServer()
    }

    static func configSnippet(credential: String) -> String {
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

// MARK: - Add / Edit MCP Server Dialog

private struct MCPServerEditorDialog: View {
    let initialServer: MCPServerConfig?
    let onSave: (MCPServerConfig) async throws -> Void
    let close: () -> Void

    @State private var name: String
    @State private var transport: MCPServerTransport
    @State private var command: String
    @State private var argumentsText: String
    @State private var workingDirectory: String
    @State private var environmentText: String
    @State private var url: String
    @State private var headersText: String
    @State private var envFocused = false
    @State private var headersFocused = false
    @State private var errorMessage: String?
    @State private var saving = false

    @Environment(\.colorScheme) private var scheme

    private var isNew: Bool { initialServer == nil }

    init(
        initialServer: MCPServerConfig?,
        onSave: @escaping (MCPServerConfig) async throws -> Void,
        close: @escaping () -> Void
    ) {
        self.initialServer = initialServer
        self.onSave = onSave
        self.close = close
        _name = State(initialValue: initialServer?.name ?? "")
        _transport = State(initialValue: initialServer?.transport ?? .stdio)
        _command = State(initialValue: initialServer?.command ?? "")
        _argumentsText = State(initialValue: MCPConfigImporter.formatArguments(initialServer?.arguments ?? []))
        _workingDirectory = State(initialValue: initialServer?.workingDirectory ?? "")
        _environmentText = State(initialValue: MCPConfigImporter.formatKeyValueLines(initialServer?.environment ?? [:], separator: "="))
        _url = State(initialValue: initialServer?.url ?? "")
        _headersText = State(initialValue: MCPConfigImporter.formatKeyValueLines(initialServer?.headers ?? [:], separator: ": "))
    }

    var body: some View {
        SettingsDialogScaffold(
            title: NSLocalizedString(isNew ? "添加 MCP 服务" : "编辑 MCP 服务", comment: ""),
            width: 540,
            primaryTitle: NSLocalizedString(saving ? "保存中…" : "保存", comment: ""),
            primaryDisabled: saving,
            primaryAction: { Task { await save() } },
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: { if !saving { close() } }
        ) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 0) {
                    cardRow {
                        SettingsTextField(
                            NSLocalizedString("名称", comment: ""),
                            text: $name,
                            prompt: Text(verbatim: "Context7 / GitHub")
                        )
                    }
                    cardSeparator
                    cardRow {
                        LabeledContent(NSLocalizedString("类型", comment: "")) {
                            SettingsChoice(
                                selection: $transport,
                                options: [
                                    (.stdio, NSLocalizedString("本地命令 (stdio)", comment: "")),
                                    (.http, NSLocalizedString("远程服务 (HTTP / SSE)", comment: "")),
                                ]
                            )
                        }
                    }

                    if transport == .stdio {
                        cardSeparator
                        cardRow {
                            SettingsTextField(
                                NSLocalizedString("命令", comment: ""),
                                text: $command,
                                prompt: Text(verbatim: "npx / uvx / /path/to/server")
                            )
                        }
                        cardSeparator
                        cardRow {
                            SettingsTextField(
                                NSLocalizedString("参数", comment: ""),
                                text: $argumentsText,
                                prompt: Text(verbatim: "-y @upstash/context7-mcp")
                            )
                        }
                        cardSeparator
                        cardRow {
                            SettingsTextField(
                                NSLocalizedString("工作目录", comment: ""),
                                text: $workingDirectory,
                                prompt: Text(NSLocalizedString("可选，留空使用默认目录", comment: ""))
                            )
                        }
                        cardSeparator
                        cardRow {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(NSLocalizedString("环境变量", comment: ""))
                                    .font(.system(size: 14))
                                    .foregroundStyle(ThemeColor.kText)
                                SettingsMultilineTextEditor(
                                    text: $environmentText,
                                    isFocused: $envFocused,
                                    placeholder: NSLocalizedString("每行一项，例如 API_KEY=your_token", comment: ""),
                                    accessibilityLabel: NSLocalizedString("环境变量", comment: ""),
                                    accessibilityIdentifier: "mcp-env-editor",
                                    minHeight: 68
                                )
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .settingsInputChrome(scheme: scheme, focused: envFocused, cornerRadius: 10)
                            }
                        }
                    } else {
                        cardSeparator
                        cardRow {
                            SettingsTextField(
                                NSLocalizedString("服务地址", comment: ""),
                                text: $url,
                                prompt: Text(verbatim: "https://mcp.example.com/mcp")
                            )
                        }
                        cardSeparator
                        cardRow {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(NSLocalizedString("请求头", comment: ""))
                                    .font(.system(size: 14))
                                    .foregroundStyle(ThemeColor.kText)
                                SettingsMultilineTextEditor(
                                    text: $headersText,
                                    isFocused: $headersFocused,
                                    placeholder: NSLocalizedString("每行一项，例如 Authorization: Bearer token", comment: ""),
                                    accessibilityLabel: NSLocalizedString("请求头", comment: ""),
                                    accessibilityIdentifier: "mcp-headers-editor",
                                    minHeight: 78
                                )
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .settingsInputChrome(scheme: scheme, focused: headersFocused, cornerRadius: 10)
                            }
                        }
                    }
                }
                .settingsCardSurface(cornerRadius: 12, style: .continuous)
                .disabled(saving)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeColor.kTextNegative)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .labeledContentStyle(SettingsLabelStyle())
    }

    private var cardSeparator: some View {
        Rectangle().fill(SettingsPalette.separator(scheme)).frame(height: 1).padding(.horizontal, 16)
    }

    private func cardRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
    }

    private func save() async {
        errorMessage = nil
        saving = true
        defer { saving = false }
        let draft = MCPServerConfig(
            id: initialServer?.id ?? UUID().uuidString,
            key: initialServer?.key ?? "",
            name: name,
            transport: transport,
            enabled: initialServer?.enabled ?? true,
            command: transport == .stdio ? command : nil,
            arguments: transport == .stdio ? MCPConfigImporter.splitArguments(argumentsText) : [],
            environment: transport == .stdio ? MCPConfigImporter.parseKeyValueLines(environmentText, preferredSeparator: "=") : [:],
            workingDirectory: transport == .stdio ? workingDirectory : nil,
            url: transport == .http ? url : nil,
            headers: transport == .http ? MCPConfigImporter.parseKeyValueLines(headersText, preferredSeparator: ":") : [:]
        )
        do {
            try draft.validate()
            try await onSave(draft)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - JSON Import Dialog

private struct MCPJSONImportDialog: View {
    let onImport: (String) async throws -> Void
    let close: () -> Void

    @State private var rawJSON = ""
    @State private var editorFocused = false
    @State private var errorMessage: String?
    @State private var importing = false

    @Environment(\.colorScheme) private var scheme

    private static let placeholderSnippet = """
    {
      "mcpServers": {
        "context7": {
          "command": "npx",
          "args": ["-y", "@upstash/context7-mcp"]
        }
      }
    }
    """

    var body: some View {
        SettingsDialogScaffold(
            title: NSLocalizedString("导入 MCP JSON 配置", comment: ""),
            width: 540,
            primaryTitle: NSLocalizedString(importing ? "导入中…" : "导入", comment: ""),
            primaryDisabled: importing || rawJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            primaryAction: { Task { await submit() } },
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: { if !importing { close() } }
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Text(NSLocalizedString("粘贴标准 mcpServers JSON，兼容 Claude Desktop、Cursor 与 VS Code 格式", comment: ""))
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .fixedSize(horizontal: false, vertical: true)

                SettingsMultilineTextEditor(
                    text: $rawJSON,
                    isFocused: $editorFocused,
                    placeholder: Self.placeholderSnippet,
                    accessibilityLabel: NSLocalizedString("MCP JSON 配置", comment: ""),
                    accessibilityIdentifier: "mcp-json-import-editor",
                    minHeight: 220
                )
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .settingsInputChrome(scheme: scheme, focused: editorFocused, cornerRadius: 12)
                .disabled(importing)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeColor.kTextNegative)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func submit() async {
        errorMessage = nil
        importing = true
        defer { importing = false }
        do {
            try await onImport(rawJSON)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

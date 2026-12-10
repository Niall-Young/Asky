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
    @State private var signingInIDs: Set<String> = []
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
                    onSave: { draft, clientSecret in
                        let saved: MCPServerConfig
                        if target.server != nil {
                            saved = try await app.tools.mcpClients.update(draft, oauthClientSecret: clientSecret)
                        } else {
                            saved = try await app.tools.mcpClients.add(draft, oauthClientSecret: clientSecret)
                        }
                        editorTarget = nil
                        await reloadServers()
                        app.settingsToast.showSuccess(NSLocalizedString("已保存 MCP 服务", comment: ""))
                        syncServer(saved.id, announceSuccess: false, quietAuthPrompt: true)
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
                        String(format: NSLocalizedString("已导入 %d 个 MCP 服务", comment: ""), imported.count)
                    )
                    for server in imported {
                        syncServer(server.id, announceSuccess: false, quietAuthPrompt: true)
                    }
                },
                close: { showingImportDialog = false }
            )
        }
        .appDialog(
            NSLocalizedString("删除此 MCP 服务？", comment: ""),
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            message: pendingDelete.map {
                String(format: NSLocalizedString("将移除「%@」及其缓存的工具列表", comment: ""), $0.name)
            } ?? "",
            buttons: [NSLocalizedString("删除", comment: ""), NSLocalizedString("取消", comment: "")],
            destructive: true
        ) { response in
            let target = pendingDelete
            pendingDelete = nil
            if response == 0, let target {
                Task {
                    await app.tools.mcpClients.delete(target.id)
                    expandedIDs.remove(target.id)
                    await reloadServers()
                    app.settingsToast.showSuccess(NSLocalizedString("已删除 MCP 服务", comment: ""))
                }
            }
        }
    }

    // MARK: - MCP Client (AI Tools)

    @ViewBuilder
    private var clientSections: some View {
        Section {
            if servers.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(NSLocalizedString("尚未添加 MCP 服务", comment: ""))
                        .textStyle(.resultPrimary)
                        .foregroundStyle(ThemeColor.kText)
                    Text(NSLocalizedString("接入本地命令行或远程 HTTP / SSE MCP 服务（支持 OAuth 登录），让 Asky AI 直接调用 Figma、Linear、Notion 等外部工具", comment: ""))
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            } else {
                ForEach(servers) { server in
                    serverRow(server)
                }
            }

            HStack(spacing: 12) {
                SettingsButton(NSLocalizedString("添加 MCP 服务", comment: "")) {
                    editorTarget = MCPServerEditorTarget(server: nil)
                }
                SettingsButton(NSLocalizedString("导入 JSON", comment: "")) {
                    showingImportDialog = true
                }
                Spacer()
            }
        } header: {
            Text(NSLocalizedString("MCP 服务", comment: ""))
        }
    }

    private func serverRow(_ server: MCPServerConfig) -> some View {
        let isSyncing = syncingIDs.contains(server.id)
        let isSigningIn = signingInIDs.contains(server.id)
        let isExpanded = expandedIDs.contains(server.id)
        let authStatus = server.authStatus

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(server.name)
                            .textStyle(.button)
                            .foregroundStyle(ThemeColor.kText)
                        transportBadge(server)
                        if let authBadgeView = authBadge(authStatus) {
                            authBadgeView
                        }
                    }
                    if !server.connectionSummary.isEmpty {
                        Text(server.connectionSummary)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 12)

                if server.transport == .http {
                    if isSigningIn {
                        SettingsButton(NSLocalizedString("取消登录", comment: "")) {
                            cancelSignIn(server.id)
                        }
                    } else if authStatus == .required || authStatus == .expired {
                        SettingsButton(
                            NSLocalizedString(authStatus == .expired ? "重新登录" : "登录授权", comment: ""),
                            isLoading: isSigningIn,
                            loadingTitle: NSLocalizedString("登录中…", comment: "")
                        ) {
                            signInServer(server.id)
                        }
                    }
                }

                Toggle("", isOn: Binding(
                    get: { server.enabled },
                    set: { enabled in
                        Task {
                            await app.tools.mcpClients.setEnabled(server.id, enabled)
                            await reloadServers()
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.settingsSwitch)
                .accessibilityLabel(String(format: NSLocalizedString("启用 %@", comment: ""), server.name))

                serverMoreMenu(server, isSyncing: isSyncing, isSigningIn: isSigningIn, isExpanded: isExpanded)
            }

            statusLine(server, isSyncing: isSyncing, isSigningIn: isSigningIn, isExpanded: isExpanded)

            if isExpanded && !server.cachedTools.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(server.cachedTools) { tool in
                        let toolEnabled = !server.disabledTools.contains(tool.name)
                        HStack(alignment: .top, spacing: 8) {
                            Toggle("", isOn: Binding(
                                get: { toolEnabled },
                                set: { isOn in
                                    Task {
                                        await app.tools.mcpClients.setToolEnabled(
                                            serverID: server.id,
                                            toolName: tool.name,
                                            enabled: isOn
                                        )
                                        await reloadServers()
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.settingsSwitch)
                            .scaleEffect(0.78, anchor: .leading)
                            .frame(width: 34)
                            .accessibilityLabel(tool.name)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(tool.name)
                                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(toolEnabled ? ThemeColor.kText : ThemeColor.kTextDisabled)
                                if !tool.description.isEmpty, tool.description != tool.name {
                                    Text(tool.description)
                                        .font(.system(size: 12))
                                        .foregroundStyle(ThemeColor.kTextSubtle)
                                        .lineLimit(2)
                                }
                            }
                            Spacer(minLength: 8)
                            toolAccessBadge(isReadOnly: tool.isReadOnly)
                        }
                        .padding(.vertical, 3)
                    }
                }
                .padding(.top, 2)
                .padding(.leading, 4)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func statusLine(_ server: MCPServerConfig, isSyncing: Bool, isSigningIn: Bool, isExpanded: Bool) -> some View {
        if isSigningIn {
            Text(NSLocalizedString("正在浏览器中等待 OAuth 授权完成…", comment: ""))
                .font(.system(size: 12.5))
                .foregroundStyle(ThemeColor.kTextSubtle)
        } else if isSyncing {
            Text(NSLocalizedString("正在同步工具列表…", comment: ""))
                .font(.system(size: 12.5))
                .foregroundStyle(ThemeColor.kTextSubtle)
        } else if let error = server.lastError, !error.isEmpty {
            Text(error)
                .font(.system(size: 12.5))
                .foregroundStyle(server.requiresAuth ? ThemeColor.kWarning : ThemeColor.kTextNegative)
                .fixedSize(horizontal: false, vertical: true)
        } else if server.lastSyncedAt != nil {
            if server.cachedTools.isEmpty && !server.supportsResources {
                Text(NSLocalizedString("已连接，未发现可用工具", comment: ""))
                    .font(.system(size: 12.5))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
            } else if server.cachedTools.isEmpty && server.supportsResources {
                Text(String(format: NSLocalizedString("已连接，支持读取 %d 项资源", comment: ""), server.cachedResources.count))
                    .font(.system(size: 12.5))
                    .foregroundStyle(ThemeColor.kTextSubtle)
            } else {
                Button {
                    if isExpanded {
                        expandedIDs.remove(server.id)
                    } else {
                        expandedIDs.insert(server.id)
                    }
                } label: {
                    HStack(spacing: 4) {
                        let enabledCount = server.enabledToolCount
                        let totalCount = server.cachedTools.count
                        let summary: String = enabledCount == totalCount
                            ? String(format: NSLocalizedString("已发现 %d 个工具", comment: ""), totalCount)
                            : String(format: NSLocalizedString("已启用 %d / %d 个工具", comment: ""), enabledCount, totalCount)
                        Text(summary)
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
            Text(NSLocalizedString("尚未同步工具", comment: ""))
                .font(.system(size: 12.5))
                .foregroundStyle(ThemeColor.kTextSubtlest)
        }
    }

    private func transportBadge(_ server: MCPServerConfig) -> some View {
        let badgeText: String
        switch server.transport {
        case .stdio: badgeText = "stdio"
        case .http: badgeText = server.preferLegacySSE ? "SSE" : "HTTP"
        }
        return Text(badgeText)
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

    private func authBadge(_ status: MCPAuthStatus) -> AnyView? {
        switch status {
        case .none:
            return nil
        case .authorized:
            return AnyView(
                Text(NSLocalizedString("已登录", comment: ""))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextPositive)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1)
                    .background(ThemeColor.kBackgroundPositiveSubtle, in: Capsule())
            )
        case .required:
            return AnyView(
                Text(NSLocalizedString("需登录", comment: ""))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ThemeColor.kWarning)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1)
                    .background(ThemeColor.kBackgroundWarningSubtle, in: Capsule())
            )
        case .expired:
            return AnyView(
                Text(NSLocalizedString("授权已过期", comment: ""))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ThemeColor.kWarning)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1)
                    .background(ThemeColor.kBackgroundWarningSubtle, in: Capsule())
            )
        }
    }

    private func toolAccessBadge(isReadOnly: Bool) -> some View {
        Text(NSLocalizedString(isReadOnly ? "只读" : "需确认", comment: ""))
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

    private func serverMoreMenu(_ server: MCPServerConfig, isSyncing: Bool, isSigningIn: Bool, isExpanded: Bool) -> some View {
        var items: [SettingsMoreMenuItem] = [
            .action(NSLocalizedString("编辑", comment: "")) {
                editorTarget = MCPServerEditorTarget(server: server)
            },
            .action(NSLocalizedString("刷新工具列表", comment: ""), disabled: isSyncing || isSigningIn) {
                syncServer(server.id, announceSuccess: true, quietAuthPrompt: false)
            },
        ]
        if server.transport == .http {
            if isSigningIn {
                items.append(.action(NSLocalizedString("取消登录", comment: "")) {
                    cancelSignIn(server.id)
                })
            } else {
                let signInTitle = server.hasOAuthToken
                    ? NSLocalizedString("重新登录授权", comment: "")
                    : NSLocalizedString("OAuth 登录授权", comment: "")
                items.append(.action(signInTitle, disabled: isSyncing) {
                    signInServer(server.id)
                })
            }
            if server.hasOAuthToken {
                items.append(.action(NSLocalizedString("退出登录", comment: ""), disabled: isSigningIn) {
                    signOutServer(server.id)
                })
            }
        }
        if !server.cachedTools.isEmpty {
            items.append(.action(NSLocalizedString(isExpanded ? "收起工具列表" : "查看工具列表", comment: "")) {
                if isExpanded {
                    expandedIDs.remove(server.id)
                } else {
                    expandedIDs.insert(server.id)
                }
            })
        }
        items.append(.divider)
        items.append(.action(NSLocalizedString("删除", comment: ""), destructive: true) {
            pendingDelete = server
        })
        return SettingsMoreMenu(items: items)
            .accessibilityLabel(NSLocalizedString("更多操作", comment: ""))
            .help(NSLocalizedString("更多操作", comment: ""))
    }

    private func reloadServers() async {
        servers = await app.tools.mcpClients.servers()
    }

    private func syncServer(_ id: String, announceSuccess: Bool, quietAuthPrompt: Bool) {
        guard !syncingIDs.contains(id) else { return }
        syncingIDs.insert(id)
        Task {
            defer { syncingIDs.remove(id) }
            do {
                let updated = try await app.tools.mcpClients.syncTools(id)
                await reloadServers()
                if announceSuccess {
                    app.settingsToast.showSuccess(
                        String(format: NSLocalizedString("已同步 %d 个工具", comment: ""), updated.cachedTools.count)
                    )
                }
            } catch is MCPAuthChallengeError {
                await reloadServers()
                if !quietAuthPrompt {
                    app.settingsToast.showError(NSLocalizedString("该 MCP 服务需要登录授权，请点击「登录授权」", comment: ""))
                }
            } catch {
                await reloadServers()
                app.settingsToast.showError(error.localizedDescription)
            }
        }
    }

    private func signInServer(_ id: String) {
        guard !signingInIDs.contains(id) else { return }
        signingInIDs.insert(id)
        Task {
            defer { signingInIDs.remove(id) }
            do {
                let updated = try await app.tools.mcpClients.signIn(id)
                await reloadServers()
                app.settingsToast.showSuccess(
                    String(format: NSLocalizedString("登录成功，已同步 %d 个工具", comment: ""), updated.cachedTools.count)
                )
            } catch is CancellationError {
                await reloadServers()
            } catch {
                await reloadServers()
                app.settingsToast.showError(error.localizedDescription)
            }
        }
    }

    private func cancelSignIn(_ id: String) {
        Task {
            await app.tools.mcpClients.cancelSignIn(id)
            signingInIDs.remove(id)
            await reloadServers()
        }
    }

    private func signOutServer(_ id: String) {
        Task {
            _ = await app.tools.mcpClients.signOut(id)
            await reloadServers()
            app.settingsToast.showSuccess(NSLocalizedString("已退出 MCP 授权登录", comment: ""))
        }
    }

    // MARK: - External MCP Server (Existing)

    @ViewBuilder
    private var externalServerSections: some View {
        Section(NSLocalizedString("外部 MCP", comment: "")) {
            LabeledContent(
                NSLocalizedString("本地连接", comment: ""),
                value: app.isMCPListening ? NSLocalizedString("监听中", comment: "") : NSLocalizedString("未监听", comment: "")
            )
            .onAppear(perform: reloadInstances)
            if let e = app.mcpServerError {
                Text(e).foregroundStyle(ThemeColor.kTextNegative)
            }
        }
        if let issued {
            Section(String(format: NSLocalizedString("新实例“%@”的配置（凭据只显示这一次）", comment: ""), issued.name)) {
                Text(Self.configSnippet(credential: issued.credential))
                    .font(.system(size: 14, design: .monospaced))
                    .textSelection(.enabled)
                HStack(spacing: 12) {
                    SettingsButton(NSLocalizedString("复制配置", comment: "")) {
                        ClipboardAccess.copyConcealed(Self.configSnippet(credential: issued.credential))
                        app.settingsToast.showSuccess(NSLocalizedString("已复制", comment: ""))
                    }
                    SettingsButton(NSLocalizedString("我已保存", comment: "")) { self.issued = nil }
                    Spacer()
                }
            }
        }
        Section(NSLocalizedString("MCP 实例", comment: "")) {
            ForEach($instances) { $inst in
                VStack(alignment: .leading) {
                    HStack {
                        Text(inst.name).textStyle(.button)
                        Spacer()
                        SettingsButton(NSLocalizedString("撤销 MCP 授权", comment: ""), role: .destructive) {
                            do {
                                try MCPInstanceStore(app.store).delete(inst.id)
                                reloadInstances()
                                app.settingsToast.showSuccess(NSLocalizedString("已撤销 MCP 授权", comment: ""))
                            } catch {
                                app.settingsToast.showError(error.localizedDescription)
                            }
                        }
                    }
                    Toggle(NSLocalizedString("启用", comment: ""), isOn: $inst.enabled).onChange(of: inst.enabled) { saveInstance(inst) }
                    Toggle(NSLocalizedString("只读", comment: ""), isOn: $inst.readOnly).onChange(of: inst.readOnly) { saveInstance(inst) }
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
                    NSLocalizedString("实例名称", comment: ""),
                    text: $newName,
                    prompt: Text(String(format: NSLocalizedString("留空则命名为“%@”", comment: ""), NSLocalizedString("MCP 客户端", comment: "")))
                )
                SettingsButton(NSLocalizedString("创建", comment: "")) {
                    do {
                        let (inst, cred) = try app.gateway.register(
                            name: newName.isEmpty ? NSLocalizedString("MCP 客户端", comment: "") : newName
                        )
                        issued = (inst.name, cred)
                        newName = ""
                        reloadInstances()
                        app.settingsToast.showSuccess(NSLocalizedString("已创建 MCP 实例", comment: ""))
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
    let onSave: (MCPServerConfig, String?) async throws -> Void
    let close: () -> Void

    @State private var name: String
    @State private var transport: MCPServerTransport
    @State private var command: String
    @State private var argumentsText: String
    @State private var workingDirectory: String
    @State private var environmentText: String
    @State private var url: String
    @State private var preferLegacySSE: Bool
    @State private var headersText: String
    @State private var showAdvancedOAuth: Bool
    @State private var oauthClientID: String
    @State private var oauthClientSecret: String
    @State private var clearExistingSecret: Bool
    @State private var oauthScopesText: String
    @State private var oauthCallbackPortText: String
    @State private var envFocused = false
    @State private var headersFocused = false
    @State private var errorMessage: String?
    @State private var saving = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var isNew: Bool { initialServer == nil }
    private var hasSavedSecret: Bool { initialServer?.oauthConfig.hasClientSecret == true && !clearExistingSecret }

    init(
        initialServer: MCPServerConfig?,
        onSave: @escaping (MCPServerConfig, String?) async throws -> Void,
        close: @escaping () -> Void
    ) {
        self.initialServer = initialServer
        self.onSave = onSave
        self.close = close
        _name = State(initialValue: initialServer?.name ?? "")
        _transport = State(initialValue: initialServer?.transport ?? .http)
        _command = State(initialValue: initialServer?.command ?? "")
        _argumentsText = State(initialValue: MCPConfigImporter.formatArguments(initialServer?.arguments ?? []))
        _workingDirectory = State(initialValue: initialServer?.workingDirectory ?? "")
        _environmentText = State(initialValue: MCPConfigImporter.formatKeyValueLines(initialServer?.environment ?? [:], separator: "="))
        _url = State(initialValue: initialServer?.url ?? "")
        _preferLegacySSE = State(initialValue: initialServer?.preferLegacySSE ?? false)
        _headersText = State(initialValue: MCPConfigImporter.formatKeyValueLines(initialServer?.headers ?? [:], separator: ": "))
        let oauth = initialServer?.oauthConfig ?? .init()
        _showAdvancedOAuth = State(initialValue: !oauth.isEmpty)
        _oauthClientID = State(initialValue: oauth.clientID ?? "")
        _oauthClientSecret = State(initialValue: "")
        _clearExistingSecret = State(initialValue: false)
        _oauthScopesText = State(initialValue: oauth.scopes.joined(separator: " "))
        _oauthCallbackPortText = State(initialValue: oauth.callbackPort.map(String.init) ?? "")
    }

    var body: some View {
        SettingsDialogScaffold(
            title: NSLocalizedString(isNew ? "添加 MCP 服务" : "编辑 MCP 服务", comment: ""),
            width: 560,
            primaryTitle: NSLocalizedString(saving ? "保存中…" : "保存", comment: ""),
            primaryDisabled: saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            primaryAction: { Task { await save() } },
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: { if !saving { close() } }
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if isNew {
                        presetBar
                    }

                    VStack(spacing: 0) {
                        cardRow {
                            SettingsTextField(
                                NSLocalizedString("名称", comment: ""),
                                text: $name,
                                prompt: Text("Figma")
                            )
                        }
                        cardSeparator
                        cardRow {
                            HStack(spacing: 24) {
                                Text(NSLocalizedString("传输方式", comment: ""))
                                Spacer(minLength: 24)
                                SettingsSegmentedControl(
                                    selection: $transport,
                                    options: [
                                        (.http, NSLocalizedString("远程 HTTP / SSE", comment: "")),
                                        (.stdio, NSLocalizedString("本地命令 (stdio)", comment: "")),
                                    ],
                                    identifier: "mcp-transport-picker",
                                    accessibilityLabel: NSLocalizedString("传输方式", comment: "")
                                )
                                .fixedSize(horizontal: true, vertical: false)
                            }
                        }

                        if transport == .stdio {
                            cardSeparator
                            cardRow {
                                SettingsTextField(
                                    NSLocalizedString("启动命令", comment: ""),
                                    text: $command,
                                    prompt: Text("npx")
                                )
                            }
                            cardSeparator
                            cardRow {
                                SettingsTextField(
                                    NSLocalizedString("命令参数", comment: ""),
                                    text: $argumentsText,
                                    prompt: Text("-y @modelcontextprotocol/server-filesystem ~/Documents")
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
                                    Text(NSLocalizedString("环境变量（每行 KEY=VALUE，可选）", comment: ""))
                                        .font(.system(size: 13))
                                        .foregroundStyle(ThemeColor.kTextSubtle)
                                    SettingsMultilineTextEditor(
                                        text: $environmentText,
                                        isFocused: $envFocused,
                                        placeholder: "API_KEY=your-token",
                                        accessibilityLabel: NSLocalizedString("环境变量", comment: ""),
                                        accessibilityIdentifier: "mcp-env-editor",
                                        minHeight: 72
                                    )
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .settingsInputChrome(scheme: scheme, focused: envFocused, cornerRadius: 10)
                                }
                            }
                        } else {
                            cardSeparator
                            cardRow {
                                SettingsTextField(
                                    NSLocalizedString("服务地址", comment: ""),
                                    text: $url,
                                    prompt: Text("https://mcp.figma.com/mcp")
                                )
                            }
                            cardSeparator
                            cardRow {
                                Toggle(NSLocalizedString("优先使用旧版 SSE 连接", comment: ""), isOn: $preferLegacySSE)
                                    .toggleStyle(.settingsSwitch)
                            }
                            cardSeparator
                            cardRow {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(NSLocalizedString("请求头（每行 Header: Value，可选；OAuth 服务通常留空）", comment: ""))
                                        .font(.system(size: 13))
                                        .foregroundStyle(ThemeColor.kTextSubtle)
                                    SettingsMultilineTextEditor(
                                        text: $headersText,
                                        isFocused: $headersFocused,
                                        placeholder: "Authorization: Bearer your-token",
                                        accessibilityLabel: NSLocalizedString("请求头", comment: ""),
                                        accessibilityIdentifier: "mcp-headers-editor",
                                        minHeight: 72
                                    )
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .settingsInputChrome(scheme: scheme, focused: headersFocused, cornerRadius: 10)
                                }
                            }
                            cardSeparator
                            cardRow {
                                VStack(alignment: .leading, spacing: 8) {
                                    Button {
                                        showAdvancedOAuth.toggle()
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(mingCute: showAdvancedOAuth ? "chevron.down" : "chevron.right")
                                                .resizable()
                                                .scaledToFit()
                                                .frame(width: 11, height: 11)
                                                .foregroundStyle(ThemeColor.kTextSubtle)
                                            Text(NSLocalizedString("OAuth 高级设置（可选）", comment: ""))
                                                .font(.system(size: 13, weight: .medium))
                                                .foregroundStyle(ThemeColor.kText)
                                            Spacer()
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.pressless)

                                    if showAdvancedOAuth {
                                        Text(NSLocalizedString("多数支持 OAuth 的 MCP 服务会自动发现并完成注册，无需填写以下内容；仅在服务不支持动态注册或需要自定义应用凭据时填写", comment: ""))
                                            .font(.system(size: 12))
                                            .foregroundStyle(ThemeColor.kTextSubtle)
                                            .fixedSize(horizontal: false, vertical: true)

                                        SettingsTextField(
                                            "Client ID",
                                            text: $oauthClientID,
                                            prompt: Text(NSLocalizedString("可选，留空自动动态注册", comment: ""))
                                        )
                                        SettingsSecureField(
                                            "Client Secret",
                                            text: $oauthClientSecret,
                                            prompt: Text(hasSavedSecret
                                                ? NSLocalizedString("已安全保存在钥匙串，留空保持不变", comment: "")
                                                : NSLocalizedString("可选，将安全存入钥匙串", comment: ""))
                                        )
                                        if hasSavedSecret {
                                            HStack {
                                                Spacer()
                                                Button(NSLocalizedString("清除已保存的 Client Secret", comment: "")) {
                                                    clearExistingSecret = true
                                                    oauthClientSecret = ""
                                                }
                                                .buttonStyle(.pressless)
                                                .font(.system(size: 12))
                                                .foregroundStyle(ThemeColor.kTextNegative)
                                            }
                                        }
                                        SettingsTextField(
                                            NSLocalizedString("授权范围 (Scopes)", comment: ""),
                                            text: $oauthScopesText,
                                            prompt: Text(NSLocalizedString("可选，空格分隔，如 mcp:connect", comment: ""))
                                        )
                                        SettingsTextField(
                                            NSLocalizedString("回调端口", comment: ""),
                                            text: $oauthCallbackPortText,
                                            prompt: Text(NSLocalizedString("可选，留空自动分配本地端口", comment: ""))
                                        )
                                    }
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
            .frame(maxHeight: 480)
        }
        .labeledContentStyle(SettingsLabelStyle())
    }

    private var presetBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(NSLocalizedString("快速填入常用服务", comment: ""))
                .font(.system(size: 12.5))
                .foregroundStyle(ThemeColor.kTextSubtle)
            HStack(spacing: 8) {
                ForEach(MCPServerPreset.builtIn) { preset in
                    Button {
                        name = preset.name
                        transport = preset.transport
                        url = preset.url ?? ""
                        command = preset.command ?? ""
                        argumentsText = MCPConfigImporter.formatArguments(preset.arguments)
                        preferLegacySSE = false
                    } label: {
                        Text(preset.name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(ThemeColor.kText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(SolidWindowPalette.settingsButtonBackground(scheme), in: Capsule())
                            .overlay {
                                Capsule()
                                    .strokeBorder(SolidWindowPalette.settingsButtonBorder(scheme, contrast: contrast), lineWidth: 1)
                                    .allowsHitTesting(false)
                            }
                    }
                    .buttonStyle(.pressless)
                }
                Spacer(minLength: 0)
            }
        }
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

        var parsedPort: Int?
        let trimmedPort = oauthCallbackPortText.trimmingCharacters(in: .whitespacesAndNewlines)
        if transport == .http && !trimmedPort.isEmpty {
            guard let port = Int(trimmedPort), (1024...65535).contains(port) else {
                errorMessage = NSLocalizedString("OAuth 回调端口需在 1024 至 65535 之间", comment: "")
                return
            }
            parsedPort = port
        }

        let trimmedSecret = oauthClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let secretUpdate: String?
        if transport != .http {
            secretUpdate = nil
        } else if !trimmedSecret.isEmpty {
            secretUpdate = trimmedSecret
        } else if clearExistingSecret {
            secretUpdate = ""
        } else {
            secretUpdate = nil
        }

        let scopes = oauthScopesText
            .split(whereSeparator: { $0.isWhitespace || $0 == "," })
            .map(String.init)
        let oauthConfig = transport == .http
            ? MCPOAuthConfig(
                clientID: oauthClientID,
                hasClientSecret: !trimmedSecret.isEmpty || hasSavedSecret,
                scopes: scopes,
                callbackPort: parsedPort
            )
            : MCPOAuthConfig()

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
            headers: transport == .http ? MCPConfigImporter.parseKeyValueLines(headersText, preferredSeparator: ":") : [:],
            preferLegacySSE: transport == .http ? preferLegacySSE : false,
            oauthConfig: oauthConfig
        )
        do {
            try draft.validate()
            try await onSave(draft, secretUpdate)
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
        "figma": {
          "url": "https://mcp.figma.com/mcp"
        },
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

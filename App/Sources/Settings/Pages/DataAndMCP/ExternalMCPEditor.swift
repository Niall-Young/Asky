import Contracts
import SwiftUI
import Theme
import ToolService

struct MCPField: Identifiable {
    let id = UUID()
    var key = ""
    var value = ""

    var isBlank: Bool {
        key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct MCPDraft {
    var name = ""
    var kind = ExternalMCPTransportKind.local
    var command = ""
    var url = ""
    var clientID = ""
    var scopes = ""
    private var hadOAuth = false
    var arguments: [MCPField] = []
    var environment: [MCPField] = []
    var headers: [MCPField] = []

    init() {}

    init(_ server: ParsedExternalMCPServer) {
        let c = server.config
        name = c.name
        kind = c.kind
        command = c.command
        url = c.url
        clientID = c.oauth?.clientID ?? ""
        scopes = c.oauth?.scopes.joined(separator: " ") ?? ""
        hadOAuth = c.oauth != nil
        arguments = c.args.map { MCPField(value: $0) }
        environment = c.envKeys.map { MCPField(key: $0, value: server.secrets.env[$0] ?? "") }
        headers = c.headerKeys.map { MCPField(key: $0, value: server.secrets.headers[$0] ?? "") }
    }

    var incomplete: Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        (kind == .local ? command : url).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isBlank: Bool {
        [name, command, url, clientID, scopes].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } &&
        arguments.allSatisfy(\.isBlank) && environment.allSatisfy(\.isBlank) && headers.allSatisfy(\.isBlank)
    }

    func server() throws -> ParsedExternalMCPServer {
        var values: [String: String] = [:]
        for field in kind == .local ? environment : headers where !field.isBlank {
            let key = field.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, values[key] == nil else { throw ExternalMCPConfigJSON.invalid }
            values[key] = field.value
        }
        let client = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let requested = scopes.split(whereSeparator: \.isWhitespace).map(String.init)
        // An explicit empty config resets a previously configured static client to automatic registration.
        let oauth = kind == .remote && (hadOAuth || !client.isEmpty || !requested.isEmpty)
            ? ExternalMCPOAuthConfig(clientID: client.isEmpty ? nil : client, scopes: requested) : nil
        return ParsedExternalMCPServer(config: .init(name: name, kind: kind, command: command,
                                                     args: arguments.map(\.value), url: url, oauth: oauth),
                                       secrets: kind == .local ? .init(env: values) : .init(headers: values))
    }
}

struct ExternalMCPEditor: View, Equatable {
    let app: AppModel
    let id: String?
    let state: MCPServerState
    @State private var showsCustomOAuth = false
    @State private var initialURL = ""
    @State private var draft = MCPDraft()
    @State private var initialJSON: String?
    @State private var saving = false
    @State private var loaded = false
    @State private var deleting = false
    @State private var errorText: String?

    // Other servers publish through the same snapshot. Compare only this editor’s inputs.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.app === rhs.app && lhs.id == rhs.id && lhs.state == rhs.state
    }

    private var title: String { id == nil ? L10n.text("添加 MCP 服务") : L10n.text("编辑 MCP 服务") }
    private var manager: ExternalMCPManager { app.tools.externalMCP }

    var body: some View {
        SettingsPageScaffold {
            SettingsSubpageHeader(title: title, onBack: back)
        } content: {
            SettingsForm {
                if let id, state.showsAuthorizationBanner {
                    Section(L10n.text("授权")) {
                        ExternalMCPAuthorizationRow(app: app, state: state, id: id)
                    }
                }
                Section(L10n.text("配置")) {
                    if let id {
                        Toggle(L10n.text("启用"), isOn: enabledBinding(id))
                            .disabled(state.authorizing)
                    }
                    formFields
                        .disabled(!loaded || state.authorizing)
                    HStack(spacing: SettingsMetrics.rowSpacing) {
                        if id != nil {
                            SettingsRowActions(items: [
                                .action(L10n.text("删除"), icon: "trash") { deleting = true }
                            ])
                            .opacity(0.7)
                        }
                        if let errorText { errorLabel(errorText) }
                        Spacer()
                        if let id {
                            ExternalMCPAuthorizationActions(app: app, state: state, id: id)
                        }
                        SettingsButton(L10n.text("编辑 JSON"), action: openJSON)
                            .accessibilityIdentifier("external-mcp-edit-json")
                            .disabled(!loaded || state.authorizing)
                        SettingsButton(id == nil ? L10n.text("添加") : L10n.text("保存"),
                                       isLoading: saving, isProminent: true, action: save)
                            .disabled(!loaded || draft.incomplete || state.authorizing)
                    }
                }
                if let id, !state.showsAuthorizationBanner || state.isConnected {
                    Section {
                        ExternalMCPToolsSection(app: app, state: state, id: id)
                            .equatable()
                    } header: {
                        ExternalMCPToolsHeader(app: app, state: state, id: id)
                    }
                }
            }
            .disabled(saving)
        }
        .appDialog(L10n.text("删除此 MCP 服务？"), isPresented: $deleting, message: state.name,
                   buttons: [L10n.text("删除"), L10n.text("取消")], destructive: true) { response in
            guard response == 0, let id else { return }
            Task {
                do {
                    try await manager.delete(id: id)
                    back()
                } catch { app.settingsToast.showError(error.localizedDescription) }
            }
        }
        .settingsDialog(isPresented: initialJSON != nil) {
            if let initialJSON {
                ExternalMCPJSONDialog(text: initialJSON, kind: draft.kind, editing: id != nil, save: { entries in
                    try await manager.save(entries, replacing: id)
                    self.initialJSON = nil
                    await finishSave(entries, reloadDraft: true)
                }, close: { self.initialJSON = nil })
            }
        }
        .task {
            guard !loaded else { return }
            do {
                if let id {
                    draft = MCPDraft(try await manager.server(id: id))
                    initialURL = draft.url
                }
                showsCustomOAuth = !draft.clientID.isEmpty || !draft.scopes.isEmpty
                loaded = true
            } catch { errorText = error.localizedDescription }
        }
    }

    private func enabledBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { state.enabled }, set: { value in
            Task {
                do { try await manager.setEnabled(value, id: id) }
                catch { app.settingsToast.showError(error.localizedDescription) }
            }
        })
    }

    @ViewBuilder private var formFields: some View {
        SettingsTextField(L10n.text("名称"), text: $draft.name, prompt: Text(verbatim: "github"))
        LabeledContent(L10n.text("类型")) {
            SettingsSegmentedControl(selection: $draft.kind,
                                     options: [(.local, L10n.text("本地")), (.remote, L10n.text("远程"))],
                                     accessibilityLabel: L10n.text("类型"))
                .fixedSize()
        }
        if draft.kind == .local {
            SettingsTextField(L10n.text("命令"), text: $draft.command, prompt: Text(verbatim: "npx"))
            fields(L10n.text("参数"), rows: $draft.arguments)
            fields(L10n.text("环境变量"), rows: $draft.environment, keyLabel: L10n.text("变量名"))
        } else {
            SettingsTextField("URL", text: $draft.url, prompt: Text(verbatim: "https://example.com/mcp"))
            fields(L10n.text("请求头"), rows: $draft.headers, keyLabel: L10n.text("请求头名称"))
            if id == nil, !draft.headers.contains(where: { $0.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "authorization" }) {
                Text(L10n.text("支持 OAuth 的远程服务在添加后会自动打开浏览器登录"))
                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
            }
            if showsCustomOAuth {
                SettingsTextField("Client ID", text: $draft.clientID)
                SettingsTextField("Scopes", text: $draft.scopes, prompt: Text(verbatim: "read write"))
            }
        }
    }

    private func fields(_ title: String, rows: Binding<[MCPField]>, keyLabel: String? = nil) -> some View {
        VStack(spacing: 12) {
            HStack {
                Text(title)
                Spacer()
                SettingsIconButton(systemImage: "plus") { rows.wrappedValue.append(MCPField()) }
                    .settingsTrailingIcon()
                    .accessibilityLabel(L10n.text("添加") + " " + title)
            }
            .frame(minHeight: SettingsMetrics.rowMinHeight)
            ForEach(rows) { $row in
                HStack(spacing: 10) {
                    if let keyLabel {
                        SettingsInputField(keyLabel, text: $row.key)
                        MCPSecretInput(text: $row.value)
                    } else {
                        SettingsInputField(title, text: $row.value)
                    }
                    SettingsIconButton(systemImage: "trash") {
                        rows.wrappedValue.removeAll { $0.id == row.id }
                    }
                    .settingsTrailingIcon()
                    .accessibilityLabel(L10n.text("删除") + " " + title)
                }
            }
        }
    }

    private func errorLabel(_ message: String) -> some View {
        Text(message).font(.system(size: SettingsMetrics.errorTextSize)).foregroundStyle(ThemeColor.kTextNegative)
    }

    private func openJSON() {
        do {
            initialJSON = try draft.isBlank ? "" : ExternalMCPConfigJSON.serialize([draft.server()])
            errorText = nil
        } catch { errorText = error.localizedDescription }
    }

    private func back() {
        let route = id.map { DataAndMCPRoute.editExternalMCP(id: $0) } ?? .addExternalMCP
        if app.settingsRouter.dataAndMCPPath.last == route { app.settingsRouter.dataAndMCPPath.removeLast() }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        errorText = nil
        Task {
            defer { saving = false }
            do {
                let entry = try draft.server()
                try await manager.save([entry], replacing: id)
                await finishSave([entry], reloadDraft: false)
            } catch { errorText = error.localizedDescription }
        }
    }

    @MainActor private func finishSave(_ entries: [ParsedExternalMCPServer], reloadDraft: Bool) async {
        let targetID = id ?? (entries.count == 1 ? entries[0].config.id : nil)
        let savedURL = entries.count == 1 ? entries[0].config.url : nil
        let shouldAutoAuthorize = id == nil || (savedURL != nil && savedURL != initialURL)
        if let targetID {
            let snapshot = await manager.snapshot()
            if case .needsAuthorization = snapshot.statuses[targetID] {
                if id == nil {
                    let route = DataAndMCPRoute.editExternalMCP(id: targetID)
                    if app.settingsRouter.dataAndMCPPath.last == .addExternalMCP {
                        app.settingsRouter.dataAndMCPPath[app.settingsRouter.dataAndMCPPath.count - 1] = route
                    } else {
                        app.settingsRouter.dataAndMCPPath.append(route)
                    }
                } else {
                    if reloadDraft, let refreshed = try? await manager.server(id: targetID) {
                        draft = MCPDraft(refreshed)
                        showsCustomOAuth = !draft.clientID.isEmpty || !draft.scopes.isEmpty
                    }
                    if let savedURL { initialURL = savedURL }
                }
                if shouldAutoAuthorize {
                    MCPServerState.startAuthorization(app, id: targetID)
                }
                return
            }
        }
        back()
    }
}

struct ExternalMCPJSONDialog: View {
    @State var text: String
    let kind: ExternalMCPTransportKind
    let editing: Bool
    let save: ([ParsedExternalMCPServer]) async throws -> Void
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var focused = false
    @State private var saving = false
    @State private var errorText: String?

    var body: some View {
        SettingsDialogScaffold(
            title: L10n.text("编辑 JSON"),
            width: SettingsMetrics.dialogWidthStandard,
            primaryTitle: saving ? L10n.text("保存中…") : (editing ? L10n.text("保存") : L10n.text("添加")),
            primaryDisabled: saving || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            primaryAction: submit,
            cancelTitle: L10n.text("取消"),
            close: { if !saving { close() } }
        ) {
            VStack(alignment: .leading, spacing: 8) {
                SettingsMultilineTextEditor(
                    text: $text, isFocused: $focused,
                    placeholder: kind == .local
                        ? #"{"mcpServers":{"github":{"command":"npx","args":[]}}}"#
                        : #"{"mcpServers":{"github":{"url":"https://example.com/mcp"}}}"#,
                    accessibilityLabel: L10n.text("编辑 JSON"), scrollsContent: true
                )
                .frame(height: 280)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .settingsInputChrome(scheme: scheme, focused: focused)
                .disabled(saving)
                .onChange(of: text) { _, _ in errorText = nil }
                if let errorText {
                    Text(errorText)
                        .font(.system(size: SettingsMetrics.errorTextSize))
                        .foregroundStyle(ThemeColor.kTextNegative)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func submit() {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let entries = try ExternalMCPConfigJSON.parse(text)
                guard !editing || entries.count == 1 else {
                    throw ToolError(.invalidArguments, L10n.text("表单或编辑模式仅支持一个 MCP 服务"))
                }
                try await save(entries)
            } catch { errorText = error.localizedDescription }
        }
    }
}

private struct MCPSecretInput: View {
    @Binding var text: String
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SecureField(L10n.text("值"), text: $text, prompt: Text(L10n.text("值")))
            .labelsHidden().textFieldStyle(.plain).focused($focused)
            .settingsInputSurface(scheme: scheme, focused: focused)
    }
}

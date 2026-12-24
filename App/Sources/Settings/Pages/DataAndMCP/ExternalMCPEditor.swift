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

struct ExternalMCPDetail: View {
    let app: AppModel
    let id: String
    let state: MCPServerState
    let back: () -> Void
    private enum Dialog {
        case configuration(ParsedExternalMCPServer)
        case authorization
    }

    @State private var dialog: Dialog?
    @State private var deleting = false

    var body: some View {
        SettingsPageScaffold(iconAction: SettingsPageIconAction(
            image: Image(mingCute: "trash"), title: L10n.text("删除"), identifier: "external-mcp-delete",
            action: { deleting = true }
        )) {
            SettingsSubpageHeader(title: state.name, onBack: back)
        } content: {
            SettingsForm {
                Section {
                    Toggle(L10n.text("启用"), isOn: enabled)
                        .disabled(state.authorizing)
                    SettingsNavigationRow(L10n.text("配置"), action: configure)
                        .disabled(state.authorizing)
                    if state.supportsOAuth {
                        SettingsNavigationRow(L10n.text("授权登录"), value: state.authorizationSummary) {
                            dialog = .authorization
                        }
                    }
                }
                if state.showsTools {
                    Section {
                        ExternalMCPToolsSection(app: app, state: state, id: id)
                            .equatable()
                    } header: {
                        ExternalMCPToolsHeader(app: app, state: state, id: id)
                    }
                }
            }
        }
        .settingsDialog(isPresented: dialog != nil) {
            switch dialog {
            case .configuration(let server):
                ExternalMCPEditor(app: app, server: server) { dialog = nil }
            case .authorization:
                ExternalMCPAuthorizationDialog(app: app, state: state, id: id) { dialog = nil }
            case nil:
                EmptyView()
            }
        }
        .appDialog(L10n.text("删除此 MCP 服务？"), isPresented: $deleting, message: state.name,
                   buttons: [L10n.text("删除"), L10n.text("取消")], destructive: true) { response in
            guard response == 0 else { return }
            Task {
                do {
                    try await app.tools.externalMCP.delete(id: id)
                    if app.settingsRouter.dataAndMCPPath.last == .editExternalMCP(id: id) { back() }
                } catch { app.settingsToast.showError(error.localizedDescription) }
            }
        }
    }

    private func configure() {
        Task {
            do {
                let server = try await app.tools.externalMCP.server(id: id)
                guard app.settingsRouter.dataAndMCPPath.last == .editExternalMCP(id: id) else { return }
                dialog = .configuration(server)
            } catch { app.settingsToast.showError(error.localizedDescription) }
        }
    }

    private var enabled: Binding<Bool> {
        Binding(get: { state.enabled }, set: { value in
            Task {
                do { try await app.tools.externalMCP.setEnabled(value, id: id) }
                catch { app.settingsToast.showError(error.localizedDescription) }
            }
        })
    }
}

struct ExternalMCPEditor: View {
    let app: AppModel
    let id: String?
    let close: () -> Void
    private let showsCustomOAuth: Bool
    private let initialURL: String
    @State private var draft: MCPDraft
    @State private var initialJSON: String?
    @State private var saving = false
    @State private var errorText: String?
    @State private var formHeight: CGFloat = 226

    init(app: AppModel, server: ParsedExternalMCPServer? = nil, close: @escaping () -> Void) {
        self.app = app
        self.id = server?.config.id
        self.close = close
        let draft = server.map(MCPDraft.init) ?? MCPDraft()
        _draft = State(initialValue: draft)
        initialURL = draft.url
        showsCustomOAuth = !draft.clientID.isEmpty || !draft.scopes.isEmpty
    }

    private var manager: ExternalMCPManager { app.tools.externalMCP }

    var body: some View {
        if id == nil {
            addPage.settingsDialog(isPresented: initialJSON != nil) { jsonDialog }
        } else if initialJSON != nil {
            // Replace the card in the same overlay. Cancel restores the unsaved form.
            jsonDialog
        } else {
            configurationDialog
        }
    }

    private var addPage: some View {
        SettingsPageScaffold {
            SettingsSubpageHeader(title: L10n.text("添加 MCP 服务"), onBack: close)
        } content: {
            SettingsForm {
                Section(L10n.text("配置")) {
                    formFields
                    HStack(spacing: SettingsMetrics.rowSpacing) {
                        if let errorText { errorLabel(errorText) }
                        Spacer()
                        SettingsButton(L10n.text("编辑 JSON"), action: openJSON)
                            .accessibilityIdentifier("external-mcp-edit-json")
                        SettingsButton(L10n.text("添加"), isLoading: saving, isProminent: true, action: save)
                            .disabled(draft.incomplete)
                    }
                }
            }
            .disabled(saving)
        }
    }

    private var configurationDialog: some View {
        SettingsDialogScaffold(
            title: L10n.text("配置"),
            width: SettingsMetrics.dialogWidthStandard,
            primaryTitle: saving ? L10n.text("保存中…") : L10n.text("保存"),
            primaryDisabled: saving || draft.incomplete,
            primaryAction: save,
            cancelTitle: L10n.text("取消"),
            close: { if !saving { close() } },
            leadingLink: SettingsDialogLink(title: L10n.text("编辑 JSON"), identifier: "external-mcp-edit-json",
                                            disabled: saving, action: openJSON)
        ) {
            VStack(alignment: .leading, spacing: 8) {
                SettingsDialogCard {
                    AskyScrollView {
                        VStack(spacing: 0) { formFields }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { formHeight = $0 }
                    }
                    .frame(height: min(formHeight, 360))
                }
                .disabled(saving)
                if let errorText { errorLabel(errorText).lineLimit(3).help(errorText) }
            }
        }
        .labeledContentStyle(SettingsLabelStyle())
    }

    @ViewBuilder private var jsonDialog: some View {
        if let initialJSON {
            ExternalMCPJSONDialog(text: initialJSON, kind: draft.kind, editing: id != nil, save: { entries in
                try await manager.save(entries, replacing: id)
                await finishSave(entries)
            }, close: { self.initialJSON = nil })
        }
    }

    @ViewBuilder private func fieldRow<Content: View>(first: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        if id == nil {
            content()
        } else {
            if !first { SettingsCardDivider() }
            content().settingsCardRow()
        }
    }

    @ViewBuilder private var formFields: some View {
        fieldRow(first: true) {
            SettingsTextField(L10n.text("名称"), text: $draft.name, prompt: Text(verbatim: "github"))
        }
        fieldRow {
            LabeledContent(L10n.text("类型")) {
                SettingsSegmentedControl(selection: $draft.kind,
                                         options: [(.local, L10n.text("本地")), (.remote, L10n.text("远程"))],
                                         accessibilityLabel: L10n.text("类型"))
                    .fixedSize()
            }
        }
        if draft.kind == .local {
            fieldRow { SettingsTextField(L10n.text("命令"), text: $draft.command, prompt: Text(verbatim: "npx")) }
            fieldRow { fields(L10n.text("参数"), rows: $draft.arguments) }
            fieldRow { fields(L10n.text("环境变量"), rows: $draft.environment, keyLabel: L10n.text("变量名")) }
        } else {
            fieldRow { SettingsTextField("URL", text: $draft.url, prompt: Text(verbatim: "https://example.com/mcp")) }
            fieldRow { fields(L10n.text("请求头"), rows: $draft.headers, keyLabel: L10n.text("请求头名称")) }
            if id == nil, !draft.headers.contains(where: { $0.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "authorization" }) {
                Text(L10n.text("支持 OAuth 的远程服务在添加后会自动打开浏览器登录"))
                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
            }
            if showsCustomOAuth {
                fieldRow { SettingsTextField("Client ID", text: $draft.clientID) }
                fieldRow { SettingsTextField("Scopes", text: $draft.scopes, prompt: Text(verbatim: "read write")) }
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

    private func save() {
        guard !saving else { return }
        saving = true
        errorText = nil
        Task {
            defer { saving = false }
            do {
                let entry = try draft.server()
                try await manager.save([entry], replacing: id)
                await finishSave([entry])
            } catch { errorText = error.localizedDescription }
        }
    }

    @MainActor private func finishSave(_ entries: [ParsedExternalMCPServer]) async {
        guard entries.count == 1 else { close(); return }
        let server = entries[0].config
        let targetID = id ?? server.id
        let snapshot = await manager.snapshot()
        guard case .needsAuthorization = snapshot.statuses[targetID] else { close(); return }

        let router = app.settingsRouter
        if id == nil, router.dataAndMCPPath.last == .addExternalMCP {
            router.dataAndMCPPath[router.dataAndMCPPath.count - 1] = .editExternalMCP(id: targetID)
        } else {
            close()
        }
        if id == nil || server.url != initialURL {
            MCPServerState.startAuthorization(app, id: targetID)
        }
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

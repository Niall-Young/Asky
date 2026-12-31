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
    @State private var toggling = false

    var body: some View {
        SettingsPageScaffold(iconAction: SettingsPageIconAction(
            image: Image(mingCute: "trash"), title: L10n.text("删除"), identifier: "external-mcp-delete",
            action: { deleting = true }
        )) {
            HStack(spacing: DSSpacing.sm) {
                SettingsSubpageHeader(title: state.name, onBack: back)
                if state.showsTools {
                    ExternalMCPToolsHeader(app: app, state: state, id: id).padding(.trailing, DSSpacing.sm)
                }
            }
        } content: {
            SettingsPageScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.sectionGap) {
                    DSSectionCard {
                        FeatureSwitchRow(title: L10n.text("启用"), isOn: enabled)
                            .dsInteractionLocked(state.busy || toggling)
                        DSNavigationCell(title: L10n.text("配置"), action: configure).dsInteractionLocked(state.authorizing)
                        if state.supportsOAuth {
                            DSActivitySnapshot(value: state, busy: state.busy, fallback: MCPServerState()) { sample, visible in
                                DSNavigationCell(title: L10n.text("授权登录"), detail: sample.authorizationSummary) {
                                    dialog = .authorization
                                }.dsActivityFade(visible)
                            }
                        }
                    }
                    if state.showsTools {
                        DSFormCardBlock(heading: L10n.text("工具")) {
                            ExternalMCPToolsSection(app: app, state: state, id: id).equatable()
                        }
                    }
                }
                .frame(maxWidth: DSSizing.readingWidth, alignment: .leading).frame(maxWidth: .infinity)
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
        .appDialog(L10n.text("删除此 MCP 服务？"), isPresented: $deleting, details: [state.name], risk: .destructive,
                   buttons: [L10n.text("删除"), L10n.text("取消")]) { response in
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
            guard !toggling, !state.busy else { return }
            toggling = true
            Task {
                defer { toggling = false }
                await MCPServerState.setEnabled(value, app: app, id: id)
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
        if initialJSON != nil {
            // Replace the card in the same overlay. Cancel restores the unsaved form.
            jsonDialog
        } else {
            configurationDialog
        }
    }

    private var configurationDialog: some View {
        DSSettingsDialogTemplate(
            title: id == nil ? L10n.text("添加 MCP 服务") : L10n.text("配置"),
            width: SettingsMetrics.dialogWidthStandard,
            primaryTitle: (id == nil ? L10n.text("添加") : L10n.text("保存")),
            primaryDisabled: saving || draft.incomplete, primaryLoading: saving,
            primaryAction: save,
            cancelTitle: L10n.text("取消"),
            close: { if !saving { close() } },
            leadingLink: SettingsDialogLink(title: L10n.text("编辑 JSON"), identifier: "external-mcp-edit-json",
                                            disabled: saving, action: openJSON)
        ) {
            AskyScrollView {
                DSSectionCard { formFields }
            }
            .frame(height: 360).disabled(saving)
        }
    }

    @ViewBuilder private var jsonDialog: some View {
        if let initialJSON {
            ExternalMCPJSONDialog(text: initialJSON, kind: draft.kind, editing: id != nil, save: { entries in
                try await manager.save(entries, replacing: id)
                await finishSave(entries)
            }, close: { self.initialJSON = nil })
        }
    }

    private func input(_ title: String, text: Binding<String>, prompt: String = "") -> some View {
        DSCell(title: title) {
            DSInput(text: text, placeholder: prompt)
                .frame(width: SettingsMetrics.standardInputWidth).accessibilityLabel(title)
        }
    }

    @ViewBuilder private var formFields: some View {
        input(L10n.text("名称"), text: $draft.name, prompt: "github")
        DSCell(title: L10n.text("类型")) {
            DSSegmentedControl(selection: $draft.kind, options: [(.local, L10n.text("本地")), (.remote, L10n.text("远程"))])
                .fixedSize().accessibilityLabel(L10n.text("类型"))
        }
        if draft.kind == .local {
            input(L10n.text("命令"), text: $draft.command, prompt: "npx")
            fields(L10n.text("参数"), rows: $draft.arguments)
            fields(L10n.text("环境变量"), rows: $draft.environment, keyLabel: L10n.text("变量名"))
        } else {
            input("URL", text: $draft.url, prompt: "https://example.com/mcp")
            fields(L10n.text("请求头"), rows: $draft.headers, keyLabel: L10n.text("请求头名称"))
            if id == nil, !draft.headers.contains(where: { $0.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "authorization" }) {
                DSLabel(L10n.text("支持 OAuth 的远程服务在添加后会自动打开浏览器登录"))
                    .dsTextStyle(.caption, color: DSColor.Text.secondary)
                    .padding(.horizontal, DSSpacing.cardRowHorizontalPadding).padding(.vertical, DSSpacing.sm).dsRowBoundary()
            }
            if showsCustomOAuth {
                input("Client ID", text: $draft.clientID)
                input("Scopes", text: $draft.scopes, prompt: "read write")
            }
        }
    }

    private func fields(_ title: String, rows: Binding<[MCPField]>, keyLabel: String? = nil) -> some View {
        VStack(spacing: DSSpacing.none) {
            DSCell(title: title) {
                DSButton(title: L10n.text("添加") + " " + title, style: .iconOnly, icon: "plus") {
                    rows.wrappedValue.append(MCPField())
                }
            }.transformPreference(DSRowBounds.self) { $0.removeAll() }
            ForEach(rows.wrappedValue) { row in
                let field = rows.dsRow(row)
                HStack(spacing: DSSpacing.sm) {
                    if let keyLabel {
                        DSInput(text: field.key, placeholder: keyLabel)
                        MCPSecretInput(text: field.value)
                    } else {
                        DSInput(text: field.value, placeholder: title)
                    }
                    DSButton(title: L10n.text("删除") + " " + title, style: .iconOnly, icon: "trash") {
                        rows.wrappedValue.removeAll { $0.id == row.id }
                    }
                }
                .padding(.horizontal, DSSpacing.cardRowHorizontalPadding).padding(.bottom, DSSpacing.sm)
            }
        }.dsRowBoundary()
    }

    private func openJSON() {
        do {
            initialJSON = try draft.isBlank ? "" : ExternalMCPConfigJSON.serialize([draft.server()])
        } catch { app.settingsToast.showError(error.localizedDescription) }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let entry = try draft.server()
                try await manager.save([entry], replacing: id)
                await finishSave([entry])
            } catch { app.settingsToast.showError(error.localizedDescription) }
        }
    }

    @MainActor private func finishSave(_ entries: [ParsedExternalMCPServer]) async {
        let snapshot = await manager.snapshot()
        for entry in entries {
            if case .failed(let message) = snapshot.statuses[id ?? entry.config.id] {
                app.settingsToast.showError(message)
                break
            }
        }
        guard entries.count == 1 else { close(); return }
        let server = entries[0].config
        let targetID = id ?? server.id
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
    @Environment(SettingsToastModel.self) private var toast: SettingsToastModel?
    @State var text: String
    let kind: ExternalMCPTransportKind
    let editing: Bool
    let save: ([ParsedExternalMCPServer]) async throws -> Void
    let close: () -> Void
    @State private var hovered = false
    @State private var focused = false
    @State private var saving = false

    var body: some View {
        DSSettingsDialogTemplate(
            title: L10n.text("编辑 JSON"),
            width: SettingsMetrics.dialogWidthStandard,
            primaryTitle: (editing ? L10n.text("保存") : L10n.text("添加")),
            primaryDisabled: saving || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, primaryLoading: saving,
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
                    accessibilityLabel: L10n.text("编辑 JSON"), scrollsContent: true, usesDesignSystemBody: true
                )
                .frame(height: 280)
                .clipShape(DSRadius.shape(DSRadius.md))
                .fieldChrome(focused: focused, hovered: hovered).onHover { hovered = $0 }
                .disabled(saving)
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
            } catch { toast?.showError(error.localizedDescription) }
        }
    }
}

private struct MCPSecretInput: View {
    @Binding var text: String
    @FocusState private var focused: Bool
    @State private var hovered = false

    var body: some View {
        SecureField(L10n.text("值"), text: $text, prompt: Text(L10n.text("值")).foregroundColor(DSColor.Text.placeholder))
            .labelsHidden().textFieldStyle(.plain).focused($focused)
            .focusEffectDisabled().font(Font(DSTypography.Token.control.font)).foregroundStyle(DSColor.Text.primary)
            .offset(y: DSTypography.editorOffset).padding(.horizontal, DSSpacing.sm)
            .frame(height: DSSizing.formInputHeight)
            .fieldChrome(focused: focused, hovered: hovered).onHover { hovered = $0 }
    }
}

import Contracts
import SwiftUI
import Theme
import ToolService

private struct MCPField: Identifiable {
    let id = UUID()
    var key = ""
    var value = ""

    var isBlank: Bool {
        key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

private struct MCPDraft {
    var name = ""
    var kind = ExternalMCPTransportKind.local
    var command = ""
    var url = ""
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
        arguments = c.args.map { MCPField(value: $0) }
        environment = c.envKeys.map { MCPField(key: $0, value: server.secrets.env[$0] ?? "") }
        headers = c.headerKeys.map { MCPField(key: $0, value: server.secrets.headers[$0] ?? "") }
    }

    var incomplete: Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        (kind == .local ? command : url).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isBlank: Bool {
        [name, command, url].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } &&
        arguments.allSatisfy(\.isBlank) && environment.allSatisfy(\.isBlank) && headers.allSatisfy(\.isBlank)
    }

    func server() throws -> ParsedExternalMCPServer {
        var values: [String: String] = [:]
        for field in kind == .local ? environment : headers where !field.isBlank {
            let key = field.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, values[key] == nil else { throw ExternalMCPConfigJSON.invalid }
            values[key] = field.value
        }
        return ParsedExternalMCPServer(config: .init(name: name, kind: kind, command: command,
                                                     args: arguments.map(\.value), url: url),
                                       secrets: kind == .local ? .init(env: values) : .init(headers: values))
    }
}

struct ExternalMCPEditor: View {
    let app: AppModel
    let id: String?
    let status: ExternalMCPServerStatus
    @Environment(\.colorScheme) private var scheme
    @State private var draft = MCPDraft()
    @State private var json = ""
    @State private var jsonMode = false
    @State private var jsonFocused = false
    @State private var originalJSON = ""
    @State private var saving = false
    @State private var loaded = false
    @State private var errorText: String?

    private var title: String { id == nil ? L10n.text("添加 MCP 服务") : L10n.text("编辑 MCP 服务") }
    private var manager: ExternalMCPManager { app.tools.externalMCP }

    var body: some View {
        SettingsPageScaffold {
            SettingsSubpageHeader(title: title, onBack: back)
        } content: {
            SettingsForm {
                Section {
                    if jsonMode {
                        SettingsMultilineTextEditor(text: $json, isFocused: $jsonFocused,
                            placeholder: #"{"mcpServers":{"github":{"command":"npx","args":[]}}}"#,
                            accessibilityLabel: L10n.text("编辑 JSON"), scrollsContent: true)
                            .frame(height: 280)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .settingsInputChrome(scheme: scheme, focused: jsonFocused)
                            .onChange(of: json) { _, _ in errorText = nil }
                    } else {
                        formFields
                    }
                    HStack {
                        if let errorText { errorLabel(errorText) }
                        Spacer()
                        SettingsButton(id == nil ? L10n.text("添加") : L10n.text("保存"),
                                       isLoading: saving, isProminent: true, action: save)
                            .disabled(saving || !loaded || (jsonMode ? jsonIsBlank : draft.incomplete))
                    }
                } header: {
                    SettingsListHeader(title: L10n.text("配置")) {
                        Button(action: switchMode) {
                            HStack(spacing: 5) {
                                Image(systemName: jsonMode ? "list.bullet" : "chevron.left.forwardslash.chevron.right")
                                Text(jsonMode ? L10n.text("表单编辑") : L10n.text("编辑 JSON"))
                            }
                            .foregroundStyle(ThemeColor.kTextSubtle)
                        }
                        .buttonStyle(.pressless)
                    }
                }
                if let id { toolsSection(id) }
            }
            .disabled(saving || !loaded)
        }
        .task {
            guard !loaded else { return }
            do {
                if let id { draft = MCPDraft(try await manager.server(id: id)) }
                loaded = true
            } catch { errorText = error.localizedDescription }
        }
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

    private func toolsSection(_ id: String) -> some View {
        Section {
            HStack {
                status.badge
                Spacer()
                SettingsButton(L10n.text("重新连接"), systemImage: "arrow.clockwise", isLoading: status == .connecting) {
                    Task { await manager.reconnect(id: id) }
                }.disabled(status == .disabled || status == .connecting)
            }
            if case .failed(let message) = status { errorLabel(message) }
            if case .connected(let tools, _) = status {
                ForEach(tools, id: \.exposedToolName) { tool in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(tool.remoteName).lineLimit(1).truncationMode(.middle)
                            if tool.readOnlyHint == true && tool.destructiveHint != true {
                                SettingsStatusBadge(title: L10n.text("只读"))
                            }
                        }
                        if !tool.description.isEmpty {
                            Text(tool.description)
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                        }
                    }
                }
            }
        } header: { Text(L10n.text("工具")) }
    }

    private func errorLabel(_ message: String) -> some View {
        Text(message).font(.system(size: SettingsMetrics.errorTextSize)).foregroundStyle(ThemeColor.kTextNegative)
    }

    private var jsonIsBlank: Bool { json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func switchMode() {
        do {
            if jsonMode {
                if json != originalJSON && !(originalJSON.isEmpty && jsonIsBlank) {
                    let entries = try ExternalMCPConfigJSON.parse(json)
                    guard entries.count == 1, let entry = entries.first else { throw singleServerError }
                    draft = MCPDraft(entry)
                }
            } else {
                json = try draft.isBlank ? "" : ExternalMCPConfigJSON.serialize([draft.server()])
                originalJSON = json
            }
            errorText = nil
            jsonMode.toggle()
        } catch { errorText = error.localizedDescription }
    }

    private var singleServerError: ToolError {
        ToolError(.invalidArguments, L10n.text("表单或编辑模式仅支持一个 MCP 服务"))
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
                let entries = try jsonMode ? ExternalMCPConfigJSON.parse(json) : [draft.server()]
                guard id == nil || entries.count == 1 else { throw singleServerError }
                try await manager.save(entries, replacing: id)
                back()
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

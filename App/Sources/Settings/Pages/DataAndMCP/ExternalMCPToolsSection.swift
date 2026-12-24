import Contracts
import SwiftUI
import Theme
import ToolService

enum MCPToolPermission: CaseIterable {
    case readOnly, write, destructive

    var title: String {
        switch self {
        case .readOnly: L10n.text("只读")
        case .write: L10n.text("写入")
        case .destructive: L10n.text("危险")
        }
    }

    var color: ThemeColor {
        switch self {
        case .readOnly: .kTextSubtle
        case .write: .kWarning
        case .destructive: .kTextNegative
        }
    }
}

extension ExternalMCPTool {
    // Keep the precedence of ToolService's definition, including contradictory hints.
    var permission: MCPToolPermission {
        if destructiveHint == true { return .destructive }
        return readOnlyHint == true ? .readOnly : .write
    }

    var descriptionSummary: String {
        description.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    struct Parameter {
        let name: String
        let type: String
        let required: Bool
        let description: String
    }

    var parameters: [Parameter] {
        guard let properties = inputSchema["properties"]?.objectValue else { return [] }
        let required = Set(inputSchema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        return properties.keys.sorted().map { name in
            let field = properties[name]
            let type = field?["type"]
            let types = type?.arrayValue ?? field?["anyOf"]?.arrayValue ?? field?["oneOf"]?.arrayValue ?? []
            let alternatives = types.compactMap { $0.stringValue ?? $0["type"]?.stringValue }
            return Parameter(name: name, type: type?.stringValue ?? alternatives.joined(separator: " | "),
                             required: required.contains(name), description: field?["description"]?.stringValue ?? "")
        }
    }
}

struct MCPToolSummary {
    private(set) var counts: [MCPToolPermission: Int] = [:]

    let total: Int
    private(set) var enabled = 0

    init(_ tools: [ExternalMCPTool], disabled: Set<String> = []) {
        total = tools.count
        for tool in tools {
            counts[tool.permission, default: 0] += 1
            if !disabled.contains(tool.remoteName) { enabled += 1 }
        }
    }

    var text: String {
        if enabled < total { return L10n.format("已启用 %d / %d 个工具", enabled, total) }
        return MCPToolPermission.allCases.compactMap { permission in
            counts[permission].map { "\($0) \(permission.title)" }
        }.joined(separator: " · ")
    }
}

struct MCPToolFilter: Hashable {
    enum Scope { case all, readOnly, write }
    var scope: Scope = .all
    var query = ""

    func matches(in tools: [ExternalMCPTool]) -> [ExternalMCPTool] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty || scope != .all else { return tools }
        return tools.filter { tool in
            guard !Task.isCancelled else { return false }
            if scope == .readOnly && tool.permission != .readOnly { return false }
            if scope == .write && tool.permission == .readOnly { return false }
            return terms.allSatisfy { term in
                tool.remoteName.localizedCaseInsensitiveContains(term)
                    || tool.exposedToolName.localizedCaseInsensitiveContains(term)
                    || tool.description.localizedCaseInsensitiveContains(term)
            }
        }
    }
}

struct ExternalMCPToolsSection: View, Equatable {
    let app: AppModel
    let state: MCPServerState
    private var status: ExternalMCPServerStatus { state.status }
    let id: String

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.app === rhs.app && lhs.id == rhs.id && lhs.state == rhs.state
    }

    var body: some View {
        let tools = connectedTools
        let disabled = Set(state.disabledTools)
        let summary = MCPToolSummary(tools, disabled: disabled)
        VStack(alignment: .leading, spacing: SettingsMetrics.rowSpacing) {
            HStack {
                VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                    ExternalMCPStatusLabel(status: status)
                    if let detail = status.authorizationDetail, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: SettingsMetrics.rowSubtitleSize))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if !tools.isEmpty {
                        Text(state.deferred ? summary.text + " · " + L10n.text("按需检索工具") : summary.text)
                            .font(.system(size: SettingsMetrics.rowSubtitleSize))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                let showLogin = state.supportsOAuth && (status.authorizationDetail != nil || state.authorizing ||
                                                        (status == .disconnected && !state.hasCredential))
                if showLogin {
                    SettingsButton(state.loginTitle, isLoading: state.authorizing, isProminent: true) {
                        state.authorize(app, id: id)
                    }
                } else {
                    SettingsButton(L10n.text("重新连接"), systemImage: "arrow.clockwise", isLoading: status == .connecting) {
                        Task { await app.tools.externalMCP.reconnect(id: id) }
                    }
                    .disabled(status == .disabled || status == .connecting)
                }
                SettingsRowActions(items: state.oauthActions(app, id: id, includeLogin: !showLogin))
            }
            if case .failed(let message) = status {
                Text(message)
                    .font(.system(size: SettingsMetrics.errorTextSize))
                    .foregroundStyle(ThemeColor.kTextNegative)
                    .lineLimit(2).truncationMode(.middle)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ThemeColor.kTextNegative.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    .help(message)
            }
            if case .connected(_, let connectedAt) = status, !tools.isEmpty {
                MCPToolList(tools: tools, mixedPermissions: summary.counts.count > 1, disabled: disabled) { name, enabled in
                    Task {
                        do { try await app.tools.externalMCP.setToolEnabled(enabled, remoteName: name, serverID: id) }
                        catch { app.settingsToast.showError(error.localizedDescription) }
                    }
                }
                .id(connectedAt)
            }
        }
    }

    private var connectedTools: [ExternalMCPTool] {
        if case .connected(let tools, _) = status { return tools }
        return []
    }
}

private struct MCPToolList: View {
    let tools: [ExternalMCPTool]
    let mixedPermissions: Bool
    let disabled: Set<String>
    let setEnabled: (String, Bool) -> Void
    @State private var filter = MCPToolFilter()
    @State private var results: [ExternalMCPTool]?
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    private static let inlineLimit = 6

    var body: some View {
        let matches = results ?? tools
        VStack(spacing: 0) {
            if tools.count > Self.inlineLimit || mixedPermissions {
                HStack(spacing: 10) {
                    SettingsSearchField(query: $filter.query, focus: $focused, placeholder: L10n.text("搜索…"),
                                        identifier: "external-mcp-tools-search", surface: .page)
                        .overlay(alignment: .leading) { SettingsSearchField.magnifier.padding(.leading, 10) }
                        .settingsInputChrome(scheme: scheme, focused: focused, cornerRadius: 8)
                    if filter != MCPToolFilter() {
                        Text("\(matches.count) / \(tools.count)")
                            .font(.system(size: SettingsMetrics.rowSubtitleSize).monospacedDigit())
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .fixedSize()
                    }
                    SettingsSegmentedControl(selection: $filter.scope,
                                             options: [(.all, L10n.text("全部")), (.readOnly, MCPToolPermission.readOnly.title),
                                                       (.write, MCPToolPermission.write.title)],
                                             accessibilityLabel: L10n.text("访问权限"))
                        .fixedSize()
                }
                .padding(.bottom, SettingsMetrics.rowSpacing)
            }
            if matches.isEmpty {
                Text(L10n.text("没有匹配的内容"))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .padding(.vertical, 16)
            } else if matches.count <= Self.inlineLimit {
                VStack(spacing: 0) { rows(matches) }
            } else {
                // A bounded viewport keeps SettingsForm from measuring every tool in its outer VStack.
                SettingsScrollView {
                    LazyVStack(spacing: 0) { rows(matches) }
                }
                .frame(height: 300)
                .id(filter)
            }
        }
        .task(id: filter) { [filter] in
            guard filter != MCPToolFilter() else {
                results = nil
                return
            }
            let filtered = await Self.search(filter, in: tools)
            if !Task.isCancelled { results = filtered }
        }
    }

    @concurrent private static func search(_ filter: MCPToolFilter, in tools: [ExternalMCPTool]) async -> [ExternalMCPTool] {
        filter.matches(in: tools)
    }

    private func rows(_ matches: [ExternalMCPTool]) -> some View {
        ForEach(matches, id: \.exposedToolName) { tool in
            MCPToolRow(tool: tool, enabled: Binding(
                get: { !disabled.contains(tool.remoteName) },
                set: { setEnabled(tool.remoteName, $0) }
            ))
        }
    }
}

private struct MCPToolRow: View {
    let tool: ExternalMCPTool
    @Binding var enabled: Bool
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let summary = tool.descriptionSummary
        let expandable = !summary.isEmpty || tool.inputSchema["properties"]?.objectValue?.isEmpty == false
        VStack(alignment: .leading, spacing: 0) {
            SettingsCardDivider().padding(.horizontal, -SettingsMetrics.rowHorizontalPadding)
            HStack(spacing: 10) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { expanded.toggle() }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(tool.remoteName)
                                .font(.system(size: SettingsMetrics.rowTitleSize, weight: .medium))
                                .foregroundStyle(ThemeColor.kText)
                                .lineLimit(1).truncationMode(.middle)
                                .help(tool.remoteName)
                            Text(tool.permission.title)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(tool.permission.color)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(tool.permission.color.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                                .fixedSize()
                            Spacer(minLength: 0)
                            if expandable {
                                Image(mingCute: "chevron.right", size: 13)
                                    .foregroundStyle(ThemeColor.kIconSubtle)
                                    .rotationEffect(.degrees(expanded ? 90 : 0))
                                    .accessibilityHidden(true)
                            }
                        }
                        if !expanded && !summary.isEmpty {
                            Text(summary)
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .disabled(!expandable)
                .opacity(enabled ? 1 : 0.6)
                Toggle(tool.remoteName, isOn: $enabled)
                    .toggleStyle(SettingsCheckboxStyle())
                    .accessibilityIdentifier("external-mcp-tool-" + tool.exposedToolName)
            }
            if expanded {
                details
                    .padding(.bottom, SettingsMetrics.rowVerticalPadding)
            }
        }
    }

    private var details: some View {
        let parameters = tool.parameters
        return VStack(alignment: .leading, spacing: 10) {
            if !tool.description.isEmpty {
                Text(tool.description).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text(L10n.text("参数")).fontWeight(.medium)
                if parameters.isEmpty { Text(CoreLocalization.text("无")) }
            }
            ForEach(parameters, id: \.name) { parameter in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(parameter.name).monospaced().foregroundStyle(ThemeColor.kText)
                            .lineLimit(1).truncationMode(.middle).help(parameter.name)
                        if !parameter.type.isEmpty {
                            Text(parameter.type).lineLimit(1).truncationMode(.middle)
                        }
                        if parameter.required {
                            Text(L10n.text("必填")).fontWeight(.medium).fixedSize()
                        }
                    }
                    if !parameter.description.isEmpty {
                        Text(parameter.description).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .font(.system(size: SettingsMetrics.rowSubtitleSize))
        .foregroundStyle(ThemeColor.kTextSubtle)
        .textSelection(.enabled)
    }
}

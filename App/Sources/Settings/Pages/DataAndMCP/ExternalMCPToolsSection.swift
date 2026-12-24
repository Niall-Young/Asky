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

    var header: String {
        enabled == total ? String(total) : L10n.format("已启用 %d / %d", enabled, total)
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

private extension MCPServerState {
    var showsLogin: Bool {
        supportsOAuth && (status.authorizationDetail != nil || authorizing ||
                          (status == .disconnected && !hasCredential))
    }
}

struct ExternalMCPToolsHeader: View {
    let app: AppModel
    let state: MCPServerState
    let id: String

    var body: some View {
        HStack(spacing: 6) {
            Text(L10n.text("工具"))
            if case .connected(let tools, _) = state.status {
                let summary = MCPToolSummary(tools, disabled: Set(state.disabledTools))
                Text(summary.header)
                    .font(.system(size: SettingsMetrics.rowSubtitleSize).monospacedDigit())
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .help(summary.text)
                if state.deferred {
                    Text(L10n.text("按需加载"))
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                }
            }
            Spacer(minLength: 4)
            SettingsIconButton(systemImage: "arrow.clockwise", isLoading: state.status == .connecting) {
                Task { await app.tools.externalMCP.reconnect(id: id) }
            }
            .disabled(state.status == .disabled || state.authorizing)
            .accessibilityLabel(L10n.text("刷新连接"))
            .help(L10n.text("刷新连接"))
            if state.authorizing, case .connected = state.status {
                SettingsActivityIndicator()
                    .frame(width: SettingsMetrics.rowActionSize)
            } else {
                SettingsRowActions(items: state.oauthActions(app, id: id, includeLogin: !state.showsLogin))
            }
        }
        .padding(.trailing, SettingsMetrics.rowHorizontalPadding - 6)
    }
}

struct ExternalMCPToolsSection: View, Equatable {
    let app: AppModel
    let state: MCPServerState
    let id: String

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.app === rhs.app && lhs.id == rhs.id && lhs.state == rhs.state
    }

    var body: some View {
        if case .connected(let tools, let connectedAt) = state.status, !tools.isEmpty {
            MCPToolList(tools: tools, disabled: Set(state.disabledTools)) { name, enabled in
                Task {
                    do { try await app.tools.externalMCP.setToolEnabled(enabled, remoteName: name, serverID: id) }
                    catch { app.settingsToast.showError(error.localizedDescription) }
                }
            }
            .id(connectedAt)
        } else {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                    ExternalMCPStatusLabel(status: state.status)
                    if case .failed(let message) = state.status {
                        reason(message, color: .kTextNegative)
                    } else if let detail = state.status.authorizationDetail, !detail.isEmpty {
                        reason(detail, color: .kTextSubtle)
                    }
                }
                Spacer(minLength: 0)
                if state.showsLogin {
                    SettingsButton(state.loginTitle, isLoading: state.authorizing, isProminent: true) {
                        state.authorize(app, id: id)
                    }
                }
            }
        }
    }

    private func reason(_ message: String, color: ThemeColor) -> some View {
        Text(message)
            .font(.system(size: SettingsMetrics.rowSubtitleSize))
            .foregroundStyle(color)
            .lineLimit(2).truncationMode(.middle)
            .help(message)
    }
}

private struct MCPToolList: View {
    let tools: [ExternalMCPTool]
    let disabled: Set<String>
    let setEnabled: (String, Bool) -> Void
    @State private var filter = MCPToolFilter()
    @State private var results: [ExternalMCPTool]?
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var contentHeight: CGFloat = 0
    private static let maxHeight: CGFloat = 400
    private static let searchThreshold = 8

    var body: some View {
        let matches = results ?? tools
        VStack(spacing: 0) {
            if tools.count > Self.searchThreshold || filter != MCPToolFilter() {
                HStack(spacing: 10) {
                    SettingsSearchField(query: $filter.query, focus: $focused, placeholder: L10n.text("搜索…"),
                                        identifier: "external-mcp-tools-search", surface: .page)
                        .overlay(alignment: .leading) { SettingsSearchField.magnifier.padding(.leading, 10) }
                        .settingsInputChrome(scheme: scheme, focused: focused, cornerRadius: 8)
                    SettingsChoice(selection: $filter.scope,
                                   options: [(.all, L10n.text("全部")), (.readOnly, MCPToolPermission.readOnly.title),
                                             (.write, MCPToolPermission.write.title)],
                                   triggerSize: .compact)
                        .fixedSize()
                        .accessibilityLabel(L10n.text("访问权限"))
                }
                .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                SettingsCardDivider().padding(.horizontal, -SettingsMetrics.rowHorizontalPadding)
            }
            if matches.isEmpty {
                Text(L10n.text("没有匹配的内容"))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .padding(.vertical, 18)
            } else {
                // Measure the rows, never the viewport. Search and expansion can both change the height.
                AskyScrollView {
                    LazyVStack(spacing: 0) { rows(matches) }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            contentHeight = height
                        }
                }
                .frame(height: contentHeight > 0 ? min(Self.maxHeight, contentHeight) : Self.maxHeight)
                .scrollDisabled(contentHeight <= Self.maxHeight)
                .id(filter)
            }
        }
        .padding(.vertical, -SettingsMetrics.rowVerticalPadding)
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
            MCPToolRow(tool: tool, divider: tool.exposedToolName != matches.first?.exposedToolName, enabled: Binding(
                get: { !disabled.contains(tool.remoteName) },
                set: { setEnabled(tool.remoteName, $0) }
            ))
        }
    }
}

private struct MCPToolRow: View {
    let tool: ExternalMCPTool
    let divider: Bool
    @Binding var enabled: Bool
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func toggleDetails() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { expanded.toggle() }
    }

    var body: some View {
        let summary = tool.descriptionSummary
        let expandable = !summary.isEmpty || tool.inputSchema["properties"]?.objectValue?.isEmpty == false
        VStack(alignment: .leading, spacing: 0) {
            if divider { SettingsCardDivider().padding(.horizontal, -SettingsMetrics.rowHorizontalPadding) }
            HStack(spacing: 8) {
                Button(action: toggleDetails) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            Text(tool.remoteName)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(ThemeColor.kText)
                                .lineLimit(1).truncationMode(.middle)
                                .help(tool.remoteName)
                            MCPToolBadge(title: tool.permission.title, color: tool.permission.color)
                        }
                        if !expanded && !summary.isEmpty {
                            Text(summary)
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .disabled(!expandable)
                .opacity(enabled ? 1 : 0.55)
                Toggle(tool.remoteName, isOn: $enabled)
                    .toggleStyle(SettingsCheckboxStyle())
                    .accessibilityIdentifier("external-mcp-tool-" + tool.exposedToolName)
                Button(action: toggleDetails) {
                    Image(mingCute: "chevron.right", size: 11)
                        .foregroundStyle(ThemeColor.kIconSubtle)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: 22, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .opacity(expandable ? 1 : 0)
                .disabled(!expandable)
                .accessibilityHidden(true)
                .padding(.trailing, -5)
            }
            if expanded {
                details
                    .padding(.bottom, 12)
            }
        }
    }

    @Environment(\.displayScale) private var scale

    private var details: some View {
        let parameters = tool.parameters
        let surface = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            if !tool.description.isEmpty {
                Text(tool.description.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.system(size: 12))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !parameters.isEmpty {
                if !tool.description.isEmpty {
                    Rectangle().fill(ThemeColor.kBorder).frame(height: 1 / scale)
                }
                Text(L10n.text("参数"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                ForEach(parameters, id: \.name) { parameter in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            Text(parameter.name)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(ThemeColor.kText)
                                .lineLimit(1).truncationMode(.middle).help(parameter.name)
                            if parameter.required { MCPToolBadge(title: L10n.text("必填"), color: .kTextSubtle) }
                            Spacer(minLength: 4)
                            if !parameter.type.isEmpty {
                                Text(parameter.type)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(ThemeColor.kTextSubtlest)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                        }
                        if !parameter.description.isEmpty {
                            Text(parameter.description)
                                .font(.system(size: 11.5))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .foregroundStyle(ThemeColor.kTextSubtle)
        .textSelection(.enabled)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(surface.fill(ThemeColor.kBackgroundNeutral.opacity(0.6)))
        .overlay(surface.strokeBorder(ThemeColor.kBorder, lineWidth: 1 / scale))
    }
}

private struct MCPToolBadge: View {
    let title: String
    let color: ThemeColor

    var body: some View {
        Text(title)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.09), in: Capsule())
            .fixedSize()
    }
}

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
    @Binding var filter: MCPToolFilter
    private static let searchThreshold = 8

    private var connectedAt: Date? {
        guard case .connected(_, let date) = state.status else { return nil }
        return date
    }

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
            if case .connected(let tools, _) = state.status, tools.count > Self.searchThreshold {
                MCPToolFilterControls(filter: $filter)
            }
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
        .onChange(of: connectedAt) { filter = MCPToolFilter() }
    }
}

private struct MCPToolFilterControls: View {
    @Binding var filter: MCPToolFilter
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SettingsSearchField(query: $filter.query, focus: $focused, placeholder: L10n.text("搜索…"),
                            identifier: "external-mcp-tools-search", surface: .page)
            .overlay(alignment: .leading) { SettingsSearchField.magnifier.padding(.leading, 10) }
            .settingsInputChrome(scheme: scheme, focused: focused, cornerRadius: 8)
            .frame(minWidth: 100, maxWidth: SettingsMetrics.searchFieldWidth)
            .layoutPriority(-1)
        SettingsChoice(selection: $filter.scope,
                       options: [(.all, L10n.text("全部")), (.readOnly, MCPToolPermission.readOnly.title),
                                 (.write, MCPToolPermission.write.title)],
                       triggerLabel: AnyView(
                           Image(mingCute: filter.scope == .all ? "filter" : "filter.fill",
                                 size: SettingsMetrics.rowActionGlyphSize)
                               .foregroundStyle(ThemeColor.kIconSubtle)
                               .frame(width: SettingsMetrics.rowActionSize, height: SettingsMetrics.rowActionSize)
                               .contentShape(Rectangle())
                       ))
            .accessibilityLabel(L10n.text("访问权限"))
            .help(L10n.text("访问权限"))
    }
}

struct ExternalMCPToolsSection: View, Equatable {
    let app: AppModel
    let state: MCPServerState
    let id: String
    let filter: MCPToolFilter

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.app === rhs.app && lhs.id == rhs.id && lhs.filter == rhs.filter && lhs.state == rhs.state
    }

    var body: some View {
        if case .connected(let tools, let connectedAt) = state.status, !tools.isEmpty {
            MCPToolList(tools: tools, disabled: Set(state.disabledTools), filter: filter) { name, enabled in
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

struct MCPToolList: View {
    let tools: [ExternalMCPTool]
    let disabled: Set<String>
    let filter: MCPToolFilter
    let setEnabled: (String, Bool) -> Void
    @State private var results: [ExternalMCPTool]?

    var body: some View {
        let matches = results ?? tools
        Group {
            if matches.isEmpty {
                Text(L10n.text("没有匹配的内容"))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .padding(.vertical, 18)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(matches, id: \.exposedToolName) { tool in
                        MCPToolRow(tool: tool, divider: tool.exposedToolName != matches.first?.exposedToolName,
                                   enabled: Binding(
                                       get: { !disabled.contains(tool.remoteName) },
                                       set: { setEnabled(tool.remoteName, $0) }
                                   ))
                    }
                }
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
}

private struct MCPToolRow: View {
    let tool: ExternalMCPTool
    let divider: Bool
    @Binding var enabled: Bool

    var body: some View {
        VStack(spacing: 0) {
            if divider { SettingsCardDivider().padding(.horizontal, -SettingsMetrics.rowHorizontalPadding) }
            HStack(spacing: 7) {
                HStack(spacing: 7) {
                    Text(tool.remoteName)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(ThemeColor.kText)
                        .lineLimit(1).truncationMode(.middle)
                        .help(tool.remoteName)
                    MCPToolBadge(title: tool.permission.title, color: tool.permission.color)
                }
                .opacity(enabled ? 1 : 0.55)
                Spacer(minLength: 0)
                Toggle(tool.remoteName, isOn: $enabled)
                    .toggleStyle(SettingsCheckboxStyle())
                    .accessibilityIdentifier("external-mcp-tool-" + tool.exposedToolName)
            }
            .frame(minHeight: SettingsMetrics.rowMinHeight)
            .padding(.vertical, 6)
        }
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

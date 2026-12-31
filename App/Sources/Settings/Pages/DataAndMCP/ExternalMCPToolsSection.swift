import Contracts
import SwiftUI
import Theme
import ToolService

enum MCPToolPermission {
    case readOnly, write, destructive

    var title: String {
        switch self {
        case .readOnly: L10n.text("只读")
        case .write: L10n.text("写入")
        case .destructive: L10n.text("危险")
        }
    }

    @MainActor var tag: DSTag {
        DSTag(title: title)
    }
}

extension ExternalMCPTool {
    // Keep the precedence of ToolService's definition, including contradictory hints.
    var permission: MCPToolPermission {
        if destructiveHint == true { return .destructive }
        return readOnlyHint == true ? .readOnly : .write
    }
}

extension MCPServerState {
    @MainActor static func setEnabled(_ enabled: Bool, app: AppModel, id: String, tool: String? = nil) async {
        let manager = app.tools.externalMCP
        do {
            if let tool {
                try await manager.setToolEnabled(enabled, remoteName: tool, serverID: id)
                return
            }
            try await manager.setEnabled(enabled, id: id)
            guard enabled else { return }
            // A connection can fail after the enabled preference was already saved.
            let snapshot = await manager.snapshot()
            if case .failed(let message) = snapshot.statuses[id] {
                try await manager.setEnabled(false, id: id)
                app.settingsToast.showError(message)
            }
        } catch {
            if enabled { app.settingsToast.showError(error.localizedDescription) }
        }
    }

    @MainActor static func reportFailure(_ app: AppModel, id: String) async {
        let snapshot = await app.tools.externalMCP.snapshot()
        if case .failed(let message) = snapshot.statuses[id] { app.settingsToast.showError(message) }
    }

    var showsTools: Bool {
        if case .connected = status { return true }
        return !supportsOAuth || (status.authorizationDetail == nil && !authorizing)
    }
}

struct ExternalMCPAuthorizationDialog: View {
    let app: AppModel
    let state: MCPServerState
    let id: String

    let close: () -> Void

    private var detail: String? {
        if state.authorizing { return L10n.text("正在浏览器中等待完成授权") }
        if let text = state.status.authorizationDetail, !text.isEmpty { return text }
        return nil
    }

    var body: some View {
        DSSettingsDialogTemplate(
            title: L10n.text("授权"),
            width: SettingsMetrics.dialogWidthCompact,
            primaryTitle: state.loginTitle,
            primaryDisabled: !state.enabled || state.authorizing || state.status == .connecting,
            primaryLoading: state.authorizing || state.status == .connecting,
            primaryAction: { state.authorize(app, id: id) },
            cancelTitle: L10n.text("取消"),
            close: {
                if state.authorizing { state.cancelAuthorization(app, id: id) }
                close()
            },
            leadingLink: state.hasCredential ? SettingsDialogLink(
                title: L10n.text("退出授权"), identifier: "external-mcp-logout", disabled: state.authorizing,
                action: { state.logout(app, id: id) }
            ) : nil
        ) {
            DSSectionCard {
                DSCell(title: state.name) {
                    DSActivitySnapshot(value: state, busy: state.busy, fallback: MCPServerState()) { sample, visible in
                        DSTag(title: sample.authorizationSummary, tone: sample.authorizationTone).dsActivityFade(visible)
                    }
                }.help(detail ?? state.name)
            }
        }
    }
}

struct ExternalMCPToolsHeader: View {
    let app: AppModel
    let state: MCPServerState
    let id: String

    @State private var refreshing = false

    var body: some View {
        DSButton(title: L10n.text("刷新连接"), style: .liquidGlassCircle, icon: "arrow.clockwise",
                 loading: refreshing || state.status == .connecting) {
            guard !refreshing, state.status != .connecting else { return }
            refreshing = true
            Task {
                await app.tools.externalMCP.reconnect(id: id)
                await MCPServerState.reportFailure(app, id: id)
                refreshing = false
            }
        }
        .accessibilityIdentifier("external-mcp-refresh")
        .disabled(state.status == .disabled || state.authorizing)
    }
}

struct ExternalMCPToolsSection: View, Equatable {
    let app: AppModel
    let state: MCPServerState
    let id: String

    @State private var retrying = false
    @State private var previousStatus: ExternalMCPServerStatus?

    private var displayStatus: ExternalMCPServerStatus {
        state.status == .connecting ? previousStatus ?? state.status : state.status
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.app === rhs.app && lhs.id == rhs.id && lhs.state == rhs.state
    }

    var body: some View {
        content.onChange(of: state.status, initial: true) { _, status in
            if status != .connecting { previousStatus = status }
        }
    }

    @ViewBuilder private var content: some View {
        if case .connected(let tools, _) = displayStatus, !tools.isEmpty {
            MCPToolList(tools: tools, disabled: Set(state.disabledTools)) { name, enabled in
                Task { await MCPServerState.setEnabled(enabled, app: app, id: id, tool: name) }
            }
            .dsInteractionLocked(state.busy)
        } else if retrying || failed {
            VStack(spacing: DSSpacing.md) {
                SearchEmptyState(title: L10n.text("连接失败，无法加载工具"), symbol: .plugin)
                    .help(statusDetail)
                DSButton(title: L10n.text("重试"), loading: retrying || state.busy) {
                    guard !retrying else { return }
                    retrying = true
                    Task {
                        defer { retrying = false }
                        await app.tools.externalMCP.reconnect(id: id)
                        await MCPServerState.reportFailure(app, id: id)
                    }
                }
                .disabled(!state.enabled)
                .accessibilityIdentifier("external-mcp-retry")
            }
            .frame(maxWidth: .infinity).padding(.vertical, DSSpacing.lg)
        } else {
            HStack(spacing: 12) {
                ExternalMCPStatusLabel(status: state.status, authorizing: state.authorizing)
                    .help(statusDetail)
                Spacer(minLength: 0)
            }.padding(.horizontal, DSSpacing.cardRowHorizontalPadding).frame(height: DSSizing.cellSingleHeight)
        }
    }

    private var failed: Bool {
        if case .failed = displayStatus { return true }
        return false
    }

    private var statusDetail: String {
        if case .failed(let message) = state.status { return message }
        if state.authorizing { return L10n.text("正在浏览器中等待完成授权") }
        return state.status.authorizationDetail ?? ""
    }
}

struct MCPToolList: View {
    let tools: [ExternalMCPTool]
    let disabled: Set<String>
    let setEnabled: (String, Bool) -> Void

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(tools, id: \.exposedToolName) { tool in
                MCPToolRow(tool: tool, divider: tool.exposedToolName != tools.first?.exposedToolName,
                           enabled: Binding(
                               get: { !disabled.contains(tool.remoteName) },
                               set: { setEnabled(tool.remoteName, $0) }
                           ))
            }
        }
    }
}

private struct MCPToolRow: View {
    let tool: ExternalMCPTool
    let divider: Bool
    @Binding var enabled: Bool

    var body: some View {
        VStack(spacing: 0) {
            if divider { DSDivider() }
            HStack(spacing: DSSpacing.sm) {
                DSLabel(tool.remoteName).dsTextStyle(.body).lineLimit(1).truncationMode(.middle)
                    .help(tool.remoteName)
                tool.permission.tag.fixedSize()
                Spacer(minLength: DSSpacing.sm)
                DSCheckbox(title: tool.remoteName, value: Binding(
                    get: { enabled ? .on : .off }, set: { enabled = $0 == .on }
                )).accessibilityIdentifier("external-mcp-tool-" + tool.exposedToolName)
            }
            .dsCommandAppearance(enabled: enabled)
            .padding(.leading, DSSpacing.cardRowHorizontalPadding).padding(.trailing, DSSizing.checkInset)
            .frame(height: DSSizing.cellSingleHeight)
        }
    }
}

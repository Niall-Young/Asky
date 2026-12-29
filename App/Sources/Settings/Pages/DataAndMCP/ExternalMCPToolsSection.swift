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

    @MainActor var tag: LauncherCommandTag {
        LauncherCommandTag(text: title)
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
        SettingsDialogScaffold(
            title: L10n.text("授权"),
            width: SettingsMetrics.dialogWidthCompact,
            primaryTitle: state.loginTitle,
            primaryDisabled: !state.enabled || state.authorizing || state.status == .connecting,
            primaryAction: { state.authorize(app, id: id) },
            cancelTitle: state.authorizing ? L10n.text("取消") : L10n.text("关闭"),
            close: {
                if state.authorizing { state.cancelAuthorization(app, id: id) }
                close()
            },
            leadingLink: state.hasCredential ? SettingsDialogLink(
                title: L10n.text("退出授权"), identifier: "external-mcp-logout", disabled: state.authorizing,
                action: { state.logout(app, id: id) }
            ) : nil
        ) {
            SettingsDialogCard {
                SettingsCardRow {
                    HStack(spacing: 12) {
                        Text(state.name).lineLimit(1).help(detail ?? state.name)
                        Spacer(minLength: 0)
                        Text(state.authorizationSummary)
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .fixedSize()
                    }
                }
            }
        }
    }
}

struct ExternalMCPToolsHeader: View {
    @State private var refreshing = false
    let app: AppModel
    let state: MCPServerState
    let id: String

    var body: some View {
        SettingsListHeader(title: L10n.text("工具")) {
            SettingsRefreshButton(title: L10n.text("刷新连接"), isLoading: refreshing || state.status == .connecting) {
                refreshing = true
                Task {
                    let feedback = SettingsRefreshFeedback()
                    await app.tools.externalMCP.reconnect(id: id)
                    await MCPServerState.reportFailure(app, id: id)
                    await feedback.waitIfNeeded()
                    refreshing = false
                }
            }
            .disabled(state.status == .disabled || state.authorizing)
            .settingsTrailingIcon()
        }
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
                Task { await MCPServerState.setEnabled(enabled, app: app, id: id, tool: name) }
            }
            .id(connectedAt)
        } else {
            HStack(spacing: 12) {
                ExternalMCPStatusLabel(status: state.status, authorizing: state.authorizing)
                    .help(statusDetail)
                Spacer(minLength: 0)
            }
        }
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
        .padding(.vertical, -SettingsMetrics.rowVerticalPadding)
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
                    tool.permission.tag
                }
                .opacity(enabled ? 1 : 0.55)
                Spacer(minLength: 0)
                Toggle(tool.remoteName, isOn: $enabled)
                    .toggleStyle(SettingsCheckboxStyle())
                    .accessibilityIdentifier("external-mcp-tool-" + tool.exposedToolName)
            }
            .settingsCardRow(horizontalPadding: 0)
        }
    }
}

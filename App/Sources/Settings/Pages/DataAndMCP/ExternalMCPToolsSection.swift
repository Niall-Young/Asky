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
                        SettingsRowLabel(title: state.name, subtitle: detail)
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
    let app: AppModel
    let state: MCPServerState
    let id: String

    var body: some View {
        HStack(spacing: 6) {
            Text(L10n.text("工具"))
            Spacer(minLength: 4)
            SettingsIconButton(systemImage: "arrow.clockwise", isLoading: state.status == .connecting) {
                Task { await app.tools.externalMCP.reconnect(id: id) }
            }
            .disabled(state.status == .disabled || state.authorizing)
            .accessibilityLabel(L10n.text("刷新连接"))
            .help(L10n.text("刷新连接"))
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
                    ExternalMCPStatusLabel(status: state.status, authorizing: state.authorizing)
                    if case .failed(let message) = state.status {
                        reason(message, color: .kTextNegative)
                    } else if state.authorizing {
                        reason(L10n.text("正在浏览器中等待完成授权"), color: .kTextSubtle)
                    } else if let detail = state.status.authorizationDetail, !detail.isEmpty {
                        reason(detail, color: .kTextSubtle)
                    }
                }
                Spacer(minLength: 0)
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
            .frame(minHeight: SettingsMetrics.rowMinHeight)
            .padding(.vertical, 6)
        }
    }
}

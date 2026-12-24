import SwiftUI
import Theme
import ToolService

extension ExternalMCPServerStatus {
    var badge: SettingsStatusBadge {
        switch self {
        case .needsAuthorization: SettingsStatusBadge(title: L10n.text("未授权"))
        case .disabled: SettingsStatusBadge(title: L10n.text("已停用"))
        case .disconnected: SettingsStatusBadge(title: L10n.text("未连接"))
        case .connecting: SettingsStatusBadge(title: L10n.text("连接中"))
        case .failed: SettingsStatusBadge(title: L10n.text("连接失败"), tone: .negative)
        case .connected(let tools, _):
            SettingsStatusBadge(title: String(format: L10n.text("已连接 · %d 个工具"), tools.count), tone: .positive)
        }
    }
}

extension ExternalMCPServerConfig {
    func applicationPath(in paths: [String: String]) -> String? {
        if kind == .local, command.contains(".app/Contents/"),
           let bundle = paths.values.first(where: { command.hasPrefix($0 + "/Contents/") }) {
            return bundle
        }

        let key = name.lowercased()
        if let exact = paths[key] { return exact }

        // Service names often wrap the app name, e.g. “Figma Desktop” or “mcp-server-figma”.
        var words = key.split { $0.isWhitespace || $0 == "-" || $0 == "_" }
        if words.first == "mcp" {
            words.removeFirst()
            if words.first == "server" { words.removeFirst() }
        }
        while !words.isEmpty {
            if let path = paths[words.joined(separator: " ")] { return path }
            guard let last = words.last, ["mcp", "server", "desktop"].contains(last) else { break }
            words.removeLast()
        }
        return nil
    }
}

struct ExternalMCPRow: View {
    let app: AppModel
    let server: ExternalMCPServerConfig
    let status: ExternalMCPServerStatus
    @Environment(\.mcpApplicationPaths) private var paths
    @State private var deleting = false

    private func edit() { app.settingsRouter.dataAndMCPPath.append(.editExternalMCP(id: server.id)) }

    private var actions: [SettingsMoreMenuItem] {
        [
            .action(L10n.text("刷新连接"), icon: "arrow.clockwise", disabled: !server.enabled || status == .connecting) {
                Task { await app.tools.externalMCP.reconnect(id: server.id) }
            },
            .action(L10n.text("编辑"), icon: "edit-3", edit),
            .divider,
            .action(L10n.text("删除"), icon: "delete-3", destructive: true) { deleting = true }
        ]
    }

    private var enabled: Binding<Bool> {
        Binding(get: { server.enabled }, set: { value in
            Task {
                do { try await app.tools.externalMCP.setEnabled(value, id: server.id) }
                catch { app.settingsToast.showError(error.localizedDescription) }
            }
        })
    }

    var body: some View {
        HStack(spacing: SettingsMetrics.listIconSpacing) {
            Button(action: edit) {
                HStack(spacing: SettingsMetrics.listIconSpacing) {
                    if let path = server.applicationPath(in: paths) {
                        let size = SettingsMetrics.listIconSize
                        ModelProviderIcon(image: ToolService.launcherIcon(filePath: path), size: size * 1.25)
                            .frame(width: size, height: size)
                    } else {
                        SettingsListGlyph(asset: SettingsTab.mcp.iconAsset)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(server.name).lineLimit(1).truncationMode(.middle)
                            status.badge
                        }
                        Group {
                            if case .failed(let error) = status {
                                Text(error).foregroundStyle(ThemeColor.kTextNegative).help(error)
                            } else {
                                Text(server.kind == .local ? ([server.command] + server.args).joined(separator: " ") : server.url)
                                    .foregroundStyle(ThemeColor.kTextSubtle)
                            }
                        }
                        .lineLimit(1).truncationMode(.middle)
                        .font(.system(size: SettingsMetrics.rowSubtitleSize))
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)
            Toggle(server.name, isOn: enabled)
                .toggleStyle(.settingsSwitch(showsLabel: false))
                .controlSize(.small)
            SettingsRowActions(items: actions, rowTitle: server.name, alwaysUseMenu: true)
                .settingsTrailingIcon()
        }
        .appDialog(L10n.text("删除此 MCP 服务？"), isPresented: $deleting, message: server.name,
                   buttons: [L10n.text("删除"), L10n.text("取消")], destructive: true) { response in
            guard response == 0 else { return }
            Task {
                do { try await app.tools.externalMCP.delete(id: server.id) }
                catch { app.settingsToast.showError(error.localizedDescription) }
            }
        }
    }
}

import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

extension ExternalMCPServerStatus {
    var authorizationDetail: String? {
        if case .needsAuthorization(let detail) = self { return detail }
        return nil
    }
}

struct MCPServerState: Equatable {
    var name = ""
    var enabled = false
    var status: ExternalMCPServerStatus = .disconnected
    var disabledTools: [String] = []
    var supportsOAuth = false
    var hasCredential = false
    var authorizing = false

    var loginTitle: String {
        if authorizing { return L10n.text("授权中") }
        return hasCredential ? L10n.text("重新授权") : L10n.text("授权登录")
    }

    @MainActor static func startAuthorization(_ app: AppModel, id: String) {
        Task {
            do {
                try await app.tools.externalMCP.authorizeOAuth(id: id) { url in
                    let opened = await MainActor.run { NSWorkspace.shared.open(url) }
                    guard opened else {
                        throw ToolError(.adapterFailure, L10n.text("无法打开链接，请检查网址或默认浏览器。"))
                    }
                }
            } catch is CancellationError {
                // The server was removed, disconnected or already has an authorization in progress.
            } catch { app.settingsToast.showError(error.localizedDescription) }
        }
    }

    @MainActor func authorize(_ app: AppModel, id: String) {
        guard !authorizing else { return }
        Self.startAuthorization(app, id: id)
    }

    @MainActor func cancelAuthorization(_ app: AppModel, id: String) {
        guard authorizing else { return }
        Task { await app.tools.externalMCP.cancelOAuth(id: id) }
    }

    @MainActor func logout(_ app: AppModel, id: String) {
        guard !authorizing else { return }
        Task {
            do { try await app.tools.externalMCP.clearOAuth(id: id) }
            catch { app.settingsToast.showError(error.localizedDescription) }
        }
    }
}

extension MCPServerState {
    init(server: ExternalMCPServerConfig, status: ExternalMCPServerStatus, challenged: Bool,
         hasCredential: Bool, authorizing: Bool) {
        let hasAuthHeader = server.headerKeys.contains { $0.lowercased() == "authorization" }
        // A remote endpoint without a custom header need not implement OAuth.
        let supportsOAuth = server.kind == .remote && !hasAuthHeader &&
            (server.oauth != nil || challenged || status.authorizationDetail != nil || hasCredential || authorizing)
        self.init(name: server.name, enabled: server.enabled, status: status, disabledTools: server.disabledTools,
                  supportsOAuth: supportsOAuth, hasCredential: hasCredential, authorizing: authorizing)
    }

    var authorizationSummary: String {
        if authorizing { return L10n.text("授权中") }
        if status.authorizationDetail != nil { return L10n.text("需授权") }
        return hasCredential ? L10n.text("已授权") : L10n.text("未授权")
    }
}

struct ExternalMCPStatusLabel: View {
    let status: ExternalMCPServerStatus
    var authorizing = false

    var presentation: (title: String, color: ThemeColor) {
        if authorizing { return (L10n.text("授权中"), .kWarning) }
        return switch status {
        case .needsAuthorization: (L10n.text("需授权"), .kWarning)
        case .disabled: (L10n.text("已停用"), .kTextDisabled)
        case .disconnected: (L10n.text("未连接"), .kTextSubtlest)
        case .connecting: (L10n.text("连接中"), .kWarning)
        case .failed: (L10n.text("连接失败"), .kTextNegative)
        case .connected: (L10n.text("已连接"), .kTextPositive)
        }
    }

    var body: some View {
        let label = presentation
        HStack(spacing: 5) {
            Circle().fill(label.color).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(label.title)
                .font(.system(size: SettingsMetrics.rowSubtitleSize, weight: .medium))
                .foregroundStyle(ThemeColor.kTextSubtle)
        }
        .fixedSize()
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
    let server: ExternalMCPServerConfig
    var summary: String?
    let action: () -> Void
    @Environment(\.mcpApplicationPaths) private var paths

    var body: some View {
        SettingsNavigationRow(server.name, value: summary ?? mcpEnabledSummary(server.enabled), action: action) {
            if let path = server.applicationPath(in: paths) {
                let size = SettingsMetrics.listIconSize
                ModelProviderIcon(image: ToolService.launcherIcon(filePath: path), size: size * 1.25)
                    .frame(width: size, height: size)
            } else {
                SettingsListGlyph(asset: SettingsTab.mcp.iconAsset)
            }
        }
        .lineLimit(1)
        .truncationMode(.middle)
    }
}

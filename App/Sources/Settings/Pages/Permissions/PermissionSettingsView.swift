import Combine
import Observation
import SwiftUI
import Theme
import ToolService

/// Keep older asynchronous reads from overwriting the result of a user request.
@MainActor @Observable
final class PermissionSettingsModel {
    static let permissions = SystemPermission.allCases.filter { $0 != .notifications }
    var states: [SystemPermission: PermissionState] = [:]
    var requesting: SystemPermission?
    private var revision = 0
    private let readState: (SystemPermission) async -> PermissionState
    private let requestAccess: (SystemPermission) async throws -> PermissionState

    init(readState: @escaping (SystemPermission) async -> PermissionState = { await SystemPermissions.state($0) },
         requestAccess: @escaping (SystemPermission) async throws -> PermissionState = { try await SystemPermissions.request($0) }) {
        self.readState = readState
        self.requestAccess = requestAccess
    }

    @discardableResult
    func request(_ permission: SystemPermission) async -> String? {
        guard requesting == nil else { return nil }
        revision += 1
        requesting = permission
        defer { requesting = nil }
        do {
            states[permission] = try await requestAccess(permission)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func refresh(_ permissions: [SystemPermission] = PermissionSettingsModel.permissions) async {
        guard requesting == nil else { return }
        revision += 1
        let currentRevision = revision
        for permission in permissions {
            let state = await readState(permission)
            guard revision == currentRevision, requesting == nil, !Task.isCancelled else { return }
            states[permission] = state
        }
    }
}

struct PermissionSettingsView: View {
    @Bindable var app: AppModel
    @State private var requestingChrome = false
    @State private var refreshing = false
    @State private var model = PermissionSettingsModel()

    private var showsChrome: Bool {
        app.chromeEnabled && app.browserSearch.enabled.contains(.chrome)
    }

    private var hasPendingStates: Bool {
        PermissionSettingsModel.permissions.contains { model.states[$0] == nil }
            || (showsChrome && app.chromeBookmarkAccessState == nil)
    }

    var body: some View {
        SettingsPageScaffold(tab: .permissions) {
            SettingsForm {
                Section {
                    ForEach(PermissionSettingsModel.permissions) { permission in
                        PermissionSettingsRow(permission: permission, model: model, toast: app.settingsToast)
                    }

                    if showsChrome {
                        BookmarkPermissionRow(app: app, browser: .chrome,
                                              title: L10n.text("Chrome 书签与链接搜索"),
                                              requesting: $requestingChrome)
                            .help(L10n.text("授权 Chrome 文件夹后可搜索书签和链接。历史记录搜索默认关闭，仅在开启后在本机只读访问"))
                            .disabled(model.requesting != nil)
                    }

                    HStack {
                        Spacer()
                        SettingsButton(NSLocalizedString("刷新权限状态", comment: ""), systemImage: "arrow.clockwise",
                                       isLoading: refreshing) {
                            Task { await refresh(userInitiated: true) }
                        }
                        .disabled(refreshing || requestingChrome || model.requesting != nil)
                    }
                } header: {
                    SettingsListHeader(title: NSLocalizedString("系统权限", comment: "")) {
                        if hasPendingStates {
                            Text(NSLocalizedString("正在检查…", comment: ""))
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                        }
                    }
                }
            }
        }
        .onPermissionRefresh { await refresh() }
    }

    private func refresh(userInitiated: Bool = false) async {
        guard !requestingChrome, !refreshing, model.requesting == nil else { return }
        let feedback = userInitiated ? SettingsRefreshFeedback() : nil
        if userInitiated { refreshing = true }
        defer {
            if userInitiated { refreshing = false }
        }
        await model.refresh()
        await app.refreshChromeBookmarkAccess()
        await feedback?.waitIfNeeded()
        if userInitiated && !Task.isCancelled {
            app.settingsToast.showSuccess(NSLocalizedString("已刷新权限状态", comment: ""))
        }
    }
}

/// Each feature observes just its own permission. The overview shares one model across rows.
struct FeaturePermissionRow: View {
    let permission: SystemPermission
    let toast: SettingsToastModel
    @State private var model = PermissionSettingsModel()

    var body: some View {
        PermissionSettingsRow(permission: permission, model: model, toast: toast)
            // Checking full disk access opens a database. Only recheck it on return.
            .onPermissionRefresh(poll: permission != .fullDiskAccess) {
                await model.refresh([permission])
            }
    }
}

struct PermissionSettingsLabel: View {
    let title: String
    let state: PermissionState?
    var detail: String? = nil

    var body: some View {
        HStack(spacing: SettingsMetrics.rowSpacing) {
            Text(title)
            if let state {
                SettingsStatusBadge(title: Self.tagTitle(state), tone: tagTone(state))
                    .accessibilityLabel(detail ?? L10n.text(state.rawValue))
            }
        }
    }

    static func tagTitle(_ state: PermissionState) -> String {
        switch state {
        case .authorized: NSLocalizedString("已授权", comment: "")
        case .perTarget: NSLocalizedString("按需授权", comment: "")
        default: NSLocalizedString("未授权", comment: "")
        }
    }

    private func tagTone(_ state: PermissionState) -> SettingsStatusBadge.Tone {
        switch state {
        case .authorized, .perTarget: .positive
        default: .warning
        }
    }
}

struct BrowserPermissionLabel<Actions: View>: View {
    let title: String
    let status: String?
    var detail: String?
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
            Text(title)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { details }
                VStack(alignment: .leading, spacing: 6) { details }
            }
            .font(.system(size: SettingsMetrics.rowSubtitleSize))
        }
        .frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowMinHeight, alignment: .leading)
    }

    @ViewBuilder private var details: some View {
        if let status {
            Text(status)
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .accessibilityLabel(detail ?? status)
        }
        actions
    }
}

struct BrowserPermissionLink: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .foregroundStyle(ThemeColor.kTextLink)
        }
        .buttonStyle(.pressless)
        .pointingHandCursor()
        .accessibilityRemoveTraits(.isButton)
        .accessibilityAddTraits(.isLink)
    }
}

struct BookmarkPermissionRow: View {
    let app: AppModel
    let browser: SearchBrowser
    let title: String
    @Binding var requesting: Bool
    var inline: Bool = false

    var body: some View {
        let access = app.browserBookmarkStates[browser]
        let state: PermissionState? = access.map { $0 == .authorized ? .authorized : .denied }
        let detail = access.map { browser == .chrome ? L10n.text($0.rawValue) :
            ($0 == .authorized ? L10n.text("书签已授权", table: .plugins) : L10n.text("未授权")) }
        let actionTitle = L10n.text(access == .authorized ? "重新授权" : "去授权")
        let loadingTitle = L10n.text("正在请求…")
        if inline {
            BrowserPermissionLabel(title: title, status: state.map(PermissionSettingsLabel.tagTitle), detail: detail) {
                BrowserPermissionLink(title: requesting ? loadingTitle : actionTitle, action: authorize)
                    .disabled(requesting)
                    .accessibilityIdentifier("browser-bookmarks-" + browser.rawValue)
            }
        } else {
            HStack(spacing: 0) {
                PermissionSettingsLabel(title: title, state: state, detail: detail)
                Spacer(minLength: 8)
                SettingsButton(actionTitle, isLoading: requesting, loadingTitle: loadingTitle, action: authorize)
                    .accessibilityIdentifier("browser-bookmarks-" + browser.rawValue)
            }
        }
    }

    private func authorize() {
        requesting = true
        Task {
            defer { requesting = false }
            await app.authorizeChromeBookmarkFolder(browser)
        }
    }
}

struct PermissionSettingsRow: View {
    let permission: SystemPermission
    let model: PermissionSettingsModel
    let toast: SettingsToastModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            PermissionSettingsLabel(title: permission.title, state: model.states[permission])
            Spacer(minLength: 8)
            if permission.supportsAppDrag {
                SettingsButton(NSLocalizedString(model.states[permission] == .authorized ? "重新授权" : "去授权", comment: "")) {
                    PermissionAuthorizationWindow.shared.show(permission, colorScheme: colorScheme)
                }
            } else {
                HStack(spacing: 8) {
                    if let state = model.states[permission], permission.canRequest(from: state) {
                        SettingsButton(NSLocalizedString("请求授权", comment: ""),
                                       isLoading: model.requesting == permission,
                                       loadingTitle: NSLocalizedString("正在请求…", comment: "")) {
                            Task {
                                if let error = await model.request(permission) {
                                    toast.showError(error)
                                }
                            }
                        }.disabled(model.requesting != nil)
                    }
                    SettingsButton(NSLocalizedString("打开系统设置", comment: "")) { openSettings() }
                }.fixedSize()
            }
        }
    }

    private func openSettings() {
        do { try SystemPermissions.openSettings(permission) }
        catch { toast.showError(error.localizedDescription) }
    }
}

extension View {
    @MainActor
    func onPermissionRefresh(poll: Bool = true, _ refresh: @escaping @MainActor () async -> Void) -> some View {
        // The Settings window is hosted in AppKit, where scenePhase stays `.background`, so the
        // auto-refresh must not depend on it. Poll while the page is mounted and refresh as soon
        // as the app becomes active again (for example, after returning from System Settings).
        self.task {
            while !Task.isCancelled {
                await refresh()
                guard poll else { return }
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification))) { _ in
            Task { await refresh() }
        }
    }
}

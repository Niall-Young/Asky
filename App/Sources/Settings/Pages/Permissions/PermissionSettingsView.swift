import Combine
import Observation
import SwiftUI
import Theme
import ToolService

/// Keep older asynchronous reads from overwriting the result of a user request.
@MainActor @Observable
final class PermissionSettingsModel {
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

    func refresh() async {
        guard requesting == nil else { return }
        revision += 1
        let currentRevision = revision
        for permission in SystemPermission.allCases.filter({ $0 != .notifications }) {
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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    private let refreshTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.permissions.title)
        } content: {
            SettingsForm {
                Section(NSLocalizedString("系统权限", comment: "")) {
                    ForEach(SystemPermission.allCases.filter { $0 != .notifications }) { permission in
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            Text(NSLocalizedString(permission.title, comment: ""))
                            SettingsStatusBadge(title: tagTitle(model.states[permission]),
                                                tone: tagTone(model.states[permission]))
                                .accessibilityLabel(NSLocalizedString(model.states[permission]?.rawValue ?? "正在检查…", comment: ""))
                            Spacer(minLength: 12)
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
                                                    app.settingsToast.showError(error)
                                                }
                                            }
                                        }.disabled(model.requesting != nil)
                                    }
                                    SettingsButton(NSLocalizedString("打开系统设置", comment: "")) { openSettings(permission) }
                                }.fixedSize()
                            }
                        }
                    }

                    if app.chromeEnabled {
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            Text(NSLocalizedString("Chrome 书签与链接搜索", comment: ""))
                                .help(NSLocalizedString("授权 Chrome 文件夹后启用书签和链接搜索；不读取浏览历史。", comment: ""))
                            SettingsStatusBadge(title: chromeTagTitle(app.chromeBookmarkAccessState),
                                                tone: chromeTagTone(app.chromeBookmarkAccessState))
                                .accessibilityLabel(NSLocalizedString(app.chromeBookmarkAccessState?.rawValue ?? "正在检查…", comment: ""))
                            Spacer(minLength: 12)
                            SettingsButton(NSLocalizedString(app.chromeBookmarkAccessState == .authorized ? "重新授权" : "去授权", comment: ""),
                                           isLoading: requestingChrome, loadingTitle: NSLocalizedString("正在请求…", comment: "")) {
                                requestingChrome = true
                                Task {
                                    await app.authorizeChromeBookmarkFolder()
                                    requestingChrome = false
                                }
                            }.disabled(requestingChrome || model.requesting != nil)
                        }
                    }

                    HStack {
                        Spacer()
                        SettingsButton(NSLocalizedString("刷新权限状态", comment: ""), systemImage: "arrow.clockwise",
                                       isLoading: refreshing) {
                            Task { await refresh(userInitiated: true) }
                        }
                        .disabled(refreshing || requestingChrome || model.requesting != nil)
                    }
                }
            }
        }
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
        .onReceive(refreshTimer) { _ in
            guard scenePhase == .active, model.requesting == nil else { return }
            Task { await refresh() }
        }
    }

    private func tagTitle(_ state: PermissionState?) -> String {
        switch state {
        case .authorized: NSLocalizedString("已授权", comment: "")
        case .perTarget: NSLocalizedString("按需授权", comment: "")
        case .none: NSLocalizedString("正在检查…", comment: "")
        default: NSLocalizedString("未授权", comment: "")
        }
    }

    private func tagTone(_ state: PermissionState?) -> SettingsStatusBadge.Tone {
        switch state {
        case .authorized, .perTarget: .positive
        case .none: .neutral
        default: .warning
        }
    }

    private func chromeTagTitle(_ state: ChromeBookmarkService.AccessState?) -> String {
        switch state {
        case .authorized: NSLocalizedString("已授权", comment: "")
        case .none: NSLocalizedString("正在检查…", comment: "")
        default: NSLocalizedString("未授权", comment: "")
        }
    }

    private func chromeTagTone(_ state: ChromeBookmarkService.AccessState?) -> SettingsStatusBadge.Tone {
        switch state {
        case .authorized: .positive
        case .none: .neutral
        default: .warning
        }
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

    private func openSettings(_ permission: SystemPermission) {
        do { try SystemPermissions.openSettings(permission) }
        catch { app.settingsToast.showError(error.localizedDescription) }
    }
}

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
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            Text(NSLocalizedString("Chrome 书签与链接搜索", comment: ""))
                                .help(NSLocalizedString("授权 Chrome 文件夹后可搜索书签和链接。历史记录搜索默认关闭，仅在开启后在本机只读访问", comment: ""))
                            if let state = app.chromeBookmarkAccessState {
                                SettingsStatusBadge(title: NSLocalizedString(state == .authorized ? "已授权" : "未授权", comment: ""),
                                                    tone: state == .authorized ? .positive : .warning)
                                    .accessibilityLabel(NSLocalizedString(state.rawValue, comment: ""))
                            }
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

struct PermissionSettingsRow: View {
    let permission: SystemPermission
    let model: PermissionSettingsModel
    let toast: SettingsToastModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            Text(NSLocalizedString(permission.title, comment: ""))
            if let state = model.states[permission] {
                SettingsStatusBadge(title: tagTitle(state), tone: tagTone(state))
                    .padding(.leading, SettingsMetrics.rowSpacing)
                    .accessibilityLabel(NSLocalizedString(state.rawValue, comment: ""))
            }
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

    private func tagTitle(_ state: PermissionState) -> String {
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

    private func openSettings() {
        do { try SystemPermissions.openSettings(permission) }
        catch { toast.showError(error.localizedDescription) }
    }
}

extension View {
    @MainActor
    func onPermissionRefresh(_ refresh: @escaping @MainActor () async -> Void) -> some View {
        // The Settings window is hosted in AppKit, where scenePhase stays `.background`, so the
        // auto-refresh must not depend on it. Poll while the page is mounted and refresh as soon
        // as the app becomes active again (for example, after returning from System Settings).
        self.task {
            while !Task.isCancelled {
                await refresh()
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }
}

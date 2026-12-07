import SwiftUI
import Combine
import Observation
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
        for permission in SystemPermission.allCases.filter { $0 != .notifications } {
            let state = await readState(permission)
            guard revision == currentRevision, requesting == nil, !Task.isCancelled else { return }
            states[permission] = state
        }
    }
}

struct PermissionSettings: View {
    @Bindable var app: AppModel
    @State private var requestingChrome = false
    @State private var refreshing = false
    @State private var model = PermissionSettingsModel()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    private let refreshTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        SettingsForm {
            Section(NSLocalizedString("系统权限", comment: "")) {
                ForEach(SystemPermission.allCases.filter { $0 != .notifications }) { permission in
                    HStack(spacing: 12) {
                        Text(NSLocalizedString(permission.title, comment: ""))
                        PermissionStatusTag(title: tagTitle(model.states[permission]),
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
                                    SettingsButton(model.requesting == permission ? NSLocalizedString("正在请求…", comment: "") : NSLocalizedString("请求授权", comment: "")) {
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
                    .padding(.vertical, 4)
                }
                HStack(spacing: 12) {
                    Text(NSLocalizedString("Chrome 书签与链接搜索", comment: ""))
                        .help(NSLocalizedString("授权 Chrome 文件夹后启用书签和链接搜索；不读取浏览历史。", comment: ""))
                    PermissionStatusTag(title: chromeTagTitle(app.chromeBookmarkAccessState),
                                        tone: chromeTagTone(app.chromeBookmarkAccessState))
                        .accessibilityLabel(NSLocalizedString(app.chromeBookmarkAccessState?.rawValue ?? "正在检查…", comment: ""))
                    Spacer(minLength: 12)
                    SettingsButton(NSLocalizedString(requestingChrome ? "正在请求…" :
                        app.chromeBookmarkAccessState == .authorized ? "重新授权" : "去授权", comment: "")) {
                        requestingChrome = true
                        Task {
                            await app.authorizeChromeBookmarkFolder()
                            await app.refreshChromeBookmarkAccess()
                            requestingChrome = false
                        }
                    }.disabled(requestingChrome || model.requesting != nil)
                }
                .padding(.vertical, 4)
                HStack {
                    Spacer()
                    SettingsButton(NSLocalizedString("刷新权限状态", comment: ""), isLoading: refreshing) {
                        Task { await refresh(userInitiated: true) }
                    }
                    .disabled(refreshing || requestingChrome || model.requesting != nil)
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

    /// Short tag copy; the full state sentence stays available to VoiceOver through the row's label.
    private func tagTitle(_ state: PermissionState?) -> String {
        switch state {
        case .authorized: return NSLocalizedString("已授权", comment: "")
        case .perTarget: return NSLocalizedString("按需授权", comment: "")
        case .none: return NSLocalizedString("正在检查…", comment: "")
        default: return NSLocalizedString("未授权", comment: "")
        }
    }

    private func tagTone(_ state: PermissionState?) -> PermissionStatusTag.Tone {
        switch state {
        case .authorized, .perTarget: return .granted
        case .none: return .checking
        default: return .missing
        }
    }

    private func chromeTagTitle(_ state: ChromeBookmarkService.AccessState?) -> String {
        switch state {
        case .authorized: return NSLocalizedString("已授权", comment: "")
        case .none: return NSLocalizedString("正在检查…", comment: "")
        default: return NSLocalizedString("未授权", comment: "")
        }
    }

    private func chromeTagTone(_ state: ChromeBookmarkService.AccessState?) -> PermissionStatusTag.Tone {
        switch state {
        case .authorized: return .granted
        case .none: return .checking
        default: return .missing
        }
    }

    private func refresh(userInitiated: Bool = false) async {
        guard !requestingChrome else { return }
        if userInitiated {
            guard !refreshing else { return }
            refreshing = true
        }
        defer {
            if userInitiated { refreshing = false }
        }
        await model.refresh()
        await app.refreshChromeBookmarkAccess()
        if userInitiated {
            app.settingsToast.showSuccess(NSLocalizedString("已刷新权限状态", comment: ""))
        }
    }

    private func openSettings(_ permission: SystemPermission) {
        do { try SystemPermissions.openSettings(permission) }
        catch { app.settingsToast.showError(error.localizedDescription) }
    }
}

/// Inline status pill next to a permission title: subtle green once access is granted, subtle amber while missing.
private struct PermissionStatusTag: View {
    enum Tone { case granted, missing, checking }
    let title: String
    let tone: Tone

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(ink)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(fill, in: Capsule())
            .fixedSize()
    }

    private var fill: ThemeColor {
        switch tone {
        case .granted: return .kBackgroundPositiveSubtle
        case .missing: return .kBackgroundWarningSubtle
        case .checking: return .kBackgroundNeutral
        }
    }

    private var ink: ThemeColor {
        switch tone {
        case .granted: return .kTextPositive
        case .missing: return .kWarning
        case .checking: return .kTextSubtle
        }
    }
}

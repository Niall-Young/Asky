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
    var message: String?
    private var revision = 0
    private let readState: (SystemPermission) async -> PermissionState
    private let requestAccess: (SystemPermission) async throws -> PermissionState

    init(readState: @escaping (SystemPermission) async -> PermissionState = { await SystemPermissions.state($0) },
         requestAccess: @escaping (SystemPermission) async throws -> PermissionState = { try await SystemPermissions.request($0) }) {
        self.readState = readState
        self.requestAccess = requestAccess
    }

    func request(_ permission: SystemPermission) async {
        guard requesting == nil else { return }
        revision += 1
        requesting = permission
        message = nil
        defer { requesting = nil }
        do { states[permission] = try await requestAccess(permission) }
        catch { message = error.localizedDescription }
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
    @State private var model = PermissionSettingsModel()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    private let refreshTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        SettingsForm {
            Section {
                ForEach(SystemPermission.allCases.filter { $0 != .notifications }) { permission in
                    HStack(spacing: 12) {
                        Text(NSLocalizedString(permission.title, comment: ""))
                        Spacer(minLength: 12)
                        PermissionStatusTag(title: tagTitle(model.states[permission]),
                                            tone: tagTone(model.states[permission]))
                            .accessibilityLabel(NSLocalizedString(model.states[permission]?.rawValue ?? "正在检查…", comment: ""))
                        if permission.supportsAppDrag {
                            SettingsButton(NSLocalizedString(model.states[permission] == .authorized ? "重新授权" : "去授权", comment: "")) {
                                model.message = nil
                                PermissionAuthorizationWindow.shared.show(permission, colorScheme: colorScheme)
                            }
                        } else {
                            HStack(spacing: 8) {
                                if let state = model.states[permission], permission.canRequest(from: state) {
                                    SettingsButton(model.requesting == permission ? NSLocalizedString("正在请求…", comment: "") : NSLocalizedString("请求授权", comment: "")) {
                                        Task { await model.request(permission) }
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
                    Spacer(minLength: 12)
                    PermissionStatusTag(title: chromeTagTitle(app.chromeBookmarkAccessState),
                                        tone: chromeTagTone(app.chromeBookmarkAccessState))
                        .accessibilityLabel(NSLocalizedString(app.chromeBookmarkAccessState?.rawValue ?? "正在检查…", comment: ""))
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
                if let message = model.message {
                    Text(message)
                        .font(.system(size: 14))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .textSelection(.enabled)
                }
            } header: {
                SettingsListHeader(title: NSLocalizedString("系统权限", comment: "")) {
                    SettingsButton(NSLocalizedString("刷新权限状态", comment: "")) { Task { await refresh() } }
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

    private func refresh() async {
        guard !requestingChrome else { return }
        await model.refresh()
        await app.refreshChromeBookmarkAccess()
    }

    private func openSettings(_ permission: SystemPermission) {
        do { try SystemPermissions.openSettings(permission) }
        catch { model.message = error.localizedDescription }
    }
}

/// Trailing status pill of a permission row: green once access is granted, orange-yellow while it is missing.
private struct PermissionStatusTag: View {
    enum Tone { case granted, missing, checking }
    let title: String
    let tone: Tone
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(fill, in: Capsule())
            .fixedSize()
    }

    /// Both filled tones stay bright in light and dark appearances, so they always take a dark ink.
    private var fill: Color {
        switch tone {
        case .granted: return ThemeColor.kTextPositive.color(for: scheme)
        case .missing: return ThemeColor.kWarning.color(for: .dark)
        case .checking: return ThemeColor.kBackgroundNeutral.color(for: scheme)
        }
    }

    private var ink: Color {
        switch tone {
        case .granted, .missing: return ThemeColor.kText.color(for: .light)
        case .checking: return ThemeColor.kTextSubtle.color(for: scheme)
        }
    }
}

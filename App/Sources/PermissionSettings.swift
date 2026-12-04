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
        for permission in SystemPermission.allCases.filter({ $0 != .notifications }) {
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

    private static let corePermissions: [SystemPermission] = [
        .fullDiskAccess, .accessibility, .screenRecording
    ]
    private static let appPermissions: [SystemPermission] = [
        .calendar, .reminders, .contacts, .automation
    ]

    var body: some View {
        SettingsForm {
            Section {
                ForEach(Self.corePermissions) { permission in
                    permissionRow(permission)
                }
            } header: {
                Text(NSLocalizedString("核心权限", comment: ""))
            } footer: {
                Text(NSLocalizedString("完全磁盘访问、辅助功能与屏幕录制用于让 Asky 搜索文件、切换窗口并响应全局快捷键", comment: ""))
            }

            Section {
                ForEach(Self.appPermissions) { permission in
                    permissionRow(permission)
                }
                chromeBookmarkRow
            } header: {
                Text(NSLocalizedString("应用与数据权限", comment: ""))
            } footer: {
                Text(NSLocalizedString("授权后，Asky 仅在你发起请求时读取或操作对应的系统数据", comment: ""))
            }

            Section {
                SettingsActionRow(
                    title: NSLocalizedString("刷新权限状态", comment: ""),
                    tone: .accent
                ) {
                    Task { await refresh() }
                }
                if let message = model.message {
                    Text(message)
                        .font(.system(size: 12.5))
                        .foregroundStyle(ThemeColor.kTextNegative)
                        .textSelection(.enabled)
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

    private func permissionRow(_ permission: SystemPermission) -> some View {
        let state = model.states[permission]
        return HStack(spacing: 12) {
            Image(systemName: symbol(for: permission))
                .font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(iconColor(for: permission), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .drawingGroup() // 字形与底色一起栅格化，避免小数坐标下分别取整导致图标偏 1px
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(NSLocalizedString(permission.title, comment: ""))
                Text(NSLocalizedString(state?.rawValue ?? "正在检查…", comment: ""))
                    .font(.system(size: 12))
                    .foregroundStyle(state == .authorized ? ThemeColor.kTextPositive : ThemeColor.kTextSubtle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if permission.supportsAppDrag {
                SettingsLinkButton(title: NSLocalizedString(state == .authorized ? "重新授权" : "去授权", comment: "")) {
                    model.message = nil
                    PermissionAuthorizationWindow.shared.show(permission, colorScheme: colorScheme)
                }
            } else {
                HStack(spacing: 14) {
                    if let state, permission.canRequest(from: state) {
                        SettingsLinkButton(title: model.requesting == permission
                                           ? NSLocalizedString("正在请求…", comment: "")
                                           : NSLocalizedString("请求授权", comment: "")) {
                            Task { await model.request(permission) }
                        }
                        .disabled(model.requesting != nil)
                    }
                    SettingsLinkButton(title: NSLocalizedString("打开系统设置", comment: "")) {
                        openSettings(permission)
                    }
                }
                .fixedSize()
            }
        }
        .padding(.vertical, 2)
    }

    private var chromeBookmarkRow: some View {
        let state = app.chromeBookmarkAccessState
        return HStack(spacing: 12) {
            Image(systemName: "bookmark")
                .font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Color.blue, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .drawingGroup()
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(NSLocalizedString("Chrome 书签与链接搜索", comment: ""))
                Text(NSLocalizedString(state?.rawValue ?? "正在检查…", comment: ""))
                    .font(.system(size: 12))
                    .foregroundStyle(state == .authorized ? ThemeColor.kTextPositive : ThemeColor.kTextSubtle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .help(NSLocalizedString("授权 Chrome 文件夹后启用书签和链接搜索；不读取浏览历史", comment: ""))
            Spacer(minLength: 12)
            SettingsLinkButton(title: NSLocalizedString(requestingChrome ? "正在请求…" :
                state == .authorized ? "重新授权" : "去授权", comment: "")) {
                requestingChrome = true
                Task {
                    await app.authorizeChromeBookmarkFolder()
                    await app.refreshChromeBookmarkAccess()
                    requestingChrome = false
                }
            }
            .disabled(requestingChrome || model.requesting != nil)
        }
        .padding(.vertical, 2)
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

    private func symbol(for permission: SystemPermission) -> String {
        switch permission {
        case .calendar: "calendar"
        case .reminders: "checklist"
        case .contacts: "person.crop.rectangle"
        case .screenRecording: "record.circle"
        case .accessibility: "accessibility"
        case .automation: "gearshape.2"
        case .notifications: "bell.badge"
        case .fullDiskAccess: "externaldrive.badge.checkmark"
        }
    }

    private func iconColor(for permission: SystemPermission) -> Color {
        switch permission {
        case .calendar, .screenRecording: .red
        case .reminders: .orange
        case .contacts: .brown
        case .automation: .gray
        case .accessibility: .blue
        case .notifications: .purple
        case .fullDiskAccess: .green
        }
    }
}

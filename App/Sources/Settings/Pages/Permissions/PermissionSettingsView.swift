import Combine
import Observation
import SwiftUI
import Theme
import ToolService

/// Keep older asynchronous reads from overwriting the result of a user request.
@MainActor @Observable
final class PermissionSettingsModel {
    static let permissions = SystemPermission.allCases.filter { $0 != .notifications }
    // Full Disk Access opens chat.db. Only probe it on appearance, return or manual refresh.
    static let pollingPermissions = permissions.filter { $0 != .fullDiskAccess }
    var states: [SystemPermission: PermissionState] = [:]
    var requesting: SystemPermission?
    private var revision = 0
    @ObservationIgnored private var activeReads = 0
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

    func poll() async {
        guard activeReads == 0 else { return }
        await refresh(Self.pollingPermissions)
    }

    func refresh(_ permissions: [SystemPermission] = PermissionSettingsModel.permissions) async {
        guard requesting == nil else { return }
        revision += 1
        let currentRevision = revision
        activeReads += 1
        defer { activeReads -= 1 }
        var snapshot = states
        for permission in permissions {
            let state = await readState(permission)
            guard revision == currentRevision, requesting == nil, !Task.isCancelled else { return }
            snapshot[permission] = state
        }
        // One notification for an entire refresh, none for unchanged polls.
        if snapshot != states { states = snapshot }
    }
}

struct PermissionSettingsView: View {
    @Bindable var app: AppModel
    @State private var refreshing = false
    @State private var model = PermissionSettingsModel()

    private var hasPendingStates: Bool {
        PermissionSettingsModel.permissions.contains { model.states[$0] == nil }
    }

    var body: some View {
        let refreshAction = SettingsPageIconAction(
            image: Image(mingCute: "arrow.clockwise"), title: L10n.text("刷新权限状态"),
            identifier: "permissions-refresh", showsTitle: true, isLoading: refreshing,
            isDisabled: model.requesting != nil
        ) { Task { await refresh(userInitiated: true) } }
        SettingsPageScaffold(tab: .permissions, iconAction: refreshAction) {
            SettingsForm {
                Section {
                    ForEach(PermissionSettingsModel.permissions) { permission in
                        PermissionSettingsRow(permission: permission, model: model, toast: app.settingsToast)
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
        .onPermissionRefresh(onPoll: { await model.poll() }) { await refresh() }
    }

    private func refresh(userInitiated: Bool = false) async {
        guard !refreshing, model.requesting == nil else { return }
        let feedback = userInitiated ? SettingsRefreshFeedback() : nil
        if userInitiated { refreshing = true }
        defer {
            if userInitiated { refreshing = false }
        }
        await model.refresh()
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
    var trailingBadge = false

    var body: some View {
        HStack(spacing: SettingsMetrics.rowSpacing) {
            Text(title)
                .frame(maxWidth: trailingBadge ? .infinity : nil, alignment: .leading)
            if let state {
                SettingsStatusBadge(title: tagTitle(state), tone: tagTone(state))
                    .accessibilityLabel(detail ?? L10n.text(state.rawValue))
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
}

extension LauncherSystemArtwork {
    static func permission(_ permission: SystemPermission) -> Self {
        switch permission {
        case .calendar:
            Self(request: .application(bundleID: "com.apple.iCal"), fallback: .permissionFallback("calendar"))
        case .reminders:
            Self(request: .application(bundleID: "com.apple.reminders"), fallback: .permissionFallback("checklist"))
        case .contacts:
            Self(request: .application(bundleID: "com.apple.AddressBook"), fallback: .permissionFallback("person.crop.circle"))
        case .microphone:
            Self(request: .privacyGraphic(.microphone), fallback: .permissionFallback("waveform", asset: "SettingsSidebar-VoiceInput"))
        case .speechRecognition:
            Self(request: .privacyGraphic(.waveform), fallback: .permissionFallback("waveform"))
        case .screenRecording: .systemSetting(SystemSettingCatalog.pane(for: .privacyScreenRecording))
        case .accessibility: .systemSetting(SystemSettingCatalog.pane(for: .privacyAccessibility))
        case .automation: .systemSetting(SystemSettingCatalog.pane(for: .privacyAutomation))
        case .fullDiskAccess: .systemSetting(SystemSettingCatalog.pane(for: .privacyFullDiskAccess))
        case .notifications: .systemSetting(SystemSettingCatalog.pane(for: .notifications))
        }
    }
}

struct PermissionSettingsRow: View {
    let permission: SystemPermission
    let model: PermissionSettingsModel
    let toast: SettingsToastModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let state = model.states[permission]
        let trailingBadge = state == .authorized || state == .perTarget
        HStack(spacing: 0) {
            LauncherSystemArtwork.permission(permission)
                .settingsListIcon()
                .padding(.trailing, SettingsMetrics.listIconSpacing)
            PermissionSettingsLabel(title: permission.title, state: state, trailingBadge: trailingBadge)
            if let state, !trailingBadge {
                Spacer(minLength: 8)
                SettingsButton(L10n.text("去授权"),
                               isLoading: model.requesting == permission ? true : nil) {
                    grant(from: state)
                }
                .disabled(model.requesting != nil)
            }
        }
    }

    private func grant(from state: PermissionState) {
        if permission.supportsAppDrag {
            PermissionAuthorizationWindow.shared.show(permission, colorScheme: colorScheme)
        } else if permission.canRequest(from: state) {
            Task {
                if let error = await model.request(permission) {
                    toast.showError(error)
                }
            }
        } else {
            openSettings()
        }
    }

    private func openSettings() {
        do { try SystemPermissions.openSettings(permission) }
        catch { toast.showError(error.localizedDescription) }
    }
}

extension View {
    @MainActor
    func onPermissionRefresh(poll: Bool = true, onPoll: (@MainActor () async -> Void)? = nil,
                             _ refresh: @escaping @MainActor () async -> Void) -> some View {
        modifier(PermissionRefreshModifier(refresh: refresh, periodic: poll ? (onPoll ?? refresh) : nil))
    }
}

private struct PermissionRefreshModifier: ViewModifier {
    let refresh: @MainActor () async -> Void
    let periodic: (@MainActor () async -> Void)?
    @State private var windowActive = false

    func body(content: Content) -> some View {
        content
            .task { await refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
                .merge(with: NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification))) { _ in
                Task { await refresh() }
            }
            .background {
                if periodic != nil {
                    WindowActivityObserver(isActive: $windowActive)
                        .task(id: windowActive) {
                            guard windowActive, let periodic else { return }
                            while !Task.isCancelled {
                                do { try await Task.sleep(for: .seconds(2)) }
                                catch { return }
                                guard !Task.isCancelled else { return }
                                await periodic()
                            }
                        }
                }
            }
    }
}

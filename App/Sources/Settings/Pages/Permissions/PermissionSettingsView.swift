import Combine
import Observation
import SwiftUI
import Theme
import ToolService

/// Keep older asynchronous reads from overwriting the result of a user request.
@MainActor @Observable
final class PermissionSettingsModel {
    static let corePermissions: [SystemPermission] = [.accessibility, .screenRecording]
    static let permissions = corePermissions + SystemPermission.allCases.filter {
        $0 != .notifications && !corePermissions.contains($0)
    }
    // Full Disk Access opens chat.db. Skip it during periodic polling.
    static let pollingPermissions = permissions.filter { $0 != .fullDiskAccess }
    // Rows observe only their own slot, including when a background sweep finishes.
    @MainActor @Observable
    fileprivate final class Slot {
        var value: PermissionState?
        @ObservationIgnored var revision = 0
    }

    @MainActor @Observable
    final class Snapshot {
        private(set) var hasPendingStates = true
        private let slots = Dictionary(uniqueKeysWithValues: SystemPermission.allCases.map { ($0, Slot()) })

        subscript(permission: SystemPermission) -> PermissionState? {
            get { slots[permission]?.value }
            set {
                guard let slot = slots[permission], slot.value != newValue else { return }
                slot.value = newValue
                if hasPendingStates || newValue == nil {
                    let pending = PermissionSettingsModel.permissions.contains { slots[$0]?.value == nil }
                    if pending != hasPendingStates { hasPendingStates = pending }
                }
            }
        }

        func beginRead(_ permission: SystemPermission) -> Int {
            let slot = slots[permission]!
            slot.revision += 1
            return slot.revision
        }

        func isCurrent(_ permission: SystemPermission, revision: Int) -> Bool {
            slots[permission]?.revision == revision
        }
    }

    let states = Snapshot()
    var requesting: SystemPermission?
    @ObservationIgnored private var didPrewarm = false
    @ObservationIgnored private var activeReads = 0
    private let readStatuses: ([SystemPermission]) async -> [SystemPermission: PermissionState]
    private let requestAccess: (SystemPermission) async throws -> PermissionState

    init(readState: ((SystemPermission) async -> PermissionState)? = nil,
         requestAccess: @escaping (SystemPermission) async throws -> PermissionState = { try await SystemPermissions.request($0) }) {
        if let readState {
            self.readStatuses = { permissions in
                var states: [SystemPermission: PermissionState] = [:]
                for permission in permissions { states[permission] = await readState(permission) }
                return states
            }
        } else {
            self.readStatuses = { await SystemPermissions.readStatuses($0) }
        }
        self.requestAccess = requestAccess
    }

    func prewarmIfNeeded() {
        guard !didPrewarm else { return }
        didPrewarm = true
        Task(priority: .utility) { await refresh() }
        Task(priority: .utility) {
            let requests = Self.permissions.map { LauncherSystemArtwork.permission($0).request }
            await withTaskGroup(of: Void.self) { group in
                for request in requests {
                    group.addTask { _ = await ToolService.loadLauncherPresentation(for: request) }
                }
            }
        }
    }

    @discardableResult
    func request(_ permission: SystemPermission) async -> String? {
        guard requesting == nil else { return nil }
        _ = states.beginRead(permission)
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
        activeReads += 1
        defer { activeReads -= 1 }
        // A feature row may refresh while the full snapshot is still loading.
        // Only supersede reads of the same permission.
        let reads = permissions.map { ($0, states.beginRead($0)) }
        let statuses = await readStatuses(permissions)
        guard !Task.isCancelled else { return }
        for (permission, revision) in reads where states.isCurrent(permission, revision: revision) {
            states[permission] = statuses[permission]
        }
    }
}

extension PermissionState {
    fileprivate var isEnabled: Bool { self == .authorized || self == .perTarget }
}

struct PermissionGroup: Identifiable {
    let enabled: Bool
    let permissions: [SystemPermission]
    var id: Bool { enabled }

    @MainActor
    static func groups(in snapshot: PermissionSettingsModel.Snapshot, firstRows: Bool = false) -> [Self] {
        let permissions = PermissionSettingsModel.permissions
        let rows = permissions.prefix(firstRows ? 3 : permissions.count)
        let grouped = Dictionary(grouping: rows) { snapshot[$0]?.isEnabled == true }
        let needsCore = PermissionSettingsModel.corePermissions.contains { snapshot[$0]?.isEnabled == false }
        return [!needsCore, needsCore].compactMap { enabled in
            grouped[enabled].map { Self(enabled: enabled, permissions: $0) }
        }
    }
}

struct PermissionSettingsView: View {
    @Bindable var app: AppModel
    @State private var refreshing = false
    @Environment(\.settingsPreparation) private var preparation
    private var model: PermissionSettingsModel { app.permissionSettings }

    var body: some View {
        let refreshAction = SettingsPageIconAction(
            image: Image(mingCute: "arrow.clockwise"), title: L10n.text("刷新权限状态"),
            identifier: "permissions-refresh", showsTitle: true, isLoading: refreshing,
            isDisabled: model.requesting != nil
        ) { Task { await refresh(userInitiated: true) } }
        SettingsPageScaffold(tab: .permissions, iconAction: refreshAction) {
            let groups = PermissionGroup.groups(in: model.states, firstRows: preparation == .firstRows)
            SettingsForm {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.permissions) { permission in
                            PermissionOverviewRow(permission: permission, model: model, toast: app.settingsToast)
                        }
                    } header: {
                        if groups.count > 1 {
                            Text(group.enabled ? L10n.text("已开启") : L10n.text("未开启"))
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
    @State private var model: PermissionSettingsModel

    init(permission: SystemPermission, toast: SettingsToastModel,
         model: PermissionSettingsModel = PermissionSettingsModel()) {
        self.permission = permission
        self.toast = toast
        _model = State(initialValue: model)
    }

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

struct PermissionOverviewRow: View {
    let permission: SystemPermission
    let model: PermissionSettingsModel
    let toast: SettingsToastModel
    @Environment(\.colorScheme) private var scheme

    static func symbol(for permission: SystemPermission) -> String {
        switch permission {
        case .accessibility: "hand.draw"
        case .screenRecording: "display"
        case .calendar: "calendar"
        case .reminders: "checklist"
        case .contacts: "person.crop.circle"
        case .microphone: "mic"
        case .speechRecognition: "waveform"
        case .automation: "gearshape"
        case .fullDiskAccess: "storage"
        case .notifications: "app.badge"
        }
    }

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: 7, style: .continuous)
        HStack(spacing: SettingsMetrics.listIconSpacing) {
            SettingsListGlyph(symbol: Self.symbol(for: permission))
                .frame(width: 28, height: 28)
                .background(.white.opacity(scheme == .dark ? 0.07 : 1), in: tile)
                .overlay(tile.strokeBorder(scheme == .dark ? .white.opacity(0.14) : .black.opacity(0.1),
                                           lineWidth: 0.5))
            Text(permission.title).lineLimit(1)
            Spacer(minLength: 0)
            if let state = model.states[permission] {
                if state.isEnabled {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(state == .authorized ? ThemeColor.kTextPositive : ThemeColor.kTextSubtlest)
                            .opacity(0.8)
                            .frame(width: 6, height: 6)
                        Text(state == .authorized ? L10n.text("已授权") : L10n.text("按需授权"))
                            .font(.system(size: SettingsMetrics.sectionHeaderSize))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    }
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L10n.text(state.rawValue))
                    .accessibilityIdentifier("permission-status-" + permission.id)
                } else {
                    PermissionGrantButton(permission: permission, state: state, model: model, toast: toast,
                                          reserveLoadingSpace: true)
                }
            }
        }
    }
}

struct PermissionSettingsRow: View {
    let permission: SystemPermission
    let model: PermissionSettingsModel
    let toast: SettingsToastModel

    var body: some View {
        let state = model.states[permission]
        let trailingBadge = state?.isEnabled == true
        HStack(spacing: 0) {
            LauncherSystemArtwork.permission(permission)
                .settingsListIcon()
                .padding(.trailing, SettingsMetrics.listIconSpacing)
            PermissionSettingsLabel(title: permission.title, state: state, trailingBadge: trailingBadge)
            if let state, !trailingBadge {
                Spacer(minLength: 8)
                PermissionGrantButton(permission: permission, state: state, model: model, toast: toast)
            }
        }
    }
}

private struct PermissionGrantButton: View {
    let permission: SystemPermission
    let state: PermissionState
    let model: PermissionSettingsModel
    let toast: SettingsToastModel
    var reserveLoadingSpace = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let loading = model.requesting == permission
        SettingsButton(L10n.text("去授权"), isLoading: reserveLoadingSpace || loading ? loading : nil) {
            grant(from: state)
        }
        .disabled(model.requesting != nil)
        .accessibilityIdentifier("permission-grant-" + permission.id)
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
    @Environment(\.settingsPreparation) private var preparation
    private var active: Bool { preparation == .visible }
    let refresh: @MainActor () async -> Void
    let periodic: (@MainActor () async -> Void)?
    @State private var windowActive = false

    func body(content: Content) -> some View {
        content
            .task(id: active) { if active { await refresh() } }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
                .merge(with: NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification))) { _ in
                if active { Task { await refresh() } }
            }
            .background {
                if active, periodic != nil {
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

import AppKit
import AVFoundation
import Speech
import EventKit
@preconcurrency import Contacts
import UserNotifications
import UniformTypeIdentifiers
import Contracts
import os

public enum SystemPermission: String, CaseIterable, Identifiable, Sendable {
    case calendar, reminders, contacts, microphone, speechRecognition, screenRecording, accessibility, automation, notifications, fullDiskAccess
    public var id: String { rawValue }
    public var supportsAppDrag: Bool { self == .accessibility || self == .screenRecording || self == .fullDiskAccess }
    // These APIs report only a Boolean, so false cannot distinguish never requested from denied.
    public func canRequest(from state: PermissionState) -> Bool {
        state.canRequest || (supportsAppDrag && state == .denied)
    }
    public var title: String {
        switch self {
        case .calendar: CoreLocalization.text("日历")
        case .reminders: CoreLocalization.text("提醒事项")
        case .contacts: CoreLocalization.text("通讯录")
        case .microphone: CoreLocalization.text("麦克风")
        case .speechRecognition: CoreLocalization.text("语音识别")
        case .screenRecording: CoreLocalization.text("屏幕录制")
        case .accessibility: CoreLocalization.text("辅助功能")
        case .automation: CoreLocalization.text("自动化")
        case .notifications: CoreLocalization.text("通知")
        case .fullDiskAccess: CoreLocalization.text("完全磁盘访问")
        }
    }
    var pane: String {
        switch self {
        case .calendar: "Privacy_Calendars"
        case .reminders: "Privacy_Reminders"
        case .contacts: "Privacy_Contacts"
        case .microphone: "Privacy_Microphone"
        case .speechRecognition: "Privacy_SpeechRecognition"
        case .screenRecording: "Privacy_ScreenCapture"
        case .accessibility: "Privacy_Accessibility"
        case .automation: "Privacy_Automation"
        case .notifications: ""
        case .fullDiskAccess: "Privacy_AllFiles"
        }
    }
    var tccService: String? {
        switch self {
        case .screenRecording: "ScreenCapture"
        case .accessibility: "Accessibility"
        case .fullDiskAccess: "SystemPolicyAllFiles"
        default: nil
        }
    }
    /// Screen capture access is read once per process, so a new grant applies only after relaunch.
    public var requiresRelaunchAfterGrant: Bool { self == .screenRecording }
    public static func source(_ source: DataSourceID) -> Self? {
        switch source {
        case .calendar: .calendar
        case .reminders: .reminders
        case .contacts: .contacts
        default: nil
        }
    }
}

public enum PermissionState: String, Sendable {
    case notDetermined = "尚未请求"
    case authorized = "已授权"
    case denied = "未授权，请到系统设置开启"
    case restricted = "系统限制，无法请求"
    case writeOnly = "仅允许写入，需要完全访问"
    case perTarget = "按目标应用授权，首次使用时请求"
    public var canRequest: Bool { self == .notDetermined || self == .writeOnly }
}

/// Native permission operations live alongside ToolService, never in the model runtime.
@MainActor
public enum SystemPermissions {
    @TaskLocal nonisolated static var allowPrompts = true
    private static let events = EKEventStore()
    private static let contacts = CNContactStore()
    private static var pending: [SystemPermission: Task<PermissionState, Error>] = [:]

    public nonisolated static func eventState(_ status: EKAuthorizationStatus) -> PermissionState {
        switch status {
        case .notDetermined: .notDetermined
        case .fullAccess, .authorized: .authorized
        case .writeOnly: .writeOnly
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .restricted
        }
    }

    public nonisolated static var contactsState: PermissionState {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .restricted
        }
    }

    public static func state(_ permission: SystemPermission) async -> PermissionState {
        return await readStatuses([permission])[permission] ?? .restricted
    }

    /// One dispatch for a settings sweep. Even status-only TCC calls can block on IPC.
    public static func readStatuses(_ permissions: [SystemPermission]) async -> [SystemPermission: PermissionState] {
        var result: [SystemPermission: PermissionState] = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var statuses: [SystemPermission: PermissionState] = [:]
                for permission in permissions where permission != .notifications {
                    statuses[permission] = readStatus(permission)
                }
                continuation.resume(returning: statuses)
            }
        }
        if permissions.contains(.notifications) {
            switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
            case .notDetermined: result[.notifications] = .notDetermined
            case .authorized, .provisional: result[.notifications] = .authorized
            case .denied: result[.notifications] = .denied
            @unknown default: result[.notifications] = .restricted
            }
        }
        return result
    }

    private nonisolated static func readStatus(_ permission: SystemPermission) -> PermissionState {
        switch permission {
        case .calendar: return eventState(EKEventStore.authorizationStatus(for: .event))
        case .reminders: return eventState(EKEventStore.authorizationStatus(for: .reminder))
        case .contacts:
            return contactsState
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .notDetermined: return .notDetermined
            case .authorized: return .authorized
            case .denied: return .denied
            default: return .restricted
            }
        case .speechRecognition:
            switch SFSpeechRecognizer.authorizationStatus() {
            case .notDetermined: return .notDetermined
            case .authorized: return .authorized
            case .denied: return .denied
            default: return .restricted
            }
        case .screenRecording: return CGPreflightScreenCaptureAccess() ? .authorized : .denied
        case .accessibility: return AXIsProcessTrusted() ? .authorized : .denied
        case .automation: return .perTarget
        // There is no query API; the Messages database opening read-only is the only reliable signal.
        case .fullDiskAccess:
            return MessagesHistoryReader().isReadable ? .authorized : .denied
        case .notifications: preconditionFailure("Notification status is asynchronous")
        }
    }

    public static func request(_ permission: SystemPermission) async throws -> PermissionState {
        if let task = pending[permission] { return try await task.value }
        let task = Task { @MainActor in
            let current = await state(permission)
            guard permission.canRequest(from: current) else { return current }
            if permission == .microphone || permission == .speechRecognition {
                let key = permission == .microphone ? "NSMicrophoneUsageDescription" : "NSSpeechRecognitionUsageDescription"
                guard let usage = Bundle.main.object(forInfoDictionaryKey: key) as? String, !usage.isEmpty else {
                    return .restricted
                }
                if permission == .microphone {
                    _ = await AVCaptureDevice.requestAccess(for: .audio)
                } else {
                    await withCheckedContinuation { continuation in
                        SFSpeechRecognizer.requestAuthorization { @Sendable _ in continuation.resume() }
                    }
                }
                return await state(permission)
            }
            NSApp.activate()
            switch permission {
            case .calendar: return try await events.requestFullAccessToEvents() ? .authorized : await state(permission)
            case .reminders: return try await events.requestFullAccessToReminders() ? .authorized : await state(permission)
            case .contacts: return try await contacts.requestAccess(for: .contacts) ? .authorized : await state(permission)
            case .notifications: return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) ? .authorized : await state(permission)
            case .screenRecording: _ = CGRequestScreenCaptureAccess()
            case .accessibility: _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            default: break
            }
            return await state(permission)
        }
        pending[permission] = task
        return try await withTaskCancellationHandler {
            defer { pending[permission] = nil }
            return try await task.value
        } onCancel: {
            Task { @MainActor in
                cancelPending(permission)
            }
        }
    }

    /// Cancels and removes a hung permission request so subsequent calls are not permanently wedged.
    public static func cancelPending(_ permission: SystemPermission) {
        pending.removeValue(forKey: permission)?.cancel()
    }

    /// Cancels any hung permission request associated with `source`.
    public static func cancelPending(for source: DataSourceID) {
        guard let permission = SystemPermission.source(source) else { return }
        cancelPending(permission)
    }

    /// Test/diagnostics visibility into whether a permission request is currently tracked as pending.
    public static func hasPendingRequest(_ permission: SystemPermission) -> Bool {
        pending[permission] != nil
    }

    /// Registers a pending permission task directly (used for deterministic timeout cleanup tests).
    static func registerPendingTask(_ task: Task<PermissionState, Error>, for permission: SystemPermission) {
        pending[permission] = task
    }

    public static func require(_ source: DataSourceID, origin: CallerOrigin) async throws {
        guard let permission = SystemPermission.source(source) else { return }
        var current = await state(permission)
        // External clients cannot cause system prompts. Grant access in the native app first.
        if case .mcp = origin {} else if allowPrompts && current.canRequest {
            do { current = try await request(permission) }
            catch { throw ToolError(.permissionDenied, CoreLocalization.format("%@授权请求失败：%@。请打开 Asky 设置 › 系统权限。", String(describing: permission.title), String(describing: error.localizedDescription))) }
        }
        guard current == .authorized else {
            throw ToolError(.permissionDenied, CoreLocalization.format("%@：%@。请打开 Asky 设置 › 系统权限；授权后重新发送请求。", String(describing: permission.title), String(describing: CoreLocalization.text(current.rawValue))))
        }
    }

    public static func openSettings(_ permission: SystemPermission) throws {
        let link = permission == .notifications
            ? "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
            : "x-apple.systempreferences:com.apple.preference.security?\(permission.pane)"
        guard let url = URL(string: link), NSWorkspace.shared.open(url) else {
            throw ToolError(.adapterFailure, CoreLocalization.format("无法打开系统设置。请手动进入系统设置 › 隐私与安全性 › %@。", String(describing: permission.title)))
        }
    }

    /// Drag the running bundle, never another build found by bundle identifier.
    public static var appURL: URL { Bundle.main.bundleURL }
    public static var appIcon: NSImage { NSWorkspace.shared.icon(forFile: appURL.path) }

    public static func canDragApp(at url: URL) -> Bool {
        url.isFileURL && url.pathExtension == "app" && !url.pathComponents.contains("AppTranslocation")
    }

    public static func appDragProvider() -> NSItemProvider? {
        appDragProvider(for: appURL)
    }

    static func appDragProvider(for url: URL) -> NSItemProvider? {
        guard canDragApp(at: url) else { return nil }
        let provider = NSItemProvider()
        provider.suggestedName = url.lastPathComponent
        let data = Data(url.absoluteString.utf8)
        provider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    /// Ad-hoc builds are recorded by cdhash, so an entry left by an older build stays switched on
    /// without applying, and System Settings ignores a drop while that entry exists.
    /// Clearing only this bundle's entry lets the drop record the running build.
    public static func resetAuthorization(_ permission: SystemPermission) async {
        guard let service = permission.tccService, let bundleID = Bundle.main.bundleIdentifier else { return }
        let spec = SystemCommandSpec(
            executablePath: "/usr/bin/tccutil",
            arguments: ["reset", service, bundleID],
            timeout: 15
        )
        _ = try? await SystemActionCommandRunner.run(spec)
    }

    public static func relaunchApp() throws {
        try ToolService.reopenInstalledAppAfterExit(at: appURL)
        NSApp.terminate(nil)
    }

    public static func openAuthorizationSettings(_ permission: SystemPermission) throws -> PermissionSettingsSession {
        let session = PermissionSettingsSession(permission: permission)
        try openSettings(permission)
        return session
    }
}

/// Track only the settings application and permission pane opened by this flow.
@MainActor
public final class PermissionSettingsSession {
    private let permission: SystemPermission
    private var application: NSRunningApplication?

    fileprivate init(permission: SystemPermission) { self.permission = permission }

    private func resolveApplication() -> NSRunningApplication? {
        if let application { return application.isTerminated ? nil : application }
        application = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first
        return application
    }

    private var paneTitles: Set<String> {
        switch permission {
        case .screenRecording:
            ["录屏与系统录音", "屏幕录制", "屏幕与系统音频录制", "Screen Recording", "Screen & System Audio Recording"]
        case .accessibility:
            ["辅助功能", "设备控制和数据访问", "Accessibility", "Device Control and Data Access"]
        case .fullDiskAccess:
            ["完全磁盘访问权限", "完全磁盘访问", "Full Disk Access"]
        default: []
        }
    }

    private static let queue = DispatchQueue(label: "app.asky.permission-settings", qos: .userInitiated)

    /// Cancelling a follower also retires reads still queued behind a slow Settings reply.
    private static func run<T: Sendable>(_ operation: @escaping @Sendable (OSAllocatedUnfairLock<Bool>) -> T?) async -> T? {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    continuation.resume(returning: cancelled.withLock { $0 } ? nil : operation(cancelled))
                }
            }
        } onCancel: { cancelled.withLock { $0 = true } }
    }

    private nonisolated static func visibleWindows(pid: pid_t) -> [[String: Any]] {
        guard let windows = AXWindowHelper.onScreenWindowListing() else { return [] }
        return windows.filter {
            ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid &&
            ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
        }
    }

    /// A prompt can appear in front of the pane. Select the largest window off-main.
    public func windowFrame() async -> CGRect? {
        guard let app = resolveApplication(), !Task.isCancelled else { return nil }
        let pid = app.processIdentifier
        let rect: CGRect? = await Self.run { _ in
            let frames = Self.visibleWindows(pid: pid).compactMap { window -> CGRect? in
                guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: bounds), !rect.isEmpty else { return nil }
                return rect
            }
            return frames.max { $0.width * $0.height < $1.width * $1.height }
        }
        guard !Task.isCancelled, !app.isTerminated, let rect, let primary = NSScreen.screens.first else { return nil }
        return CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Never quit System Settings or dismiss a different pane the user has navigated to.
    public func dismiss() async {
        guard let app = resolveApplication(), app.processIdentifier != getpid(), !Task.isCancelled else { return }
        let pid = app.processIdentifier, titles = paneTitles
        let hide = await Self.run { cancelled in
            Self.shouldHide(pid: pid, titles: titles, cancelled: cancelled)
        }
        if hide == true, !Task.isCancelled, !app.isTerminated { _ = app.hide() }
    }

    private nonisolated static func shouldHide(pid: pid_t, titles: Set<String>, cancelled: OSAllocatedUnfairLock<Bool>) -> Bool {
        guard AXIsProcessTrusted() else {
            return visibleWindows(pid: pid).contains { titles.contains($0[kCGWindowName as String] as? String ?? "") }
        }
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return false }
        for window in windows {
            guard !cancelled.withLock({ $0 }) else { return false }
            AXUIElementSetMessagingTimeout(window, 0.2)
            var title: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success,
                  let title = title as? String, titles.contains(title) else { continue }
            var button: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &button) == .success,
                  let button, CFGetTypeID(button) == AXUIElementGetTypeID() else { return true }
            guard !cancelled.withLock({ $0 }) else { return false }
            return AXUIElementPerformAction(unsafeDowncast(button, to: AXUIElement.self), kAXPressAction as CFString) != .success
        }
        return false
    }
}

/// A fresh grant completes immediately; regranting must first observe the old grant disappear.
public struct PermissionAuthorizationProgress: Sendable {
    private var observedUnauthorized: Bool
    public private(set) var completed = false

    public init(initialState: PermissionState) { observedUnauthorized = initialState != .authorized }

    public mutating func observe(_ state: PermissionState) -> Bool {
        guard !completed else { return false }
        if state != .authorized { observedUnauthorized = true; return false }
        guard observedUnauthorized else { return false }
        completed = true
        return true
    }
}

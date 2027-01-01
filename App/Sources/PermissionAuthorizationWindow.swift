import AppKit
import SwiftUI
import Observation
import Theme
import ToolService

@MainActor @Observable
final class PermissionAuthorizationModel {
    let permission: SystemPermission
    var docked = false
    var preparing = true
    var regrant = false
    var cardAbsent = false
    var dropped = false
    var needsRelaunch = false
    var message: String?

    init(permission: SystemPermission) { self.permission = permission }
}

@MainActor
struct PermissionAuthorizationSettingsHandle {
    let windowFrame: @MainActor () async -> CGRect?
    let dismiss: @MainActor () async -> Void
}

/// Position reads are independent of the 500 ms grant check. Each restart
/// invalidates any in-flight read, including one that ignores cancellation.
@MainActor
final class PermissionWindowFollower {
    private var task: Task<Void, Never>?
    private var generation = 0

    struct Cadence {
        private var previous: CGRect?
        private var stationary = 0

        mutating func delay(after frame: CGRect?) -> Duration {
            stationary = frame == previous ? min(7, stationary + 1) : 0
            previous = frame
            return .milliseconds(100 + max(0, stationary - 3) * 100)
        }
    }

    func start(read: @escaping @MainActor () async -> CGRect?, apply: @escaping @MainActor (CGRect?) -> Void) {
        stop()
        let request = generation
        task = Task { [weak self] in
            var cadence = Cadence()
            while !Task.isCancelled, self?.generation == request {
                let frame = await read()
                guard !Task.isCancelled, self?.generation == request else { return }
                apply(frame)
                do { try await Task.sleep(for: cadence.delay(after: frame)) } catch { return }
            }
        }
    }

    func stop() {
        generation &+= 1
        task?.cancel()
        task = nil
    }
}

/// A standalone, nonmodal panel follows the top edge of System Settings without activating Asky.
@MainActor
final class PermissionAuthorizationWindow: NSObject, NSWindowDelegate {
    static let shared = PermissionAuthorizationWindow()
    private var panel: NSPanel?
    private weak var hostingView: NSView?
    private var model: PermissionAuthorizationModel?
    private var settingsSession: PermissionAuthorizationSettingsHandle?
    private let follower = PermissionWindowFollower()
    private var observation: Task<Void, Never>?
    private var diskAccessRequest: CheckedContinuation<Bool, Never>?
    private var generation = UUID()
    private let readState: (SystemPermission) async -> PermissionState
    private let openPermissionSettings: (SystemPermission) throws -> PermissionAuthorizationSettingsHandle
    private let resetAuthorization: (SystemPermission) async -> Void

    var window: NSPanel? { panel }

    init(readState: @escaping (SystemPermission) async -> PermissionState = { await SystemPermissions.state($0) },
         openSettings: @escaping (SystemPermission) throws -> PermissionAuthorizationSettingsHandle = {
             let session = try SystemPermissions.openAuthorizationSettings($0)
             return PermissionAuthorizationSettingsHandle(windowFrame: { await session.windowFrame() }, dismiss: { await session.dismiss() })
         },
         resetAuthorization: @escaping (SystemPermission) async -> Void = { await SystemPermissions.resetAuthorization($0) }) {
        self.readState = readState
        self.openPermissionSettings = openSettings
        self.resetAuthorization = resetAuthorization
        super.init()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            center.addObserver(self, selector: #selector(restartFollowing), name: name, object: nil)
        }
        for name in [NSApplication.didChangeScreenParametersNotification, NSWindow.didBecomeKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(restartFollowing), name: name, object: nil)
        }
    }

    func requestFullDiskAccess(colorScheme: ColorScheme) async -> Bool {
        await withCheckedContinuation { continuation in
            show(.fullDiskAccess, colorScheme: colorScheme)
            diskAccessRequest = continuation
        }
    }

    func show(_ permission: SystemPermission, colorScheme: ColorScheme) {
        guard permission.supportsAppDrag else { return }
        cancel()
        let generation = UUID()
        self.generation = generation
        let model = PermissionAuthorizationModel(permission: permission)
        self.model = model
        let view = DSPermissionDialog.Compact(model: model, canDrag: SystemPermissions.canDragApp(at: SystemPermissions.appURL), close: { [weak self] in self?.cancel() },
            reopenSettings: { [weak self] in self?.openSettings(for: model) },
            relaunch: {
                do { try SystemPermissions.relaunchApp() }
                catch { model.message = error.localizedDescription }
            },
            dropEnded: { [weak self] accepted in self?.dropEnded(accepted, model: model, generation: generation) })
            .environment(\.colorScheme, colorScheme)
            .windowSurfaceBackground(in: DSRadius.shape(DSRadius.xxl))
        let host = NSHostingView(rootView: view)
        let panel = AuthorizationPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
        panel.title = "\(permission.title) — Asky"
        panel.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        hostingView = host
        panel.contentView = WindowSurface.glassContentView(host, cornerRadius: PermissionCardLayout.radius)
        if !WindowSurface.usesNativeGlass, let surface = panel.contentView {
            WindowSurface.updateCorners(of: surface, radius: PermissionCardLayout.radius, circular: false)
        }
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        panel.setContentSize(host.fittingSize)
        self.panel = panel
        // Avoid flashing the panel on the wrong display while Settings launches.
        // Still show progress and allow cancellation if preparation or launch is slow.
        Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self, self.generation == generation else { return }
            self.showUnattachedPanel()
        }

        observation = Task { [weak self] in
            guard let self else { return }
            let initial = await self.readState(permission)
            guard self.generation == generation, !Task.isCancelled else { return }
            if initial == .authorized, self.diskAccessRequest != nil {
                self.finishAuthorization()
                return
            }
            model.regrant = initial == .authorized
            // A switched-on entry that does not apply belongs to another build's signature and makes
            // System Settings reject the drop. Remove it so dragging the card adds and enables this build.
            if initial != .authorized {
                await self.resetAuthorization(permission)
                guard self.generation == generation, !Task.isCancelled else { return }
                model.needsRelaunch = permission.requiresRelaunchAfterGrant
            }
            model.preparing = false
            var progress = PermissionAuthorizationProgress(initialState: initial)
            self.openSettings(for: model)
            while self.generation == generation, !Task.isCancelled {
                let state = await self.readState(permission)
                guard self.generation == generation, !Task.isCancelled else { return }
                self.resizeToContent()
                if progress.observe(state) {
                    self.follower.stop()
                    let session = self.settingsSession
                    self.settingsSession = nil
                    await session?.dismiss()
                    guard self.generation == generation, !Task.isCancelled else { return }
                    // The switch is on, but capture keeps failing until Asky restarts.
                    if permission.requiresRelaunchAfterGrant {
                        model.needsRelaunch = true
                        model.dropped = true
                        model.cardAbsent = true
                        self.undock()
                        self.showUnattachedPanel()
                    } else {
                        self.finishAuthorization()
                    }
                    return
                }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
        }
    }

    /// An accepted drop that does not produce a working grant brings the card back for a retry.
    /// Screen recording cannot be confirmed before relaunch, so its card stays hidden.
    private func dropEnded(_ accepted: Bool, model: PermissionAuthorizationModel, generation: UUID) {
        model.cardAbsent = accepted
        guard accepted else { return }
        model.dropped = true
        guard !model.permission.requiresRelaunchAfterGrant else { return }
        Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, self.generation == generation else { return }
            // The drop did not produce a working grant: bring the card back so it can be retried.
            if await self.readState(model.permission) != .authorized {
                guard self.generation == generation else { return }
                model.cardAbsent = false
                self.resizeToContent()
            }
        }
    }

    private func openSettings(for model: PermissionAuthorizationModel) {
        follower.stop()
        settingsSession = nil
        do {
            settingsSession = try openPermissionSettings(model.permission)
            model.message = nil
            resizeToContent()
            restartFollowing()
        } catch {
            model.message = error.localizedDescription
            undock()
            resizeToContent()
            showUnattachedPanel()
        }
    }

    private func finishAuthorization() {
        diskAccessRequest?.resume(returning: true)
        diskAccessRequest = nil
        cancel()
    }

    func cancel() {
        diskAccessRequest?.resume(returning: false)
        diskAccessRequest = nil
        generation = UUID()
        observation?.cancel()
        observation = nil
        follower.stop()
        settingsSession = nil
        let oldPanel = panel
        panel = nil
        hostingView = nil
        model = nil
        oldPanel?.delegate = nil
        oldPanel?.close()
    }

    func windowWillClose(_ notification: Notification) { cancel() }

    private func resizeToContent() {
        guard let panel, let content = hostingView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        if size.width > 0, size.height > 0, size != panel.frame.size {
            panel.setContentSize(size)
            if !WindowSurface.usesNativeGlass { panel.invalidateShadow() }
        }
    }

    private func showUnattachedPanel() {
        guard let panel, !panel.isVisible, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        panel.setFrameTopLeftPoint(NSPoint(x: visible.midX - panel.frame.width / 2, y: visible.maxY - 8))
        panel.makeKeyAndOrderFront(nil)
    }

    private func undock() {
        guard let panel, let model, model.docked else { return }
        model.docked = false
        panel.isMovableByWindowBackground = true
        resizeToContent()
    }

    @objc private func restartFollowing() {
        guard let settingsSession else { return }
        follower.start(read: settingsSession.windowFrame) { [weak self] frame in
            self?.followSettings(frame)
        }
    }

    private func followSettings(_ frame: CGRect?) {
        guard let panel, let model else { return }
        guard model.message == nil, let frame,
              let screen = NSScreen.screens.filter({ $0.frame.intersects(frame) }).max(by: {
                  let a = $0.frame.intersection(frame)
                  let b = $1.frame.intersection(frame)
                  return a.width * a.height < b.width * b.height
              }) else {
            undock()
            return
        }
        let animate = !model.docked && panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        model.docked = true
        panel.isMovableByWindowBackground = false
        let target = Self.dockedFrame(settings: frame, visible: screen.visibleFrame, height: panel.frame.height)
        if panel.frame != target { panel.setFrame(target, display: true, animate: animate) }
        if !panel.isVisible { panel.makeKeyAndOrderFront(nil) }
    }

    static func dockedFrame(settings: CGRect, visible: CGRect, height: CGFloat) -> CGRect {
        // Keep the permission list available as a drop target alongside the alert.
        let width = min(DSSizing.permissionWidth, visible.width)
        let x = min(max(settings.minX, visible.minX), visible.maxX - width)
        let top = min(max(settings.maxY, visible.minY + height), visible.maxY)
        return CGRect(x: x, y: top - height, width: width, height: height)
    }
}

private final class AuthorizationPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { close() }
}

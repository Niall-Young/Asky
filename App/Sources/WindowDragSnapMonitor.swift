import AppKit
import ApplicationServices
import ToolService

@MainActor
protocol WindowDragSnapWindow: Sendable {
    var initialFrame: CGRect { get }
    var preSnapFrame: CGRect? { get }
    var screens: [WindowDragSnap.Screen] { get }
    func frame() async -> CGRect?
    func restore(_ frame: CGRect) async -> Bool
    func commit(_ placement: WindowDragSnap.Placement, expected: CGSize, gap: CGFloat) async
}

extension WindowDragTarget: WindowDragSnapWindow {}

/// A passive monitor. No event is consumed, rewritten or held while AX runs.
@MainActor
final class WindowDragSnapMonitor {
    private var monitor: Any?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var gap: CGFloat = 0
    private var screenGap: CGFloat = 0
    private var drag: Drag?
    private var capture: Task<Void, Never>?
    private var pending: [(CGPoint, TimeInterval)] = []
    private var commit: Task<Void, Never>?

    func configure(_ preferences: SettingsPreferences) {
        stop()
        guard preferences.windowManagementEnabled && preferences.windowDragSnapEnabled else { return }
        gap = CGFloat(preferences.windowGap)
        screenGap = CGFloat(preferences.windowScreenGap)
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.didActivateApplicationNotification) { $0.refreshPermission() }
        observe(workspace, NSWorkspace.activeSpaceDidChangeNotification) { $0.cancel() }
        observe(workspace, NSWorkspace.willSleepNotification) { $0.cancel() }
        observe(.default, NSApplication.didChangeScreenParametersNotification) { $0.cancel() }
        observe(.default, NSApplication.didBecomeActiveNotification) { $0.cancel() }
        refreshPermission()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         action: @escaping @MainActor (WindowDragSnapMonitor) -> Void) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
        observers.append((center, observer))
    }

    private func refreshPermission() {
        guard AXIsProcessTrusted() else {
            removeMonitor()
            return
        }
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [
            .leftMouseDown, .leftMouseDragged, .leftMouseUp, .flagsChanged, .keyDown
        ]) { [weak self] event in
            MainActor.assumeIsolated { self?.receive(event) }
        }
    }

    func stop() {
        for (center, observer) in observers { center.removeObserver(observer) }
        observers.removeAll()
        removeMonitor()
    }

    isolated deinit { stop() }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        cancel()
    }

    private func cancel() {
        capture?.cancel()
        capture = nil
        pending.removeAll()
        drag?.cancel()
        drag = nil
        commit?.cancel()
        commit = nil
    }

    private func receive(_ event: NSEvent) {
        if event.type == .keyDown {
            if event.keyCode == 53 { cancel() }
            return
        }
        guard event.type != .flagsChanged else { return }
        guard event.type == .leftMouseDown || capture != nil || drag != nil else { return }
        guard let point = event.cgEvent?.location else { cancel(); return }
        switch event.type {
        case .leftMouseDown:
            cancel()
            guard AXIsProcessTrusted() else { removeMonitor(); return }
            capture = Task { [weak self] in
                let target = await WindowDragTarget.capture(at: point)
                guard let self, !Task.isCancelled else { return }
                capture = nil
                defer { pending.removeAll() }
                guard let target else { return }
                let session = Drag(target: target, start: point, gap: gap, screenGap: screenGap)
                drag = session
                session.onCancel = { [weak self] in self?.cancel() }
                for (point, time) in pending { session.track(point, at: time) }
            }
        case .leftMouseDragged:
            if capture != nil { pending.append((point, event.timestamp)) }
            else { drag?.track(point, at: event.timestamp) }
        case .leftMouseUp:
            if let drag {
                commit = drag.release(point, at: event.timestamp)
                self.drag = nil
            } else {
                cancel()
            }
        default: break
        }
    }

    @MainActor
    final class Drag {
        let target: any WindowDragSnapWindow
        let screenGap: CGFloat
        var onCancel: (() -> Void)?
        private var state: WindowDragSnap
        private var preview: WindowDragSnapPreviewController?
        private let mouseDown: () -> Bool
        private(set) var sampling: Task<Void, Never>?
        private var watchdog: Task<Void, Never>?
        private var dirty = false
        private var point: CGPoint

        init(target: any WindowDragSnapWindow, start: CGPoint, gap: CGFloat, screenGap: CGFloat? = nil,
             preview: WindowDragSnapPreviewController? = nil,
             mouseDown: @escaping () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }) {
            self.preview = preview
            self.mouseDown = mouseDown
            self.target = target
            self.screenGap = screenGap ?? gap
            point = start
            state = WindowDragSnap(start: start, initialFrame: target.initialFrame, preSnapSize: target.preSnapFrame?.size,
                                   screens: target.screens, gap: gap, screenGap: screenGap)
        }

        func cancel() {
            state.cancel()
            preview?.hide()
            sampling?.cancel()
            watchdog?.cancel()
        }

        func track(_ point: CGPoint, at time: TimeInterval) {
            guard !state.cancelled else { return }
            self.point = point
            state.track(point, at: time)
            if let id = preview?.displayed?.screenID,
               !target.screens.contains(where: { $0.id == id && $0.frame.contains(point) }) {
                preview?.hide()
            }
            sample()
            if watchdog == nil {
                watchdog = Task { [weak self] in
                    while let self, !Task.isCancelled {
                        let now = ProcessInfo.processInfo.systemUptime
                        let delay = min(0.1, max(0, (state.dwellDeadline ?? now + 0.1) - now))
                        do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                        guard mouseDown() else { onCancel?(); return }
                        let time = ProcessInfo.processInfo.systemUptime
                        if let deadline = state.dwellDeadline, time >= deadline {
                            state.track(self.point, at: time)
                            sample()
                        }
                    }
                }
            }
        }

        // At most one AX read in flight. No polling of AX while stationary.
        private func sample() {
            dirty = true
            guard sampling == nil else { return }
            sampling = Task { [weak self] in
                guard let self else { return }
                defer { sampling = nil }
                while dirty && !Task.isCancelled {
                    dirty = false
                    let frame = await target.frame()
                    guard !Task.isCancelled else { return }
                    if let restore = state.observe(frame: frame) {
                        preview?.hide()
                        guard await target.restore(restore) else {
                            if !Task.isCancelled { onCancel?() }
                            return
                        }
                    }
                    guard !Task.isCancelled else { return }
                    if state.cancelled { onCancel?(); return }
                    if let placement = state.preview, let primary = target.screens.first {
                        if preview == nil { preview = WindowDragSnapPreviewController() }
                        preview?.show(placement, primaryHeight: primary.frame.height)
                    } else {
                        preview?.hide()
                    }
                    // Bound the AX rate even when individual reads finish
                    // faster than a high-frequency mouse reports events.
                    try? await Task.sleep(for: .milliseconds(12))
                }
            }
        }

        func release(_ point: CGPoint, at time: TimeInterval) -> Task<Void, Never>? {
            defer { cancel() }
            guard let placement = state.release(at: point, time: time), preview?.displayed == placement else { return nil }
            let expected = state.expectedSize
            return Task { [target, screenGap] in
                await target.commit(placement, expected: expected, gap: screenGap)
            }
        }
    }
}

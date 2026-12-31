import AppKit
import SwiftUI
import ToolService

/// Presents a non-activating floating HUD toast at the bottom center of the active screen,
/// completely decoupled from launcher and clipboard window lifecycles.
@MainActor
final class WindowRoomHUD {
    static let shared = WindowRoomHUD()
    static let defaultDuration: Duration = .seconds(2.4)
    static let alertDuration: Duration = .seconds(3.6)
    static let summaryDuration: Duration = .seconds(3.2)

    private let panel = SurfacePanel()
    private let resize = SurfaceSpring()
    private var loadingToken: UUID?
    private var pointer: ToastActionPointer?
    private var localMovement: Any?
    private var globalMovement: Any?
    #if DEBUG
    private(set) var loadingCount = 0
    #endif
    private var dismissTask: Task<Void, Never>?
    private(set) var current: StatusToast?

    var toastWindow: NSPanel { panel }
    var isVisible: Bool { panel.isVisible }

    private init() {
        panel.ignoresMouseEvents = true
    }

    // hitTest(nil) passes through to sibling views, but only ignoresMouseEvents
    // lets another application's window receive clicks through the HUD.
    func updateActionPointer(at windowPoint: CGPoint) {
        guard let pointer else { return }
        let inside = toastHost?.actionRectInWindow?.contains(windowPoint) == true
        if pointer.inside != inside { pointer.inside = inside }
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
    }

    private func refreshPointer() {
        updateActionPointer(at: panel.mouseLocationOutsideOfEventStream)
    }

    private func trackAction() {
        guard pointer != nil, panel.isVisible else { return }
        panel.acceptsMouseMovedEvents = true
        panel.contentView?.layoutSubtreeIfNeeded()
        refreshPointer()
        localMovement = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            MainActor.assumeIsolated { self?.refreshPointer() }
            return event
        }
        globalMovement = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPointer() }
        }
    }

    private func clearAction() {
        if let localMovement { NSEvent.removeMonitor(localMovement) }
        if let globalMovement { NSEvent.removeMonitor(globalMovement) }
        localMovement = nil
        globalMovement = nil
        pointer = nil
        panel.acceptsMouseMovedEvents = false
        panel.ignoresMouseEvents = true
    }

    static func summaryMessage(for report: WindowRoomRestoreReport) -> String {
        if report.results.isEmpty {
            return String(format: NSLocalizedString("场景「%@」暂无窗口条目", comment: ""), report.roomName)
        }

        var parts: [String] = []
        if report.placedCount > 0 {
            parts.append(String(format: NSLocalizedString("已归位 %d 个窗口", comment: ""), report.placedCount))
        }
        if report.launchedCount > 0 {
            parts.append(String(format: NSLocalizedString("启动 %d 个应用", comment: ""), report.launchedCount))
        }
        if report.primaryFallbackCount > 0 {
            parts.append(String(format: NSLocalizedString("%d 个回退主屏", comment: ""), report.primaryFallbackCount))
        }
        if report.degradedCount > 0 {
            parts.append(String(format: NSLocalizedString("%d 个仅移动位置", comment: ""), report.degradedCount))
        }
        if report.skippedFullScreenCount > 0 {
            parts.append(String(format: NSLocalizedString("跳过 %d 个全屏", comment: ""), report.skippedFullScreenCount))
        }
        if report.skippedNotRunningCount > 0 {
            parts.append(String(format: NSLocalizedString("跳过 %d 个未运行", comment: ""), report.skippedNotRunningCount))
        }
        if report.skippedUnavailableCount > 0 {
            parts.append(String(format: NSLocalizedString("%d 个未就绪", comment: ""), report.skippedUnavailableCount))
        }
        if report.hiddenOtherAppCount > 0 {
            parts.append(String(format: NSLocalizedString("隐藏 %d 个其他应用", comment: ""), report.hiddenOtherAppCount))
        }

        let detail = parts.isEmpty
            ? NSLocalizedString("没有可调整的窗口", comment: "")
            : parts.joined(separator: L10n.text("、", table: .windowManagement))
        return String(format: NSLocalizedString("已恢复「%@」：%@", comment: ""), report.roomName, detail)
    }

    /// Fast restores go straight to the summary. Slow launches reuse the same HUD surface.
    func restore(_ room: WindowRoom, options: WindowTilingOptions) async throws -> WindowRoomRestoreReport {
        let token = UUID()
        let loading = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(180))
            try Task.checkCancellation()
            showLoading(L10n.format("正在恢复「%@」", table: .windowManagement, room.name), token: token)
        }
        defer {
            loading.cancel()
            dismissLoading(token: token)
        }
        let report = try await ToolService.restoreWindowRoom(room, options: options)
        try Task.checkCancellation()
        show(Self.summaryMessage(for: report), kind: report.hasWarnings ? .warning : .success,
             duration: Self.summaryDuration)
        return report
    }

    func showLoading(_ message: String, token: UUID) {
        show(message, kind: .loading)
        if current?.kind == .loading { loadingToken = token }
    }

    func dismissLoading(token: UUID, animated: Bool = true) {
        guard loadingToken == token else { return }
        if animated { fadeOut() } else { dismiss() }
    }

    func show(
        _ message: String,
        kind: StatusToastKind = .success,
        duration: Duration? = nil,
        maxWidth: CGFloat = 460,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        dismissTask?.cancel()
        dismissTask = nil

        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            dismiss()
            return
        }

        clearAction()
        let title = actionTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        var view = ClipboardStatusToast(message: trimmed, kind: kind, inPanel: true)
        if let title, !title.isEmpty, let action {
            let region = ToastActionPointer()
            pointer = region
            view.pointer = region
            view.actionTitle = title
            view.action = { [weak self] in
                guard let self, pointer === region else { return }
                dismiss()
                action()
            }
        }
        let replacingLoading = current?.kind == .loading && kind != .loading
        current = StatusToast(message: trimmed, kind: kind, actionTitle: view.actionTitle)
        loadingToken = nil
        resize.stop()
        panel.alphaValue = 1
        if !replacingLoading || !morph(to: view, maxWidth: maxWidth) {
            let size = panel.setToast(view, maxWidth: maxWidth)
            let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NSScreen.main ?? NSScreen.screens.first
            if let visible = screen?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: (visible.midX - size.width / 2).rounded(), y: (visible.minY + 48).rounded()))
            }
            if NSApp?.activationPolicy() != .prohibited { panel.orderFrontRegardless() }
        }

        trackAction()
        #if DEBUG
        if kind == .loading { loadingCount += 1 }
        #endif
        // Bound the loading indicator even if its owner never dismisses it.
        let timeout: Duration = switch kind {
        case _ where pointer != nil: SettingsToastModel.errorDuration
        case .loading: .seconds(45)
        case .error, .warning: Self.alertDuration
        default: Self.defaultDuration
        }
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration ?? timeout)
            guard !Task.isCancelled else { return }
            self?.fadeOut()
        }
    }

    private var toastHost: ToastActionHostingView<ClipboardStatusToast>? {
        if #available(macOS 26, *), let glass = panel.contentView as? GlassSurfaceView {
            return glass.hostedContent as? ToastActionHostingView<ClipboardStatusToast>
        }
        return (panel.contentView as? LegacySurfaceContainerView)?.hostedContent as? ToastActionHostingView<ClipboardStatusToast>
    }

    /// Keep the glass, hosting view and bottom-centre anchor even if the pointer changed displays.
    private func morph(to view: ClipboardStatusToast, maxWidth: CGFloat) -> Bool {
        guard let host = toastHost else { return false }
        let (view, target) = view.fittedToPanel(maxWidth: maxWidth)
        let from = panel.frame
        let shape = DSRadius.Feedback(height: target.height)
        let animate = panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.12
            host.layer?.add(transition, forKey: "toast")
        }
        host.rootView = view
        resize.onStep = { [weak self, weak panel] progress in
            guard let panel, let surface = panel.contentView else { return }
            let width = (from.width + (target.width - from.width) * progress).rounded()
            let height = (from.height + (target.height - from.height) * progress).rounded()
            panel.setFrame(NSRect(x: (from.midX - width / 2).rounded(), y: from.minY,
                                  width: width, height: height), display: true)
            WindowSurface.updateCorners(of: surface, radius: shape.radius, circular: shape.circular)
            if panel.isVisible { self?.refreshPointer() }
        }
        if animate {
            resize.set(0)
            resize.animate(to: 1, response: 0.14, damping: 1, in: panel)
        } else {
            resize.set(1)
        }
        return true
    }

    private func fadeOut() {
        guard panel.isVisible else { dismiss(); return }
        dismissTask?.cancel()
        clearAction()
        current = nil
        loadingToken = nil
        dismissTask = Task { @MainActor [weak self] in
            let start = ContinuousClock.now
            while !Task.isCancelled {
                let elapsed = start.duration(to: .now) / .milliseconds(140)
                if elapsed >= 1 { break }
                self?.panel.alphaValue = 1 - elapsed
                try? await Task.sleep(for: .milliseconds(10))
            }
            if !Task.isCancelled { self?.dismiss() }
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        resize.stop()
        loadingToken = nil
        clearAction()
        current = nil
        panel.remove()
    }
}

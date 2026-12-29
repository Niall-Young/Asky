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
    private var actionID: UUID? {
        didSet { panel.ignoresMouseEvents = actionID == nil }
    }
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
            : parts.joined(separator: "，")
        return String(format: NSLocalizedString("已恢复「%@」：%@", comment: ""), report.roomName, detail)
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
        lineLimit: Int? = 2,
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

        let title = actionTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        var view = ClipboardStatusToast(message: trimmed, kind: kind, lineLimit: lineLimit, inPanel: true)
        if let title, !title.isEmpty, let action {
            let id = UUID()
            actionID = id
            view.actionTitle = title
            view.action = { [weak self] in
                guard let self, actionID == id else { return }
                dismiss()
                action()
            }
        } else {
            actionID = nil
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

        #if DEBUG
        if kind == .loading { loadingCount += 1 }
        #endif
        // The script runner times out after 30 s. Keep a separate last-resort bound on the UI.
        let timeout: Duration = switch kind {
        case _ where actionID != nil: SettingsToastModel.errorDuration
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

    /// Keep the glass, hosting view and bottom-centre anchor even if the pointer changed displays.
    private func morph(to view: ClipboardStatusToast, maxWidth: CGFloat) -> Bool {
        let content: NSView?
        if #available(macOS 26, *), let glass = panel.contentView as? GlassSurfaceView {
            content = glass.hostedContent
        } else {
            content = (panel.contentView as? LegacySurfaceContainerView)?.hostedContent
        }
        guard let host = content as? ToastActionHostingView<ClipboardStatusToast> else { return false }
        let target = SurfacePanel.fittingSize(of: view, maxWidth: maxWidth)
        let from = panel.frame
        let animate = panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.12
            host.layer?.add(transition, forKey: "toast")
        }
        host.rootView = view
        resize.onStep = { [weak panel] progress in
            guard let panel, let surface = panel.contentView else { return }
            let width = (from.width + (target.width - from.width) * progress).rounded()
            let height = (from.height + (target.height - from.height) * progress).rounded()
            panel.setFrame(NSRect(x: (from.midX - width / 2).rounded(), y: from.minY,
                                  width: width, height: height), display: true)
            WindowSurface.updateCorners(of: surface, radius: min(width, height) / 2, circular: true)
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
        actionID = nil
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
        actionID = nil
        current = nil
        panel.remove()
    }
}

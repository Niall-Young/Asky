import AppKit
import SwiftUI
import Theme

/// Presents an instant, above-overlay `TooltipBubble` for non-activating screenshot panels
/// (where AppKit's native `.help()` tooltip window sits below `.screenSaver` or fails to appear).
@MainActor
final class ScreenshotTooltipPresenter {
    static let shared = ScreenshotTooltipPresenter()

    private let panel: SurfacePanel
    private var showTask: Task<Void, Never>?
    private var activeToken: UUID?
    private var lastHideTime: TimeInterval = 0

    var windowID: CGWindowID? {
        let number = panel.windowNumber
        return number > 0 ? CGWindowID(number) : nil
    }

    private init() {
        let p = SurfacePanel()
        p.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 10)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.ignoresMouseEvents = true
        p.locksKeyAppearance = true
        p.animationBehavior = .none
        self.panel = p
    }

    func show(text: String, shortcut: String? = nil, anchorRectInScreen: CGRect, token: UUID) {
        showTask?.cancel()
        showTask = nil
        activeToken = token

        // If already visible or switching quickly between sibling toolbar icons, switch immediately.
        let now = ProcessInfo.processInfo.systemUptime
        let immediate = panel.isVisible || (now - lastHideTime) < 0.28
        if immediate {
            presentNow(text: text, shortcut: shortcut, anchorRectInScreen: anchorRectInScreen)
            return
        }

        showTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, self.activeToken == token else { return }
            self.presentNow(text: text, shortcut: shortcut, anchorRectInScreen: anchorRectInScreen)
        }
    }

    func hide(token: UUID? = nil) {
        if let token, activeToken != token { return }
        showTask?.cancel()
        showTask = nil
        activeToken = nil
        if panel.isVisible {
            lastHideTime = ProcessInfo.processInfo.systemUptime
            panel.orderOut(nil)
        }
    }

    func presentSurfaceForTesting(text: String, shortcut: String? = nil) -> SurfacePanel {
        let hasShortcut = shortcut?.isEmpty == false
        let cornerRadius = hasShortcut
            ? TooltipBubble.cornerRadiusWithShortcut
            : TooltipBubble.cornerRadiusWithoutShortcut
        let content = ScreenshotTooltipSurfaceView(text: text, shortcut: shortcut, cornerRadius: cornerRadius)
        let probe = NSHostingView(rootView: content)
        probe.layoutSubtreeIfNeeded()
        let fit = probe.fittingSize
        let size = CGSize(width: max(40, ceil(fit.width)), height: max(26, ceil(fit.height)))
        panel.setSurface(content, size: size, cornerRadius: cornerRadius, glass: true)
        return panel
    }

    private func presentNow(text: String, shortcut: String?, anchorRectInScreen: CGRect) {
        let hasShortcut = shortcut?.isEmpty == false
        let cornerRadius = hasShortcut
            ? TooltipBubble.cornerRadiusWithShortcut
            : TooltipBubble.cornerRadiusWithoutShortcut
        let content = ScreenshotTooltipSurfaceView(text: text, shortcut: shortcut, cornerRadius: cornerRadius)

        let probe = NSHostingView(rootView: content)
        probe.layoutSubtreeIfNeeded()
        let fit = probe.fittingSize
        let size = CGSize(width: max(40, ceil(fit.width)), height: max(26, ceil(fit.height)))

        let center = CGPoint(x: anchorRectInScreen.midX, y: anchorRectInScreen.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let bounds = screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let margin: CGFloat = 10
        let gap: CGFloat = 8

        let rawX = anchorRectInScreen.midX - size.width / 2
        let x = min(max(bounds.minX + margin, rawX), bounds.maxX - margin - size.width)

        var y = anchorRectInScreen.maxY + gap
        if y + size.height > bounds.maxY - margin {
            y = max(bounds.minY + margin, anchorRectInScreen.minY - gap - size.height)
        }

        panel.setSurface(content, size: size, cornerRadius: cornerRadius, glass: true)
        panel.setFrameOrigin(CGPoint(x: x.rounded(), y: y.rounded()))
        panel.orderFrontRegardless()
    }
}

private struct ScreenshotTooltipSurfaceView: View {
    let text: String
    let shortcut: String?
    let cornerRadius: CGFloat

    private var hasShortcut: Bool { shortcut?.isEmpty == false }

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: text)
                .font(.system(size: 12))
                .foregroundStyle(ThemeColor.kText)
            if let shortcut, !shortcut.isEmpty {
                ShortcutKeyCapSequence(value: shortcut)
            }
        }
        .fixedSize()
        .padding(.leading, TooltipBubble.leadingPadding)
        .padding(.trailing, hasShortcut ? TooltipBubble.trailingPaddingWithShortcut : TooltipBubble.trailingPaddingWithoutShortcut)
        .padding(.vertical, TooltipBubble.verticalPadding)
        .windowSurfaceBackground(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

private struct ScreenshotTooltipModifier: ViewModifier {
    let text: String
    let shortcut: String?

    @State private var token = UUID()
    @State private var anchorBox = AnchorViewBox()

    final class AnchorViewBox {
        weak var view: NSView?
    }

    func body(content: Content) -> some View {
        content
            .background(AnchorViewProbe(box: anchorBox))
            .onHover { hovering in
                if hovering, let rect = screenRect() {
                    ScreenshotTooltipPresenter.shared.show(
                        text: text,
                        shortcut: shortcut,
                        anchorRectInScreen: rect,
                        token: token
                    )
                } else {
                    ScreenshotTooltipPresenter.shared.hide(token: token)
                }
            }
            .onDisappear {
                ScreenshotTooltipPresenter.shared.hide(token: token)
            }
    }

    private func screenRect() -> CGRect? {
        guard let view = anchorBox.view, let window = view.window else { return nil }
        let inWindow = view.convert(view.bounds, to: nil)
        return window.convertToScreen(inWindow)
    }
}

private struct AnchorViewProbe: NSViewRepresentable {
    let box: ScreenshotTooltipModifier.AnchorViewBox

    func makeNSView(context: Context) -> NSView {
        let view = PassthroughProbeNSView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }

    private final class PassthroughProbeNSView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension View {
    func screenshotTooltip(_ text: String, shortcut: String? = nil) -> some View {
        modifier(ScreenshotTooltipModifier(text: text, shortcut: shortcut))
    }
}

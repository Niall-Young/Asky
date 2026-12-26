import AppKit
import Carbon.HIToolbox
import SwiftUI
import Theme

struct VoiceLiveCaptionPill: View {
    let controller: VoiceInputController

    var body: some View {
        let listening = controller.transcript.isEmpty
        HStack(spacing: 12) {
            VoiceFrame(controller: controller) { sample, _ in VoiceBars(sample: sample) }
                .foregroundStyle(BrandTheme.shared.color.tint)
            Text(verbatim: listening ? L10n.text("正在聆听…") : String(controller.transcript.suffix(240)))
                .font(.system(size: listening ? 15 : 15.5, weight: .medium))
                .foregroundStyle(listening ? ThemeColor.kTextSubtle : ThemeColor.kText)
                .lineLimit(3)
                .truncationMode(.head)
                .multilineTextAlignment(.center)
                .contentTransition(.interpolate)
                .animation(.easeOut(duration: 0.1), value: controller.transcript)
                .frame(maxWidth: .infinity)
            Button { controller.cancel() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ThemeColor.kIconSubtle)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(InteractiveGlassButtonStyle(shape: Circle(), followsLiquidGlassSetting: true,
                                                     matchesActiveAppearance: true))
            .accessibilityLabel(L10n.text("取消语音输入"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
final class VoiceBottomOverlayWindow: VoicePresentation {
    private var backdrop: SurfacePanel?
    private var caption: SurfacePanel?
    private var maxWidth: CGFloat = 620
    private var escape: HotKey?
    private var sleepObserver: NSObjectProtocol?
    private var escapeMonitor: Any?

    func begin(_ controller: VoiceInputController) {
        escape = try? HotKey(keyCode: UInt32(kVK_Escape), modifiers: 0) { [weak controller] in
            controller?.cancel()
        }
        if escape == nil {
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak controller] event in
                guard event.keyCode == UInt16(kVK_Escape) else { return event }
                MainActor.assumeIsolated { controller?.cancel() }
                return nil
            }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak controller] _ in
            MainActor.assumeIsolated { controller?.forceTeardown() }
        }
    }

    func showListening(_ controller: VoiceInputController) {
        guard controller.origin == .globalDirect,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        else { return }
        let bounds = screen.frame
        let panel = SurfacePanel()
        panel.level = .statusBar
        panel.collectionBehavior.insert(.ignoresCycle)
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.setFrame(NSRect(x: bounds.midX - min(bounds.width, 1024) / 2, y: bounds.minY,
                              width: min(bounds.width, 1024), height: 220), display: false)
        panel.contentView = NSHostingView(rootView: VoiceGlowSurface(controller: controller, mode: .screenBottom))
        backdrop = panel
        let pill = SurfacePanel()
        pill.locksKeyAppearance = true
        pill.level = .statusBar
        pill.collectionBehavior.insert(.ignoresCycle)
        maxWidth = min(620, bounds.width - 32)
        let size = Self.captionSize(controller.transcript, maxWidth: maxWidth)
        let y = max(bounds.minY + 54, screen.visibleFrame.minY + 18)
        Self.configure(pill, size: size, controller: controller)
        pill.setFrameOrigin(NSPoint(x: bounds.midX - size.width / 2, y: y))
        caption = pill
        for surface in [panel, pill] {
            surface.alphaValue = 0
            surface.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                surface.animator().alphaValue = 1
            }
        }
    }

    static func captionSize(_ text: String, maxWidth: CGFloat) -> CGSize {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15.5, weight: .medium)]
        let latest = String(text.suffix(240)) as NSString
        let rect = latest.boundingRect(with: CGSize(width: maxWidth - 100, height: .greatestFiniteMagnitude),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
        return CGSize(width: min(maxWidth, max(260, ceil(rect.width) + 104)),
                      height: max(52, min(90, ceil(rect.height) + 28)))
    }

    func updateCaption(_ controller: VoiceInputController) {
        guard let caption else { return }
        let size = Self.captionSize(controller.transcript, maxWidth: maxWidth)
        let frame = caption.frame
        guard size != frame.size else { return }
        caption.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.minY,
                                width: size.width, height: size.height), display: true)
    }

    static func configure(_ pill: SurfacePanel, size: CGSize, controller: VoiceInputController) {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        pill.setSurface(VoiceLiveCaptionPill(controller: controller).windowSurfaceBackground(in: shape),
                        size: size, cornerRadius: 24, circular: false, glass: true)
        pill.matchesActiveAppearance = true
    }

    func hide() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            backdrop?.animator().alphaValue = 0
            caption?.animator().alphaValue = 0
        }
    }

    func teardown() {
        escape?.unregister()
        escape = nil
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        sleepObserver = nil
        backdrop?.remove()
        backdrop = nil
        caption?.remove()
        caption = nil
    }
}

import AppKit
import Carbon.HIToolbox
import SwiftUI
import Theme

struct VoiceLiveCaption: View {
    let controller: VoiceInputController

    var body: some View {
        let listening = controller.transcript.isEmpty
        let status = controller.transcribing ? L10n.text("正在转写…") : L10n.text("正在聆听…")
        VoiceCaptionText(text: listening ? status : String(controller.transcript.suffix(240)),
                         style: controller.glowStyle, fontSize: listening ? 16 : 20)
            .contentTransition(.interpolate)
            .animation(.easeOut(duration: 0.1), value: controller.transcript)
            .frame(maxWidth: 620)
            .padding(.horizontal, 16)
    }
}

struct VoiceCaptionText: View {
    let text: String
    let style: VoiceGlowStyle
    let fontSize: CGFloat

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var bodyGradient: LinearGradient {
        let icy = scheme == .dark
        let top = RGBA(hex: icy ? 0xFCFFFF : 0x384A91, alpha: 1).color
        let middle = RGBA(hex: icy ? 0xC9E8FF : 0x17245E, alpha: 1).color
        let base = RGBA(hex: icy ? 0xE8DEFF : 0x382678, alpha: 1).color
        let solid = reduceTransparency || contrast == .increased
        return LinearGradient(stops: [
            .init(color: top.opacity(solid ? 1 : 0.75), location: 0),
            .init(color: middle.opacity(solid ? 1 : 0.66), location: 0.42),
            .init(color: top.opacity(solid ? 1 : 0.59), location: 0.54),
            .init(color: base.opacity(solid ? 1 : 0.75), location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        let glyphs = Text(verbatim: text)
            .font(.system(size: fontSize, weight: .semibold))
            .lineLimit(3)
            .truncationMode(.head)
            .multilineTextAlignment(.center)
        let profile = style.profile
        glyphs
            .foregroundStyle(bodyGradient)
            .overlay {
                if !reduceTransparency && contrast != .increased {
                    // Confine dispersion and the half-point bevel to the inside of each glyph.
                    LinearGradient(colors: [VoiceGlowStyle.color(profile.left), .clear,
                                            VoiceGlowStyle.color(profile.right)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                        .opacity(0.17)
                        .overlay {
                            Color.white.opacity(0.72)
                                .mask { glyphs.overlay { glyphs.offset(y: 0.5).blendMode(.destinationOut) }
                                        .compositingGroup() }
                        }
                        .mask { glyphs }
                        .accessibilityHidden(true)
                }
            }
            .compositingGroup()
            .shadow(color: style.tint.opacity(0.15), radius: 28, y: 6)
    }
}

@MainActor
final class VoiceBottomOverlayWindow: VoicePresentation {
    private var backdrop: SurfacePanel?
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
        guard controller.origin == .globalDirect, WindowPresentation.prepareForPresentation(),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        else { return }
        let bounds = screen.frame
        let panel = SurfacePanel()
        let inset = max(64, screen.visibleFrame.minY - bounds.minY + 20)
        let size = CGSize(width: min(bounds.width, 1024), height: max(220, inset + 106))
        Self.configure(panel, size: size, bottomInset: inset, controller: controller)
        panel.setFrameOrigin(NSPoint(x: bounds.midX - size.width / 2, y: bounds.minY))
        backdrop = panel
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            panel.animator().alphaValue = 1
        }
    }

    static func configure(_ panel: SurfacePanel, size: CGSize, bottomInset: CGFloat, controller: VoiceInputController) {
        panel.level = .statusBar
        panel.collectionBehavior.insert(.ignoresCycle)
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.setSurface(
            VoiceGlowSurface(controller: controller, mode: .screenBottom)
                .overlay(alignment: .bottom) {
                    VoiceLiveCaption(controller: controller).padding(.bottom, bottomInset)
                },
            size: size, cornerRadius: 0, glass: false
        )
    }

    func hide() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            backdrop?.animator().alphaValue = 0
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
    }
}

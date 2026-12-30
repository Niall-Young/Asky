import AppKit
import Carbon.HIToolbox
import SwiftUI
import Theme

struct VoiceLiveCaption: View {
    let controller: VoiceInputController
    var sampler: VoiceCaptionSampler?
    var onMeasure: (CGSize) -> Void = { _ in }

    var body: some View {
        let listening = controller.transcript.isEmpty
        let status = controller.transcribing ? L10n.text("正在转写…") : L10n.text("正在聆听…")
        VoiceCaptionText(text: listening ? status : String(controller.transcript.suffix(240)),
                         ink: sampler?.ink, fontSize: listening ? 16 : 20)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { onMeasure($0) }
            .contentTransition(.interpolate)
            .animation(.easeOut(duration: 0.1), value: controller.transcript)
            .frame(maxWidth: 620)
            .padding(.horizontal, 16)
    }
}

struct VoiceCaptionText: View {
    let text: String
    let ink: VoiceCaptionInk?
    let fontSize: CGFloat
    @Environment(\.colorScheme) private var scheme

    private var foreground: VoiceCaptionInk { ink ?? (scheme == .dark ? .snow : .graphite) }

    private var glyphs: some View {
        Text(verbatim: text)
            .font(.system(size: fontSize, weight: .semibold))
            .lineLimit(3)
            .truncationMode(.head)
            .multilineTextAlignment(.center)
    }

    func underlay(for foreground: VoiceCaptionInk) -> some View {
        let deep = foreground == .graphite
        let halo = deep ? Color.white : Color.black
        return ZStack {
            // Spread only the glyph mask. Even a thin divider can cross a stroke.
            glyphs.foregroundStyle(halo)
                .shadow(color: halo, radius: 1.2)
                .shadow(color: halo, radius: 1.2)
                .compositingGroup()
                .blur(radius: 0.8)
                .shadow(color: halo.opacity(deep ? 0.55 : 0.30), radius: deep ? 5 : 9, y: deep ? 0 : 2)
            glyphs.foregroundStyle(.black.opacity(deep ? 0.18 : 0.40))
                .blur(radius: deep ? 4 : 2)
                .offset(y: deep ? 1.5 : 1)
        }
        .accessibilityHidden(true)
    }

    var body: some View {
        glyphs
            .foregroundStyle(RGBA(hex: foreground.rgb, alpha: 1).color)
            .background { underlay(for: foreground) }
    }
}

@MainActor
final class VoiceBottomOverlayWindow: VoicePresentation {
    private var backdrop: SurfacePanel?
    private var sampler: VoiceCaptionSampler?
    private var screenObserver: NSObjectProtocol?
    private var captionSize: CGSize = .zero
    private var escape: HotKey?
    private var sleepObserver: NSObjectProtocol?
    private var escapeMonitor: Any?

    init(sampler: VoiceCaptionSampler? = nil) {
        self.sampler = sampler
    }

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
        backdrop = panel
        sampler = sampler ?? VoiceCaptionSampler()
        Self.configure(panel, size: size, bottomInset: inset, controller: controller, sampler: sampler) { [weak self, weak panel] size in
            guard let self, let panel, self.backdrop === panel else { return }
            self.captionSize = size
            self.updateRegion(bottomInset: inset)
        }
        panel.setFrameOrigin(NSPoint(x: bounds.midX - size.width / 2, y: bounds.minY))
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateRegion(bottomInset: inset) }
        }
        updateRegion(bottomInset: inset)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            panel.animator().alphaValue = 1
        }
    }

    private func updateRegion(bottomInset: CGFloat) {
        guard screenObserver != nil, let panel = backdrop, panel.isVisible, let screen = panel.screen,
              let display = ScreenshotCaptureEngine.displayID(for: screen), panel.windowNumber > 0 else {
            sampler?.stop()
            return
        }
        let caption = CGRect(x: panel.frame.midX - captionSize.width / 2, y: panel.frame.minY + bottomInset,
                             width: captionSize.width, height: captionSize.height)
        sampler?.follow(VoiceCaptionRegion(display: display, window: CGWindowID(panel.windowNumber),
                                           screen: screen.frame, caption: caption))
    }

    static func configure(_ panel: SurfacePanel, size: CGSize, bottomInset: CGFloat, controller: VoiceInputController,
                          sampler: VoiceCaptionSampler? = nil, onMeasure: @escaping (CGSize) -> Void = { _ in }) {
        panel.level = .statusBar
        panel.collectionBehavior.insert(.ignoresCycle)
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.setSurface(
            VoiceGlowSurface(controller: controller, mode: .screenBottom)
                .overlay(alignment: .bottom) {
                    VoiceLiveCaption(controller: controller, sampler: sampler, onMeasure: onMeasure)
                        .padding(.bottom, bottomInset)
                },
            size: size, cornerRadius: 0, glass: false
        )
    }

    private func stopSampling() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        sampler?.stop()
        sampler = nil
        captionSize = .zero
    }

    func hide() {
        stopSampling()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            backdrop?.animator().alphaValue = 0
        }
    }

    func teardown() {
        stopSampling()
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

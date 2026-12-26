import AppKit
import Carbon.HIToolbox
import SwiftUI

struct VoiceLiveCaption: View {
    let controller: VoiceInputController

    var body: some View {
        let listening = controller.transcript.isEmpty
        Text(verbatim: listening ? L10n.text("正在聆听…") : String(controller.transcript.suffix(240)))
            .font(.system(size: listening ? 16 : 19, weight: .semibold))
            .lineLimit(3)
            .truncationMode(.head)
            .multilineTextAlignment(.center)
            .foregroundStyle(.linearGradient(colors: [.white, .white.opacity(0.94)],
                                             startPoint: .top, endPoint: .bottom))
            .shadow(color: .black.opacity(0.79), radius: 1.35, y: 0.7)
            .shadow(color: Color.black.opacity(0.48), radius: 7.5, y: 1.6)
            .contentTransition(.interpolate)
            .animation(.easeOut(duration: 0.1), value: controller.transcript)
            .frame(maxWidth: 620)
            .padding(.horizontal, 16)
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
        guard controller.origin == .globalDirect,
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

import SwiftUI
import Theme

/// Transparent between windows. Only the product views draw material and shadows.
struct OnboardingHeroStageView: View {
    let app: AppModel
    let step: OnboardingFlow.Step
    var flow: OnboardingFlow?
    var visit: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var active = false

    // Keep the production view in points. Clip overflow at the viewport edge
    // without resampling text, icons or single-pixel separators.
    private func leading(in viewport: CGFloat) -> CGFloat {
        switch step {
        case .welcome: 494
        // The narrower chat window needs its own inset to put its trailing
        // corner beyond the canvas while preserving the native transcript width.
        case .ai: viewport - WindowMetrics.agentInitialSize.width + DSRadius.window
        default: 592
        }
    }

    private var top: CGFloat { step == .ai ? 60 : 84 }

    // Keep the wrapped last line of longer translations above the fade.
    private var bottomInset: CGFloat {
        switch step {
        case .welcome: 0
        case .ai: 48
        default: OnboardingLayout.footerHeight + 4
        }
    }

    var body: some View {
        GeometryReader { viewport in
            let current = flow == nil || (flow?.step == step && flow?.visit == visit)
            let height = step == .ai ? viewport.size.height : min(viewport.size.height, top + DSLauncherSizing.expanded)
            let still = flow?.previewFrame ?? (reduceMotion ? OnboardingFrame.still(for: step) : nil)
            OnboardingScene(app: app, step: step, playing: active && current && still == nil && flow?.contentOpacity != 0, still: still)
                .environment(\.dsGlassOverride, false)
                .frame(width: step == .ai ? WindowMetrics.agentInitialSize.width : DSLauncherSizing.width)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, leading(in: viewport.size.width))
                .padding(.top, top)
                .frame(width: viewport.size.width, height: height, alignment: .topLeading)
                .mask {
                    LinearGradient(stops: [
                        .init(color: .white, location: step == .ai ? 0.86 : 0.70),
                        .init(color: .white.opacity(0.94), location: step == .ai ? 0.92 : 0.76),
                        .init(color: .white.opacity(0.62), location: step == .ai ? 0.95 : 0.83),
                        .init(color: .white.opacity(0.15), location: step == .ai ? 0.98 : 0.94),
                        .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
        }
        .padding(.bottom, bottomInset)
        .background { WindowActivityObserver(isActive: $active) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The outgoing page freezes in place while its replacement starts with fresh state.
/// The Launcher keeps its expanded size throughout typing, filtering and browsing.
struct OnboardingScene: View {
    let app: AppModel
    let step: OnboardingFlow.Step
    let playing: Bool
    var still: OnboardingFrame?
    @State private var cursor = 0
    @State private var current: OnboardingFrame?

    var body: some View {
        let frame = still ?? current ?? initial
        ZStack {
            if case .chat(let phase) = frame {
                OnboardingAIStage(phase: phase, playing: playing)
            } else {
                OnboardingLauncherPreview(app: app, step: step, frame: frame, playing: playing)
                    .id(frame.page)
                    .transition(.offset(x: frame.page == .launcher ? -22 : 38).combined(with: .opacity))
            }
        }
        .frame(height: step == .ai ? WindowMetrics.agentInitialSize.height : DSLauncherSizing.expanded)
        .clipShape(DSRadius.shape(DSRadius.window))
        .onboardingPreviewWindow()
        .task(id: playing) {
            guard playing else { return }
            let cues = OnboardingCue.script(for: step)
            do {
                let clock = ContinuousClock()
                var deadline = clock.now
                while !Task.isCancelled {
                    // Account for rendering time without replaying missed cues in a burst.
                    deadline = max(deadline + cues[cursor].hold, clock.now + .milliseconds(16))
                    try await clock.sleep(until: deadline)
                    try Task.checkCancellation()
                    cursor = (cursor + 1) % cues.count
                    let next = cues[cursor].frame
                    withAnimation(next.animation) { current = next }
                }
            } catch { return }
        }
    }

    private var initial: OnboardingFrame {
        switch step {
        case .permissions: .window(.leftHalf)
        case .ai: .chat(.sent)
        default: .home(0)
        }
    }
}

private struct OnboardingFrostedWindow: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = DSRadius.shape(DSRadius.window)
        let dark = scheme == .dark
        content.dsGeometrySample("onboardingScene").background {
            ZStack {
                if opaque || contrast == .increased {
                    shape.fill(SolidWindowPalette.windowBackground(scheme))
                } else {
                    shape.fill(.ultraThinMaterial).opacity(0.45)
                    shape.fill(SolidWindowPalette.onboardingPanel(scheme))
                }
                shape.strokeBorder(LinearGradient(colors: [
                    .white.opacity(dark ? 0.26 : 0.96), .white.opacity(dark ? 0.07 : 0.28),
                    .white.opacity(dark ? 0.16 : 0.76)
                ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            }
            .shadow(color: .black.opacity(dark ? 0.27 : 0.11), radius: 22, y: 12)
            .shadow(color: .black.opacity(0.07), radius: 3, y: 1)
        }
    }
}

extension View {
    func onboardingPreviewWindow() -> some View { modifier(OnboardingFrostedWindow()) }
}

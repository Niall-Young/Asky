import SwiftUI
import Theme

/// Transparent between windows. Only the product views draw material and shadows.
struct OnboardingHeroStageView: View {
    let app: AppModel
    let step: OnboardingFlow.Step
    var flow: OnboardingFlow?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var active = false

    // Keep the production view in points. Clip overflow at the viewport edge
    // without resampling text, icons or single-pixel separators.
    private var origin: CGFloat {
        switch step {
        case .welcome: 494
        case .ai: 576
        default: 592
        }
    }

    private var top: CGFloat { step == .ai ? 60 : 84 }

    private func width(in viewport: CGFloat) -> CGFloat {
        switch step {
        case .ai: WindowMetrics.agentWidth
        case .permissions, .ready:
            // The split panes reflow at their native point size so the trailing
            // filter and metadata remain visible. Never scale the rendered window.
            min(DSLauncherSizing.width, max(584, viewport - origin - 24))
        default: DSLauncherSizing.width
        }
    }

    var body: some View {
        GeometryReader { viewport in
            let current = flow == nil || flow?.step == step
            let height = step == .ai ? viewport.size.height : min(viewport.size.height, top + DSLauncherSizing.expanded)
            OnboardingScene(app: app, step: step, playing: active && !reduceMotion && current)
                .environment(\.dsGlassOverride, false)
                .frame(width: width(in: viewport.size.width))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, origin)
                .padding(.top, top)
                .frame(width: viewport.size.width, height: height, alignment: .topLeading)
                .mask {
                    LinearGradient(stops: [
                        .init(color: .white, location: step == .ai ? 0.78 : 0.70),
                        .init(color: .white.opacity(0.94), location: step == .ai ? 0.84 : 0.76),
                        .init(color: .white.opacity(0.62), location: step == .ai ? 0.90 : 0.83),
                        .init(color: .white.opacity(0.15), location: step == .ai ? 0.97 : 0.94),
                        .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
        }
        .padding(.bottom, step == .welcome ? 0 : OnboardingLayout.footerHeight + 4)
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
    @State private var selection = 0
    @State private var query = ""
    @State private var started = false

    var body: some View {
        if step == .ai {
            OnboardingAIStage(playing: playing)
        } else {
            OnboardingLauncherPreview(app: app, step: step, selection: selection, query: query)
                .task(id: playing) {
                    do {
                        guard playing else {
                            // Reduced motion and offscreen windows show the useful result.
                            // Once playback starts, losing focus freezes the current frame.
                            guard step == .shortcut, !started else { return }
                            try await Task.sleep(for: .milliseconds(150))
                            query = L10n.text("搜索", table: .onboarding)
                            return
                        }
                        started = true
                        try await Task.sleep(for: .milliseconds(950))
                        while !Task.isCancelled { try await cycle() }
                    } catch { return }
                }
        }
    }

    private func cycle() async throws {
        switch step {
        case .welcome:
            try await browse([1, 2, 3, 2, 1, 0], dwell: 890)
        case .shortcut:
            let target = L10n.text("搜索", table: .onboarding)
            for (index, letter) in target.enumerated().dropFirst(query.count) {
                try await Task.sleep(for: .milliseconds(index.isMultiple(of: 2) ? 145 : 208))
                withAnimation(.easeInOut(duration: 0.28)) { query.append(letter) }
            }
            try await Task.sleep(for: .milliseconds(800))
            try await browse([1, 2, 1, 0], dwell: 760)
            while !query.isEmpty {
                try await Task.sleep(for: .milliseconds(98))
                withAnimation(.easeInOut(duration: 0.28)) { _ = query.removeLast() }
            }
        case .permissions:
            try await browse([1, 2, 3, 2, 1, 0], dwell: 1250)
        case .ready:
            try await browse([1, 2, 3, 2, 1, 0], dwell: 1320)
        case .ai: return
        }
        try await Task.sleep(for: .milliseconds(1150))
    }

    private func browse(_ rows: [Int], dwell: Int) async throws {
        for row in rows {
            try Task.checkCancellation()
            withAnimation(.smooth(duration: 0.36)) { selection = row }
            try await Task.sleep(for: .milliseconds(dwell))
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
        content.background {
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

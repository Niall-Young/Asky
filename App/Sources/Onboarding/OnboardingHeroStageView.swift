import SwiftUI
import Theme

/// Transparent between windows. Only the product views draw material and shadows.
/// The scene owns no launcher model, global shortcuts, permission readers or file paths.
struct OnboardingHeroStageView: View {
    let app: AppModel
    let step: OnboardingFlow.Step
    var flow: OnboardingFlow?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var active = false

    // Magnify the top-left of a real product window. Its trailing edge and lower
    // rows continue outside the viewport, so the layout never squeezes to fit.
    private var origin: CGFloat {
        switch step {
        case .welcome: 494
        case .ai: 576
        default: 592
        }
    }

    private var magnification: CGFloat {
        switch step {
        case .ai: 1.12
        case .ready: 1.28
        default: 1.44
        }
    }

    var body: some View {
        GeometryReader { viewport in
            let current = flow == nil || flow?.step == step
            OnboardingScene(app: app, step: step, playing: active && !reduceMotion && current)
                .environment(\.dsGlassOverride, false)
                .frame(width: step == .ai ? WindowMetrics.agentWidth : DSLauncherSizing.width)
                .fixedSize(horizontal: false, vertical: true)
                .scaleEffect(magnification, anchor: .topLeading)
                .padding(.leading, origin)
                .padding(.top, 60)
                .frame(width: viewport.size.width, height: viewport.size.height, alignment: .topLeading)
                .mask {
                    LinearGradient(stops: [
                        .init(color: .white, location: step == .ai ? 0.78 : 0.64),
                        .init(color: .white.opacity(0.94), location: step == .ai ? 0.84 : 0.71),
                        .init(color: .white.opacity(0.62), location: step == .ai ? 0.90 : 0.80),
                        .init(color: .white.opacity(0.15), location: step == .ai ? 0.97 : 0.92),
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
    @State private var files = false
    @State private var started = false

    var body: some View {
        if step == .ai {
            OnboardingAIStage(playing: playing)
        } else {
            OnboardingLauncherPreview(app: app, mode: mode, selection: selection, query: query)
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

    private var mode: OnboardingLauncherPreview.Mode {
        switch step {
        case .welcome, .ai: .home
        case .shortcut: query.isEmpty ? .home : .search
        case .permissions: files ? .files : .tiling
        case .ready: .clipboard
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
            try await browse([1, 0], dwell: 950)
            withAnimation(.easeInOut(duration: 0.34)) { files.toggle() }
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

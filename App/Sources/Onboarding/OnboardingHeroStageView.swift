import Contracts
import SwiftUI
import Theme
import ToolService

/// Transparent between windows. Only the product views draw material and shadows.
/// The scene owns no launcher model, global shortcuts, permission readers or file paths.
struct OnboardingHeroStageView: View {
    let app: AppModel
    let step: OnboardingFlow.Step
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

    var body: some View {
        GeometryReader { viewport in
            OnboardingScene(app: app, step: step, playing: active && !reduceMotion)
                .id(step)
                .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 8)))
                .environment(\.dsGlassOverride, false)
                .frame(width: step == .ai ? WindowMetrics.agentWidth : DSLauncherSizing.width)
                .fixedSize(horizontal: false, vertical: true)
                .scaleEffect(step == .ai ? 1.12 : 1.44, anchor: .topLeading)
                .padding(.leading, origin)
                .padding(.top, 60)
                .frame(width: viewport.size.width, height: viewport.size.height, alignment: .topLeading)
                .mask {
                    LinearGradient(stops: [
                        .init(color: .white, location: 0.64),
                        .init(color: .white.opacity(0.94), location: 0.71),
                        .init(color: .white.opacity(0.62), location: 0.80),
                        .init(color: .white.opacity(0.15), location: 0.92),
                        .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
        }
        .background { WindowActivityObserver(isActive: $active) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct OnboardingScene: View {
    let app: AppModel
    let step: OnboardingFlow.Step
    let playing: Bool
    @State private var selection = 0
    @State private var query = ""
    @State private var expanded = true
    @State private var files = false
    @State private var menu = true

    var body: some View {
        scene
            .task(id: playing) {
                guard playing else { return }
                do {
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(1.6))
                        switch step {
                        case .welcome:
                            withAnimation(.easeOut(duration: 0.16)) { selection = (selection + 1) % 7 }
                        case .shortcut:
                            withAnimation(.easeInOut(duration: 0.22)) { expanded = false }
                            try await Task.sleep(for: .milliseconds(850))
                            query = ""
                            selection = 0
                            withAnimation(.easeOut(duration: 0.22)) { expanded = true }
                            try await type(L10n.text("搜索", table: .onboarding))
                            try await Task.sleep(for: .milliseconds(400))
                            withAnimation(.easeOut(duration: 0.14)) { selection = 1 }
                        case .permissions:
                            withAnimation(.easeInOut(duration: 0.28)) { files.toggle() }
                            try await Task.sleep(for: .seconds(1.4))
                        case .ai: return
                        case .ready:
                            withAnimation(.easeInOut(duration: 0.24)) { menu.toggle() }
                            if menu { try await Task.sleep(for: .seconds(2)) }
                        }
                    }
                } catch { return }
            }
    }

    private func type(_ text: String) async throws {
        for letter in text {
            try await Task.sleep(for: .milliseconds(150))
            query.append(letter)
        }
    }

    @ViewBuilder private var scene: some View {
        switch step {
        case .welcome:
            OnboardingLauncherPreview(app: app, mode: .home, selection: selection)
        case .shortcut:
            OnboardingLauncherPreview(app: app, mode: .search, selection: selection,
                                      query: playing ? query : L10n.text("搜索", table: .onboarding),
                                      expanded: !playing || expanded)
        case .permissions:
            OnboardingLauncherPreview(app: app, mode: files ? .files : .tiling)
                .id(files)
                .transition(.opacity)
        case .ai:
            OnboardingAIStage(playing: playing)
        case .ready:
            OnboardingLauncherPreview(app: app, mode: .home, selection: 1)
                .overlay(alignment: .topLeading) {
                    if !playing || menu {
                        applicationMenu
                            .padding(.top, DSLauncherSizing.search)
                            .padding(.leading, GlassWindowLayout.edgeInset)
                            .transition(.opacity.combined(with: .offset(y: 12)))
                    }
                }
        }
    }

    private var applicationMenu: some View {
        let actions = LauncherAppMenuActions(settingsShortcut: app.preferences.shortcut(.settings).label,
                                             openSettings: {}, openAbout: {}, openURL: { _ in }, quit: {})
        let items = LauncherAppMenuCatalog.items(actions: actions)
        return VStack(spacing: 2) {
            ForEach(items) { item in
                if item.id == "github" || item.id == "quit" { SettingsChoiceMenuDivider() }
                MoreActionRowLabel(icon: item.icon, title: item.title, shortcut: item.shortcut)
                    .background {
                        if item.id == "github" {
                            DSRadius.shape(DSRadius.md).fill(DSColor.Interaction.selected)
                        }
                    }
            }
        }
        .padding(8)
        .frame(width: 300)
        .background(.regularMaterial, in: DSRadius.shape(18))
        .overlay { DSRadius.shape(18).strokeBorder(DSColor.Border.glassRim, lineWidth: 1) }
        .dsElevation(.menu)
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

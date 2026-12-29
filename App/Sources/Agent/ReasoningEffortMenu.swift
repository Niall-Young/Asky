import AppKit
import SwiftUI
import Contracts
import LocalStore
import Theme
import ToolService

extension ReasoningEffort {
    var localizedTitle: String {
        switch self {
        case .off: NSLocalizedString("不思考", comment: "")
        case .on: NSLocalizedString("思考", comment: "")
        case .low: NSLocalizedString("低", comment: "")
        case .medium: NSLocalizedString("中", comment: "")
        case .high: NSLocalizedString("高", comment: "")
        case .xhigh: NSLocalizedString("极高", comment: "")
        case .max: NSLocalizedString("最高", comment: "")
        }
    }
}

extension ModelProfile {
    var currentEffort: ReasoningEffort? { configuration.resolvedEffort(configuration.reasoningEffort) }
}

struct EffortFeedback: Equatable {
    var previous: ReasoningEffort?
    var direction = 0
    var boundaryPulse = 0
}

private struct EffortLabel: View {
    let effort: ReasoningEffort
    let feedback: EffortFeedback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let title = Text(effort.localizedTitle).lineLimit(1).fixedSize()
        Group {
            if reduceMotion {
                title
            } else {
                let direction = CGFloat(feedback.direction)
                title.keyframeAnimator(initialValue: CGFloat(1), trigger: effort) { content, progress in
                    // Only the current title participates in layout, even during a downshift.
                    content
                        .offset(y: 4 * direction * (1 - progress))
                        .opacity(progress)
                        .overlay {
                            if let previous = feedback.previous, progress < 1 {
                                Text(previous.localizedTitle)
                                    .fixedSize()
                                    .offset(y: -4 * direction * progress)
                                    .opacity(1 - progress)
                                    .accessibilityHidden(true)
                            }
                        }
                } keyframes: { _ in
                    MoveKeyframe(0)
                    CubicKeyframe(1, duration: 0.14)
                }
                .keyframeAnimator(initialValue: CGFloat.zero, trigger: feedback.boundaryPulse) { content, y in
                    content.offset(y: y)
                } keyframes: { _ in
                    CubicKeyframe(-2 * direction, duration: 0.045, endVelocity: 0)
                    CubicKeyframe(0, duration: 0.11, endVelocity: 0)
                }
            }
        }
        .frame(height: 26)
        .clipped()
    }
}

private struct ComposerModelLabel: View {
    let profile: ModelProfile
    let effort: ReasoningEffort?
    let feedback: EffortFeedback
    var expanded = false
    var showsChevron = true

    var body: some View {
        HStack(spacing: 5) {
            ModelProviderIcon(image: profile.providerIcon, size: AgentMenuLayout.iconSize)
                .frame(width: expanded ? AgentMenuLayout.iconSlotWidth : nil)
                .padding(.trailing, expanded ? AgentMenuLayout.iconSpacing - 5 : 0)
            if expanded {
                Text(profile.menuTitle)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            if let effort {
                EffortLabel(effort: effort, feedback: feedback)
                    .id(profile.choiceID)
            }
            if showsChevron {
                Image(mingCute: expanded ? "chevron.right" : "chevron.down", size: 11)
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .accessibilityHidden(true)
            }
        }
        .font(expanded ? AgentMenuLayout.rowFont : .system(size: 13))
        .foregroundStyle(expanded ? ThemeColor.kText : ThemeColor.kTextSubtle)
        .lineLimit(1)
        .padding(.horizontal, expanded ? AgentMenuLayout.rowHorizontalPadding : 7)
        .frame(height: expanded ? AgentMenuLayout.rowHeight : 28)
        .contentShape(Rectangle())
    }
}

private struct ComposerModelChoice: View {
    let model: AgentModel
    let catalog: ModelProfileCatalog
    let active: ModelProfile
    let effort: ReasoningEffort?
    var showModels: (() -> Void)?

    var body: some View {
        let choices = model.modelChoices(in: catalog)
        let canSwitch = choices.count > 1 && model.canSwitchModel
        let label = ComposerModelLabel(profile: active, effort: effort, feedback: model.effortFeedback,
                                       expanded: effort != nil, showsChevron: canSwitch)
        Group {
            if canSwitch, let showModels {
                Button(action: showModels) { label }
                    .buttonStyle(SettingsChoiceRowButtonStyle(keyboardHighlighted: false))
                    .accessibilityValue(active.menuDetails)
            } else if canSwitch {
                SettingsChoice(
                    selection: Binding(get: { active.choiceID }, set: { choice in
                        Task<Void, Never> { await model.switchModel(to: choice.profileID, name: choice.modelName) }
                    }),
                    options: choices.map { ($0.choiceID, $0.menuTitle) },
                    images: Dictionary(choices.map { ($0.choiceID, $0.providerIcon) }, uniquingKeysWith: { first, _ in first }),
                    searchable: true,
                    searchKeywords: Dictionary(choices.map { ($0.choiceID, $0.menuDetails) }, uniquingKeysWith: { first, _ in first }),
                    triggerLabel: AnyView(label),
                    menuRows: AgentMenuLayout.rows
                )
            } else {
                label.accessibilityElement(children: .ignore)
                    .accessibilityValue(active.menuDetails)
            }
        }
        .help(active.menuDetails)
        .accessibilityLabel(NSLocalizedString("模型", comment: ""))
    }
}

struct ReasoningEffortPicker: View {
    let model: AgentModel
    @Binding var showing: Bool
    var isHiddenForOverlay: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func help(for active: ModelProfile) -> String {
        guard active.configuration.availableEfforts.count > 1 else { return active.menuDetails }
        let actions: [LocalShortcutAction] = [.increaseReasoningEffort, .decreaseReasoningEffort]
        let hints = actions.map { action in
            NSLocalizedString(action.title, comment: "") + "  " + model.shortcutPreferences.shortcut(action).label
        }
        return ([active.menuDetails] + hints).joined(separator: "\n")
    }

    var body: some View {
        let catalog = model.modelCatalog
        if let active = catalog.activeProfile {
            Group {
                if let effort = active.currentEffort {
                    Button {
                        if !isHiddenForOverlay { showing = true }
                    } label: {
                        ComposerModelLabel(profile: active, effort: effort, feedback: model.effortFeedback)
                    }
                    .buttonStyle(ComposerTriggerButtonStyle())
                    .animation(ComposerMorphMotion.effortAnimation(reduceMotion: reduceMotion), value: effort)
                    .actionArrowCursor()
                    .opacity(isHiddenForOverlay ? 0 : 1)
                    .allowsHitTesting(!isHiddenForOverlay)
                    .help(help(for: active))
                    .accessibilityLabel(NSLocalizedString("思考强度", comment: ""))
                    .accessibilityValue(active.menuDetails + "\n" + effort.localizedTitle)
                    .anchorPreference(key: ReasoningEffortMenuAnchorKey.self, value: .bounds) { $0 }
                    .accessibilityIdentifier("reasoning-effort-trigger")
                } else {
                    ComposerModelChoice(model: model, catalog: catalog, active: active, effort: nil)
                }
            }
            .task(id: catalog.profiles.compactMap(\.configuration.localProvider)) {
                await model.loadConfiguredLocalModels()
            }
        }
    }
}

private struct ReasoningEffortMenuAnchorKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct ReasoningEffortMenu: View {
    @Bindable var model: AgentModel
    let catalog: ModelProfileCatalog
    let active: ModelProfile
    let showModels: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragX: CGFloat?
    @State private var previewIndex: Int?
    @State private var hoveredIndex: Int?

    static let horizontalPadding: CGFloat = 12
    static let trackHeight: CGFloat = 28
    static let thumbInset: CGFloat = 3
    static let thumbDiameter: CGFloat = trackHeight - thumbInset * 2
    static let dotDiameter: CGFloat = 5

    static let height = AgentMenuLayout.padding * 2 + AgentMenuLayout.rowHeight * 2 + AgentMenuLayout.rowSpacing
    static let width = AgentMenuLayout.width
    static let trackWidth = width - horizontalPadding * 2
    static let endCapRadius = trackHeight / 2
    static let maximumX = trackWidth - endCapRadius

    struct Track: View, Animatable {
        let count: Int
        let isOff: Bool
        let hoveredIndex: Int?
        nonisolated var thumbCenterX: CGFloat
        @Environment(\.colorScheme) private var scheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        // Use the displayed position even while snapping to the nearest detent.
        nonisolated var animatableData: CGFloat {
            get { thumbCenterX }
            set { thumbCenterX = newValue }
        }

        var showsStarlight: Bool {
            count > 1 && !isOff && thumbCenterX >= maximumX
        }

        var body: some View {
            let thumbRadius = thumbDiameter / 2
            let activeFillWidth = min(trackWidth, max(trackHeight, thumbCenterX + endCapRadius))

            // Single flush track capsule — active fill shares the exact outer edge with no nested bezel.
            ZStack(alignment: .leading) {
                trackCapsule
                    .frame(width: trackWidth, height: trackHeight)

                // Active fill flush with the track capsule.
                Capsule()
                    .fill(SolidWindowPalette.actionFill(scheme))
                    .overlay {
                        if showsStarlight {
                            ReasoningMaxStarlightTrack(
                                trackWidth: trackWidth,
                                trackHeight: trackHeight,
                                thumbDiameter: trackHeight,
                                reduceMotion: reduceMotion
                            )
                        } else {
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(scheme == .dark ? 0.16 : 0.22),
                                            Color.clear,
                                        ],
                                        startPoint: .top,
                                        endPoint: .center
                                    )
                                )
                                .allowsHitTesting(false)
                        }
                    }
                    .transaction { $0.animation = nil }
                    .clipShape(Capsule())
                    .frame(width: activeFillWidth, height: trackHeight)
                    .opacity(isOff ? 0 : 1)

                // Detent dots along the track.
                ForEach(0..<count, id: \.self) { idx in
                    let dotX = centerX(for: idx, count: count)
                    let isHovered = hoveredIndex == idx
                    let isCoveredByFill = dotX < thumbCenterX
                    let dotColor: Color = {
                        if isCoveredByFill {
                            if showsStarlight {
                                return .clear
                            }
                            if isOff {
                                return ThemeColor.kTextSubtlest.color(for: scheme).opacity(isHovered ? 0.72 : 0.45)
                            }
                            return SolidWindowPalette.actionForeground(scheme).opacity(isHovered ? 1.0 : 0.78)
                        }
                        return scheme == .dark
                            ? Color.white.opacity(isHovered ? 0.50 : 0.26)
                            : Color.black.opacity(isHovered ? 0.42 : 0.20)
                    }()
                    Circle()
                        .fill(dotColor)
                        .transaction { $0.animation = nil }
                        .frame(width: dotDiameter, height: dotDiameter)
                        .offset(x: dotX - dotDiameter / 2)
                }

                // Crisp white circular thumb inset inside the track.
                Circle()
                    .fill(Color.white)
                    .overlay {
                        Circle()
                            .strokeBorder(
                                Color.black.opacity(scheme == .dark ? 0.08 : 0.06),
                                lineWidth: 0.5
                            )
                    }
                    .frame(width: thumbDiameter, height: thumbDiameter)
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.28 : 0.16), radius: 3, x: 0, y: 1)
                    .offset(x: thumbCenterX - thumbRadius)
            }
            .frame(width: trackWidth, height: trackHeight, alignment: .leading)
        }

        @ViewBuilder
        private var trackCapsule: some View {
            Capsule()
                .fill(ThemeColor.kInteractionHover.color(for: scheme))
                .overlay {
                    Capsule()
                        .strokeBorder(ThemeColor.kBorder.color(for: scheme), lineWidth: 0.75)
                }
                .allowsHitTesting(false)
        }
    }

    var body: some View {
        let options = active.configuration.availableEfforts
        let current = active.currentEffort
        let currentIndex = current.flatMap { options.firstIndex(of: $0) } ?? 0
        let activeIndex = previewIndex ?? currentIndex
        let activeOption = options.indices.contains(activeIndex) ? options[activeIndex] : current
        let thumbCenterX = dragX ?? Self.centerX(for: activeIndex, count: options.count)

        VStack(spacing: AgentMenuLayout.rowSpacing) {
            ComposerModelChoice(model: model, catalog: catalog, active: active, effort: activeOption,
                                showModels: showModels)

            Track(
                count: options.count,
                isOff: activeOption == .off,
                hoveredIndex: dragX == nil && hoveredIndex != activeIndex ? hoveredIndex : nil,
                thumbCenterX: thumbCenterX
            )
            .contentShape(Capsule())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoveredIndex = Self.index(for: location.x, count: options.count)
                case .ended:
                    hoveredIndex = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        guard !options.isEmpty else { return }
                        let clampedX = min(max(value.location.x, Self.endCapRadius), Self.maximumX)
                        let idx = Self.index(for: clampedX, count: options.count)
                        if abs(value.translation.width) > 2 || dragX != nil {
                            dragX = clampedX
                            if previewIndex != idx {
                                if previewIndex != nil {
                                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                                }
                                previewIndex = idx
                            }
                        }
                    }
                    .onEnded { value in
                        guard !options.isEmpty else { return }
                        let clampedX = min(max(value.location.x, Self.endCapRadius), Self.maximumX)
                        let idx = Self.index(for: clampedX, count: options.count)
                        let target = options[idx]
                        withAnimation(snapAnimation(atMaximum: idx == options.count - 1)) {
                            dragX = nil
                            previewIndex = nil
                            model.reasoningEffort = target
                        }
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(NSLocalizedString("思考强度", comment: ""))
            .accessibilityValue(activeOption?.localizedTitle ?? "")
            .accessibilityAdjustableAction { direction in
                guard !options.isEmpty else { return }
                let next: Int
                switch direction {
                case .increment: next = min(options.count - 1, currentIndex + 1)
                case .decrement: next = max(0, currentIndex - 1)
                @unknown default: return
                }
                withAnimation(snapAnimation(atMaximum: next == options.count - 1)) {
                    model.reasoningEffort = options[next]
                }
            }
            .frame(height: AgentMenuLayout.rowHeight)
        }
        .padding(AgentMenuLayout.padding)
        .frame(width: Self.width, height: Self.height)
        .actionArrowCursor()
        .onDisappear {
            dragX = nil
            previewIndex = nil
            hoveredIndex = nil
        }
        .accessibilityIdentifier("reasoning-effort-menu")
    }

    private func snapAnimation(atMaximum: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        // Approach the endpoint once, without bouncing back out of the effect.
        return atMaximum ? .easeOut(duration: 0.14) : .spring(response: 0.24, dampingFraction: 0.84)
    }

    private static func centerX(for index: Int, count: Int) -> CGFloat {
        guard count > 1 else { return trackWidth / 2 }
        let travelWidth = max(0, trackWidth - endCapRadius * 2)
        let fraction = CGFloat(min(max(index, 0), count - 1)) / CGFloat(count - 1)
        return endCapRadius + fraction * travelWidth
    }

    private static func index(for x: CGFloat, count: Int) -> Int {
        guard count > 1 else { return 0 }
        let travelWidth = max(1, trackWidth - endCapRadius * 2)
        let normalized = min(max((x - endCapRadius) / travelWidth, 0), 1)
        return Int((normalized * CGFloat(count - 1)).rounded())
    }
}

private struct ReasoningMaxStarlightTrack: View {
    let trackWidth: CGFloat
    let trackHeight: CGFloat
    let thumbDiameter: CGFloat
    let reduceMotion: Bool
    @State private var windowActive = false

    private struct BokehSpec {
        let startU: Double      // initial normalized x in 0...1
        let baseY: Double       // normalized y in 0...1
        let radius: CGFloat     // soft out-of-focus orb radius in pt
        let opacity: Double
        let driftSpeed: Double  // slow laminar drift (normalized width / sec)
        let waveAmp: CGFloat    // gentle vertical undulation in pt
        let waveSpeed: Double
        let phase: Double
        let useSecondaryAurora: Bool
    }

    private struct DustSpec {
        let startU: Double
        let baseY: Double
        let radius: CGFloat     // ultra-fine pinpoint radius in pt
        let baseOpacity: Double
        let driftSpeed: Double
        let waveAmp: CGFloat
        let waveSpeed: Double
        let twinkleSpeed: Double
        let phase: Double
    }

    private struct GlintSpec {
        let startU: Double
        let baseY: Double
        let armLength: CGFloat  // max 4-point star ray length in pt
        let driftSpeed: Double
        let waveAmp: CGFloat
        let pulseSpeed: Double
        let phase: Double
    }

    // Far background bokeh motes for atmospheric glass depth.
    private static let bokehMotes: [BokehSpec] = [
        .init(startU: 0.12, baseY: 0.36, radius: 3.4, opacity: 0.18, driftSpeed: 0.018, waveAmp: 1.5, waveSpeed: 0.45, phase: 0.4, useSecondaryAurora: false),
        .init(startU: 0.28, baseY: 0.68, radius: 2.8, opacity: 0.15, driftSpeed: 0.022, waveAmp: 1.8, waveSpeed: 0.38, phase: 1.9, useSecondaryAurora: true),
        .init(startU: 0.46, baseY: 0.30, radius: 3.8, opacity: 0.16, driftSpeed: 0.016, waveAmp: 1.4, waveSpeed: 0.52, phase: 3.1, useSecondaryAurora: true),
        .init(startU: 0.63, baseY: 0.64, radius: 3.1, opacity: 0.19, driftSpeed: 0.024, waveAmp: 1.6, waveSpeed: 0.41, phase: 4.5, useSecondaryAurora: false),
        .init(startU: 0.79, baseY: 0.40, radius: 2.6, opacity: 0.14, driftSpeed: 0.020, waveAmp: 1.3, waveSpeed: 0.48, phase: 2.3, useSecondaryAurora: true),
        .init(startU: 0.92, baseY: 0.58, radius: 3.2, opacity: 0.16, driftSpeed: 0.019, waveAmp: 1.5, waveSpeed: 0.36, phase: 5.4, useSecondaryAurora: false),
    ]

    // Midground ultra-fine micro-stardust pinpoints drifting gently toward the thumb.
    private static let microDust: [DustSpec] = [
        .init(startU: 0.05, baseY: 0.44, radius: 0.42, baseOpacity: 0.34, driftSpeed: 0.032, waveAmp: 1.6, waveSpeed: 0.62, twinkleSpeed: 1.35, phase: 0.3),
        .init(startU: 0.11, baseY: 0.68, radius: 0.54, baseOpacity: 0.42, driftSpeed: 0.038, waveAmp: 1.9, waveSpeed: 0.54, twinkleSpeed: 1.15, phase: 1.7),
        .init(startU: 0.17, baseY: 0.28, radius: 0.38, baseOpacity: 0.28, driftSpeed: 0.029, waveAmp: 1.3, waveSpeed: 0.71, twinkleSpeed: 1.65, phase: 2.9),
        .init(startU: 0.23, baseY: 0.54, radius: 0.48, baseOpacity: 0.38, driftSpeed: 0.042, waveAmp: 1.8, waveSpeed: 0.48, twinkleSpeed: 1.25, phase: 4.1),
        .init(startU: 0.29, baseY: 0.36, radius: 0.58, baseOpacity: 0.46, driftSpeed: 0.035, waveAmp: 2.0, waveSpeed: 0.59, twinkleSpeed: 0.95, phase: 0.9),
        .init(startU: 0.34, baseY: 0.72, radius: 0.40, baseOpacity: 0.30, driftSpeed: 0.045, waveAmp: 1.4, waveSpeed: 0.67, twinkleSpeed: 1.50, phase: 5.2),
        .init(startU: 0.40, baseY: 0.46, radius: 0.52, baseOpacity: 0.40, driftSpeed: 0.031, waveAmp: 1.7, waveSpeed: 0.52, twinkleSpeed: 1.10, phase: 2.2),
        .init(startU: 0.45, baseY: 0.24, radius: 0.44, baseOpacity: 0.32, driftSpeed: 0.039, waveAmp: 1.2, waveSpeed: 0.64, twinkleSpeed: 1.40, phase: 3.6),
        .init(startU: 0.51, baseY: 0.62, radius: 0.60, baseOpacity: 0.45, driftSpeed: 0.034, waveAmp: 2.1, waveSpeed: 0.46, twinkleSpeed: 1.05, phase: 1.1),
        .init(startU: 0.57, baseY: 0.38, radius: 0.42, baseOpacity: 0.34, driftSpeed: 0.044, waveAmp: 1.6, waveSpeed: 0.58, twinkleSpeed: 1.55, phase: 4.8),
        .init(startU: 0.62, baseY: 0.74, radius: 0.46, baseOpacity: 0.36, driftSpeed: 0.030, waveAmp: 1.5, waveSpeed: 0.69, twinkleSpeed: 1.20, phase: 0.6),
        .init(startU: 0.68, baseY: 0.48, radius: 0.56, baseOpacity: 0.44, driftSpeed: 0.037, waveAmp: 1.8, waveSpeed: 0.51, twinkleSpeed: 1.30, phase: 3.0),
        .init(startU: 0.74, baseY: 0.28, radius: 0.38, baseOpacity: 0.28, driftSpeed: 0.046, waveAmp: 1.3, waveSpeed: 0.63, twinkleSpeed: 1.60, phase: 5.7),
        .init(startU: 0.79, baseY: 0.60, radius: 0.50, baseOpacity: 0.40, driftSpeed: 0.033, waveAmp: 1.9, waveSpeed: 0.55, twinkleSpeed: 1.15, phase: 2.4),
        .init(startU: 0.85, baseY: 0.40, radius: 0.44, baseOpacity: 0.34, driftSpeed: 0.040, waveAmp: 1.5, waveSpeed: 0.66, twinkleSpeed: 1.45, phase: 4.3),
        .init(startU: 0.90, baseY: 0.68, radius: 0.52, baseOpacity: 0.38, driftSpeed: 0.036, waveAmp: 1.7, waveSpeed: 0.49, twinkleSpeed: 1.25, phase: 1.5),
        .init(startU: 0.95, baseY: 0.34, radius: 0.40, baseOpacity: 0.30, driftSpeed: 0.041, waveAmp: 1.4, waveSpeed: 0.61, twinkleSpeed: 1.50, phase: 3.8),
        .init(startU: 0.48, baseY: 0.52, radius: 0.36, baseOpacity: 0.26, driftSpeed: 0.048, waveAmp: 1.6, waveSpeed: 0.74, twinkleSpeed: 1.70, phase: 5.0),
    ]

    // Rare hero 4-point diamond glints that bloom momentarily when caught by the sheen.
    private static let heroGlints: [GlintSpec] = [
        .init(startU: 0.18, baseY: 0.42, armLength: 2.4, driftSpeed: 0.025, waveAmp: 1.4, pulseSpeed: 0.72, phase: 0.8),
        .init(startU: 0.44, baseY: 0.58, armLength: 2.8, driftSpeed: 0.029, waveAmp: 1.6, pulseSpeed: 0.64, phase: 2.7),
        .init(startU: 0.69, baseY: 0.36, armLength: 2.6, driftSpeed: 0.023, waveAmp: 1.5, pulseSpeed: 0.78, phase: 4.4),
        .init(startU: 0.88, baseY: 0.52, armLength: 2.2, driftSpeed: 0.027, waveAmp: 1.3, pulseSpeed: 0.68, phase: 1.6),
    ]

    var body: some View {
        Group {
            if reduceMotion {
                Canvas { context, size in
                    drawStarlight(in: &context, size: size, time: 0, animated: false)
                }
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !windowActive)) { timeline in
                    let time = timeline.date.timeIntervalSinceReferenceDate
                    Canvas { context, size in
                        drawStarlight(in: &context, size: size, time: time, animated: true)
                    }
                }
            }
        }
        .frame(width: trackWidth, height: trackHeight)
        .background(WindowActivityObserver(isActive: $windowActive))
        .allowsHitTesting(false)
    }

    private func drawStarlight(in context: inout GraphicsContext, size: CGSize, time: TimeInterval, animated: Bool) {
        let bounds = CGRect(origin: .zero, size: size)
        let palette = SolidWindowPalette.starlightPalette

        // 1. Graphite base gradient with directional energy toward the thumb.
        context.fill(
            Path(bounds),
            with: .linearGradient(
                Gradient(stops: palette.baseStops),
                startPoint: CGPoint(x: 0, y: size.height * 0.32),
                endPoint: CGPoint(x: size.width, y: size.height * 0.68)
            )
        )

        // 2. Slow-breathing volumetric aurora clouds blended additively for inner crystal depth.
        context.drawLayer { auroraLayer in
            auroraLayer.blendMode = .plusLighter

            let aX = animated
                ? size.width * (0.28 + 0.14 * CGFloat(sin(time * 0.41 + 0.3)))
                : size.width * 0.30
            let aY = animated
                ? size.height * (0.28 + 0.20 * CGFloat(cos(time * 0.33 + 1.1)))
                : size.height * 0.28
            let aRadius = max(size.width * 0.40, size.height * 1.9)
            auroraLayer.fill(
                Path(bounds),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: palette.auroraA.opacity(0.28), location: 0.0),
                        .init(color: palette.auroraA.opacity(0.09), location: 0.52),
                        .init(color: palette.auroraA.opacity(0.0), location: 1.0),
                    ]),
                    center: CGPoint(x: aX, y: aY),
                    startRadius: 0,
                    endRadius: aRadius
                )
            )

            let bX = animated
                ? size.width * (0.68 + 0.12 * CGFloat(cos(time * 0.37 + 1.8)))
                : size.width * 0.70
            let bY = animated
                ? size.height * (0.76 + 0.18 * CGFloat(sin(time * 0.29 + 0.6)))
                : size.height * 0.74
            let bRadius = max(size.width * 0.36, size.height * 1.7)
            auroraLayer.fill(
                Path(bounds),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: palette.auroraB.opacity(0.26), location: 0.0),
                        .init(color: palette.auroraB.opacity(0.08), location: 0.55),
                        .init(color: palette.auroraB.opacity(0.0), location: 1.0),
                    ]),
                    center: CGPoint(x: bX, y: bY),
                    startRadius: 0,
                    endRadius: bRadius
                )
            )

            // Soft energy pool behind the white thumb at the max end.
            let thumbGlowCenter = CGPoint(x: size.width - thumbDiameter * 0.52, y: size.height * 0.5)
            auroraLayer.fill(
                Path(bounds),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: palette.sheenTint.opacity(0.20), location: 0.0),
                        .init(color: palette.auroraB.opacity(0.08), location: 0.55),
                        .init(color: palette.auroraB.opacity(0.0), location: 1.0),
                    ]),
                    center: thumbGlowCenter,
                    startRadius: 0,
                    endRadius: thumbDiameter * 1.35
                )
            )
        }

        // 3. Convex crystal shading: whisper-thin top specular + velvety bottom depth.
        context.fill(
            Path(bounds),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: Color.white.opacity(0.16), location: 0.00),
                    .init(color: Color.white.opacity(0.04), location: 0.14),
                    .init(color: Color.clear, location: 0.30),
                    .init(color: Color.clear, location: 0.68),
                    .init(color: Color.black.opacity(0.24), location: 1.00),
                ]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 0, y: size.height)
            )
        )

        // 4. Broad, gossamer-soft optical sheen (unhurried glide + calm resting breath).
        let sheenCycle = 5.0
        let sweepFraction = 0.62
        let sheenProgress: Double
        let sheenEnvelope: Double
        if animated {
            let raw = (time / sheenCycle).truncatingRemainder(dividingBy: 1.0)
            let cyclePhase = raw < 0 ? raw + 1.0 : raw
            if cyclePhase < sweepFraction {
                let u = cyclePhase / sweepFraction
                sheenProgress = 0.5 - 0.5 * cos(Double.pi * u)
                sheenEnvelope = sin(Double.pi * u)
            } else {
                sheenProgress = 1.0
                sheenEnvelope = 0.0
            }
        } else {
            sheenProgress = 0.54
            sheenEnvelope = 0.55
        }

        let bloomHalfWidth = size.width * 0.46
        let coreHalfWidth = size.width * 0.24
        let travelStart = -bloomHalfWidth * 1.05
        let travelEnd = size.width + bloomHalfWidth * 1.05
        let sheenCenterX = travelStart + CGFloat(sheenProgress) * (travelEnd - travelStart)

        if sheenEnvelope > 0.005 {
            context.drawLayer { sheenLayer in
                sheenLayer.blendMode = .plusLighter

                // Wide, silky chromatic light veil with smooth bell-curve falloff (no hard diagonal edges).
                sheenLayer.fill(
                    Path(bounds),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: palette.sheenTint.opacity(0.0), location: 0.00),
                            .init(color: palette.sheenTint.opacity(0.025 * sheenEnvelope), location: 0.18),
                            .init(color: palette.sheenTint.opacity(0.085 * sheenEnvelope), location: 0.36),
                            .init(color: palette.sheenTint.opacity(0.145 * sheenEnvelope), location: 0.50),
                            .init(color: palette.sheenTint.opacity(0.085 * sheenEnvelope), location: 0.64),
                            .init(color: palette.sheenTint.opacity(0.025 * sheenEnvelope), location: 0.82),
                            .init(color: palette.sheenTint.opacity(0.0), location: 1.00),
                        ]),
                        startPoint: CGPoint(x: sheenCenterX - bloomHalfWidth, y: size.height * 0.36),
                        endPoint: CGPoint(x: sheenCenterX + bloomHalfWidth, y: size.height * 0.64)
                    )
                )

                // Whisper-light pearlescent inner glow, wide enough to stay completely diffused.
                sheenLayer.fill(
                    Path(bounds),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: Color.white.opacity(0.0), location: 0.00),
                            .init(color: palette.sheenTint.opacity(0.03 * sheenEnvelope), location: 0.24),
                            .init(color: Color.white.opacity(0.075 * sheenEnvelope), location: 0.50),
                            .init(color: palette.sheenTint.opacity(0.03 * sheenEnvelope), location: 0.76),
                            .init(color: Color.white.opacity(0.0), location: 1.00),
                        ]),
                        startPoint: CGPoint(x: sheenCenterX - coreHalfWidth, y: size.height * 0.34),
                        endPoint: CGPoint(x: sheenCenterX + coreHalfWidth, y: size.height * 0.66)
                    )
                )
            }
        }

        // 5. Three-tier depth-of-field micro-stardust & reactive diamond glints.
        let leftInset: CGFloat = 8
        let rightInset: CGFloat = thumbDiameter + 2
        let usableWidth = max(1, size.width - leftInset - rightInset)
        let verticalInset: CGFloat = 4.0
        let usableHeight = max(1, size.height - verticalInset * 2)

        context.drawLayer { particleLayer in
            particleLayer.blendMode = .plusLighter

            // 5a. Far bokeh motes (soft out-of-focus luminous wisps).
            for mote in Self.bokehMotes {
                let u = Self.wrappedUnit(mote.startU + (animated ? time * mote.driftSpeed : 0))
                let edgeFade = Self.edgeFade(u, margin: 0.16)
                let x = leftInset + CGFloat(u) * usableWidth
                let waveY = animated ? CGFloat(sin(time * mote.waveSpeed + mote.phase)) * mote.waveAmp : 0
                let y = min(max(verticalInset + CGFloat(mote.baseY) * usableHeight + waveY, 3), size.height - 3)

                let alpha = mote.opacity * edgeFade
                guard alpha > 0.01 else { continue }

                let tint = mote.useSecondaryAurora ? palette.auroraB : palette.sparkTint
                let rect = CGRect(x: x - mote.radius, y: y - mote.radius, width: mote.radius * 2, height: mote.radius * 2)
                particleLayer.fill(
                    Path(ellipseIn: rect),
                    with: .radialGradient(
                        Gradient(stops: [
                            .init(color: tint.opacity(alpha), location: 0.0),
                            .init(color: tint.opacity(alpha * 0.35), location: 0.5),
                            .init(color: tint.opacity(0.0), location: 1.0),
                        ]),
                        center: CGPoint(x: x, y: y),
                        startRadius: 0,
                        endRadius: mote.radius
                    )
                )
            }

            // 5b. Midground fine micro-stardust pinpoints.
            for dust in Self.microDust {
                let u = Self.wrappedUnit(dust.startU + (animated ? time * dust.driftSpeed : 0))
                let edgeFade = Self.edgeFade(u, margin: 0.13)
                let x = leftInset + CGFloat(u) * usableWidth
                let waveY = animated ? CGFloat(sin(time * dust.waveSpeed + dust.phase)) * dust.waveAmp : 0
                let y = min(max(verticalInset + CGFloat(dust.baseY) * usableHeight + waveY, 2.5), size.height - 2.5)

                let twinkle = animated
                    ? (0.48 + 0.52 * (0.5 + 0.5 * sin(time * dust.twinkleSpeed + dust.phase)))
                    : 0.80
                let sheenDist = abs(x - sheenCenterX)
                let sheenCatch = sheenEnvelope * exp(-pow(Double(sheenDist / max(1, bloomHalfWidth * 0.52)), 2))
                let alpha = min(1.0, (dust.baseOpacity * twinkle + 0.52 * sheenCatch) * edgeFade)
                guard alpha > 0.02 else { continue }

                let haloRadius = dust.radius * (3.0 + CGFloat(sheenCatch) * 1.6)
                let haloRect = CGRect(x: x - haloRadius, y: y - haloRadius, width: haloRadius * 2, height: haloRadius * 2)
                particleLayer.fill(
                    Path(ellipseIn: haloRect),
                    with: .radialGradient(
                        Gradient(stops: [
                            .init(color: palette.sparkTint.opacity(0.36 * alpha), location: 0.0),
                            .init(color: palette.sparkTint.opacity(0.0), location: 1.0),
                        ]),
                        center: CGPoint(x: x, y: y),
                        startRadius: 0,
                        endRadius: haloRadius
                    )
                )

                let coreRadius = dust.radius * (1.0 + CGFloat(sheenCatch) * 0.25)
                let coreRect = CGRect(x: x - coreRadius, y: y - coreRadius, width: coreRadius * 2, height: coreRadius * 2)
                particleLayer.fill(Path(ellipseIn: coreRect), with: .color(Color.white.opacity(0.90 * alpha)))
            }

            // 5c. Rare 4-point diamond starlight glints that bloom momentarily in the light.
            for (index, glint) in Self.heroGlints.enumerated() {
                let u = Self.wrappedUnit(glint.startU + (animated ? time * glint.driftSpeed : 0))
                let edgeFade = Self.edgeFade(u, margin: 0.14)
                let x = leftInset + CGFloat(u) * usableWidth
                let waveY = animated ? CGFloat(sin(time * 0.52 + glint.phase)) * glint.waveAmp : 0
                let y = min(max(verticalInset + CGFloat(glint.baseY) * usableHeight + waveY, 3.5), size.height - 3.5)

                let sheenDist = abs(x - sheenCenterX)
                let sheenCatch = sheenEnvelope * exp(-pow(Double(sheenDist / max(1, bloomHalfWidth * 0.45)), 2))
                let naturalPulse: Double
                if animated {
                    let wave = max(0.0, sin(time * glint.pulseSpeed + glint.phase))
                    naturalPulse = pow(wave, 5.0) * 0.65
                } else {
                    naturalPulse = index == 1 ? 0.78 : 0.18
                }
                let flare = min(1.0, max(sheenCatch * 0.95, naturalPulse)) * edgeFade
                let restingAlpha = 0.24 * edgeFade

                // Soft bloom around the glint.
                let glowRadius = 1.6 + CGFloat(flare) * glint.armLength * 0.95
                let glowRect = CGRect(x: x - glowRadius, y: y - glowRadius, width: glowRadius * 2, height: glowRadius * 2)
                particleLayer.fill(
                    Path(ellipseIn: glowRect),
                    with: .radialGradient(
                        Gradient(stops: [
                            .init(color: palette.sheenTint.opacity((0.18 + 0.34 * flare) * edgeFade), location: 0.0),
                            .init(color: palette.sheenTint.opacity(0.0), location: 1.0),
                        ]),
                        center: CGPoint(x: x, y: y),
                        startRadius: 0,
                        endRadius: glowRadius
                    )
                )

                // Tapered 4-point diamond star rays when blooming.
                if flare > 0.14 {
                    let arm = glint.armLength * CGFloat(0.35 + 0.65 * flare)
                    let waist = max(0.20, arm * 0.09)
                    let starPath = Self.fourPointStarPath(center: CGPoint(x: x, y: y), arm: arm, waist: waist)
                    particleLayer.fill(starPath, with: .color(Color.white.opacity(0.68 * flare)))
                }

                // Crisp pinpoint core.
                let coreRadius: CGFloat = 0.46 + CGFloat(flare) * 0.24
                let coreRect = CGRect(x: x - coreRadius, y: y - coreRadius, width: coreRadius * 2, height: coreRadius * 2)
                particleLayer.fill(
                    Path(ellipseIn: coreRect),
                    with: .color(Color.white.opacity(min(1.0, restingAlpha + flare * 0.85)))
                )
            }
        }

        // 6. Inlaid glass bezel rim + traveling specular edge glint synced with the sheen.
        let rimRect = bounds.insetBy(dx: 0.45, dy: 0.45)
        let rimPath = Path(roundedRect: rimRect, cornerRadius: rimRect.height / 2)
        context.stroke(
            rimPath,
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: Color.white.opacity(0.30), location: 0.00),
                    .init(color: Color.white.opacity(0.05), location: 0.45),
                    .init(color: palette.sheenTint.opacity(0.18), location: 1.00),
                ]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 0, y: size.height)
            ),
            lineWidth: 0.85
        )

        if sheenEnvelope > 0.01 {
            let rimGlintHalf = size.width * 0.32
            context.drawLayer { rimLayer in
                rimLayer.blendMode = .plusLighter
                rimLayer.stroke(
                    rimPath,
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: Color.white.opacity(0.0), location: 0.00),
                            .init(color: palette.sheenTint.opacity(0.10 * sheenEnvelope), location: 0.25),
                            .init(color: Color.white.opacity(0.26 * sheenEnvelope), location: 0.50),
                            .init(color: palette.sheenTint.opacity(0.10 * sheenEnvelope), location: 0.75),
                            .init(color: Color.white.opacity(0.0), location: 1.00),
                        ]),
                        startPoint: CGPoint(x: sheenCenterX - rimGlintHalf, y: 0),
                        endPoint: CGPoint(x: sheenCenterX + rimGlintHalf, y: 0)
                    ),
                    lineWidth: 0.85
                )
            }
        }
    }

    private static func wrappedUnit(_ value: Double) -> Double {
        let r = value.truncatingRemainder(dividingBy: 1.0)
        return r < 0 ? r + 1.0 : r
    }

    private static func edgeFade(_ u: Double, margin: Double) -> Double {
        let left = min(1.0, max(0.0, u / margin))
        let right = min(1.0, max(0.0, (1.0 - u) / margin))
        let t = min(left, right)
        return t * t * (3.0 - 2.0 * t)
    }

    private static func fourPointStarPath(center: CGPoint, arm: CGFloat, waist: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: center.x, y: center.y - arm))
        path.addQuadCurve(to: CGPoint(x: center.x + arm, y: center.y), control: CGPoint(x: center.x + waist, y: center.y - waist))
        path.addQuadCurve(to: CGPoint(x: center.x, y: center.y + arm), control: CGPoint(x: center.x + waist, y: center.y + waist))
        path.addQuadCurve(to: CGPoint(x: center.x - arm, y: center.y), control: CGPoint(x: center.x - waist, y: center.y + waist))
        path.addQuadCurve(to: CGPoint(x: center.x, y: center.y - arm), control: CGPoint(x: center.x - waist, y: center.y - waist))
        path.closeSubpath()
        return path
    }
}

@MainActor @Observable
final class ComposerModelMenu {
    private(set) var choices: SettingsChoiceOverlayModel?

    func open(model: AgentModel, trigger: CGRect, containerSize: CGSize) {
        let catalog = model.modelCatalog
        let profiles = model.modelChoices(in: catalog)
        guard model.canSwitchModel, profiles.count > 1,
              let selected = profiles.firstIndex(where: { $0.choiceID == catalog.activeProfile?.choiceID }) else { return }
        let menuID = UUID()
        let menu = SettingsChoiceOverlayModel(
            id: menuID,
            options: profiles.enumerated().map { index, profile in
                SettingsChoiceOption(id: index, title: profile.menuTitle, image: profile.providerIcon,
                                     searchKeywords: profile.menuDetails)
            },
            selectedIndex: selected, triggerRect: trigger, containerSize: containerSize,
            topInset: 0, searchable: true, menuRows: AgentMenuLayout.rows,
            onSelect: { [weak self] index in
                guard let self, self.choices?.id == menuID, profiles.indices.contains(index) else { return }
                self.close()
                let choice = profiles[index].choiceID
                Task { await model.switchModel(to: choice.profileID, name: choice.modelName) }
            },
            onRequestClose: { [weak self] in self?.close() }
        )
        menu.isExpanded = true
        choices = menu
    }

    func close() {
        choices?.isClosing = true
        choices = nil
    }
}

struct ReasoningEffortMenuPresentation: ViewModifier {
    @Bindable var model: AgentModel
    @Binding var showing: Bool
    @Binding var isOverlayMounted: Bool
    @State var modelMenu = ComposerModelMenu()
    @State private var isExpanded = false
    @State private var isClosing = false
    @State private var sessionID = UUID()
    @State private var dismissMonitor = LocalPopoverDismissMonitor()
    @State private var menuView = AppDialogWeakViewBox()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var useNativeLiquidGlass: Bool {
        if #available(macOS 26, *) {
            return SurfaceCompatibility.supportsLiquidGlass && !reduceTransparency && contrast != .increased
        }
        return false
    }

    private var morphAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return isExpanded ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation
    }

    func body(content: Content) -> some View {
        let effort = model.reasoningEffort

        content
            .overlayPreferenceValue(ReasoningEffortMenuAnchorKey.self) { anchor in
                let catalog = isOverlayMounted ? model.modelCatalog : nil
                if let catalog, let anchor, let effort, let active = catalog.activeProfile {
                    GeometryReader { geometry in
                        let trigger = geometry[anchor]
                        let placement = computePlacement(
                            trigger: trigger,
                            containerSize: geometry.size
                        )
                        let menu = Group {
                            if let choices = modelMenu.choices {
                                SettingsChoiceMenuContent(model: choices)
                                    .transition(.opacity)
                            } else {
                                ReasoningEffortMenu(model: model, catalog: catalog, active: active) {
                                    modelMenu.open(model: model, trigger: trigger, containerSize: geometry.size)
                                }
                                .transition(.opacity)
                            }
                        }
                        let targetWidth = isExpanded ? placement.menuRect.width : trigger.width
                        let targetHeight = isExpanded ? placement.menuRect.height : trigger.height
                        let shape = RoundedRectangle(cornerRadius: SettingsChoiceLayout.menuCornerRadius, style: .continuous)

                        ZStack(alignment: .topLeading) {
                            Color.clear.allowsHitTesting(false)
                            Group {
                                if #available(macOS 26, *), useNativeLiquidGlass {
                                    GlassEffectContainer {
                                        // Keep a single live Liquid Glass surface whose bounds morph smoothly
                                        // between the 28 pt pill (radius 14 = capsule) and the 14 pt rounded menu.
                                        shape
                                            .fill(.clear)
                                            .frame(width: targetWidth, height: targetHeight)
                                            .glassEffect(.regular, in: shape)
                                            .overlay(alignment: placement.alignment) {
                                                ZStack(alignment: placement.alignment) {
                                                    if isExpanded {
                                                        menu
                                                            .transition(.opacity)
                                                    } else {
                                                        ComposerModelLabel(profile: active, effort: effort, feedback: model.effortFeedback)
                                                            .frame(width: trigger.width, height: trigger.height)
                                                            .transition(.opacity)
                                                    }
                                                }
                                                .frame(width: targetWidth, height: targetHeight, alignment: placement.alignment)
                                                .clipShape(shape)
                                            }
                                            .glassEffect(.identity)
                                    }
                                    .frame(width: placement.menuRect.width, height: placement.menuRect.height, alignment: placement.alignment)
                                } else {
                                    ZStack(alignment: placement.alignment) {
                                        if isExpanded {
                                            menu
                                                .transition(.opacity)
                                        } else {
                                            ComposerModelLabel(profile: active, effort: effort, feedback: model.effortFeedback)
                                                .frame(width: trigger.width, height: trigger.height)
                                                .transition(.opacity)
                                        }
                                    }
                                    .frame(width: targetWidth, height: targetHeight, alignment: placement.alignment)
                                    .clipShape(shape)
                                    .nativeGlassBackground(in: shape)
                                    .legacyFloatingShadow()
                                    .frame(width: placement.menuRect.width, height: placement.menuRect.height, alignment: placement.alignment)
                                }
                            }
                            .background(AppDialogViewReader(box: menuView).allowsHitTesting(false))
                            .position(x: placement.menuRect.midX, y: placement.menuRect.midY)
                            .animation(morphAnimation, value: isExpanded)
                            .animation(morphAnimation, value: modelMenu.choices != nil)
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                    }
                    .allowsHitTesting(!isClosing)
                }
            }
            .onChange(of: effort == nil) { _, unavailable in
                if unavailable { closeOverlay(animated: false) }
            }
            .onChange(of: showing) { _, shown in
                if shown {
                    openOverlay()
                } else if isOverlayMounted && !isClosing {
                    closeOverlay(animated: true)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
                guard !ScreenshotSelectionOverlaySession.isOverlayVisible else { return }
                if let owner = menuView.view?.window, event.object as? NSWindow === owner {
                    closeOverlay(animated: false)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
                if let owner = menuView.view?.window, event.object as? NSWindow === owner {
                    closeOverlay(animated: false)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { event in
                if let owner = menuView.view?.window, event.object as? NSWindow === owner {
                    closeOverlay(animated: false)
                }
            }
            .onDisappear {
                closeOverlay(animated: false)
            }
    }

    private func computePlacement(
        trigger: CGRect,
        containerSize: CGSize
    ) -> (menuRect: CGRect, alignment: Alignment) {
        if let placement = modelMenu.choices?.placement {
            return (placement.menuRect, placement.alignment)
        }
        let margin = SettingsChoiceLayout.edgeMargin
        let menuWidth = max(ReasoningEffortMenu.width, trigger.width)
        let menuHeight = ReasoningEffortMenu.height

        let horizontal: HorizontalAlignment
        let originX: CGFloat
        if trigger.maxX - menuWidth >= margin {
            horizontal = .trailing
            originX = trigger.maxX - menuWidth
        } else if trigger.minX + menuWidth <= containerSize.width - margin {
            horizontal = .leading
            originX = trigger.minX
        } else {
            horizontal = .trailing
            originX = max(margin, min(containerSize.width - margin - menuWidth, trigger.maxX - menuWidth))
        }

        let rawOriginY = trigger.maxY - menuHeight
        let originY = max(margin, min(containerSize.height - margin - menuHeight, rawOriginY))

        return (
            menuRect: CGRect(x: round(originX), y: round(originY), width: ceil(menuWidth), height: ceil(menuHeight)),
            alignment: Alignment(horizontal: horizontal, vertical: .bottom)
        )
    }

    private func openOverlay() {
        modelMenu.close()
        let nextID = UUID()
        sessionID = nextID
        isClosing = false
        isExpanded = false
        isOverlayMounted = true
        startMonitoring()

        if reduceMotion {
            isExpanded = true
        } else {
            // Wait one display frame so Core Animation commits the collapsed glass
            // capsule before GlassEffectContainer morphs it into the menu.
            DispatchQueue.main.asyncAfter(deadline: .now() + SettingsChoiceLayout.openFrameDelay) {
                guard sessionID == nextID, showing, !isClosing else { return }
                withAnimation(SettingsChoiceLayout.openAnimation) {
                    isExpanded = true
                }
            }
        }
    }

    private func closeOverlay(animated: Bool) {
        stopMonitoring()
        if showing {
            showing = false
        }
        guard isOverlayMounted else { return }

        let shouldAnimate = animated && !reduceMotion
        if !shouldAnimate {
            sessionID = UUID()
            isExpanded = false
            isClosing = false
            isOverlayMounted = false
            modelMenu.close()
            return
        }
        guard !isClosing else { return }

        let closingID = sessionID
        isClosing = true
        withAnimation(SettingsChoiceLayout.closeAnimation) {
            isExpanded = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + SettingsChoiceLayout.closeTeardownDelay) {
            guard sessionID == closingID, isClosing else { return }
            isClosing = false
            isOverlayMounted = false
            modelMenu.close()
        }
    }

    private func startMonitoring() {
        let box = menuView
        dismissMonitor.start(views: { [box.view] }, dismissOnScroll: true, onScrollDismiss: {
            if modelMenu.choices != nil { closeOverlay(animated: true) }
        }, onKeyDown: { event in
            guard event.window == nil || event.window === box.view?.window else { return false }
            if let choices = modelMenu.choices {
                guard (box.view?.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
                switch event.keyCode {
                case 53, 48: choices.onRequestClose()
                case 126: choices.moveHighlight(delta: -1)
                case 125: choices.moveHighlight(delta: 1)
                case 36, 76:
                    if let id = choices.activeSelectionID { choices.onSelect(id) }
                    else { choices.onRequestClose() }
                default: return false
                }
                return true
            }
            guard event.keyCode == 53 else { return false }
            closeOverlay(animated: true)
            return true
        }, dismiss: { closeOverlay(animated: true) })
    }

    private func stopMonitoring() {
        dismissMonitor.stop()
    }
}

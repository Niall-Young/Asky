import AppKit
import SwiftUI

// MARK: - Muse-Style Soul and Memory Gradient Cards

struct AgentIdentityCardsRow: View {
    let soulDateText: String
    let memoryDateText: String
    let memoryPaused: Bool
    let isActivePage: Bool
    let onOpenSoul: () -> Void
    let onOpenMemory: () -> Void

    private var memorySubtitle: String {
        if memoryPaused {
            return NSLocalizedString("已暂停记录", comment: "")
        }
        return NSLocalizedString("长期记忆", comment: "")
    }

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            AgentIdentityCard(
                title: NSLocalizedString("人设", comment: ""),
                subtitle: NSLocalizedString("性格与原则", comment: ""),
                dateText: soulDateText,
                style: .soul,
                isActivePage: isActivePage,
                accessibilityID: "agent-card-soul",
                action: onOpenSoul
            )
            AgentIdentityCard(
                title: NSLocalizedString("记忆", comment: ""),
                subtitle: memorySubtitle,
                dateText: memoryDateText,
                style: .memory,
                isActivePage: isActivePage,
                accessibilityID: "agent-card-memory",
                action: onOpenMemory
            )
        }
    }
}

private enum AgentIdentityCardStyle {
    case soul
    case memory

    var shaderVariant: Float {
        switch self {
        case .soul: 0
        case .memory: 1
        }
    }

    var fallbackBaseColors: [Color] {
        let tint = self == .soul ? DSColor.Text.danger : DSColor.Text.accent
        return [tint, tint.opacity(0.6)]
    }
}

/// Frame-rate-independent hover & shader timeline driver that sleeps completely at rest.
@Observable
@MainActor
private final class AgentCardShaderDriver {
    var isHovered = false
    var hoverIntensity: Float = 0
    var elapsedTime: Float = 0
    var smoothPointer: CGPoint = CGPoint(x: 0.72, y: 0.56)
    var isActive = false

    private var targetPointer: CGPoint = CGPoint(x: 0.72, y: 0.56)
    private var lastFrameDate: Date?

    func suspend() {
        isHovered = false
        isActive = false
        lastFrameDate = nil
    }

    func resetAfterReturn() {
        guard !isHovered else { return }
        if hoverIntensity != 0 {
            hoverIntensity = 0
        }
        isActive = false
        lastFrameDate = nil
    }

    func handleHover(phase: HoverPhase, size: CGSize) {
        switch phase {
        case .active(let location):
            let w = max(size.width, 1)
            let h = max(size.height, 1)
            let normalized = CGPoint(
                x: min(max(location.x / w, 0), 1),
                y: min(max(location.y / h, 0), 1)
            )
            if !isHovered {
                isHovered = true
                smoothPointer = normalized
                lastFrameDate = nil
            }
            targetPointer = normalized
            isActive = true
        case .ended:
            isHovered = false
            if hoverIntensity > 0.002 {
                isActive = true
            }
        }
    }

    func step(at date: Date, reduceMotion: Bool) {
        let dt: Float
        if let last = lastFrameDate {
            dt = Float(min(max(date.timeIntervalSince(last), 0), 0.05))
        } else {
            dt = 1.0 / 60.0
        }
        lastFrameDate = date

        let target: Float = isHovered ? 1.0 : 0.0
        let tau: Float = isHovered ? 0.16 : 0.20
        let blend = 1.0 - exp(-dt / tau)
        hoverIntensity += (target - hoverIntensity) * blend

        if !reduceMotion {
            elapsedTime += dt * (0.35 + 0.65 * hoverIntensity)
        }

        let ptrBlend = CGFloat(1.0 - exp(-dt / 0.12))
        smoothPointer.x += (targetPointer.x - smoothPointer.x) * ptrBlend
        smoothPointer.y += (targetPointer.y - smoothPointer.y) * ptrBlend

        if !isHovered && hoverIntensity < 0.002 {
            hoverIntensity = 0
            lastFrameDate = nil
            isActive = false
        }
    }
}

private struct AgentIdentityCard: View {
    let title: String
    let subtitle: String
    let dateText: String
    let style: AgentIdentityCardStyle
    let isActivePage: Bool
    let accessibilityID: String
    let action: () -> Void

    @State private var driver = AgentCardShaderDriver()
    @State private var cardSize: CGSize = CGSize(width: 280, height: 176)
    @State private var hoverEnabled = true
    @State private var windowVisible = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            driver.suspend()
            action()
        } label: {
            ZStack {
                cardBackdrop

                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 5) {
                        DSLabel(title).dsTextStyle(.heroTitle, color: DSColor.Surface.thumb.opacity(0.96))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        DSLabel(subtitle).dsTextStyle(.subheadline, color: DSColor.Surface.thumb.opacity(0.85))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 20)

                    HStack(alignment: .center) {
                        DSLabel(dateText).dsTextStyle(.monoCode, color: DSColor.Surface.thumb.opacity(0.85))
                        Spacer(minLength: 8)
                        Image(systemName: "heart.fill")
                            .resizable().scaledToFit().frame(width: DSSizing.cellIconSize, height: DSSizing.cellIconSize)
                            .foregroundStyle(DSColor.Surface.thumb.opacity(0.46 + Double(driver.hoverIntensity) * 0.22))
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 176)
            .background {
                GeometryReader { proxy in
                    DSColor.Border.none
                        .onAppear { cardSize = proxy.size }
                        .onChange(of: proxy.size) { _, newSize in cardSize = newSize }
                }
            }
            .clipShape(DSRadius.shape(DSRadius.xxl))
            .overlay {
                DSRadius.shape(DSRadius.xxl)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                DSColor.Surface.thumb.opacity((scheme == .dark ? 0.20 : 0.28) + Double(driver.hoverIntensity) * 0.14),
                                DSColor.Surface.thumb.opacity((scheme == .dark ? 0.06 : 0.10) + Double(driver.hoverIntensity) * 0.06)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: DSBorderWidth.regular
                    )
                    .allowsHitTesting(false)
            }
            .contentShape(DSRadius.shape(DSRadius.xxl))
        }
        .buttonStyle(.pressless)
        .onContinuousHover(coordinateSpace: .local) { phase in
            guard isActivePage, hoverEnabled else { return }
            driver.handleHover(phase: phase, size: cardSize)
        }
        .onChange(of: isActivePage) { _, active in
            if !active {
                hoverEnabled = false
                driver.suspend()
            }
        }
        .onChange(of: windowVisible) { _, visible in
            if !visible {
                driver.suspend()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            driver.suspend()
        }
        .background(WindowVisibilityObserver(isVisible: $windowVisible))
        .task(id: isActivePage) {
            if isActivePage {
                guard !hoverEnabled else { return }
                if !reduceMotion {
                    do {
                        try await Task.sleep(for: .milliseconds(240))
                    } catch {
                        return
                    }
                }
                guard isActivePage else { return }
                driver.resetAfterReturn()
                hoverEnabled = true
            } else {
                if !reduceMotion {
                    do {
                        try await Task.sleep(for: .milliseconds(240))
                    } catch {
                        return
                    }
                }
                guard !isActivePage else { return }
                driver.resetAfterReturn()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(accessibilityID)
    }

    @ViewBuilder
    private var cardBackdrop: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !driver.isActive || !windowVisible)) { context in
            shaderSurface
                .onChange(of: context.date) { _, newDate in
                    driver.step(at: newDate, reduceMotion: reduceMotion)
                }
        }
    }

    @ViewBuilder
    private var shaderSurface: some View {
        ZStack {
            LinearGradient(
                colors: style.fallbackBaseColors,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .environment(\.colorScheme, .light)
            .background(DSColor.Background.sunken.environment(\.colorScheme, .dark))
            AgentCardMetalSurface(
                time: driver.elapsedTime,
                hoverIntensity: driver.hoverIntensity,
                pointer: driver.smoothPointer,
                variant: style.shaderVariant
            )
        }
        .allowsHitTesting(false)
    }
}

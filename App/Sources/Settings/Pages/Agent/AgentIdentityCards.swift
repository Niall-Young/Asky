import AppKit
import SwiftUI
import Theme

// MARK: - Muse-Style Soul, Memory & Topic Gradient Cards

struct AgentIdentityCardsRow: View {
    let soulDateText: String
    let memoryDateText: String
    let topicsDateText: String
    let memoryPaused: Bool
    let topicCount: Int
    let isActivePage: Bool
    let onOpenSoul: () -> Void
    let onOpenMemory: () -> Void
    let onOpenTopics: () -> Void

    private var memorySubtitle: String {
        if memoryPaused {
            return NSLocalizedString("已暂停记录", comment: "")
        }
        return NSLocalizedString("长期记忆索引", comment: "")
    }

    private var topicsSubtitle: String {
        if topicCount > 0 {
            return String(format: NSLocalizedString("已归档 %d 份主题", comment: ""), topicCount)
        }
        return NSLocalizedString("按主题自动归档", comment: "")
    }

    var body: some View {
        HStack(spacing: 14) {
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
            AgentIdentityCard(
                title: NSLocalizedString("主题记忆", comment: ""),
                subtitle: topicsSubtitle,
                dateText: topicsDateText,
                style: .topics,
                isActivePage: isActivePage,
                accessibilityID: "agent-card-topics",
                action: onOpenTopics
            )
        }
    }
}

private enum AgentIdentityCardStyle {
    case soul
    case memory
    case topics

    var shaderVariant: Float {
        switch self {
        case .soul: 0
        case .memory: 1
        case .topics: 2
        }
    }

    var fallbackBaseColors: [Color] {
        switch self {
        case .soul:
            [
                Color(.sRGB, red: 0.495, green: 0.092, blue: 0.162, opacity: 1),
                Color(.sRGB, red: 0.325, green: 0.056, blue: 0.106, opacity: 1)
            ]
        case .memory:
            [
                Color(.sRGB, red: 0.162, green: 0.268, blue: 0.615, opacity: 1),
                Color(.sRGB, red: 0.092, green: 0.162, blue: 0.415, opacity: 1)
            ]
        case .topics:
            [
                Color(.sRGB, red: 0.360, green: 0.168, blue: 0.600, opacity: 1),
                Color(.sRGB, red: 0.218, green: 0.094, blue: 0.390, opacity: 1)
            ]
        }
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
                        Text(title)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.96))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Text(subtitle)
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.68))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 20)

                    HStack(alignment: .center) {
                        Text(dateText)
                            .font(.system(size: 13.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.74))
                        Spacer(minLength: 8)
                        Image(systemName: "heart.fill")
                            .font(.system(size: 17, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.46 + Double(driver.hoverIntensity) * 0.22))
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
                    Color.clear
                        .onAppear { cardSize = proxy.size }
                        .onChange(of: proxy.size) { _, newSize in cardSize = newSize }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity((scheme == .dark ? 0.20 : 0.28) + Double(driver.hoverIntensity) * 0.14),
                                Color.white.opacity((scheme == .dark ? 0.06 : 0.10) + Double(driver.hoverIntensity) * 0.06)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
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

import AppKit
import SwiftUI
import Contracts
import LocalStore
import Theme
import ToolService

struct AgentGreeting: View {
    let revealID: Int
    private let greeting = NSLocalizedString("你说，我在听", comment: "")
    @State private var animationStartDate: Date = .now
    @State private var isAnimating = true
    @State private var windowActive = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var taskKey: String { "\(revealID)-\(reduceMotion)" }

    private var revealStartDelay: Double { 0.04 }
    private var revealDuration: Double {
        min(max(0.42 + Double(greeting.count) * 0.014, 0.48), 0.78)
    }
    private var blinkDuration: Double { 0.92 }
    private var fadeOutDuration: Double { 0.24 }
    private var totalDuration: Double {
        revealStartDelay + revealDuration + blinkDuration + fadeOutDuration
    }

    var body: some View {
        Group {
            if isAnimating && !reduceMotion && !greeting.isEmpty {
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !windowActive)) { timeline in
                    let elapsed = max(0, timeline.date.timeIntervalSince(animationStartDate))
                    let progress = revealProgress(at: elapsed)
                    let cursorAlpha = cursorOpacity(at: elapsed)

                    greetingText
                        .mask {
                            revealMask(progress: progress)
                        }
                        .overlay(alignment: .leading) {
                            if cursorAlpha > 0.004 {
                                GeometryReader { proxy in
                                    let width = proxy.size.width
                                    let feather = min(22.0, max(12.0, width * 0.16))
                                    let maskRight = progress * (width + feather)
                                    let cursorX = min(width, max(0, maskRight - feather * 0.35))

                                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                                        .fill(SolidWindowPalette.actionFill(colorScheme))
                                        .frame(width: 2, height: 22)
                                        .opacity(cursorAlpha)
                                        .position(x: cursorX + 4, y: proxy.size.height * 0.5)
                                }
                                .allowsHitTesting(false)
                            }
                        }
                }
            } else {
                greetingText
            }
        }
        .background(WindowActivityObserver(isActive: $windowActive))
        .accessibilityLabel(greeting)
        .task(id: taskKey) {
            guard !reduceMotion, !greeting.isEmpty else {
                isAnimating = false
                return
            }
            animationStartDate = .now
            isAnimating = true
            do {
                try await Task.sleep(for: .seconds(totalDuration + 0.05))
                isAnimating = false
            } catch {
                return
            }
        }
    }

    private var greetingText: some View {
        Text(greeting)
            .textStyle(TextStyle(size: 24, weight: 500, mode: .default))
    }

    private func revealProgress(at elapsed: Double) -> Double {
        let raw = min(max((elapsed - revealStartDelay) / revealDuration, 0), 1)
        guard raw > 0 else { return 0 }
        guard raw < 1 else { return 1 }
        let easeOut = 1.0 - pow(1.0 - raw, 2.0)
        let smooth = raw * raw * (3.0 - 2.0 * raw)
        return 0.35 * smooth + 0.65 * easeOut
    }

    private func cursorOpacity(at elapsed: Double) -> Double {
        let revealEnd = revealStartDelay + revealDuration
        let fadeStart = revealEnd + blinkDuration
        if elapsed < 0.06 {
            return (elapsed / 0.06) * 0.92
        }
        if elapsed < revealEnd {
            return 0.92
        }
        if elapsed < fadeStart {
            let t = elapsed - revealEnd
            let wave = 0.5 + 0.5 * cos(t * .pi * 2.0 / 0.46)
            return 0.14 + 0.78 * wave
        }
        let fadeT = min(max((elapsed - fadeStart) / fadeOutDuration, 0), 1)
        let fadeStartAlpha = 0.14 + 0.78 * (0.5 + 0.5 * cos(blinkDuration * .pi * 2.0 / 0.46))
        return fadeStartAlpha * (1.0 - fadeT)
    }

    @ViewBuilder
    private func revealMask(progress: Double) -> some View {
        if progress <= 0.0001 {
            Color.clear
        } else if progress >= 0.9999 {
            Color.black
        } else {
            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                let feather = min(22.0, max(12.0, width * 0.16))
                let maskRight = progress * (width + feather)
                let maskLeft = maskRight - feather
                let leftAlpha = min(max(maskRight / feather, 0), 1)
                let rightAlpha = min(max((maskRight - width) / feather, 0), 1)
                let startLoc = min(max(maskLeft / width, 0), 1)
                let endLoc = min(max(maskRight / width, startLoc), 1)

                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(leftAlpha), location: 0),
                        .init(color: .black.opacity(leftAlpha), location: startLoc),
                        .init(color: .black.opacity(rightAlpha), location: endLoc),
                        .init(color: .black.opacity(rightAlpha), location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
        }
    }
}

/// Native image buttons share the composer's subdued glass surface.
struct AgentToolbarControls: NSViewRepresentable {
    var pinned: Bool
    var onPin: () -> Void
    var onClose: () -> Void
    var onHoverChanged: (Int, Bool) -> Void
    var onResetPointerState: () -> Void

    final class ToolbarStackView: NSStackView {
        var onMoveToWindow: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onMoveToWindow?(window)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> ToolbarStackView {
        let stack = ToolbarStackView()
        stack.orientation = .horizontal
        stack.spacing = 0
        stack.alignment = .centerY
        stack.detachesHiddenViews = false
        context.coordinator.stackView = stack
        stack.onMoveToWindow = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
        for index in 0..<2 {
            let button = GlassPointerButton(title: "", target: context.coordinator, action: #selector(Coordinator.activate(_:)))
            button.setButtonType(.momentaryPushIn)
            button.bezelStyle = .accessoryBarAction
            button.tag = index
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 48),
                button.heightAnchor.constraint(equalToConstant: AgentLayout.headerControlSize)
            ])
            stack.addArrangedSubview(button)
        }
        updateNSView(stack, context: context)
        return stack
    }

    func updateNSView(_ stack: ToolbarStackView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.attach(to: stack.window)
        let symbols = [pinned ? "pin.fill" : "pin", "power"]
        let titles = [pinned ? "取消置顶" : "置顶窗口", "关闭对话窗口"]
        for (index, view) in stack.arrangedSubviews.enumerated() {
            guard let button = view as? NSButton else { continue }
            let title = NSLocalizedString(titles[index], comment: "")
            (button as? GlassPointerButton)?.onHoverChanged = { [weak coordinator = context.coordinator] hovered in
                coordinator?.parent.onHoverChanged(index, hovered)
            }
            button.image = MingCute.image(symbols[index], size: 20)
            button.image?.accessibilityDescription = title
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.isEnabled = true
        }
    }

    @MainActor final class Coordinator: NSObject {
        var parent: AgentToolbarControls
        weak var stackView: NSStackView?
        init(_ parent: AgentToolbarControls) { self.parent = parent }

        func attach(to window: NSWindow?) {
            (window as? AgentWindow)?.registerToolbarPointerStateReset { [weak self] in
                self?.resetPointerState()
            }
        }

        func resetPointerState() {
            for view in stackView?.arrangedSubviews ?? [] {
                (view as? GlassPointerButton)?.resetPointerState()
            }
            parent.onResetPointerState()
        }

        @objc func activate(_ sender: NSButton) {
            if sender.tag == 0 { parent.onPin() }
            else if sender.tag == 1 { parent.onClose() }
        }
    }
}

struct AgentHeaderButtonStyle: ButtonStyle {
    let colorScheme: ColorScheme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14))
            .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
            .interactiveGlassSurface(in: Circle())
            .buttonPressScale(configuration.isPressed)
    }
}

/// Compact header glass pill button matching `AgentHeaderMenu` and `AgentToolbarControls`.
struct AgentHeaderOutputsTrigger: View {
    let count: Int
    let isPresented: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let title = NSLocalizedString("产出与来源", comment: "")
        Button(action: action) {
            HStack(spacing: 5) {
                Image(mingCute: "tray.full", size: 17)
                    .foregroundStyle(ThemeColor.kIcon.color(for: scheme))
                Text("\(count)")
                    .font(.system(size: 12.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(ThemeColor.kTextSubtle.color(for: scheme))
            }
            .padding(.horizontal, 11)
            .frame(height: AgentLayout.headerControlSize)
            .nativeGlassBackground(in: Capsule(), followsLiquidGlassSetting: true)
            .contentShape(Capsule())
            .glassHoverFeedback(in: Capsule(), illumination: !isPresented)
        }
        .buttonStyle(.pressless)
        .focusable(false)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier("agent-header-outputs")
    }
}

struct AgentIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let showsHover = isEnabled && hovering
        configuration.label
            .contentShape(Circle())
            .background {
                if showsHover {
                    Circle().fill(ThemeColor.kInteractionHover)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: showsHover)
            .onHover { hovering = $0 }
            .glassHoverFeedback(in: Circle(), illumination: false)
            .buttonPressScale(configuration.isPressed)
    }
}

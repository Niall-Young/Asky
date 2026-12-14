import AppKit
import SwiftUI
import Theme

/// Top-center virtual companion avatar in the AI chat window:
/// a solid-color circular upper-body portrait overlapped at its lower rim by a Liquid Glass "Asky" tag.
/// Clicking the badge reveals a compact Liquid Glass preset switcher for the four built-in companions.
struct AgentHeaderAvatar: View {
    @Binding var selection: AgentAvatar
    let brandColor: BrandColor
    @Binding var showingPicker: Bool
    @State private var badgeHovered = false
    @State private var monitor: Any?
    @State private var globalMonitor: Any?
    @State private var anchor = AvatarPickerAnchor()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pickerAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return showingPicker ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation
    }

    private var pickerTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .scale(scale: 0.90, anchor: .top).combined(with: .opacity),
            removal: .scale(scale: 0.94, anchor: .top).combined(with: .opacity)
        )
    }

    var body: some View {
        VStack(spacing: 8) {
            badgeButton
            if showingPicker {
                pickerCard
                    .transition(pickerTransition)
            }
        }
        .fixedSize()
        .background(AvatarPickerAnchorReader(anchor: anchor).allowsHitTesting(false))
        .animation(pickerAnimation, value: showingPicker)
        .onChange(of: showingPicker) { _, shown in
            if shown {
                startMonitoring()
            } else {
                stopMonitoring()
            }
        }
        .onDisappear {
            stopMonitoring()
            showingPicker = false
        }
    }

    private var badgeButton: some View {
        Button {
            setShowing(!showingPicker)
        } label: {
            VStack(spacing: -AgentLayout.avatarTagOverlap) {
                AgentAvatarPortrait(avatar: selection, size: AgentLayout.avatarDiameter)
                    .shadow(
                        color: Color.black.opacity(scheme == .dark ? 0.28 : 0.08),
                        radius: 8,
                        x: 0,
                        y: 3
                    )
                    .zIndex(0)

                Text("Asky")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(ThemeColor.kText.color(for: scheme))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(height: AgentLayout.avatarTagHeight)
                    .nativeGlassBackground(in: Capsule(), interactive: true)
                    .glassHoverFeedback(in: Capsule(), illumination: !showingPicker)
                    .shadow(
                        color: Color.black.opacity(scheme == .dark ? 0.30 : 0.10),
                        radius: 6,
                        x: 0,
                        y: 2
                    )
                    .zIndex(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .actionArrowCursor()
        .onHover { badgeHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(format: NSLocalizedString("虚拟形象：%@", comment: ""), selection.title))
        .accessibilityHint(NSLocalizedString("点击切换虚拟形象", comment: ""))
        .accessibilityIdentifier("agent-header-avatar-trigger")
        .help(NSLocalizedString("切换虚拟形象", comment: ""))
    }

    @ViewBuilder
    private var pickerCard: some View {
        let shape = RoundedRectangle(cornerRadius: AgentMenuLayout.cornerRadius, style: .continuous)
        HStack(spacing: 6) {
            ForEach(AgentAvatar.allCases) { avatar in
                AvatarPresetTile(
                    avatar: avatar,
                    selected: avatar == selection,
                    brandColor: brandColor,
                    portraitSize: 44
                ) {
                    selection = avatar
                    setShowing(false)
                }
            }
        }
        .padding(8)
        .nativeGlassBackground(in: shape)
        .shadow(
            color: Color.black.opacity(scheme == .dark ? 0.34 : 0.12),
            radius: 14,
            x: 0,
            y: 6
        )
        .actionArrowCursor()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent-header-avatar-picker")
    }

    private func setShowing(_ next: Bool) {
        guard showingPicker != next else { return }
        if reduceMotion {
            showingPicker = next
        } else {
            withAnimation(next ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation) {
                showingPicker = next
            }
        }
    }

    private func startMonitoring() {
        stopMonitoring()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
            let consumed = MainActor.assumeIsolated {
                if event.type == .keyDown {
                    guard let view = anchor.view, event.window === view.window else {
                        setShowing(false)
                        return false
                    }
                    if event.keyCode == 53 {
                        setShowing(false)
                        return true
                    }
                    return false
                }
                if let view = anchor.view, event.window === view.window,
                   view.bounds.contains(view.convert(event.locationInWindow, from: nil)) {
                    return false
                }
                let sameWindow = event.window != nil && event.window === anchor.view?.window
                setShowing(false)
                return sameWindow
            }
            return consumed ? nil : event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            Task { @MainActor in setShowing(false) }
        }
    }

    private func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        monitor = nil
        globalMonitor = nil
    }
}

/// Reusable 4-preset virtual avatar picker used inside Settings › Agent › 个性化.
struct AgentAvatarSettingsPicker: View {
    @Binding var selection: AgentAvatar
    let brandColor: BrandColor

    var body: some View {
        HStack(spacing: 10) {
            ForEach(AgentAvatar.allCases) { avatar in
                AvatarPresetTile(
                    avatar: avatar,
                    selected: avatar == selection,
                    brandColor: brandColor,
                    portraitSize: 42
                ) {
                    selection = avatar
                }
            }
        }
    }
}

private struct AvatarPresetTile: View {
    let avatar: AgentAvatar
    let selected: Bool
    let brandColor: BrandColor
    let portraitSize: CGFloat
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let ringColor = selected ? brandColor.color(for: scheme) : Color.clear
        Button(action: action) {
            VStack(spacing: 6) {
                AgentAvatarPortrait(avatar: avatar, size: portraitSize)
                    .padding(2.5)
                    .overlay {
                        Circle()
                            .strokeBorder(ringColor, lineWidth: 2)
                    }
                Text(avatar.title)
                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? ThemeColor.kText.color(for: scheme) : ThemeColor.kTextSubtle.color(for: scheme))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                hovered ? ThemeColor.kInteractionHover.color(for: scheme) : Color.clear,
                in: shape
            )
            .contentShape(shape)
        }
        .buttonStyle(.pressless)
        .onHover { hovered = $0 }
        .accessibilityLabel(avatar.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("agent-avatar-option-\(avatar.rawValue)")
    }
}

private final class AvatarPickerAnchor {
    weak var view: NSView?
}

private struct AvatarPickerAnchorReader: NSViewRepresentable {
    let anchor: AvatarPickerAnchor
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}

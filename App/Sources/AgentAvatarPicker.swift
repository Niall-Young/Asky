import AppKit
import SwiftUI
import Theme

/// Keep the chat mounted so opening the picker preserves the draft and transcript position.
struct AgentAvatarPickerPresentation: ViewModifier {
    @Binding var selection: AgentAvatarSelection
    @Binding var isPresented: Bool
    @State private var anchor = AppDialogWeakViewBox()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .disabled(isPresented)
            .allowsHitTesting(!isPresented)
            .accessibilityHidden(isPresented)
            .background(AppDialogViewReader(box: anchor).allowsHitTesting(false))
            .overlay {
                if isPresented {
                    ZStack {
                        Color.black.opacity(0.22)
                            .onTapGesture { isPresented = false }
                            .accessibilityHidden(true)
                        AgentAvatarPicker(selection: $selection, close: { isPresented = false })
                    }
                    .clipShape(RoundedRectangle(cornerRadius: AgentLayout.radius, style: .circular))
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isPresented)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
                if isPresented, let window = anchor.view?.window, event.object as? NSWindow === window {
                    isPresented = false
                }
            }
    }
}

struct AgentAvatarPicker: View {
    // Each quarter of the animation is a stable target, independent of the stored preset order.
    static let lineup: [AgentAvatar] = [.mutedVioletSprite, .chubbyAstronaut, .moonstoneBear, .warmCreamCat]
    static let sceneWidth: CGFloat = 472
    static let sceneHeight = sceneWidth * 360 / 840

    @Binding var selection: AgentAvatarSelection
    let close: () -> Void
    @State private var hovered: AgentAvatar?
    @FocusState private var focused: AgentAvatar?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            Text(NSLocalizedString("切换虚拟形象", comment: ""))
                .font(.system(size: 16, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .overlay(alignment: .trailing) {
                    Button(action: close) {
                        Image(mingCute: "xmark", size: 15)
                            .frame(width: 30, height: 30)
                            .contentShape(Circle())
                            .glassHoverFeedback(in: Circle())
                    }
                    .buttonStyle(.pressless)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(NSLocalizedString("关闭", comment: ""))
                }

            HStack(spacing: 0) {
                ForEach(Self.lineup) { preset in
                    choice(preset)
                }
            }
            .background(alignment: .top) {
                AvatarFriendsAnimation(scheme: scheme, animate: !reduceMotion)
                    .id(scheme)
                    .frame(width: Self.sceneWidth, height: Self.sceneHeight)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: Self.sceneWidth)
        .padding(.horizontal, AppDialogLayout.horizontalPadding)
        .padding(.top, 14)
        .padding(.bottom, 22)
        .foregroundStyle(ThemeColor.kText.color(for: scheme))
        .modifier(SettingsDialogBackground(cornerRadius: AppDialogLayout.cornerRadius))
        .contentShape(RoundedRectangle(cornerRadius: AppDialogLayout.cornerRadius))
        .onAppear { focused = selection.preset ?? Self.lineup.first }
        .onMoveCommand { direction in
            guard direction == .left || direction == .right,
                  let focused, let index = Self.lineup.firstIndex(of: focused) else { return }
            let next = index + (direction == .right ? 1 : -1)
            if Self.lineup.indices.contains(next) { self.focused = Self.lineup[next] }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent-header-avatar-picker")
    }

    private func choice(_ preset: AgentAvatar) -> some View {
        let selected = selection.preset == preset
        let accent = BrandTheme.shared.color.color(for: scheme)
        let hoverFill = hovered == preset ? ThemeColor.kInteractionHover.color(for: scheme) : .clear
        return Button {
            select(preset)
        } label: {
            VStack(spacing: 8) {
                Color.clear
                    .frame(height: Self.sceneHeight)
                HStack(spacing: 4) {
                    if selected {
                        Image(mingCute: "checkmark", size: 13)
                    }
                    Text(preset.title)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(selected ? accent : ThemeColor.kText.color(for: scheme))
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background {
                    Capsule().fill(selected ? accent.opacity(0.14) : hoverFill)
                }
                .overlay {
                    if focused == preset && !selected {
                        Capsule().strokeBorder(accent, lineWidth: 1.5)
                    }
                }
            }
            .frame(width: Self.sceneWidth / CGFloat(Self.lineup.count))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .focused($focused, equals: preset)
        .focusEffectDisabled()
        .onKeyPress(.return) { select(preset); return .handled }
        .onHover { inside in
            if inside { hovered = preset }
            else if hovered == preset { hovered = nil }
        }
        .accessibilityLabel(preset.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("agent-avatar-\(preset.rawValue)")
    }

    func select(_ preset: AgentAvatar) {
        if selection.preset != preset {
            selection.select(preset)
        }
        close()
    }
}

/// Let AppKit advance the GIF without invalidating the SwiftUI chat on each frame.
struct AvatarFriendsAnimation: NSViewRepresentable {
    let scheme: ColorScheme
    let animate: Bool

    static func assetName(for scheme: ColorScheme) -> String {
        scheme == .dark ? "AgentAvatarFriendsDark" : "AgentAvatarFriends"
    }

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = animate
        if let data = NSDataAsset(name: Self.assetName(for: scheme))?.data {
            view.image = NSImage(data: data)
        }
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSImageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        view.animates = animate
    }

    static func dismantleNSView(_ view: NSImageView, coordinator: ()) {
        view.animates = false
        view.image = nil
    }
}

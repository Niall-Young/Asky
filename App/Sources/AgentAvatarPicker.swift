import AppKit
import AVFoundation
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
    static let sceneWidth: CGFloat = 352
    static let sceneHeight = sceneWidth / 3
    static let portraitSize: CGFloat = 44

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
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(GlassCircleButtonStyle())
                    .environment(\.matchesActiveGlassAppearance, true)
                    .background {
                        Circle()
                            .fill(SolidWindowPalette.settingsDialogBackground(scheme))
                            .shadow(color: .black.opacity(0.15), radius: 5, y: 2)
                    }
                    .overlay {
                        Circle()
                            .strokeBorder(SolidWindowPalette.windowBorder(scheme), lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(NSLocalizedString("关闭", comment: ""))
                }

            HStack(spacing: 0) {
                ForEach(Self.lineup) { preset in
                    choice(preset)
                }
            }
            .background(alignment: .top) {
                AvatarFriendsAnimation(animate: !reduceMotion)
                    .frame(width: Self.sceneWidth, height: Self.sceneHeight)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .padding(.top, 12)
        }
        .frame(width: Self.sceneWidth)
        .padding(.horizontal, AppDialogLayout.horizontalPadding)
        .padding(.top, 14)
        .padding(.bottom, 18)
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
        let accent = SolidWindowPalette.actionFill(scheme)
        let highlight = hovered == preset || focused == preset
        return Button {
            select(preset)
        } label: {
            VStack(spacing: 12) {
                Color.clear.frame(height: Self.sceneHeight)
                AgentAvatarPortrait(
                    avatar: AgentAvatarSelection(rawValue: preset.rawValue, custom: nil),
                    size: Self.portraitSize
                )
                .padding(4)
                .overlay {
                    Circle().strokeBorder(
                        selected ? accent : accent.opacity(highlight ? 0.45 : 0),
                        lineWidth: selected ? 2 : 1.5
                    )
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
        .help(preset.title)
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

/// The silent movie has an alpha channel so it can play over either dialog background.
struct AvatarFriendsAnimation: NSViewRepresentable {
    let animate: Bool

    func makeNSView(context: Context) -> AvatarFriendsView {
        AvatarFriendsView(frame: .zero)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AvatarFriendsView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateNSView(_ view: AvatarFriendsView, context: Context) {
        view.setPlaybackEnabled(animate)
    }

    static func dismantleNSView(_ view: AvatarFriendsView, coordinator: ()) {
        view.setPlaybackEnabled(false)
    }
}

final class AvatarFriendsView: NSImageView {
    private let poster = NSImage(named: "AgentAvatarFriends")
    private let video = AVPlayerLayer()
    private var ready: NSKeyValueObservation?
    private(set) var looper: AVPlayerLooper?

    override init(frame: NSRect) {
        super.init(frame: frame)
        imageScaling = .scaleProportionallyUpOrDown
        image = poster
        wantsLayer = true
        video.frame = bounds
        video.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(video)
    }

    required init?(coder: NSCoder) { nil }

    func setPlaybackEnabled(_ enabled: Bool) {
        guard enabled != (looper != nil) else { return }
        guard enabled else {
            ready = nil
            video.player?.pause()
            looper?.disableLooping()
            looper = nil
            video.player = nil
            image = poster
            return
        }

        guard let url = Bundle.main.url(forResource: "AgentAvatarFriends", withExtension: "mov") else { return }
        let player = AVQueuePlayer()
        player.isMuted = true
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        video.player = player
        // Keep the first frame visible while the hardware decoder starts.
        ready = video.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, looper != nil else { return }
                image = video.isReadyForDisplay ? nil : poster
            }
        }
        player.play()
    }
}

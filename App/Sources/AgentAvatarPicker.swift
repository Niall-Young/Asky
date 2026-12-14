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
                    AgentAvatarPicker(draft: selection, chooseFile: chooseFile) { result in
                        if let result { selection = result }
                        isPresented = false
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

    private func chooseFile(_ completion: @escaping (URL) -> Void) {
        guard let window = anchor.view?.window, window.attachedSheet == nil else { return }
        let dialog = NSOpenPanel()
        dialog.allowedContentTypes = [.png]
        dialog.message = NSLocalizedString("透明背景 PNG，宽高各 128–2048 像素，最大 5 MB", comment: "")
        dialog.beginSheetModal(for: window) { response in
            if response == .OK, let url = dialog.url { completion(url) }
        }
    }
}

/// Stable identities let each portrait travel between slots, including across the wrap boundary.
struct AvatarCarouselItem: Identifiable {
    let offset: Int
    let avatar: AgentAvatarSelection
    var id: String { avatar.rawValue }

    static func visible(around selection: AgentAvatarSelection) -> [Self] {
        (-1...1).map { offset in
            var avatar = selection
            avatar.step(offset)
            return Self(offset: offset, avatar: avatar)
        }
    }
}

struct AgentAvatarPicker: View {
    @State var draft: AgentAvatarSelection
    let chooseFile: (@escaping (URL) -> Void) -> Void
    let finish: (AgentAvatarSelection?) -> Void

    @GestureState private var drag: CGFloat = 0
    @FocusState private var focused: Bool
    @State private var importing = false
    @State private var error: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var brand: BrandColor { BrandTheme.shared.color }
    private var ink: Color { ThemeColor.kText.color(for: scheme) }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let diameter = min(size.width * 0.32, size.height * 0.28)
            let previewHeight = size.height * 0.36
            ZStack {
                backdrop
                    .contentShape(Rectangle())
                    .onTapGesture { finish(nil) }

                VStack(spacing: 0) {
                    carousel(diameter: diameter, width: size.width)
                    pageIndicator.padding(.top, 20)
                    actions.padding(.top, 22)
                    Color.clear.frame(height: size.height * 0.075)
                        .overlay {
                            if let error {
                                Text(error)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(ThemeColor.kTextNegative.color(for: scheme))
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 20)
                            }
                        }
                    AvatarWindowPreview(selection: draft)
                        .frame(width: size.width * 0.8, height: previewHeight)
                }
                .padding(.top, 52)

                iconButton("xmark", label: NSLocalizedString("取消", comment: "")) { finish(nil) }
                    .keyboardShortcut(.cancelAction)
                    .padding(AgentLayout.headerControlInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
            .frame(width: size.width, height: size.height)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .foregroundStyle(ink)
        .accessibilityIdentifier("agent-header-avatar-picker")
    }

    private var backdrop: some View {
        let base = SolidWindowPalette.windowBackground(scheme)
        let tint = draft.backdropColor(for: scheme)
        return ZStack {
            if !reduceTransparency {
                Rectangle().fill(.regularMaterial)
            }
            LinearGradient(colors: [base.opacity(reduceTransparency ? 1 : 0.32),
                                     base.opacity(reduceTransparency ? 1 : 0.68),
                                     base.opacity(reduceTransparency ? 1 : 0.9)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [tint.opacity(scheme == .light ? 0.72 : 0.56), tint.opacity(0)],
                           center: UnitPoint(x: 0.5, y: 0.23), startRadius: 92, endRadius: 480)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: draft.rawValue)
    }

    private func carousel(diameter: CGFloat, width: CGFloat) -> some View {
        let stride = width * 0.28
        let progress = reduceMotion ? 0 : max(-1, min(1, drag / stride))
        return ZStack {
            ForEach(AvatarCarouselItem.visible(around: draft)) { item in
                let position = CGFloat(item.offset) + progress
                let distance = min(1, abs(position))
                Button { if item.offset != 0 { step(item.offset) } } label: {
                    AgentAvatarPortrait(avatar: item.avatar, size: diameter)
                        .contentShape(Circle())
                }
                .buttonStyle(.pressless)
                .focusable(false)
                .shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.12), radius: 12, y: 6)
                .scaleEffect(1 - 0.48 * distance)
                .opacity(1 - 0.52 * distance)
                .offset(x: stride * position)
                .zIndex(1 - distance)
                .transition(.opacity)
                .accessibilityLabel(item.avatar.title)
                .accessibilityAddTraits(item.offset == 0 ? .isSelected : [])
                .accessibilityIdentifier("agent-avatar-slide-\(item.id)")
            }
        }
        .animation(reduceMotion || drag != 0 ? nil : .spring(response: 0.36, dampingFraction: 0.88), value: drag)
        .frame(width: width - 128, height: diameter)
        .contentShape(Rectangle())
        .highPriorityGesture(
            DragGesture(minimumDistance: 8)
                .updating($drag) { value, state, _ in
                    state = value.translation.width
                }
                .onEnded { value in
                    let delta = value.translation.width
                    guard abs(delta) > 32, abs(delta) > abs(value.translation.height) else { return }
                    step(delta < 0 ? 1 : -1)
                }
        )
        .frame(width: width)
        .overlay {
            HStack {
                iconButton("chevron.left", label: NSLocalizedString("上一个形象", comment: "")) { step(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Spacer()
                iconButton("chevron.right", label: NSLocalizedString("下一个形象", comment: "")) { step(1) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
            }
            .frame(width: width - 2 * AgentLayout.headerControlInset)
        }
        .disabled(importing)
    }

    private var pageIndicator: some View {
        HStack(spacing: 7) {
            ForEach(0..<draft.count, id: \.self) { index in
                Circle().fill(ink.opacity(index == draft.index ? 0.85 : 0.2))
                    .frame(width: 6, height: 6)
            }
        }
        .accessibilityHidden(true)
    }

    private var actions: some View {
        HStack(spacing: 12) {
            Button {
                chooseFile { url in
                    error = nil
                    importing = true
                    Task {
                        defer { importing = false }
                        do {
                            let image = try await Task.detached(priority: .userInitiated) {
                                try AgentAvatarImage.load(from: url)
                            }.value
                            draft.selectCustom(image)
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    if importing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(mingCute: "photo", size: 18)
                    }
                    Text(NSLocalizedString("上传图片", comment: ""))
                }
                .padding(.horizontal, 18)
                .frame(height: 40)
                .nativeGlassBackground(in: Capsule())
                .glassHoverFeedback(in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.pressless)
            .accessibilityIdentifier("agent-avatar-upload")
            if draft.preset == nil {
                iconButton("trash", label: NSLocalizedString("移除自定义形象", comment: "")) {
                    error = nil
                    draft.removeCustom()
                }
            }
            Button { finish(draft) } label: {
                Text(NSLocalizedString("完成", comment: ""))
                    .foregroundStyle(brand.foreground(for: scheme))
                    .padding(.horizontal, 22)
                    .frame(minWidth: 84, minHeight: 40)
                    .background(brand.color(for: scheme), in: Capsule())
                    .glassHoverFeedback(in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.pressless)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("agent-avatar-done")
        }
        .font(.system(size: 14, weight: .medium))
        .disabled(importing)
    }

    private func iconButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(mingCute: icon, size: 20).frame(width: 40, height: 40)
        }
        .buttonStyle(GlassCircleButtonStyle())
        .accessibilityLabel(label)
        .help(label)
    }

    private func step(_ delta: Int) {
        error = nil
        withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.88)) { draft.step(delta) }
    }
}

/// Keep the chat header at actual size. A preview never instantiates an editor or reads the transcript.
private struct AvatarWindowPreview: View {
    let selection: AgentAvatarSelection
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AgentLayout.radius, style: .circular)
        ZStack(alignment: .top) {
            shape.fill(SolidWindowPalette.windowBackground(scheme))
                .shadow(color: .black.opacity(scheme == .dark ? 0.32 : 0.12), radius: 24, y: 12)
            EmptyComposerDitherBackdrop(composerHeight: AgentLayout.singleLineComposerOuterHeight)
            HStack(spacing: 0) {
                Image(mingCute: "line.2.horizontal", size: 20)
                    .frame(width: AgentLayout.headerControlSize, height: AgentLayout.headerControlSize)
                    .nativeGlassBackground(in: Circle())
                Spacer()
                HStack(spacing: 0) {
                    Image(mingCute: "pin", size: 20).frame(width: 48)
                    Image(mingCute: "power", size: 20).frame(width: 48)
                }
                .frame(height: AgentLayout.headerControlSize)
                .nativeGlassBackground(in: Capsule())
            }
            .foregroundStyle(ThemeColor.kIcon.color(for: scheme))
            .padding(AgentLayout.headerControlInset)
            AgentAvatarBadge(selection: selection)
                .padding(.top, AgentLayout.avatarTopInset)
            Text(NSLocalizedString("你说，我在听", comment: ""))
                .textStyle(TextStyle(size: 24, weight: 500, mode: .default))
                .frame(maxHeight: .infinity)
                .padding(.top, AgentLayout.headerHeight)
        }
        .overlay { shape.strokeBorder(SolidWindowPalette.windowBorder(scheme), lineWidth: 1) }
        .mask {
            LinearGradient(stops: [.init(color: .black, location: 0.48),
                                   .init(color: .black.opacity(0.65), location: 0.68),
                                   .init(color: .clear, location: 0.94)],
                           startPoint: .top, endPoint: .bottom)
                .padding(.horizontal, -88)
                .padding(.top, -80)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

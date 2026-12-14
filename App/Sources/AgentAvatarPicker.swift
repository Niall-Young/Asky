import SwiftUI
import Theme

struct AgentAvatarPicker: View {
    @State var draft: AgentAvatarSelection
    let chooseFile: (@escaping (URL) -> Void) -> Void
    let finish: (AgentAvatarSelection?) -> Void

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
            let diameter = min(320, size.height * 0.32, size.width * 0.5)
            let previewHeight = min(WindowMetrics.agentInitialSize.height / 2, size.height * 0.39)
            ZStack {
                backdrop
                    .contentShape(Rectangle())
                    .onTapGesture { finish(nil) }

                VStack(spacing: 0) {
                    carousel(diameter: diameter)
                    pageIndicator.padding(.top, 14)
                    actions.padding(.top, 24)
                    Color.clear.frame(height: min(72, size.height * 0.08))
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
                        .frame(width: min(WindowMetrics.agentWidth, size.width - 48), height: previewHeight)
                }
                .padding(.top, min(52, size.height * 0.06))

                iconButton("xmark", label: NSLocalizedString("取消", comment: "")) { finish(nil) }
                    .keyboardShortcut(.cancelAction)
                    .padding(.trailing, 32)
                    .padding(.top, 48)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
            .frame(width: size.width, height: size.height)
        }
        .ignoresSafeArea()
        .foregroundStyle(ink)
        .accessibilityIdentifier("agent-header-avatar-picker")
    }

    private var backdrop: some View {
        let base = SolidWindowPalette.windowBackground(scheme)
        let tint = draft.backdropColor(for: scheme)
        return ZStack {
            if !reduceTransparency {
                LegacyBackdropBlur(scheme: scheme).allowsHitTesting(false)
            }
            LinearGradient(colors: [base.opacity(reduceTransparency ? 1 : 0.32),
                                     base.opacity(reduceTransparency ? 1 : 0.68),
                                     base.opacity(reduceTransparency ? 1 : 0.9)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [tint.opacity(0.56), tint.opacity(0)], center: UnitPoint(x: 0.5, y: 0.3),
                           startRadius: 20, endRadius: 480)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: draft.rawValue)
    }

    private func carousel(diameter: CGFloat) -> some View {
        HStack(spacing: min(56, diameter * 0.17)) {
            iconButton("chevron.left", label: NSLocalizedString("上一个形象", comment: "")) { step(-1) }
                .keyboardShortcut(.leftArrow, modifiers: [])
            ZStack {
                draft.artwork
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .mask {
                        if draft.preset == nil {
                            Color.black
                        } else {
                            LinearGradient(colors: [.black, .clear],
                                           startPoint: UnitPoint(x: 0.5, y: 0.86), endPoint: .bottom)
                        }
                    }
                    .id(draft.rawValue)
                    .transition(.opacity)
            }
            .frame(width: diameter, height: diameter)
            .shadow(color: .black.opacity(scheme == .dark ? 0.32 : 0.13), radius: 20, y: 14)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(draft.title)
            .accessibilityValue("\(draft.index + 1) / \(draft.count)")
            iconButton("chevron.right", label: NSLocalizedString("下一个形象", comment: "")) { step(1) }
                .keyboardShortcut(.rightArrow, modifiers: [])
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
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { draft.step(delta) }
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

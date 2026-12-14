import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import Theme

/// Keep the chat mounted so opening the picker preserves the draft and transcript position.
struct AgentAvatarPickerPresentation: ViewModifier {
    @Binding var selection: AgentAvatarSelection
    @Binding var isPresented: Bool
    @State private var anchor = AppDialogWeakViewBox()
    @State private var prepared = false
    @State private var blurredChat: CGImage?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .disabled(isPresented)
            .allowsHitTesting(!isPresented)
            .accessibilityHidden(isPresented)
            .background(AppDialogViewReader(box: anchor).allowsHitTesting(false))
            .overlay {
                if isPresented && prepared {
                    AgentAvatarPicker(selection: $selection, chooseFile: chooseFile,
                                      close: { isPresented = false }, blurredChat: blurredChat)
                    .clipShape(RoundedRectangle(cornerRadius: AgentLayout.radius, style: .circular))
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isPresented && prepared)
            .task(id: isPresented) {
                guard isPresented else {
                    prepared = false
                    blurredChat = nil
                    return
                }
                // Let AppKit finish layout before sampling the chat, with the picker still unmounted.
                await Task.yield()
                guard !Task.isCancelled else { return }
                let snapshot = reduceTransparency ? nil : snapshotChat()
                prepared = true
                guard let snapshot else { return }
                let image = await Task.detached(priority: .userInitiated) {
                    AvatarChatBlur.render(snapshot)
                }.value
                guard !Task.isCancelled else { return }
                blurredChat = image
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
                if isPresented, let window = anchor.view?.window, event.object as? NSWindow === window {
                    isPresented = false
                }
            }
    }

    private func snapshotChat() -> CGImage? {
        guard let view = anchor.view, let content = view.window?.contentView else { return nil }
        let rect = view.convert(view.bounds, to: content).intersection(content.bounds)
        guard !rect.isEmpty, let bitmap = content.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        content.cacheDisplay(in: rect, to: bitmap)
        return bitmap.cgImage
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

/// Render once per presentation at point resolution. The chat can contain native text views,
/// so a SwiftUI-only layer effect would miss parts of the transcript.
enum AvatarChatBlur {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func render(_ snapshot: CGImage) -> CGImage? {
        let scale = min(1, WindowMetrics.agentWidth / CGFloat(snapshot.width))
        let input = CIImage(cgImage: snapshot).transformed(by: .init(scaleX: scale, y: scale))
        let extent = input.extent
        // Core Image coordinates start at the bottom. Keep the composer softly visible there.
        let gradient = CIFilter.smoothLinearGradient()
        gradient.point0 = CGPoint(x: 0, y: extent.height * 0.04)
        gradient.point1 = CGPoint(x: 0, y: extent.height * 0.91)
        gradient.color0 = CIColor(red: 0.38, green: 0.38, blue: 0.38)
        gradient.color1 = .white
        let blur = CIFilter.maskedVariableBlur()
        blur.inputImage = input.clampedToExtent()
        blur.mask = gradient.outputImage
        blur.radius = 21
        guard let output = blur.outputImage else { return nil }
        return context.createCGImage(output, from: extent)
    }
}

/// The final slot is an action. It can be centered without changing the saved portrait.
struct AvatarCarouselItem: Identifiable {
    let offset: Int
    let avatar: AgentAvatarSelection?
    var id: String { avatar?.rawValue ?? "upload" }

    static func visible(around selection: AgentAvatarSelection, showingUpload: Bool) -> [Self] {
        let center = showingUpload ? selection.count : selection.index
        return (-1...1).compactMap { offset in
            let index = center + offset
            guard (0...selection.count).contains(index) else { return nil }
            if index == selection.count { return Self(offset: offset, avatar: nil) }
            var avatar = selection
            avatar.step(index - selection.index)
            return Self(offset: offset, avatar: avatar)
        }
    }
}

struct AgentAvatarPicker: View {
    @Binding var selection: AgentAvatarSelection
    let chooseFile: (@escaping (URL) -> Void) -> Void
    let close: () -> Void
    var blurredChat: CGImage? = nil
    @State var showingUpload = false

    @GestureState private var drag: CGFloat = 0
    @FocusState private var focused: Bool
    @State private var importURL: URL?
    @State private var error: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var currentIndex: Int { showingUpload ? selection.count : selection.index }
    private var items: [AvatarCarouselItem] {
        AvatarCarouselItem.visible(around: selection, showingUpload: showingUpload)
    }
    private var ink: Color { ThemeColor.kText.color(for: scheme) }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let diameter = min(size.width * 0.32, size.height * 0.28)
            let previewHeight = size.height * 0.41
            ZStack {
                backdrop
                    .contentShape(Rectangle())
                    .onTapGesture(perform: close)

                VStack(spacing: 0) {
                    carousel(diameter: diameter, width: size.width)
                    pageIndicator.padding(.top, 20)
                    Color.clear.frame(height: size.height * 0.10)
                        .overlay {
                            if let error {
                                Text(error)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(ThemeColor.kTextNegative.color(for: scheme))
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 20)
                            }
                        }
                    AvatarWindowPreview(selection: selection)
                        .frame(width: size.width * 0.8, height: previewHeight)
                }
                .padding(.top, 52)

                iconButton("xmark", label: NSLocalizedString("关闭", comment: ""), action: close)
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
        .onKeyPress(.return) {
            guard showingUpload, importURL == nil else { return .ignored }
            requestUpload()
            return .handled
        }
        .task(id: importURL) {
            guard let url = importURL else { return }
            do {
                let image = try await Task.detached(priority: .userInitiated) {
                    try AgentAvatarImage.load(from: url)
                }.value
                guard !Task.isCancelled else { return }
                withAnimation(slideAnimation) {
                    selection.selectCustom(image)
                    showingUpload = false
                }
            } catch {
                self.error = error.localizedDescription
            }
            importURL = nil
        }
        .foregroundStyle(ink)
        .accessibilityIdentifier("agent-header-avatar-picker")
    }

    private var backdrop: some View {
        let base = SolidWindowPalette.windowBackground(scheme)
        let tint = BrandTheme.shared.color.color(for: scheme)
        let dark = scheme == .dark
        return ZStack {
            if reduceTransparency {
                base
            } else {
                if let blurredChat {
                    Image(decorative: blurredChat, scale: 1)
                        .resizable()
                        .transition(.opacity)
                } else {
                    Rectangle().fill(.ultraThinMaterial)
                }
                LinearGradient(stops: [
                    .init(color: base.opacity(0.38), location: 0),
                    .init(color: base.opacity(0.24), location: 0.42),
                    .init(color: base.opacity(0.12), location: 1)
                ], startPoint: .top, endPoint: .bottom)
                EllipticalGradient(colors: [tint.opacity(dark ? 0.22 : 0.13), .clear],
                                   center: UnitPoint(x: 0.5, y: 0.25), endRadiusFraction: 0.58)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: blurredChat != nil)
    }

    private func carousel(diameter: CGFloat, width: CGFloat) -> some View {
        let stride = width * 0.28
        let progress = reduceMotion ? 0 : max(showingUpload ? 0 : -1, min(currentIndex == 0 ? 0 : 1, drag / stride))
        return ZStack {
            ForEach(items) { item in
                let position = CGFloat(item.offset) + progress
                let distance = min(1, abs(position))
                slide(item, diameter: diameter)
                .shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.12), radius: 12, y: 6)
                .scaleEffect(1 - 0.48 * distance)
                .offset(x: stride * position)
                .zIndex(1 - distance)
                .transition(.opacity)
            }
        }
        .animation(drag == 0 ? slideAnimation : nil, value: drag)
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
                if currentIndex > 0 {
                    iconButton("chevron.left", label: NSLocalizedString("上一个形象", comment: "")) { step(-1) }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                }
                Spacer()
                if !showingUpload {
                    iconButton("chevron.right", label: NSLocalizedString("下一个形象", comment: "")) { step(1) }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                }
            }
            .frame(width: width - 2 * AgentLayout.headerControlInset)
        }
        .disabled(importURL != nil)
    }

    private var pageIndicator: some View {
        HStack(spacing: 7) {
            ForEach(0...selection.count, id: \.self) { index in
                Circle().fill(ink.opacity(index == currentIndex ? 0.85 : 0.2))
                    .frame(width: 6, height: 6)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func slide(_ item: AvatarCarouselItem, diameter: CGFloat) -> some View {
        if let avatar = item.avatar {
            Button { step(item.offset) } label: {
                AgentAvatarPortrait(avatar: avatar, size: diameter)
                    .contentShape(Circle())
            }
            .buttonStyle(.pressless)
            .focusable(false)
            .accessibilityLabel(avatar.title)
            .accessibilityAddTraits(item.offset == 0 ? .isSelected : [])
            .accessibilityIdentifier("agent-avatar-slide-\(item.id)")
            .overlay(alignment: .bottomTrailing) {
                if item.offset == 0, avatar.preset == nil {
                    iconButton("trash", label: NSLocalizedString("移除自定义形象", comment: "")) {
                        error = nil
                        withAnimation(slideAnimation) { selection.removeCustom() }
                    }
                }
            }
        } else {
            Button(action: requestUpload) {
                Circle()
                    .fill(SolidWindowPalette.windowBackground(scheme))
                    .overlay {
                        Circle().strokeBorder(ink.opacity(0.28), style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                        if importURL == nil {
                            Image(mingCute: "plus", size: diameter * 0.32)
                                .foregroundStyle(ink.opacity(0.65))
                        } else {
                            ProgressView()
                        }
                    }
                    .frame(width: diameter, height: diameter)
                    .glassHoverFeedback(in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.pressless)
            .accessibilityLabel(NSLocalizedString("上传图片", comment: ""))
            .accessibilityIdentifier("agent-avatar-upload")
        }
    }

    private func requestUpload() {
        error = nil
        chooseFile { url in importURL = url }
    }

    private func iconButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(mingCute: icon, size: 20).frame(width: 40, height: 40)
        }
        .buttonStyle(GlassCircleButtonStyle())
        .accessibilityLabel(label)
        .help(label)
    }

    private var slideAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.88)
    }

    private func step(_ delta: Int) {
        guard delta != 0, let target = items.first(where: { $0.offset == delta }) else { return }
        error = nil
        withAnimation(slideAnimation) {
            showingUpload = target.avatar == nil
            if let avatar = target.avatar, avatar != selection { selection = avatar }
        }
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

import AppKit
import SwiftUI
import Theme

/// Keep the chat mounted so opening the picker preserves the draft and transcript position.
struct AgentAvatarPickerPresentation: ViewModifier {
    @Binding var selection: AgentAvatarSelection
    @Binding var isPresented: Bool
    let library: AgentAvatarLibrary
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
                        AgentAvatarPicker(selection: $selection, library: library, close: { isPresented = false })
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
    static let lineup: [AgentAvatar] = [.mutedVioletSprite, .chubbyAstronaut, .moonstoneBear, .warmCreamCat]
    static let width: CGFloat = 360
    static let portraitSize: CGFloat = 52
    static let rowHeight = portraitSize + 8
    static let rowSpacing: CGFloat = 12

    @Binding var selection: AgentAvatarSelection
    let library: AgentAvatarLibrary
    let close: () -> Void
    @State private var uploads: [String] = []
    @State private var importing = false
    @State private var sourceURL: URL?
    @State private var source: CGImage?
    @State private var errorMessage: String?
    @State private var hovered: String?
    @FocusState private var focused: String?
    @Environment(\.colorScheme) private var scheme

    private var ids: [String] { Self.lineup.map(\.rawValue) + uploads }
    private var selectedID: String { selection.preset?.rawValue ?? selection.custom?.id ?? "" }

    var body: some View {
        Group {
            if let source {
                AgentAvatarCropper(image: source, cancel: { self.source = nil }, save: add)
            } else {
                VStack(spacing: 0) {
                    groupPortrait
                    gallery
                        .padding(.top, 6)
                        .padding(.bottom, 18)
                    Button { importing = true } label: {
                        HStack(spacing: 6) {
                            Image(mingCute: "plus", size: 16)
                            Text(NSLocalizedString("添加伙伴", comment: ""))
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background(BrandColor.blue.color(for: .light),
                                    in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressless)
                    .disabled(sourceURL != nil)
                    .accessibilityIdentifier("agent-avatar-add")
                    .padding(.horizontal, AppDialogLayout.horizontalPadding)
                    .padding(.bottom, AppDialogLayout.bottomPadding)
                }
                .overlay(alignment: .topTrailing) {
                    Button(action: close) {
                        Image(mingCute: "xmark", size: 15)
                            .frame(width: 32, height: 32)
                            .nativeGlassBackground(in: Circle(), clear: true, matchesActiveAppearance: true)
                            .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.pressless)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(NSLocalizedString("关闭", comment: ""))
                    .padding(14)
                }
            }
        }
        .frame(width: Self.width)
        .foregroundStyle(ThemeColor.kText.color(for: scheme))
        .clipShape(RoundedRectangle(cornerRadius: AppDialogLayout.cornerRadius, style: .continuous))
        .modifier(SettingsDialogBackground(cornerRadius: AppDialogLayout.cornerRadius))
        .contentShape(RoundedRectangle(cornerRadius: AppDialogLayout.cornerRadius))
        .onAppear { uploads = library.ids(including: selection.custom) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.png]) { result in
            do { sourceURL = try result.get() } catch { errorMessage = error.localizedDescription }
        }
        .task(id: sourceURL) {
            guard let sourceURL else { return }
            let result = await Task.detached(priority: .userInitiated) {
                try AgentAvatarImage.source(at: sourceURL)
            }.result
            guard !Task.isCancelled else { return }
            self.sourceURL = nil
            do { source = try result.get() } catch { errorMessage = error.localizedDescription }
        }
        .alert(errorMessage ?? "", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button(NSLocalizedString("确定", comment: "")) { errorMessage = nil } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(NSLocalizedString("Asky 的伙伴", comment: ""))
        .accessibilityIdentifier("agent-header-avatar-picker")
    }

    private var groupPortrait: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(
                colors: [.blue.opacity(0.21), scheme == .dark ? .purple.opacity(0.22) : .orange.opacity(0.1)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            figure(.chubbyAstronaut, size: 182, x: 137, y: 109, angle: -7)
            figure(.moonstoneBear, size: 160, x: 226, y: 111, angle: 8)
            figure(.mutedVioletSprite, size: 172, x: 77, y: 147, angle: -24)
            figure(.warmCreamCat, size: 160, x: 284, y: 145, angle: 24)
        }
        .frame(width: Self.width, height: 190)
        .mask(LinearGradient(stops: [
            .init(color: .black, location: 0.64), .init(color: .clear, location: 1)
        ], startPoint: .top, endPoint: .bottom))
        .accessibilityHidden(true)
        .overlay {
            HStack(spacing: 0) {
                ForEach(Self.lineup) { preset in
                    Button { select(preset) } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.pressless)
                    .focusable(false)
                    .accessibilityHidden(true)
                }
            }
        }
    }

    private func figure(_ preset: AgentAvatar, size: CGFloat, x: CGFloat, y: CGFloat, angle: Double) -> some View {
        Image(decorative: preset.assetName)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .rotationEffect(.degrees(angle))
            .position(x: x, y: y)
    }

    static func galleryHeight(count: Int) -> CGFloat {
        let rows = min(3, (count + 3) / 4)
        return CGFloat(rows) * rowHeight + CGFloat(max(0, rows - 1)) * rowSpacing
    }

    private var gallery: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 4),
                          spacing: Self.rowSpacing) {
                    ForEach(Self.lineup) { preset in
                        choice(.init(rawValue: preset.rawValue, custom: nil), id: preset.rawValue, label: preset.title)
                            .id(preset.rawValue)
                    }
                    ForEach(uploads, id: \.self) { id in
                        UploadedPortrait(id: id, library: library, current: selection.custom) { image in
                            let label = String(format: NSLocalizedString("自定义伙伴 %d", comment: ""),
                                               (uploads.firstIndex(of: id) ?? 0) + 1)
                            choice(.init(rawValue: AgentAvatarSelection.customID, custom: image), id: id, label: label)
                        }
                        .id(id)
                    }
                }
                .padding(.horizontal, AppDialogLayout.horizontalPadding)
            }
            .frame(height: Self.galleryHeight(count: ids.count))
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: ids, initial: true) { _, _ in
                focused = selectedID
                proxy.scrollTo(selectedID, anchor: .center)
            }
            .onMoveCommand { direction in
                guard let index = ids.firstIndex(of: focused ?? selectedID) else { return }
                let step: Int
                switch direction {
                case .left: step = -1
                case .right: step = 1
                case .up: step = -4
                case .down: step = 4
                default: return
                }
                guard ids.indices.contains(index + step) else { return }
                let next = ids[index + step]
                proxy.scrollTo(next)
                focused = next
            }
        }
    }

    private func choice(_ avatar: AgentAvatarSelection, id: String, label: String) -> some View {
        let selected = id == selectedID
        let highlight = hovered == id || focused == id
        let activate = {
            if let preset = avatar.preset {
                select(preset)
            } else if let image = avatar.custom {
                do {
                    try use(image)
                    close()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
        return Button(action: activate) {
            AgentAvatarPortrait(avatar: avatar, size: Self.portraitSize)
                .padding(4)
                .overlay {
                    Circle().strokeBorder(
                        SolidWindowPalette.actionFill(scheme).opacity(selected ? 1 : highlight ? 0.35 : 0),
                        lineWidth: selected ? 2 : 1.5
                    )
                }
                .contentShape(Circle())
        }
        .buttonStyle(.pressless)
        .focused($focused, equals: id)
        .focusEffectDisabled()
        .onKeyPress(.return) { activate(); return .handled }
        .onHover { inside in hovered = inside ? id : nil }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("agent-avatar-\(id)")
    }

    func select(_ preset: AgentAvatar) {
        if selection.preset != preset { selection.select(preset) }
        close()
    }

    private func add(_ crop: CGRect) {
        guard let source else { return }
        do {
            try use(AgentAvatarImage(cropping: source, to: crop))
            self.source = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func use(_ image: AgentAvatarImage) throws {
        uploads = try library.add(image, preserving: selection.custom)
        selection = AgentAvatarSelection(rawValue: AgentAvatarSelection.customID, custom: image)
    }
}

private struct UploadedPortrait<Content: View>: View {
    let id: String
    let library: AgentAvatarLibrary
    let current: AgentAvatarImage?
    @ViewBuilder let content: (AgentAvatarImage) -> Content
    @State private var loaded: AgentAvatarImage?

    var body: some View {
        Group {
            if let image = current?.id == id ? current : loaded {
                content(image)
            } else {
                Color.clear.frame(height: AgentAvatarPicker.rowHeight)
            }
        }
        .task(id: id) {
            if loaded == nil {
                loaded = current?.id == id ? current : await Task.detached { [library, id] in
                    library.image(id: id)
                }.value
            }
        }
    }
}

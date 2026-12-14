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
                        AgentAvatarPicker(selection: $selection, library: library, context: .chat, close: { isPresented = false })
                    }
                    .actionArrowCursor()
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

/// Gallery edits persist immediately. Choosing a different portrait still requires confirmation.
@MainActor
struct AgentAvatarDraft {
    var pending: AgentAvatarSelection?
    var source: CGImage?

    mutating func add(_ crop: CGRect, to library: AgentAvatarLibrary, preserving previous: AgentAvatarImage?) throws {
        guard let source else { return }
        let image = try AgentAvatarImage(cropping: source, to: crop)
        _ = try library.add(image, preserving: previous)
        pending = .init(rawValue: AgentAvatarSelection.customID, custom: image)
        self.source = nil
    }

    mutating func remove(_ image: AgentAvatarImage, selection: Binding<AgentAvatarSelection>,
                         library: AgentAvatarLibrary) throws {
        guard library.ids(including: selection.wrappedValue.custom).contains(image.id) else { return }
        try library.remove(image)
        let current = selection.wrappedValue
        if current.custom?.id == image.id {
            selection.wrappedValue = .init(rawValue: current.rawValue, custom: nil)
        }
        reconcile(with: selection.wrappedValue, library: library)
    }

    // Settings can delete an upload while chat still has a pending choice.
    mutating func reconcile(with current: AgentAvatarSelection, library: AgentAvatarLibrary) {
        guard let pending else { return }
        if let preset = pending.preset {
            self.pending = .init(rawValue: preset.rawValue, custom: current.custom)
        } else if let image = pending.custom, !library.ids(including: current.custom).contains(image.id) {
            self.pending = nil
        }
    }

    mutating func confirm(selection: Binding<AgentAvatarSelection>, library: AgentAvatarLibrary, close: () -> Void) throws {
        reconcile(with: selection.wrappedValue, library: library)
        if let pending, pending != selection.wrappedValue {
            // A restored avatar may still exist only in preferences.
            if pending.preset == nil, let image = pending.custom {
                _ = try library.add(image, preserving: selection.wrappedValue.custom)
            }
            selection.wrappedValue = pending
        }
        close()
    }
}

struct AgentAvatarPicker: View {
    enum Context {
        case chat, quickPick, configure

        var confirmTitle: String {
            switch self {
            case .chat: NSLocalizedString("确认选择", comment: "")
            case .quickPick: NSLocalizedString("确定", comment: "")
            case .configure: NSLocalizedString("保存", comment: "")
            }
        }

        func removalTarget(for avatar: AgentAvatarSelection) -> AgentAvatarImage? {
            self == .configure && avatar.preset == nil ? avatar.custom : nil
        }
    }

    static let lineup: [AgentAvatar] = [.mutedVioletSprite, .chubbyAstronaut, .moonstoneBear, .warmCreamCat]
    static let width: CGFloat = 360
    static let portraitSize: CGFloat = 52
    static let rowHeight = portraitSize + 8
    static let rowSpacing: CGFloat = 12

    @Binding var selection: AgentAvatarSelection
    let library: AgentAvatarLibrary
    let context: Context
    let close: () -> Void
    @State var draft = AgentAvatarDraft()
    @State private var importing = false
    @State private var sourceURL: URL?
    @State private var errorMessage: String?
    @State private var hovered: String?
    @FocusState private var focused: String?
    @Environment(\.colorScheme) private var scheme

    private var uploads: [String] { library.ids(including: selection.custom) }
    private var ids: [String] { Self.lineup.map(\.rawValue) + uploads }
    private var selectedID: String {
        let avatar = draft.pending ?? selection
        return avatar.preset?.rawValue ?? avatar.custom?.id ?? ""
    }

    var body: some View {
        Group {
            if let source = draft.source {
                AgentAvatarCropper(image: source, save: add)
            } else {
                VStack(spacing: 0) {
                    if context == .quickPick {
                        Text(NSLocalizedString("选择伙伴", comment: ""))
                            .font(.system(size: 16, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                            .padding(.leading, AppDialogLayout.horizontalPadding)
                            .padding(.trailing, 60)
                    } else {
                        groupPortrait
                    }
                    gallery
                        .padding(.top, 6)
                        .padding(.bottom, 18)
                    VStack(spacing: AppDialogLayout.buttonStackSpacing) {
                        Button(action: confirm) {
                            Text(context.confirmTitle).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(SolidActionButtonStyle(prominent: true, minHeight: AppDialogLayout.buttonHeight))
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("agent-avatar-confirm")

                        if context != .quickPick {
                            Button { importing = true } label: {
                                Text(NSLocalizedString("添加伙伴", comment: "")).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(SolidActionButtonStyle(minHeight: AppDialogLayout.buttonHeight))
                            .accessibilityIdentifier("agent-avatar-add")
                        }
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .disabled(sourceURL != nil)
                    .padding(.horizontal, AppDialogLayout.horizontalPadding)
                    .padding(.bottom, AppDialogLayout.bottomPadding)
                }
            }
        }
        .frame(width: Self.width)
        .overlay(alignment: .topTrailing) {
            Button {
                if draft.source != nil {
                    draft.source = nil
                } else {
                    close()
                }
            } label: {
                Image(mingCute: "xmark", size: 15)
                    .frame(width: 32, height: 32)
                    .nativeGlassBackground(in: Circle(), clear: true, matchesActiveAppearance: true)
                    .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                    .contentShape(Circle())
            }
            .buttonStyle(.pressless)
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("agent-avatar-close")
            .accessibilityLabel(NSLocalizedString("关闭", comment: ""))
            .padding(14)
        }
        .foregroundStyle(ThemeColor.kText.color(for: scheme))
        .clipShape(RoundedRectangle(cornerRadius: AppDialogLayout.cornerRadius, style: .continuous))
        .modifier(SettingsDialogBackground(cornerRadius: AppDialogLayout.cornerRadius))
        .contentShape(RoundedRectangle(cornerRadius: AppDialogLayout.cornerRadius))
        .onChange(of: uploads) { _, _ in draft.reconcile(with: selection, library: library) }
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
            do { draft.source = try result.get() } catch { errorMessage = error.localizedDescription }
        }
        .alert(errorMessage ?? "", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button(NSLocalizedString("确定", comment: "")) { errorMessage = nil } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(NSLocalizedString("Asky 的伙伴", comment: ""))
        .accessibilityIdentifier(context == .chat ? "agent-header-avatar-picker" : "settings-agent-avatar-picker")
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
                    Button { draft.pending = .init(rawValue: preset.rawValue, custom: selection.custom) } label: {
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
                        choice(.init(rawValue: preset.rawValue, custom: selection.custom), id: preset.rawValue, label: preset.title)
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
            .onAppear {
                focused = selectedID
                proxy.scrollTo(selectedID, anchor: .center)
            }
            .onChange(of: selectedID) { _, id in
                focused = id
                proxy.scrollTo(id)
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
        return Button { draft.pending = avatar } label: {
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
        .onKeyPress(.return) { draft.pending = avatar; return .handled }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("agent-avatar-\(id)")
        .overlay(alignment: .topTrailing) {
            if let image = context.removalTarget(for: avatar) {
                Button { remove(image) } label: {
                    Capsule().fill(.white)
                        .frame(width: 9, height: 2)
                        .frame(width: 17, height: 17)
                        .background(ThemeColor.kBackgroundNegative, in: Circle())
                        .overlay(Circle().strokeBorder(.white, lineWidth: 1))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .focusable(false)
                .help(NSLocalizedString("删除", comment: ""))
                .accessibilityLabel(NSLocalizedString("删除", comment: "") + " " + label)
                .accessibilityIdentifier("agent-avatar-delete-\(id)")
            }
        }
        .onHover { inside in
            if inside { hovered = id } else if hovered == id { hovered = nil }
        }
        .onKeyPress(.delete) {
            guard let image = context.removalTarget(for: avatar) else { return .ignored }
            remove(image)
            return .handled
        }
    }

    private func remove(_ image: AgentAvatarImage) {
        do {
            try draft.remove(image, selection: $selection, library: library)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func confirm() {
        do {
            try draft.confirm(selection: $selection, library: library, close: close)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func add(_ crop: CGRect) {
        do {
            try draft.add(crop, to: library, preserving: selection.custom)
        } catch {
            errorMessage = error.localizedDescription
        }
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

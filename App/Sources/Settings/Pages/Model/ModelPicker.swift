import AppKit
import SwiftUI
import Theme

struct ModelPicker: View {
    let title: String
    @Binding var names: [String]
    let preset: ModelProviderPreset?
    let load: @MainActor () async throws -> [String]

    @State private var anchor = SettingsChoiceAnchorBox()
    @State private var sessions = SettingsMenuSessionController<NSHostingView<ModelPickerOverlay>>()
    @State private var isOpen = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: open) {
            ModelTags(names: names)
        }
        .buttonStyle(.pressless)
        .opacity(isOpen ? 0 : 1)
        .accessibilityLabel(title)
        .accessibilityValue(names.joined(separator: ", "))
        .background {
            SettingsChoiceAnchorReader(
                box: anchor, titles: names, selectedIndex: -1, isMenuOpen: isOpen,
                onOpen: open, onSelect: { _ in }, onClose: { sessions.dismiss(animated: true) }
            ).allowsHitTesting(false)
        }
        .onDisappear { sessions.teardownImmediately() }
    }

    private func open() {
        guard enabled, !isOpen, let placement = anchor.view?.resolveWindowPlacement() else { return }
        let window = placement.window
        let menu = ModelPickerMenu(selected: names, preset: preset, apply: { names = $0 })
        let geometry = SettingsMenuGeometry.resolve(
            triggerRect: placement.rect, containerSize: placement.contentView.bounds.size, topInset: placement.topInset,
            menuWidth: placement.rect.width, naturalHeight: 258
        )
        let overlay = NSHostingView(rootView: ModelPickerOverlay(menu: menu, geometry: geometry, load: load))
        overlay.safeAreaRegions = []
        let session = SettingsMenuSessionController<NSHostingView<ModelPickerOverlay>>.Session(
            id: UUID(), window: window, overlay: overlay,
            isClosing: { menu.closing }, setClosing: { menu.closing = $0 },
            setExpanded: { menu.expanded = $0 },
            containsWindowPoint: { overlay.containsSettingsMenuWindowPoint($0, menuRect: geometry.menuRect) },
            isScrollable: { true },
            shouldIgnoreKeyDown: { [weak window] in (window?.firstResponder as? NSTextView)?.hasMarkedText() == true },
            onMoveHighlight: { menu.move($0) },
            onConfirm: { space in
                guard !space else { return false }
                if let name = menu.highlighted ?? menu.results.first { menu.choose(name) }
                return true
            },
            onDismissed: { isOpen = false }
        )
        sessions.mount(session: session, in: placement.contentView) { isOpen = $0 }
    }
}

private struct ModelTags: View {
    let names: [String]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 4) {
            if names.isEmpty {
                Text(L10n.text("选择模型")).foregroundStyle(ThemeColor.kTextSubtlest).padding(.leading, 6)
            } else {
                ViewThatFits(in: .horizontal) {
                    ForEach((1..<min(names.count, 8)).reversed(), id: \.self) { index in
                        tags(index + 1).fixedSize(horizontal: true, vertical: false)
                    }
                    tags(1)
                }
            }
            Spacer(minLength: 0)
            Image(mingCute: "chevron.down", size: 14)
                .foregroundStyle(ThemeColor.kIconSubtle)
                .frame(width: 16).accessibilityHidden(true)
        }
        .padding(.trailing, 4)
        .settingsInputSurface(scheme: scheme, focused: false, horizontalPadding: 6)
        .frame(width: 260)
        .contentShape(Rectangle())
    }

    private func tags(_ count: Int) -> some View {
        HStack(spacing: 4) {
            ForEach(names.prefix(count), id: \.self) { name in
                tag(name)
            }
            if names.count > count {
                tag("+\(names.count - count)").fixedSize()
            }
        }
    }

    private func tag(_ value: String) -> some View {
        Text(value)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(ThemeColor.kText)
            .lineLimit(1).truncationMode(.middle)
            .padding(.horizontal, 6).frame(height: 22)
            .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 5))
    }
}

@MainActor @Observable
final class ModelPickerMenu {
    var expanded = false
    var closing = false
    var query = "" { didSet { highlighted = results.first } }
    var highlighted: String?
    private(set) var selection: ModelSelection
    private(set) var loading = true
    private(set) var failure: String?
    private let custom: Bool
    private let apply: ([String]) -> Void

    init(selected: [String], preset: ModelProviderPreset?, apply: @escaping ([String]) -> Void) {
        selection = ModelSelection(available: preset?.models ?? [], selected: selected)
        custom = preset == nil
        self.apply = apply
    }

    var results: [String] {
        let tokens = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return selection.options }
        var matches = selection.options.filter { name in
            tokens.allSatisfy { name.localizedCaseInsensitiveContains($0) }
        }
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if custom, input.count <= 512, input.rangeOfCharacter(from: .controlCharacters) == nil,
           !matches.contains(input) {
            matches.append(input)
        }
        return matches
    }

    func refresh(_ load: @MainActor () async throws -> [String]) async {
        defer { loading = false }
        do {
            let names = try await load()
            guard !Task.isCancelled, !closing else { return }
            selection.replaceAvailable(names)
            if let highlighted, !results.contains(highlighted) { self.highlighted = results.first }
        } catch {
            guard !Task.isCancelled, !closing else { return }
            if let reason = error as? ModelDiscovery.Failure {
                failure = reason == .missingKey ? nil : reason.errorDescription
            } else {
                failure = L10n.text("拉取模型失败")
            }
        }
    }

    func move(_ delta: Int) {
        let rows = results
        guard !rows.isEmpty else { return }
        let index = highlighted.flatMap { rows.firstIndex(of: $0) } ?? (delta > 0 ? -1 : 0)
        highlighted = rows[(index + delta + rows.count) % rows.count]
    }

    func choose(_ name: String) {
        guard !closing, results.contains(name) else { return }
        if selection.options.contains(name) {
            selection.toggle(name)
        } else {
            selection.addCustom(name)
            query = ""
        }
        apply(selection.selected)
    }
}

struct ModelPickerOverlay: View {
    @Bindable var menu: ModelPickerMenu
    let geometry: SettingsMenuGeometry
    let load: @MainActor () async throws -> [String]
    @State private var hovered: String?

    var body: some View {
        let rect = geometry.menuRect
        SettingsChoiceSurface(isExpanded: menu.expanded,
                              triggerSize: CGSize(width: rect.width, height: SettingsMetrics.controlHeight),
                              menuSize: rect.size, alignment: geometry.alignment) {
            ModelTags(names: menu.selection.selected)
        } menu: {
            VStack(spacing: 0) {
                SettingsChoiceSearchHeader(query: $menu.query, placeholder: L10n.text("搜索…")) {
                    menu.expanded && !menu.closing
                }
                results
            }
            .frame(width: rect.width, height: rect.height, alignment: .top)
            .task { await menu.refresh(load) }
        }
        .position(x: rect.midX, y: rect.midY)
        .ignoresSafeArea()
        .allowsHitTesting(!menu.closing)
    }

    private var results: some View {
        let names = menu.results
        return ScrollViewReader { reader in
            SearchResultsScrollView {
                LazyVStack(spacing: SettingsChoiceLayout.rowSpacing) {
                    if menu.loading {
                        SettingsActivityIndicator().frame(height: SettingsChoiceLayout.rowHeight)
                    } else if let failure = menu.failure {
                        Text(failure).font(.callout).foregroundStyle(ThemeColor.kTextSubtle)
                            .padding(.horizontal, 10).frame(minHeight: SettingsChoiceLayout.rowHeight)
                    } else if names.isEmpty && !menu.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(L10n.text("无匹配结果")).foregroundStyle(ThemeColor.kTextSubtlest)
                            .frame(height: SettingsChoiceLayout.rowHeight)
                    }
                    ForEach(names, id: \.self) { name in
                        row(name)
                    }
                }
                .padding(.horizontal, SettingsChoiceLayout.menuPadding)
                .padding(.top, 4)
                .padding(.bottom, SettingsChoiceLayout.menuPadding)
            }
            .scrollIndicators(.hidden)
            .onChange(of: menu.highlighted) { _, name in
                if let name { reader.scrollTo(name) }
            }
        }
    }

    @ViewBuilder
    private func row(_ name: String) -> some View {
        if !menu.selection.options.contains(name) {
            Button { menu.choose(name) } label: {
                HStack {
                    Text(L10n.text("添加"))
                    Text(name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, SettingsChoiceLayout.rowHorizontalPadding)
                .frame(height: SettingsChoiceLayout.rowHeight)
            }
            .buttonStyle(SettingsChoiceRowButtonStyle(keyboardHighlighted: menu.highlighted == name))
        } else {
            Toggle(isOn: Binding(get: { menu.selection.selected.contains(name) }, set: { _ in menu.choose(name) })) {
                Text(name).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(SettingsCheckboxStyle(showsLabel: true))
            .padding(.horizontal, SettingsChoiceLayout.rowHorizontalPadding)
            .background {
                if (menu.highlighted ?? hovered) == name {
                    RoundedRectangle(cornerRadius: SettingsChoiceLayout.rowCornerRadius)
                        .fill(ThemeColor.kInteractionHover)
                }
            }
            .onHover { inside in
                if inside { hovered = name; menu.highlighted = nil }
                else if hovered == name { hovered = nil }
            }
            .help(name)
        }
    }
}

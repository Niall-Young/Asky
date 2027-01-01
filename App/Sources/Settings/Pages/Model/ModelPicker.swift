import AppKit
import SwiftUI

struct ModelPicker: View {
    let title: String
    @Binding var names: [String]
    let preset: ModelProviderPreset?
    let load: @MainActor () async throws -> [String]

    @State private var anchor = SettingsChoiceAnchorBox()
    @State private var sessions = SettingsMenuSessionController<NSHostingView<ModelPickerOverlay>>()
    @State private var isOpen = false
    @State private var isExpanded = false
    @State private var focused = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: open) {
            ModelTags(names: names, focused: focused, expanded: isExpanded)
        }
        .buttonStyle(.pressless)
        .accessibilityLabel(title)
        .accessibilityValue(names.joined(separator: ", "))
        .background {
            SettingsChoiceAnchorReader(
                box: anchor, titles: names, selectedIndex: -1, isMenuOpen: isOpen,
                onOpen: open, onSelect: { _ in }, onClose: { sessions.dismiss(animated: true) },
                canFocus: enabled, focusChanged: { focused = $0 }
            ).allowsHitTesting(false)
        }
        .onDisappear { sessions.teardownImmediately() }
    }

    private func open() {
        guard enabled, let placement = anchor.view?.resolveWindowPlacement() else { return }
        if let current = sessions.activeSession, !current.isClosing() {
            sessions.dismiss(animated: true)
            return
        }
        sessions.teardownImmediately()
        let window = placement.window
        let menu = ModelPickerMenu(selected: names, preset: preset, apply: { names = $0 })
        let overlay = ModelPickerHost(rootView: ModelPickerOverlay(
            menu: menu, triggerRect: placement.rect, containerSize: placement.contentView.bounds.size,
            topInset: placement.topInset,
            bounds: SelectBounds(content: placement.contentView, trigger: placement.rect, topInset: placement.topInset),
            load: load
        ))
        let minimum = SettingsChoiceMenuPlacement.contentHeight(optionCount: 1, searchable: true, menuRows: .settings)
        guard overlay.rootView.geometry.menuRect.height >= minimum else { return }
        overlay.safeAreaRegions = []
        let session = SettingsMenuSessionController<NSHostingView<ModelPickerOverlay>>.Session(
            id: menu.id, window: window, overlay: overlay, motion: .anchoredSelect,
            isClosing: { menu.closing }, setClosing: { menu.closing = $0 },
            setExpanded: { menu.expanded = $0; isExpanded = $0 },
            containsWindowPoint: { overlay.containsSettingsMenuWindowPoint($0, menuRect: overlay.rootView.geometry.menuRect) },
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
        session.returnFocus = anchor.view
        sessions.mount(session: session, in: placement.contentView.choiceOverlayContainer) { isOpen = $0 }
    }
}

private final class ModelPickerHost: NSHostingView<ModelPickerOverlay> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !rootView.menu.closing,
              containsSettingsMenuSuperviewPoint(point, menuRect: rootView.geometry.menuRect) else { return nil }
        return super.hitTest(point)
    }
}

private struct ModelTags: View {
    @Environment(\.settingsInputHeight) private var fieldHeight
    let names: [String]
    var focused = false
    let expanded: Bool
    @State private var hovered = false

    var body: some View {
        HStack(spacing: DSSpacing.xs) {
            Group {
                if names.isEmpty {
                    DSLabel(L10n.text("选择模型")).dsTextStyle(.control, color: DSColor.Text.placeholder)
                } else {
                    ViewThatFits(in: .horizontal) {
                        ForEach((1..<min(names.count, 8)).reversed(), id: \.self) { index in
                            tags(index + 1).fixedSize(horizontal: true, vertical: false)
                        }
                        tags(1)
                    }
                }
            }
            .transaction { $0.animation = nil }
            Spacer(minLength: 0)
            SelectChevron(expanded: expanded, slot: 16)
                .foregroundStyle(DSColor.Icon.secondary)
        }
        .padding(.horizontal, DSSpacing.sm)
        .frame(width: SettingsMetrics.standardInputWidth, height: fieldHeight)
        .dsGeometrySample("field")
        .fieldChrome(focused: focused || expanded, hovered: hovered)
        .onHover { hovered = $0 }
        .contentShape(Rectangle())
    }

    private func tags(_ count: Int) -> some View {
        HStack(spacing: DSSpacing.xs) {
            ForEach(names.prefix(count), id: \.self) { name in
                DSTag(title: name).truncationMode(.middle).help(name)
            }
            if names.count > count {
                DSTag(title: "+\(names.count - count)").fixedSize()
            }
        }
    }
}

@MainActor @Observable
final class ModelPickerMenu {
    let id = UUID()
    var expanded = false
    var closing = false
    private(set) var scrollRevision = 0
    var query = "" { didSet { highlighted = results.first; scrollRevision &+= 1 } }
    var highlighted: String?
    private(set) var selection: ModelSelection
    private(set) var loading = true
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
        // Discovery is optional. Keep saved and preset choices when it fails.
        guard let names = try? await load(), !Task.isCancelled, !closing else { return }
        selection.replaceAvailable(names)
        if let highlighted, !results.contains(highlighted) {
            self.highlighted = results.first
            scrollRevision &+= 1
        }
    }

    func move(_ delta: Int) {
        let rows = results
        guard let next = MenuSelectionNavigation.clampedElement(in: rows, current: highlighted, delta: delta),
              next != highlighted else { return }
        highlighted = next
        scrollRevision &+= 1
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
    let triggerRect: CGRect
    let containerSize: CGSize
    let topInset: CGFloat
    var bounds: SelectBounds? = nil
    let load: @MainActor () async throws -> [String]

    // Grow when discovery completes, but keep the search field fixed while filtering.
    var geometry: SettingsMenuGeometry {
        let height = SettingsChoiceMenuPlacement.contentHeight(
            optionCount: menu.selection.options.count, searchable: true, menuRows: AgentMenuLayout.rows
        )
        return SettingsMenuGeometry.resolveSelect(
            trigger: triggerRect, bounds: bounds ?? SelectBounds(size: containerSize, topInset: topInset),
            width: max(triggerRect.width, AgentMenuLayout.width), height: height
        )
    }

    var body: some View {
        let rect = geometry.menuRect
        AnchoredSelectSurface(id: menu.id, expanded: menu.expanded, trigger: triggerRect, rect: rect) {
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
        return MenuScrollReader { reader in
            SearchResultsScrollView {
                LazyVStack(spacing: SettingsChoiceLayout.rowSpacing) {
                    if names.isEmpty && menu.loading {
                        DSActivitySlot(busy: true).frame(height: SettingsChoiceLayout.rowHeight)
                    } else if names.isEmpty && !menu.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        DSLabel(L10n.text("无匹配结果")).dsTextStyle(.body, color: DSColor.Text.tertiary)
                            .padding(.horizontal, SettingsChoiceLayout.rowHorizontalPadding)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: SettingsChoiceLayout.rowHeight)
                    }
                    ForEach(Array(names.enumerated()), id: \.element) { index, name in
                        row(name, index: index)
                            .menuScrollTarget(name)
                    }
                }
                .padding(.horizontal, SettingsChoiceLayout.menuPadding)
                .padding(.top, 4)
                .padding(.bottom, SettingsChoiceLayout.menuPadding)
            }
            .onChange(of: menu.scrollRevision) { _, _ in
                guard let name = menu.highlighted else { return }
                reader.scrollTo(name, first: names.first, last: names.last)
            }
        }
    }

    @ViewBuilder
    private func row(_ name: String, index: Int) -> some View {
        if !menu.selection.options.contains(name) {
            Button { menu.choose(name) } label: {
                HStack {
                    DSLabel(L10n.text("添加")).dsTextStyle(.body)
                    DSLabel(name).dsTextStyle(.body).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, AgentMenuLayout.rowHorizontalPadding)
                .frame(height: AgentMenuLayout.rowHeight)
            }
            .buttonStyle(SettingsChoiceRowButtonStyle(keyboardHighlighted: menu.highlighted == name, tracksHover: false))
            .onMenuPointerMove(index: index) { if menu.highlighted != name { menu.highlighted = name } }
        } else {
            SettingsChoiceRowView(
                option: SettingsChoiceOption(id: index, title: name),
                menuRows: AgentMenuLayout.rows, hasAnyImage: false,
                isSelected: menu.selection.selected.contains(name),
                isKeyboardHighlighted: menu.highlighted == name,
                onSelect: { _ in menu.choose(name) },
                onHover: { _ in if menu.highlighted != name { menu.highlighted = name } },
                truncation: .middle
            )
            .help(name)
        }
    }
}

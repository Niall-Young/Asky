import SwiftUI

/// Multi-selection filters and searchable insertion lists share the Settings
/// menu host. Only circular header actions morph into the list.
@MainActor @Observable
final class SettingsListMenu {
    struct Item: Identifiable {
        let id: String
        let title: String
        var icon: LauncherFunctionIcon.Kind?
        var group: String?
        var detail: String?
        var artwork: (() -> AnyView)?
        var insert: (() -> Void)?
        var remove: (() -> Void)?
    }

    let anchor = SettingsChoiceAnchorBox()
    let presentation: ChoicePresentation
    @ObservationIgnored var headerWidth: CGFloat = 0
    private(set) var triggerRect = CGRect.zero
    private let sessions = SettingsMenuSessionController<NSHostingView<SettingsListOptions>>()
    private(set) var items: [Item] = []
    private(set) var selected: Set<String>?
    private var apply: ((String?) -> Void)?
    private var loading: Task<Void, Never>?
    var isLoading: Bool { loading != nil }
    var query = "" {
        didSet { highlighted = matches.first?.id; revision &+= 1 }
    }
    var highlighted: String?
    var revision = 0
    var expanded = false
    var closing = false
    var rect = CGRect.zero

    init(presentation: ChoicePresentation = .anchoredSelect) {
        self.presentation = presentation
    }

    var searchable: Bool { selected == nil }
    var matches: [Item] {
        let search = SettingsCommandSearch(query)
        return items.filter { search.matchesTitle($0.title) || ($0.detail.map(search.matchesTitle) ?? false) }
    }

    static func activeOverlay(in window: NSWindow) -> NSView? {
        window.contentView?.choiceOverlayContainer.subviews.last { $0 is SettingsListMenuHost }
    }

    func openGrouped(load: @escaping @MainActor () async -> [Item]) {
        open([], load: load) { _ in }
    }

    func open(_ options: [Item], selected: Set<String>? = nil, fullWidth: Bool = false,
              load: (@MainActor () async -> [Item])? = nil, apply: @escaping (String?) -> Void) {
        guard let placement = anchor.view?.resolveSettingsMenuWindowPlacement(), load != nil || !options.isEmpty else { return }
        sessions.teardownImmediately()
        self.items = options
        self.selected = selected
        self.apply = apply
        closing = false
        query = ""
        let trigger = placement.rect
        triggerRect = trigger
        let width = load != nil ? SettingsChoiceLayout.maxMenuWidth : SettingsChoiceLayout.searchableMinMenuWidth
        let height = load != nil ? SettingsChoiceLayout.maxMenuHeight : min(SettingsChoiceLayout.maxMenuHeight,
            CGFloat(options.count) * SettingsChoiceLayout.rowHeight + 2 * SettingsChoiceLayout.menuPadding
                + (searchable ? SettingsChoiceLayout.searchHeaderTotalHeight : SettingsChoiceLayout.dividerHeight))
        switch presentation {
        case .morph:
            // Like Launcher More, grow over the adjacent action without reflowing the header.
            let surfaceWidth = max(width, headerWidth)
            rect = CGRect(x: trigger.maxX - surfaceWidth, y: trigger.minY, width: surfaceWidth, height: height)
        case .anchoredSelect:
            let bounds = SelectBounds(content: placement.contentView, trigger: trigger, topInset: placement.topInset)
            rect = SettingsMenuGeometry.resolveSelect(
                trigger: trigger, bounds: bounds,
                width: fullWidth ? .field(minimum: width) : .inline(preferred: width), height: height
            ).menuRect
            guard rect.height >= SettingsChoiceLayout.searchHeaderTotalHeight + SettingsChoiceLayout.rowHeight else {
                self.apply = nil
                return
            }
        }
        if let load {
            loading = Task {
                let rows = await load()
                guard !Task.isCancelled else { return }
                items = rows
                highlighted = matches.first?.id
                loading = nil
            }
        }
        let id = UUID()
        let overlay = SettingsListMenuHost(rootView: SettingsListOptions(id: id, menu: self))
        overlay.safeAreaRegions = []
        let session = SettingsMenuSessionController<NSHostingView<SettingsListOptions>>.Session(
            id: id, window: placement.window, overlay: overlay,
            motion: presentation == .morph ? .standard : .anchoredSelect,
            isClosing: { self.closing }, setClosing: { self.closing = $0 },
            setExpanded: { self.expanded = $0 },
            containsWindowPoint: { overlay.containsSettingsMenuWindowPoint($0, menuRect: self.rect) },
            isScrollable: { self.searchable },
            shouldIgnoreKeyDown: { [weak window = placement.window] in
                (window?.firstResponder as? NSTextView)?.hasMarkedText() == true
            }, onMoveHighlight: { self.move($0) }, onConfirm: { space in
                if space && self.searchable { return false }
                if let id = self.highlighted { self.choose(id, keyboard: true) }
                return true
            }, onDismissed: {
                self.loading?.cancel()
                self.loading = nil
                self.apply = nil
                if load != nil { self.items = [] }
            })
        session.returnFocus = anchor.view
        sessions.mount(session: session, in: placement.contentView.choiceOverlayContainer) { _ in }
    }

    func dismiss() { sessions.teardownImmediately() }

    func move(_ delta: Int) {
        guard let next = MenuSelectionNavigation.clampedID(in: matches, id: \.id, current: highlighted, delta: delta),
              next != highlighted else { return }
        highlighted = next
        revision &+= 1
    }

    func remove(_ id: String) {
        guard !closing, let remove = matches.first(where: { $0.id == id })?.remove else { return }
        remove()
        sessions.dismiss(animated: true)
    }

    func choose(_ id: String, keyboard: Bool = false) {
        guard !closing, let item = matches.first(where: { $0.id == id }) else { return }
        if searchable {
            item.insert?()
            apply?(id)
            sessions.dismiss(animated: true, restoringKeyboardFocus: keyboard && anchor.view?.canFocus == true)
        } else if id == "reset" {
            selected = []
            apply?(nil)
        } else {
            if selected?.contains(id) == true { selected?.remove(id) } else { selected?.insert(id) }
            apply?(id)
        }
    }
}

extension View {
    func settingsListAnchor(_ menu: SettingsListMenu, open: @escaping () -> Void) -> some View {
        background {
            SettingsChoiceAnchorReader(box: menu.anchor, titles: menu.items.map(\.title), selectedIndex: -1,
                isMenuOpen: menu.expanded, onOpen: open, onSelect: { index in
                    if menu.items.indices.contains(index) { menu.choose(menu.items[index].id) }
                }, onClose: menu.dismiss).allowsHitTesting(false)
        }
        .onDisappear { menu.dismiss() }
    }
}

private final class SettingsListMenuHost: NSHostingView<SettingsListOptions> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !rootView.menu.closing,
              containsSettingsMenuSuperviewPoint(point, menuRect: rootView.menu.rect) else { return nil }
        return super.hitTest(point)
    }
}

private struct SettingsListOptions: View {
    let id: UUID
    @Bindable var menu: SettingsListMenu

    var body: some View {
        Group {
            switch menu.presentation {
            case .anchoredSelect:
                AnchoredSelectSurface(id: id, expanded: menu.expanded, trigger: menu.triggerRect, rect: menu.rect) {
                    options
                }
            case .morph:
                SettingsChoiceSurface(isExpanded: menu.expanded, triggerSize: menu.triggerRect.size,
                                      menuSize: menu.rect.size, alignment: .topTrailing,
                                      collapsedCornerRadius: menu.triggerRect.height / 2) {
                    options
                }
            }
        }
        .environment(\.dsGlassOverride, menu.anchor.view?.glassOverride)
        .position(x: menu.rect.midX, y: menu.rect.midY)
        .allowsHitTesting(!menu.closing)
    }

    private var options: some View {
        VStack(spacing: DSSpacing.none) {
            if menu.searchable {
                SettingsChoiceSearchHeader(query: $menu.query, placeholder: L10n.text("搜索…"),
                                           identifier: "settings-list-search") {
                    menu.expanded && !menu.closing
                }
                .dsGeometrySample("listSearch")
            }
            ScrollViewReader { proxy in
                AskyScrollView {
                    let rows = menu.matches
                    LazyVStack(spacing: DSSpacing.none) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                            if let group = item.group, index == 0 || rows[index - 1].group != group {
                                if index > 0 { SettingsChoiceMenuDivider().padding(.horizontal, DSSpacing.sm) }
                                DSLabel(group).dsTextStyle(.caption, color: DSColor.Text.tertiary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, SettingsChoiceLayout.rowHorizontalPadding)
                                    .padding(.vertical, DSSpacing.xs)
                            }
                            if item.id == "reset" { SettingsChoiceMenuDivider().padding(.horizontal, DSSpacing.sm) }
                            option(item).id(item.id)
                        }
                        if menu.isLoading {
                            DSLoadingIndicator(ink: DSColor.Text.tertiary)
                                .frame(width: DSSizing.glyph, height: DSSizing.glyph).padding(DSSpacing.md)
                        } else if rows.isEmpty { SettingsCommandSearch.emptyMessage }
                    }.padding(SettingsChoiceLayout.menuPadding)
                }
                .dsGeometrySample("listResults")
                .onChange(of: menu.revision) { _, _ in
                    if let id = menu.highlighted { proxy.scrollTo(id) }
                }
            }
        }.frame(width: menu.rect.width, height: menu.rect.height)
    }

    private func option(_ item: SettingsListMenu.Item) -> some View {
        let checked = menu.selected?.contains(item.id) == true
        return Button { menu.choose(item.id) } label: {
            HStack(spacing: DSSpacing.sm) {
                if let artwork = item.artwork { artwork() }
                if let icon = item.icon { LauncherFunctionIcon(kind: icon).dsRowIcon() }
                DSLabel(item.title).dsTextStyle(.body).lineLimit(1)
                if let detail = item.detail {
                    DSLabel(detail).dsTextStyle(.body, color: DSColor.Text.tertiary)
                        .lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                }
                Spacer(minLength: DSSpacing.sm)
                if !menu.searchable && item.id != "reset" {
                    DSCheckboxGlyph(value: checked ? .on : .off, size: DSSizing.checkbox,
                                    fill: DSColor.Surface.input, border: DSColor.Border.strong)
                }
            }
            .padding(.trailing, item.remove == nil ? 0 : SettingsMetrics.rowActionSize)
            .padding(.horizontal, SettingsChoiceLayout.rowHorizontalPadding)
            .frame(height: SettingsChoiceLayout.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsChoiceRowButtonStyle(keyboardHighlighted: menu.highlighted == item.id, tracksHover: false))
        .accessibilityAddTraits(checked ? .isSelected : [])
        .accessibilityIdentifier("settings-list-option-" + item.id)
        .overlay(alignment: .trailing) {
            if item.remove != nil {
                SettingsIconButton(systemImage: "trash") { menu.remove(item.id) }
                    .accessibilityLabel(L10n.text("移除条目")).accessibilityValue(item.title)
                    .help(L10n.text("移除条目"))
                    .padding(.trailing, DSSpacing.sm)
            }
        }
        .onHover { if $0 { menu.highlighted = item.id } }
    }
}

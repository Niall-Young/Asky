import SwiftUI

/// Multi-selection filters and searchable insertion lists share the Settings
/// menu host. The trigger stays visible while the menu is open.
@MainActor @Observable
final class SettingsListMenu {
    struct Item: Identifiable {
        let id: String
        let title: String
        var icon: LauncherFunctionIcon.Kind?
    }

    let anchor = SettingsChoiceAnchorBox()
    private let sessions = SettingsMenuSessionController<NSHostingView<SettingsListOptions>>()
    private(set) var items: [Item] = []
    private(set) var selected: Set<String>?
    private var apply: ((String?) -> Void)?
    var query = "" {
        didSet { highlighted = matches.first?.id; revision &+= 1 }
    }
    var highlighted: String?
    var revision = 0
    var expanded = false
    var closing = false
    var rect = CGRect.zero
    var searchable: Bool { selected == nil }
    var matches: [Item] {
        let search = SettingsCommandSearch(query)
        return items.filter { search.matchesTitle($0.title) }
    }

    func open(_ options: [Item], selected: Set<String>? = nil, apply: @escaping (String?) -> Void) {
        guard let placement = anchor.view?.resolveSettingsMenuWindowPlacement(), !options.isEmpty else { return }
        sessions.teardownImmediately()
        self.items = options
        self.selected = selected
        self.apply = apply
        closing = false
        query = ""
        let trigger = placement.rect
        let width = min(SettingsChoiceLayout.maxMenuWidth, max(SettingsChoiceLayout.searchableMinMenuWidth, AgentMenuLayout.width))
        let height = min(SettingsChoiceLayout.maxMenuHeight,
            CGFloat(options.count) * SettingsChoiceLayout.rowHeight + 2 * SettingsChoiceLayout.menuPadding
                + (searchable ? SettingsChoiceLayout.searchHeaderTotalHeight : SettingsChoiceLayout.dividerHeight))
        let bounds = placement.contentView.bounds
        let margin = SettingsChoiceLayout.edgeMargin
        let top = trigger.maxY + DSSpacing.xs
        let y = top + height <= bounds.height - margin ? top : max(margin, trigger.minY - height - DSSpacing.xs)
        rect = CGRect(x: max(margin, trigger.maxX - width), y: y, width: width, height: height)
        let overlay = SettingsListMenuHost(rootView: SettingsListOptions(menu: self))
        overlay.safeAreaRegions = []
        let session = SettingsMenuSessionController<NSHostingView<SettingsListOptions>>.Session(
            id: UUID(), window: placement.window, overlay: overlay, motion: .anchoredSelect,
            isClosing: { self.closing }, setClosing: { self.closing = $0 },
            setExpanded: { self.expanded = $0 },
            containsWindowPoint: { overlay.containsSettingsMenuWindowPoint($0, menuRect: self.rect) },
            isScrollable: { self.searchable },
            shouldIgnoreKeyDown: { [weak window = placement.window] in
                (window?.firstResponder as? NSTextView)?.hasMarkedText() == true
            }, onMoveHighlight: { self.move($0) }, onConfirm: { space in
                if space && self.searchable { return false }
                if let id = self.highlighted { self.choose(id) }
                return true
            }, onDismissed: { self.apply = nil })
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

    func choose(_ id: String) {
        guard !closing, matches.contains(where: { $0.id == id }) else { return }
        if searchable {
            apply?(id)
            sessions.dismiss(animated: true)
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
    @Bindable var menu: SettingsListMenu

    var body: some View {
        SettingsChoiceSurface(isExpanded: menu.expanded, triggerSize: .zero, menuSize: menu.rect.size,
                              alignment: .topTrailing) {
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
                        VStack(spacing: DSSpacing.none) {
                            ForEach(menu.matches) { item in
                                if item.id == "reset" { SettingsChoiceMenuDivider().padding(.horizontal, DSSpacing.sm) }
                                option(item).id(item.id)
                            }
                            if menu.matches.isEmpty { SettingsCommandSearch.emptyMessage }
                        }.padding(SettingsChoiceLayout.menuPadding)
                    }
                    .dsGeometrySample("listResults")
                    .onChange(of: menu.revision) { _, _ in
                        if let id = menu.highlighted { proxy.scrollTo(id) }
                    }
                }
            }.frame(width: menu.rect.width, height: menu.rect.height)
        }
        .position(x: menu.rect.midX, y: menu.rect.midY)
        .allowsHitTesting(!menu.closing)
    }

    private func option(_ item: SettingsListMenu.Item) -> some View {
        let checked = menu.selected?.contains(item.id) == true
        return Button { menu.choose(item.id) } label: {
            HStack(spacing: DSSpacing.sm) {
                if let icon = item.icon { LauncherFunctionIcon(kind: icon).dsRowIcon() }
                DSLabel(item.title).dsTextStyle(.body).lineLimit(1)
                Spacer(minLength: DSSpacing.sm)
                if !menu.searchable && item.id != "reset" {
                    DSCheckboxGlyph(value: checked ? .on : .off, size: DSSizing.checkbox,
                                    fill: DSColor.Surface.input, border: DSColor.Border.strong)
                }
            }
            .padding(.horizontal, SettingsChoiceLayout.rowHorizontalPadding)
            .frame(height: SettingsChoiceLayout.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsChoiceRowButtonStyle(keyboardHighlighted: menu.highlighted == item.id, tracksHover: false))
        .onHover { if $0 { menu.highlighted = item.id } }
        .accessibilityAddTraits(checked ? .isSelected : [])
        .accessibilityIdentifier("settings-list-option-" + item.id)
    }
}

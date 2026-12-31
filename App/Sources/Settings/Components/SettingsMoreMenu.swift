import AppKit
import Observation
import SwiftUI
import Theme

extension EnvironmentValues {
    @Entry var settingsMoreMenuMotion: SettingsMenuMotion = .standard
}

enum SettingsMoreMenuItem {
    case action(String, icon: String? = nil, actionIcon: LauncherActionIcon? = nil, shortcut: String? = nil, disabled: Bool = false, () -> Void)
    case divider

    var isAvailableAction: Bool {
        if case .action(_, _, _, _, false, _) = self { return true }
        return false
    }
}

enum SettingsMoreMenuLayout {
    static let triggerSize = SettingsMetrics.rowActionSize
    static let dividerRowHeight: CGFloat = 9
    static let dividerHeight: CGFloat = 0.5
    static let dividerHorizontalInset: CGFloat = 4
}

struct SettingsMoreMenuEntry: Identifiable {
    enum Kind {
        case action(title: String, disabled: Bool, handler: () -> Void)
        case submenu(title: String, value: String, entries: [SettingsMoreMenuEntry])
        case divider
    }

    let id: Int
    let kind: Kind
    var icon: String?
    var actionIcon: LauncherActionIcon?
    var shortcut: String? = nil
    var trailingIcon: String? = nil

    var children: [SettingsMoreMenuEntry] {
        if case .submenu(_, _, let entries) = kind { return entries }
        return []
    }

    var value: String? {
        if case .submenu(_, let value, _) = kind { return value }
        return nil
    }

    var resolvedActionIcon: LauncherActionIcon? {
        actionIcon ?? icon.map { .glyph($0) }
    }

    var isSelectable: Bool {
        switch kind {
        case .action(_, let disabled, _): !disabled
        case .submenu: true
        case .divider: false
        }
    }

    var title: String? {
        switch kind {
        case .action(let title, _, _), .submenu(let title, _, _): title
        case .divider: nil
        }
    }
}

struct SettingsMoreMenuPlacement: Equatable {
    let menuRect: CGRect
    let alignment: Alignment
    let expandsUpward: Bool
    var contentHeight: CGFloat? = nil

    var isScrollable: Bool { (contentHeight ?? menuRect.height) > menuRect.height }

    static func contentSize(entries: [SettingsMoreMenuEntry], menuRows: MenuRowMetrics = .settings) -> CGSize {
        let rowFont = menuRows.measurementFont
        let widestRow = entries.map { entry -> CGFloat in
            guard let title = entry.title else { return 0 }
            let titleWidth = ceil((title as NSString).size(withAttributes: [.font: rowFont]).width)
            if let value = entry.value {
                let valueWidth = ceil((value as NSString).size(withAttributes: [.font: rowFont]).width)
                return titleWidth + 12 + valueWidth + SettingsChoiceLayout.iconSpacing + SettingsChoiceLayout.checkmarkSize
            }
            if entry.trailingIcon != nil { return titleWidth + SettingsChoiceLayout.iconSpacing + SettingsChoiceLayout.iconSize }
            guard let shortcut = entry.shortcut, !shortcut.isEmpty else { return titleWidth }
            let tokens = LauncherActionKeyCap.tokens(for: shortcut)
            let size = KeycapBadge.Size.compact
            let capsWidth = tokens.reduce(CGFloat(0)) { $0 + size.width(of: $1) }
            let spacing = CGFloat(max(0, tokens.count - 1)) * size.spacing
            return titleWidth + 12 + capsWidth + spacing
        }.max() ?? 0

        let idealWidth = SettingsChoiceLayout.menuPadding * 2
            + SettingsChoiceLayout.rowHorizontalPadding * 2
            + (entries.contains { $0.resolvedActionIcon != nil } ? menuRows.iconSlotWidth + menuRows.iconSpacing : 0)
            + widestRow

        let itemHeights: CGFloat = entries.reduce(0) { partial, entry in
            switch entry.kind {
            case .action, .submenu:
                return partial + menuRows.height
            case .divider:
                return partial + SettingsMoreMenuLayout.dividerRowHeight
            }
        }
        let spacingTotal = CGFloat(max(0, entries.count - 1)) * SettingsChoiceLayout.rowSpacing
        let naturalHeight = SettingsChoiceLayout.menuPadding * 2 + itemHeights + spacingTotal

        return CGSize(width: max(menuRows.minimumWidth, idealWidth), height: naturalHeight)
    }

    static func compute(
        triggerRect: CGRect,
        containerSize: CGSize,
        topInset: CGFloat,
        entries: [SettingsMoreMenuEntry],
        menuRows: MenuRowMetrics = .settings
    ) -> SettingsMoreMenuPlacement {
        let margin = SettingsChoiceLayout.edgeMargin
        let size = contentSize(entries: entries, menuRows: menuRows)
        let maxAllowedWidth = max(
            menuRows.minimumWidth,
            min(SettingsChoiceLayout.maxMenuWidth, containerSize.width - margin * 2)
        )
        let menuWidth = min(
            maxAllowedWidth,
            max(triggerRect.width, size.width)
        )

        let geometry = SettingsMenuGeometry.resolve(
            triggerRect: triggerRect,
            containerSize: containerSize,
            topInset: topInset,
            menuWidth: menuWidth,
            naturalHeight: size.height
        )
        return SettingsMoreMenuPlacement(
            menuRect: geometry.menuRect,
            alignment: geometry.alignment,
            expandsUpward: geometry.expandsUpward,
            contentHeight: size.height
        )
    }
}

/// Captures a `SettingsMoreMenu` trigger's AppKit view for exact window-space positioning
/// and provides a typed inspection hook for native Settings regression tests.
@MainActor
final class SettingsMoreMenuAnchorView: NSView {
    var itemTitles: [String] = []
    var isMenuOpen: Bool = false
    var openAction: (() -> Void)?
    var closeAction: (() -> Void)?
    #if DEBUG
    var hoverAction: ((Bool) -> Void)?
    #endif

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func openMenu() {
        openAction?()
    }

    func closeMenu() {
        closeAction?()
    }

    func resolveWindowPlacement() -> (window: NSWindow, contentView: NSView, rect: CGRect, topInset: CGFloat)? {
        resolveSettingsMenuWindowPlacement()
    }
}

@MainActor
final class SettingsMoreMenuAnchorBox {
    weak var view: SettingsMoreMenuAnchorView?
}

struct SettingsMoreMenuAnchorReader: NSViewRepresentable {
    let box: SettingsMoreMenuAnchorBox
    let titles: [String]
    let isMenuOpen: Bool
    let onOpen: () -> Void
    let onClose: () -> Void
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> SettingsMoreMenuAnchorView {
        let view = SettingsMoreMenuAnchorView()
        update(view)
        return view
    }

    func updateNSView(_ view: SettingsMoreMenuAnchorView, context: Context) {
        update(view)
    }

    private func update(_ view: SettingsMoreMenuAnchorView) {
        box.view = view
        view.itemTitles = titles
        view.isMenuOpen = isMenuOpen
        view.openAction = onOpen
        view.closeAction = onClose
        #if DEBUG
        view.hoverAction = onHover
        #endif
    }
}

/// Count only actions the user can invoke. Keep the original groups and disabled
/// entries when there are enough choices to open a menu.
struct SettingsRowActions: View {
    let items: [SettingsMoreMenuItem]
    var rowTitle: String? = nil
    var alwaysUseMenu = false

    var body: some View {
        let available = items.filter(\.isAvailableAction)
        if !alwaysUseMenu, available.count == 1, let action = available.first {
            SettingsRowActionButton(item: action)
        } else if !available.isEmpty {
            let more = L10n.text("更多操作")
            SettingsMoreMenu(items: items)
                .accessibilityLabel(rowTitle.map { more + " " + $0 } ?? more)
                .help(more)
        }
    }
}

private struct SettingsRowActionButton: View {
    let item: SettingsMoreMenuItem
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        if case .action(let title, let icon, let actionIcon, _, false, let handler) = item {
            Button(action: handler) {
                LauncherActionIconView(
                    icon: actionIcon ?? icon.map { .glyph($0) } ?? .glyph("ellipsis.vertical"),
                    size: SettingsMetrics.rowActionGlyphSize
                )
                .frame(width: SettingsMetrics.rowActionSize, height: SettingsMetrics.rowActionSize)
                .foregroundStyle(ThemeColor.kIconSubtle)
                .settingsRowHoverFill(hovered && enabled)
                .contentShape(DSRadius.shape(DSRadius.sm))
            }
            .buttonStyle(.pressScale)
            .help(title)
            .accessibilityLabel(title)
            .accessibilityIdentifier("settings-row-action-button")
            .onHover { hovered = $0 }
        }
    }
}

/// Shared icon button for Settings row actions; morphs in place into a Liquid Glass floating menu
/// matching `SettingsChoice`.
struct SettingsMoreMenu: View {
    let items: [SettingsMoreMenuItem]
    var triggerIcon = Image(nsImage: MingCute.image("ellipsis.vertical", size: SettingsMetrics.rowActionGlyphSize,
                                                      canvas: SettingsMoreMenuLayout.triggerSize))
    var triggerIdentifier = "settings-more-menu-trigger"
    var menuRows: MenuRowMetrics = .settings
    var roundedTrigger: (size: CGFloat, radius: CGFloat)?
    var aboveTriggerGap: CGFloat? = nil
    var followsLiquidGlassSetting = false
    @State private var hovered = false
    @Environment(\.settingsMoreMenuMotion) private var motion
    @State private var anchorBox = SettingsMoreMenuAnchorBox()
    @State private var activeSessionID: UUID?
    @State private var isPresenting = false
    @State private var isExpanded = false
    @Environment(\.isEnabled) private var enabled

    private var actionTitles: [String] {
        items.compactMap { item in
            if case .action(let title, _, _, _, _, _) = item { return title }
            return nil
        }
    }

    @ViewBuilder private var trigger: some View {
        if aboveTriggerGap != nil {
            Button(action: openMenu) {
                triggerIcon
                    .renderingMode(.template)
                    .foregroundStyle(enabled ? DSColor.Icon.primary : DSColor.Icon.disabled)
                    .padding(.horizontal, 9)
                    .frame(height: DSSizing.floatingToolbarHeight)
                    .interactiveGlassSurface(in: DSRadius.floatingToolbar, followsLiquidGlassSetting: followsLiquidGlassSetting)
            }
            .buttonStyle(.pressScale)
        } else {
            Button(action: openMenu) {
                let size = roundedTrigger?.size ?? SettingsMoreMenuLayout.triggerSize
                let icon = triggerIcon
                    .renderingMode(.template)
                    .foregroundStyle(ThemeColor.kIconSubtle)
                    .frame(width: size, height: size)
                if let roundedTrigger {
                    let shape = RoundedRectangle(cornerRadius: roundedTrigger.radius, style: .circular)
                    icon.settingsRowHoverFill(hovered && enabled, in: shape).contentShape(shape)
                } else {
                    icon.settingsRowHoverFill(hovered && enabled).contentShape(DSRadius.shape(DSRadius.sm))
                }
            }
            .buttonStyle(.pressScale)
        }
    }

    var body: some View {
        trigger
        .onHover(perform: setHovered)
        .modifier(MenuMorphOpacity(.trigger, expanded: isExpanded))
        .allowsHitTesting(!isExpanded)
        .background(
            SettingsMoreMenuAnchorReader(
                box: anchorBox,
                titles: actionTitles,
                isMenuOpen: isPresenting,
                onOpen: openMenu,
                onClose: closeMenu,
                onHover: setHovered
            )
            .allowsHitTesting(false)
        )
        .accessibilityIdentifier(triggerIdentifier)
        .onDisappear {
            if let activeSessionID {
                SettingsMoreMenuPresenter.shared.dismiss(sessionID: activeSessionID, animated: false)
            }
            activeSessionID = nil
            isPresenting = false
        }
    }

    private func setHovered(_ value: Bool) { hovered = value }

    private func openMenu() {
        guard enabled, !items.isEmpty, let anchor = anchorBox.view else { return }
        hovered = false
        activeSessionID = SettingsMoreMenuPresenter.shared.present(
            from: anchor,
            onExpansionChanged: { isExpanded = $0 },
            items: items,
            menuRows: menuRows,
            motion: motion,
            aboveTriggerGap: aboveTriggerGap,
            followsLiquidGlassSetting: followsLiquidGlassSetting,
            onOpenChanged: { open in
                isPresenting = open
                if !open { activeSessionID = nil }
            }
        )
    }

    private func closeMenu() {
        if let activeSessionID {
            SettingsMoreMenuPresenter.shared.dismiss(sessionID: activeSessionID, animated: true)
        }
    }
}

@MainActor @Observable
final class SettingsMoreMenuOverlayModel {
    let id: UUID
    var entries: [SettingsMoreMenuEntry]
    let motion: SettingsMenuMotion
    let aboveTriggerGap: CGFloat?
    let followsLiquidGlassSetting: Bool
    let menuRows: MenuRowMetrics
    let triggerRect: CGRect
    let placement: SettingsMoreMenuPlacement
    let submenuRects: [Int: CGRect]
    private(set) var submenuID: Int?
    @ObservationIgnored private var hoverTask: Task<Void, Never>?
    var hoveredID: Int?
    var highlightedID: Int?
    private(set) var navigation = MoreActionsNavigation()
    var keyboardNavigationActive: Bool = false
    var isExpanded: Bool = false
    var isClosing: Bool = false
    @ObservationIgnored var lastHoveredID: Int?
    let onInvoke: (Int) -> Void
    let onRequestClose: () -> Void

    init(
        id: UUID = UUID(),
        entries: [SettingsMoreMenuEntry],
        triggerRect: CGRect,
        containerSize: CGSize,
        topInset: CGFloat,
        menuRows: MenuRowMetrics = .settings,
        motion: SettingsMenuMotion = .standard,
        aboveTriggerGap: CGFloat? = nil,
        followsLiquidGlassSetting: Bool = false,
        placement: SettingsMoreMenuPlacement? = nil,
        submenuRects: [Int: CGRect] = [:],
        onInvoke: @escaping (Int) -> Void,
        onRequestClose: @escaping () -> Void
    ) {
        self.id = id
        self.entries = entries
        self.motion = motion
        self.aboveTriggerGap = aboveTriggerGap
        self.followsLiquidGlassSetting = followsLiquidGlassSetting
        self.menuRows = menuRows
        self.submenuRects = submenuRects
        self.triggerRect = triggerRect
        // A bottom toolbar stays visible while its choices unfold above it.
        let anchor = aboveTriggerGap.map { triggerRect.offsetBy(dx: 0, dy: -triggerRect.height - $0) } ?? triggerRect
        self.placement = placement ?? SettingsMoreMenuPlacement.compute(
            triggerRect: anchor,
            containerSize: containerSize,
            topInset: topInset,
            entries: entries,
            menuRows: menuRows
        )
        self.onInvoke = onInvoke
        self.onRequestClose = onRequestClose
    }

    var submenuRect: CGRect? { submenuID.flatMap { submenuRects[$0] } }

    var submenuEntries: [SettingsMoreMenuEntry] {
        guard let submenuID else { return [] }
        return entries.first { $0.id == submenuID }?.children ?? []
    }

    func openSubmenu(_ id: Int) {
        guard submenuRects[id] != nil else { return }
        hoverTask?.cancel()
        submenuID = id
        lastHoveredID = nil
        let selected = submenuEntries.first { $0.trailingIcon == "checkmark" }
        let initial = selected ?? submenuEntries.first(where: \.isSelectable)
        highlightedID = keyboardNavigationActive ? initial?.id : nil
    }

    private func closeSubmenu() {
        hoverTask?.cancel()
        highlightedID = submenuID
        lastHoveredID = submenuID
        submenuID = nil
    }

    func hover(_ id: Int, inSubmenu: Bool) {
        hoveredID = id
        lastHoveredID = id
        keyboardNavigationActive = false
        guard !submenuRects.isEmpty else { return }
        hoverTask?.cancel()
        guard !inSubmenu, id != submenuID, submenuID != nil || submenuRects[id] != nil else { return }
        // Give the pointer time to cross adjacent rows on its way into the child.
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self, !self.isClosing else { return }
            if self.submenuRects[id] != nil {
                self.openSubmenu(id)
            } else {
                self.closeSubmenu()
                self.lastHoveredID = id
            }
        }
    }

    func handleSubmenuKey(_ key: UInt16) -> Bool {
        guard !submenuRects.isEmpty else { return false }
        switch key {
        case 123, 53: // Left or Escape
            guard submenuID != nil else { return false }
            closeSubmenu()
            keyboardNavigationActive = true
            return true
        case 124: // Right
            guard submenuID == nil, let id = keyboardNavigationActive ? highlightedID : lastHoveredID,
                  submenuRects[id] != nil else { return false }
            keyboardNavigationActive = true
            openSubmenu(id)
            return true
        default: return false
        }
    }

    private var selectableIDs: [Int] {
        (submenuID == nil ? entries : submenuEntries).filter(\.isSelectable).map(\.id)
    }

    func moveHighlight(delta: Int) {
        hoverTask?.cancel()
        let ids = selectableIDs
        guard !ids.isEmpty else { return }
        let anchorID: Int?
        if keyboardNavigationActive {
            anchorID = highlightedID
        } else if let hovered = lastHoveredID, ids.contains(hovered) {
            anchorID = hovered
        } else {
            anchorID = nil
        }

        let currentPos = anchorID.flatMap(ids.firstIndex(of:))
        guard let nextPosition = MenuSelectionNavigation.clampedIndex(
            current: currentPos, count: ids.count, delta: delta
        ), nextPosition != currentPos || !keyboardNavigationActive else { return }
        keyboardNavigationActive = true
        highlightedID = ids[nextPosition]
        if placement.isScrollable, nextPosition != currentPos {
            navigation.revealFromKeyboard(ids[nextPosition])
        }
    }
}

private struct SettingsMoreMenuOverlayView: View {
    @Bindable var model: SettingsMoreMenuOverlayModel

    var body: some View {
        let placement = model.placement
        ZStack(alignment: .topLeading) {
            Color.clear
            SettingsChoiceSurface(
                isExpanded: model.isExpanded,
                triggerSize: model.triggerRect.size,
                menuSize: placement.menuRect.size,
                alignment: placement.alignment,
                collapsedCornerRadius: model.aboveTriggerGap != nil ? model.triggerRect.height / 2 : nil,
                followsLiquidGlassSetting: model.followsLiquidGlassSetting
            ) {
                menuContainer(entries: model.entries, rect: placement.menuRect)
            }
            .position(x: placement.menuRect.midX, y: placement.menuRect.midY)
            .offset(model.aboveTriggerGap != nil && !model.isExpanded ? collapsedOffset : .zero)

            if model.isExpanded, let rect = model.submenuRect {
                SettingsChoiceSurface(isExpanded: true, triggerSize: .zero, menuSize: rect.size,
                                      alignment: .topLeading, followsLiquidGlassSetting: model.followsLiquidGlassSetting) {
                    menuContainer(entries: model.submenuEntries, rect: rect, isSubmenu: true)
                }
                .position(x: rect.midX, y: rect.midY)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .allowsHitTesting(!model.isClosing)
    }

    private var collapsedOffset: CGSize {
        let menu = model.placement.menuRect
        let trigger = model.triggerRect
        let trailing = model.placement.alignment.horizontal == .trailing
        return CGSize(width: trailing ? trigger.maxX - menu.maxX : trigger.minX - menu.minX,
                      height: model.placement.expandsUpward ? trigger.maxY - menu.maxY : trigger.minY - menu.minY)
    }

    private func menuContainer(entries: [SettingsMoreMenuEntry], rect: CGRect, isSubmenu: Bool = false) -> some View {
        let height = isSubmenu ? rect.height : model.placement.contentHeight ?? rect.height
        return MoreActionsList(viewport: rect.height, listHeight: height, navigation: model.navigation,
                               firstID: entries.first(where: \.isSelectable)?.id ?? 0,
                               lastID: entries.last(where: \.isSelectable)?.id) {
            ActionMenuRows {
                ForEach(entries) { entry in
                    switch entry.kind {
                    case .divider:
                        Rectangle()
                            .fill(ThemeColor.kBorder)
                            .frame(height: SettingsMoreMenuLayout.dividerHeight)
                            .padding(.horizontal, SettingsMoreMenuLayout.dividerHorizontalInset)
                            .frame(height: SettingsMoreMenuLayout.dividerRowHeight)
                            .accessibilityHidden(true)
                    case .action(let title, let disabled, _):
                        row(entry, title: title, disabled: disabled, isSubmenu: isSubmenu)
                    case .submenu(let title, _, _):
                        row(entry, title: title, disabled: false, isSubmenu: false)
                    }
                }
            }
        }
        .frame(width: rect.width, height: rect.height)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(isSubmenu ? "settings-more-submenu" : "settings-more-menu")
    }

    private func row(_ entry: SettingsMoreMenuEntry, title: String, disabled: Bool,
                     isSubmenu: Bool) -> some View {
        let entries = isSubmenu ? model.submenuEntries : model.entries
        let highlighted = model.keyboardNavigationActive ? model.highlightedID : model.hoveredID
        return ActionMenuButton(
            title: title, icon: entry.resolvedActionIcon, disabled: disabled,
            highlighted: model.submenuID == entry.id || highlighted == entry.id,
            tracksHover: false, metrics: model.menuRows, shortcut: entry.shortcut, value: entry.value,
            trailingIcon: entry.trailingIcon, reserveIcon: entries.contains { $0.resolvedActionIcon != nil }
        ) { model.onInvoke(entry.id) }
        .background {
            if model.placement.isScrollable && !disabled {
                MoreActionPointer(index: entry.id, selection: Binding(
                    get: { model.keyboardNavigationActive ? -1 : model.hoveredID ?? -1 },
                    set: { model.hover($0, inSubmenu: isSubmenu) }
                ))
            }
        }
        .onHover { inside in
            guard !disabled, !model.placement.isScrollable else { return }
            if inside {
                model.hover(entry.id, inSubmenu: isSubmenu)
            } else if model.hoveredID == entry.id {
                model.hoveredID = nil
            }
        }
        .menuScrollTarget(MoreActionsRowID(entry.id))
        .accessibilityIdentifier("settings-more-menu-item-\(entry.id)")
    }
}

/// Topmost window overlay hosting a single morphing `SettingsMoreMenu`.
@MainActor
final class SettingsMoreMenuOverlay: NSView {
    let model: SettingsMoreMenuOverlayModel
    private let hostingView: NSHostingView<SettingsMoreMenuOverlayView>

    init(model: SettingsMoreMenuOverlayModel) {
        self.model = model
        self.hostingView = NSHostingView(rootView: SettingsMoreMenuOverlayView(model: model))
        super.init(frame: .zero)
        setAccessibilityIdentifier("settings-more-menu-overlay")
        hostingView.safeAreaRegions = []
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func containsWindowPoint(_ pointInWindow: NSPoint) -> Bool {
        containsSettingsMenuWindowPoint(pointInWindow, menuRect: model.placement.menuRect)
            || model.submenuRect.map { containsSettingsMenuWindowPoint(pointInWindow, menuRect: $0) } == true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !model.isClosing,
              containsSettingsMenuSuperviewPoint(point, menuRect: model.placement.menuRect)
                || model.submenuRect.map({ containsSettingsMenuSuperviewPoint(point, menuRect: $0) }) == true
        else { return nil }
        return super.hitTest(point)
    }
}

@MainActor
final class SettingsMoreMenuPresenter {
    static let shared = SettingsMoreMenuPresenter()

    private let sessions = SettingsMenuSessionController<SettingsMoreMenuOverlay>()

    var activeOverlay: SettingsMoreMenuOverlay? { sessions.activeOverlay }

    @discardableResult
    func present(
        from anchor: SettingsMoreMenuAnchorView,
        onExpansionChanged: @escaping (Bool) -> Void,
        items: [SettingsMoreMenuItem],
        menuRows: MenuRowMetrics = .settings,
        motion: SettingsMenuMotion = .standard,
        aboveTriggerGap: CGFloat? = nil,
        followsLiquidGlassSetting: Bool = false,
        onOpenChanged: @escaping (Bool) -> Void
    ) -> UUID? {
        let entries: [SettingsMoreMenuEntry] = items.enumerated().map { index, item in
            switch item {
            case .divider:
                return SettingsMoreMenuEntry(id: index, kind: .divider)
            case .action(let title, let icon, let actionIcon, let shortcut, let disabled, let handler):
                return SettingsMoreMenuEntry(
                    id: index,
                    kind: .action(title: title, disabled: disabled, handler: handler),
                    icon: icon,
                    actionIcon: actionIcon,
                    shortcut: shortcut
                )
            }
        }
        guard !entries.isEmpty,
              let resolved = anchor.resolveWindowPlacement() else { return nil }

        let sessionID = UUID()
        let model = SettingsMoreMenuOverlayModel(
            id: sessionID,
            entries: entries,
            triggerRect: resolved.rect,
            containerSize: resolved.contentView.bounds.size,
            topInset: resolved.topInset,
            menuRows: menuRows,
            motion: motion,
            aboveTriggerGap: aboveTriggerGap,
            followsLiquidGlassSetting: followsLiquidGlassSetting,
            onInvoke: { [weak self] entryID in
                self?.invoke(entryID: entryID, sessionID: sessionID)
            },
            onRequestClose: { [weak self] in
                self?.dismiss(sessionID: sessionID, animated: true)
            }
        )

        // NSGlassEffectView composites only children of its content holder.
        let container: NSView
        if #available(macOS 26, *), let glass = resolved.contentView as? GlassSurfaceView {
            container = glass.overlayContainerView
        } else {
            container = resolved.contentView
        }
        mount(model: model, window: resolved.window, in: container,
              onExpansionChanged: onExpansionChanged, onOpenChanged: onOpenChanged)
        return sessionID
    }

    func mount(model: SettingsMoreMenuOverlayModel, window: NSWindow, in container: NSView,
               onExpansionChanged: @escaping (Bool) -> Void, onOpenChanged: @escaping (Bool) -> Void) {
        sessions.teardownImmediately()
        SettingsChoicePresenter.shared.dismiss(animated: false)
        let overlay = SettingsMoreMenuOverlay(model: model)
        let session = SettingsMenuSessionController<SettingsMoreMenuOverlay>.Session(
            id: model.id,
            window: window,
            overlay: overlay,
            motion: model.motion,
            isClosing: { model.isClosing },
            setClosing: { model.isClosing = $0 },
            setExpanded: { model.isExpanded = $0; onExpansionChanged($0) },
            containsWindowPoint: { overlay.containsWindowPoint($0) },
            isScrollable: { model.placement.isScrollable },
            shouldIgnoreKeyDown: { false },
            onMoveHighlight: { model.moveHighlight(delta: $0) },
            onConfirm: { _ in
                if let highlightedID = model.highlightedID, model.keyboardNavigationActive {
                    model.onInvoke(highlightedID)
                } else {
                    model.onRequestClose()
                }
                return true
            },
            onDismissed: { onOpenChanged(false) }
        )
        if !model.submenuRects.isEmpty { session.onSubmenuKey = model.handleSubmenuKey }
        sessions.mount(session: session, in: container, onOpenChanged: onOpenChanged)
    }

    func dismiss(sessionID: UUID? = nil, animated: Bool) {
        sessions.dismiss(sessionID: sessionID, animated: animated)
    }

    func invoke(entryID: Int, sessionID: UUID) {
        guard let overlay = activeOverlay, sessions.isActive(sessionID: sessionID),
              !overlay.model.isClosing,
              let entry = (overlay.model.entries + overlay.model.submenuEntries).first(where: { $0.id == entryID }),
              entry.isSelectable else { return }
        switch entry.kind {
        case .submenu:
            overlay.model.openSubmenu(entryID)
        case .action(_, _, let handler):
            dismiss(sessionID: sessionID, animated: true)
            handler()
        case .divider: break
        }
    }
}

import AppKit
import Observation
import SwiftUI
import Theme

enum SettingsMoreMenuItem {
    case action(String, icon: String? = nil, actionIcon: LauncherActionIcon? = nil, disabled: Bool = false, destructive: Bool = false, () -> Void)
    case divider
}

enum SettingsMoreMenuLayout {
    static let triggerSize = SettingsMetrics.rowActionSize
    static let minMenuWidth: CGFloat = 120
    static let dividerRowHeight: CGFloat = 9
    static let dividerHeight: CGFloat = 0.5
    static let dividerHorizontalInset: CGFloat = 6

    static func listHeight(entries: [SettingsMoreMenuEntry], rows: MenuRowMetrics) -> CGFloat {
        let padding = SettingsChoiceLayout.menuPadding * 2
        guard !entries.isEmpty else { return padding + 36 }
        let spacing = CGFloat(entries.count - 1) * SettingsChoiceLayout.rowSpacing
        return entries.reduce(padding + spacing) { height, entry in
            height + (entry.title == nil ? dividerRowHeight : rows.height)
        }
    }
}

struct SettingsMoreMenuEntry: Identifiable {
    enum Kind {
        case action(title: String, disabled: Bool, destructive: Bool, handler: () -> Void)
        case divider
    }

    let id: Int
    let kind: Kind
    var icon: String?
    var actionIcon: LauncherActionIcon?

    var resolvedActionIcon: LauncherActionIcon? {
        actionIcon ?? icon.map { .mingCute($0) }
    }

    var isSelectable: Bool {
        if case .action(_, let disabled, _, _) = kind {
            return !disabled
        }
        return false
    }

    var title: String? {
        if case .action(let title, _, _, _) = kind {
            return title
        }
        return nil
    }
}

struct SettingsMoreMenuPlacement: Equatable {
    let menuRect: CGRect
    let alignment: Alignment
    let expandsUpward: Bool

    @MainActor static func compute(
        triggerRect: CGRect,
        containerSize: CGSize,
        topInset: CGFloat,
        entries: [SettingsMoreMenuEntry],
        searchable: Bool = true,
        menuRows: MenuRowMetrics = .settings
    ) -> SettingsMoreMenuPlacement {
        let margin = SettingsChoiceLayout.edgeMargin
        let available = containerSize.width - margin * 2
        let listHeight = SettingsMoreMenuLayout.listHeight(entries: entries, rows: menuRows)
        let menuWidth: CGFloat
        let naturalHeight: CGFloat
        if searchable {
            menuWidth = MoreActionsLayout.width(available: available)
            naturalHeight = MoreActionsLayout.height(listHeight: listHeight)
        } else {
            let widestTitle = entries.compactMap(\.title).map { title in
                ceil((title as NSString).size(withAttributes: [.font: menuRows.measurementFont]).width)
            }.max() ?? 0
            let iconWidth = entries.contains { $0.resolvedActionIcon != nil } ? menuRows.iconSlotWidth + menuRows.iconSpacing : 0
            let idealWidth = SettingsChoiceLayout.menuPadding * 2 + SettingsChoiceLayout.rowHorizontalPadding * 2
                + iconWidth + widestTitle + 8
            menuWidth = min(available, SettingsChoiceLayout.maxMenuWidth,
                            max(triggerRect.width, SettingsMoreMenuLayout.minMenuWidth, menuRows.minimumWidth, idealWidth))
            naturalHeight = listHeight
        }

        let geometry = SettingsMenuGeometry.resolve(
            triggerRect: triggerRect,
            containerSize: containerSize,
            topInset: topInset,
            menuWidth: menuWidth,
            naturalHeight: naturalHeight
        )
        return SettingsMoreMenuPlacement(
            menuRect: geometry.menuRect,
            alignment: geometry.alignment,
            expandsUpward: geometry.expandsUpward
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

private struct SettingsMoreMenuAnchorReader: NSViewRepresentable {
    let box: SettingsMoreMenuAnchorBox
    let titles: [String]
    let isMenuOpen: Bool
    let onOpen: () -> Void
    let onClose: () -> Void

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
    }
}

/// Shared icon button for Settings row actions; morphs in place into a Liquid Glass floating menu
/// matching `SettingsChoice`.
struct SettingsMoreMenu: View {
    let items: [SettingsMoreMenuItem]
    var triggerIcon = Image(nsImage: MingCute.image("ellipsis.vertical", size: SettingsMetrics.rowActionGlyphSize,
                                                      canvas: SettingsMoreMenuLayout.triggerSize))
    var triggerIdentifier = "settings-more-menu-trigger"
    var searchable = true
    var menuRows: MenuRowMetrics = .settings
    @State private var hovered = false
    @State private var anchorBox = SettingsMoreMenuAnchorBox()
    @State private var activeSessionID: UUID?
    @State private var isPresenting = false
    @Environment(\.isEnabled) private var enabled

    private var actionTitles: [String] {
        items.compactMap { item in
            if case .action(let title, _, _, _, _, _) = item { return title }
            return nil
        }
    }

    var body: some View {
        Button(action: openMenu) {
            triggerIcon
                .renderingMode(.template)
                .foregroundStyle(ThemeColor.kIconSubtle)
        }
        .buttonStyle(.pressless)
        .frame(width: SettingsMoreMenuLayout.triggerSize, height: SettingsMoreMenuLayout.triggerSize)
        .contentShape(Capsule())
        .settingsRowHoverFill(hovered && enabled)
        .onHover { hovered = $0 }
        .opacity(isPresenting ? 0 : 1)
        .allowsHitTesting(!isPresenting)
        .background(
            SettingsMoreMenuAnchorReader(
                box: anchorBox,
                titles: actionTitles,
                isMenuOpen: isPresenting,
                onOpen: openMenu,
                onClose: closeMenu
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

    private func openMenu() {
        guard enabled, !items.isEmpty, let anchor = anchorBox.view else { return }
        hovered = false
        activeSessionID = SettingsMoreMenuPresenter.shared.present(
            from: anchor,
            triggerIcon: triggerIcon,
            items: items,
            searchable: searchable,
            menuRows: menuRows,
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
    let entries: [SettingsMoreMenuEntry]
    let menuRows: MenuRowMetrics
    let triggerRect: CGRect
    let searchable: Bool
    private let initialPlacement: SettingsMoreMenuPlacement
    var searchQuery = "" {
        didSet {
            guard oldValue != searchQuery else { return }
            lastHoveredID = nil
            highlightedID = selectableIDs.first
            keyboardNavigationActive = highlightedID != nil
        }
    }

    var filteredEntries: [SettingsMoreMenuEntry] {
        let search = ActionMenuSearch(searchQuery)
        guard !search.tokens.isEmpty else { return entries }
        var visible: [SettingsMoreMenuEntry] = []
        var divider: SettingsMoreMenuEntry?
        for entry in entries {
            guard let title = entry.title else {
                if !visible.isEmpty { divider = entry }
                continue
            }
            guard search.matches(title) else { continue }
            if let divider { visible.append(divider) }
            divider = nil
            visible.append(entry)
        }
        return visible
    }

    var listHeight: CGFloat {
        SettingsMoreMenuLayout.listHeight(entries: filteredEntries, rows: menuRows)
    }

    var placement: SettingsMoreMenuPlacement {
        guard searchable, !searchQuery.isEmpty else { return initialPlacement }
        // Filtering should never flip the open menu to the other side of its trigger.
        var rect = initialPlacement.menuRect
        let height = min(rect.height, ceil(MoreActionsLayout.height(listHeight: listHeight)))
        if initialPlacement.expandsUpward { rect.origin.y += rect.height - height }
        rect.size.height = height
        return SettingsMoreMenuPlacement(menuRect: rect, alignment: initialPlacement.alignment,
                                         expandsUpward: initialPlacement.expandsUpward)
    }

    var isScrollable: Bool {
        searchable && listHeight + LauncherActionsSearchFooter.totalHeight > placement.menuRect.height
    }
    var highlightedID: Int?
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
        searchable: Bool = true,
        menuRows: MenuRowMetrics = .settings,
        onInvoke: @escaping (Int) -> Void,
        onRequestClose: @escaping () -> Void
    ) {
        self.id = id
        self.entries = entries
        self.menuRows = menuRows
        self.triggerRect = triggerRect
        self.searchable = searchable
        self.initialPlacement = SettingsMoreMenuPlacement.compute(
            triggerRect: triggerRect,
            containerSize: containerSize,
            topInset: topInset,
            entries: entries,
            searchable: searchable,
            menuRows: menuRows
        )
        self.onInvoke = onInvoke
        self.onRequestClose = onRequestClose
    }

    private var selectableIDs: [Int] {
        filteredEntries.filter(\.isSelectable).map(\.id)
    }

    func moveHighlight(delta: Int) {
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

        let nextPosition: Int
        if let anchorID, let currentPos = ids.firstIndex(of: anchorID) {
            nextPosition = (currentPos + delta + ids.count) % ids.count
        } else {
            nextPosition = delta >= 0 ? 0 : ids.count - 1
        }
        keyboardNavigationActive = true
        highlightedID = ids[nextPosition]
    }
}

private struct SettingsMoreMenuRowView: View {
    let id: Int
    let title: String
    let actionIcon: LauncherActionIcon?
    let menuRows: MenuRowMetrics
    let disabled: Bool
    let destructive: Bool
    let isKeyboardHighlighted: Bool
    let onInvoke: (Int) -> Void
    let onHover: (Int) -> Void

    private var foregroundStyle: ThemeColor {
        if destructive {
            return ThemeColor.kTextNegative
        }
        return disabled ? ThemeColor.kTextSubtlest : ThemeColor.kText
    }

    var body: some View {
        Button {
            onInvoke(id)
        } label: {
            HStack(spacing: 0) {
                if let actionIcon {
                    LauncherActionIconView(icon: actionIcon, size: SettingsChoiceLayout.iconSize)
                        .frame(width: menuRows.iconSlotWidth)
                        .padding(.trailing, menuRows.iconSpacing)
                        .foregroundStyle(foregroundStyle)
                        .opacity(destructive && disabled ? 0.45 : (disabled ? 0.45 : 1))
                }
                Text(title)
                    .font(menuRows.font)
                    .foregroundStyle(foregroundStyle)
                    .opacity(destructive && disabled ? 0.45 : 1)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SettingsChoiceLayout.rowHorizontalPadding)
            .frame(height: menuRows.height)
        }
        .buttonStyle(SettingsChoiceRowButtonStyle(keyboardHighlighted: isKeyboardHighlighted))
        .disabled(disabled)
        .focusable(false)
        .onHover { hovering in
            if hovering && !disabled {
                onHover(id)
            }
        }
        .accessibilityLabel(title)
        .accessibilityIdentifier("settings-more-menu-item-\(id)")
    }
}

private struct SettingsMoreMenuOverlayView: View {
    @Bindable var model: SettingsMoreMenuOverlayModel
    let triggerIcon: Image
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var useNativeLiquidGlass: Bool {
        if #available(macOS 26, *) {
            return !SurfaceCompatibility.useLegacyMaterial && !reduceTransparency && contrast != .increased
        }
        return false
    }

    private var morphAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return model.isExpanded ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation
    }

    var body: some View {
        let placement = model.placement
        let targetWidth = model.isExpanded ? placement.menuRect.width : model.triggerRect.width
        let targetHeight = model.isExpanded ? placement.menuRect.height : model.triggerRect.height
        let shape = RoundedRectangle(cornerRadius: SettingsChoiceLayout.menuCornerRadius, style: .continuous)

        ZStack(alignment: .topLeading) {
            Color.clear
            Group {
                if #available(macOS 26, *), useNativeLiquidGlass {
                    GlassEffectContainer {
                        // Keep a single live Liquid Glass surface whose bounds morph smoothly
                        // between the circular trigger and the rounded menu.
                        shape
                            .fill(.clear)
                            .frame(width: targetWidth, height: targetHeight)
                            .glassEffect(.regular, in: shape)
                            .overlay(alignment: placement.alignment) {
                                ZStack(alignment: placement.alignment) {
                                    if model.isExpanded {
                                        menuContainer(placement: placement)
                                            .transition(.opacity)
                                    } else {
                                        collapsedTrigger
                                            .transition(.opacity)
                                    }
                                }
                                .frame(width: targetWidth, height: targetHeight, alignment: placement.alignment)
                                .clipShape(shape)
                            }
                            .glassEffect(.identity)
                    }
                    .frame(width: placement.menuRect.width, height: placement.menuRect.height, alignment: placement.alignment)
                } else {
                    ZStack(alignment: placement.alignment) {
                        if model.isExpanded {
                            menuContainer(placement: placement)
                                .transition(.opacity)
                        } else {
                            collapsedTrigger
                                .transition(.opacity)
                        }
                    }
                    .frame(width: targetWidth, height: targetHeight, alignment: placement.alignment)
                    .clipShape(shape)
                    .nativeGlassBackground(in: shape)
                    .legacyFloatingShadow()
                    .frame(width: placement.menuRect.width, height: placement.menuRect.height, alignment: placement.alignment)
                }
            }
            .position(x: placement.menuRect.midX, y: placement.menuRect.midY)
            .animation(morphAnimation, value: model.isExpanded)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .allowsHitTesting(!model.isClosing)
    }

    private var collapsedTrigger: some View {
        triggerIcon
            .renderingMode(.template)
            .foregroundStyle(ThemeColor.kIconSubtle)
            .frame(width: model.triggerRect.width, height: model.triggerRect.height)
    }

    private func menuContainer(placement: SettingsMoreMenuPlacement) -> some View {
        Group {
            if model.searchable {
                SearchableActionsMenu(
                    query: $model.searchQuery, isPresented: model.isExpanded,
                    height: placement.menuRect.height, listHeight: model.listHeight,
                    selection: model.keyboardNavigationActive ? model.highlightedID : nil,
                    lastID: model.filteredEntries.last?.id, identifier: "settings-more-menu"
                ) { rows }
            } else {
                rows
            }
        }
        .frame(width: placement.menuRect.width, height: placement.menuRect.height)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-more-menu")
    }

    private var rows: some View {
        let entries = model.filteredEntries
        return VStack(alignment: .leading, spacing: SettingsChoiceLayout.rowSpacing) {
            if entries.isEmpty { MoreActionsEmptyRow() }
            ForEach(entries) { entry in
                switch entry.kind {
                case .divider:
                    Rectangle()
                        .fill(ThemeColor.kBorder)
                        .frame(height: SettingsMoreMenuLayout.dividerHeight)
                        .padding(.horizontal, SettingsMoreMenuLayout.dividerHorizontalInset)
                        .frame(height: SettingsMoreMenuLayout.dividerRowHeight)
                        .accessibilityHidden(true)
                case .action(let title, let disabled, let destructive, _):
                    SettingsMoreMenuRowView(
                        id: entry.id,
                        title: title,
                        actionIcon: entry.resolvedActionIcon,
                        menuRows: model.menuRows,
                        disabled: disabled,
                        destructive: destructive,
                        isKeyboardHighlighted: model.keyboardNavigationActive && model.highlightedID == entry.id,
                        onInvoke: model.onInvoke,
                        onHover: { id in
                            model.lastHoveredID = id
                            if model.keyboardNavigationActive {
                                model.keyboardNavigationActive = false
                            }
                        }
                    )
                    .id(MoreActionsRowID(entry.id))
                }
            }
        }
        .padding(.horizontal, model.searchable ? 8 : SettingsChoiceLayout.menuPadding)
        .padding(.vertical, SettingsChoiceLayout.menuPadding)
        .actionArrowCursor()
    }
}

/// Topmost window overlay hosting a single morphing `SettingsMoreMenu`.
@MainActor
final class SettingsMoreMenuOverlay: NSView {
    let model: SettingsMoreMenuOverlayModel
    private let hostingView: NSHostingView<SettingsMoreMenuOverlayView>

    init(model: SettingsMoreMenuOverlayModel, triggerIcon: Image) {
        self.model = model
        self.hostingView = NSHostingView(rootView: SettingsMoreMenuOverlayView(model: model, triggerIcon: triggerIcon))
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
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !model.isClosing, containsSettingsMenuSuperviewPoint(point, menuRect: model.placement.menuRect) else { return nil }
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
        triggerIcon: Image,
        items: [SettingsMoreMenuItem],
        searchable: Bool = true,
        menuRows: MenuRowMetrics = .settings,
        onOpenChanged: @escaping (Bool) -> Void
    ) -> UUID? {
        let entries: [SettingsMoreMenuEntry] = items.enumerated().map { index, item in
            switch item {
            case .divider:
                return SettingsMoreMenuEntry(id: index, kind: .divider)
            case .action(let title, let icon, let actionIcon, let disabled, let destructive, let handler):
                return SettingsMoreMenuEntry(
                    id: index,
                    kind: .action(title: title, disabled: disabled, destructive: destructive, handler: handler),
                    icon: icon,
                    actionIcon: actionIcon
                )
            }
        }
        guard !entries.isEmpty,
              let resolved = anchor.resolveWindowPlacement() else { return nil }

        sessions.teardownImmediately()
        SettingsChoicePresenter.shared.dismiss(animated: false)

        let sessionID = UUID()
        let model = SettingsMoreMenuOverlayModel(
            id: sessionID,
            entries: entries,
            triggerRect: resolved.rect,
            containerSize: resolved.contentView.bounds.size,
            topInset: resolved.topInset,
            searchable: searchable,
            menuRows: menuRows,
            onInvoke: { [weak self] entryID in
                self?.invoke(entryID: entryID, sessionID: sessionID)
            },
            onRequestClose: { [weak self] in
                self?.dismiss(sessionID: sessionID, animated: true)
            }
        )

        let overlay = SettingsMoreMenuOverlay(model: model, triggerIcon: triggerIcon)
        let session = SettingsMenuSessionController<SettingsMoreMenuOverlay>.Session(
            id: sessionID,
            window: resolved.window,
            overlay: overlay,
            isClosing: { model.isClosing },
            setClosing: { model.isClosing = $0 },
            setExpanded: { model.isExpanded = $0 },
            containsWindowPoint: { overlay.containsWindowPoint($0) },
            isScrollable: { model.isScrollable },
            shouldIgnoreKeyDown: { [weak window = resolved.window] in
                model.searchable && (window?.firstResponder as? NSTextView)?.hasMarkedText() == true
            },
            onMoveHighlight: { model.moveHighlight(delta: $0) },
            onConfirm: { [weak self] isSpace in
                if model.searchable && isSpace { return false }
                if model.searchable && !model.filteredEntries.contains(where: \.isSelectable) { return true }
                if let highlightedID = model.highlightedID, model.keyboardNavigationActive {
                    self?.invoke(entryID: highlightedID, sessionID: sessionID)
                } else {
                    self?.dismiss(sessionID: sessionID, animated: true)
                }
                return true
            },
            onDismissed: { onOpenChanged(false) }
        )
        sessions.mount(session: session, in: resolved.contentView, onOpenChanged: onOpenChanged)
        return sessionID
    }

    func dismiss(sessionID: UUID? = nil, animated: Bool) {
        sessions.dismiss(sessionID: sessionID, animated: animated)
    }

    private func invoke(entryID: Int, sessionID: UUID) {
        guard let overlay = activeOverlay, sessions.isActive(sessionID: sessionID),
              !overlay.model.isClosing,
              let entry = overlay.model.filteredEntries.first(where: { $0.id == entryID }),
              case .action(_, let disabled, _, let handler) = entry.kind,
              !disabled else { return }
        dismiss(sessionID: sessionID, animated: true)
        handler()
    }
}

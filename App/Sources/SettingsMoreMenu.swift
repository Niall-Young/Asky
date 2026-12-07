import AppKit
import Observation
import SwiftUI
import Theme

enum SettingsMoreMenuItem {
    case action(String, disabled: Bool = false, destructive: Bool = false, () -> Void)
    case divider
}

enum SettingsMoreMenuLayout {
    static let triggerSize: CGFloat = 28
    static let minMenuWidth: CGFloat = 120
    static let dividerRowHeight: CGFloat = 9
    static let dividerHeight: CGFloat = 0.5
    static let dividerHorizontalInset: CGFloat = 4
}

struct SettingsMoreMenuEntry: Identifiable {
    enum Kind {
        case action(title: String, disabled: Bool, destructive: Bool, handler: () -> Void)
        case divider
    }

    let id: Int
    let kind: Kind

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

    static func compute(
        triggerRect: CGRect,
        containerSize: CGSize,
        topInset: CGFloat,
        entries: [SettingsMoreMenuEntry]
    ) -> SettingsMoreMenuPlacement {
        let margin = SettingsChoiceLayout.edgeMargin
        let rowFont = NSFont.systemFont(ofSize: 13, weight: .medium)
        let widestTitle = entries.compactMap(\.title).map { title in
            ceil((title as NSString).size(withAttributes: [.font: rowFont]).width)
        }.max() ?? 0

        let idealWidth = SettingsChoiceLayout.menuPadding * 2
            + SettingsChoiceLayout.rowHorizontalPadding * 2
            + widestTitle
            + 8

        let maxAllowedWidth = max(
            SettingsMoreMenuLayout.minMenuWidth,
            min(SettingsChoiceLayout.maxMenuWidth, containerSize.width - margin * 2)
        )
        let menuWidth = min(
            maxAllowedWidth,
            max(triggerRect.width, max(SettingsMoreMenuLayout.minMenuWidth, idealWidth))
        )

        let itemHeights: CGFloat = entries.reduce(0) { partial, entry in
            switch entry.kind {
            case .action:
                return partial + SettingsChoiceLayout.rowHeight
            case .divider:
                return partial + SettingsMoreMenuLayout.dividerRowHeight
            }
        }
        let spacingTotal = CGFloat(max(0, entries.count - 1)) * SettingsChoiceLayout.rowSpacing
        let naturalHeight = SettingsChoiceLayout.menuPadding * 2 + itemHeights + spacingTotal

        let topLimit = max(margin, topInset + 8)
        let spaceBelow = max(triggerRect.height, containerSize.height - margin - triggerRect.minY)
        let spaceAbove = max(triggerRect.height, triggerRect.maxY - topLimit)

        let expandsUpward: Bool
        let availableHeight: CGFloat
        if naturalHeight <= spaceBelow || spaceBelow >= spaceAbove {
            expandsUpward = false
            availableHeight = spaceBelow
        } else {
            expandsUpward = true
            availableHeight = spaceAbove
        }

        let maxHeight = min(availableHeight, SettingsChoiceLayout.maxMenuHeight)
        let menuHeight = max(triggerRect.height, min(naturalHeight, maxHeight))

        let horizontal: HorizontalAlignment
        let minX: CGFloat
        if triggerRect.maxX - menuWidth >= margin {
            horizontal = .trailing
            minX = triggerRect.maxX - menuWidth
        } else if triggerRect.minX + menuWidth <= containerSize.width - margin {
            horizontal = .leading
            minX = triggerRect.minX
        } else {
            horizontal = .trailing
            minX = max(margin, min(containerSize.width - margin - menuWidth, triggerRect.maxX - menuWidth))
        }

        let vertical: VerticalAlignment = expandsUpward ? .bottom : .top
        let rawMinY = expandsUpward ? (triggerRect.maxY - menuHeight) : triggerRect.minY
        let minY = max(topLimit, min(containerSize.height - margin - menuHeight, rawMinY))

        return SettingsMoreMenuPlacement(
            menuRect: CGRect(x: round(minX), y: round(minY), width: ceil(menuWidth), height: ceil(menuHeight)),
            alignment: Alignment(horizontal: horizontal, vertical: vertical),
            expandsUpward: expandsUpward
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
        guard let window, let contentView = window.contentView else { return nil }
        let inWindow = convert(bounds, to: nil)
        let inContent = contentView.convert(inWindow, from: nil)
        let swiftUIRect: CGRect
        if contentView.isFlipped {
            swiftUIRect = inContent
        } else {
            swiftUIRect = CGRect(
                x: inContent.minX,
                y: contentView.bounds.height - inContent.maxY,
                width: inContent.width,
                height: inContent.height
            )
        }
        let layoutTopInset = max(0, contentView.bounds.height - window.contentLayoutRect.maxY)
        let topInset = max(layoutTopInset, contentView.safeAreaInsets.top)
        return (window, contentView, swiftUIRect, topInset)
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
    @State private var hovered = false
    @State private var anchorBox = SettingsMoreMenuAnchorBox()
    @State private var activeSessionID: UUID?
    @State private var isPresenting = false
    @Environment(\.isEnabled) private var enabled

    private var actionTitles: [String] {
        items.compactMap { item in
            if case .action(let title, _, _, _) = item { return title }
            return nil
        }
    }

    var body: some View {
        Button(action: openMenu) {
            Image(nsImage: MingCute.image("ellipsis.vertical", size: 15, canvas: 28))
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
        .accessibilityIdentifier("settings-more-menu-trigger")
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
            items: items,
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
    let triggerRect: CGRect
    let placement: SettingsMoreMenuPlacement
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
        onInvoke: @escaping (Int) -> Void,
        onRequestClose: @escaping () -> Void
    ) {
        self.id = id
        self.entries = entries
        self.triggerRect = triggerRect
        self.placement = SettingsMoreMenuPlacement.compute(
            triggerRect: triggerRect,
            containerSize: containerSize,
            topInset: topInset,
            entries: entries
        )
        self.onInvoke = onInvoke
        self.onRequestClose = onRequestClose
    }

    private var selectableIDs: [Int] {
        entries.filter(\.isSelectable).map(\.id)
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
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(foregroundStyle)
                    .opacity(destructive && disabled ? 0.45 : 1)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SettingsChoiceLayout.rowHorizontalPadding)
            .frame(height: SettingsChoiceLayout.rowHeight)
        }
        .buttonStyle(SettingsChoiceRowButtonStyle(keyboardHighlighted: isKeyboardHighlighted))
        .disabled(disabled)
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
        Image(nsImage: MingCute.image("ellipsis.vertical", size: 15, canvas: 28))
            .renderingMode(.template)
            .foregroundStyle(ThemeColor.kIconSubtle)
            .frame(width: model.triggerRect.width, height: model.triggerRect.height)
    }

    private func menuContainer(placement: SettingsMoreMenuPlacement) -> some View {
        VStack(alignment: .leading, spacing: SettingsChoiceLayout.rowSpacing) {
            ForEach(model.entries) { entry in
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
                }
            }
        }
        .padding(SettingsChoiceLayout.menuPadding)
        .actionArrowCursor()
        .frame(width: placement.menuRect.width, height: placement.menuRect.height)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-more-menu")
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
        let local = convert(pointInWindow, from: nil)
        let swiftUIPoint = isFlipped
            ? local
            : CGPoint(x: local.x, y: bounds.height - local.y)
        return model.placement.menuRect.contains(swiftUIPoint)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !model.isClosing else { return nil }
        let local = convert(point, from: superview)
        let swiftUIPoint = isFlipped
            ? local
            : CGPoint(x: local.x, y: bounds.height - local.y)
        guard model.placement.menuRect.contains(swiftUIPoint) else { return nil }
        return super.hitTest(point)
    }
}

@MainActor
final class SettingsMoreMenuPresenter {
    static let shared = SettingsMoreMenuPresenter()

    private final class Session {
        let id: UUID
        weak var window: NSWindow?
        let model: SettingsMoreMenuOverlayModel
        let overlay: SettingsMoreMenuOverlay
        let onDismissed: () -> Void
        var monitor: Any?
        var observers: [NSObjectProtocol] = []

        init(
            model: SettingsMoreMenuOverlayModel,
            window: NSWindow,
            overlay: SettingsMoreMenuOverlay,
            onDismissed: @escaping () -> Void
        ) {
            self.id = model.id
            self.window = window
            self.model = model
            self.overlay = overlay
            self.onDismissed = onDismissed
        }
    }

    private var activeSession: Session?

    var activeOverlay: SettingsMoreMenuOverlay? {
        activeSession?.overlay
    }

    @discardableResult
    func present(
        from anchor: SettingsMoreMenuAnchorView,
        items: [SettingsMoreMenuItem],
        onOpenChanged: @escaping (Bool) -> Void
    ) -> UUID? {
        let entries: [SettingsMoreMenuEntry] = items.enumerated().map { index, item in
            switch item {
            case .divider:
                return SettingsMoreMenuEntry(id: index, kind: .divider)
            case .action(let title, let disabled, let destructive, let handler):
                return SettingsMoreMenuEntry(
                    id: index,
                    kind: .action(title: title, disabled: disabled, destructive: destructive, handler: handler)
                )
            }
        }
        guard !entries.isEmpty,
              let resolved = anchor.resolveWindowPlacement() else { return nil }

        teardownImmediately()
        SettingsChoicePresenter.shared.dismiss(animated: false)

        let window = resolved.window
        let contentView = resolved.contentView

        let sessionID = UUID()
        let model = SettingsMoreMenuOverlayModel(
            id: sessionID,
            entries: entries,
            triggerRect: resolved.rect,
            containerSize: contentView.bounds.size,
            topInset: resolved.topInset,
            onInvoke: { [weak self] entryID in
                self?.invoke(entryID: entryID, sessionID: sessionID)
            },
            onRequestClose: { [weak self] in
                self?.dismiss(sessionID: sessionID, animated: true)
            }
        )

        let overlay = SettingsMoreMenuOverlay(model: model)
        overlay.frame = contentView.bounds
        overlay.autoresizingMask = [.width, .height]
        contentView.addSubview(overlay, positioned: .above, relativeTo: nil)
        contentView.layoutSubtreeIfNeeded()
        overlay.displayIfNeeded()
        CATransaction.flush()

        let session = Session(
            model: model,
            window: window,
            overlay: overlay,
            onDismissed: { onOpenChanged(false) }
        )
        activeSession = session
        onOpenChanged(true)
        installMonitors(for: session)

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            model.isExpanded = true
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + SettingsChoiceLayout.openFrameDelay) { [weak self] in
                guard let self, self.activeSession?.id == sessionID, !model.isClosing else { return }
                withAnimation(SettingsChoiceLayout.openAnimation) {
                    model.isExpanded = true
                }
            }
        }
        return session.id
    }

    func dismiss(sessionID: UUID? = nil, animated: Bool) {
        guard let session = activeSession else { return }
        if let sessionID, session.id != sessionID { return }
        if session.model.isClosing {
            if !animated { teardownImmediately() }
            return
        }

        removeMonitors(for: session)
        let shouldAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !shouldAnimate {
            teardownImmediately()
            return
        }

        session.model.isClosing = true
        withAnimation(SettingsChoiceLayout.closeAnimation) {
            session.model.isExpanded = false
        }
        let closingID = session.id
        DispatchQueue.main.asyncAfter(deadline: .now() + SettingsChoiceLayout.closeTeardownDelay) { [weak self] in
            guard let self, self.activeSession?.id == closingID else { return }
            self.teardownImmediately()
        }
    }

    private func invoke(entryID: Int, sessionID: UUID) {
        guard let session = activeSession, session.id == sessionID, !session.model.isClosing else { return }
        guard let entry = session.model.entries.first(where: { $0.id == entryID }),
              case .action(_, let disabled, _, let handler) = entry.kind,
              !disabled else { return }
        dismiss(sessionID: sessionID, animated: true)
        handler()
    }

    private func teardownImmediately() {
        guard let session = activeSession else { return }
        activeSession = nil
        removeMonitors(for: session)
        session.overlay.removeFromSuperview()
        session.onDismissed()
    }

    private func installMonitors(for session: Session) {
        let sessionID = session.id
        let center = NotificationCenter.default
        if let window = session.window {
            let names: [Notification.Name] = [
                NSWindow.didResignKeyNotification,
                NSWindow.willCloseNotification,
                NSWindow.didResizeNotification,
            ]
            session.observers = names.map { name in
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.dismiss(sessionID: sessionID, animated: false)
                    }
                }
            }
        }

        session.monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]
        ) { [weak self] event in
            let action: Bool = MainActor.assumeIsolated {
                guard let self, let current = self.activeSession, current.id == sessionID,
                      !current.model.isClosing else { return false }
                let sameWindow = event.window != nil && event.window === current.window

                switch event.type {
                case .leftMouseDown, .rightMouseDown:
                    if sameWindow && current.overlay.containsWindowPoint(event.locationInWindow) {
                        return false
                    }
                    self.dismiss(sessionID: sessionID, animated: true)
                    return sameWindow

                case .scrollWheel:
                    if sameWindow && current.overlay.containsWindowPoint(event.locationInWindow) {
                        return true
                    }
                    self.dismiss(sessionID: sessionID, animated: true)
                    return false

                case .keyDown:
                    guard sameWindow || event.window == nil else { return false }
                    switch event.keyCode {
                    case 53: // Escape
                        self.dismiss(sessionID: sessionID, animated: true)
                        return true
                    case 126: // Up arrow
                        current.model.moveHighlight(delta: -1)
                        return true
                    case 125: // Down arrow
                        current.model.moveHighlight(delta: 1)
                        return true
                    case 36, 76, 49: // Return, Keypad Enter, Space
                        if let highlightedID = current.model.highlightedID,
                           current.model.keyboardNavigationActive {
                            self.invoke(entryID: highlightedID, sessionID: sessionID)
                        } else {
                            self.dismiss(sessionID: sessionID, animated: true)
                        }
                        return true
                    case 48: // Tab
                        self.dismiss(sessionID: sessionID, animated: true)
                        return true
                    default:
                        return false
                    }

                default:
                    return false
                }
            }
            return action ? nil : event
        }
    }

    private func removeMonitors(for session: Session) {
        if let monitor = session.monitor {
            NSEvent.removeMonitor(monitor)
            session.monitor = nil
        }
        let center = NotificationCenter.default
        for observer in session.observers {
            center.removeObserver(observer)
        }
        session.observers = []
    }
}

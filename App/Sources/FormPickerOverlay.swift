import AppKit
import SwiftUI
import Theme

enum FormPickerOverlayMetrics {
    static let cornerRadius: CGFloat = 18
    static let edgeMargin: CGFloat = 12
    static let triggerGap: CGFloat = 6
}

/// Observable live value box for morphing picker overlays.
/// Overlay content/trigger closures escape their originating View struct, so capturing a SwiftUI
/// `@Binding` directly can read a stale transaction snapshot while open. Routing reads and writes
/// through this box keeps both the open popover and the parent binding synchronously up to date.
@MainActor @Observable
final class FormPickerValueBox<Value> {
    var value: Value
    @ObservationIgnored private let write: (Value) -> Void

    init(initial: Value, write: @escaping (Value) -> Void) {
        self.value = initial
        self.write = write
    }

    var binding: Binding<Value> {
        Binding(
            get: { self.value },
            set: { [self] newValue in
                self.value = newValue
                self.write(newValue)
            }
        )
    }
}

/// Coordinates in-window Liquid Glass date/time pickers anchored directly to
/// their read-only input-styled trigger button without replacing the trigger.
@MainActor @Observable
final class FormPickerOverlayController {
    weak static var active: FormPickerOverlayController?

    let shell = ChatBubbleAnchorBox()
    private(set) var selectRect: CGRect?
    private(set) var expanded = false
    @ObservationIgnored private weak var selectAnchor: NSView?
    @ObservationIgnored private var selectObservers: [NSObjectProtocol] = []
    private(set) var targetID: String?
    private(set) var sessionID: UUID?
    private(set) var anchorRect: CGRect?
    private(set) var preferredSize: CGSize = .zero
    private(set) var revision: Int = 0
    @ObservationIgnored private var contentBuilder: (() -> AnyView)?
    @ObservationIgnored private var onKeyDown: ((NSEvent) -> Bool)?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private weak var returnFocus: SettingsChoiceAnchorView?
    @ObservationIgnored weak var panelView: NSView?

    var isPresented: Bool { targetID != nil }

    func isOpen(_ id: String) -> Bool {
        targetID == id
    }

    /// Resolve in window coordinates like SettingsChoice, then translate to
    /// the local form overlay exactly once. A combo can change height in place.
    func showSelect(id: String, anchor: NSView, height: CGFloat, minimum: CGFloat,
                    returnFocus: SettingsChoiceAnchorView? = nil,
                    onKeyDown: @escaping (NSEvent) -> Bool, content: @escaping (UUID) -> AnyView) {
        guard let placement = anchor.resolveSettingsMenuWindowPlacement() else { return }
        let bounds = SelectBounds(content: placement.contentView, trigger: placement.rect,
                                  topInset: placement.topInset, form: shell.view)
        let menu = SettingsMenuGeometry.resolveSelect(trigger: placement.rect, bounds: bounds,
                                                       width: placement.rect.width, height: height)
        guard menu.menuRect.height >= minimum else {
            if isOpen(id) { dismiss(animated: false) }
            return
        }
        let origin = shell.view?.resolveSettingsMenuWindowPlacement()?.rect.origin ?? .zero
        let rect = menu.menuRect.offsetBy(dx: -origin.x, dy: -origin.y)
        if isOpen(id) {
            selectRect = rect
            notifyChanged()
            return
        }
        dismiss(animated: false)
        SelectSessions.begin(in: placement.window)
        let token = UUID()
        sessionID = token
        targetID = id
        anchorRect = placement.rect.offsetBy(dx: -origin.x, dy: -origin.y)
        selectRect = rect
        selectAnchor = anchor
        self.returnFocus = returnFocus
        self.onKeyDown = onKeyDown
        contentBuilder = { content(token) }
        Self.active = self
        startMonitoring()
        let center = NotificationCenter.default
        let names = [SelectSessions.willOpen, NSWindow.didResizeNotification, NSWindow.didMoveNotification,
                     NSWindow.didChangeScreenNotification, NSWindow.willCloseNotification]
        func observe(_ name: Notification.Name, _ object: AnyObject) {
            selectObservers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if self?.sessionID == token { self?.dismiss(animated: false) }
                }
            })
        }
        for name in names { observe(name, placement.window) }
        if let clip = anchor.enclosingScrollView?.contentView { observe(NSView.boundsDidChangeNotification, clip) }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            expanded = true
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sessionID == token, self.isPresented else { return }
                withAnimation(SettingsMenuMotion.anchoredSelect.open) { self.expanded = true }
            }
        }
    }

    func toggle(
        id: String,
        anchor: CGRect,
        preferredSize: CGSize,
        returnFocus: SettingsChoiceAnchorView? = nil,
        onKeyDown: ((NSEvent) -> Bool)? = nil,
        content: @escaping () -> AnyView
    ) {
        if targetID == id {
            dismiss(animated: true)
            return
        }

        if selectRect != nil { dismiss(animated: false) }
        let present = {
            self.sessionID = UUID()
            self.targetID = id
            self.anchorRect = anchor
            self.preferredSize = preferredSize
            self.contentBuilder = content
            self.returnFocus = returnFocus
            self.onKeyDown = onKeyDown
            self.revision &+= 1
            Self.active = self
            self.startMonitoring()
        }

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            present()
        } else {
            withAnimation(AnchoredPopoverMotion.openAnimation) {
                present()
            }
        }
    }

    func dismiss(animated: Bool = true, restoringKeyboardFocus: Bool = false) {
        guard let token = sessionID else { return }
        guard isPresented || !animated else { return }
        stopMonitoring()
        if selectRect != nil { targetID = nil }
        returnFocus?.finishMenu(restoringKeyboardFocus: restoringKeyboardFocus)
        returnFocus = nil
        let teardown = {
            self.targetID = nil
            self.sessionID = nil
            self.anchorRect = nil
            self.preferredSize = .zero
            self.contentBuilder = nil
            self.onKeyDown = nil
            if Self.active === self {
                Self.active = nil
            }
        }
        if selectRect != nil {
            // Release input immediately. Keep the content and material alive
            // until this exact session's last transparent frame.
            onKeyDown = nil
            if Self.active === self { Self.active = nil }
            if animated && expanded && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                withAnimation(SettingsMenuMotion.anchoredSelect.close, completionCriteria: .removed) {
                    expanded = false
                } completion: { [weak self] in
                    guard let self, self.sessionID == token, !self.isPresented else { return }
                    self.dismiss(animated: false)
                }
                return
            }
            expanded = false
            selectRect = nil
            selectAnchor = nil
            selectObservers.forEach { NotificationCenter.default.removeObserver($0) }
            selectObservers.removeAll()
            teardown()
        } else if !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            teardown()
        } else {
            withAnimation(AnchoredPopoverMotion.closeAnimation) {
                teardown()
            }
        }
    }

    private func startMonitoring() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                self?.handleLocalEvent(event) == true
            }
            return consumed ? nil : event
        }
    }

    private func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    isolated deinit {
        stopMonitoring()
        selectObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func notifyChanged() {
        revision &+= 1
    }

    func buildContent() -> AnyView? {
        _ = revision
        return contentBuilder?()
    }

    /// Handles mouse, scroll, and keyboard events for an open picker overlay.
    /// Returns `true` when the event should be consumed.
    func handleLocalEvent(_ event: NSEvent) -> Bool {
        guard isPresented, !ScreenshotSelectionOverlaySession.isOverlayVisible else { return false }
        let point = event.locationInWindow
        let window = event.window
        if event.type == .scrollWheel {
            if !contains(point: point, in: window) {
                dismiss(animated: true)
            }
            return false
        }
        if event.type == .keyDown {
            if let onKeyDown {
                // The trigger remains attached while SwiftUI replaces the animated overlay.
                // Nonactivating panels may also receive events without an event.window.
                guard let owner = selectAnchor?.window ?? returnFocus?.window ?? panelView?.window,
                      window === owner || (window == nil && (returnFocus != nil || selectAnchor != nil)),
                      (owner.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
                if selectRect != nil && event.keyCode == 48 {
                    let restore = returnFocus != nil
                    dismiss(restoringKeyboardFocus: restore)
                    return restore
                }
                if onKeyDown(event) { return true }
            }
            guard event.keyCode == 53 else { return false }
            dismiss(animated: true, restoringKeyboardFocus: true)
            return true
        }
        guard event.type == .leftMouseDown || event.type == .rightMouseDown else {
            return false
        }
        if contains(point: point, in: window) {
            return false
        }
        if let anchor = selectAnchor, returnFocus == nil {
            // Keep text selection and the arrow button live in an editable combo.
            if window === anchor.window && anchor.bounds.contains(anchor.convert(point, from: nil)) { return false }
            dismiss()
            return false
        }
        // Clicking the open trigger toggles it closed. Passing that click on would reopen it.
        let onTrigger = returnFocus.map { view in
            window === view.window && view.bounds.contains(view.convert(point, from: nil))
        }
        let consume = onTrigger ?? (window != nil && window === panelView?.window)
        dismiss(animated: true)
        return consume
    }

    private func contains(point: NSPoint, in window: NSWindow?) -> Bool {
        if let selectRect, let host = shell.view, window === host.window {
            return host.containsSettingsMenuWindowPoint(point, menuRect: selectRect)
        }
        guard let view = panelView, window === view.window else { return false }
        return view.bounds.contains(view.convert(point, from: nil))
    }
}

private struct FormPickerOverlayKey: EnvironmentKey {
    static let defaultValue: FormPickerOverlayController? = nil
}

extension EnvironmentValues {
    var formPickerOverlay: FormPickerOverlayController? {
        get { self[FormPickerOverlayKey.self] }
        set { self[FormPickerOverlayKey.self] = newValue }
    }
}

/// Presents the active form date/time picker as an anchored in-window Liquid Glass menu
/// left-aligned to its trigger without replacing or hiding the trigger.
struct FormPickerOverlayPresentation: ViewModifier {
    var controller: FormPickerOverlayController
    var topInset: CGFloat = 12
    var footerHeight: CGFloat = 0
    var onWillOpen: (() -> Void)? = nil

    @State private var measuredSize: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                GeometryReader { geometry in
                    AnchoredOverlayLayout {
                        if let sessionID = controller.sessionID,
                           let trigger = controller.anchorRect, let rect = controller.selectRect {
                            AnchoredSelectSurface(id: sessionID, expanded: controller.expanded,
                                                  trigger: trigger, rect: rect) {
                                FormPickerOverlayContent(controller: controller)
                            }
                            .background(ChatFormControlMarker(id: "form-picker-overlay"))
                            .background(FormPickerViewReader(controller: controller).allowsHitTesting(false))
                            .anchoredOverlayOrigin(rect.origin)
                            .id(sessionID)
                        } else if let sessionID = controller.sessionID, let trigger = controller.anchorRect {
                            let panelSize = effectiveSize
                            let placement = layout(
                                trigger: trigger,
                                panelSize: panelSize,
                                container: geometry.size
                            )
                            let overlapTrigger = CGRect(
                                x: placement.origin.x,
                                y: trigger.minY,
                                width: min(trigger.width, panelSize.width),
                                height: trigger.height
                            )
                            let anchorPoint = AnchoredPopoverMotion.anchor(
                                for: overlapTrigger,
                                menuOrigin: placement.origin,
                                menuSize: panelSize,
                                placedAbove: placement.placedAbove
                            )
                            let shape = RoundedRectangle(
                                cornerRadius: FormPickerOverlayMetrics.cornerRadius,
                                style: .continuous
                            )

                            FormPickerOverlayContent(controller: controller)
                                .nativeGlassBackground(in: shape)
                                .legacyFloatingShadow()
                                .background(ChatFormControlMarker(id: "form-picker-overlay"))
                                .background(FormPickerViewReader(controller: controller).allowsHitTesting(false))
                                .fixedSize()
                                .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
                                    if abs(newSize.width - effectiveSize.width) > 1
                                        || abs(newSize.height - effectiveSize.height) > 1 {
                                        measuredSize = newSize
                                    }
                                }
                                .anchoredOverlayOrigin(placement.origin)
                                .transition(
                                    AnchoredPopoverMotion.transition(
                                        anchor: anchorPoint,
                                        placedAbove: placement.placedAbove,
                                        reduceMotion: reduceMotion
                                    )
                                )
                                .id(sessionID)
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                }
                .allowsHitTesting(controller.isPresented)
                .zIndex(20)
            }
            .onChange(of: controller.sessionID) { _, newSession in
                measuredSize = .zero
                if newSession != nil {
                    onWillOpen?()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
                guard !ScreenshotSelectionOverlaySession.isOverlayVisible else { return }
                if let owner = controller.shell.view?.window ?? controller.panelView?.window,
                   event.object as? NSWindow === owner {
                    controller.dismiss(animated: false)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
                if let owner = controller.shell.view?.window ?? controller.panelView?.window,
                   event.object as? NSWindow === owner {
                    controller.dismiss(animated: false)
                }
            }
            .onDisappear {
                controller.dismiss(animated: false)
            }
    }

    private var effectiveSize: CGSize {
        if measuredSize.width > 0, measuredSize.height > 0 {
            return measuredSize
        }
        return controller.preferredSize
    }

    private func layout(trigger: CGRect, panelSize: CGSize, container: CGSize) -> (origin: CGPoint, placedAbove: Bool) {
        let edgeMargin = FormPickerOverlayMetrics.edgeMargin
        let gap = FormPickerOverlayMetrics.triggerGap
        let topLimit = max(edgeMargin, topInset)
        let bottomLimit = container.height - max(edgeMargin, footerHeight)

        // Left-align with the trigger's leading edge, clamping inside the window bounds.
        let maxX = max(edgeMargin, container.width - edgeMargin - panelSize.width)
        let x = min(max(edgeMargin, trigger.minX), maxX)

        // Open directly below the trigger; flip above when space below is insufficient and above has more room.
        let spaceBelow = bottomLimit - (trigger.maxY + gap)
        let spaceAbove = (trigger.minY - gap) - topLimit
        let maxY = max(topLimit, bottomLimit - panelSize.height)
        // Short launcher forms can fit a calendar beside the field without hiding the field or Save.
        if footerHeight > 0, panelSize.height > max(spaceAbove, spaceBelow) {
            let left = trigger.minX - gap - panelSize.width
            let right = trigger.maxX + gap
            if left >= edgeMargin || right <= maxX {
                let y = min(max(topLimit, trigger.midY - panelSize.height / 2), maxY)
                return (CGPoint(x: round(left >= edgeMargin ? left : right), y: round(y)), false)
            }
        }
        let placedAbove: Bool
        let rawY: CGFloat
        if panelSize.height <= spaceBelow || spaceBelow >= spaceAbove {
            placedAbove = false
            rawY = trigger.maxY + gap
        } else {
            placedAbove = true
            rawY = trigger.minY - gap - panelSize.height
        }
        let y = min(max(topLimit, rawY), maxY)

        return (CGPoint(x: round(x), y: round(y)), placedAbove)
    }
}

private struct FormPickerOverlayContent: View {
    var controller: FormPickerOverlayController

    var body: some View {
        let _ = controller.revision
        if let content = controller.buildContent() {
            content
        }
    }
}

private struct FormPickerViewReader: NSViewRepresentable {
    let controller: FormPickerOverlayController

    func makeNSView(context: Context) -> NSView {
        let view = PassiveView()
        controller.panelView = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        controller.panelView = view
    }

    private final class PassiveView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Visual content of a date/time picker trigger styled identically to Asky's form input surface.
struct ChatFormPickerTriggerContent<Icon: View>: View {
    let text: String
    var unitSuffix: String? = nil
    let active: Bool
    var highlighted: Bool = false
    @ViewBuilder let icon: () -> Icon

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 6) {
            Text(text)
                .font(.system(size: 14).monospacedDigit())
                .foregroundStyle(active ? ThemeColor.kText : ThemeColor.kTextSubtle)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let unitSuffix, !unitSuffix.isEmpty {
                Text(unitSuffix)
                    .font(.system(size: 12))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
            }

            icon()
                .foregroundStyle(ThemeColor.kIcon.color(for: scheme))
        }
        .settingsInputSurface(scheme: scheme, focused: highlighted && active)
    }
}

/// Read-only trigger button keeping Asky's input-field styling, opening an anchored
/// Liquid Glass picker menu left-aligned to the field when activated.
struct ChatFormPickerTrigger<Icon: View>: View {
    let text: String
    var unitSuffix: String? = nil
    var maxWidth: CGFloat? = nil
    let isOpen: Bool
    let active: Bool
    let fieldLabel: String
    let fieldMarkerID: String
    let pickerID: String
    let anchorBox: ChatBubbleAnchorBox
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        Button(action: action) {
            ChatFormPickerTriggerContent(
                text: text,
                unitSuffix: unitSuffix,
                active: active,
                // Only an open picker draws the border; hovering must not change this control.
                highlighted: isOpen,
                icon: icon
            )
            .contentShape(RoundedRectangle(cornerRadius: ChatFormMetrics.controlCornerRadius, style: .continuous))
        }
        .buttonStyle(.pressless)
        .disabled(!active)
        .frame(maxWidth: maxWidth ?? .infinity, alignment: .leading)
        .background(ChatFormControlMarker(id: fieldMarkerID))
        .background(ChatFormControlMarker(id: pickerID, trigger: active ? action : nil))
        .background(ChatBubbleAnchorReader(box: anchorBox).allowsHitTesting(false))
        .actionArrowCursor(enabled: active)
        .accessibilityLabel(fieldLabel)
        .accessibilityValue(unitSuffix.map { "\(text) \($0)" } ?? text)
        .accessibilityIdentifier(pickerID)
    }
}

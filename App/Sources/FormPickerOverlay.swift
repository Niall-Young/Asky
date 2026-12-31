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

/// Coordinates Launcher child panels and the transcript’s in-window pickers.
@MainActor @Observable
final class FormPickerOverlayController {
    weak static var active: FormPickerOverlayController?

    let shell = ChatBubbleAnchorBox()
    private(set) var selectRect: CGRect?
    private(set) var expanded = false
    @ObservationIgnored private weak var selectAnchor: NSView?
    @ObservationIgnored private(set) weak var popover: FormPopoverPanel?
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

    private func beginPanel(id: String, anchor: NSView, scheme: ColorScheme) -> FormPopoverPanel {
        dismiss(animated: false)
        if let owner = anchor.window { SelectSessions.begin(in: owner) }
        let token = UUID()
        let panel = FormPopoverPanel(anchor: anchor, scheme: scheme) { [weak self] in
            if self?.sessionID == token { self?.dismiss(animated: false) }
        }
        sessionID = token
        targetID = id
        popover = panel
        selectAnchor = anchor
        Self.active = self
        startMonitoring()
        return panel
    }

    func togglePicker(id: String, anchor: NSView, scheme: ColorScheme, glassOverride: Bool?,
                      preferredSize: CGSize, cornerRadius: CGFloat = FormPickerOverlayMetrics.cornerRadius, content: some View) {
        guard !isOpen(id) else { dismiss(animated: false); return }
        let panel = beginPanel(id: id, anchor: anchor, scheme: scheme)
        let (surface, host) = pickerSurface(scheme: scheme, glassOverride: glassOverride,
                                            preferredSize: preferredSize, radius: cornerRadius, content: content)
        panel.resize(to: host.frame.size)
        panel.contentView = surface
        panelView = host
        panel.attach()
    }

    func pickerSurface(scheme: ColorScheme, glassOverride: Bool?, preferredSize: CGSize,
                       radius: CGFloat, content: some View) -> (surface: NSView, host: NSView) {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let host = FirstMouseHostingView(rootView: content.fixedSize()
            .background(ChatFormControlMarker(id: "form-picker-overlay"))
            .windowSurfaceBackground(in: shape)
            .environment(\.formPickerOverlay, self)
            .environment(\.colorScheme, scheme)
            .environment(\.dsGlassOverride, glassOverride))
        // LazyVGrid underestimates a six-week month until its rows are mounted.
        let measured = host.fittingSize
        let size = CGSize(width: max(measured.width, preferredSize.width), height: max(measured.height, preferredSize.height))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: size)
        if glassOverride == false {
            let fallback = LegacySurfaceContainerView(frame: host.frame)
            fallback.install(host, cornerRadius: radius)
            return (fallback, host)
        }
        return (WindowSurface.glassContentView(host, cornerRadius: radius), host)
    }

    func showSelect(id: String, scheme: ColorScheme, glassOverride: Bool?, anchor: NSView, height: CGFloat, minimum: CGFloat,
                    returnFocus: SettingsChoiceAnchorView? = nil,
                    onKeyDown: @escaping (NSEvent) -> Bool, content: @escaping (UUID) -> AnyView) {
        guard let placement = anchor.resolveSettingsMenuWindowPlacement() else { return }
        let bounds = SelectBounds(content: placement.contentView, trigger: placement.rect,
                                  topInset: placement.topInset, form: shell.view)
        let menu = SettingsMenuGeometry.resolveSelect(trigger: placement.rect, bounds: bounds,
                                                       width: placement.rect.width, height: height)
        let rect = menu.menuRect
        guard rect.height >= minimum else {
            if isOpen(id) { dismiss(animated: false) }
            return
        }
        if isOpen(id) {
            selectRect = rect
            popover?.resize(to: rect.size)
            notifyChanged()
            return
        }
        let panel = beginPanel(id: id, anchor: anchor, scheme: scheme)
        guard let token = sessionID else { return }
        anchorRect = placement.rect
        selectRect = rect
        self.returnFocus = returnFocus
        self.onKeyDown = onKeyDown
        contentBuilder = { content(token) }
        let host = FirstMouseHostingView(rootView: FormSelectContent(controller: self)
            .environment(\.colorScheme, scheme)
            .environment(\.dsGlassOverride, glassOverride))
        host.sizingOptions = []
        panel.resize(to: rect.size)
        panel.contentView = host
        panelView = host
        returnFocus?.finishMenu(restoringKeyboardFocus: false)
        panel.attach()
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
        content: @escaping () -> AnyView
    ) {
        if targetID == id {
            dismiss(animated: true)
            return
        }

        if popover != nil { dismiss(animated: false) }
        let present = {
            self.sessionID = UUID()
            self.targetID = id
            self.anchorRect = anchor
            self.preferredSize = preferredSize
            self.contentBuilder = content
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
        if selectRect != nil {
            targetID = nil
            popover?.ignoresMouseEvents = true
        }
        returnFocus?.finishMenu(restoringKeyboardFocus: restoringKeyboardFocus)
        returnFocus = nil
        let teardown = {
            self.targetID = nil
            self.sessionID = nil
            self.anchorRect = nil
            self.preferredSize = .zero
            self.popover?.detach()
            self.popover = nil
            self.selectAnchor = nil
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
            teardown()
        } else if popover != nil || !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            teardown()
        } else {
            withAnimation(AnchoredPopoverMotion.closeAnimation) {
                teardown()
            }
        }
    }

    private func startMonitoring() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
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
        popover?.detach()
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
        handleLocalEvent(event, in: event.window)
    }

    func handleLocalEvent(_ event: NSEvent, in window: NSWindow?) -> Bool {
        guard isPresented, !ScreenshotSelectionOverlaySession.isOverlayVisible else { return false }
        let point = event.locationInWindow
        if event.type == .scrollWheel {
            if !contains(point: point, in: window) {
                dismiss(animated: true)
            }
            return false
        }
        if event.type == .keyDown {
            if let panel = popover, (panel.firstResponder as? NSTextView)?.hasMarkedText() == true {
                return panel.editSearch(event)
            }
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
                if event.keyCode != 53 { return popover?.editSearch(event) == true }
            }
            guard event.keyCode == 53 else { return false }
            dismiss(animated: true, restoringKeyboardFocus: true)
            return true
        }
        guard [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) else {
            return false
        }
        if contains(point: point, in: window) {
            return false
        }
        if let anchor = selectAnchor, selectRect == nil {
            let clickedTrigger = window === anchor.window && anchor.bounds.contains(anchor.convert(point, from: nil))
            dismiss(animated: false)
            return clickedTrigger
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
        if let popover { return window === popover }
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
    var onWillOpen: (() -> Void)? = nil

    @State private var measuredSize: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                GeometryReader { geometry in
                    AnchoredOverlayLayout {
                        if let sessionID = controller.sessionID, controller.selectRect == nil,
                           let trigger = controller.anchorRect {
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
                                .fixedSize()
                                .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
                                    if newSize != measuredSize { measuredSize = newSize }
                                }
                                .nativeGlassBackground(in: shape)
                                .legacyFloatingShadow()
                                .background(ChatFormControlMarker(id: "form-picker-overlay"))
                                .background(FormPickerViewReader(controller: controller).allowsHitTesting(false))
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
        let bottomLimit = container.height - edgeMargin

        // Left-align with the trigger's leading edge, clamping inside the window bounds.
        let maxX = max(edgeMargin, container.width - edgeMargin - panelSize.width)
        let x = min(max(edgeMargin, trigger.minX), maxX)

        // Open directly below the trigger; flip above when space below is insufficient and above has more room.
        let spaceBelow = bottomLimit - (trigger.maxY + gap)
        let spaceAbove = (trigger.minY - gap) - topLimit
        let maxY = max(topLimit, bottomLimit - panelSize.height)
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

private struct FormSelectContent: View {
    let controller: FormPickerOverlayController

    var body: some View {
        if let id = controller.sessionID, let trigger = controller.anchorRect, let rect = controller.selectRect {
            AnchoredSelectSurface(id: id, expanded: controller.expanded, trigger: trigger, rect: rect) {
                FormPickerOverlayContent(controller: controller)
            }
            .background(ChatFormControlMarker(id: "form-picker-overlay"))
        }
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

    @Environment(\.launcherFormLayout) private var layout

    var body: some View {
        if layout != nil {
            label.launcherFieldSurface(focused: highlighted && active)
        } else {
            label.settingsInputSurface(scheme: scheme, focused: highlighted && active)
        }
    }

    private var label: some View {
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

    @Environment(\.launcherFormLayout) private var layout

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
        .frame(maxWidth: layout == .columns ? .infinity : maxWidth ?? .infinity, alignment: .leading)
        .background(ChatFormControlMarker(id: fieldMarkerID))
        .background(ChatFormControlMarker(id: pickerID, trigger: active ? action : nil))
        .background(ChatBubbleAnchorReader(box: anchorBox).allowsHitTesting(false))
        .actionArrowCursor(enabled: active)
        .accessibilityLabel(fieldLabel)
        .accessibilityValue(unitSuffix.map { "\(text) \($0)" } ?? text)
        .accessibilityIdentifier(pickerID)
    }
}

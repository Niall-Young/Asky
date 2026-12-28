import AppKit
import SwiftUI
import Theme

#if DEBUG
@MainActor enum SettingsFileSelectionFixture {
    static var url: URL?
}
#endif

extension NSSavePanel {
    /// Single-selection settings pickers share the same cancellation and window fallback.
    func beginSettingsSelection(_ onSelect: @escaping @MainActor (URL) -> Void) {
        #if DEBUG
        if let url = SettingsFileSelectionFixture.url { onSelect(url); return }
        #endif
        let completion: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = self.url else { return }
            onSelect(url)
        }
        if let window = NSApp.keyWindow {
            if window.attachedSheet == nil {
                beginSheetModal(for: window, completionHandler: completion)
            } else if !(window.attachedSheet is NSSavePanel) {
                begin(completionHandler: completion)
            }
        } else {
            begin(completionHandler: completion)
        }
    }
}

extension View {
    /// Present above the entire settings split view, including its sidebar.
    func settingsDialog<Dialog: View>(isPresented: Bool, @ViewBuilder content: () -> Dialog) -> some View {
        background(SettingsDialogAnchor(content: isPresented ? AnyView(content()) : nil))
    }

    func settingsDialogSurface(width: CGFloat) -> some View {
        modifier(SettingsDialogSurface(width: width))
    }
}

/// Shared layout for centered Settings dialogs: circular close header, body, and trailing native actions.
struct SettingsDialogScaffold<Content: View>: View {
    let title: String
    let width: CGFloat
    let primaryTitle: String
    var primaryDisabled: Bool = false
    let primaryAction: () -> Void
    let cancelTitle: String
    let close: () -> Void
    var leadingLink: SettingsDialogLink?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsDialogHeader(title: title, close: close)
            content
                .alignHorizontalFormLabels()
                .padding(.top, 16)
            SettingsDialogActions(
                primaryTitle: primaryTitle,
                primaryDisabled: primaryDisabled,
                primaryAction: primaryAction,
                cancelTitle: cancelTitle,
                cancelAction: close,
                leadingLink: leadingLink
            )
            .padding(.top, 20)
        }
        .settingsDialogSurface(width: width)
        .onExitCommand(perform: close)
    }
}

/// Shared title bar for centered Settings dialogs, mirroring the circular glass close chrome.
struct SettingsDialogHeader: View {
    let title: String
    let close: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ThemeColor.kText)
                .lineLimit(1)
            Spacer(minLength: 0)
            SettingsDialogCloseButton(action: close)
        }
        .frame(minHeight: 28)
    }
}

struct SettingsDialogLink: View {
    enum Style { case link, button(loading: Bool) }
    let title: String
    let identifier: String
    var disabled: Bool = false
    var style: Style = .link
    let action: () -> Void

    var body: some View {
        Group {
            switch style {
            case .button(let loading):
                SettingsButton(title, isLoading: loading, minimumWidth: 76, action: action)
            case .link:
                Button(action: action) {
                    Text(title)
                        .foregroundStyle(disabled ? ThemeColor.kTextSubtlest : ThemeColor.kText)
                        .frame(height: AppDialogLayout.cardButtonHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
            }
        }
        .disabled(disabled)
        .accessibilityIdentifier(identifier)
    }
}

/// Optional leading link with cancel and primary actions on the right.
struct SettingsDialogActions: View {
    let primaryTitle: String
    var primaryDisabled: Bool = false
    let primaryAction: () -> Void
    let cancelTitle: String
    let cancelAction: () -> Void
    var leadingLink: SettingsDialogLink?

    var body: some View {
        HStack(spacing: AppDialogLayout.cardButtonRowSpacing) {
            leadingLink
            Spacer(minLength: 0)
            SettingsDialogActionButton(cancelTitle, prominent: false, keyEquivalent: "\u{1b}", action: cancelAction)
                .accessibilityLabel(cancelTitle)
            SettingsDialogActionButton(primaryTitle, prominent: true, keyEquivalent: "\r", action: primaryAction)
                .disabled(primaryDisabled)
                .accessibilityLabel(primaryTitle)
        }
    }
}

private struct SettingsDialogCloseButton: View {
    static let accessibilityID = "settings-dialog-close"
    let action: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if #available(macOS 26, *), SurfaceCompatibility.supportsLiquidGlass,
           !reduceTransparency, contrast != .increased {
            SettingsDialogNativeGlassCloseButton(action: action)
        } else {
            SettingsDialogLegacyCloseButton(action: action)
        }
    }
}

@available(macOS 26, *)
private struct SettingsDialogNativeGlassCloseButton: NSViewRepresentable {
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.press))
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.setAccessibilityIdentifier(SettingsDialogCloseButton.accessibilityID)
        button.setAccessibilityLabel(NSLocalizedString("关闭", comment: ""))
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        button.image = MingCute.image("xmark", size: 12.5)
        button.setAccessibilityLabel(NSLocalizedString("关闭", comment: ""))
        button.bezelStyle = .glass
        button.borderShape = .circle
        button.tintProminence = .none
        button.isBordered = true
        button.controlSize = .regular
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSButton, context: Context) -> CGSize? {
        CGSize(width: 28, height: 28)
    }

    @MainActor
    final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func press() { action() }
    }
}

private struct SettingsDialogLegacyCloseButton: NSViewRepresentable {
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    func makeNSView(context: Context) -> LegacyCompatibleButton {
        let button = LegacyCompatibleButton(title: "", target: context.coordinator, action: #selector(Coordinator.press))
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.isBordered = false
        button.setAccessibilityIdentifier(SettingsDialogCloseButton.accessibilityID)
        button.setAccessibilityLabel(NSLocalizedString("关闭", comment: ""))
        return button
    }

    func updateNSView(_ button: LegacyCompatibleButton, context: Context) {
        context.coordinator.action = action
        let icon = MingCute.image("xmark", size: 12.5)
        button.image = icon
        button.setAccessibilityLabel(NSLocalizedString("关闭", comment: ""))
        button.isBordered = false
        button.legacyIcon = icon
        button.legacyScheme = scheme
        button.legacyRole = .closeCircle
        button.controlSize = .regular
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LegacyCompatibleButton, context: Context) -> CGSize? {
        CGSize(width: 28, height: 28)
    }

    @MainActor
    final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func press() { action() }
    }
}

private struct SettingsDialogActionButton: View {
    let title: String
    let prominent: Bool
    let keyEquivalent: String
    let action: () -> Void

    init(_ title: String, prominent: Bool, keyEquivalent: String = "", action: @escaping () -> Void) {
        self.title = title
        self.prominent = prominent
        self.keyEquivalent = keyEquivalent
        self.action = action
    }

    var body: some View {
        AppDialogActionButton(
            title,
            role: prominent ? .prominent : .neutral,
            solid: true,
            keyEquivalent: keyEquivalent,
            sizing: .deterministic(
                glassPadding: 36,
                legacyPadding: 36,
                minWidth: 76,
                glassHeight: AppDialogLayout.cardButtonHeight,
                legacyHeight: AppDialogLayout.cardButtonHeight
            ),
            action: action
        )
    }
}

private struct SettingsDialogSurface: ViewModifier {
    let width: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 20)
            .frame(width: width)
            .font(.system(size: 14))
            .foregroundStyle(ThemeColor.kText)
            .tint(SolidWindowPalette.actionFill(scheme))
            .modifier(SettingsDialogBackground(cornerRadius: 24))
    }
}

/// Opaque surface for settings editors and the avatar picker.
struct SettingsDialogBackground: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                shape.fill(SolidWindowPalette.settingsDialogBackground(scheme))
                    .shadow(
                        color: Color.black.opacity(scheme == .dark ? 0.45 : 0.14),
                        radius: 22,
                        x: 0,
                        y: 10
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay {
                shape.strokeBorder(
                    SolidWindowPalette.settingsDialogBorder(scheme, contrast: contrast),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

private struct SettingsDialogAnchor: NSViewRepresentable {
    let content: AnyView?

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        // The separate hosting view otherwise loses the presenter's toast model and input styling.
        view.dialog = content.map { AnyView($0.environment(\.self, context.environment)) }
        view.updateDialog()
    }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.removeDialog() }

    final class Anchor: NSView {
        var dialog: AnyView?
        private var overlay: SettingsDialogOverlay?
        private weak var previousResponder: NSResponder?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateDialog()
        }

        func updateDialog() {
            guard let dialog, let window, let container = window.contentView else {
                removeDialog()
                return
            }
            if let overlay {
                overlay.card.rootView = dialog
                return
            }
            if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
                previousResponder = editor.delegate as? NSView
            } else {
                previousResponder = window.firstResponder
            }
            let overlay = SettingsDialogOverlay(content: dialog)
            self.overlay = overlay
            overlay.frame = container.bounds
            overlay.autoresizingMask = [.width, .height]
            container.addSubview(overlay)
            container.layoutSubtreeIfNeeded()
            // Give the native field focus after SwiftUI has created its AppKit controls.
            DispatchQueue.main.async { [weak self, weak overlay] in
                guard let self, let overlay, self.overlay === overlay else { return }
                window.makeFirstResponder(overlay.initialFocusControl ?? overlay)
                overlay.scheduleCursorRefresh()
            }
        }

        func removeDialog() {
            guard let overlay else { return }
            let window = overlay.window
            overlay.removeFromSuperview()
            self.overlay = nil
            if let view = previousResponder as? NSView, view.window === window {
                window?.makeFirstResponder(view)
            } else {
                window?.makeFirstResponder(nil)
            }
            previousResponder = nil
        }
    }
}

/// A full-window hit target with a naturally sized card at the window's center.
final class SettingsDialogOverlay: NSView {
    let card: NSHostingView<AnyView>
    private var cursorTrackingArea: NSTrackingArea?
    private var cursorRefreshPending = false

    init(content: AnyView) {
        card = NSHostingView(rootView: content)
        super.init(frame: .zero)
        setAccessibilityIdentifier("settings-dialog-overlay")
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorTrackingArea { removeTrackingArea(cursorTrackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.cursorUpdate, .mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        cursorTrackingArea = area
        scheduleCursorRefresh()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .arrow)
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCursor(at: event.locationInWindow)
        scheduleCursorRefresh()
    }

    override func mouseEntered(with event: NSEvent) {
        updateCursor(at: event.locationInWindow)
        scheduleCursorRefresh()
    }

    override func mouseMoved(with event: NSEvent) {
        updateCursor(at: event.locationInWindow)
        scheduleCursorRefresh()
    }

    override func mouseExited(with event: NSEvent) {
        scheduleCursorRefresh()
    }

    func scheduleCursorRefresh() {
        guard !cursorRefreshPending else { return }
        cursorRefreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.cursorRefreshPending = false
            self.refreshCursorForCurrentMouseLocation()
        }
    }

    private func refreshCursorForCurrentMouseLocation() {
        guard let window, window.isVisible else { return }
        let screenPoint = NSEvent.mouseLocation
        let topWindowNumber = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
        guard topWindowNumber == window.windowNumber else { return }
        let locationInWindow = window.convertPoint(fromScreen: screenPoint)
        updateCursor(at: locationInWindow)
    }

    private func updateCursor(at locationInWindow: NSPoint) {
        cursor(at: locationInWindow)?.set()
    }

    func cursor(at locationInWindow: NSPoint) -> NSCursor? {
        guard let window, let content = window.contentView,
              bounds.contains(convert(locationInWindow, from: nil)) else { return nil }
        if let cursor = ActionArrowCursor.CursorView.cursor(at: locationInWindow, in: window, above: self) {
            return cursor
        }
        guard let hit = content.hitTest(locationInWindow),
              hit === self || hit.isDescendant(of: self) else { return nil }
        return isTextCursorTarget(hit) ? .iBeam : .arrow
    }

    private func isTextCursorTarget(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let candidate = current, candidate !== self {
            if let textView = candidate as? NSTextView,
               textView.isEditable || textView.isSelectable {
                return true
            }
            if let textField = candidate as? NSTextField,
               textField.isEditable || textField.isSelectable {
                return true
            }
            current = candidate.superview
        }
        return false
    }

    func moveFocus(backwards: Bool) {
        let controls = keyControls
        guard !controls.isEmpty, let window else { return }
        let responder: NSResponder? = (window.firstResponder as? NSTextView).flatMap {
            $0.isFieldEditor ? $0.delegate as? NSResponder : $0
        } ?? window.firstResponder
        let current = controls.firstIndex { $0 === responder }
        let next = current.map { ($0 + (backwards ? -1 : 1) + controls.count) % controls.count }
            ?? (backwards ? controls.count - 1 : 0)
        window.makeFirstResponder(controls[next])
    }

    var initialFocusControl: NSView? {
        // A choice-only dialog should not start with keyboard focus on Cancel.
        keyControls.first { ($0 as? NSTextField)?.isEditable == true || $0 is NSTextView }
    }

    var keyControls: [NSView] {
        func collect(_ view: NSView) -> [NSView] {
            if let editor = view as? NSTextView, editor.isEditable, !editor.isFieldEditor,
               editor.acceptsFirstResponder, !editor.isHidden { return [editor] }
            if view.acceptsFirstResponder, !view.isHidden,
               let control = view as? NSControl, control.isEnabled { return [view] }
            return view.subviews.flatMap(collect)
        }
        return collect(card)
    }
}

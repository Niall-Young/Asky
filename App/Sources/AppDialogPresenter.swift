import AppKit
import Observation
import SwiftUI
import ToolService

/// Shared geometry and spacing tokens for all alert and confirmation dialogs.
enum AppDialogLayout {
    static let cornerRadius: CGFloat = 22
    static let horizontalPadding: CGFloat = 20
    static let topPadding: CGFloat = 20
    static let bottomPadding: CGFloat = 18
    static let buttonStackSpacing: CGFloat = 8
    static let buttonHeight: CGFloat = 36
    static let maxBodyHeight: CGFloat = 240
}

struct AppDialogButtonSpec: Identifiable {
    enum Role {
        case cancel
        case neutral
        case prominent
    }

    let id: Int
    let title: String
    let role: Role
    let keyEquivalent: String
    var isDisabled: Bool = false
    var isDestructive = false
    let accessibilityID: String
    let action: () -> Void
}

/// App-only rendering information stays out of ToolService and its test presenters.
@MainActor
final class AppContentAlert: NSAlert {
    var width = DSSizing.inputAlertWidth
    private(set) var content: (message: String, details: [String])?

    static func detailed(message: String = "", details: [String]) -> AppContentAlert {
        let alert = AppContentAlert()
        alert.width = DSSizing.alertWidth
        alert.content = (message, details)
        // Preserve all information for native fallback and injected presenters.
        alert.informativeText = ([message] + details).filter { !$0.isEmpty }.joined(separator: "\n\n")
        return alert
    }

    var render: (([AppDialogButtonSpec], DSDialogSurface, CGFloat) -> AnyView)?
}

private extension NSUserInterfaceItemIdentifier {
    static let dialogDestructive = Self("app-dialog-destructive")
    static let dialogDeletion = Self("app-dialog-deletion")
    static let dialogDeliberate = Self("app-dialog-deliberate")
}

extension NSAlert {
    fileprivate var confirmationContent: (message: String, details: [String]) {
        if let content = (self as? AppContentAlert)?.content { return content }
        if buttons.contains(where: { $0.identifier == .dialogDeletion }) {
            return (L10n.text("删除后无法恢复"), [informativeText])
        }
        return (informativeText, [])
    }

    enum ConfirmationRisk { case ordinary, destructive, deletionWithWarning }

    /// Opt out of AppKit's automatic Return equivalent on the first button.
    @discardableResult
    func addDeliberateButton(_ title: String, risk: ConfirmationRisk = .ordinary) -> NSButton {
        let button = addButton(withTitle: title)
        button.keyEquivalent = ""
        switch risk {
        case .ordinary: button.identifier = .dialogDeliberate
        case .destructive: button.identifier = .dialogDestructive
        case .deletionWithWarning: button.identifier = .dialogDeletion
        }
        return button
    }
}

extension AppDialog {
    static func systemActionConfirmation(_ action: SystemAction) -> NSAlert {
        let alert = make()
        alert.messageText = L10n.text(action.confirmTitleKey ?? action.titleKey, table: .systemActions)
        alert.informativeText = L10n.text(action.confirmMessageKey ?? action.detailKey, table: .systemActions)
        let title = action.confirmActionKey.map { L10n.text($0, table: .systemActions) } ?? L10n.text("确定")
        if action.isDestructiveConfirmation || DesktopActionPolicy.requiresFreshApproval(action.id) {
            alert.addDeliberateButton(title, risk: .destructive)
        } else {
            alert.addButton(withTitle: title).keyEquivalent = "\r"
        }
        alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
        return alert
    }
}

@MainActor
final class AppDialogWeakViewBox {
    weak var view: NSView?
}

@MainActor
final class AppDialogWeakResponderBox {
    weak var responder: NSResponder?
}

struct AppDialogViewReader: NSViewRepresentable {
    let box: AppDialogWeakViewBox

    func makeNSView(context: Context) -> NSView {
        let view = PassiveReaderView()
        box.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        box.view = view
    }

    private final class PassiveReaderView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// MARK: - Global AppDialog Presenter

/// Full-window alert overlay mounted inside an owning window's content container.
@MainActor
final class AppDialogOverlay: NSView {
    let hostingView: NSHostingView<AppDialogOverlayView>
    let cardBox: AppDialogWeakViewBox

    init(model: AppDialogOverlayModel, cardBox: AppDialogWeakViewBox) {
        self.cardBox = cardBox
        self.hostingView = NSHostingView(rootView: AppDialogOverlayView(model: model, cardBox: cardBox))
        super.init(frame: .zero)
        setAccessibilityIdentifier("app-dialog-overlay")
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

    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}

    override var acceptsFirstResponder: Bool { true }

    func button(at index: Int) -> FormButtonAnchor.Anchor? {
        anchors.first { $0.identifier?.rawValue == "app-dialog-button-\(index)" }
    }

    var buttonCount: Int { anchors.count }

    private var anchors: [FormButtonAnchor.Anchor] {
        func collect(_ view: NSView) -> [FormButtonAnchor.Anchor] {
            if let button = view as? FormButtonAnchor.Anchor { return [button] }
            return view.subviews.flatMap(collect)
        }
        return collect(hostingView)
    }
}

/// Standalone dialog panel used when no suitable parent window is visible.
@MainActor
final class AppDialogPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

}

@MainActor @Observable
final class AppDialogOverlayModel {
    let card: AnyView
    var isPresented = false
    init(card: AnyView) { self.card = card }
}

struct AppDialogMotion {
    let isPresented: Bool
    let reduceMotion: Bool

    var transition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .scale(scale: 0.94, anchor: .center)
                .combined(with: .offset(y: 6))
                .combined(with: .opacity),
            removal: .scale(scale: 0.96, anchor: .center)
                .combined(with: .opacity)
        )
    }

    var animation: Animation {
        if reduceMotion {
            return .easeOut(duration: 0.12)
        }
        return isPresented
            ? .spring(response: 0.26, dampingFraction: 0.86)
            : .easeOut(duration: 0.14)
    }
}

struct AppDialogOverlayView: View {
    let model: AppDialogOverlayModel
    let cardBox: AppDialogWeakViewBox
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let motion = AppDialogMotion(isPresented: model.isPresented, reduceMotion: reduceMotion)
        ZStack {
            if model.isPresented {
                Color.clear
                    .contentShape(.rect)
                    .accessibilityHidden(true)

                model.card
                    .fixedSize(horizontal: false, vertical: true)
                    .background(AppDialogViewReader(box: cardBox).allowsHitTesting(false))
                    .transition(motion.transition)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .actionArrowCursor(enabled: model.isPresented)
        .animation(motion.animation, value: model.isPresented)
    }
}

/// Global presenter for alerts and confirmations, styled to match their owning window.
@MainActor
final class AppDialogPresenter: AppDialogPresenting {
    static let shared = AppDialogPresenter()

    static func installIfNeeded() {
        if AppDialog.presenter == nil {
            AppDialog.presenter = shared
        }
    }

    private final class Session {
        let id = UUID()
        let alert: NSAlert
        weak var ownerWindow: NSWindow?
        var overlay: AppDialogOverlay?
        var overlayModel: AppDialogOverlayModel?
        var sheet: NSWindow?
        var panel: AppDialogPanel?
        var monitor: Any?
        var closeObserver: NSObjectProtocol?
        var panelObserver: NSObjectProtocol?
        var previousChildren: [Any]?
        weak var previousResponder: NSResponder?
        var continuation: CheckedContinuation<NSApplication.ModalResponse, Never>?
        var finished = false
        var cancelResponse: NSApplication.ModalResponse

        init(alert: NSAlert, ownerWindow: NSWindow?, cancelResponse: NSApplication.ModalResponse) {
            self.alert = alert
            self.ownerWindow = ownerWindow
            self.cancelResponse = cancelResponse
        }
    }

    private var sessions: [UUID: Session] = [:]
    #if DEBUG
    /// Regression hosts never order their windows or become key.
    weak var offscreenOwner: NSWindow?
    var offscreenPanel: AppDialogPanel? { sessions.values.compactMap(\.panel).first }
    #endif

    func isPresenting(in window: NSWindow?) -> Bool {
        guard let window else { return false }
        return sessions.values.contains { $0.ownerWindow === window }
    }

    func activeOverlay(in window: NSWindow) -> AppDialogOverlay? {
        Self.overlayContainer(for: window)?.subviews.compactMap { $0 as? AppDialogOverlay }.last
    }

    func present(_ alert: NSAlert, for owner: NSWindow?) async -> NSApplication.ModalResponse {
        guard !sessions.values.contains(where: { $0.alert === alert }) else { return .abort }
        let rawButtons = alert.buttons
        let title = alert.messageText
        let content = alert.confirmationContent

        let cancelIndex: Int
        if rawButtons.count <= 1 {
            cancelIndex = 0
        } else if let escapeIndex = rawButtons.firstIndex(where: { $0.keyEquivalent == "\u{1b}" }) {
            cancelIndex = escapeIndex
        } else {
            cancelIndex = rawButtons.count - 1
        }
        let cancelResponse = Self.response(forIndex: cancelIndex)

        let parent = resolveParentWindow(owner: owner)
        #if DEBUG
        if NSApp.activationPolicy() == .prohibited && parent == nil { return .abort }
        #endif

        return await withCheckedContinuation { continuation in
            let session = Session(alert: alert, ownerWindow: parent, cancelResponse: cancelResponse)
            session.continuation = continuation
            sessions[session.id] = session

            let finish: @MainActor (NSApplication.ModalResponse, Bool) -> Void = { [weak self] result, animated in
                self?.complete(session: session, response: result, animated: animated)
            }

            if alert.accessoryView != nil || alert.showsSuppressionButton || alert.showsHelp {
                guard NSApp.activationPolicy() != .prohibited else { finish(.abort, false); return }
                guard let parent else {
                    finish(alert.runModal(), false)
                    return
                }
                session.sheet = alert.window
                observeParentClose(parent, session: session)
                alert.beginSheetModal(for: parent) { response in
                    session.sheet = nil
                    finish(response, false)
                }
                return
            }

            let buttonSpecs = Self.makeButtonSpecs(from: rawButtons) { index in
                finish(Self.response(forIndex: index), true)
            }

            let custom = alert as? AppContentAlert
            let width = custom?.width ?? DSSizing.alertWidth
            @MainActor func card(_ surface: DSDialogSurface, limit: CGFloat) -> AnyView {
                custom?.render?(buttonSpecs, surface, limit) ?? AnyView(DSConfirmDialog(
                    title: title, message: content.message, details: content.details, buttons: buttonSpecs,
                    surface: surface, bodyLimit: limit))
            }
            // Reserve space for artwork, fixed actions and insets before sizing scrollable copy.
            let rows = buttonSpecs.count > 2 ? buttonSpecs.count : 1
            let fixed = DSSizing.alertIcon + DSSpacing.md + DSSpacing.xl + 2 * DSSpacing.lg
                + CGFloat(rows) * DSSizing.formInputHeight + CGFloat(rows - 1) * DSSpacing.sm
                + (custom?.render == nil ? 0 : DSSizing.formInputHeight + DSSpacing.md)
            if let parent, let container = Self.overlayContainer(for: parent),
               container.bounds.width >= width + 32, container.bounds.height >= fixed + 84 {
                let limit = min(AppDialogLayout.maxBodyHeight, container.bounds.height - fixed - 32)
                presentInWindow(session: session, parent: parent, container: container,
                                card: card(parent is SettingsEditingWindow ? .settings : .glass, limit: limit))
            } else {
                presentStandalone(session: session, relativeTo: parent, width: width,
                                  card: card(.window, limit: AppDialogLayout.maxBodyHeight))
            }
        }
    }

    func dismiss(_ alert: NSAlert) {
        guard let session = sessions.values.first(where: { $0.alert === alert }) else { return }
        complete(session: session, response: .abort, animated: false)
    }

    private func observeParentClose(_ parent: NSWindow, session: Session) {
        let sessionID = session.id
        session.closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: parent,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let active = self.sessions[sessionID] else { return }
                self.complete(session: active, response: active.cancelResponse, animated: false)
            }
        }
    }

    static func returnResponse(
        buttons: [AppDialogButtonSpec], responder: NSResponder?, button: (Int) -> NSButton?
    ) -> NSApplication.ModalResponse? {
        let enabled = buttons.filter { !$0.isDisabled && button($0.id)?.isEnabled != false }
        if let focused = responder as? NSButton,
           let match = enabled.first(where: { button($0.id) === focused }) {
            return response(forIndex: match.id)
        }
        guard let match = enabled.first(where: { $0.keyEquivalent == "\r" }) else { return nil }
        return response(forIndex: match.id)
    }

    private func presentInWindow(
        session: Session,
        parent: NSWindow,
        container: NSView,
        card: AnyView
    ) {
        captureAndClearFocus(in: parent, session: session)
        let cardBox = AppDialogWeakViewBox()
        let model = AppDialogOverlayModel(card: card)
        let overlay = AppDialogOverlay(model: model, cardBox: cardBox)
        overlay.frame = container.bounds
        overlay.autoresizingMask = [.width, .height]
        session.previousChildren = container.accessibilityChildren()
        container.addSubview(overlay)
        container.setAccessibilityChildren([overlay])
        parent.makeFirstResponder(overlay)
        container.layoutSubtreeIfNeeded()

        session.overlay = overlay
        session.overlayModel = model

        observeParentClose(parent, session: session)
        let sessionID = session.id
        session.monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]
        ) { [weak self, weak parent, weak overlay] event in
            let swallow: Bool = MainActor.assumeIsolated {
                guard let parent, let overlay, event.window === parent else { return false }
                guard let self, let active = self.sessions[sessionID] else { return false }
                guard overlay.superview?.subviews.last(where: { $0 is AppDialogOverlay }) === overlay else { return false }
                if parent.attachedSheet != nil || SettingsChoicePresenter.shared.activeOverlay?.window === parent {
                    return false
                }
                if active.finished { return true }
                switch event.type {
                case .scrollWheel:
                    if let cardView = overlay.cardBox.view,
                       cardView.window === parent,
                       cardView.bounds.contains(cardView.convert(event.locationInWindow, from: nil)),
                       Self.containsScrollableView(overlay.hostingView) {
                        return false
                    }
                    return true
                case .leftMouseDown, .rightMouseDown:
                    if let cardView = overlay.cardBox.view,
                       cardView.window === parent,
                       cardView.bounds.contains(cardView.convert(event.locationInWindow, from: nil)) {
                        return false
                    }
                    self.complete(session: active, response: active.cancelResponse, animated: true)
                    return true
                case .keyDown:
                    // The shell handles shortcuts and Tab. Suppress only keys that
                    // would otherwise reach the owner's search or command handlers.
                    let responder = parent.firstResponder
                    if responder is NSTextView || responder is NSTextField || responder is HotKeyRecorderField {
                        return false
                    }
                    if [36, 76, 53, 48, 49].contains(event.keyCode) { return false }
                    return true
                default:
                    return false
                }
            }
            return swallow ? nil : event
        }

        DispatchQueue.main.async { [weak session] in
            guard let session, !session.finished else { return }
            session.overlayModel?.isPresented = true
            DispatchQueue.main.async { [weak session] in
                guard let overlay = session?.overlay, let owner = overlay.window,
                      AppDialogPresenter.shared.activeOverlay(in: owner) === overlay,
                      let field = FormKeyLoop.controls(in: overlay).first(where: { $0 is NSTextField }) else { return }
                owner.makeFirstResponder(field)
            }
        }
    }

    /// Startup must resolve installation or data recovery before the model can be created.
    /// Use the same card and panel while preserving the synchronous launch boundary.
    func runStartupAlert(_ alert: NSAlert) -> NSApplication.ModalResponse {
        guard NSApp.activationPolicy() != .prohibited else { return .abort }
        let specs = Self.makeButtonSpecs(from: alert.buttons) { index in
            NSApp.stopModal(withCode: Self.response(forIndex: index))
        }
        let content = alert.confirmationContent
        let card = DSConfirmDialog(title: alert.messageText, message: content.message, details: content.details,
                                   buttons: specs, surface: .window)
        let panel = standalonePanel(card: AnyView(card), width: DSSizing.alertWidth, relativeTo: nil)
        defer { panel.close() }
        return NSApp.runModal(for: panel)
    }

    func standalonePanel(card: AnyView, width: CGFloat, relativeTo parent: NSWindow?) -> AppDialogPanel {
        let size = SurfacePanel.fittingSize(of: card.fixedSize(horizontal: false, vertical: true), maxWidth: width)
        let panel = AppDialogPanel(contentRect: NSRect(origin: .zero, size: size))
        if let appearance = parent?.effectiveAppearance ?? NSApp.effectiveAppearance as NSAppearance? {
            panel.appearance = appearance
        }
        let host = NSHostingView(rootView: card.windowSurfaceBackground(in: DSRadius.shape(DSRadius.xxl)))
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = WindowSurface.glassContentView(host, cornerRadius: DSRadius.xxl)
        if let surface = panel.contentView {
            WindowSurface.updateCorners(of: surface, radius: DSRadius.xxl, circular: false)
        }

        let origin = standaloneOrigin(for: size, relativeTo: parent)
        panel.setFrameOrigin(origin)
        return panel
    }

    private func presentStandalone(
        session: Session,
        relativeTo parent: NSWindow?,
        width: CGFloat,
        card: AnyView
    ) {
        let panel = standalonePanel(card: card, width: width, relativeTo: parent)
        session.panel = panel
        if let parent { observeParentClose(parent, session: session) }

        let sessionID = session.id
        session.panelObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let active = self.sessions[sessionID] else { return }
                self.complete(session: active, response: active.cancelResponse, animated: false)
            }
        }

        #if DEBUG
        if NSApp.activationPolicy() == .prohibited { return }
        #endif
        panel.makeKeyAndOrderFront(nil)
        guard let host = panel.contentView else { return }
        host.layoutSubtreeIfNeeded()
        if let field = FormKeyLoop.controls(in: host).first(where: { $0 is NSTextField }) {
            panel.makeFirstResponder(field)
        }
    }

    private func complete(session: Session, response: NSApplication.ModalResponse, animated: Bool) {
        guard !session.finished else { return }
        session.finished = true

        if let sheet = session.sheet {
            session.ownerWindow?.endSheet(sheet, returnCode: response)
            session.sheet = nil
        }
        if let observer = session.panelObserver {
            NotificationCenter.default.removeObserver(observer)
            session.panelObserver = nil
        }
        if let observer = session.closeObserver {
            NotificationCenter.default.removeObserver(observer)
            session.closeObserver = nil
        }

        let cleanupAndResume: @MainActor () -> Void = { [weak self] in
            if let monitor = session.monitor {
                NSEvent.removeMonitor(monitor)
                session.monitor = nil
            }
            if let overlay = session.overlay {
                let owner = session.ownerWindow
                let responder = owner?.firstResponder
                let editor = responder as? NSTextView
                let focus = editor?.isFieldEditor == true ? editor?.delegate as? NSResponder : responder
                let ownsFocus = focus == nil || focus === owner || (focus as? NSView)?.isDescendant(of: overlay) == true
                let container = overlay.superview
                let wasTop = container?.subviews.last(where: { $0 is AppDialogOverlay }) === overlay
                overlay.removeFromSuperview()
                if wasTop {
                    container?.setAccessibilityChildren(session.previousChildren)
                } else if let next = self?.sessions.values.first(where: {
                    ($0.previousChildren?.first as? AppDialogOverlay) === overlay
                }) {
                    next.previousChildren = session.previousChildren
                    next.previousResponder = session.previousResponder
                }
                session.previousChildren = nil
                if let owner, wasTop, ownsFocus, owner.attachedSheet == nil,
                   let responder = session.previousResponder as? NSView, responder.window === owner {
                    owner.makeFirstResponder(responder)
                }
                session.overlay = nil
            }
            session.overlayModel = nil
            if let panel = session.panel {
                panel.orderOut(nil)
                session.panel = nil
            }
            session.previousResponder = nil
            self?.sessions.removeValue(forKey: session.id)
            let continuation = session.continuation
            session.continuation = nil
            continuation?.resume(returning: response)
        }

        if animated,
           session.overlay != nil,
           let model = session.overlayModel,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            model.isPresented = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                cleanupAndResume()
            }
        } else {
            cleanupAndResume()
        }
    }

    private func captureAndClearFocus(in window: NSWindow, session: Session) {
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
            session.previousResponder = editor.delegate as? NSResponder
        } else {
            session.previousResponder = window.firstResponder
        }
        window.makeFirstResponder(nil)
    }

    private func resolveParentWindow(owner: NSWindow?) -> NSWindow? {
        let candidates = [owner, NSApp.keyWindow, NSApp.mainWindow]
            + NSApp.orderedWindows.filter { $0.canBecomeMain }.map { Optional($0) }
        #if DEBUG
        if NSApp.activationPolicy() == .prohibited, let offscreenOwner,
           owner == nil || owner === offscreenOwner { return offscreenOwner }
        #endif
        return candidates
            .compactMap { $0?.sheetParent ?? $0 }
            .first { $0.isVisible && !($0 is AppDialogPanel) }
    }

    static func makeButtonSpecs(
        from rawButtons: [NSButton],
        onSelect: @escaping @MainActor (Int) -> Void
    ) -> [AppDialogButtonSpec] {
        if rawButtons.isEmpty {
            return [
                AppDialogButtonSpec(
                    id: 0,
                    title: NSLocalizedString("好", comment: ""),
                    role: .prominent,
                    keyEquivalent: "\r",
                    accessibilityID: "app-dialog-button-0",
                    action: { onSelect(0) }
                )
            ]
        }

        let cancel = rawButtons.count > 1
            ? rawButtons.firstIndex { $0.keyEquivalent == "\u{1b}" } ?? rawButtons.count - 1 : nil
        let affirmative = rawButtons.indices.filter { $0 != cancel }
        let primary = affirmative.first { rawButtons[$0].keyEquivalent == "\r" }
            ?? (cancel == 0 ? affirmative.last : affirmative.first)
        return rawButtons.enumerated().map { index, button in
            let role: AppDialogButtonSpec.Role = index == cancel ? .cancel : index == primary ? .prominent : .neutral
            let destructive = button.identifier == .dialogDestructive || button.identifier == .dialogDeletion
                || button.hasDestructiveAction
            let guarded = button.identifier == .dialogDeliberate || destructive
            let keyEquivalent = role == .cancel ? "\u{1b}" :
                (role == .prominent && !guarded && (button.keyEquivalent == "\r" || rawButtons.count == 1) ? "\r" : "")
            return AppDialogButtonSpec(
                id: index,
                title: button.title,
                role: role,
                keyEquivalent: keyEquivalent,
                isDisabled: !button.isEnabled,
                isDestructive: role == .prominent && destructive,
                accessibilityID: "app-dialog-button-\(index)",
                action: { onSelect(index) }
            )
        }
    }

    private func standaloneOrigin(for size: NSSize, relativeTo parent: NSWindow?) -> NSPoint {
        if let parent, parent.isVisible {
            let screenFrame = (parent.screen ?? NSScreen.main)?.visibleFrame ?? .zero
            let x = min(max(parent.frame.midX - size.width / 2, screenFrame.minX + 16),
                        screenFrame.maxX - size.width - 16)
            let y = min(max(parent.frame.midY - size.height / 2, screenFrame.minY + 16),
                        screenFrame.maxY - size.height - 16)
            return NSPoint(x: round(x), y: round(y))
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let frame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(
            x: round(frame.midX - size.width / 2),
            y: round(frame.midY - size.height / 2)
        )
    }

    private static func overlayContainer(for window: NSWindow) -> NSView? {
        guard let root = window.contentView else { return nil }
        if #available(macOS 26, *), let glass = root as? NSGlassEffectView, let content = glass.contentView {
            return content
        }
        return root
    }

    private static func containsScrollableView(_ view: NSView) -> Bool {
        if let scroll = view as? NSScrollView,
           let document = scroll.documentView,
           document.frame.height > scroll.contentView.bounds.height + 1 {
            return true
        }
        return view.subviews.contains(where: containsScrollableView)
    }

    private static func response(forIndex index: Int) -> NSApplication.ModalResponse {
        NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index)
    }
}

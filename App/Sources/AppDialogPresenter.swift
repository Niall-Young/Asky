import AppKit
import Observation
import SwiftUI
import Theme
import ToolService

/// Shared geometry and spacing tokens for all alert and confirmation dialogs.
enum AppDialogLayout {
    static let cornerRadius: CGFloat = 22
    static let standardWidth: CGFloat = 280
    static let wideWidth: CGFloat = 320
    static let horizontalPadding: CGFloat = 20
    static let topPadding: CGFloat = 20
    static let bottomPadding: CGFloat = 18
    static let headerToBodySpacing: CGFloat = 8
    static let bodyToActionsSpacing: CGFloat = 20
    static let headerToActionsSpacing: CGFloat = 18
    static let cardButtonRowSpacing: CGFloat = 10
    static let buttonStackSpacing: CGFloat = 8
    static let buttonHeight: CGFloat = 36
    static let cardButtonHeight: CGFloat = 32
    static let bodyLineSpacing: CGFloat = 4
    static let maxBodyHeight: CGFloat = 240
}

struct AppDialogButtonSpec: Identifiable {
    enum Role {
        case neutral
        case prominent
        case destructive
    }

    let id: Int
    let title: String
    let role: Role
    let keyEquivalent: String
    var isDisabled: Bool = false
    let accessibilityID: String
    let action: () -> Void
}

/// Card shared by in-window confirmation dialogs and global `AppDialog` alerts.
struct AppDialogCard: View {
    enum Surface {
        case glass, window
    }

    let title: String
    let message: String
    var width: CGFloat = AppDialogLayout.standardWidth
    let buttons: [AppDialogButtonSpec]
    var dialogAccessibilityID: String = "app-dialog-card"
    var surface: Surface = .glass

    private var trimmedMessage: String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var needsScrollableMessage: Bool {
        trimmedMessage.count > 240 || trimmedMessage.filter { $0 == "\n" }.count >= 5
    }

    var body: some View {
        let cardContent = VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ThemeColor.kText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !trimmedMessage.isEmpty {
                Group {
                    if needsScrollableMessage {
                        AskyScrollView {
                            messageText
                        }
                        .frame(maxHeight: AppDialogLayout.maxBodyHeight)
                    } else {
                        messageText
                    }
                }
                .padding(.top, AppDialogLayout.headerToBodySpacing)
            }

            actionButtons
                .padding(.top, trimmedMessage.isEmpty
                    ? AppDialogLayout.headerToActionsSpacing
                    : AppDialogLayout.bodyToActionsSpacing)
        }
        .padding(.horizontal, AppDialogLayout.horizontalPadding)
        .padding(.top, AppDialogLayout.topPadding)
        .padding(.bottom, AppDialogLayout.bottomPadding)
        .frame(width: width)
        .font(.system(size: 13))
        .foregroundStyle(ThemeColor.kText)

        Group {
            switch surface {
            case .glass:
                cardContent
                    .nativeGlassBackground(in: RoundedRectangle(cornerRadius: AppDialogLayout.cornerRadius, style: .continuous))
                    .legacyFloatingShadow(radius: 22, y: 10)
            case .window:
                cardContent
                    .windowSurfaceBackground(in: RoundedRectangle(cornerRadius: AppDialogLayout.cornerRadius, style: .continuous))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(dialogAccessibilityID)
    }

    private var messageText: some View {
        Text(trimmedMessage)
            .font(.system(size: 13, weight: .regular))
            .foregroundStyle(ThemeColor.kTextSubtle)
            .lineSpacing(AppDialogLayout.bodyLineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var actionButtons: some View {
        if buttons.count == 2 {
            HStack(spacing: AppDialogLayout.cardButtonRowSpacing) {
                buttonView(buttons[1])
                    .frame(maxWidth: .infinity)
                buttonView(buttons[0])
                    .frame(maxWidth: .infinity)
            }
        } else if buttons.count == 1 {
            buttonView(buttons[0])
                .frame(maxWidth: .infinity)
        } else {
            VStack(spacing: AppDialogLayout.buttonStackSpacing) {
                ForEach(buttons) { spec in
                    buttonView(spec)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func buttonView(_ spec: AppDialogButtonSpec) -> some View {
        AppDialogActionButton(
            spec.title,
            role: spec.role,
            keyEquivalent: spec.keyEquivalent,
            accessibilityID: spec.accessibilityID,
            sizing: .flexible(minWidth: 88, height: AppDialogLayout.cardButtonHeight),
            action: spec.action
        )
        .disabled(spec.isDisabled)
        .accessibilityLabel(spec.title)
    }
}

struct AppDialogActionButton: View {
    enum Sizing {
        case flexible(minWidth: CGFloat = 120, height: CGFloat = AppDialogLayout.buttonHeight)
        case deterministic(glassPadding: CGFloat, legacyPadding: CGFloat, minWidth: CGFloat, glassHeight: CGFloat, legacyHeight: CGFloat)
    }

    let solid: Bool
    let title: String
    let role: AppDialogButtonSpec.Role
    let keyEquivalent: String
    let accessibilityID: String?
    let sizing: Sizing
    let action: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(
        _ title: String,
        role: AppDialogButtonSpec.Role,
        solid: Bool = false,
        keyEquivalent: String = "",
        accessibilityID: String? = nil,
        sizing: Sizing = .flexible(),
        action: @escaping () -> Void
    ) {
        self.solid = solid
        self.title = title
        self.role = role
        self.keyEquivalent = keyEquivalent
        self.accessibilityID = accessibilityID
        self.sizing = sizing
        self.action = action
    }

    var body: some View {
        if #available(macOS 26, *), !solid, SurfaceCompatibility.supportsLiquidGlass,
           !reduceTransparency, contrast != .increased {
            AppDialogNativeGlassActionButton(
                title: title,
                role: role,
                keyEquivalent: keyEquivalent,
                accessibilityID: accessibilityID,
                sizing: sizing,
                action: action
            )
        } else {
            AppDialogSolidActionButton(
                title: title,
                role: role,
                keyEquivalent: keyEquivalent,
                accessibilityID: accessibilityID,
                sizing: sizing,
                action: action
            )
        }
    }
}

@MainActor
private final class AppDialogButtonCoordinator: NSObject {
    var action: () -> Void
    init(action: @escaping () -> Void) { self.action = action }
    @objc func press() { action() }
}

private func appDialogButtonSize(
    for title: String, font: NSFont, intrinsicWidth: CGFloat,
    proposal: ProposedViewSize, sizing: AppDialogActionButton.Sizing, isGlass: Bool
) -> CGSize {
    switch sizing {
    case .flexible(let minWidth, let height):
        return CGSize(width: proposal.width ?? max(intrinsicWidth, minWidth), height: height)
    case .deterministic(let glassPadding, let legacyPadding, let minWidth, let glassHeight, let legacyHeight):
        let titleWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        let padding = isGlass ? glassPadding : legacyPadding
        return CGSize(width: max(titleWidth + padding, minWidth), height: isGlass ? glassHeight : legacyHeight)
    }
}

@available(macOS 26, *)
private struct AppDialogNativeGlassActionButton: NSViewRepresentable {
    let title: String
    let role: AppDialogButtonSpec.Role
    let keyEquivalent: String
    let accessibilityID: String?
    let sizing: AppDialogActionButton.Sizing
    let action: () -> Void

    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    private var isCompact: Bool {
        switch sizing {
        case .flexible(_, let height):
            return height <= 34
        case .deterministic(_, _, _, let glassHeight, _):
            return glassHeight <= 34
        }
    }

    private var buttonFont: NSFont {
        .systemFont(ofSize: isCompact ? 13 : 14, weight: role == .neutral ? .regular : .medium)
    }

    private var nativeControlSize: NSControl.ControlSize {
        isCompact ? .large : .extraLarge
    }

    func makeCoordinator() -> AppDialogButtonCoordinator { AppDialogButtonCoordinator(action: action) }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(AppDialogButtonCoordinator.press))
        button.font = buttonFont
        button.controlSize = nativeControlSize
        if let accessibilityID {
            button.identifier = NSUserInterfaceItemIdentifier(accessibilityID)
            button.setAccessibilityIdentifier(accessibilityID)
        }
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        if button.isEnabled != enabled { button.isEnabled = enabled }
        if button.keyEquivalent != keyEquivalent { button.keyEquivalent = keyEquivalent }
        if button.title != title { button.title = title }
        let font = buttonFont
        if button.font != font { button.font = font }
        if let accessibilityID {
            button.identifier = NSUserInterfaceItemIdentifier(accessibilityID)
            button.setAccessibilityIdentifier(accessibilityID)
        }
        button.setAccessibilityLabel(title)
        let targetControlSize = nativeControlSize
        if button.controlSize != targetControlSize { button.controlSize = targetControlSize }
        if !button.isBordered { button.isBordered = true }
        if button.bezelStyle != .glass { button.bezelStyle = .glass }
        if button.borderShape != .capsule { button.borderShape = .capsule }
        let prominence: NSTintProminence = role != .neutral ? .primary : .none
        if button.tintProminence != prominence { button.tintProminence = prominence }
        switch role {
        case .destructive:
            button.bezelColor = NSColor(ThemeColor.kBackgroundNegative.color(for: scheme))
        case .prominent:
            button.bezelColor = NSColor(SolidWindowPalette.actionFill(scheme))
        case .neutral:
            button.bezelColor = nil
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSButton, context: Context) -> CGSize? {
        appDialogButtonSize(
            for: title, font: buttonFont, intrinsicWidth: nsView.intrinsicContentSize.width,
            proposal: proposal, sizing: sizing, isGlass: true
        )
    }
}

private struct AppDialogSolidActionButton: NSViewRepresentable {
    let title: String
    let role: AppDialogButtonSpec.Role
    let keyEquivalent: String
    let accessibilityID: String?
    let sizing: AppDialogActionButton.Sizing
    let action: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    private var isCompact: Bool {
        switch sizing {
        case .flexible(_, let height):
            return height <= 34
        case .deterministic(_, _, _, _, let legacyHeight):
            return legacyHeight <= 34
        }
    }

    private var buttonFont: NSFont {
        .systemFont(ofSize: isCompact ? 13 : 14, weight: role == .neutral ? .regular : .medium)
    }

    func makeCoordinator() -> AppDialogButtonCoordinator { AppDialogButtonCoordinator(action: action) }

    func makeNSView(context: Context) -> LegacyCompatibleButton {
        let button = LegacyCompatibleButton(title: title, target: context.coordinator, action: #selector(AppDialogButtonCoordinator.press))
        button.font = buttonFont
        button.controlSize = .large
        button.isBordered = false
        if let accessibilityID {
            button.identifier = NSUserInterfaceItemIdentifier(accessibilityID)
            button.setAccessibilityIdentifier(accessibilityID)
        }
        return button
    }

    func updateNSView(_ button: LegacyCompatibleButton, context: Context) {
        context.coordinator.action = action
        if button.isEnabled != enabled { button.isEnabled = enabled }
        if button.keyEquivalent != keyEquivalent { button.keyEquivalent = keyEquivalent }
        if button.title != title { button.title = title }
        let font = buttonFont
        if button.font != font { button.font = font }
        if let accessibilityID {
            button.identifier = NSUserInterfaceItemIdentifier(accessibilityID)
            button.setAccessibilityIdentifier(accessibilityID)
        }
        button.setAccessibilityLabel(title)
        if button.controlSize != .large { button.controlSize = .large }
        if button.isBordered { button.isBordered = false }
        button.bezelColor = nil
        button.legacyScheme = scheme
        button.legacyContrast = contrast
        switch role {
        case .destructive: button.legacyRole = .destructive
        case .prominent: button.legacyRole = .prominent
        case .neutral: button.legacyRole = .neutral
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LegacyCompatibleButton, context: Context) -> CGSize? {
        appDialogButtonSize(
            for: title, font: buttonFont, intrinsicWidth: nsView.intrinsicContentSize.width,
            proposal: proposal, sizing: sizing, isGlass: false
        )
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

    func button(at index: Int) -> NSButton? {
        allButtons.first { $0.accessibilityIdentifier() == "app-dialog-button-\(index)" }
    }

    var buttonCount: Int { allButtons.count }

    func moveFocus(backwards: Bool) {
        let controls = keyControls
        guard !controls.isEmpty, let window else { return }
        let current = controls.firstIndex { $0 === window.firstResponder }
        let next = current.map { ($0 + (backwards ? -1 : 1) + controls.count) % controls.count }
            ?? (backwards ? controls.count - 1 : 0)
        window.makeFirstResponder(controls[next])
    }

    private var allButtons: [NSButton] {
        func collect(_ view: NSView) -> [NSButton] {
            var found: [NSButton] = []
            if let button = view as? NSButton { found.append(button) }
            for subview in view.subviews { found.append(contentsOf: collect(subview)) }
            return found
        }
        return collect(hostingView)
    }

    private var keyControls: [NSView] {
        allButtons.filter { !$0.isHidden && $0.isEnabled && $0.acceptsFirstResponder }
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

    func button(at index: Int) -> NSButton? {
        guard let root = contentView else { return nil }
        func collect(_ view: NSView) -> [NSButton] {
            var found: [NSButton] = []
            if let button = view as? NSButton { found.append(button) }
            for subview in view.subviews { found.append(contentsOf: collect(subview)) }
            return found
        }
        return collect(root).first { $0.accessibilityIdentifier() == "app-dialog-button-\(index)" }
    }
}

@MainActor @Observable
final class AppDialogOverlayModel {
    let title: String
    let message: String
    let width: CGFloat
    let buttons: [AppDialogButtonSpec]
    var isPresented: Bool = false

    init(
        title: String,
        message: String,
        width: CGFloat,
        buttons: [AppDialogButtonSpec]
    ) {
        self.title = title
        self.message = message
        self.width = width
        self.buttons = buttons
    }
}

struct AppDialogOverlayView: View {
    let model: AppDialogOverlayModel
    let cardBox: AppDialogWeakViewBox
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var cardTransition: AnyTransition {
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

    private var presentationAnimation: Animation {
        if reduceMotion {
            return .easeOut(duration: 0.12)
        }
        return model.isPresented
            ? .spring(response: 0.26, dampingFraction: 0.86)
            : .easeOut(duration: 0.14)
    }

    var body: some View {
        ZStack {
            if model.isPresented {
                Color.clear
                    .contentShape(.rect)
                    .accessibilityHidden(true)

                AppDialogCard(
                    title: model.title,
                    message: model.message,
                    width: model.width,
                    buttons: model.buttons
                )
                .background(AppDialogViewReader(box: cardBox).allowsHitTesting(false))
                .transition(cardTransition)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .actionArrowCursor(enabled: model.isPresented)
        .animation(presentationAnimation, value: model.isPresented)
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

    func isPresenting(in window: NSWindow?) -> Bool {
        guard let window else { return false }
        return sessions.values.contains { $0.ownerWindow === window }
    }

    func activeOverlay(in window: NSWindow) -> AppDialogOverlay? {
        sessions.values.first { !$0.finished && $0.ownerWindow === window }?.overlay
    }

    func present(_ alert: NSAlert, for owner: NSWindow?) async -> NSApplication.ModalResponse {
        guard !sessions.values.contains(where: { $0.alert === alert }) else { return .abort }
        let title = alert.messageText
        let message = alert.informativeText
        let rawButtons = alert.buttons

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

        return await withCheckedContinuation { continuation in
            let session = Session(alert: alert, ownerWindow: parent, cancelResponse: cancelResponse)
            session.continuation = continuation
            sessions[session.id] = session

            let finish: @MainActor (NSApplication.ModalResponse, Bool) -> Void = { [weak self] result, animated in
                self?.complete(session: session, response: result, animated: animated)
            }

            // Settings is a regular document window. Let AppKit manage its alerts,
            // including layout, destructive buttons, keyboard handling and focus.
            if let parent = parent as? SettingsEditingWindow {
                alert.icon = NSApp.applicationIconImage
                session.sheet = alert.window
                observeParentClose(parent, session: session)
                alert.beginSheetModal(for: parent) { response in
                    session.sheet = nil
                    finish(response, false)
                }
                return
            }

            let preferredWidth = preferredCardWidth(title: title, message: message, buttonTitles: rawButtons.map(\.title))
            let buttonSpecs = Self.makeButtonSpecs(from: rawButtons) { index in
                finish(Self.response(forIndex: index), true)
            }

            if let parent,
               let container = Self.overlayContainer(for: parent),
               canPresentOverlay(in: container, width: preferredWidth, title: title, message: message, buttons: buttonSpecs) {
                presentInWindow(
                    session: session,
                    parent: parent,
                    container: container,
                    title: title,
                    message: message,
                    width: preferredWidth,
                    buttons: buttonSpecs
                )
            } else {
                presentStandalone(
                    session: session,
                    relativeTo: parent,
                    title: title,
                    message: message,
                    width: preferredWidth,
                    buttons: buttonSpecs
                )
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
        title: String,
        message: String,
        width: CGFloat,
        buttons: [AppDialogButtonSpec]
    ) {
        captureAndClearFocus(in: parent, session: session)

        let cardBox = AppDialogWeakViewBox()
        let model = AppDialogOverlayModel(
            title: title,
            message: message,
            width: width,
            buttons: buttons
        )
        let overlay = AppDialogOverlay(model: model, cardBox: cardBox)
        overlay.frame = container.bounds
        overlay.autoresizingMask = [.width, .height]
        container.addSubview(overlay)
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
                if active.finished { return true }
                switch event.type {
                case .scrollWheel:
                    if let cardView = overlay.cardBox.view,
                       cardView.window === parent,
                       cardView.bounds.contains(cardView.convert(event.locationInWindow, from: nil)),
                       Self.containsScrollableView(cardView) {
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
                    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
                    if event.keyCode == 53 {
                        self.complete(session: active, response: active.cancelResponse, animated: true)
                        return true
                    }
                    if (event.keyCode == 36 || event.keyCode == 76) && flags.isEmpty {
                        if let response = Self.returnResponse(buttons: buttons, responder: parent.firstResponder, button: overlay.button) {
                            self.complete(session: active, response: response, animated: true)
                        }
                        return true
                    }
                    if event.keyCode == 48 && flags.intersection([.command, .control, .option]).isEmpty {
                        overlay.moveFocus(backwards: flags.contains(.shift))
                        return true
                    }
                    if event.keyCode == 49 && flags.isEmpty, parent.firstResponder is NSButton {
                        return false
                    }
                    if flags.contains(.command) {
                        return false
                    }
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
        }
    }

    private func presentStandalone(
        session: Session,
        relativeTo parent: NSWindow?,
        title: String,
        message: String,
        width: CGFloat,
        buttons: [AppDialogButtonSpec]
    ) {
        let card = AppDialogCard(
            title: title,
            message: message,
            width: width,
            buttons: buttons,
            surface: .window
        )
        let size = SurfacePanel.fittingSize(of: card, maxWidth: width)
        let panel = AppDialogPanel(contentRect: NSRect(origin: .zero, size: size))
        if let appearance = parent?.effectiveAppearance ?? NSApp.effectiveAppearance as NSAppearance? {
            panel.appearance = appearance
        }
        let host = NSHostingView(rootView: card)
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = WindowSurface.glassContentView(host, cornerRadius: AppDialogLayout.cornerRadius)
        if let surface = panel.contentView {
            WindowSurface.updateCorners(of: surface, radius: AppDialogLayout.cornerRadius, circular: false)
        }

        let origin = standaloneOrigin(for: size, relativeTo: parent)
        panel.setFrameOrigin(origin)
        session.panel = panel

        let sessionID = session.id
        session.closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let active = self.sessions[sessionID] else { return }
                self.complete(session: active, response: active.cancelResponse, animated: false)
            }
        }

        session.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self, weak panel] event in
            let swallow: Bool = MainActor.assumeIsolated {
                guard let panel, event.window === panel else { return false }
                let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
                if event.keyCode == 53 {
                    if let self, let active = self.sessions[sessionID] {
                        self.complete(session: active, response: active.cancelResponse, animated: false)
                    }
                    return true
                }
                if (event.keyCode == 36 || event.keyCode == 76) && flags.isEmpty {
                    if let self, let active = self.sessions[sessionID],
                       let response = Self.returnResponse(buttons: buttons, responder: panel.firstResponder, button: panel.button) {
                        self.complete(session: active, response: response, animated: false)
                    }
                    return true
                }
                return false
            }
            return swallow ? nil : event
        }

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func complete(session: Session, response: NSApplication.ModalResponse, animated: Bool) {
        guard !session.finished else { return }
        session.finished = true

        if let sheet = session.sheet {
            session.ownerWindow?.endSheet(sheet, returnCode: response)
            session.sheet = nil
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
                let focus = owner?.firstResponder
                let ownsFocus = focus == nil || focus === owner || (focus as? NSView)?.isDescendant(of: overlay) == true
                overlay.removeFromSuperview()
                if let owner, ownsFocus, owner.isKeyWindow, owner.attachedSheet == nil,
                   self?.sessions.values.contains(where: { $0 !== session && $0.ownerWindow === owner }) == false,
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
        return candidates
            .compactMap { $0?.sheetParent ?? $0 }
            .first { $0.isVisible && !($0 is AppDialogPanel) }
    }

    private func canPresentOverlay(
        in container: NSView,
        width: CGFloat,
        title: String,
        message: String,
        buttons: [AppDialogButtonSpec]
    ) -> Bool {
        let minWidth = width + 32
        guard container.bounds.width >= minWidth else { return false }
        let probe = AppDialogCard(title: title, message: message, width: width, buttons: buttons)
        let size = SurfacePanel.fittingSize(of: probe, maxWidth: width)
        return container.bounds.height >= size.height + 32
    }

    private func preferredCardWidth(title: String, message: String, buttonTitles: [String]) -> CGFloat {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let buttonCount = max(buttonTitles.count, 1)
        if trimmed.count > 90 || trimmed.contains("\n\n") || buttonCount >= 3 || title.count > 22 {
            return AppDialogLayout.wideWidth
        }
        if buttonTitles.count == 2 {
            let font = NSFont.systemFont(ofSize: 13, weight: .medium)
            let maxButtonTextWidth = buttonTitles
                .map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }
                .max() ?? 0
            let availablePerButton = (AppDialogLayout.standardWidth
                - AppDialogLayout.horizontalPadding * 2
                - AppDialogLayout.cardButtonRowSpacing) / 2 - 24
            if maxButtonTextWidth > availablePerButton {
                return AppDialogLayout.wideWidth
            }
        }
        return AppDialogLayout.standardWidth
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

        return rawButtons.enumerated().map { index, button in
            let role: AppDialogButtonSpec.Role
            if button.hasDestructiveAction {
                role = .destructive
            } else if index == 0 {
                role = .prominent
            } else {
                role = .neutral
            }
            let keyEquivalent: String
            if !button.keyEquivalent.isEmpty {
                keyEquivalent = button.keyEquivalent
            } else if index == rawButtons.count - 1 && rawButtons.count > 1 {
                keyEquivalent = "\u{1b}"
            } else {
                keyEquivalent = ""
            }
            return AppDialogButtonSpec(
                id: index,
                title: button.title,
                role: role,
                keyEquivalent: keyEquivalent,
                isDisabled: !button.isEnabled,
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
            y: round(frame.midY - size.height / 2 + 40)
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

import AppKit
import SwiftUI
import Theme

/// Centered in-window Liquid Glass confirmation dialog for permanently deleting a chat message.
struct ChatDeleteConfirmPresentation: ViewModifier {
    let isPresented: Bool
    let confirmDisabled: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    @State private var anchorBox = AppDialogWeakViewBox()
    @State private var cardBox = AppDialogWeakViewBox()
    @State private var previousResponderBox = AppDialogWeakResponderBox()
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
        return isPresented
            ? .spring(response: 0.26, dampingFraction: 0.86)
            : .easeOut(duration: 0.14)
    }

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(isPresented)
            .background(AppDialogViewReader(box: anchorBox).allowsHitTesting(false))
            .background {
                ChatLocalEventMonitor(enabled: isPresented, surface: .modal(owner: { anchorBox.view?.window }),
                                      contentView: { cardBox.view }, dismiss: { onCancel() }, onKeyDown: handleKeyDown)
                    .allowsHitTesting(false)
            }
            .overlay {
                if isPresented {
                    ZStack {
                        Color.clear
                            .contentShape(.rect)
                            .accessibilityHidden(true)

                        DSConfirmDialog(
                            title: NSLocalizedString("删除这条消息？", comment: ""),
                            message: NSLocalizedString("这会永久删除你的消息。此操作无法撤销", comment: ""),
                            buttons: [
                                AppDialogButtonSpec(
                                    id: 0,
                                    title: NSLocalizedString("删除", comment: ""),
                                    role: .prominent,
                                    keyEquivalent: "",
                                    isDisabled: confirmDisabled,
                                    isDestructive: true,
                                    accessibilityID: "chat-delete-confirm-delete",
                                    action: onConfirm
                                ),
                                AppDialogButtonSpec(
                                    id: 1,
                                    title: NSLocalizedString("取消", comment: ""),
                                    role: .cancel,
                                    keyEquivalent: "\u{1b}",
                                    accessibilityID: "chat-delete-confirm-cancel",
                                    action: onCancel
                                ),
                            ],
                            dialogAccessibilityID: "chat-delete-confirm-dialog"
                        )
                        .background(AppDialogViewReader(box: cardBox).allowsHitTesting(false))
                        .transition(cardTransition)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .actionArrowCursor(enabled: isPresented)
                }
            }
            .animation(presentationAnimation, value: isPresented)
            .onAppear {
                if isPresented {
                    suspendWindowFocus()
                }
            }
            .onChange(of: isPresented) { _, presented in
                if presented {
                    suspendWindowFocus()
                } else {
                    restoreWindowFocus()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
                if isPresented, let owner = anchorBox.view?.window, event.object as? NSWindow === owner {
                    onCancel()
                }
            }
            .onDisappear {
                previousResponderBox.responder = nil
            }
    }

    private func suspendWindowFocus() {
        let captureAndClear = {
            guard let window = anchorBox.view?.window else { return }
            if previousResponderBox.responder == nil {
                if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
                    previousResponderBox.responder = editor.delegate as? NSResponder
                } else {
                    previousResponderBox.responder = window.firstResponder
                }
            }
            window.makeFirstResponder(nil)
        }
        captureAndClear()
        DispatchQueue.main.async {
            if isPresented { captureAndClear() }
        }
    }

    private func restoreWindowFocus() {
        guard let window = anchorBox.view?.window else {
            previousResponderBox.responder = nil
            return
        }
        if let view = previousResponderBox.responder as? NSView, view.window === window {
            window.makeFirstResponder(view)
        }
        previousResponderBox.responder = nil
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        // The scoped shell owns Escape, Tab and focused button activation.
        if [53, 48, 49].contains(event.keyCode) { return false }
        if (event.keyCode == 36 || event.keyCode == 76),
           event.window?.firstResponder is FormButtonAnchor.Anchor { return false }
        return true
    }
}

/// The coordinator owns the monitors. SwiftUI replaces the callbacks on every update so
/// keyboard actions always see the current menu items and confirmation permissions.
struct ChatLocalEventMonitor: NSViewRepresentable {
    enum Surface {
        case popover
        case modal(owner: @MainActor () -> NSWindow?)
    }

    let enabled: Bool
    let surface: Surface
    let contentView: @MainActor () -> NSView?
    let dismiss: @MainActor () -> Void
    let onKeyDown: @MainActor (NSEvent) -> Bool

    @MainActor
    final class Coordinator {
        private let popover = LocalPopoverDismissMonitor()
        private var globalPress: Any?
        private var modalMonitor: Any?
        private var current: ChatLocalEventMonitor?

        func update(_ configuration: ChatLocalEventMonitor) {
            guard configuration.enabled else { stop(); return }
            let installed = current != nil
            current = configuration
            guard !installed else { return }
            switch configuration.surface {
            case .popover:
                popover.start(views: { [weak self] in [self?.current?.contentView()] },
                              onKeyDown: { [weak self] in self?.current?.onKeyDown($0) ?? false },
                              dismiss: { [weak self] in self?.current?.dismiss() })
                // Unordered regression windows only receive locally dispatched input.
                guard NSApp.activationPolicy() != .prohibited else { return }
                globalPress = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                    Task { @MainActor in
                        guard !ScreenshotSelectionOverlaySession.isOverlayVisible else { return }
                        self?.current?.dismiss()
                    }
                }
            case .modal:
                // A modal consumes scrolling and ignores other windows, unlike a popover.
                modalMonitor = NSEvent.addLocalMonitorForEvents(
                    matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]
                ) { [weak self] event in
                    let consumed = MainActor.assumeIsolated {
                        guard !ScreenshotSelectionOverlaySession.isOverlayVisible else { return false }
                        return self?.current?.handleModalEvent(event) == true
                    }
                    return consumed ? nil : event
                }
            }
        }

        func stop() {
            popover.stop()
            if let globalPress { NSEvent.removeMonitor(globalPress) }
            if let modalMonitor { NSEvent.removeMonitor(modalMonitor) }
            globalPress = nil
            modalMonitor = nil
            current = nil
        }

        isolated deinit { stop() }
    }

    private func handleModalEvent(_ event: NSEvent) -> Bool {
        guard case .modal(let owner) = surface, let window = owner(), event.window === window else { return false }
        switch event.type {
        case .scrollWheel: return true
        case .keyDown: return onKeyDown(event)
        case .leftMouseDown, .rightMouseDown:
            guard !LocalPopoverDismissMonitor.contains(point: event.locationInWindow, in: window,
                                                       views: [contentView()]) else { return false }
            dismiss()
            return true
        default: return false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { context.coordinator.update(self) }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { coordinator.stop() }
}

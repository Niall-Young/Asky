import AppKit
import Carbon.HIToolbox
import Contracts
import SwiftUI

/// Borderless, resizable floating panel hosting the built-in Notepad.
/// Does not auto-hide on deactivation and protects IME marked text from shortcut interception.
final class NotepadPanel: NSPanel {
    var handleKey: (NSEvent) -> Bool = { _ in false }
    var onEscape: () -> Void = {}
    var onCloseShortcut: () -> Void = {}
    var isBlockedByDialog: () -> Bool = { false }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    private var isComposingMarkedText: Bool {
        (firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    private var hasBlockingDialog: Bool {
        attachedSheet != nil
            || isBlockedByDialog()
            || AppDialogPresenter.shared.activeOverlay(in: self) != nil
            || AppDialogPresenter.shared.isPresenting(in: self)
    }

    override func cancelOperation(_ sender: Any?) {
        guard !isComposingMarkedText, !hasBlockingDialog else { return }
        onEscape()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            if hasBlockingDialog {
                let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
                if flags.contains(.command) {
                    return
                }
                super.sendEvent(event)
                return
            }
            // Never intercept keys while IME composition is active.
            if !isComposingMarkedText {
                let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
                if flags == .command && event.keyCode == UInt16(kVK_ANSI_W) {
                    onCloseShortcut()
                    return
                }
                if flags.isEmpty && event.keyCode == UInt16(kVK_Escape) {
                    onEscape()
                    return
                }
                if handleKey(event) {
                    return
                }
            }
        }
        super.sendEvent(event)
    }
}

/// Manages lifecycle, screen-safe placement, frame persistence, and keyboard shortcuts
/// for the floating Notepad window.
@MainActor
final class NotepadWindowController: NSObject, NSWindowDelegate {
    static let cornerRadius: CGFloat = LauncherLayout.shellCornerRadius
    private static let minimumSize = NSSize(width: 340, height: 320)

    private let app: AppModel
    private var panel: NotepadPanel?
    private var isApplyingFrame = false

    var model: NotepadModel { app.notepadModel }
    var isVisible: Bool { panel?.isVisible == true }

    #if DEBUG
    func preparePanelForTesting() -> NotepadPanel {
        ensurePanel()
    }
    #endif

    init(app: AppModel) {
        self.app = app
        super.init()
    }

    // MARK: - Entry Modes

    func toggle() {
        guard app.preferences.notepadEnabled else {
            hide(force: true)
            return
        }
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        guard app.preferences.notepadEnabled else { return }
        model.prepareForShow()
        presentPanel()
    }

    func showNewNote() {
        guard app.preferences.notepadEnabled else { return }
        model.prepareForNewNote()
        presentPanel()
    }

    func showSearch() {
        guard app.preferences.notepadEnabled else { return }
        model.prepareForSearch()
        presentPanel()
    }

    func hide(force: Bool = false) {
        guard let panel, panel.isVisible else { return }
        let hasActiveDialog = model.isConfirmingDelete
            || AppDialogPresenter.shared.activeOverlay(in: panel) != nil
            || AppDialogPresenter.shared.isPresenting(in: panel)
        if hasActiveDialog {
            guard force else { return }
            model.cancelPendingDeleteConfirmation()
        }
        model.saveWindowFrameNow(panel.frame)
        model.handleWindowWillHide()
        panel.orderOut(nil)
    }

    // MARK: - Panel Setup & Presentation

    private func ensurePanel() -> NotepadPanel {
        if let panel { return panel }

        let initialRect = resolvedFrame()
        let panel = NotepadPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = false
        panel.minSize = Self.minimumSize
        panel.contentMinSize = Self.minimumSize
        panel.title = L10n.text("记事本")
        panel.delegate = self

        panel.handleKey = { [weak self] event in
            self?.handleKeyEvent(event) ?? false
        }
        panel.onEscape = { [weak self] in
            self?.handleEscape()
        }
        panel.onCloseShortcut = { [weak self] in
            self?.hide()
        }
        panel.isBlockedByDialog = { [weak self] in
            self?.model.isConfirmingDelete ?? false
        }

        let rootView = NotepadView(
            model: model,
            close: { [weak self] in self?.hide() },
            deleteCurrent: { [weak self] in self?.confirmDeleteCurrentNote() },
            deleteNote: { [weak self] id in self?.confirmDelete(id: id) }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()

        let host = NSHostingView(rootView: rootView)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: initialRect.size)
        panel.contentView = WindowSurface.glassContentView(host, cornerRadius: Self.cornerRadius)
        if let surface = panel.contentView {
            WindowSurface.updateCorners(of: surface, radius: Self.cornerRadius, circular: true)
        }
        self.panel = panel
        return panel
    }

    private func presentPanel() {
        let panel = ensurePanel()
        if !panel.isVisible {
            isApplyingFrame = true
            panel.setFrame(resolvedFrame(), display: false)
            isApplyingFrame = false
        }
        if let surface = panel.contentView {
            WindowSurface.updateCorners(of: surface, radius: Self.cornerRadius, circular: true)
        }
        panel.invalidateShadow()
        NSApp.activate(ignoringOtherApps: true)
        panel.level = .floating
        panel.makeKeyAndOrderFront(nil)
    }

    private func resolvedFrame() -> NSRect {
        let visibleScreens = NSScreen.screens.map { Self.windowRect(from: $0.visibleFrame) }
        let pointerScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let activeScreen = pointerScreen.map { Self.windowRect(from: $0.visibleFrame) }
        let resolved = NotepadWindowPlacement.resolvedFrame(
            saved: model.savedWindowFrame(),
            visibleScreens: visibleScreens,
            activeScreen: activeScreen,
            defaultSize: (460, 520),
            minimumSize: (Double(Self.minimumSize.width), Double(Self.minimumSize.height))
        )
        return NSRect(x: resolved.x, y: resolved.y, width: resolved.width, height: resolved.height)
    }

    private static func windowRect(from rect: NSRect) -> NotepadWindowRect {
        NotepadWindowRect(
            x: Double(rect.origin.x),
            y: Double(rect.origin.y),
            width: Double(rect.size.width),
            height: Double(rect.size.height)
        )
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        guard !isApplyingFrame, let panel, panel.isVisible else { return }
        model.scheduleSaveWindowFrame(panel.frame)
    }

    func windowDidResize(_ notification: Notification) {
        guard !isApplyingFrame, let panel, panel.isVisible else { return }
        model.scheduleSaveWindowFrame(panel.frame)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let panel, panel.isVisible else { return }
        model.saveWindowFrameNow(panel.frame)
    }

    // MARK: - Keyboard Handling

    private func handleEscape() {
        if model.isNoteListOpen {
            model.closeNoteList()
        } else if model.isPreviewMode {
            model.togglePreviewMode()
        } else {
            hide()
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let keyCode = event.keyCode

        // ⌘P: toggle note list/search; ⌘⇧P: toggle preview; ⌘N: new note.
        if flags == .command && keyCode == UInt16(kVK_ANSI_P) {
            model.toggleNoteList()
            return true
        }
        if flags == [.command, .shift] && keyCode == UInt16(kVK_ANSI_P) {
            if model.isNoteListOpen {
                model.closeNoteList()
            }
            model.togglePreviewMode()
            return true
        }
        if flags == .command && keyCode == UInt16(kVK_ANSI_N) {
            model.prepareForNewNote()
            return true
        }

        // Note list navigation when open.
        if model.isNoteListOpen {
            if flags.isEmpty {
                switch keyCode {
                case UInt16(kVK_UpArrow):
                    model.moveListSelection(delta: -1)
                    return true
                case UInt16(kVK_DownArrow):
                    model.moveListSelection(delta: 1)
                    return true
                case UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter):
                    model.openHighlightedListNote()
                    return true
                default:
                    return false
                }
            }
            return false
        }

        // Markdown formatting shortcuts in Edit mode.
        guard !model.isPreviewMode, !model.showingPostDeleteEmptyState else {
            return false
        }

        if let action = formattingAction(keyCode: keyCode, flags: flags) {
            model.requestFormat(action)
            return true
        }
        return false
    }

    private func formattingAction(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> NotepadMarkdownAction? {
        switch (flags, keyCode) {
        case (.command, UInt16(kVK_ANSI_B)): .bold
        case (.command, UInt16(kVK_ANSI_I)): .italic
        case (.command, UInt16(kVK_ANSI_E)): .inlineCode
        case (.command, UInt16(kVK_ANSI_K)): .link
        case (.command, UInt16(kVK_ANSI_1)): .heading1
        case (.command, UInt16(kVK_ANSI_2)): .heading2
        case (.command, UInt16(kVK_ANSI_3)): .heading3
        case ([.command, .shift], UInt16(kVK_ANSI_H)): .heading
        case ([.command, .shift], UInt16(kVK_ANSI_X)): .strikethrough
        case ([.command, .shift], UInt16(kVK_ANSI_U)): .unorderedList
        case ([.command, .shift], UInt16(kVK_ANSI_O)): .orderedList
        case ([.command, .shift], UInt16(kVK_ANSI_L)): .taskList
        case ([.command, .option], UInt16(kVK_ANSI_C)): .codeBlock
        default: nil
        }
    }

    // MARK: - Delete Confirmation

    private func confirmDeleteCurrentNote() {
        guard let id = model.selectedNoteID else { return }
        confirmDelete(id: id)
    }

    private func confirmDelete(id: String) {
        guard let panel else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.model.confirmAndDeleteNote(id: id, in: panel)
        }
    }
}

import AppKit
import Carbon.HIToolbox
import Contracts
import SwiftUI
import ToolService

/// Borderless, resizable floating panel hosting the built-in Notepad.
/// Does not auto-hide on deactivation and protects IME marked text from shortcut interception.
final class NotepadPanel: NSPanel {
    static let windowStyle: NSWindow.StyleMask = [.borderless, .closable, .miniaturizable, .resizable, .fullSizeContentView]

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
        endFormFocusOnMouseDown(event)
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

enum NotepadLayout {
    static let headerControlSize = DSSizing.floatingToolbarHeight
    static let radius = DSRadius.window
    static let surface = DSRadius.shape(radius)
    static let headerControlInset = radius - headerControlSize / 2
    static let editorInset = headerControlInset + headerControlSize + DSSpacing.md
    static let readingInset = DSSpacing.xl
}

/// Manages lifecycle, screen-safe placement, frame persistence, and keyboard shortcuts
/// for the floating Notepad window.
@MainActor
final class NotepadWindowController: NSObject, NSWindowDelegate {
    private static let minimumSize = NSSize(width: 340, height: 320)

    private let app: AppModel
    var presentPreview: (NoteItem, URL) -> Void = { note, directory in
        ContentPreviewWindow.shared.showMarkdown(text: note.content, directory: directory, title: NotepadMarkdown.title(of: note))
    }
    private var panel: NotepadPanel?
    private var presentationTask: Task<Void, Never>?
    private var isApplyingFrame = false

    var model: NotepadModel { app.notepadModel }
    var isVisible: Bool { panel?.isVisible == true && panel?.isMiniaturized == false }

    #if DEBUG
    var offscreenPresentation: ((NotepadPanel) -> Bool)?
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
        if !NSApp.isHidden && isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        guard app.preferences.notepadEnabled else { return }
        preparePanel(search: false)
    }

    func openFromRoute(id: String? = nil, create: Bool = false) async -> OpenRouteOutcome {
        let command = create ? "notepad-create" : "notepad"
        guard app.preferences.notepadEnabled else { return .featureDisabled(.notepad) }
        presentationTask?.cancel()
        if !create { await model.prepareForShow() }
        guard !Task.isCancelled else { return .cancelled }
        guard app.preferences.notepadEnabled else { return .featureDisabled(.notepad) }
        if let denied = ToolAccess.denial(for: .notepad, feature: .notepad) { return denied }
        guard app.isSearchCommandEnabled(command) else { return .commandDisabled(command, settingsTab: "notepad") }
        if let id {
            guard model.notes.contains(where: { $0.id == id }) else { return .notFound }
            model.selectNote(id: id)
            guard model.selectedNoteID == id else { return .notFound }
        } else if create {
            model.prepareForNewNote()
        }
        return presentPanel() ? .opened : .failed(CoreLocalization.text("无法打开目标界面"))
    }

    func showNote(id: String) {
        guard app.preferences.notepadEnabled else { return }
        presentationTask?.cancel()
        model.clearToast()
        guard model.notes.contains(where: { $0.id == id }) else { return }
        model.selectNote(id: id)
        presentPanel()
    }

    func showNewNote() {
        guard app.preferences.notepadEnabled else { return }
        presentationTask?.cancel()
        model.prepareForNewNote()
        presentPanel()
    }

    func showSearch() {
        guard app.preferences.notepadEnabled else { return }
        preparePanel(search: true)
    }

    private func preparePanel(search: Bool) {
        presentationTask?.cancel()
        presentationTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            if search { await model.prepareForSearch() }
            else { await model.prepareForShow() }
            guard !Task.isCancelled, app.preferences.notepadEnabled else { return }
            presentPanel()
        }
    }

    func releaseIfHidden() {
        guard panel?.isVisible != true, panel?.isMiniaturized != true else { return }
        model.flushPendingSave()
        panel?.delegate = nil
        panel?.contentView = nil
        panel = nil
        model.editor = nil
        model.images.purgePreviews()
    }

    func hide(force: Bool = false) {
        presentationTask?.cancel()
        guard let panel, panel.isVisible || panel.isMiniaturized else { return }
        let hasActiveDialog = panel.attachedSheet != nil
            || AppDialogPresenter.shared.activeOverlay(in: panel) != nil
            || AppDialogPresenter.shared.isPresenting(in: panel)
        if hasActiveDialog {
            guard force else { return }
            if let sheet = panel.attachedSheet { panel.endSheet(sheet, returnCode: .cancel) }
        }
        if Self.windowRect(from: panel.frame) != model.savedWindowFrame() {
            model.saveWindowFrameNow(panel.frame)
        }
        model.handleWindowWillHide()
        panel.orderOut(nil)
    }

    // MARK: - Panel Setup & Presentation

    private func ensurePanel() -> NotepadPanel {
        if let panel { return panel }

        let initialRect = resolvedFrame()
        let panel = NotepadPanel(
            contentRect: initialRect,
            styleMask: NotepadPanel.windowStyle,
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

        let rootView = NotepadView(
            model: model,
            deleteNote: { [weak self] id in self?.model.performDelete(id: id) },
            close: { [weak self] in self?.hide() }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()

        let host = NSHostingView(rootView: rootView)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: initialRect.size)
        panel.contentView = WindowSurface.frostedContentView(host, cornerRadius: NotepadLayout.radius)
        if let surface = panel.contentView {
            WindowSurface.updateCorners(of: surface, radius: NotepadLayout.radius, circular: false)
        }
        self.panel = panel
        return panel
    }

    @discardableResult
    private func presentPanel() -> Bool {
        #if DEBUG
        if NSApp.activationPolicy() == .prohibited, let offscreenPresentation {
            return offscreenPresentation(ensurePanel())
        }
        #endif
        guard WindowPresentation.prepareForPresentation() else { return false }
        let panel = ensurePanel()
        WindowSurface.reconcile(panel)
        if panel.isMiniaturized {
            panel.deminiaturize(nil)
        } else if !panel.isVisible {
            isApplyingFrame = true
            panel.setFrame(resolvedFrame(), display: false)
            isApplyingFrame = false
        }
        if let surface = panel.contentView {
            WindowSurface.updateCorners(of: surface, radius: NotepadLayout.radius, circular: false)
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.level = .floating
        panel.makeKeyAndOrderFront(nil)
        return isVisible
    }

    static let defaultSize = NSSize(width: 396, height: 620)

    // Keep custom sizes. The old default follows the new proportions around its center.
    static func adjustedFrame(_ saved: NotepadWindowRect?) -> NotepadWindowRect? {
        guard let saved, saved.width == 460, saved.height == 520 else { return saved }
        return NotepadWindowRect(x: saved.x + (saved.width - defaultSize.width) / 2,
                                 y: saved.y + (saved.height - defaultSize.height) / 2,
                                 width: defaultSize.width, height: defaultSize.height)
    }

    private func resolvedFrame() -> NSRect {
        let visibleScreens = NSScreen.screens.map { Self.windowRect(from: $0.visibleFrame) }
        let pointerScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let activeScreen = pointerScreen.map { Self.windowRect(from: $0.visibleFrame) }
        let resolved = NotepadWindowPlacement.resolvedFrame(
            saved: Self.adjustedFrame(model.savedWindowFrame()),
            visibleScreens: visibleScreens,
            activeScreen: activeScreen,
            defaultSize: (Self.defaultSize.width, Self.defaultSize.height),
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

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Closing shares ⌘W's save-and-hide lifecycle.
        hide()
        return false
    }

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
        if model.picker != nil {
            model.closePicker()
        } else if let editor = model.editor, let scroll = editor.enclosingScrollView, scroll.isFindBarVisible {
            scroll.isFindBarVisible = false
            panel?.makeFirstResponder(editor)
        } else {
            hide()
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let keyCode = event.keyCode

        if model.picker == nil, !model.showingPostDeleteEmptyState, app.preferences.shortcut(.launcherPreview).matches(event) {
            guard !event.isARepeat else { return true }
            let preview = ContentPreviewWindow.shared
            if preview.isVisible {
                preview.close()
            } else {
                model.editor?.flushPendingEdit(force: true)
                let note = NoteItem(content: model.draftText)
                presentPreview(note, app.store.root)
            }
            return true
        }

        if flags == [.command, .shift], keyCode == UInt16(kVK_ANSI_K) {
            if model.picker == .actions { model.closePicker() } else { model.openActions() }
            return true
        }
        if let action = NotepadAction.matching(event) {
            if action == .browse { model.toggleNoteList() } else { model.perform(action) }
            return true
        }
        if let picker = model.picker {
            guard flags.isEmpty else { return false }
            switch Int(keyCode) {
            case kVK_UpArrow, kVK_DownArrow:
                model.moveListSelection(delta: Int(keyCode) == kVK_UpArrow ? -1 : 1)
            case kVK_Tab:
                guard picker == .notes else { return false }
                model.moveListSelection(delta: 1)
            case kVK_Return, kVK_ANSI_KeypadEnter:
                if picker == .actions {
                    let actions = model.filteredActions
                    if actions.indices.contains(model.listSelectionIndex) { model.perform(actions[model.listSelectionIndex]) }
                } else {
                    model.openHighlightedListNote()
                }
            default: return false
            }
            return true
        }

        // Markdown formatting shortcuts in Edit mode.
        guard !model.showingPostDeleteEmptyState else {
            return false
        }

        if flags == .command, keyCode == UInt16(kVK_Return) || keyCode == UInt16(kVK_ANSI_KeypadEnter),
           model.editor?.exitCurrentCodeBlock() == true {
            return true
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
}

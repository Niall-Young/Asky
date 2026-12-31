import AppKit
import QuartzCore
import SwiftUI
import Contracts
import DirectActions
import Theme
import Router
import LocalStore
import ToolService

/// Floating, non-activating launcher panel that still takes key focus for the input field.
final class LauncherPanel: NSPanel {
    var editingForm = false
    weak var editorDocumentProbe: NSView?
    weak var menuDocumentProbe: NSView?
    private(set) var selectingPath = false

    /// Cover the gap before AppKit attaches a file sheet and while it detaches.
    func selectPath(_ present: () async -> URL?) async -> URL? {
        guard !selectingPath, attachedSheet == nil else { return nil }
        selectingPath = true
        defer { selectingPath = false }
        return await present()
    }

    var showingClipboard = false
    var onEscape: () -> Void = {}
    var onBlur: () -> Void = {}
    var onKeyChange: (Bool) -> Void = { _ in }
    var onOpenSettings: () -> Void = {}
    var onActionKey: (NSEvent) -> Bool = { _ in false }
    var onClipboardMouseDown: (NSEvent) -> Void = { _ in }
    var typeMenuPresented: () -> Bool = { false }
    var actionMenuContains: (NSPoint) -> Bool = { _ in false }
    var pluginFormPresented: () -> Bool = { false }
    var actionPreferences: () -> SettingsPreferences = { SettingsPreferences() }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: LauncherLayout.toolbarWidth,
                                      height: LauncherLayout.inputHeight),
                   styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        // The shell is presented fully laid out; AppKit's default window
        // transition must not expose an intermediate borderless backing store.
        animationBehavior = .none
        // The frame is exactly the glass shell, so the system shadow follows it.
        hasShadow = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
    }

    // Mode switches (including hosted clipboard) can reuse an already ordered panel.
    override func makeKeyAndOrderFront(_ sender: Any?) {
        guard WindowPresentation.prepareForPresentation() else { return }
        super.makeKeyAndOrderFront(sender)
    }

    override func sendEvent(_ event: NSEvent) {
        if AppDialogPresenter.shared.isPresenting(in: self) {
            super.sendEvent(event)
            return
        }
        endFormFocusOnMouseDown(event)
        if event.type == .scrollWheel, routeMenuWheel(event, at: event.locationInWindow) { return }
        if editingForm {
            if event.type == .scrollWheel, routeEditorWheel(event, at: event.locationInWindow) { return }
            if FormKeyLoop.handle(event, in: self) { return }
            if onActionKey(event) { return }
            if openSettingsIfMatched(event) { return }
            super.sendEvent(event)
            return
        }
        if typeMenuPresented() {
            if event.type == .keyDown, onActionKey(event) { return }
            if openSettingsIfMatched(event) { return }
            super.sendEvent(event)
            return
        }
        if showingClipboard {
            if event.type == .leftMouseDown { onClipboardMouseDown(event) }
            if onActionKey(event) { return }
            if openSettingsIfMatched(event) { return }
            if actionPreferences().shortcut(.clipboardEscape).matches(event),
               (firstResponder as? NSTextView)?.hasMarkedText() != true { onEscape(); return }
            super.sendEvent(event)
            return
        }
        if onActionKey(event) { return }
        if openSettingsIfMatched(event) { return }
        if actionPreferences().shortcut(.launcherEscape).matches(event),
           (firstResponder as? NSTextView)?.hasMarkedText() != true { onEscape(); return }
        if event.type == .scrollWheel, !pluginFormPresented(),
           routeScrollWheel(event, at: event.locationInWindow) { return }
        super.sendEvent(event)
    }

    /// The pinned text view can win hit testing through a SwiftUI overlay. Resolve the
    /// foreground list before either page router, preserving wheel phases and momentum.
    private func routeMenuWheel(_ event: NSEvent, at point: NSPoint) -> Bool {
        if let choice = SettingsChoicePresenter.shared.activeOverlay, choice.window === self,
           choice.containsWindowPoint(point) {
            Self.scrollView(in: choice)?.scrollWheel(with: event)
            return true
        }
        let inActions = actionMenuContains(point)
        guard inActions || typeMenuPresented() || FormPickerOverlayController.active?.panelView?.window === self
        else { return false }
        if let probe = menuDocumentProbe, probe.window === self, !probe.isHiddenOrHasHiddenAncestor,
           let menu = probe.enclosingScrollView, inActions || menu.convert(menu.bounds, to: nil).contains(point) {
            menu.scrollWheel(with: event)
            return true
        }
        // A filtered menu may fit entirely and have no scroll view at all.
        return inActions
    }

    /// The pinned editor is a sibling of the page, so AppKit cannot chain its wheel events
    /// to the document. Keep the original deltas and momentum in the overflowing editor.
    func routeEditorWheel(_ event: NSEvent, at point: NSPoint) -> Bool {
        guard let probe = editorDocumentProbe, probe.window === self, !probe.isHiddenOrHasHiddenAncestor,
              let page = probe.enclosingScrollView, let contentView,
              SettingsChoicePresenter.shared.activeOverlay?.model.isClosing != false, FormPickerOverlayController.active == nil,
              page.convert(page.bounds, to: nil).contains(point) else { return false }
        let hit = contentView.hitTest(contentView.convert(point, from: nil))
        if let inner = hit as? NSScrollView ?? hit?.enclosingScrollView, inner !== page,
           let text = inner.documentView as? NSTextView,
           ScrollIndicatorStyle.isScrollable(viewport: inner.contentSize.height, total: text.frame.height) {
            inner.scrollWheel(with: event)
        } else {
            page.scrollWheel(with: event)
        }
        return true
    }

    private func openSettingsIfMatched(_ event: NSEvent) -> Bool {
        guard actionPreferences().shortcut(.settings).matches(event) else { return false }
        onOpenSettings()
        return true
    }

    /// Route before the field editor or a SwiftUI row can consume the gesture.
    /// Forward the original event to retain precise deltas, phases and momentum.
    @discardableResult
    func routeScrollWheel(_ event: NSEvent, at point: NSPoint) -> Bool {
        guard event.type == .scrollWheel, let contentView,
              let scroll = Self.scrollView(in: contentView) else { return false }
        var interactionRect = scroll.convert(scroll.bounds, to: nil)
        // The main list extends behind the field. Other views still start below it.
        interactionRect.size.height = contentView.convert(contentView.bounds, to: nil).maxY - interactionRect.minY
        guard interactionRect.contains(point) else { return false }
        scroll.scrollWheel(with: event)
        return true
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) {
        let escapeAction: LocalShortcutAction = showingClipboard && !editingForm ? .clipboardEscape : .launcherEscape
        if let event = NSApp.currentEvent, !actionPreferences().shortcut(escapeAction).matches(event) { return }
        onEscape()
    }
    override func becomeKey() {
        super.becomeKey()
        LauncherPresentationTrace.record("became-key", panel: self)
        onKeyChange(true)
    }
    func containsFormPopover(_ screenPoint: NSPoint) -> Bool {
        childWindows?.contains { $0 is FormPopoverPanel && !$0.ignoresMouseEvents && $0.frame.contains(screenPoint) } == true
    }

    override func orderOut(_ sender: Any?) {
        childWindows?.compactMap { $0 as? FormPopoverPanel }.forEach { $0.invalidate() }
        super.orderOut(sender)
    }

    override func resignKey() {
        super.resignKey()
        onKeyChange(false)
        if !selectingPath { onBlur() }
    }
}

@MainActor
final class LauncherController {
    private let panel = LauncherPanel()
    private let resultReveal = SurfaceSpring()
    private let outsideClickDismissal = OutsideClickDismissal()
    #if DEBUG
    var suppressAutoDismiss = false
    #endif
    private var onboardingReveal: SurfaceSpring?
    private let model: LauncherModel
    let clipboard: ClipboardController
    private var hosting: NSHostingView<AnyView>?
    private let presentation = LauncherPresentationState()
    private let inputSource = LauncherInputSourceSession()
    private weak var searchField: NSTextField?
    private weak var clipboardSearchField: NSTextField?
    private var resizeTask: Task<Void, Never>?
    private var hiding = false
    private var chrome = LauncherChrome()
    private var availableShellHeight: CGFloat { presentation.maxShellHeight }
    private var shellHeight = LauncherLayout.inputHeight
    private var targetShellHeight = LauncherLayout.inputHeight
    private var sessionPasteTarget: ClipboardPasteTarget = .unavailable
    private var searchInitializedInSession = false
    private var clipboardInitializedInSession = false
    private var hasSuspendedSearchSession = false
    private var suspendedAt: Date?
    private var popToRootTask: Task<Void, Never>?
    var nowProvider: @MainActor () -> Date = { Date() }

    enum InitialMode {
        case search(query: String?)
        case command(query: String?)
        case windowSearch(query: String?)
        case menuSearch
        case launcherFilter(LauncherFilter, query: String?)
        case scriptRun(UUID)
        case clipboard(query: String?, scope: ClipboardAccess.SearchScope, openedDirectly: Bool)

        var usesLauncherInputSource: Bool {
            switch self {
            case .search, .scriptRun: true
            case .launcherFilter(let filter, _): filter != .windows && filter != .menuItems
            case .command, .windowSearch, .menuSearch, .clipboard: false
            }
        }
    }

    init(model: LauncherModel, clipboard: ClipboardController? = nil) {
        self.model = model
        self.clipboard = clipboard ?? ClipboardController(app: model.app)
        self.clipboard.attachHost(window: panel, callbacks: .init(
            isVisible: { [weak self] in self?.isVisible ?? false },
            isClipboardActive: { [weak self] in self?.isClipboardActive ?? false },
            show: { [weak self] query in self?.showClipboard(query: query) },
            toggle: { [weak self] in self?.toggleClipboard() },
            hide: { [weak self] in self?.hide() },
            leaveToSearch: { [weak self] in self?.leaveClipboardToSearch() },
            setKeepingOpenHidden: { [weak self] hidden in self?.setKeepingOpenForPasteHidden(hidden) },
            updateDismissal: { [weak self] in self?.updateOutsideClickDismissal() },
            handleBlur: { [weak self] in self?.panel.onBlur() }
        ))
        panel.onEscape = { [weak self] in
            guard let self else { return }
            if self.model.isAppMenuPresented { self.model.closeAppMenu() }
            else if self.clipboard.isAppMenuPresented { self.clipboard.isAppMenuPresented = false }
            else if self.model.activeForm != nil { self.model.closeForm() }
            else if self.presentation.isClipboard { self.clipboard.escape() }
            else if self.model.typeMenu.isPresented { self.model.typeMenu.close() }
            else if self.model.tagMenu.isPresented { self.model.tagMenu.close() }
            else if self.model.isActionsMenuPresented { self.model.closeActionsMenu() }
            else { self.model.handleEscape() }
        }
        panel.onBlur = { [weak self] in
            guard let self else { return }
            guard !ScreenshotSelectionOverlaySession.isOverlayVisible else { return }
            #if DEBUG
            if self.suppressAutoDismiss { return }
            #endif
            if self.clipboard.suppressAutoDismiss { return }
            guard self.panel.attachedSheet == nil, !ContentPreviewWindow.quick.isShowing(from: self.panel) else { return }
            guard !LauncherPresentationTrace.isEnabled else { return }
            if self.presentation.isClipboard {
                guard !self.clipboard.isDragging,
                      !self.clipboard.isKeepingOpenForPaste,
                      !self.clipboard.isConfirmingClearAllDialog,
                      !AppDialogPresenter.shared.isPresenting(in: self.panel) else { return }
                self.hide()
                return
            }
            self.model.closeActionsMenu()
            self.model.closeAppMenu()
            guard !self.model.requestingContactsAccess, !self.model.isConfirmingQuit, !self.model.isConfirmingAction,
                  !self.model.isConfirmingPluginCommand,
                  !AppDialogPresenter.shared.isPresenting(in: self.panel) else { return }
            self.hide(preservingState: true)
        }
        panel.typeMenuPresented = { [weak self] in
            guard let self else { return false }
            if self.presentation.isClipboard { return self.clipboard.typeMenu.isPresented }
            return self.model.typeMenu.isPresented || self.model.tagMenu.isPresented
                || self.model.calendarBrowser?.filter.isPresented == true
        }
        panel.onActionKey = { [weak self] event in
            guard let self else { return false }
            if self.model.isAppMenuPresented || self.clipboard.isAppMenuPresented {
                return false
            }
            if let form = self.model.activeForm {
                return form.handle(event, model: self.model)
            }
            if self.presentation.isClipboard {
                return self.clipboard.handleActionKey(event)
            }
            if self.model.typeMenu.isPresented || self.model.tagMenu.isPresented {
                return self.model.handleActionKey(event)
            }
            return self.handlePreviewKey(event) || self.model.handleActionKey(event)
        }
        panel.onClipboardMouseDown = { [weak self] event in
            guard let self else { return }
            self.clipboard.handleMouseDown(at: event.locationInWindow, panelWidth: self.panel.frame.width)
        }
        panel.onKeyChange = { [weak self] key in
            guard let self else { return }
            if key {
                self.applyInputSourceIfFocused()
                let previewShortcuts = [
                    self.model.actionPreferences.shortcut(.launcherPreview),
                    self.model.actionPreferences.shortcut(.clipboardPreview),
                ]
                ContentPreviewWindow.quick.captureShortcut(in: self.panel, shortcuts: previewShortcuts) { [weak self] event in
                    guard let self else { return false }
                    if self.presentation.isClipboard && self.model.activeForm == nil {
                        return self.clipboard.previewFile(for: event) != nil
                    }
                    return self.previewAction(for: event) != nil
                }
            } else {
                ContentPreviewWindow.quick.releaseShortcut(in: self.panel)
            }
        }
        panel.pluginFormPresented = { [weak model] in model?.pluginUI?.page?.type == "form" }
        panel.actionMenuContains = { [weak self] point in
            guard let self else { return false }
            if self.presentation.isClipboard {
                return (self.clipboard.isActionsMenuPresented && self.clipboard.actionsMenuFrame.contains(point))
                    || (self.clipboard.isAppMenuPresented && self.clipboard.appMenuFrame.contains(point))
            }
            return (self.model.isActionsMenuPresented && self.model.actionsMenuFrame.contains(point))
                || (self.model.isAppMenuPresented && self.model.appMenuFrame.contains(point))
        }
        panel.actionPreferences = { [weak model] in model?.actionPreferences ?? SettingsPreferences() }
        model.onFormChange = { [weak self] editing in
            guard let self else { return }
            self.panel.editingForm = editing
            if editing {
                self.snapHeight(to: self.availableShellHeight)
            } else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.panel.isKeyWindow, !self.panel.editingForm else { return }
                    self.focusActiveField(moveCaretToEnd: true)
                }
            }
        }
        model.onEnterClipboard = { [weak self] query in
            self?.enterClipboardFromSearch(query: query)
        }
        model.onLeaveClipboard = { [weak self] in
            guard let self, self.isVisible, self.presentation.isClipboard else { return }
            self.switchToSearch(preserveExistingSearchState: true, query: nil)
        }
        model.onWillHide = { [weak self] in self?.prepareForHide() }
        model.onHide = { [weak self] in self?.hide() }
        model.onHidePreservingState = { [weak self] in self?.hide(preservingState: true) }
        model.onQuickPreview = { [weak self] payload in
            guard let self else { return }
            ContentPreviewWindow.quick.show(payload, from: self.panel,
                shortcut: self.model.actionPreferences.shortcut(.launcherPreview), onBlur: self.panel.onBlur)
        }
        resultReveal.onStep = { [weak self] height in
            guard let self else { return }
            self.shellHeight = CGFloat(height)
            self.layoutSurfaces()
        }
    }

    var onOpenSettings: () -> Void {
        get { panel.onOpenSettings }
        set { panel.onOpenSettings = newValue }
    }

    var isVisible: Bool { panel.isVisible || clipboard.isKeepingOpenForPaste }
    var isClipboardActive: Bool { presentation.isPresented && presentation.isClipboard }

    private var shouldExpandSearch: Bool {
        if model.activeForm != nil || model.launcherWindowMode == .expanded || model.isWindowSearch || model.isMenuSearch {
            return true
        }
        let isEmptyRoot = !model.hasScope && model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.terminal == nil
        if isEmptyRoot { return false }
        return !model.results.isEmpty || model.hasScope || model.status != nil || model.terminal != nil
            || model.calculation != nil || model.unitConversion != nil || model.currencyConversion != nil
            || model.timeZoneConversion != nil
    }

    func toggle() {
        if !NSApp.isHidden && isVisible {
            if presentation.isClipboard {
                switchToSearch(preserveExistingSearchState: true, query: nil)
            } else if model.isWindowSearch || model.isDirectFilterSession {
                switchToSearch(preserveExistingSearchState: false, query: nil)
            } else {
                hide(preservingState: true)
            }
        } else {
            showSearch()
        }
    }

    func toggleClipboard() {
        if !NSApp.isHidden && isVisible {
            if presentation.isClipboard {
                hide()
            } else {
                switchToClipboard(query: nil, scope: nil, openedDirectly: true)
            }
        } else {
            showClipboard()
        }
    }

    func toggleWindowSearch() {
        if !NSApp.isHidden && isVisible && !presentation.isClipboard && model.isWindowSearch {
            hide()
        } else {
            showWindowSearch()
        }
    }

    func showSearch(query: String? = nil, on targetScreen: NSScreen? = nil) {
        if isVisible {
            switchToSearch(preserveExistingSearchState: query == nil && !(model.isWindowSearch || model.isDirectFilterSession),
                           query: query)
            return
        }
        present(mode: .search(query: query), on: targetScreen)
    }

    /// Keep the tour visible during cold layout. Crossfade the two real windows
    /// without moving the search field or competing with live result resizing.
    func showSearchFromOnboarding(_ tour: NSWindow) {
        let screen = tour.screen
        guard !isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            tour.close()
            showSearch(on: screen)
            return
        }
        tour.ignoresMouseEvents = true
        tour.isMovable = false // Exclude the closing window from behindOwnWindow.
        let reveal = SurfaceSpring()
        onboardingReveal = reveal
        reveal.onStep = { [weak self] progress in
            self?.panel.alphaValue = progress
            tour.alphaValue = (1 - progress) * (1 - progress)
            if progress == 1 {
                self?.onboardingReveal = nil
                tour.close()
            }
        }
        reveal.set(0)
        showSearch(on: screen)
        if panel.isVisible {
            reveal.animate(to: 1, response: 0.26, damping: 1, in: panel)
        } else {
            reveal.set(1)
        }
    }

    /// Commands can share the search shell without opening a new search session.
    func showCommand(query: String? = nil) {
        if isVisible {
            if presentation.isClipboard {
                leaveClipboardState()
                searchInitializedInSession = true
            }
            if let query {
                switchToSearch(preserveExistingSearchState: false, query: query)
                return
            }
            if model.activeForm != nil {
                panel.editingForm = true
                presentation.hasExpanded = true
                snapHeight(to: availableShellHeight)
            }
            panel.makeKeyAndOrderFront(nil)
            return
        }
        present(mode: .command(query: query))
    }

    func showClipboard(query: String? = nil,
                       scope: ClipboardAccess.SearchScope = .all,
                       openedDirectly: Bool = true,
                       on targetScreen: NSScreen? = nil) {
        if isVisible {
            switchToClipboard(query: query, scope: scope == .all && query == nil ? nil : scope, openedDirectly: openedDirectly)
            return
        }
        present(mode: .clipboard(query: query, scope: scope, openedDirectly: openedDirectly), on: targetScreen)
    }

    func showWindowSearch(on targetScreen: NSScreen? = nil, query: String? = nil) {
        if isVisible {
            if presentation.isClipboard {
                leaveClipboardState()
            }
            searchInitializedInSession = true
            if !model.isWindowSearch {
                model.enterWindowSearch(query: query ?? "")
            } else if let query {
                model.setFilter(.windows, query: query)
            }
            presentation.hasExpanded = true
            snapHeight(to: availableShellHeight)
            focusActiveField(moveCaretToEnd: true)
            panel.makeKeyAndOrderFront(nil)
            return
        }
        present(mode: .windowSearch(query: query), on: targetScreen)
    }

    func toggleMenuSearch() {
        if !NSApp.isHidden && isVisible && !presentation.isClipboard && model.isMenuSearch {
            hide()
        } else {
            showMenuSearch()
        }
    }

    func showMenuSearch(on targetScreen: NSScreen? = nil) {
        if isVisible {
            if presentation.isClipboard {
                leaveClipboardState()
            }
            searchInitializedInSession = true
            if !model.isMenuSearch {
                model.enterMenuSearch(directly: true)
            }
            presentation.hasExpanded = true
            snapHeight(to: availableShellHeight)
            focusActiveField(moveCaretToEnd: true)
            panel.makeKeyAndOrderFront(nil)
            return
        }
        present(mode: .menuSearch, on: targetScreen)
    }

    func openScriptRunHistory(selecting recordID: UUID) {
        if isVisible {
            if presentation.isClipboard { leaveClipboardState() }
            model.openScriptRunHistory(selecting: recordID)
            showLauncherFilter(.scriptHistory)
        } else {
            present(mode: .scriptRun(recordID))
        }
    }

    func toggleLauncherFilter(_ filter: LauncherFilter) {
        if !NSApp.isHidden && isVisible && !presentation.isClipboard && model.filter == filter {
            hide()
        } else {
            showLauncherFilter(filter)
        }
    }

    func showLauncherFilter(_ filter: LauncherFilter, query: String? = nil, on targetScreen: NSScreen? = nil) {
        if isVisible {
            if presentation.isClipboard {
                leaveClipboardState()
            }
            searchInitializedInSession = true
            if model.filter != filter {
                model.enterLauncherFilter(filter, directly: true, query: query ?? "")
            } else if let query {
                // Keep the live snapshot when a new link replaces a ⌘H parent or HUD selection.
                if filter == .scriptHistory {
                    model.scriptHistoryReturn = nil
                    model.scriptHistoryTarget = nil
                }
                model.setFilter(filter, query: query)
                model.filterOpenedDirectly = true
            }
            presentation.hasExpanded = true
            snapHeight(to: availableShellHeight)
            focusActiveField(moveCaretToEnd: true)
            panel.makeKeyAndOrderFront(nil)
            return
        }
        present(mode: .launcherFilter(filter, query: query), on: targetScreen)
    }

    private func enterClipboardFromSearch(query: String) {
        guard isVisible else { return }
        switchToClipboard(query: query, scope: .all, openedDirectly: false)
    }

    private func leaveClipboardToSearch() {
        guard isVisible, presentation.isClipboard else { return }
        if model.isClipboardScope {
            model.leaveCommand()
        } else {
            // A direct Clipboard jump may have interrupted another subpage. Restore only a root search.
            switchToSearch(preserveExistingSearchState: !model.hasScope, query: nil)
        }
    }

    private func leaveClipboardState() {
        if searchInitializedInSession { model.prepareForPresentation(resuming: true) }
        if model.isClipboardScope {
            model.isClipboardScope = false
            model.clipboardScopeText = ""
            model.update()
        }
        ContentPreviewWindow.quick.dismiss(from: panel)
        clipboard.suspendHostedSession()
        presentation.isClipboard = false
        panel.showingClipboard = false
        panel.title = ""
    }

    private func switchToClipboard(query: String?, scope: ClipboardAccess.SearchScope?, openedDirectly: Bool) {
        ContentPreviewWindow.quick.dismiss(from: panel)
        model.closeActionsMenu()
        model.closeAppMenu()
        model.typeMenu.close()
        model.tagMenu.close()
        if model.activeForm != nil {
            model.closeForm()
        }
        if !clipboardInitializedInSession {
            clipboard.startHostedSession(
                pasteTarget: sessionPasteTarget,
                query: query,
                scope: scope ?? .all,
                openedDirectly: openedDirectly
            )
            clipboardInitializedInSession = true
        } else {
            clipboard.resumeHostedSession(
                query: query,
                scope: scope,
                openedDirectly: openedDirectly
            )
        }
        model.suspendActions()
        presentation.isClipboard = true
        panel.showingClipboard = true
        panel.title = NSLocalizedString("剪贴板历史", comment: "")
        snapHeight(to: availableShellHeight)
        update(LauncherChrome(toast: clipboard.status))
        updateOutsideClickDismissal()
        focusActiveField(moveCaretToEnd: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func switchToSearch(preserveExistingSearchState: Bool, query: String?) {
        let wasClipboard = presentation.isClipboard
        if wasClipboard {
            leaveClipboardState()
        } else {
            ContentPreviewWindow.quick.dismiss(from: panel)
            model.closeActionsMenu()
            model.closeAppMenu()
        }
        if !searchInitializedInSession {
            model.rebuildProviders()
            model.prepareForPresentation()
            searchInitializedInSession = true
            if let query, !query.isEmpty {
                model.setFilter(.all, query: query)
            }
        } else if !preserveExistingSearchState {
            model.rebuildProviders()
            model.setFilter(.all, query: query ?? "")
        } else if let query {
            model.setFilter(.all, query: query)
        } else if !wasClipboard && model.hasScope {
            model.setFilter(.all, query: "")
        }
        let expanded = shouldExpandSearch
        presentation.hasExpanded = expanded
        snapHeight(to: expanded ? availableShellHeight : LauncherLayout.inputHeight)
        update(LauncherChrome(toast: model.toast))
        updateOutsideClickDismissal()
        focusActiveField(moveCaretToEnd: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func snapHeight(to height: CGFloat) {
        resizeTask?.cancel()
        resizeTask = nil
        resultReveal.stop()
        let clamped = min(availableShellHeight, max(LauncherLayout.inputHeight, ceil(height)))
        shellHeight = clamped
        targetShellHeight = clamped
        resultReveal.set(Double(clamped))
        hosting?.frame = NSRect(x: 0, y: shellHeight - availableShellHeight,
                                width: LauncherLayout.toolbarWidth, height: availableShellHeight)
        layoutSurfaces()
    }

    private func focusActiveField(moveCaretToEnd: Bool = false) {
        guard !panel.editingForm else { return }
        panel.contentView?.superview?.layoutSubtreeIfNeeded()
        panel.contentView?.layoutSubtreeIfNeeded()
        let field = presentation.isClipboard ? clipboardSearchField : searchField
        guard let field, field.window === panel else { return }
        panel.makeFirstResponder(field)
        if moveCaretToEnd, let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() {
            let end = (editor.string as NSString).length
            editor.setSelectedRange(NSRange(location: end, length: 0))
            (field as? CompletionTextField)?.updateCompletion()
        }
    }

    private func setKeepingOpenForPasteHidden(_ hidden: Bool) {
        if hidden {
            outsideClickDismissal.hide()
            panel.orderOut(nil)
        } else {
            panel.makeKeyAndOrderFront(nil)
            focusActiveField(moveCaretToEnd: true)
            updateOutsideClickDismissal()
        }
    }

    private func previewAction(for event: NSEvent) -> LauncherQuickPreview? {
        guard !model.typeMenu.isPresented, !model.tagMenu.isPresented,
              model.actionPreferences.shortcut(.launcherPreview).matches(event),
              (panel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return nil }
        if model.pluginUI?.actions.contains(where: { PluginShortcut.matches(event, $0.shortcut) }) == true { return nil }
        return model.quickPreviewPayload
    }

    func handlePreviewKey(_ event: NSEvent) -> Bool {
        guard let payload = previewAction(for: event) else { return false }
        if !event.isARepeat {
            model.closeActionsMenu()
            model.onQuickPreview(payload)
        }
        return true
    }

    func show(on targetScreen: NSScreen? = nil, windowSearch: Bool = false, menuSearch: Bool = false, initialQuery: String? = nil) {
        let mode: InitialMode
        if windowSearch {
            mode = .windowSearch(query: initialQuery)
        } else if menuSearch {
            mode = .menuSearch
        } else {
            mode = .search(query: initialQuery)
        }
        present(mode: mode, on: targetScreen)
    }

    private func present(mode: InitialMode, on targetScreen: NSScreen? = nil) {
        guard NSApp.activationPolicy() != .prohibited else { return }
        LauncherPresentationTrace.record("show-request", panel: panel)
        let isFirstOpen = hosting == nil
        WindowDiagnostics.shared.record("launcher-show-start", window: panel, includeEvent: true, extra: [
            ("first", isFirstOpen ? "1" : "0"),
        ])
        // Menu/Dock reopen requests can arrive while the launcher is visible.
        // Resetting the spring then would leave the unchanged chrome at alpha 0.
        guard !panel.isVisible else {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        popToRootTask?.cancel()
        popToRootTask = nil
        expireSuspendedSessionIfNeeded()
        let resumingSuspended = hasSuspendedSearchSession
        if resumingSuspended {
            switch mode {
            case .search(let initialQuery) where initialQuery == nil:
                break
            case .command:
                hasSuspendedSearchSession = false
                suspendedAt = nil
            default:
                expireSuspendedSession()
            }
        }
        // Capture the previous app's source before the field editor takes focus.
        if mode.usesLauncherInputSource, model.activeForm == nil {
            inputSource.prepare(target: model.app.preferences.launcherInputSourceID)
        }
        let behindOwnWindow = NSApp.keyWindow.flatMap { window -> NSWindow? in
            guard !(window is LauncherPanel), window.isVisible, window.canBecomeMain, window.isMovable else { return nil }
            return window
        }
        let capturedPasteTarget = ClipboardPasteTarget.capture()
        sessionPasteTarget = capturedPasteTarget
        model.capturePasteTarget(capturedPasteTarget)
        model.recordBehindLauncherTarget(ownWindow: behindOwnWindow, externalPID: ToolService.frontmostExternalApplicationPID())

        let screen = targetScreen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let f = screen?.visibleFrame {
            presentation.maxShellHeight = LauncherLayout.expandedHeight(forVisibleHeight: f.height)
        } else {
            presentation.maxShellHeight = LauncherLayout.expandedHeight
        }

        let startsInClipboard: Bool
        let startsExpanded: Bool
        let resumedSearchSession: Bool
        var pendingSearchInitialQuery: String?
        switch mode {
        case .search(let initialQuery):
            startsInClipboard = false
            resumedSearchSession = hasSuspendedSearchSession && initialQuery == nil
            hasSuspendedSearchSession = false
            suspendedAt = nil
            model.rebuildProviders()
            if resumedSearchSession {
                startsExpanded = shouldExpandSearch
                model.prepareForPresentation(resuming: true)
            } else {
                startsExpanded = model.activeForm != nil || model.launcherWindowMode == .expanded
                model.prepareForPresentation()
            }
            searchInitializedInSession = true
            clipboardInitializedInSession = false
            pendingSearchInitialQuery = initialQuery
        case .command(let initialQuery):
            startsInClipboard = false
            resumedSearchSession = false
            model.rebuildProviders()
            startsExpanded = model.activeForm != nil || model.launcherWindowMode == .expanded
            model.prepareForPresentation()
            searchInitializedInSession = true
            clipboardInitializedInSession = false
            pendingSearchInitialQuery = initialQuery
        case .windowSearch(let initialQuery):
            startsInClipboard = false
            resumedSearchSession = false
            startsExpanded = true
            model.enterWindowSearch(query: initialQuery ?? "")
            searchInitializedInSession = true
            clipboardInitializedInSession = false
        case .menuSearch:
            startsInClipboard = false
            resumedSearchSession = false
            startsExpanded = true
            model.enterMenuSearch(directly: true)
            searchInitializedInSession = true
            clipboardInitializedInSession = false
        case .scriptRun(let recordID):
            startsInClipboard = false
            resumedSearchSession = false
            startsExpanded = true
            model.openScriptRunHistory(selecting: recordID)
            searchInitializedInSession = true
            clipboardInitializedInSession = false
        case .launcherFilter(let filter, let initialQuery):
            startsInClipboard = false
            resumedSearchSession = false
            startsExpanded = true
            model.enterLauncherFilter(filter, directly: true, query: initialQuery ?? "")
            searchInitializedInSession = true
            clipboardInitializedInSession = false
        case .clipboard(let initialQuery, let scope, let openedDirectly):
            startsInClipboard = true
            resumedSearchSession = false
            startsExpanded = false
            searchInitializedInSession = false
            clipboardInitializedInSession = true
            clipboard.startHostedSession(
                pasteTarget: capturedPasteTarget,
                query: initialQuery,
                scope: scope,
                openedDirectly: openedDirectly
            )
        }

        panel.editingForm = !startsInClipboard && model.activeForm != nil

        // Every show is a fresh content session, but keeps the same glass and input.
        presentation.sessionID = UUID()
        presentation.isClipboard = startsInClipboard
        presentation.hasExpanded = startsExpanded
        presentation.statusHeight = 0
        model.isPresented = !startsInClipboard
        presentation.isPresented = true
        panel.showingClipboard = startsInClipboard
        panel.title = startsInClipboard ? NSLocalizedString("剪贴板历史", comment: "") : ""
        shellHeight = (startsInClipboard || startsExpanded) ? availableShellHeight : LauncherLayout.inputHeight
        targetShellHeight = shellHeight
        resultReveal.set(Double(shellHeight))
        // Install first content at its final screen frame, not at the origin.
        layoutSurfaces(at: screen.map { WindowSnapPlacement.launcher.topLeft(in: $0.visibleFrame, size: panel.frame.size) })
        if hosting == nil {
            let view = NSHostingView(rootView: AnyView(LauncherView(
                model: model,
                presentation: presentation,
                clipboard: clipboard,
                onHeightChange: { [weak self] sessionID, height in
                    guard let self, self.presentation.isPresented,
                          self.presentation.sessionID == sessionID else { return }
                    self.resizeTask?.cancel()
                    self.resizeTask = Task { @MainActor [weak self] in
                        guard !Task.isCancelled, let self, self.presentation.isPresented,
                              self.presentation.sessionID == sessionID else { return }
                        self.resize(to: height)
                    }
                },
                onChromeChange: { [weak self] sessionID, chrome in
                    guard let self, self.presentation.isPresented,
                          self.presentation.sessionID == sessionID else { return }
                    self.update(chrome)
                },
                onSearchFieldCreated: { [weak self] field in
                    self?.searchField = field
                    if let self, self.presentation.isPresented, !self.presentation.isClipboard,
                       self.panel.isVisible, self.panel.isKeyWindow, !self.panel.editingForm,
                       field.window === self.panel {
                        self.panel.makeFirstResponder(field)
                        self.applyInputSourceIfFocused()
                    }
                },
                onClipboardSearchFieldCreated: { [weak self] field in
                    self?.clipboardSearchField = field
                    if let self, self.presentation.isPresented, self.presentation.isClipboard,
                       self.panel.isVisible, self.panel.isKeyWindow, !self.panel.editingForm,
                       field.window === self.panel {
                        self.panel.makeFirstResponder(field)
                    }
                }
            )
            .frame(maxHeight: .infinity, alignment: .top)))
            view.sizingOptions = []
            let size = NSSize(width: LauncherLayout.toolbarWidth, height: shellHeight)
            let container = NSView(frame: NSRect(origin: .zero, size: size))
            container.clipsToBounds = true
            view.frame = NSRect(x: 0, y: size.height - availableShellHeight,
                                width: size.width, height: availableShellHeight)
            view.autoresizingMask = [.width, .minYMargin]
            container.addSubview(view)
            panel.contentView = WindowSurface.glassContentView(container, cornerRadius: LauncherLayout.shellCornerRadius)
            hosting = view
            LauncherPresentationTrace.record("content-installed", panel: panel)
        } else {
            WindowSurface.reconcile(panel)
            // Re-resolve the stable canvas when moving between differently sized screens.
            hosting?.frame = NSRect(x: 0, y: shellHeight - availableShellHeight,
                                    width: LauncherLayout.toolbarWidth, height: availableShellHeight)
        }
        // Cold SwiftUI/glass construction can leave the first backing-store
        // update pending. Finish layout, including AppKit's frame view, while
        // the window is still off screen rather than ordering an empty frame.
        panel.contentView?.superview?.layoutSubtreeIfNeeded()
        panel.contentView?.layoutSubtreeIfNeeded()
        if let surface = panel.contentView {
            WindowSurface.updateCorners(of: surface,
                radius: LauncherLayout.shellCornerRadius, circular: true)
        }
        // The launcher owns focus timing; no creation-time async request can outlive a show.
        let activeField = startsInClipboard ? clipboardSearchField : searchField
        if !panel.editingForm, let activeField, activeField.window === panel {
            panel.makeFirstResponder(activeField)
            LauncherPresentationTrace.record("editor-focused", panel: panel)
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        panel.displayIfNeeded()
        LauncherPresentationTrace.record("layout-ready", panel: panel)
        panel.makeKeyAndOrderFront(nil)
        if panel.isVisible {
            let usage = UsageStore(model.app.store.db)
            let opened = Date()
            Task.detached(priority: .utility) {
                do {
                    try usage.recordLauncherOpen(at: opened)
                    NotificationCenter.default.post(name: .usageDidChange, object: nil)
                } catch {
                    NSLog("Failed to record Launcher usage: %@", String(describing: error))
                }
            }
        }
        applyInputSourceIfFocused()
        if resumedSearchSession, !panel.editingForm {
            focusActiveField(moveCaretToEnd: true)
        }
        LauncherPresentationTrace.record("ordered-front", panel: panel)
        if let initialQuery = pendingSearchInitialQuery, !initialQuery.isEmpty {
            model.setFilter(.all, query: initialQuery)
        }
        if isFirstOpen {
            WindowDiagnostics.shared.recordLauncherFirstOpen(panel: panel)
        }
        updateOutsideClickDismissal()
    }

    private func applyInputSourceIfFocused() {
        guard panel.isKeyWindow, !presentation.isClipboard, !panel.editingForm,
              let editor = searchField?.currentEditor() as? NSTextView, editor === panel.firstResponder,
              !editor.hasMarkedText() else { return }
        inputSource.searchFieldDidFocus()
    }

    private func updateOutsideClickDismissal() {
        #if DEBUG
        if suppressAutoDismiss { outsideClickDismissal.hide(); return }
        #endif
        if clipboard.suppressAutoDismiss && !(presentation.isClipboard && clipboard.isActionsMenuPresented) {
            outsideClickDismissal.hide()
            return
        }
        guard panel.isVisible,
              !clipboard.isDragging,
              !clipboard.isKeepingOpenForPaste,
              !clipboard.isConfirmingClearAllDialog else {
            outsideClickDismissal.hide()
            return
        }
        outsideClickDismissal.show(contains: { [weak self] point in
            guard let self else { return false }
            if self.panel.selectingPath || self.panel.attachedSheet != nil || self.model.requestingContactsAccess || self.model.isConfirmingQuit || self.model.isConfirmingAction || self.model.isConfirmingPluginCommand
                || self.clipboard.isConfirmingClearAllDialog
                || AppDialogPresenter.shared.isPresenting(in: self.panel) { return true }
            if ContentPreviewWindow.quick.contains(point, from: self.panel) { return true }
            if self.panel.containsFormPopover(point) { return true }
            let surfaces = [self.panel]
            return surfaces.contains { $0.isVisible && !$0.ignoresMouseEvents && $0.alphaValue > 0 && $0.frame.contains(point) }
        }, dismiss: { [weak self] in
            guard let self else { return }
            guard !self.panel.selectingPath else { return }
            if self.clipboard.suppressAutoDismiss && self.presentation.isClipboard {
                self.clipboard.isActionsMenuPresented = false
            } else {
                self.hide(preservingState: !self.presentation.isClipboard)
            }
        })
    }

    private func update(_ next: LauncherChrome) {
        chrome = next
        layoutSurfaces()
    }

    /// Only a new presentation resets the anchor. Use the actual top edge
    /// throughout expansion and mode switches, including after a header drag.
    private func layoutSurfaces(at initial: NSPoint? = nil) {
        let width = LauncherLayout.toolbarWidth
        let height = shellHeight.rounded()
        var origin = initial ?? NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        if initial == nil, height > panel.frame.height, let visible = panel.screen?.visibleFrame {
            // A compact launcher can be dropped too low for the results to fit.
            origin.y = max(origin.y, min(visible.maxY, visible.minY + height))
        }
        let frame = NSRect(x: origin.x, y: origin.y - height, width: width, height: height)
        if panel.frame != frame {
            // The display link already animates the frame. Commit the glass,
            // clipping layers and field editor together, without a second layer
            // animation trailing the window during contraction.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            panel.setFrame(frame, display: false)
            panel.contentView?.superview?.layoutSubtreeIfNeeded()
            hosting?.layoutSubtreeIfNeeded()
            CATransaction.commit()
        }
    }

    private func resize(to contentHeight: CGFloat) {
        let height = min(availableShellHeight, max(LauncherLayout.inputHeight, ceil(contentHeight)))
        guard targetShellHeight != height else { return }
        targetShellHeight = height
        // AppKit's origin is at the bottom left; the input stays anchored while expanding down.
        // Reveal the fixed-height glass window while preserving the hosting
        // canvas and field editor. Later result batches keep this target.
        if panel.isVisible,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            // At critical damping this covers 95% of either direction in about 30 ms.
            resultReveal.animate(to: Double(height), response: 0.04, damping: 1, in: panel)
        } else {
            resultReveal.set(Double(height))
        }
    }

    /// Stop in-flight expansion immediately when a submit action is about to hide the panel.
    private func prepareForHide() {
        resultReveal.stop()
        resizeTask?.cancel()
        resizeTask = nil
    }

    /// Keep the light shell/header; explicitly unmount result content and cancel its work.
    /// Pass `preservingState: true` for passive dismissal (blur / outside click / toggle-off)
    /// so the current query, scope, or form can resume within the configured Pop-to-Root window.
    func hide(preservingState: Bool = false) {
        guard (panel.isVisible || clipboard.isKeepingOpenForPaste), !hiding else { return }
        LauncherPresentationTrace.record("hide-request", panel: panel)
        hiding = true
        defer { hiding = false }
        let wasClipboard = presentation.isClipboard
        inputSource.finish()
        // Invalidate before orderOut or model reset can invoke any old callbacks.
        presentation.isPresented = false
        presentation.isClipboard = false
        presentation.sessionID = UUID()
        panel.showingClipboard = false
        panel.title = ""
        sessionPasteTarget = .unavailable
        searchInitializedInSession = false
        clipboardInitializedInSession = false
        ContentPreviewWindow.quick.dismiss(from: panel)
        outsideClickDismissal.hide()
        resultReveal.stop()
        resizeTask?.cancel()
        resizeTask = nil
        panel.orderOut(nil)
        onboardingReveal?.set(1)
        // Commit orderOut to the window server before off-screen SwiftUI teardown
        // and frame reset so dismissing mid-expansion never freezes a partial frame.
        CATransaction.flush()
        chrome = LauncherChrome()
        panel.makeFirstResponder(nil)
        clipboard.endHostedSession()
        endSearchSession(preservingState: preservingState && !wasClipboard)
        presentation.hasExpanded = false
        presentation.statusHeight = 0
        // Reset the retained shell off-screen. Never leave it expanded until next show.
        let previousFrame = panel.frame
        shellHeight = LauncherLayout.inputHeight
        targetShellHeight = shellHeight
        resultReveal.set(Double(shellHeight))
        if panel.frame == previousFrame {
            hosting?.layoutSubtreeIfNeeded()
        }
        LauncherPresentationTrace.record("session-unmounted", panel: panel)
    }

    func endSearchSession(preservingState: Bool) {
        let behavior = model.app.preferences.launcherPopToRootBehavior
        let shouldPreserve = preservingState && behavior != .immediately && model.hasRetainableState
        popToRootTask?.cancel()
        popToRootTask = nil
        if shouldPreserve {
            model.suspendForHide()
            hasSuspendedSearchSession = true
            suspendedAt = nowProvider()
            schedulePopToRootTimer(for: behavior)
        } else {
            hasSuspendedSearchSession = false
            suspendedAt = nil
            model.reset()
        }
    }

    func refreshPopToRootSchedule() {
        guard hasSuspendedSearchSession, !isVisible else { return }
        popToRootTask?.cancel()
        popToRootTask = nil
        expireSuspendedSessionIfNeeded()
        guard hasSuspendedSearchSession else { return }
        schedulePopToRootTimer(for: model.app.preferences.launcherPopToRootBehavior)
    }

    func expireSuspendedSessionIfNeeded() {
        guard hasSuspendedSearchSession else { return }
        let behavior = model.app.preferences.launcherPopToRootBehavior
        guard let timeout = behavior.timeout else { return }
        let elapsed = suspendedAt.map { nowProvider().timeIntervalSince($0) } ?? timeout
        if timeout <= 0 || elapsed >= timeout {
            expireSuspendedSession()
        }
    }

    func discardSuspendedSession() {
        guard hasSuspendedSearchSession else { return }
        expireSuspendedSession()
    }

    private func expireSuspendedSession() {
        popToRootTask?.cancel()
        popToRootTask = nil
        hasSuspendedSearchSession = false
        suspendedAt = nil
        model.reset()
    }

    private func schedulePopToRootTimer(for behavior: LauncherPopToRootBehavior) {
        guard let timeout = behavior.timeout, timeout > 0 else { return }
        let elapsed = suspendedAt.map { max(0, nowProvider().timeIntervalSince($0)) } ?? 0
        let remaining = timeout - elapsed
        guard remaining > 0 else {
            expireSuspendedSession()
            return
        }
        popToRootTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            self?.expireSuspendedSession()
        }
    }
}

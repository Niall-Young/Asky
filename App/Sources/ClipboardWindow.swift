import AppKit
import os
import SwiftUI
import Contracts
import LocalStore
import ToolService
import Theme
import AVKit
import UniformTypeIdentifiers

extension ClipboardAccess.SearchScope {
    var localizedDescription: String? {
        switch self {
        case .all: NSLocalizedString("搜索名称与识别文字", tableName: "Clipboard", comment: "")
        case .text: NSLocalizedString("仅搜索剪贴板中的文本记录", tableName: "Clipboard", comment: "")
        case .image: NSLocalizedString("仅搜索剪贴板中的图片与识别文字", tableName: "Clipboard", comment: "")
        case .file: NSLocalizedString("仅搜索剪贴板中的文件记录", tableName: "Clipboard", comment: "")
        case .link, .email: nil
        case .video: NSLocalizedString("仅搜索剪贴板中的视频记录", tableName: "Clipboard", comment: "")
        }
    }
}

private final class ClipboardPanel: NSPanel {
    var dismiss: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    var handleKey: (NSEvent) -> Bool = { _ in false }
    var shortcuts: () -> SettingsPreferences = { SettingsPreferences() }
    var onMouseDown: (NSEvent) -> Void = { _ in }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) {
        if let event = NSApp.currentEvent, !shortcuts().shortcut(.clipboardEscape).matches(event) { return }
        dismiss()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { onMouseDown(event) }
        if event.type == .keyDown, handleKey(event) { return }
        if shortcuts().shortcut(.settings).matches(event) { onOpenSettings(); return }
        if shortcuts().shortcut(.clipboardEscape).matches(event),
           (firstResponder as? NSTextView)?.hasMarkedText() != true { dismiss(); return }
        super.sendEvent(event)
    }
}

enum ClipboardHistoryAction: Equatable {
    case preview, askAI, copy, revealInFinder, pasteKeepingOpen, pastePlainText, delete, clearAll
    case pasteImage(ClipboardImageFormat), copyColor(ScreenColorFormat)

    var title: String {
        switch self {
        case .preview: "快速预览"
        case .askAI: "询问 AI"
        case .copy: "复制到剪贴板"
        case .revealInFinder: "在访达中显示"
        case .pasteKeepingOpen: "粘贴并保持窗口开启"
        case .pastePlainText: "粘贴为纯文本"
        case .pasteImage(let format): "粘贴为 \(format.rawValue)"
        case .copyColor(let format): "复制为 \(format.rawValue)"
        case .delete: "删除记录"
        case .clearAll: "清空全部"
        }
    }

    var localizedTitle: String {
        switch self {
        case .pasteImage(let format):
            L10n.format("粘贴为 %@", table: .clipboard, format.rawValue)
        case .copyColor(let format):
            L10n.format("复制为 %@", format.rawValue)
        default:
            NSLocalizedString(title, tableName: "Clipboard", comment: "Clipboard action")
        }
    }

    var shortcut: LocalShortcutAction? {
        switch self {
        case .preview: .clipboardPreview
        case .askAI: .askAI
        case .copy: .clipboardCopy
        case .revealInFinder: .reveal
        case .pasteKeepingOpen: .clipboardPasteKeepingOpen
        case .pastePlainText, .pasteImage, .copyColor: nil
        case .delete: .delete
        case .clearAll: nil
        }
    }

    var isNegative: Bool {
        self == .delete || self == .clearAll
    }

    func actionIcon(destinationIcon: NSImage?) -> LauncherActionIcon {
        switch self {
        case .preview: .glyph("eye")
        case .askAI: .glyph("sparkles")
        case .copy, .copyColor: .glyph("copy")
        case .revealInFinder: .application(bundleID: "com.apple.finder")
        case .pasteKeepingOpen, .pastePlainText, .pasteImage:
            destinationIcon.map { .appImage($0) } ?? .glyph("paste")
        case .delete: .glyph("trash")
        case .clearAll: .glyph("eraser")
        }
    }
}

@MainActor @Observable
final class ClipboardController {
    struct HostCallbacks {
        var isVisible: @MainActor () -> Bool
        var isClipboardActive: @MainActor () -> Bool
        var show: @MainActor (String?) -> Void
        var toggle: @MainActor () -> Void
        var hide: @MainActor () -> Void
        var leaveToSearch: @MainActor () -> Void
        var setKeepingOpenHidden: @MainActor (Bool) -> Void
        var updateDismissal: @MainActor () -> Void
        var handleBlur: @MainActor () -> Void
    }

    private let app: AppModel
    @ObservationIgnored private lazy var panel = makePanel()
    @ObservationIgnored private var panelObservers: [NSObjectProtocol] = []
    private weak var hostPanelOverride: NSPanel?
    private var hostCallbacks: HostCallbacks?
    private let dragSource = ClipboardDragSource()
    private enum SearchOutcome: Sendable {
        case unchanged
        case page(cursor: ClipboardItem?, hasMore: Bool, changedItems: [ClipboardItem]?)
    }

    private var refreshTimer: Timer?
    private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var payloadTask: Task<Void, Never>?
    @ObservationIgnored private var previewWarmup: Task<Void, Never>?
    private var searchGeneration = 0
    private var pendingDeletionIDs: Set<String> = []
    private var clearingHistory = false
    private var searchRevision: Int?
    private var lastFullRefresh = Date.distantPast
    private var pageCursor: ClipboardItem?
    private(set) var hasMore = false
    private(set) var isLoading = false
    private(set) var hasLoadedOnce = false
    private static let pageSize = 40
    private let outsideClickDismissal = OutsideClickDismissal()
    private var toastDismissTask: Task<Void, Never>?
    var actionsMenuFrame: CGRect = .zero
    var appMenuFrame: CGRect = .zero
    var isAppMenuPresented = false {
        didSet {
            guard oldValue != isAppMenuPresented else { return }
            if isAppMenuPresented { isActionsMenuPresented = false }
            if !isAppMenuPresented, !isActionsMenuPresented, !typeMenu.isPresented,
               let field = typeMenu.mainField, let window = field.window, window.isKeyWindow {
                window.makeFirstResponder(field)
            }
            updateOutsideClickDismissal()
        }
    }
    var actionSelection = 0
    /// Bumped only by keyboard navigation, so a row the pointer highlights never scrolls the menu.
    var actionScrollRevision = 0
    var actionSearchQuery = "" {
        didSet { if actionSearchQuery != oldValue { actionSelection = 0 } }
    }
    private var presentedActionKinds: [ClipboardHistoryAction] = []
    var isActionsMenuPresented = false {
        didSet {
            guard oldValue != isActionsMenuPresented else { return }
            if isActionsMenuPresented { isAppMenuPresented = false }
            actionSearchQuery = ""
            actionSelection = 0
            if isActionsMenuPresented { presentedActionKinds = availableActionKinds }
            if !isActionsMenuPresented, let field = typeMenu.mainField, let window = field.window, window.isKeyWindow {
                window.makeFirstResponder(field)
            }
            updateOutsideClickDismissal()
        }
    }
    private var isConfirmingClearAll = false
    private var hiding = false
    private var pasteTarget: ClipboardPasteTarget? {
        didSet {
            hasPasteTarget = pasteTarget?.canPaste == true
            pasteDestination = pasteTarget?.destination
        }
    }
    private(set) var pasteDestination: (name: String, icon: NSImage?)?
    var pasteDestinationName: String? { pasteDestination?.name }
    private var pasteTask: Task<Void, Never>?
    private var keepingOpenForPaste = false
    var openedDirectly = true
    private let pasteTargetProvider: @MainActor () -> ClipboardPasteTarget
    private let revealInFinder: @MainActor ([URL]) -> Void
    private(set) var hasPasteTarget = false
    var onAskAIHandoff: ((AgentDraftHandoff) -> Void)?
    var actionKinds: [ClipboardHistoryAction] {
        isActionsMenuPresented ? menuActionKinds : availableActionKinds
    }

    // The collapsed More button must not stat selected files on every keystroke.
    // Retain the last snapshot through the menu's closing animation.
    fileprivate var menuActionKinds: [ClipboardHistoryAction] {
        let kinds = presentedActionKinds
        let search = ActionMenuSearch(actionSearchQuery)
        return search.tokens.isEmpty ? kinds : kinds.filter { search.matches($0.localizedTitle, $0.title) }
    }

    private var availableActionKinds: [ClipboardHistoryAction] {
        var actions: [ClipboardHistoryAction] = []
        if selectedPreviewFile != nil { actions.append(.preview) }
        actions.append(.copy)
        if canRevealSelectedInFinder { actions.append(.revealInFinder) }
        if let item = selectedItem {
            if item.kind == .image, hasPasteTarget {
                actions.append(contentsOf: ClipboardImageFormat.allCases.map { .pasteImage($0) })
            } else if ClipboardColor(item: item) != nil {
                actions.append(contentsOf: ScreenColorFormat.allCases.map { .copyColor($0) })
            }
        }
        if hasPasteTarget { actions.append(.pasteKeepingOpen) }
        if hasPasteTarget, selectedItem?.kind == .text { actions.append(.pastePlainText) }
        actions.append(contentsOf: [.askAI, .delete, .clearAll])
        return actions
    }
    var isDragging: Bool { dragSource.active }
    var isKeepingOpenForPaste: Bool { keepingOpenForPaste }
    var isConfirmingClearAllDialog: Bool { isConfirmingClearAll }
    var isHostedInLauncher: Bool { hostCallbacks != nil }
    private var hostPanel: NSPanel { hostPanelOverride ?? panel }

    func attachHost(window: NSPanel, callbacks: HostCallbacks) {
        hostPanelOverride = window
        hostCallbacks = callbacks
    }

    func handleMouseDown(at locationInWindow: NSPoint, panelWidth: CGFloat) {
        let buttonWidth: CGFloat = 116
        let moreButton = NSRect(x: panelWidth - GlassWindowLayout.edgeInset - buttonWidth,
                                y: 0, width: buttonWidth, height: LauncherLayout.actionBarHeight)
        if !moreButton.contains(locationInWindow),
           !(isActionsMenuPresented && actionsMenuFrame.contains(locationInWindow)) {
            isActionsMenuPresented = false
        }
    }

    func updateLayout() {
        isActionsMenuPresented = false
        if !isHostedInLauncher { resizePanel() }
    }

    private func resizePanel() {
        guard let screen = panel.screen ?? NSScreen.main else { return }
        let available = screen.visibleFrame.insetBy(dx: 16, dy: 16)
        let height = LauncherLayout.expandedHeight(forVisibleHeight: screen.visibleFrame.height)
        let width = min(WindowMetrics.launcherWidth, available.width)
        let x = min(max(panel.frame.minX, available.minX), available.maxX - width)
        let y = max(available.minY, min(panel.frame.maxY, available.maxY) - height)
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        panel.invalidateShadow()
    }

    func select(_ item: ClipboardItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        selection = index
    }

    var emptyStateDescription: String? {
        if scope == .all {
            return NSLocalizedString("复制文字或图片后会显示在这里", comment: "")
        }
        return scope.localizedDescription
    }

    var selectedItem: ClipboardItem? {
        items.indices.contains(selection) ? items[selection] : nil
    }

    let typeMenu = LauncherTypeMenu<ClipboardAccess.SearchScope>()

    func toggleTypeMenu() {
        if typeMenu.isPresented { typeMenu.close(); return }
        isActionsMenuPresented = false
        typeMenu.open(ClipboardAccess.SearchScope.allCases, selected: scope)
    }

    func selectType(_ type: ClipboardAccess.SearchScope) {
        guard type != scope else { return }
        enterScope(type, initialQuery: query)
    }

    var scope: ClipboardAccess.SearchScope = .all

    private var updatingQueryInternally = false

    var query = "" {
        didSet {
            guard !updatingQueryInternally, query != oldValue else { return }
            isActionsMenuPresented = false
            pageCursor = nil
            hasMore = false
            searchRevision = nil
            let isEmpty = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            requestPage(append: false, debounce: !isEmpty, resetSelection: true)
        }
    }

    func enterScope(_ newScope: ClipboardAccess.SearchScope, initialQuery: String = "") {
        isActionsMenuPresented = false
        typeMenu.close()
        scope = newScope
        items = []
        updatingQueryInternally = true
        query = initialQuery
        updatingQueryInternally = false
        pageCursor = nil
        hasMore = false
        searchRevision = nil
        selection = 0
        requestPage(append: false, debounce: false, resetSelection: true)
    }

    func backspaceOnEmpty() -> Bool {
        if scope != .all {
            selectType(.all)
            return true
        }
        guard let hostCallbacks else { return false }
        hostCallbacks.leaveToSearch()
        return true
    }

    func returnToLauncher() {
        if let hostCallbacks { hostCallbacks.leaveToSearch() }
        else { hide() }
    }

    var appMenuActions: LauncherAppMenuActions {
        .standard(app: app, beforeOpen: { [weak self] in self?.hide() })
    }

    func escape() {
        if isAppMenuPresented { isAppMenuPresented = false }
        else if typeMenu.isPresented { typeMenu.close() }
        else if isActionsMenuPresented { isActionsMenuPresented = false }
        else if scope != .all { selectType(.all) }
        else { returnToLauncher() }
    }
    var items: [ClipboardItem] = []
    var selection = 0 { didSet { if selection != oldValue { isActionsMenuPresented = false } } }
    var suppressAutoDismiss = false { didSet { updateOutsideClickDismissal() } }
    private var keepsOpenForTesting: Bool { suppressAutoDismiss }
    var status: StatusToast? {
        didSet {
            toastDismissTask?.cancel()
            toastDismissTask = nil
            guard let status else { return }
            let duration = status.kind == .error || status.kind == .warning
                ? WindowRoomHUD.alertDuration
                : WindowRoomHUD.defaultDuration
            WindowRoomHUD.shared.show(status.message, kind: status.kind, duration: duration)
            toastDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: duration)
                guard !Task.isCancelled else { return }
                self?.status = nil
            }
        }
    }

    init(app: AppModel,
         pasteTargetProvider: @escaping @MainActor () -> ClipboardPasteTarget = ClipboardPasteTarget.capture,
         revealInFinder: @escaping @MainActor ([URL]) -> Void = ToolService.revealInFinder) {
        self.app = app
        self.pasteTargetProvider = pasteTargetProvider
        self.revealInFinder = revealInFinder
    }

    isolated deinit {
        for observer in panelObservers { NotificationCenter.default.removeObserver(observer) }
        refreshTimer?.invalidate()
        searchTask?.cancel()
        payloadTask?.cancel()
        previewWarmup?.cancel()
        toastDismissTask?.cancel()
        pasteTask?.cancel()
    }

    private func makePanel() -> ClipboardPanel {
        let panel = ClipboardPanel(contentRect: NSRect(x: 0, y: 0, width: WindowMetrics.launcherWidth, height: LauncherLayout.expandedHeight),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.level = .normal
        panel.title = NSLocalizedString("剪贴板历史", comment: "")
        panel.dismiss = { [weak self] in
            guard let self else { return }
            self.escape()
        }
        panel.onMouseDown = { [weak self] event in
            guard let self else { return }
            self.handleMouseDown(at: event.locationInWindow, panelWidth: self.panel.frame.width)
        }
        panel.handleKey = { [weak self] in self?.handleActionKey($0) ?? false }
        panel.onOpenSettings = { [weak app] in app?.openSettings() }
        panel.shortcuts = { [weak app] in app?.preferences ?? SettingsPreferences() }
        // Keyboard application switching must also remove outside-click observation.
        let resigned = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                ContentPreviewWindow.quick.releaseShortcut(in: self.panel)
                self.handleBlur()
            }
        }
        let becameKey = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.panel.level = .floating
                ContentPreviewWindow.quick.captureShortcut(
                    in: self.panel,
                    shortcuts: [self.app.preferences.shortcut(.clipboardPreview)]
                ) { [weak self] event in
                    self?.previewFile(for: event) != nil
                }
            }
        }
        panelObservers = [resigned, becameKey]
        return panel
    }

    /// The panel frame is exactly the glass shell, so the system shadow follows it.
    private var shellFrame: NSRect { hostPanel.frame }

    var isVisible: Bool {
        if let hostCallbacks { return hostCallbacks.isVisible() && hostCallbacks.isClipboardActive() }
        return panel.isVisible
    }

    func toggle() {
        if let hostCallbacks {
            hostCallbacks.toggle()
            return
        }
        panel.isVisible ? hide() : show()
    }

    private func handleBlur() {
        guard !ScreenshotSelectionOverlaySession.isOverlayVisible else { return }
        if let hostCallbacks {
            hostCallbacks.handleBlur()
            return
        }
        guard !ContentPreviewWindow.quick.isShowing(from: panel),
              !keepsOpenForTesting, !dragSource.active, !keepingOpenForPaste, !isConfirmingClearAll else { return }
        hide()
    }

    func startHostedSession(pasteTarget: ClipboardPasteTarget,
                            query initialQuery: String? = nil,
                            scope initialScope: ClipboardAccess.SearchScope = .all,
                            openedDirectly: Bool) {
        pasteTask?.cancel()
        keepingOpenForPaste = false
        self.pasteTarget = pasteTarget
        self.openedDirectly = openedDirectly
        isActionsMenuPresented = false
        isAppMenuPresented = false
        scope = initialScope
        updatingQueryInternally = true
        query = initialQuery ?? ""
        updatingQueryInternally = false
        items = []
        selection = 0
        pageCursor = nil
        hasMore = false
        hasLoadedOnce = false
        searchRevision = nil
        status = nil
        refresh()
        startRefreshTimer()
    }

    func resumeHostedSession(query overrideQuery: String? = nil,
                             scope overrideScope: ClipboardAccess.SearchScope? = nil,
                             openedDirectly: Bool) {
        self.openedDirectly = openedDirectly
        typeMenu.close()
        isActionsMenuPresented = false
        isAppMenuPresented = false
        if let overrideScope {
            enterScope(overrideScope, initialQuery: overrideQuery ?? "")
        } else if let overrideQuery {
            if scope != .all {
                enterScope(.all, initialQuery: overrideQuery)
            } else {
                query = overrideQuery
            }
        } else {
            refresh(onlyIfChanged: true)
        }
        startRefreshTimer()
    }

    func suspendHostedSession() {
        typeMenu.close()
        isActionsMenuPresented = false
        isAppMenuPresented = false
        status = nil
        refreshTimer?.invalidate()
        refreshTimer = nil
        cancelSearch()
    }

    private func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        payloadTask?.cancel()
        payloadTask = nil
        previewWarmup?.cancel()
        previewWarmup = nil
        searchGeneration += 1
        if isLoading { searchRevision = nil }
        isLoading = false
    }

    func endHostedSession() {
        typeMenu.close()
        if keepingOpenForPaste { pasteTask?.cancel() }
        keepingOpenForPaste = false
        openedDirectly = true
        isActionsMenuPresented = false
        isAppMenuPresented = false
        status = nil
        refreshTimer?.invalidate()
        refreshTimer = nil
        cancelSearch()
        hasLoadedOnce = false
        scope = .all
        updatingQueryInternally = true
        query = ""
        updatingQueryInternally = false
        items = []
        selection = 0
        pageCursor = nil
        hasMore = false
        searchRevision = nil
        ClipboardDetailCache.clear()
        ClipboardAccess.purgePreviewCaches()
    }

    private func startRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(onlyIfChanged: true) }
        }
        refreshTimer?.tolerance = 0.25
    }

    func show(query initialQuery: String? = nil) {
        if let hostCallbacks {
            hostCallbacks.show(initialQuery)
            return
        }
        preparePanel(query: initialQuery)
        panel.level = .floating
        panel.orderFrontRegardless()
        panel.makeKey()
        updateOutsideClickDismissal()
        startRefreshTimer()
    }

    /// Build the same panel for offscreen rendering without ordering it or taking focus.
    @discardableResult
    func preparePanel(query initialQuery: String? = nil) -> NSPanel {
        pasteTask?.cancel()
        keepingOpenForPaste = false
        openedDirectly = true
        pasteTarget = pasteTargetProvider()
        scope = .all
        updatingQueryInternally = true
        query = initialQuery ?? ""
        updatingQueryInternally = false
        items = []
        selection = 0
        pageCursor = nil
        hasMore = false
        hasLoadedOnce = false
        searchRevision = nil
        status = nil
        refresh()
        // Every opening starts from the default spot; a drag only moves this session.
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            let width = min(WindowMetrics.launcherWidth, frame.width - 32)
            let height = LauncherLayout.expandedHeight(forVisibleHeight: frame.height)
            let size = NSSize(width: width, height: height)
            let anchor = WindowSnapPlacement.launcher.topLeft(in: frame, size: size)
            panel.setFrame(NSRect(x: anchor.x, y: anchor.y - height, width: width, height: height), display: false)
        }
        updateLayout()
        let host = NSHostingView(rootView: ClipboardHistoryView(controller: self))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: panel.frame.size)
        let contentView = WindowSurface.glassContentView(host, cornerRadius: ClipboardHistoryView.cornerRadius)
        panel.contentView = contentView
        WindowSurface.updateCorners(of: contentView, radius: ClipboardHistoryView.cornerRadius, circular: true)
        panel.invalidateShadow()
        return panel
    }

    func hide() {
        if let hostCallbacks {
            hostCallbacks.hide()
            return
        }
        guard !hiding else { return }
        hiding = true
        typeMenu.close()
        if keepingOpenForPaste { pasteTask?.cancel() }
        keepingOpenForPaste = false
        defer { hiding = false }
        isActionsMenuPresented = false
        isAppMenuPresented = false
        ContentPreviewWindow.quick.dismiss(from: panel)
        outsideClickDismissal.hide()
        status = nil
        refreshTimer?.invalidate()
        refreshTimer = nil
        cancelSearch()
        hasLoadedOnce = false
        panel.orderOut(nil)
        panel.contentView = nil
        pageCursor = nil
        items = []
        ClipboardDetailCache.clear()
        ClipboardAccess.purgePreviewCaches()
    }

    private func updateOutsideClickDismissal() {
        if let hostCallbacks {
            hostCallbacks.updateDismissal()
            return
        }
        guard !isConfirmingClearAll, panel.isVisible, (!keepsOpenForTesting || isActionsMenuPresented), !dragSource.active else { outsideClickDismissal.hide(); return }
        outsideClickDismissal.show(contains: { [weak self] point in
            guard let self else { return false }
            return self.shellFrame.contains(point) || ContentPreviewWindow.quick.contains(point, from: self.panel)
        }, dismiss: { [weak self] in
            guard let self else { return }
            if self.keepsOpenForTesting { self.isActionsMenuPresented = false } else { self.hide() }
        })
    }

    func toggleActionsMenu() {
        guard selectedItem != nil else { return }
        isActionsMenuPresented.toggle()
    }

    func performSelectedAction(_ index: Int) {
        guard let item = selectedItem else { isActionsMenuPresented = false; return }
        let actions = actionKinds
        guard actions.indices.contains(index) else { return }
        isActionsMenuPresented = false
        switch actions[index] {
        case .preview:
            if let file = PreviewFile(clipboardItem: item), file.isAvailable { showPreview(file, for: item) }
        case .askAI: askAIWithSelectedItem()
        case .copy: copy(item)
        case .revealInFinder: revealSelectionInFinder(showUnavailableStatus: true)
        case .pasteImage(let format): pasteSelection(as: .image(format))
        case .copyColor(let format):
            if let color = ClipboardColor(item: item) { copy(color.formatted(format), from: item) }
        case .pasteKeepingOpen: pasteSelection(keepingOpen: true)
        case .pastePlainText: pasteSelection(as: .plainText)
        case .delete: delete(item)
        case .clearAll: Task { await clearAll() }
        }
    }

    private var selectedPreviewFile: PreviewFile? {
        guard let file = selectedItem.flatMap(PreviewFile.init(clipboardItem:)), file.isAvailable else { return nil }
        return file
    }

    var selectedRevealableFiles: [URL]? {
        selectedItem.flatMap(ClipboardAccess.revealableFiles(for:))
    }

    var canRevealSelectedInFinder: Bool {
        selectedRevealableFiles != nil
    }

    @discardableResult
    func revealSelectionInFinder(showUnavailableStatus: Bool = false) -> Bool {
        guard let urls = selectedRevealableFiles else {
            if showUnavailableStatus {
                refresh()
                status = StatusToast(message: NSLocalizedString("无法在访达中显示：原始文件已不存在", tableName: "Clipboard", comment: ""), kind: .error)
            }
            return false
        }
        isActionsMenuPresented = false
        revealInFinder(urls)
        hide()
        return true
    }

    func previewFile(for event: NSEvent) -> PreviewFile? {
        guard !typeMenu.isPresented else { return nil }
        guard app.preferences.shortcut(.clipboardPreview).matches(event),
              (hostPanel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return nil }
        return selectedPreviewFile
    }

    private func showPreview(_ file: PreviewFile, for item: ClipboardItem) {
        if item.isTextPreview {
            withOriginal(item) { controller, original in
                if let full = PreviewFile(clipboardItem: original) { controller.showPreview(full, for: original) }
            }
            return
        }
        if case .video = file, let root = hostPanel.contentView {
            Self.pauseEmbeddedPlayers(in: root)
        }
        let label = Self.previewLabel(for: item, file: file)
        ContentPreviewWindow.quick.show(file: file, label: label, from: hostPanel,
            shortcut: app.preferences.shortcut(.clipboardPreview), onBlur: { [weak self] in self?.handleBlur() })
    }

    private static func pauseEmbeddedPlayers(in view: NSView) {
        if let playerView = view as? AVPlayerView { playerView.player?.pause() }
        for subview in view.subviews { pauseEmbeddedPlayers(in: subview) }
    }

    private static func previewLabel(for item: ClipboardItem, file: PreviewFile) -> String {
        if item.kind == .image { return item.imageTitle }
        if let url = file.url { return url.lastPathComponent }
        let firstLine = (item.text ?? "")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let firstLine else { return NSLocalizedString("文本预览", comment: "") }
        return firstLine.count > 60 ? String(firstLine.prefix(60)) + "…" : firstLine
    }

    func handleActionKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              (hostPanel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        func matches(_ action: LocalShortcutAction) -> Bool { app.preferences.shortcut(action).matches(event) }
        if matches(.typeFilter) {
            if !event.isARepeat { toggleTypeMenu() }
            return true
        }
        if typeMenu.isPresented { return typeMenu.handleKey(event, apply: selectType) }
        if let item = selectedItem, let file = previewFile(for: event) {
            if !event.isARepeat {
                isActionsMenuPresented = false
                showPreview(file, for: item)
            }
            return true
        }
        if matches(.reveal) {
            guard canRevealSelectedInFinder else { return false }
            if !event.isARepeat { revealSelectionInFinder() }
            return true
        }
        if matches(.clipboardMore) { toggleActionsMenu(); return true }
        if matches(.askAI) {
            isActionsMenuPresented = false
            if !event.isARepeat { askAIWithSelectedItem() }
            return true
        }
        if matches(.clipboardCopy) {
            isActionsMenuPresented = false
            if !event.isARepeat { submitSelection(copyOnly: true) }
            return true
        }
        if matches(.clipboardPasteKeepingOpen) {
            isActionsMenuPresented = false
            if !event.isARepeat, hasPasteTarget { pasteSelection(keepingOpen: true) }
            return true
        }
        if matches(.delete), !isActionsMenuPresented || actionSearchQuery.isEmpty {
            isActionsMenuPresented = false
            if !event.isARepeat, let item = selectedItem { delete(item) }
            return true
        }
        if matches(.clipboardEscape) { escape(); return true }
        if matches(.clipboardUp) || matches(.clipboardDown) {
            let delta = matches(.clipboardUp) ? -1 : 1
            if isActionsMenuPresented {
                actionSelection = max(0, min(actionSelection + delta, actionKinds.count - 1))
                actionScrollRevision &+= 1
            }
            else { moveSelection(delta) }
            return true
        }
        if matches(.paste) {
            if !event.isARepeat {
                if isActionsMenuPresented { performSelectedAction(actionSelection) }
                else { submitSelection(copyOnly: false) }
            }
            return true
        }
        if !isActionsMenuPresented, matches(.back), query.isEmpty, backspaceOnEmpty() { return true }
        return false
    }

    var shortcutPreferences: SettingsPreferences { app.preferences }

    func askAIWithSelectedItem() {
        if let item = selectedItem {
            withOriginal(item) { $0.askAI(with: $1) }
        } else {
            askAI(with: nil)
        }
    }

    private func askAI(with selectedItem: ClipboardItem?) {
        guard let onAskAIHandoff else { return }
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var contextTitle: String?
        var contextPayload: String?
        if let item = selectedItem {
            if let text = item.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                contextTitle = String(text.prefix(24)).replacingOccurrences(of: "\n", with: " ")
                contextPayload = "选中剪贴板文本：\n\(String(text.prefix(2_000)))"
            } else if let ocr = item.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines), !ocr.isEmpty {
                contextTitle = item.sourceApp ?? L10n.text("图片", table: .clipboard)
                contextPayload = "选中剪贴板图片 OCR 文字：\n\(String(ocr.prefix(1_500)))"
            } else if !item.filePaths.isEmpty {
                contextTitle = URL(fileURLWithPath: item.filePaths[0]).lastPathComponent
                contextPayload = "选中剪贴板文件路径：\n\(item.filePaths.joined(separator: "\n"))"
            }
        }
        let tag = AgentCapabilityCatalog.tag(
            for: .clipboard,
            contextTitle: contextTitle,
            contextPayload: contextPayload
        )
        hide()
        onAskAIHandoff(AgentDraftHandoff(prompt: trimmedQuery, capabilityTags: [tag]))
    }

    func refresh(onlyIfChanged: Bool = false) {
        if onlyIfChanged && isLoading { return }
        requestPage(append: false, onlyIfChanged: onlyIfChanged)
    }

    func loadMore() {
        guard hasMore, !isLoading else { return }
        requestPage(append: true)
    }

    private func requestPage(append: Bool, debounce: Bool = false, onlyIfChanged: Bool = false, resetSelection: Bool = false) {
        guard !clearingHistory else { return }
        searchTask?.cancel()
        if !append && !onlyIfChanged { previewWarmup?.cancel() }
        searchGeneration += 1
        let excludedIDs = pendingDeletionIDs
        let previousItems = items
        let generation = searchGeneration
        let store = app.clipboardStore
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeScope = scope
        if resetSelection { hasLoadedOnce = false }
        let cursor = append ? pageCursor : nil
        let limit = (append || resetSelection) ? Self.pageSize : max(Self.pageSize, items.count)
        // Periodically recheck external files even when the database did not change.
        let previousRevision = onlyIfChanged && Date().timeIntervalSince(lastFullRefresh) < 3 ? searchRevision : nil
        isLoading = true
        searchTask = Task { [weak self] in
            if debounce {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            // Read committed rows immediately. Keep optimistic deletions hidden even if
            // a thumbnail is still blocking the writer when this search starts.
            guard !Task.isCancelled, self != nil else { return }
            let cancelled = OSAllocatedUnfairLock(initialState: false)
            let (outcome, revision): (SearchOutcome, Int) = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        let revision = store.changeRevision
                        guard revision != previousRevision else {
                            continuation.resume(returning: (.unchanged, revision))
                            return
                        }
                        let page = ClipboardAccess.searchPage(in: store, query: value, scope: activeScope,
                            limit: limit, before: cursor, isCancelled: { cancelled.withLock { $0 } })
                        let visible = page.items.compactMap { item in
                            excludedIDs.contains(item.id) ? nil : ClipboardTextPreview.row(item)
                        }
                        let next = append ? previousItems + visible : visible
                        var boundary = page.cursor
                        boundary?.text = nil
                        boundary?.ocrText = nil
                        continuation.resume(returning: (.page(cursor: boundary, hasMore: page.hasMore,
                            changedItems: next == previousItems ? nil : next), revision))
                    }
                }
            } onCancel: {
                cancelled.withLock { $0 = true }
            }
            guard let self, !Task.isCancelled, generation == self.searchGeneration else { return }
            self.searchTask = nil
            self.isLoading = false
            self.hasLoadedOnce = true
            switch outcome {
            case .unchanged:
                return
            case .page(let boundary, let hasMore, let changedItems):
                // Capture before the next refresh; a write during the scan must trigger another read.
                if !append { self.searchRevision = revision; self.lastFullRefresh = Date() }
                let selectedID = resetSelection ? nil : self.selectedItem?.id
                if let next = changedItems {
                    self.isActionsMenuPresented = false
                    self.items = next
                    if let selectedID, let index = next.firstIndex(where: { $0.id == selectedID }) {
                        self.selection = index
                    } else {
                        self.selection = resetSelection ? 0 : min(self.selection, max(0, next.count - 1))
                    }
                } else if resetSelection {
                    self.selection = 0
                }
                if !append, changedItems != nil {
                    self.warmNearbyImage()
                }
                self.pageCursor = boundary
                self.hasMore = hasMore
            }
        }
    }

    /// Speculate on at most one nearby image after the initial page settles.
    /// Changing the query or closing cancels the work before it can refill the cache.
    private func warmNearbyImage() {
        previewWarmup?.cancel()
        guard query.isEmpty, selectedItem?.kind != .image,
              let path = items.dropFirst(max(0, selection + 1)).prefix(4).first(where: { $0.kind == .image })?.filePath else { return }
        previewWarmup = Task {
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            _ = await ClipboardAccess.thumbnail(at: path, maxPixelSize: 1600)
        }
    }

    func moveSelection(_ delta: Int) {
        guard !items.isEmpty else { return }
        selection = min(max(0, selection + delta), items.count - 1)
        if delta > 0, selection >= items.count - 3 { loadMore() }
    }

    func copySelection() {
        guard let item = selectedItem else { return }
        copy(item)
    }

    func submitSelection(copyOnly: Bool) {
        if copyOnly { copySelection() } else if hasPasteTarget { pasteSelection() }
    }

    enum PasteFormat {
        case original, plainText, image(ClipboardImageFormat)
    }

    /// Release keyboard focus for the original app before dispatching its paste shortcut.
    func pasteSelection(keepingOpen: Bool = false, as format: PasteFormat = .original) {
        guard let item = selectedItem else { return }
        withOriginal(item) { $0.paste($1, keepingOpen: keepingOpen, as: format) }
    }

    private func paste(_ item: ClipboardItem, keepingOpen: Bool, as format: PasteFormat) {
        let copied = switch format {
        case .original: ClipboardAccess.copy(item)
        case .plainText: ClipboardAccess.copyPlainText(item)
        case .image(let encoding): ClipboardAccess.copy(item, as: encoding)
        }
        guard copied else {
            refresh()
            status = StatusToast(message: NSLocalizedString("无法复制：原始内容已不可用", comment: ""), kind: .error)
            return
        }
        guard let pasteTarget else { showPasteFallback(.unavailable); return }
        let ready = pasteTarget.prepare()
        guard ready == .posted else { showPasteFallback(ready); return }
        let changeCount = ClipboardAccess.changeCount
        pasteTask?.cancel()
        if keepingOpen {
            keepingOpenForPaste = true
            if let hostCallbacks {
                hostCallbacks.setKeepingOpenHidden(true)
            } else {
                outsideClickDismissal.hide()
                // A nonactivating panel must release its stolen keyboard focus for Cmd V.
                // Retain its content, frame, query and selection while the target receives it.
                panel.orderOut(nil)
            }
        } else {
            hide()
        }
        pasteTask = Task { @MainActor [weak self] in
            let result = await pasteTarget.paste(expectedChangeCount: changeCount)
            // Allow WindowServer to deliver the shortcut before showing the panel again.
            if keepingOpen { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled, let self else { return }
            if keepingOpen {
                self.keepingOpenForPaste = false
                if let hostCallbacks = self.hostCallbacks {
                    hostCallbacks.setKeepingOpenHidden(false)
                } else {
                    self.panel.orderFrontRegardless()
                    self.updateOutsideClickDismissal()
                }
            }
            self.showPasteFallback(result)
        }
    }

    private func showPasteFallback(_ result: ClipboardPasteTarget.Result) {
        switch result {
        case .posted: break
        case .noInputFocus:
            status = StatusToast(message: NSLocalizedString("已复制；未找到输入位置，请手动粘贴", comment: ""), kind: .warning)
        case .accessibilityRequired:
            status = StatusToast(message: NSLocalizedString("已复制；自动粘贴需要辅助功能权限", comment: ""), kind: .warning)
        case .unavailable:
            status = StatusToast(message: NSLocalizedString("未能自动粘贴，请使用剪贴板手动粘贴", comment: ""), kind: .warning)
        }
    }

    fileprivate var historyStore: ClipboardStore { app.clipboardStore }

    /// Resolve the exact selected payload off the main actor, dropping actions
    /// cancelled by dismissal, deletion, or a subsequent user action.
    private func withOriginal(_ item: ClipboardItem, perform: @escaping @MainActor (ClipboardController, ClipboardItem) -> Void) {
        payloadTask?.cancel()
        guard item.isTextPreview else { perform(self, item); return }
        let store = historyStore
        let selectionAtRequest = selectedItem?.id
        payloadTask = Task { [weak self] in
            let original = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: item.original(in: store))
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.payloadTask = nil
            guard self.selectedItem?.id == selectionAtRequest,
                  self.items.contains(where: { $0.id == item.id && $0.contentHash == item.contentHash }) else { return }
            guard let original else { self.finishCopy(false); return }
            perform(self, original)
        }
    }

    func copy(_ item: ClipboardItem) {
        withOriginal(item) { $0.finishCopy(ClipboardAccess.copy($1)) }
    }

    func copy(_ text: String, from item: ClipboardItem) {
        finishCopy(ClipboardAccess.copyText(text, from: item))
    }

    private func finishCopy(_ copied: Bool) {
        if copied {
            hide()
            status = StatusToast(message: NSLocalizedString("已复制", comment: ""), kind: .success)
        } else {
            refresh()
            status = StatusToast(message: NSLocalizedString("无法复制：原始内容已不可用", comment: ""), kind: .error)
        }
    }

    /// AppKit drag with eagerly written pasteboard data; SwiftUI `.onDrag` promises are ignored by Chromium/Electron targets.
    func beginDrag(_ item: ClipboardItem, from view: NSView, event: NSEvent) {
        guard !dragSource.active, event.type == .leftMouseDragged else { return }
        if item.isTextPreview {
            withOriginal(item) { [weak view] controller, original in
                guard let view, view.window != nil, NSEvent.pressedMouseButtons & 1 != 0 else { return }
                controller.beginDrag(original, from: view, event: event)
            }
            return
        }
        guard let pasteboardItems = ClipboardAccess.dragItems(for: item) else {
            status = StatusToast(message: NSLocalizedString("无法拖拽：原始内容已不可用", comment: ""), kind: .error)
            return
        }
        #if DEBUG
        if CommandLine.arguments.contains("--test-clipboard") {
            NSLog("Clipboard drag started: %@, %ld items", item.kind.rawValue, pasteboardItems.count)
        }
        #endif
        let preview = ClipboardDragSource.snapshot(of: view)
        let dragging = pasteboardItems.enumerated().map { index, writer in
            let entry = NSDraggingItem(pasteboardWriter: writer)
            entry.setDraggingFrame(view.bounds.offsetBy(dx: CGFloat(index) * 4, dy: CGFloat(index) * 4), contents: preview)
            return entry
        }
        dragSource.beginTracking(verifyNativeTextDrop: item.kind == .text)
        // Pause dismissal while dragging to another application.
        updateOutsideClickDismissal()
        dragSource.onEnd = { [weak self] operation, point, wasReleased in
            #if DEBUG
            if CommandLine.arguments.contains("--test-clipboard") {
                NSLog("Clipboard drag ended: operation %lu", operation.rawValue)
            }
            #endif
            guard let self else { return }
            let nativeSnapshot = self.dragSource.nativeTextDropTarget
            let verifyNative = operation == .copy && nativeSnapshot != nil
            guard wasReleased, operation == [] || verifyNative else {
                if operation != [] { self.hide() }
                else { self.updateOutsideClickDismissal() }
                return
            }
            self.pasteTask?.cancel()
            self.pasteTask = Task { @MainActor [weak self] in
                // AppKit is still inside its drag tracking loop during the delegate callback.
                // Wait for it to remove the drag image and finish restoring destination focus.
                try? await Task.sleep(for: .milliseconds(verifyNative ? 300 : 80))
                guard !Task.isCancelled, let self else { return }
                let dropTarget = ClipboardDropTarget.capture(at: point)
                if verifyNative, !(dropTarget.map { $0.hasUnchangedText(since: nativeSnapshot!) } ?? false) {
                    self.hide()
                    return
                }
                if CommandLine.arguments.contains("--drag-paste-target") || CommandLine.arguments.contains("--test-clipboard") {
                    NSLog("Drag completion: operation=%lu released=%d editableTarget=%d", operation.rawValue, wasReleased, dropTarget != nil)
                }
                guard let target = dropTarget else { self.updateOutsideClickDismissal(); return }
                guard ClipboardAccess.copy(item) else {
                    self.status = StatusToast(message: NSLocalizedString("无法拖拽：原始内容已不可用", comment: ""), kind: .error)
                    self.updateOutsideClickDismissal()
                    return
                }
                let changeCount = ClipboardAccess.changeCount
                // A nonactivating panel can hold keyboard focus while the destination app
                // is already frontmost. Release it before Cmd V.
                self.hide()
                let result = await target.paste(expectedChangeCount: changeCount)
                if CommandLine.arguments.contains("--drag-paste-target") || CommandLine.arguments.contains("--test-clipboard") {
                    NSLog("Drop paste result: %@", String(describing: result))
                }
                guard !Task.isCancelled else { return }
                self.showPasteFallback(result)
            }
        }
        view.beginDraggingSession(with: dragging, event: event, source: dragSource)
            .animatesToStartingPositionsOnCancelOrFail = true
    }

    static func makeClearAllAlert() -> NSAlert {
        let alert = AppDialog.make()
        alert.messageText = NSLocalizedString("清空全部剪贴板历史？", tableName: "Clipboard", comment: "")
        alert.informativeText = NSLocalizedString("所有剪贴板历史都将被删除，且无法恢复。原始文件不会被删除", tableName: "Clipboard", comment: "")
        let confirm = alert.addButton(withTitle: NSLocalizedString("清空全部", tableName: "Clipboard", comment: ""))
        confirm.hasDestructiveAction = true
        confirm.keyEquivalent = "\r"
        alert.addButton(withTitle: NSLocalizedString("取消", comment: "")).keyEquivalent = "\u{1b}"
        return alert
    }

    func clearAll() async {
        guard !isConfirmingClearAll else { return }
        isConfirmingClearAll = true
        isActionsMenuPresented = false
        updateOutsideClickDismissal()
        defer {
            isConfirmingClearAll = false
            updateOutsideClickDismissal()
        }
        guard await AppDialog.present(Self.makeClearAllAlert(), for: hostPanel) == .alertFirstButtonReturn else { return }
        do {
            cancelSearch()
            let generation = searchGeneration
            clearingHistory = true
            try await ClipboardWrites.clear(app.clipboardStore)
            clearingHistory = false
            guard generation == searchGeneration else { return }
            items = []
            selection = 0
            pageCursor = nil
            hasMore = false
            refresh()
        } catch {
            clearingHistory = false
            status = StatusToast(message: NSLocalizedString("无法清空剪贴板历史", tableName: "Clipboard", comment: ""), kind: .error)
        }
    }

    func delete(_ item: ClipboardItem) {
        guard pendingDeletionIDs.insert(item.id).inserted else { return }
        cancelSearch()
        let generation = searchGeneration
        let store = app.clipboardStore
        let selectedID = selectedItem?.id
        items.removeAll { $0.id == item.id }
        if let selectedID, let index = items.firstIndex(where: { $0.id == selectedID }) {
            selection = index
        } else {
            selection = min(selection, max(0, items.count - 1))
        }
        isActionsMenuPresented = false
        ClipboardWrites.enqueue { [weak self] in
            let paths = try? store.delete(ids: [item.id])
            ClipboardAccess.removeFiles(paths ?? [])
            await self?.finishDeletion(id: item.id, succeeded: paths != nil, generation: generation)
        }
    }

    private func finishDeletion(id: String, succeeded: Bool, generation: Int) {
        pendingDeletionIDs.remove(id)
        guard generation == searchGeneration else { return }
        if !succeeded {
            status = StatusToast(message: NSLocalizedString("无法删除这条记录", comment: ""), kind: .error)
        }
        refresh()
    }
}

struct ClipboardShellContentView: View {
    @Bindable var controller: ClipboardController
    var automaticallyFocus = true
    var onSearchFieldCreated: ((NSTextField) -> Void)? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            header.zIndex(1)
            if controller.items.isEmpty {
                if controller.isLoading && !controller.hasLoadedOnce {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    SearchEmptyState(
                        title: controller.query.isEmpty && controller.scope == .all
                            ? NSLocalizedString("暂无剪贴板历史", comment: "")
                            : NSLocalizedString("没有匹配的内容", comment: ""),
                        detail: controller.emptyStateDescription
                    )
                    .overlay(alignment: .bottom) {
                        ClipboardActionBar(controller: controller)
                    }
                }
            } else {
                ClipboardListView(controller: controller).equatable()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(ThemeColor.kText)
        .overlayPreferenceValue(LauncherMoreAnchorKey.self) { anchor in
            GeometryReader { geometry in
                if let anchor, controller.selectedItem != nil {
                    let rect = geometry[anchor]
                    let availableHeight = max(32, rect.maxY - LauncherLayout.inputHeight - 12)
                    let height = MoreActionsLayout.height(
                        listHeight: MoreActionsLayout.flatListHeight(count: controller.menuActionKinds.count),
                        available: availableHeight
                    )
                    let hitRect = CGRect(x: rect.maxX - LauncherLayout.searchableActionsMenuWidth,
                                         y: geometry.size.height - rect.maxY,
                                         width: LauncherLayout.searchableActionsMenuWidth, height: height)
                    let width = controller.isActionsMenuPresented ? LauncherLayout.searchableActionsMenuWidth : rect.width
                    let surfaceHeight = controller.isActionsMenuPresented ? height : rect.height
                    ClipboardMorphingActions(controller: controller, menuHeight: height)
                        .frame(width: width, height: surfaceHeight, alignment: .bottomTrailing)
                        .position(x: rect.maxX - width / 2, y: rect.maxY - surfaceHeight / 2)
                        .onChange(of: hitRect, initial: true) { _, frame in controller.actionsMenuFrame = frame }
                }
            }
        }
        .overlayPreferenceValue(LauncherAppMenuAnchorKey.self) { anchor in
            if let anchor {
                LauncherAppMenuOverlay(
                    anchor: anchor,
                    isPresented: $controller.isAppMenuPresented,
                    actions: controller.appMenuActions,
                    onWillOpen: {
                        controller.isActionsMenuPresented = false
                        controller.typeMenu.close()
                    },
                    onMenuFrameChange: { controller.appMenuFrame = $0 }
                )
            }
        }
        .overlayPreferenceValue(LauncherTypeAnchorKey.self) { anchor in
            if let anchor {
                LauncherTypeMenuOverlay(anchor: anchor, menu: controller.typeMenu, selected: controller.scope,
                                        apply: controller.selectType)
            }
        }
        .onExitCommand {
            controller.escape()
        }
    }

    private var header: some View {
        HStack(spacing: LauncherLayout.iconSpacing) {
            LauncherBackButton(action: controller.returnToLauncher)
            LauncherSearchField(text: $controller.query, fontSize: LauncherLayout.inputFontSize,
                                textColor: NSColor(ThemeColor.kText.color(for: scheme)),
                                accessibilityLabel: NSLocalizedString("搜索剪贴板历史", comment: ""),
                                placeholder: NSLocalizedString("搜索剪贴板内容", comment: ""),
                                placeholderColor: NSColor(ThemeColor.kTextSubtlest.color(for: scheme)),
                                backspaceOnEmpty: controller.backspaceOnEmpty, move: controller.moveSelection,
                                submit: { controller.submitSelection(copyOnly: $0) },
                                shortcuts: controller.shortcutPreferences, shortcutScope: "clipboard",
                                automaticallyFocus: automaticallyFocus, onCreate: { field in
                                    controller.typeMenu.mainField = field
                                    onSearchFieldCreated?(field)
                                })
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
            LauncherTypeButton(type: controller.scope.typeLabel, isPresented: controller.typeMenu.isPresented,
                shortcut: controller.shortcutPreferences.shortcut(.typeFilter).label, toggle: controller.toggleTypeMenu)
        }
        .padding(.horizontal, GlassWindowLayout.contentInset)
        .frame(height: LauncherLayout.inputHeight)
        .background(WindowSnapDragArea(placement: .launcher))
        .contentShape(Rectangle())
    }
}

struct ClipboardHistoryView: View {
    static let cornerRadius = LauncherLayout.shellCornerRadius
    @Bindable var controller: ClipboardController

    var body: some View {
        // WindowSurface already clips the hosting layer and the glass container.
        ClipboardShellContentView(controller: controller)
            .windowSurfaceBackground(in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .circular))
    }
}

private struct ClipboardActionBar: View {
    let controller: ClipboardController

    var body: some View {
        HStack(spacing: 8) {
            LauncherAppMenuTriggerPlaceholder()
            Spacer(minLength: 12)
            if controller.selectedItem != nil {
                HStack(spacing: 8) {
                    Button { controller.hasPasteTarget ? controller.pasteSelection() : controller.copySelection() } label: {
                        if controller.hasPasteTarget {
                            let destination = controller.pasteDestination
                            LauncherActionLabel(
                                title: destination == nil ? "粘贴到光标位置" : "粘贴到 %@",
                                shortcut: controller.shortcutPreferences.shortcut(.paste).label,
                                tableName: "Clipboard",
                                titleArgument: destination?.name
                            )
                        } else {
                            LauncherActionLabel(
                                title: "复制到剪贴板", shortcut: controller.shortcutPreferences.shortcut(.clipboardCopy).label,
                                tableName: "Clipboard"
                            )
                        }
                    }
                    .buttonStyle(LauncherActionButtonStyle())

                    LauncherActionLabel(title: "更多", shortcut: controller.shortcutPreferences.shortcut(.clipboardMore).label,
                                        tableName: "Clipboard")
                        .fixedSize()
                        .hidden()
                        .accessibilityHidden(true)
                        .anchorPreference(key: LauncherMoreAnchorKey.self, value: .bounds) { $0 }
                }
            }
        }
        .padding([.horizontal, .bottom], GlassWindowLayout.edgeInset)
        .frame(height: LauncherLayout.actionBarHeight, alignment: .bottom)
    }
}

private struct ClipboardMorphingActions: View {
    @Bindable var controller: ClipboardController
    let menuHeight: CGFloat

    var body: some View {
        let kinds = controller.menuActionKinds
        MorphingActionsContainer(
            isPresented: controller.isActionsMenuPresented,
            menuHeight: menuHeight,
            shortcutLabel: controller.shortcutPreferences.shortcut(.clipboardMore).label,
            accessibilityIdentifier: "clipboard-more-button",
            toggle: { controller.toggleActionsMenu() }
        ) {
            SearchableActionsMenu(
                query: $controller.actionSearchQuery, isPresented: controller.isActionsMenuPresented,
                height: menuHeight, listHeight: MoreActionsLayout.flatListHeight(count: kinds.count),
                scrollRevision: controller.actionScrollRevision, highlightedRow: { controller.actionSelection },
                lastID: kinds.indices.last, identifier: "clipboard-actions"
            ) {
                ClipboardActionsMenu(controller: controller)
            }
            .frame(width: LauncherLayout.searchableActionsMenuWidth)
        }
    }
}

private struct ClipboardActionsMenu: View {
    @Bindable var controller: ClipboardController
    @Environment(\.colorScheme) private var scheme
    @State private var hoverGate = PointerHoverGate()

    var body: some View {
        VStack(spacing: 4) {
            if controller.menuActionKinds.isEmpty { MoreActionsEmptyRow() }
            ForEach(Array(controller.menuActionKinds.enumerated()), id: \.offset) { index, kind in
                Button { controller.performSelectedAction(index) } label: {
                    MoreActionRowLabel(
                        icon: kind.actionIcon(destinationIcon: controller.pasteDestination?.icon),
                        title: kind.localizedTitle,
                        shortcut: kind.shortcut.map { controller.shortcutPreferences.shortcut($0).label }
                    )
                    .foregroundStyle(kind.isNegative ? ThemeColor.kTextNegative : ThemeColor.kText)
                }
                .buttonStyle(.pressless)
                .background(controller.actionSelection == index ? ThemeColor.kInteractionHover.color(for: scheme) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 10))
                .focusable(false)
                .onHover { if $0, hoverGate.allowsHover() { controller.actionSelection = index } }
                .id(MoreActionsRowID(index))
                .accessibilityIdentifier("clipboard-action-\(index)")
                .accessibilityAddTraits(controller.actionSelection == index ? .isSelected : [])
            }
        }
        .padding([.top, .horizontal], 8)
        .padding(.bottom, 6)
        .foregroundStyle(ThemeColor.kText)
        .accessibilityIdentifier("clipboard-actions-menu")
        // Rows appearing or moving under a resting pointer are not pointer movement.
        .onChange(of: controller.isActionsMenuPresented) { _, _ in hoverGate.reset() }
        .onChange(of: controller.actionSearchQuery) { _, _ in hoverGate.reset() }
    }
}

private struct ClipboardListView: View, Equatable {
    // Query edits update the header. Observation invalidates this subtree only
    // when the rows, selection, or another property it actually reads changes.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.controller === rhs.controller }

    let controller: ClipboardController
    @State private var pointerSelectedID: String?

    var body: some View {
        let selectedID = controller.selectedItem?.id
        let showsDetail = selectedID != nil
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                LauncherScrollView(footerHeight: LauncherLayout.actionBarHeight, origin: "clipboard-list-origin") {
                    LazyVStack(spacing: LauncherLayout.rowSpacing) {
                        ForEach(controller.items) { item in
                            ClipboardHistoryRow(item: item, controller: controller, selected: item.id == selectedID) {
                                if controller.selectedItem?.id != item.id {
                                    pointerSelectedID = item.id
                                    controller.select(item)
                                }
                            }
                                .equatable()
                                .onAppear {
                                    if item.id == controller.items.last?.id { controller.loadMore() }
                                }
                        }
                    }
                    .padding(.horizontal, LauncherLayout.listHorizontalPadding)
                    .padding(.top, LauncherLayout.listTopPadding)
                    .padding(.bottom, LauncherLayout.listBottomPadding + LauncherLayout.actionBarHeight)
                }
                .onChange(of: controller.selection) { _, selection in
                    let selectedID = controller.selectedItem?.id
                    let fromPointer = pointerSelectedID == selectedID && selectedID != nil
                    pointerSelectedID = nil
                    if fromPointer { return }
                    if selection == 0 { proxy.scrollTo("clipboard-list-origin", anchor: .top) }
                    else if let selectedID { proxy.scrollTo(selectedID, anchor: .center) }
                }
                .onAppear {
                    if controller.selection == 0 { proxy.scrollTo("clipboard-list-origin", anchor: .top) }
                    else if let item = controller.selectedItem { proxy.scrollTo(item.id, anchor: .center) }
                }
            }
            .frame(width: showsDetail ? 272 : nil)
            .frame(maxWidth: showsDetail ? 272 : .infinity)
            if let item = controller.selectedItem {
                Rectangle().fill(ThemeColor.kBorder).frame(width: 1)
                    .padding(.top, 12)
                    .padding(.bottom, LauncherLayout.actionBarHeight + 12)
                ClipboardListDetail(item: item, store: controller.historyStore)
                    .id(item.kind == .text ? nil : item.id)
                    .padding(.bottom, LauncherLayout.actionBarHeight)
            }
        }
        .overlay(alignment: .bottom) {
            ClipboardActionBar(controller: controller)
        }
    }
}

private struct ClipboardHistoryRow: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.selected == rhs.selected && lhs.controller === rhs.controller && lhs.item == rhs.item
    }

    @State private var loadedKey: String?
    @State private var loadedImage: CGImage?
    @State private var loadedFavicon: NSImage?
    @State private var fileIcon: NSImage?
    let item: ClipboardItem
    let controller: ClipboardController
    let selected: Bool
    let onPointerSelect: () -> Void
    @State private var hovering = false
    private var thumbPath: String? { item.thumbPath ?? item.filePath }
    private var thumbLoadKey: String { "\(item.id)|\(thumbPath ?? "")" }
    private var linkURL: URL? {
        guard (item.text?.utf8.count ?? 0) <= ClipboardTextPreview.byteLimit else { return nil }
        return ClipboardAccess.linkURL(for: item)
    }
    private var faviconLoadKey: String { "\(item.id)|\(linkURL?.absoluteString ?? "")" }
    private var displayImage: CGImage? {
        guard item.kind == .image else { return nil }
        if loadedKey == thumbLoadKey { return loadedImage }
        return thumbPath.flatMap { ClipboardAccess.cachedThumbnail(at: $0, maxPixelSize: 160) }
    }
    private var title: String {
        if item.kind == .image { return item.imageTitle }
        return item.text ?? item.filePaths.map { URL(filePath: $0).lastPathComponent }.joined(separator: ", ")
    }
    private var displayTitle: String {
        let raw = item.kind == .file && item.filePaths.count <= 1
            ? title
            : String(ClipboardTextPreview.bounded(title, limit: 1024).prefix(240))
        return raw.replacingOccurrences(of: "\n", with: " ")
    }

    private var linkFallbackIcon: some View {
        Image(mingCute: "link", size: 18)
            .foregroundStyle(ThemeColor.kIconSubtle)
            .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
            .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 6))
    }

    var body: some View {
        let linkURL = self.linkURL
        HStack(spacing: LauncherLayout.iconSpacing) {
            Group {
                if item.kind == .image {
                    if let image = displayImage {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                    } else {
                        RoundedRectangle(cornerRadius: 6).fill(ThemeColor.kBackgroundNeutral)
                    }
                } else if let value = ClipboardColor(item: item) {
                    ColorRowSwatch(color: value.color)
                } else if let linkURL {
                    if let asset = CommandIcon.brandAsset(for: linkURL) {
                        Image(asset).renderingMode(.original).resizable().scaledToFit()
                    } else if let loadedFavicon {
                        Image(nsImage: loadedFavicon).resizable().scaledToFit()
                            .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
                            .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 6))
                    } else {
                        linkFallbackIcon
                    }
                } else if item.kind == .text {
                    Image(mingCute: "doc.on.clipboard", size: 18)
                        .foregroundStyle(ThemeColor.kIconSubtle)
                        .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
                        .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 6))
                } else if let icon = fileIcon {
                    Image(nsImage: icon).resizable().scaledToFit()
                } else {
                    Image(mingCute: item.kind == .file ? "doc" : "text.document", size: 18)
                        .foregroundStyle(ThemeColor.kIconSubtle)
                }
            }
            .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize).clipShape(RoundedRectangle(cornerRadius: 6))
            Text(displayTitle)
                .font(LauncherTypography.rowTitle).foregroundStyle(ThemeColor.kText).lineLimit(1)
                .truncationMode(item.kind == .file ? .middle : .tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
        .frame(height: LauncherLayout.rowHeight)
        .background(selected ? AnyShapeStyle(ThemeColor.kBackgroundSelected) :
                        hovering ? AnyShapeStyle(ThemeColor.kBackgroundHover) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
        .contentShape(RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
        .overlay(ClipboardCardMouseSurface(
            copy: { controller.copy(item) },
            select: onPointerSelect, requiresDoubleClick: true,
            hover: { _, inside in hovering = inside },
            drag: { view, event in onPointerSelect(); controller.beginDrag(item, from: view, event: event) }
        ).clipShape(RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(displayTitle)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : [.isButton])
        .accessibilityAction { controller.select(item) }
        .accessibilityAction(named: NSLocalizedString("复制", comment: "")) { controller.copy(item) }
        .task(id: item.filePaths.first) {
            guard item.kind == .file else { return }
            let image = await ClipboardAccess.fileIcon(for: item)
            if !Task.isCancelled { fileIcon = image }
        }
        .task(id: faviconLoadKey) {
            loadedFavicon = nil
            guard let linkURL, CommandIcon.brandAsset(for: linkURL) == nil else { return }
            if let cached = ChatLinkService.shared.cachedFavicon(for: linkURL) {
                loadedFavicon = NSImage(data: cached)
                return
            }
            let data = await ChatLinkService.shared.favicon(for: linkURL)
            guard !Task.isCancelled else { return }
            loadedFavicon = data.flatMap(NSImage.init(data:))
        }
        .task(id: thumbLoadKey) {
            guard item.kind == .image else { return }
            let key = thumbLoadKey
            guard let path = thumbPath else {
                loadedKey = key
                loadedImage = nil
                return
            }
            if let cached = ClipboardAccess.cachedThumbnail(at: path, maxPixelSize: 160) {
                loadedKey = key
                loadedImage = cached
                return
            }
            let thumbnail = await ClipboardAccess.thumbnail(at: path, maxPixelSize: 160)
            guard !Task.isCancelled else { return }
            loadedKey = key
            loadedImage = thumbnail
        }
    }
}

enum ClipboardDetailImageState {
    case loading
    case loaded(CGImage)
    case unavailable

    static func loadKey(for item: ClipboardItem) -> String {
        "\(item.id)|\(item.filePath ?? "")"
    }

    static func resolve(item: ClipboardItem,
                        loadedKey: String?,
                        loadedState: ClipboardDetailImageState?,
                        cachedImage: CGImage?) -> ClipboardDetailImageState {
        let key = loadKey(for: item)
        if loadedKey == key, let loadedState { return loadedState }
        if let cachedImage { return .loaded(cachedImage) }
        return item.filePath == nil ? .unavailable : .loading
    }
}

/// Bound layout work in bytes, including pathological single graphemes. Copy and
/// paste actions always receive the complete ClipboardItem.
enum ClipboardTextPreview {
    static let byteLimit = 32 * 1024

    static func row(_ item: ClipboardItem) -> ClipboardItem {
        guard item.kind == .text, let text = item.text, text.utf8.count > byteLimit else { return item }
        return item.previewingText(bounded(text))
    }

    static func bounded(_ text: String, limit: Int = byteLimit) -> String {
        let bytes = text.utf8
        guard bytes.count > limit else { return text }
        let marker = "…"
        guard limit >= marker.utf8.count else { return "" }
        var end = bytes.index(bytes.startIndex, offsetBy: limit - marker.utf8.count)
        while bytes[end] & 0xC0 == 0x80 { end = bytes.index(before: end) }
        return String(decoding: bytes[..<end], as: UTF8.self) + marker
    }
}

@MainActor
private enum ClipboardDetailCache {
    private final class Entry {
        let value: ClipboardInformationModel
        let created = ContinuousClock.now
        init(_ value: ClipboardInformationModel) { self.value = value }
    }

    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 64
        return cache
    }()

    static func clear() { cache.removeAllObjects() }

    static func load(_ item: ClipboardItem, store: ClipboardStore?) async -> ClipboardInformationModel? {
        let key = ClipboardDetailImageState.loadKey(for: item) as NSString
        if let entry = cache.object(forKey: key),
           item.kind != .file || entry.created.duration(to: .now) < .seconds(5) {
            return entry.value
        }
        let value: ClipboardInformationModel? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let original = item.isTextPreview ? store.flatMap { item.original(in: $0) } : item
                continuation.resume(returning: original.map(ClipboardInformationModel.init(item:)))
            }
        }
        guard let value, !Task.isCancelled else { return nil }
        cache.setObject(Entry(value), forKey: key)
        return value
    }
}

struct ClipboardListDetail: View {
    @State private var loadedInformation: (key: String, value: ClipboardInformationModel)?
    private var information: ClipboardInformationModel? {
        loadedInformation?.key == imageLoadKey ? loadedInformation?.value : nil
    }
    @State private var fileIcon: NSImage?
    @State private var loadedKey: String?
    @State private var loadedState: ClipboardDetailImageState?
    let item: ClipboardItem
    var store: ClipboardStore?

    private var imageLoadKey: String { ClipboardDetailImageState.loadKey(for: item) }
    private var imageState: ClipboardDetailImageState {
        let cached = item.kind == .image
            ? item.filePath.flatMap { ClipboardAccess.cachedThumbnail(at: $0, maxPixelSize: 1600) }
            : nil
        return ClipboardDetailImageState.resolve(item: item, loadedKey: loadedKey, loadedState: loadedState, cachedImage: cached)
    }

    var body: some View {
        let color = ClipboardColor(item: item)
        PreviewDetailPane {
            Group {
                if item.kind == .image {
                    switch imageState {
                    case .loaded(let image):
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .padding(.horizontal, GlassWindowLayout.contentInset)
                    case .loading:
                        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                    case .unavailable:
                        LauncherScrollView(topInset: GlassWindowLayout.contentInset, continuousText: true) {
                            Text(verbatim: ClipboardTextPreview.bounded(item.text ?? NSLocalizedString("原始图片已不可用", comment: "")))
                                .textStyle(.resultPrimary).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                                .padding(.horizontal, GlassWindowLayout.contentInset)
                        }
                    }
                } else if let url = information?.videoURL {
                    NativeVideoPreview(url: url).id(url)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal, GlassWindowLayout.contentInset)
                } else if let color {
                    ColorPreviewCard(color: color.color, text: color.text)
                        .padding(.horizontal, GlassWindowLayout.contentInset)
                } else if item.kind == .file {
                    VStack(spacing: 10) {
                        if let fileIcon {
                            Image(nsImage: fileIcon).resizable().scaledToFit()
                                .frame(width: 112, height: 112)
                        }
                        Text(verbatim: information?.fileNames ?? "")
                            .textStyle(.resultPrimary).textSelection(.enabled)
                            .multilineTextAlignment(.center)
                            .fileNameLineLimit(2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, GlassWindowLayout.contentInset)
                } else {
                    PreviewWrappedText(text: ClipboardTextPreview.bounded(item.text ?? ""), clipboardID: item.id)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } metadata: {
            if let information {
                ClipboardInformation(item: item, model: information)
            }
        }
        .task(id: imageLoadKey) {
            guard let value = await ClipboardDetailCache.load(item, store: store), !Task.isCancelled else { return }
            loadedInformation = (imageLoadKey, value)
            if item.kind == .file, value.videoURL == nil {
                let image = await ClipboardAccess.fileIcon(for: item)
                if !Task.isCancelled { fileIcon = image }
            }
        }
        .task(id: imageLoadKey) {
            guard item.kind == .image else { return }
            let key = imageLoadKey
            guard let path = item.filePath else {
                loadedKey = key
                loadedState = .unavailable
                return
            }
            if let cached = ClipboardAccess.cachedThumbnail(at: path, maxPixelSize: 1600) {
                loadedKey = key
                loadedState = .loaded(cached)
                return
            }
            let thumbnail = await ClipboardAccess.thumbnail(at: path, maxPixelSize: 1600)
            guard !Task.isCancelled else { return }
            loadedKey = key
            loadedState = thumbnail.map(ClipboardDetailImageState.loaded) ?? .unavailable
        }
    }
}

/// Type-specific metadata rows for the clipboard detail panel.
/// Storage stays flat (text/image/file); only relevant fields are surfaced per item.
struct ClipboardInformationModel: Equatable, Sendable {
    let videoURL: URL?
    let fileNames: String?
    let isColor: Bool
    let isLink: Bool
    let typeName: String?
    let linkURLText: String?
    let colorHex: String?
    let characterCount: Int?
    let dimensionsText: String?
    let showsSizeRow: Bool
    let byteSize: Int?

    init(item: ClipboardItem) {
        videoURL = ClipboardAccess.videoPreviewURL(for: item)
        fileNames = item.kind == .file
            ? ClipboardTextPreview.bounded(item.filePaths.map { URL(filePath: $0).lastPathComponent }.joined(separator: "\n"))
            : nil
        let info = ClipboardAccess.information(for: item)
        let color = ClipboardColor(item: item)
        let linkURL = color == nil && (item.text?.utf8.count ?? 0) <= ClipboardTextPreview.byteLimit ? ClipboardAccess.linkURL(for: item) : nil
        isColor = color != nil
        isLink = linkURL != nil
        typeName = info.typeName
        linkURLText = linkURL == nil ? nil : item.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        colorHex = color?.hex
        characterCount = color == nil && linkURL == nil && item.kind == .text ? (item.text?.count ?? 0) : nil
        dimensionsText = item.kind == .image ? (info.pixelDimensions ?? "—") : nil
        showsSizeRow = item.kind == .image || item.kind == .file
        byteSize = info.byteSize
    }
}

struct ClipboardInformation: View {
    let item: ClipboardItem
    let model: ClipboardInformationModel
    @State private var sourceIcon: NSImage?
    private func label(_ key: String) -> String { NSLocalizedString(key, tableName: "Clipboard", comment: "") }

    var body: some View {
        PreviewInformation(rows: rows(model))
            .task(id: "\(item.sourceBundleID ?? "")|\(item.sourceApp ?? "")") {
                sourceIcon = nil
                let icon = await ClipboardAccess.sourceIcon(bundleID: item.sourceBundleID, name: item.sourceApp)
                if !Task.isCancelled { sourceIcon = icon }
            }
    }

    private func rows(_ model: ClipboardInformationModel) -> [PreviewInformation.Row] {
        var rows: [PreviewInformation.Row] = [
            .init(label("来源")) {
                HStack(spacing: 6) {
                    if let icon = sourceIcon {
                        Image(nsImage: icon).resizable().frame(width: 20, height: 20)
                    }
                    Text(item.sourceApp ?? NSLocalizedString("未知来源", comment: ""))
                }
            },
            .init(label("类型")) {
                if model.isColor {
                    Text(label("颜色"))
                } else if model.isLink {
                    Text(label("链接"))
                } else {
                    Text(model.typeName ?? label(item.kind == .image ? "图片" : item.kind == .file ? "文件" : "文本"))
                }
            }
        ]
        if let text = model.linkURLText {
            rows.append(.init(label("URL")) {
                Text(text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(text)
            })
        } else if let hex = model.colorHex {
            rows.append(.init(label("HEX")) {
                Text(hex).textSelection(.enabled)
            })
        } else if let count = model.characterCount {
            rows.append(.init(label("字数")) {
                Text("\(count)").monospacedDigit()
            })
        }
        if let dimensions = model.dimensionsText {
            rows.append(.init(label("尺寸")) { Text(dimensions) })
        }
        if model.showsSizeRow {
            rows.append(.init(label("大小")) {
                Text(model.byteSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "—")
            })
        }
        rows.append(.init(label("复制时间")) {
            Text(item.createdAt, format: .dateTime.year().month().day().hour().minute())
        })
        return rows
    }
}

@MainActor
final class ClipboardDragSource: NSObject, NSDraggingSource {
    var active = false
    var onEnd: (NSDragOperation, NSPoint, Bool) -> Void = { _, _, _ in }
    private var gesture: ClipboardDragGesture?
    private(set) var nativeTextDropTarget: ClipboardDropTarget?
    private var verifyNativeTextDrop = false

    func beginTracking(verifyNativeTextDrop: Bool) {
        active = true
        nativeTextDropTarget = nil
        self.verifyNativeTextDrop = verifyNativeTextDrop
        gesture = ClipboardDragGesture()
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        guard verifyNativeTextDrop, nativeTextDropTarget == nil else { return }
        // A collapsed chat editor can be crossed in less than one throttle interval.
        if let target = ClipboardDropTarget.captureNativeTextDrop(at: screenPoint), target.canVerifyNativeTextDrop {
            nativeTextDropTarget = target
        }
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        active = false
        let release = gesture?.finish()
        gesture = nil
        let wasReleased = release != nil
        let point = release ?? screenPoint
        if (CommandLine.arguments.contains("--drag-paste-target") || CommandLine.arguments.contains("--test-clipboard")) {
            NSLog("Drag end event: %lu", NSApp.currentEvent?.type.rawValue ?? 0)
        }
        onEnd(operation, point, wasReleased)
    }

    /// The mouse surface draws no content, so capture the card's area from the window instead.
    static func snapshot(of view: NSView) -> NSImage {
        let image = NSImage(size: view.bounds.size)
        guard let content = view.window?.contentView else { return image }
        let rect = view.convert(view.bounds, to: content)
        guard let bitmap = content.bitmapImageRepForCachingDisplay(in: rect) else { return image }
        content.cacheDisplay(in: rect, to: bitmap)
        image.addRepresentation(bitmap)
        return image
    }
}

/// Start the AppKit session inside mouseDragged, using the event delivered to the card itself.
/// SwiftUI gesture updates can run after NSApp.currentEvent has changed or been cleared.
private struct ClipboardCardMouseSurface: NSViewRepresentable {
    let copy: () -> Void
    var select: () -> Void = {}
    var requiresDoubleClick = false
    let hover: (NSView, Bool) -> Void
    let drag: (NSView, NSEvent) -> Void

    func makeNSView(context: Context) -> ClipboardCardMouseView { ClipboardCardMouseView() }
    func updateNSView(_ view: ClipboardCardMouseView, context: Context) {
        view.select = select
        view.requiresDoubleClick = requiresDoubleClick
        view.copy = copy
        view.hover = hover
        view.drag = drag
    }
}

final class ClipboardCardMouseView: NSView {
    var select: () -> Void = {}
    var requiresDoubleClick = false
    var copy: () -> Void = {}
    var hover: (NSView, Bool) -> Void = { _, _ in }
    private var hoverTracking: NSTrackingArea?
    var drag: (NSView, NSEvent) -> Void = { _, _ in }
    private var press: NSPoint?
    private var dragged = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    // The drag overlay receives pointer hits, so it must own hover tracking too.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // inVisibleRect follows scrolling/resizing without rebuilding the area.
        guard hoverTracking == nil else { return }
        let tracking = NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(tracking)
        hoverTracking = tracking
    }

    override func mouseEntered(with event: NSEvent) { hover(self, true) }
    override func mouseExited(with event: NSEvent) { hover(self, false) }

    override func mouseDown(with event: NSEvent) {
        press = event.locationInWindow
        dragged = false
        select()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragged, let press,
              hypot(event.locationInWindow.x - press.x, event.locationInWindow.y - press.y) >= 3 else { return }
        dragged = true
        drag(self, event)
    }

    override func mouseUp(with event: NSEvent) {
        if press != nil, !dragged, !requiresDoubleClick || event.clickCount == 2 { copy() }
        press = nil
        dragged = false
    }
}

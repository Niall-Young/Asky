import AppKit
import SwiftUI
import Contracts
import LocalStore
import ToolService
import Theme
import AVKit
import UniformTypeIdentifiers

extension ClipboardAccess.SearchScope {
    var iconKind: LauncherFunctionIcon.Kind {
        .clipboardCommand(rawValue)
    }

    var localizedTitle: String {
        switch self {
        case .all: NSLocalizedString("剪贴板历史", comment: "")
        case .text: NSLocalizedString("搜索文本", tableName: "Clipboard", comment: "")
        case .image: NSLocalizedString("搜索图片", tableName: "Clipboard", comment: "")
        case .file: NSLocalizedString("搜索文件", tableName: "Clipboard", comment: "")
        case .video: NSLocalizedString("搜索视频", tableName: "Clipboard", comment: "")
        case .source: NSLocalizedString("搜索来源", tableName: "Clipboard", comment: "")
        }
    }

    var localizedPlaceholder: String {
        switch self {
        case .all: NSLocalizedString("搜索剪贴板内容", comment: "")
        case .text, .image, .file, .video, .source: localizedTitle
        }
    }

    var localizedDescription: String {
        switch self {
        case .all: NSLocalizedString("搜索名称与识别文字", tableName: "Clipboard", comment: "")
        case .text: NSLocalizedString("仅搜索剪贴板中的文本记录", tableName: "Clipboard", comment: "")
        case .image: NSLocalizedString("仅搜索剪贴板中的图片与识别文字", tableName: "Clipboard", comment: "")
        case .file: NSLocalizedString("仅搜索剪贴板中的文件记录", tableName: "Clipboard", comment: "")
        case .video: NSLocalizedString("仅搜索剪贴板中的视频记录", tableName: "Clipboard", comment: "")
        case .source: NSLocalizedString("仅按来源应用搜索剪贴板记录", tableName: "Clipboard", comment: "")
        }
    }
}

struct ClipboardCommandSuggestion: Identifiable, Equatable {
    let scope: ClipboardAccess.SearchScope
    let keyword: String
    let title: String
    var id: String { scope.rawValue }
}

private struct ClipboardColorPreview: View {
    let value: ClipboardColor
    var diameter: CGFloat = 160

    var body: some View {
        VStack(spacing: diameter > 64 ? 16 : 8) {
            Circle().fill(value.color)
                .overlay { Circle().strokeBorder(ThemeColor.kBorderIntense, lineWidth: 1) }
                .frame(width: diameter, height: diameter)
                .accessibilityHidden(true)
            Text(value.text).textStyle(.resultPrimary).monospaced()
                .lineLimit(2).multilineTextAlignment(.center)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

enum ClipboardHistoryAction {
    case preview, copy, pasteKeepingOpen, delete, clearAll

    var title: String {
        switch self {
        case .preview: "快速预览"
        case .copy: "复制到剪贴板"
        case .pasteKeepingOpen: "粘贴并保持窗口开启"
        case .delete: "删除记录"
        case .clearAll: "清空全部"
        }
    }

    var icon: String {
        switch self {
        case .preview: "eye"
        case .copy: "doc.on.clipboard"
        case .pasteKeepingOpen: "cursor_3"
        case .delete: "trash"
        case .clearAll: "trash"
        }
    }

    var shortcut: LocalShortcutAction? {
        switch self {
        case .preview: .clipboardPreview
        case .copy: .clipboardCopy
        case .pasteKeepingOpen: .clipboardPasteKeepingOpen
        case .delete: .delete
        case .clearAll: nil
        }
    }
}

@MainActor @Observable
final class ClipboardController {
    static let windowHeight: CGFloat = 560
    private let app: AppModel
    private let panel: ClipboardPanel
    private let dragSource = ClipboardDragSource()
    private enum SearchOutcome: Sendable {
        case unchanged
        case page(ClipboardAccess.SearchPage)
        case sources([ClipboardAccess.SearchSource])
    }

    private var refreshTimer: Timer?
    private var searchTask: Task<Void, Never>?
    private var searchWorker: Task<(SearchOutcome, Int), Never>?
    private var searchGeneration = 0
    private var searchRevision: Int?
    private var lastFullRefresh = Date.distantPast
    private var pageCursor: ClipboardItem?
    private(set) var hasMore = false
    private(set) var isLoading = false
    private(set) var hasLoadedOnce = false
    private static let pageSize = 40
    private let outsideClickDismissal = OutsideClickDismissal()
    private let toastPanel = SurfacePanel()
    private var toastDismissTask: Task<Void, Never>?
    var actionsMenuFrame: CGRect = .zero
    var actionSelection = 0
    private var presentedActionKinds: [ClipboardHistoryAction]?
    var isActionsMenuPresented = false {
        didSet {
            presentedActionKinds = isActionsMenuPresented ? availableActionKinds : nil
            updateOutsideClickDismissal()
        }
    }
    private var isConfirmingClearAll = false
    private var hiding = false
    private var pasteTarget: ClipboardPasteTarget?
    private var pasteTask: Task<Void, Never>?
    private var keepingOpenForPaste = false
    private let pasteTargetProvider: @MainActor () -> ClipboardPasteTarget
    private let revealInFinder: @MainActor ([URL]) -> Void
    private(set) var hasPasteTarget = false
    var actionKinds: [ClipboardHistoryAction] { presentedActionKinds ?? availableActionKinds }

    private var availableActionKinds: [ClipboardHistoryAction] {
        var actions: [ClipboardHistoryAction] = hasPasteTarget ? [.copy, .pasteKeepingOpen, .delete, .clearAll] : [.copy, .delete, .clearAll]
        if selectedPreviewFile != nil { actions.insert(.preview, at: 0) }
        return actions
    }
    var isDragging: Bool { dragSource.active }

    func updateLayout() {
        isActionsMenuPresented = false
        resizePanel()
        updateToast()
    }

    private func resizePanel() {
        guard let screen = panel.screen ?? NSScreen.main else { return }
        let available = screen.visibleFrame.insetBy(dx: 16, dy: 16)
        let height = min(Self.windowHeight, available.height)
        let width = min(WindowMetrics.launcherWidth, available.width)
        let x = min(max(panel.frame.minX, available.minX), available.maxX - width)
        let y = max(available.minY, min(panel.frame.maxY, available.maxY) - height)
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        panel.invalidateShadow()
    }

    func select(_ item: ClipboardItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        selection = commandSuggestions.count + index
    }

    func selectCommand(_ command: ClipboardCommandSuggestion) {
        guard let index = commandSuggestions.firstIndex(of: command) else { return }
        selection = index
    }

    var commandSuggestions: [ClipboardCommandSuggestion] {
        guard scope == .all else { return [] }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !term.contains(where: \.isWhitespace) else { return [] }
        let matched: [(rank: Int, order: Int, suggestion: ClipboardCommandSuggestion)] =
            AppModel.clipboardSearchCommands.enumerated().compactMap { index, entry in
                guard app.isClipboardCommandEnabled(entry.id),
                      let targetScope = ClipboardAccess.SearchScope(rawValue: entry.id) else { return nil }
                let keyword = app.clipboardCommandKeyword(entry.id)
                let localized = NSLocalizedString(entry.title, tableName: "Clipboard", comment: "")
                let rank: Int
                if keyword.caseInsensitiveCompare(term) == .orderedSame {
                    rank = 0
                } else if keyword.lowercased().hasPrefix(term.lowercased()) {
                    rank = 1
                } else if entry.title.localizedCaseInsensitiveContains(term)
                    || localized.localizedCaseInsensitiveContains(term)
                    || PinyinMatcher.matches(term, in: entry.title)
                    || PinyinMatcher.matches(term, in: localized) {
                    rank = 2
                } else {
                    return nil
                }
                return (rank, index, ClipboardCommandSuggestion(scope: targetScope, keyword: keyword, title: localized))
            }
        return matched.sorted { lhs, rhs in
            lhs.rank != rhs.rank ? lhs.rank < rhs.rank : lhs.order < rhs.order
        }.map(\.suggestion)
    }

    var isPickingSource: Bool { scope == .source && selectedSource == nil }

    var searchPlaceholder: String {
        if let source = selectedSource {
            return String(format: NSLocalizedString("在 %@ 中搜索", tableName: "Clipboard", comment: ""), source.name)
        }
        return scope.localizedPlaceholder
    }

    var emptyStateDescription: String {
        if let source = selectedSource {
            return String(format: NSLocalizedString("仅搜索来自 %@ 的剪贴板记录", tableName: "Clipboard", comment: ""), source.name)
        }
        if scope == .all {
            return NSLocalizedString("复制文字或图片后会显示在这里", comment: "")
        }
        return scope.localizedDescription
    }

    var totalRowCount: Int {
        isPickingSource ? sourceSuggestions.count : commandSuggestions.count + items.count
    }

    var selectedSourceSuggestion: ClipboardAccess.SearchSource? {
        guard isPickingSource else { return nil }
        return sourceSuggestions.indices.contains(selection) ? sourceSuggestions[selection] : nil
    }

    var selectedCommand: ClipboardCommandSuggestion? {
        guard !isPickingSource else { return nil }
        let suggestions = commandSuggestions
        return suggestions.indices.contains(selection) ? suggestions[selection] : nil
    }

    var selectedItem: ClipboardItem? {
        guard !isPickingSource else { return nil }
        let itemIndex = selection - commandSuggestions.count
        return items.indices.contains(itemIndex) ? items[itemIndex] : nil
    }

    var scope: ClipboardAccess.SearchScope = .all
    var selectedSource: ClipboardAccess.SearchSource?
    var sourceSuggestions: [ClipboardAccess.SearchSource] = []

    private var updatingQueryInternally = false

    var query = "" {
        didSet {
            guard !updatingQueryInternally, query != oldValue else { return }
            if scope == .all, let trigger = matchedScopePrefix(in: query) {
                enterScope(trigger.scope, initialQuery: trigger.remainder)
                return
            }
            isActionsMenuPresented = false
            pageCursor = nil
            hasMore = false
            searchRevision = nil
            let isEmpty = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            requestPage(append: false, debounce: !isEmpty, resetSelection: true)
        }
    }

    private func matchedScopePrefix(in text: String) -> (scope: ClipboardAccess.SearchScope, remainder: String)? {
        guard let space = text.firstIndex(where: \.isWhitespace) else { return nil }
        let token = String(text[..<space])
        guard !token.isEmpty else { return nil }
        for entry in AppModel.clipboardSearchCommands where app.isClipboardCommandEnabled(entry.id) {
            guard app.clipboardCommandKeyword(entry.id).caseInsensitiveCompare(token) == .orderedSame,
                  let targetScope = ClipboardAccess.SearchScope(rawValue: entry.id) else { continue }
            let afterSpace = text.index(after: space)
            let remainder = String(text[afterSpace...])
            return (targetScope, remainder)
        }
        return nil
    }

    func enterScope(_ newScope: ClipboardAccess.SearchScope, initialQuery: String = "") {
        isActionsMenuPresented = false
        scope = newScope
        selectedSource = nil
        sourceSuggestions = []
        if newScope == .source { items = [] }
        updatingQueryInternally = true
        query = initialQuery
        updatingQueryInternally = false
        pageCursor = nil
        hasMore = false
        searchRevision = nil
        selection = 0
        requestPage(append: false, debounce: false, resetSelection: true)
    }

    func selectSource(_ source: ClipboardAccess.SearchSource) {
        isActionsMenuPresented = false
        scope = .source
        selectedSource = source
        sourceSuggestions = []
        items = []
        updatingQueryInternally = true
        query = ""
        updatingQueryInternally = false
        pageCursor = nil
        hasMore = false
        searchRevision = nil
        selection = 0
        requestPage(append: false, debounce: false, resetSelection: true)
    }

    func exitScope() {
        if selectedSource != nil {
            enterScope(.source, initialQuery: "")
            return
        }
        guard scope != .all else { return }
        enterScope(.all, initialQuery: "")
    }

    func backspaceOnEmpty() -> Bool {
        guard scope != .all else { return false }
        exitScope()
        return true
    }

    func escape() {
        if isActionsMenuPresented { isActionsMenuPresented = false }
        else if scope != .all { exitScope() }
        else { hide() }
    }
    var items: [ClipboardItem] = []
    var selection = 0 { didSet { if selection != oldValue { isActionsMenuPresented = false } } }
    var suppressAutoDismiss = false { didSet { updateOutsideClickDismissal() } }
    private var keepsOpenForTesting: Bool { suppressAutoDismiss }
    var status: String? {
        didSet {
            toastDismissTask?.cancel()
            toastDismissTask = nil
            if status != oldValue { updateToast() }
            guard status != nil else { return }
            toastDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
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
        panel = ClipboardPanel(contentRect: NSRect(x: 0, y: 0, width: WindowMetrics.launcherWidth, height: Self.windowHeight),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        for window in [panel] {
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.level = .floating
            window.hidesOnDeactivate = false
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        }
        toastPanel.ignoresMouseEvents = true
        panel.level = .normal
        panel.title = NSLocalizedString("剪贴板历史", comment: "")
        panel.dismiss = { [weak self] in
            guard let self else { return }
            self.escape()
        }
        panel.onMouseDown = { [weak self] event in
            guard let self else { return }
            let moreButton = NSRect(x: self.panel.frame.width - 130, y: 0, width: 116, height: LauncherLayout.actionBarHeight)
            if !moreButton.contains(event.locationInWindow),
               !(self.isActionsMenuPresented && self.actionsMenuFrame.contains(event.locationInWindow)) {
                self.isActionsMenuPresented = false
            }

        }
        panel.handleKey = { [weak self] in self?.handleActionKey($0) ?? false }
        panel.onOpenSettings = { [weak app] in app?.openSettings() }
        panel.shortcuts = { [weak app] in app?.preferences ?? SettingsPreferences() }
        // Keyboard application switching must also remove outside-click observation.
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                ContentPreviewWindow.quick.releaseShortcut(in: self.panel)
                self.handleBlur()
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.panel.level = .floating
                ContentPreviewWindow.quick.captureShortcut(in: self.panel) { [weak self] event in
                    self?.previewFile(for: event) != nil
                }
            }
        }
    }

    /// The panel frame is exactly the glass shell, so the system shadow follows it.
    private var shellFrame: NSRect { panel.frame }

    var isVisible: Bool { panel.isVisible }
    func toggle() { panel.isVisible ? hide() : show() }

    private func handleBlur() {
        guard !ContentPreviewWindow.quick.isShowing(from: panel),
              !keepsOpenForTesting, !dragSource.active, !keepingOpenForPaste, !isConfirmingClearAll else { return }
        hide()
    }

    func show() {
        pasteTask?.cancel()
        keepingOpenForPaste = false
        pasteTarget = pasteTargetProvider()
        hasPasteTarget = pasteTarget?.canPaste == true
        scope = .all
        selectedSource = nil
        sourceSuggestions = []
        updatingQueryInternally = true
        query = ""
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
            let height = Self.windowHeight
            let x = (frame.midX - width / 2).rounded()
            let top = (frame.maxY - frame.height * LauncherLayout.topInsetFraction).rounded()
            panel.setFrame(NSRect(x: x, y: top - height, width: width, height: height), display: false)
        }
        updateLayout()
        let host = NSHostingView(rootView: ClipboardHistoryView(controller: self))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: panel.frame.size)
        panel.contentView = WindowSurface.glassContentView(host, cornerRadius: ClipboardHistoryView.cornerRadius)
        WindowSurface.updateCorners(of: panel.contentView!,
            radius: ClipboardHistoryView.cornerRadius, circular: true)
        panel.invalidateShadow()
        panel.level = .floating
        panel.orderFrontRegardless()
        panel.makeKey()
        updateOutsideClickDismissal()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(onlyIfChanged: true) }
        }
    }

    func hide() {
        guard !hiding else { return }
        hiding = true
        if keepingOpenForPaste { pasteTask?.cancel() }
        keepingOpenForPaste = false
        defer { hiding = false }
        isActionsMenuPresented = false
        ContentPreviewWindow.quick.dismiss(from: panel)
        outsideClickDismissal.hide()
        status = nil
        toastPanel.remove()
        refreshTimer?.invalidate()
        refreshTimer = nil
        searchTask?.cancel()
        searchWorker?.cancel()
        searchGeneration += 1
        isLoading = false
        hasLoadedOnce = false
        panel.orderOut(nil)
        panel.contentView = nil
        items = []
    }

    private func updateOutsideClickDismissal() {
        guard !isConfirmingClearAll, panel.isVisible, (!keepsOpenForTesting || isActionsMenuPresented), !dragSource.active else { outsideClickDismissal.hide(); return }
        outsideClickDismissal.show(contains: { [weak self] point in
            guard let self else { return false }
            return self.shellFrame.contains(point) || ContentPreviewWindow.quick.contains(point, from: self.panel)
        }, dismiss: { [weak self] in
            guard let self else { return }
            if self.keepsOpenForTesting { self.isActionsMenuPresented = false } else { self.hide() }
        })
    }

    /// The status toast is its own opaque surface centered 12 pt above the shell.
    private func updateToast() {
        guard let status else { toastPanel.remove(); return }
        let view = ClipboardStatusToast(message: status)
        let size = SurfacePanel.fittingSize(of: view, maxWidth: shellFrame.width - 48)
        toastPanel.setSurface(view, size: size, cornerRadius: ClipboardStatusToast.cornerRadius, glass: false)
        toastPanel.setFrameOrigin(NSPoint(x: shellFrame.midX - size.width / 2, y: shellFrame.maxY + 12))
        if panel.isVisible {
            if toastPanel.parent == nil { panel.addChildWindow(toastPanel, ordered: .above) }
        } else {
            if let parent = toastPanel.parent { parent.removeChildWindow(toastPanel) }
            toastPanel.orderFrontRegardless()
        }
    }

    func toggleActionsMenu() {
        guard selectedItem != nil else { return }
        actionSelection = 0
        isActionsMenuPresented.toggle()
    }

    func performSelectedAction(_ index: Int) {
        guard let item = selectedItem else { isActionsMenuPresented = false; return }
        let actions = actionKinds
        isActionsMenuPresented = false
        guard actions.indices.contains(index) else { return }
        switch actions[index] {
        case .preview:
            if let file = PreviewFile(clipboardItem: item), file.isAvailable { showPreview(file, for: item) }
        case .copy: copy(item)
        case .pasteKeepingOpen: pasteSelection(keepingOpen: true)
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
                status = NSLocalizedString("无法在访达中显示：原始文件已不存在", tableName: "Clipboard", comment: "")
            }
            return false
        }
        isActionsMenuPresented = false
        revealInFinder(urls)
        hide()
        return true
    }

    private func previewFile(for event: NSEvent) -> PreviewFile? {
        guard app.preferences.shortcut(.clipboardPreview).matches(event),
              (panel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return nil }
        return selectedPreviewFile
    }

    private func showPreview(_ file: PreviewFile, for item: ClipboardItem) {
        if case .video = file, let root = panel.contentView {
            Self.pauseEmbeddedPlayers(in: root)
        }
        let label = Self.previewLabel(for: item, file: file)
        ContentPreviewWindow.quick.show(file: file, label: label, from: panel,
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
              (panel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        func matches(_ action: LocalShortcutAction) -> Bool { app.preferences.shortcut(action).matches(event) }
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
        if matches(.delete) {
            isActionsMenuPresented = false
            if !event.isARepeat, let item = selectedItem { delete(item) }
            return true
        }
        if matches(.clipboardEscape) { escape(); return true }
        if matches(.clipboardUp) || matches(.clipboardDown) {
            let delta = matches(.clipboardUp) ? -1 : 1
            if isActionsMenuPresented { actionSelection = min(max(0, actionSelection + delta), actionKinds.count - 1) }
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
        return false
    }

    var shortcutPreferences: SettingsPreferences { app.preferences }

    func refresh(onlyIfChanged: Bool = false) {
        if onlyIfChanged && isLoading { return }
        requestPage(append: false, onlyIfChanged: onlyIfChanged)
    }

    func loadMore() {
        guard !isPickingSource, hasMore, !isLoading else { return }
        requestPage(append: true)
    }

    private func requestPage(append: Bool, debounce: Bool = false, onlyIfChanged: Bool = false, resetSelection: Bool = false) {
        searchTask?.cancel()
        searchWorker?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        let store = app.clipboardStore
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeScope = scope
        let activeSource = selectedSource
        let pickingSource = isPickingSource
        let cursor = append ? pageCursor : nil
        let limit = (append || resetSelection) ? Self.pageSize : max(Self.pageSize, items.count)
        // Periodically recheck external files even when the database did not change.
        let previousRevision = onlyIfChanged && Date().timeIntervalSince(lastFullRefresh) < 3 ? searchRevision : nil
        isLoading = true
        searchTask = Task { [weak self] in
            if debounce {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            guard !Task.isCancelled, let self else { return }
            let worker = Task.detached(priority: .userInitiated) {
                let revision = store.changeRevision
                if revision == previousRevision { return (SearchOutcome.unchanged, revision) }
                if pickingSource {
                    return (.sources(ClipboardAccess.searchSources(in: store, query: value)), revision)
                }
                return (.page(ClipboardAccess.searchPage(in: store, query: value, scope: activeScope,
                    source: activeSource, limit: limit, before: cursor)), revision)
            }
            self.searchWorker = worker
            let (outcome, revision) = await worker.value
            guard !Task.isCancelled, generation == self.searchGeneration else { return }
            self.isLoading = false
            self.hasLoadedOnce = true
            switch outcome {
            case .unchanged:
                return
            case .sources(let sources):
                self.searchRevision = revision
                self.lastFullRefresh = Date()
                let selectedID = resetSelection ? nil : self.selectedSourceSuggestion?.id
                self.isActionsMenuPresented = false
                self.items = []
                self.pageCursor = nil
                self.hasMore = false
                if sources != self.sourceSuggestions {
                    self.sourceSuggestions = sources
                    if let selectedID, let index = sources.firstIndex(where: { $0.id == selectedID }) {
                        self.selection = index
                    } else {
                        self.selection = resetSelection ? 0 : min(self.selection, max(0, sources.count - 1))
                    }
                } else if resetSelection {
                    self.selection = 0
                }
            case .page(let page):
                // Capture before the next refresh; a write during the scan must trigger another read.
                if !append { self.searchRevision = revision; self.lastFullRefresh = Date() }
                let selectedID = resetSelection ? nil : self.selectedItem?.id
                let next = append ? self.items + page.items : page.items
                let suggestionCount = self.commandSuggestions.count
                self.sourceSuggestions = []
                if next != self.items {
                    self.isActionsMenuPresented = false
                    self.items = next
                    if let selectedID, let index = next.firstIndex(where: { $0.id == selectedID }) {
                        self.selection = suggestionCount + index
                    } else {
                        self.selection = resetSelection ? 0 : min(self.selection, max(0, suggestionCount + next.count - 1))
                    }
                } else if resetSelection {
                    self.selection = 0
                }
                self.pageCursor = page.cursor
                self.hasMore = page.hasMore
            }
        }
    }

    func moveSelection(_ delta: Int) {
        guard totalRowCount > 0 else { return }
        selection = min(max(0, selection + delta), totalRowCount - 1)
        if delta > 0, selection >= totalRowCount - 3 { loadMore() }
    }

    func copySelection() {
        guard let item = selectedItem else { return }
        copy(item)
    }

    func submitSelection(copyOnly: Bool) {
        if let source = selectedSourceSuggestion {
            selectSource(source)
            return
        }
        if let command = selectedCommand {
            enterScope(command.scope)
            return
        }
        if copyOnly { copySelection() } else if hasPasteTarget { pasteSelection() }
    }

    /// Release keyboard focus for the original app before dispatching its paste shortcut.
    func pasteSelection(keepingOpen: Bool = false) {
        guard let item = selectedItem else { return }
        guard ClipboardAccess.copy(item) else {
            refresh()
            status = NSLocalizedString("无法复制：原始内容已不可用", comment: "")
            return
        }
        guard let pasteTarget else { showPasteFallback(.unavailable); return }
        let ready = pasteTarget.prepare()
        guard ready == .posted else { showPasteFallback(ready); return }
        let changeCount = ClipboardAccess.changeCount
        pasteTask?.cancel()
        if keepingOpen {
            keepingOpenForPaste = true
            outsideClickDismissal.hide()
            // A nonactivating panel must release its stolen keyboard focus for Cmd V.
            // Retain its content, frame, query and selection while the target receives it.
            panel.orderOut(nil)
        } else {
            hide()
        }
        pasteTask = Task { @MainActor [weak self] in
            let result = await pasteTarget.paste(expectedChangeCount: changeCount)
            // Allow WindowServer to deliver the shortcut before showing the panel again.
            if keepingOpen { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled, let self else { return }
            if keepingOpen {
                self.panel.orderFrontRegardless()
                self.keepingOpenForPaste = false
                self.updateOutsideClickDismissal()
            }
            self.showPasteFallback(result)
        }
    }

    private func showPasteFallback(_ result: ClipboardPasteTarget.Result) {
        switch result {
        case .posted: break
        case .noInputFocus:
            status = NSLocalizedString("已复制；未找到输入位置，请手动粘贴", comment: "")
        case .accessibilityRequired:
            status = NSLocalizedString("已复制；自动粘贴需要辅助功能权限", comment: "")
        case .unavailable:
            status = NSLocalizedString("未能自动粘贴，请使用剪贴板手动粘贴", comment: "")
        }
    }

    func copy(_ item: ClipboardItem) {
        let copied = ClipboardAccess.copy(item)
        if !copied { refresh() }
        status = copied ? NSLocalizedString("已复制", comment: "") : NSLocalizedString("无法复制：原始内容已不可用", comment: "")
    }

    /// AppKit drag with eagerly written pasteboard data; SwiftUI `.onDrag` promises are ignored by Chromium/Electron targets.
    func beginDrag(_ item: ClipboardItem, from view: NSView, event: NSEvent) {
        guard !dragSource.active, event.type == .leftMouseDragged else { return }
        guard let pasteboardItems = ClipboardAccess.dragItems(for: item) else {
            status = NSLocalizedString("无法拖拽：原始内容已不可用", comment: "")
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
        outsideClickDismissal.hide()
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
                    self.status = NSLocalizedString("无法拖拽：原始内容已不可用", comment: "")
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
        guard await AppDialog.present(Self.makeClearAllAlert(), for: panel) == .alertFirstButtonReturn else { return }
        do {
            let paths = try app.clipboardStore.clearAll()
            ClipboardMonitor.removeFiles(paths)
            items = []
            selection = 0
            pageCursor = nil
            hasMore = false
            refresh()
        } catch {
            status = NSLocalizedString("无法清空剪贴板历史", tableName: "Clipboard", comment: "")
        }
    }

    func delete(_ item: ClipboardItem) {
        do {
            let paths = try app.clipboardStore.delete(ids: [item.id])
            ClipboardMonitor.removeFiles(paths)
            let selectedID = selectedItem?.id
            items.removeAll { $0.id == item.id }
            let suggestionCount = commandSuggestions.count
            if let selectedID, let index = items.firstIndex(where: { $0.id == selectedID }) {
                selection = suggestionCount + index
            } else {
                selection = min(selection, max(0, totalRowCount - 1))
            }
            isActionsMenuPresented = false
            refresh()
        } catch { status = NSLocalizedString("无法删除这条记录", comment: "") }
    }
}

private struct ClipboardHistoryView: View {
    static let cornerRadius = LauncherLayout.shellCornerRadius
    @Bindable var controller: ClipboardController
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: LauncherLayout.inputSpacing) {
                if let source = controller.selectedSource {
                    Group {
                        if let icon = ClipboardAccess.sourceIcon(bundleID: source.bundleID, name: source.name) {
                            Image(nsImage: icon).resizable().interpolation(.high)
                        } else {
                            LauncherFunctionIcon(kind: controller.scope.iconKind)
                        }
                    }
                    .frame(width: 24, height: 24)
                    .accessibilityLabel(source.name)
                    .accessibilityIdentifier("clipboard-source-icon")
                } else if controller.scope != .all {
                    LauncherFunctionIcon(kind: controller.scope.iconKind)
                        .frame(width: 24, height: 24)
                        .accessibilityLabel(controller.scope.localizedTitle)
                        .accessibilityIdentifier("clipboard-scope-icon")
                }
                LauncherSearchField(text: $controller.query, fontSize: 16,
                                    textColor: NSColor(ThemeColor.kText.color(for: scheme)),
                                    accessibilityLabel: NSLocalizedString("搜索剪贴板历史", comment: ""),
                                    placeholder: controller.searchPlaceholder,
                                    placeholderColor: NSColor(ThemeColor.kTextSubtlest.color(for: scheme)),
                                    backspaceOnEmpty: controller.backspaceOnEmpty, move: controller.moveSelection,
                                    submit: { controller.submitSelection(copyOnly: $0) },
                                    shortcuts: controller.shortcutPreferences, shortcutScope: "clipboard")
                    .frame(maxWidth: .infinity)
                    .frame(height: 26)
            }
            .padding(.leading, LauncherLayout.inputLeadingPadding)
            .padding(.trailing, LauncherLayout.inputTrailingPadding)
            .frame(height: LauncherLayout.inputHeight)
            // The header gaps drag the panel, like the agent window's title bar.
            .contentShape(Rectangle())
            .compatibleWindowDrag()
            Rectangle().fill(ThemeColor.kBorder)
                .frame(height: LauncherLayout.dividerHeight)
                .padding(.horizontal, 28)
            if controller.items.isEmpty && controller.commandSuggestions.isEmpty && controller.sourceSuggestions.isEmpty {
                if controller.isLoading && !controller.hasLoadedOnce {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 8) {
                        Text(controller.isPickingSource
                             ? NSLocalizedString("没有匹配的来源", tableName: "Clipboard", comment: "")
                             : (controller.query.isEmpty && controller.scope == .all
                                ? NSLocalizedString("暂无剪贴板历史", comment: "")
                                : NSLocalizedString("没有匹配的内容", comment: "")))
                        Text(controller.emptyStateDescription)
                            .textStyle(.secondary).foregroundStyle(ThemeColor.kTextSubtlest)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ClipboardListView(controller: controller)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(ThemeColor.kText)
        .windowSurfaceBackground(in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .circular))
        .overlayPreferenceValue(LauncherMoreAnchorKey.self) { anchor in
            GeometryReader { geometry in
                if let anchor, controller.selectedItem != nil {
                    let rect = geometry[anchor]
                    let availableHeight = max(32, rect.maxY - LauncherLayout.inputHeight - 12)
                    let height = min(availableHeight, LauncherMorphingActions.menuHeight(actionCount: controller.actionKinds.count))
                    let hitRect = CGRect(x: rect.maxX - LauncherLayout.actionsMenuWidth,
                                         y: geometry.size.height - rect.maxY,
                                         width: LauncherLayout.actionsMenuWidth, height: height)
                    let width = controller.isActionsMenuPresented ? LauncherLayout.actionsMenuWidth : rect.width
                    let surfaceHeight = controller.isActionsMenuPresented ? height : rect.height
                    ClipboardMorphingActions(controller: controller, availableHeight: availableHeight)
                        .frame(width: width, height: surfaceHeight, alignment: .bottomTrailing)
                        .position(x: rect.maxX - width / 2, y: rect.maxY - surfaceHeight / 2)
                        .onChange(of: hitRect, initial: true) { _, frame in controller.actionsMenuFrame = frame }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .circular))
        .onExitCommand {
            controller.escape()
        }
    }

}

private struct ClipboardActionBar: View {
    let controller: ClipboardController

    var body: some View {
        HStack {
            if let source = controller.selectedSourceSuggestion {
                Button { controller.selectSource(source) } label: {
                    label("进入筛选", shortcut: controller.shortcutPreferences.shortcut(.paste).label)
                }
                .buttonStyle(LauncherActionButtonStyle())
            } else if let command = controller.selectedCommand {
                Button { controller.enterScope(command.scope) } label: {
                    label("进入筛选", shortcut: controller.shortcutPreferences.shortcut(.paste).label)
                }
                .buttonStyle(LauncherActionButtonStyle())
            } else {
                Button { controller.hasPasteTarget ? controller.pasteSelection() : controller.copySelection() } label: {
                    if controller.hasPasteTarget {
                        label("粘贴到光标位置", shortcut: controller.shortcutPreferences.shortcut(.paste).label)
                    } else {
                        label("复制到剪贴板", shortcut: controller.shortcutPreferences.shortcut(.clipboardCopy).label)
                    }
                }
                .buttonStyle(LauncherActionButtonStyle())
                if controller.canRevealSelectedInFinder {
                    Button { controller.revealSelectionInFinder(showUnavailableStatus: true) } label: {
                        label("在访达中显示", shortcut: controller.shortcutPreferences.shortcut(.reveal).label)
                    }
                    .buttonStyle(LauncherActionButtonStyle())
                    .accessibilityIdentifier("clipboard-reveal-button")
                }
            }
            Spacer(minLength: 12)
            if controller.selectedItem != nil {
                label("更多", shortcut: controller.shortcutPreferences.shortcut(.clipboardMore).label)
                    .fixedSize()
                    .hidden()
                    .accessibilityHidden(true)
                    .anchorPreference(key: LauncherMoreAnchorKey.self, value: .bounds) { $0 }
            }
        }
        .disabled(controller.selectedItem == nil && controller.selectedCommand == nil && controller.selectedSourceSuggestion == nil)
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
        .frame(height: LauncherLayout.actionBarHeight, alignment: .bottom)
    }

    private func label(_ title: String, shortcut: String) -> some View {
        LauncherActionLabel(title: title, shortcut: shortcut, tableName: "Clipboard")
    }
}

private struct ClipboardMorphingActions: View {
    @Bindable var controller: ClipboardController
    let availableHeight: CGFloat
    @State private var buttonSize: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var useNativeLiquidGlass: Bool {
        if #available(macOS 26, *) {
            return !SurfaceCompatibility.useLegacyMaterial && !reduceTransparency && contrast != .increased
        }
        return false
    }

    private var morphAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return controller.isActionsMenuPresented ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation
    }

    var body: some View {
        let isPresented = controller.isActionsMenuPresented
        let menuShape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let menuWidth = LauncherLayout.actionsMenuWidth
        let menuHeight = min(availableHeight, LauncherMorphingActions.menuHeight(actionCount: controller.actionKinds.count))
        let surfaceShape = RoundedRectangle(
            cornerRadius: isPresented ? 18 : max(14, buttonSize.height / 2),
            style: .continuous
        )
        Group {
            if #available(macOS 26, *), useNativeLiquidGlass {
                GlassEffectContainer {
                    ZStack(alignment: .bottomTrailing) {
                        if isPresented {
                            menu
                                .transition(.opacity)
                        } else {
                            nativeButton
                                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                                    if size.width > 0, size.height > 0 {
                                        buttonSize = size
                                    }
                                }
                                .transition(.opacity)
                        }
                    }
                    .frame(
                        width: isPresented ? menuWidth : (buttonSize.width > 0 ? buttonSize.width : nil),
                        height: isPresented ? menuHeight : (buttonSize.height > 0 ? buttonSize.height : nil),
                        alignment: .bottomTrailing
                    )
                    .clipShape(surfaceShape)
                    .background {
                        surfaceShape
                            .fill(.clear)
                            .glassEffect(.regular, in: surfaceShape)
                            .glassHoverFeedback(in: surfaceShape, illumination: !isPresented)
                    }
                    .glassEffect(.identity)
                }
            } else {
                ZStack(alignment: .bottomTrailing) {
                    if controller.isActionsMenuPresented {
                        menu
                            .nativeGlassBackground(in: menuShape)
                            .legacyFloatingShadow()
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .opacity.combined(with: .scale(scale: 0.92, anchor: .bottomTrailing))
                            )
                    } else {
                        button
                            .transition(.identity)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .animation(morphAnimation, value: controller.isActionsMenuPresented)
    }

    private var nativeButton: some View {
        Button { controller.toggleActionsMenu() } label: {
            LauncherActionLabel(title: "更多", shortcut: controller.shortcutPreferences.shortcut(.clipboardMore).label)
        }
        .buttonStyle(.pressless)
        .contentShape(.interaction, Capsule())
        .fixedSize()
        .focusable(false)
        .accessibilityIdentifier("clipboard-more-button")
        .accessibilityValue("Off")
    }

    private var button: some View {
        Button { controller.toggleActionsMenu() } label: {
            LauncherActionLabel(title: "更多", shortcut: controller.shortcutPreferences.shortcut(.clipboardMore).label)
        }
        .buttonStyle(LauncherActionButtonStyle())
        .fixedSize()
        .focusable(false)
        .accessibilityIdentifier("clipboard-more-button")
        .accessibilityValue("Off")
    }

    private var menu: some View {
        ScrollViewReader { proxy in
            ScrollView {
                ClipboardActionsMenu(controller: controller)
            }
            .scrollIndicators(.hidden)
            .focusable(false)
            .onChange(of: controller.actionSelection) { _, selection in
                proxy.scrollTo(selection, anchor: .center)
            }
        }
        .frame(width: LauncherLayout.actionsMenuWidth,
               height: min(availableHeight, LauncherMorphingActions.menuHeight(actionCount: controller.actionKinds.count)))
    }
}

private struct ClipboardActionsMenu: View {
    @Bindable var controller: ClipboardController
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 4) {
            ForEach(Array(controller.actionKinds.enumerated()), id: \.offset) { index, kind in
                Button { controller.performSelectedAction(index) } label: {
                    HStack(spacing: 10) {
                        Text(NSLocalizedString(kind.title, tableName: "Clipboard", comment: "Clipboard action"))
                            .foregroundStyle(kind == .delete || kind == .clearAll ? ThemeColor.kTextNegative : ThemeColor.kText)
                        Spacer(minLength: 8)
                        if let shortcut = kind.shortcut {
                            LauncherActionKeyCap(value: controller.shortcutPreferences.shortcut(shortcut).label)
                        }
                    }
                    .font(.system(size: 13))
                    .padding(.horizontal, 10)
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .background(controller.actionSelection == index ? ThemeColor.kInteractionHover.color(for: scheme) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 10))
                .focusable(false)
                .onHover { if $0 { controller.actionSelection = index } }
                .id(index)
                .accessibilityIdentifier("clipboard-action-\(index)")
                .accessibilityAddTraits(controller.actionSelection == index ? .isSelected : [])
            }
        }
        .padding(8)
        .frame(width: LauncherLayout.actionsMenuWidth)
        .foregroundStyle(ThemeColor.kText)
        .accessibilityIdentifier("clipboard-actions-menu")
    }
}

private struct ClipboardListView: View {
    let controller: ClipboardController

    private var showsSectionHeaders: Bool {
        !controller.commandSuggestions.isEmpty && !controller.items.isEmpty
    }

    private var showsDetailPane: Bool {
        controller.selectedItem != nil
    }

    var body: some View {
        let showsHeaders = showsSectionHeaders
        let showsDetail = showsDetailPane
        let topPadding: CGFloat = showsHeaders ? 0 : LauncherLayout.listTopPadding
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: LauncherLayout.rowSpacing) {
                        if controller.isPickingSource {
                            ForEach(controller.sourceSuggestions) { source in
                                ClipboardSourceRow(source: source, controller: controller)
                                    .id("src-\(source.id)")
                            }
                        } else {
                            if !controller.commandSuggestions.isEmpty {
                                if showsHeaders {
                                    sectionHeader(NSLocalizedString("搜索指令", comment: ""))
                                        .accessibilityIdentifier("clipboard-section-commands")
                                }
                                ForEach(controller.commandSuggestions) { command in
                                    ClipboardCommandRow(command: command, controller: controller)
                                        .id("cmd-\(command.id)")
                                }
                            }
                            if !controller.items.isEmpty {
                                if showsHeaders {
                                    sectionHeader(NSLocalizedString("剪贴板历史", comment: ""))
                                        .accessibilityIdentifier("clipboard-section-items")
                                }
                                ForEach(controller.items) { item in
                                    ClipboardHistoryRow(item: item, controller: controller).id(item.id)
                                        .onAppear {
                                            if item.id == controller.items.last?.id { controller.loadMore() }
                                        }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, LauncherLayout.listHorizontalPadding)
                    .padding(.top, topPadding)
                    .padding(.bottom, LauncherLayout.listBottomPadding + LauncherLayout.actionBarHeight)
                    .overlay(alignment: .top) {
                        Color.clear.frame(height: 0).id("clipboard-list-origin")
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: controller.selection) { _, selection in
                    if selection == 0 { proxy.scrollTo("clipboard-list-origin", anchor: .top) }
                    else if let source = controller.selectedSourceSuggestion { proxy.scrollTo("src-\(source.id)", anchor: .center) }
                    else if let command = controller.selectedCommand { proxy.scrollTo("cmd-\(command.id)", anchor: .center) }
                    else if let item = controller.selectedItem { proxy.scrollTo(item.id, anchor: .center) }
                }
                .onAppear {
                    if controller.selection == 0 { proxy.scrollTo("clipboard-list-origin", anchor: .top) }
                    else if let source = controller.selectedSourceSuggestion { proxy.scrollTo("src-\(source.id)", anchor: .center) }
                    else if let command = controller.selectedCommand { proxy.scrollTo("cmd-\(command.id)", anchor: .center) }
                    else if let item = controller.selectedItem { proxy.scrollTo(item.id, anchor: .center) }
                }
            }
            .frame(width: showsDetail ? 272 : nil)
            .frame(maxWidth: showsDetail ? 272 : .infinity)
            if let item = controller.selectedItem {
                Rectangle().fill(ThemeColor.kBorder).frame(width: 1)
                    .padding(.top, 12)
                    .padding(.bottom, LauncherLayout.actionBarHeight + 12)
                ClipboardListDetail(item: item).id(item.id)
                    .padding(.bottom, LauncherLayout.actionBarHeight)
            }
        }
        // Match search: content continues beneath floating actions and fades away.
        .mask {
            GeometryReader { geometry in
                let fade = LauncherLayout.actionBarHeight / max(1, geometry.size.height)
                LinearGradient(stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: max(0, 1 - fade - 0.06)),
                    .init(color: .clear, location: max(0, 1 - fade * 0.35)),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
        }
        .overlay(alignment: .bottom) {
            ClipboardActionBar(controller: controller)
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(ThemeColor.kTextSubtle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 4)
            .frame(height: LauncherLayout.sectionHeaderHeight)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct ClipboardCommandRow: View {
    let command: ClipboardCommandSuggestion
    let controller: ClipboardController
    @State private var hovering = false
    private var selected: Bool { controller.selectedCommand == command }

    var body: some View {
        Button { controller.enterScope(command.scope) } label: {
            HStack(spacing: 12) {
                LauncherFunctionIcon(kind: command.scope.iconKind)
                    .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
                Text(command.title)
                    .font(.system(size: 14))
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                LauncherKeyCapTag(text: command.keyword)
                Spacer(minLength: 12)
            }
            .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
            .frame(height: LauncherLayout.rowHeight)
            .background(hovering ? AnyShapeStyle(ThemeColor.kInteractionHover) :
                            selected ? AnyShapeStyle(ThemeColor.kBackgroundSelected) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
            .contentShape(RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
        }
        .buttonStyle(.pressless)
        .focusable(false)
        .onHover { hovering = $0 }
        .accessibilityIdentifier("clipboard-command-\(command.id)")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : [.isButton])
    }
}

private struct ClipboardSourceRow: View {
    let source: ClipboardAccess.SearchSource
    let controller: ClipboardController
    @State private var hovering = false
    private var selected: Bool { controller.selectedSourceSuggestion == source }

    var body: some View {
        Button { controller.selectSource(source) } label: {
            HStack(spacing: 12) {
                Group {
                    if let icon = ClipboardAccess.sourceIcon(bundleID: source.bundleID, name: source.name) {
                        Image(nsImage: icon).resizable().interpolation(.high)
                    } else {
                        LauncherFunctionIcon(kind: .clipboardCommand("source"))
                    }
                }
                .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
                Text(source.name)
                    .font(.system(size: 14))
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                Spacer(minLength: 12)
                Text(String(format: NSLocalizedString("%d 条记录", tableName: "Clipboard", comment: ""), source.count))
                    .font(.system(size: 12))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .lineLimit(1)
            }
            .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
            .frame(height: LauncherLayout.rowHeight)
            .background(hovering ? AnyShapeStyle(ThemeColor.kInteractionHover) :
                            selected ? AnyShapeStyle(ThemeColor.kBackgroundSelected) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
            .contentShape(RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
        }
        .buttonStyle(.pressless)
        .focusable(false)
        .onHover { hovering = $0 }
        .accessibilityIdentifier("clipboard-source-\(source.id)")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : [.isButton])
    }
}

private struct ClipboardHistoryRow: View {
    @State private var image: CGImage?
    let item: ClipboardItem
    let controller: ClipboardController
    @State private var hovering = false
    private var selected: Bool { controller.selectedItem?.id == item.id }
    private var title: String {
        if item.kind == .image { return item.imageTitle }
        return item.text ?? item.filePaths.map { URL(filePath: $0).lastPathComponent }.joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if item.kind == .image, let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else if let value = ClipboardColor(item: item) {
                    Circle().fill(value.color)
                        .overlay { Circle().strokeBorder(ThemeColor.kBorderIntense, lineWidth: 1) }
                        .padding(2)
                } else if item.kind == .text {
                    Image(mingCute: "doc.on.clipboard", size: 18)
                        .foregroundStyle(ThemeColor.kIconSubtle)
                        .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
                        .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 6))
                } else if let icon = ClipboardAccess.fileIcon(for: item) {
                    Image(nsImage: icon).resizable().scaledToFit()
                } else {
                    Image(mingCute: item.kind == .file ? "doc" : "text.document", size: 18)
                        .foregroundStyle(ThemeColor.kIconSubtle)
                }
            }
            .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize).clipShape(RoundedRectangle(cornerRadius: 6))
            Text(title.prefix(240).replacingOccurrences(of: "\n", with: " "))
                .font(.system(size: 14)).foregroundStyle(ThemeColor.kText).lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
        .frame(height: LauncherLayout.rowHeight)
        .background(hovering ? AnyShapeStyle(ThemeColor.kInteractionHover) :
                        selected ? AnyShapeStyle(ThemeColor.kBackgroundSelected) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
        .contentShape(RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
        .overlay(ClipboardCardMouseSurface(
            copy: { controller.copy(item) },
            select: { controller.select(item) }, requiresDoubleClick: true,
            hover: { _, inside in hovering = inside },
            drag: { view, event in controller.select(item); controller.beginDrag(item, from: view, event: event) }
        ).clipShape(RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : [.isButton])
        .accessibilityAction { controller.select(item) }
        .accessibilityAction(named: NSLocalizedString("复制", comment: "")) { controller.copy(item) }
        .task(id: item.id) {
            image = nil
            guard item.kind == .image, let path = item.thumbPath ?? item.filePath else { return }
            let thumbnail = await ClipboardAccess.thumbnail(at: path, maxPixelSize: 160)
            if !Task.isCancelled { image = thumbnail }
        }
    }
}

private struct ClipboardListDetail: View {
    @State private var image: CGImage?
    let item: ClipboardItem
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Group {
                if item.kind == .image, let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal, 24)
                } else if let url = ClipboardAccess.videoPreviewURL(for: item) {
                    NativeVideoPreview(url: url).id(url)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal, 24)
                } else if let value = ClipboardColor(item: item) {
                    ClipboardColorPreview(value: value).padding(.horizontal, 24)
                } else if item.kind == .file, let icon = ClipboardAccess.fileIcon(for: item) {
                    VStack(spacing: 16) {
                        Image(nsImage: icon).resizable().scaledToFit()
                            .frame(width: 160, height: 160)
                        Text(item.filePaths.map { URL(filePath: $0).lastPathComponent }.joined(separator: "\n"))
                            .textStyle(.resultPrimary).textSelection(.enabled)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 24)
                } else {
                    ScrollView {
                        Text(item.text ?? (item.kind == .image ? NSLocalizedString("原始图片已不可用", comment: "") : item.filePaths.joined(separator: "\n")))
                            .textStyle(.resultPrimary).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(.horizontal, 24)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle().fill(ThemeColor.kBorder).frame(height: 1).padding(.horizontal, 24)
            ClipboardInformation(item: item).padding(.horizontal, 24)
        }
        // Inset the content, not the scroll viewport, so the native scroller stays at the pane edge.
        .padding(.vertical, 24).frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: item.id) {
            image = nil
            guard item.kind == .image, let path = item.filePath else { return }
            let thumbnail = await ClipboardAccess.thumbnail(at: path, maxPixelSize: 1600)
            if !Task.isCancelled { image = thumbnail }
        }
    }
}

private struct ClipboardInformation: View {
    let item: ClipboardItem
    private func label(_ key: String) -> String { NSLocalizedString(key, tableName: "Clipboard", comment: "") }

    var body: some View {
        let info = ClipboardAccess.information(for: item)
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 12) {
                GridRow {
                    Text(label("来源"))
                    HStack(spacing: 6) {
                        if let icon = ClipboardAccess.sourceIcon(bundleID: item.sourceBundleID, name: item.sourceApp) {
                            Image(nsImage: icon).resizable().frame(width: 20, height: 20)
                        }
                        Text(item.sourceApp ?? NSLocalizedString("未知来源", comment: ""))
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .gridColumnAlignment(.trailing)
                }
                GridRow {
                    Text(label("类型"))
                    Text(info.typeName ?? label(item.kind == .image ? "图片" : item.kind == .file ? "文件" : "文本"))
                }
                GridRow {
                    Text(label("尺寸"))
                    Text(info.pixelDimensions ?? "—")
                }
                GridRow {
                    Text(label("大小"))
                    Text(info.byteSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "—")
                }
                GridRow {
                    Text(label("复制时间"))
                    Text(item.createdAt, format: .dateTime.year().month().day().hour().minute())
                }
            }
            .multilineTextAlignment(.trailing)
            .font(.system(size: 14))
            .foregroundStyle(ThemeColor.kTextSubtlest)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

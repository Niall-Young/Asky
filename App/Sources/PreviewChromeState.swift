import AppKit
import Observation
import LocalStore
import ToolService
import UniformTypeIdentifiers

struct PreviewCustomSavePayload {
    let suggestedFileName: String
    let contentType: UTType
    let data: Data
    let menuTitleKey: String

    @MainActor
    func save(in host: NSWindow) async throws -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFileName
        panel.allowedContentTypes = [contentType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard await panel.presentSheetOrModal(for: host) == .OK, let url = panel.url else { return false }
        try data.write(to: url, options: .atomic)
        return true
    }
}

/// A field editor may be detached and reused by AppKit while the preview is key.
@MainActor
final class PreviewFocus {
    weak var window: NSWindow?
    private weak var responder: NSView?
    private weak var field: NSTextField?
    private let selection: [NSValue]?
    private let textLength: Int?

    init(_ window: NSWindow?, preferredResponder: NSTextView? = nil) {
        self.window = window
        responder = preferredResponder ?? (window?.firstResponder as? NSView)
        let text = responder as? NSTextView
        if text?.isFieldEditor == true { field = text?.delegate as? NSTextField }
        selection = text?.selectedRanges
        textLength = text?.textStorage?.length
    }

    func restoreResponder(fallbackToContent: Bool = false) {
        guard let window else { return }
        if let field, field.window === window {
            if field.currentEditor() == nil { window.makeFirstResponder(field) }
        } else if let responder, responder.window === window {
            if window.firstResponder !== responder { window.makeFirstResponder(responder) }
        } else if fallbackToContent {
            window.makeFirstResponder(window.contentView.flatMap(Self.previewText))
        }
        if let text = window.firstResponder as? NSTextView,
           text === responder || text === field?.currentEditor(),
           text.textStorage?.length == textLength, let selection {
            text.selectedRanges = selection
        }
    }

    private static func previewText(in view: NSView) -> NSView? {
        if view is PreviewCursorGuardedTextView || view is ChatSelectableTextView { return view }
        for child in view.subviews {
            if let text = previewText(in: child) { return text }
        }
        return nil
    }
}

@MainActor
@Observable
final class PreviewChromeState {
    enum Origin { case chat, launcher }
    var origin: Origin

    init(origin: Origin = .chat) {
        self.origin = origin
    }

    private(set) var scriptActivity: ScriptActivity?
    private var repeatScript: (() -> Void)?

    func configureScript(title: String, text: String, record: ScriptRunRecord, app: AppModel) {
        configure(title: title, text: text)
        let activity = ScriptActivity()
        scriptActivity = activity
        repeatScript = { [weak self, weak app] in
            guard let self, let app else { return }
            guard let script = app.scriptCommands.first(where: { $0.id == record.scriptID && $0.isEnabled }) else {
                showToast(L10n.text("原脚本已删除"), kind: .warning)
                return
            }
            activity.start(script, argument: record.argument, in: app.store) { [weak self] run in
                guard let self, scriptActivity === activity else { return }
                self.title = run.panelTitle
                customCopyText = run.panelText
                copiedFeedback = false
                if let error = run.persistenceError { showToast(error, kind: .error) }
            }
        }
    }

    func rerunScript() { repeatScript?() }

    var isExpanded = false
    var title = ""
    var counter: String?
    var file: PreviewFile? {
        didSet {
            isMenuPresented = false
            isAppMenuPresented = false
        }
    }
    var customSavePayload: PreviewCustomSavePayload?
    var customCopyImage: NSImage?
    var transientCopy = false
    private(set) var toast: StatusToast?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var copyTask: Task<Void, Never>?
    @ObservationIgnored var menuChanged: ((Bool) -> Void)?

    func configure(title: String, file: PreviewFile? = nil, text: String? = nil, image: NSImage? = nil,
                   save: PreviewCustomSavePayload? = nil) {
        scriptActivity = nil
        repeatScript = nil
        toastTask?.cancel()
        copyTask?.cancel()
        toast = nil
        copiedFeedback = false
        self.title = title
        counter = nil
        self.file = file
        customSavePayload = save
        customCopyImage = image
        transientCopy = false
        if case .text(let value) = file { customCopyText = value } else { customCopyText = text }
        let svg = ContentPreviewWindow.isSVGFile(file?.url)
        supportsHTMLRender = ContentPreviewWindow.isHTMLFile(file?.url) || svg
        showingHTMLSource = false
        canCopy = image != nil || customCopyText?.isEmpty == false || svg
            || (file?.url.map(GeneratedFileService.canCopyTextContent(of:)) ?? false)
    }

    func configureTable(csvText: String, csvFileData: Data) {
        configure(title: L10n.text("表格"), text: csvText, save: csvFileData.isEmpty ? nil :
            PreviewCustomSavePayload(suggestedFileName: "table.csv", contentType: .commaSeparatedText,
                                     data: csvFileData, menuTitleKey: "导出 CSV"))
    }

    func showToast(_ message: String, kind: StatusToastKind = .success) {
        toastTask?.cancel()
        toast = StatusToast(message: message, kind: kind)
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(2400))
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    func didCopy() {
        isMenuPresented = false
        showToast(L10n.text("复制成功"))
        copyTask?.cancel()
        copiedFeedback = true
        copyTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { self?.copiedFeedback = false }
        }
    }

    var canCopy = false
    var customCopyText: String?
    var copiedFeedback = false
    var supportsHTMLRender = false
    var showingHTMLSource = false
    var shortcut: (LocalShortcutAction) -> LauncherActionShortcut = { $0.defaultShortcut }
    var appMenuActions: LauncherAppMenuActions?

    let zoom = PreviewZoomState()
    var isAppMenuPresented = false
    var isMenuPresented = false {
        didSet {
            if isMenuPresented != oldValue {
                if isMenuPresented { isAppMenuPresented = false }
                menuChanged?(isMenuPresented)
                actionSearchQuery = ""
                selection = 0
            }
        }
    }
    var selection = 0
    var actionNavigation = MoreActionsNavigation()
    var actionSearchQuery = "" {
        didSet { if actionSearchQuery != oldValue { selection = 0 } }
    }

    var filteredMenuActions: [LocalShortcutAction] {
        guard origin == .launcher else { return menuActions }
        let search = ActionMenuSearch(actionSearchQuery)
        return menuActions.filter { search.matches(label(for: $0), $0.title) }
    }

    func label(for action: LocalShortcutAction) -> String {
        if action == .previewSave, let customSavePayload { return L10n.text(customSavePayload.menuTitleKey) }
        return switch action {
        case .previewSource where showingHTMLSource: NSLocalizedString("切换网页预览", comment: "")
        case .previewCopy where copiedFeedback: NSLocalizedString("已复制", comment: "")
        case .previewZoomReset: NSLocalizedString("重置缩放", comment: "") + " (\(zoom.percentage))"
        default: NSLocalizedString(action.title, comment: "")
        }
    }

    var menuActions: [LocalShortcutAction] {
        var items: [LocalShortcutAction] = []
        if file?.url != nil { items += [.previewSave, .previewOpen] }
        else if customSavePayload != nil { items.append(.previewSave) }
        if canCopy { items.append(.previewCopy) }
        if supportsHTMLRender { items.append(.previewSource) }
        if zoom.isActive { items.append(.previewZoomReset) }
        return items
    }

    func toggleMenu() {
        guard !menuActions.isEmpty else { return }
        isMenuPresented.toggle()
    }

    func handleShortcut(_ event: NSEvent, preview: LauncherActionShortcut, firstResponder: NSResponder?,
                        perform: (LocalShortcutAction) -> Void, close: () -> Void) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .shift, .option])
        if flags.isEmpty && event.keyCode == 53 {
            if event.isARepeat { return true }
            if isAppMenuPresented { isAppMenuPresented = false }
            else if isMenuPresented { isMenuPresented = false }
            else { close() }
            return true
        }
        if isAppMenuPresented { return false }
        if handleMenuKey(event, perform: perform) { return true }
        if scriptActivity != nil, !isMenuPresented, ScriptRunOperation.rerun.shortcut?.matches(event) == true {
            if !event.isARepeat { rerunScript() }
            return true
        }
        if preview.matches(event) || (flags == .command && event.keyCode == 13) {
            if !event.isARepeat && !isMenuPresented { close() }
            return true
        }
        if flags == .command, event.keyCode == 8, !isMenuPresented {
            if let text = firstResponder as? NSTextView,
               text.selectedRange().length > 0 || (text as? ChatSelectableTextView)?.selectedContent.isEmpty == false {
                return false
            }
            if canCopy {
                if !event.isARepeat { perform(.previewCopy) }
                return true
            }
        }
        if let action = self.action(for: event) {
            if !event.isARepeat || action == .previewZoomIn || action == .previewZoomOut {
                perform(action)
            }
            return true
        }
        return false
    }

    func handleMenuKey(_ event: NSEvent, perform: (LocalShortcutAction) -> Void) -> Bool {
        guard isMenuPresented, event.type == .keyDown,
              event.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty else { return false }
        let items = filteredMenuActions
        switch event.keyCode {
        case 53: isMenuPresented = false
        case 125, 126:
            let delta = event.keyCode == 125 ? 1 : -1
            if let next = MenuSelectionNavigation.clampedIndex(current: selection, count: items.count, delta: delta),
               next != selection {
                selection = next
                actionNavigation.revealFromKeyboard(next)
            }
        case 36, 76:
            if !event.isARepeat, items.indices.contains(selection) { perform(items[selection]) }
        default: return false
        }
        return true
    }

    func action(for event: NSEvent) -> LocalShortcutAction? {
        if shortcut(.previewExpand).matches(event) { return .previewExpand }
        var items = menuActions
        if !items.isEmpty, shortcut(.previewMore).matches(event) { return .previewMore }
        if zoom.isActive { items += [.previewZoomIn, .previewZoomOut] }
        return items.first { action in
            let binding = shortcut(action)
            return binding.matches(event) || action.shiftedZoomShortcut(for: binding)?.matches(event) == true
        }
    }
}

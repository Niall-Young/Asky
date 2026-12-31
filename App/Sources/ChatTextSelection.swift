import AppKit
import SwiftUI
import Theme
import ToolService

struct ChatBubbleContextActions {
    let copy: () -> Void
    let copyFullTurn: (() -> Void)?
    let reply: () -> Void
    let share: () -> Void
}

enum ChatTextSelection {
    static func attributes(for scheme: ColorScheme) -> [NSAttributedString.Key: Any] {
        [
            .backgroundColor: NSColor(SolidWindowPalette.actionFill(scheme)),
            .foregroundColor: NSColor(SolidWindowPalette.actionForeground(scheme))
        ]
    }
}

private struct ChatQuoteActionKey: EnvironmentKey {
    static var defaultValue: ((String) -> Void)? { nil }
}
private struct ChatCopyFeedbackActionKey: EnvironmentKey {
    static var defaultValue: (() -> Void)? { nil }
}
private struct ChatBubbleContextActionsKey: EnvironmentKey {
    static var defaultValue: ChatBubbleContextActions? { nil }
}
private struct ChatStreamingCursorKey: EnvironmentKey {
    static let defaultValue = false
}
extension EnvironmentValues {
    @Entry var chatDisclosureAnchor: ChatBubbleAnchorBox?

    var chatStreamingCursor: Bool {
        get { self[ChatStreamingCursorKey.self] }
        set { self[ChatStreamingCursorKey.self] = newValue }
    }
    var chatQuoteAction: ((String) -> Void)? {
        get { self[ChatQuoteActionKey.self] }
        set { self[ChatQuoteActionKey.self] = newValue }
    }
    var chatCopyFeedbackAction: (() -> Void)? {
        get { self[ChatCopyFeedbackActionKey.self] }
        set { self[ChatCopyFeedbackActionKey.self] = newValue }
    }
    var chatBubbleContextActions: ChatBubbleContextActions? {
        get { self[ChatBubbleContextActionsKey.self] }
        set { self[ChatBubbleContextActionsKey.self] = newValue }
    }
}
extension NSAttributedString.Key {
    static let chatSelectionText = NSAttributedString.Key("AskySelectionText")
}

/// Attachment glyphs retain readable source when copied or quoted.
class ChatSelectableTextView: NSTextView {
    var quoteAction: ((String) -> Void)?
    var copyFeedbackAction: (() -> Void)?
    var contextActions: ChatBubbleContextActions?
    weak var selectionGroup: ChatSelectionGroup?
    private var selectionMenu: ChatSelectionMenu?

    #if DEBUG
    // Count just the explicit requests here. AppKit also invalidates when text wraps.
    private(set) var streamingCursorInvalidations = 0
    #endif

    // Keep selection live while wrapping text and paragraph gaps move under a stationary pointer.
    var usesStreamingArrow = false {
        didSet {
            guard usesStreamingArrow != oldValue, let window else { return }
            #if DEBUG
            streamingCursorInvalidations += 1
            #endif
            window.invalidateCursorRects(for: self)
        }
    }

    var selectedContent: String { selectionGroup?.selectedText ?? localSelectedContent }

    // Only the first responder gets AppKit's selected foreground. Other blocks in
    // the same drag need the same ink without changing their cached Markdown.
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting flag: Bool) {
        let previous = selectedRange()
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: flag)
        guard previous != selectedRange() else { return }
        if previous.length > 0, let storage = textStorage, NSMaxRange(previous) <= storage.length {
            layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: previous)
        }
        applySelectionForeground()
    }

    func applySelectionForeground() {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage, NSMaxRange(range) <= storage.length,
              let color = selectedTextAttributes[.foregroundColor] as? NSColor else { return }
        layoutManager?.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
    }

    var localSelectedContent: String {
        guard let storage = textStorage else { return "" }
        let range = selectedRange()
        guard range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= storage.length else { return "" }
        var result = ""
        storage.enumerateAttributes(in: range) { attributes, segment, _ in
            if let source = attributes[.chatSelectionText] as? String { result += source }
            else if attributes[.attachment] == nil { result += (storage.string as NSString).substring(with: segment) }
        }
        return result
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize.width > 0, let container = textContainer, !container.widthTracksTextView,
           container.containerSize.width != newSize.width {
            container.containerSize = NSSize(width: newSize.width, height: .greatestFiniteMagnitude)
        }
    }

    override var firstBaselineOffsetFromTop: CGFloat {
        guard let manager = layoutManager, let container = textContainer else {
            return super.firstBaselineOffsetFromTop
        }
        manager.ensureLayout(for: container)
        guard manager.numberOfGlyphs > 0 else {
            return ceil(NSFont.systemFont(ofSize: 14).ascender)
        }
        let lineRect = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let location = manager.location(forGlyphAt: 0)
        var baseline = lineRect.minY + location.y
        let charIndex = manager.characterIndexForGlyph(at: 0)
        if let storage = textStorage, charIndex < storage.length,
           let attachment = storage.attribute(.attachment, at: charIndex, effectiveRange: nil) as? NSTextAttachment {
            if let cell = attachment.attachmentCell {
                baseline += cell.cellBaselineOffset().y
            } else {
                baseline += attachment.bounds.origin.y
            }
        }
        return textContainerOrigin.y + baseline
    }

    override func copy(_ sender: Any?) {
        if ChatSelectionMenu.copyToClipboard(selectedContent) { copyFeedbackAction?() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard contextActions != nil else { return super.menu(for: event) }
        selectionMenu?.close(clearSelection: false)
        let menu = NSMenu()
        let hasSelection = !selectedContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasSelection {
            let copySelection = NSMenuItem(
                title: NSLocalizedString("复制选中内容", comment: ""),
                action: #selector(copy(_:)),
                keyEquivalent: ""
            )
            copySelection.target = self
            menu.addItem(copySelection)
            if quoteAction != nil {
                let quoteSelection = NSMenuItem(
                    title: NSLocalizedString("添加到对话", comment: ""),
                    action: #selector(performQuoteSelection(_:)),
                    keyEquivalent: ""
                )
                quoteSelection.target = self
                menu.addItem(quoteSelection)
            }
            menu.addItem(.separator())
        }
        let copyItem = NSMenuItem(
            title: NSLocalizedString("复制", comment: ""),
            action: #selector(performBubbleCopy(_:)),
            keyEquivalent: ""
        )
        copyItem.target = self
        menu.addItem(copyItem)
        if contextActions?.copyFullTurn != nil {
            let copyTurn = NSMenuItem(title: NSLocalizedString("复制整轮回复", comment: ""),
                                      action: #selector(performFullTurnCopy(_:)), keyEquivalent: "")
            copyTurn.target = self
            menu.addItem(copyTurn)
        }

        let replyItem = NSMenuItem(
            title: NSLocalizedString("回复消息", comment: ""),
            action: #selector(performBubbleReply(_:)),
            keyEquivalent: ""
        )
        replyItem.target = self
        menu.addItem(replyItem)

        let shareItem = NSMenuItem(
            title: NSLocalizedString("分享回复", comment: ""),
            action: #selector(performBubbleShare(_:)),
            keyEquivalent: ""
        )
        shareItem.target = self
        menu.addItem(shareItem)
        return menu
    }

    @objc private func performQuoteSelection(_ sender: Any?) {
        let content = selectedContent
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        quoteAction?(content)
    }

    @objc private func performBubbleCopy(_ sender: Any?) {
        contextActions?.copy()
    }

    @objc private func performFullTurnCopy(_ sender: Any?) {
        contextActions?.copyFullTurn?()
    }

    @objc private func performBubbleReply(_ sender: Any?) {
        contextActions?.reply()
    }

    @objc private func performBubbleShare(_ sender: Any?) {
        contextActions?.share()
    }

    weak var disclosureAnchor: ChatBubbleAnchorBox? {
        didSet {
            if disclosureAnchor !== oldValue { window?.invalidateCursorRects(for: self) }
        }
    }

    // The SwiftUI mask only hides glyphs. AppKit rebuilds cursor rects for the full
    // paragraph, independently of the action cursor used by cursorUpdate and mouseMoved.
    override func addCursorRect(_ rect: NSRect, cursor: NSCursor) {
        guard let button = disclosureAnchor?.view, let window, button.window === window else {
            super.addCursorRect(rect, cursor: cursor)
            return
        }
        let covered = rect.intersection(convert(button.bounds, from: button))
        guard !covered.isEmpty else {
            super.addCursorRect(rect, cursor: cursor)
            return
        }
        var remainder = rect
        for (edge, distance) in [(CGRectEdge.minYEdge, covered.minY - rect.minY),
                                 (.maxYEdge, rect.maxY - covered.maxY),
                                 (.minXEdge, covered.minX - rect.minX),
                                 (.maxXEdge, rect.maxX - covered.maxX)] where distance > 0 {
            let parts = remainder.divided(atDistance: distance, from: edge)
            super.addCursorRect(parts.slice, cursor: cursor)
            remainder = parts.remainder
        }
        super.addCursorRect(covered, cursor: .arrow)
    }

    override func resetCursorRects() {
        guard usesStreamingArrow else { super.resetCursorRects(); return }
        let rect = bounds.intersection(visibleRect)
        if !rect.isEmpty { addCursorRect(rect, cursor: .arrow) }
    }

    override func cursorUpdate(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        if usesStreamingArrow { NSCursor.arrow.set(); return }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        if usesStreamingArrow { NSCursor.arrow.set(); return }
        super.mouseMoved(with: event)
    }

    override func selectAll(_ sender: Any?) {
        if let selectionGroup { selectionGroup.selectAll(); showSelectionMenu() }
        else { super.selectAll(sender) }
    }

    override func mouseDown(with event: NSEvent) {
        selectionMenu?.close(clearSelection: false)
        if selectionGroup?.trackDrag(from: self, event: event) == true { return }
        selectionGroup?.clear(except: self)
        super.mouseDown(with: event)
        showSelectionMenu()
    }

    override func keyDown(with event: NSEvent) {
        selectionMenu?.close(clearSelection: event.keyCode == 53)
        if event.keyCode == 53 { selectionGroup?.clear(); return }
        if !event.modifierFlags.contains(.command) { selectionGroup?.clear(except: self) }
        super.keyDown(with: event)
        if event.keyCode != 53 { showSelectionMenu() }
    }

    func showSelectionMenu() {
        selectionMenu?.close(clearSelection: false)
        guard quoteAction != nil, !selectedContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let menu = ChatSelectionMenu(textView: self)
        selectionMenu = menu
        menu.show()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { selectionMenu?.close(); selectionMenu = nil }
    }
}

@MainActor
final class ChatSelectionMenu {
    private static weak var active: ChatSelectionMenu?
    static var copyToClipboard: (String) -> Bool = { MessageClipboard.copy($0) }
    let panel = SurfacePanel()
    private weak var textView: ChatSelectableTextView?
    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var activated = false

    init(textView: ChatSelectableTextView) { self.textView = textView }

    func show() {
        guard let textView, let parent = textView.window, let manager = textView.layoutManager,
              let container = textView.textContainer, let screen = parent.screen else { return }
        let range = textView.selectedRange()
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
        rect.origin.x += textView.textContainerOrigin.x
        rect.origin.y += textView.textContainerOrigin.y
        rect = rect.intersection(textView.visibleRect)
        guard !rect.isEmpty else { return }
        if let active = Self.active {
            let sameGroup = textView.selectionGroup != nil && active.textView?.selectionGroup === textView.selectionGroup
            active.close(clearSelection: !sameGroup)
        }
        Self.active = self
        let selection = textView.selectedContent
        let action = textView.quoteAction
        let copyFeedback = textView.copyFeedbackAction
        let content = ChatSelectionActions(copy: { [weak self] in
            guard let self, !self.activated else { return }
            if Self.copyToClipboard(selection) {
                self.activated = true
                self.close()
                copyFeedback?()
            }
        }, quote: { [weak self] in
            guard let self, !self.activated else { return }
            self.activated = true
            self.close()
            action?(selection)
        })
        let size = SurfacePanel.fittingSize(of: content, maxWidth: 320)
        let host = FirstMouseHostingView(rootView: content)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        // Keep system shadow on both Liquid Glass and legacy material so the floating pill separates from chat content.
        panel.hasShadow = true
        panel.setContentSize(size)
        panel.contentView = WindowSurface.glassContentView(host, cornerRadius: size.height / 2)
        if let surface = panel.contentView { WindowSurface.updateCorners(of: surface, radius: size.height / 2, circular: true) }
        panel.invalidateShadow()
        panel.appearance = parent.effectiveAppearance
        let anchor = parent.convertToScreen(textView.convert(rect, to: nil))
        let limits = screen.visibleFrame.intersection(parent.frame).insetBy(dx: 8, dy: 8)
        var y = anchor.maxY + 6
        if y + size.height > limits.maxY { y = anchor.minY - size.height - 6 }
        let x = min(max(anchor.midX - size.width / 2, limits.minX), limits.maxX - size.width)
        panel.setFrameOrigin(NSPoint(x: x, y: max(limits.minY, y)))
        parent.addChildWindow(panel, ordered: .above)
        panel.matchesActiveAppearance = parent.isKeyWindow
        panel.orderFront(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if ScreenshotSelectionOverlaySession.isOverlayVisible { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 { self.close(); return nil }
                // Let the text responder process shortcuts/Shift-arrows before changing its range.
                return event
            }
            if event.window !== self.panel {
                let insideText = event.type != .scrollWheel && event.window === self.textView?.window
                    && self.textView.map { $0.bounds.contains($0.convert(event.locationInWindow, from: nil)) } == true
                let insideSelection = event.type == .rightMouseDown && event.window === self.textView?.window
                    && self.textView?.selectionGroup?.orderedViews.contains {
                        $0.selectedRange().length > 0 && $0.bounds.contains($0.convert(event.locationInWindow, from: nil))
                    } == true
                self.close(clearSelection: !insideText && !insideSelection)
            }
            return event
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
            object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard !ScreenshotSelectionOverlaySession.isOverlayVisible else { return }
                    self?.close()
                }
            }
    }

    func close(clearSelection: Bool = true) {
        if Self.active === self { Self.active = nil }
        if clearSelection, let textView {
            textView.selectionGroup?.clear()
            let location = min(textView.selectedRange().location, (textView.string as NSString).length)
            textView.setSelectedRange(NSRange(location: location, length: 0))
            textView.needsDisplay = true
        }
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver); self.resignObserver = nil }
        panel.remove()
    }
}

private struct ChatSelectionActions: View {
    let copy: () -> Void
    let quote: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            Button(action: copy) {
                Label { Text("复制") } icon: { Image("ChatCopy").resizable().frame(width: 14, height: 14) }
                    .padding(.horizontal, 10).frame(height: 30)
            }
            .buttonStyle(ChatSelectionActionStyle())
            Button(action: quote) {
                Label { Text("添加到对话") } icon: { Image(mingCute: "bubble.left", size: 14) }
                    .padding(.horizontal, 10).frame(height: 30)
            }
            .buttonStyle(ChatSelectionActionStyle())
        }
        .font(.system(size: 13)).foregroundStyle(ThemeColor.kText)
        .padding(4)
        .windowSurfaceBackground(in: Capsule())
        .glassHoverFeedback(in: Capsule(), illumination: false)
    }
}

/// Unified flat capsule hover and subtle press-down scale for selection pill actions.
private struct ChatSelectionActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Capsule())
            .glassHoverFeedback(in: Capsule())
            .buttonPressScale(configuration.isPressed)
    }
}

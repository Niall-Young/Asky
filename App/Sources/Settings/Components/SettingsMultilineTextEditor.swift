import AppKit
import Contracts
import CoreText
import SwiftUI
import Theme

private final class SettingsPromptTextView: NSTextView {
    var focusChanged: (Bool) -> Void = { _ in }
    var placeholder: String = "" { didSet { if oldValue != placeholder { needsDisplay = true } } }
    var placeholderColor: NSColor = .placeholderTextColor { didSet { if oldValue != placeholderColor { needsDisplay = true } } }

    // AppKit can notify the delegate from inside setMarkedText/insertText, and
    // unmarkText alone need not produce a final textDidChange notification.
    private var compositionUnderline: Bool?
    private var updatingComposition = false
    var composing: Bool { updatingComposition || hasMarkedText() }
    var compositionEnded: (() -> Void)?

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard !updatingComposition else {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            return
        }
        if isRichText, compositionUnderline == nil { compositionUnderline = RichTextFormatting.style(in: self).underline }
        updatingComposition = true
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        updatingComposition = false
        if !hasMarkedText() {
            compositionUnderline = nil
            compositionEnded?()
        }
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        guard hasMarkedText(), !updatingComposition else {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }
        let range = replacementRange.location == NSNotFound ? markedRange() : replacementRange
        let before = textStorage?.length ?? 0
        updatingComposition = true
        super.insertText(insertString, replacementRange: replacementRange)
        finishComposition(range, lengthDelta: (textStorage?.length ?? 0) - before)
    }

    override func unmarkText() {
        guard hasMarkedText(), !updatingComposition else {
            super.unmarkText()
            return
        }
        let range = markedRange()
        updatingComposition = true
        super.unmarkText()
        finishComposition(range, lengthDelta: 0)
    }

    private func finishComposition(_ range: NSRange, lengthDelta: Int) {
        guard !hasMarkedText() else {
            updatingComposition = false
            return
        }
        if let underline = compositionUnderline, let storage = textStorage, range.location != NSNotFound {
            let committed = NSRange(location: range.location, length: max(0, range.length + lengthDelta))
            RichTextFormatting.restoreUnderline(underline, in: self, storage: storage, range: committed)
        }
        compositionUnderline = nil
        updatingComposition = false
        compositionEnded?()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { focusChanged(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { focusChanged(false) }
        return accepted
    }

    override func cursorUpdate(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        super.mouseMoved(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty,
              let ctx = NSGraphicsContext.current?.cgContext else { return }
        let padding = textContainer?.lineFragmentPadding ?? 0
        let origin = textContainerOrigin
        let insetWidth = (textContainer?.containerSize.width ?? bounds.width) - padding * 2
        let rect = NSRect(x: origin.x + padding,
                          y: origin.y,
                          width: max(0, insetWidth),
                          height: max(0, bounds.height - origin.y * 2))
        guard rect.width > 0, rect.height > 0 else { return }
        let paragraph = (defaultParagraphStyle?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        let drawFont: CTFont = font ?? NSFont.systemFont(ofSize: 14)
        let ctAttrs: [CFString: Any] = [
            kCTFontAttributeName: drawFont,
            kCTForegroundColorAttributeName: placeholderColor.cgColor,
            kCTParagraphStyleAttributeName: paragraph,
        ]
        guard let attributed = CFAttributedStringCreate(
            kCFAllocatorDefault,
            placeholder as CFString,
            ctAttrs as CFDictionary
        ) else { return }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        let path = CGPath(rect: CGRect(origin: .zero, size: rect.size), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }
}

/// Hosts the expanding prompt editor without scrolling itself; wheel events go to the Settings page.
final class SettingsPassthroughScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }
}

/// Multi-line plain-text editor sharing the Settings translucent input surface.
struct SettingsMultilineTextEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var placeholder: String = ""
    var accessibilityLabel: String
    var accessibilityIdentifier: String = ""
    /// When true the editor keeps its proposed height and scrolls inside instead of expanding.
    var scrollsContent = false
    var usesDesignSystemBody = false
    var launcher = false
    /// Enables attributed editing (bold, italic, underline, strikethrough, links) for snippet content.
    var monospaced = false
    var richText = false
    var styleRuns: Binding<[SnippetTextStyleRun]?>? = nil
    var onStyleStateChange: ((SnippetTextStyle) -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var enabled

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// Shortest editor height; taller content expands the editor instead of scrolling inside it.
    var minHeight: CGFloat = 120
    var verticalInset: CGFloat = 10
    /// Lets insertion actions use the native selection after SwiftUI finishes mounting the view.
    var onAttach: ((NSTextView) -> Void)?

    func makeNSView(context: Context) -> NSScrollView {
        let scroll: NSScrollView = scrollsContent ? NSScrollView() : SettingsPassthroughScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = scrollsContent ? .automatic : .none
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true

        let editor = SettingsPromptTextView()
        let canEdit = enabled
        editor.isRichText = richText
        editor.isEditable = canEdit
        editor.isSelectable = true
        editor.allowsUndo = true
        editor.importsGraphics = false
        editor.drawsBackground = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticDataDetectionEnabled = false
        // TextKit adds line fragment padding inside the container inset.
        let linePadding: CGFloat = 4
        editor.textContainerInset = NSSize(width: SettingsMetrics.inputHorizontalPadding - linePadding, height: verticalInset)
        editor.textContainer?.lineFragmentPadding = linePadding
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        if scrollsContent {
            editor.textContainer?.heightTracksTextView = false
            editor.textContainer?.containerSize = NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude)
        }
        editor.delegate = context.coordinator
        editor.compositionEnded = { [weak coordinator = context.coordinator] in
            coordinator?.syncEditor()
        }
        editor.focusChanged = { [weak coordinator = context.coordinator] focused in
            DispatchQueue.main.async { coordinator?.parent.isFocused = focused }
        }
        editor.setAccessibilityLabel(accessibilityLabel)
        if !accessibilityIdentifier.isEmpty {
            editor.setAccessibilityIdentifier(accessibilityIdentifier)
        }

        scroll.documentView = editor
        if scrollsContent {
            scroll.contentView.postsBoundsChangedNotifications = true
            editor.postsFrameChangedNotifications = true
            scroll.installAskyScrollIndicator(axes: .vertical)
        }
        context.coordinator.editor = editor
        context.coordinator.lastColorScheme = colorScheme
        context.coordinator.lastEditable = canEdit
        context.coordinator.lastPlaceholder = placeholder
        applyStyling(to: editor, replacingText: true, refreshStorageAttributes: true, updateTypography: true, coordinator: context.coordinator)
        if richText {
            DispatchQueue.main.async { [weak coordinator = context.coordinator] in
                coordinator?.notifyStyleState()
            }
        }
        if onAttach != nil {
            DispatchQueue.main.async { [weak coordinator = context.coordinator] in
                guard let coordinator, let editor = coordinator.editor else { return }
                coordinator.parent.onAttach?(editor)
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? SettingsPromptTextView else { return }
        context.coordinator.parent = self
        let canEdit = enabled
        let wasEditable = context.coordinator.lastEditable
        if !canEdit, editor.hasMarkedText() {
            editor.unmarkText()
        }
        editor.isEditable = canEdit
        editor.isSelectable = true
        context.coordinator.lastEditable = canEdit
        if wasEditable != canEdit {
            if canEdit {
                DispatchQueue.main.async { [weak editor] in
                    guard let editor, editor.isEditable, let window = editor.window else { return }
                    if window.firstResponder !== editor {
                        window.makeFirstResponder(editor)
                    }
                }
            } else if editor.window?.firstResponder === editor {
                editor.window?.makeFirstResponder(nil)
            }
        }
        editor.setAccessibilityLabel(accessibilityLabel)
        if !accessibilityIdentifier.isEmpty {
            editor.setAccessibilityIdentifier(accessibilityIdentifier)
        }
        let width = scroll.contentSize.width
        let height = scroll.contentSize.height
        if height > 0 {
            editor.minSize = NSSize(width: 0, height: height)
        }
        if width > 0, abs(editor.frame.width - width) > 0.5 {
            editor.setFrameSize(NSSize(width: width, height: max(height, editor.frame.height)))
        }
        let canStyle = !editor.composing
        let shouldReplace = !editor.composing && editor.string != text
        let schemeChanged = canStyle && context.coordinator.lastColorScheme != colorScheme
        let placeholderChanged = canStyle && context.coordinator.lastPlaceholder != placeholder
        if schemeChanged { context.coordinator.lastColorScheme = colorScheme }
        if placeholderChanged { context.coordinator.lastPlaceholder = placeholder }
        if shouldReplace || schemeChanged || placeholderChanged {
            applyStyling(
                to: editor,
                replacingText: shouldReplace,
                refreshStorageAttributes: shouldReplace || (schemeChanged && !editor.hasMarkedText()),
                updateTypography: shouldReplace || schemeChanged,
                coordinator: context.coordinator
            )
            if richText { context.coordinator.notifyStyleState() }
        }
        if richText, canStyle, !shouldReplace, let storage = editor.textStorage,
           normalizedRuns(styleRuns?.wrappedValue) != context.coordinator.lastStyleRuns {
            let runs = normalizedRuns(styleRuns?.wrappedValue)
            storage.beginEditing()
            let base: [NSAttributedString.Key: Any] = [
                .font: editor.font ?? RichTextFormatting.baseFont,
                .foregroundColor: editor.textColor ?? NSColor(ThemeColor.kText.color(for: colorScheme)),
                .paragraphStyle: editor.defaultParagraphStyle ?? NSMutableParagraphStyle()
            ]
            if storage.length > 0 {
                storage.setAttributes(base, range: NSRange(location: 0, length: storage.length))
            }
            RichTextFormatting.apply(runs: runs, to: storage, scheme: colorScheme)
            storage.endEditing()
            context.coordinator.lastStyleRuns = runs
            let style = RichTextFormatting.style(in: editor)
            editor.typingAttributes = RichTextFormatting.typingAttributes(
                for: style, base: base, scheme: colorScheme
            )
            context.coordinator.notifyStyleState()
        }
        if scrollsContent {
            context.coordinator.fitScrollableHeight(for: editor)
            // Follow only changes of the SwiftUI focus state. Reasserting a stale
            // `isFocused` on every update steals focus back while a click moves to
            // another field.
            let nowFocused = isFocused
            if nowFocused != context.coordinator.wasFocused {
                context.coordinator.wasFocused = nowFocused
                if nowFocused, !editor.hasMarkedText(), editor.window?.firstResponder !== editor {
                    DispatchQueue.main.async { [weak editor] in
                        guard let editor, editor.isEditable, let window = editor.window,
                              window.firstResponder !== editor else { return }
                        window.makeFirstResponder(editor)
                    }
                } else if !nowFocused, editor.window?.firstResponder === editor {
                    DispatchQueue.main.async { [weak editor] in
                        guard let editor, let window = editor.window,
                              window.firstResponder === editor else { return }
                        window.makeFirstResponder(nil)
                    }
                }
            }
        }
    }

    /// Sizes the editor to its full text height so the surrounding Settings page owns scrolling.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard !scrollsContent else { return nil }
        guard let editor = scroll.documentView as? SettingsPromptTextView else { return nil }
        let width = proposal.width ?? scroll.frame.width
        guard width.isFinite, width > 0 else { return nil }
        // SwiftUI can propose several widths before updateNSView applies a new binding.
        // Keep both the measurement text and the proposed geometry off the live editor.
        let inset = editor.textContainerInset
        let measurement = context.coordinator.measurement
        let runs = richText ? normalizedRuns(styleRuns?.wrappedValue) : []
        if editor.composing, let storage = editor.textStorage {
            measurement.storage.setAttributedString(storage)
            measurement.runs = nil
        } else if measurement.storage.string != text || measurement.runs != runs {
            measurement.storage.setAttributedString(NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 14), .paragraphStyle: Self.paragraphStyle
            ]))
            RichTextFormatting.apply(runs: runs, to: measurement.storage, scheme: colorScheme)
            measurement.runs = runs
        }
        let height = measurement.height(width: max(width - inset.width * 2, 1),
                                        padding: editor.textContainer?.lineFragmentPadding ?? 0)
        return CGSize(width: width, height: max(minHeight, ceil(height + inset.height * 2)))
    }

    private static let launcherParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = DSLauncherType.form.lineHeight
        style.maximumLineHeight = DSLauncherType.form.lineHeight
        return style
    }()

    private static let paragraphStyle: NSParagraphStyle = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 6
        return paragraph
    }()

    @MainActor fileprivate final class Measurement {
        let storage = NSTextStorage()
        private let layout = NSLayoutManager()
        private let container = NSTextContainer(size: NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude))
        var runs: [SnippetTextStyleRun]?

        init() {
            storage.addLayoutManager(layout)
            layout.addTextContainer(container)
        }

        func height(width: CGFloat, padding: CGFloat) -> CGFloat {
            if container.lineFragmentPadding != padding { container.lineFragmentPadding = padding }
            if container.containerSize.width != width { container.containerSize.width = width }
            layout.ensureLayout(for: container)
            return layout.usedRect(for: container).height
        }
    }

    private func normalizedRuns(_ runs: [SnippetTextStyleRun]?) -> [SnippetTextStyleRun] {
        guard let runs else { return [] }
        return runs.filter { !$0.style.isEmpty && $0.length > 0 }
    }

    private func applyStyling(
        to editor: SettingsPromptTextView,
        replacingText: Bool,
        refreshStorageAttributes: Bool,
        updateTypography: Bool,
        coordinator: Coordinator
    ) {
        let size = launcher ? DSLauncherType.form.size : (monospaced ? 13 : 14)
        let font = usesDesignSystemBody ? DSTypography.Token.body.font :
            monospaced ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) : NSFont.systemFont(ofSize: size)
        let color = NSColor(ThemeColor.kText.color(for: colorScheme))
        let paragraph = launcher ? Self.launcherParagraph : usesDesignSystemBody ? DSTypography.bodyParagraph : Self.paragraphStyle
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
        if updateTypography {
            editor.font = font
            editor.textColor = color
            editor.insertionPointColor = color
            editor.defaultParagraphStyle = paragraph
            editor.placeholderColor = usesDesignSystemBody ? NSColor(DSColor.Text.placeholder)
                : NSColor(ThemeColor.kTextSubtlest.color(for: colorScheme))
            if !richText {
                editor.typingAttributes = attributes
            }
        }
        if editor.placeholder != placeholder {
            editor.placeholder = placeholder
            editor.setAccessibilityPlaceholderValue(placeholder.isEmpty ? nil : placeholder)
        }

        if richText {
            let preservedRuns = replacingText
                ? normalizedRuns(styleRuns?.wrappedValue)
                : (editor.textStorage.map { RichTextFormatting.runs(in: $0) } ?? [])
            if replacingText {
                editor.string = text
            }
            if refreshStorageAttributes, let storage = editor.textStorage {
                let fullRange = NSRange(location: 0, length: storage.length)
                storage.beginEditing()
                if storage.length > 0 {
                    storage.setAttributes(attributes, range: fullRange)
                    RichTextFormatting.apply(runs: preservedRuns, to: storage, scheme: colorScheme)
                }
                storage.endEditing()
            }
            coordinator.lastStyleRuns = preservedRuns
            if updateTypography {
                let currentStyle = RichTextFormatting.style(from: editor.typingAttributes.isEmpty ? attributes : editor.typingAttributes)
                editor.typingAttributes = RichTextFormatting.typingAttributes(
                    for: currentStyle,
                    base: attributes,
                    scheme: colorScheme
                )
            }
            return
        }

        if updateTypography {
            editor.typingAttributes = attributes
        }
        if replacingText {
            editor.string = text
        }
        if refreshStorageAttributes, let storage = editor.textStorage, storage.length > 0 {
            let fullRange = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.addAttributes(attributes, range: fullRange)
            storage.endEditing()
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SettingsMultilineTextEditor
        weak var editor: NSTextView?
        var lastColorScheme: ColorScheme?
        var lastEditable: Bool?
        var lastPlaceholder: String?
        var lastStyleRuns: [SnippetTextStyleRun] = []
        var wasFocused = false
        fileprivate lazy var measurement = Measurement()
        init(_ parent: SettingsMultilineTextEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            syncEditor()
        }

        func syncEditor() {
            guard let editor else { return }
            if parent.scrollsContent { fitScrollableHeight(for: editor) }
            DispatchQueue.main.async { [weak editor] in
                guard let editor else { return }
                editor.scrollRangeToVisible(editor.selectedRange())
            }
            guard !isComposing else { return }
            if parent.text != editor.string { parent.text = editor.string }
            if parent.richText {
                let runs = editor.textStorage.map { RichTextFormatting.runs(in: $0) } ?? []
                if runs != lastStyleRuns {
                    lastStyleRuns = runs
                    parent.styleRuns?.wrappedValue = runs.isEmpty ? nil : runs
                }
                notifyStyleState()
            }
        }

        private var isComposing: Bool {
            (editor as? SettingsPromptTextView)?.composing ?? (editor?.hasMarkedText() == true)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            notifyStyleState()
        }

        func notifyStyleState() {
            guard parent.richText, !isComposing, let editor else { return }
            parent.onStyleStateChange?(RichTextFormatting.style(in: editor))
        }

        func fitScrollableHeight(for editor: NSTextView) {
            guard parent.scrollsContent,
                  let container = editor.textContainer,
                  let layout = editor.layoutManager else { return }
            layout.ensureLayout(for: container)
            let natural = ceil(layout.usedRect(for: container).height + editor.textContainerInset.height * 2)
            let viewport = editor.enclosingScrollView?.contentSize.height ?? 0
            let height = max(viewport, natural)
            if abs(editor.frame.height - height) > 0.5 {
                editor.setFrameSize(NSSize(width: max(editor.frame.width, 1), height: height))
            }
        }
    }
}

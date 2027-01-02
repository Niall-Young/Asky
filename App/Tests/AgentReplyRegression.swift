import AppKit
import Router
import ScreenshotCore
import WebKit
import UserNotifications
import AVFoundation
import AgentHost
import LocalStore
import SwiftUI
import Contracts
import Theme
import ToolService

private extension NSCursor {
    @MainActor static var replyWrites: [NSCursor] = []
    // AppKit can skip redundant writes when the current cursor already matches.
    @objc dynamic static func initialReplyCursor() -> NSCursor { .crosshair }
    @MainActor @objc dynamic func recordReplyCursor() { NSCursor.replyWrites.append(self) }
}

@main
@MainActor
enum AgentReplyRegression {
    static func composerTagHeightRegression(app: AppModel, capturePrefix: String?) async throws {
        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApp.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(400))

        guard let editor = window.firstResponder as? NSTextView,
              let scroll = editor.enclosingScrollView,
              let layout = editor.layoutManager,
              let container = editor.textContainer else {
            preconditionFailure("Expected focused ComposerTextView with scroll view")
        }

        func capture(_ suffix: String) throws {
            guard let capturePrefix, let view = window.contentView else { return }
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try png.write(to: URL(filePath: "\(capturePrefix)-\(suffix).png"))
                }
            }
        }

        func waitLayout() async throws {
            try await Task.sleep(for: .milliseconds(150))
            layout.ensureLayout(for: container)
        }

        // 1. Empty composer height
        try await waitLayout()
        let emptyScrollHeight = scroll.frame.height
        try capture("empty")

        // 2. Adding a quote card keeps the text editor scroll height unchanged
        model.addQuote("引用一段内容", sourceMessageID: "src-1")
        try await waitLayout()
        let tagOnlyHeight = scroll.frame.height
        try capture("tag-only")
        precondition(abs(tagOnlyHeight - emptyScrollHeight) < 0.5,
                     "Adding a quote card changed editor height: empty=\(emptyScrollHeight), quoteCard=\(tagOnlyHeight)")

        // 3. Single-line plain text vs single-line text + quote card must keep identical height & text baseline
        editor.selectAll(nil)
        editor.insertText("你好世界 ", replacementRange: editor.selectedRange())
        try await waitLayout()
        let plainTextHeight = scroll.frame.height
        let plainBaseline = layout.location(forGlyphAt: 0).y
        try capture("plain-text")
        precondition(abs(plainTextHeight - emptyScrollHeight) < 0.5,
                     "Single-line plain text changed height: empty=\(emptyScrollHeight), plain=\(plainTextHeight)")

        model.addQuote("测试引用", sourceMessageID: "src-2")
        try await waitLayout()
        let textWithTagHeight = scroll.frame.height
        let textWithTagBaseline = layout.location(forGlyphAt: 0).y
        try capture("text-and-tag")
        precondition(abs(textWithTagHeight - plainTextHeight) < 0.5,
                     "Adding quote card to single-line text changed editor height: plain=\(plainTextHeight), withQuote=\(textWithTagHeight)")
        precondition(abs(textWithTagBaseline - plainBaseline) < 0.5,
                     "Adding quote card shifted text baseline: plain=\(plainBaseline), withQuote=\(textWithTagBaseline)")

        // 4. Multi-line plain text vs multi-line with quote card must keep identical editor height
        editor.selectAll(nil)
        editor.insertText("第一行内容\n第二行内容 ", replacementRange: editor.selectedRange())
        try await waitLayout()
        let twoLinePlainHeight = scroll.frame.height

        model.addQuote("第二行标签", sourceMessageID: "src-3")
        try await waitLayout()
        let twoLineTagHeight = scroll.frame.height
        precondition(abs(twoLineTagHeight - twoLinePlainHeight) < 0.5,
                     "Adding quote card on 2nd line changed editor height: plain2=\(twoLinePlainHeight), quote2=\(twoLineTagHeight)")

        print("Composer tag height regression passed: empty=\(emptyScrollHeight), tagOnly=\(tagOnlyHeight), plain=\(plainTextHeight), text+tag=\(textWithTagHeight), baseline=\(plainBaseline)->\(textWithTagBaseline), twoLine=\(twoLinePlainHeight)->\(twoLineTagHeight)")
    }

    static func composerFocusRegression(app: AppModel) async throws {
        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApp.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))

        guard let editor = window.firstResponder as? NSTextView else {
            preconditionFailure("Expected ComposerTextView to be focused on initial show()")
        }

        // Unfocusing manually must stay unfocused until an explicit focus trigger.
        window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(150))
        precondition(window.firstResponder !== editor, "ComposerTextView must stay unfocused after explicit resign")

        // Closing and reopening the window must directly focus the composer again.
        window.close()
        try await Task.sleep(for: .milliseconds(150))
        controller.show()
        try await Task.sleep(for: .milliseconds(300))
        precondition(window.firstResponder === editor, "Expected ComposerTextView to be focused after close + show()")

        // Unfocusing while visible and calling show() again must directly focus the composer.
        window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(150))
        precondition(window.firstResponder !== editor, "ComposerTextView must stay unfocused before re-show")
        controller.show()
        try await Task.sleep(for: .milliseconds(200))
        precondition(window.firstResponder === editor, "Expected ComposerTextView to be focused on show() while visible")

        // Adding a quote after unfocusing must re-focus the composer without pendingResign race.
        window.makeFirstResponder(nil)
        model.addQuote("引用测试文本", sourceMessageID: "focus-src-1")
        try await Task.sleep(for: .milliseconds(150))
        precondition(window.firstResponder === editor, "Expected ComposerTextView to be focused after addQuote()")

        // Seed a scrollable conversation to verify adaptive single/multi-line layout + scroll-collapse + focus-expand:
        // quotes and newlines expand the composer; scrolling collapses single-line and multi-line drafts
        // into the compact bar without stealing focus; scrolling back to bottom stays collapsed;
        // focusing expands back to the exact adaptive layout.
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Composer adaptive scroll-collapse regression")
        for i in 1...16 {
            _ = try store.append(conversationID: cid, role: "user", text: "第 \(i) 条提问，用于测试输入框自适应单多行、滚动收起与聚焦展开。")
            _ = try store.append(conversationID: cid, role: "assistant", text: "第 \(i) 条回复内容，长度足够撑满多行以便产生可滚动对话区域，验证滚动收起与聚焦展开行为稳定。")
        }
        await model.open(cid)
        try await Task.sleep(for: .milliseconds(500))

        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let editorScroll = editor.enclosingScrollView!
        func composerEditorFrame() -> NSRect {
            window.contentView!.convert(editorScroll.bounds, from: editorScroll)
        }
        func composerEditorBottomY() -> CGFloat { composerEditorFrame().minY }
        func composerEditorMinX() -> CGFloat { composerEditorFrame().minX }
        let transcriptScroll = descendants(window.contentView!).compactMap { $0 as? NSScrollView }.first { $0.contentSize.height > 200 }!
        let maxY = max(0, (transcriptScroll.documentView?.bounds.height ?? 0) - transcriptScroll.contentView.bounds.height)
        precondition(maxY > 40, "Expected scrollable transcript for composer regression: maxY=\(maxY)")

        let expectedExpandedY = AgentLayout.composerBottomPadding + AgentLayout.multilineComposerEditorBottomPadding
        let expectedSingleLineY = AgentLayout.composerBottomPadding + AgentLayout.composerToolbarInset
        let expectedFullSingleLineMinX = AgentLayout.composerEdgeInset + AgentLayout.composerToolbarInset + AgentLayout.composerButtonSize

        // With the quote still attached, the composer stays in expanded layout.
        let quoteExpandedY = composerEditorBottomY()
        precondition(abs(quoteExpandedY - expectedExpandedY) < 1.5,
                     "Expected quote-expanded composer editor bottomY ~\(expectedExpandedY), got \(quoteExpandedY)")

        // Removing the quote returns the empty composer to the full-width single-line bar.
        model.quotes.removeAll()
        try await Task.sleep(for: .milliseconds(550))
        let singleLineY = composerEditorBottomY()
        let singleLineMinX = composerEditorMinX()
        precondition(abs(singleLineY - expectedSingleLineY) < 1.5,
                     "Expected single-line composer editor bottomY ~\(expectedSingleLineY), got \(singleLineY)")
        precondition(abs(singleLineMinX - expectedFullSingleLineMinX) < 2.0,
                     "Expected full-width single-line editor minX ~\(expectedFullSingleLineMinX), got \(singleLineMinX)")

        // Scrolling while unfocused must keep the single-line composer at full width and unfocused.
        window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(150))
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: transcriptScroll)
        transcriptScroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, maxY - 120)))
        transcriptScroll.reflectScrolledClipView(transcriptScroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: transcriptScroll)
        try await Task.sleep(for: .milliseconds(450))
        let collapsedMinX = composerEditorMinX()
        let collapsedY = composerEditorBottomY()
        precondition(abs(collapsedY - expectedSingleLineY) < 1.5,
                     "Expected collapsed composer editor bottomY ~\(expectedSingleLineY), got \(collapsedY)")
        precondition(abs(collapsedMinX - expectedFullSingleLineMinX) < 2.0,
                     "Expected scroll-collapsed composer to keep full width (minX ~\(expectedFullSingleLineMinX)), got \(collapsedMinX)")
        precondition(window.firstResponder !== editor, "Scrolling transcript must not steal focus back to ComposerTextView")

        // Focusing and entering a multi-line draft expands the composer vertically; scrolling collapses it
        // back to the full-width single-line bar; scrolling back to bottom while unfocused keeps it collapsed;
        // focusing expands it straight back to the multi-line layout; clearing restores single-line.
        window.makeFirstResponder(editor)
        editor.insertText("第一行内容\n第二行内容", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(450))
        let multilineY = composerEditorBottomY()
        precondition(abs(multilineY - expectedExpandedY) < 1.5,
                     "Expected multiline composer editor bottomY ~\(expectedExpandedY), got \(multilineY)")

        window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(150))
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: transcriptScroll)
        transcriptScroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, maxY - 120)))
        transcriptScroll.reflectScrolledClipView(transcriptScroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: transcriptScroll)
        try await Task.sleep(for: .milliseconds(450))
        let multilineCollapsedY = composerEditorBottomY()
        let multilineCollapsedMinX = composerEditorMinX()
        precondition(abs(multilineCollapsedY - expectedSingleLineY) < 1.5,
                     "Expected scroll-collapsed multiline composer bottomY ~\(expectedSingleLineY), got \(multilineCollapsedY)")
        precondition(abs(multilineCollapsedMinX - expectedFullSingleLineMinX) < 2.0,
                     "Expected scroll-collapsed multiline composer to keep full width (minX ~\(expectedFullSingleLineMinX)), got \(multilineCollapsedMinX)")

        // Scrolling back to the bottom while unfocused must keep the multi-line composer collapsed.
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: transcriptScroll)
        transcriptScroll.contentView.scroll(to: NSPoint(x: 0, y: maxY))
        transcriptScroll.reflectScrolledClipView(transcriptScroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: transcriptScroll)
        try await Task.sleep(for: .milliseconds(450))
        let bottomUnfocusedY = composerEditorBottomY()
        precondition(abs(bottomUnfocusedY - expectedSingleLineY) < 1.5,
                     "Expected unfocused multiline composer to stay collapsed at bottom (bottomY ~\(expectedSingleLineY)), got \(bottomUnfocusedY)")
        precondition(window.firstResponder !== editor, "Returning to bottom must not steal focus back to ComposerTextView")

        window.makeFirstResponder(editor)
        try await Task.sleep(for: .milliseconds(450))
        let multilineRefocusedY = composerEditorBottomY()
        precondition(abs(multilineRefocusedY - expectedExpandedY) < 1.5,
                     "Expected refocused multiline composer to restore expanded bottomY ~\(expectedExpandedY), got \(multilineRefocusedY)")

        editor.selectAll(nil)
        editor.delete(nil)
        try await Task.sleep(for: .milliseconds(450))
        let clearedY = composerEditorBottomY()
        let clearedMinX = composerEditorMinX()
        precondition(abs(clearedY - expectedSingleLineY) < 1.5,
                     "Expected cleared composer editor bottomY ~\(expectedSingleLineY), got \(clearedY)")
        precondition(abs(clearedMinX - expectedFullSingleLineMinX) < 2.0,
                     "Expected cleared composer editor minX ~\(expectedFullSingleLineMinX), got \(clearedMinX)")

        print("Composer focus regression passed: initial show, close+reopen, visible re-show, quote focus, quoteExpanded=\(quoteExpandedY), singleLine=(\(singleLineMinX),\(singleLineY)), scrolledSingle=(\(collapsedMinX),\(collapsedY)), multiline=\(multilineY)->collapsed(\(multilineCollapsedMinX),\(multilineCollapsedY))->bottomUnfocused(\(bottomUnfocusedY))->refocused(\(multilineRefocusedY)), cleared=(\(clearedMinX),\(clearedY))")
    }

    static func composerListEditingRegression(app: AppModel, capturePrefix: String? = nil) async throws {
        // 1. Pure list parser & editor unit checks.
        precondition(ComposerListEditing.parseLines(in: "---\n**bold**\n1.5\n15【标题】").isEmpty,
                     "Non-list syntax must not parse as list items")
        precondition(ComposerListEditing.parseLines(in: "```markdown\n- code\n1. code\n```").isEmpty,
                     "Lines inside fenced code blocks must not parse as list items")

        // 1b. Pure link parser unit checks (bare URLs, Markdown links, CJK/punctuation, code exclusions, lists).
        let weiboURL = "https://weibo.com/2639597515/RuOJKeAhf"
        let bareOnly = ComposerLinkParsing.parseLinks(in: weiboURL)
        precondition(bareOnly == [ComposerLinkMatch(range: NSRange(location: 0, length: (weiboURL as NSString).length), kind: .bareURL)],
                     "Bare URL should parse cleanly: \(bareOnly)")

        let cjkAdjacent = "看\(weiboURL)真不错"
        let cjkMatches = ComposerLinkParsing.parseLinks(in: cjkAdjacent)
        precondition(cjkMatches.count == 1 && (cjkAdjacent as NSString).substring(with: cjkMatches[0].range) == weiboURL,
                     "Bare URL adjacent to CJK must not swallow Chinese text: \(cjkMatches)")

        let balancedParen = "(https://en.wikipedia.org/wiki/Swift_(programming_language))."
        let parenMatches = ComposerLinkParsing.parseLinks(in: balancedParen)
        precondition(parenMatches.count == 1
                     && (balancedParen as NSString).substring(with: parenMatches[0].range) == "https://en.wikipedia.org/wiki/Swift_(programming_language)",
                     "Balanced URL parens must stay intact while trailing punctuation and unmatched ')' are stripped: \(parenMatches)")

        let trailingPunct = "Visit https://example.com/path?a=1&b=2! Next, https://example.org/x; done."
        let punctMatches = ComposerLinkParsing.parseLinks(in: trailingPunct)
        precondition(punctMatches.count == 2
                     && (trailingPunct as NSString).substring(with: punctMatches[0].range) == "https://example.com/path?a=1&b=2"
                     && (trailingPunct as NSString).substring(with: punctMatches[1].range) == "https://example.org/x",
                     "Trailing punctuation must be stripped from bare URLs: \(punctMatches)")

        precondition(ComposerLinkParsing.parseLinks(in: "https:// http://. foohttps://example.com ![img](https://example.com/a.png)").isEmpty,
                     "Invalid URLs, embedded identifiers, and Markdown images must not parse as links")

        let mdLink = "[微博](\(weiboURL)) 和 [Swift](https://en.wikipedia.org/wiki/Swift_(programming_language))"
        let mdMatches = ComposerLinkParsing.parseLinks(in: mdLink)
        precondition(mdMatches.count == 2, "Expected 2 Markdown link matches, got \(mdMatches)")
        if case .markdown(let labelRange, let urlRange) = mdMatches[0].kind {
            precondition((mdLink as NSString).substring(with: labelRange) == "微博"
                         && (mdLink as NSString).substring(with: urlRange) == weiboURL,
                         "Unexpected first Markdown link subranges")
        } else {
            preconditionFailure("Expected Markdown link kind for first match")
        }
        if case .markdown(let labelRange, let urlRange) = mdMatches[1].kind {
            precondition((mdLink as NSString).substring(with: labelRange) == "Swift"
                         && (mdLink as NSString).substring(with: urlRange) == "https://en.wikipedia.org/wiki/Swift_(programming_language)",
                         "Unexpected second Markdown link subranges")
        } else {
            preconditionFailure("Expected Markdown link kind for second match")
        }

        let codeExcluded = """
        ```
        - fenced
        https://fenced.example
        [fenced](https://fenced.example)
        ```
        ~~~
        - tilde
        https://tilde.example
        ~~~
        `https://inline.example` ``[inline](https://inline.example)`` https://visible.example
        """
        let codeMatches = ComposerLinkParsing.parseLinks(in: codeExcluded)
        precondition(codeMatches.count == 1
                     && (codeExcluded as NSString).substring(with: codeMatches[0].range) == "https://visible.example",
                     "Fenced and inline code must be excluded from link parsing: \(codeMatches)")

        let unclosedFence = "```\n- item\nhttps://unclosed.example"
        precondition(ComposerListEditing.parseLines(in: unclosedFence).isEmpty
                     && ComposerLinkParsing.parseLinks(in: unclosedFence).isEmpty,
                     "Unclosed code fences must suppress list and link styling")

        let listWithLinks = "- https://example.com\n- [说明](https://example.org)\n- [ ] https://task.example"
        let listWithLinksMatches = ComposerLinkParsing.parseLinks(in: listWithLinks)
        precondition(listWithLinksMatches.count == 3,
                     "Links on unordered and task list lines must all parse cleanly: \(listWithLinksMatches)")

        // Unordered list continuation, mid-line split, nested outdent, and top-level exit.
        let ulContinue = ComposerListEditing.handleNewline(in: "- 第一项", selectedRange: NSRange(location: 5, length: 0))!
        let ulAfterContinue = ("- 第一项" as NSString).replacingCharacters(in: ulContinue.replaceRange, with: ulContinue.replacement)
        precondition(ulAfterContinue == "- 第一项\n- " && ulContinue.selectedRange == NSRange(location: 8, length: 0),
                     "Unexpected unordered continuation: \(ulAfterContinue.debugDescription)")

        let ulSplit = ComposerListEditing.handleNewline(in: "- 😆 苹果香蕉", selectedRange: NSRange(location: 7, length: 0))!
        let ulAfterSplit = ("- 😆 苹果香蕉" as NSString).replacingCharacters(in: ulSplit.replaceRange, with: ulSplit.replacement)
        precondition(ulAfterSplit == "- 😆 苹果\n- 香蕉" && ulSplit.selectedRange == NSRange(location: 10, length: 0),
                     "Emoji UTF-16 mid-line split failed: \(ulAfterSplit.debugDescription)")

        let nestedEmpty = "- 父项\n  - "
        let nestedOutdent = ComposerListEditing.handleNewline(in: nestedEmpty, selectedRange: NSRange(location: (nestedEmpty as NSString).length, length: 0))!
        let afterNestedOutdent = (nestedEmpty as NSString).replacingCharacters(in: nestedOutdent.replaceRange, with: nestedOutdent.replacement)
        precondition(afterNestedOutdent == "- 父项\n- ", "Empty nested item must outdent: \(afterNestedOutdent.debugDescription)")

        let topEmptyExit = ComposerListEditing.handleNewline(in: afterNestedOutdent, selectedRange: nestedOutdent.selectedRange)!
        let afterTopExit = (afterNestedOutdent as NSString).replacingCharacters(in: topEmptyExit.replaceRange, with: topEmptyExit.replacement)
        precondition(afterTopExit == "- 父项\n", "Empty top-level item must exit list: \(afterTopExit.debugDescription)")

        // Task list continuation.
        let taskContinue = ComposerListEditing.handleNewline(in: "- [x] 已完成", selectedRange: NSRange(location: 9, length: 0))!
        let afterTaskContinue = ("- [x] 已完成" as NSString).replacingCharacters(in: taskContinue.replaceRange, with: taskContinue.replacement)
        precondition(afterTaskContinue == "- [x] 已完成\n- [ ] ", "Task list must continue unchecked: \(afterTaskContinue.debugDescription)")

        // Ordered list mid-insertion + sibling renumbering (skipping nested children).
        let orderedDoc = "1. A\n  - child\n2. B\n3. C"
        let olInsert = ComposerListEditing.handleNewline(in: orderedDoc, selectedRange: NSRange(location: 4, length: 0))!
        let afterOlInsert = (orderedDoc as NSString).replacingCharacters(in: olInsert.replaceRange, with: olInsert.replacement)
        precondition(afterOlInsert == "1. A\n2. \n  - child\n3. B\n4. C" && olInsert.selectedRange == NSRange(location: 8, length: 0),
                     "Ordered insertion renumbering failed: \(afterOlInsert.debugDescription)")

        // Tab indent & Shift+Tab outdent on ordered list with sibling renumbering.
        let olForTab = "1. A\n2. B\n3. C"
        let tabIndent = ComposerListEditing.handleTab(in: olForTab, selectedRange: NSRange(location: 9, length: 0), shift: false)!
        let afterTabIndent = (olForTab as NSString).replacingCharacters(in: tabIndent.replaceRange, with: tabIndent.replacement)
        precondition(afterTabIndent == "1. A\n  1. B\n2. C", "Ordered Tab indent failed: \(afterTabIndent.debugDescription)")

        let tabOutdent = ComposerListEditing.handleTab(in: afterTabIndent, selectedRange: tabIndent.selectedRange, shift: true)!
        let afterTabOutdent = (afterTabIndent as NSString).replacingCharacters(in: tabOutdent.replaceRange, with: tabOutdent.replacement)
        precondition(afterTabOutdent == "1. A\n2. B\n3. C", "Ordered Shift+Tab outdent failed: \(afterTabOutdent.debugDescription)")

        // Backspace right after marker removes marker or outdents nested item.
        let bsNested = ComposerListEditing.handleBackspace(in: "  - 子项", selectedRange: NSRange(location: 4, length: 0))!
        let afterBsNested = ("  - 子项" as NSString).replacingCharacters(in: bsNested.replaceRange, with: bsNested.replacement)
        precondition(afterBsNested == "- 子项" && bsNested.selectedRange == NSRange(location: 2, length: 0),
                     "Nested Backspace outdent failed: \(afterBsNested.debugDescription)")

        let bsTop = ComposerListEditing.handleBackspace(in: afterBsNested, selectedRange: bsNested.selectedRange)!
        let afterBsTop = (afterBsNested as NSString).replacingCharacters(in: bsTop.replaceRange, with: bsTop.replacement)
        precondition(afterBsTop == "子项" && bsTop.selectedRange == NSRange(location: 0, length: 0),
                     "Top-level Backspace marker removal failed: \(afterBsTop.debugDescription)")

        // 2. Live ComposerTextView event + attribute verification inside AgentWindow.
        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApp.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))

        guard let editor = window.firstResponder as? NSTextView,
              let storage = editor.textStorage else {
            preconditionFailure("Expected focused ComposerTextView")
        }

        func sendKey(_ chars: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: chars,
                charactersIgnoringModifiers: chars,
                isARepeat: false,
                keyCode: keyCode
            )!
            window.sendEvent(event)
        }

        editor.insertText("- 第一项", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(80))
        let paraStyle = storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        precondition((paraStyle?.headIndent ?? 0) > 4,
                     "Expected hanging indent on composer unordered list line, got \(paraStyle?.headIndent ?? 0)")

        // Shift+Enter continues unordered list.
        sendKey("\r", keyCode: 36, modifiers: [.shift])
        precondition(model.draft == "- 第一项\n- ", "Shift+Enter must continue unordered list, got \(model.draft.debugDescription)")

        editor.insertText("第二项", replacementRange: editor.selectedRange())
        // Tab indents nested item; Shift+Tab restores it.
        sendKey("\t", keyCode: 48)
        precondition(model.draft == "- 第一项\n  - 第二项", "Tab must indent list item, got \(model.draft.debugDescription)")
        sendKey("\u{19}", keyCode: 48, modifiers: [.shift])
        precondition(model.draft == "- 第一项\n- 第二项", "Shift+Tab must outdent list item, got \(model.draft.debugDescription)")

        // Shift+Enter twice exits the list.
        sendKey("\r", keyCode: 36, modifiers: [.shift])
        precondition(model.draft == "- 第一项\n- 第二项\n- ", "Shift+Enter must append third bullet, got \(model.draft.debugDescription)")
        sendKey("\r", keyCode: 36, modifiers: [.shift])
        precondition(model.draft == "- 第一项\n- 第二项\n", "Second Shift+Enter on empty bullet must exit list, got \(model.draft.debugDescription)")

        // Ordered list live typing + Shift+Enter + Backspace cleanup.
        editor.selectAll(nil)
        editor.insertText("1. 第一步", replacementRange: editor.selectedRange())
        sendKey("\r", keyCode: 36, modifiers: [.shift])
        precondition(model.draft == "1. 第一步\n2. ", "Shift+Enter must increment ordered list, got \(model.draft.debugDescription)")
        editor.insertText("第二步", replacementRange: editor.selectedRange())
        sendKey("\r", keyCode: 36, modifiers: [.shift])
        precondition(model.draft == "1. 第一步\n2. 第二步\n3. ", "Shift+Enter must increment to 3., got \(model.draft.debugDescription)")
        sendKey("\u{7f}", keyCode: 51)
        precondition(model.draft == "1. 第一步\n2. 第二步\n", "Backspace right after empty ordered marker must remove marker, got \(model.draft.debugDescription)")

        // 3. Unordered bullet rendering, nesting levels, task/ordered preservation, and bitmap drawing verification.
        window.appearance = NSAppearance(named: .aqua)
        try await Task.sleep(for: .milliseconds(250))

        func setEditorText(_ text: String) {
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
        }

        setEditorText("- 一级\n  * 二级\n    + 三级\n- [ ] 任务\n1. 有序")
        try await Task.sleep(for: .milliseconds(120))
        precondition(model.draft == "- 一级\n  * 二级\n    + 三级\n- [ ] 任务\n1. 有序",
                     "Underlying draft must remain canonical Markdown without attachment placeholders: \(model.draft.debugDescription)")
        precondition(!editor.string.contains("\u{FFFC}"), "Composer textStorage must never contain attachment placeholders")

        let bulletNS = storage.string as NSString
        let level1Loc = bulletNS.range(of: "- 一级").location
        let level2Loc = bulletNS.range(of: "* 二级").location
        let level3Loc = bulletNS.range(of: "+ 三级").location
        let taskLoc = bulletNS.range(of: "- [ ] 任务").location
        let orderedLoc = bulletNS.range(of: "1. 有序").location

        precondition((storage.attribute(ComposerTextAttributes.unorderedBullet, at: level1Loc, effectiveRange: nil) as? ChatListBullet) == .disc,
                     "Top-level unordered marker must render as .disc bullet")
        precondition((storage.attribute(.foregroundColor, at: level1Loc, effectiveRange: nil) as? NSColor) == .clear,
                     "Top-level unordered marker glyph must be transparent while bullet draws")
        precondition((storage.attribute(ComposerTextAttributes.unorderedBullet, at: level2Loc, effectiveRange: nil) as? ChatListBullet) == .circle,
                     "Second-level unordered marker must render as .circle bullet")
        precondition((storage.attribute(ComposerTextAttributes.unorderedBullet, at: level3Loc, effectiveRange: nil) as? ChatListBullet) == .square,
                     "Third-level unordered marker must render as .square bullet")
        precondition(storage.attribute(ComposerTextAttributes.unorderedBullet, at: taskLoc, effectiveRange: nil) == nil,
                     "Task list marker must not be replaced with an unordered bullet")
        precondition(storage.attribute(ComposerTextAttributes.unorderedBullet, at: orderedLoc, effectiveRange: nil) == nil,
                     "Ordered list marker must not be replaced with an unordered bullet")

        // Verify Tab / Shift+Tab updates bullet level dynamically.
        editor.setSelectedRange(NSRange(location: level1Loc + 2, length: 0))
        sendKey("\t", keyCode: 48)
        try await Task.sleep(for: .milliseconds(60))
        let indentedLoc = (storage.string as NSString).range(of: "- 一级").location
        precondition((storage.attribute(ComposerTextAttributes.unorderedBullet, at: indentedLoc, effectiveRange: nil) as? ChatListBullet) == .circle,
                     "Tab indenting top-level item must upgrade bullet to .circle")
        sendKey("\u{19}", keyCode: 48, modifiers: [.shift])
        try await Task.sleep(for: .milliseconds(60))
        let outdentedLoc = (storage.string as NSString).range(of: "- 一级").location
        precondition((storage.attribute(ComposerTextAttributes.unorderedBullet, at: outdentedLoc, effectiveRange: nil) as? ChatListBullet) == .disc,
                     "Shift+Tab outdenting must restore bullet to .disc")

        // Verify bullet glyph drawing actually paints visible pixels for an empty `- ` line.
        setEditorText("- ")
        try await Task.sleep(for: .milliseconds(100))
        editor.layoutSubtreeIfNeeded()
        guard let rep = editor.bitmapImageRepForCachingDisplay(in: editor.bounds) else {
            preconditionFailure("Expected bitmap representation for composer bullet rendering check")
        }
        editor.cacheDisplay(in: editor.bounds, to: rep)
        var opaquePixels = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<min(rep.pixelsWide, 60) {
                if let px = rep.colorAt(x: x, y: y), px.alphaComponent > 0.1 {
                    opaquePixels += 1
                }
            }
        }
        precondition(opaquePixels >= 8,
                     "Expected drawn unordered bullet pixels for '- ', found only \(opaquePixels)")

        // 4. Bare URL + Markdown link + unordered list coexistence and light/dark color updates.
        let mixedDraft = "\(weiboURL)\n- [说明](https://example.com) 和 https://example.org。"
        setEditorText(mixedDraft)
        try await Task.sleep(for: .milliseconds(120))
        precondition(model.draft == mixedDraft, "Mixed draft must preserve canonical text")

        let lightLinkColor = ThemeColor.kTextLink.nsColor(for: .light)
        let darkLinkColor = ThemeColor.kTextLink.nsColor(for: .dark)
        let lightBodyColor = ThemeColor.kText.nsColor(for: .light)
        let lightSubtleColor = ThemeColor.kTextSubtle.nsColor(for: .light)

        let mixedNS = storage.string as NSString
        let bareLine1Range = mixedNS.range(of: weiboURL)
        let bulletLine2Loc = mixedNS.range(of: "- [说明]").location
        let mdOpenLoc = mixedNS.range(of: "[说明]").location
        let mdLabelRange = mixedNS.range(of: "说明")
        let mdURLRange = mixedNS.range(of: "https://example.com")
        let bareLine2Range = mixedNS.range(of: "https://example.org")
        let trailingPeriodLoc = NSMaxRange(bareLine2Range)

        func assertLinkColors(link expectedLink: NSColor, body expectedBody: NSColor, subtle expectedSubtle: NSColor, label: String) {
            precondition((storage.attribute(.foregroundColor, at: bareLine1Range.location, effectiveRange: nil) as? NSColor) == expectedLink,
                         "[\(label)] Bare URL must use kTextLink")
            precondition((storage.attribute(.underlineStyle, at: bareLine1Range.location, effectiveRange: nil) as? Int) == NSUnderlineStyle.single.rawValue,
                         "[\(label)] Bare URL must be underlined")
            precondition(storage.attribute(.link, at: bareLine1Range.location, effectiveRange: nil) == nil,
                         "[\(label)] Composer links must not attach .link attribute so normal click editing stays uninterrupted")
            precondition((storage.attribute(ComposerTextAttributes.unorderedBullet, at: bulletLine2Loc, effectiveRange: nil) as? ChatListBullet) == .disc,
                         "[\(label)] Unordered list bullet on link line must stay intact")
            precondition((storage.attribute(.foregroundColor, at: mdOpenLoc, effectiveRange: nil) as? NSColor) == expectedSubtle,
                         "[\(label)] Markdown link delimiter '[' must use kTextSubtle")
            precondition((storage.attribute(.foregroundColor, at: mdLabelRange.location, effectiveRange: nil) as? NSColor) == expectedLink,
                         "[\(label)] Markdown link label must use kTextLink")
            precondition((storage.attribute(.underlineStyle, at: mdLabelRange.location, effectiveRange: nil) as? Int) == NSUnderlineStyle.single.rawValue,
                         "[\(label)] Markdown link label must be underlined")
            precondition((storage.attribute(.foregroundColor, at: mdURLRange.location, effectiveRange: nil) as? NSColor) == expectedLink,
                         "[\(label)] Markdown link URL must use kTextLink")
            precondition((storage.attribute(.foregroundColor, at: bareLine2Range.location, effectiveRange: nil) as? NSColor) == expectedLink,
                         "[\(label)] Second bare URL on list line must use kTextLink")
            precondition((storage.attribute(.foregroundColor, at: trailingPeriodLoc, effectiveRange: nil) as? NSColor) == expectedBody,
                         "[\(label)] Trailing Chinese period after URL must stay body text color")
            precondition((storage.attribute(.underlineStyle, at: trailingPeriodLoc, effectiveRange: nil) as? Int ?? 0) == 0,
                         "[\(label)] Trailing Chinese period must not be underlined")
        }

        assertLinkColors(link: lightLinkColor, body: lightBodyColor, subtle: lightSubtleColor, label: "light")

        // Switch appearance to dark and back to light.
        window.appearance = NSAppearance(named: .darkAqua)
        try await Task.sleep(for: .milliseconds(250))
        assertLinkColors(
            link: darkLinkColor,
            body: ThemeColor.kText.nsColor(for: .dark),
            subtle: ThemeColor.kTextSubtle.nsColor(for: .dark),
            label: "dark"
        )

        if let capturePrefix, let surface = window.contentView {
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                window.appearance = NSAppearance(named: appearance)
                try await Task.sleep(for: .milliseconds(300))
                surface.layoutSubtreeIfNeeded()
                if let rep = surface.bitmapImageRepForCachingDisplay(in: surface.bounds) {
                    surface.cacheDisplay(in: surface.bounds, to: rep)
                    if let png = rep.representation(using: .png, properties: [:]) {
                        try png.write(to: URL(filePath: "\(capturePrefix)-\(name).png"))
                    }
                }
            }
        }

        window.appearance = NSAppearance(named: .aqua)
        try await Task.sleep(for: .milliseconds(250))
        assertLinkColors(link: lightLinkColor, body: lightBodyColor, subtle: lightSubtleColor, label: "light-restored")

        // 5. Real-time editing fallback, no typing-attribute leakage, code exclusion, Undo/Redo, and IME safety.
        setEditorText("https://example.com")
        try await Task.sleep(for: .milliseconds(80))
        precondition((editor.typingAttributes[.foregroundColor] as? NSColor) == lightBodyColor
                     && editor.typingAttributes[.underlineStyle] == nil,
                     "Typing attributes at end of bare URL must stay body text color without underline")
        editor.insertText(" 后续正文", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(80))
        let afterURLTextLoc = (storage.string as NSString).range(of: "后续正文").location
        precondition((storage.attribute(.foregroundColor, at: afterURLTextLoc, effectiveRange: nil) as? NSColor) == lightBodyColor
                     && (storage.attribute(.underlineStyle, at: afterURLTextLoc, effectiveRange: nil) as? Int ?? 0) == 0,
                     "Plain text typed after a URL must not inherit link color or underline")

        // Breaking URL syntax removes link styling immediately.
        setEditorText("https://example.com")
        try await Task.sleep(for: .milliseconds(60))
        editor.insertText("", replacementRange: NSRange(location: 8, length: 11)) // -> "https://"
        try await Task.sleep(for: .milliseconds(60))
        precondition((storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor) == lightBodyColor
                     && (storage.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int ?? 0) == 0,
                     "Broken URL must revert to plain body styling")

        // Removing the space after `- ` reverts bullet to plain `-` and restores Undo/Redo cleanly.
        editor.undoManager?.removeAllActions()
        setEditorText("- 列表项")
        try await Task.sleep(for: .milliseconds(60))
        precondition((storage.attribute(ComposerTextAttributes.unorderedBullet, at: 0, effectiveRange: nil) as? ChatListBullet) == .disc,
                     "Expected bullet before removing space")
        editor.setSelectedRange(NSRange(location: 1, length: 1))
        editor.deleteBackward(nil) // removes space -> "-列表项"
        try await Task.sleep(for: .milliseconds(60))
        precondition(model.draft == "-列表项", "Expected '-列表项' after deleting marker space, got \(model.draft.debugDescription)")
        precondition(storage.attribute(ComposerTextAttributes.unorderedBullet, at: 0, effectiveRange: nil) == nil
                     && (storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor) == lightBodyColor,
                     "Deleting space after '-' must revert bullet to plain visible '-'")
        let revertedPara = storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        precondition((revertedPara?.headIndent ?? 0) == 0, "Non-list line must clear hanging indent")

        editor.undoManager?.undo()
        try await Task.sleep(for: .milliseconds(60))
        precondition(model.draft == "- 列表项"
                     && (storage.attribute(ComposerTextAttributes.unorderedBullet, at: 0, effectiveRange: nil) as? ChatListBullet) == .disc,
                     "Undo must restore unordered bullet rendering")
        editor.undoManager?.redo()
        try await Task.sleep(for: .milliseconds(60))
        precondition(model.draft == "-列表项"
                     && storage.attribute(ComposerTextAttributes.unorderedBullet, at: 0, effectiveRange: nil) == nil,
                     "Redo must re-apply plain '-' fallback")

        // Code fence and inline code suppress both bullet and link rendering live in the editor.
        setEditorText("```\n- code\nhttps://example.com\n```\n`https://inline.example`")
        try await Task.sleep(for: .milliseconds(80))
        let codeNS = storage.string as NSString
        let fencedDashLoc = codeNS.range(of: "- code").location
        let fencedURLLoc = codeNS.range(of: "https://example.com").location
        let inlineURLLoc = codeNS.range(of: "https://inline.example").location
        precondition(storage.attribute(ComposerTextAttributes.unorderedBullet, at: fencedDashLoc, effectiveRange: nil) == nil,
                     "Fenced '- code' must not render as a bullet")
        precondition((storage.attribute(.foregroundColor, at: fencedURLLoc, effectiveRange: nil) as? NSColor) == lightBodyColor,
                     "Fenced URL must not highlight as a link")
        precondition((storage.attribute(.foregroundColor, at: inlineURLLoc, effectiveRange: nil) as? NSColor) == lightBodyColor,
                     "Inline-code URL must not highlight as a link")

        // IME marked text after an unordered bullet must keep bullet intact and commit cleanly.
        setEditorText("- ")
        try await Task.sleep(for: .milliseconds(60))
        editor.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(editor.hasMarkedText(), "Expected active IME marked text after bullet")
        let imeRect = editor.firstRect(forCharacterRange: editor.markedRange(), actualRange: nil)
        precondition(imeRect.height > 0 && window.frame.insetBy(dx: -20, dy: -20).intersects(imeRect),
                     "IME candidate rect after unordered bullet must stay valid inside window: \(imeRect)")
        precondition((storage.attribute(ComposerTextAttributes.unorderedBullet, at: 0, effectiveRange: nil) as? ChatListBullet) == .disc,
                     "Unordered bullet must remain intact during IME composition")
        editor.insertText("你好", replacementRange: editor.markedRange())
        try await Task.sleep(for: .milliseconds(80))
        precondition(!editor.hasMarkedText() && model.draft == "- 你好",
                     "IME commit after bullet must produce '- 你好', got \(model.draft.debugDescription)")
        precondition((storage.attribute(ComposerTextAttributes.unorderedBullet, at: 0, effectiveRange: nil) as? ChatListBullet) == .disc
                     && (storage.attribute(.foregroundColor, at: 2, effectiveRange: nil) as? NSColor) == lightBodyColor,
                     "Committed IME text after bullet must keep bullet and normal body color")

        print("Composer list editing regression passed: unordered bullets, bare/Markdown links, code exclusions, light/dark updates, editing/Undo/IME, and hanging indent")
    }

    static func userMessageMarkdownRegression(app: AppModel, capturePrefix: String? = nil) async throws {
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "User message markdown regression")
        let shareURL = "https://www.xiaohongshu.com/discovery/item/6b17c737000000002503a9ea?source=webshare&xhsshare=pc_web&xsec_token=ABi9dfPslnpZN3NIE9Gzv5PRVoJ50ef3H4conGKopsvC8=&xsec_source=pc_share"
        let shareMessage = """
        15【一份 Skill，让 Gemini 画出 176 个图标 - 二极管的 AI 实验室 | 小红书 - 你的生活兴趣社区】 😆 uLfLRagNf5zEVLZ 😆 \(shareURL)
        给我汇总一下这篇文章的方法
        """
        let listMessage = """
        帮我按下面要点整理：
        - **核心思路** 与 `Skill`
        - 图标生成流程

        1. 第一步
        2. 第二步
        """
        _ = try store.append(conversationID: cid, role: "user", text: "你好")
        _ = try store.append(conversationID: cid, role: "user", text: shareMessage)
        _ = try store.append(conversationID: cid, role: "user", text: listMessage)

        let model = AgentModel(app: app)
        await model.open(cid)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApplication.shared.windows.last { $0.title == "Asky AI" && $0.isVisible }!
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(600))
        window.contentView?.layoutSubtreeIfNeeded()

        func textViews(_ node: NSView) -> [NSTextView] {
            (node as? NSTextView).map { [$0] } ?? node.subviews.flatMap(textViews)
        }
        let views = textViews(window.contentView!)

        // 1. Short user bubble must stay compact (shrink-to-fit, not stretched to full bubble max width).
        guard let shortView = views.first(where: { $0.string == "你好" }) else {
            preconditionFailure("Expected short user bubble text view")
        }
        precondition(shortView.bounds.width < 100,
                     "Short user bubble must shrink-wrap, got width=\(shortView.bounds.width)")

        // 2. Bare URL in user message must parse as a direct clickable link and preserve single newline.
        guard let shareView = views.first(where: { $0.string.contains("给我汇总一下这篇文章的方法") }),
              let shareStorage = shareView.textStorage else {
            preconditionFailure("Expected user share message text view")
        }
        precondition(shareView.string.contains("\n给我汇总一下这篇文章的方法"),
                     "Single newline in user message must be preserved: \(shareView.string.debugDescription)")
        var foundLinkURL: URL?
        shareStorage.enumerateAttribute(.link, in: NSRange(location: 0, length: shareStorage.length)) { value, _, _ in
            if let url = value as? URL { foundLinkURL = url }
        }
        precondition(foundLinkURL?.absoluteString == shareURL,
                     "Expected bare URL in user bubble to be parsed as clickable link, got \(foundLinkURL?.absoluteString ?? "nil")")

        // 3. Unordered and ordered lists + bold + inline code must render with Markdown structure.
        guard let boldCodeView = views.first(where: { $0.string.contains("核心思路") }),
              let boldCodeStorage = boldCodeView.textStorage else {
            preconditionFailure("Expected formatted unordered list item in user bubble")
        }
        var foundBold = false
        var foundMonospaced = false
        boldCodeStorage.enumerateAttribute(.font, in: NSRange(location: 0, length: boldCodeStorage.length)) { value, _, _ in
            guard let font = value as? NSFont else { return }
            let traits = NSFontManager.shared.traits(of: font)
            if traits.contains(.boldFontMask) { foundBold = true }
            if font.isFixedPitch || font.fontDescriptor.symbolicTraits.contains(.monoSpace) { foundMonospaced = true }
        }
        precondition(foundBold, "Expected bold styling inside user bubble Markdown")
        precondition(foundMonospaced, "Expected inline code monospaced font inside user bubble Markdown")
        precondition(views.contains(where: { $0.string == "1." }) && views.contains(where: { $0.string == "2." }),
                     "Expected numbered list markers (1., 2.) inside user bubble Markdown")
        let hasBulletAttachment = views.contains { view in
            guard let storage = view.textStorage, storage.length == 1 else { return false }
            return storage.attribute(.attachment, at: 0, effectiveRange: nil) != nil
        }
        precondition(hasBulletAttachment, "Expected bulleted list marker attachment inside user bubble Markdown")

        if let capturePrefix, let surface = window.contentView {
            if let editor = window.firstResponder as? NSTextView {
                editor.insertText("1. 第一项列表内容，验证输入框内长文本自动换行时的悬挂缩进效果\n2. 第二项\n  - 嵌套无序子项", replacementRange: editor.selectedRange())
            }
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                window.appearance = NSAppearance(named: appearance)
                try await Task.sleep(for: .milliseconds(350))
                surface.layoutSubtreeIfNeeded()
                if let rep = surface.bitmapImageRepForCachingDisplay(in: surface.bounds) {
                    surface.cacheDisplay(in: surface.bounds, to: rep)
                    if let png = rep.representation(using: .png, properties: [:]) {
                        try png.write(to: URL(filePath: "\(capturePrefix)-\(name).png"))
                    }
                }
            }
        }

        print("User message Markdown regression passed: compact width=\(shortView.bounds.width), clickable bare URL, preserved newline, bold/code, and ordered/unordered lists")
    }

    private static func checkComposerGeometry() {
        precondition(AgentLayout.radius == 24 && AgentLayout.composerEdgeInset == 8
                     && AgentLayout.composerCornerRadius == 24
                     && AgentLayout.composerCornerRadius * 2 == AgentLayout.singleLineComposerHeight)
        precondition(AgentLayout.composerToolbarInset == 6 && AgentLayout.composerButtonRadius == 18
                     && AgentLayout.composerButtonRadius * 2 == AgentLayout.composerButtonSize
                     && AgentLayout.composerCornerRadius - AgentLayout.composerToolbarInset == AgentLayout.composerButtonRadius)
        precondition(AgentLayout.singleLineComposerHeight == 48 && AgentLayout.composerButtonSize == 36
                     && AgentLayout.composerButtonSize + 2 * AgentLayout.composerToolbarInset == AgentLayout.singleLineComposerHeight)
        precondition(ComposerTextView.minEditorHeight == AgentLayout.multilineComposerMinEditorHeight)
    }

    static func agentConcentricCornersRegression(app: AppModel, capturePath: String?) async throws {
        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApp.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(450))

        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

        precondition(AgentLayout.radius == DSRadius.window && AgentLayout.radius == LauncherLayout.shellCornerRadius)
        precondition(AgentLayout.headerControlSize == LauncherAppMenuTriggerPlaceholder.size
                        && AgentLayout.headerControlInset == GlassWindowLayout.edgeInset,
                     "Header controls must match the Launcher footer")
        checkComposerGeometry()
        precondition(AgentLayout.composerEdgeInset == AgentLayout.headerControlInset
                        && AgentLayout.composerBottomPadding == AgentLayout.composerEdgeInset,
                     "Composer edge insets must align with header control inset")
        precondition(AgentLayout.contentHorizontalPadding > AgentLayout.headerControlInset,
                     "Transcript needs a separate reading margin")
        precondition(AgentLayout.headerControlInset + AgentLayout.headerControlSize <= AgentLayout.headerHeight,
                     "Header controls must fit inside the header band")
        let avatarBadgeBottom = AgentLayout.avatarTopInset + AgentLayout.avatarDiameter + AgentLayout.avatarTagHeight - AgentLayout.avatarTagOverlap
        precondition(avatarBadgeBottom <= AgentLayout.headerHeight,
                     "Header avatar badge (bottom=\(avatarBadgeBottom)) must fit inside the header band (\(AgentLayout.headerHeight))")
        precondition(AgentLayout.toastTopInset >= avatarBadgeBottom,
                     "Toast top inset (\(AgentLayout.toastTopInset)) must clear header avatar badge (\(avatarBadgeBottom))")
        for avatar in AgentAvatar.allCases {
            precondition(NSImage(named: avatar.assetName) != nil,
                         "Bundled avatar asset missing: \(avatar.assetName)")
        }
        let windowCornerRadius = window.contentView?.layer?.cornerRadius ?? -1
        precondition(abs(windowCornerRadius - AgentLayout.radius) < 0.5,
                     "Expected AI window cornerRadius=\(AgentLayout.radius), got \(windowCornerRadius)")
        guard let frostedSurface = window.contentView as? FrostedSurfaceContainerView else {
            preconditionFailure("Expected AI window contentView to be FrostedSurfaceContainerView, got \(String(describing: window.contentView))")
        }
        let opaqueFallback = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let washAlpha = frostedSurface.washView.layer?.backgroundColor?.alpha ?? 0
        if opaqueFallback {
            precondition(frostedSurface.effectView.isHidden && washAlpha >= 0.99,
                         "Expected opaque fallback when Reduce Transparency / Increase Contrast is active, got alpha=\(washAlpha)")
        } else {
            precondition(!frostedSurface.effectView.isHidden
                            && frostedSurface.effectView.material == .hudWindow
                            && frostedSurface.effectView.blendingMode == .behindWindow
                            && frostedSurface.effectView.state == .active,
                         "Expected active behind-window .hudWindow blur on AI window")
            precondition(washAlpha >= 0.40 && washAlpha < 0.70,
                         "Expected balanced frosted wash on AI window (0.40..<0.70), got alpha=\(washAlpha)")
        }
        let originalLevel = window.level
        let originalAlpha = window.alphaValue
        window.alphaValue = 1
        window.level = .floating
        window.orderFrontRegardless()
        defer {
            window.level = originalLevel
            window.alphaValue = originalAlpha
        }
        try await Task.sleep(for: .milliseconds(150))
        let headerDragPoint = NSPoint(x: window.frame.midX, y: window.frame.maxY - 20)
        let bottomBandPoint = NSPoint(x: window.frame.midX, y: window.frame.minY + 16)
        let outsideCornerPoint = NSPoint(x: window.frame.minX + 4, y: window.frame.maxY - 4)
        let hitHeader = NSWindow.windowNumber(at: headerDragPoint, belowWindowWithWindowNumber: 0)
        let hitBottom = NSWindow.windowNumber(at: bottomBandPoint, belowWindowWithWindowNumber: 0)
        let hitCorner = NSWindow.windowNumber(at: outsideCornerPoint, belowWindowWithWindowNumber: 0)
        precondition(hitHeader == window.windowNumber,
                     "AI window header drag band must receive WindowServer mouse hits (expected \(window.windowNumber), got \(hitHeader))")
        precondition(hitBottom == window.windowNumber,
                     "AI window bottom band must receive WindowServer mouse hits (expected \(window.windowNumber), got \(hitBottom))")
        precondition(hitCorner != window.windowNumber,
                     "Transparent area outside AI window's rounded corner must remain click-through (got \(hitCorner))")

        let toolbarButtons = descendants(window.contentView!).compactMap { $0 as? GlassPointerButton }
        precondition(toolbarButtons.count == 2, "Expected 2 header toolbar buttons, got \(toolbarButtons.count)")
        let windowBounds = window.contentView!.bounds
        let closeButtonFrame = window.contentView!.convert(toolbarButtons[1].bounds, from: toolbarButtons[1])
        let topInset = windowBounds.maxY - closeButtonFrame.maxY
        let trailingInset = windowBounds.maxX - closeButtonFrame.maxX
        precondition(abs(topInset - AgentLayout.headerControlInset) < 0.5,
                     "Expected header toolbar top inset \(AgentLayout.headerControlInset), got \(topInset)")
        precondition(abs(trailingInset - AgentLayout.headerControlInset) < 0.5,
                     "Expected header toolbar trailing inset \(AgentLayout.headerControlInset), got \(trailingInset)")

        if let capturePath {
            let proc = Process()
            proc.executableURL = URL(filePath: "/usr/sbin/screencapture")
            proc.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", capturePath]
            try proc.run()
            proc.waitUntilExit()
        }

        print("Agent concentric corners regression passed: R=\(windowCornerRadius), composerR=\(AgentLayout.composerCornerRadius), composerInset=\(AgentLayout.composerBottomPadding), headerTopInset=\(topInset), headerTrailingInset=\(trailingInset)")
    }

    static func toolbarHoverResetRegression(app: AppModel) async throws {
        let application = NSApplication.shared
        let originalAppearance = application.appearance
        defer { application.appearance = originalAppearance }

        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

        func makeEnterExitEvent(type: NSEvent.EventType, in window: NSWindow, point: NSPoint) -> NSEvent {
            NSEvent.enterExitEvent(
                with: type,
                location: point,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                trackingNumber: 0,
                userData: nil
            )!
        }

        func captureContent(_ window: NSWindow) -> NSBitmapImageRep {
            let view = window.contentView!
            view.layoutSubtreeIfNeeded()
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }

        func meanDiff(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, in view: NSView, rect: NSRect) -> Double {
            let scaleX = CGFloat(a.pixelsWide) / max(view.bounds.width, 1)
            let scaleY = CGFloat(a.pixelsHigh) / max(view.bounds.height, 1)
            let inset = rect.insetBy(dx: 4, dy: 4)
            let x0 = max(0, Int(inset.minX * scaleX))
            let x1 = min(a.pixelsWide, Int(inset.maxX * scaleX))
            let y0 = max(0, Int((view.bounds.height - inset.maxY) * scaleY))
            let y1 = min(a.pixelsHigh, Int((view.bounds.height - inset.minY) * scaleY))
            var total = 0.0
            var count = 0
            for x in x0..<x1 {
                for y in y0..<y1 {
                    guard let ca = a.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                          let cb = b.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    total += abs(ca.redComponent - cb.redComponent)
                        + abs(ca.greenComponent - cb.greenComponent)
                        + abs(ca.blueComponent - cb.blueComponent)
                    count += 3
                }
            }
            return total / Double(max(count, 1))
        }

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            application.appearance = NSAppearance(named: appearance)
            let model = AgentModel(app: app)
            let controller = AgentWindowController(model: model, presentation: WindowPresentation())
            controller.prewarmIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            controller.show()
            let window = application.windows.first { $0.title == "Asky AI" && $0.isVisible }!
            window.appearance = NSAppearance(named: appearance)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(300))

            let contentView = window.contentView!
            let buttons = descendants(contentView).compactMap { $0 as? GlassPointerButton }
                .sorted { $0.tag < $1.tag }
            precondition(buttons.count == 2, "Expected 2 GlassPointerButton toolbar buttons, got \(buttons.count)")
            let pinButton = buttons[0]
            let closeButton = buttons[1]
            let pinRect = contentView.convert(pinButton.bounds, from: pinButton)
            let closeRect = contentView.convert(closeButton.bounds, from: closeButton)
            let pinCenter = NSPoint(x: pinRect.midX, y: pinRect.midY)
            let closeCenter = NSPoint(x: closeRect.midX, y: closeRect.midY)

            // Native macOS 26 Liquid Glass capsules use pointer-driven `.interactive()` without a
            // stacked SwiftUI hover overlay; legacy/opaque fallbacks paint flat `kInteractionHover`.
            let expectsSwiftUIHoverOverlay = !SurfaceCompatibility.usesNativeGlassControl(
                reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
                contrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? .increased : .standard
            )

            // 1. Initial open (after prewarm) baseline at rest.
            precondition(!pinButton.isHovered && !closeButton.isHovered,
                         "[\(appearance.rawValue)] Toolbar buttons must start unhovered on initial open")
            let initialBitmap = captureContent(window)

            // 2. Hover close button -> hover state must activate (and SwiftUI overlay on legacy fallback).
            closeButton.mouseEntered(with: makeEnterExitEvent(type: .mouseEntered, in: window, point: closeCenter))
            precondition(closeButton.isHovered && !pinButton.isHovered,
                         "[\(appearance.rawValue)] Expected closeButton.isHovered == true after mouseEntered")
            try await Task.sleep(for: .milliseconds(250))
            if expectsSwiftUIHoverOverlay {
                let hoveredCloseBitmap = captureContent(window)
                let closeHoverDiff = meanDiff(initialBitmap, hoveredCloseBitmap, in: contentView, rect: closeRect)
                precondition(closeHoverDiff > 0.005,
                             "[\(appearance.rawValue)] Expected visible hover illumination on close button, diff=\(closeHoverDiff)")
            }

            // 3. Click close button while hovered -> window closes -> reopen must NOT retain hover illumination.
            closeButton.performClick(nil)
            try await Task.sleep(for: .milliseconds(150))
            precondition(!window.isVisible, "[\(appearance.rawValue)] Expected window to close after close button click")
            precondition(!closeButton.isHovered && !pinButton.isHovered,
                         "[\(appearance.rawValue)] Closing window via close button must clear button hover state")
            // Spurious mouseEntered while closed/hidden must be ignored.
            closeButton.mouseEntered(with: makeEnterExitEvent(type: .mouseEntered, in: window, point: closeCenter))
            precondition(!closeButton.isHovered,
                         "[\(appearance.rawValue)] Hidden window must ignore mouseEntered")
            controller.show()
            try await Task.sleep(for: .milliseconds(300))
            precondition(window.isVisible, "[\(appearance.rawValue)] Expected window to reopen")
            precondition(!closeButton.isHovered && !pinButton.isHovered,
                         "[\(appearance.rawValue)] Reopened window must not retain hover state")
            let reopenedAfterClickBitmap = captureContent(window)
            let reopenedCloseDiff = meanDiff(initialBitmap, reopenedAfterClickBitmap, in: contentView, rect: closeRect)
            precondition(reopenedCloseDiff < 0.002,
                         "[\(appearance.rawValue)] Residual close-button hover illumination after click-close + reopen: diff=\(reopenedCloseDiff)")

            // 4. Hover pin button, close via window.close() (as Esc/shortcut does), reopen -> must NOT retain hover.
            pinButton.mouseEntered(with: makeEnterExitEvent(type: .mouseEntered, in: window, point: pinCenter))
            precondition(pinButton.isHovered && !closeButton.isHovered,
                         "[\(appearance.rawValue)] Expected pinButton.isHovered == true after mouseEntered")
            try await Task.sleep(for: .milliseconds(250))
            if expectsSwiftUIHoverOverlay {
                let hoveredPinBitmap = captureContent(window)
                let pinHoverDiff = meanDiff(initialBitmap, hoveredPinBitmap, in: contentView, rect: pinRect)
                precondition(pinHoverDiff > 0.005,
                             "[\(appearance.rawValue)] Expected visible hover illumination on pin button, diff=\(pinHoverDiff)")
            }

            window.close()
            try await Task.sleep(for: .milliseconds(150))
            precondition(!window.isVisible, "[\(appearance.rawValue)] Expected window to close via window.close()")
            precondition(!pinButton.isHovered && !closeButton.isHovered,
                         "[\(appearance.rawValue)] window.close() must clear toolbar button hover state")
            controller.show()
            try await Task.sleep(for: .milliseconds(300))
            precondition(window.isVisible, "[\(appearance.rawValue)] Expected window to reopen after window.close()")
            let reopenedAfterShortcutBitmap = captureContent(window)
            let reopenedPinDiff = meanDiff(initialBitmap, reopenedAfterShortcutBitmap, in: contentView, rect: pinRect)
            precondition(reopenedPinDiff < 0.002,
                         "[\(appearance.rawValue)] Residual pin-button hover illumination after close + reopen: diff=\(reopenedPinDiff)")

            // 5. Rapid switch between pin and close while open: late pin mouseExited must not clear close hover.
            pinButton.mouseEntered(with: makeEnterExitEvent(type: .mouseEntered, in: window, point: pinCenter))
            closeButton.mouseEntered(with: makeEnterExitEvent(type: .mouseEntered, in: window, point: closeCenter))
            pinButton.mouseExited(with: makeEnterExitEvent(type: .mouseExited, in: window, point: closeCenter))
            precondition(closeButton.isHovered && !pinButton.isHovered,
                         "[\(appearance.rawValue)] Rapid switch from pin to close must keep closeButton.isHovered == true")
            try await Task.sleep(for: .milliseconds(250))
            if expectsSwiftUIHoverOverlay {
                let rapidSwitchBitmap = captureContent(window)
                let rapidSwitchCloseDiff = meanDiff(initialBitmap, rapidSwitchBitmap, in: contentView, rect: closeRect)
                precondition(rapidSwitchCloseDiff > 0.005,
                             "[\(appearance.rawValue)] Rapid switch from pin to close lost close-button hover illumination: diff=\(rapidSwitchCloseDiff)")
            }

            // 6. Normal hover exit clears hover state cleanly.
            closeButton.mouseExited(with: makeEnterExitEvent(type: .mouseExited, in: window, point: NSPoint(x: 20, y: 20)))
            precondition(!closeButton.isHovered && !pinButton.isHovered,
                         "[\(appearance.rawValue)] Hover exit must clear closeButton.isHovered")
            try await Task.sleep(for: .milliseconds(250))
            let exitedBitmap = captureContent(window)
            let exitedCloseDiff = meanDiff(initialBitmap, exitedBitmap, in: contentView, rect: closeRect)
            precondition(exitedCloseDiff < 0.002,
                         "[\(appearance.rawValue)] Expected hover exit to clear close-button illumination: diff=\(exitedCloseDiff)")

            window.close()
        }

        print("Toolbar hover reset regression passed (light + dark: prewarm/first-open, click-close+reopen, close+reopen, rapid switch, hover exit)")
    }

    static func composerInlineTagStylesRegression(app: AppModel, capturePrefix: String?) async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appending(path: "Asky-tag-styles-\(UUID())")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let imgFile = tmpDir.appending(path: "screenshot-2026.png")
        let sampleImg = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSGradient(starting: NSColor(calibratedRed: 0.25, green: 0.58, blue: 0.96, alpha: 1),
                       ending: NSColor(calibratedRed: 0.52, green: 0.32, blue: 0.92, alpha: 1))?
                .draw(in: rect, angle: -45)
            NSColor.white.withAlphaComponent(0.85).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 16, dy: 16)).fill()
            return true
        }
        if let tiff = sampleImg.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: imgFile)
        }
        let docFile = tmpDir.appending(path: "Q4-Product-Roadmap-Final.pdf")
        try Data("sample".utf8).write(to: docFile)

        // Verify hover does NOT alter the pill fill color in light or dark mode.
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Inline tag styles")
        let sentImg = AttachmentRef(id: "s-img", kind: .image, path: imgFile.path, mimeType: "image/png", byteSize: 4096, temporary: false)
        let sentFile = AttachmentRef(id: "s-file", kind: .file, path: docFile.path, mimeType: "application/pdf", byteSize: 2048, temporary: false)
        let sentPasted = MessagePastedText(id: "s-pasted", text: String(repeating: "内容", count: 480))
        let sentSelection = MessageQuote(id: "s-sel", sourceMessageID: "a-1", text: "选中的重点段落内容示例", kind: .selection)
        let sentReply = MessageQuote(id: "s-rep", sourceMessageID: "a-1", text: "之前的回复摘要内容说明", kind: .reply)
        let sentSegments: [MessageSegment] = [
            .quote(id: sentReply.id),
            .text("帮我结合"),
            .attachment(id: sentImg.id),
            .attachment(id: sentFile.id),
            .text("和"),
            .pastedText(id: sentPasted.id),
            .quote(id: sentSelection.id),
            .text("整理一份要点")
        ]
        let sentPresentation = MessagePresentation(
            quotes: [sentReply, sentSelection],
            pastedTexts: [sentPasted],
            segments: sentSegments
        )
        try store.append(
            conversationID: cid,
            role: "user",
            text: MessagePresentation.promptText(
                segments: sentSegments,
                quotes: [sentReply, sentSelection],
                attachments: [sentImg, sentFile],
                pastedTexts: [sentPasted]
            ),
            attachments: [sentImg, sentFile],
            presentation: sentPresentation
        )

        let model = AgentModel(app: app)
        await model.open(cid)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApp.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(500))

        guard let editor = window.firstResponder as? NSTextView else {
            preconditionFailure("Expected focused ComposerTextView")
        }

        // Populate composer with Muse-style quote banner + media/file/pasted-text cards + plain text.
        model.addQuote("之前的回复摘要内容说明", sourceMessageID: "a-1", kind: .reply)
        editor.insertText("帮我对比这些内容并输出总结", replacementRange: editor.selectedRange())
        model.attach(fileURL: imgFile)
        model.attach(fileURL: docFile)
        _ = model.collapsePastedTextIfNeeded(String(repeating: "长文段落", count: 150))
        model.addQuote("选中的重点段落内容示例", sourceMessageID: "a-1")
        try await Task.sleep(for: .milliseconds(450))

        func capture(_ suffix: String) throws {
            guard let capturePrefix, let view = window.contentView else { return }
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try png.write(to: URL(filePath: "\(capturePrefix)-\(suffix).png"))
                }
            }
        }

        window.appearance = NSAppearance(named: .aqua)
        try await Task.sleep(for: .milliseconds(350))
        try capture("light")

        window.appearance = NSAppearance(named: .darkAqua)
        try await Task.sleep(for: .milliseconds(350))
        try capture("dark")

        print("Composer Muse card styles regression passed")
    }

    static func composerIMELineWrapRegression(app: AppModel) async throws {
        let model = AgentModel(app: app)
        // Include the model picker so the inline field is narrower than the expanded row.
        let preset = ModelProviderPreset.all.first { $0.id == "glm" }!
        let profile = ModelProfile(provider: preset.id, configuration: ModelConfiguration(
            baseURL: URL(string: preset.baseURL)!, modelName: preset.models[0], credentialRef: "test"))
        app.modelProfileCatalog = ModelProfileCatalog(profiles: [profile], activeID: profile.id)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.prewarmIfNeeded()
        guard let window = controller.window, !window.isVisible,
              let editor = window.initialFirstResponder as? NSTextView,
              let scroll = editor.enclosingScrollView,
              let layout = editor.layoutManager,
              let container = editor.textContainer else {
            preconditionFailure("Expected an offscreen composer")
        }

        func waitLayout() async throws {
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(35))
                window.contentView?.layoutSubtreeIfNeeded()
            }
            layout.ensureLayout(for: container)
        }

        func assertRectInsideWindow(_ rect: NSRect, label: String) {
            precondition(rect != .zero && rect.height > 0,
                         "\(label): IME rect must not be zero: \(rect)")
            precondition(rect.minX >= window.frame.minX && rect.maxX <= window.frame.maxX,
                         "\(label): IME rect X must stay inside window \(window.frame), got \(rect)")
            precondition(rect.minY >= window.frame.minY && rect.maxY <= window.frame.maxY,
                         "\(label): IME rect Y must stay inside window \(window.frame), got \(rect)")
        }

        try await waitLayout()
        // Typing the first character adds Send beside the microphone. Measure the
        // populated toolbar before fitting the line used for the IME overflow check.
        editor.insertText("文", replacementRange: editor.selectedRange())
        try await waitLayout()
        let singleLineFrame = scroll.convert(scroll.bounds, to: nil)
        let singleLineHeight = singleLineFrame.height
        let addButton = NSPoint(x: singleLineFrame.minX - AgentLayout.composerButtonSize / 2, y: singleLineFrame.midY)
        let textPoint = NSPoint(x: singleLineFrame.minX + 4, y: singleLineFrame.midY)
        precondition(ActionArrowCursor.CursorView.cursor(at: addButton, in: window) == .arrow,
                     "The composer add button must override the editor's I-beam")
        precondition(ActionArrowCursor.CursorView.cursor(at: textPoint, in: window) == nil,
                     "The add button must leave the adjacent editor's native cursor unchanged")
        let unspecified = NSRange(location: NSNotFound, length: 0)
        func compose(_ spelling: String) {
            editor.setMarkedText(spelling, selectedRange: NSRange(location: spelling.utf16.count, length: 0),
                                 replacementRange: unspecified)
        }

        func assertInline(_ label: String) {
            let frame = scroll.convert(scroll.bounds, to: nil)
            precondition(frame == singleLineFrame, "\(label): composer moved from \(singleLineFrame) to \(frame)")
            precondition(layout.usedRect(for: container).height <= singleLineHeight, "\(label): text wrapped")
            if editor.hasMarkedText() {
                let range = editor.markedRange()
                let anchor = editor.firstRect(forCharacterRange: range, actualRange: nil)
                assertRectInsideWindow(anchor, label: label)
                let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let spelling = layout.boundingRect(forGlyphRange: glyphs, in: container)
                    .offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
                precondition(editor.visibleRect.contains(spelling), "\(label): clipped spelling \(spelling) in \(editor.visibleRect)")
                precondition(window.convertToScreen(frame).contains(anchor), "\(label): IME anchor outside editor")
            } else {
                precondition(abs(scroll.contentView.bounds.minX) < 0.5 && abs(editor.frame.width - frame.width) < 0.5,
                             "\(label): temporary horizontal scrolling was not reset")
            }
        }

        // Leave room for 中 but not its spelling, accounting for the current toolbar width.
        let available = container.containerSize.width
        let glyphWidth = ("文" as NSString).size(withAttributes: [.font: editor.font!]).width
        let line1 = String(repeating: "文", count: Int((available - 10) / glyphWidth) - 1)
        editor.insertText(line1, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try await waitLayout()
        assertInline("before composition")
        compose("zhong")
        precondition(editor.markedRange().length == 5 && scroll.contentView.bounds.minX > 0,
                     "Test must overflow the single-line viewport")
        assertInline("immediate")
        try await waitLayout()
        assertInline("settled")
        compose("zhongguoren")
        try await waitLayout()
        assertInline("extended spelling")
        precondition(model.draft == line1, "Spelling must not enter the draft")
        compose("")
        editor.unmarkText()
        try await waitLayout()
        precondition(editor.string == line1 && model.draft == line1)
        assertInline("cancelled")

        compose("zhong")
        try await waitLayout()
        editor.insertText("中", replacementRange: editor.markedRange())
        try await waitLayout()
        precondition(!editor.hasMarkedText() && model.draft == line1 + "中")
        assertInline("short commit")

        // Confirm enough text to move the toolbar down, but still fit one full-width line.
        compose("zhongwenshuru")
        try await waitLayout()
        assertInline("before expansion")
        editor.insertText("中文输入", replacementRange: editor.markedRange())
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(10))
            window.contentView?.layoutSubtreeIfNeeded()
            precondition(abs(scroll.frame.height - singleLineHeight) < 1,
                         "Expansion reserved an unused text row: \(scroll.frame)")
        }
        precondition(scroll.frame.width > singleLineFrame.width + 10 && abs(scroll.contentView.bounds.minX) < 1,
                     "The toolbar must move below the text and clear horizontal scrolling")
        let expandedWidth = container.containerSize.width
        layout.ensureLayout(for: container)
        precondition(layout.usedRect(for: container).height <= singleLineHeight,
                     "The expanded field must fit the committed text without clipping")
        editor.insertText("啊", replacementRange: editor.selectedRange())
        try await waitLayout()
        precondition(abs(scroll.frame.height - singleLineHeight) < 1, "Next edit changed one-line height")

        let longText = String(repeating: "文", count: Int(expandedWidth / glyphWidth) + 2)
        editor.selectAll(nil)
        editor.insertText(line1, replacementRange: editor.selectedRange())
        try await waitLayout()
        assertInline("collapsed after expansion")
        compose("zhongwenshurushiyanhuihuanhang")
        try await waitLayout()
        assertInline("before long commit")
        editor.insertText(String(longText.dropFirst(line1.count)), replacementRange: editor.markedRange())
        try await waitLayout()
        precondition(scroll.frame.height > singleLineHeight + 10 && abs(scroll.contentView.bounds.minX) < 1,
                     "Long committed text must wrap with no horizontal offset")

        editor.selectAll(nil)
        editor.insertText("第一行", replacementRange: editor.selectedRange())
        try await waitLayout()
        // Explicit newline + IME marked text on the new empty line must also stay inside window.
        editor.insertNewlineIgnoringFieldEditor(nil)
        compose("ceshi")
        let newlineImmediateRect = editor.firstRect(forCharacterRange: editor.markedRange(), actualRange: nil)
        assertRectInsideWindow(newlineImmediateRect, label: "explicit-newline-marked-text")
        try await waitLayout()
        precondition(scroll.frame.height > singleLineHeight + 10,
                     "Composer must grow for explicit newline + marked text")
        editor.unmarkText()
        precondition(model.draft == editor.string && model.draft.hasSuffix("ceshi"),
                     "An unmark without insertText must flush the committed text")

        // Empty composer + long marked text wrapping to 2 lines must grow before commit.
        editor.selectAll(nil)
        editor.insertText("", replacementRange: editor.selectedRange())
        try await waitLayout()
        precondition(model.isComposerEmpty, "Composer should be empty before empty-compose check")
        compose(String(repeating: "pinyin ", count: 15))
        precondition(model.isComposerEmpty, "Marked text alone must not enable sending")
        let emptyImmediateRect = editor.firstRect(forCharacterRange: editor.markedRange(), actualRange: nil)
        assertRectInsideWindow(emptyImmediateRect, label: "empty-composer-long-marked")
        try await waitLayout()
        precondition(scroll.frame.height > singleLineHeight + 10,
                     "Empty composer must grow when marked text wraps before commit: \(scroll.frame.height) vs \(singleLineHeight)")
        let settledRect = editor.firstRect(forCharacterRange: editor.markedRange(), actualRange: nil)
        assertRectInsideWindow(settledRect, label: "settled-wrap-marked-text")
        let scrollScreenRect = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
        precondition(scrollScreenRect.insetBy(dx: -2, dy: -2).contains(settledRect),
                     "Wrapped IME anchor \(settledRect) must stay inside \(scrollScreenRect)")
        editor.unmarkText()

        // Expanded layout: a spelling that still fits one line must not resize the composer.
        editor.selectAll(nil)
        editor.insertText(String(repeating: "文", count: 80), replacementRange: editor.selectedRange())
        try await waitLayout()
        editor.selectAll(nil)
        let commitText = "中文输入"
        let commitWidth = (commitText as NSString).size(withAttributes: [.font: editor.font!]).width
        let fillCount = Int((container.containerSize.width - commitWidth - 10) / glyphWidth)
        editor.insertText(String(repeating: "文", count: fillCount), replacementRange: editor.selectedRange())
        try await waitLayout()
        let expandedFrame = scroll.convert(scroll.bounds, to: nil)
        precondition(expandedFrame.width > singleLineFrame.width + 10, "Composer must be expanded for this check")
        precondition(layout.usedRect(for: container).height <= singleLineHeight, "The fill must stay on one line")
        compose("zhongwenshuru")
        try await waitLayout()
        let duringComposition = scroll.convert(scroll.bounds, to: nil)
        precondition(duringComposition == expandedFrame,
                     "A temporary spelling must not resize the expanded composer: \(expandedFrame) -> \(duringComposition)")
        let expandedAnchor = editor.firstRect(forCharacterRange: editor.markedRange(), actualRange: nil)
        assertRectInsideWindow(expandedAnchor, label: "expanded-composition")
        precondition(window.convertToScreen(duringComposition).contains(expandedAnchor),
                     "expanded-composition: IME anchor outside editor")
        editor.insertText(commitText, replacementRange: editor.markedRange())
        try await waitLayout()
        precondition(!editor.hasMarkedText(), "Composition must be committed")
        precondition(scroll.convert(scroll.bounds, to: nil) == expandedFrame,
                     "Committing the shorter Chinese must leave the composer unchanged")

        try await composerMentionEditingRegression()
        print("Composer IME regression passed: inline=\(singleLineFrame), wrapped=\(scroll.frame.height)")
    }

    private static func composerMentionEditingRegression() async throws {
        let bridge = ComposerCapabilityEditor()
        let insertion = ComposerPlainTextInsertion(text: "👋abc@搜")
        var consumed: [UUID] = []
        var drafts: [String] = []
        var tags: [MessageCapabilityTag] = []
        let host = NSHostingView(rootView: ComposerTextEditor(
            height: .constant(28), isFocused: .constant(false), resetRevision: 0,
            capabilityEditor: bridge, onCapabilityTagsChanged: { tags = $0 },
            pendingTextInsertions: [insertion], consumeTextInsertions: { consumed += $0 },
            onTextChanged: { drafts.append($0) }, pasteAttachment: { _ in false },
            pasteLongText: { _ in false }, submit: {}
        ))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 28),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        guard let editor = window.firstResponder as? NSTextView else { preconditionFailure("Missing composer") }
        precondition(consumed == [insertion.id] && drafts == [insertion.text])
        let tag = MessageCapabilityTag(id: "settings", source: .askySettings, title: "Settings")
        let start = "👋abc".utf16.count
        precondition(!bridge.accept(tag), "An email-like spelling requires an explicit trigger")
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        precondition(!bridge.accept(tag, explicitStart: start), "Stale popup must respect the live caret")
        editor.setSelectedRange(NSRange(location: insertion.text.utf16.count, length: 0))
        precondition(bridge.accept(tag, explicitStart: start))
        precondition(drafts.last == "👋abc" && tags.first?.utf16Offset == start)
        precondition(editor.selectedRange().location == start + 1)
        let chips = editor.subviews.compactMap { $0 as? ComposerCapabilityTagView }
        precondition(chips.count == 1, "Attachment view must exist before layout")
        for _ in 0..<10 { editor.needsLayout = true; editor.layoutSubtreeIfNeeded() }
        precondition(chips[0].superview === editor && chips[0].frame.width > 0)
        editor.selectAll(nil)
        editor.insertText("普通文本", replacementRange: editor.selectedRange())
        precondition(chips[0].superview == nil && tags.isEmpty && !bridge.accept(tag))
        precondition(!window.isVisible && !NSApp.isActive)
    }

    static func composerBackspaceRegression(app: AppModel) async throws {
        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApp.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }

        let file = app.store.root.appending(path: "backspace.txt")
        try "attachment".write(to: file, atomically: true, encoding: .utf8)
        model.addQuote("quote", sourceMessageID: "source")
        let collapsed = model.collapsePastedTextIfNeeded(String(repeating: "文", count: 301))
        precondition(collapsed)
        model.attach(fileURL: file)
        let attachment = model.attachments.first!
        try await Task.sleep(for: .milliseconds(150))
        precondition(model.quotes.count == 1 && model.pastedTexts.count == 1 && model.attachments.count == 1)

        // Removing cards via card actions clears each draft item cleanly.
        model.removeAttachment(attachment)
        precondition(model.attachments.isEmpty)
        model.removePastedText(model.pastedTexts.first!.id)
        precondition(model.pastedTexts.isEmpty)
        model.removeQuote(model.quotes.first!.id)
        precondition(model.isComposerEmpty)
        guard let editor = window.firstResponder as? NSTextView else {
            preconditionFailure("Composer must have keyboard focus")
        }
        editor.insertText("继续", replacementRange: editor.selectedRange())
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
        window.sendEvent(event)
        precondition(model.draft == "继")
        print("Composer Backspace passed: cards removal and subsequent typing")
    }

    static func composerQuoteDismissRegression(app: AppModel) async throws {
        // 1. Verify ComposerCardMotion contract including accessibilityReduceMotion degradation.
        precondition(ComposerCardMotion.dismissScale(isVisible: true, reduceMotion: false) == 1.0,
                     "Visible quote banner must use unscaled 1.0 factor")
        precondition(ComposerCardMotion.dismissScale(isVisible: false, reduceMotion: false) < 1.0,
                     "Dismissing quote banner should gently scale down when reduceMotion is off")
        precondition(ComposerCardMotion.dismissScale(isVisible: false, reduceMotion: true) == 1.0,
                     "Reduce motion must disable dismiss scale displacement")
        precondition(ComposerCardMotion.dismissCleanupDelay(reduceMotion: true)
                     < ComposerCardMotion.dismissCleanupDelay(reduceMotion: false),
                     "Reduce motion cleanup delay must be shorter than full spring dismiss delay")

        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApp.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(350))

        guard let contentView = window.contentView,
              let editor = window.firstResponder as? NSTextView,
              let editorScroll = editor.enclosingScrollView else {
            preconditionFailure("Expected focused ComposerTextView with enclosing scroll view")
        }

        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func quotePreviewViews() -> [NSView] {
            descendants(contentView).filter { String(describing: type(of: $0)) == "QuotePreviewNSView" }
        }
        func rectInWindow(_ view: NSView) -> NSRect {
            contentView.convert(view.bounds, from: view)
        }
        func editorRect() -> NSRect {
            rectInWindow(editorScroll)
        }
        func waitForQuoteViewCount(_ expected: Int, timeoutMs: Int = 1500) async throws -> [NSView] {
            let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
            while ContinuousClock.now < deadline {
                let current = quotePreviewViews()
                if current.count == expected { return current }
                try await Task.sleep(for: .milliseconds(25))
            }
            return quotePreviewViews()
        }

        let baselineEditorRect = editorRect()

        // 2. Single quote dismissal (1 -> 0): layer-backed preview, zero editor overlap, focus preserved, clean unmount.
        model.addQuote("JSP 全称 JavaServer Pages，是 Java 生态里的服务端页面技术", sourceMessageID: "reply-1", kind: .reply)
        let singleViews = try await waitForQuoteViewCount(1)
        try await Task.sleep(for: .milliseconds(350))
        precondition(singleViews.count == 1, "Expected 1 QuotePreviewNSView for single quote, found \(singleViews.count)")
        precondition(singleViews[0].wantsLayer, "QuotePreviewNSView must be layer-backed for synchronized fade/clip")
        let singleQuoteRect = rectInWindow(singleViews[0])
        let singleEditorRect = editorRect()
        precondition(singleQuoteRect.minY >= singleEditorRect.maxY,
                     "Quote preview must stay strictly above ComposerTextEditor: quote=\(singleQuoteRect), editor=\(singleEditorRect)")
        precondition(abs(singleEditorRect.minY - baselineEditorRect.minY) < 1.0
                     && abs(singleEditorRect.height - baselineEditorRect.height) < 1.0,
                     "Adding single quote shifted ComposerTextEditor: baseline=\(baselineEditorRect), actual=\(singleEditorRect)")

        model.removeQuote(model.quotes[0].id)
        try await Task.sleep(for: .milliseconds(60))
        let midDismissEditorRect = editorRect()
        precondition(abs(midDismissEditorRect.minY - baselineEditorRect.minY) < 1.0,
                     "ComposerTextEditor shifted during quote dismiss animation: baseline=\(baselineEditorRect), mid=\(midDismissEditorRect)")
        precondition(window.firstResponder === editor, "Dismissing quote must not steal focus from ComposerTextEditor")

        let afterSingleDismiss = try await waitForQuoteViewCount(0)
        precondition(model.quotes.isEmpty, "Quotes should be empty after single-quote dismissal")
        precondition(afterSingleDismiss.isEmpty, "Dismissed QuotePreviewNSView must unmount cleanly after animation settles")
        let settledEditorRect = editorRect()
        precondition(abs(settledEditorRect.minY - baselineEditorRect.minY) < 1.0
                     && abs(settledEditorRect.height - baselineEditorRect.height) < 1.0,
                     "ComposerTextEditor did not restore baseline geometry: baseline=\(baselineEditorRect), settled=\(settledEditorRect)")

        // 3. Multi-quote dismissal (3 -> 2 -> 1 -> 0): scrollable banner down to empty.
        model.addQuote("第一条引用内容", sourceMessageID: "m-1", kind: .reply)
        model.addQuote("第二条划词引用内容", sourceMessageID: "m-2", kind: .selection)
        model.addQuote("第三条划词引用内容", sourceMessageID: "m-3", kind: .selection)
        let threeViews = try await waitForQuoteViewCount(3)
        try await Task.sleep(for: .milliseconds(350))
        precondition(model.quotes.count == 3, "Expected 3 quotes")
        precondition(threeViews.count == 3, "Expected 3 QuotePreviewNSView instances, found \(threeViews.count)")

        model.removeQuote(model.quotes.last!.id) // 3 -> 2
        let twoViews = try await waitForQuoteViewCount(2)
        precondition(model.quotes.count == 2 && twoViews.count == 2,
                     "Expected 2 quote views after 3->2 dismissal, found \(twoViews.count)")

        model.removeQuote(model.quotes.last!.id) // 2 -> 1
        let oneView = try await waitForQuoteViewCount(1)
        try await Task.sleep(for: .milliseconds(250))
        precondition(model.quotes.count == 1 && oneView.count == 1,
                     "Expected 1 quote view after 2->1 dismissal, found \(oneView.count)")
        precondition(rectInWindow(oneView[0]).minY >= editorRect().maxY,
                     "Remaining quote must stay strictly above ComposerTextEditor after 2->1 dismissal")

        model.removeQuote(model.quotes[0].id) // 1 -> 0
        let zeroViews = try await waitForQuoteViewCount(0)
        precondition(model.quotes.isEmpty && zeroViews.isEmpty,
                     "All quote views must unmount after 3->2->1->0 dismissal")
        precondition(window.firstResponder === editor, "Focus must stay on ComposerTextEditor after multi-quote dismissal")

        // 4. Quote + pasted text coexistence (quotes 1 -> 0 while media/pasted tray stays active).
        let collapsed = model.collapsePastedTextIfNeeded(String(repeating: "长文本内容", count: 100))
        precondition(collapsed, "Expected long pasted text to collapse into ComposerMediaTray")
        model.addQuote("与粘贴卡片共存的引用", sourceMessageID: "coexist-1", kind: .reply)
        let coexistViews = try await waitForQuoteViewCount(1)
        try await Task.sleep(for: .milliseconds(350))
        precondition(model.quotes.count == 1 && model.pastedTexts.count == 1 && coexistViews.count == 1)
        precondition(rectInWindow(coexistViews[0]).minY >= editorRect().maxY,
                     "Coexisting quote must stay strictly above ComposerTextEditor")

        model.removeQuote(model.quotes[0].id)
        let afterCoexistDismiss = try await waitForQuoteViewCount(0)
        precondition(model.quotes.isEmpty && model.pastedTexts.count == 1 && afterCoexistDismiss.isEmpty,
                     "Removing quote alongside media tray must cleanly dismiss quote while keeping media tray")
        precondition(abs(editorRect().minY - baselineEditorRect.minY) < 1.0,
                     "ComposerTextEditor shifted after removing quote alongside media tray")
        model.removePastedText(model.pastedTexts[0].id)
        try await Task.sleep(for: .milliseconds(200))
        precondition(model.isComposerEmpty, "Composer should be empty after clearing pasted text")

        // 5. Rapid re-add during dismissal cancels stale cleanup task.
        model.addQuote("短暂引用", sourceMessageID: "rapid-1", kind: .reply)
        _ = try await waitForQuoteViewCount(1)
        model.removeQuote(model.quotes[0].id)
        try await Task.sleep(for: .milliseconds(60))
        model.addQuote("重新添加的引用", sourceMessageID: "rapid-2", kind: .reply)
        try await Task.sleep(for: .milliseconds(450))
        precondition(model.quotes.count == 1 && quotePreviewViews().count == 1,
                     "Rapid re-add during dismissal must keep the new quote mounted")
        model.removeQuote(model.quotes[0].id)
        let afterRapidDismiss = try await waitForQuoteViewCount(0)
        precondition(model.quotes.isEmpty && afterRapidDismiss.isEmpty)

        print("Composer quote dismiss regression passed (reduceMotion, 1->0, 3->2->1->0, media coexist, rapid re-add)")
    }

    static func midRunSendRegression(app: AppModel) async throws {
        actor ScriptedTurns {
            enum Step: Sendable {
                case immediate(NativeCompletion)
                case gated(NativeCompletion)
            }
            private var steps: [Step]
            private(set) var requests: [JSONValue] = []
            private var startedContinuation: AsyncStream<Int>.Continuation?
            private var gateWaiter: CheckedContinuation<Void, Never>?
            private var gateReleased = false

            init(_ steps: [Step]) { self.steps = steps }

            func setStartedSink(_ sink: AsyncStream<Int>.Continuation) {
                startedContinuation = sink
            }

            func releaseGate() {
                if let waiter = gateWaiter {
                    gateWaiter = nil
                    waiter.resume()
                } else {
                    gateReleased = true
                }
            }

            func respond(_ request: URLRequest, delta: @Sendable (String) -> Void) async throws -> NativeCompletion {
                let body = try JSONDecoder().decode(JSONValue.self, from: request.httpBody ?? Data())
                requests.append(body)
                let index = requests.count
                let step = steps.removeFirst()
                startedContinuation?.yield(index)
                switch step {
                case .immediate(let reply):
                    if !reply.text.isEmpty { delta(reply.text) }
                    return reply
                case .gated(let reply):
                    if gateReleased {
                        gateReleased = false
                    } else {
                        await withCheckedContinuation { gateWaiter = $0 }
                    }
                    try Task.checkCancellation()
                    if !reply.text.isEmpty { delta(reply.text) }
                    return reply
                }
            }
        }

        let (toolStarted, toolStartedSink) = AsyncStream<Void>.makeStream()
        let (toolResume, toolResumeSink) = AsyncStream<Void>.makeStream()
        let (modelStarted, modelStartedSink) = AsyncStream<Int>.makeStream()

        let searchCall1: JSONValue = [
            "id": "call_baidu",
            "type": "function",
            "function": ["name": "web_search", "arguments": "{\"query\":\"百度\"}"]
        ]
        let searchCall2: JSONValue = [
            "id": "call_bytedance",
            "type": "function",
            "function": ["name": "web_search", "arguments": "{\"query\":\"字节跳动\"}"]
        ]
        let script = ScriptedTurns([
            // The fast lookup must return while the first lookup is held.
            .immediate(NativeCompletion(text: "查一下百度现在的实际处境再聊。", calls: [searchCall1])),
            .immediate(NativeCompletion(text: "下面来看看你刚问的字节，我先查一下。", calls: [searchCall2])),
            .immediate(NativeCompletion(text: "字节起来主要是靠移动信息流和推荐算法。")),
            .immediate(NativeCompletion(text: "百度现在掉队主要是移动转型慢和搜索广告承压。")),
            .gated(NativeCompletion(text: "这是第一个问题的回答。")),
            .immediate(NativeCompletion(text: "第二个问题的回答。")),
            .immediate(NativeCompletion(text: "第三个问题的回答。")),
            .gated(NativeCompletion(text: "不会被发出的回答。"))
        ])
        await script.setStartedSink(modelStartedSink)

        let webTool = ToolDefinition(name: "web_search", summary: "search", source: .web,
                                     effect: .read, confirmation: .never, externallyExposable: false)
        let storage = AgentSessionStorage(root: app.store.root.appending(path: "runtime"))
        let host = AgentHost(
            launcher: {
                NativeRuntime(storage: storage, client: NativeModelClient(transport: { request, delta in
                    try await script.respond(request, delta: delta)
                }))
            },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "secret") },
            toolsProvider: { [webTool] },
            toolHandler: { request in
                if request.arguments["query"]?.stringValue == "百度" {
                    toolStartedSink.yield(())
                    for await _ in toolResume { break }
                }
                return ExecutionResult(requestID: request.requestID, status: .completed, output: ["results": []])
            }
        )
        app.modelConfiguration = ModelConfiguration(baseURL: URL(string: "https://example.test/v1")!,
                                                    modelName: "mock", credentialRef: "mock-key")
        app.replaceAgentForTesting(host)
        defer { Task { await host.shutdown() } }

        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApplication.shared.windows.last { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(350))

        func pressReturn() {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            window.sendEvent(event)
        }

        func waitUntil(_ condition: () -> Bool) async throws {
            for _ in 0..<200 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            preconditionFailure("Timed out waiting for mid-run send condition")
        }

        guard let editor = window.firstResponder as? NSTextView else {
            preconditionFailure("Expected focused ComposerTextView")
        }

        precondition(model.composerPrimaryAction == .send(enabled: false), "Idle empty composer must show disabled Send")

        // 1. Mid-run send during tool execution: Turn 2 finishes before Turn 1
        editor.insertText("我很好奇百度为啥现在不行了", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(80))
        precondition(model.composerPrimaryAction == .send(enabled: true), "Idle non-empty composer must show enabled Send")
        pressReturn()
        for await _ in toolStarted { break }
        try await waitUntil { model.isRunning && model.items.contains { $0.kind == .toolNarration } }
        try await Task.sleep(for: .milliseconds(120))
        precondition(model.composerPrimaryAction == .stop,
                     "Empty composer while running must show Stop button")

        editor.insertText("也好奇字节是怎么起来的", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(120))
        precondition(model.isRunning && model.canSend)
        precondition(model.composerPrimaryAction == .send(enabled: true),
                     "Non-empty composer while running must switch button to Send")

        pressReturn()
        try await Task.sleep(for: .milliseconds(120))
        precondition(model.isComposerEmpty, "Mid-run send must clear composer")
        precondition(model.items.contains { $0.kind == .user && $0.text == "也好奇字节是怎么起来的" },
                     "Mid-run user message must appear immediately in transcript")
        precondition(model.composerPrimaryAction == .stop,
                     "Clearing composer after mid-run send must restore Stop button while still running")
        // Pressing Return on an empty composer while running must NOT stop generation.
        pressReturn()
        try await Task.sleep(for: .milliseconds(80))
        precondition(model.isRunning, "Return on empty composer while running must not cancel generation")

        window.contentView?.layoutSubtreeIfNeeded()
        try await waitUntil { model.items.last?.text == "字节起来主要是靠移动信息流和推荐算法。" }
        precondition(model.activeLanes.count == 1)
        toolResumeSink.yield(())
        try await waitUntil { !model.isRunning && !model.isCleaningHistory }
        let requests = await script.requests
        precondition(requests.count == 4)
        let dialogue = model.items.filter { $0.kind == .user || $0.kind == .toolNarration || $0.kind == .assistant }.map(\.text)
        precondition(dialogue == [
            "我很好奇百度为啥现在不行了", "查一下百度现在的实际处境再聊。",
            "也好奇字节是怎么起来的", "下面来看看你刚问的字节，我先查一下。",
            "字节起来主要是靠移动信息流和推荐算法。", "百度现在掉队主要是移动转型慢和搜索广告承压。"
        ])
        let handoff = requests[1]["messages"]?.arrayValue ?? []
        precondition(handoff.contains { $0["content"]?.stringValue?.contains("parallel-lane-start") == true })
        let closing = requests[3]["messages"]?.arrayValue ?? []
        precondition(closing.last?["content"]?.stringValue?.contains("接回本轮主题") == true)

        // Rapid independent messages must stay separate even while a slow response is pending.
        var modelIterator = modelStarted.makeAsyncIterator()
        for _ in 0..<4 { _ = await modelIterator.next() }

        editor.insertText("第一个独立问题", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(80))
        model.send()
        let req5 = await modelIterator.next()
        precondition(req5 == 5)

        editor.insertText("第二个紧接的问题", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(80))
        model.send()
        try await Task.sleep(for: .milliseconds(80))
        editor.insertText("第三个独立问题", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(80))
        model.send()
        try await waitUntil { model.items.last?.text == "第三个问题的回答。" }
        precondition(model.activeLanes.count == 1)
        await script.releaseGate()
        _ = await modelIterator.next()
        _ = await modelIterator.next()
        try await waitUntil { !model.isRunning && !model.isCleaningHistory }
        let stored = ConversationStore(app.store).timeline(limit: 40)
        for text in ["第二个紧接的问题", "第三个独立问题"] {
            precondition(stored.filter { $0.role == "user" && $0.text == text }.count == 1)
        }
        let answers = model.items.filter { $0.kind == .assistant }.map(\.text)
        precondition(answers.suffix(3) == ["第二个问题的回答。", "第三个问题的回答。", "这是第一个问题的回答。"])

        // Explicit stop discards the pending draft.
        editor.insertText("会被停止的问题", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(80))
        model.send()
        let req8 = await modelIterator.next()
        precondition(req8 == 8)
        model.stop()
        try await waitUntil { !model.isRunning }
        await script.releaseGate()
        precondition(model.items.last?.kind == .notice)
        print("Mid-run Send, independent replies, topic handoff and Stop passed")
    }

    static func inlineTagAlignmentRegression(app: AppModel, capturePath: String?) async throws {
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Inline tag alignment")
        let imgFile = app.store.root.appending(path: "粘贴图片.png")
        let thumbImg = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            NSColor.darkGray.setFill()
            rect.fill()
            return true
        }
        if let tiff = thumbImg.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: imgFile)
        }
        let att = AttachmentRef(id: "img1", kind: .image, path: imgFile.path, mimeType: "image/png", byteSize: 1024, temporary: true)
        let pasted = MessagePastedText(id: "p1", text: String(repeating: "文", count: 4784))
        let segments: [MessageSegment] = [
            .attachment(id: att.id),
            .text("你好"),
            .pastedText(id: pasted.id),
            .text("卢卡斯放你那师范路口三分撒按时克利夫兰那算了反馈三联疗法你看")
        ]
        let presentation = MessagePresentation(quotes: [], pastedTexts: [pasted], segments: segments)
        let prompt = MessagePresentation.promptText(segments: segments, quotes: [], attachments: [att], pastedTexts: [pasted])
        try store.append(conversationID: cid, role: "user", text: prompt, attachments: [att], presentation: presentation)

        let soloPresentation = MessagePresentation(quotes: [], pastedTexts: [pasted], segments: [.pastedText(id: pasted.id)])
        try store.append(conversationID: cid, role: "user", text: "[粘贴文本 1]", attachments: [], presentation: soloPresentation)

        let model = AgentModel(app: app)
        await model.open(cid)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApp.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(700))

        if let capturePath {
            if let rep = window.contentView?.bitmapImageRepForCachingDisplay(in: window.contentView!.bounds) {
                window.contentView?.cacheDisplay(in: window.contentView!.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try png.write(to: URL(filePath: capturePath))
                }
            }
        }
        print("Sent message deck presentation rendered cleanly")
    }

    static func bubbleWidthPreview(app: AppModel) async throws {
        let sample = "给你这条消息贴了个 💬，表示要发短信这件事。"
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Bubble width")
        try store.append(conversationID: cid, role: "user", text: "发短信")
        try store.append(conversationID: cid, role: "assistant", text: sample)
        let model = AgentModel(app: app)
        await model.open(cid)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApplication.shared.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        func texts(_ node: NSView) -> [NSTextView] {
            (node as? NSTextView).map { [$0] } ?? node.subviews.flatMap(texts)
        }
        try await Task.sleep(for: .milliseconds(600))
        let reply = texts(window.contentView!).first { $0.string == sample }!
        let question = texts(window.contentView!).first { $0.string == "发短信" }!
        precondition(question.bounds.width < 60, "Short user messages must also hug their text in the trailing HStack")
        precondition(reply.bounds.width < 380, "Short reply must not stretch to the available 460 pt")
        precondition(reply.bounds.height < 40, "The supplied short reply must stay on one line")
        let surface = window.contentView!
        let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
        surface.cacheDisplay(in: surface.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/bubble-width-chat.png"))

        // Capture the running typing indicator for visual alignment review.
        model.beginResponse(taskID: "typing-alignment")
        try await Task.sleep(for: .milliseconds(350))
        window.contentView?.layoutSubtreeIfNeeded()
        let typingBitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
        surface.cacheDisplay(in: surface.bounds, to: typingBitmap)
        try typingBitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/typing-bubble-alignment.png"))
        model.finishTask(conversationID: cid)

        for width: CGFloat in [280, 460] {
            for content in [sample, "**粗体**、`code` 和 💬", String(repeating: "长回复需要正常换行。", count: 12)] {
                let hosted = NSHostingView(rootView: ChatReplyView(text: content)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
                let fixture = NSWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: 500),
                    styleMask: [.borderless], backing: .buffered, defer: false)
                fixture.contentView = hosted
                fixture.orderFront(nil)
                try await Task.sleep(for: .milliseconds(120))
                hosted.layoutSubtreeIfNeeded()
                let text = texts(hosted).first!
                let used = text.layoutManager!.usedRect(for: text.textContainer!)
                precondition(text.bounds.width <= width + 1, "Text must respect the offered maximum")
                precondition(used.width <= text.bounds.width + 1 && used.height <= text.bounds.height,
                    "Rich text and wrapped lines must not clip")
                if content.count > 100 {
                    precondition(text.bounds.height > 40, "Long replies must wrap")
                } else if content.contains("粗体") {
                    precondition(text.bounds.width < 200, "Styled short replies must also hug their content")
                }
                fixture.orderOut(nil)
            }
        }
        // A minimum-width marker must not claim half the width of a long list item.
        let listSample = """
        - 各家渠道对 Astra 的报价差异不小（有 $2/$10 的分档报价，也有 $10/$50 的官方价），我按 OpenAI 官方的挂牌价讲；第三方聚合平台的价格会随缓存、长上下文档位变化。
        - 9 月之后又陆续出了 Sol、Luna、6.1 Sol、6.1 Terra 和 11 月初的网络安全专项 GPT-6 Cyber。11 月是否还有更新的通用旗舰，我这次没检索到可靠信息，不替你打包票。
        """
        for width: CGFloat in [280, 460] {
            for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
                let content = listSample + "\n\n98. 编号正文需要使用标记之外的可用宽度。\n99. 第二项\n100. 三位编号\n     - 嵌套正文\n"
                let hosted = NSHostingView(rootView: ChatMarkdownView(text: content)
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(scheme == .dark ? Color(white: 0.15) : .white)
                    .environment(\.colorScheme, scheme))
                let fixture = NSWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: 760),
                    styleMask: [.borderless], backing: .buffered, defer: false)
                fixture.contentView = hosted
                fixture.orderFront(nil)
                defer { fixture.orderOut(nil) }
                try await Task.sleep(for: .milliseconds(180))
                hosted.layoutSubtreeIfNeeded()
                let views = texts(hosted)
                let path = "build/list-width-\(Int(width))-\(name).png"
                let bitmap = hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds)!
                hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: path))
                let paragraph = views.first { $0.string.hasPrefix("各家渠道") }!
                let frame = paragraph.convert(paragraph.bounds, to: hosted)
                print("List width \(width) \(name): body x=\(frame.minX), width=\(frame.width)")
                precondition(frame.minX <= 50, "Bullet must not consume half the paragraph width")
                precondition(frame.width >= width - 70, "Long list prose must use the remaining width")
                let nested = views.first { $0.string == "嵌套正文" }!
                let nestedFrame = nested.convert(nested.bounds, to: hosted)
                precondition(nestedFrame.minX > frame.minX && nestedFrame.minX < 100,
                    "Nested lists must add only one marker column")
                let ordered = views.filter { ["98.", "99.", "100."].contains($0.string) }
                precondition(ordered.count == 3)
                let rightEdges = ordered.map { $0.convert($0.bounds, to: hosted).maxX }
                precondition(rightEdges.max()! - rightEdges.min()! <= 1, "Number markers must stay right-aligned")
                for text in views {
                    let used = text.layoutManager!.usedRect(for: text.textContainer!)
                    precondition(used.width <= text.bounds.width + 1 && used.height <= text.bounds.height,
                        "List text and markers must not clip")
                }
            }
        }
        // Verify unordered & ordered list markers share the exact first-line baseline with both plain CJK,
        // direct links, and source-badged lines (reproducing the reported screenshot structure).
        let bulletAlignmentSample = """
        主要几个入口：

        - 搜索引擎：https://www.baidu.com [来源](https://www.baidu.com)
        - 百度智能云 / AI 开放平台：https://cloud.baidu.com
        - 百度开发者中心：https://developer.baidu.com [来源](https://developer.baidu.com)

        1. 有序首项：https://www.baidu.com [来源](https://www.baidu.com)
        2. 第二项纯中文换行验证，确保有序编号也与首行基线对齐。
        """
        for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
            let hosted = NSHostingView(rootView: ChatMarkdownView(text: bulletAlignmentSample)
                .padding(.horizontal, AgentLayout.messageHorizontalInset).padding(.vertical, AgentLayout.messageVerticalInset)
                .background(scheme == .dark ? Color(white: 0.18) : Color(white: 0.94), in: RoundedRectangle(cornerRadius: AgentLayout.bubbleCornerRadius))
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(scheme == .dark ? Color(white: 0.12) : Color(white: 0.96))
                .environment(\.colorScheme, scheme))
            let fixture = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 460, height: 420),
                styleMask: [.borderless], backing: .buffered, defer: false)
            fixture.contentView = hosted
            fixture.orderFront(nil)
            defer { fixture.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(220))
            hosted.layoutSubtreeIfNeeded()
            let bitmap = hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds)!
            hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/list-alignment-\(name).png"))
            let selectableViews = texts(hosted).compactMap { $0 as? ChatSelectableTextView }
            func baselineY(_ view: ChatSelectableTextView) -> CGFloat {
                let rect = view.convert(view.bounds, to: nil)
                return rect.maxY - view.firstBaselineOffsetFromTop
            }
            let bullets = selectableViews.filter { $0.textStorage?.attribute(.chatSelectionText, at: 0, effectiveRange: nil) as? String == "•" }
            let itemPrefixes = ["搜索引擎", "百度智能云", "百度开发者中心"]
            precondition(bullets.count == itemPrefixes.count, "Expected \(itemPrefixes.count) bullets, got \(bullets.count)")
            let sortedBullets = bullets.sorted { baselineY($0) > baselineY($1) }
            for (bulletView, prefix) in zip(sortedBullets, itemPrefixes) {
                let bodyView = selectableViews.first { $0.string.hasPrefix(prefix) }!
                let delta = abs(baselineY(bulletView) - baselineY(bodyView))
                print("List alignment \(name) [\(prefix)]: bulletY=\(baselineY(bulletView)), bodyY=\(baselineY(bodyView)), delta=\(delta)")
                precondition(delta <= 1.5, "Bullet must share first-line baseline with '\(prefix)' (delta=\(delta))")
            }
            for (marker, prefix) in [("1.", "有序首项"), ("2.", "第二项纯中文")] {
                let numView = selectableViews.first { $0.string == marker }!
                let bodyView = selectableViews.first { $0.string.hasPrefix(prefix) }!
                let delta = abs(baselineY(numView) - baselineY(bodyView))
                print("Ordered alignment \(name) [\(marker)]: numY=\(baselineY(numView)), bodyY=\(baselineY(bodyView)), delta=\(delta)")
                precondition(delta <= 1.5, "Numbered marker '\(marker)' must share first-line baseline (delta=\(delta))")
            }
        }
        print("Bubble widths passed: actual chat screenshot, short Chinese/emoji, styled text, long wrapping, bullet/numbered/nested lists in light/dark at 280/460 pt")
    }

    static func tableFadePreview(app: AppModel) async throws {
        let fitting = ChatTableScrollFade.resolve(visibleMinX: 0, visibleMaxX: 460, contentMinX: 0, contentMaxX: 320)
        precondition(fitting == ChatTableScrollFade(leading: 0, trailing: 0), "Non-overflowing tables must not fade")
        let start = ChatTableScrollFade.resolve(visibleMinX: 0, visibleMaxX: 460, contentMinX: 0, contentMaxX: 600)
        precondition(start == ChatTableScrollFade(leading: 0, trailing: 1), "Unscrolled wide tables must fade only trailing edge")
        let middle = ChatTableScrollFade.resolve(visibleMinX: 70, visibleMaxX: 530, contentMinX: 0, contentMaxX: 600)
        precondition(middle == ChatTableScrollFade(leading: 1, trailing: 1), "Mid-scrolled wide tables must fade both edges")
        let end = ChatTableScrollFade.resolve(visibleMinX: 140, visibleMaxX: 600, contentMinX: 0, contentMaxX: 600)
        precondition(end == ChatTableScrollFade(leading: 1, trailing: 0), "End-scrolled wide tables must clear trailing fade")
        let subpixel = ChatTableScrollFade.resolve(visibleMinX: 0.3, visibleMaxX: 599.7, contentMinX: 0, contentMaxX: 600)
        precondition(subpixel == ChatTableScrollFade(leading: 0, trailing: 0), "Sub-pixel rounding must not trigger edge fades")
        let ramp = ChatTableScrollFade.resolve(visibleMinX: 0, visibleMaxX: 595.5, contentMinX: 0, contentMaxX: 600)
        precondition(abs(ramp.trailing - 0.5) < 0.01 && ramp.leading == 0, "Fade must ramp smoothly over the final 8 pt")

        var lock = ChatTableScrollAxisLock()
        precondition(lock.evaluate(dx: 0, dy: 0, phase: .mayBegin, momentumPhase: []) == .passThrough)
        precondition(lock.evaluate(dx: 0, dy: 0, phase: .began, momentumPhase: []) == .passThrough)
        precondition(lock.evaluate(dx: -8, dy: -1, phase: .changed, momentumPhase: []) == .lockHorizontal)
        precondition(lock.evaluate(dx: -2, dy: -3, phase: .changed, momentumPhase: []) == .lockHorizontal,
            "Mid-gesture vertical wobble must stay locked to horizontal")
        precondition(lock.evaluate(dx: 0, dy: 2, phase: .changed, momentumPhase: []) == .lockHorizontal,
            "Pausing or reversing horizontally must not leak vertical scroll")
        precondition(lock.evaluate(dx: 0, dy: 0, phase: .ended, momentumPhase: []) == .lockHorizontal)
        precondition(lock.evaluate(dx: -3, dy: -2, phase: [], momentumPhase: .changed) == .lockHorizontal,
            "Momentum after a horizontal swipe must also strip vertical drift")
        precondition(lock.evaluate(dx: 0, dy: 0, phase: [], momentumPhase: .ended) == .lockHorizontal)
        precondition(!lock.isTrackingHorizontal, "Axis lock must reset after momentum ends")
        precondition(lock.evaluate(dx: -1, dy: -8, phase: .began, momentumPhase: []) == .passThrough)
        precondition(lock.evaluate(dx: -6, dy: -2, phase: .changed, momentumPhase: []) == .passThrough,
            "Vertical gestures over a table must stay unlocked for transcript scrolling")
        precondition(lock.evaluate(dx: 0, dy: -4, phase: [], momentumPhase: []) == .passThrough,
            "Pure vertical discrete wheel must pass through to transcript")
        precondition(lock.evaluate(dx: -10, dy: -2, phase: [], momentumPhase: []) == .lockHorizontal,
            "Horizontal discrete wheel must strip vertical noise")

        let wideTable = """
        | 模型 | 输入 | 输出（含思考 token） | 缓存读取 | 上下文窗口 |
        | --- | --- | --- | --- | --- |
        | **Gemini 4 Hydrogen** | $1.50 | $7.50 | $0.375 | 1M |
        | **Gemini 4 Carbon**（到 11/30） | $2.00 | $10.00 | $0.50 | 1M |
        | **Gemini 4 Carbon**（12/1 起） | $4.00 | $20.00 | $1.00 | 1M |
        | **Gemini 4 Neon** | $3.00 | $15.00 | $0.75 | 1M |

        | 功能 | 状态 |
        | --- | --- |
        | Markdown | 支持 |
        """

        func scrollViews(_ node: NSView) -> [NSScrollView] {
            var list: [NSScrollView] = []
            if let scroll = node as? NSScrollView { list.append(scroll) }
            for subview in node.subviews { list.append(contentsOf: scrollViews(subview)) }
            return list
        }

        func textViews(_ node: NSView) -> [ChatSelectableTextView] {
            var list: [ChatSelectableTextView] = []
            if let text = node as? ChatSelectableTextView { list.append(text) }
            for subview in node.subviews { list.append(contentsOf: textViews(subview)) }
            return list
        }

        func observerViews(_ node: NSView) -> [ChatTableScrollObserver.ObserverView] {
            var list: [ChatTableScrollObserver.ObserverView] = []
            if let observer = node as? ChatTableScrollObserver.ObserverView { list.append(observer) }
            for subview in node.subviews { list.append(contentsOf: observerViews(subview)) }
            return list
        }

        func makeTrackpadScroll(dx: Double, dy: Double, phase: Int64) -> NSEvent {
            let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0)!
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: dy)
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: dx)
            cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: dy)
            cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: dx)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            cg.timestamp = DispatchTime.now().uptimeNanoseconds
            return NSEvent(cgEvent: cg)!
        }

        // Verify in the real Agent chat window (nested inside the vertical transcript ScrollView + Liquid Glass).
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Table horizontal fade")
        try store.append(conversationID: cid, role: "user", text: "对比一下几个模型的价格")
        try store.append(conversationID: cid, role: "assistant", text: wideTable)
        let model = AgentModel(app: app)
        await model.open(cid)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        NSApplication.shared.activate(ignoringOtherApps: true)
        controller.show()
        let chatWindow = NSApplication.shared.windows.last { $0.title == "Asky AI" && $0.isVisible }!
        chatWindow.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(700))
        let chatScrolls = scrollViews(chatWindow.contentView!).filter {
            ($0.documentView?.bounds.width ?? 0) > $0.documentVisibleRect.width + 5
        }
        precondition(!chatScrolls.isEmpty, "Real chat window must host the horizontally overflowing table ScrollView")
        let cellText = textViews(chatScrolls[0]).first { $0.string.contains("Gemini 4 Hydrogen") }!
        cellText.setSelectedRange(NSRange(location: 0, length: 6))
        precondition(cellText.selectedRange().length == 6, "Table cells inside masked ScrollView must remain selectable")
        cellText.setSelectedRange(NSRange(location: 0, length: 0))
        let surface = chatWindow.contentView!
        let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
        surface.cacheDisplay(in: surface.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/table-fade-chat.png"))
        chatWindow.close()

        // Verify horizontal table swipes with vertical wobble never jitter the enclosing transcript ScrollView.
        let tallID = try store.create(title: "Table horizontal stability")
        let fillerTop = String(repeating: "上文段落，用来让外层对话流具备上下滚动空间。\n\n", count: 6)
        let fillerBottom = String(repeating: "下文段落，用来验证表上垂直滚动仍可正常驱动外层对话流。\n\n", count: 6)
        try store.append(conversationID: tallID, role: "user", text: "对比一下几个模型的价格")
        try store.append(conversationID: tallID, role: "assistant", text: fillerTop + wideTable + "\n\n" + fillerBottom)
        let tallModel = AgentModel(app: app)
        await tallModel.open(tallID)
        let tallController = AgentWindowController(model: tallModel, presentation: WindowPresentation())
        NSApplication.shared.activate(ignoringOtherApps: true)
        tallController.show()
        let tallWindow = NSApplication.shared.windows.last { $0.title == "Asky AI" && $0.isVisible }!
        tallWindow.makeKeyAndOrderFront(nil)
        defer { tallWindow.close() }
        try await Task.sleep(for: .milliseconds(1100))
        let tallTableScroll = scrollViews(tallWindow.contentView!).last {
            ($0.documentView?.bounds.width ?? 0) > $0.documentVisibleRect.width + 5
        }!
        let outerScroll = tallTableScroll.enclosingScrollView!
        let observer = observerViews(tallTableScroll).first!
        let tallCell = textViews(tallTableScroll).first { $0.string.contains("Gemini 4 Hydrogen") }!
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: outerScroll)
        let tableInDoc = outerScroll.documentView!.convert(tallTableScroll.bounds, from: tallTableScroll)
        let startOuterY = max(0, tableInDoc.midY - outerScroll.contentView.bounds.height / 2)
        outerScroll.contentView.scroll(to: NSPoint(x: 0, y: startOuterY))
        outerScroll.reflectScrolledClipView(outerScroll.contentView)
        try await Task.sleep(for: .milliseconds(150))

        func dispatchFiltered(_ event: NSEvent) {
            if !observer.consumeScrollEvent(event, hitView: tallCell) {
                tallCell.scrollWheel(with: event)
            }
        }
        // Swipe to the right edge (overscroll) and immediately swipe back with realistic vertical wobble.
        dispatchFiltered(makeTrackpadScroll(dx: 0, dy: 0, phase: 128))
        for i in 0..<24 {
            let phase: Int64 = i == 0 ? 1 : (i == 23 ? 4 : 2)
            dispatchFiltered(makeTrackpadScroll(dx: i == 23 ? 0 : -10, dy: 0, phase: phase))
            try await Task.sleep(for: .milliseconds(12))
        }
        precondition(tallTableScroll.documentVisibleRect.minX > 40, "Horizontal table swipe must scroll the table")
        let wobble: [(Double, Double)] = [
            (8, -1), (8, -2), (6, -3), (4, -3), (2, -3), (1, -3),
            (6, 2), (8, 3), (4, 3), (2, 3), (1, 3), (8, -2), (0, 0)
        ]
        dispatchFiltered(makeTrackpadScroll(dx: 0, dy: 0, phase: 128))
        for (i, delta) in wobble.enumerated() {
            let phase: Int64 = i == 0 ? 1 : (i == wobble.count - 1 ? 4 : 2)
            dispatchFiltered(makeTrackpadScroll(dx: delta.0, dy: delta.1, phase: phase))
            try await Task.sleep(for: .milliseconds(16))
            precondition(abs(outerScroll.contentView.bounds.origin.y - startOuterY) < 0.01,
                "Horizontal table swipe must not jitter outer transcript vertically: expected \(startOuterY), got \(outerScroll.contentView.bounds.origin.y)")
        }
        try await Task.sleep(for: .milliseconds(180))
        precondition(abs(outerScroll.contentView.bounds.origin.y - startOuterY) < 0.01,
            "Ending a horizontal table swipe must not trigger vertical transcript momentum: expected \(startOuterY), got \(outerScroll.contentView.bounds.origin.y)")
        // Verify vertical scrolling over the table still scrolls the enclosing transcript.
        dispatchFiltered(makeTrackpadScroll(dx: 0, dy: 0, phase: 128))
        for i in 0..<6 {
            let phase: Int64 = i == 0 ? 1 : (i == 5 ? 4 : 2)
            dispatchFiltered(makeTrackpadScroll(dx: 0, dy: i == 5 ? 0 : -12, phase: phase))
            try await Task.sleep(for: .milliseconds(16))
        }
        precondition(outerScroll.contentView.bounds.origin.y > startOuterY + 10,
            "Vertical scrolling over a wide table must still scroll the outer transcript")

        for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
            let content = VStack(alignment: .leading, spacing: 0) {
                ChatMarkdownView(text: wideTable)
            }
            .padding(.horizontal, AgentLayout.messageHorizontalInset)
            .padding(.vertical, AgentLayout.messageVerticalInset)
            .frame(width: 496, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: AgentLayout.bubbleCornerRadius).fill(scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.06)))
            .padding(20)
            .frame(width: 536, height: 360, alignment: .topLeading)
            .background(scheme == .dark ? Color(white: 0.14) : Color(white: 0.94))
            .environment(\.colorScheme, scheme)

            let hosted = NSHostingView(rootView: content)
            let window = NSWindow(contentRect: NSRect(x: 160, y: 200, width: 536, height: 360),
                styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = hosted
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(350))
            hosted.layoutSubtreeIfNeeded()

            let scrolls = scrollViews(hosted).filter { ($0.documentView?.bounds.width ?? 0) > $0.documentVisibleRect.width + 5 }
            precondition(!scrolls.isEmpty, "Wide table must overflow horizontally in \(name) mode")
            let wideScroll = scrolls[0]
            let maxX = max(0, (wideScroll.documentView?.bounds.width ?? 0) - wideScroll.documentVisibleRect.width)
            print("Table fade \(name): docWidth=\(wideScroll.documentView?.bounds.width ?? 0), visibleWidth=\(wideScroll.documentVisibleRect.width), maxX=\(maxX)")

            func capture(_ suffix: String) throws {
                let proc = Process()
                proc.executableURL = URL(filePath: "/usr/sbin/screencapture")
                proc.arguments = ["-x", "-o", "-l", String(window.windowNumber), "build/table-fade-\(name)-\(suffix).png"]
                try proc.run(); proc.waitUntilExit()
                precondition(proc.terminationStatus == 0)
            }

            try capture("start")

            wideScroll.contentView.scroll(to: NSPoint(x: maxX * 0.5, y: 0))
            wideScroll.reflectScrolledClipView(wideScroll.contentView)
            try await Task.sleep(for: .milliseconds(250))
            try capture("mid")

            wideScroll.contentView.scroll(to: NSPoint(x: maxX, y: 0))
            wideScroll.reflectScrolledClipView(wideScroll.contentView)
            try await Task.sleep(for: .milliseconds(250))
            try capture("end")
        }
        print("Table fade preview passed: real chat window, table selection, and light/dark start, mid, and end states")
    }

    static func codeTableBubblesPreview(app: AppModel) async throws {
        let sample = """
        不一定。正文、代码块和表格可以放在同一个气泡里；我分开发消息，才会拆成多个气泡。
        这条就是示范：

        ```typescript
        const name = "Niall";
        ```

        | 内容 | 位置 |
        | --- | --- |
        | 代码块 | 这个气泡 |
        | 表格 | 也是这个气泡 |

        ```swift
        struct Greeting {
            let target: String
            func render(count: Int) -> String {
                // Syntax highlight check
                return "Hello, \\(target) x\\(count)"
            }
        }
        ```
        """
        let parts = AgentMessageSplit.split(sample)
        precondition(parts.count == 4, "Expected prose + ts code + table + swift code = 4 bubbles, got \(parts.count)")
        precondition(ChatMarkdownView.isStandaloneCodeBlock(parts[1]), "TypeScript bubble must be detected as standalone code block")
        precondition(!ChatMarkdownView.isStandaloneCodeBlock(parts[2]), "Table bubble must not be detected as standalone code block")
        precondition(ChatMarkdownView.isStandaloneCodeBlock(parts[3]), "Swift bubble must be detected as standalone code block")

        for (name, scheme) in [("dark", ColorScheme.dark), ("light", .light)] {
            let content = VStack(alignment: .leading, spacing: AgentLayout.linkedBubbleSpacing) {
                ForEach(Array(parts.enumerated()), id: \.offset) { index, text in
                    let grouping = ChatBubbleGrouping(connectsAbove: index > 0, connectsBelow: index < parts.count - 1)
                    let shape = grouping.shape(for: .leading)
                    ChatMarkdownView(text: text)
                        .environment(\.chatMarkdownInBubble, true)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, AgentLayout.messageHorizontalInset)
                        .padding(.vertical, AgentLayout.messageVerticalInset)
                        .background {
                            shape.fill(SolidWindowPalette.chatBubble(scheme))
                        }
                        .frame(maxWidth: AgentLayout.assistantBubbleMaxWidth, alignment: .leading)
                }
            }
            .padding(20)
            .frame(width: 560, height: 520, alignment: .topLeading)
            .background(SolidWindowPalette.windowBackground(scheme))
            .environment(\.colorScheme, scheme)

            let hosted = NSHostingView(rootView: content)
            hosted.frame = NSRect(x: 0, y: 0, width: 560, height: 520)
            let window = NSWindow(contentRect: NSRect(x: 160, y: 200, width: 560, height: 520),
                styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = hosted
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(350))
            hosted.layoutSubtreeIfNeeded()

            guard let rep = hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds) else {
                preconditionFailure("Failed to allocate bitmap rep")
            }
            hosted.cacheDisplay(in: hosted.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                preconditionFailure("Failed to encode PNG")
            }
            try png.write(to: URL(filePath: "build/code-table-bubbles-\(name).png"))
        }
        print("Code & table bubbles preview passed: 4 split bubbles rendered in dark and light modes")
    }

    static func sourcesPreview() async throws {
        precondition(ChatSourceTextView.badgeLabel(name: "Cognition", count: 2) == "Cognition +1")
        precondition(ChatSourceTextView.badgeLabel(name: "Kimi", count: 4) == "Kimi +3")
        precondition(ChatSourceTextView.badgeLabel(name: "Kimi", count: 1) == "Kimi")
        precondition(ChatSourceTextView.isCitation("[12]"))
        precondition(ChatSourceTextView.isCitation("来源"))
        precondition(ChatSourceTextView.isCitation("来源1"))
        precondition(ChatSourceTextView.isCitation("来源：虎嗅"))
        precondition(ChatSourceTextView.isCitation("source: Reuters"))
        precondition(ChatSourceTextView.isCitation("参考"))
        precondition(!ChatSourceTextView.isCitation("打开官网"))
        precondition(!ChatSourceTextView.isCitation("参考文档"))
        precondition(!ChatSourceTextView.isCitation("https://www.baidu.com"))
        let screen = NSRect(x: -1200, y: -200, width: 1200, height: 900)
        let viewport = NSRect(x: -1000, y: 0, width: 640, height: 500)
        for anchor in [NSRect(x: -500, y: 20, width: 18, height: 18), NSRect(x: -30, y: 450, width: 18, height: 18)] {
            let frame = ChatSourcePopover.frame(size: NSSize(width: 300, height: 260), anchor: anchor, screen: screen, viewport: viewport)
            precondition(screen.contains(frame), "Card must fit its source's screen, including negative origins")
            if anchor.minY < 100 { precondition(frame.minY >= anchor.maxY + 8, "Low sources must open upward") }
        }
        let linked = try AttributedString(markdown: "[Moonshot AI 官网](https://example.com) 与 [来源](https://example.com) [1](https://example.com)")
        precondition(ChatSourceTextView.sources(in: linked).count == 1, "Repeated citation links in one paragraph share one badge")
        let directOnly = try AttributedString(markdown: "百度官网是 [https://www.baidu.com](https://www.baidu.com) 或 [百度官网](https://www.baidu.com)")
        precondition(ChatSourceTextView.sources(in: directOnly).isEmpty, "Non-citation links must not produce trailing source badges")
        let trailingMedia = try AttributedString(markdown: "本地生活负责人郭庆也在 11 月初因个人原因离职。[虎嗅](https://www.huxiu.com/article/1)")
        precondition(ChatSourceTextView.sources(in: trailingMedia) == [URL(string: "https://www.huxiu.com/article/1")!],
                     "Trailing media-name citation after period must collapse into a source badge")
        let trailingWrapped = try AttributedString(markdown: "营销开支涨到 840 亿。（[虎嗅](https://www.huxiu.com/article/2)）")
        precondition(ChatSourceTextView.sources(in: trailingWrapped) == [URL(string: "https://www.huxiu.com/article/2")!],
                     "Wrapped trailing media-name citation after period must collapse into a source badge")
        let trailingAction = try AttributedString(markdown: "详情如下。[打开官网](https://example.com/home)")
        precondition(ChatSourceTextView.sources(in: trailingAction).isEmpty,
                     "Explicit navigation links after a period must stay direct links")
        let trailingBareURL = try AttributedString(markdown: "详情如下。https://example.com/home")
        precondition(ChatSourceTextView.sources(in: trailingBareURL).isEmpty,
                     "Bare URLs after a period must stay direct links")
        let prefixedSource = try AttributedString(markdown: "来源：[笔记原文](https://www.xiaohongshu.com/discovery/item/abc?xsec_token=1)")
        precondition(ChatSourceTextView.sources(in: prefixedSource) == [URL(string: "https://www.xiaohongshu.com/discovery/item/abc?xsec_token=1")!],
                     "Standalone prefixed source line must collapse into a source badge")
        let prefixedBoldSource = try AttributedString(markdown: "**来源**：[笔记原文](https://www.xiaohongshu.com/discovery/item/abc?xsec_token=2)")
        precondition(ChatSourceTextView.sources(in: prefixedBoldSource) == [URL(string: "https://www.xiaohongshu.com/discovery/item/abc?xsec_token=2")!],
                     "Bold prefixed source line must collapse into a source badge")
        let inlinePrefixedSource = try AttributedString(markdown: "正文只摘了要点。（来源：[笔记原文](https://www.xiaohongshu.com/discovery/item/abc?xsec_token=3)）")
        precondition(ChatSourceTextView.sources(in: inlinePrefixedSource) == [URL(string: "https://www.xiaohongshu.com/discovery/item/abc?xsec_token=3")!],
                     "Inline wrapped prefixed source must collapse into a source badge")
        let englishPrefixedSource = try AttributedString(markdown: "Source: [Original post](https://example.com/post)")
        precondition(ChatSourceTextView.sources(in: englishPrefixedSource) == [URL(string: "https://example.com/post")!],
                     "English Source: prefix must collapse into a source badge")
        let multiPrefixedSource = try AttributedString(markdown: "来源：[一](https://example.com/1)、[二](https://example.com/2)")
        precondition(ChatSourceTextView.sources(in: multiPrefixedSource) == [URL(string: "https://example.com/1")!, URL(string: "https://example.com/2")!],
                     "Multiple links after 来源： must all collapse into one source badge")
        let midSentencePrefixed = try AttributedString(markdown: "来源：[资料](https://example.com/1)；这是正文解释。")
        precondition(ChatSourceTextView.sources(in: midSentencePrefixed).isEmpty,
                     "Non-trailing link followed by prose must not collapse into a source badge")
        let nonCitationPrefix = try AttributedString(markdown: "下载入口：[Anthropic](https://anthropic.com/download)")
        precondition(ChatSourceTextView.sources(in: nonCitationPrefix).isEmpty,
                     "Non-citation prefixes like 下载入口： must stay direct links")
        let compoundPrefix = try AttributedString(markdown: "官方来源：[示例](https://example.com/official)")
        precondition(ChatSourceTextView.sources(in: compoundPrefix).isEmpty,
                     "Compound nouns like 官方来源： must not be stripped as citation prefixes")

        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 640, height: 440),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Asky Source Preview"
        for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let view = NSHostingView(rootView: ChatMarkdownView(text: """
            ## 联网搜索结果
            安全仪表盘可以查看扫描结果、风险和修复进度。[1](https://devin.ai/) [2](https://example.com/security) [3](https://devin.ai/docs) [4](https://example.com/news)

            - **扫描**：核对权限边界，找出潜在漏洞。[来源](https://devin.ai/)
            - **修复**：使用 `Fix with Devin` 创建修复任务。[2](https://devin.ai/)

            [打开官网](https://devin.ai/) 查看详细信息，或直接访问 https://www.baidu.com
            """).padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(scheme == .dark ? Color(white: 0.15) : .white).environment(\.colorScheme, scheme))
            if scheme == .dark {
                // Exercise a real clip-view offset and a multi-source badge close to the viewport bottom.
                let document = NSHostingView(rootView: VStack(spacing: 0) {
                    Color.clear.frame(height: 500)
                    ChatMarkdownView(text: "Wikipedia：Moonshot AI：Kimi 通过网页、API 和移动端提供服务，并支持图像和视频等多模态输入。[1](https://devin.ai/) [2](https://example.com/security)")
                        .padding(28)
                    Color.clear.frame(height: 300)
                }.frame(width: 640, alignment: .topLeading).background(Color(white: 0.15)).environment(\.colorScheme, .dark))
                document.frame = NSRect(x: 0, y: 0, width: 640, height: 950)
                let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 440))
                scroll.hasVerticalScroller = true
                scroll.documentView = document
                window.contentView = scroll
                document.layoutSubtreeIfNeeded()
                scroll.contentView.scroll(to: NSPoint(x: 0, y: 200))
                scroll.reflectScrolledClipView(scroll.contentView)
            } else { window.contentView = view }
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(500))
            view.layoutSubtreeIfNeeded()
            var badges = 0
            var multiSourceText: ChatSourceTextView?
            var singleSourceText: ChatSourceTextView?
            var directLinkText: ChatSourceTextView?
            func inspect(_ node: NSView) {
                if let text = node as? ChatSourceTextView, let storage = text.textStorage {
                    var firstSource: Int?
                    storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                        guard let attachment = value as? NSTextAttachment,
                              storage.attribute(.chatSelectionText, at: range.location, effectiveRange: nil) == nil else { return }
                        precondition(attachment.image == nil && attachment.attachmentCell != nil,
                                     "Source badge must draw via vector attachment cell rather than resampled NSImage")
                        badges += 1
                        if firstSource == nil { firstSource = range.location }
                        precondition(storage.attribute(.link, at: range.location, effectiveRange: nil) as? URL != nil)
                        let sources = storage.attribute(.chatSources, at: range.location, effectiveRange: nil) as! [URL]
                        if sources.count > 1 {
                            if multiSourceText == nil { multiSourceText = text }
                            if scheme == .light { precondition(sources.count == 4, "One tag must retain all four sources") }
                        } else if sources.count == 1, singleSourceText == nil {
                            singleSourceText = text
                        }
                    }
                    if storage.string.contains("打开官网") && storage.string.contains("https://www.baidu.com") {
                        directLinkText = text
                    }
                    if let firstSource {
                        let suffix = (storage.string as NSString).substring(from: firstSource)
                        precondition(suffix.allSatisfy { $0 == "\u{fffc}" || $0.isWhitespace }, "Source icons belong after all information text")
                    }
                }
                node.subviews.forEach(inspect)
            }
            inspect(window.contentView!)
            precondition(badges == (scheme == .dark ? 1 : 3), "Only citation links should render as trailing source badges")
            if scheme == .light {
                let directText = directLinkText!
                let storage = directText.textStorage!
                var hasBadgeOnDirectParagraph = false
                storage.enumerateAttribute(.chatSources, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                    if value != nil { hasBadgeOnDirectParagraph = true }
                }
                precondition(!hasBadgeOnDirectParagraph, "Direct inline/bare links must not add a redundant source tag")
                var directLinks: [(String, URL)] = []
                storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                    guard let url = value as? URL else { return }
                    let segment = (storage.string as NSString).substring(with: range)
                    let underline = storage.attribute(.underlineStyle, at: range.location, effectiveRange: nil) as? Int
                    let cursor = storage.attribute(.cursor, at: range.location, effectiveRange: nil) as? NSCursor
                    precondition(underline == NSUnderlineStyle.single.rawValue, "Direct link must show underline")
                    precondition(cursor == .pointingHand, "Direct link must declare pointingHand on its own run")
                    directLinks.append((segment, url))
                }
                precondition(directText.linkTextAttributes?[.cursor] == nil,
                             "linkTextAttributes must not override per-run .cursor attributes")
                if let directManager = directText.layoutManager, let directContainer = directText.textContainer {
                    let namedRange = (storage.string as NSString).range(of: "打开官网")
                    let namedGlyphs = directManager.glyphRange(forCharacterRange: namedRange, actualCharacterRange: nil)
                    let namedRect = directManager.boundingRect(forGlyphRange: namedGlyphs, in: directContainer)
                    let namedWinPt = directText.convert(
                        NSPoint(x: namedRect.midX + directText.textContainerOrigin.x,
                                y: namedRect.midY + directText.textContainerOrigin.y),
                        to: nil
                    )
                    let moveEvent = NSEvent.mouseEvent(with: .mouseMoved, location: namedWinPt, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
                    let curEvent = NSEvent.enterExitEvent(with: .cursorUpdate, location: namedWinPt, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
                    NSCursor.arrow.set()
                    directText.cursorUpdate(with: curEvent)
                    precondition(NSCursor.current == .pointingHand, "Direct link must show pointingHand on cursorUpdate")
                    NSCursor.arrow.set()
                    directText.mouseMoved(with: moveEvent)
                    if window.isKeyWindow {
                        precondition(NSCursor.current == .pointingHand, "Direct link must show pointingHand on mouseMoved")
                    } else {
                        precondition(NSCursor.current == .pointingHand || NSCursor.current == .arrow,
                                     "Inactive window mouseMoved must not install an unexpected cursor on a direct link")
                    }
                }
                precondition(directLinks.contains { $0.0 == "打开官网" && $0.1.absoluteString == "https://devin.ai/" },
                             "Named inline link must stay clickable in prose")
                precondition(directLinks.contains { $0.0 == "https://www.baidu.com" && $0.1.absoluteString == "https://www.baidu.com" },
                             "Bare URL must stay clickable in prose")
                var openedURLs: [URL] = []
                directText.openLinkHandler = { url in openedURLs.append(url); return true }
                let bareRange = (storage.string as NSString).range(of: "https://www.baidu.com")
                precondition(directText.textView(directText, clickedOnLink: URL(string: "https://www.baidu.com")!, at: bareRange.location))
                precondition(openedURLs == [URL(string: "https://www.baidu.com")!], "Clicking a bare URL must open it directly")
                precondition(directText.preview?.isShown != true, "Clicking a direct link must not open source preview popover")
            }
            let surface = window.contentView!
            guard let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds) else { fatalError("capture") }
            surface.cacheDisplay(in: surface.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/sources-" + name + ".png"))
            if let text = multiSourceText, let storage = text.textStorage, let manager = text.layoutManager, let container = text.textContainer {
                var linkRange = NSRange()
                // Target the source attachment, not an earlier heading or ordinary inline link.
                storage.enumerateAttribute(.chatSources, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                    if value != nil { linkRange = range; stop.pointee = true }
                }
                let rect = manager.boundingRect(forGlyphRange: manager.glyphRange(forCharacterRange: linkRange, actualCharacterRange: nil), in: container)
                let local = NSPoint(x: rect.midX + text.textContainerOrigin.x, y: rect.midY + text.textContainerOrigin.y)
                let point = text.convert(local, to: nil)
                precondition(text.linkTextAttributes?[.cursor] == nil,
                             "Source text view must not override badge .cursor via linkTextAttributes")
                // Sweep all four edges of the source badge at 0.25pt increments: mouseMoved and cursorUpdate
                // must agree everywhere with a single clean iBeam <-> arrow transition and never set pointingHand.
                let edgeSweeps: [(String, [NSPoint])] = [
                    ("left", stride(from: -2.0, through: 2.0, by: 0.25).map { NSPoint(x: rect.minX + $0, y: rect.midY) }),
                    ("right", stride(from: -2.0, through: 2.0, by: 0.25).map { NSPoint(x: rect.maxX + $0, y: rect.midY) }),
                    ("top", stride(from: -2.0, through: 2.0, by: 0.25).map { NSPoint(x: rect.midX, y: rect.minY + $0) }),
                    ("bottom", stride(from: -2.0, through: 2.0, by: 0.25).map { NSPoint(x: rect.midX, y: rect.maxY + $0) })
                ]
                for (edge, containerPoints) in edgeSweeps {
                    var transitions = 0
                    var previousCursor: NSCursor?
                    for containerPoint in containerPoints {
                        let winPt = text.convert(
                            NSPoint(x: containerPoint.x + text.textContainerOrigin.x,
                                    y: containerPoint.y + text.textContainerOrigin.y),
                            to: nil
                        )
                        let moveEvt = NSEvent.mouseEvent(with: .mouseMoved, location: winPt, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
                        let curEvt = NSEvent.enterExitEvent(with: .cursorUpdate, location: winPt, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
                        let expected: NSCursor = text.source(at: winPt) != nil ? .arrow : .iBeam
                        NSCursor.crosshair.set()
                        text.cursorUpdate(with: curEvt)
                        let afterUpdate = NSCursor.current
                        precondition(afterUpdate == expected,
                                     "Source badge \(edge) edge cursorUpdate mismatch at \(containerPoint)")
                        NSCursor.crosshair.set()
                        text.mouseMoved(with: moveEvt)
                        let afterMove = NSCursor.current
                        if window.isKeyWindow {
                            precondition(afterMove == expected,
                                         "Source badge \(edge) edge mouseMoved mismatch at \(containerPoint)")
                        } else {
                            precondition(afterMove == expected || afterMove == .crosshair,
                                         "Source badge \(edge) edge mouseMoved set conflicting cursor at \(containerPoint)")
                        }
                        if let previousCursor, previousCursor != afterUpdate { transitions += 1 }
                        previousCursor = afterUpdate
                    }
                    precondition(transitions == 1,
                                 "Source badge \(edge) edge must have exactly one cursor transition, got \(transitions)")
                }
                let hoverEvent = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
                text.mouseMoved(with: hoverEvent)
                try await Task.sleep(for: .milliseconds(450))
                precondition(text.preview?.isShown != true, "Hovering a source badge must not open its card")
                precondition(text.textView(text, willDisplayToolTip: "https://devin.ai/", forCharacterAt: linkRange.location) == nil,
                             "Source tag must suppress the default raw URL tooltip")

                var multiOpened: [URL] = []
                text.openLinkHandler = { url in multiOpened.append(url); return true }
                precondition(text.textView(text, clickedOnLink: URL(string: "https://devin.ai/")!, at: linkRange.location),
                             "Clicking a grouped source tag opens its list rather than navigating to the first URL")
                precondition(multiOpened.isEmpty, "Clicking a multi-source tag must open the list instead of navigating directly")
                precondition(text.preview?.isShown == true, "Clicking a multi-source tag must open its card")
                try await Task.sleep(for: .milliseconds(500))
                precondition(text.preview?.isShown == true, "Click-triggered source card must stay open without pointer hover")

                let anchor = text.sourceAnchor(at: linkRange.location)!
                let cardFrame = text.preview!.panel.frame
                if scheme == .dark { precondition(cardFrame.minY >= anchor.maxY + 7, "Scrolled low source must open upward") }
                precondition(cardFrame.minY >= anchor.maxY + 7 || cardFrame.maxY <= anchor.minY - 7,
                             "Source card must sit beside its attachment, never at the paragraph bottom")

                if let card = text.preview?.contentView,
                   let bitmap = card.bitmapImageRepForCachingDisplay(in: card.bounds) {
                    card.cacheDisplay(in: card.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/source-card-" + name + ".png"))
                }

                // Clicking the same multi-source badge again toggles the card closed.
                let sameBadgeDown = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                precondition(text.preview?.handleLocalEvent(sameBadgeDown) == false,
                             "Local monitor must let same-badge clicks reach clickedOnLink to toggle")
                precondition(text.preview?.isShown == true, "Same-badge mouseDown must not prematurely dismiss before clickedOnLink")
                precondition(text.textView(text, clickedOnLink: URL(string: "https://devin.ai/")!, at: linkRange.location))
                precondition(text.preview?.isShown != true, "Clicking the same multi-source badge again must close its card")

                // Re-open and verify Escape and outside click dismiss the card cleanly.
                precondition(text.textView(text, clickedOnLink: URL(string: "https://devin.ai/")!, at: linkRange.location))
                precondition(text.preview?.isShown == true)
                let escEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
                precondition(text.preview?.handleLocalEvent(escEvent) == true, "Escape must be consumed by the open source card")
                precondition(text.preview?.isShown != true, "Escape must dismiss an open source card")

                precondition(text.textView(text, clickedOnLink: URL(string: "https://devin.ai/")!, at: linkRange.location))
                precondition(text.preview?.isShown == true)
                let outsideDown = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 4, y: 4), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                _ = text.preview?.handleLocalEvent(outsideDown)
                precondition(text.preview?.isShown != true, "Clicking outside must dismiss an open source card")

                if scheme == .light, let singleText = singleSourceText, let singleStorage = singleText.textStorage {
                    var singleRange = NSRange()
                    singleStorage.enumerateAttribute(.chatSources, in: NSRange(location: 0, length: singleStorage.length)) { value, range, stop in
                        if value != nil { singleRange = range; stop.pointee = true }
                    }
                    // Open multi-source card first, then click a single-source badge: must close card and open URL directly.
                    precondition(text.textView(text, clickedOnLink: URL(string: "https://devin.ai/")!, at: linkRange.location))
                    precondition(text.preview?.isShown == true)

                    var singleOpened: [URL] = []
                    singleText.openLinkHandler = { url in singleOpened.append(url); return true }
                    precondition(singleText.textView(singleText, clickedOnLink: URL(string: "https://devin.ai/")!, at: singleRange.location))
                    precondition(singleOpened == [URL(string: "https://devin.ai/")!],
                                 "Clicking a single-source badge must navigate directly to its URL")
                    precondition(singleText.preview?.isShown != true, "Single-source badge must never open a preview card")
                    precondition(text.preview?.isShown != true, "Clicking a single-source badge must close any other open source card")
                }

                if scheme == .dark, let enclosingScroll = text.enclosingScrollView {
                    precondition(text.textView(text, clickedOnLink: URL(string: "https://devin.ai/")!, at: linkRange.location))
                    precondition(text.preview?.isShown == true)
                    let beforeOrigin = enclosingScroll.contentView.bounds.origin
                    enclosingScroll.contentView.scroll(to: NSPoint(x: beforeOrigin.x, y: beforeOrigin.y + 40))
                    enclosingScroll.reflectScrolledClipView(enclosingScroll.contentView)
                    try await Task.sleep(for: .milliseconds(50))
                    precondition(text.preview?.isShown != true, "Conversation scroll must dismiss an open source card")
                    enclosingScroll.contentView.scroll(to: beforeOrigin)
                    enclosingScroll.reflectScrolledClipView(enclosingScroll.contentView)

                    // Clicking opens the card again right after scrolling.
                    precondition(text.textView(text, clickedOnLink: URL(string: "https://devin.ai/")!, at: linkRange.location))
                    precondition(text.preview?.isShown == true, "Explicit click must open source card after scroll")
                }
                text.preview?.close()
            }

        }
        // Verify standalone "来源：[笔记原文](URL)" renders as a flush source tag (no visible "来源：" text)
        // and that real mouseDown/mouseUp clicks with subtle trackpad jitter still open links & badges
        // inside a multi-paragraph ChatSelectionGroup.
        do {
            let noteURL = URL(string: "https://www.xiaohongshu.com/discovery/item/6b17c737000000002503a9ea?xsec_token=demo")!
            let directURL = URL(string: "https://example.com/direct")!
            let prefixedView = NSHostingView(rootView: ChatMarkdownView(text: """
            正文只摘了要点。

            来源：[笔记原文](\(noteURL.absoluteString))

            更多请看 [官网入口](\(directURL.absoluteString))
            """).padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(.white).environment(\.colorScheme, .light))
            window.appearance = NSAppearance(named: .aqua)
            window.contentView = prefixedView
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(300))
            prefixedView.layoutSubtreeIfNeeded()
            var sourceTextViews: [ChatSourceTextView] = []
            func collectTextViews(_ node: NSView) {
                if let tv = node as? ChatSourceTextView { sourceTextViews.append(tv) }
                node.subviews.forEach(collectTextViews)
            }
            collectTextViews(window.contentView!)
            precondition(sourceTextViews.count == 3, "Expected 3 paragraph text views, got \(sourceTextViews.count)")
            let badgeText = sourceTextViews.first { tv in
                guard let storage = tv.textStorage, storage.length > 0 else { return false }
                return storage.attribute(.chatSources, at: 0, effectiveRange: nil) != nil
            }
            precondition(badgeText != nil, "Standalone '来源：[笔记原文](url)' must render as a flush source badge at index 0")
            if let badgeText, let storage = badgeText.textStorage,
               let manager = badgeText.layoutManager, let container = badgeText.textContainer {
                precondition(storage.string == "\u{fffc}",
                             "Standalone prefixed source line must omit '来源：' and leading space, got \(storage.string.debugDescription)")
                let glyphRange = manager.glyphRange(forCharacterRange: NSRange(location: 0, length: 1), actualCharacterRange: nil)
                let rect = manager.boundingRect(forGlyphRange: glyphRange, in: container)
                let clickPt = badgeText.convert(
                    NSPoint(x: rect.midX + badgeText.textContainerOrigin.x, y: rect.midY + badgeText.textContainerOrigin.y),
                    to: nil
                )
                let jitterPt = NSPoint(x: clickPt.x + 1.5, y: clickPt.y + 0.5)
                var opened: [URL] = []
                badgeText.openLinkHandler = { url in opened.append(url); return true }
                let drag = NSEvent.mouseEvent(with: .leftMouseDragged, location: jitterPt, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                let up = NSEvent.mouseEvent(with: .leftMouseUp, location: jitterPt, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 0)!
                let down = NSEvent.mouseEvent(with: .leftMouseDown, location: clickPt, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                NSApplication.shared.postEvent(drag, atStart: false)
                NSApplication.shared.postEvent(up, atStart: false)
                badgeText.mouseDown(with: down)
                precondition(opened == [noteURL],
                             "Clicking a source badge with 1.5pt jitter in a multi-paragraph reply must still open its URL")
            }
            let directText = sourceTextViews.first { $0.string.contains("官网入口") }!
            if let storage = directText.textStorage,
               let manager = directText.layoutManager, let container = directText.textContainer {
                let linkRange = (storage.string as NSString).range(of: "官网入口")
                let glyphRange = manager.glyphRange(forCharacterRange: linkRange, actualCharacterRange: nil)
                let rect = manager.boundingRect(forGlyphRange: glyphRange, in: container)
                let clickPt = directText.convert(
                    NSPoint(x: rect.midX + directText.textContainerOrigin.x, y: rect.midY + directText.textContainerOrigin.y),
                    to: nil
                )
                let jitterPt = NSPoint(x: clickPt.x + 1.0, y: clickPt.y + 1.0)
                var opened: [URL] = []
                directText.openLinkHandler = { url in opened.append(url); return true }
                let drag = NSEvent.mouseEvent(with: .leftMouseDragged, location: jitterPt, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 2, clickCount: 1, pressure: 1)!
                let up = NSEvent.mouseEvent(with: .leftMouseUp, location: jitterPt, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 2, clickCount: 1, pressure: 0)!
                let down = NSEvent.mouseEvent(with: .leftMouseDown, location: clickPt, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 2, clickCount: 1, pressure: 1)!
                NSApplication.shared.postEvent(drag, atStart: false)
                NSApplication.shared.postEvent(up, atStart: false)
                directText.mouseDown(with: down)
                precondition(opened == [directURL],
                             "Clicking an inline link with 1.4pt jitter in a multi-paragraph reply must still open its URL")
            }
        }
        let sampleFavicon: Data = {
            let image = NSImage(size: NSSize(width: 28, height: 28), flipped: false) { rect in
                NSColor.systemBlue.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 7, dy: 7)).fill()
                return true
            }
            let tiff = image.tiffRepresentation!
            return NSBitmapImageRep(data: tiff)!.representation(using: .png, properties: [:])!
        }()
        precondition(ChatSourcePreview.titleFontSize == 14 && ChatSourcePreview.metaFontSize == 12,
                     "Source card typography should use 14pt title and 12pt metadata")
        let kimi = URL(string: "https://platform.kimi.com/")!
        let kr = URL(string: "https://m.36kr.com/p/4024942758268804")!
        for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
            let rows = ChatSourcePreview(sources: [kimi], metadata: [kimi: .init(
                title: "Kimi K3.1 Pro - Kimi API 开放平台", siteName: "Kimi API 开放平台", favicon: sampleFavicon)])
                .environment(\.colorScheme, scheme)
            let size = SurfacePanel.fittingSize(of: rows, maxWidth: ChatSourcePreview.width)
            precondition(size.width == 300 && size.height < 76, "Single-source card should remain compact")
            let host = NSHostingView(rootView: rows)
            host.frame = NSRect(origin: .zero, size: size)
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = WindowSurface.glassContentView(host, cornerRadius: ChatSourcePreview.cornerRadius)
            window.setContentSize(size)
            try await Task.sleep(for: .milliseconds(200))
            let surface = window.contentView!
            surface.layoutSubtreeIfNeeded()
            let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
            surface.cacheDisplay(in: surface.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(
                to: URL(filePath: "build/source-card-kimi-" + name + ".png"))

            // Also capture a two-item card showing favicon+siteName+title+date alongside a fallback globe icon.
            let twoRows = ChatSourcePreview(sources: [kimi, kr], metadata: [
                kimi: .init(title: "Kimi K3.1 Pro - Kimi API 开放平台", siteName: "Kimi API 开放平台", publishedAt: "2026-11-18", favicon: sampleFavicon),
                kr: .init(title: "刚刚，谷歌Gemini 4 Argon上线，API价格限时五折-36氪", siteName: "36氪", publishedAt: "2026-11-19")
            ]).environment(\.colorScheme, scheme)
            let twoSize = SurfacePanel.fittingSize(of: twoRows, maxWidth: ChatSourcePreview.width)
            let twoHost = NSHostingView(rootView: twoRows)
            twoHost.frame = NSRect(origin: .zero, size: twoSize)
            window.contentView = WindowSurface.glassContentView(twoHost, cornerRadius: ChatSourcePreview.cornerRadius)
            window.setContentSize(twoSize)
            try await Task.sleep(for: .milliseconds(200))
            let twoSurface = window.contentView!
            twoSurface.layoutSubtreeIfNeeded()
            let twoBitmap = twoSurface.bitmapImageRepForCachingDisplay(in: twoSurface.bounds)!
            twoSurface.cacheDisplay(in: twoSurface.bounds, to: twoBitmap)
            try twoBitmap.representation(using: .png, properties: [:])!.write(
                to: URL(filePath: "build/source-card-list-" + name + ".png"))
        }
        window.setContentSize(NSSize(width: 640, height: 440))
        let many = (0..<12).map { URL(string: "https://example.com/article/\($0)")! }
        let list = NSHostingView(rootView: ScrollView { ChatSourcePreview(sources: many) }.frame(width: ChatSourcePreview.width, height: 460))
        window.contentView = list
        try await Task.sleep(for: .milliseconds(250))
        list.layoutSubtreeIfNeeded()
        func findScroll(_ node: NSView) -> NSScrollView? {
            if let scroll = node as? NSScrollView { return scroll }
            return node.subviews.compactMap(findScroll).first
        }
        let scroll = findScroll(list)!
        precondition(scroll.documentView!.bounds.height > scroll.contentView.bounds.height, "Long source lists must scroll inside the card")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 200))
        scroll.reflectScrolledClipView(scroll.contentView)
        precondition(scroll.contentView.bounds.minY > 0, "Source list accepts a real native scroll offset")
        window.orderOut(nil)
        print("Source tags, +N grouping, hover/click lists, long-list scrolling and light/dark positioning passed")
    }

    static func mathPreview() async throws {
        let formulas = [
            #"E = mc^2"#,
            #"\int_{-\infty}^{\infty} e^{-x^2}\,\mathrm{d}x = \sqrt{\pi}"#,
            #"f(x) = \sum_{n=0}^{\infty} \frac{f^{(n)}(a)}{n!}(x-a)^n"#,
            #"\begin{aligned} \nabla \cdot \mathbf{E} &= \frac{\rho}{\varepsilon_0} \\ \nabla \times \mathbf{B} &= \mu_0 \mathbf{J} + \mu_0 \varepsilon_0 \frac{\partial \mathbf{E}}{\partial t} \end{aligned}"#,
            #"A = \begin{pmatrix} a & b \\ c & d \end{pmatrix},\quad |x| = \begin{cases} x, & x \ge 0 \\ -x, & x < 0 \end{cases}"#,
            #"\text{收入} = \text{有效播放} \times \text{eCPM} \times \text{填充率}"#,
            #"\text{毛利率} = \frac{\text{收入} - \text{成本}}{\text{收入}} \times 100\%"#,
            #"x_{\text{总}} = \sum_{i=1}^{n} x_i,\quad \text{利润}(\text{元}) = \text{收入} - \text{成本}"#
        ]
        for formula in formulas {
            for color in [NSColor.white, .black] {
                guard let rendered = ChatMathRenderer.render(.init(source: formula, display: true), color: color),
                      let bitmap = rendered.image.representations.first as? NSBitmapImageRep else {
                    preconditionFailure(formula)
                }
                // Glyphs must fit inside the transparent top/bottom padding, including descenders.
                for x in 0..<bitmap.pixelsWide {
                    precondition(bitmap.colorAt(x: x, y: 0)!.alphaComponent < 0.01, formula)
                    precondition(bitmap.colorAt(x: x, y: bitmap.pixelsHigh - 1)!.alphaComponent < 0.01, formula)
                }
            }
        }
        // Verify CJK runs are actually drawn rather than silently dropped by SwiftMath.
        let cjkFormula = ChatMathRenderer.render(.init(source: #"\text{收入} = \text{有效播放} \times \text{eCPM} \times \text{填充率}"#, display: true), color: .black)!
        let strippedFormula = ChatMathRenderer.render(.init(source: #"= \times \text{eCPM} \times"#, display: true), color: .black)!
        precondition(cjkFormula.image.size.width > strippedFormula.image.size.width + 80,
                     "CJK glyphs must contribute real rendered width: cjk=\(cjkFormula.image.size) stripped=\(strippedFormula.image.size)")
        precondition(ChatMathRenderer.render(.init(source: #"\text{纯中文}"#, display: false), color: .black) != nil)
        precondition(ChatMathRenderer.render(.init(source: #"\unknowncommand{x}"#, display: true), color: .black) == nil)
        for literal in [#"`$x$`"#, "```tex\n$$x$$\n```", #"\$20 and \$30"#, "$20 and $30", #"[price](https://example.com/$x$)"#, "$unfinished", "$$unfinished", "    $$code$$"] {
            precondition(ChatMath.markdown(literal) == literal, literal)
        }
        for input in [#"$x^2$"#, #"$2x$"#, #"$20$"#, #"$$x^2$$"#, #"\(x^2\)"#, #"\[x^2\]"#, #"$\text{收入} = \text{有效播放} \times \text{eCPM}$"#] {
            precondition(ChatMath.markdown(input).contains("asky-math://"), input)
        }
        let explanatory = "独立公式（使用 $$ 包裹）：\n\n$$x^2$$"
        precondition(ChatMath.markdown(explanatory).hasPrefix("独立公式（使用 $$ 包裹）："))
        precondition(ChatMath.markdown(explanatory).contains("asky-math://display/"))
        let markdown = """
        ## 公式示例
        行内公式：质能方程 $E = mc^2$，圆的面积 $S = \\pi r^2$，毛利率 $\\text{毛利率} = \\frac{\\text{毛利}}{\\text{收入}}$。

        """ + formulas.dropFirst().map { "$$" + $0 + "$$" }.joined(separator: "\n\n") + """

        **粗体**、`$code$`、价格 $20 and $30 保持原样。
        """
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 760, height: 640),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = "Asky Math Regression"
        for (name, scheme, appearance, width) in [("light", ColorScheme.light, NSAppearance.Name.aqua, 760.0),
                                                   ("dark", .dark, .darkAqua, 760.0),
                                                   ("dark-narrow", .dark, .darkAqua, 420.0)] {
            window.setContentSize(NSSize(width: width, height: 640))
            window.appearance = NSAppearance(named: appearance)
            let view = NSHostingView(rootView: ChatMarkdownView(text: markdown).padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(scheme == .dark ? Color(white: 0.15) : .white).environment(\.colorScheme, scheme))
            window.contentView = view
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(800))
            view.layoutSubtreeIfNeeded()
            func checkTextWidth(_ node: NSView) {
                if let text = node as? NSTextView, let container = text.textContainer, let manager = text.layoutManager,
                   manager is MarkdownLayoutManager {
                    manager.ensureLayout(for: container)
                    precondition(text.bounds.width <= width - 48 + 1, "Paragraph must fit inside the window")
                    precondition(manager.usedRect(for: container).width <= text.bounds.width + 1,
                                 "Inline text must wrap: used=\(manager.usedRect(for: container)) bounds=\(text.bounds) container=\(container.containerSize)")
                }
                node.subviews.forEach(checkTextWidth)
            }
            checkTextWidth(view)
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("capture") }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/math-" + name + ".png"))
        }
        window.orderOut(nil)
        print("Math parsing, native layout, invalid-source fallback and light/dark window captures passed")
    }

    static func latexFormPreview(app: AppModel) async throws {
        let source = #"""
        ```asky-form
        {"title":"LaTeX 公式"}
        {"id":"goal","type":"radio","label":"你想要什么","options":["查看常用公式示例","输入具体数学式子"],"required":true,"allowCustom":true}
        {"id":"detail","type":"text","label":"具体式子（可选）"}
        {"id":"display","type":"radio","label":"输出形式","options":["行内 $...$","独立公式块 $$...$$ 或 \[...\]","两者都给"],"allowCustom":true}
        ```
        """#
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "LaTeX 表单回归")
        try store.append(conversationID: cid, role: "user", text: "看看公式")
        try store.append(conversationID: cid, role: "assistant", text: source)
        let model = AgentModel(app: app)
        await model.open(cid)
        let item = model.items.last!
        precondition(item.text == source, "History must retain the original model output")
        let form = ChatFormParser.form(in: item.text)!
        precondition(form.isComplete && form.fields.count == 3 && model.formIsActive(item.id))
        model.formValues[item.id] = ["goal": ["查看常用公式示例"], "display": ["两者都给"]]
        precondition(form.accepts(model.formValues[item.id]!))
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 540, height: 680),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Asky LaTeX Form Regression"
        defer { window.orderOut(nil) }
        for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let view = NSHostingView(rootView: ChatReplyView(text: item.text,
                values: Binding(get: { model.formValues[item.id] ?? [:] }, set: { model.formValues[item.id] = $0 }),
                active: model.formIsActive(item.id)).padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(scheme == .dark ? Color(white: 0.15) : .white).environment(\.colorScheme, scheme))
            window.contentView = view
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(500))
            view.layoutSubtreeIfNeeded()
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/latex-form-" + name + ".png"))
        }
        print("LaTeX form passed: invalid escape recovery, unchanged history, active form, valid answers and light/dark captures")
    }

    static func formPrefillRegression(app: AppModel) async throws {
        let source = """
        ```asky-form
        {"title":"会议安排"}
        {"id":"title","type":"text","label":"会议名称","required":true,"defaultValue":"项目周会"}
        {"id":"format","type":"radio","label":"会议形式","options":["线上","线下"],"defaultValue":"线上"}
        {"id":"length","type":"select","label":"会议时长","options":["30 分钟","60 分钟"],"defaultValue":"30 分钟"}
        {"id":"topics","type":"multi","label":"议题","options":["设计","开发"],"defaultValue":["设计"]}
        {"id":"day","type":"date","label":"会议日期","required":true,"defaultValue":"2026-11-15"}
        {"id":"time","type":"time","label":"开始时间","required":true,"defaultValue":"15:00"}
        {"id":"meeting_at","type":"datetime","label":"会议时间","required":true,"defaultValue":"2026-11-15 15:00"}
        {"id":"duration","type":"duration","label":"讨论时长","components":["minute"],"defaultValue":"30"}
        {"id":"place","type":"radio","label":"地点","options":["会议室"],"allowCustom":true,"defaultValue":"视频通话"}
        ```
        """
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "表单预填回归")
        let message = try store.append(conversationID: cid, role: "assistant", text: source)
        let model = AgentModel(app: app)
        await model.open(cid)
        let defaults = model.formAnswers(message.id)
        precondition(defaults.count == 9 && defaults["time"] == ["15:00"] && defaults["meeting_at"] == ["2026-11-15 15:00"] && defaults["place"] == ["视频通话"])
        precondition(model.formValues[message.id] == nil, "Defaults must be usable without touching a control")
        precondition(store.message(message.id, conversationID: cid)?.presentation?.submittedFormValues == nil,
                     "Prefilling must never count as submission")
        let form = ChatFormParser.form(in: source)!
        model.setFormAnswers(["title": [""], "topics": []], for: message.id)
        precondition(model.formAnswers(message.id)["title"] == [""] && model.formAnswers(message.id)["topics"] == [])
        precondition(!form.accepts(model.formAnswers(message.id)) && !model.submitForm(message.id))
        model.setFormAnswers(["title": ["设计评审"], "topics": []], for: message.id)
        precondition(model.formAnswers(message.id)["title"] == ["设计评审"])
        await model.open(cid)
        precondition(model.formAnswers(message.id) == defaults, "Reopening an unsubmitted form restores its schema defaults")

        let window = NSWindow(contentRect: NSRect(x: 100, y: 60, width: 540, height: 1000),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Asky Prefilled Form Regression"
        defer { window.orderOut(nil) }
        for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let view = NSHostingView(rootView: ChatReplyView(text: source,
                values: Binding(get: { model.formAnswers(message.id) }, set: { model.setFormAnswers($0, for: message.id) }),
                active: model.formIsActive(message.id)).padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(scheme == .dark ? Color(white: 0.15) : .white).environment(\.colorScheme, scheme))
            window.contentView = view
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(350))
            view.layoutSubtreeIfNeeded()
            precondition(model.formAnswers(message.id) == defaults, "Date/time controls must retain model defaults")
            func descendants(_ node: NSView) -> [NSView] { [node] + node.subviews.flatMap(descendants) }
            let allNodes = descendants(view)
            precondition(!allNodes.contains { $0 is NSPopUpButton }, "select must render as radio options, never NSPopUpButton")
            let inputs = allNodes.compactMap { $0 as? NSTextField }.filter { $0.isEditable }
            precondition(inputs.contains { $0.stringValue == "项目周会" }, "Text default must reach the actual input")
            precondition(inputs.contains { $0.stringValue == "2026-11-15 15:00" }, "DateTime default must reach the actual input")
            precondition(inputs.contains { $0.stringValue == "视频通话" }, "Custom default must open its editable input")
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/form-prefill-" + name + ".png"))
        }
        app.preferences.automaticUpdates = false
        await app.start()
        precondition(app.agent != nil)
        app.modelConfiguration = ModelConfiguration(baseURL: URL(string: "http://127.0.0.1:1/v1")!,
            modelName: "prefill-regression", credentialRef: "Asky-prefill-unset-" + UUID().uuidString)
        precondition(model.submitForm(message.id), "Untouched valid defaults must submit through the normal path")
        precondition(model.items.last!.text == form.reply(defaults))
        precondition(!model.submitForm(message.id), "Defaults must not enable duplicate submission")
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        precondition(!model.isRunning && model.state == .failed, "The intentionally missing credential prevents a real model call")
        let reopened = AgentModel(app: app)
        await reopened.open(cid)
        precondition(reopened.formAnswers(message.id) == defaults && !reopened.formIsActive(message.id))
        reopened.setFormAnswers(["title": ["覆盖"]], for: message.id)
        precondition(reopened.formAnswers(message.id) == defaults, "Submitted defaults must remain immutable")
        // A legacy submitted form with an omitted answer must not acquire a new schema default.
        let legacy = try store.append(conversationID: cid, role: "assistant", text: source,
            presentation: MessagePresentation(submittedFormValues: ["title": ["旧答案"]]))
        await reopened.open(cid)
        precondition(reopened.formAnswers(legacy.id) == ["title": ["旧答案"]])
        print("Form prefill passed: native light/dark controls, untouched submission, edits/clearing, reopen, immutable snapshots and no automatic action")
    }

    static func formLifecycleRegression(app: AppModel) async throws {
        precondition(ChatFormMetrics.submitCornerRadius == ChatFormMetrics.controlCornerRadius,
                     "Submit button corner radius (\(ChatFormMetrics.submitCornerRadius)) must match form control corner radius (\(ChatFormMetrics.controlCornerRadius))")
        precondition(ChatFormMetrics.submitCornerStyle == .continuous,
                     "Submit button corner style must be .continuous to match form controls")
        let store = ConversationStore(app.store)
        let model = AgentModel(app: app)
        let cid = try store.create(title: "表单生命周期")
        try store.append(conversationID: cid, role: "user", text: "帮我写公式")
        await model.open(cid)
        model.beginResponse(taskID: "form-lifecycle")
        let schema = "```asky-form\n{\"title\":\"公式需求\"}\n{\"id\":\"goal\",\"type\":\"text\",\"label\":\"这个公式要算什么\",\"required\":true}\n```"
        model.handle(.message(taskID: "form-lifecycle", schema), conversationID: cid)
        model.finishTask(conversationID: cid)
        let messageID = model.items.last!.id
        model.formValues[messageID] = ["goal": ["求和"]]
        // finishTask schedules this real cleanup even when retention deletes nothing.
        await app.maintainConversationHistory()
        precondition(model.formIsActive(messageID), "cleanup must not expire a just-completed form")
        precondition(model.formValues[messageID]?["goal"] == ["求和"], "cleanup must retain unsubmitted answers")
        await model.resumeTimeline()
        precondition(model.conversationID == nil && model.formIsActive(messageID), "timeline must resolve the form's original storage segment")
        model.formValues[messageID] = ["goal": ["求平均值"]]
        let unrelated = try store.create(title: "待删除的其他记录")
        try store.append(conversationID: unrelated, role: "user", text: "其他记录", now: Date.distantPast)
        let deletedUnrelated = await app.deleteConversationHistory(unrelated)
        precondition(deletedUnrelated)
        precondition(model.formIsActive(messageID) && model.formValues[messageID]?["goal"] == ["求平均值"], "unrelated deletion must preserve the active form and answers")
        let later = try store.create(title: "后续问题")
        try store.append(conversationID: later, role: "user", text: "改用文字回答")
        await model.resumeTimeline()
        precondition(model.formIsActive(messageID), "later messages must not expire an unsubmitted form")
        try store.append(conversationID: later, role: "assistant", text: "后续回答")
        await model.resumeTimeline()
        precondition(model.formIsActive(messageID), "later assistant replies must not expire an unsubmitted form")
        await model.open(cid)
        precondition(model.formIsActive(messageID), "reopening the source history must keep an unsubmitted form available")
        let deletedForm = await app.deleteConversationHistory(cid)
        precondition(deletedForm)
        precondition(!model.formIsActive(messageID) && !model.submitForm(messageID), "deleted forms must never submit")
        print("Form lifecycle passed: completion cleanup, draft preservation, timeline reopen, unrelated deletion, later input and deleted form rejection")
    }

    /// XML `asky-form` replies must be fillable and submittable exactly like fenced forms,
    /// while invalid XML schemas keep falling back to plain Markdown.
    static func xmlFormRegression(app: AppModel) async throws {
        let store = ConversationStore(app.store)
        let model = AgentModel(app: app)
        let cid = try store.create(title: "XML 表单回归")
        try store.append(conversationID: cid, role: "user", text: "帮我安排会议")
        await model.open(cid)
        let schema = """
        请补充会议信息：
        <asky-form>
        {"title":"会议安排"}
        {"id":"title","type":"text","label":"会议名称","required":true}
        {"id":"duration","type":"radio","label":"会议时长","options":["30 分钟","60 分钟"],"required":true}
        </asky-form>
        """
        model.beginResponse(taskID: "xml-form")
        model.handle(.message(taskID: "xml-form", schema), conversationID: cid)
        model.finishTask(conversationID: cid)
        let messageID = model.items.last!.id
        let stored = model.items.last!.text
        precondition(stored.hasSuffix("</asky-form>"), "the stored bubble must keep the XML form terminator")
        precondition(ChatFormParser.hasForm(in: stored), "an XML form must reach the binding gate")
        let form = ChatFormParser.form(in: stored)!
        precondition(form.isComplete && form.fields.count == 2 && model.formIsActive(messageID))
        precondition(!model.submitForm(messageID), "an unanswered required XML form must not submit")
        let answers = ["title": ["项目周会"], "duration": ["30 分钟"]]
        model.setFormAnswers(answers, for: messageID)
        precondition(model.formAnswers(messageID) == answers, "XML form answers must be editable while active")
        precondition(form.accepts(model.formAnswers(messageID)))

        // An invalid XML schema stays ordinary Markdown: no binding, no submission.
        let invalidCID = try store.create(title: "无效 XML 表单")
        let invalidSchema = """
        正文
        <asky-form>
        {"id":"a","type":"html","label":"值"}
        </asky-form>
        """
        try store.append(conversationID: invalidCID, role: "assistant", text: invalidSchema)
        await model.open(invalidCID)
        let invalidID = model.items.last!.id
        precondition(!ChatFormParser.hasForm(in: model.items.last!.text), "an invalid XML form must never bind")
        precondition(!model.submitForm(invalidID), "an invalid XML form must never submit")
        await model.open(cid)
        precondition(model.formIsActive(messageID) && ChatFormParser.hasForm(in: model.items.last!.text),
                     "reopening the source history must keep the XML form available")
        // Switching conversations drops the in-memory draft, so re-enter the answers before submitting.
        model.setFormAnswers(answers, for: messageID)
        precondition(model.formAnswers(messageID) == answers)

        if app.agent == nil {
            app.preferences.automaticUpdates = false
            await app.start()
        }
        app.modelConfiguration = ModelConfiguration(baseURL: URL(string: "http://127.0.0.1:1/v1")!,
            modelName: "xml-form-regression", credentialRef: "Asky-xml-unset-" + UUID().uuidString)
        let reply = form.reply(answers)
        precondition(model.submitForm(messageID), "a completed XML form must enter the normal submit path")
        precondition(!model.submitForm(messageID), "double submission must be rejected")
        precondition(model.formAnswers(messageID) == answers, "submission must retain the exact selected answers")
        model.setFormAnswers(["title": ["不能覆盖"]], for: messageID)
        precondition(model.formAnswers(messageID) == answers, "submitted answers must be immutable")
        precondition(model.items.filter { $0.kind == .user && $0.text == reply }.count == 1,
                     "the XML form reply must reach history exactly once")
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        precondition(!model.isRunning)
        precondition(!model.formIsActive(messageID) && !model.submitForm(messageID),
                     "a submitted XML form must never unlock again")
        precondition(model.formAnswers(messageID) == answers)
        await model.open(cid)
        precondition(!model.formIsActive(messageID) && model.formAnswers(messageID) == answers)
        print("XML form passed: terminator preserved, binding gate, answers, submit, double-submit rejection and invalid fallback")
    }

    /// Re-invoking the AI window (already visible, or after closing it) must never discard
    /// answers the user typed into a form but has not submitted yet.
    static func agentFormDraftRegression(app: AppModel) async throws {
        let store = ConversationStore(app.store)
        let application = NSApplication.shared
        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        let schema = """
        ```asky-form
        {"title":"公式需求"}
        {"id":"goal","type":"text","label":"这个公式要算什么","required":true}
        ```
        """
        let cid = try store.create(title: "唤起窗口草稿回归")
        try store.append(conversationID: cid, role: "user", text: "帮我写公式")
        let form = try store.append(conversationID: cid, role: "assistant", text: schema)

        controller.show()
        let window = application.windows.last { $0.title == "Asky AI" }!
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        precondition(model.items.contains { $0.id == form.id }, "首次唤起必须加载时间线上的待填表单")
        model.setFormAnswers(["goal": ["求和"]], for: form.id)
        precondition(model.formValues[form.id]?["goal"] == ["求和"], "未提交的答案必须记录为草稿")

        // 1. An already visible window keeps the view it is showing and its unsubmitted answers.
        controller.show()
        try await Task.sleep(for: .milliseconds(150))
        precondition(model.formValues[form.id]?["goal"] == ["求和"], "已可见窗口再次唤起必须保留未提交草稿")
        precondition(model.formIsActive(form.id), "已可见窗口再次唤起必须保留可提交表单")

        // 2. Closing and re-invoking the window must keep the same answers.
        window.close()
        try await Task.sleep(for: .milliseconds(150))
        precondition(!window.isVisible, "关闭窗口后必须不可见")
        controller.show()
        try await Task.sleep(for: .milliseconds(250))
        precondition(model.formValues[form.id]?["goal"] == ["求和"], "重新唤起窗口必须保留未提交草稿")

        // 3. A direct timeline reload keeps unsubmitted answers.
        await model.resumeTimeline()
        precondition(model.formValues[form.id]?["goal"] == ["求和"], "resumeTimeline 必须保留未提交草稿")

        // 4. Drafts whose form no longer exists are still dropped.
        model.formValues["missing-form"] = ["goal": ["过期草稿"]]
        await model.resumeTimeline()
        precondition(model.formValues["missing-form"] == nil, "不在页面上的表单草稿必须被清理")

        // 5. Deleting a conversation drops its form draft and never resurrects it.
        let doomed = try store.create(title: "待删除表单会话")
        let doomedForm = try store.append(conversationID: doomed, role: "assistant", text: schema)
        await model.resumeTimeline()
        model.setFormAnswers(["goal": ["待删除答案"]], for: doomedForm.id)
        precondition(model.formValues[doomedForm.id]?["goal"] == ["待删除答案"])
        let deletedDoomed = await app.deleteConversationHistory(doomed)
        precondition(deletedDoomed, "删除会话必须成功")
        precondition(model.formValues[doomedForm.id] == nil, "删除会话必须清理其表单草稿")
        precondition(!model.formIsActive(doomedForm.id) && !model.submitForm(doomedForm.id), "已删除表单不得提交")
        controller.show()
        await model.resumeTimeline()
        precondition(model.formValues[doomedForm.id] == nil && !model.formIsActive(doomedForm.id),
                     "删除后再次唤起不得恢复已删除表单")
        precondition(model.formValues[form.id]?["goal"] == ["求和"], "删除其他会话必须保留当前未提交草稿")

        // 6. Submitting consumes the form: no draft lingers and no re-invocation revives it.
        let storage = AgentSessionStorage(root: app.store.root.appending(path: "runtime"))
        let host = AgentHost(
            launcher: {
                NativeRuntime(storage: storage, client: NativeModelClient(transport: { _, delta in
                    delta("已收到表单")
                    return NativeCompletion(text: "已收到表单")
                }))
            },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "secret") },
            toolsProvider: { [] },
            toolHandler: { request in ExecutionResult(requestID: request.requestID, status: .completed, output: [:]) }
        )
        app.modelConfiguration = ModelConfiguration(baseURL: URL(string: "https://example.test/v1")!,
                                                    modelName: "mock", credentialRef: "mock-key")
        app.replaceAgentForTesting(host)
        defer { Task { await host.shutdown() } }
        precondition(model.submitForm(form.id), "填写完成的表单必须可以提交")
        precondition(model.formValues[form.id] == nil, "提交后不得残留草稿")
        for _ in 0..<200 where model.isRunning { try await Task.sleep(for: .milliseconds(25)) }
        precondition(!model.isRunning, "提交后的任务必须结束")
        precondition(!model.formIsActive(form.id) && !model.submitForm(form.id), "已提交表单不得重复提交")
        controller.show()
        window.close()
        try await Task.sleep(for: .milliseconds(150))
        controller.show()
        try await Task.sleep(for: .milliseconds(200))
        precondition(model.formValues[form.id] == nil, "提交后再次唤起不得恢复草稿")
        precondition(!model.formIsActive(form.id), "提交后再次唤起不得恢复可提交状态")
        precondition(model.formAnswers(form.id) == ["goal": ["求和"]], "提交后的答案必须保持已提交快照")

        // 7. A form older than the loaded page keeps its answers across reloads, hidden re-open,
        //    showNewConversation and scrolling back; deleting it still drops the draft.
        let older = try store.create(title: "较旧表单草稿回归")
        let olderForm = try store.append(conversationID: older, role: "assistant", text: schema)
        for index in 0..<(AgentModel.firstPage + 12) {
            try store.append(conversationID: older, role: "user", text: "后续消息 \(index)")
        }
        await model.resumeTimeline()
        precondition(!model.items.contains { $0.id == olderForm.id }, "较旧表单必须落在已加载页面之外")
        var pages = 0
        while !model.items.contains(where: { $0.id == olderForm.id }), model.hasOlder, pages < 10 {
            await model.loadOlder()
            pages += 1
        }
        precondition(model.items.contains { $0.id == olderForm.id }, "翻回后必须能再次看到较旧表单")
        model.setFormAnswers(["goal": ["较旧答案"]], for: olderForm.id)
        precondition(model.formValues[olderForm.id]?["goal"] == ["较旧答案"])
        await model.resumeTimeline()
        precondition(!model.items.contains { $0.id == olderForm.id }, "重载后较旧表单仍在页面之外")
        precondition(model.formValues[olderForm.id]?["goal"] == ["较旧答案"], "页面之外的草稿必须在重载后保留")
        window.close()
        try await Task.sleep(for: .milliseconds(150))
        controller.show()
        try await Task.sleep(for: .milliseconds(200))
        precondition(model.formValues[olderForm.id]?["goal"] == ["较旧答案"], "隐藏重开必须保留页面之外的草稿")
        controller.showNewConversation()
        precondition(model.formValues[olderForm.id]?["goal"] == ["较旧答案"], "showNewConversation 必须保留页面之外的草稿")
        pages = 0
        while !model.items.contains(where: { $0.id == olderForm.id }), model.hasOlder, pages < 10 {
            await model.loadOlder()
            pages += 1
        }
        precondition(model.items.contains { $0.id == olderForm.id }, "翻回后必须能再次看到较旧表单")
        precondition(model.formAnswers(olderForm.id)["goal"] == ["较旧答案"], "翻回后必须恢复未提交草稿")
        let deletedOlder = await app.deleteConversationHistory(older)
        precondition(deletedOlder, "删除较旧会话必须成功")
        precondition(model.formValues[olderForm.id] == nil, "删除会话必须清理页面之外表单的草稿")

        // 8. Retention stays bounded while every kept draft remains valid.
        let bounded = try store.create(title: "草稿上限回归")
        var boundedIDs: [String] = []
        for _ in 0..<(AgentModel.formDraftLimit + 6) {
            boundedIDs.append(try store.append(conversationID: bounded, role: "assistant", text: schema).id)
        }
        await model.open(bounded)
        for id in boundedIDs { model.setFormAnswers(["goal": ["答案 \(id)"]], for: id) }
        precondition(model.formValues.count == boundedIDs.count)
        await model.resumeTimeline()
        precondition(model.formValues.count <= AgentModel.formDraftLimit, "保留的草稿必须受上限约束")
        precondition(Set(model.formValues.keys).isSubset(of: Set(boundedIDs)), "保留的草稿必须仍然有效")
        print("Agent form draft passed: visible re-show, close + re-show, timeline reload, invalidation, deletion, submitted state, off-page drafts and bounded retention")
    }

    static func singleFieldFormRegression(app: AppModel) async throws {
        let store = ConversationStore(app.store)
        let model = AgentModel(app: app)
        app.preferences.automaticUpdates = false
        await app.start()
        app.modelConfiguration = ModelConfiguration(baseURL: URL(string: "http://127.0.0.1:1/v1")!,
            modelName: "single-field-regression", credentialRef: "Asky-single-unset-" + UUID().uuidString)

        func allViews(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(allViews) }
        func clickView(_ view: NSView, in targetWindow: NSWindow) {
            let rect = view.convert(view.bounds, to: nil)
            let point = NSPoint(x: rect.minX + min(40, rect.width / 2), y: rect.midY)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: targetWindow.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                targetWindow.sendEvent(event)
            }
        }
        func capture(_ view: NSView, to path: String) throws {
            view.layoutSubtreeIfNeeded()
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: path))
        }

        // 1. Single-field radio with prose: no title, no field label, no submit button, instant tap-to-submit.
        let radioSource = """
        你遇到了什么问题？
        ```asky-form
        {"id":"issue","type":"radio","label":"遇到的问题","options":["无法连接网络","页面加载缓慢","账号登录失败"],"required":true}
        ```
        """
        let cid1 = try store.create(title: "单项单选回归")
        try store.append(conversationID: cid1, role: "user", text: "帮我排查一下")
        let radioMsg = try store.append(conversationID: cid1, role: "assistant", text: radioSource)
        await model.open(cid1)
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 460, height: 340),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Asky Single-Field Form Regression"
        defer { window.orderOut(nil) }
        window.appearance = NSAppearance(named: .aqua)
        let radioView = NSHostingView(rootView: ChatReplyView(
            text: radioSource,
            values: Binding(get: { model.formAnswers(radioMsg.id) }, set: { model.setFormAnswers($0, for: radioMsg.id) }),
            active: model.formIsActive(radioMsg.id),
            submit: { model.submitForm(radioMsg.id) }
        ).padding(20)
         .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
         .background(Color(white: 0.96)).environment(\.colorScheme, .light))
        window.contentView = radioView
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(250))
        radioView.layoutSubtreeIfNeeded()
        precondition(!allViews(radioView).contains { $0.identifier?.rawValue == "chat-form-submit" },
                     "Single-field radio must not render a submit button")
        try capture(radioView, to: "build/form-single-radio-light.png")

        let slowOption = allViews(radioView).first { $0.identifier?.rawValue == "chat-form-option-页面加载缓慢" }!
        clickView(slowOption, in: window)
        try await Task.sleep(for: .milliseconds(120))
        precondition(!model.formIsActive(radioMsg.id), "Clicking a single-field radio option must submit immediately")
        precondition(model.items.contains { $0.kind == .user && $0.text == "页面加载缓慢" },
                     "Single-field radio reply must send the clean selected answer without title/label")
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(20)) }

        // 2. Single-field multi with prose: no title/label, submit button visible from the start, toggling does not auto-submit.
        let multiSource = """
        下面哪些情况你遇到过？可以多选：
        ```asky-form
        {"id":"symptoms","type":"multi","label":"症状","options":["启动白屏","偶发闪退","同步延迟"]}
        ```
        """
        let cid2 = try store.create(title: "单项多选回归")
        let multiMsg = try store.append(conversationID: cid2, role: "assistant", text: multiSource)
        await model.open(cid2)
        let multiView = NSHostingView(rootView: ChatReplyView(
            text: multiSource,
            values: Binding(get: { model.formAnswers(multiMsg.id) }, set: { model.setFormAnswers($0, for: multiMsg.id) }),
            active: model.formIsActive(multiMsg.id),
            submit: { model.submitForm(multiMsg.id) }
        ).padding(20)
         .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
         .background(Color(white: 0.96)).environment(\.colorScheme, .light))
        window.contentView = multiView
        try await Task.sleep(for: .milliseconds(200))
        multiView.layoutSubtreeIfNeeded()
        precondition(allViews(multiView).contains { $0.identifier?.rawValue == "chat-form-submit" },
                     "Single-field multi must always render a submit button")
        try capture(multiView, to: "build/form-single-multi-initial-light.png")

        let crashOption = allViews(multiView).first { $0.identifier?.rawValue == "chat-form-option-偶发闪退" }!
        clickView(crashOption, in: window)
        try await Task.sleep(for: .milliseconds(120))
        multiView.layoutSubtreeIfNeeded()
        precondition(model.formIsActive(multiMsg.id), "Clicking a multi option must not auto-submit")
        precondition(allViews(multiView).contains { $0.identifier?.rawValue == "chat-form-submit" },
                     "Single-field multi must keep its submit button after selection")
        try capture(multiView, to: "build/form-single-multi-selected-light.png")
        print("Single-field inline form passed: no title, no label, instant radio submit, and multi submit button")
    }

    static func formPreview(app: AppModel, model: AgentModel) async throws {
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "会议安排")
        try store.append(conversationID: cid, role: "user", text: "帮我安排会议，先让我选择时间和议题。")
        await model.open(cid)
        let prefix = "请补充会议信息：\n\n```asky-form\n{\"title\":\"会议安排\"}\n{\"id\":\"title\",\"type\":\"text\",\"label\":\"会议名称\",\"required\":true}\n"
        var rest = """
        {"id":"duration","type":"radio","label":"会议时长","options":["30 分钟","60 分钟"],"required":true}
        {"id":"topics","type":"multi","label":"讨论议题","options":["设计方案","开发计划"]}
        {"id":"when_dt","type":"datetime","label":"会议时间","required":true}
        ```
        填好后我马上帮你创建日程。
        """
        let testingCustom = CommandLine.arguments.contains("--custom-preview")
        let testingRadio = CommandLine.arguments.contains("--radio-preview") || testingCustom
        let testingComponents = CommandLine.arguments.contains("--components-preview")
        let testingTime = CommandLine.arguments.contains("--time-preview") || testingComponents
        if testingTime && !testingComponents {
            rest = """
            {"id":"duration","type":"radio","label":"会议时长","options":["30 分钟","60 分钟"],"required":true}
            {"id":"slot","type":"datetime_range","label":"会议时段","required":true}
            {"id":"when_dt","type":"datetime","label":"会议时间","required":true}
            {"id":"day","type":"date","label":"会议日期","required":true}
            {"id":"time","type":"time","label":"具体时间","required":true}
            ```
            """
        }
        if testingComponents {
            rest = """
            {"id":"duration","type":"radio","label":"会议时长","options":["30 分钟","60 分钟"],"required":true}
            {"id":"time","type":"time","label":"时分秒","components":["hour","minute","second"],"required":true}
            {"id":"countdown","type":"duration","label":"仅分秒","components":["minute","second"],"required":true}
            {"id":"seconds","type":"duration","label":"仅秒钟","components":["second"],"required":true}
            ```
            """
        }
        if testingRadio {
            rest = """
            {"id":"duration","type":"select","label":"会议时长（兼容旧 select）","options":["30 分钟","60 分钟"],"required":true}
            {"id":"plan","type":"radio","label":"选择方案（单选）","options":["方案 A","方案 B","方案 C"],"required":true}
            {"id":"when","type":"radio","label":"执行时间（独立单选组）","options":["现在","稍后"],"required":true}
            {"id":"topics","type":"multi","label":"讨论议题（多选）","options":["设计方案","开发计划"]}
            ```
            """
        }
        if testingCustom {
            rest = rest.replacingOccurrences(of: "\"type\":\"radio\"", with: "\"allowCustom\":true,\"type\":\"radio\"")
            rest = rest.replacingOccurrences(of: "\"type\":\"select\"", with: "\"allowCustom\":true,\"type\":\"select\"")
        }
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        // show() restores the global timeline; bind the simulated reply to its real segment.
        await model.open(cid)
        let window = NSApplication.shared.windows.first { $0.title == "Asky AI" }!
        window.setContentSize(NSSize(width: 760, height: (testingCustom || testingRadio) ? 1020 : 840))
        defer { window.orderOut(nil) }
        func capture(_ name: String) throws {
            let view = window.contentView!
            view.layoutSubtreeIfNeeded()
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/form-" + name + ".png"))
        }
        model.beginResponse(taskID: "form-stream")
        model.handle(.textDelta(taskID: "form-stream", prefix), conversationID: cid)
        try await Task.sleep(for: .milliseconds(150))
        precondition(!model.items.contains { $0.kind == .assistant }, "Forms must stay hidden while the reply is being prepared")
        try capture("pending")
        model.handle(.message(taskID: "form-stream", prefix + rest), conversationID: cid)
        precondition(!model.items.contains { $0.kind == .assistant }, "Even a complete message must wait for task completion")
        model.handle(.taskState(taskID: "form-stream", .completed), conversationID: cid)
        model.finishTask(conversationID: cid)
        let messageID = model.items.last!.id
        try await Task.sleep(for: .milliseconds(250))
        precondition(model.formIsActive(messageID), "completed form must remain active after scheduled cleanup")
        func editableField(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.compactMap { editableField($0) }.first
        }
        func allViews(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(allViews)
        }
        let answerField = editableField(window.contentView!)
        if let field = answerField {
            func measureFormGeometry() -> (field: NSRect, submit: NSRect, clipY: CGFloat, docH: CGFloat) {
                window.contentView?.layoutSubtreeIfNeeded()
                let scroll = allViews(window.contentView!).compactMap { $0 as? NSScrollView }.first {
                    field.isDescendant(of: $0)
                }
                let submit = allViews(window.contentView!).first { $0.identifier?.rawValue == "chat-form-submit" }
                return (
                    field.convert(field.bounds, to: nil),
                    submit.map { $0.convert($0.bounds, to: nil) } ?? .zero,
                    scroll?.contentView.bounds.origin.y ?? 0,
                    scroll?.documentView?.bounds.height ?? 0
                )
            }
            func sendFocusClick(at point: NSPoint) {
                let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
                window.sendEvent(down)
                window.sendEvent(up)
            }
            func assertNoVerticalShift(_ a: (field: NSRect, submit: NSRect, clipY: CGFloat, docH: CGFloat),
                                       _ b: (field: NSRect, submit: NSRect, clipY: CGFloat, docH: CGFloat),
                                       _ label: String) {
                precondition(abs(a.field.minY - b.field.minY) < 0.1 && abs(a.field.height - b.field.height) < 0.1,
                             "Form field must not shift vertically on \(label): \(a.field) -> \(b.field)")
                precondition(abs(a.submit.minY - b.submit.minY) < 0.1 && abs(a.submit.height - b.submit.height) < 0.1,
                             "Form submit button must not shift vertically on \(label): \(a.submit) -> \(b.submit)")
                precondition(abs(a.clipY - b.clipY) < 0.1 && abs(a.docH - b.docH) < 0.1,
                             "Transcript scroll/document height must not shift on \(label): clipY \(a.clipY)->\(b.clipY), docH \(a.docH)->\(b.docH)")
            }
            // Verify focusing and blurring a form input causes zero vertical layout shift even in a scrollable transcript.
            window.setContentSize(NSSize(width: 600, height: 700))
            window.center()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(250))
            if let composer = allViews(window.contentView!).compactMap({ $0 as? NSTextView })
                .first(where: { $0.isEditable && !$0.isFieldEditor }) {
                window.makeFirstResponder(composer)
                try await Task.sleep(for: .milliseconds(120))
            }
            let atComposer = measureFormGeometry()
            sendFocusClick(at: NSPoint(x: atComposer.field.midX, y: atComposer.field.midY))
            try await Task.sleep(for: .milliseconds(150))
            let atField = measureFormGeometry()
            assertNoVerticalShift(atComposer, atField, "composer->field focus")
            sendFocusClick(at: NSPoint(x: 16, y: window.contentLayoutRect.midY))
            try await Task.sleep(for: .milliseconds(150))
            let atBlur = measureFormGeometry()
            assertNoVerticalShift(atField, atBlur, "field->blur")
            sendFocusClick(at: NSPoint(x: atBlur.field.midX, y: atBlur.field.midY))
            try await Task.sleep(for: .milliseconds(150))
            let atRefocus = measureFormGeometry()
            assertNoVerticalShift(atBlur, atRefocus, "blur->field refocus")
            window.makeFirstResponder(nil)
            window.setContentSize(NSSize(width: 760, height: (testingCustom || testingRadio) ? 1020 : 840))
            try await Task.sleep(for: .milliseconds(150))
        }
        if let field = answerField, window.makeFirstResponder(field), let editor = field.currentEditor() {
            editor.insertText("原生输入回归")
            try await Task.sleep(for: .milliseconds(100))
            precondition(model.formValues[messageID]?["title"] == ["原生输入回归"])
            func sendLeftClick(at point: NSPoint) {
                let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
                window.sendEvent(down)
                window.sendEvent(up)
            }
            let fieldRect = field.convert(field.bounds, to: nil)
            sendLeftClick(at: NSPoint(x: fieldRect.midX, y: fieldRect.midY))
            precondition(field.currentEditor() != nil && window.firstResponder === field.currentEditor(),
                         "Clicking inside the focused form field must keep focus")
            let blankPoint = NSPoint(x: 16, y: window.contentLayoutRect.midY)
            sendLeftClick(at: blankPoint)
            try await Task.sleep(for: .milliseconds(80))
            precondition(field.currentEditor() == nil && (window.firstResponder as? NSTextView)?.isEditable != true,
                         "Clicking blank space in AgentWindow must blur the focused form field")
            precondition(model.formValues[messageID]?["title"] == ["原生输入回归"],
                         "Blurring the form field by clicking blank space must preserve its text")
            if let composer = allViews(window.contentView!).compactMap({ $0 as? NSTextView })
                .first(where: { $0.isEditable && !$0.isFieldEditor }),
               window.makeFirstResponder(composer) {
                try await Task.sleep(for: .milliseconds(80))
                precondition(window.firstResponder === composer, "Composer should focus before outside-click blur check")
                sendLeftClick(at: blankPoint)
                try await Task.sleep(for: .milliseconds(80))
                precondition(window.firstResponder !== composer && (window.firstResponder as? NSTextView)?.isEditable != true,
                             "Clicking blank space in AgentWindow must also blur the focused composer")
            }
        } else { preconditionFailure("The complete reply must expose an editable native form") }
        try capture("complete")
        precondition(!allViews(window.contentView!).contains { $0 is NSPopUpButton },
                     "Chat forms must never render select dropdowns (NSPopUpButton)")
        let _ = allViews(window.contentView!).first { $0.identifier?.rawValue == "chat-form-submit" }
            ?? { preconditionFailure("Missing chat-form-submit button marker") }()
        func editableFields(_ view: NSView) -> [NSTextField] {
            allViews(view).compactMap { ($0 as? NSTextField).flatMap { $0.isEditable ? $0 : nil } }
        }
        func findMarker(_ id: String, in root: NSView) -> NSView {
            if let match = allViews(root).first(where: { $0.identifier?.rawValue == id }) {
                return match
            }
            let ids = allViews(root).compactMap { $0.identifier?.rawValue }.filter { $0.hasPrefix("chat-form-") }
            preconditionFailure("Missing chat form control '\(id)'. Found: \(ids)")
        }
        func findMarkers(_ id: String, in root: NSView) -> [NSView] {
            allViews(root).filter { $0.identifier?.rawValue == id }
        }
        func clickView(_ view: NSView, in targetWindow: NSWindow) {
            if let scroll = view.enclosingScrollView, let doc = scroll.documentView {
                let rectInDoc = doc.convert(view.bounds, from: view)
                let visibleHeight = scroll.contentView.bounds.height
                let targetY = rectInDoc.midY - visibleHeight * 0.45
                var bounds = scroll.contentView.bounds
                bounds.origin.y = targetY
                scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(bounds).origin)
                scroll.reflectScrolledClipView(scroll.contentView)
                targetWindow.contentView?.layoutSubtreeIfNeeded()
            }
            let rect = view.convert(view.bounds, to: nil)
            let point = NSPoint(x: rect.minX + min(40, rect.width / 2), y: rect.midY)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: targetWindow.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                targetWindow.sendEvent(event)
            }
        }
        func fieldNearMarker(_ id: String, in root: NSView) -> NSTextField {
            let marker = findMarker(id, in: root)
            let markerRect = marker.convert(marker.bounds, to: root)
            let candidates = editableFields(root)
            guard let match = candidates.first(where: { field in
                let rect = field.convert(field.bounds, to: root)
                return markerRect.insetBy(dx: -4, dy: -4).intersects(rect)
            }) else {
                preconditionFailure("Missing editable field inside marker '\(id)'")
            }
            return match
        }
        let duration30 = findMarker("chat-form-option-30 分钟", in: window.contentView!)
        clickView(duration30, in: window)
        try await Task.sleep(for: .milliseconds(80))
        precondition(model.formValues[messageID]?["duration"] == ["30 分钟"],
                     "radio selection (including legacy select) must update the answer")
        if testingCustom {
            let customMarkers = findMarkers("chat-form-option-" + NSLocalizedString("自己填写", comment: ""), in: window.contentView!)
            precondition(customMarkers.count >= 1)
            clickView(customMarkers[0], in: window)
            try await Task.sleep(for: .milliseconds(100))
            func customInput(_ view: NSView) -> NSTextField? {
                let target = NSLocalizedString("输入你的回答", comment: "")
                if let field = view as? NSTextField, field.isEditable,
                   field.placeholderString == target || field.placeholderAttributedString?.string == target { return field }
                return view.subviews.compactMap { customInput($0) }.first
            }
            let input = customInput(window.contentView!)!
            precondition(window.makeFirstResponder(input))
            input.currentEditor()!.insertText("45 分钟")
            try await Task.sleep(for: .milliseconds(100))
            precondition(model.formValues[messageID]?["duration"] == ["45 分钟"])
            clickView(duration30, in: window)
            try await Task.sleep(for: .milliseconds(100))
            precondition(model.formValues[messageID]?["duration"] == ["30 分钟"])
        }
        model.formValues[messageID]?["topics"] = ["设计方案"]
        if !testingComponents && !testingRadio {
            model.formValues[messageID]?["when_dt"] = ["2026-11-25 14:30"]
        }
        if testingRadio {
            let a = findMarker("chat-form-option-方案 A", in: window.contentView!)
            let b = findMarker("chat-form-option-方案 B", in: window.contentView!)
            let c = findMarker("chat-form-option-方案 C", in: window.contentView!)
            let later = findMarker("chat-form-option-稍后", in: window.contentView!)
            precondition(model.formValues[messageID]?["plan"] == nil, "radio must not silently preselect an answer")
            let rectABefore = a.convert(a.bounds, to: window.contentView!)
            let rectBBefore = b.convert(b.bounds, to: window.contentView!)
            clickView(a, in: window)
            try await Task.sleep(for: .milliseconds(80))
            window.contentView?.layoutSubtreeIfNeeded()
            let rectAAfter = a.convert(a.bounds, to: window.contentView!)
            let rectBAfter = b.convert(b.bounds, to: window.contentView!)
            precondition(abs(rectABefore.height - rectAAfter.height) < 0.01 && abs(rectABefore.width - rectAAfter.width) < 0.01,
                         "Selecting a radio option must not shift its layout size")
            precondition(abs(rectBBefore.origin.y - rectBAfter.origin.y) < 0.01,
                         "Selecting a radio option must not shift sibling option rows")
            precondition(model.formValues[messageID]?["plan"] == ["方案 A"])
            clickView(c, in: window)
            try await Task.sleep(for: .milliseconds(80))
            precondition(model.formValues[messageID]?["plan"] == ["方案 C"], "a radio group must keep only one selection")
            clickView(later, in: window)
            try await Task.sleep(for: .milliseconds(80))
            precondition(model.formValues[messageID]?["plan"] == ["方案 C"] && model.formValues[messageID]?["when"] == ["稍后"],
                         "separate groups must not clear each other")
            // Also verify toggling multi-select checkbox rows via real clicks without layout shift.
            let devTopic = findMarker("chat-form-option-开发计划", in: window.contentView!)
            let rectDevBefore = devTopic.convert(devTopic.bounds, to: window.contentView!)
            clickView(devTopic, in: window)
            try await Task.sleep(for: .milliseconds(80))
            window.contentView?.layoutSubtreeIfNeeded()
            let rectDevAfter = devTopic.convert(devTopic.bounds, to: window.contentView!)
            precondition(abs(rectDevBefore.height - rectDevAfter.height) < 0.01 && abs(rectDevBefore.width - rectDevAfter.width) < 0.01,
                         "Toggling a multi-select option must not shift its layout size")
            precondition(Set(model.formValues[messageID]?["topics"] ?? []) == Set(["设计方案", "开发计划"]))
            clickView(devTopic, in: window)
            try await Task.sleep(for: .milliseconds(80))
            precondition(model.formValues[messageID]?["topics"] == ["设计方案"])
            if testingCustom {
                // Each group owns a separate custom field and remembers its draft across switches.
                let customMarkers = findMarkers("chat-form-option-" + NSLocalizedString("自己填写", comment: ""), in: window.contentView!)
                let custom = customMarkers[1]
                clickView(custom, in: window)
                try await Task.sleep(for: .milliseconds(100))
                precondition(!ChatFormParser.form(in: prefix + rest)!.accepts(model.formValues[messageID]!))
                func customField(_ view: NSView) -> NSTextField? {
                    let target = NSLocalizedString("输入你的回答", comment: "")
                    if let field = view as? NSTextField, field.isEditable,
                       field.placeholderString == target || field.placeholderAttributedString?.string == target { return field }
                    return view.subviews.compactMap { customField($0) }.first
                }
                let field = customField(window.contentView!)!
                precondition(window.makeFirstResponder(field))
                field.currentEditor()!.insertText("先给我看改动，再决定")
                try await Task.sleep(for: .milliseconds(100))
                precondition(model.formValues[messageID]?["plan"] == ["先给我看改动，再决定"])
                clickView(a, in: window)
                try await Task.sleep(for: .milliseconds(100))
                precondition(model.formValues[messageID]?["plan"] == ["方案 A"])
                clickView(custom, in: window)
                try await Task.sleep(for: .milliseconds(100))
                precondition(model.formValues[messageID]?["plan"] == ["先给我看改动，再决定"])
                precondition(model.formValues[messageID]?["when"] == ["稍后"])
            }
        }
        func clickOutsideOverlay(in targetWindow: NSWindow) {
            let root = targetWindow.contentView!
            let overlay = allViews(root).first { $0.identifier?.rawValue == "form-picker-overlay" }
            let overlayRect = overlay.map { $0.convert($0.bounds, to: nil) } ?? .zero
            let size = targetWindow.frame.size
            let insidePoint = NSPoint(x: overlayRect.midX, y: overlayRect.midY)
            let insideEvent = NSEvent.mouseEvent(with: .leftMouseDown, location: insidePoint, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: targetWindow.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            precondition(FormPickerOverlayController.active?.handleLocalEvent(insideEvent) == false,
                         "Clicking inside the floating picker overlay must not dismiss it")

            let candidates: [NSPoint] = [
                NSPoint(x: size.width - 18, y: max(160, size.height * 0.55)),
                NSPoint(x: 10, y: max(160, size.height * 0.55)),
                NSPoint(x: size.width * 0.5, y: min(size.height - 90, overlayRect.maxY + 24)),
                NSPoint(x: size.width * 0.5, y: max(130, overlayRect.minY - 24)),
            ]
            let point = candidates.first { !overlayRect.insetBy(dx: -8, dy: -8).contains($0) } ?? NSPoint(x: 10, y: size.height * 0.5)
            let outsideEvent = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: targetWindow.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            precondition(FormPickerOverlayController.active?.handleLocalEvent(outsideEvent) == true,
                         "Clicking outside in the same window must dismiss the floating picker overlay and consume the click")
        }
        func hasOverlay(in root: NSView) -> Bool {
            allViews(root).contains { $0.identifier?.rawValue == "form-picker-overlay" }
        }
        func hasPopoverWindow() -> Bool {
            NSApplication.shared.windows.contains {
                $0 !== window && $0.isVisible && String(describing: type(of: $0)).contains("Popover")
            }
        }
        func captureWindowGlass(_ path: String) async throws {
            window.center()
            NSApp.activate(ignoringOtherApps: true)
            window.orderFrontRegardless()
            window.makeKeyAndOrderFront(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            let shot = Process()
            shot.executableURL = URL(filePath: "/usr/sbin/screencapture")
            shot.arguments = ["-x", "-l", String(window.windowNumber), path]
            try shot.run(); shot.waitUntilExit()
            precondition(shot.terminationStatus == 0)
        }
        if testingTime {
            func verifyTimeColumnHeaders(_ units: [String], in root: NSView, context: String) {
                precondition(ChatFormTimeColumn.headerFontSize == 13,
                             "\(context): ChatFormTimeColumn header font size must be 13pt (got \(ChatFormTimeColumn.headerFontSize))")
                let overlay = findMarker("form-picker-overlay", in: root)
                let overlayRect = overlay.convert(overlay.bounds, to: nil)
                for unit in units {
                    let header = findMarker("chat-form-time-header-\(unit)", in: root)
                    let headerRect = header.convert(header.bounds, to: nil)
                    let headerHeight = header.bounds.height
                    precondition(headerHeight >= 15 && headerHeight <= 22,
                                 "\(context): \(unit) header must render as a single 13pt line (height=\(headerHeight))")
                    precondition(overlayRect.insetBy(dx: -1, dy: -1).contains(headerRect),
                                 "\(context): \(unit) header \(headerRect) must stay inside overlay \(overlayRect)")
                    if let cell = allViews(root).first(where: { $0.identifier?.rawValue.hasPrefix("chat-form-unit-\(unit)-") == true }),
                       let scroll = cell.enclosingScrollView {
                        let scrollRect = scroll.convert(scroll.bounds, to: nil)
                        precondition(headerRect.minY >= scrollRect.maxY - 1,
                                     "\(context): \(unit) header \(headerRect) must sit above scroll list \(scrollRect) without overlap")
                        precondition(overlayRect.insetBy(dx: -1, dy: -1).contains(scrollRect),
                                     "\(context): \(unit) scroll list \(scrollRect) must not be clipped by overlay \(overlayRect)")
                    }
                }
            }
            if testingComponents {
                model.formValues[messageID]?["time"] = ["14:30:45"]
                model.formValues[messageID]?["countdown"] = ["03:30"]
                model.formValues[messageID]?["seconds"] = ["30"]
                try await Task.sleep(for: .milliseconds(100))
                precondition(model.formValues[messageID]?["countdown"] == ["03:30"])
                precondition(model.formValues[messageID]?["seconds"] == ["30"])
                precondition(model.formValues[messageID]?["time"] == ["14:30:45"], "only requested time components must be submitted")
            } else {
                model.formValues[messageID]?["time"] = ["14:30"]
                model.formValues[messageID]?["slot"] = ["2026-11-26 14:00 – 15:00"]
                model.formValues[messageID]?["when_dt"] = ["2026-11-25 14:30"]
                model.formValues[messageID]?["day"] = ["2026-11-26"]
                try await Task.sleep(for: .milliseconds(100))

                for (schemeName, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                    window.appearance = NSAppearance(named: appearance)
                    NSApp.activate(ignoringOtherApps: true)
                    window.makeKeyAndOrderFront(nil)
                    try await Task.sleep(for: .milliseconds(250))

                    // Verify single date/time/datetime triggers use compact widths while range triggers stay full-width.
                    let dtTrigger = findMarker("chat-form-picker-when_dt", in: window.contentView!)
                    let dayTrigger = findMarker("chat-form-picker-day", in: window.contentView!)
                    let timeFieldTrigger = findMarker("chat-form-picker-time", in: window.contentView!)
                    let slotFieldTrigger = findMarker("chat-form-picker-slot", in: window.contentView!)
                    let slotWidth = slotFieldTrigger.bounds.width
                    precondition(dayTrigger.bounds.width < slotWidth - 40, "Date trigger must be compact rather than full-width")
                    precondition(timeFieldTrigger.bounds.width < slotWidth - 40, "Time trigger must be compact rather than full-width")
                    precondition(dtTrigger.bounds.width < slotWidth - 40, "Datetime trigger must be compact rather than full-width")

                    // 1. Combined datetime anchored glass overlay (left-aligned to trigger)
                    clickView(dtTrigger, in: window)
                    try await Task.sleep(for: .milliseconds(380))
                    precondition(!hasPopoverWindow(), "Datetime picker must use in-window glass overlay, not NSPopover")
                    precondition(hasOverlay(in: window.contentView!), "Clicking datetime trigger must open glass overlay")
                    let dtOverlay = findMarker("form-picker-overlay", in: window.contentView!)
                    let dtOverlayRect = dtOverlay.convert(dtOverlay.bounds, to: nil)
                    let dtTriggerRect = dtTrigger.convert(dtTrigger.bounds, to: nil)
                    precondition(abs(dtOverlayRect.minX - dtTriggerRect.minX) <= 2.5,
                                 "Datetime picker overlay must be left-aligned with its trigger (overlay=\(dtOverlayRect.minX), trigger=\(dtTriggerRect.minX))")
                    verifyTimeColumnHeaders(["hour", "minute"], in: window.contentView!, context: "ChatFormDateTimePopover(\(schemeName))")
                    if schemeName == "dark" {
                        let content = window.contentView!
                        let day26 = findMarker("chat-form-day-2026-11-26", in: content)
                        clickView(day26, in: window)
                        try await Task.sleep(for: .milliseconds(100))
                        let minuteCell = findMarker("chat-form-unit-minute-31", in: content)
                        clickView(minuteCell, in: window)
                        try await Task.sleep(for: .milliseconds(120))
                        precondition(model.formValues[messageID]?["when_dt"] == ["2026-11-26 14:31"],
                                     "Combined overlay must update both date and time live")
                        let day25 = findMarker("chat-form-day-2026-11-25", in: content)
                        clickView(day25, in: window)
                        let restoreMinute = findMarker("chat-form-unit-minute-30", in: content)
                        clickView(restoreMinute, in: window)
                        try await Task.sleep(for: .milliseconds(120))
                    }
                    try await captureWindowGlass("build/form-datetime-popover-\(schemeName).png")
                    try capture("datetime-bitmap-\(schemeName)")
                    clickOutsideOverlay(in: window)
                    try await Task.sleep(for: .milliseconds(360))
                    precondition(!hasOverlay(in: window.contentView!), "Clicking outside must dismiss datetime overlay")

                    // 2. Merged datetime_range morphing glass overlay (start/end selection + cross-day highlight)
                    let slotTrigger = findMarker("chat-form-picker-slot", in: window.contentView!)
                    clickView(slotTrigger, in: window)
                    try await Task.sleep(for: .milliseconds(380))
                    precondition(!hasPopoverWindow(), "Datetime range picker must use in-window morphing glass overlay, not NSPopover")
                    precondition(hasOverlay(in: window.contentView!), "Clicking range trigger must open morphing glass overlay")
                    verifyTimeColumnHeaders(["hour", "minute"], in: window.contentView!, context: "ChatFormDateTimeRangePopover(\(schemeName))")
                    if schemeName == "dark" {
                        let content = window.contentView!
                        // Picking a start time >= existing end (14:00 – 15:00 -> start 16:00) must accept start and clear end.
                        let startHour16 = findMarker("chat-form-unit-hour-16", in: content)
                        clickView(startHour16, in: window)
                        try await Task.sleep(for: .milliseconds(100))
                        precondition(model.formValues[messageID]?["slot"] == ["2026-11-26 16:00 – "],
                                     "Selecting start >= end must update start and clear end")
                        precondition(!ChatFormParser.form(in: model.items.last!.text)!.accepts(model.formValues[messageID]!),
                                     "Cleared end must block form submission until re-selected")
                        // Selecting an off-screen hour (20) after real scrollWheel scrolling must work reliably.
                        try await Task.sleep(for: .milliseconds(120))
                        let startHour20 = findMarker("chat-form-unit-hour-20", in: content)
                        if let hourScroll = startHour20.enclosingScrollView {
                            let initialOrigin = hourScroll.contentView.bounds.origin.y
                            let probe = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -24, wheel2: 0, wheel3: 0)!
                            probe.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                            hourScroll.scrollWheel(with: NSEvent(cgEvent: probe)!)
                            let delta: Int32 = hourScroll.contentView.bounds.origin.y >= initialOrigin ? -24 : 24
                            for _ in 0..<12 {
                                let rectInClip = hourScroll.contentView.convert(startHour20.bounds, from: startHour20)
                                if hourScroll.contentView.bounds.insetBy(dx: 0, dy: 20).contains(rectInClip) { break }
                                if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0) {
                                    cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                                    if let ns = NSEvent(cgEvent: cg) {
                                        hourScroll.scrollWheel(with: ns)
                                    }
                                }
                            }
                            try await Task.sleep(for: .milliseconds(80))
                            let visibleClip = hourScroll.contentView.convert(startHour20.bounds, from: startHour20)
                            precondition(hourScroll.contentView.bounds.intersects(visibleClip),
                                         "scrollWheel must bring hour 20 into visible viewport")
                        }
                        let hour20Rect = startHour20.convert(startHour20.bounds, to: nil)
                        let hour20Point = NSPoint(x: hour20Rect.midX, y: hour20Rect.midY)
                        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            let ev = NSEvent.mouseEvent(with: type, location: hour20Point, modifierFlags: [],
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                            window.sendEvent(ev)
                        }
                        try await Task.sleep(for: .milliseconds(120))
                        precondition(model.formValues[messageID]?["slot"] == ["2026-11-26 20:00 – "],
                                     "Selecting scrolled hour 20 via real scrollWheel + click must update start")
                        precondition(startHour20.isAccessibilitySelected(),
                                     "Open picker UI must immediately reflect selected hour 20 without closing")
                        let startHour14 = findMarker("chat-form-unit-hour-14", in: content)
                        clickView(startHour14, in: window)
                        try await Task.sleep(for: .milliseconds(120))
                        precondition(model.formValues[messageID]?["slot"] == ["2026-11-26 14:00 – "],
                                     "Adjusting start while end is cleared must keep end cleared")
                        precondition(startHour14.isAccessibilitySelected(),
                                     "Open picker UI must immediately reflect selected hour 14 without closing")
                        let endTab = findMarker("chat-form-range-end", in: content)
                        clickView(endTab, in: window)
                        try await Task.sleep(for: .milliseconds(100))
                        let day28 = findMarker("chat-form-day-2026-11-28", in: content)
                        clickView(day28, in: window)
                        try await Task.sleep(for: .milliseconds(100))
                        let hour16 = findMarker("chat-form-unit-hour-16", in: content)
                        clickView(hour16, in: window)
                        try await Task.sleep(for: .milliseconds(100))
                        let minute05 = findMarker("chat-form-unit-minute-5", in: content)
                        clickView(minute05, in: window)
                        try await Task.sleep(for: .milliseconds(120))
                        precondition(model.formValues[messageID]?["slot"] == ["2026-11-26 14:00 – 2026-11-28 16:05"],
                                     "Range overlay must update end date and time live across days")
                        precondition(hour16.isAccessibilitySelected() && minute05.isAccessibilitySelected(),
                                     "Open range overlay must immediately highlight selected end hour 16 and minute 05")
                    }
                    try await captureWindowGlass("build/form-range-popover-\(schemeName).png")
                    try capture("range-bitmap-\(schemeName)")
                    if schemeName == "dark" {
                        // Verify Escape dismisses cleanly and preserves selection
                        let escEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                            isARepeat: false, keyCode: 53)!
                        precondition(FormPickerOverlayController.active?.handleLocalEvent(escEvent) == true,
                                     "Escape must dismiss open range overlay")
                    } else {
                        clickOutsideOverlay(in: window)
                    }
                    try await Task.sleep(for: .milliseconds(360))
                    precondition(!hasOverlay(in: window.contentView!), "Dismissing range overlay must remove it")
                    precondition(model.formValues[messageID]?["slot"] == ["2026-11-26 14:00 – 2026-11-28 16:05"],
                                 "Dismissing range overlay must keep selected range")
                }
            }
            if testingComponents {
                // Open the standalone time morphing glass overlay via its trigger button.
                for (schemeName, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                    window.appearance = NSAppearance(named: appearance)
                    NSApp.activate(ignoringOtherApps: true)
                    window.makeKeyAndOrderFront(nil)
                    try await Task.sleep(for: .milliseconds(250))
                    let timeTrigger = findMarker("chat-form-picker-time", in: window.contentView!)
                    clickView(timeTrigger, in: window)
                    try await Task.sleep(for: .milliseconds(380))
                    precondition(!hasPopoverWindow(), "Time picker must use in-window morphing glass overlay, not NSPopover")
                    precondition(hasOverlay(in: window.contentView!), "Clicking time trigger must open morphing glass overlay")
                    verifyTimeColumnHeaders(["hour", "minute", "second"], in: window.contentView!, context: "ChatFormTemporalPopover(\(schemeName))")
                    if schemeName == "dark" {
                        let content = window.contentView!
                        let minuteCell = findMarker("chat-form-unit-minute-31", in: content)
                        clickView(minuteCell, in: window)
                        try await Task.sleep(for: .milliseconds(120))
                        precondition(model.formValues[messageID]?["time"] == ["14:31:45"],
                                     "Clicking a minute cell in the overlay must update the time value")
                        let restoreCell = findMarker("chat-form-unit-minute-30", in: content)
                        clickView(restoreCell, in: window)
                        try await Task.sleep(for: .milliseconds(120))
                    }
                    try await captureWindowGlass("build/form-time-popover-\(schemeName).png")
                    try capture("time-bitmap-\(schemeName)")
                    clickOutsideOverlay(in: window)
                    try await Task.sleep(for: .milliseconds(360))
                    precondition(!hasOverlay(in: window.contentView!), "Clicking outside must dismiss time overlay")
                }
            }
        }
        precondition(editableField(window.contentView!) === answerField, "Editing must retain the same native field")
        precondition(model.formIsActive(messageID))
        precondition(ChatFormParser.form(in: model.items.last!.text)!.accepts(model.formValues[messageID]!))
        for (name, appearance, width) in [("light", NSAppearance.Name.aqua, 760.0),
                                           ("dark", .darkAqua, 760.0), ("narrow", .darkAqua, 560.0)] {
            window.appearance = NSAppearance(named: appearance)
            window.setContentSize(NSSize(width: width, height: 800))
            try await Task.sleep(for: .milliseconds(400))
            NSApplication.shared.activate()
            window.makeKeyAndOrderFront(nil)
            if let field = editableField(window.contentView!) { window.makeFirstResponder(field) }
            try await Task.sleep(for: .milliseconds(150))
            try capture(name)
            if CommandLine.arguments.contains("--forms-inspect") {
                try await captureWindowGlass("build/form-glass-" + name + ".png")
            }
            try capture("field-" + name + "-focused")
            window.makeFirstResponder(nil)
            try await Task.sleep(for: .milliseconds(100))
            try capture("field-" + name + "-idle")
        }
        if CommandLine.arguments.contains("--forms-inspect") {
            // Reproduce a bright desktop showing through dark glass instead of validating only black wallpaper.
            let underlay = NSWindow(contentRect: window.frame, styleMask: .borderless, backing: .buffered, defer: false)
            underlay.isReleasedWhenClosed = false
            underlay.backgroundColor = NSColor(white: 0.78, alpha: 1)
            underlay.isOpaque = true
            underlay.order(.below, relativeTo: window.windowNumber)
            defer { underlay.orderOut(nil) }
            window.makeFirstResponder(nil)
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(400))
            try await captureWindowGlass("build/form-glass-bright.png")
            // Click the datetime trigger to open the morphing glass overlay and verify click-outside dismissal.
            let dtTrigger = findMarker("chat-form-picker-when_dt", in: window.contentView!)
            clickView(dtTrigger, in: window)
            try await Task.sleep(for: .milliseconds(380))
            precondition(!hasPopoverWindow(), "Datetime picker must use in-window morphing glass overlay, not NSPopover")
            precondition(hasOverlay(in: window.contentView!), "Overlay must open in --forms-inspect")
            try await captureWindowGlass("build/form-calendar-popover.png")
            clickOutsideOverlay(in: window)
            try await Task.sleep(for: .milliseconds(360))
            precondition(!hasOverlay(in: window.contentView!), "Clicking outside must dismiss overlay in --forms-inspect")
            window.makeKeyAndOrderFront(nil)
        }
        // Exercise the actual submit path with an intentionally absent test credential. No model
        // request can leave the machine; the normal user-message append happens before that failure.
        let submittedValues = model.formValues[messageID]!
        let reply = ChatFormParser.form(in: prefix + rest)!.reply(submittedValues)
        app.preferences.automaticUpdates = false
        await app.start()
        precondition(app.agent != nil, "test bundle must locate the actual runtime")
        app.modelConfiguration = ModelConfiguration(baseURL: URL(string: "http://127.0.0.1:1/v1")!,
            modelName: "form-regression", credentialRef: "Asky-form-unset-" + UUID().uuidString)
        model.draft = "保留输入框草稿"
        let attachment = AttachmentRef(id: "draft-only", kind: .file, path: "/draft-only", mimeType: "text/plain", byteSize: 0, temporary: false)
        model.attachments = [attachment]
        precondition(model.submitForm(messageID), "valid form must enter the normal submit path")
        let submittedCID = model.conversationID!
        precondition(submittedCID != cid && model.items.last!.text == reply, "timeline replies use a fresh storage segment")
        precondition(model.items.last!.attachments.isEmpty, "form submission must not send composer attachments")
        precondition(model.draft == "保留输入框草稿" && model.attachments == [attachment])
        precondition(!model.submitForm(messageID), "double submission must be rejected")
        precondition(model.formAnswers(messageID) == submittedValues, "submission must retain the exact selected answers")
        model.setFormAnswers(["title": ["不能覆盖"]], for: messageID)
        precondition(model.formAnswers(messageID) == submittedValues, "submitted answers must be immutable")
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        precondition(!model.isRunning)
        await model.resumeTimeline()
        precondition(!model.formIsActive(messageID) && !model.submitForm(messageID))
        precondition(model.formAnswers(messageID) == submittedValues, "timeline restore must retain submitted answers")
        try await Task.sleep(for: .milliseconds(150))
        try capture("field-dark-disabled")
        // The intentionally missing credential appends an error after the submitted reply.
        precondition(model.state == .failed, "The test credential must fail without a real model call")
        precondition(model.items.filter { $0.kind == .user && $0.text == reply }.count == 1,
                     "The form reply must survive history exactly once, including when the request fails")
        let expectedFieldCount = (testingTime && !testingComponents) ? 6 : (testingComponents || testingRadio ? 5 : 4)
        precondition(ChatFormParser.form(in: model.items.first { $0.id == messageID }!.text)?.fields.count == expectedFieldCount)
        let restored = AgentModel(app: app)
        await restored.open(cid)
        precondition(!restored.formIsActive(messageID) && !restored.submitForm(messageID), "source-only history must never unlock a submitted form")
        precondition(restored.formAnswers(messageID) == submittedValues)
        try store.delete(submittedCID)
        await restored.resumeTimeline()
        precondition(!restored.formIsActive(messageID) && restored.formAnswers(messageID) == submittedValues,
                     "deleting the later reply must not unlock or erase the original submitted form")
        let readonly = NSHostingView(rootView: ChatReplyView(text: prefix + rest,
            values: Binding(get: { restored.formAnswers(messageID) }, set: { restored.setFormAnswers($0, for: messageID) }),
            active: restored.formIsActive(messageID), submit: { restored.submitForm(messageID) }).padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
        let readonlyWindow = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 600, height: 760),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        readonlyWindow.contentView = readonly
        readonlyWindow.appearance = NSAppearance(named: .aqua)
        readonlyWindow.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(200))
        readonly.layoutSubtreeIfNeeded()
        var submitButtons = 0
        var displayedAnswers: [String] = []
        func checkReadOnly(_ view: NSView) {
            if let button = view as? NSButton {
                precondition(!button.isEnabled, "submitted form buttons and choices must be disabled")
            }
            if view.identifier?.rawValue == "chat-form-submit" { submitButtons += 1 }
            if let field = view as? NSTextField {
                precondition(!field.isEditable || !field.isEnabled)
                displayedAnswers.append(field.stringValue)
            }
            view.subviews.forEach(checkReadOnly)
        }
        checkReadOnly(readonly)
        precondition(submitButtons == 1, "keep the disabled submit button visible")
        precondition(displayedAnswers.contains(submittedValues["title"]!.first!), "read-only text field must display its original answer")
        let readonlyCapture = Process()
        readonlyCapture.executableURL = URL(filePath: "/usr/sbin/screencapture")
        readonlyCapture.arguments = ["-x", "-o", "-l", String(readonlyWindow.windowNumber), "build/form-submitted-readonly.png"]
        try readonlyCapture.run(); readonlyCapture.waitUntilExit()
        precondition(readonlyCapture.terminationStatus == 0)
        readonlyWindow.orderOut(nil)
        // New session and opening history are native-only; no model calls are needed for rendering.
        await model.startNewConversation()
        precondition(model.formValues.isEmpty)
        await app.shutdown()
        print("Native form UI: hidden until completion, native typing, light/dark/narrow captures, history, replay prevention and cleanup passed")
    }

    static func historyRegression(app: AppModel) async throws {
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "工具历史回归")
        let model = AgentModel(app: app)
        await model.open(cid)
        let startedAt = Date()
        model.beginResponse(taskID: "history-turn", now: startedAt)
        model.handle(.message(taskID: "history-turn", "先检查日历"), conversationID: cid)
        for index in 0..<45 {
            let request = ActionRequest(requestID: "history-call-\(index)", tool: "calendar_search", arguments: .object([:]),
                taskID: "history-turn", origin: .agent(sessionID: cid), intent: .explicitRequest)
            model.handle(.toolCall(taskID: "history-turn", request), conversationID: cid)
            if index < 44 {
                model.handle(.toolResult(taskID: "history-turn", .failure(request.requestID, .permissionDenied, "请授权日历")), conversationID: cid)
            }
        }
        model.handle(.error(taskID: "history-turn", "执行已中断"), conversationID: cid)
        // Terminal events close the ledger to all subsequent message deltas.
        model.handle(.message(taskID: "history-turn", "请检查授权"), conversationID: cid)
        model.handle(.taskState(taskID: "history-turn", .pendingVerification), conversationID: cid)
        model.finishTask(conversationID: cid, now: startedAt.addingTimeInterval(13))
        let expected = model.items
        let reopened = AgentModel(app: app)
        await reopened.open(cid)
        precondition(reopened.items.count == AgentModel.firstPage)
        await reopened.loadOlder()
        precondition(reopened.items == expected, "Tool state, errors, ordering, response groups and elapsed time must survive paging/reopening")
        precondition(reopened.items.filter { if case .tool = $0.kind { true } else { false } }.count == 45)
        precondition(reopened.items.contains { $0.kind == .tool(.pendingVerification) })
        precondition(reopened.items.contains { $0.kind == .tool(.failed) && $0.needsPermissionSettings && $0.toolError == "请授权日历" })
        precondition(reopened.items.last(where: { $0.kind == .assistant })?.workSeconds == 13)
        precondition(!reopened.isRunning)
        let longID = try store.create(title: "长工具历史")
        await reopened.open(longID)
        reopened.beginResponse(taskID: "long-turn")
        for index in 0..<125 {
            let request = ActionRequest(requestID: "long-call-\(index)", tool: "calendar_search", arguments: .object([:]),
                taskID: "long-turn", origin: .agent(sessionID: longID), intent: .explicitRequest)
            reopened.handle(.toolCall(taskID: "long-turn", request), conversationID: longID)
        }
        reopened.handle(.toolResult(taskID: "long-turn", .failure("long-call-0", .permissionDenied, "迟到的结果")), conversationID: longID)
        reopened.finishTask(conversationID: longID)
        precondition(store.message("long-call-0", conversationID: longID)?.presentation?.toolStatus == .failed)
        precondition(store.messages(conversationID: longID, limit: 200).count == 125, "Evicted tool results must update their original record")
        await reopened.loadOlder()
        precondition(reopened.items.first?.id == "long-call-0", "History must remain pageable after the live window is trimmed")
        print("Historical transcript regression passed: tools, failure/permission state, interrupted tool, notices, errors, grouping, timing and pagination")
    }

    private static func checkMarkdownHandoff() {
        let blocks = StreamingMarkdownBlocks()
        precondition(!blocks.canReuse(for: "One"))
        precondition(blocks.split("One") == ["One"])
        precondition(blocks.canReuse(for: "One") && !blocks.canReuse(for: "Other"))
        let table = "| A | B |\n|---|---|\n| x | y |"
        precondition(blocks.split(table + "\n\nTail") == [table, "Tail"])
        precondition(blocks.canReuse(for: table + "\n\nTail complete"))
        precondition(!blocks.canReuse(for: table + "\n\n[id]: https://example.org"))
        precondition(!blocks.canReuse(for: table + "\n\n![a](image.png)"))
        precondition(!blocks.canReuse(for: "corrected\n\nTail"))

        var previous: ReplyStreamMarkdown?
        let lines = "👩‍💻 **strong**\r\n> ~~~ts\n> let x = 1\n> ~~~\n\n正文。[示例](https://example.org)\nwww.example.org"
        for source in (0...lines.count).map({ String(lines.prefix($0)) }) + ["rewrite\ntext", "new\r", "new\r\nline"] {
            for streaming in [false, true] {
                let incremental = ReplyStreamMarkdown(source, streaming: streaming, continuing: previous)
                let full = ReplyStreamMarkdown(source, streaming: streaming)
                precondition(incremental.count == full.count && incremental.steps == full.steps)
                for step in 0...full.steps {
                    precondition(incremental.end(from: 0, advancing: step) == full.end(from: 0, advancing: step))
                }
                if streaming { previous = incremental }
            }
        }

        func math(_ display: Bool = false, _ color: NSColor = .black, _ size: CGFloat = 14) -> ChatMathRenderer.Rendered {
            ChatMathRenderer.render(.init(source: "x^2", display: display), color: color, fontSize: size)!
        }
        let image = math()
        precondition(math() === image && math(true) !== image && math(false, .white) !== image)
        precondition(math(false, .black, 18) !== image)
        ChatMathRenderer.purgeCache()
        precondition(math() !== image)
        ChatMathRenderer.purgeCache()
        func number(_ i: Int) -> ChatMathRenderer.Rendered {
            ChatMathRenderer.render(.init(source: String(i), display: false), color: .black)!
        }
        let hot = number(0), cold = number(1)
        for i in 2..<256 { _ = number(i) }
        precondition(number(0) === hot)
        _ = number(256)
        precondition(number(0) === hot && number(1) !== cold)
        ChatMathRenderer.purgeCache()

        let text = (1...12).map { "Line **\($0)**" }.joined(separator: "\n\n")
        let host = NSHostingView(rootView: ChatMarkdownView(text: text, isStreaming: true))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 600),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        func first(_ view: NSView) -> ChatSelectableTextView? {
            if let view = view as? ChatSelectableTextView, view.string == "Line 1" { return view }
            return view.subviews.lazy.compactMap { first($0) }.first
        }
        host.layoutSubtreeIfNeeded()
        guard let original = first(host), let selection = original.selectionGroup else {
            preconditionFailure("Missing native stream selection")
        }
        original.setSelectedRange(NSRange(location: 0, length: 4))
        host.rootView = ChatMarkdownView(text: text + " completed", isStreaming: true)
        host.layoutSubtreeIfNeeded()
        host.rootView = ChatMarkdownView(text: text + " completed")
        host.layoutSubtreeIfNeeded()
        precondition(first(host) === original && selection.selectedText == "Line")
        selection.selectAll()
        precondition(selection.selectedText == (1...12).map { "Line \($0)" }.joined(separator: "\n") + " completed")
        precondition(!window.isVisible)

        // Regression for stack-overflow recursion when streaming leaf blocks forward streaming state.
        let streamingMermaid = "Intro paragraph\n\n```mermaid\ngraph TD\n  A-->B\n```"
        host.rootView = ChatMarkdownView(text: streamingMermaid, isStreaming: true)
        host.layoutSubtreeIfNeeded()
        host.rootView = ChatMarkdownView(text: streamingMermaid, isStreaming: false)
        host.layoutSubtreeIfNeeded()
        precondition(!window.isVisible)
    }

    private static func streamingMarkdownRegression() async throws {
        checkMarkdownHandoff()
        let split = StreamingMarkdownBlocks()
        let fence = "~~~swift\nlet a = 1\n\nlet b = 2\n~~~"
        let math = "$$\nx\n\ny\n$$"
        let stable = "intro\n\n" + fence + "\n\n" + math + "\n\n"
        for tail in ["a", "ab", "abc"] {
            precondition(split.split(stable + tail) == ["intro", fence, math, tail])
        }
        precondition(split.split("replacement") == ["replacement"])
        precondition(split.split("a\n\n~~~\nb\n\nc") == ["a", "~~~\nb\n\nc"])
        for list in ["1. first\n\n1. second\n\n1. third", "1. first\n\n2. second",
                     "9) first\n\n10) second", "- first\n\n- second", "* first\n\n* second", "+ first\n\n+ second"] {
            let stream = StreamingMarkdownBlocks()
            for length in 1...list.count {
                let partial = String(list.prefix(length))
                precondition(stream.split("intro\n\n" + partial) == ["intro", partial])
            }
            precondition(stream.split("intro\n\n\(list)\n\noutro") == ["intro", list, "outro"])
        }
        let intro = "👩‍💻 详情："
        let link = #"[官网](https://example.com/path_(a)?q=1&x=2 "Title")"#
        let tokens = [
            link, "[来源](https://example.com)", "[标签 [1]](https://example.com)",
            #"[转义\]标签](https://example.com/a\)b)"#,
            "![封面](https://example.com/photo.png)", "<https://example.com>",
            "https://example.com/path?q=1", "www.baidu.com", "www.baidu.com/s?wd=1",
            "`let x = [1]`", "**重点**", "~~删除~~"
        ]
        for token in tokens {
            for length in 1..<token.count {
                let source = intro + token.prefix(length)
                let plan = ReplyStreamMarkdown(String(source), streaming: true)
                precondition(plan.count == intro.count, "Leaked partial token: \(source.prefix(plan.count))")
            }
            let text = intro + token + "，然后继续。"
            for streaming in [true, false] {
                let plan = ReplyStreamMarkdown(text, streaming: streaming)
                precondition(plan.count == text.count)
                precondition(plan.steps == text.count - token.count + 1)
                for step in 1...plan.steps {
                    let end = plan.end(from: 0, advancing: step)
                    precondition(end <= intro.count || end >= intro.count + token.count)
                }
            }
        }
        let citation = "正文。（来源：[例子](https://example.com)）"
        let plan = ReplyStreamMarkdown(citation, streaming: false)
        precondition(plan.end(from: 3, advancing: 1) == citation.count)
        let boldCitation = "正文。**来源**：[例子](https://example.com)"
        precondition(ReplyStreamMarkdown(boldCitation, streaming: true).count == 3)
        precondition(ReplyStreamMarkdown(boldCitation, streaming: false).end(from: 3, advancing: 1) == boldCitation.count)
        let named = "正文。[示例](https://example.com)"
        precondition(ReplyStreamMarkdown(named, streaming: true).count == 3)
        precondition(ReplyStreamMarkdown(named + " ", streaming: true).count == 3)
        precondition(ReplyStreamMarkdown("正文。来源：[示例](https://example.com)", streaming: true).count == 3)
        precondition(ReplyStreamMarkdown("正文。（[示例](https://example.com)", streaming: true).count == 3)
        precondition(ReplyStreamMarkdown("正文。（[1](https://example.com)", streaming: true).count == 3)
        precondition(ReplyStreamMarkdown(named + "、[另一个](https://exa", streaming: true).count == 3)
        let continued = ReplyStreamMarkdown(named + " 还有内容", streaming: false)
        precondition(continued.end(from: 3, advancing: 1) == named.count + 2)
        let multiContinued = "正文。[甲](https://a.example.com)、[乙](https://b.example.com)发布预警。"
        let multiPlan = ReplyStreamMarkdown(multiContinued, streaming: false)
        precondition(multiPlan.end(from: 3, advancing: 1) == multiContinued.count - 4)
        let literal = "```swift\nlet a = [1, 2]\n```"
        precondition(ReplyStreamMarkdown(literal, streaming: false).end(from: 16, advancing: 1) == 17)
        for text in ["[未闭合](https://example", "数组 [1,2] 和 [3]", "正文\n未闭合 `", "x < y"] {
            precondition(ReplyStreamMarkdown(text, streaming: false).count == text.count)
        }

        // Dark-mode assistant bubbles must stay visibly distinct over both solid (#1C) and frosted (#24) dark canvases.
        let darkBubble = NSColor(SolidWindowPalette.chatBubble(.dark)).usingColorSpace(.sRGB)!
        for backdrop in [Double(0x1C) / 255.0, Double(0x24) / 255.0] {
            let composited = backdrop * (1.0 - Double(darkBubble.alphaComponent))
                + Double(darkBubble.redComponent) * Double(darkBubble.alphaComponent)
            precondition(composited - backdrop >= 0.05,
                         "Dark assistant bubble contrast too low over backdrop \(backdrop): composited=\(composited)")
        }

        // A link-only second bubble must stay absent until its closing delimiter.
        let stream = ReplyBubbleStream()
        let first = "你好"
        stream.receive(first + AgentMessageSplit.marker + link.dropLast(), responseID: "links")
        try await Task.sleep(for: .milliseconds(150))
        precondition(stream.visible.map(\.text) == [first])
        let second = link + "，更多信息见正文。"
        stream.finish([first, second].enumerated().map { index, text in
            ChatItem(id: stream.bubbleID(at: index), kind: .assistant, text: text)
        })
        for _ in 0..<250 where !stream.visible.isEmpty {
            precondition(stream.visible.first?.text == first)
            if stream.visible.count == 2 { precondition(stream.visible[1].text.hasPrefix(link)) }
            try await Task.sleep(for: .milliseconds(8))
        }
        precondition(stream.visible.isEmpty)
        print("Streaming Markdown passed: partial chunks, paced links, images, citations and literal text")
    }

    private static func streamingBubblesRegression(app: AppModel) async throws {
        let model = AgentModel(app: app)
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "连续回复")
        await model.open(cid)
        model.beginResponse(taskID: "live")
        let parts = ["第一条消息", "第二条消息", "第三条消息"]
        let reply = parts.joined(separator: AgentMessageSplit.marker)
        for length in 1..<AgentMessageSplit.marker.count {
            let prefix = parts[0] + AgentMessageSplit.marker.prefix(length)
            precondition(ReplyBubbleStream.previewParts(String(prefix)) == [parts[0]])
        }
        precondition(ReplyBubbleStream.previewParts("<asky-reaction>👍</asky-").isEmpty)
        precondition(ReplyBubbleStream.previewParts("前言\n<asky-form>\n{") == ["前言"])
        precondition(ReplyBubbleStream.previewParts("第一条\n```swift\nlet n = 1") == ["第一条", "```swift\nlet n = 1"])
        model.handle(.textDelta(taskID: "live", "第一"), conversationID: cid)
        for _ in 0..<100 where model.replyStream.visible.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let first = model.replyStream.visible
        precondition(first.map(\.text) == ["第一"] && model.items.isEmpty)
        let firstGroup = ChatResponseGroup(id: "live", items: [], isRunning: true, streamingReply: first)
        precondition(!firstGroup.showsThinkingIndicator && firstGroup.content == first)
        model.handle(.textDelta(taskID: "live", "条消息<asky-spl"), conversationID: cid)
        model.handle(.textDelta(taskID: "live", "it/>第二条消息<asky-split/>第三条消息"), conversationID: cid)
        model.handle(.message(taskID: "live", reply), conversationID: cid)
        model.handle(.taskState(taskID: "live", .completed), conversationID: cid)
        model.finishTask(conversationID: cid)
        let saved = model.items.filter { $0.kind == .assistant }
        precondition(saved.map(\.text) == parts && saved.first?.id == first.first?.id)
        var partials = Set<Int>()
        for _ in 0..<250 {
            let preview = model.replyStream.visible
            guard let last = preview.last else { break }
            let group = ChatResponseGroup(id: "live", items: saved, streamingReply: preview)
            precondition(group.content == preview && preview.allSatisfy(\.isStreaming))
            precondition(preview.map(\.id) == Array(saved.prefix(preview.count)).map(\.id))
            let index = preview.count - 1
            precondition(preview.dropLast().map(\.text) == Array(parts.prefix(index)))
            precondition(!last.text.isEmpty && parts[index].hasPrefix(last.text))
            if last.text != parts[index] { partials.insert(index) }
            try await Task.sleep(for: .milliseconds(8))
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            precondition(partials == [0, 1, 2], "Each bubble must have its own partial frame")
        }
        precondition(model.replyStream.visible.isEmpty)
        precondition(ChatShareTurnText.merged(from: saved) == parts.joined(separator: "\n\n"))
        // Bounded pacing prevents sudden multi-line jumps even on long replies or final catch-up.
        precondition(ReplyBubbleStream.stepSize(remainingSteps: 10) == 1)
        precondition(ReplyBubbleStream.stepSize(remainingSteps: 40) == 1)
        precondition(ReplyBubbleStream.stepSize(remainingSteps: 41) == 2)
        precondition(ReplyBubbleStream.stepSize(remainingSteps: 120) == 2)
        precondition(ReplyBubbleStream.stepSize(remainingSteps: 180) == 2)
        precondition(ReplyBubbleStream.stepSize(remainingSteps: 181) == 3)
        precondition(ReplyBubbleStream.stepSize(remainingSteps: 300) == 3)
        precondition(ReplyBubbleStream.stepSize(remainingSteps: 420) == 3)
        precondition(ReplyBubbleStream.stepSize(remainingSteps: 421) == 4)
        precondition(ReplyBubbleStream.stepSize(remainingSteps: 1000) == 4)

        // Long finished replies must stay smoothly paced instead of dumping in a few catch-up frames.
        let longStream = ReplyBubbleStream()
        let longReply = String(repeating: "平滑输出测试句子。", count: 25)
        longStream.finish([ChatItem(id: "long-final", kind: .assistant, text: longReply)])
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            var previousCount = longStream.visible.first?.text.count ?? 0
            precondition(previousCount > 0 && previousCount <= 4,
                         "Long finished reply must start with a bounded step, got \(previousCount)")
            var observedAdvances = 0
            for _ in 0..<80 {
                try await Task.sleep(for: .milliseconds(8))
                guard let currentText = longStream.visible.first?.text else { break }
                precondition(longReply.hasPrefix(currentText))
                if currentText.count > previousCount {
                    observedAdvances += 1
                    previousCount = currentText.count
                    if observedAdvances >= 4 { break }
                }
            }
            precondition(observedAdvances >= 4, "Long finished reply must advance smoothly over multiple frames")
            precondition(previousCount < longReply.count / 2,
                         "Long finished reply must not dump in six catch-up frames, got \(previousCount)/\(longReply.count)")
            longStream.reset()
        }

        // Clarification replies leave only a stored question and a cold snapshot.
        model.beginResponse(taskID: "clarify")
        let question = "请问你想查哪个城市的天气？"
        model.handle(.clarification(taskID: "clarify", question: question), conversationID: cid)
        model.handle(.taskState(taskID: "clarify", .awaitingInput), conversationID: cid)
        model.finishTask(conversationID: cid)
        precondition(model.items.last?.text == question && model.activeLanes.isEmpty)
        precondition(SuspendedTaskStore(app.store).snapshot(formMessageID: model.items.last!.id) != nil)
        precondition(model.replyStream.visible.isEmpty && model.replyStream.hiddenItemIDs.isEmpty)

        // A second parallel tool call or fast final reply must not abort an in-flight narration stream.
        model.beginResponse(taskID: "narration-order")
        let preTool = "我先查一查这个效果。"
        let fastFinal = "查到了，结果已经整理好。"
        model.handle(.textDelta(taskID: "narration-order", preTool), conversationID: cid)
        model.handle(.toolCall(taskID: "narration-order", ActionRequest(requestID: "p-tool-1", tool: "web_search", arguments: [:], origin: .agent(sessionID: cid), intent: .explicitRequest)), conversationID: cid)
        model.handle(.toolCall(taskID: "narration-order", ActionRequest(requestID: "p-tool-2", tool: "web_read_page", arguments: [:], origin: .agent(sessionID: cid), intent: .explicitRequest)), conversationID: cid)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            precondition(model.replyStream.visible.first?.kind == .toolNarration
                && model.replyStream.visible.first?.text != preTool,
                "Parallel tool call must keep narration streaming smoothly")
        }
        model.handle(.message(taskID: "narration-order", fastFinal), conversationID: cid)
        model.handle(.taskState(taskID: "narration-order", .completed), conversationID: cid)
        model.finishTask(conversationID: cid)
        var sawNarrationBeforeFinal = false
        var sawFinalPartial = false
        for _ in 0..<400 where !model.replyStream.visible.isEmpty || !model.replyStream.hiddenItemIDs.isEmpty {
            let live = model.replyStream.visible
            if live.contains(where: { $0.kind == .toolNarration }) {
                precondition(!live.contains(where: { $0.kind == .assistant }),
                             "Final reply must wait until preceding narration finishes streaming")
                sawNarrationBeforeFinal = true
            }
            if let reply = live.last(where: { $0.kind == .assistant }), reply.text != fastFinal {
                precondition(fastFinal.hasPrefix(reply.text))
                sawFinalPartial = true
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            precondition(sawNarrationBeforeFinal && sawFinalPartial,
                         "Narration and fast final reply must both reveal progressively in order")
        }

        model.beginResponse(taskID: "cancel")
        model.handle(.textDelta(taskID: "cancel", "未完成的内容"), conversationID: cid)
        model.handle(.taskState(taskID: "cancel", .cancelled), conversationID: cid)
        model.finishTask(conversationID: cid)
        await model.open(cid)
        try await Task.sleep(for: .milliseconds(80))
        precondition(model.replyStream.visible.isEmpty
            && model.items.filter { $0.kind == .assistant }.map(\.text) == parts + [question, fastFinal])
        print("Streaming reply regression passed: live prefixes, stable IDs, ordered bubbles, narrations, clarifications, cancellation and history")
    }

    static func toolRepliesRegression(app: AppModel, capture: Bool = false) async throws {
        let model = AgentModel(app: app)
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "打开 Claude Code")
        try store.append(conversationID: cid, role: "user", text: "帮我在 Orca 的 Asky 项目中打开 Claude Code")
        await model.open(cid)
        model.beginResponse(taskID: "complete-reply", now: Date().addingTimeInterval(-8))
        model.handle(.taskState(taskID: "complete-reply", .running), conversationID: cid)
        let controller = capture ? AgentWindowController(model: model, presentation: WindowPresentation()) : nil
        if let controller { controller.show() }
        func group() -> ChatResponseGroup {
            ChatResponseGroup(id: "complete-reply", items: model.items.filter { $0.responseID == "complete-reply" },
                              isRunning: model.isRunning, state: model.state,
                              streamingReply: model.replyStream.visible,
                              streamingHiddenIDs: model.replyStream.hiddenItemIDs)
        }
        func snapshot(_ name: String, delay: Duration = .milliseconds(300)) async throws {
            guard capture else { return }
            try await Task.sleep(for: delay)
            let view = NSApplication.shared.windows.first { $0.title == "Asky AI" }!.contentView!
            view.layoutSubtreeIfNeeded()
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/reply-activity-\(name).png"))
        }
        precondition(group().activityLabel == NSLocalizedString("思考中…", comment: ""))
        try await snapshot("thinking")
        try await snapshot("thinking-pulse", delay: .milliseconds(150))
        let narration = ["先查看项目。", "已找到项目，继续查看工作区。"]
        for (index, text) in narration.enumerated() {
            let midpoint = text.count / 2
            model.handle(.textDelta(taskID: "complete-reply", String(text.prefix(midpoint))), conversationID: cid)
            model.handle(.textDelta(taskID: "complete-reply", String(text.dropFirst(midpoint))), conversationID: cid)
            if index == 1 { model.handle(.message(taskID: "complete-reply", text), conversationID: cid) }
            precondition(model.latestLane?.streaming == text)
            precondition(!model.items.contains { $0.kind == .assistant }, "Progress narration must not be persisted as a final answer")
            if index == 0 { try await snapshot("before-tool") }
            let request = ActionRequest(requestID: "activity-tool-\(index)", tool: index == 0 ? "plugin_orca__cli_query" : "web_search", arguments: [:], origin: .agent(sessionID: cid), intent: .explicitRequest)
            model.handle(.toolCall(taskID: "complete-reply", request), conversationID: cid)
            precondition(group().tools.last?.kind == .tool(nil))
            precondition(model.latestLane?.streaming.isEmpty == true, "The next model completion must start with an empty stream")
            precondition(model.items.last(where: { $0.kind == .toolNarration })?.text == text,
                         "Pre-tool text remains stored without becoming visible dialogue")
            precondition(group().steps.filter { $0.kind == .toolNarration }.count == index + 1)
            var sawPartialNarration = false
            for _ in 0..<250 where !model.replyStream.visible.isEmpty || !model.replyStream.hiddenItemIDs.isEmpty {
                let current = group()
                precondition(!current.showsThinkingIndicator && current.content.allSatisfy { $0.kind == .toolNarration })
                precondition(current.content.count == index + 1, "Pre-tool narration must replace in place without duplicating")
                if let last = current.content.last, last.isStreaming, last.text != text {
                    precondition(text.hasPrefix(last.text))
                    sawPartialNarration = true
                }
                try await Task.sleep(for: .milliseconds(8))
            }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                precondition(sawPartialNarration, "Pre-tool narration must reveal progressively inside its bubble")
            }
            precondition(group().showsThinkingIndicator && group().content.allSatisfy { $0.kind == .toolNarration })
            precondition(group().content.map(\.text) == Array(narration.prefix(index + 1)),
                         "Each pre-tool bubble must display exactly once, including consecutive deltas")
            if index == 0 { try await snapshot("tool") }
            if index == 1 { try await snapshot("tool-states") }
            let result = index == 0 ? ExecutionResult(requestID: request.requestID, status: .completed)
                : ExecutionResult.failure(request.requestID, .unavailable, "搜索暂不可用")
            model.handle(.toolResult(taskID: "complete-reply", result), conversationID: cid)
            if index == 1 { try await snapshot("tool-failed") }
            precondition(group().activityLabel == NSLocalizedString("思考中…", comment: ""))
        }
        model.handle(.taskState(taskID: "complete-reply", .compacting), conversationID: cid)
        precondition(group().activityLabel == NSLocalizedString("正在压缩上下文…", comment: ""))
        model.handle(.taskState(taskID: "complete-reply", .running), conversationID: cid)
        let final = "### 已启动 Claude Code\n\n- 项目：**Asky**\n- 打开方式：CLI 终端窗口\n- 终端句柄：`term_5`"
        let prefix = "### 已启动 Claude Code\n\n- 项目：**Asky**\n"
        model.handle(.textDelta(taskID: "complete-reply", prefix), conversationID: cid)
        precondition(model.latestLane?.streaming == prefix && model.isRunning, "Partial final text must be available before the response finishes")
        for _ in 0..<100 where model.replyStream.visible.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        precondition(!group().showsThinkingIndicator && group().content.last?.isStreaming == true)
        try await snapshot("streaming-start")
        model.handle(.textDelta(taskID: "complete-reply", String(final.dropFirst(prefix.count))), conversationID: cid)
        model.handle(.message(taskID: "complete-reply", final), conversationID: cid)
        precondition(!model.items.contains { $0.kind == .assistant })
        precondition(model.latestLane?.streaming == final, "The complete answer remains buffered until completion")
        precondition(!group().showsThinkingIndicator && group().content.dropLast().map(\.text) == narration,
                     "Pre-tool bubbles stay visible while the final reply streams")
        try await snapshot("streaming-result")
        model.handle(.taskState(taskID: "complete-reply", .completed), conversationID: cid)
        model.finishTask(conversationID: cid)
        precondition(!model.isRunning)
        precondition(model.items.filter { $0.kind == .assistant }.count == 1)
        precondition(model.items.last?.text == final)
        try await snapshot("transition", delay: .milliseconds(70))
        for _ in 0..<450 where !model.replyStream.visible.isEmpty || !model.replyStream.hiddenItemIDs.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        precondition(!group().showsThinkingIndicator && group().content.map(\.text) == narration + [final])
        try await snapshot("completed")
        await model.open(cid)
        precondition(model.items.filter { $0.kind == .assistant }.count == 1, "Only the final answer is an assistant reply")
        precondition(model.items.filter { $0.kind == .toolNarration }.map(\.text) == ["先查看项目。", "已找到项目，继续查看工作区。"],
                     "Tool narration must survive reopening without becoming final-answer text")
        let dialogue = store.messages(conversationID: cid, limit: 30, dialogueOnly: true)
        precondition(!dialogue.contains { $0.role == "tool_narration" }, "Progress notes must not enter dialogue-only memory extraction")
        if capture { NSApplication.shared.windows.first { $0.title == "Asky AI" }?.close() }
        print("Bubble reply regression passed: hidden tools, live reply text, complete answer and history")
    }

    static func longWaitNarrationRegression(app: AppModel) async throws {
        // 1. Activity classification covers compaction, tool families, post-tool synthesis, and pure thinking.
        precondition(AgentLongWaitNarration.classify(state: .compacting, activeToolName: "web_search", hasCompletedTools: true) == .compacting)
        precondition(AgentLongWaitNarration.classify(state: .running, activeToolName: "web_search", hasCompletedTools: false) == .webResearch)
        precondition(AgentLongWaitNarration.classify(state: .running, activeToolName: "chrome_list_tabs", hasCompletedTools: false) == .webResearch)
        precondition(AgentLongWaitNarration.classify(state: .running, activeToolName: "maps_routes", hasCompletedTools: false) == .mapsAndRoute)
        precondition(AgentLongWaitNarration.classify(state: .running, activeToolName: "calendar_search_events", hasCompletedTools: false) == .localData)
        precondition(AgentLongWaitNarration.classify(state: .running, activeToolName: FileCreateTool.toolName, hasCompletedTools: false) == .fileGeneration)
        precondition(AgentLongWaitNarration.classify(state: .running, activeToolName: "cli_rg", hasCompletedTools: false) == .automationAndTools)
        precondition(AgentLongWaitNarration.classify(state: .running, activeToolName: nil, hasCompletedTools: true) == .synthesizingAfterTools)
        precondition(AgentLongWaitNarration.classify(state: .running, activeToolName: nil, hasCompletedTools: false) == .thinking)

        // 2. Friendly and rigorous personas produce distinct, non-empty copy without trailing periods or raw tool names.
        for activity in [
            AgentLongWaitNarration.Activity.thinking, .webResearch, .compacting,
            .mapsAndRoute, .localData, .fileGeneration, .automationAndTools, .synthesizingAfterTools
        ] {
            let friendly = AgentLongWaitNarration.message(for: activity, style: .friendly, step: 0)
            let rigorous = AgentLongWaitNarration.message(for: activity, style: .rigorous, step: 0)
            precondition(!friendly.isEmpty && !rigorous.isEmpty, "Long-wait status must not be empty for \(activity)")
            precondition(friendly != rigorous, "Friendly and rigorous personas should use distinct tone for \(activity)")
            precondition(!friendly.hasSuffix("。") && !rigorous.hasSuffix("。"), "Chinese UI copy must not end with trailing period")
            precondition(!friendly.contains("web_search") && !rigorous.contains("web_search"))
        }
        for style in [AgentPromptStyle.friendly, .rigorous] {
            let extended = AgentLongWaitNarration.extendedWaitCandidates(style: style)
            precondition(extended.count >= 3 && extended.allSatisfy { !$0.isEmpty && !$0.hasSuffix("。") })
            let stall = AgentLongWaitNarration.stallMessage(style: style)
            precondition(!stall.isEmpty && !stall.hasSuffix("。"))
        }
        precondition(AgentLongWaitNarration.status(
            for: .thinking, style: .friendly, elapsed: 120, silentFor: 50, isWaitingOnTool: false
        ).kind == .suspectedStall, "Extended silence without heartbeat must report suspectedStall, never fake progress")
        precondition(AgentLongWaitNarration.status(
            for: .automationAndTools, style: .rigorous, elapsed: 120, silentFor: 60, isWaitingOnTool: true
        ).kind == .working, "Tool waits below toolStallThreshold stay working")
        precondition(AgentLongWaitNarration.status(
            for: .automationAndTools, style: .rigorous, elapsed: 120, silentFor: 95, isWaitingOnTool: true
        ).kind == .suspectedStall, "Silent tool exceeding toolStallThreshold must report suspectedStall")

        let store = ConversationStore(app.store)
        let model = AgentModel(app: app)
        model.longWaitInitialDelay = .milliseconds(50)
        model.longWaitRotationInterval = .milliseconds(50)
        model.longWaitExtendedThreshold = 0.09
        model.longWaitModelStallThreshold = 0.16
        model.longWaitToolStallThreshold = 0.30
        let originalStyle = app.settings.agentPromptStyle
        defer { app.settings.agentPromptStyle = originalStyle }

        // 3. Long pure thinking with real backend heartbeats rotates periodically (including extended-wait lines),
        //    and disappears cleanly without persisting any bubble into transcript items or history.
        app.settings.agentPromptStyle = .friendly
        let cid1 = try store.create(title: "Long wait transient rotation")
        _ = try store.append(conversationID: cid1, role: "user", text: "帮我做一份超长深度分析")
        await model.open(cid1)
        model.beginResponse(taskID: "lw-think")
        model.handle(.taskState(taskID: "lw-think", .running), conversationID: cid1)
        precondition(model.longWaitStatus == nil, "Status must stay hidden before initial delay")

        try await Task.sleep(for: .milliseconds(80))
        let firstStatus = model.longWaitStatus
        precondition(firstStatus?.kind == .working && firstStatus?.text == AgentLongWaitNarration.message(for: .thinking, style: .friendly, step: 0),
                     "Expected first working thinking status, got \(String(describing: firstStatus))")
        precondition(model.items.filter { $0.responseID == "lw-think" && $0.kind == .toolNarration }.isEmpty,
                     "Transient status must not append permanent toolNarration bubbles")

        var observedStatuses: [String] = firstStatus.map { [$0.text] } ?? []
        for _ in 0..<5 {
            // Simulate real stream heartbeats keeping the turn alive.
            model.handle(.heartbeat(taskID: "lw-think"), conversationID: cid1)
            try await Task.sleep(for: .milliseconds(60))
            if let status = model.longWaitStatus {
                precondition(status.kind == .working, "Live heartbeats must keep status in .working")
                if status.text != observedStatuses.last {
                    observedStatuses.append(status.text)
                }
            }
        }
        precondition(Set(observedStatuses).count >= 3,
                     "Long-running turn with heartbeats must rotate across multiple reassurance lines, saw \(observedStatuses)")
        let friendlyExtended = Set(AgentLongWaitNarration.extendedWaitCandidates(style: .friendly))
        precondition(observedStatuses.contains { friendlyExtended.contains($0) },
                     "Extended-duration turns backed by heartbeats must surface calm long-running reassurance lines, saw \(observedStatuses)")

        // 3b. When heartbeats stop completely, status must switch honestly to suspectedStall (and recover if heartbeat resumes).
        try await Task.sleep(for: .milliseconds(220))
        precondition(model.longWaitStatus?.kind == .suspectedStall && model.longWaitStatus?.text == AgentLongWaitNarration.stallMessage(style: .friendly),
                     "True backend silence must trigger honest suspectedStall warning, got \(String(describing: model.longWaitStatus))")
        model.handle(.heartbeat(taskID: "lw-think"), conversationID: cid1)
        precondition(model.longWaitStatus?.kind == .working,
                     "Incoming real heartbeat must recover suspectedStall back to .working")

        model.handle(.message(taskID: "lw-think", "这是最终分析结果"), conversationID: cid1)
        precondition(model.longWaitStatus == nil, "Arrival of final message must clear transient status")
        model.handle(.taskState(taskID: "lw-think", .completed), conversationID: cid1)
        model.finishTask(conversationID: cid1)
        precondition(model.longWaitStatus == nil, "Completed turn must leave no transient status")
        precondition(model.items.filter { $0.kind == .toolNarration }.isEmpty,
                     "Transient status must never remain in transcript after completion")
        await model.open(cid1)
        precondition(model.items.filter { $0.kind == .toolNarration }.isEmpty && model.items.filter { $0.kind == .assistant }.map(\.text) == ["这是最终分析结果"],
                     "Reopened history must contain only the real reply")

        // 4. Activity transitions refresh transient status immediately (web -> synthesizing -> compacting) in rigorous tone.
        app.settings.agentPromptStyle = .rigorous
        model.longWaitExtendedThreshold = 60
        model.longWaitModelStallThreshold = 45
        model.longWaitToolStallThreshold = 90
        let cid2 = try store.create(title: "Long wait phase transitions")
        _ = try store.append(conversationID: cid2, role: "user", text: "查一下最新财报")
        await model.open(cid2)
        model.beginResponse(taskID: "lw-web")
        model.handle(.taskState(taskID: "lw-web", .running), conversationID: cid2)
        model.handle(.toolCall(taskID: "lw-web", ActionRequest(
            requestID: "lw-web-call", tool: "web_search", arguments: [:], origin: .agent(sessionID: cid2), intent: .explicitRequest
        )), conversationID: cid2)
        try await Task.sleep(for: .milliseconds(80))
        let expectedWebRigorous = Set([
            AgentLongWaitNarration.message(for: .webResearch, style: .rigorous, step: 0),
            AgentLongWaitNarration.message(for: .webResearch, style: .rigorous, step: 1),
        ])
        precondition(model.longWaitStatus?.kind == .working && model.longWaitStatus.map { expectedWebRigorous.contains($0.text) } == true,
                     "Expected rigorous web status, got \(String(describing: model.longWaitStatus))")

        model.handle(.toolResult(taskID: "lw-web", ExecutionResult(requestID: "lw-web-call", status: .completed)), conversationID: cid2)
        precondition(model.longWaitStatus?.kind == .working && model.longWaitStatus?.text == AgentLongWaitNarration.message(for: .synthesizingAfterTools, style: .rigorous),
                     "Finishing tools should immediately refresh visible status to synthesis copy")

        model.handle(.taskState(taskID: "lw-web", .compacting), conversationID: cid2)
        precondition(model.longWaitStatus?.kind == .working && model.longWaitStatus?.text == AgentLongWaitNarration.message(for: .compacting, style: .rigorous),
                     "Entering compaction should immediately refresh visible status to compaction copy")

        model.handle(.taskState(taskID: "lw-web", .completed), conversationID: cid2)
        model.finishTask(conversationID: cid2)
        precondition(model.longWaitStatus == nil)

        // 5. Quick reply finishing before delay never surfaces transient status.
        let cid3 = try store.create(title: "Long wait quick reply")
        _ = try store.append(conversationID: cid3, role: "user", text: "你好")
        await model.open(cid3)
        model.beginResponse(taskID: "lw-quick")
        model.handle(.message(taskID: "lw-quick", "你好呀"), conversationID: cid3)
        model.handle(.taskState(taskID: "lw-quick", .completed), conversationID: cid3)
        model.finishTask(conversationID: cid3)
        try await Task.sleep(for: .milliseconds(80))
        precondition(model.longWaitStatus == nil, "Quick replies must never show long-wait status")

        // 6. Waiting on user confirmation clears & pauses transient status; resuming re-arms it.
        let cid4 = try store.create(title: "Long wait confirmation pause")
        _ = try store.append(conversationID: cid4, role: "user", text: "帮我删掉旧日程")
        await model.open(cid4)
        model.beginResponse(taskID: "lw-confirm")
        model.handle(.confirmationRequired(taskID: "lw-confirm", ConfirmationRequest(
            requestID: "lw-confirm-req", tool: "calendar_delete_event", target: "旧日程",
            changes: ["删除日程"], argumentsDigest: "digest", origin: .agent(sessionID: cid4)
        )), conversationID: cid4)
        try await Task.sleep(for: .milliseconds(80))
        precondition(model.longWaitStatus == nil, "Must not show running status while awaiting user confirmation")
        model.handle(.taskState(taskID: "lw-confirm", .compacting), conversationID: cid4)
        try await Task.sleep(for: .milliseconds(80))
        precondition(model.longWaitStatus?.kind == .working && model.longWaitStatus?.text == AgentLongWaitNarration.message(for: .compacting, style: .rigorous),
                     "Resuming after confirmation should re-arm transient status")
        model.handle(.taskState(taskID: "lw-confirm", .completed), conversationID: cid4)
        model.finishTask(conversationID: cid4)
        precondition(model.longWaitStatus == nil)

        // 7. Single-candidate activities still rotate to a fresh sentence before extendedThreshold instead of repeating.
        for singleActivity in [
            AgentLongWaitNarration.Activity.compacting, .mapsAndRoute, .localData,
            .fileGeneration, .automationAndTools, .synthesizingAfterTools
        ] {
            let first = AgentLongWaitNarration.message(for: singleActivity, style: .friendly, elapsed: 10, step: 0)
            let rotated = AgentLongWaitNarration.message(
                for: singleActivity, style: .friendly, elapsed: 35, step: 1, avoiding: first
            )
            precondition(rotated != first && !rotated.isEmpty && !rotated.hasSuffix("。"),
                         "Single-candidate activity \(singleActivity) must rotate to a new line before extendedThreshold")
        }

        // 8. LongWaitStatusTransition drives deterministic right-to-left character exit -> gap -> left-to-right enter.
        let statusA = AgentLongWaitNarration.Status(text: "这个问题有点长，我在认真整理，稍等我一下", kind: .working)
        let statusB = AgentLongWaitNarration.Status(text: "这个要多想一会儿，稍微等我一下", kind: .working)
        let statusC = AgentLongWaitNarration.Status(text: "任务有点大，还在继续跑，没有卡住", kind: .working)
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

        let appear = LongWaitStatusTransition(outgoing: nil, incoming: statusA, startedAt: t0)
        precondition(appear.exitDuration == 0 && appear.gapDuration == 0 && appear.enterDuration > 0)
        let appearStart = appear.frame(elapsed: 0)
        precondition(appearStart.phase == .entering && appearStart.status == statusA)
        precondition(appearStart.glyphStyle(at: 0, total: statusA.text.count).opacity == 0)
        let appearMid = appear.frame(elapsed: appear.enterDuration * 0.5)
        precondition(appearMid.glyphStyle(at: 0, total: statusA.text.count).opacity > appearMid.glyphStyle(at: statusA.text.count - 1, total: statusA.text.count).opacity,
                     "Entering phase must reveal characters left-to-right")
        precondition(appear.frame(elapsed: appear.totalDuration).phase == .settled)

        let replace = LongWaitStatusTransition(outgoing: statusA, incoming: statusB, startedAt: t0)
        precondition(replace.exitDuration > 0 && replace.gapDuration > 0 && replace.enterDuration > 0)
        let exitStart = replace.frame(elapsed: 0)
        precondition(exitStart.phase == .exiting && exitStart.status == statusA)
        precondition(exitStart.glyphStyle(at: 0, total: statusA.text.count).opacity == 1)
        precondition(exitStart.glyphStyle(at: statusA.text.count - 1, total: statusA.text.count).opacity == 1)
        let exitMid = replace.frame(elapsed: replace.exitDuration * 0.5)
        precondition(exitMid.phase == .exiting && exitMid.status == statusA)
        precondition(exitMid.glyphStyle(at: 0, total: statusA.text.count).opacity > exitMid.glyphStyle(at: statusA.text.count - 1, total: statusA.text.count).opacity,
                     "Exiting phase must dissolve trailing characters before leading characters")
        let gapFrame = replace.frame(elapsed: replace.exitDuration + replace.gapDuration * 0.5)
        precondition(gapFrame.phase == .gap && gapFrame.status == statusB)
        precondition(gapFrame.glyphStyle(at: 0, total: statusB.text.count).opacity == 0)
        let enterMid = replace.frame(elapsed: replace.exitDuration + replace.gapDuration + replace.enterDuration * 0.5)
        precondition(enterMid.phase == .entering && enterMid.status == statusB)
        precondition(enterMid.glyphStyle(at: 0, total: statusB.text.count).opacity > enterMid.glyphStyle(at: statusB.text.count - 1, total: statusB.text.count).opacity,
                     "Replacement entering phase must reveal new characters left-to-right")
        let settled = replace.frame(elapsed: replace.totalDuration)
        precondition(settled.phase == .settled && settled.status == statusB)
        precondition(settled.glyphStyle(at: statusB.text.count - 1, total: statusB.text.count).opacity == 1)

        // Mid-exit retargeting keeps the current outgoing dissolve intact and swaps only the incoming target.
        let retargeted = replace.retargeting(to: statusC, at: t0.addingTimeInterval(replace.exitDuration * 0.4))
        precondition(retargeted.outgoing == statusA && retargeted.incoming == statusC && retargeted.startedAt == t0)

        print("Long-wait narration regression passed: heartbeat liveness, honest stall warning & recovery, phase refresh, confirmation pause, single-candidate rotation, character transition, and clean dismissal")
    }

    static func historySnapshotRegression(app: AppModel) async throws {
        let store = ConversationStore(app.store)
        let model = AgentModel(app: app)
        let first = try store.create(title: "First")
        let form = try store.append(conversationID: first, role: "assistant", text: "asky-form")
        let other = try store.create(title: "Other")
        let destination = try store.append(conversationID: other, role: "user", text: "stay here")
        for n in 0..<60 {
            try store.append(conversationID: first, role: "user", text: "history \(n)")
        }
        for n in 0..<4 {
            let id = "snapshot-diff-\(n)"
            let card = ToolResultCard(id: id, kind: .note, source: .notes, categoryTitle: "Note", headline: id)
            try store.append(conversationID: first, role: "tool", text: id, id: id,
                             presentation: .init(toolName: "notes_append", toolStatus: .completed, resultCard: card))
            try ExecutionStore(app.store).upsert(.init(requestID: id, tool: "notes_append", argumentsDigest: id,
                origin: first, taskID: "turn", status: .completed,
                result: .init(requestID: id, status: .completed, output: .object(["before": .string("old"), "after": .string(id)])),
                createdAt: Date(), updatedAt: Date()))
        }
        await model.refreshWindowHistory(resume: true)?.value
        precondition(model.items.suffix(4).allSatisfy { $0.diffBefore == "old" && $0.diffAfter == $0.id })
        await model.open(first)
        model.formValues[form.id] = ["field": ["keep"]]
        let original = model.items
        try app.store.db.execute("ALTER TABLE messages RENAME TO unavailable_messages")
        do {
            defer { try? app.store.db.execute("ALTER TABLE unavailable_messages RENAME TO messages") }
            await model.loadOlder()
            await model.resumeTimeline()
            precondition(model.items == original && model.hasOlder && model.conversationID == first)
            precondition(model.formValues[form.id] == ["field": ["keep"]])
        }
        model.beforeHistoryMerge = {
            model.beforeHistoryMerge = nil
            await model.open(other)
        }
        await model.loadOlder()
        precondition(model.conversationID == other && model.items.map(\.id) == [destination.id])
        await model.open(first)
        model.beforeHistoryMerge = {
            model.beforeHistoryMerge = nil
            await model.open(other)
            await model.open(first)
        }
        await model.loadOlder()
        precondition(model.conversationID == first && model.items == original)
        precondition(model.formValues[form.id] == ["field": ["keep"]])
        model.beforeHistoryMerge = {
            model.beforeHistoryMerge = nil
            model.formValues[form.id] = ["field": ["edited during read"]]
        }
        await model.loadOlder()
        precondition(model.items.first?.id == form.id && model.formValues[form.id] == ["field": ["edited during read"]])
        let turn = "cancel-storage"
        model.beginResponse(taskID: turn)
        let toolID = "cancel-tool"
        // Use a persisted pending label with an ellipsis independent of the current locale.
        model.appendTrimmed(ChatItem(id: toolID, kind: .tool(nil), text: "notes_append…", toolName: "notes_append"))
        precondition(store.message(toolID)?.text == "notes_append…")
        model.finishTask(conversationID: first)
        let saved = store.message(toolID)!
        precondition(saved.text == "notes_append")
        precondition(saved.presentation?.toolStatus == .cancelled)
        precondition(store.search("notes_append").contains { $0.id == toolID })
        print("Snapshot passed: failed reads preserve drafts, stale pages discarded, cancelled tool saved")
    }

    static func pagingRegression(app: AppModel) async throws {
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Bidirectional pages")
        for index in 0..<205 {
            try store.append(conversationID: cid, role: index.isMultiple(of: 2) ? "user" : "assistant", text: "Page message \(index)")
        }
        for timeline in [false, true] {
            let model = AgentModel(app: app)
            if timeline { await model.resumeTimeline() } else { await model.open(cid) }
            let expected = timeline ? store.timeline(limit: 1000) : store.messages(conversationID: cid, limit: 1000)
            let latest = model.items.map(\.id)
            while model.hasOlder {
                await model.loadOlder()
                precondition(model.items.count <= AgentModel.window)
            }
            precondition(model.items.first?.id == expected.first?.id)
            precondition(model.hasNewer, "Evicting newer messages must leave a path back to them")
            var visited = Set(model.items.map(\.id))
            while model.hasNewer {
                await model.loadNewer()
                visited.formUnion(model.items.map(\.id))
                precondition(model.items.count <= AgentModel.window)
                precondition(Set(model.items.map(\.id)).count == model.items.count)
            }
            precondition(visited == Set(expected.map(\.id)), "Paging back down must recover every record without gaps")
            precondition(Array(model.items.suffix(latest.count)).map(\.id) == latest)
            await model.loadOlder()
            precondition(model.hasNewer)
            await model.loadLatestMessages()
            precondition(model.items.map(\.id) == latest && !model.hasNewer)
            model.beginResponse(taskID: "paging-active", request: AgentRequest(sessionID: cid, taskID: "paging-active", text: ""))
            let activeIDs = model.items.map(\.id)
            await model.loadOlder()
            precondition(model.items.suffix(activeIDs.count).map(\.id) == activeIDs && model.items.count > activeIDs.count, "History must remain accessible while a reply runs")
            model.finishTask(conversationID: cid)
        }
        // Live trimming must advance the older-page cursor to the actual window edge.
        let model = AgentModel(app: app)
        await model.open(cid)
        model.beginResponse(taskID: "trim-cursor")
        for index in 0..<130 {
            model.handle(.error(taskID: "trim-cursor", "Error \(index)"), conversationID: cid)
        }
        model.finishTask(conversationID: cid)
        let edge = model.items.first!.id
        await model.loadOlder()
        precondition(model.items.contains { $0.id == edge })
        precondition(Set(model.items.map(\.id)).count == model.items.count)
        print("Paging passed: both directions, latest jump, 120-record bound, active response and live-trim cursor")
    }

    static func replyNavigationRegression(app: AppModel) async throws {
        let store = ConversationStore(app.store)
        let sourceCID = try store.create(title: "Reply navigation sources")
        let short = try store.append(conversationID: sourceCID, role: "assistant", text: "这是要定位的简短原回复")
        let long = try store.append(conversationID: sourceCID, role: "assistant", text:
            (0..<45).map { "原回复段落 \($0)：长回复必须从开头阅读，滚动后不能被重新拉回" }.joined(separator: "\n\n"))
        let cid = try store.create(title: "Reply navigation references")
        for index in 0..<160 {
            try store.append(conversationID: cid, role: index.isMultiple(of: 2) ? "user" : "assistant", text: "中间历史消息 \(index)")
        }
        let reference = try store.append(conversationID: cid, role: "user", text: "查看之前的回复", presentation:
            MessagePresentation(quotes: [MessageQuote(sourceMessageID: long.id, text: long.text, kind: .reply)]))
        try store.append(conversationID: cid, role: "assistant", text: "可以点击上面的回复卡片")
        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApplication.shared.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func marker(_ id: String) -> NSView? {
            descendants(window.contentView!).first { $0.identifier?.rawValue == id }
        }
        func click(_ point: NSPoint) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!)
            }
        }
        try await Task.sleep(for: .milliseconds(1200))
        let scroll = descendants(window.contentView!).compactMap { $0 as? NSScrollView }.first { $0.contentSize.height > 200 }!
        model.draft = "保留未发送的草稿"
        let originalIDs = model.items.map(\.id)
        precondition(!originalIDs.contains(long.id), "The source must begin outside the loaded page")
        let referenceView = marker("transcript-group-" + reference.id)!
        let cardRect = scroll.contentView.convert(referenceView.bounds, from: referenceView)
        let cardPoint = NSPoint(x: cardRect.maxX - 152, y: cardRect.minY + 26)
        precondition(scroll.contentView.bounds.contains(cardPoint), "The actual reply card must be visible")
        click(scroll.contentView.convert(cardPoint, to: nil))
        try await Task.sleep(for: .milliseconds(1200))
        precondition(model.replyNavigation?.messageID == long.id, "Clicking the sent card must navigate to its source")
        precondition(model.items.count <= AgentModel.window && model.hasNewer)
        precondition(model.draft == "保留未发送的草稿" && !model.isRunning)
        func assertAligned(_ id: String) {
            let reply = marker("transcript-reply-" + id)!
            let offset = scroll.contentView.convert(reply.bounds, from: reply).minY - scroll.contentView.bounds.minY
            let expectedTopInset = AgentLayout.headerHeight + 12 + AgentLayout.messageVerticalInset
            precondition(abs(offset - expectedTopInset) <= 2, "Original reply text must begin below the toolbar: \(offset)")
        }
        assertAligned(long.id)
        let surface = window.contentView!
        let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
        surface.cacheDisplay(in: surface.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/reply-navigation.png"))
        // Interrupt an in-flight scroll: animation and layout corrections must relinquish control.
        precondition(model.revealReply(short.id))
        try await Task.sleep(for: .milliseconds(100))
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        let manualY = scroll.contentView.bounds.minY + 160
        scroll.contentView.scroll(to: NSPoint(x: 0, y: manualY))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(1000))
        precondition(abs(scroll.contentView.bounds.minY - manualY) <= 1, "Manual reading must cancel reply alignment")
        let beforeAnimation = scroll.contentView.bounds.minY
        precondition(model.revealReply(short.id))
        try await Task.sleep(for: .milliseconds(100))
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let intermediate = scroll.contentView.bounds.minY
            precondition(intermediate > 1 && intermediate < beforeAnimation - 1,
                         "Reply navigation must visibly scroll through an intermediate position: \(beforeAnimation) -> \(intermediate)")
            print("Reply animation intermediate: \(beforeAnimation) -> \(intermediate)")
        }
        try await Task.sleep(for: .milliseconds(1100))
        assertAligned(short.id)
        precondition(model.revealReply(short.id))
        try await Task.sleep(for: .milliseconds(1100))
        assertAligned(short.id)
        // The existing floating control returns from the historical neighborhood to the latest page.
        let editor = descendants(window.contentView!).compactMap { $0 as? NSTextView }.first { $0.isEditable }!
        let editorRect = scroll.contentView.convert(editor.bounds, from: editor)
        click(scroll.contentView.convert(NSPoint(x: scroll.contentView.bounds.midX, y: editorRect.minY - 34), to: nil))
        try await Task.sleep(for: .milliseconds(1100))
        precondition(model.items.map(\.id) == originalIDs && !model.hasNewer)
        let priorNavigation = model.replyNavigation
        precondition(!model.revealReply("deleted-source"))
        precondition(model.items.map(\.id) == originalIDs && model.replyNavigation == priorNavigation)
        model.beginResponse(taskID: "navigation-active")
        precondition(!model.revealReply(long.id), "Navigation must not evict an active response")
        precondition(model.items.map(\.id) == originalIDs)
        model.finishTask(conversationID: cid)
        // Conversation-scoped navigation also loads older messages without switching segments.
        await model.open(cid)
        let oldReply = store.messages(conversationID: cid, limit: 1000).first { $0.role == "assistant" }!
        precondition(model.revealReply(oldReply.id))
        precondition(model.conversationID == cid && model.items.contains { $0.id == oldReply.id })
        precondition(!model.revealReply(long.id), "Scoped history must not switch conversations")
        // Verify the arrival ripple border curve (standard + reduceMotion).
        let startFrame = ReplyRevealRippleFrame.evaluate(elapsed: 0, isDark: false, reduceMotion: false)
        let peakFrame = ReplyRevealRippleFrame.evaluate(elapsed: 0.11, isDark: false, reduceMotion: false)
        let midFrame = ReplyRevealRippleFrame.evaluate(elapsed: 0.35, isDark: false, reduceMotion: false)
        let endFrame = ReplyRevealRippleFrame.evaluate(elapsed: ReplyRevealRippleFrame.duration, isDark: false, reduceMotion: false)
        let reducedPeak = ReplyRevealRippleFrame.evaluate(elapsed: 0.11, isDark: true, reduceMotion: true)
        precondition(startFrame.borderOpacity == 0 && startFrame.rippleOpacity == 0 && startFrame.rippleSpread == 0)
        precondition(peakFrame.borderOpacity > 0.7 && peakFrame.rippleOpacity > 0.35 && peakFrame.rippleSpread > 0)
        precondition(midFrame.rippleSpread > peakFrame.rippleSpread && midFrame.rippleLineWidth < peakFrame.rippleLineWidth)
        precondition(endFrame.borderOpacity == 0 && endFrame.rippleOpacity == 0)
        precondition(reducedPeak.borderOpacity > 0.7 && reducedPeak.rippleOpacity == 0 && reducedPeak.rippleSpread == 0)
        print("Reply navigation passed: actual card click, cross-segment history, short/long top alignment, repeated jumps, manual scroll, return to latest, missing source, active response protection and arrival ripple curve")
    }

    static func scrollStabilityRegression(app: AppModel) async throws {
        let store = ConversationStore(app.store)
        // Part 1: Unchanged-height stability on a complete 40-message conversation (hasOlder == false).
        let fixedCID = try store.create(title: "Scroll stability fixed")
        for index in 0..<36 {
            let count = index.isMultiple(of: 2) ? 1 : 3 + index % 7
            let text = (0..<count).map {
                "固定消息 \(index) 段落 \($0)：滚动前后必须完整保留正文和布局位置。" + String(repeating: "长消息需要正确换行。", count: index % 4)
            }.joined(separator: "\n\n")
            try store.append(conversationID: fixedCID, role: index.isMultiple(of: 2) ? "user" : "assistant", text: text)
        }
        let fixedModel = AgentModel(app: app)
        let fixedController = AgentWindowController(model: fixedModel, presentation: WindowPresentation())
        fixedController.show()
        await fixedModel.open(fixedCID)
        let fixedWindow = NSApplication.shared.windows.last { $0.title == "Asky AI" && $0.isVisible }!
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.contentSize.height > 200 { return scroll }
            return view.subviews.compactMap(findScroll).first
        }
        func texts(_ view: NSView) -> [NSTextView] {
            (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap(texts)
        }
        try await Task.sleep(for: .milliseconds(900))
        let fixedScroll = findScroll(fixedWindow.contentView!)!
        precondition(!fixedModel.hasOlder, "Fixed stability check must not trigger older paging")
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: fixedScroll)
        let height = fixedScroll.documentView!.bounds.height
        for fraction: CGFloat in [0, 0.25, 0.5, 0.75, 1, 0.5, 0, 1] {
            let offset = (height - fixedScroll.contentView.bounds.height) * fraction
            fixedScroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
            fixedScroll.reflectScrolledClipView(fixedScroll.contentView)
            try await Task.sleep(for: .milliseconds(220))
            let actualHeight = fixedScroll.documentView!.bounds.height
            print("Scroll fraction=\(fraction), height=\(actualHeight), initial=\(height), offset=\(fixedScroll.contentView.bounds.minY)")
            precondition(abs(actualHeight - height) <= 1, "Scrolling unchanged messages must not change the document height")
            precondition(abs(fixedScroll.contentView.bounds.minY - offset) <= 1, "Reading position must not jump while scrolling")
            let visible = fixedScroll.contentView.bounds.insetBy(dx: 0, dy: 80)
            precondition(texts(fixedScroll).contains { !$0.string.isEmpty && fixedScroll.contentView.convert($0.bounds, from: $0).intersects(visible) },
                         "The viewport must contain message text after every scroll")
        }
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: fixedScroll)
        fixedWindow.orderOut(nil)

        // Part 2: Automatic bidirectional infinite scroll on a 160-message conversation.
        let cid = try store.create(title: "Scroll auto paging")
        for index in 0..<160 {
            let count = index.isMultiple(of: 2) ? 1 : 3 + index % 9
            let text = (0..<count).map {
                "消息 \(index) 段落 \($0)：滚动到顶部自动加载并保持阅读位置。" + String(repeating: "长消息需要正确换行。", count: index % 5)
            }.joined(separator: "\n\n")
            try store.append(conversationID: cid, role: index.isMultiple(of: 2) ? "user" : "assistant", text: text)
        }
        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        await model.open(cid)
        let window = NSApplication.shared.windows.last { $0.title == "Asky AI" && $0.isVisible }!
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(1000))
        let scroll = findScroll(window.contentView!)!
        let latestIDs = model.items.map(\.id)
        func click(_ point: NSPoint) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!)
            }
        }
        func clickAboveComposer(_ distance: CGFloat) {
            let editor = texts(window.contentView!).first { $0.isEditable }!
            let editorRect = scroll.contentView.convert(editor.bounds, from: editor)
            let position = NSPoint(x: scroll.contentView.bounds.midX, y: editorRect.minY - distance)
            precondition(scroll.contentView.bounds.contains(position), "History control must be inside the viewport")
            click(scroll.contentView.convert(position, to: nil))
        }
        // Scroll to the top edge repeatedly until >1 scrollPage of newer history lies beyond the 120-record window.
        var pagesLoaded = 0
        while (!model.hasNewer || pagesLoaded < 5) && pagesLoaded < 8 {
            // Park outside the top edge threshold first so we can read the anchor cleanly before triggering.
            let preY = min(360, max(0, scroll.documentView!.bounds.height - scroll.contentView.bounds.height))
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: preY))
            scroll.reflectScrolledClipView(scroll.contentView)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            try await Task.sleep(for: .milliseconds(250))

            let previousFirst = model.items.first!.id
            let visible = scroll.contentView.bounds.insetBy(dx: 0, dy: 80)
            let anchorText = texts(scroll).first { !$0.string.isEmpty && scroll.contentView.convert($0.bounds, from: $0).intersects(visible) }!
            let anchorDocY = scroll.contentView.convert(anchorText.bounds, from: anchorText).minY
            let targetY: CGFloat = 20
            let expectedScreenOffset = anchorDocY - targetY

            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            scroll.reflectScrolledClipView(scroll.contentView)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            try await Task.sleep(for: .milliseconds(900))

            precondition(model.items.first?.id != previousFirst, "Scrolling to the top edge must automatically load older messages")
            pagesLoaded += 1
            let afterOffset = scroll.contentView.convert(anchorText.bounds, from: anchorText).minY - scroll.contentView.bounds.minY
            precondition(abs(afterOffset - expectedScreenOffset) <= 1.5,
                         "Auto-prepending history must retain the visible message offset: expected=\(expectedScreenOffset) actual=\(afterOffset)")
        }
        precondition(model.hasNewer, "Scrolling past the 120-record window must expose newer history")

        // Scroll to the bottom edge to automatically recover newer messages without clicking.
        let lastIDBefore = model.items.last!.id
        let bottomOffset = max(0, scroll.documentView!.bounds.height - scroll.contentView.bounds.height)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: bottomOffset))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await Task.sleep(for: .milliseconds(900))
        precondition(model.items.last?.id != lastIDBefore, "Scrolling to the bottom edge must automatically load newer messages")

        // The floating return-to-bottom button must still jump directly back to the latest messages.
        clickAboveComposer(34)
        try await Task.sleep(for: .milliseconds(800))
        precondition(model.items.map(\.id) == latestIDs && !model.hasNewer)
        precondition(abs(scroll.documentView!.bounds.maxY - scroll.documentVisibleRect.maxY) <= 1)
        try await splitMultiBubbleLoadOlderRegression(app: app)
        try await linkCardScrollStabilityAndPrefetchRegression(app: app)
        print("Scroll stability passed: unchanged height, automatic top/bottom infinite scroll, reading anchor, split multi-bubble prepend, link card prefetch/stability and latest jump")
    }

    /// Regression for automatic top scroll-load across a split multi-bubble turn (shared responseID),
    /// verifying zero in-flight and final scroll drift plus smooth frame pacing under rich Markdown.
    private static func splitMultiBubbleLoadOlderRegression(app: AppModel) async throws {
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Split multi-bubble auto loadOlder")
        var turn = 0
        var count = 0
        while count < 162 {
            turn += 1
            try store.append(conversationID: cid, role: "user", text: "第 \(turn) 轮问题：请分析方案 \(turn)。")
            count += 1
            let responseID = "split-resp-\(turn)"
            for part in 1...3 where count < 162 {
                let md = """
                第 \(turn) 轮分条回复（第 \(part) 条）：

                - **锚点稳定**：滚动到顶部自动加载更早消息时保持阅读位置不跳动。
                - **流畅分页**：小批次自动续接，避免整页挂载造成长卡顿。

                ```swift
                func step_\(turn)_\(part)() -> Int { return \(turn) + \(part) }
                ```

                | 项目 | 目标 |
                | --- | --- |
                | 位置漂移 | 0 pt |
                """
                try store.append(conversationID: cid, role: "assistant", text: md,
                    presentation: MessagePresentation(responseID: responseID))
                count += 1
            }
        }

        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        await model.open(cid)
        let window = NSApplication.shared.windows.last { $0.title == "Asky AI" && $0.isVisible }!
        defer { window.orderOut(nil) }

        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.contentSize.height > 200 { return scroll }
            return view.subviews.compactMap(findScroll).first
        }
        func texts(_ view: NSView) -> [NSTextView] {
            (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap(texts)
        }

        try await Task.sleep(for: .milliseconds(900))
        let scroll = findScroll(window.contentView!)!
        precondition(model.items.first?.responseID != nil, "First item must begin inside a split multi-bubble response")

        // Move outside the top auto-load zone so the top split bubble is mounted and mid-scroll stays uninterrupted.
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 260))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await Task.sleep(for: .milliseconds(350))
        precondition(model.items.count == AgentModel.firstPage,
                     "Mid-scroll well below the top edge must not prematurely trigger history loading")

        let firstItem = model.items.first!
        let firstPrefix = firstItem.text.components(separatedBy: "\n\n")[0]
        let anchorText = texts(scroll).first { $0.string.hasPrefix(firstPrefix) }!
        let anchorDocY = scroll.contentView.convert(anchorText.bounds, from: anchorText).minY
        let triggerY: CGFloat = 20
        let expectedOffset = anchorDocY - triggerY

        var maxInFlightDrift: CGFloat = 0
        var maxFrameGapMs: Double = 0
        var lastTick = ProcessInfo.processInfo.systemUptime
        final class TickObserver: NSObject {
            var onTick: (() -> Void)?
            @objc func step(_ link: CADisplayLink) { onTick?() }
        }
        let observer = TickObserver()
        observer.onTick = {
            let now = ProcessInfo.processInfo.systemUptime
            maxFrameGapMs = max(maxFrameGapMs, (now - lastTick) * 1000.0)
            lastTick = now
            if let current = texts(scroll).first(where: { $0.string.hasPrefix(firstPrefix) }) {
                let offset = scroll.contentView.convert(current.bounds, from: current).minY - scroll.contentView.bounds.minY
                maxInFlightDrift = max(maxInFlightDrift, abs(offset - expectedOffset))
            }
        }
        let link = window.displayLink(target: observer, selector: #selector(TickObserver.step(_:)))
        link.add(to: .main, forMode: .common)

        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: triggerY))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        // Verify deliberate loading beat: immediately after reaching the edge, items are not yet mutated mid-scroll.
        try await Task.sleep(for: .milliseconds(150))
        precondition(model.items.first?.id == firstItem.id,
                     "Top-edge auto-load must observe a deliberate loading phase before mutating items")
        try await Task.sleep(for: .milliseconds(900))
        link.invalidate()

        precondition(model.items.first?.id != firstItem.id && model.items.count == AgentModel.firstPage + AgentModel.scrollPage,
                     "Scrolling near the top must automatically load one scrollPage across a split multi-bubble turn (got count=\(model.items.count))")
        let afterText = texts(scroll).first { $0.string.hasPrefix(firstPrefix) }!
        let afterOffset = scroll.contentView.convert(afterText.bounds, from: afterText).minY - scroll.contentView.bounds.minY
        print("Split multi-bubble auto loadOlder: expected=\(expectedOffset) after=\(afterOffset) maxInFlightDrift=\(maxInFlightDrift) maxFrameGap=\(String(format: "%.1f", maxFrameGapMs))ms")
        precondition(abs(afterOffset - expectedOffset) <= 1.5,
                     "Split multi-bubble auto-prepend must retain the visible bubble offset: \(expectedOffset) -> \(afterOffset)")
        precondition(maxInFlightDrift <= 1.5,
                     "Auto-prepending history must not flash or drift mid-load: maxInFlightDrift=\(maxInFlightDrift)")
        precondition(maxFrameGapMs < 500.0,
                     "Auto-prepending a scrollPage of rich Markdown must stay responsive: maxFrameGap=\(maxFrameGapMs)ms")
    }

    /// Regression for link preview cards in long history:
    /// 1. Opening a conversation prefetches links in the current page and one older lookahead page in memory.
    /// 2. When an uncached link card expands above the user's current reading position, visible bubbles stay locked (zero backward jump).
    private static func linkCardScrollStabilityAndPrefetchRegression(app: AppModel) async throws {
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Link card prefetch & scroll stability")
        let lookaheadURL = URL(string: "https://lookahead-prefetch-regression.invalid/post")!
        let currentPageURL = URL(string: "https://current-page-prefetch-regression.invalid/post")!

        // 64 messages (> firstPage=40) so messages 0..<24 live in the older lookahead page.
        for turn in 1...32 {
            let userText: String
            if turn == 10 {
                userText = "\(lookaheadURL.absoluteString) 这篇文章讲了什么？"
            } else if turn == 14 {
                userText = "\(currentPageURL.absoluteString) 帮我总结一下重点"
            } else {
                userText = "第 \(turn) 轮普通提问，用来撑开滚动高度并保持稳定锚点。"
            }
            try store.append(conversationID: cid, role: "user", text: userText)
            try store.append(conversationID: cid, role: "assistant",
                             text: "第 \(turn) 轮回复内容：这里有足够的多行文字用于验证链接卡片预加载与上方高度变化时的滚动锚点稳定。\n\n第二段补充说明第 \(turn) 轮。")
        }

        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        await model.open(cid)
        let window = NSApplication.shared.windows.last { $0.title == "Asky AI" && $0.isVisible }!
        defer { window.orderOut(nil) }

        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.contentSize.height > 200 { return scroll }
            return view.subviews.compactMap(findScroll).first
        }
        func texts(_ view: NSView) -> [NSTextView] {
            (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap(texts)
        }

        // Wait for background prefetch + 1-page SQLite lookahead to settle both current-page and older-page links.
        for _ in 0..<40 {
            if ChatLinkCard.isLayoutSettled(for: currentPageURL) && ChatLinkCard.isLayoutSettled(for: lookaheadURL) {
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(ChatLinkCard.isLayoutSettled(for: currentPageURL),
                     "Current page link card should be prefetched and settled in memory on conversation open")
        precondition(ChatLinkCard.isLayoutSettled(for: lookaheadURL),
                     "Older lookahead page link card should be prefetched in memory before scrolling to top")

        // Verify loading the older page renders the lookahead link card with zero drift of the visible reading anchor.
        let scroll = findScroll(window.contentView!)!
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 20))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await Task.sleep(for: .milliseconds(900))
        precondition(model.items.count > AgentModel.firstPage,
                     "Scrolling near top should load older page containing lookahead link")

        // Scroll to a mid-transcript anchor well below Turn 10 and verify reading offset stays rock-solid.
        let anchorPrefix = "第 22 轮回复内容"
        let midY = max(0, (scroll.documentView?.bounds.height ?? 0) * 0.55)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: midY))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await Task.sleep(for: .milliseconds(400))
        if let anchor = texts(scroll).first(where: { $0.string.hasPrefix(anchorPrefix) }) {
            let before = scroll.contentView.convert(anchor.bounds, from: anchor).minY - scroll.contentView.bounds.minY
            try await Task.sleep(for: .milliseconds(500))
            let after = scroll.contentView.convert(anchor.bounds, from: anchor).minY - scroll.contentView.bounds.minY
            precondition(abs(after - before) <= 1.5,
                         "Reading position drifted unexpectedly after link cards settled: \(before) -> \(after)")
        }
        window.orderOut(nil)

        try await linkCardIdleTeardownAndConcurrentAnchorRegression(app: app)
    }

    /// Regression for Issue #62 in live AgentWindowController + TranscriptGroupWindow + TranscriptViewport:
    /// 1. `releaseIfIdle()` tears down the hidden AI window and purges decoded `NSImage` bitmaps; reopening keeps
    ///    settled cover-card and unparseable fallback-card heights without shrink-then-expand jitter.
    /// 2. Scrolling across `TranscriptGroupWindow` collapse/remount boundaries after bitmap purge/eviction AND
    ///    concurrent multi-card resolution above the visible reading anchor preserves reading position within <= 1.5pt.
    private static func linkCardIdleTeardownAndConcurrentAnchorRegression(app: AppModel) async throws {
        func makePNG(width: Int, height: Int) -> Data {
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            )!
            return rep.representation(using: .png, properties: [:])!
        }
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.contentSize.height > 200 { return scroll }
            return view.subviews.compactMap(findScroll).first
        }
        func texts(_ view: NSView) -> [NSTextView] {
            (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap(texts)
        }

        let wideCoverPNG = makePNG(width: 2048, height: 819)
        let tallCoverPNG = makePNG(width: 1200, height: 900)
        var coverCardURLs: [URL] = []
        var coverImageURLs: [URL] = []
        for idx in 1...6 {
            let pageURL = URL(string: "https://issue62-scroll.example.test/posts/\(idx)")!
            let imgURL = URL(string: "https://cdn.issue62.example.test/images/cover-\(idx).png")!
            _ = try await ChatImageService.shared.seedImageData(idx.isMultiple(of: 2) ? wideCoverPNG : tallCoverPNG, for: imgURL)
            ChatLinkService.shared.seed(
                url: pageURL,
                title: "第 \(idx) 篇技术深度长文标题",
                siteName: "Asky Blog",
                description: "这段摘要超过最小长度阈值，若位图被回收后错误退化为 snippet 会立即导致卡片高度明显塌缩再二次撑开。",
                image: imgURL,
                markCompleted: true
            )
            coverCardURLs.append(pageURL)
            coverImageURLs.append(imgURL)
        }
        let unparseableURL = URL(string: "https://issue62-blocked-fallback.invalid/interstitial/1")!

        // Build a 36-message (18-turn) conversation (> 3500pt tall so top groups collapse in zone == 2 when at bottom,
        // while fitting inside firstPage=40 so document height reflects pure layout stability without paging).
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Issue 62 idle release & remount stability")
        for turn in 1...18 {
            let userText: String
            if turn <= 6 {
                userText = "请帮我阅读这篇资料 \(coverCardURLs[turn - 1].absoluteString)"
            } else if turn == 8 {
                userText = "这个链接打不开 \(unparseableURL.absoluteString)"
            } else {
                userText = "第 \(turn) 轮讨论提问：验证长对话上下滚动与闲置释放后的布局稳定性。"
            }
            try store.append(conversationID: cid, role: "user", text: userText)
            let replyParagraphs = (1...4).map {
                "第 \(turn) 轮锚点消息段落 \($0)：在上方多张链接预览卡片经历位图回收、离屏折叠重挂或并发解析时，当前阅读行不得发生高度伸缩或回跳。"
            }.joined(separator: "\n\n")
            try store.append(conversationID: cid, role: "assistant", text: replyParagraphs)
        }

        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        await model.open(cid)
        var activeWindow = NSApplication.shared.windows.last { $0.title == "Asky AI" && $0.isVisible }!
        try await Task.sleep(for: .milliseconds(900))

        var scroll = findScroll(activeWindow.contentView!)!
        // Visit top of transcript so turns 1...8 mount, decode cover bitmaps, and settle unparseableURL.
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        for _ in 0..<30 {
            if ChatLinkCard.isLayoutSettled(for: unparseableURL),
               coverImageURLs.allSatisfy({ ChatLinkCard.hasCachedBitmap(for: $0) }) {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(ChatLinkCard.isLayoutSettled(for: unparseableURL),
                     "Unparseable fallback card must settle on initial visit")
        precondition(ChatLinkCard.cachedBitmapCount >= coverImageURLs.count,
                     "Visiting cover cards must populate decoded NSImage bitmaps before idle release")

        // Let TranscriptGroupWindow settle its measured heights, then scroll to bottom so top groups enter zone == 2 and collapse.
        try await Task.sleep(for: .milliseconds(750))
        let settledTotalHeight = scroll.documentView!.bounds.height
        let bottomY = max(0, settledTotalHeight - scroll.contentView.bounds.height)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: bottomY))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        // Wait >400ms for TranscriptGroupCollapseObserver to collapse far-offscreen top groups (zone == 2).
        try await Task.sleep(for: .milliseconds(650))

        // Purge decoded bitmaps while top groups are collapsed offscreen, then scroll back across the zone == 2 -> zone == 0
        // remount boundary and verify neither document height nor reading anchor jitters.
        ChatLinkCard.purgeImageCache()
        precondition(ChatLinkCard.cachedBitmapCount == 0, "Expected decoded bitmaps to be purged while offscreen")

        for fraction: CGFloat in [0.65, 0.35, 0.12, 0.0, 0.45] {
            let targetY = max(0, (scroll.documentView!.bounds.height - scroll.contentView.bounds.height) * fraction)
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            scroll.reflectScrolledClipView(scroll.contentView)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)

            let immediateHeight = scroll.documentView!.bounds.height
            let immediateY = scroll.contentView.bounds.minY
            precondition(abs(immediateHeight - settledTotalHeight) <= 1.5,
                         "Remounting collapsed cover-card groups after bitmap purge shrank document height: \(immediateHeight) vs \(settledTotalHeight)")
            try await Task.sleep(for: .milliseconds(250))
            let postDecodeHeight = scroll.documentView!.bounds.height
            let postDecodeY = scroll.contentView.bounds.minY
            precondition(abs(postDecodeHeight - settledTotalHeight) <= 1.5,
                         "Document height jumped after cover bitmaps re-decoded: \(postDecodeHeight) vs \(settledTotalHeight)")
            precondition(abs(postDecodeY - immediateY) <= 1.5,
                         "Scroll offset jumped while cover bitmaps re-decoded at fraction=\(fraction): \(immediateY) -> \(postDecodeY)")
        }

        // Verify AgentWindowController.releaseIfIdle() releases both the window view tree and decoded bitmaps,
        // and reopening preserves immediate document height without re-expanding cover or fallback cards from smaller heights.
        activeWindow.close()
        controller.releaseIfIdle()
        precondition(!controller.hasLoadedWindow, "releaseIfIdle() must destroy the closed AgentWindow view tree")
        precondition(ChatLinkCard.cachedBitmapCount == 0, "releaseIfIdle() must purge decoded link card bitmaps")

        controller.show()
        await model.open(cid)
        activeWindow = NSApplication.shared.windows.last { $0.title == "Asky AI" && $0.isVisible }!
        defer {
            activeWindow.orderOut(nil)
            ChatLinkCard.purgeImageCache()
        }
        try await Task.sleep(for: .milliseconds(350))
        scroll = findScroll(activeWindow.contentView!)!
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        let reopenedFrameHeight = scroll.documentView!.bounds.height
        try await Task.sleep(for: .milliseconds(450))
        let reopenedSettledHeight = scroll.documentView!.bounds.height
        precondition(abs(reopenedFrameHeight - reopenedSettledHeight) <= 1.5,
                     "Reopening after releaseIfIdle() caused link-card height expansion jitter: \(reopenedFrameHeight) -> \(reopenedSettledHeight)")

        // Part 2: Concurrent cold multi-card expansion above the visible reading anchor must preserve reading position.
        // Hold 4 cover resolutions in-flight while initial Markdown settles and the reader parks mid-transcript,
        // then resolve all 4 covers on staggered ticks (~900pt total expansion above the viewport).
        let concurrentCID = try store.create(title: "Issue 62 concurrent above-viewport cards")
        var coldCardURLs: [URL] = []
        var releaseHandlers: [@MainActor (NSImage?) -> Void] = []
        for idx in 1...4 {
            let pageURL = URL(string: "https://issue62-concurrent.example.test/article/\(idx)")!
            let coverURL = URL(string: "https://cdn.issue62-concurrent.example.test/cover-\(idx).png")!
            releaseHandlers.append(ChatLinkCard.holdCoverResolution(for: coverURL))
            ChatLinkService.shared.seed(
                url: pageURL,
                title: "并发展开测试文章 \(idx)",
                siteName: "Asky Engineering",
                description: "在封面未完成探测前保持零高度占位，不先跳到 snippet 再二次撑开为 cover。",
                image: coverURL,
                markCompleted: true
            )
            coldCardURLs.append(pageURL)
        }
        for turn in 1...16 {
            let userText = turn <= 4
                ? "请看这个新链接 \(coldCardURLs[turn - 1].absoluteString)"
                : "第 \(turn) 轮普通消息用于构造阅读视口。"
            try store.append(conversationID: concurrentCID, role: "user", text: userText)
            let reply = (1...3).map {
                "并发锚点测试第 \(turn) 轮段落 \($0)：上方多张冷卡片同时完成解析展开时，当前可见消息的屏幕位置必须保持锁定。"
            }.joined(separator: "\n\n")
            try store.append(conversationID: concurrentCID, role: "assistant", text: reply)
        }

        await model.open(concurrentCID)
        // Let native Markdown finish initial layout while the 4 above-viewport link cards are still in-flight at 0pt height.
        try await Task.sleep(for: .milliseconds(550))
        let midTargetY: CGFloat = 920
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: midTargetY))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await Task.sleep(for: .milliseconds(120))

        let heightBeforeExpansion = scroll.documentView!.bounds.height
        let visibleRect = scroll.contentView.bounds.insetBy(dx: 0, dy: 90)
        let anchorView = texts(scroll).first {
            !$0.string.isEmpty
                && scroll.contentView.convert($0.bounds, from: $0).minY >= visibleRect.minY
                && scroll.contentView.convert($0.bounds, from: $0).minY < visibleRect.maxY
        }!
        let anchorPrefix = String(anchorView.string.prefix(18))
        let initialScreenOffset = scroll.contentView.convert(anchorView.bounds, from: anchorView).minY - scroll.contentView.bounds.minY

        // Release the 4 above-viewport cover images on staggered concurrent intervals (0ms, 15ms, 30ms, 45ms).
        let coverBitmapA = NSImage(data: wideCoverPNG)!
        let coverBitmapB = NSImage(data: tallCoverPNG)!
        for (idx, release) in releaseHandlers.enumerated() {
            if idx > 0 {
                try await Task.sleep(for: .milliseconds(15))
            }
            release(idx.isMultiple(of: 2) ? coverBitmapA : coverBitmapB)
        }

        try await Task.sleep(for: .milliseconds(500))
        let heightAfterExpansion = scroll.documentView!.bounds.height
        precondition(heightAfterExpansion - heightBeforeExpansion > 700,
                     "Expected 4 above-viewport cover cards to expand document height by >700pt, got \(heightAfterExpansion - heightBeforeExpansion)")
        let settledAnchor = texts(scroll).first { $0.string.hasPrefix(anchorPrefix) }!
        let finalScreenOffset = scroll.contentView.convert(settledAnchor.bounds, from: settledAnchor).minY - scroll.contentView.bounds.minY
        precondition(abs(finalScreenOffset - initialScreenOffset) <= 1.5,
                     "Concurrent above-viewport card resolutions drifted reading anchor: \(initialScreenOffset) -> \(finalScreenOffset)")
    }

    static func scrollPerfRegression(app: AppModel) async throws {
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Scroll perf")
        for index in 0..<120 {
            if index.isMultiple(of: 2) {
                try store.append(conversationID: cid, role: "user", text: "第 \(index) 轮问题：请结合代码说明 SwiftUI 和 AppKit 混排时的渲染开销，以及需要注意哪些细节？")
            } else {
                let md = """
                第 \(index) 轮分析如下：

                - **主线程布局**：检查 `updateNSView` 和 `sizeThatFits` 是否在滚动时被重复调用。
                - **图层合成**：检查 `CABackdropLayer` 与 `.glassEffect` 的合成面积。
                - **追踪区域**：确认 `NSTrackingArea` 与 `.onHover` 是否触发额外重绘。

                ```swift
                func measure() -> Int {
                    return \(index) * 2
                }
                ```

                | 项目 | 指标 | 说明 |
                | --- | --- | --- |
                | 帧耗时 | < 8.3ms | 120Hz 目标 |
                | 状态隔离 | 独立 Observable | 避免重建子树 |
                """
                try store.append(conversationID: cid, role: "assistant", text: md)
            }
        }
        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        NSApplication.shared.activate(ignoringOtherApps: true)
        controller.show()
        let window = NSApplication.shared.windows.last { $0.title == "Asky AI" && $0.isVisible }!
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(800))
        await model.loadOlder()
        try await Task.sleep(for: .milliseconds(500))
        await model.loadOlder()
        try await Task.sleep(for: .milliseconds(1200))

        func allViews(_ root: NSView) -> [NSView] {
            [root] + root.subviews.flatMap(allViews)
        }
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.contentSize.height > 200 { return scroll }
            return view.subviews.compactMap(findScroll).first
        }
        let scroll = findScroll(window.contentView!)!
        let views = allViews(scroll)
        let textViews = views.compactMap { $0 as? NSTextView }
        let trackingAreas = views.reduce(0) { $0 + $1.trackingAreas.count }
        print("PERF STATS: items=\(model.items.count), totalNSViews=\(views.count), textViews=\(textViews.count), trackingAreas=\(trackingAreas), docHeight=\(scroll.documentView!.bounds.height), startY=\(scroll.contentView.bounds.minY)")

        // Measure main-thread tick jitter during active trackpad-style scroll events
        var frameIntervals: [Double] = []
        var eventDurationsMs: [Double] = []
        var lastTick = ProcessInfo.processInfo.systemUptime
        final class LinkObserver: NSObject {
            var onTick: (() -> Void)?
            @objc func step(_ link: CADisplayLink) { onTick?() }
        }
        let observer = LinkObserver()
        observer.onTick = {
            let now = ProcessInfo.processInfo.systemUptime
            frameIntervals.append((now - lastTick) * 1000.0)
            lastTick = now
        }
        let link = window.displayLink(target: observer, selector: #selector(LinkObserver.step(_:)))
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }

        let mainScreenHeight = NSScreen.screens.first?.frame.height ?? 900
        let cgLocation = CGPoint(x: window.frame.midX, y: mainScreenHeight - window.frame.midY)
        func makeWheel(dy: Double, phase: Int64, momentum: Int64 = 0) -> NSEvent {
            let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                wheel1: Int32(dy), wheel2: 0, wheel3: 0)!
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: dy)
            cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: dy)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            cg.location = cgLocation
            cg.timestamp = DispatchTime.now().uptimeNanoseconds
            return NSEvent(cgEvent: cg)!
        }

        let centerInWindow = NSPoint(x: window.contentView!.bounds.midX, y: window.contentView!.bounds.midY)
        // Scroll up (positive dy) then down (negative dy) via hit-tested view inside scroll
        for pass in 0..<4 {
            let dy: Double = pass.isMultiple(of: 2) ? 45 : -45
            if let target = scroll.contentView.hitTest(scroll.contentView.convert(centerInWindow, from: nil)) {
                target.scrollWheel(with: makeWheel(dy: 0, phase: 128))
            }
            for i in 0..<80 {
                let phase: Int64 = i == 0 ? 1 : (i == 79 ? 4 : 2)
                let ev = makeWheel(dy: i == 79 ? 0 : dy, phase: phase)
                let t0 = ProcessInfo.processInfo.systemUptime
                if let target = scroll.contentView.hitTest(scroll.contentView.convert(centerInWindow, from: nil)) {
                    target.scrollWheel(with: ev)
                } else {
                    scroll.scrollWheel(with: ev)
                }
                if let move = NSEvent.mouseEvent(with: .mouseMoved, location: centerInWindow, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: i + 1, clickCount: 0, pressure: 0) {
                    window.sendEvent(move)
                }
                let dt = (ProcessInfo.processInfo.systemUptime - t0) * 1000.0
                eventDurationsMs.append(dt)
                try await Task.sleep(for: .milliseconds(8))
            }
            print("PERF PASS \(pass) endY=\(scroll.contentView.bounds.minY)")
            try await Task.sleep(for: .milliseconds(250))
        }
        let sortedFrames = frameIntervals.dropFirst().sorted()
        let p50Frame = sortedFrames[sortedFrames.count / 2]
        let p95Frame = sortedFrames[Int(Double(sortedFrames.count) * 0.95)]
        let maxFrame = sortedFrames.last ?? 0
        let droppedOver16 = sortedFrames.filter { $0 > 16.7 }.count
        let droppedOver33 = sortedFrames.filter { $0 > 33.3 }.count
        let sortedEv = eventDurationsMs.sorted()
        let p50Ev = sortedEv[sortedEv.count / 2]
        let p95Ev = sortedEv[Int(Double(sortedEv.count) * 0.95)]
        let maxEv = sortedEv.last ?? 0
        print(String(format: "PERF RESULT: frames=%d, p50=%.2fms, p95=%.2fms, max=%.2fms, >16.7ms=%d, >33.3ms=%d | event p50=%.2fms, p95=%.2fms, max=%.2fms",
                     sortedFrames.count, p50Frame, p95Frame, maxFrame, droppedOver16, droppedOver33, p50Ev, p95Ev, maxEv))
    }

    static func restoredTranscriptRegression(app: AppModel) async throws {
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Restored transcript")
        for index in 0..<38 {
            let text = (0...(index.isMultiple(of: 2) ? 0 : 8 + index % 9)).map {
                "历史消息 \(index)，段落 \($0)：恢复会话时直接显示消息，不需要点击窗口或回到底部。"
            }.joined(separator: "\n\n")
            try store.append(conversationID: cid, role: index.isMultiple(of: 2) ? "user" : "assistant", text: text)
        }
        try store.append(conversationID: cid, role: "user", text: "最后一个问题")
        let answer = CommandLine.arguments.contains("--restored-long-reply")
            ? (0..<24).map { "段落 \($0)：恢复时也要正确测量长回答。\n\n$$\\int_0^1 x^2 dx = \\frac{1}{3}$$\n\n| 写法 | 含义 |\n| --- | --- |\n| `x^2` | 平方 |" }.joined(separator: "\n\n")
            : "重新打开后应立即看到这条回答。"
        try store.append(conversationID: cid, role: "assistant", text: answer)
        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApplication.shared.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.contentSize.height > 200 { return scroll }
            return view.subviews.compactMap(findScroll).first
        }
        func findReply(_ view: NSView, id: String) -> NSView? {
            if view.identifier?.rawValue == ("transcript-reply-" + id) { return view }
            return view.subviews.compactMap { findReply($0, id: id) }.first
        }
        for attempt in 0..<3 {
            if attempt > 0 { window.close(); controller.show() }
            // No clicks, scroll events or forced layout before inspecting the initial frame.
            try await Task.sleep(for: .milliseconds(1000))
            let scroll = findScroll(window.contentView!)!
            let gap = scroll.documentView!.bounds.maxY - scroll.documentVisibleRect.maxY
            print("Restored transcript attempt=\(attempt), gap=\(gap), document=\(scroll.documentView!.frame), clip=\(scroll.contentView.bounds)")
            let reply = findReply(window.contentView!, id: model.items.last(where: { $0.kind == .assistant })!.id)!
            let rect = scroll.contentView.convert(reply.bounds, from: reply)
            if CommandLine.arguments.contains("--restored-long-reply") {
                let expectedTopInset = AgentLayout.headerHeight + 12 + AgentLayout.messageVerticalInset
                precondition(abs(rect.minY - scroll.contentView.bounds.minY - expectedTopInset) <= 1,
                             "A restored long answer must begin below the header with its bubble padding")
            } else {
                precondition(abs(gap) <= 1, "Restored short replies must stay at the natural bottom without a blank screen")
            }
            precondition(scroll.contentView.bounds.intersects(rect), "Restored reply must be visible without user interaction")
        }
        let scroll = findScroll(window.contentView!)!
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(350))
        precondition(scroll.documentView!.bounds.maxY - scroll.documentVisibleRect.maxY > 100,
                     "Initial layout following must stop as soon as the reader scrolls")
        print("Restored transcript passed: cold open, repeated close/reopen and manual reading takeover")
    }

    static func sendStabilityRegression(app: AppModel) async throws {
        app.preferences.automaticUpdates = false
        await app.start()
        app.modelConfiguration = ModelConfiguration(baseURL: URL(string: "http://127.0.0.1:1/v1")!,
            modelName: "send-stability", credentialRef: "Asky-send-stability-" + UUID().uuidString)
        let model = AgentModel(app: app)
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Send stability")
        for index in 0..<24 {
            try store.append(conversationID: cid, role: index.isMultiple(of: 2) ? "user" : "assistant",
                text: "历史消息 \(index)：" + String(repeating: "用于填充滚动高度的测试文案。", count: 6))
        }
        await model.open(cid)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApplication.shared.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(600))
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.contentSize.height > 200 { return scroll }
            return view.subviews.compactMap(findScroll).first
        }
        func textViews(_ view: NSView) -> [NSTextView] {
            (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap(textViews)
        }
        let scroll = findScroll(window.contentView!)!
        let rootView = window.contentView!
        let rootLayer = rootView.layer!
        func measureSend(_ label: String, text: String) async throws {
            model.draft = text
            try await Task.sleep(for: .milliseconds(120))
            let expected = model.draft
            let t0 = ProcessInfo.processInfo.systemUptime
            model.send()
            var samples: [(ms: Int, modelWinY: CGFloat, presWinY: CGFloat, clipY: CGFloat, docH: CGFloat)] = []
            for _ in 0..<70 {
                if !model.isRunning || model.items.last?.kind == .error { break }
                let ms = Int((ProcessInfo.processInfo.systemUptime - t0) * 1000)
                if let tv = textViews(rootView).first(where: { !$0.isEditable && $0.string == expected }) {
                    let modelRect = tv.convert(tv.bounds, to: rootView)
                    let presRect: CGRect
                    if let pres = tv.layer?.presentation(), let target = rootLayer.presentation() {
                        presRect = pres.convert(pres.bounds, to: target)
                    } else {
                        presRect = modelRect
                    }
                    samples.append((ms, modelRect.minY, presRect.minY, scroll.contentView.bounds.minY,
                                    scroll.documentView?.bounds.height ?? 0))
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            while model.isRunning {
                model.stop()
                try await Task.sleep(for: .milliseconds(20))
            }
            try await Task.sleep(for: .milliseconds(150))
            guard let final = samples.last else {
                fatalError("[\(label)]: sent message bubble never rendered")
            }
            let maxModelY = samples.map(\.modelWinY).max() ?? final.modelWinY
            let maxPresY = samples.map(\.presWinY).max() ?? final.presWinY
            let overModel = maxModelY - final.modelWinY
            let overPres = maxPresY - final.presWinY
            print(String(format: "[%@] (%d samples): final=(m:%.1f p:%.1f) overUp=(m:%.1f p:%.1f)",
                label, samples.count, final.modelWinY, final.presWinY, overModel, overPres))
            if overModel > 2 || overPres > 2 {
                for s in samples.prefix(20) {
                    print(String(format: "  t=%3dms modelY=%.1f presY=%.1f clipY=%.1f docH=%.1f",
                        s.ms, s.modelWinY, s.presWinY, s.clipY, s.docH))
                }
            }
            precondition(overModel <= 2 && overPres <= 2,
                         "[\(label)] sent message jumped upward before settling: overModel=\(overModel), overPres=\(overPres)")
        }
        // Scenario A: normal overflowing chat
        try await measureSend("A1", text: "发送测试 A1")
        try await measureSend("A2-multiline", text: "发送测试 A2\n第二行\n第三行")

        // Scenario B: 120 items (window boundary + collapsed TranscriptGroupWindow)
        for index in 0..<100 {
            try store.append(conversationID: cid, role: index.isMultiple(of: 2) ? "user" : "assistant",
                text: "填充历史 \(index)：" + String(repeating: "用于达到120条窗口上限的长消息内容。", count: index.isMultiple(of: 2) ? 3 : 12))
        }
        await model.open(cid)
        try await Task.sleep(for: .milliseconds(1000))
        try await measureSend("B1-120window", text: "窗口上限测试 B1")
        try await measureSend("B2-120window", text: "窗口上限测试 B2")
        try await measureSend("B3-120window", text: "窗口上限测试 B3")

        // Scenario C: after a long assistant reply (replyID set)
        let longCID = model.conversationID!
        model.beginResponse(taskID: "long-reply-test")
        try await Task.sleep(for: .milliseconds(50))
        model.handle(.message(taskID: "long-reply-test", String(repeating: "这是一段非常长的回复内容用于测试长回复后发送新消息的表现。\n", count: 40)), conversationID: longCID)
        model.handle(.taskState(taskID: "long-reply-test", .completed), conversationID: longCID)
        model.finishTask(conversationID: longCID)
        try await Task.sleep(for: .milliseconds(400))
        try await measureSend("C1-afterLongReply", text: "长回复后发送 C1")
        print("Send stability regression passed: no upward jump on normal, multiline, 120-window trim, or post-long-reply sends")
    }

    static func bottomPushRegression(app: AppModel) async throws {
        let model = AgentModel(app: app)
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Bottom push")
        try store.append(conversationID: cid, role: "user", text: "你好")
        try store.append(conversationID: cid, role: "assistant", text: "晚上好，今天有什么要做的？")
        await model.open(cid)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApplication.shared.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        precondition(window.frame.size == NSSize(width: 560, height: 680), "Chat must open at 560 × 680")
        precondition(!window.styleMask.contains(.resizable), "Chat must not allow user resizing")
        precondition(window.minSize == window.maxSize, "Chat size limits must be fixed")
        try await Task.sleep(for: .milliseconds(600))
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.contentSize.height > 200 { return scroll }
            return view.subviews.compactMap(findScroll).first
        }
        let scroll = findScroll(window.contentView!)!
        func capture(_ name: String) throws {
            let view = window.contentView!
            view.layoutSubtreeIfNeeded()
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/bottom-push-" + name + ".png"))
        }
        try capture("before")
        precondition(abs(scroll.contentSize.height - window.contentLayoutRect.height) <= 1,
                     "The transcript must span the whole window behind the floating composer")
        precondition(scroll.documentView!.bounds.height >= scroll.contentSize.height - 1,
                     "The initial short conversation must occupy a top-aligned viewport")
        try store.append(conversationID: cid, role: "user", text: "晚上好")
        await model.open(cid)
        model.beginResponse(taskID: "bottom-push")
        try await Task.sleep(for: .milliseconds(800))
        try capture("after")
        func textViews(_ view: NSView) -> [NSTextView] {
            (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap(textViews)
        }
        let greeting = textViews(window.contentView!).first { $0.string == "你好" }!
        let greetingRect = scroll.contentView.convert(greeting.bounds, from: greeting)
        precondition(greetingRect.minY >= scroll.contentView.bounds.minY + 64,
                     "A second short question must leave the first exchange visible, not start a new screen")
        precondition(scroll.documentView!.bounds.height <= scroll.contentSize.height + 1,
                     "Several short messages must share one screen without a full-height current turn")
        var gap = scroll.documentView!.bounds.maxY - scroll.documentVisibleRect.maxY
        precondition(abs(gap) <= 1, "New message and waiting bubble must be visible at the bottom: gap=\(gap)")
        model.handle(.taskState(taskID: "bottom-push", .cancelled), conversationID: cid)
        model.finishTask(conversationID: cid)
        for index in 0..<20 {
            try store.append(conversationID: cid, role: index.isMultiple(of: 2) ? "assistant" : "user",
                text: String(repeating: "历史内容应该向上推。", count: 8))
        }
        await model.open(cid)
        try await Task.sleep(for: .milliseconds(800))
        try store.append(conversationID: cid, role: "user", text: "新的消息")
        await model.open(cid)
        model.beginResponse(taskID: "bottom-push-overflow")
        try await Task.sleep(for: .milliseconds(1400))
        gap = scroll.documentView!.bounds.maxY - scroll.documentVisibleRect.maxY
        precondition(abs(gap) <= 1, "Overflowing chat must settle at the actual bottom: gap=\(gap)")
        try capture("overflow")
        precondition(scroll.documentView!.bounds.height > scroll.contentSize.height * 2, "History must really overflow")
        model.handle(.taskState(taskID: "bottom-push-overflow", .cancelled), conversationID: cid)
        model.finishTask(conversationID: cid)
        try store.append(conversationID: cid, role: "user", text: String(repeating: "这是很长的用户问题，回答出现后可以把它往上推。\n", count: 25))
        await model.open(cid)
        model.beginResponse(taskID: "fast-reply")
        try await Task.sleep(for: .milliseconds(40))
        let answer = String(repeating: "回答应该从开头往下读，首次尽量填满可视区域，剩余内容向下阅读，完成时不能跳到结尾。", count: 80)
        model.handle(.message(taskID: "fast-reply", answer), conversationID: cid)
        model.handle(.taskState(taskID: "fast-reply", .completed), conversationID: cid)
        model.finishTask(conversationID: cid)
        try await Task.sleep(for: .milliseconds(1400))
        func replyMarker(_ view: NSView) -> NSView? {
            if view.identifier?.rawValue.hasPrefix("transcript-reply-") == true { return view }
            return view.subviews.compactMap(replyMarker).last
        }
        let reply = replyMarker(window.contentView!)!
        let rect = scroll.contentView.convert(reply.bounds, from: reply)
        let visible = scroll.contentView.bounds.maxY - rect.minY
        precondition(visible > 250 && rect.height > visible,
                     "Long replies must fill the viewport from their beginning: visible=\(visible)")
        let expectedTopInset = AgentLayout.headerHeight + 12 + AgentLayout.messageVerticalInset
        precondition(abs(rect.minY - scroll.contentView.bounds.minY - expectedTopInset) <= 1,
                     "Long answers stop at the beginning of the bubble, allowing the user question to move above it")
        print("Long reply visible height: \(visible)")
        try capture("completed")
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            try await Task.sleep(for: .milliseconds(350))
            let capture = Process()
            capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l", String(window.windowNumber),
                                 "build/composer-overlay-\(appearance.rawValue).png"]
            try capture.run(); capture.waitUntilExit()
            precondition(capture.terminationStatus == 0)
        }
        window.appearance = NSAppearance(named: .aqua)
        try store.append(conversationID: cid, role: "user", text: "收到")
        await model.open(cid)
        model.beginResponse(taskID: "short-reply")
        try await Task.sleep(for: .milliseconds(40))
        model.handle(.message(taskID: "short-reply", (1...7).map { "第 \($0) 行：这一屏能放下的回答应该完整展示。" }.joined(separator: "\n")), conversationID: cid)
        model.handle(.taskState(taskID: "short-reply", .completed), conversationID: cid)
        model.finishTask(conversationID: cid)
        try await Task.sleep(for: .milliseconds(1400))
        let shortReply = replyMarker(window.contentView!)!
        let shortRect = scroll.contentView.convert(shortReply.bounds, from: shortReply)
        gap = scroll.documentView!.bounds.maxY - scroll.documentVisibleRect.maxY
        precondition(abs(gap) <= 1, "Fitting replies must end at the natural bottom with no per-turn blank space")
        precondition(shortRect.height > 88, "The fitting reply must exceed the former four-line limit")
        precondition(shortRect.minY >= scroll.contentView.bounds.minY && shortRect.maxY <= scroll.contentView.bounds.maxY,
                     "Any reply fitting below the question must be fully visible")
        try capture("short")
        func assertReplyAboveComposer() {
            let editor = textViews(window.contentView!).first { $0.isEditable }!
            let editorRect = scroll.contentView.convert(editor.bounds, from: editor)
            let replyRect = scroll.contentView.convert(shortReply.bounds, from: shortReply)
            precondition(replyRect.maxY <= editorRect.minY - 10,
                         "The final reply must remain above the composer's top padding")
        }
        assertReplyAboveComposer()
        let compactHeight = scroll.documentView!.bounds.height
        model.draft = (1...20).map { "第 \($0) 行草稿：输入框达到最大高度后，滚动条靠近玻璃边缘。" }.joined(separator: "\n")
        try await Task.sleep(for: .milliseconds(600))
        try capture("expanded-before-scroll")
        precondition(scroll.documentView!.bounds.height > compactHeight + 40,
                     "A taller composer must reserve more scrollable space: before=\(compactHeight), after=\(scroll.documentView!.bounds.height), editor=\(textViews(window.contentView!).first { $0.isEditable }!.frame)")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.documentView!.bounds.maxY - scroll.contentSize.height))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(200))
        assertReplyAboveComposer()
        try capture("expanded-composer")
        let editor = textViews(window.contentView!).first { $0.isEditable }!
        let editorScroll = editor.enclosingScrollView!
        let viewport = window.contentView!.convert(editorScroll.bounds, from: editorScroll)
        let textOrigin = window.contentView!.convert(editor.textContainerOrigin, from: editor)
        precondition(abs(textOrigin.x - 24) < 1, "Composer text must keep its original left inset")
        precondition(abs(window.contentView!.bounds.maxX - viewport.maxX - 16) < 1,
                     "Scroll view must sit 4 pt inside the glass, which is 12 pt inside the window")
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            editorScroll.flashScrollers()
            try await Task.sleep(for: .milliseconds(150))
            try capture("composer-scroller-" + name)
        }
        print("Natural chat flow passed: short, overflowing and fitting replies, fixed window, waiting bubble")
    }

    static func readingScrollRegression(app: AppModel) async throws {
        let model = AgentModel(app: app)
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Reading position")
        if CommandLine.arguments.contains("--scroll-history") {
            for index in 0..<30 {
                let paragraphCount = index.isMultiple(of: 2) ? index % 3 : 12 + index % 17
                let text = (0...paragraphCount).map { "历史消息 \(index)，段落 \($0)：用于验证不同高度的对话气泡。包含换行的长内容需要在滚动过程中重新计算布局，不能只使用最初估算的高度。" }.joined(separator: "\n\n")
                try store.append(conversationID: cid, role: index.isMultiple(of: 2) ? "user" : "assistant", text: text)
            }
        }
        try store.append(conversationID: cid, role: "user", text: "请给我一篇长回答")
        await model.open(cid)
        model.beginResponse(taskID: "reading-scroll")
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApplication.shared.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        precondition(window.frame.size == NSSize(width: 560, height: 680), "Chat must open at 560 × 680")
        precondition(!window.styleMask.contains(.resizable), "Chat must not allow user resizing")
        precondition(window.minSize == window.maxSize, "Chat size limits must be fixed")
        try await Task.sleep(for: .milliseconds(500))
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.contentSize.height > 200 { return scroll }
            return view.subviews.compactMap(findScroll).first
        }
        let scroll = findScroll(window.contentView!)!
        precondition(!scroll.hasVerticalScroller, "Transcript hides its scrollbar")
        func historyButtonExists(_ view: NSView) -> Bool {
            if let button = view as? NSButton, button.toolTip == "历史对话" || button.toolTip == "Conversation history" { return true }
            return view.subviews.contains(where: historyButtonExists)
        }
        precondition(!historyButtonExists(window.contentView!), "Retired history entry must be absent")
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        let before = scroll.contentView.bounds.minY
        let answer = (1...70).map { "第 \($0) 段：这是一篇需要从上往下阅读的长回答。" }.joined(separator: "\n\n")
        model.handle(.message(taskID: "reading-scroll", answer), conversationID: cid)
        model.handle(.taskState(taskID: "reading-scroll", .completed), conversationID: cid)
        model.finishTask(conversationID: cid)
        try await Task.sleep(for: .milliseconds(900))
        window.contentView!.layoutSubtreeIfNeeded()
        precondition(scroll.documentView!.bounds.height > scroll.contentSize.height * 2, "Fixture must overflow")
        precondition(abs(scroll.contentView.bounds.minY - before) < 2, "Long answer must retain the reading position: before=\(before), after=\(scroll.contentView.bounds.minY)")
        // Revisit older rows repeatedly in the fixed production window.
        let sizes: [(Double, Double)] = Array(repeating: (560, 680), count: 3)
        for (attempt, size) in sizes.enumerated() {
            try await Task.sleep(for: .milliseconds(300))
            scroll.contentView.scroll(to: NSPoint(x: 0, y: attempt == 0 ? 200 : 0))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(150))
            if attempt == 0 && !CommandLine.arguments.contains("--scroll-history") {
                precondition(abs(scroll.contentView.bounds.minY - 200) < 2, "Reader must be able to scroll down manually")
            }
            // Lazy history rows can refine their estimated heights after the move.
            precondition(scroll.documentView!.bounds.maxY - scroll.documentVisibleRect.maxY > 100,
                         "The click must start well above the bottom")
            // Send a native click through the window to the visible bottom-center control.
            func composerEditor(_ view: NSView) -> NSTextView? {
                if let editor = view as? NSTextView, editor.isEditable { return editor }
                return view.subviews.compactMap(composerEditor).first
            }
            let editor = composerEditor(window.contentView!)!
            let editorRect = scroll.contentView.convert(editor.bounds, from: editor)
            // Composer top padding (10), button gap (8), and half its height (16).
            let point = scroll.contentView.convert(NSPoint(x: scroll.contentView.bounds.midX,
                                                           y: editorRect.minY - 34), to: nil)
            let startY = scroll.contentView.bounds.minY
            func clickBottom() {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                    window.sendEvent(event)
                }
            }
            if attempt == 0 && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                clickBottom()
                try await Task.sleep(for: .milliseconds(70))
                NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: startY))
                scroll.reflectScrolledClipView(scroll.contentView)
                try await Task.sleep(for: .milliseconds(400))
                precondition(abs(scroll.contentView.bounds.minY - startY) <= 1,
                             "Manual scrolling must immediately take over from the bottom animation")
            }
            clickBottom()
            var intermediatePositions = Set<CGFloat>()
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(16))
                let y = scroll.contentView.bounds.minY
                let distance = scroll.documentView!.bounds.maxY - scroll.contentView.bounds.height - startY
                let progress = (y - startY) / distance
                if (0.05...0.95).contains(progress) {
                    intermediatePositions.insert(y)
                }
            }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                precondition(intermediatePositions.count >= 3,
                             "Clicking the bottom button must animate through multiple positions: saw \(intermediatePositions.count)")
            }
            try await Task.sleep(for: .milliseconds(380))
            window.contentView!.layoutSubtreeIfNeeded()
            let gap = scroll.documentView!.bounds.maxY - scroll.documentVisibleRect.maxY
            precondition(abs(gap) <= 1, "One button press must reach the actual bottom, including padding: attempt=\(attempt), gap=\(gap), document=\(scroll.documentView!.frame), clip=\(scroll.contentView.bounds), visible=\(scroll.documentVisibleRect)")
            print("One-click bottom: attempt=\(attempt), size=\(size), intermediate positions=\(intermediatePositions.count), gap=\(gap)")
        }
        let settled = scroll.contentView.bounds.minY
        // Returning to the bottom must not enable ongoing automatic reply following.
        model.beginResponse(taskID: "reading-scroll-followup")
        model.handle(.message(taskID: "reading-scroll-followup", answer), conversationID: cid)
        model.handle(.taskState(taskID: "reading-scroll-followup", .completed), conversationID: cid)
        model.finishTask(conversationID: cid)
        try await Task.sleep(for: .milliseconds(900))
        precondition(abs(scroll.contentView.bounds.minY - settled) < 2, "Later replies must still preserve the reading position")
        print("Reading scroll regression passed: preserved reading position before and after manual bottom jumps")
    }

    static func selectionPreview(app: AppModel) async throws {
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "文字选区")
        let source = try store.append(conversationID: cid, role: "assistant", text: #"可以从最简单的例子开始理解：平方根和立方根是平方、立方的逆运算。平方根：`\sqrt{x}` → $\sqrt{x}$，立方根：$\sqrt[3]{x}$。先找到一个数，计算它的平方或立方，再对照原来的数，就容易理解这两个运算之间的关系。"#)
        let model = AgentModel(app: app)
        await model.open(cid)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApplication.shared.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        NSApplication.shared.activate(ignoringOtherApps: true)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func capture(_ name: String, window: NSWindow) throws {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-l", String(window.windowNumber), "build/selection-\(name).png"]
            try process.run(); process.waitUntilExit()
            precondition(process.terminationStatus == 0)
        }
        func click(_ window: NSWindow, point: NSPoint) async throws {
            let restingSize = window.frame.size
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                NSApplication.shared.sendEvent(event)
                if type == .leftMouseDown {
                    try await Task.sleep(for: .milliseconds(140))
                    precondition(window.frame.size == restingSize, "Selection actions must keep their size while pressed")
                    try capture("pressed-menu", window: window)
                } else {
                    precondition(!window.isVisible, "Selection actions must dismiss immediately on release")
                }
            }
        }
        // Exercise the actual message action, including draft preservation and focus.
        try await Task.sleep(for: .milliseconds(400))
        model.draft = "继续解释这条回答"
        for _ in 0..<2 {
            let text = descendants(window.contentView!).compactMap { $0 as? ChatSelectableTextView }.first { $0.string.contains("平方根") }!
            let rect = text.convert(text.bounds, to: nil)
            // The second 28 pt action sits directly beside Copy below the bubble.
            let point = NSPoint(x: rect.minX - 18 + 28 + 14,
                                y: rect.minY - 14 - 6 - 14)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                window.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(200))
            precondition(model.quotes.count == 1 && model.quotes[0].text == source.text,
                         "Reply must quote the complete answer exactly once")
            precondition(model.quotes[0].sourceMessageID == source.id && model.quotes[0].kind == .reply)
            precondition(model.draft == "继续解释这条回答", "Reply must preserve the prepared question")
            precondition(!model.isRunning, "Reply must not send automatically")
            precondition((window.firstResponder as? NSTextView)?.isEditable == true, "Reply must focus the composer")
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            try await Task.sleep(for: .milliseconds(700))
            try capture("whole-reply-" + appearance.rawValue, window: window)
        }
        model.quotes.removeAll()
        model.draft = ""
        for (appearance, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            window.appearance = NSAppearance(named: appearance)
            for color in BrandColor.allCases {
                model.brandColor = color
                try await Task.sleep(for: .milliseconds(200))
                let text = descendants(window.contentView!).compactMap { $0 as? ChatSelectableTextView }.first { $0.string.contains("平方根") }!
                window.makeFirstResponder(text)
                text.setSelectedRange(NSRange(location: 0, length: (text.string as NSString).length))
                precondition(text.selectedContent.contains(#"\sqrt[3]{x}"#), "Formula attachments must copy their source")
                precondition(!text.selectedContent.contains("\u{fffc}"), "Never quote attachment placeholders")
                checkSelectionColors(text, scheme: appearance == .aqua ? .light : .dark)
                text.showSelectionMenu()
                try await Task.sleep(for: .milliseconds(150))
                let cancelledMenu = window.childWindows!.first { $0 is SurfacePanel && $0.isVisible }!
                // Clicking unused transcript space must clear the actual NSTextView range.
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: window.frame.width - 24, y: window.frame.height / 2),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                    NSApplication.shared.sendEvent(event)
                }
                precondition(text.selectedRange().length == 0 && !cancelledMenu.isVisible,
                             "Blank clicks must clear both selection and menu")
                text.setSelectedRange(NSRange(location: 0, length: (text.string as NSString).length))
                text.showSelectionMenu()
                let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
                NSApplication.shared.sendEvent(escape)
                precondition(text.selectedRange().length == 0 && window.isVisible, "Escape cancels selection without closing chat")
                text.setSelectedRange(NSRange(location: 0, length: (text.string as NSString).length))
                text.showSelectionMenu()
                try await Task.sleep(for: .milliseconds(150))
                let menu = window.childWindows!.first { $0 is SurfacePanel && $0.isVisible }!
                precondition(menu.hasShadow, "Selection actions must keep window shadow to separate from chat content")
                precondition(menu.frame.height < 60 && menu.frame.width < 320, "Selection menu is one compact horizontal row")
                precondition(window.screen!.visibleFrame.contains(menu.frame))
                if color == .purple {
                    try capture(name, window: window); try capture(name + "-menu", window: menu)
                    let down = NSEvent.mouseEvent(with: .leftMouseDown,
                        location: NSPoint(x: menu.frame.width * 0.25, y: menu.frame.height / 2), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: menu.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                    NSApplication.shared.sendEvent(down)
                    try await Task.sleep(for: .milliseconds(140))
                    try capture(name + "-left-light", window: menu)
                    // Drag out to cancel Copy without modifying the user's clipboard.
                    for type in [NSEvent.EventType.leftMouseDragged, .leftMouseUp] {
                        let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: -30, y: -30), modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: menu.windowNumber,
                            context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDragged ? 1 : 0)!
                        NSApplication.shared.sendEvent(event)
                    }
                    try await Task.sleep(for: .milliseconds(250))
                    precondition(menu.isVisible && text.selectedRange().length > 0, "Dragging out cancels the action and preserves the selection")
                }
                try await click(menu, point: NSPoint(x: menu.frame.width * 0.72, y: menu.frame.height / 2))
                try await Task.sleep(for: .milliseconds(250))
                precondition(model.quotes.count == 1, "Add to Chat must add once and deduplicate repeated selections")
                precondition(!menu.isVisible)
                precondition((window.firstResponder as? NSTextView)?.isEditable == true, "Add to Chat must focus the composer")
            }
        }
        model.brandColor = .purple
        model.draft = "这里的立方根是什么意思？"
        try await Task.sleep(for: .milliseconds(300))
        try capture("draft", window: window)
        // Configuration failure must preserve the prepared question and quote.
        model.send()
        precondition(model.quotes.count == 1 && !model.draft.isEmpty)
        app.preferences.automaticUpdates = false
        await app.start()
        app.modelConfiguration = ModelConfiguration(baseURL: URL(string: "http://127.0.0.1:1/v1")!,
            modelName: "quote-regression", credentialRef: "Asky-quote-unset-" + UUID().uuidString)
        let quote = model.quotes[0]
        precondition(quote.sourceMessageID == source.id)
        model.send()
        let submittedCID = model.conversationID!
        precondition(model.quotes.isEmpty && model.draft.isEmpty)
        let saved = store.messages(conversationID: submittedCID, limit: 40).first { $0.role == "user" }!
        precondition(saved.presentation?.quotes == [quote])
        precondition(saved.text == "这里的立方根是什么意思？")
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        await model.open(submittedCID)
        precondition(model.items.first { $0.id == saved.id }?.quotes == [quote])
        try await Task.sleep(for: .milliseconds(300))
        try capture("sent", window: window)
        model.addQuote("待移除的片段", sourceMessageID: source.id)
        model.quotes.removeAll()
        precondition(model.quotes.isEmpty)
        print("Selection regression passed: 5 colors in light/dark, formula source, real menu action, deduplication, composer focus, failed-send preservation, send and history restore")
    }

    private static func selectionPoint(_ view: ChatSelectableTextView, _ index: Int) -> NSPoint {
        let manager = view.layoutManager!, container = view.textContainer!
        let glyph = manager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        let rect = manager.boundingRect(forGlyphRange: glyph, in: container)
        return view.convert(NSPoint(x: rect.minX + view.textContainerOrigin.x + 0.1,
                                    y: rect.midY + view.textContainerOrigin.y), to: nil)
    }

    private static func checkSelectionColors(_ view: NSTextView, scheme: ColorScheme) {
        let fill = view.selectedTextAttributes[.backgroundColor] as! NSColor
        precondition(fill == DSColor.Interaction.textSelection(scheme))
        precondition(view.selectedTextAttributes[.foregroundColor] == nil)
        let opacity: ClosedRange<CGFloat> = scheme == .light ? 0.16...0.22 : 0.24...0.32
        precondition(opacity.contains(fill.alphaComponent))
    }

    private static func checkSourceBadgeSelection(_ view: ChatSelectableTextView, scheme: ColorScheme) {
        // Exercise the real attachment drawing path without loading a link preview.
        let badge = ChatSourceTextView.badgeAttachment(name: "博客", count: 2,
            foreground: ThemeColor("text").nsColor(for: scheme),
            background: ThemeColor.kBackgroundNeutral.nsColor(for: scheme))
        precondition(badge.attachmentCell?.cellSize().height == DSAISizing.citationHeight)
        precondition(DSRadius.AI.citation == DSRadius.sm && DSRadius.AI.citation < DSAISizing.citationHeight / 2)
        let fragment = NSMutableAttributedString(attachment: badge)
        let range = NSRange(location: 0, length: fragment.length)
        fragment.addAttribute(.link, value: URL(string: "https://example.com")!, range: range)
        view.setFrameSize(badge.attachmentCell!.cellSize())
        view.textStorage!.setAttributedString(fragment)
        func render(selected: Bool) -> NSBitmapImageRep {
            view.setSelectedRange(selected ? range : NSRange(location: 0, length: 0))
            view.layoutManager!.ensureLayout(for: view.textContainer!)
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            return bitmap
        }
        let original = render(selected: false)
        let selected = render(selected: true)
        let ink = ThemeColor.kText.nsColor(for: scheme).usingColorSpace(.sRGB)!.redComponent
        var inkPixels = 0
        for y in 0..<selected.pixelsHigh {
            for x in 0..<selected.pixelsWide {
                guard let pixel = selected.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                // The source label is drawn with 75% opacity over the translucent selection.
                if pixel.alphaComponent > 0.7 && abs(pixel.redComponent - ink) < 0.15 { inkPixels += 1 }
            }
        }
        precondition(inkPixels > 20, "Selected source label and count must retain their original ink")
        precondition(render(selected: false).tiffRepresentation == original.tiffRepresentation,
                     "Clearing the selection must restore the original badge")
    }

    /// Exercise both TextKit drawing paths without ever ordering a window on screen.
    private final class SelectionWindow: NSWindow {
        var simulateKey = false
        override var isKeyWindow: Bool { simulateKey }
    }

    private static func selectionPixels(scheme: ColorScheme) {
        let dark = scheme == .dark
        let window = SelectionWindow(contentRect: NSRect(x: 100, y: 100, width: 540, height: 320),
                                     styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: VStack {
            ChatMarkdownView(text: "正文 **Alpha** [链接](https://example.com) 与 `inline`")
            ChatMarkdownView(text: "用户消息 Bravo")
            ChatMarkdownView(text: "```swift\nlet value = 123\n```")
            ComposerTextEditor(height: .constant(30), isFocused: .constant(false), resetRevision: 0,
                               onTextChanged: { _ in }, pasteAttachment: { _ in false },
                               pasteLongText: { _ in false }, submit: {}).frame(height: 30)
        }.environment(\.chatMarkdownInBubble, true).environment(\.colorScheme, scheme))
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(host).compactMap { $0 as? NSTextView }
        guard let reply = views.first(where: { $0.string.contains("Alpha") }) as? ChatSelectableTextView,
              let user = views.first(where: { $0.string.contains("Bravo") }),
              let code = views.first(where: { $0.string.contains("value") }),
              let composer = views.first(where: { $0 is ComposerTextView }) as? ComposerTextView else {
            preconditionFailure("Missing selection samples: \(views.map(\.string))")
        }
        composer.insertPlainString("输入框 Charlie")
        func over(_ base: Color, _ tint: Color) -> NSColor {
            let base = NSColor(base).usingColorSpace(.sRGB)!
            let overlay = NSColor(tint).usingColorSpace(.sRGB)!
            func blend(_ channel: KeyPath<NSColor, CGFloat>) -> CGFloat {
                base[keyPath: channel] * (1 - overlay.alphaComponent) + overlay[keyPath: channel] * overlay.alphaComponent
            }
            return NSColor(srgbRed: blend(\.redComponent), green: blend(\.greenComponent), blue: blend(\.blueComponent), alpha: 1)
        }
        let canvas = SolidWindowPalette.windowBackground(scheme)
        let samples = [("reply", reply as NSTextView, over(canvas, DSColor.AI.assistantFill(scheme))),
                       ("user", user, over(DSColor.AI.userBase(scheme), DSColor.AI.userTint(.purple, scheme))),
                       ("code", code, NSColor(DSColor.AI.codeFill(scheme))), ("composer", composer, NSColor(canvas))]
        let linear = (0...255).map { value in
            let c = CGFloat(value) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        var pixel = [Int](repeating: 0, count: 4)
        func sample(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) -> (luminance: CGFloat, blueInk: Bool) {
            image.getPixel(&pixel, atX: x, y: y)
            let luma = 0.2126 * linear[pixel[0]] + 0.7152 * linear[pixel[1]] + 0.0722 * linear[pixel[2]]
            return (luma, pixel[2] - pixel[0] > 90)
        }
        for (label, view, base) in samples {
            checkSelectionColors(view, scheme: scheme)
            let priorColor = view.backgroundColor
            let priorDrawing = view.drawsBackground
            defer { view.backgroundColor = priorColor; view.drawsBackground = priorDrawing }
            view.drawsBackground = true
            view.backgroundColor = base
            window.makeFirstResponder(view)
            window.simulateKey = true
            view.layoutManager!.ensureLayout(for: view.textContainer!)
            func capture() -> NSBitmapImageRep {
                let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: bitmap)
                return bitmap.converting(to: .sRGB, renderingIntent: .relativeColorimetric)!
            }
            view.setSelectedRange(NSRange(location: 0, length: 0))
            let original = capture()
            view.setSelectedRange(NSRange(location: 0, length: view.textStorage!.length))
            let selected = capture()
            let menu = view === reply ? ChatSelectionMenu(textView: reply) : nil
            if let menu {
                menu.show()
                precondition(menu.panel.frame.width > 30 && !menu.panel.isVisible && !menu.panel.canBecomeKey)
                precondition(capture().tiffRepresentation == selected.tiffRepresentation)
            }
            window.simulateKey = false
            let inactive = capture()
            precondition(inactive.tiffRepresentation == selected.tiffRepresentation, "\(label) inactive selection changed")
            menu?.close(clearSelection: false)
            var fills: [CGFloat] = []
            var ink: CGFloat = dark ? 0 : 1
            var unchangedInk = 0
            var linkPixels = 0
            let background = sample(original, 0, 0).luminance
            for y in 0..<selected.pixelsHigh {
                for x in 0..<selected.pixelsWide {
                    let before = sample(original, x, y).luminance
                    let (after, blueInk) = sample(selected, x, y)
                    if blueInk && abs(before - after) < 0.025 { linkPixels += 1 }
                    if abs(before - background) < 0.01 && abs(after - before) > 0.02 { fills.append(after) }
                    if abs(before - background) > 0.4 && abs(before - after) < 0.04 { unchangedInk += 1 }
                    ink = dark ? max(ink, after) : min(ink, after)
                }
            }
            precondition(fills.count > 100 && unchangedInk > 20, "\(label) fill pixels=\(fills.count) ink=\(unchangedInk)")
            if view === reply { precondition(linkPixels > 10, "Selected link lost its blue ink") }
            let fill = fills.sorted()[fills.count / 2]
            let contrast = (max(fill, ink) + 0.05) / (min(fill, ink) + 0.05)
            print("\(scheme) \(label) luminance=\(fill) contrast=\(contrast)")
            precondition(dark ? (0.04...0.16).contains(fill) : (0.52...0.86).contains(fill))
            precondition(contrast >= 4.5 && (dark ? ink > fill : ink < fill))
            window.simulateKey = true
            view.setSelectedRange(NSRange(location: 0, length: 0))
            precondition(capture().tiffRepresentation == original.tiffRepresentation)
        }
        precondition(!window.isVisible && !NSApp.isActive)
    }

    private static func turnSelectionRegression(app: AppModel, scheme: ColorScheme) {
        let model = AgentModel(app: app)
        let replies = [
            ChatResponseGroup(id: "turn", items: [
                ChatItem(id: "progress", kind: .toolNarration, text: "Progress"),
                ChatItem(id: "first", kind: .assistant, text: "First **Alpha**\n\nMiddle"),
                ChatItem(id: "last", kind: .assistant, text: "Omega Last")
            ]),
            ChatResponseGroup(id: "other", items: [ChatItem(id: "single", kind: .assistant, text: "Other")])
        ]
        let layouts = ChatTranscriptBubbleLayout.resolve(replies)
        let popover = ChatBubblePopoverController()
        let host = NSHostingView(rootView: VStack {
            ForEach(replies.indices, id: \.self) { index in
                ResponseGroupView(group: replies[index], layout: layouts[index], model: model,
                                  bubblePopover: popover, brandColor: model.brandColor, canDelete: false,
                                  formStates: [], arrivalTransition: nil).equatable()
            }
        }.environment(\.colorScheme, scheme))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 600),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let texts = descendants(host).compactMap { $0 as? ChatSelectableTextView }
        guard let first = texts.first(where: { $0.string == "First Alpha" }),
              let last = texts.first(where: { $0.string == "Omega Last" }),
              let progress = texts.first(where: { $0.string == "Progress" }),
              let other = texts.first(where: { $0.string == "Other" }),
              let group = first.selectionGroup else { preconditionFailure("Missing offscreen reply text") }
        precondition(last.selectionGroup === group && other.selectionGroup !== group && progress.selectionGroup !== group)
        precondition(first.contextActions?.copyFullTurn != nil && last.contextActions?.copyFullTurn != nil)
        precondition(other.contextActions?.copyFullTurn == nil && progress.contextActions?.copyFullTurn == nil)
        precondition(ChatShareTurnText.merged(from: replies[0].content) == "First **Alpha**\n\nMiddle\n\nOmega Last")
        let start = selectionPoint(first, 6), end = selectionPoint(last, 5)
        group.beginSelection(in: first, at: start)
        group.extend(to: end)
        precondition(first.selectedContent == "Alpha\nMiddle\nOmega")
        for view in group.orderedViews {
            checkSelectionColors(view, scheme: scheme)
            let index = view.selectedRange().location
            let ink = view.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: index, effectiveRange: nil)
            precondition(ink == nil, "Cross-block selection must preserve Markdown colors")
        }
        group.beginSelection(in: last, at: end)
        group.extend(to: start)
        precondition(last.selectedContent == "Alpha\nMiddle\nOmega")
        group.selectAll()
        precondition(first.selectedContent == "First Alpha\nMiddle\nOmega Last")
        precondition(other.selectedContent.isEmpty && progress.selectedContent.isEmpty)
        // Reuse of a pooled block in another turn must detach it from the old selection.
        last.selectionGroup = other.selectionGroup
        other.selectionGroup?.register(last)
        group.clear()
        precondition(last.localSelectedContent == "Omega Last" && first.selectedContent.isEmpty)
        precondition(first.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: 6, effectiveRange: nil) == nil)
        checkSourceBadgeSelection(first, scheme: scheme)
        selectionPixels(scheme: scheme)
        precondition(!window.isVisible)
        print("Turn selection passed: partial drags in both directions, select all, copy scopes and view reuse")
    }

    static func continuousSelectionPreview() async throws {
        let window = NSWindow(contentRect: NSRect(x: 140, y: 140, width: 680, height: 620),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Asky Continuous Selection"
        var quoted = ""
        let wrapped = String(repeating: "自动换行文字 ", count: 16).trimmingCharacters(in: .whitespaces)
        let fixture = """
        开始段落 Alpha

        - 第一项 Apple
        - 第二项 Banana \(wrapped)
          - 嵌套项 Cherry
        - 第三项 Date

        1. 有序一 Echo
        2. 有序二 Foxtrot

        结束段落 Omega 和 $x^2$。
        """
        window.contentView = NSHostingView(rootView: ChatMarkdownView(text: fixture)
            .environment(\.chatQuoteAction, { quoted = $0 }).padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(500))
        func descendants(_ node: NSView) -> [NSView] { [node] + node.subviews.flatMap(descendants) }
        let texts = descendants(window.contentView!).compactMap { $0 as? ChatSelectableTextView }
        for text in texts {
            precondition(abs(text.bounds.width - text.textContainer!.containerSize.width) < 1,
                         "Width probes must not alter the rendered text container")
        }
        let first = texts.first { $0.string.contains("开始段落") }!
        let last = texts.first { $0.string.contains("结束段落") }!
        precondition(texts.first { $0.string.contains("第二项") }!.bounds.height > first.bounds.height * 2)
        let group = first.selectionGroup!
        precondition(texts.allSatisfy { $0.selectionGroup === group })
        func event(_ type: NSEvent.EventType, _ point: NSPoint, in target: NSWindow) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
        }
        func drag(_ from: ChatSelectableTextView, _ start: Int, _ to: ChatSelectableTextView, _ end: Int) {
            let destination = selectionPoint(to, end)
            NSApplication.shared.postEvent(event(.leftMouseDragged, destination, in: window), atStart: false)
            NSApplication.shared.postEvent(event(.leftMouseUp, destination, in: window), atStart: false)
            from.mouseDown(with: event(.leftMouseDown, selectionPoint(from, start), in: window))
        }
        drag(first, 5, last, 10)
        let expected = "Alpha\n•\t第一项 Apple\n•\t第二项 Banana \(wrapped)\n◦\t嵌套项 Cherry\n•\t第三项 Date\n1.\t有序一 Echo\n2.\t有序二 Foxtrot\n结束段落 Omega"
        precondition(group.selectedText == expected, "Forward drag mismatch: \(group.selectedText.debugDescription)")
        drag(last, 10, first, 5)
        precondition(group.selectedText == expected, "Reverse drag must preserve reading order")
        try await Task.sleep(for: .milliseconds(250))
        let menu = window.childWindows!.first { $0 is SurfacePanel && $0.isVisible }!
        if #available(macOS 26.0, *), let glass = menu.contentView as? NSGlassEffectView {
            precondition(abs(glass.cornerRadius - menu.frame.height / 2) < 0.01, "Menu must be a true capsule")
        }
        let capture = Process()
        capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), "build/continuous-selection.png"]
        try capture.run(); capture.waitUntilExit()
        precondition(capture.terminationStatus == 0)
        let actionPoint = NSPoint(x: menu.frame.width * 0.72, y: menu.frame.height / 2)
        NSApplication.shared.sendEvent(event(.leftMouseDown, actionPoint, in: menu))
        try await Task.sleep(for: .milliseconds(140))
        if #available(macOS 26.0, *), let glass = menu.contentView as? NSGlassEffectView {
            precondition(abs(glass.cornerRadius - menu.frame.height / 2) < 0.01, "Pressed glass must stay capsule-shaped")
        }
        NSApplication.shared.sendEvent(event(.leftMouseUp, actionPoint, in: menu))
        try await Task.sleep(for: .milliseconds(300))
        precondition(quoted == expected, "Add to Chat must receive the complete continuous selection")
        first.selectAll(nil)
        precondition(group.selectedText.contains("x^2"), "Select All must include inline formula source")
        precondition(group.orderedViews.allSatisfy { $0.selectedRange().length == ($0.string as NSString).length })
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApplication.shared.sendEvent(event(type, NSPoint(x: 650, y: 20), in: window))
        }
        precondition(group.selectedText.isEmpty, "Blank click must clear every paragraph, including list markers")
        let apple = texts.first { $0.string.contains("第一项") }!
        let foxtrot = texts.first { $0.string.contains("有序二") }!
        drag(apple, 4, foxtrot, 7)
        precondition(group.selectedText.hasPrefix("Apple\n•\t第二项"))
        precondition(group.selectedText.hasSuffix("2.\t有序二 Fox"))
        group.clear()
        print("Continuous selection passed: forward/reverse native drags, nested and numbered lists, partial endpoints, quote payload, select-all, blank cancellation and capsule radius")
    }

    /// Exercise native cursor routing with a button overlapping NSTextView and a non-key menu.
    static func actionCursorPreview() async throws {
        let originalPointer = NSEvent.mouseLocation
        func movePointer(_ point: NSPoint) {
            let screenHeight = NSScreen.screens[0].frame.maxY
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                mouseCursorPosition: CGPoint(x: point.x, y: screenHeight - point.y), mouseButton: .left)?
                .post(tap: .cghidEventTap)
        }
        func descendants(_ node: NSView) -> [NSView] { [node] + node.subviews.flatMap(descendants) }
        let window = NSWindow(contentRect: NSRect(x: 160, y: 200, width: 600, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .floating
        var quotes = 0
        var clicks = 0
        window.contentView = NSHostingView(rootView:
            ChatInlineText(markdown: String(repeating: "可选择的正文 Alpha Beta Gamma ", count: 8), literal: true)
                .environment(\.chatQuoteAction, { _ in quotes += 1 })
                .overlay {
                    Button { clicks += 1 } label: {
                        Image(systemName: "arrow.down").frame(width: 32, height: 32)
                    }
                    .buttonStyle(.pressless)
                    .glassHoverFeedback(in: Circle())
                }
                .frame(width: 560, height: 260).clipped().padding(20))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { window.orderOut(nil); movePointer(originalPointer) }
        try await Task.sleep(for: .milliseconds(600))
        let text = descendants(window.contentView!).compactMap { $0 as? ChatSelectableTextView }.first!
        let textPoint = window.convertPoint(toScreen: text.convert(NSPoint(x: 30, y: 10), to: nil))
        let buttonPoint = window.convertPoint(toScreen: NSPoint(x: 300, y: 150))
        movePointer(window.convertPoint(toScreen: NSPoint(x: 5, y: 5)))
        try await Task.sleep(for: .milliseconds(200))
        precondition(text.visibleRect.contains(NSPoint(x: 30, y: 10)), "Cursor probe must target visible text")
        for _ in 0..<3 {
            movePointer(textPoint)
            try await Task.sleep(for: .milliseconds(150))
            precondition(NSCursor.current == .iBeam, "Selectable body must retain the I-beam")
            movePointer(buttonPoint)
            try await Task.sleep(for: .milliseconds(150))
            precondition(NSCursor.current == .arrow, "An action overlapping body text must show the arrow")
        }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: 300, y: 150), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
            NSApp.sendEvent(event)
        }
        precondition(clicks == 1, "Cursor ownership must preserve button clicks")
        movePointer(textPoint)
        try await Task.sleep(for: .milliseconds(150))
        precondition(NSCursor.current == .iBeam)
        window.makeFirstResponder(text)
        text.setSelectedRange(NSRange(location: 0, length: 12))
        text.showSelectionMenu()
        try await Task.sleep(for: .milliseconds(200))
        let menu = window.childWindows!.first { $0 is SurfacePanel && $0.isVisible }!
        precondition(!menu.isKeyWindow)
        for fraction in [0.20, 0.70] {
            movePointer(menu.convertPoint(toScreen: NSPoint(x: menu.frame.width * fraction, y: menu.frame.height / 2)))
            try await Task.sleep(for: .milliseconds(150))
            precondition(NSCursor.current == .arrow, "Both floating selection actions must show the arrow")
        }
        movePointer(textPoint)
        try await Task.sleep(for: .milliseconds(150))
        precondition(NSCursor.current == .iBeam, "Leaving the action must restore the body cursor")
        precondition(quotes == 0 && text.selectedRange().length == 12, "Hover must preserve selection without invoking actions")
        menu.orderOut(nil)
        window.contentView = NSHostingView(rootView: ChatMarkdownView(
            text: "这是可选择的正文 [1](https://example.com/kimi) [2](https://example.com/docs)")
            .padding(24).frame(width: 600, height: 300, alignment: .topLeading))
        try await Task.sleep(for: .milliseconds(400))
        let sourceText = descendants(window.contentView!).compactMap { $0 as? ChatSourceTextView }.first!
        var sourceIndex = 0
        sourceText.textStorage!.enumerateAttribute(.chatSources,
            in: NSRange(location: 0, length: sourceText.textStorage!.length)) { value, range, _ in
            if value != nil { sourceIndex = range.location }
        }
        let anchor = sourceText.sourceAnchor(at: sourceIndex)!
        let bodyPoint = window.convertPoint(toScreen: sourceText.convert(NSPoint(x: 8, y: 8), to: nil))
        for _ in 0..<3 {
            movePointer(bodyPoint)
            try await Task.sleep(for: .milliseconds(150))
            precondition(NSCursor.current == .iBeam, "Body beside source tag retains text cursor")
            movePointer(NSPoint(x: anchor.midX, y: anchor.midY))
            try await Task.sleep(for: .milliseconds(150))
            precondition(NSCursor.current == .arrow, "Source tag must show arrow through native event dispatch")
        }
        try await Task.sleep(for: .milliseconds(350))
        precondition(sourceText.preview?.isShown != true, "Hovering a source tag must not open its card")
        precondition(sourceText.textView(sourceText, clickedOnLink: URL(string: "https://example.com/kimi")!, at: sourceIndex))
        let card = sourceText.preview!.panel
        precondition(card.isVisible && card.frame.width == 300, "Clicking multi-source tag opens compact card")
        movePointer(card.convertPoint(toScreen: NSPoint(x: 24, y: card.frame.height / 2)))
        try await Task.sleep(for: .milliseconds(150))
        precondition(NSCursor.current == .arrow, "Source card row must retain the action cursor")
        movePointer(bodyPoint)
        try await Task.sleep(for: .milliseconds(150))
        precondition(NSCursor.current == .iBeam, "Leaving source card restores text cursor")
        sourceText.preview?.close()
        print("Action cursor passed: overlays, selection actions, source tags/cards and return to text")
    }

    /// Check synchronous cursor updates, not only the settled cursor after a run-loop delay.
    static func headerCursorPreview() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-header-cursor-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Header cursor")
        try store.append(conversationID: cid, role: "user", text: "顶部光标回归")
        try store.append(conversationID: cid, role: "assistant",
            text: String(repeating: "这段正文需要滚动到顶部拖动区域下方，鼠标移动时仍应保持箭头。\n\n", count: 30))
        let model = AgentModel(app: app)
        await model.open(cid)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApp.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        try await Task.sleep(for: .milliseconds(600))
        let content = window.contentView!
        let scroll = descendants(content).compactMap { $0 as? NSScrollView }.first {
            ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 300
        }!
        scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY + 180))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(250))
        content.layoutSubtreeIfNeeded()
        let headerRect = NSRect(x: 90, y: window.frame.height - 60, width: 300, height: 48)
        let texts = descendants(content).compactMap { $0 as? ChatSelectableTextView }
        guard let text = texts.first(where: { $0.convert($0.visibleRect, to: nil).intersects(headerRect) }) else {
            preconditionFailure("Fixture must have selectable text underneath the real chat header")
        }
        let overlap = text.convert(text.visibleRect, to: nil).intersection(headerRect)
        for step in 0..<120 {
            let point = NSPoint(x: overlap.minX + overlap.width * (CGFloat(step % 20) + 0.5) / 20,
                                y: overlap.midY)
            let cursorEvent = NSEvent.enterExitEvent(with: .cursorUpdate, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: step, trackingNumber: 0, userData: nil)!
            let moveEvent = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: step, clickCount: 0, pressure: 0)!
            NSCursor.arrow.set()
            text.cursorUpdate(with: cursorEvent)
            precondition(NSCursor.current == .arrow, "Covered text must never transiently set the I-beam in cursorUpdate")
            text.mouseMoved(with: moveEvent)
            precondition(NSCursor.current == .arrow, "Covered text must never transiently set the I-beam in mouseMoved")
        }
        let bodyRect = NSRect(x: 90, y: 200, width: 300, height: window.frame.height - 280)
        let body = texts.first { $0.convert($0.visibleRect, to: nil).intersects(bodyRect) }!
        let bodyOverlap = body.convert(body.visibleRect, to: nil).intersection(bodyRect)
        let bodyEvent = NSEvent.enterExitEvent(with: .cursorUpdate,
            location: NSPoint(x: bodyOverlap.midX, y: bodyOverlap.midY), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
        body.cursorUpdate(with: bodyEvent)
        precondition(NSCursor.current == .iBeam, "Uncovered body must retain its native text cursor")
        print("Header cursor passed: 120 synchronous cursor/move pairs over real scrolled chat text, return to body")
    }

    static func headerDragRegression() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-header-drag-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Header drag")
        try store.append(conversationID: cid, role: "user", text: "顶部拖动测试")
        try store.append(conversationID: cid, role: "assistant",
            text: String(repeating: "顶部拖动区域下方的对话正文，用于验证点击顶部区域时命中拖动视图而不是滚动内容。\n\n", count: 20))
        let model = AgentModel(app: app)
        await model.open(cid)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApp.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(600))
        let content = window.contentView!
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        if let scroll = descendants(content).compactMap({ $0 as? NSScrollView }).first(where: {
            ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 200
        }) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY + 160))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(200))
        }
        content.layoutSubtreeIfNeeded()
        for x in [120.0, Double(content.bounds.midX), Double(content.bounds.width - 140)] {
            let point = NSPoint(x: x, y: content.bounds.height - 28)
            let hit = content.hitTest(point)
            precondition(hit.map { String(describing: type(of: $0)).contains("DragView") } == true,
                         "Header point \(point) must hit WindowDragArea.DragView in non-empty conversation, got: \(String(describing: hit))")
        }
        let buttons = descendants(content).compactMap { $0 as? NSButton }.filter {
            !$0.isHiddenOrHasHiddenAncestor && $0.convert($0.bounds, to: nil).minY > content.bounds.height - 64
        }
        precondition(buttons.count >= 2, "Header toolbar buttons must remain mounted")
        for button in buttons {
            let rect = button.convert(button.bounds, to: nil)
            let hit = content.hitTest(NSPoint(x: rect.midX, y: rect.midY))
            precondition(hit === button || hit?.isDescendant(of: button) == true,
                         "Header toolbar button must remain clickable above DragView, got: \(String(describing: hit))")
        }
        let bodyPoint = NSPoint(x: content.bounds.midX, y: content.bounds.midY)
        let bodyHit = content.hitTest(bodyPoint)
        precondition(bodyHit.map { !String(describing: type(of: $0)).contains("DragView") } == true,
                     "Body transcript text below header must not be covered by DragView, got: \(String(describing: bodyHit))")
        // Verify blank transcript background in a short non-empty conversation is also draggable.
        let shortRoot = FileManager.default.temporaryDirectory.appending(path: "Asky-header-drag-short-\(UUID())")
        defer { try? FileManager.default.removeItem(at: shortRoot) }
        let shortApp = try AppModel(root: shortRoot)
        let shortStore = ConversationStore(shortApp.store)
        let shortCID = try shortStore.create(title: "Short drag")
        try shortStore.append(conversationID: shortCID, role: "user", text: "短消息")
        let shortModel = AgentModel(app: shortApp)
        await shortModel.open(shortCID)
        let shortController = AgentWindowController(model: shortModel, presentation: WindowPresentation())
        shortController.show()
        let shortWindow = NSApp.windows.last { $0.title == "Asky AI" && $0 !== window }!
        defer { shortWindow.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(400))
        let shortContent = shortWindow.contentView!
        shortContent.layoutSubtreeIfNeeded()
        let shortBlankPoint = NSPoint(x: shortContent.bounds.midX, y: shortContent.bounds.midY)
        let shortBlankHit = shortContent.hitTest(shortBlankPoint)
        precondition(shortBlankHit.map { String(describing: type(of: $0)).contains("DragView") } == true,
                     "Blank transcript background in non-empty conversation must hit WindowDragArea.DragView, got: \(String(describing: shortBlankHit))")
        // Also verify empty conversation header dragging.
        let emptyRoot = FileManager.default.temporaryDirectory.appending(path: "Asky-header-drag-empty-\(UUID())")
        defer { try? FileManager.default.removeItem(at: emptyRoot) }
        let emptyApp = try AppModel(root: emptyRoot)
        let emptyModel = AgentModel(app: emptyApp)
        let emptyController = AgentWindowController(model: emptyModel, presentation: WindowPresentation())
        emptyController.show()
        let emptyWindow = NSApp.windows.last { $0.title == "Asky AI" && $0 !== window && $0 !== shortWindow }!
        defer { emptyWindow.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(350))
        let emptyContent = emptyWindow.contentView!
        emptyContent.layoutSubtreeIfNeeded()
        let emptyTopCenter = NSPoint(x: emptyContent.bounds.midX, y: emptyContent.bounds.height - 28)
        let emptyHit = emptyContent.hitTest(emptyTopCenter)
        precondition(emptyHit.map { String(describing: type(of: $0)).contains("DragView") } == true,
                     "Header top-center must hit WindowDragArea.DragView in empty conversation, got: \(String(describing: emptyHit))")
        print("Header drag passed: non-empty scrolled header, toolbar buttons, body transcript, blank transcript area, and empty conversation header")
    }

    static func windowPresentationRegression() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-window-presentation-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let application = NSApplication.shared
        let originalAppearance = application.appearance
        defer { application.appearance = originalAppearance }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            application.appearance = NSAppearance(named: appearance)
            let presentation = WindowPresentation()
            let controller = AgentWindowController(model: AgentModel(app: app), presentation: presentation)
            application.deactivate()
            try await Task.sleep(for: .milliseconds(150))
            precondition(!application.isActive, "Exercise opening from an inactive accessory app")
            controller.show()
            let window = application.windows.first { $0.title == "Asky AI" }!
            window.title = "Chat presentation \(appearance.rawValue)"
            precondition(!window.isVisible || window.alphaValue == 0,
                "Chat must stay visually hidden until activation, without a dim first frame")
            let observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification,
                object: window, queue: .main) { _ in
                MainActor.assumeIsolated {
                    precondition(application.isActive, "Chat must become key in the active app")
                    precondition(!window.isVisible || window.alphaValue == 0,
                        "Chat must acquire key appearance before revealing its glass")
                }
            }
            defer { NotificationCenter.default.removeObserver(observer); window.close() }
            for _ in 0..<50 {
                if window.isVisible && window.isKeyWindow { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            precondition(window.isVisible && window.isKeyWindow && application.isActive)
            precondition(window.alphaValue == 1, "Activation must reveal the prepared surface")
            precondition(window.animationBehavior == .none && window.level == .normal)
            precondition(window.contentView!.bounds.size == window.frame.size)
            window.close()
            controller.show()
            precondition(window.isVisible && window.isKeyWindow, "Reopening in the active app must be immediate")
            controller.show()
            precondition(window.isVisible && window.isKeyWindow, "Repeated show must retain focus")
            window.close()

            // Hold activation pending deterministically; a real activation can
            // complete synchronously on subsequent shows in the same process.
            application.setActivationPolicy(.prohibited)
            application.deactivate()
            try await Task.sleep(for: .milliseconds(150))
            controller.show()
            presentation.yieldToAuthentication()
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: application)
            precondition(!window.isVisible, "Cancelled activation must not reveal chat over authentication")
            precondition(window.alphaValue == 1, "Cancellation must restore the original alpha")
            controller.show()
            window.close()
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: application)
            precondition(!window.isVisible, "Closing a pending window must cancel its presentation")
            precondition(window.alphaValue == 1)
            application.setActivationPolicy(.accessory)
        }
        print("Chat presentation passed: inactive first show, key before visibility, light/dark, reopen, repeated show, authentication and close cancellation")
    }

    static func firstOpenStabilityRegression() async throws {
        func buildStore(at root: URL, longLastReply: Bool, richMarkdown: Bool) throws -> AppModel {
            let app = try AppModel(root: root)
            let store = ConversationStore(app.store)
            let cid = try store.create(title: "First open stability")
            for i in 1...22 {
                try store.append(conversationID: cid, role: "user", text: "第 \(i) 个问题：请帮我总结一下今天的工作重点和下一步安排。")
                if richMarkdown {
                    try store.append(conversationID: cid, role: "assistant", text: """
                    这是第 \(i) 条回复，包含多行内容、表格、公式与代码块：

                    - 第一项：完成核心功能开发与自测
                    - 第二项：整理回归测试与性能基线
                    - 第三项：准备发布说明和安装包

                    | 模块 | 状态 | 备注 |
                    | --- | --- | --- |
                    | 启动器 | 完成 | 延迟 12ms |
                    | 对话流 | 验证中 | 含 `code_snippet_\(i)()` |

                    ```swift
                    func step_\(i)(_ x: Int) -> Int {
                        return x * \(i) + 1
                    }
                    ```

                    $$\\int_0^1 x^2 dx = \\frac{1}{3}$$
                    """)
                } else {
                    try store.append(conversationID: cid, role: "assistant", text: """
                    这是第 \(i) 条回复，包含多行内容与列表：

                    - 第一项：完成核心功能开发与自测
                    - 第二项：整理回归测试与性能基线
                    - 第三项：准备发布说明和安装包

                    `code_snippet_\(i)()` 已经验证通过。
                    """)
                }
            }
            if longLastReply {
                try store.append(conversationID: cid, role: "user", text: "请给出一份完整的架构梳理和迁移清单。")
                let longAnswer = (1...16).map { idx in
                    """
                    ### 第 \(idx) 部分：状态与滚动稳定性

                    这里详细描述了第 \(idx) 个阶段的设计原则、边界条件与回归测试覆盖范围，确保打开窗口时不会出现跳动。

                    | 检查项 | 预期 |
                    | --- | --- |
                    | 阶段 \(idx) | 首帧即对齐 |
                    """
                }.joined(separator: "\n\n")
                try store.append(conversationID: cid, role: "assistant", text: longAnswer)
            } else {
                try store.append(conversationID: cid, role: "user", text: "最后一条短问题？")
                try store.append(conversationID: cid, role: "assistant", text: "这是一条简短的最终回复，用于验证首次打开时底部对齐。")
            }
            return app
        }

        let application = NSApplication.shared

        func assertStableFirstOpen(label: String, app: AppModel, activeBeforeShow: Bool, expectsReplyTop: Bool) async throws -> [String] {
            let presentation = WindowPresentation()
            let controller = AgentWindowController(model: AgentModel(app: app), presentation: presentation)
            if activeBeforeShow {
                application.activate(ignoringOtherApps: true)
                for _ in 0..<50 where !application.isActive {
                    try await Task.sleep(for: .milliseconds(10))
                }
            } else {
                application.deactivate()
                try await Task.sleep(for: .milliseconds(150))
            }
            controller.show()
            let window = application.windows.first { $0.title == "Asky AI" }!
            window.title = "First open \(label) \(activeBeforeShow ? "active" : "inactive")"
            defer { window.close() }

            if !activeBeforeShow {
                for _ in 0..<80 {
                    if window.isVisible && window.isKeyWindow && window.alphaValue == 1 { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
            }
            precondition(window.isVisible && window.isKeyWindow && window.alphaValue == 1, "Window must become visible and key")

            func findTranscriptScroll(_ view: NSView) -> NSScrollView? {
                if let s = view as? NSScrollView, s.contentSize.height > 200 { return s }
                for sub in view.subviews {
                    if let found = findTranscriptScroll(sub) { return found }
                }
                return nil
            }

            func findLastReplyMarker(_ view: NSView, id: String) -> NSView? {
                if view.identifier?.rawValue == "transcript-reply-" + id { return view }
                for sub in view.subviews {
                    if let found = findLastReplyMarker(sub, id: id) { return found }
                }
                return nil
            }

            let scroll = findTranscriptScroll(window.contentView!)
            let lastAssistantID = controller.model.items.last(where: { $0.kind == .assistant })?.id ?? ""

            func sample() -> (scrollY: CGFloat, bottomY: CGFloat, docH: CGFloat, markerScreenY: CGFloat?, replyClipMinY: CGFloat?) {
                let sy = scroll?.contentView.bounds.minY ?? -1
                let dh = scroll?.documentView?.bounds.height ?? -1
                let vh = scroll?.contentView.bounds.height ?? 0
                let by = max(0, dh - vh)
                let marker = findLastReplyMarker(window.contentView!, id: lastAssistantID)
                let my = marker.map { window.contentView!.convert($0.bounds, from: $0).minY }
                let rc = marker.flatMap { m in scroll.map { $0.contentView.convert(m.bounds, from: m).minY - $0.contentView.bounds.minY } }
                return (sy, by, dh, my, rc)
            }

            let first = sample()
            var maxMarkerDrift: CGFloat = 0
            var minMarkerY = first.markerScreenY ?? .greatestFiniteMagnitude
            var maxMarkerY = first.markerScreenY ?? -.greatestFiniteMagnitude
            let baselineY = first.markerScreenY
            var changes: [String] = [String(format: "t=0 sy=%.1f by=%.1f dh=%.1f my=%@ rc=%@", first.scrollY, first.bottomY, first.docH, first.markerScreenY.map { String(format: "%.1f", $0) } ?? "nil", first.replyClipMinY.map { String(format: "%.1f", $0) } ?? "nil")]
            var prev = first

            for frame in 1...40 {
                try await Task.sleep(for: .milliseconds(16))
                let s = sample()
                if let my = s.markerScreenY, let base = baselineY {
                    maxMarkerDrift = max(maxMarkerDrift, abs(my - base))
                    minMarkerY = min(minMarkerY, my)
                    maxMarkerY = max(maxMarkerY, my)
                }
                if abs(s.scrollY - prev.scrollY) > 0.5 || abs(s.docH - prev.docH) > 0.5 || abs((s.markerScreenY ?? -999) - (prev.markerScreenY ?? -999)) > 0.5 {
                    changes.append(String(format: "t=%d sy=%.1f by=%.1f dh=%.1f my=%@ rc=%@", frame * 16, s.scrollY, s.bottomY, s.docH, s.markerScreenY.map { String(format: "%.1f", $0) } ?? "nil", s.replyClipMinY.map { String(format: "%.1f", $0) } ?? "nil"))
                    prev = s
                }
            }
            print("FIRST-OPEN [\(label) active=\(activeBeforeShow)]: drift=\(String(format: "%.1f", maxMarkerDrift)) changes=\(changes.joined(separator: " | "))")
            var failures: [String] = []
            if baselineY == nil {
                failures.append("Last reply marker must already be mounted on first visible frame (\(label), active=\(activeBeforeShow))")
            }
            if expectsReplyTop {
                let expectedTopInset = AgentLayout.headerHeight + 12 + AgentLayout.messageVerticalInset
                let firstTopGap = abs((first.replyClipMinY ?? -999) - expectedTopInset)
                if firstTopGap > 2 {
                    failures.append("First visible frame for long reply must already align to reply top (\(label), active=\(activeBeforeShow), gap=\(firstTopGap))")
                }
            } else {
                let gapAtReveal = abs(first.scrollY - first.bottomY)
                if gapAtReveal > 2 {
                    failures.append("First visible frame must already be aligned to bottom (\(label), active=\(activeBeforeShow), gap=\(gapAtReveal))")
                }
            }
            if maxMarkerDrift > 2 {
                failures.append("Visible reply must not jitter after first reveal (\(label), active=\(activeBeforeShow), drift=\(maxMarkerDrift))")
            }
            return failures
        }

        let shortRoot = FileManager.default.temporaryDirectory.appending(path: "Asky-first-open-short-\(UUID())")
        let longRoot = FileManager.default.temporaryDirectory.appending(path: "Asky-first-open-long-\(UUID())")
        defer {
            try? FileManager.default.removeItem(at: shortRoot)
            try? FileManager.default.removeItem(at: longRoot)
        }
        let shortRich = try buildStore(at: shortRoot, longLastReply: false, richMarkdown: true)
        let longRich = try buildStore(at: longRoot, longLastReply: true, richMarkdown: true)
        var allFailures: [String] = []
        allFailures += try await assertStableFirstOpen(label: "short-rich", app: shortRich, activeBeforeShow: false, expectsReplyTop: false)
        allFailures += try await assertStableFirstOpen(label: "short-rich", app: shortRich, activeBeforeShow: true, expectsReplyTop: false)
        allFailures += try await assertStableFirstOpen(label: "long-rich", app: longRich, activeBeforeShow: false, expectsReplyTop: true)
        allFailures += try await assertStableFirstOpen(label: "long-rich", app: longRich, activeBeforeShow: true, expectsReplyTop: true)
        precondition(allFailures.isEmpty, allFailures.joined(separator: "\n"))
        print("First open stability passed: short-rich and long-rich (inactive and active) aligned with 0 drift")
    }

    private static func replyNotificationRegression() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "private prompt")
        let model = AgentModel(app: app)
        await model.open(cid)
        var notified: [String] = []
        model.onReplyCompleted = { notified.append($0) }
        func finish(_ state: AgentTaskState, text: String = "private reply") {
            let task = UUID().uuidString
            model.beginResponse(taskID: task)
            model.handle(.textDelta(taskID: task, "partial"), conversationID: cid)
            model.handle(.message(taskID: task, text), conversationID: cid)
            model.handle(.taskState(taskID: task, state), conversationID: cid)
            model.finishTask(conversationID: cid)
        }

        precondition(app.settings.agentReplyNotifications != true)
        finish(.completed)
        precondition(notified.isEmpty)
        app.settings.agentReplyNotifications = true
        precondition(SettingsSearchIndex.search("notification", app: app).contains { $0.id == "agent-reply-notifications" })
        for state in [AgentTaskState.cancelled, .failed, .pendingVerification, .awaitingInput, .awaitingConfirmation] {
            finish(state)
        }
        finish(.completed, text: "")
        precondition(notified.isEmpty)
        finish(.completed, text: "private reply<asky-split/>second bubble")
        let replyID = model.items[model.items.count - 2].id
        precondition(notified == [replyID])
        precondition(store.message(replyID)?.text == "private reply")

        // Exercise the real request builder without posting anything to Notification Center.
        let focused = AgentReplyNotifications(shouldNotify: { false }, openReply: model.revealNotifiedReply)
        precondition(focused.requestIfNeeded(replyID: replyID, permission: .authorized) == nil)
        let alerts = AgentReplyNotifications(shouldNotify: { true }, openReply: model.revealNotifiedReply)
        for permission in [PermissionState.denied, .notDetermined, .restricted] {
            precondition(alerts.requestIfNeeded(replyID: replyID, permission: permission) == nil)
        }
        let request = alerts.requestIfNeeded(replyID: replyID, permission: .authorized)!
        precondition(request.content.title == "Asky" && request.content.body == NSLocalizedString("AI 已完成回复", comment: ""))
        precondition(request.content.userInfo.isEmpty && request.content.sound == nil && request.trigger == nil)
        precondition(AgentReplyNotifications.replyID(for: "asky.reminder") == nil)
        precondition(AgentReplyNotifications.replyID(for: request.identifier) == replyID)

        let other = try store.create(title: "other")
        for _ in 0...AgentModel.firstPage {
            _ = try store.append(conversationID: other, role: "assistant", text: "newer")
        }
        await model.open(other)
        model.draft = "unsent"
        model.beginResponse(taskID: "active")
        model.revealNotifiedReply(replyID)
        precondition(model.taskID == "active" && model.conversationID == other && model.replyNavigation == nil)
        model.handle(.taskState(taskID: "active", .cancelled), conversationID: other)
        model.finishTask(conversationID: other)
        model.revealNotifiedReply("deleted")
        precondition(model.replyNavigation == nil && model.conversationID == other)
        model.revealNotifiedReply(replyID)
        precondition(model.replyNavigation?.messageID == replyID && model.items.contains { $0.id == replyID })
        precondition(model.draft == "unsent")

        // Queue two prompts before the first turn has a chance to run, using only a local fake transport.
        let storage = AgentSessionStorage(root: root.appending(path: "runtime"))
        let host = AgentHost(launcher: {
            NativeRuntime(storage: storage, client: NativeModelClient(transport: { _, _ in
                NativeCompletion(text: "finished")
            }))
        }, configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "mock") },
        toolsProvider: { [] }, toolHandler: { _ in preconditionFailure("Unexpected tool") })
        app.modelConfiguration = ModelConfiguration(baseURL: URL(string: "https://example.test/v1")!,
                                                    modelName: "mock", credentialRef: "mock")
        app.replaceAgentForTesting(host)
        for _ in 0..<100 where model.isCleaningHistory { try await Task.sleep(for: .milliseconds(10)) }
        notified.removeAll()
        model.submitPrompt("first")
        model.submitPrompt("second")
        model.submitPrompt("third")
        model.submitPrompt("fourth")
        for _ in 0..<500 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        await host.shutdown()
        precondition(!model.isRunning && model.items.filter { $0.text == "finished" }.count == 4)
        precondition(notified == [model.items.last!.id])
        print("AI reply notification regression passed")
    }

    private static func turnIsolationRegression() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let store = ConversationStore(app.store)
        let host = AgentHost(
            launcher: { preconditionFailure("Cancelled recall must never start the runtime") },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test", model: "mock", apiKey: "mock") },
            toolsProvider: { [] }, toolHandler: { _ in preconditionFailure("Unexpected tool") })
        app.replaceAgentForTesting(host)
        app.modelConfiguration = ModelConfiguration(baseURL: URL(string: "https://example.test")!,
                                                    modelName: "mock", credentialRef: "mock")
        let model = AgentModel(app: app)
        let attachment = AttachmentRef(id: "draft", kind: .file, path: "/draft", mimeType: "text/plain",
                                       byteSize: 0, temporary: false)
        let quote = MessageQuote(sourceMessageID: "draft", text: "quote", kind: .selection)
        let pasted = MessagePastedText(id: "draft", text: "paste")
        let tag = MessageCapabilityTag(id: "draft", source: .askySettings, title: "settings")
        model.draft = "unfinished"
        model.attachments = [attachment]
        model.quotes = [quote]
        model.pastedTexts = [pasted]
        model.capabilityTags = [tag]
        model.submitPrompt("external prompt")
        let cid = model.conversationID!
        let sent = model.items.last!
        precondition(sent.text == "external prompt" && sent.kind == .user)
        precondition(sent.attachments.isEmpty && sent.quotes.isEmpty && sent.pastedTexts.isEmpty && sent.capabilityTags.isEmpty)
        precondition(model.draft == "unfinished" && model.attachments == [attachment] && model.quotes == [quote])
        precondition(model.pastedTexts == [pasted] && model.capabilityTags == [tag])
        // Stay on the main actor until reset has marked the pending turn as stopped.
        await model.startNewConversation()
        precondition(!model.isRunning && model.conversationID == nil && model.items.isEmpty)
        precondition(store.messages(conversationID: cid, limit: 10).map(\.role) == ["user", "notice"])

        for _ in 0..<100 where model.isCleaningHistory { try await Task.sleep(for: .milliseconds(10)) }
        await model.open(cid)
        let start = Date()
        model.beginResponse(taskID: "failed", now: start)
        model.handle(.error(taskID: "failed", "error"), conversationID: cid)
        model.submitPrompt("queued follow-up")
        model.handle(.taskState(taskID: "failed", .failed), conversationID: cid)
        model.finishTask(conversationID: cid, now: start.addingTimeInterval(7))
        precondition(model.items.last?.kind == .user && model.items.last?.text == "queued follow-up")
        precondition(model.items.last?.workSeconds == nil)
        precondition(model.items.last(where: { $0.responseID == "failed" })?.workSeconds == 7)
        model.stopAll()
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }

        let player = AVPlayer()
        let coordinator = NativeVideoPreview.Coordinator()
        let first = root.appending(path: "one.mov")
        let second = root.appending(path: "two.mov")
        coordinator.load(first, into: player, autoPlay: false)
        let item = player.currentItem
        coordinator.load(first, into: player, autoPlay: false)
        precondition(item != nil && player.currentItem === item)
        coordinator.load(second, into: player, autoPlay: false)
        precondition(player.currentItem !== item && (player.currentItem?.asset as? AVURLAsset)?.url == second)
        player.replaceCurrentItem(with: nil)
        print("Turn isolation passed: external draft, early cancellation, follow-up timing and video replacement")
    }

    private static func shareSourceRegression() {
        let size = WindowMetrics.agentInitialSize
        let agent = AgentWindow(contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height),
                                styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        let launcher = LauncherPanel()
        for window in [agent as NSWindow, launcher] {
            let popover = ChatBubblePopoverController()
            let host = NSHostingView(rootView: Color.clear.modifier(
                ChatBubblePopoverPresentation(controller: popover, headerHeight: AgentLayout.headerHeight)
            ))
            host.sizingOptions = []
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && popover.transcriptAnchor.view?.window === window)
            window.contentView = nil
        }
        agent.center()
        let visible = agent.screen!.visibleFrame
        let preview = ChatShareWindowController()
        let long = String(repeating: "Long reply paragraph.\n\n", count: 45)
        for height in [680, 580, 750] as [CGFloat] where height <= visible.height - 16 {
            if height != 680 {
                agent.setFrame(NSRect(x: visible.minX, y: visible.maxY - height - 10,
                                      width: size.width, height: height), display: false)
            }
            preview.present(subject: .reply(long, fullTurn: nil), colorScheme: .light, from: agent)
            let frame = preview.window!.frame
            precondition(frame == agent.frame && frame.midX == agent.frame.midX && frame.midY == agent.frame.midY)
            precondition(frame.minY == agent.frame.minY && frame.maxY == agent.frame.maxY)
            preview.dismiss()
        }
        launcher.setFrame(NSRect(x: visible.minX, y: visible.minY, width: WindowMetrics.launcherWidth, height: 220),
                          display: false)
        preview.present(subject: .reply(long, fullTurn: nil), colorScheme: .light, from: launcher)
        precondition(preview.window!.frame.height == min(680, visible.height - 16))
        precondition(preview.window!.frame.minY == visible.minY)
        preview.dismiss()
        print("Share source passed: offscreen agent and launcher transcript hosts, edge alignment and height limits")
    }

    private static func shareRecoveryRegression() async throws {
        let service = NSSharingService(title: "Test", image: NSImage(size: NSSize(width: 1, height: 1)),
                                       alternateImage: nil, handler: { preconditionFailure("No UI expected") })
        var completions = 0
        var coordinator: SystemShareCoordinator? = SystemShareCoordinator(
            sourceWindow: nil, recoveryDelay: .milliseconds(10)
        ) { _, _ in completions += 1 }
        let wasReleased = { [weak coordinator] in coordinator == nil }
        coordinator?.sharingService(service, willShareItems: [])
        for _ in 0..<100 where completions == 0 { try await Task.sleep(for: .milliseconds(10)) }
        precondition(completions == 1, "A missing extension callback must resume dismissal")
        coordinator?.sharingService(service, didShareItems: [])
        coordinator?.cancel()
        precondition(completions == 1, "A late callback must not resume dismissal twice")
        coordinator = nil
        precondition(wasReleased())
        print("Share recovery passed: missing callback, late completion and release")
    }

    private static func previewAndPasteRegression(app: AppModel) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "doc.html")
        let sibling = directory.appending(path: "other.html")
        let link = directory.appending(path: "alias.html")
        try Data().write(to: file)
        try Data().write(to: sibling)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let rules = await HTMLPreviewPolicy.rules.value
        precondition(rules != nil)
        precondition(HTMLPreviewPolicy.allows(file, file: file))
        precondition(HTMLPreviewPolicy.allows(link, file: file))
        precondition(HTMLPreviewPolicy.allows(file.resolvingSymlinksInPath(), file: link))
        precondition(HTMLPreviewPolicy.allows(URL(string: file.absoluteString + "#section"), file: link))
        precondition(!HTMLPreviewPolicy.allows(sibling, file: link))
        precondition(!HTMLPreviewPolicy.allows(URL(string: sibling.absoluteString + "#section"), file: file))
        precondition(HTMLPreviewPolicy.allows(URL(string: "about:blank"), file: file))
        for raw in ["file:///tmp/other.html", "https://example.org", "about:config", "data:text/html,test"] {
            precondition(!HTMLPreviewPolicy.allows(URL(string: raw), file: file))
        }
        for raw in ["file:///tmp/test", "asky://color-picker", "ssh://host"] {
            precondition(!ChatSourceTextView.isDirectOpenableLink(URL(string: raw)!))
        }
        for ext in ["app", "TERMINAL", "command", "workflow", "scptd", "webloc", "mobileconfig", "txt"] {
            let fixture = file.appendingPathExtension(ext)
            try Data().write(to: fixture)
            defer { try? FileManager.default.removeItem(at: fixture) }
            precondition(AgentModel.requiresFinderReveal(fixture) == (ext != "txt"))
        }
        for id in ScreenshotCommand.allCases.map(\.rawValue) + ["notepad-create", "colorPicker"] {
            let link = AskyCommandLink(.command, id)
            precondition(link.url != nil && CommandLinkDispatcher.requiresConsent(link))
        }
        precondition(!CommandLinkDispatcher.requiresConsent(.init(.command, "files")))
        let log = String(repeating: "图", count: 800_000)
        let query = CompletionTextField.searchText("a\r\nb" + log)
        precondition(query.count == 2048 && query.hasPrefix("a b"))
        precondition(log.limitedPaste(maxBytes: 512 * 1024).utf8.count == 524_286)
        let model = AgentModel(app: app)
        precondition(model.collapsePastedTextIfNeeded(log))
        let chip = model.pastedTexts[0]
        precondition(chip.text.utf8.count == 2_097_150 && !chip.text.contains("�"))
        model.expandPastedTextToDraft(chip)
        precondition(model.pastedTexts.count == 1 && model.pendingTextInsertions.isEmpty)
        print("Offline preview, command consent and paste limits passed")
    }

    static func main() async throws {
        let application = NSApplication.shared
        let offscreen = CommandLine.arguments.contains("--offscreen")
        defer {
            if offscreen {
                precondition(!application.isActive && !application.windows.contains(where: \.isVisible))
                precondition(Keychain.systemOperationCount == 0)
            }
        }
        if offscreen && CommandLine.arguments.contains("--paging") {
            application.setActivationPolicy(.prohibited)
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let app = try AppModel(root: root)
            precondition(app.keychain.isIsolated)
            try await historySnapshotRegression(app: app)
            try await pagingRegression(app: app)
            try await historyRegression(app: app)
            try await formLifecycleRegression(app: app)
            print("PASS history isActive=\(application.isActive) Keychain=\(Keychain.systemOperationCount)")
            return
        }
        if offscreen && CommandLine.arguments.contains("--text-selection") {
            application.setActivationPolicy(.prohibited)
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let app = try AppModel(root: root)
            precondition(app.keychain.isIsolated)
            for scheme in [ColorScheme.light, .dark] {
                turnSelectionRegression(app: app, scheme: scheme)
            }
            precondition(!application.isActive && !application.windows.contains(where: \.isVisible))
            precondition(Keychain.systemOperationCount == 0)
            print("PASS selection isActive=\(application.isActive) Keychain.systemOperationCount=\(Keychain.systemOperationCount)")
            return
        }
        if CommandLine.arguments.contains("--app-menus-only") {
            application.setActivationPolicy(.prohibited)
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let app = try AppModel(root: root)
            let chat = AgentView(model: AgentModel(app: app))
            precondition(chat.headerMenuItems.map(\.id) == ["model", "persona", "memory", "clear-history"])
            precondition(!chat.headerMenuItems[3].disabled)
            app.activeConversationIDs.insert("active-menu-test")
            let header = chat.headerMenuItems
            precondition(header[3].disabled && header.prefix(3).allSatisfy { !$0.disabled })
            app.activeConversationIDs.remove("active-menu-test")
            let matches = LauncherAppMenuCatalog.filteredItems(query: "clear history", actions: .preview, windowItems: header)
            precondition(matches.count == 1 && matches.first?.disabled == true)
            let streaming = DSAIConversation(.window)
            streaming.replay("…", streaming: true)
            precondition(AgentView(model: streaming).headerMenuItems[3].disabled)
            precondition(!application.isActive && app.keychain.isIsolated && Keychain.systemOperationCount == 0)
            print("PASS AI application menu, isActive=false, Keychain.systemOperationCount=0")
            return
        }
        if CommandLine.arguments.contains("--protocol-tags") {
            application.setActivationPolicy(.prohibited)
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let app = try AppModel(root: root)
            try await reactionRegression(app: app, capture: false)
            try await protocolTagsRegression(app: app)
            precondition(!application.isActive && !application.windows.contains(where: \.isVisible))
            return
        }
        if CommandLine.arguments.contains("--card-templates") {
            application.setActivationPolicy(.prohibited)
            try await chatCardTemplateRegression()
            return
        }
        if CommandLine.arguments.contains("--streaming-markdown") {
            application.setActivationPolicy(.prohibited)
            try await streamingMarkdownRegression()
            precondition(!application.isActive && !application.windows.contains(where: \.isVisible))
            print("Streaming Markdown regression passed")
            return
        }
        application.setActivationPolicy(offscreen || CommandLine.arguments.contains("--composer-ime-wrap") ? .prohibited : .accessory)
        if offscreen || CommandLine.arguments.count == 1 {
            try await replyNotificationRegression()
            try await turnIsolationRegression()
            try await shareRecoveryRegression()
        }
        if offscreen {
            checkComposerGeometry()
            shareSourceRegression()
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let app = try AppModel(root: root)
            precondition(app.keychain.isIsolated)
            checkReplyArrival()
            for scheme in [ColorScheme.light, .dark] {
                for streaming in [true, false] {
                    try streamingTransitionPixels(app: app, scheme: scheme, streaming: streaming)
                }
            }
            streamingCursorRegression(app: app)
            try await previewAndPasteRegression(app: app)
            turnSelectionRegression(app: app, scheme: .light)
            turnSelectionRegression(app: app, scheme: .dark)
            try await reactionRegression(app: app, capture: false)
            try await streamingMarkdownRegression()
            try await streamingBubblesRegression(app: app)
            try await toolRepliesRegression(app: app)
            try await toolResultCardsRegression(app: app, capture: false)
            try await chatCardTemplateRegression()
            try await longWaitNarrationRegression(app: app)
            try await formLifecycleRegression(app: app)
            app.replaceAgentForTesting(AgentHost(
                launcher: { throw AgentHostError.notConfigured }, configProvider: { nil },
                toolsProvider: { [] }, toolHandler: { _ in preconditionFailure("Unexpected tool") }))
            try await xmlFormRegression(app: app)
            try await pagingRegression(app: app)
            precondition(Keychain.systemOperationCount == 0, "Offscreen regression accessed system credentials")
            print("PASS offscreen agent replies, system credential operations = 0")
            precondition(!application.isActive && !application.windows.contains(where: \.isVisible))
            return
        }
        if CommandLine.arguments.contains("--window-presentation") || CommandLine.arguments.contains("--first-open-stability") || CommandLine.arguments.contains("--header-cursor-preview") || CommandLine.arguments.contains("--header-drag") || CommandLine.arguments.contains("--action-cursor-preview") || CommandLine.arguments.contains("--user-bubble-hover") || CommandLine.arguments.contains("--approval-menu-hover") || CommandLine.arguments.contains("--bubble-menu-preview") || CommandLine.arguments.contains("--reaction-swap-preview") || CommandLine.arguments.contains("--delete-dialog-preview") || CommandLine.arguments.contains("--copy-toast-preview") || CommandLine.arguments.contains("--selection-copy-toast") {
            var completed = false
            Task { @MainActor in
                do {
                    if CommandLine.arguments.contains("--window-presentation") { try await windowPresentationRegression() }
                    else if CommandLine.arguments.contains("--first-open-stability") { try await firstOpenStabilityRegression() }
                    else if CommandLine.arguments.contains("--header-cursor-preview") { try await headerCursorPreview() }
                    else if CommandLine.arguments.contains("--header-drag") { try await headerDragRegression() }
                    else if CommandLine.arguments.contains("--action-cursor-preview") { try await actionCursorPreview() }
                    else if CommandLine.arguments.contains("--approval-menu-hover") { try await approvalMenuHoverRegression() }
                    else if CommandLine.arguments.contains("--bubble-menu-preview") { try await bubbleMenuPreviewRegression() }
                    else if CommandLine.arguments.contains("--reaction-swap-preview") { try await reactionSwapPreviewRegression() }
                    else if CommandLine.arguments.contains("--delete-dialog-preview") { try await deleteDialogPreviewRegression() }
                    else if CommandLine.arguments.contains("--copy-toast-preview") { try await copyToastRegression() }
                    else if CommandLine.arguments.contains("--selection-copy-toast") { try await selectionCopyToastRegression() }
                    else { try await userBubbleHoverRegression() }
                } catch { preconditionFailure("Header/hover regression failed: \(error)") }
                completed = true
                application.stop(nil)
                application.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                    modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                    subtype: 0, data1: 0, data2: 0)!, atStart: true)
            }
            application.run()
            precondition(completed)
            return
        }
        if CommandLine.arguments.contains("--continuous-selection-preview") {
            // Native mouse tracking changes run-loop modes; keep a real AppKit loop alive.
            var completed = false
            Task { @MainActor in
                do { try await continuousSelectionPreview() }
                catch { preconditionFailure("Continuous selection regression failed: \(error)") }
                completed = true
                application.stop(nil)
                application.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                    modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                    subtype: 0, data1: 0, data2: 0)!, atStart: true)
            }
            application.run()
            precondition(completed, "Native selection regression must run to completion")
            return
        }
        if CommandLine.arguments.contains("--share-and-user-reply") {
            // Outside-click local event monitors require a live NSApplication run loop.
            var completed = false
            Task { @MainActor in
                let root = FileManager.default.temporaryDirectory.appending(path: "Asky-reply-\(UUID())")
                defer { try? FileManager.default.removeItem(at: root) }
                do {
                    let app = try AppModel(root: root)
                    try await shareAndUserReplyRegression(app: app)
                } catch { preconditionFailure("Share card and user reply regression failed: \(error)") }
                completed = true
                application.stop(nil)
                application.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                    modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                    subtype: 0, data1: 0, data2: 0)!, atStart: true)
            }
            application.run()
            precondition(completed, "Share card and user reply regression must run to completion")
            return
        }
        if CommandLine.arguments.contains("--xml-form-only") {
            var completed = false
            Task { @MainActor in
                let root = FileManager.default.temporaryDirectory.appending(path: "Asky-reply-\(UUID())")
                defer { try? FileManager.default.removeItem(at: root) }
                do {
                    let app = try AppModel(root: root)
                    try await xmlFormRegression(app: app)
                } catch { preconditionFailure("XML form regression failed: \(error)") }
                completed = true
                application.stop(nil)
                application.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                    modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                    subtype: 0, data1: 0, data2: 0)!, atStart: true)
            }
            application.run()
            precondition(completed, "XML form regression must run to completion")
            return
        }
        if CommandLine.arguments.contains("--forms-only") {
            var completed = false
            Task { @MainActor in
                let root = FileManager.default.temporaryDirectory.appending(path: "Asky-reply-\(UUID())")
                defer { try? FileManager.default.removeItem(at: root) }
                do {
                    let app = try AppModel(root: root)
                    try await composerQuoteDismissRegression(app: app)
        try await formLifecycleRegression(app: app)
                    try await agentFormDraftRegression(app: app)
                    try await singleFieldFormRegression(app: app)
                    try await xmlFormRegression(app: app)
                    let model = AgentModel(app: app)
                    try await formPreview(app: app, model: model)
                } catch { preconditionFailure("Form regression failed: \(error)") }
                completed = true
                application.stop(nil)
                application.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                    modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                    subtype: 0, data1: 0, data2: 0)!, atStart: true)
            }
            application.run()
            precondition(completed, "Form regression must run to completion")
            return
        }
        if CommandLine.arguments.contains("--sources-preview") {
            try await sourcesPreview()
            return
        }
        if CommandLine.arguments.contains("--math-preview") {
            try await mathPreview()
            return
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-reply-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        if CommandLine.arguments.contains("--wide-window-layout") {
            let captureIdx = CommandLine.arguments.firstIndex(of: "--capture-prefix").map { $0 + 1 }
            let capturePrefix = captureIdx.flatMap { $0 < CommandLine.arguments.count ? CommandLine.arguments[$0] : nil }
            try await wideWindowLayoutRegression(app: app, capturePrefix: capturePrefix)
            return
        }
        if CommandLine.arguments.contains("--composer-tag-height") {
            let captureIdx = CommandLine.arguments.firstIndex(of: "--capture-prefix").map { $0 + 1 }
            let capturePrefix = captureIdx.flatMap { $0 < CommandLine.arguments.count ? CommandLine.arguments[$0] : nil }
            try await composerTagHeightRegression(app: app, capturePrefix: capturePrefix)
            return
        }
        if CommandLine.arguments.contains("--composer-inline-tag-styles") {
            let captureIdx = CommandLine.arguments.firstIndex(of: "--capture-prefix").map { $0 + 1 }
            let capturePrefix = captureIdx.flatMap { $0 < CommandLine.arguments.count ? CommandLine.arguments[$0] : nil }
            try await composerInlineTagStylesRegression(app: app, capturePrefix: capturePrefix)
            return
        }
        if CommandLine.arguments.contains("--composer-ime-wrap") {
            try await composerIMELineWrapRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--composer-backspace") {
            try await composerBackspaceRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--composer-list-editing") {
            let captureIdx = CommandLine.arguments.firstIndex(of: "--capture-prefix").map { $0 + 1 }
            let capturePrefix = captureIdx.flatMap { $0 < CommandLine.arguments.count ? CommandLine.arguments[$0] : nil }
            try await composerListEditingRegression(app: app, capturePrefix: capturePrefix)
            return
        }
        if CommandLine.arguments.contains("--user-message-markdown") {
            let captureIdx = CommandLine.arguments.firstIndex(of: "--capture-prefix").map { $0 + 1 }
            let capturePrefix = captureIdx.flatMap { $0 < CommandLine.arguments.count ? CommandLine.arguments[$0] : nil }
            try await userMessageMarkdownRegression(app: app, capturePrefix: capturePrefix)
            return
        }
        if CommandLine.arguments.contains("--composer-focus") {
            try await composerFocusRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--agent-concentric-corners") {
            let captureIdx = CommandLine.arguments.firstIndex(of: "--capture").map { $0 + 1 }
            let capturePath = captureIdx.flatMap { $0 < CommandLine.arguments.count ? CommandLine.arguments[$0] : nil }
            try await agentConcentricCornersRegression(app: app, capturePath: capturePath)
            return
        }
        if CommandLine.arguments.contains("--toolbar-hover-reset") {
            try await toolbarHoverResetRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--inline-tag-alignment") {
            let captureIdx = CommandLine.arguments.firstIndex(of: "--capture").map { $0 + 1 }
            let capturePath = captureIdx.flatMap { $0 < CommandLine.arguments.count ? CommandLine.arguments[$0] : nil }
            try await inlineTagAlignmentRegression(app: app, capturePath: capturePath)
            return
        }
        if CommandLine.arguments.contains("--bubble-width-preview") {
            try await bubbleWidthPreview(app: app)
            return
        }
        if CommandLine.arguments.contains("--bubble-chain") {
            try await bubbleChainRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--reply-transition-preview") {
            let captureIdx = CommandLine.arguments.firstIndex(of: "--capture-prefix").map { $0 + 1 }
            let capturePrefix = captureIdx.flatMap { $0 < CommandLine.arguments.count ? CommandLine.arguments[$0] : nil }
            try await replyTransitionRegression(app: app, capturePrefix: capturePrefix)
            return
        }
        if CommandLine.arguments.contains("--tool-result-cards") {
            try await toolResultCardsRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--mid-run-send") {
            try await midRunSendRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--table-fade-preview") {
            try await tableFadePreview(app: app)
            return
        }
        if CommandLine.arguments.contains("--code-table-bubbles-preview") {
            try await codeTableBubblesPreview(app: app)
            return
        }
        try await reactionRegression(app: app, capture: CommandLine.arguments.contains("--reactions-preview"))
        if CommandLine.arguments.contains("--reactions-preview") { return }
        if CommandLine.arguments.contains("--brand-preview") {
            let legacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data(#"{"agentAvatarColor":"yellow","showDockIcon":true}"#.utf8))
            precondition(legacy.brandColor == BrandColor.purple.rawValue && legacy.showDockIcon, "Brand color must default to purple")
            precondition(legacy.agentAvatar == AgentAvatar.chubbyAstronaut.rawValue, "Agent avatar must default to the astronaut")
            let model = AgentModel(app: app)
            precondition(model.brandColor == .purple && BrandTheme.shared.color == .purple)
            precondition(model.agentAvatar.preset == .chubbyAstronaut)
            model.agentAvatar.select(.mutedVioletSprite)
            precondition(app.preferences.agentAvatar == AgentAvatar.mutedVioletSprite.rawValue)
            model.agentAvatar.select(.defaultPreset)
            app.preferences.brandColor = "pink"
            precondition(model.brandColor == .pink && BrandTheme.shared.color == .pink)
            model.brandColor = .orange
            let saved = app.store.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self)!
            precondition(saved.brandColor == "orange")
            let reopened = try AppModel(root: root)
            precondition(AgentModel(app: reopened).brandColor == .orange && BrandTheme.shared.color == .orange)
            model.brandColor = .purple
            print("Brand color preferences passed: purple default, live theme sync and disk reload")
            let controller = AgentWindowController(model: model, presentation: WindowPresentation())
            controller.show()
            runPreview(controller, application: application)
            return
        }
        if CommandLine.arguments.contains("--selection-preview") {
            try await selectionPreview(app: app)
            return
        }
        if CommandLine.arguments.contains("--reply-navigation") {
            try await replyNavigationRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--share-and-user-reply") {
            try await shareAndUserReplyRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--quote-markdown-preview") {
            try await quoteMarkdownPreviewRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--quote-dismiss") {
            try await composerQuoteDismissRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--paging") {
            try await pagingRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--scroll-stability") {
            try await scrollStabilityRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--send-stability") {
            try await sendStabilityRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--scroll-perf") {
            try await scrollPerfRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--restored-transcript") {
            try await restoredTranscriptRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--latex-form-preview") {
            try await latexFormPreview(app: app)
            return
        }
        if CommandLine.arguments.contains("--prefill-preview") {
            try await formPrefillRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--form-draft") {
            try await agentFormDraftRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--liquid-glass-toggle") {
            try await liquidGlassToggleRegression(app: app, model: AgentModel(app: app), application: application)
            return
        }
        try await composerQuoteDismissRegression(app: app)
        try await formLifecycleRegression(app: app)
        let model = AgentModel(app: app)
        if CommandLine.arguments.contains("--bottom-push") {
            try await bottomPushRegression(app: app)
            return
        }
        if CommandLine.arguments.contains("--reading-scroll") {
            try await readingScrollRegression(app: app)
            return
        }
        try await toolRepliesRegression(app: app, capture: CommandLine.arguments.contains("--reply-activity-preview"))
        if CommandLine.arguments.contains("--reply-activity-preview") { return }
        try await historyRegression(app: app)
        if CommandLine.arguments.contains("--forms-preview") {
            try await formPreview(app: app, model: model)
            return
        }
        if CommandLine.arguments.contains("--macos14-checks") {
            precondition(SurfaceCompatibility.useMacOS14Compatibility)
            precondition(SurfaceCompatibility.usesLegacyWindowMaterial)
            let id = try ConversationStore(app.store).create(title: "Compatibility regression")
            for index in 0..<24 {
                try ConversationStore(app.store).append(conversationID: id,
                    role: index.isMultiple(of: 2) ? "user" : "assistant",
                    text: "Message \(index): transcript scrolling compatibility")
            }
            await model.open(id)
            let controller = AgentWindowController(model: model, presentation: WindowPresentation())
            controller.show()
            let window = application.windows.first { $0.title == "Asky AI" }!
            defer { window.close() }
            func descendants(_ view: NSView) -> [NSView] {
                [view] + view.subviews.flatMap { descendants($0) }
            }
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                window.appearance = NSAppearance(named: appearance)
                try await Task.sleep(for: .milliseconds(350))
                guard let view = window.contentView else { fatalError("missing chat surface") }
                view.layoutSubtreeIfNeeded()
                let views = descendants(view)
                precondition(views.contains { $0 is NSVisualEffectView }, "legacy chat must retain native blur")
                precondition(views.contains { String(describing: type(of: $0)).contains("DragView") },
                             "legacy chat header must retain a native window drag area")
                guard let scroll = views.compactMap({ $0 as? NSScrollView }).first(where: {
                    ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height
                }) else { fatalError("legacy transcript must remain scrollable") }
                scroll.contentView.scroll(to: .zero)
                scroll.reflectScrolledClipView(scroll.contentView)
                try await Task.sleep(for: .milliseconds(200))
                view.layoutSubtreeIfNeeded()
                if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])!.write(
                        to: URL(filePath: "build/macos14-chat-\(appearance.rawValue).png"))
                }
            }
            print("macOS 14 branch: chat blur, native drag area, scrollable transcript and light/dark captures passed")
            return
        }
        if #available(macOS 26, *), CommandLine.arguments.contains("--window-glass") {
            func capture(_ window: NSWindow, name: String) throws {
                let frame = window.frame
                let top = NSScreen.screens[0].frame.maxY - frame.maxY
                let capture = Process()
                capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-R", "\(Int(frame.minX)),\(Int(top)),\(Int(frame.width)),\(Int(frame.height))",
                    "build/\(name).png"]
                try capture.run()
                capture.waitUntilExit()
                precondition(capture.terminationStatus == 0)
            }
            let controller = AgentWindowController(model: model, presentation: WindowPresentation())
            controller.show()
            let window = application.windows.first { $0.title == "Asky AI" }!
            defer { window.close() }
            guard let glass = window.contentView as? GlassSurfaceView else {
                preconditionFailure("chat must use the search shell's AppKit glass")
            }
            precondition(glass.style == .regular && glass.tintColor == nil && window.hasShadow)
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                window.appearance = NSAppearance(named: appearance)
                for (name, size) in [("initial", window.frame.size), ("resized", NSSize(width: 820, height: 720))] {
                    window.setContentSize(size)
                    window.contentView!.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(350))
                    precondition(glass.frame.size == size, "glass must fill the resized window")
                    precondition(glass.contentView?.frame.size == size, "content wrapper must resize with glass")
                    try capture(window, name: "agent-window-glass-\(appearance.rawValue)-\(name)")
                }
            }
            window.orderOut(nil)
            try ClipboardStore(app.store).insert(ClipboardItem(kind: .text,
                text: "原生玻璃列表背景验证", byteSize: 33, contentHash: "window-glass-fixture"))
            let clipboard = ClipboardController(app: app)
            clipboard.show()
            let list = application.windows.first { $0.title == NSLocalizedString("剪贴板历史", comment: "") }!
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                list.appearance = NSAppearance(named: appearance)
                try await Task.sleep(for: .milliseconds(400))
                guard let surface = list.contentView as? GlassSurfaceView else {
                    preconditionFailure("clipboard must share the native window glass")
                }
                precondition(surface.style == .regular && surface.tintColor == nil)
                try capture(list, name: "clipboard-window-glass-\(appearance.rawValue)")
            }
            clipboard.hide()
            print("Chat native Regular glass, untinted surface, light/dark capture and resizing passed")
            return
        }
        if CommandLine.arguments.contains("--compaction-preview") {
            let store = ConversationStore(app.store)
            let cid = try store.create(title: "上下文压缩")
            try store.append(conversationID: cid, role: "user", text: "继续刚才的对话")
            await model.open(cid)
            model.beginResponse(taskID: "compaction")
            model.handle(.taskState(taskID: "compaction", .compacting), conversationID: cid)
            precondition(model.state == .compacting && model.isRunning)
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                application.appearance = NSAppearance(named: appearance)
                let controller = AgentWindowController(model: model, presentation: WindowPresentation())
                controller.show()
                let window = application.windows.first { $0.title == "Asky AI" }!
                defer { window.close() }
                window.appearance = NSAppearance(named: appearance)
                try await Task.sleep(for: .milliseconds(600))
                let capture = Process()
                capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-o", "-l", String(window.windowNumber),
                    "build/agent-compaction-\(appearance.rawValue).png"]
                try capture.run()
                capture.waitUntilExit()
                precondition(capture.terminationStatus == 0)
            }
            model.handle(.taskState(taskID: "compaction", .running), conversationID: cid)
            precondition(model.state == .running && model.isRunning)
            model.handle(.taskState(taskID: "compaction", .compacting), conversationID: cid)
            model.handle(.taskState(taskID: "compaction", .cancelled), conversationID: cid)
            model.finishTask(conversationID: cid)
            precondition(!model.isRunning && model.state == .cancelled)
            print("Compaction UI: light/dark captures, resume and cancellation passed")
            return
        }
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "回复回归")
        await model.open(cid)
        model.beginResponse(taskID: "clarification", now: Date().addingTimeInterval(-13))
        model.handle(.textDelta(taskID: "clarification", "之前的流式说明"), conversationID: cid)
        model.handle(.clarification(taskID: "clarification", question: "「年后啊」这句我没接上上下文，能补充一下你的意思吗？"), conversationID: cid)
        model.handle(.taskState(taskID: "clarification", .awaitingInput), conversationID: cid)
        let completedAt = Date()
        model.finishTask(conversationID: cid, now: completedAt)
        precondition(model.items[0].completedAt == completedAt)
        precondition(model.items[0].responseID == "clarification")
        precondition(model.items.count == 1, "clarification must have only one reply/copy button")
        precondition(model.items[0].workSeconds == 13, "finished reply retains elapsed time")
        precondition(store.messages(conversationID: cid, limit: 40).count == 1)
        await model.open(cid)
        precondition(model.items.count == 1, "clarification must survive reopening")
        model.beginResponse(taskID: "normal")
        model.handle(.textDelta(taskID: "normal", "增量"), conversationID: cid)
        model.handle(.message(taskID: "normal", "完整回答"), conversationID: cid)
        model.finishTask(conversationID: cid)
        precondition(model.items.count == 2 && model.items.last?.text == "完整回答")
        precondition(model.items.last?.workSeconds != nil)
        model.beginResponse(taskID: "stopped")
        model.handle(.textDelta(taskID: "stopped", "停止时保留的部分回答"), conversationID: cid)
        model.handle(.taskState(taskID: "stopped", .cancelled), conversationID: cid)
        model.finishTask(conversationID: cid)
        precondition(model.items.count == 3 && model.items.last?.kind == .notice && model.items.last?.text == NSLocalizedString("已停止", comment: ""))
        precondition(model.taskStartedAt == nil && !model.isRunning)
        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        for (age, key, value) in [(0, "刚刚", 0), (59, "刚刚", 0), (60, "%d 分钟前", 1),
                                  (3599, "%d 分钟前", 59), (3600, "%d 小时前", 1),
                                  (86399, "%d 小时前", 23), (86400, "%d 天前", 1),
                                  (259199, "%d 天前", 2)] {
            let expected = value == 0 ? NSLocalizedString(key, comment: "") : String(format: NSLocalizedString(key, comment: ""), value)
            precondition(ChatCompletionTime.label(clock.addingTimeInterval(-Double(age)), now: clock) == expected)
        }
        precondition(ChatCompletionTime.label(clock.addingTimeInterval(-259200), now: clock) == ChatCompletionTime.exact(clock.addingTimeInterval(-259200)))
        precondition(ChatCompletionTime.label(clock.addingTimeInterval(1), now: clock) == NSLocalizedString("刚刚", comment: ""))
        print("Completion time regression passed: minute, hour, day, three-day boundaries and clock skew")
        print("AgentReply regression passed: clarification, persisted question, final reply, cancellation, elapsed time")
        let attachmentID = try store.create(title: "附件消息回归")
        let file = root.appending(path: "PRD-Spotlight.md")
        try Data("附件回归".utf8).write(to: file)
        let document = try ComposerAttachmentService.importFile(file, into: app.store.attachmentsDirectory)
        var refs = [document.reference]
        if let index = CommandLine.arguments.firstIndex(of: "--attachment-preview"),
           CommandLine.arguments.indices.contains(index + 1) {
            let image = try ComposerAttachmentService.importFile(URL(filePath: CommandLine.arguments[index + 1]), into: app.store.attachmentsDirectory)
            refs.insert(image.reference, at: 0)
        }
        try store.append(conversationID: attachmentID, role: "user", text: "请分析这些附件", attachments: refs)
        await model.open(attachmentID)
        precondition(model.items.first?.attachments == refs, "history must restore message attachments")
        await model.open(nil)
        await model.open(attachmentID)
        precondition(model.items.first?.attachments == refs, "reopening retains the selected attachment order")
        print("Message attachment regression passed: history restoration and attachment order")
        model.draft = "旧草稿"
        model.attachments = refs
        model.attachmentThumbnails = ["old": Data([1])]
        let revision = model.newConversationRevision
        await model.startNewConversation()
        precondition(model.conversationID == nil && model.items.isEmpty)
        precondition(model.draft.isEmpty && model.attachments.isEmpty && model.attachmentThumbnails.isEmpty)
        precondition(model.state == nil && model.newConversationRevision == revision + 1)
        precondition(!store.messages(conversationID: attachmentID, limit: 40).isEmpty, "new conversation preserves old history")
        print("New conversation regression passed: blank draft, cleared attachments, preserved history")
        let continuous = AgentModel(app: app)
        let timelineID = try store.create(title: "持续对话回归")
        let timelineMessage = try store.append(conversationID: timelineID, role: "user", text: "持续历史搜索标记")
        await continuous.resumeTimeline()
        precondition(continuous.conversationID == nil)
        precondition(continuous.items.contains { $0.id == timelineMessage.id })
        precondition(store.search("持续历史搜索标记").contains { $0.id == timelineMessage.id })
        await app.deleteConversationRound(timelineMessage)
        precondition(store.search("持续历史搜索标记").isEmpty)
        precondition(!continuous.items.contains { $0.id == timelineMessage.id })
        print("Continuous timeline regression passed: resume, native search and deletion refresh")

        if CommandLine.arguments.contains("--tool-preview") {
            let toolID = try store.create(title: "工具调用样式")
            await model.open(toolID)
            model.beginResponse(taskID: "tools", now: Date().addingTimeInterval(-13))
            for (id, tool, status, error) in [
                ("calendar", "calendar_search_events", ExecutionStatus.completed, Optional<String>.none),
                ("lark", "plugin_lark__help", .failed, "Error: unknown command \"message\" for \"lark-cli\"\n    at run (plugins/lark/index.mjs:21:5)"),
                ("search", "web_search", .completed, nil),
                ("notes", "notes_search", .completed, nil),
                ("reminders", "reminders_list", .completed, nil),
                ("contacts", "contacts_search", .completed, nil),
                ("messages", "messages_search", .completed, nil),
                ("chrome", "chrome_list_tabs", .completed, nil),
                ("shortcuts", "shortcuts_list", .completed, nil),
                ("memory", "memory_read", .completed, nil),
                ("plugin", "plugin_orca__help", .completed, nil),
                ("lark-success", "plugin_lark__help", .completed, nil),
                ("running", "notes_search", nil, nil)
            ] as [(String, String, ExecutionStatus?, String?)] {
                model.handle(.toolCall(taskID: "tools", ActionRequest(requestID: id, tool: tool, arguments: .object([:]), origin: .agent(sessionID: toolID), intent: .explicitRequest)), conversationID: toolID)
                if let status {
                    model.handle(.toolResult(taskID: "tools", ExecutionResult(requestID: id, status: status, error: error.map { ToolError(.invalidArguments, $0) })), conversationID: toolID)
                }
            }
            precondition(NSImage(named: "MingCute-tool") != nil, "plugins must use the bundled tool icon")
            precondition(model.items.filter { $0.pluginID != nil }.allSatisfy { $0.toolSymbol == "tool" },
                         "Orca and Feishu share the same tool icon")
            precondition(model.items.count == 13, "preview must include each tool family and execution state")
            precondition(model.items.first { $0.id == "search" }?.toolSymbol == "magnifyingglass",
                         "web search uses the MingCute search icon")
            precondition(model.items.first { $0.id == "memory" }?.toolSymbol == "brain",
                         "memory calls use the MingCute brain icon")
            precondition(!model.items[0].text.contains("已完成"))
            precondition(!model.items[1].text.contains("Error:"))
            precondition(model.items[1].toolError?.contains("unknown command") == true)
            precondition(model.items[1].pluginID == "lark")
            model.handle(.message(taskID: "tools", "已检查日历与相关工具，飞书调用失败，可展开工作时间查看详情。"), conversationID: toolID)
            if !CommandLine.arguments.contains("--running-preview") { model.finishTask(conversationID: toolID) }
            let controller = AgentWindowController(model: model, presentation: WindowPresentation())
            controller.show()
            runPreview(controller, application: application)
        }
        if CommandLine.arguments.contains("--attachment-preview") {
            await model.open(attachmentID)
            let controller = AgentWindowController(model: model, presentation: WindowPresentation())
            controller.show()
            runPreview(controller, application: application)
        }
        if CommandLine.arguments.contains("--scroll-preview") {
            let scrollID = try store.create(title: "回到底部按钮验证")
            for index in 1...24 {
                try store.append(conversationID: scrollID, role: index.isMultiple(of: 2) ? "assistant" : "user",
                                 text: "第 \(index) 条消息：用于检查向上滚动后的回到底部按钮。")
            }
            await model.open(scrollID)
            let controller = AgentWindowController(model: model, presentation: WindowPresentation())
            controller.show()
            runPreview(controller, application: application)
        }
        if CommandLine.arguments.contains("--preview") {
            let previewID = try store.create(title: "澄清回复回归")
            await model.open(previewID)
            model.beginResponse(taskID: "preview", now: Date().addingTimeInterval(-13))
            model.handle(.textDelta(taskID: "preview", "不应成为第二条回复的文字"), conversationID: previewID)
            model.handle(.clarification(taskID: "preview", question: "「年后啊」这句我没接上上下文，能补充一下你的意思吗？"), conversationID: previewID)
            model.finishTask(conversationID: previewID)
            // Keep the controller alive while inspecting the actual SwiftUI window.
            let controller = AgentWindowController(model: model, presentation: WindowPresentation())
            controller.show()
            runPreview(controller, application: application)
        }
    }
    static func shareAndUserReplyRegression(app: AppModel) async throws {
        // 1. Verify replying to a user message works both for quoting and cross-page revealReply navigation.
        let store = ConversationStore(app.store)
        let sourceCID = try store.create(title: "User reply source")
        let userSource = try store.append(conversationID: sourceCID, role: "user", text: "帮我整理一下下周的产品评审议程，重点放性能优化")
        let cid = try store.create(title: "User reply history")
        for index in 0..<120 {
            try store.append(conversationID: cid, role: index.isMultiple(of: 2) ? "user" : "assistant", text: "历史记录 \(index)")
        }
        let followUp = try store.append(conversationID: cid, role: "user", text: "补充一下，还要加上启动耗时的对比数据", presentation:
            MessagePresentation(quotes: [MessageQuote(sourceMessageID: userSource.id, text: userSource.text, kind: .reply)]))
        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApplication.shared.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(800))

        model.addQuote(userSource.text, sourceMessageID: userSource.id, kind: .reply)
        precondition(model.quotes.contains(where: { $0.sourceMessageID == userSource.id && $0.kind == .reply }),
                     "User message reply must add a reply quote")
        precondition(model.revealReply(userSource.id), "revealReply must succeed for user messages")
        precondition(model.replyNavigation?.messageID == userSource.id)
        try await Task.sleep(for: .milliseconds(900))

        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let userMarker = descendants(window.contentView!).first { $0.identifier?.rawValue == "transcript-reply-" + userSource.id }
        precondition(userMarker != nil, "User bubble must expose TranscriptReplyPosition marker for reply navigation")
        precondition(followUp.presentation?.quotes?.first?.sourceMessageID == userSource.id)

        // 2. Verify share card Markdown strips non-clickable citation/source links cleanly while preserving real links and code.
        let citationMarkdown = """
        这是百度成立以来广告第一次跌破一半[来源](https://example.com/1)。广告少 34 亿，云多 40 亿 [来源](https://example.com/2)、[来源](https://example.com/3)。

        PB 只有 0.61 倍（[来源](https://example.com/4)），Revenue grew 22% ([source](https://example.com/5), [1](https://example.com/6)).

        参考引用样式[来源][ref1]，完整报告见 [百度财报](https://example.com/report) [来源：官方公告](https://example.com/notice)。

        本地生活负责人郭庆也在 11 月初因个人原因离职。[虎嗅](https://www.huxiu.com/article/1)

        2025 年新业务亏了 466 亿，营销开支从 480 亿涨到 840 亿。（[虎嗅](https://www.huxiu.com/article/2)）

        [来源](https://example.com/standalone)

        来源：[新闻报道](https://example.com/photo-source)

        正文只摘了要点。来源：[笔记原文](https://www.xiaohongshu.com/discovery/item/abc)

        来源：[一](https://example.com/multi-1)、[二](https://example.com/multi-2)

        - **首屏优先**：先呈现骨架与缓存结果。[来源](https://example.com/list)
        - 保留行内代码 `[来源](https://example.com/code)` 与 `Hello` [source](https://example.com/mid) world

        | 指标 | 数值 |
        | --- | --- |
        | 营收 | 308 亿元 [来源](https://example.com/table) |

        ```markdown
        示例保留：[来源](https://example.com/fenced)
        ```

        [ref1]: https://example.com/ref1
        """
        let strippedShareMarkdown = ChatShareCardContent.formattedMarkdown(from: citationMarkdown)
        precondition(strippedShareMarkdown.contains("这是百度成立以来广告第一次跌破一半。广告少 34 亿，云多 40 亿。"),
                     "Expected inline Chinese citations removed cleanly, got:\n\(strippedShareMarkdown)")
        precondition(strippedShareMarkdown.contains("PB 只有 0.61 倍，Revenue grew 22%."),
                     "Expected wrapped Chinese/English citations removed cleanly, got:\n\(strippedShareMarkdown)")
        precondition(strippedShareMarkdown.contains("参考引用样式，完整报告见 [百度财报](https://example.com/report)。"),
                     "Expected reference-style and prefixed citations stripped while keeping descriptive link, got:\n\(strippedShareMarkdown)")
        precondition(strippedShareMarkdown.contains("本地生活负责人郭庆也在 11 月初因个人原因离职。")
                     && strippedShareMarkdown.contains("2025 年新业务亏了 466 亿，营销开支从 480 亿涨到 840 亿。")
                     && !strippedShareMarkdown.contains("虎嗅")
                     && !strippedShareMarkdown.contains("https://www.huxiu.com"),
                     "Expected trailing media-name citations stripped cleanly, got:\n\(strippedShareMarkdown)")
        precondition(!strippedShareMarkdown.contains("https://example.com/standalone")
                     && !strippedShareMarkdown.contains("https://example.com/photo-source")
                     && !strippedShareMarkdown.contains("新闻报道")
                     && !strippedShareMarkdown.contains("笔记原文")
                     && !strippedShareMarkdown.contains("https://example.com/multi-1")
                     && strippedShareMarkdown.contains("正文只摘了要点。"),
                     "Expected standalone and inline prefixed source citations dropped, got:\n\(strippedShareMarkdown)")
        precondition(!strippedShareMarkdown.contains("\n\n\n"),
                     "Expected no triple newlines after dropping standalone source lines, got:\n\(strippedShareMarkdown)")
        precondition(strippedShareMarkdown.contains("保留行内代码 `[来源](https://example.com/code)` 与 `Hello` world"),
                     "Expected inline code preserved and mid-sentence citation spacing collapsed, got:\n\(strippedShareMarkdown)")
        precondition(strippedShareMarkdown.contains("|营收|308 亿元|"),
                     "Expected table cell citation removed without breaking table pipes, got:\n\(strippedShareMarkdown)")
        precondition(strippedShareMarkdown.contains("示例保留：[来源](https://example.com/fenced)"),
                     "Expected fenced code block preserved verbatim, got:\n\(strippedShareMarkdown)")

        // 2b. Verify AI reply share card rendering in both light and dark appearances (including citations stripped).
        let sampleReply = """
        ### 本周性能优化建议

        把首屏渲染与异步数据加载拆开后，[凤凰网的分析](https://example.com/ifeng)指出整体响应会明显更轻快[来源](https://example.com/perf)：

        1. **首屏优先**：先呈现骨架与缓存结果，后台增量刷新远程数据[来源](https://example.com/skeleton)
        2. **减少主线程解码**：将图片缩放与高斯模糊放到独立渲染管线 [1](https://example.com/decode)
        3. **按需预加载**：列表只维护视口前后一屏的原生视图（[source](https://example.com/preload)）

        > 建议先用 Instruments 采样 30 秒，优先解决耗时占比最高的前两个热点。[虎嗅](https://example.com/huxiu)

        ```swift
        let png = ChatShareCardRenderer.renderPNG(text: reply, appearance: .dark)
        ```
        """
        for appearance in ShareCardAppearance.allCases {
            guard let png = ChatShareCardRenderer.renderPNG(text: sampleReply, appearance: appearance) else {
                preconditionFailure("Expected non-nil share card PNG for \(appearance.rawValue)")
            }
            guard let rep = NSBitmapImageRep(data: png) else {
                preconditionFailure("Expected decodable PNG for \(appearance.rawValue)")
            }
            precondition(rep.pixelsWide >= 1190 && rep.pixelsHigh >= 600,
                         "Expected Retina share card dimensions for \(appearance.rawValue), got \(rep.pixelsWide)x\(rep.pixelsHigh)")
            try png.write(to: URL(filePath: "build/share-card-\(appearance.rawValue).png"))
            // Static share cards must not render inline links in hyperlink blue (skip the top Asky logo header).
            var linkBluePixels = 0
            for y in stride(from: 220, to: rep.pixelsHigh - 80, by: 2) {
                for x in stride(from: 80, to: rep.pixelsWide - 80, by: 2) {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if appearance == .light {
                        if c.blueComponent > 0.65 && c.redComponent < 0.25 && (c.blueComponent - c.redComponent) > 0.45 {
                            linkBluePixels += 1
                        }
                    } else {
                        if c.blueComponent > 0.85 && c.greenComponent > 0.58 && c.redComponent < 0.55 && (c.blueComponent - c.redComponent) > 0.35 {
                            linkBluePixels += 1
                        }
                    }
                }
            }
            precondition(linkBluePixels == 0,
                         "Share card \(appearance.rawValue) must not draw clickable link-blue styling, found \(linkBluePixels) pixels")
            print("Share card \(appearance.rawValue): \(rep.pixelsWide)x\(rep.pixelsHigh) (\(png.count) bytes)")
        }

        // 2c. Verify share card extracts image URLs accurately and renders preloaded single/multi images into exported PNGs.
        func makeSolidTestPNG(width: Int, height: Int, color: NSColor) -> Data {
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            )!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            color.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            NSGraphicsContext.restoreGraphicsState()
            return rep.representation(using: .png, properties: [:])!
        }

        func countMatchingPixels(in png: Data, r: CGFloat, g: CGFloat, b: CGFloat, tolerance: CGFloat = 0.14) -> Int {
            guard let rep = NSBitmapImageRep(data: png) else { return 0 }
            var matches = 0
            for y in stride(from: 0, to: rep.pixelsHigh, by: 4) {
                for x in stride(from: 0, to: rep.pixelsWide, by: 4) {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if abs(color.redComponent - r) <= tolerance,
                       abs(color.greenComponent - g) <= tolerance,
                       abs(color.blueComponent - b) <= tolerance {
                        matches += 1
                    }
                }
            }
            return matches
        }

        let singlePhotoURL = URL(string: "https://example.com/qiandao-lake.png")!
        let galleryPhoto2URL = URL(string: "https://example.com/qiandao-meifeng.png")!
        let galleryPhoto3URL = URL(string: "https://example.com/qiandao-sunset.png")!
        let ignoredCodeURL = URL(string: "https://example.com/in-code.png")!
        let singlePhotoReply = """
        千岛湖本质上是新安江水电站蓄水形成的人工湖，1078 座岛散布湖面，属于「风景够看、节奏得慢」的度假型目的地。[千岛湖三日游记](https://example.com/article)

        ![千岛湖俯瞰](\(singlePhotoURL.absoluteString))
        [来源](https://example.com/photo-source)

        真正有意思的是两点：一是梅峰岛观景台俯瞰一片小岛，二是水底下沉着贺城和狮城两座千年古城。

        行内代码中的 `![忽略](\(ignoredCodeURL.absoluteString))` 不应被加载。

        ```markdown
        ![围栏忽略](\(ignoredCodeURL.absoluteString))
        ```
        """
        let extractedURLs = ChatShareCardContent.imageURLs(in: singlePhotoReply)
        precondition(extractedURLs == [singlePhotoURL],
                     "Expected only the real remote photo URL to be extracted, got \(extractedURLs)")

        let tealPNG = makeSolidTestPNG(width: 800, height: 600, color: NSColor(srgbRed: 0.05, green: 0.72, blue: 0.78, alpha: 1))
        let coralPNG = makeSolidTestPNG(width: 640, height: 640, color: NSColor(srgbRed: 0.94, green: 0.34, blue: 0.28, alpha: 1))
        let amberPNG = makeSolidTestPNG(width: 640, height: 640, color: NSColor(srgbRed: 0.96, green: 0.76, blue: 0.14, alpha: 1))
        let stubImages: [URL: Data] = [
            singlePhotoURL: tealPNG,
            galleryPhoto2URL: coralPNG,
            galleryPhoto3URL: amberPNG
        ]

        guard let withoutPhotoPNG = ChatShareCardRenderer.renderPNG(text: singlePhotoReply, appearance: .light),
              let withoutPhotoRep = NSBitmapImageRep(data: withoutPhotoPNG) else {
            preconditionFailure("Expected fallback render when images fail to load")
        }
        guard let withSinglePhotoPNG = await ChatShareCardRenderer.renderPNGLoadingImages(
            text: singlePhotoReply,
            appearance: .light,
            fetchData: { url in
                guard let data = stubImages[url] else { throw URLError(.fileDoesNotExist) }
                return data
            }
        ), let withSinglePhotoRep = NSBitmapImageRep(data: withSinglePhotoPNG) else {
            preconditionFailure("Expected share card PNG with single photo")
        }
        precondition(withSinglePhotoRep.pixelsHigh > withoutPhotoRep.pixelsHigh + 400,
                     "Expected single photo to expand exported share card height (\(withSinglePhotoRep.pixelsHigh) vs \(withoutPhotoRep.pixelsHigh))")
        let tealMatches = countMatchingPixels(in: withSinglePhotoPNG, r: 0.05, g: 0.72, b: 0.78)
        precondition(tealMatches > 2000,
                     "Expected rendered single photo pixels to appear in exported share card PNG, got \(tealMatches) sampled pixels")
        try withSinglePhotoPNG.write(to: URL(filePath: "build/share-card-single-image.png"))
        print("Share card single-image: \(withSinglePhotoRep.pixelsWide)x\(withSinglePhotoRep.pixelsHigh) (teal samples: \(tealMatches))")

        let multiPhotoReply = """
        千岛湖几处经典机位：

        ![千岛湖俯瞰](\(singlePhotoURL.absoluteString))
        ![梅峰岛](\(galleryPhoto2URL.absoluteString))
        ![天屿山日落](\(galleryPhoto3URL.absoluteString))
        [来源](https://example.com/gallery-source)

        秋冬淡季人少，湖景反而更通透。
        """
        guard let multiPhotoPNG = await ChatShareCardRenderer.renderPNGLoadingImages(
            text: multiPhotoReply,
            appearance: .dark,
            fetchData: { url in
                guard let data = stubImages[url] else { throw URLError(.fileDoesNotExist) }
                return data
            }
        ), let multiPhotoRep = NSBitmapImageRep(data: multiPhotoPNG) else {
            preconditionFailure("Expected share card PNG with multi-image grid")
        }
        let multiTeal = countMatchingPixels(in: multiPhotoPNG, r: 0.05, g: 0.72, b: 0.78)
        let multiCoral = countMatchingPixels(in: multiPhotoPNG, r: 0.94, g: 0.34, b: 0.28)
        let multiAmber = countMatchingPixels(in: multiPhotoPNG, r: 0.96, g: 0.76, b: 0.14)
        precondition(multiTeal > 500 && multiCoral > 500 && multiAmber > 500,
                     "Expected all 3 gallery images to render in exported share card PNG, got teal=\(multiTeal) coral=\(multiCoral) amber=\(multiAmber)")
        try multiPhotoPNG.write(to: URL(filePath: "build/share-card-multi-image.png"))
        print("Share card multi-image: \(multiPhotoRep.pixelsWide)x\(multiPhotoRep.pixelsHigh) (samples: teal=\(multiTeal), coral=\(multiCoral), amber=\(multiAmber))")

        // 2d. Verify share card parses and renders inline/display LaTeX formulas synchronously in exported PNGs.
        let mathReply = #"""
        **公式**

        次日留存率，以及第 $n$ 日留存率的通用定义：[来源](https://example.com/retention)

        $$ \text{次日留存率} = \frac{\text{次日仍活跃的新用户数}}{\text{当日新增用户数}} \times 100\% $$

        $$ R_n = \frac{\left| U_0 \cap U_n \right|}{\left| U_0 \right|} \times 100\% $$

        其中 $U_0$ 是当日新增用户集合，$U_n$ 是第 $n$ 天仍活跃的用户集合。若用指数衰减近似，衰减系数 $\lambda$ 满足：

        $$ R_n \approx R_1 \cdot \lambda^{n-1}, \qquad \lambda \in (0, 1] $$

        > 当 $\lambda = 0.85$ 时，价格区间 $20 到 $30 的商品留存表现更稳健。

        行内代码 `$x + y$` 保持原样。

        **指标表格**

        | 指标 | 符号 | 数值 |
        | --- | --- | --- |
        | 7 日留存率 | $R_7$ | 24.8% |
        """#
        let formattedMathMarkdown = ChatShareCardContent.formattedMarkdown(from: mathReply)
        precondition(formattedMathMarkdown.contains("asky-math://display/"),
                     "Expected display math formulas to be converted in share card Markdown:\n\(formattedMathMarkdown)")
        precondition(formattedMathMarkdown.contains("asky-math://inline/"),
                     "Expected inline math formulas to be converted in share card Markdown:\n\(formattedMathMarkdown)")
        precondition(!formattedMathMarkdown.contains("https://example.com/retention"),
                     "Expected citation stripped alongside math formulas:\n\(formattedMathMarkdown)")
        precondition(formattedMathMarkdown.contains("$20 到 $30"),
                     "Expected currency amounts preserved in share card Markdown:\n\(formattedMathMarkdown)")
        precondition(formattedMathMarkdown.contains("`$x + y$`"),
                     "Expected inline code math preserved verbatim:\n\(formattedMathMarkdown)")
        precondition(ChatShareCardContent.imageURLs(in: mathReply).isEmpty,
                     "Expected asky-math:// URLs not to be treated as remote images")
        for appearance in ShareCardAppearance.allCases {
            guard let mathPNG = ChatShareCardRenderer.renderPNG(text: mathReply, appearance: appearance),
                  let mathRep = NSBitmapImageRep(data: mathPNG) else {
                preconditionFailure("Expected non-nil math share card PNG for \(appearance.rawValue)")
            }
            precondition(mathRep.pixelsWide >= 1190 && mathRep.pixelsHigh >= 900,
                         "Expected Retina math share card dimensions for \(appearance.rawValue), got \(mathRep.pixelsWide)x\(mathRep.pixelsHigh)")
            try mathPNG.write(to: URL(filePath: "build/share-card-math-\(appearance.rawValue).png"))
            print("Share card math (\(appearance.rawValue)): \(mathRep.pixelsWide)x\(mathRep.pixelsHigh) (\(mathPNG.count) bytes)")
        }

        // 3. Open the actual share preview window for both short and long replies to inspect adaptive sizing and entrance settle.
        let longReply = sampleReply + "\n\n" + (1...6).map { index in
            "### 第 \(index) 项补充说明\n\n这是用于验证长图预览在超过屏幕上限时，能否滚动到完整内容末尾的补充说明。"
        }.joined(separator: "\n\n")
        var settledOrigin: NSPoint?
        for (name, content, scheme) in [("window", sampleReply, ColorScheme.dark), ("long", longReply, .light)] {
            ChatShareWindowController.shared.show(text: content, colorScheme: scheme)
            try await Task.sleep(for: .milliseconds(500))
            if let shareWindow = ChatShareWindowController.shared.window,
               let surface = shareWindow.contentView {
                precondition(abs(shareWindow.alphaValue - 1) < 0.01,
                             "Expected share window entrance to settle at alpha 1, got \(shareWindow.alphaValue)")
                let visible = shareWindow.screen!.visibleFrame
                let limit = min(680, visible.height - 16)
                precondition(abs(shareWindow.frame.width - WindowMetrics.agentWidth) <= 1 && visible.contains(shareWindow.frame))
                precondition(shareWindow.frame.height <= limit)
                if name == "long" {
                    precondition(shareWindow.frame.height == limit)
                } else {
                    settledOrigin = shareWindow.frame.origin
                }
                surface.layoutSubtreeIfNeeded()
                if let rep = surface.bitmapImageRepForCachingDisplay(in: surface.bounds) {
                    surface.cacheDisplay(in: surface.bounds, to: rep)
                    if let png = rep.representation(using: .png, properties: [:]) {
                        try png.write(to: URL(filePath: "build/share-preview-\(name).png"))
                    }
                }
                shareWindow.close()
            }
        }

        // Interrupt entrance mid-flight, reopen, and ensure no Y drift or stuck alpha.
        ChatShareWindowController.shared.show(text: sampleReply, colorScheme: .dark)
        try await Task.sleep(for: .milliseconds(30))
        ChatShareWindowController.shared.dismiss()
        ChatShareWindowController.shared.show(text: sampleReply, colorScheme: .dark)
        try await Task.sleep(for: .milliseconds(500))
        if let shareWindow = ChatShareWindowController.shared.window, let expectedOrigin = settledOrigin {
            precondition(abs(shareWindow.alphaValue - 1) < 0.01,
                         "Expected reopened share window after interrupted entrance to settle at alpha 1, got \(shareWindow.alphaValue)")
            precondition(abs(shareWindow.frame.origin.y - expectedOrigin.y) < 0.5,
                         "Expected no vertical drift after mid-entrance dismiss, got \(shareWindow.frame.origin) vs \(expectedOrigin)")
            shareWindow.close()
        }

        // 4. Verify share window stays open on internal clicks and auto-dismisses on outside clicks or focus loss,
        //    while staying open when auto-dismiss is suspended for save panels / system share sheets.
        let externalWindow = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 220, height: 140),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        externalWindow.isReleasedWhenClosed = false
        externalWindow.orderFrontRegardless()
        defer { externalWindow.close() }

        func dispatchClick(in targetWindow: NSWindow, point: NSPoint) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(
                    with: type,
                    location: point,
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: targetWindow.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0
                )!
                NSApp.postEvent(event, atStart: false)
            }
        }

        ChatShareWindowController.shared.show(text: sampleReply, colorScheme: .dark)
        try await Task.sleep(for: .milliseconds(150))
        guard let shareWindow = ChatShareWindowController.shared.window else {
            preconditionFailure("Expected share window to exist after show()")
        }
        precondition(shareWindow.isVisible && shareWindow.contentView != nil,
                     "Expected share window to be visible after show()")

        // Place external window clearly outside the share window frame.
        externalWindow.setFrameOrigin(NSPoint(x: max(20, shareWindow.frame.minX - 280), y: shareWindow.frame.minY))
        precondition(!shareWindow.frame.contains(externalWindow.convertPoint(toScreen: NSPoint(x: 40, y: 40))),
                     "Expected external click point to lie outside share window frame")

        // Internal click must keep the share window open.
        dispatchClick(in: shareWindow, point: NSPoint(x: shareWindow.frame.width / 2, y: shareWindow.frame.height / 2))
        try await Task.sleep(for: .milliseconds(120))
        precondition(shareWindow.isVisible && shareWindow.contentView != nil,
                     "Internal click must not dismiss share window")

        // Clicking the top-right close button must dismiss the share window (never blocked by the card backdrop).
        let closePoint = NSPoint(x: shareWindow.frame.width - 20 - 14, y: shareWindow.frame.height - 18 - 14)
        dispatchClick(in: shareWindow, point: closePoint)
        try await Task.sleep(for: .milliseconds(150))
        precondition(!shareWindow.isVisible && shareWindow.contentView == nil,
                     "Clicking the share window close button must dismiss the window")

        // Reopen for the auto-dismiss suspension checks below.
        ChatShareWindowController.shared.show(text: sampleReply, colorScheme: .dark)
        try await Task.sleep(for: .milliseconds(150))
        precondition(shareWindow.isVisible && shareWindow.contentView != nil,
                     "Expected share window to reopen after close-button dismiss")

        // Suspended auto-dismiss (save sheet / system share picker) must ignore outside clicks and resign-key.
        let resume = ChatShareWindowController.shared.suspendAutoDismiss()
        dispatchClick(in: externalWindow, point: NSPoint(x: 40, y: 40))
        try await Task.sleep(for: .milliseconds(120))
        precondition(shareWindow.isVisible && shareWindow.contentView != nil,
                     "Outside click must not dismiss share window while auto-dismiss is suspended")
        ChatShareWindowController.shared.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: shareWindow))
        precondition(shareWindow.isVisible && shareWindow.contentView != nil,
                     "Resign-key must not dismiss share window while auto-dismiss is suspended")

        // After resuming, an outside click must automatically close the share window.
        resume()
        dispatchClick(in: externalWindow, point: NSPoint(x: 40, y: 40))
        try await Task.sleep(for: .milliseconds(120))
        precondition(!shareWindow.isVisible && shareWindow.contentView == nil,
                     "Outside click must automatically dismiss share window")

        // Reopen and verify resign-key (e.g. Cmd+Tab / clicking another app) also closes the share window.
        ChatShareWindowController.shared.show(text: sampleReply, colorScheme: .light)
        try await Task.sleep(for: .milliseconds(150))
        precondition(shareWindow.isVisible && shareWindow.contentView != nil,
                     "Expected share window to reopen cleanly")
        ChatShareWindowController.shared.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: shareWindow))
        precondition(!shareWindow.isVisible && shareWindow.contentView == nil,
                     "Resign-key must automatically dismiss share window")

        // 5. Verify full-turn share merging skips narration/tools and only activates for multi-bubble assistant turns.
        let singleTurnItems = [
            ChatItem(id: "narration", kind: .toolNarration, text: "先帮你查一下。"),
            ChatItem(id: "only-reply", kind: .assistant, text: "千岛湖那页改好了。")
        ]
        precondition(ChatShareTurnText.merged(from: singleTurnItems) == nil,
                     "Single assistant bubble turns must not produce a merged full-turn override")

        let multiTurnItems = [
            ChatItem(id: "narration", kind: .toolNarration, text: "先帮你查一下。"),
            ChatItem(id: "reply-1", kind: .assistant, text: "千岛湖那页改好了。"),
            ChatItem(id: "reply-2", kind: .assistant, text: "霞浦那页还在做，做好了再拿给你看。")
        ]
        let mergedTurn = ChatShareTurnText.merged(from: multiTurnItems)
        precondition(mergedTurn == "千岛湖那页改好了。\n\n霞浦那页还在做，做好了再拿给你看。",
                     "Expected multi-bubble assistant turn to merge only assistant replies, got \(String(describing: mergedTurn))")
        ChatShareWindowController.shared.show(text: multiTurnItems[1].text, fullTurnText: mergedTurn, colorScheme: .light)
        try await Task.sleep(for: .milliseconds(150))
        precondition(ChatShareWindowController.shared.window?.isVisible == true,
                     "Expected share window to open cleanly with full-turn scope toggle")
        ChatShareWindowController.shared.dismiss()

        // 6. Short follow-up replies must not trigger old relevant-history search when recent dialogue exists.
        precondition(!AgentModel.shouldSearchRelevantHistory(for: "明星", hasRecentHistory: true),
                     "Short follow-up like '明星' must stay anchored to recent dialogue")
        precondition(!AgentModel.shouldSearchRelevantHistory(for: "继续！", hasRecentHistory: true),
                     "Short follow-up with punctuation must not search old relevant history")
        precondition(AgentModel.shouldSearchRelevantHistory(for: "明星", hasRecentHistory: false),
                     "Without recent dialogue, short queries may still search relevant history")
        precondition(AgentModel.shouldSearchRelevantHistory(for: "之前聊过的千岛湖照片", hasRecentHistory: true),
                     "Specific longer queries should still search relevant history")

        // 7. Verify quote reply Markdown normalization (inline code, formatting, tables, fenced code, forms, fallbacks).
        verifyQuoteMarkdownSummaryRules()

        print("Share card and user reply regression passed")
    }

    static func verifyQuoteMarkdownSummaryRules() {
        // Inline code + bold + italic + strikethrough must preserve inline syntax in inlineMarkdown
        // while stripping raw syntax markers from plainText.
        let inlineSource = "`getAllMeditations()` 返回时已按日期从新到旧排好，详情页再用 **核心接口** `getMeditationBySlug` 取单篇，*前面那版* `page.tsx` 和 ~~旧版~~ 能直接接上。"
        let inlineQuote = MessageQuote(sourceMessageID: "msg-inline", text: inlineSource, kind: .reply)
        let inlinePreview = ComposerTextPreview.quotePreviewContent(inlineQuote)
        precondition(inlinePreview.isMarkdown, "Reply quote with inline Markdown must render in Markdown mode")
        precondition(inlinePreview.inlineMarkdown.contains("`getAllMeditations()`")
                     && inlinePreview.inlineMarkdown.contains("`getMeditationBySlug`")
                     && inlinePreview.inlineMarkdown.contains("`page.tsx`")
                     && inlinePreview.inlineMarkdown.contains("**核心接口**")
                     && inlinePreview.inlineMarkdown.contains("*前面那版*")
                     && inlinePreview.inlineMarkdown.contains("~~旧版~~"),
                     "Expected inline formatting preserved, got: \(inlinePreview.inlineMarkdown)")
        precondition(!inlinePreview.plainText.contains("`")
                     && !inlinePreview.plainText.contains("**")
                     && !inlinePreview.plainText.contains("~~")
                     && inlinePreview.plainText.contains("getAllMeditations()")
                     && inlinePreview.plainText.contains("核心接口")
                     && inlinePreview.plainText.contains("page.tsx"),
                     "Expected clean plainText without raw Markdown markers, got: \(inlinePreview.plainText)")

        // Markdown tables must never leak `| --- |` or raw pipe borders.
        let tableSource = """
        |文件名|title|date|excerpt|
        | --- | --- | --- | --- |
        |2026-12-04.md|关于重复|2026-12-04|每天做同一件事的意义|
        |2026-11-21.md|慢一点的代价|2026-11-21|在快节奏里保留空白|
        """
        let tableQuote = MessageQuote(sourceMessageID: "msg-table", text: tableSource, kind: .reply)
        let tablePreview = ComposerTextPreview.quotePreviewContent(tableQuote)
        precondition(!tablePreview.inlineMarkdown.contains("|") && !tablePreview.inlineMarkdown.contains("---"),
                     "Table inlineMarkdown must not leak pipes or delimiters, got: \(tablePreview.inlineMarkdown)")
        precondition(!tablePreview.plainText.contains("|") && !tablePreview.plainText.contains("---"),
                     "Table plainText must not leak pipes or delimiters, got: \(tablePreview.plainText)")
        precondition(tablePreview.plainText.contains("文件名")
                     && tablePreview.plainText.contains("title")
                     && tablePreview.plainText.contains("2026-12-04.md")
                     && tablePreview.plainText.contains("关于重复"),
                     "Table summary must retain readable header and cell values, got: \(tablePreview.plainText)")

        // Table cells with inline code must keep inline code intact.
        let codeTableSource = """
        | 写法 | 含义 |
        | --- | --- |
        | `x^2` | 平方 |
        """
        let codeTablePreview = ComposerTextPreview.replySummary(codeTableSource)
        precondition(codeTablePreview.inlineMarkdown.contains("`x^2`") && !codeTablePreview.inlineMarkdown.contains("|"),
                     "Table cell inline code must be preserved without pipes, got: \(codeTablePreview.inlineMarkdown)")

        // Fenced code blocks must never leak ``` fences.
        let codeBlockSource = """
        ```swift
        func greet() {
            print("hello")
        }
        ```
        """
        let codeBlockPreview = ComposerTextPreview.replySummary(codeBlockSource)
        precondition(!codeBlockPreview.inlineMarkdown.contains("```") && !codeBlockPreview.plainText.contains("```"),
                     "Fenced code block must not leak triple backticks, got: \(codeBlockPreview.inlineMarkdown)")
        precondition(codeBlockPreview.inlineMarkdown.contains("`func greet() {`")
                     && codeBlockPreview.plainText == "func greet() {",
                     "Expected first non-empty code line as inline code pill, got: \(codeBlockPreview)")

        // Headings, blockquotes, lists, links must strip block markers and raw URLs.
        let structuredSource = """
        ## 迁移步骤

        > 优先检查 [官方文档](https://example.com/docs)

        - 第一步运行 `swift test`
        1. 第二步核对结果
        """
        let structuredPreview = ComposerTextPreview.replySummary(structuredSource)
        precondition(!structuredPreview.plainText.contains("##")
                     && !structuredPreview.plainText.contains(">")
                     && !structuredPreview.plainText.contains("https://example.com/docs")
                     && structuredPreview.inlineMarkdown.contains("`swift test`")
                     && structuredPreview.plainText.contains("迁移步骤")
                     && structuredPreview.plainText.contains("官方文档"),
                     "Structured Markdown blocks must normalize cleanly, got: \(structuredPreview)")

        // LaTeX block & inline formulas must preserve math syntax for rendering without leaking $$ delimiters in plainText.
        let mathSource = """
        ### 公式

        次日留存率，以及第 $n$ 日留存率的通用定义：

        $$
        \\text{次日留存率} = \\frac{\\text{次日仍活跃的新用户数}}{\\text{当日新增用户数}} \\times 100\\%
        $$
        """
        let mathPreview = ComposerTextPreview.replySummary(mathSource)
        precondition(mathPreview.isMarkdown, "Math reply summary must stay in Markdown mode")
        precondition(mathPreview.inlineMarkdown.contains("$n$") && mathPreview.inlineMarkdown.contains("$\\text{次日留存率}"),
                     "Expected inline and block math preserved for rendering, got: \(mathPreview.inlineMarkdown)")
        precondition(!mathPreview.plainText.contains("asky-math://") && !mathPreview.plainText.contains("$$"),
                     "Math plainText must not leak raw math URLs or $$ fences, got: \(mathPreview.plainText)")

        // asky-form fallback must still extract form title.
        let formSource = """
        ```asky-form
        {"id":"f1","title":"确认发布配置","fields":[{"id":"env","label":"环境","type":"text"}]}
        ```
        """
        let formPreview = ComposerTextPreview.replySummary(formSource)
        precondition(formPreview.plainText == "确认发布配置",
                     "Expected asky-form title preserved, got: \(formPreview.plainText)")

        // Empty content fallbacks.
        let emptyReply = ComposerTextPreview.quotePreviewContent(MessageQuote(sourceMessageID: "e1", text: "   \n  ", kind: .reply))
        precondition(!emptyReply.isMarkdown && emptyReply.plainText == NSLocalizedString("回复消息", comment: ""))
        let emptySelection = ComposerTextPreview.quotePreviewContent(MessageQuote(sourceMessageID: "e2", text: "", kind: .selection))
        precondition(!emptySelection.isMarkdown && emptySelection.plainText == NSLocalizedString("引用内容", comment: ""))
    }

    static func quoteMarkdownPreviewRegression(app: AppModel) async throws {
        verifyQuoteMarkdownSummaryRules()

        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Quote Markdown Preview")
        let codeMsg = try store.append(
            conversationID: cid,
            role: "assistant",
            text: """
            ```python
            import random

            def sample_retention(days: int = 7) -> list[float]:
                return [round(random.uniform(0.35, 0.72), 3) for _ in range(days)]
            ```
            """
        )
        try store.append(
            conversationID: cid,
            role: "user",
            text: "测试回复",
            presentation: MessagePresentation(quotes: [
                MessageQuote(sourceMessageID: codeMsg.id, text: codeMsg.text, kind: .reply)
            ])
        )
        let tableMsg = try store.append(
            conversationID: cid,
            role: "assistant",
            text: """
            | 指标 | 计算口径 | 示例值 | 健康区间 | 说明 |
            | --- | --- | --- | --- | --- |
            | 新增用户数 | 当日首次登录去重人数 | 1,240 | — | 假数据 |
            | 次日留存率 | $R_1$ | 62.0% | 40%–70% | 首日体验 |
            """
        )
        try store.append(
            conversationID: cid,
            role: "user",
            text: "测试回复",
            presentation: MessagePresentation(quotes: [
                MessageQuote(sourceMessageID: tableMsg.id, text: tableMsg.text, kind: .reply)
            ])
        )
        let mathMsg = try store.append(
            conversationID: cid,
            role: "assistant",
            text: """
            ### 公式

            次日留存率，以及第 $n$ 日留存率的通用定义：

            $$
            \\text{次日留存率} = \\frac{\\text{次日仍活跃的新用户数}}{\\text{当日新增用户数}} \\times 100\\%
            $$
            """
        )
        try store.append(
            conversationID: cid,
            role: "user",
            text: "测试回复",
            presentation: MessagePresentation(quotes: [
                MessageQuote(sourceMessageID: mathMsg.id, text: mathMsg.text, kind: .reply)
            ])
        )

        let model = AgentModel(app: app)
        model.addQuote(mathMsg.text, sourceMessageID: mathMsg.id, kind: .reply)

        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApplication.shared.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        window.setContentSize(NSSize(width: 620, height: 860))

        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func capture(_ appearanceName: NSAppearance.Name, to path: String) async throws {
            window.appearance = NSAppearance(named: appearanceName)
            window.contentView?.needsLayout = true
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(700))
            let quoteViews = descendants(window.contentView!).filter {
                String(describing: type(of: $0)) == "QuotePreviewNSView"
            }
            precondition(quoteViews.count >= 1,
                         "Expected QuotePreviewNSView instance in composer banner, found \(quoteViews.count)")
            for view in quoteViews {
                precondition(view.bounds.width > 20 && view.bounds.height > 12 && view.bounds.height <= 48,
                             "QuotePreviewNSView bounds out of compact range: \(view.bounds)")
            }
            let surface = window.contentView!
            let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
            surface.cacheDisplay(in: surface.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: path))
        }

        try await capture(.aqua, to: "build/quote-markdown-light.png")
        try await capture(.darkAqua, to: "build/quote-markdown-dark.png")
        print("Quote Markdown preview regression passed (light + dark screenshots captured)")
    }

    static func bubbleChainRegression(app: AppModel) async throws {
        // 1. Unit-verify corner radii and spacing rules across solo, 2-bubble, 3-bubble, typing, reaction, and card cases.
        let r = AgentLayout.bubbleCornerRadius
        let linked = AgentLayout.linkedBubbleCornerRadius
        precondition(r == 21.5, "Bubble corner radius must match single-line capsule radius (21.5 pt), got \(r)")
        let soloLeading = ChatBubbleGrouping.solo.cornerRadii(for: .leading)
        precondition(soloLeading == RectangleCornerRadii(topLeading: r, bottomLeading: r, bottomTrailing: r, topTrailing: r),
                     "Solo leading bubble must use full capsule corner radius")
        let soloTrailing = ChatBubbleGrouping.solo.cornerRadii(for: .trailing)
        precondition(soloTrailing == RectangleCornerRadii(topLeading: r, bottomLeading: r, bottomTrailing: r, topTrailing: r),
                     "Solo trailing bubble must use full capsule corner radius")

        let leadingTop = ChatBubbleGrouping(connectsAbove: false, connectsBelow: true).cornerRadii(for: .leading)
        precondition(leadingTop == RectangleCornerRadii(topLeading: r, bottomLeading: linked, bottomTrailing: r, topTrailing: r))
        let leadingMid = ChatBubbleGrouping(connectsAbove: true, connectsBelow: true).cornerRadii(for: .leading)
        precondition(leadingMid == RectangleCornerRadii(topLeading: linked, bottomLeading: linked, bottomTrailing: r, topTrailing: r))
        let leadingBot = ChatBubbleGrouping(connectsAbove: true, connectsBelow: false).cornerRadii(for: .leading)
        precondition(leadingBot == RectangleCornerRadii(topLeading: linked, bottomLeading: r, bottomTrailing: r, topTrailing: r))

        let trailingTop = ChatBubbleGrouping(connectsAbove: false, connectsBelow: true).cornerRadii(for: .trailing)
        precondition(trailingTop == RectangleCornerRadii(topLeading: r, bottomLeading: r, bottomTrailing: linked, topTrailing: r))
        let trailingMid = ChatBubbleGrouping(connectsAbove: true, connectsBelow: true).cornerRadii(for: .trailing)
        precondition(trailingMid == RectangleCornerRadii(topLeading: r, bottomLeading: r, bottomTrailing: linked, topTrailing: linked))
        let trailingBot = ChatBubbleGrouping(connectsAbove: true, connectsBelow: false).cornerRadii(for: .trailing)
        precondition(trailingBot == RectangleCornerRadii(topLeading: r, bottomLeading: r, bottomTrailing: r, topTrailing: linked))

        let sampleCard1 = ToolResultCard(
            id: "card-1",
            kind: .messagesDraft,
            source: .messages,
            categoryTitle: "信息草稿",
            headline: "老妈 Mum (139 4667 9235)",
            title: "妈，我给你买的牛排到了，注意查收一下~",
            action: ToolResultCard.Action(kind: .openMessagesDraft, label: "在信息中打开")
        )
        let sampleCard2 = ToolResultCard(
            id: "card-2",
            kind: .reminder,
            source: .reminders,
            categoryTitle: "提醒事项",
            headline: "06:50",
            title: "起床",
            subtitle: "11月25日 周三 · 提醒事项",
            action: ToolResultCard.Action(kind: .openReminders, label: "查看提醒事项")
        )

        let groups: [ChatResponseGroup] = [
            // Solo user
            ChatResponseGroup(id: "u0", items: [ChatItem(id: "u0", kind: .user, text: "单条用户消息")]),
            // 3-item assistant chain (toolNarration + assistant + result card)
            ChatResponseGroup(id: "r1", items: [
                ChatItem(id: "n1", kind: .toolNarration, text: "我先查一下这条说法。", responseID: "r1"),
                ChatItem(id: "a1", kind: .assistant, text: "第二条回复", responseID: "r1"),
                ChatItem(id: "c1", kind: .tool(.completed), text: "调用 messages_prepare_draft", responseID: "r1", resultCard: sampleCard1)
            ]),
            // 3 consecutive user bubbles
            ChatResponseGroup(id: "u1", items: [ChatItem(id: "u1", kind: .user, text: "用户 1")]),
            ChatResponseGroup(id: "u2", items: [ChatItem(id: "u2", kind: .user, text: "用户 2")]),
            ChatResponseGroup(id: "u3", items: [ChatItem(id: "u3", kind: .user, text: "用户 3", agentReaction: "👍")]),
            // User after reaction must NOT link with u3
            ChatResponseGroup(id: "u4", items: [ChatItem(id: "u4", kind: .user, text: "表情回应后的新用户消息")]),
            // Assistant with permission link must NOT link with following result card; two consecutive cards link
            ChatResponseGroup(id: "r-permission", items: [
                ChatItem(id: "a-permission", kind: .assistant, text: "需要权限的回复", needsPermissionSettings: true, responseID: "r-permission"),
                ChatItem(id: "c2", kind: .tool(.completed), text: "调用 messages_prepare_draft", responseID: "r-permission", resultCard: sampleCard1),
                ChatItem(id: "c3", kind: .tool(.completed), text: "调用 reminders_create", responseID: "r-permission", resultCard: sampleCard2)
            ]),
            // Running group: toolNarration + typing indicator
            ChatResponseGroup(id: "r2", items: [
                ChatItem(id: "n2", kind: .toolNarration, text: "正在查询", responseID: "r2")
            ], isRunning: true)
        ]

        let resolved = ChatTranscriptBubbleLayout.resolve(groups)
        precondition(resolved[0].topSpacing == 0 && resolved[0].itemGroupings == [.solo])
        precondition(resolved[1].topSpacing == 20)

        let memCard1 = ToolResultCard.from(
            tool: "memory_save",
            arguments: ["content": "At eSign UED user covers verification"],
            result: ExecutionResult(requestID: "mem-1", status: .completed, output: ["file": "work.md"])
        )!
        let memCard2 = ToolResultCard.from(
            tool: "memory_save",
            arguments: ["content": "User builds Asky as a SwiftUI macOS assistant"],
            result: ExecutionResult(requestID: "mem-2", status: .completed, output: ["file": "projects.md"])
        )!
        let memoryGroup = ChatResponseGroup(id: "r-mem", items: [
            ChatItem(id: "a-mem", kind: .assistant, text: "已记住。", responseID: "r-mem"),
            ChatItem(id: "t-mem-1", kind: .tool(.completed), text: "调用 memory_save", responseID: "r-mem", resultCard: memCard1),
            ChatItem(id: "t-mem-2", kind: .tool(.completed), text: "调用 memory_save", responseID: "r-mem", resultCard: memCard2)
        ])
        precondition(memoryGroup.content.count == 2, "Expected multiple memory cards in one group to merge into one card")
        precondition(memoryGroup.content.last?.resultCard?.rows.count == 2, "Expected merged memory card to carry both saved entries")
        precondition(resolved[1].itemGroupings == [
            ChatBubbleGrouping(connectsAbove: false, connectsBelow: true),
            ChatBubbleGrouping(connectsAbove: true, connectsBelow: true),
            ChatBubbleGrouping(connectsAbove: true, connectsBelow: false)
        ])
        precondition(resolved[1].itemTopSpacings == [0, 4, 4])
        precondition(resolved[2].topSpacing == 20 && resolved[2].itemGroupings == [ChatBubbleGrouping(connectsAbove: false, connectsBelow: true)])
        precondition(resolved[3].topSpacing == 4 && resolved[3].itemGroupings == [ChatBubbleGrouping(connectsAbove: true, connectsBelow: true)])
        precondition(resolved[4].topSpacing == 4 && resolved[4].itemGroupings == [ChatBubbleGrouping(connectsAbove: true, connectsBelow: false)])
        precondition(resolved[5].topSpacing == 20 && resolved[5].itemGroupings == [.solo], "User bubble after reaction must start a fresh solo group")
        precondition(resolved[6].topSpacing == 20)
        precondition(resolved[6].itemGroupings == [
            .solo,
            ChatBubbleGrouping(connectsAbove: false, connectsBelow: true),
            ChatBubbleGrouping(connectsAbove: true, connectsBelow: true)
        ])
        precondition(resolved[6].itemTopSpacings == [0, 12, 4])
        precondition(resolved[7].topSpacing == 4)
        precondition(resolved[7].itemGroupings == [ChatBubbleGrouping(connectsAbove: true, connectsBelow: true)])
        precondition(resolved[7].typingGrouping == ChatBubbleGrouping(connectsAbove: true, connectsBelow: false))
        precondition(resolved[7].typingTopSpacing == 4)

        // 2. Render in the real AgentWindow in dark & light appearances to verify rendered geometry and visual appearance.
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Bubble chain preview")
        try store.append(conversationID: cid, role: "user", text: "听说谷歌内部跑通了 RSI？")
        try store.append(conversationID: cid, role: "tool_narration", text: "我先查一下这条说法。",
            presentation: MessagePresentation(responseID: "chain-r1"))
        try store.append(conversationID: cid, role: "assistant",
            text: "你听到的那个说法是个被传变形的消息。原始信号是 9 月中旬一个 API 返回截图里出现了「RSI Model LiveRL LE」这种模型名。",
            presentation: MessagePresentation(responseID: "chain-r1"))
        try store.append(conversationID: cid, role: "user", text: "那这个模型名字是真的吗？")
        try store.append(conversationID: cid, role: "user", text: "顺便帮我看一下它和 DeepMind 的关系")
        try store.append(conversationID: cid, role: "user", text: "给老妈发消息说牛排到了")
        try store.append(conversationID: cid, role: "assistant",
            text: "已经给老妈 (139 4667 9235) 准备好草稿了：\n\n> 妈，我给你买的牛排到了，注意查收一下~\n\n你在信息里点一下发送就行。想改措辞的话，直接告诉我。",
            presentation: MessagePresentation(responseID: "chain-r2"))
        try store.append(conversationID: cid, role: "tool", text: "调用 messages_prepare_draft", id: "chain-card-1",
            presentation: MessagePresentation(responseID: "chain-r2", toolName: "messages_prepare_draft", toolStatus: .completed, resultCard: sampleCard1))

        let model = AgentModel(app: app)
        await model.open(cid)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApplication.shared.windows.last { $0.title == "Asky AI" && $0.isVisible }!
        defer { window.orderOut(nil) }

        func textViews(_ node: NSView) -> [NSTextView] {
            (node as? NSTextView).map { [$0] } ?? node.subviews.flatMap(textViews)
        }

        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            window.appearance = NSAppearance(named: appearance)
            try await Task.sleep(for: .milliseconds(600))
            window.contentView?.layoutSubtreeIfNeeded()
            let surface = window.contentView!
            if name == "dark" {
                let views = textViews(surface)
                let narration = views.first { $0.string.contains("我先查一下这条说法") }!
                let reply = views.first { $0.string.contains("被传变形的消息") }!
                let u1 = views.first { $0.string.contains("那这个模型名字是真的吗") }!
                let u2 = views.first { $0.string.contains("顺便帮我看一下") }!
                let nRect = narration.convert(narration.bounds, to: surface)
                let rRect = reply.convert(reply.bounds, to: surface)
                let u1Rect = u1.convert(u1.bounds, to: surface)
                let u2Rect = u2.convert(u2.bounds, to: surface)
                // In AppKit non-flipped surface coordinates, upper bubble has larger minY.
                // Outer bubble gap = text vertical distance - 2 * verticalInset.
                let assistantBubbleGap = (nRect.minY - rRect.maxY) - AgentLayout.messageVerticalInset * 2
                let userBubbleGap = (u1Rect.minY - u2Rect.maxY) - AgentLayout.userMessageVerticalInset * 2
                print(String(format: "Rendered linked gaps: assistant=%.1f pt, user=%.1f pt", assistantBubbleGap, userBubbleGap))
                precondition(abs(assistantBubbleGap - 4) <= 2.5,
                             "Linked assistant bubbles must sit ~4pt apart, got \(assistantBubbleGap)")
                precondition(abs(userBubbleGap - 4) <= 2.5,
                             "Linked user bubbles must sit ~4pt apart, got \(userBubbleGap)")
            }
            let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
            surface.cacheDisplay(in: surface.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/bubble-chain-\(name).png"))
        }
        print("Bubble chain regression passed: unit corner/spacing matrix and real light/dark window geometry")
    }

    private static func toolResultCardsRegression(app: AppModel, capture: Bool = true) async throws {
        var fixedCalendar = Calendar(identifier: .gregorian)
        fixedCalendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        let singleSchedule = ToolResultCard.from(
            tool: "calendar_search_events",
            result: ExecutionResult(
                requestID: "cal-sched-1",
                status: .completed,
                output: [[
                    "id": "ev-birthday",
                    "title": "何瑞兆雪的24岁生日",
                    "start": "2026-11-28T00:00:00+08:00",
                    "allDay": true,
                    "calendar": "生日"
                ]]
            ),
            calendar: fixedCalendar
        )!
        let noteCard = ToolResultCard.from(
            tool: "notes_create",
            arguments: ["title": "asky", "body": "定时任务"],
            result: ExecutionResult(
                requestID: "note-1",
                status: .completed,
                targets: [TargetRef(kind: "note", identifier: "note-1")],
                output: ["id": "note-1", "folder": "iCloud › Notes"],
                readback: ["id": "note-1", "name": "asky"]
            ),
            calendar: fixedCalendar
        )!
        let reminderCard = ToolResultCard.from(
            tool: "reminders_create",
            arguments: [
                "title": "定时任务（内容待定）",
                "notes": "每天 9:00 提醒。具体要做什么还没定，确定后可修改标题或拆成多条提醒。"
            ],
            result: ExecutionResult(
                requestID: "rem-1",
                status: .completed,
                readback: [
                    "id": "rem-1",
                    "title": "定时任务（内容待定）",
                    "due": "2026-11-26T09:00:00+08:00",
                    "list": "提醒"
                ]
            ),
            calendar: fixedCalendar
        )!

        precondition(singleSchedule.headline == "11月28日 周六", "Expected date headline, got \(singleSchedule.headline)")
        precondition(singleSchedule.rows.first?.subtitle == nil, "Expected no gray row subtitle on single-day schedule")
        precondition(noteCard.subtitle == nil, "Expected no folder subtitle on note card")
        precondition(reminderCard.metadata.isEmpty, "Expected no notes metadata on reminder card")

        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Tool result cards preview")
        try store.append(conversationID: cid, role: "user", text: "帮我看看卡片排版")
        let legacySchedule = ToolResultCard(
            id: "cal-sched-legacy",
            kind: .calendarSchedule,
            source: .calendar,
            categoryTitle: "日历日程",
            headline: "1 个日程",
            rows: [
                ToolResultCard.DetailRow(
                    id: "ev-birthday",
                    title: "何瑞兆雪的24岁生日",
                    subtitle: "11月28日 · 生日",
                    trailing: "全天"
                )
            ],
            action: ToolResultCard.Action(kind: .openCalendar, label: "查看日历", target: "2026-11-28T00:00:00+08:00")
        )
        let legacyNote = ToolResultCard(
            id: "note-legacy",
            kind: .note,
            source: .notes,
            categoryTitle: "备忘录",
            headline: "asky",
            title: "定时任务",
            subtitle: "iCloud › Notes",
            action: ToolResultCard.Action(kind: .openNotes, label: "打开备忘录", target: "note-1")
        )
        let legacyReminder = ToolResultCard(
            id: "rem-legacy",
            kind: .reminder,
            source: .reminders,
            categoryTitle: "提醒事项",
            headline: "09:00",
            title: "定时任务（内容待定）",
            subtitle: "11月26日 周四 · 提醒",
            metadata: ["每天 9:00 提醒。具体要做什么还没定，确定后可修改标题或拆成多条提醒。"],
            action: ToolResultCard.Action(kind: .openReminders, label: "查看提醒事项")
        )
        try store.append(conversationID: cid, role: "tool", text: "调用 calendar_search_events", id: "trc-1",
            presentation: MessagePresentation(responseID: "trc-r1", toolName: "calendar_search_events", toolStatus: .completed, resultCard: legacySchedule))
        try store.append(conversationID: cid, role: "tool", text: "调用 notes_create", id: "trc-2",
            presentation: MessagePresentation(responseID: "trc-r2", toolName: "notes_create", toolStatus: .completed, resultCard: legacyNote))
        try store.append(conversationID: cid, role: "tool", text: "调用 reminders_create", id: "trc-3",
            presentation: MessagePresentation(responseID: "trc-r3", toolName: "reminders_create", toolStatus: .completed, resultCard: legacyReminder))

        let model = AgentModel(app: app)
        await model.open(cid)
        let loadedCards = model.items.compactMap(\.resultCard)
        precondition(loadedCards.count == 3, "Expected 3 loaded cards")
        precondition(loadedCards[0].headline == "11月28日 周六" && loadedCards[0].rows.first?.subtitle == nil,
                     "Expected legacy schedule card to normalize on load, got \(loadedCards[0])")
        precondition(loadedCards[1].subtitle == nil, "Expected legacy note folder subtitle to be stripped on load")
        precondition(loadedCards[2].subtitle == "11月26日 周四" && loadedCards[2].metadata.isEmpty,
                     "Expected legacy reminder card to strip default list and notes metadata on load, got \(loadedCards[2])")

        // Verify silent (aiSuggested) memory updates never emit a card, while explicit user requests do.
        let memCid = try store.create(title: "Memory Intent Gate")
        let memModel = AgentModel(app: app)
        await memModel.open(memCid)
        memModel.beginResponse(taskID: "mem-t1")
        memModel.handle(.toolCall(taskID: "mem-t1", ActionRequest(
            requestID: "mem-silent",
            tool: "memory_correct",
            arguments: ["file": "projects.md", "old": "old", "content": "User's Orca Autopilot is his own plugin"],
            origin: .agent(sessionID: memCid),
            intent: .aiSuggested
        )), conversationID: memCid)
        memModel.handle(.toolResult(taskID: "mem-t1", ExecutionResult(
            requestID: "mem-silent",
            status: .completed,
            targets: [TargetRef(kind: "memory", identifier: "projects.md")],
            output: ["corrected": true]
        )), conversationID: memCid)
        let silent = memModel.items.first(where: { $0.id == "mem-silent" })
        precondition(silent?.kind == .tool(.completed) && silent?.resultCard == nil,
                     "Silent (aiSuggested) memory updates must not produce a visible memory card")
        memModel.finishTask(conversationID: memCid)
        memModel.beginResponse(taskID: "mem-t2")
        memModel.handle(.toolCall(taskID: "mem-t2", ActionRequest(
            requestID: "mem-explicit",
            tool: "memory_save",
            arguments: ["file": "MEMORY.md", "content": "User prefers black coffee"],
            origin: .agent(sessionID: memCid),
            intent: .explicitRequest
        )), conversationID: memCid)
        memModel.handle(.toolResult(taskID: "mem-t2", ExecutionResult(
            requestID: "mem-explicit",
            status: .completed,
            targets: [TargetRef(kind: "memory", identifier: "MEMORY.md")],
            output: ["saved": true, "file": "MEMORY.md"]
        )), conversationID: memCid)
        precondition(memModel.items.first(where: { $0.id == "mem-explicit" })?.resultCard?.kind == .memory,
                     "Explicit user-requested memory writes must still produce a memory card")
        memModel.finishTask(conversationID: memCid)
        guard capture else {
            print("Tool result cards passed: legacy normalization and memory intent")
            return
        }
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApplication.shared.windows.last { $0.title == "Asky AI" && $0.isVisible }!
        defer { window.orderOut(nil) }

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            try await Task.sleep(for: .milliseconds(500))
            window.contentView?.layoutSubtreeIfNeeded()
            let surface = window.contentView!
            let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
            surface.cacheDisplay(in: surface.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/tool-result-cards-\(name).png"))
        }
        print("Tool result cards regression passed: captured real light/dark AgentWindow renders")
    }

    private static func streamingTransitionPixels(app: AppModel, scheme: ColorScheme, streaming: Bool) throws {
        let model = AgentModel(app: app)
        let popover = ChatBubblePopoverController()
        let state = TranscriptReplyTransition()
        let waiting = ChatResponseGroup(id: "sample", items: [], isRunning: true)
        let item = ChatItem(id: "reply", kind: .assistant, text: "好", isStreaming: streaming)
        let reply = ChatResponseGroup(id: waiting.id, items: streaming ? [] : [item],
                                      isRunning: streaming, streamingReply: streaming ? [item] : [])
        let dark = scheme == .dark
        let label = (dark ? "dark" : "light") + (streaming ? "-stream" : "-instant")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 72),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        func row(_ group: ChatResponseGroup, _ arrival: TranscriptReplyTransition.ActiveTransition?) -> some View {
            ResponseGroupView(group: group, layout: ChatTranscriptBubbleLayout.resolve([group])[0], model: model,
                              bubblePopover: popover, brandColor: model.brandColor, canDelete: false,
                              formStates: [], arrivalTransition: arrival)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background {
                    // Two pre-blurred desktop tones with the translucent window tint over both.
                    HStack(spacing: 0) {
                        Color(red: 0.36, green: 0.61, blue: 0.84)
                        Color(red: 0.87, green: 0.54, blue: 0.36)
                    }
                    .overlay(Color(nsColor: SolidWindowPalette.windowBackgroundNSColor(isDark: dark))
                        .opacity(dark ? 0.48 : 0.56))
                }
                .environment(\.colorScheme, scheme)
        }
        let host = NSHostingView(rootView: row(waiting, nil))
        window.contentView = host
        defer { window.contentView = nil; state.cancel() }
        func sample(_ name: String) throws -> [Int] {
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible)
            let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: image)
            if let path = ProcessInfo.processInfo.environment["ASKY_TRANSITION_CAPTURES"] {
                try image.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: path).appending(path: "\(label)-\(name).png"))
            }
            var channels: [Int] = []
            for y in image.pixelsHigh / 3 ..< image.pixelsHigh * 2 / 3 {
                for x in image.pixelsWide / 3 ..< image.pixelsWide * 9 / 10 {
                    let pixel = image.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                    for value in [pixel.redComponent, pixel.greenComponent, pixel.blueComponent, pixel.alphaComponent] {
                        channels.append(Int((value * 255).rounded()))
                    }
                }
            }
            return channels
        }
        let reference = try sample("waiting")
        precondition(abs(reference[0] - reference[reference.count - 4]) > 20)
        state.syncInBody(.init(thinkingGroupID: waiting.id, streamingGroupIDs: []))
        state.syncInBody(.init(thinkingGroupID: nil, streamingGroupIDs: streaming ? [reply.id] : []))
        let arrival = state.activeTransition(for: reply, currentThinkingGroupID: nil, isStagingPrepend: false)
        precondition((arrival == nil) == streaming)
        var maximum = 0
        for ms in [0, 16, 45, 95, 105, 150, 220, 325] {
            var sampled = arrival
            sampled?.startedAt = ms == 0 ? .distantFuture : Date().addingTimeInterval(-Double(ms) / 1000)
            host.rootView = row(reply, sampled)
            let current = try sample(String(ms))
            precondition(current.count == reference.count)
            let diff = zip(reference, current).map { abs($0 - $1) }.max()!
            precondition(diff <= 1, "\(label) at \(ms)ms changed the empty row by \(diff)/255")
            maximum = max(maximum, diff)
        }
        print("Transition \(label) max blank channel delta = \(maximum)/255")
    }

    private static func streamingCursorRegression(app: AppModel) {
        let model = AgentModel(app: app)
        let popover = ChatBubblePopoverController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 480),
                                  styleMask: .borderless, backing: .buffered, defer: false)
        func row(_ kind: ChatItem.Kind, _ text: String, streaming: Bool) -> some View {
            let item = ChatItem(id: "bubble", kind: kind, text: text, isStreaming: streaming)
            let group = ChatResponseGroup(id: "turn", items: streaming ? [] : [item],
                                          isRunning: streaming, streamingReply: streaming ? [item] : [])
            return ResponseGroupView(group: group, layout: ChatTranscriptBubbleLayout.resolve([group])[0],
                                     model: model, bubblePopover: popover, brandColor: model.brandColor,
                                     canDelete: false, formStates: [], arrivalTransition: nil)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        var text = "Alpha\n\nBravo"
        let host = NSHostingView(rootView: row(.assistant, text, streaming: true))
        window.contentView = host
        defer { window.contentView = nil }
        func texts(_ view: NSView) -> [ChatSelectableTextView] {
            if let text = view as? ChatSelectableTextView { return [text] }
            return view.subviews.flatMap(texts)
        }

        // Intercept the actual setters (including AppKit's) in this isolated test process.
        // Never change the desktop cursor, clipboard or first responder.
        let setter = class_getInstanceMethod(NSCursor.self, #selector(NSCursor.set))!
        let recorder = class_getInstanceMethod(NSCursor.self, #selector(NSCursor.recordReplyCursor))!
        let getter = class_getClassMethod(NSCursor.self, #selector(getter: NSCursor.current))!
        let initial = class_getClassMethod(NSCursor.self, #selector(NSCursor.initialReplyCursor))!
        method_exchangeImplementations(getter, initial)
        method_exchangeImplementations(setter, recorder)
        var copied = ""
        let originalCopy = ChatSelectionMenu.copyToClipboard
        ChatSelectionMenu.copyToClipboard = { copied = $0; return true }
        defer {
            ChatSelectionMenu.copyToClipboard = originalCopy
            method_exchangeImplementations(setter, recorder)
            method_exchangeImplementations(getter, initial)
            NSCursor.replyWrites.removeAll()
        }
        func check(_ view: ChatSelectableTextView, at point: NSPoint, expected: NSCursor) {
            let event = NSEvent.enterExitEvent(with: .cursorUpdate, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                trackingNumber: 0, userData: nil)!
            let start = NSCursor.replyWrites.count
            view.cursorUpdate(with: event)
            let end = NSCursor.replyWrites.count
            precondition(end > start && NSCursor.replyWrites[start...].allSatisfy { $0 == expected },
                         "Unexpected cursor update at \(point) for \(view.string), expected \(expected): \(NSCursor.replyWrites[start...])")
            ActionArrowCursor.CursorView.refreshCursor(at: point, in: window)
            precondition(NSCursor.replyWrites.count > end && NSCursor.replyWrites[end...].allSatisfy { $0 == expected },
                         "Unexpected deferred cursor writes: \(NSCursor.replyWrites[end...])")
            if view.usesStreamingArrow {
                let move = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 0, pressure: 0)!
                let previous = NSCursor.replyWrites.count
                view.mouseMoved(with: move)
                precondition(NSCursor.replyWrites.count > previous && NSCursor.replyWrites[previous...].allSatisfy { $0 == expected })
            }
        }
        host.layoutSubtreeIfNeeded()
        let first = texts(host).first { $0.string == "Alpha" }!
        let tail = texts(host).first { $0.string == "Bravo" }!
        let selection = first.selectionGroup!
        let pointer = selectionPoint(tail, 1)
        let top = selectionPoint(first, 1)
        let gap = NSPoint(x: pointer.x, y: (first.convert(first.bounds, to: nil).minY + tail.convert(tail.bounds, to: nil).maxY) / 2)
        let initialInvalidations = tail.streamingCursorInvalidations
        selection.beginSelection(in: first, at: top)
        selection.extend(to: selectionPoint(tail, 3))
        tail.copyFeedbackAction = nil
        tail.copy(nil)
        precondition(copied == "lpha\nBra")
        NSCursor.replyWrites.removeAll()
        for _ in 1...120 {
            text.append("字")
            host.rootView = row(.assistant, text, streaming: true)
            host.layoutSubtreeIfNeeded()
            precondition(tail.string == String(text.dropFirst(7)) && tail.selectionGroup === selection)
            precondition(first.isSelectable && tail.isSelectable && first.usesStreamingArrow && tail.usesStreamingArrow)
            tail.resetCursorRects()
            check(tail, at: pointer, expected: .arrow)
            check(first, at: top, expected: .arrow)
            precondition(ActionArrowCursor.CursorView.cursor(at: gap, in: window) == .arrow)
            ActionArrowCursor.CursorView.refreshCursor(at: gap, in: window)
        }
        precondition(NSCursor.replyWrites.allSatisfy { $0 == .arrow })
        precondition(tail.streamingCursorInvalidations == initialInvalidations)
        precondition(tail.selectedContent == copied, "Selection shifted during stream: \(tail.selectedContent)")
        selection.selectAll()
        tail.copyFeedbackAction = nil
        tail.copy(nil)
        precondition(copied == text.replacingOccurrences(of: "\n\n", with: "\n"))
        host.rootView = row(.assistant, text, streaming: false)
        host.layoutSubtreeIfNeeded()
        precondition(!tail.usesStreamingArrow && !first.usesStreamingArrow && tail.selectionGroup === selection)
        precondition(tail.streamingCursorInvalidations == initialInvalidations + 1)
        precondition(tail.selectedContent == copied)
        selection.clear()
        check(tail, at: pointer, expected: .iBeam)
        selection.beginSelection(in: tail, at: selectionPoint(tail, 3))
        selection.extend(to: top)
        first.copyFeedbackAction = nil
        first.copy(nil)
        precondition(copied == "lpha\nBra")
        let narration = "Read [guide](https://example.org) [1](https://example.org/source)"
        host.rootView = row(.toolNarration, narration, streaming: true)
        host.layoutSubtreeIfNeeded()
        let links = texts(host).first { $0.string.contains("guide") }!
        let link = selectionPoint(links, 6)
        var badge = selectionPoint(links, links.textStorage!.length - 1)
        badge.x += 8
        precondition(links.usesStreamingArrow && (links as? ChatSourceTextView)?.hasSourceBadges == true)
        check(links, at: link, expected: .arrow)
        links.setSelectedRange(NSRange(location: 0, length: 4))
        host.rootView = row(.toolNarration, narration, streaming: false)
        host.layoutSubtreeIfNeeded()
        precondition(!links.usesStreamingArrow && links.window === window && links.selectedContent == "Read")
        links.selectionGroup?.clear()
        check(links, at: link, expected: .pointingHand)
        check(links, at: badge, expected: .arrow)
        // Exercise the text view's own fallback while the SwiftUI background is absent.
        final class Probe: ChatSelectableTextView {
            var registered: [NSCursor] = []
            override func addCursorRect(_ rect: NSRect, cursor: NSCursor) {
                registered.append(cursor)
                super.addCursorRect(rect, cursor: cursor)
            }
        }
        let probe = Probe(frame: window.contentView!.bounds)
        probe.isEditable = false
        probe.isSelectable = true
        probe.string = "Text"
        window.contentView = probe
        probe.usesStreamingArrow = true
        probe.registered.removeAll()
        probe.resetCursorRects()
        precondition(probe.registered == [.arrow])
        let point = selectionPoint(probe, 1)
        check(probe, at: point, expected: .arrow)
        let overlay = ActionArrowCursor.CursorView(cursor: .pointingHand)
        overlay.frame = probe.bounds
        probe.addSubview(overlay)
        check(probe, at: point, expected: .pointingHand)
        overlay.removeFromSuperview()
        probe.usesStreamingArrow = false
        check(probe, at: point, expected: .iBeam)
        precondition(!window.isVisible)
        print("120 streaming updates passed, zero I-beam writes and repeated invalidations, native text/link/badge cursors and copy restored")
    }

    private static func checkReplyArrival() {
        for reduced in [false, true] {
            let duration = ReplyArrivalTransitionFrame.duration(reduceMotion: reduced)
            var last = ReplyArrivalTransitionFrame.evaluate(elapsed: 0, reduceMotion: reduced)
            precondition(last.replyOpacity > 0 && last.replyOpacity < 1 && abs(last.replyOffsetX) <= 3)
            for step in 1...40 {
                let frame = ReplyArrivalTransitionFrame.evaluate(elapsed: duration * (Double(step) / 40),
                                                                 reduceMotion: reduced)
                precondition(frame.replyOpacity >= last.replyOpacity && frame.replyOpacity <= 1)
                precondition(frame.replyOffsetX >= last.replyOffsetX && frame.replyOffsetX <= 0)
                if reduced { precondition(frame.replyOffsetX == 0) }
                last = frame
            }
            precondition(last == .settled)
        }

        let state = TranscriptReplyTransition()
        let waiting = TranscriptReplyTransition.Phase(thinkingGroupID: "live", streamingGroupIDs: [])
        let item = ChatItem(id: "reply", kind: .assistant, text: "好")
        let done = ChatResponseGroup(id: "live", items: [item])
        func arrival(_ group: ChatResponseGroup) -> TranscriptReplyTransition.ActiveTransition? {
            state.activeTransition(for: group, currentThinkingGroupID: nil, isStagingPrepend: false)
        }
        func commit(_ group: ChatResponseGroup) {
            state.commitIfNeeded(currentThinkingGroupID: nil, groups: [group],
                                 isStagingPrepend: false, reduceMotion: false)
        }
        precondition(arrival(done) == nil)
        for stream in [ChatResponseGroup(id: "live", items: [], streamingReply: [item]),
                       ChatResponseGroup(id: "live", items: [item], streamingHiddenIDs: [item.id])] {
            for scenario in 0...3 {
                state.resetForConversationSwitch(waiting)
                if scenario == 1 || scenario == 2 { precondition(arrival(done) != nil) }
                if scenario == 2 { commit(done); precondition(state.active != nil) }
                if scenario != 3 {
                    state.syncInBody(.init(thinkingGroupID: nil, streamingGroupIDs: [stream.id]))
                    precondition(arrival(stream) == nil)
                }
                // The stream can disappear before onChange, or arrive without a pending frame.
                commit(scenario == 0 ? done : stream)
                precondition(state.active == nil && arrival(done) == nil)
                state.syncInBody(waiting)
                commit(done)
                precondition(state.active == nil && arrival(done) == nil)
            }
        }
        state.resetForConversationSwitch(waiting)
        precondition(state.activeTransition(for: done, currentThinkingGroupID: nil, isStagingPrepend: true) == nil)
        let frame = arrival(done)!
        let next = ChatResponseGroup(id: "next", items: [], isRunning: true)
        state.commitIfNeeded(currentThinkingGroupID: next.id, groups: [done, next],
                             isStagingPrepend: false, reduceMotion: false)
        precondition(state.active?.token == frame.token)
        precondition(arrival(ChatResponseGroup(id: next.id, items: [item]))?.groupID == next.id)
        state.cancel()
        precondition(state.active == nil)
    }

    static func replyTransitionRegression(app: AppModel, capturePrefix: String?) async throws {
        checkReplyArrival()
        // 3. Real-window verification in light & dark modes + multiple reply content forms.
        let model = AgentModel(app: app)
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "气泡切换动画")
        try store.append(conversationID: cid, role: "user", text: "你好")
        await model.open(cid)
        model.beginResponse(taskID: "reply-transition-1", now: Date())
        model.handle(.taskState(taskID: "reply-transition-1", .running), conversationID: cid)

        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApplication.shared.windows.first { $0.title == "Asky AI" }!
        defer { window.orderOut(nil) }
        window.appearance = NSAppearance(named: .aqua)

        func snapshot() -> NSBitmapImageRep {
            let view = window.contentView!
            view.layoutSubtreeIfNeeded()
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }

        func writeSnapshot(_ rep: NSBitmapImageRep, suffix: String) throws {
            guard let capturePrefix else { return }
            if let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: URL(filePath: "\(capturePrefix)-\(suffix).png"))
            }
        }

        func meanDiff(
            _ a: NSBitmapImageRep,
            _ b: NSBitmapImageRep,
            xFraction: ClosedRange<CGFloat> = 0...0.72,
            yFraction: ClosedRange<CGFloat>
        ) -> Double {
            let y0 = max(0, Int(CGFloat(a.pixelsHigh) * yFraction.lowerBound))
            let y1 = min(a.pixelsHigh, Int(CGFloat(a.pixelsHigh) * yFraction.upperBound))
            let x0 = max(0, Int(CGFloat(a.pixelsWide) * xFraction.lowerBound))
            let x1 = min(a.pixelsWide, Int(CGFloat(a.pixelsWide) * xFraction.upperBound))
            var total = 0.0
            var count = 0
            for y in stride(from: y0, to: y1, by: 2) {
                for x in stride(from: x0, to: x1, by: 2) {
                    guard let ca = a.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                          let cb = b.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    total += abs(ca.redComponent - cb.redComponent)
                        + abs(ca.greenComponent - cb.greenComponent)
                        + abs(ca.blueComponent - cb.blueComponent)
                    count += 3
                }
            }
            return total / Double(max(count, 1))
        }

        func textViews(_ node: NSView) -> [NSTextView] {
            (node as? NSTextView).map { [$0] } ?? node.subviews.flatMap(textViews)
        }

        try await Task.sleep(for: .milliseconds(350))
        let thinkingRep = snapshot()
        try writeSnapshot(thinkingRep, suffix: "thinking")

        let reply = "你好，今天想让我做点什么？<asky-split/>我可以帮你查资料、整理日程，或者处理本地文件<asky-split/>直接告诉我你现在最想推进的事情就行"
        model.handle(.textDelta(taskID: "reply-transition-1", reply), conversationID: cid)
        model.handle(.message(taskID: "reply-transition-1", reply), conversationID: cid)
        model.handle(.taskState(taskID: "reply-transition-1", .completed), conversationID: cid)
        model.finishTask(conversationID: cid)

        try await Task.sleep(for: .milliseconds(45))
        let exitRep = snapshot()
        try writeSnapshot(exitRep, suffix: "typing-exit")

        try await Task.sleep(for: .milliseconds(75))
        let arrivedRep = snapshot()
        try writeSnapshot(arrivedRep, suffix: "arrived")

        try await Task.sleep(for: .milliseconds(360))
        for _ in 0..<450 where !model.replyStream.visible.isEmpty || !model.replyStream.hiddenItemIDs.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let settledRep = snapshot()
        try writeSnapshot(settledRep, suffix: "settled")

        // User bubble ("你好") on the top-right must remain completely steady during typing-exit and arrived.
        let userBubbleRegion: ClosedRange<CGFloat> = 0.09...0.18
        let userExitDiff = meanDiff(thinkingRep, exitRep, xFraction: 0.72...1.0, yFraction: userBubbleRegion)
        let userArrivedDiff = meanDiff(thinkingRep, arrivedRep, xFraction: 0.72...1.0, yFraction: userBubbleRegion)
        print(String(format: "User bubble stability diffs: exit=%.5f arrived=%.5f", userExitDiff, userArrivedDiff))
        precondition(userExitDiff < 0.001 && userArrivedDiff < 0.001,
                     "Preceding user bubble must never be veiled or disturbed during reply transition: exit=\(userExitDiff), arrived=\(userArrivedDiff)")

        precondition(!model.isRunning)
        let assistantTexts = model.items.filter { $0.kind == .assistant }.map(\.text)
        precondition(assistantTexts.count == 3, "Expected 3 split bubbles, got \(assistantTexts.count)")

        let replyRegion: ClosedRange<CGFloat> = 0.18...0.45
        let arrivedVsSettled = meanDiff(arrivedRep, settledRep, yFraction: replyRegion)
        let arrivedVsThinking = meanDiff(arrivedRep, thinkingRep, yFraction: replyRegion)
        let exitVsSettled = meanDiff(exitRep, settledRep, yFraction: replyRegion)
        print(String(format: "Reply transition pixel diffs (light): exitVsSettled=%.4f arrivedVsSettled=%.4f arrivedVsThinking=%.4f",
                     exitVsSettled, arrivedVsSettled, arrivedVsThinking))
        precondition(meanDiff(thinkingRep, settledRep, yFraction: replyRegion) > 0.002)

        // Verify linked split-bubble spacing (~4 pt) after settle.
        let surface = window.contentView!
        let views = textViews(surface)
        let b1 = views.first { $0.string.contains("今天想让我做点什么") }!
        let b2 = views.first { $0.string.contains("我可以帮你查资料") }!
        let b3 = views.first { $0.string.contains("直接告诉我") }!
        let r1 = b1.convert(b1.bounds, to: surface)
        let r2 = b2.convert(b2.bounds, to: surface)
        let r3 = b3.convert(b3.bounds, to: surface)
        let gap12 = (r1.minY - r2.maxY) - AgentLayout.messageVerticalInset * 2
        let gap23 = (r2.minY - r3.maxY) - AgentLayout.messageVerticalInset * 2
        precondition(abs(gap12 - 4) <= 2.5 && abs(gap23 - 4) <= 2.5,
                     "Split bubbles must keep ~4pt linked spacing after transition: gap12=\(gap12), gap23=\(gap23)")

        // 4. Dark appearance + tool card + generated file card + notice/error forms.
        window.appearance = NSAppearance(named: .darkAqua)
        let darkCid = try store.create(title: "暗色与多种回复形态")
        try store.append(conversationID: darkCid, role: "user", text: "帮我建一个备忘录和文件")
        await model.open(darkCid)
        model.beginResponse(taskID: "reply-transition-dark", now: Date())
        model.handle(.taskState(taskID: "reply-transition-dark", .running), conversationID: darkCid)
        try await Task.sleep(for: .milliseconds(250))
        let darkThinkingRep = snapshot()
        try writeSnapshot(darkThinkingRep, suffix: "dark-thinking")

        let generatedTmp = FileManager.default.temporaryDirectory.appending(path: "Asky-transition-\(UUID().uuidString).md")
        try "# Transition Report\nSmooth dark mode arrival".write(to: generatedTmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: generatedTmp) }

        model.handle(.toolCall(taskID: "reply-transition-dark", ActionRequest(
            requestID: "tr-note",
            tool: "notes_create",
            arguments: .object(["title": .string("过渡测试"), "body": .string("内容")]),
            origin: .agent(sessionID: darkCid),
            intent: .explicitRequest
        )), conversationID: darkCid)
        model.handle(.toolResult(taskID: "reply-transition-dark", ExecutionResult(
            requestID: "tr-note",
            status: .completed,
            targets: [TargetRef(kind: "note", identifier: "n-1")],
            output: .object(["id": .string("n-1"), "folder": .string("iCloud › Notes")]),
            readback: .object(["id": .string("n-1"), "name": .string("过渡测试")])
        )), conversationID: darkCid)
        model.handle(.toolCall(taskID: "reply-transition-dark", ActionRequest(
            requestID: "tr-file",
            tool: "file_create",
            arguments: .object([:]),
            origin: .agent(sessionID: darkCid),
            intent: .explicitRequest
        )), conversationID: darkCid)
        model.handle(.toolResult(taskID: "reply-transition-dark", ExecutionResult(
            requestID: "tr-file",
            status: .completed,
            output: .object([
                "path": .string(generatedTmp.path),
                "fileName": .string(generatedTmp.lastPathComponent),
                "byteSize": .number(42),
                "managed": .bool(false)
            ])
        )), conversationID: darkCid)
        model.handle(.message(taskID: "reply-transition-dark", "已经为你创建好备忘录并生成了 Markdown 文档"), conversationID: darkCid)
        model.handle(.taskState(taskID: "reply-transition-dark", .completed), conversationID: darkCid)
        model.finishTask(conversationID: darkCid)

        try await Task.sleep(for: .milliseconds(45))
        let darkExitRep = snapshot()
        try writeSnapshot(darkExitRep, suffix: "dark-typing-exit")
        try await Task.sleep(for: .milliseconds(75))
        let darkArrivedRep = snapshot()
        try writeSnapshot(darkArrivedRep, suffix: "dark-arrived")
        try await Task.sleep(for: .milliseconds(360))
        let darkSettledRep = snapshot()
        try writeSnapshot(darkSettledRep, suffix: "dark-settled")

        let darkExitVsSettled = meanDiff(darkExitRep, darkSettledRep, yFraction: 0.18...0.75)
        let darkArrivedVsSettled = meanDiff(darkArrivedRep, darkSettledRep, yFraction: 0.18...0.75)
        print(String(format: "Reply transition pixel diffs (dark): exitVsSettled=%.4f arrivedVsSettled=%.4f",
                     darkExitVsSettled, darkArrivedVsSettled))
        precondition(meanDiff(darkThinkingRep, darkSettledRep, yFraction: 0.18...0.75) > 0.002)

        // Single-bubble reply + cancelled (.notice) and failed (.error) completions must transition and settle cleanly.
        model.beginResponse(taskID: "reply-transition-single", now: Date())
        model.handle(.message(taskID: "reply-transition-single", "单条简短回复测试"), conversationID: darkCid)
        model.handle(.taskState(taskID: "reply-transition-single", .completed), conversationID: darkCid)
        model.finishTask(conversationID: darkCid)
        try await Task.sleep(for: .milliseconds(380))
        precondition(model.items.contains { $0.kind == .assistant && $0.responseID == "reply-transition-single" },
                     "Expected single assistant reply bubble")

        model.beginResponse(taskID: "reply-transition-notice", now: Date())
        model.handle(.taskState(taskID: "reply-transition-notice", .cancelled), conversationID: darkCid)
        model.finishTask(conversationID: darkCid)
        try await Task.sleep(for: .milliseconds(380))
        precondition(model.items.contains { $0.kind == .notice && $0.responseID == "reply-transition-notice" },
                     "Expected cancelled .notice bubble")

        model.beginResponse(taskID: "reply-transition-error", now: Date())
        model.handle(.error(taskID: "reply-transition-error", "网络请求超时，请稍后重试"), conversationID: darkCid)
        model.handle(.taskState(taskID: "reply-transition-error", .failed), conversationID: darkCid)
        model.finishTask(conversationID: darkCid)
        try await Task.sleep(for: .milliseconds(320))
        precondition(model.items.contains { $0.kind == .error && $0.responseID == "reply-transition-error" },
                     "Expected failed .error bubble")

        // 5. Scrollable transcript: long reply stays anchored at first reply start and manual scroll takes over.
        let longCid = try store.create(title: "长回复滚动衔接")
        for idx in 1...10 {
            try store.append(conversationID: longCid, role: "user", text: "历史提问 \(idx)：验证长对话与过渡动画的滚动对齐衔接。")
            try store.append(conversationID: longCid, role: "assistant", text: "历史回复 \(idx)：这是一段包含多行文字的历史内容，确保对话区域已经超出视口并处于可滚动状态。")
        }
        try store.append(conversationID: longCid, role: "user", text: "请给我一篇很长的回复")
        await model.open(longCid)
        model.beginResponse(taskID: "reply-transition-long", now: Date())
        model.handle(.taskState(taskID: "reply-transition-long", .running), conversationID: longCid)
        try await Task.sleep(for: .milliseconds(350))

        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.contentSize.height > 200 { return scroll }
            return view.subviews.compactMap(findScroll).first
        }
        func findReplyMarker(_ view: NSView, id: String) -> NSView? {
            if view.identifier?.rawValue == "transcript-reply-" + id { return view }
            return view.subviews.compactMap { findReplyMarker($0, id: id) }.first
        }
        let scroll = findScroll(window.contentView!)!
        let minYBeforeLong = scroll.contentView.bounds.minY
        let longAnswer = (1...50).map { "第 \($0) 段：用于验证过渡动画与平滑滚动对齐协同工作，长回复完成后保持停留在首条回复顶部。" }.joined(separator: "\n\n")
        model.handle(.message(taskID: "reply-transition-long", longAnswer), conversationID: longCid)
        model.handle(.taskState(taskID: "reply-transition-long", .completed), conversationID: longCid)
        model.finishTask(conversationID: longCid)
        try await Task.sleep(for: .milliseconds(650))
        window.contentView!.layoutSubtreeIfNeeded()

        let maxYAfterLong = max(0, (scroll.documentView?.bounds.height ?? 0) - scroll.contentView.bounds.height)
        precondition(maxYAfterLong > scroll.contentView.bounds.height, "Long reply must overflow viewport")
        precondition(scroll.contentView.bounds.minY > minYBeforeLong + 120,
                     "Long reply must scroll down to reveal the reply start instead of staying buried below the composer: before=\(minYBeforeLong), after=\(scroll.contentView.bounds.minY)")
        precondition(scroll.contentView.bounds.minY < maxYAfterLong - 120,
                     "Long reply must remain anchored near reply start rather than scrolling to bottom: minY=\(scroll.contentView.bounds.minY), maxY=\(maxYAfterLong)")
        if let longReplyID = model.items.last(where: { $0.kind == .assistant && $0.responseID == "reply-transition-long" })?.id,
           let marker = findReplyMarker(window.contentView!, id: longReplyID) {
            let rect = scroll.contentView.convert(marker.bounds, from: marker)
            let expectedTopInset = AgentLayout.headerHeight + 12 + AgentLayout.messageVerticalInset
            precondition(abs(rect.minY - scroll.contentView.bounds.minY - expectedTopInset) <= 2,
                         "Long reply start must align near top inset: offset=\(rect.minY - scroll.contentView.bounds.minY), expected=\(expectedTopInset)")
        }

        // Settling back at the bottom while waiting for a reply (e.g., nudging at bottom or returning after
        // checking an earlier bubble) must resume following so the completed reply is revealed instead of hidden.
        try store.append(conversationID: longCid, role: "user", text: "503 是什么系统故障")
        await model.open(longCid)
        model.beginResponse(taskID: "reply-transition-bottom-resume", now: Date())
        model.handle(.taskState(taskID: "reply-transition-bottom-resume", .running), conversationID: longCid)
        try await Task.sleep(for: .milliseconds(350))
        let waitingBottomY = scroll.contentView.bounds.minY
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, waitingBottomY - 120)))
        scroll.reflectScrolledClipView(scroll.contentView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: waitingBottomY))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await Task.sleep(for: .milliseconds(80))

        let reply503 = (1...14).map { "第 \($0) 条：503 Service Unavailable 表示服务暂时不可用，输出完成后应当正常露出内容。" }.joined(separator: "\n\n")
        model.handle(.message(taskID: "reply-transition-bottom-resume", reply503), conversationID: longCid)
        model.handle(.taskState(taskID: "reply-transition-bottom-resume", .completed), conversationID: longCid)
        model.finishTask(conversationID: longCid)
        try await Task.sleep(for: .milliseconds(650))
        window.contentView!.layoutSubtreeIfNeeded()
        precondition(scroll.contentView.bounds.minY > waitingBottomY + 120,
                     "Returning to the bottom while waiting must resume reply following: before=\(waitingBottomY), after=\(scroll.contentView.bounds.minY)")

        // Staying scrolled away from the bottom while waiting must still preserve reading position when the reply finishes.
        try store.append(conversationID: longCid, role: "user", text: "保持上翻阅读不抢滚动")
        await model.open(longCid)
        model.beginResponse(taskID: "reply-transition-stay-up", now: Date())
        model.handle(.taskState(taskID: "reply-transition-stay-up", .running), conversationID: longCid)
        try await Task.sleep(for: .milliseconds(350))
        let stayUpTarget = max(0, scroll.contentView.bounds.minY - 220)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: stayUpTarget))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await Task.sleep(for: .milliseconds(80))
        model.handle(.message(taskID: "reply-transition-stay-up", reply503), conversationID: longCid)
        model.handle(.taskState(taskID: "reply-transition-stay-up", .completed), conversationID: longCid)
        model.finishTask(conversationID: longCid)
        try await Task.sleep(for: .milliseconds(550))
        precondition(abs(scroll.contentView.bounds.minY - stayUpTarget) < 2,
                     "Staying scrolled up while waiting must preserve reading position: expected=\(stayUpTarget), actual=\(scroll.contentView.bounds.minY)")

        // Manual scroll must immediately take over and keep reading position steady on subsequent replies.
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        let manualY = max(0, scroll.contentView.bounds.minY - 120)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: manualY))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await Task.sleep(for: .milliseconds(150))
        let pinnedBeforeFollowup = scroll.contentView.bounds.minY
        model.beginResponse(taskID: "reply-transition-long-followup", now: Date())
        model.handle(.message(taskID: "reply-transition-long-followup", "后续回复不应抢占用户手动滚动位置"), conversationID: longCid)
        model.handle(.taskState(taskID: "reply-transition-long-followup", .completed), conversationID: longCid)
        model.finishTask(conversationID: longCid)
        try await Task.sleep(for: .milliseconds(450))
        precondition(abs(scroll.contentView.bounds.minY - pinnedBeforeFollowup) < 2,
                     "Manual reading position must stay preserved during later reply transitions: before=\(pinnedBeforeFollowup), after=\(scroll.contentView.bounds.minY)")

        // 6. Reopening a historical conversation must NOT trigger the live arrival transition.
        window.appearance = NSAppearance(named: .aqua)
        await model.open(cid)
        try await Task.sleep(for: .milliseconds(60))
        let reopenEarlyRep = snapshot()
        try await Task.sleep(for: .milliseconds(320))
        let reopenSettledRep = snapshot()
        let reopenDiff = meanDiff(reopenEarlyRep, reopenSettledRep, yFraction: replyRegion)
        precondition(reopenDiff < 0.001,
                     "Reopening a historical conversation must stay steady without playing arrival transition, diff=\(reopenDiff)")

        print("Reply transition regression passed: unit curve/state checks, light split bubbles (gap12=\(String(format: "%.1f", gap12)), gap23=\(String(format: "%.1f", gap23))), dark tool+file cards, single/notice/error bubbles, long-reply scroll alignment + manual takeover, and steady history reopen (diff=\(String(format: "%.5f", reopenDiff)))")
    }

    static func wideWindowLayoutRegression(app: AppModel, capturePrefix: String?) async throws {
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Wide window layout")
        let formText = """
        请补充会议信息：

        ```asky-form
        {"title":"会议安排","fields":[{"id":"title","label":"会议名称","type":"text","required":true},{"id":"duration","label":"会议时长","type":"radio","required":true,"options":["30 分钟","60 分钟"]}]}
        ```
        """
        let longUserText = "这是一条较长的用户消息，用来确认在默认 560pt 宽度与更宽的 960pt 窗口中，用户消息气泡保持与默认窗口完全一致的最大宽度，并且在更宽窗口中自然错开。"
        try store.append(conversationID: cid, role: "user", text: "你好", id: "wl-u-short",
            presentation: MessagePresentation(responseID: "wl-r1"))
        try store.append(conversationID: cid, role: "assistant", text: "你好！", id: "wl-a-short",
            presentation: MessagePresentation(responseID: "wl-r1"))
        try store.append(conversationID: cid, role: "user", text: longUserText, id: "wl-u-long",
            presentation: MessagePresentation(responseID: "wl-r2"))
        try store.append(conversationID: cid, role: "assistant", text: formText, id: "wl-a-form",
            presentation: MessagePresentation(responseID: "wl-r2"))

        let model = AgentModel(app: app)
        await model.open(cid)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        guard let window = NSApplication.shared.windows.last(where: { $0.title == "Asky AI" && $0.isVisible }),
              let surface = window.contentView else {
            preconditionFailure("Expected visible Asky AI window")
        }
        defer { window.orderOut(nil) }
        window.appearance = NSAppearance(named: .darkAqua)

        func findView(in root: NSView, id: String) -> NSView? {
            if root.identifier?.rawValue == id { return root }
            for child in root.subviews {
                if let found = findView(in: child, id: id) { return found }
            }
            return nil
        }

        func findComposerScroll(in root: NSView) -> NSScrollView? {
            if let tv = root as? NSTextView, tv.isEditable, let scroll = tv.enclosingScrollView {
                return scroll
            }
            for child in root.subviews {
                if let found = findComposerScroll(in: child) { return found }
            }
            return nil
        }

        func frameInSurface(_ view: NSView) -> CGRect {
            surface.convert(view.bounds, from: view)
        }

        func capture(_ suffix: String) throws {
            guard let capturePrefix else { return }
            surface.layoutSubtreeIfNeeded()
            if let rep = surface.bitmapImageRepForCachingDisplay(in: surface.bounds) {
                surface.cacheDisplay(in: surface.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try png.write(to: URL(filePath: "\(capturePrefix)-\(suffix).png"))
                }
            }
        }

        // 1. Default 560pt window
        try await Task.sleep(for: .milliseconds(500))
        surface.layoutSubtreeIfNeeded()
        guard let uShortView = findView(in: surface, id: "transcript-reply-wl-u-short"),
              let aShortView = findView(in: surface, id: "transcript-reply-wl-a-short"),
              let uLongView = findView(in: surface, id: "transcript-reply-wl-u-long"),
              let aFormView = findView(in: surface, id: "transcript-reply-wl-a-form"),
              let composerScroll = findComposerScroll(in: surface) else {
            preconditionFailure("Missing expected transcript or composer views in default window")
        }

        let uShort560 = frameInSurface(uShortView)
        let aShort560 = frameInSurface(aShortView)
        let uLong560 = frameInSurface(uLongView)
        let aForm560 = frameInSurface(aFormView)
        let composer560 = frameInSurface(composerScroll)
        try capture("560")

        // Verify compact short bubbles do not stretch to max width
        precondition(uShort560.width < 120, "Short user bubble stretched in 560pt window: \(uShort560)")
        precondition(aShort560.width < 120, "Short assistant bubble stretched in 560pt window: \(aShort560)")

        // 2. Wider 960pt window (> 600pt content cap)
        window.maxSize = NSSize(width: 1400, height: 1000)
        window.setContentSize(NSSize(width: 960, height: 680))
        try await Task.sleep(for: .milliseconds(500))
        surface.layoutSubtreeIfNeeded()

        let uShort960 = frameInSurface(uShortView)
        let aShort960 = frameInSurface(aShortView)
        let uLong960 = frameInSurface(uLongView)
        let aForm960 = frameInSurface(aFormView)
        let composer960 = frameInSurface(composerScroll)
        try capture("960")

        // Content column is capped at 600pt and centered inside 960pt -> column is [180, 780].
        // Composer scroll has 4pt horizontal padding inside Composer (width ~= 600 - 8 = 592).
        precondition(abs(composer960.midX - 480) < 2,
                     "Composer should be centered in 960pt window, got midX=\(composer960.midX)")
        precondition(composer960.width > AgentLayout.contentMaxWidth - 20 && composer960.width <= AgentLayout.contentMaxWidth,
                     "Composer width should cap at ~\(Int(AgentLayout.contentMaxWidth))pt in 960pt window, got \(composer960.width) (was \(composer560.width))")

        // Long user & assistant bubbles must preserve their default-window widths.
        precondition(abs(aForm960.width - aForm560.width) < 1.5,
                     "Assistant form bubble width changed on wide window: 560=\(aForm560.width), 960=\(aForm960.width)")
        precondition(abs(uLong960.width - uLong560.width) < 1.5,
                     "User long bubble width changed on wide window: 560=\(uLong560.width), 960=\(uLong960.width)")

        // Short bubbles stay compact.
        precondition(uShort960.width < 120 && aShort960.width < 120,
                     "Short bubbles stretched on wide window: user=\(uShort960.width), assistant=\(aShort960.width)")

        // Assistant aligns to left edge of centered 600pt column (180 + 16 = 196);
        // User aligns to right edge of centered 600pt column (780 - 16 = 764).
        let expectedAssistantMinX = (960 - AgentLayout.contentMaxWidth) / 2 + AgentLayout.messageHorizontalInset
        let expectedUserMaxX = (960 + AgentLayout.contentMaxWidth) / 2 - AgentLayout.messageHorizontalInset
        precondition(abs(aForm960.minX - expectedAssistantMinX) < 2,
                     "Assistant bubble should align to centered \(Int(AgentLayout.contentMaxWidth))pt column leading edge (\(expectedAssistantMinX)), got \(aForm960.minX)")
        precondition(abs(uLong960.maxX - expectedUserMaxX) < 2,
                     "User bubble should align to centered \(Int(AgentLayout.contentMaxWidth))pt column trailing edge (\(expectedUserMaxX)), got \(uLong960.maxX)")

        // Bubbles stagger further apart horizontally on wide window compared to 560pt window.
        let stagger560 = uLong560.minX - aForm560.minX
        let stagger960 = uLong960.minX - aForm960.minX
        let expectedStaggerDelta = AgentLayout.contentMaxWidth - AgentLayout.defaultContentWidth
        precondition(stagger960 > stagger560 + expectedStaggerDelta - 10,
                     "Expected bubbles to stagger wider in 960pt window: 560=\(stagger560), 960=\(stagger960)")

        print("Wide window layout regression passed: composer=\(composer560.width)->\(composer960.width)@midX=\(composer960.midX), assistantForm=\(aForm560.width)->\(aForm960.width)@minX=\(aForm960.minX), userLong=\(uLong560.width)->\(uLong960.width)@maxX=\(uLong960.maxX), stagger=\(stagger560)->\(stagger960)")
    }

    private static func liquidGlassToggleRegression(
        app: AppModel,
        model: AgentModel,
        application: NSApplication
    ) async throws {
        let originalLiquidGlass = app.preferences.liquidGlass
        defer { app.preferences.liquidGlass = originalLiquidGlass }

        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { descendants($0) }
        }
        func hasBehindWindowBlur(_ view: NSView) -> Bool {
            descendants(view).contains {
                ($0 as? NSVisualEffectView)?.blendingMode == .behindWindow
            }
        }
        func hasForegroundGlassLayer(_ view: NSView) -> Bool {
            func hasGlassLayer(_ layer: CALayer) -> Bool {
                let name = String(describing: type(of: layer))
                if name.contains("Glass") || name.contains("SDF") { return true }
                return (layer.sublayers ?? []).contains(where: hasGlassLayer)
            }
            return descendants(view).contains { subview in
                if #available(macOS 26, *), subview is NSGlassEffectView { return true }
                if let layer = subview.layer, hasGlassLayer(layer) { return true }
                return false
            }
        }
        func assertNativeSurface(_ window: NSWindow, expectedRadius: CGFloat, circular: Bool) {
            guard #available(macOS 26, *), WindowSurface.usesNativeGlass else { return }
            guard let glass = window.contentView as? GlassSurfaceView else {
                fatalError("Expected GlassSurfaceView after enabling Liquid Glass, got \(String(describing: window.contentView))")
            }
            precondition(glass.cornerRadius == expectedRadius, "Unexpected glass cornerRadius: \(glass.cornerRadius)")
            precondition(glass.layer?.cornerRadius == expectedRadius && glass.layer?.masksToBounds == true,
                         "Glass layer clipping mismatch")
            let expectedCurve: CALayerCornerCurve = circular ? .circular : .continuous
            precondition(glass.layer?.cornerCurve == expectedCurve, "Glass cornerCurve mismatch")
            precondition(!hasBehindWindowBlur(glass),
                         "Legacy behind-window NSVisualEffectView must be removed when Liquid Glass is enabled")
        }
        func assertLegacySurface(_ window: NSWindow, expectedRadius: CGFloat, circular: Bool, expectBlur: Bool = true) {
            guard let legacy = window.contentView as? LegacySurfaceContainerView else {
                fatalError("Expected LegacySurfaceContainerView when Liquid Glass is disabled, got \(String(describing: window.contentView))")
            }
            precondition(legacy.layer?.cornerRadius == expectedRadius && legacy.layer?.masksToBounds == true,
                         "Legacy layer clipping mismatch: radius=\(String(describing: legacy.layer?.cornerRadius))")
            let expectedCurve: CALayerCornerCurve = circular ? .circular : .continuous
            precondition(legacy.layer?.cornerCurve == expectedCurve, "Legacy cornerCurve mismatch")
            if expectBlur {
                precondition(hasBehindWindowBlur(legacy),
                             "Legacy surface must render behind-window NSVisualEffectView blur")
            }
        }

        let opaqueAccessibility = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

        // Scenario 1: AI chat window keeps its frosted backdrop and foreground Liquid Glass controls
        // regardless of whether the Liquid Glass setting is OFF or ON.
        app.preferences.liquidGlass = false
        precondition(SurfaceCompatibility.usesLegacyWindowMaterial,
                     "Window backdrop should switch to legacy frosted material when Liquid Glass setting is OFF")
        precondition(!WindowSurface.usesNativeGlass,
                     "WindowSurface.usesNativeGlass should be false when Liquid Glass setting is OFF")
        if #available(macOS 26, *), !SurfaceCompatibility.useMacOS14Compatibility,
           !CommandLine.arguments.contains("--preview-legacy-material") {
            precondition(SurfaceCompatibility.supportsLiquidGlass,
                         "Foreground Liquid Glass capability must stay enabled when the backdrop setting is OFF")
        }
        let id = try ConversationStore(app.store).create(title: "Liquid Glass toggle regression")
        try ConversationStore(app.store).append(conversationID: id, role: "user", text: "测试关闭后再开启液态玻璃")
        try ConversationStore(app.store).append(conversationID: id, role: "assistant", text: "关闭液态玻璃时前景按钮仍应保持液态玻璃。")
        await model.open(id)

        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.prewarmIfNeeded()
        guard let chatWindow = application.windows.first(where: { $0.title == "Asky AI" }) else {
            fatalError("Missing AI chat window")
        }
        chatWindow.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        chatWindow.orderBack(nil)
        defer { chatWindow.close() }
        try await Task.sleep(for: .milliseconds(250))

        guard let chatFrosted = chatWindow.contentView as? FrostedSurfaceContainerView,
              let chatHost = chatFrosted.hostedContent else {
            fatalError("AI chat window must use FrostedSurfaceContainerView regardless of Liquid Glass setting")
        }
        if #available(macOS 26, *), SurfaceCompatibility.supportsLiquidGlass, !opaqueAccessibility {
            precondition(hasForegroundGlassLayer(chatHost),
                         "AI chat foreground controls must keep Liquid Glass when the backdrop setting is OFF")
        }

        app.preferences.liquidGlass = true
        try await Task.sleep(for: .milliseconds(200))
        precondition(chatWindow.contentView === chatFrosted && chatFrosted.hostedContent === chatHost,
                     "AI chat FrostedSurfaceContainerView should stay mounted when Liquid Glass toggles ON")

        // Scenario 2: Glass backdrop window (Launcher-style) switches ONLY its window backdrop
        // between GlassSurfaceView and LegacySurfaceContainerView + frosted blur, while its
        // foreground Liquid Glass icon button keeps Liquid Glass in both states.
        struct BackdropWithGlassButton: View {
            var body: some View {
                let shape = RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius, style: .continuous)
                ZStack {
                    Color.clear
                    Button(action: {}) {
                        Image(systemName: "sparkles")
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(GlassCircleButtonStyle())
                }
                .frame(width: 320, height: 220)
                .windowSurfaceBackground(in: shape)
            }
        }

        app.preferences.liquidGlass = false
        let surfacePanel = SurfacePanel()
        surfacePanel.setContentSize(NSSize(width: 320, height: 220))
        let surfaceHost = FirstMouseHostingView(rootView: BackdropWithGlassButton())
        surfaceHost.frame = NSRect(origin: .zero, size: NSSize(width: 320, height: 220))
        surfacePanel.contentView = WindowSurface.glassContentView(
            surfaceHost,
            cornerRadius: LauncherLayout.shellCornerRadius
        )
        surfacePanel.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        surfacePanel.orderBack(nil)
        defer { surfacePanel.close() }
        try await Task.sleep(for: .milliseconds(250))

        guard let initialLegacy = surfacePanel.contentView as? LegacySurfaceContainerView,
              let originalHost = initialLegacy.hostedContent else {
            fatalError("Backdrop window should start in LegacySurfaceContainerView when Liquid Glass is OFF")
        }
        assertLegacySurface(
            surfacePanel,
            expectedRadius: LauncherLayout.shellCornerRadius,
            circular: false,
            expectBlur: !opaqueAccessibility
        )
        if #available(macOS 26, *), SurfaceCompatibility.supportsLiquidGlass, !opaqueAccessibility {
            precondition(hasForegroundGlassLayer(originalHost),
                         "Foreground Liquid Glass button must stay Liquid Glass when window backdrop Liquid Glass is OFF")
        }

        // Attach a test overlay to verify overlay subviews survive surface swaps.
        let testOverlay = NSView(frame: initialLegacy.bounds)
        testOverlay.autoresizingMask = [.width, .height]
        initialLegacy.addSubview(testOverlay)

        // Toggle Liquid Glass ON while the backdrop window is open.
        app.preferences.liquidGlass = true
        try await Task.sleep(for: .milliseconds(250))
        if #available(macOS 26, *), WindowSurface.usesNativeGlass {
            assertNativeSurface(surfacePanel, expectedRadius: LauncherLayout.shellCornerRadius, circular: false)
            let glass = surfacePanel.contentView as! GlassSurfaceView
            precondition(glass.hostedContent === originalHost,
                         "Hosted SwiftUI view must be reparented, not recreated")
            precondition(testOverlay.superview === glass.overlayContainerView,
                         "Modal overlay must stay mounted in glass overlay container")
            precondition(glass.overlayContainerView.subviews.last === testOverlay,
                         "Modal overlay must remain above hosted content")
        }

        // Toggle Liquid Glass OFF while open, then ON again.
        app.preferences.liquidGlass = false
        try await Task.sleep(for: .milliseconds(250))
        assertLegacySurface(
            surfacePanel,
            expectedRadius: LauncherLayout.shellCornerRadius,
            circular: false,
            expectBlur: !opaqueAccessibility
        )
        precondition((surfacePanel.contentView as? LegacySurfaceContainerView)?.hostedContent === originalHost,
                     "Hosted SwiftUI view must survive ON -> OFF transition")
        precondition(testOverlay.superview === surfacePanel.contentView,
                     "Modal overlay must remain mounted after ON -> OFF transition")
        if #available(macOS 26, *), SurfaceCompatibility.supportsLiquidGlass, !opaqueAccessibility {
            precondition(hasForegroundGlassLayer(originalHost),
                         "Foreground Liquid Glass button must stay Liquid Glass after ON -> OFF transition")
        }
        testOverlay.removeFromSuperview()

        // Toggle Liquid Glass ON while closed, then reopen.
        surfacePanel.orderOut(nil)
        try await Task.sleep(for: .milliseconds(100))
        app.preferences.liquidGlass = true
        try await Task.sleep(for: .milliseconds(150))
        surfacePanel.orderBack(nil)
        try await Task.sleep(for: .milliseconds(250))
        if #available(macOS 26, *), WindowSurface.usesNativeGlass {
            assertNativeSurface(surfacePanel, expectedRadius: LauncherLayout.shellCornerRadius, circular: false)
            precondition((surfacePanel.contentView as? GlassSurfaceView)?.hostedContent === originalHost,
                         "Reopened backdrop window must keep hosted view and use GlassSurfaceView")
        }

        // Scenario 3: Titled window with distinct legacy corner radius (0 vs 16).
        let titled = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        titled.isReleasedWhenClosed = false
        let titledHost = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        titled.contentView = WindowSurface.glassContentView(titledHost, cornerRadius: 16, legacyCornerRadius: 0)
        if #available(macOS 26, *), WindowSurface.usesNativeGlass {
            assertNativeSurface(titled, expectedRadius: 16, circular: false)
        }
        app.preferences.liquidGlass = false
        try await Task.sleep(for: .milliseconds(100))
        assertLegacySurface(titled, expectedRadius: 0, circular: false, expectBlur: false)
        app.preferences.liquidGlass = true
        try await Task.sleep(for: .milliseconds(100))
        if #available(macOS 26, *), WindowSurface.usesNativeGlass {
            assertNativeSurface(titled, expectedRadius: 16, circular: false)
        }
        titled.close()

        print("Liquid Glass backdrop-only toggle regression passed (AI chat, backdrop swap + foreground glass, titled radius)")
    }

    private static func runPreview(_ controller: AgentWindowController, application: NSApplication) {
        withExtendedLifetime(controller) { application.run() }
    }
}

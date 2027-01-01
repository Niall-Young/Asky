import AppKit
import AgentHost
import Contracts
import LocalStore
import SwiftUI
import ToolService

/// All events are sent directly to views in this prohibited-activation process.
extension ParallelLanesRegression {
    private static func mount(_ content: some View) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 550, height: 660),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: content.frame(width: 550, height: 660))
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private static func press(_ key: String, in window: NSWindow) async throws {
        let press = #selector(NSAccessibilityProtocol.accessibilityPerformPress)
        var seen = Set<ObjectIdentifier>()
        var labels = Set<String>()
        func find(_ node: NSObject) -> NSObject? {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return nil }
            func read(_ selector: Selector) -> AnyObject? {
                guard node.responds(to: selector) else { return nil }
                return node.perform(selector)?.takeUnretainedValue()
            }
            if node.responds(to: press) {
                let id = read(#selector(NSAccessibilityProtocol.accessibilityIdentifier)) as? String
                let label = read(#selector(NSAccessibilityProtocol.accessibilityLabel)) as? String
                if id == key || label == key { return node }
                if let id { labels.insert(id) }
                if let label { labels.insert(label) }
            }
            let children = read(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [NSObject] ?? []
            for child in children { if let target = find(child) { return target } }
            if let view = node as? NSView {
                for child in view.subviews { if let target = find(child) { return target } }
            }
            return nil
        }
        for _ in 0..<60 {
            try check(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
            try await Task.sleep(for: .milliseconds(25))
            seen.removeAll()
            guard let root = window.contentView else { break }
            root.layoutSubtreeIfNeeded()
            if let target = find(root) {
                _ = target.perform(press)
                try await Task.sleep(for: .milliseconds(65))
                print("Pressed", key)
                return
            }
        }
        print("Available controls", labels.sorted())
        throw NSError(domain: "AgentInteraction", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing \(key)"])
    }

    static func exerciseControls(model: AgentModel, snapshots: SuspendedTaskStore) async throws {
        NSApp.finishLaunching()
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        let first = try model.store.create(title: "Searchable")
        let second = try model.store.create(title: "Other")
        try model.store.append(conversationID: first, role: "user", text: "Agenda-412")
        try model.store.append(conversationID: second, role: "user", text: "Unrelated")
        model.reloadConversations()
        await model.open(second)
        try check(model.items.last?.text == "Unrelated")
        try check(model.store.search("Agenda-412").map(\.conversationID) == [first])
        await model.open(first)
        try check(model.items.last?.text == "Agenda-412")
        await model.startNewConversation()
        let deleted = try await ConversationHistoryService(store: model.app.store).delete(second)
        model.reloadConversations()
        try check(deleted.deletedIDs == [second] && !model.conversations.contains { $0.id == second })
        model.draft = "interactive calendar form"
        let composer = mount(ComposerTrailingActionCluster(model: model, hasMarkedText: false, toggle: {}, submit: model.send))
        defer { composer.close() }
        try await press(L10n.text("发送消息"), in: composer)
        try await until { !model.isRunning && !model.isCleaningHistory && model.items.last?.kind == .assistant }
        guard let item = model.items.last, let form = ChatReplyContent.resolve(item.text).form,
              let saved = snapshots.snapshot(formMessageID: item.id) else { throw Failure(line: #line) }
        try check(JSONText.encode(saved.contextDelta).contains("calendar-real-42"))
        model.submitPrompt("fast")
        try await until { !model.isRunning && !model.isCleaningHistory && model.items.last?.text == "quick answer" }
        try check(model.formIsActive(item.id) && model.revealReply(item.id))
        let binding = Binding(get: { model.formAnswers(item.id) }, set: { model.setFormAnswers($0, for: item.id) })
        let window = mount(ChatFormView(form: form, values: binding, active: true) { _ = model.submitForm(item.id) })
        defer { window.close() }
        try await press("chat-form-option-PM", in: window)
        try await press("chat-form-option-Design", in: window)
        try await press("chat-form-option-Support", in: window)
        func editable(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            for child in view.subviews { if let field = editable(child) { return field } }
            return nil
        }
        guard let field = editable(window.contentView!), window.makeFirstResponder(field),
              let editor = field.currentEditor() as? NSTextView else { throw Failure(line: #line) }
        editor.insertText("Review", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try await until { model.formAnswers(item.id)["title"] == ["Review"] }
        try check(binding.wrappedValue["when"] == ["PM"] && binding.wrappedValue["who"] == ["Design", "Support"])
        try await press("chat-form-submit", in: window)
        try await until { !model.isRunning && !model.isCleaningHistory && model.items.last?.text == "resumed with ID" }
        try check(snapshots.snapshot(formMessageID: item.id) == nil && model.draftSaveTasks[item.id] == nil)
        try check(!model.submitForm(item.id))
        model.submitPrompt("slow")
        try await until { model.isRunning }
        try await press(L10n.text("停止生成"), in: composer)
        try await until { !model.isRunning && !model.isCleaningHistory }
        for name in ["rapid-1", "rapid-2", "rapid-3", "queued"] { model.submitPrompt(name) }
        guard let queued = model.queuedFollowUps.first else { throw Failure(line: #line) }
        let banner = mount(ComposerQueuedFollowUpBanner(items: model.queuedFollowUps, isRunning: true,
            onEdit: model.editQueuedFollowUp, onSteer: model.steerQueuedFollowUp, onRemove: model.removeQueuedFollowUp))
        defer { banner.close() }
        try await press("composer-steer-followup-" + queued.id, in: banner)
        try check(model.queuedFollowUps.isEmpty)
        model.stopAll()
        try await until { !model.isRunning && !model.isCleaningHistory }
        try await actionChecks(model: model, source: item)
        try await panelChecks(app: model.app)
        try check(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
    }

    private static func actionChecks(model: AgentModel, source: ChatItem) async throws {
        let controller = ChatBubblePopoverController()
        let window = mount(Color.clear.modifier(ChatBubblePopoverPresentation(controller: controller, headerHeight: 0)))
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        let anchor = CGRect(x: 220, y: 180, width: 32, height: 32)
        var actions = [String]()
        let first = "Planning", second = "Review"
        let turn = ChatShareTurnText.merged(from: [ChatItem(id: "a", kind: .assistant, text: first),
                                                   ChatItem(id: "b", kind: .assistant, text: second)])
        try check(turn == "Planning\n\nReview")
        var image: Data?
        for key in ["copy", "copy-turn", "share"] {
            controller.toggle(.assistantMore(messageID: "a"), anchor: anchor, payload: .assistantMore(timestamp: nil,
                onCopy: { actions.append(first) }, onCopyFullTurn: { actions.append(turn ?? "") },
                onShare: { image = ChatShareCardRenderer.renderPNG(text: turn ?? "", appearance: .light) }))
            try await press("bubble-more-" + key, in: window)
            try await until { controller.mountedMoreTarget == nil }
        }
        try check(actions == [first, turn ?? ""] && image.flatMap { NSImage(data: $0) } != nil)
        controller.toggle(.userMore(messageID: "u"), anchor: anchor, payload: .userMore(timestamp: nil, canDelete: true,
            onReply: {
                model.addQuote("Planning", sourceMessageID: source.id, kind: .reply)
                actions.append("reply")
            }, onDelete: {}))
        try await press("bubble-more-reply", in: window)
        try await until { controller.mountedMoreTarget == nil }
        controller.toggle(.emojiPicker(messageID: "a"), anchor: anchor, payload: .emojiPicker(selectedEmoji: nil,
            accentColor: .blue, onSelect: {
                model.toggleUserReaction($0, for: source.id)
                actions.append($0)
            }))
        try await press("👍", in: window)
        try check(actions.suffix(2) == ["reply", "👍"] && model.quotes.first?.sourceMessageID == source.id)
        guard let conversation = source.conversationID ?? model.conversationID else { throw Failure(line: #line) }
        try check(model.store.message(source.id, conversationID: conversation)?.presentation?.userReaction == "👍")
        guard let image, let png = NSImage(data: image) else { throw Failure(line: #line) }
        let gallery = PreviewGalleryState()
        gallery.configure(items: [.init(id: "first", label: "A", fallbackImage: png),
                                  .init(id: "second", label: "B", fallbackImage: png)], index: 0)
        let preview = mount(PreviewGalleryView(galleryState: gallery, chromeState: PreviewChromeState(),
                                               zoomState: PreviewZoomState(), onSelect: { gallery.currentIndex = $0 }))
        defer { preview.close() }
        try await press(NSLocalizedString("下一张图片", comment: ""), in: preview)
        try check(gallery.currentItem?.id == "second" && !gallery.canGoNext)
        try await press(NSLocalizedString("上一张图片", comment: ""), in: preview)
        try check(gallery.currentItem?.id == "first" && !gallery.canGoPrevious)
        guard let table = ChatMarkdownTableData.parse("| Name | Day |\n| --- | --- |\n| Review | Tue |") else {
            throw Failure(line: #line)
        }
        let chrome = PreviewChromeState()
        var copied = ""
        let controls = mount(ChatRichBlockActionBar(onPreview: {
            chrome.configureTable(csvText: table.csvString, csvFileData: table.csvExportData)
        }, onCopy: { copied = table.csvString; return true }).environment(\.chatRichCopyToastAction, {}))
        defer { controls.close() }
        try await press("chat-rich-preview", in: controls)
        try await press("chat-rich-copy", in: controls)
        try check(copied.contains("Review") && chrome.customSavePayload?.data == table.csvExportData)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".csv")
        defer { try? FileManager.default.removeItem(at: file) }
        copied = ""
        let bar = mount(PreviewActionBar(state: chrome) { command in
            switch command {
            case .previewMore: chrome.toggleMenu()
            case .previewSave: try? chrome.customSavePayload?.data.write(to: file)
            case .previewCopy: copied = chrome.customCopyText ?? ""
            default: break
            }
        })
        defer { bar.close() }
        try await press(L10n.text("更多"), in: bar)
        try await press(chrome.label(for: .previewSave), in: bar)
        try await press(chrome.label(for: .previewCopy), in: bar)
        try check(try Data(contentsOf: file) == table.csvExportData && copied == table.csvString)
        chrome.isMenuPresented = false
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: bar.windowNumber, context: nil, characters: "y", charactersIgnoringModifiers: "y",
            isARepeat: false, keyCode: 16)!
        var closed = 0
        for kind in ["table", "code"] {
            if kind == "code" { chrome.configure(title: "Swift", text: "print(42)") }
            try check(chrome.handleShortcut(event, preview: LocalShortcutAction.launcherPreview.defaultShortcut,
                                            firstResponder: nil, perform: { _ in }, close: { closed += 1 }))
        }
        try check(closed == 2)
    }

    private struct EditorSelection: QuickActionSelection {
        let editor: NSTextView
        var text: String { editor.string }
        var canReplace: Bool { true }
        var keepFocused: NSRunningApplication? { nil }
        func replace(with result: String) async -> Bool {
            guard editor.string == "Original", editor.selectedRange() == NSRange(location: 0, length: 8) else { return false }
            editor.insertText(result, replacementRange: editor.selectedRange())
            return true
        }
    }

    private static func panelChecks(app: AppModel) async throws {
        let panels = NSHashTable<NSWindow>.weakObjects()
        var dismissed = 0
        let runner = QuickActionRunner()
        defer { runner.dismiss() }
        for index in 0..<20 {
            let editor = NSTextView()
            editor.string = "Original"
            editor.setSelectedRange(NSRange(location: 0, length: 8))
            let replacement = "Rewritten \(index)"
            let (gate, resume) = AsyncStream<Void>.makeStream()
            let client = NativeModelClient(transport: { _, delta in
                delta("Rew")
                for await _ in gate { break }
                delta(String(replacement.dropFirst(3)))
                return NativeCompletion(text: replacement)
            })
            weak var mounted: QuickActionPanel?
            runner.runOffscreen(QuickAction(preset: .rewrite), selection: EditorSelection(editor: editor),
                                app: app, client: client) { panel in
                mounted = panel
                panels.add(panel)
            }
            defer { resume.finish() }
            try await until { runner.running && runner.result == "Rew" }
            guard let panel = mounted else { throw Failure(line: #line) }
            try check(!panel.isVisible && !panel.isKeyWindow)
            let early = index.isMultiple(of: 2)
            if !early {
                resume.yield()
                try await until { !runner.running && runner.result == replacement }
            }
            panel.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36)!)
            if early {
                try check(editor.string == "Original")
                resume.yield()
            }
            try await until { !runner.isActive && editor.string == replacement }
            try check(runner.result.isEmpty && runner.message.isEmpty)
            let reminder = ReminderBannerItem(source: "Asky", timeLabel: "Now", title: "Review", body: replacement,
                                              actions: [.init(title: "Done")])
            let card = mount(ReminderBannerCard(item: reminder, contentVisible: true, isDismissing: false,
                foldedHeight: nil, onDismiss: { dismissed += 1 }, onHeight: { _ in }))
            panels.add(card)
            try await press("Done", in: card)
            card.close()
        }
        try await until { panels.allObjects.isEmpty }
        try check(dismissed == 20)
        print("PASS 20 QuickAction and reminder cycles, weak windows released")
    }
}

import AppKit
import Contracts
import DirectActions
import LocalStore
import SwiftUI
import ToolService

/// Exercise the same preview models and views without ordering a window or posting input.
@MainActor
enum GlobalPreviewRegression {
    private static func key(_ code: UInt16) -> NSEvent {
        let chars = code == 16 ? "y" : ""
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: code == 16 ? .command : [],
            timestamp: 0, windowNumber: 0, context: nil, characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: code)!
    }

    static func run(app: AppModel, files: [URL], unsupported: [URL], csv: URL, csvText: String) async throws {
        app.browserSearch.bookmarkEnabled = [.chrome]
        app.preferences.snippetsEnabled = true
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: true)
        let controller = LauncherController(model: model)
        var opened: [LauncherQuickPreview] = []
        model.onQuickPreview = { opened.append($0) }
        func select(_ result: SearchResult) {
            model.results = [result]
            model.selection = 0
            model.publishedRevision = model.inputRevision
        }
        for url in files + unsupported {
            select(SearchResult(source: .file, target: TargetRef(kind: "file", identifier: url.path),
                                title: url.lastPathComponent, actions: [.open, .revealInFinder], score: 100))
            if unsupported.contains(url) {
                precondition(model.quickPreviewPayload == nil && model.previewLauncherAction == nil)
            } else {
                guard case .file(let file, let label) = model.quickPreviewPayload else { fatalError("Missing preview for \(url)") }
                precondition(label == url.lastPathComponent && model.secondaryActions.first?.title == "快速预览")
                if url == csv {
                    guard case .plainText(let text, _) = try await file.load() else { fatalError("Disk CSV must remain plain") }
                    precondition(text == csvText)
                }
            }
        }
        let local = Quicklink(name: "Local", template: csv.path)
        let web = Quicklink(name: "Web", template: "https://example.org/?q={query}")
        app.preferences.quicklinks = [local, web]
        select(SearchResult(source: .keyword, target: TargetRef(kind: "quicklink", identifier: local.id.uuidString),
                            title: local.name, subtitle: csv.path, actions: [.open], score: 100))
        guard case .file(_, let label) = model.quickPreviewPayload else { fatalError("Missing local Quicklink") }
        precondition(label == csv.lastPathComponent && model.secondaryActions.first?.title == "快速预览")
        let target = "https://example.org/?q=asky"
        select(SearchResult(source: .keyword, target: TargetRef(kind: "quicklink-expanded", identifier: web.id.uuidString),
                            title: web.name, subtitle: target, actions: [.open], score: 100))
        guard case .text(let text, _, let copy, false) = model.quickPreviewPayload else { fatalError("Missing web Quicklink") }
        precondition(text == target && text == copy && model.previewLauncherAction == nil)
        select(SearchResult(source: .bookmark, target: TargetRef(kind: "url", identifier: target),
                            title: "Bookmark", actions: [.open], score: 100))
        guard case .text(_, "Bookmark", target, false) = model.quickPreviewPayload else { fatalError("Missing bookmark") }
        model.chromeBookmarkAccessAllowed = false
        precondition(model.quickPreviewPayload == nil)
        let snippet = Snippet(name: "Long", content: String(repeating: "Long text\n", count: 120))
        app.upsertSnippet(snippet)
        select(SearchResult(source: .keyword, target: TargetRef(kind: "snippet", identifier: snippet.id),
                            title: snippet.name, actions: [.open], score: 100))
        guard case .text(let full, _, _, _) = model.quickPreviewPayload else { fatalError("Missing snippet") }
        precondition(full == snippet.content && model.previewLauncherAction == nil)
        select(SearchResult(source: .calculator, target: TargetRef(kind: "calculator-history", identifier: "history"),
                            title: "1 + 2 = 3", actions: [.copy("3")], score: 100))
        guard case .calculation(_, "3", _) = model.quickPreviewPayload else { fatalError("Missing calculation") }
        let y = key(16)
        precondition(controller.handlePreviewKey(y) && opened.count == 1 && !controller.isVisible)
        guard case .calculation(_, "3", _) = opened.first else { fatalError("Command-Y did not route") }
        model.results = files.prefix(2).map { url in
            SearchResult(source: .file, target: TargetRef(kind: "file", identifier: url.path),
                         title: url.lastPathComponent, actions: [.open, .revealInFinder], score: 100)
        }
        for (arrow, expected) in [(UInt16(125), files[1]), (126, files[0])] {
            precondition(model.handleActionKey(key(arrow)))
            precondition(controller.handlePreviewKey(y))
            guard case .file(let selected, _) = opened.last else { fatalError("Missing selected file") }
            precondition(selected.url == expected)
        }
        let sample = ScreenColor(red: 255, green: 87, blue: 51)
        try app.colorHistory.record(sample)
        select(SearchResult(source: .keyword, target: TargetRef(kind: "color-history", identifier: app.colorHistory.entries[0].id),
                            title: "#FF5733", actions: [.copy("#FF5733")], score: 100))
        guard case .color(sample, _, "#FF5733") = model.quickPreviewPayload else { fatalError("Missing color") }
        for type in ["detail", "grid", "list", "form"] {
            let json = """
            {"type":"\(type)","title":"Page","text":"Page body","items":[{"id":"1","title":"Row","detail":"Row body"}]}
            """
            let page = try JSONDecoder().decode(PluginPage.self, from: Data(json.utf8))
            let payload = LauncherQuickPreview.plugin(page: page, item: type == "detail" ? nil : page.items?.first)
            if type == "form" { precondition(payload == nil); continue }
            guard case .markdown(let body, _, _, let copyText) = payload else { fatalError("Missing plugin preview") }
            precondition(body == copyText && body == (type == "detail" ? "Page body" : "Row body"))
        }
        model.inputRevision += 1
        precondition(model.quickPreviewPayload == nil)

        try await checkChrome()
        try await checkTable(app)
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        precondition(Keychain.systemOperationCount == 0)
        print("Offscreen file preview system Keychain operations=\(Keychain.systemOperationCount)")
    }

    static func checkZoom(_ app: AppModel, image: URL, clipboardImage: URL) async throws {
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        let preview = ContentPreviewWindow.quick
        let owner = LauncherPanel()
        owner.setContentSize(CGSize(width: 750, height: 480))
        preview.bindShortcuts(to: app)
        preview.show(file: .image(image), label: image.lastPathComponent, from: owner,
                     shortcut: app.preferences.shortcut(.launcherPreview), onBlur: {})
        defer {
            preview.dismiss(from: owner)
            preview.window = nil
        }
        let panel = preview.window!
        func settle(_ window: NSWindow) async throws {
            for _ in 0..<4 {
                window.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(80))
            }
        }
        try await settle(panel)
        PreviewZoomRegression.check(panel, "quick")
        preview.toggleExpand()
        try await settle(panel)
        precondition(preview.isExpanded)
        PreviewZoomRegression.check(panel, "expanded")
        preview.toggleExpand()
        try await settle(panel)
        for width: CGFloat in [500, 320] {
            panel.setContentSize(CGSize(width: width, height: 480))
            try await settle(panel)
            PreviewZoomRegression.check(panel, "narrow", narrow: true)
        }

        preview.dismiss(from: owner)
        preview.window = nil
        let item = ClipboardItem(kind: .image, filePath: clipboardImage.path, byteSize: try Data(contentsOf: clipboardImage).count,
                                 contentHash: "preview")
        let clipboard = ClipboardController(app: app)
        clipboard.items = [ClipboardItem(kind: .image, filePath: image.path, byteSize: item.byteSize,
                                         contentHash: "other"), item]
        precondition(clipboard.handleActionKey(key(125)) && clipboard.selectedItem?.id == item.id)
        precondition(clipboard.previewFile(for: key(16))?.url == clipboardImage)
        precondition(clipboard.handleActionKey(key(16)))
        let clipboardPanel = preview.window!
        defer { clipboardPanel.close() }
        try await settle(clipboardPanel)
        PreviewZoomRegression.check(clipboardPanel, "clipboard")
        precondition(clipboard.handleActionKey(key(126)) && clipboard.previewFile(for: key(16))?.url == image)

        let state = PreviewChromeState(origin: .chat)
        state.configure(title: image.lastPathComponent, file: .image(image))
        state.appMenuActions = .standard(app: app)
        let previewView = PreviewWindowChrome(title: state.title, chromeState: state, perform: { _ in }, close: {}) {
            PreviewImage(image: NSImage(contentsOf: image)!, label: state.title, zoomState: state.zoom)
        }
        let host = NSHostingView(rootView: previewView)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 751, height: 560),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        for scale: CGFloat in [0.5, 1, 2, 6] {
            // Include a two-digit label without changing the product's 100% minimum zoom.
            state.zoom.scale = scale
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            PreviewZoomRegression.check(window, "chat \(state.zoom.percentage)")
        }
    }

    private static func checkChrome() async throws {
        let panel = LauncherPanel()
        let editor = PreviewCursorGuardedTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        editor.string = "selected text"
        panel.contentView = editor
        precondition(panel.makeFirstResponder(editor))
        let range = NSRange(location: 2, length: 5)
        editor.setSelectedRange(range)
        let focus = PreviewFocus(panel)
        panel.makeFirstResponder(nil)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        focus.restoreResponder()
        precondition(panel.firstResponder === editor && editor.selectedRange() == range && !panel.isVisible)
        panel.makeFirstResponder(nil)
        PreviewFocus(panel).restoreResponder(fallbackToContent: true)
        precondition(panel.firstResponder === editor)

        for origin in [PreviewChromeState.Origin.chat, .launcher] {
            let state = PreviewChromeState(origin: origin)
            state.configure(title: "Text", file: .text("Copy"))
            var closed = 0
            var copies = 0
            func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = .command, repeated: Bool = false) -> Bool {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: repeated, keyCode: code)!
                return state.handleShortcut(event, preview: state.shortcut(.launcherPreview), firstResponder: editor,
                    perform: { action in
                        if action == .previewMore { state.toggleMenu() }
                        if action == .previewCopy { copies += 1; state.didCopy() }
                    }, close: { closed += 1 })
            }
            editor.setSelectedRange(range)
            precondition(!key(8) && copies == 0)
            precondition(key(8, [.shift, .command]) && copies == 1)
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            precondition(key(8) && copies == 2 && state.copiedFeedback)
            precondition(state.toast == StatusToast(message: L10n.text("复制成功"), kind: .success))
            precondition(key(40) && state.isMenuPresented)
            state.actionSearchQuery = "copy"
            precondition(key(53, []) && !state.isMenuPresented && state.actionSearchQuery.isEmpty)
            state.isAppMenuPresented = true
            precondition(key(53, []) && !state.isAppMenuPresented && closed == 0)
            precondition(key(16, repeated: true) && closed == 0)
            precondition(key(16) && key(13) && key(53, []) && closed == 3)
        }
        var count = 0
        let failed = ChatRichBlockActionBar.copy({ false }, toast: { count += 1 })
        let first = ChatRichBlockActionBar.copy({ true }, toast: { count += 1 })
        let second = ChatRichBlockActionBar.copy({ true }, toast: { count += 1 })
        precondition(failed == nil && first != nil && second != first && count == 2)
        let actions = ChatRichBlockActionBar(onPreview: {}, onCopy: { true })
        precondition(NSHostingView(rootView: actions).fittingSize.width == 54)
        precondition(NSHostingView(rootView: actions.environment(\.chatIsInsidePreviewModal, true)).fittingSize.width == 24)
        let feedback = PreviewChromeState()
        feedback.didCopy()
        precondition(feedback.copiedFeedback)
        try await Task.sleep(for: .milliseconds(1050))
        precondition(!feedback.copiedFeedback && feedback.toast?.message == L10n.text("复制成功"))
        precondition(!ChatRichBlockActionBar.needsCodePreview(String(repeating: "x", count: 96)))
        precondition(ChatRichBlockActionBar.needsCodePreview(String(repeating: "x", count: 97)))
        precondition(ChatRichBlockActionBar.needsCodePreview(String(repeating: "x\n", count: 11) + "x"))
        precondition(PreviewPlainText.needsWrapping(String(repeating: "x", count: 16_385)))
        precondition(!PreviewPlainText.needsWrapping(String(repeating: "x\n", count: 16_385)))
    }

    private static func checkTable(_ app: AppModel) async throws {
        let source = """
        | 日期 | 天气 | 气温 |
        | --- | --- | --- |
        | 周一 12/28 | 晴 | 1~15°C |
        | 周二 12/29 | 晴转多云 | 4~15°C |
        | 周三 12/30 | 阴 | 6~17°C |
        | 周四 12/31 | 多云 | 8~16°C |
        | 周五 1/1 | 晴 | 7~13°C |
        | 周六 1/2 | 晴 | 6~15°C |
        """
        let table = ChatMarkdownTableData.parse(source)!
        let multiline = ChatMarkdownTableData.parse("|a|\n|---|\n|a<br>b<br/>c<br />d|")!
        precondition(multiline.csvString == "a\r\n\"a\nb\nc\nd\"")
        let state = PreviewChromeState()
        state.configureTable(csvText: table.csvString, csvFileData: table.csvExportData)
        precondition(state.title == L10n.text("表格") && state.counter == nil)
        precondition(state.menuActions == [.previewSave, .previewCopy] && state.label(for: .previewSave) == L10n.text("导出 CSV"))
        precondition(state.customSavePayload?.data == CSVTableFormatter.utf8BOM + Data(table.csvString.utf8))
        precondition(PreviewExpandedTableView.bodyHeight(content: 192, header: 34, stage: 460) == 192)
        precondition(PreviewExpandedTableView.bodyHeight(content: 900, header: 34, stage: 460) == 421 - GlassWindowLayout.contentInset)
        let oldGlass = SurfaceCompatibility.state.liquidGlassEnabled
        defer { SurfaceCompatibility.state.liquidGlassEnabled = oldGlass }
        state.appMenuActions = .standard(app: app)
        for glass in [false, true] {
            SurfaceCompatibility.state.liquidGlassEnabled = glass
            let preview = PreviewWindowChrome(title: state.title, chromeState: state, perform: { _ in }, close: {}) {
                PreviewExpandedTableView(headers: table.headers, alignments: table.alignments, rows: table.rows)
            }
            let root = HStack(alignment: .top, spacing: 24) {
                ChatMarkdownView(text: source).frame(width: 390).padding(16)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
                preview.frame(width: 750, height: 560)
                    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 26))
            }
            .padding(24)
            .background(Color(nsColor: .underPageBackgroundColor))
            let host = NSHostingView(rootView: root)
            host.sizingOptions = []
            host.frame = NSRect(x: 0, y: 0, width: 1244, height: 608)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = WindowSurface.glassContentView(host, cornerRadius: 0)
            if !glass {
                let container = window.contentView as? LegacySurfaceContainerView
                precondition(container?.effectView.blendingMode == .behindWindow)
            }
            for _ in 0..<4 {
                window.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(60))
            }
            func scrolls(_ view: NSView) -> [NSScrollView] {
                ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrolls($0) }
            }
            let heights = scrolls(host).filter { $0.bounds.width > 650 }.map { $0.bounds.height }
            precondition(heights.contains { (210...265).contains($0) }, "Unexpected table height \(heights)")
            precondition(heights.contains { (174...222).contains($0) }, "Unexpected body height \(heights)")
            if !glass, NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua,
               let path = ProcessInfo.processInfo.environment["ASKY_PREVIEW_PNG"] {
                let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])!.write(to: URL(filePath: path), options: .atomic)
            }
            window.contentView = nil
        }
        state.configure(title: "Other", text: "Other")
        precondition(state.customSavePayload == nil && state.menuActions == [.previewCopy])
    }
}

import Adapters
import AppKit
import Contracts
import DirectActions
import Search
import SwiftUI
import ToolService

private struct CategoryFixture: SearchProvider {
    let source: SearchSource
    let rows: [SearchResult]

    func search(_ query: String, limit: Int) async -> [SearchResult] {
        try? await Task.sleep(for: .milliseconds(20))
        return Array(rows.filter { query.isEmpty || $0.title.contains(query) }.prefix(limit))
    }
}

/// Renders the actual launcher without ordering a window or using the system clipboard.
@main @MainActor
private enum LauncherEmptySearchRegression {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                for name in [NSAppearance.Name.aqua, .darkAqua] {
                    app.appearance = NSAppearance(named: name)
                    try await check(name)
                }
                print("PASS: launcher empty search, recovery and offscreen rendering in both appearances")
                exit(0)
            } catch {
                fputs("FAIL: \(error)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func require(_ condition: Bool, line: Int = #line) throws {
        if !condition {
            throw NSError(domain: "LauncherEmptySearchRegression", code: line,
                          userInfo: [NSLocalizedDescriptionKey: "Empty search assertion failed at line \(line)"])
        }
    }

    static func check(_ appearance: NSAppearance.Name) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-empty-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        try require(model.emptySearchTitle == nil)
        model.query = "calc "
        try require(model.emptySearchTitle == L10n.text("暂无计算与换算记录", table: .launcher))
        ToolService.saveCalculatorHistory(expression: "2 + 3", result: "5", in: app.store)
        model.inputText = "阿飞"
        try require(model.results.map(\.target.kind) == ["scoped-ask-ai"])
        try require(model.emptySearchTitle == nil && model.status == nil)

        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        presentation.hasExpanded = true
        let panel = LauncherPanel()
        try require(panel.frame.height == LauncherLayout.inputHeight)
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
        var searchField: NSTextField?
        let view = NSHostingView(rootView: LauncherView(model: model, presentation: presentation,
                                                       onSearchFieldCreated: { searchField = $0 })
            .background(Color(nsColor: .windowBackgroundColor),
                        in: RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius, style: .circular)))
        panel.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        guard let field = searchField else { throw CocoaError(.coderValueNotFound) }
        // A scoped query starts in the same column as result titles.
        let iconX = LauncherLayout.listHorizontalPadding + LauncherLayout.rowHorizontalPadding
        try require(iconX == 16 && LauncherLayout.listHorizontalPadding == 8)
        let titleX = iconX + LauncherLayout.rowIconSize + LauncherLayout.iconSpacing
        func textOrigin(_ field: NSTextField) -> CGFloat {
            // AppKit extends the field frame beyond its alignment rectangle.
            field.convert(field.bounds, to: nil).minX + field.alignmentRectInsets.left
        }
        try require(abs(textOrigin(field) - titleX) <= 1)
        try require(field.font?.pointSize == 18)
        let placeholderFont = field.placeholderAttributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        try require(placeholderFont == field.font)
        try require(abs(panel.frame.height - field.convert(field.bounds, to: nil).midY - LauncherLayout.inputHeight / 2) <= 1)
        try require(field.bounds.height >= field.intrinsicContentSize.height)
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: URL(filePath: "build/empty-search-\(appearance.rawValue).png"))
        try require(!panel.isVisible && !NSApp.isActive && presentation.statusHeight == 0)

        model.inputText = ""
        try require(model.results.count == 1 && model.emptySearchTitle == nil)
        for filter in [LauncherFilter.applications, .shortcuts, .quickLinks, .conversion, .currency, .files] {
            model.setFilter(filter, query: "")
            try require(model.results.isEmpty && model.emptySearchTitle != nil)
        }
        func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code)!
        }
        func searchFields(in view: NSView) -> [NSTextField] {
            if let field = view as? NSTextField, field.isEditable { return [field] }
            return view.subviews.flatMap { searchFields(in: $0) }
        }
        func snapshot(_ content: NSView, _ name: String, expanded: Bool) async throws {
            content.layoutSubtreeIfNeeded()
            let duration = expanded ? SettingsChoiceLayout.openAnimationDuration : SettingsChoiceLayout.closeAnimationDuration
            try await Task.sleep(for: .seconds(duration + 0.1))
            content.layoutSubtreeIfNeeded()
            try require(!panel.isVisible && !NSApp.isActive)
            if expanded {
                guard let filter = searchFields(in: content).first(where: { $0.placeholderString == L10n.text("搜索…") }) else {
                    throw CocoaError(.coderValueNotFound)
                }
                try require(filter.font?.pointSize == 14 && !filter.isBordered && !filter.drawsBackground)
                let rect = filter.convert(filter.bounds, to: nil)
                // The Select expands in place, so its query field stays inside the launcher header.
                try require(panel.frame.height - rect.midY < LauncherLayout.inputHeight)
            }
            guard let image = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
                throw CocoaError(.fileWriteUnknown)
            }
            content.cacheDisplay(in: content.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(
                to: URL(filePath: "build/\(name)-\(appearance.rawValue).png"))
        }
        model.inputText = "absent"
        try await snapshot(view, "file-idle", expanded: false)
        try require(model.handleActionKey(key(35, .command)) && model.typeMenu.isPresented)
        try require(model.handleActionKey(key(125)) && model.typeMenu.highlighted == .file)
        try await snapshot(view, "file-types", expanded: true)
        model.typeMenu.query = "PDF"
        try await snapshot(view, "file-types-query", expanded: true)
        try require(model.typeMenu.matches == [.pdf] && model.inputText == "absent")
        try require(model.handleActionKey(key(36)) && model.fileType == .pdf && !model.typeMenu.isPresented)
        try require(model.inputText == "absent")
        try await snapshot(view, "file-filtered", expanded: false)
        model.leaveCommand()
        try require(model.filter == .files && model.fileType == .all && model.inputText == "absent")
        try require(model.emptySearchTitle == L10n.text("无匹配结果"))
        model.folderStack.append((root, model.inputText))
        model.inputText = "absent-file"
        try require(model.isSearching && model.emptySearchTitle == nil)
        for _ in 0..<100 where model.isSearching {
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(model.emptySearchTitle == L10n.text("文件夹中没有匹配项目"))
        model.status = "Access denied"
        try require(model.emptySearchTitle == nil)
        model.reset()
        try require(!model.handleActionKey(key(35, .command)) && !model.typeMenu.isPresented)
        model.query = "unmatched-\(UUID())"
        try require(model.results.first?.source == .askAI && model.emptySearchTitle == nil)

        view.layoutSubtreeIfNeeded()
        guard let rootField = searchField else { throw CocoaError(.coderValueNotFound) }
        try require(abs(textOrigin(rootField) - titleX) <= 1)
        try require(!model.showsBackButton && !model.showsScopeIcon)

        model.inputText = ""
        view.layoutSubtreeIfNeeded()
        try require(abs(textOrigin(rootField) - titleX) <= 1)
        for (prefix, placeholder) in [("go ", "Google 搜索"), ("> ", "终端命令"), ("ai ", "询问 AI")] {
            model.inputText = prefix
            view.layoutSubtreeIfNeeded()
            try require(!model.showsBackButton && model.showsScopeIcon)
            try require(rootField.placeholderAttributedString?.string == L10n.text(placeholder))
            try require(abs(textOrigin(rootField) - titleX) <= 1)
            try require(model.backspaceOnEmptyInput())
        }
        for (prefix, placeholder) in [("file ", "搜索文件"), ("app ", "搜索应用"), ("ql ", "搜索快速链接"), ("sc ", "搜索快捷指令"), ("calc ", "计算与换算历史"), ("st ", "搜索开启的标签页")] {
            model.inputText = prefix
            view.layoutSubtreeIfNeeded()
            try require(model.showsBackButton && !model.showsScopeIcon)
            try require(rootField.placeholderAttributedString?.string == L10n.text(placeholder))
            try require(abs(textOrigin(rootField) - titleX) <= 1)
            model.navigateBack()
            try require(!model.showsBackButton && !model.showsScopeIcon)
        }
        model.folderStack.append((root, ""))
        view.layoutSubtreeIfNeeded()
        try require(model.showsBackButton && !model.showsScopeIcon)
        try require(rootField.placeholderAttributedString?.string == L10n.format("在 %@ 中搜索", table: .launcher, root.lastPathComponent))
        try require(abs(textOrigin(rootField) - titleX) <= 1)
        model.navigateBack()
        try require(model.folderScope == nil && !model.showsBackButton)

        // Exercise the built-in snippets browser header.
        model.filter = .snippets
        presentation.hasExpanded = true
        view.layoutSubtreeIfNeeded()
        try require(model.showsBackButton && !model.showsScopeIcon)
        try require(abs(textOrigin(rootField) - titleX) <= 1)
        try require(model.backspaceOnEmptyInput() && !model.showsBackButton)

        // Real indexed files and local browser fixtures. No Chrome access or system shortcut execution.
        let folder = root.appending(path: "Files")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["Notes.md", "Report.txt", "Roadmap.md"] {
            try Data("Asky\n\nSearch, clipboard, and AI in one native macOS launcher.".utf8).write(to: folder.appending(path: name))
        }
        let files = SpotlightProvider(timeout: .milliseconds(80), cacheDirectory: root.appending(path: "Index"),
                                      hasFullDiskAccess: { true }, settings: { ([folder], []) })
        files.refreshIndex()
        for _ in 0..<100 where !files.localIndex.hasReadySnapshot { try await Task.sleep(for: .milliseconds(20)) }
        try require(files.localIndex.hasReadySnapshot)
        let bookmarks = ChromeBookmarksProvider(load: {
            ChromeBookmarkService.decode(Data(#"{"roots":{"bookmark_bar":{"children":[{"type":"url","name":"SwiftUI","url":"https://developer.apple.com/documentation/swiftui"},{"type":"url","name":"GitHub Docs","url":"https://github.com/github/docs","date_added":"13300000000000000"}]}}}"#.utf8))
        })
        let tabs = (0..<45).map { index in
            SearchResult(source: .chromeTab, target: TargetRef(kind: "chromeTab", identifier: "1:\(index)"),
                         title: "Project \(index)", subtitle: "https://example.org/project/\(index)", actions: [.switchTo])
        }
        let shortcut = SearchResult(source: .shortcut, target: TargetRef(kind: "shortcut", identifier: "Focus"),
                                    title: "Focus", actions: [.runShortcut(name: "Focus")])
        let browser = LauncherModel(app: app, searchProviders: [
            files, bookmarks, CategoryFixture(source: .chromeTab, rows: tabs),
            CategoryFixture(source: .shortcut, rows: [shortcut]),
            AppsProvider(roots: [], extraApps: [URL(filePath: "/System/Library/CoreServices/Finder.app")])
        ], chromeBookmarkAccessAllowed: true)
        let secondary = NSHostingView(rootView: LauncherView(model: browser, presentation: presentation)
            .background(Color(nsColor: .windowBackgroundColor)))
        panel.contentView = secondary
        func settle() async throws {
            for _ in 0..<150 where browser.isSearching { try await Task.sleep(for: .milliseconds(20)) }
            try require(!browser.isSearching)
        }
        for (prefix, count) in [("file", 3), ("app", 1), ("sc", 1), ("bm", 2), ("st", 45)] {
            browser.reset()
            browser.inputText = prefix + " "
            try await settle()
            try require(browser.results.count == count && browser.emptySearchTitle == nil && browser.selection == 0)
            try require(browser.usesSplitResultLayout == (prefix == "file"))
            if prefix == "bm" { try require(browser.results.first?.title == "GitHub Docs") }
            if prefix == "file" {
                try require(browser.selectedSplitResult?.primaryAction == .open)
                browser.move(1)
                try require(browser.selectedSplitResult == browser.results[1])
            }
            try await snapshot(secondary, "browse-" + prefix, expanded: false)
            browser.inputText = "not-a-match-xyz"
            try await settle()
            if prefix == "sc" || prefix == "bm" || prefix == "st" {
                try require(browser.results.map(\.target.kind) == ["scoped-ask-ai"] && browser.emptySearchTitle == nil)
            } else {
                try require(browser.results.isEmpty && browser.emptySearchTitle == L10n.text("无匹配结果"))
            }
            browser.inputText = ""
            try await settle()
            try require(browser.results.count == count && browser.selection == 0)
        }
        browser.inputText = ""
        browser.navigateBack()
        try await Task.sleep(for: .milliseconds(100))
        try require(!browser.hasScope && !browser.results.contains { $0.source == .chromeTab })
        app.preferences.quicklinks = [
            Quicklink(name: "Docs", template: "https://example.org/docs", keyword: "docs", iconSymbol: "book", tag: "工作"),
            Quicklink(name: "Linear", template: "https://linear.app/search?q={query}", tag: "工作"),
            Quicklink(name: "Projects", template: "~/Projects", iconSymbol: "folder", tag: "项目")
        ]
        browser.inputText = "ql "
        try require(browser.usesSplitResultLayout && browser.selectedSplitResult?.title == "Docs")
        try await snapshot(secondary, "browse-ql", expanded: false)
        try require(browser.handleActionKey(key(35, .command)) && browser.tagMenu.isPresented)
        try await snapshot(secondary, "browse-ql-tags", expanded: true)
        browser.tagMenu.query = "项目"
        try require(browser.handleActionKey(key(36)) && browser.selectedTags == ["项目"])
        try require(browser.handleActionKey(key(53)) && !browser.tagMenu.isPresented)
        try require(browser.results.count == 1 && browser.selectedSplitResult?.title == "Projects")
        try await snapshot(secondary, "browse-ql-filtered", expanded: false)
        browser.inputText = "docs"
        try require(browser.results.isEmpty && browser.primaryLauncherAction != nil)
        try await snapshot(secondary, "browse-ql-empty", expanded: false)
        browser.reset()

        let clipboard = ClipboardController(app: app)
        let history = NSHostingView(rootView: ClipboardHistoryView(controller: clipboard))
        panel.contentView = history
        history.layoutSubtreeIfNeeded()
        guard let clipboardField = searchFields(in: history).first else { throw CocoaError(.coderValueNotFound) }
        try require(abs(textOrigin(clipboardField) - titleX) <= 1)
        for scope in ClipboardAccess.SearchScope.allCases.dropFirst() {
            clipboard.enterScope(scope)
            history.layoutSubtreeIfNeeded()
            try require(abs(textOrigin(clipboardField) - titleX) <= 1)
            try require(clipboard.backspaceOnEmpty())
            history.layoutSubtreeIfNeeded()
            try require(abs(textOrigin(clipboardField) - titleX) <= 1)
        }
        try require(!panel.isVisible && !NSApp.isActive)
        for word in ["txt", "img", "file", "vid", "src"] {
            clipboard.query = word + " sample"
            try require(clipboard.scope == .all && clipboard.query == word + " sample")
        }
        try await snapshot(history, "clipboard-idle", expanded: false)
        clipboard.isActionsMenuPresented = true
        try require(clipboard.handleActionKey(key(35, .command)) && !clipboard.isActionsMenuPresented)
        try require(clipboard.typeMenu.matches == [.all, .text, .image, .file, .link, .email, .video])
        try require(clipboard.handleActionKey(key(126)) && clipboard.typeMenu.highlighted == .video)
        try await snapshot(history, "clipboard-types", expanded: true)
        try require(clipboard.typeMenu.isPresented)
        clipboard.typeMenu.query = "zzzzzz"
        try require(clipboard.handleActionKey(key(36)) && clipboard.typeMenu.isPresented)
        try require(clipboard.handleActionKey(key(53)) && !clipboard.typeMenu.isPresented)
        try require(clipboard.scope == .all && clipboard.query == "src sample")
        try require(clipboard.handleActionKey(key(35, .command)))
        clipboard.typeMenu.query = LauncherTypeLabel.image.title
        try require(clipboard.handleActionKey(key(36)) && clipboard.scope == .image)
        try require(clipboard.query == "src sample" && !clipboard.typeMenu.isPresented)
        try await snapshot(history, "clipboard-filtered", expanded: false)
        clipboard.escape()
        try require(clipboard.query == "src sample" && clipboard.scope == .all)
        try require(app.preferences.localShortcutConflict(for: .copyPath, editing: .typeFilter) != nil)
        try require(app.preferences.localShortcutConflict(for: app.preferences.shortcut(.delete), editing: .typeFilter) != nil)
        for query in ["empty-one", "empty-two"] {
            clipboard.query = query
            try require(clipboard.isLoading && !clipboard.hasLoadedOnce)
            for _ in 0..<100 where clipboard.isLoading {
                try await Task.sleep(for: .milliseconds(20))
            }
            try require(clipboard.hasLoadedOnce && clipboard.items.isEmpty && !clipboard.isVisible)
        }
    }
}

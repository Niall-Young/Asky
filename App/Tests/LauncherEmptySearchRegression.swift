import AppKit
import SwiftUI
import ToolService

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
        try require(model.emptySearchTitle == L10n.text("无匹配结果") && model.status == nil)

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
        model.setFilter(.files, query: "")
        try require(model.emptySearchTitle == nil)
        model.inputText = "absent"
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
        model.query = "unmatched-\(UUID())"
        try require(model.results.first?.source == .askAI && model.emptySearchTitle == nil)

        view.layoutSubtreeIfNeeded()
        guard let rootField = searchField else { throw CocoaError(.coderValueNotFound) }
        try require(abs(textOrigin(rootField) - titleX) <= 1)
        try require(!model.showsBackButton && !model.showsScopeIcon)

        model.inputText = ""
        view.layoutSubtreeIfNeeded()
        try require(abs(textOrigin(rootField) - titleX) <= 1)
        for (prefix, placeholder) in [("go ", "Google 搜索"), ("file ", "搜索文件")] {
            model.inputText = prefix
            view.layoutSubtreeIfNeeded()
            try require(!model.showsBackButton && model.showsScopeIcon)
            try require(rootField.placeholderAttributedString?.string == L10n.text(placeholder))
            try require(abs(textOrigin(rootField) - titleX) <= 1)
            try require(model.backspaceOnEmptyInput())
        }

        // Exercise the browser header without installing the optional snippets plugin.
        model.filter = .snippets
        presentation.hasExpanded = true
        view.layoutSubtreeIfNeeded()
        try require(model.showsBackButton && !model.showsScopeIcon)
        try require(abs(textOrigin(rootField) - titleX) <= 1)
        try require(model.backspaceOnEmptyInput() && !model.showsBackButton)

        let clipboard = ClipboardController(app: app)
        let history = NSHostingView(rootView: ClipboardHistoryView(controller: clipboard))
        panel.contentView = history
        history.layoutSubtreeIfNeeded()
        func findField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.delegate is LauncherSearchField.Coordinator { return field }
            return view.subviews.lazy.compactMap { findField(in: $0) }.first
        }
        guard let clipboardField = findField(in: history) else { throw CocoaError(.coderValueNotFound) }
        try require(abs(textOrigin(clipboardField) - titleX) <= 1)
        for scope in [ClipboardAccess.SearchScope.file, .image, .source] {
            clipboard.enterScope(scope)
            history.layoutSubtreeIfNeeded()
            try require(abs(textOrigin(clipboardField) - titleX - LauncherLayout.rowIconSize - LauncherLayout.iconSpacing) <= 1)
            try require(clipboard.backspaceOnEmpty())
            history.layoutSubtreeIfNeeded()
            try require(abs(textOrigin(clipboardField) - titleX) <= 1)
        }
        try require(!panel.isVisible && !NSApp.isActive)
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

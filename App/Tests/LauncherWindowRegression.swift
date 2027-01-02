import AppKit
import DirectActions
import SQLite3
import SwiftUI
import AVKit
import Carbon.HIToolbox
import Contracts
import Scheduler
import Search
import Router
import LocalStore
@testable import Adapters
import ToolService

private struct WindowSearchProvider: SearchProvider {
    let source: SearchSource
    let delay: Duration
    let count: Int
    var matchingQueries: Set<String>? = nil

    func search(_ query: String, limit: Int) async -> [SearchResult] {
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled, query != "empty",
              matchingQueries.map({ $0.contains(query) }) ?? true else { return [] }
        // Every successive prefix has the same result geometry.
        return (0..<min(count, limit)).map {
            SearchResult(source: source, target: TargetRef(kind: "test", identifier: "\(source)-\($0)"),
                         title: "Safari \($0)", actions: [], score: 1)
        }
    }
}

/// Runs the real launcher tree/panel with delayed sources and an isolated store.
@main
@MainActor
enum LauncherWindowRegression {
    static func main() {
        if CommandLine.arguments.contains("--input-source") {
            checkInputSource()
            print("Launcher input source regression passed")
            return
        }
        // Launch Services starts app bundles with a different working directory.
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        _ = FileManager.default.changeCurrentDirectoryPath(root.path)
        let application = NSApplication.shared
        if CommandLine.arguments.contains("--scroll-background") {
            runScrollBackground()
            return
        }
        let appMenusOnly = CommandLine.arguments.contains("--app-menus-only")
        let actionsLayoutOnly = CommandLine.arguments.contains("--actions-layout")
        let actionHoverOnly = CommandLine.arguments.contains("--action-hover") && !actionsLayoutOnly
        let secondaryActionsOnly = CommandLine.arguments.contains("--secondary-actions")
        let unifiedClipboardOnly = CommandLine.arguments.contains("--unified-clipboard")
        let searchEdgeOnly = CommandLine.arguments.contains("--search-edge")
        let searchScrollOnly = CommandLine.arguments.contains("--search-scroll")
        let lifecycleOnly = CommandLine.arguments.contains("--lifecycle-offscreen")
        let popToRootOnly = CommandLine.arguments.contains("--pop-to-root")
        let selectionOnly = CommandLine.arguments.contains("--stale-selection")
        let offscreenRouting = CommandLine.arguments.contains("--ai-routing") && CommandLine.arguments.contains("--offscreen")
        let historyOnly = CommandLine.arguments.contains("--browser-history")
        let offscreenBookmarks = CommandLine.arguments.contains("--bookmarks") && CommandLine.arguments.contains("--offscreen")
        let offscreenPreview = CommandLine.arguments.contains("--file-preview") && CommandLine.arguments.contains("--offscreen")
        let tiling = CommandLine.arguments.contains("--apps-and-wm")
        let offscreen = appMenusOnly || tiling || offscreenPreview || actionsLayoutOnly || actionHoverOnly || secondaryActionsOnly || unifiedClipboardOnly || searchEdgeOnly
            || searchScrollOnly || lifecycleOnly || popToRootOnly || selectionOnly || offscreenRouting || offscreenBookmarks || historyOnly
        application.setActivationPolicy(offscreen ? .prohibited : .accessory)
        Task { @MainActor in
            do {
                let appearances: [NSAppearance.Name] = CommandLine.arguments.contains("--dark-only")
                    ? [.darkAqua] : [.aqua, .darkAqua]
                for appearance in appearances {
                    application.appearance = NSAppearance(named: appearance)
                    if appMenusOnly {
                        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                        defer { try? FileManager.default.removeItem(at: root) }
                        try await checkAppMenuLayout(AppModel(root: root))
                    } else if tiling {
                        try await checkWindowLayouts()
                    } else if lifecycleOnly {
                        try checkShortcutKeyCaps()
                        try await checkLifecycle()
                    } else if popToRootOnly {
                        try await checkPopToRoot()
                        break
                    } else if actionsLayoutOnly || actionHoverOnly {
                        try await checkActionsLayout(hoverOnly: actionHoverOnly)
                    } else if secondaryActionsOnly {
                        try await checkSecondaryActions()
                        try await checkContactForm()
                    } else if searchScrollOnly {
                        try await checkSearchScroll()
                    } else if searchEdgeOnly {
                        try await checkSearchEdge(appearance)
                    } else if unifiedClipboardOnly {
                        try await checkUnifiedClipboard()
                    } else if CommandLine.arguments.contains("--app-opening") {
                        try await checkAppOpening()
                    } else if CommandLine.arguments.contains("--shell-lifecycle") {
                        try await checkShellLifecycle()
                    } else if CommandLine.arguments.contains("--first-presentation") {
                        try await checkFirstPresentation()
                    } else if CommandLine.arguments.contains("--command-transition") {
                        try await checkCommandTransition()
                    } else if CommandLine.arguments.contains("--fixed-expanded") || CommandLine.arguments.contains("--result-shrink") {
                        try await checkFixedExpanded()
                    } else if CommandLine.arguments.contains("--window-mode") {
                        try await checkWindowMode()
                    } else if CommandLine.arguments.contains("--result-motion") {
                        try await checkResultMotion()
                    } else if CommandLine.arguments.contains("--alias-results") {
                        try await checkAliasResults()
                    } else if CommandLine.arguments.contains("--file-index-refresh") {
                        try await checkFileIndexRefresh()
                    } else if CommandLine.arguments.contains("--command-actions") {
                        try await checkCommandActions()
                    } else if CommandLine.arguments.contains("--shortcut-keycaps") {
                        try checkShortcutKeyCaps()
                    } else if CommandLine.arguments.contains("--action-bar") {
                        try await checkActionBar()
                    } else if CommandLine.arguments.contains("--file-preview") {
                        try await checkFilePreview()
                    } else if CommandLine.arguments.contains("--compact-results") {
                        try await checkCompactResults()
                    } else if historyOnly {
                        try await checkBrowserCommandRefresh()
                        try await checkBrowserHistory()
                    } else if CommandLine.arguments.contains("--bookmarks") {
                        try await checkBookmarks(offscreen: offscreenBookmarks)
                    } else if selectionOnly {
                        try await checkStaleSelection()
                    } else if CommandLine.arguments.contains("--accessories-preview") {
                        try await previewAccessories()
                    } else if CommandLine.arguments.contains("--accessories") {
                        try await checkAccessories()
                    } else if CommandLine.arguments.contains("--command-icons") {
                        try await checkCommandIcons()
                    } else if CommandLine.arguments.contains("--system-app-names") {
                        try await checkSystemAppNames()
                    } else if CommandLine.arguments.contains("--alias-routing") || CommandLine.arguments.contains("--command-entry") {
                        try await checkAliasRouting()
                    } else if CommandLine.arguments.contains("--ai-routing") {
                        try await checkAIRouting(offscreen: offscreenRouting)
                    } else {
                        try checkShortcutKeyCaps()
                        try await checkWindow()
                    }
                    print("appearance=\(appearance.rawValue) passed")
                }
                if offscreen {
                    try require(!NSApp.isActive, "Offscreen launcher tests must not activate the app")
                    try require(Keychain.systemOperationCount == 0, "Offscreen launcher tests must use isolated credentials")
                    print("Offscreen launcher system Keychain operations=0")
                }
                print("LauncherWindow native regression checks passed")
                exit(0)
            } catch {
                fputs("LauncherWindow regression failed: \(error)\n", stderr)
                exit(1)
            }
        }
        application.run()
    }

    /// No panels or system input source changes. Exercise the same session used by the controller.
    private static func checkInputSource() {
        typealias Mode = LauncherController.InitialMode
        precondition(Mode.search(query: nil).usesLauncherInputSource)
        precondition(Mode.launcherFilter(.files, query: "notes").usesLauncherInputSource)
        precondition(Mode.launcherFilter(.contacts, query: nil).usesLauncherInputSource)
        for mode in [Mode.command(query: ""), .windowSearch(query: nil), .menuSearch,
                     .launcherFilter(.menuItems, query: nil), .launcherFilter(.windows, query: nil),
                     .clipboard(query: nil, scope: .all, openedDirectly: true)] {
            precondition(!mode.usesLauncherInputSource)
        }

        var current = "pinyin"
        var writes: [String] = []
        let session = LauncherInputSourceSession(currentID: { current }, select: { id in
            guard id != "missing" else { return false }
            current = id
            writes.append(id)
            return true
        })
        for target in [SettingsPreferences().launcherInputSourceID, "pinyin", "missing"] {
            session.prepare(target: target)
            session.searchFieldDidFocus()
            session.finish()
        }
        session.prepare(target: "ABC")
        session.finish()
        session.searchFieldDidFocus()
        precondition(writes.isEmpty)

        session.prepare(target: "ABC")
        precondition(writes.isEmpty)
        session.searchFieldDidFocus()
        session.selectionDidChange() // Delivery of our own change.
        session.searchFieldDidFocus()
        session.finish()
        session.finish()
        precondition(writes == ["ABC", "pinyin"])

        session.prepare(target: "ABC")
        session.searchFieldDidFocus()
        current = "kana"
        session.selectionDidChange()
        session.searchFieldDidFocus()
        precondition(current == "kana")
        current = "ABC"
        session.selectionDidChange()
        session.finish()
        precondition(current == "ABC" && writes.count == 3)

        current = "pinyin"
        session.prepare(target: "ABC")
        session.searchFieldDidFocus()
        current = "kana"
        session.finish() // Dismissal can precede the change notification.
        precondition(current == "kana" && writes.count == 4)
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "LauncherWindowRegression", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    private struct CompactProvider: SearchProvider {
        let source: SearchSource
        let results: [SearchResult]
        func search(_ query: String, limit: Int) async -> [SearchResult] { Array(results.prefix(limit)) }
    }

    private static func checkFilePreview() async throws {
        let systemKeys = !CommandLine.arguments.contains("--offscreen") && CommandLine.arguments.contains("--system-keys")
        if systemKeys {
            try require(AXIsProcessTrusted() && CGPreflightPostEventAccess(),
                        "system shortcut checks require existing Accessibility permission")
        }
        let inputSource = systemKeys ? TISCopyCurrentKeyboardInputSource().takeRetainedValue() : nil
        defer {
            if let inputSource, !CFEqual(inputSource, TISCopyCurrentKeyboardInputSource().takeRetainedValue()) {
                TISSelectInputSource(inputSource)
            }
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-file-preview-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let markdown = root.appending(path: "Preview.MD")
        let image = root.appending(path: "Preview.png")
        let video = root.appending(path: "Preview.mp4")
        let clipboardImage = root.appending(path: "clipboard.img")
        let other = root.appending(path: "Preview.zip")
        let csv = root.appending(path: "Preview.csv")
        let json = root.appending(path: "Preview.JSON")
        let source = root.appending(path: "Preview.swift")
        let csvText = "name,city\r\nAsky,上海\r\n"
        let jsonText = "{\n  \"name\": \"Asky\"\n}"
        let sourceText = "import Foundation\n\nfunc greet(_ name: String) -> String {\n    \"Hello, \\(name)\"\n}\n"
        let folder = root.appending(path: "Preview.folder.md", directoryHint: .isDirectory)
        let document = "# Project notes\n\n**Images** and Markdown share a preview.\n\n- One\n- Two\n\n![Example](Preview.png)\n\n```swift\nlet name = \"Asky\"\n```"
        try Data(document.utf8).write(to: markdown)
        try Data([0x50, 0x4b, 0x03, 0x04]).write(to: other)
        try Data(csvText.utf8).write(to: csv)
        try jsonText.data(using: .utf16)!.write(to: json)
        try Data(sourceText.utf8).write(to: source)
        try Data([0x00, 0x00, 0x00, 0x18]).write(to: video)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let bitmap = NSImage(size: NSSize(width: 320, height: 180), flipped: false) { frame in
            NSGradient(starting: .systemBlue, ending: .systemTeal)?.draw(in: frame, angle: 0)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(x: 108, y: 38, width: 104, height: 104)).fill()
            return true
        }
        let png = NSBitmapImageRep(data: bitmap.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        try png.write(to: image)
        try png.write(to: clipboardImage)

        switch try await PreviewFile(url: markdown)?.load() {
        case .markdown(let text, let directory):
            try require(text == document && directory.path == root.resolvingSymlinksInPath().path,
                        "read the original Markdown and its directory")
        default:
            try require(false, "decode an uppercase Markdown extension")
        }
        let embedded = await PreviewFile.loadMarkdownImage(at: image, in: root, maxPixelSize: 320)
        try require(embedded?.width == 320, "resolve local images inside the Markdown directory")

        if CommandLine.arguments.contains("--offscreen") {
            precondition(app.keychain.isIsolated)
            try await GlobalPreviewRegression.checkZoom(app, image: image, clipboardImage: clipboardImage)
            try await GlobalPreviewRegression.run(app: app, files: [markdown, image, video, csv, json, source],
                                                  unsupported: [other, folder], csv: csv, csvText: csvText)
            return
        }

        func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow, repeatKey: Bool = false) {
            let character = switch code {
            case 16: "y"
            case 36: "\r"
            case 40: "k"
            case 49: " "
            case 53: "\u{1B}"
            default: "p"
            }
            window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: repeatKey, keyCode: code)!)
        }

        func capture(_ label: String, window: NSWindow) async throws {
            guard CommandLine.arguments.contains("--capture") else { return }
            try await Task.sleep(for: .milliseconds(250))
            let process = Process()
            process.executableURL = URL(filePath: "/usr/sbin/screencapture")
            let appearance = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])?.rawValue ?? "system"
            let frame = window.frame.integral
            let top = (NSScreen.screens.first?.frame.maxY ?? frame.maxY) - frame.maxY
            let region = [frame.minX, top, frame.width, frame.height].map { String(Int($0)) }.joined(separator: ",")
            process.arguments = ["-x", "-R" + region, "build/file-preview-\(appearance)-\(label).png"]
            try process.run()
            while process.isRunning { try await Task.sleep(for: .milliseconds(20)) }
            try require(process.terminationStatus == 0, "capture the visible window")
        }

        func previewShortcut(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow) async throws {
            guard systemKeys else { key(code, modifiers, in: window); return }
            try require(window.isKeyWindow, "the target window must own the keyboard before posting a shortcut")
            var flags: CGEventFlags = []
            if modifiers.contains(.command) { flags.insert(.maskCommand) }
            if modifiers.contains(.control) { flags.insert(.maskControl) }
            if modifiers.contains(.shift) { flags.insert(.maskShift) }
            if modifiers.contains(.option) { flags.insert(.maskAlternate) }
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
                event.flags = flags
                event.post(tap: .cghidEventTap)
                try await Task.sleep(for: .milliseconds(30))
            }
        }

        func open(_ label: String, from panel: NSWindow, code: UInt16 = 16,
                  modifiers: NSEvent.ModifierFlags = .command) async throws -> NSWindow {
            try await previewShortcut(code, modifiers, in: panel)
            for _ in 0..<15 {
                if let preview = ContentPreviewWindow.quick.window, preview.isKeyWindow, preview.title == label { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            if let inputSource {
                try require(CFEqual(inputSource, TISCopyCurrentKeyboardInputSource().takeRetainedValue()),
                            "opening a preview preserves the system input source")
            }
            let window = ContentPreviewWindow.quick.window
            try require(window?.title == label && window?.isKeyWindow == true && panel.isVisible,
                        "the shortcut opens \(label) above the originating panel. Key window: \(NSApp.keyWindow?.title ?? "none")")
            let preview = window!
            if let screen = panel.screen, screen.visibleFrame.contains(panel.frame),
               panel.frame.width <= screen.visibleFrame.width - 32 {
                try require(preview.frame == panel.frame, "Quick Preview must cover the originating panel exactly")
            }
            key(code, modifiers, in: preview, repeatKey: true)
            try require(preview.isVisible, "holding the shortcut keeps the preview open")
            let origin = panel is LauncherPanel ? "launcher" : "clipboard"
            try await capture("\(origin)-\(label)", window: preview)
            return preview
        }

        func checkText(_ expected: String, in window: NSWindow, highlighted: Bool) async throws {
            func textView(in view: NSView) -> NSTextView? {
                if let text = view as? NSTextView { return text }
                return view.subviews.lazy.compactMap { textView(in: $0) }.first
            }
            for _ in 0..<30 {
                if let content = window.contentView, let view = textView(in: content), view.string == expected {
                    try require(view.isSelectable && !view.isEditable, "preview text is selectable and read-only")
                    let color = view.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
                    try require((color != nil && color != .labelColor) == highlighted,
                                "source files use syntax colors while plain text keeps the label color")
                    return
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            try require(false, "the preview displays the original text of \(window.title)")
        }

        func checkVideo(in window: NSWindow) async throws {
            func playerView(in view: NSView) -> AVPlayerView? {
                if let player = view as? AVPlayerView { return player }
                return view.subviews.lazy.compactMap { playerView(in: $0) }.first
            }
            for _ in 0..<30 {
                if let content = window.contentView, let view = playerView(in: content), view.player != nil { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            try require(false, "the preview displays a native video player for \(window.title)")
        }

        func checkLauncherPreview() async throws {
            let results = [markdown, image, video, csv, json, source, other, folder].map { url in
                SearchResult(source: .file, target: TargetRef(kind: "file", identifier: url.path),
                             title: url.lastPathComponent, actions: [.open, .revealInFinder], score: 100)
            }
            let model = LauncherModel(app: app, searchProviders: [CompactProvider(source: .file, results: results)])
            let launcher = LauncherController(model: model)
            model.query = "Preview"
            launcher.show()
            defer { launcher.hide() }
            guard let launcherPanel = NSApp.windows.first(where: { $0 is LauncherPanel }) as? LauncherPanel else {
                throw NSError(domain: "AskyFilePreview", code: 1)
            }
            for _ in 0..<80 {
                if model.results.filter({ $0.source == .file }).count == results.count { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            try require(launcherPanel.isVisible && model.results.filter({ $0.source == .file }).count == results.count,
                        "launcher and file fixtures must be visible before testing")
            func selectLauncherFile(_ url: URL) throws {
                guard let index = model.results.firstIndex(where: { $0.target.identifier == url.path }) else {
                    throw NSError(domain: "AskyFilePreview", code: 4,
                                  userInfo: [NSLocalizedDescriptionKey: "Missing launcher fixture \(url.lastPathComponent)"])
                }
                model.selection = index
            }

            for url in [markdown, image, video, csv, json, source] {
                try selectLauncherFile(url)
                try require(model.secondaryActions.first?.title == "快速预览" &&
                            model.secondaryActions.first?.shortcut == "⌘ Y",
                            "supported files show Quick Preview first with its shortcut")
                let preview = try await open(url.lastPathComponent, from: launcherPanel)
                if let expected = [csv: csvText, json: jsonText, source: sourceText][url] {
                    try await checkText(expected, in: preview, highlighted: url == source)
                } else if url == video {
                    try await checkVideo(in: preview)
                }
                key(53, [], in: preview)
                try await Task.sleep(for: .milliseconds(100))
                try require(!preview.isVisible && launcherPanel.isKeyWindow, "Escape restores the search field")
                try require(model.query == "Preview" && model.selectedActionResult?.target.identifier == url.path,
                            "closing a preview preserves the search and selected result")
            }
            try selectLauncherFile(markdown)
            key(40, .command, in: launcherPanel)
            try require(model.isActionsMenuPresented && model.actionSelection == 0 &&
                        model.secondaryActions.first?.title == "快速预览",
                        "More opens with Quick Preview highlighted")
            try await capture("launcher-more", window: launcherPanel)
            try require(app.preferences.setShortcut(.launcherPreview, .init(code: 35, modifiers: 4608, label: "⌃⇧ P")),
                        "launcher preview shortcut can be remapped")
            try require(model.secondaryActions.first?.shortcut == "⌃⇧ P", "More shows the configured shortcut")
            key(36, [], in: launcherPanel)
            guard let menuPreview = ContentPreviewWindow.quick.window else {
                throw NSError(domain: "AskyFilePreview", code: 3)
            }
            try require(menuPreview.isKeyWindow && menuPreview.title == markdown.lastPathComponent && !model.isActionsMenuPresented,
                        "Return on the first menu item opens the file preview")
            key(53, [], in: menuPreview)
            try await Task.sleep(for: .milliseconds(100))
            try selectLauncherFile(other)
            key(35, [.control, .shift], in: launcherPanel)
            try require(ContentPreviewWindow.quick.window?.isVisible == false, "archives have no preview")
            for url in [other, folder] {
                try selectLauncherFile(url)
                try require(!model.secondaryActions.contains { $0.title == "快速预览" },
                            "unsupported files and folders omit Quick Preview")
            }
        }

        NSApp.activate(ignoringOtherApps: true)
        if !CommandLine.arguments.contains("--clipboard-only") { try await checkLauncherPreview() }

        let store = ClipboardStore(app.store)
        let clipboardText = "Clipboard text\nSecond line"
        let entries = [
            ClipboardItem(kind: .image, filePath: clipboardImage.path, byteSize: png.count, contentHash: "image"),
            ClipboardItem(kind: .file, text: markdown.lastPathComponent, filePaths: [markdown.path], byteSize: 1, contentHash: "markdown"),
            ClipboardItem(kind: .file, text: csv.lastPathComponent, filePaths: [csv.path], byteSize: 1, contentHash: "csv"),
            ClipboardItem(kind: .file, text: video.lastPathComponent, filePaths: [video.path], byteSize: 4, contentHash: "video"),
            ClipboardItem(kind: .text, text: clipboardText, byteSize: clipboardText.utf8.count, contentHash: "text"),
            ClipboardItem(kind: .file, text: "Multiple", filePaths: [image.path, markdown.path], byteSize: 1, contentHash: "multi"),
            ClipboardItem(kind: .file, text: folder.lastPathComponent, filePaths: [folder.path], byteSize: 1, contentHash: "folder")
        ]
        for item in entries { try store.insert(item) }
        let clipboard = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
        clipboard.show()
        defer { clipboard.hide() }
        for _ in 0..<80 {
            if clipboard.items.count == entries.count { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let clipboardPanel = NSApp.windows.first(where: {
            $0.title == NSLocalizedString("剪贴板历史", comment: "") && $0.isVisible
        }), clipboard.items.count == entries.count else {
            throw NSError(domain: "AskyFilePreview", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Clipboard and history fixtures must be visible before testing"])
        }
        let previewable: [(ClipboardItem, String)] = [
            (entries[0], entries[0].imageTitle),
            (entries[1], markdown.lastPathComponent),
            (entries[2], csv.lastPathComponent),
            (entries[3], video.lastPathComponent),
            (entries[4], "Clipboard text")
        ]
        for (item, title) in previewable {
            clipboard.select(item)
            try require(clipboard.actionKinds == [.preview, .copy, .askAI, .delete, .clearAll],
                        "without a paste target, previewable entries offer copy and omit paste formats")
            let preview = try await open(title, from: clipboardPanel)
            if item.filePaths == [csv.path] { try await checkText(csvText, in: preview, highlighted: false) }
            else if item.filePaths == [video.path] { try await checkVideo(in: preview) }
            else if item.kind == .text { try await checkText(clipboardText, in: preview, highlighted: false) }
            try await previewShortcut(16, .command, in: preview)
            try await Task.sleep(for: .milliseconds(100))
            try require(!preview.isVisible && clipboardPanel.isKeyWindow && clipboard.selectedItem?.id == item.id,
                        "Command-Y closes the preview and restores the clipboard selection")
        }
        clipboard.select(entries[5])
        key(16, .command, in: clipboardPanel)
        try require(ContentPreviewWindow.quick.window?.isVisible == false, "a batch of files has no single-file preview")
        for item in entries.dropFirst(5) {
            clipboard.select(item)
            try require(clipboard.actionKinds == [.copy, .askAI, .delete, .clearAll],
                        "clipboard multi-file records and folders omit Quick Preview")
        }
        clipboard.select(entries[0])
        key(40, .command, in: clipboardPanel)
        try require(clipboard.isActionsMenuPresented && clipboard.actionSelection == 0,
                    "Clipboard More opens with Quick Preview highlighted")
        try await capture("clipboard-more", window: clipboardPanel)
        key(36, [], in: clipboardPanel)
        try require(ContentPreviewWindow.quick.window?.isKeyWindow == true &&
                    ContentPreviewWindow.quick.window?.title == entries[0].imageTitle && !clipboard.isActionsMenuPresented,
                    "Return on the first clipboard menu item opens the original image")
        if let preview = ContentPreviewWindow.quick.window { key(53, [], in: preview) }
        try await Task.sleep(for: .milliseconds(100))
        clipboard.select(entries[1])
        try require(app.preferences.setShortcut(.clipboardPreview, .init(code: 35, modifiers: 4608, label: "⌃⇧ P")),
                    "an unused shortcut can replace the clipboard default")
        try require(clipboard.actionKinds.first?.shortcut.map { clipboard.shortcutPreferences.shortcut($0).label } == "⌃⇧ P",
                    "the Clipboard More row follows the configured preview shortcut")
        key(40, .command, in: clipboardPanel)
        try await Task.sleep(for: .milliseconds(250))
        let menuFrame = clipboard.actionsMenuFrame
        try require(clipboard.isActionsMenuPresented && !menuFrame.isEmpty, "the clipboard menu is laid out before clicking")
        let previewRow = NSPoint(x: menuFrame.midX, y: menuFrame.maxY - 26)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let click = NSEvent.mouseEvent(with: type, location: previewRow, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: clipboardPanel.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
            NSApp.postEvent(click, atStart: false)
        }
        try await Task.sleep(for: .milliseconds(150))
        try require(ContentPreviewWindow.quick.window?.isKeyWindow == true &&
                    ContentPreviewWindow.quick.window?.title == markdown.lastPathComponent && !clipboard.isActionsMenuPresented,
                    "clicking the first clipboard menu row opens the Markdown preview")
        if let preview = ContentPreviewWindow.quick.window { key(53, [], in: preview) }
        try await Task.sleep(for: .milliseconds(100))
        key(16, .command, in: clipboardPanel)
        try require(ContentPreviewWindow.quick.window?.isVisible == false, "the old shortcut is released on remap")
        let preview = try await open(markdown.lastPathComponent, from: clipboardPanel, code: 35, modifiers: [.control, .shift])
        clipboard.hide()
        try require(!preview.isVisible, "hiding the original panel closes its preview")
    }

    private static func checkAppOpening() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-app-opening-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        for kind in ["app", "launcher-alias"] {
            let target = URL(filePath: "/Applications/Slow Launch Fixture.app")
            let source: SearchSource = kind == "launcher-alias" ? .keyword : .app
            let result = SearchResult(source: source, target: TargetRef(kind: kind, identifier: target.path),
                                      title: "Slow Launch Fixture", actions: [.open], score: 100)
            var pending: CheckedContinuation<Void, Error>?
            var requestedURL: URL?
            var hiddenBeforeLaunch = false
            var completed = false
            let model = LauncherModel(app: app, searchProviders: [CompactProvider(source: source, results: [result])],
                                      applicationOpener: { url in
                requestedURL = url
                hiddenBeforeLaunch = !NSApp.windows.contains { $0 is LauncherPanel && $0.isVisible }
                try await withCheckedThrowingContinuation { pending = $0 }
                completed = true
            })
            let controller = LauncherController(model: model)
            defer { controller.hide() }
            controller.show()
            guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel else {
                throw NSError(domain: "LauncherWindowRegression", code: 1)
            }
            panel.onBlur = {}
            model.query = "slowfixture"
            try await Task.sleep(for: .milliseconds(350))
            try require(model.results.first?.target == result.target,
                        "application result must be selected: kind=\(kind), query=\(model.query), results=\(model.results.map { $0.target })")
            guard let field = panel.contentView.flatMap({ searchField(in: $0) }) else {
                throw NSError(domain: "LauncherWindowRegression", code: 1)
            }
            panel.makeFirstResponder(field)
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: panel.windowNumber, context: nil, characters: "\r",
                                        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            panel.sendEvent(event)
            try await Task.sleep(for: .milliseconds(30))
            try require(requestedURL == target && pending != nil, "Return must request exactly the selected application")
            try require(hiddenBeforeLaunch && !controller.isVisible && model.results.isEmpty,
                        "launcher must hide and release results before waiting for application startup")
            try require(model.query.isEmpty && !completed, "reset must complete while launch is pending")

            // A new session must remain usable while the old launch is suspended.
            controller.show()
            panel.onBlur = {}
            model.query = "next session"
            try await Task.sleep(for: .milliseconds(30))
            try require(controller.isVisible && model.query == "next session" && !completed,
                        "a slow target must not prevent reopening and typing")
            pending?.resume()
            pending = nil
            try await Task.sleep(for: .milliseconds(30))
            try require(completed && controller.isVisible && model.query == "next session",
                        "late launch completion must not reset or hide the newer session")
            controller.hide()
            print("PASS: \(kind) Return hides before slow startup; new session remains responsive")
        }
        do {
            try await ToolService.openLauncherApplication(root.appending(path: "Missing.app"))
            throw NSError(domain: "LauncherWindowRegression", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "missing application unexpectedly opened"])
        } catch let error as NSError where error.domain != "LauncherWindowRegression" {
            print("PASS: async launch reports missing application: \(error.domain) \(error.code)")
        }
    }

    private static func checkCommandActions() async throws {
        let appearance = NSApp.appearance?.name ?? .aqua
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-command-actions-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        app.preferences.appearance = appearance == .darkAqua ? "dark" : "light"
        let model = LauncherModel(app: app, searchProviders: [])
        let controller = LauncherController(model: model)
        var settings: NSWindow?
        app.onOpenSettings = {
            if settings == nil {
                settings = SettingsWindow.make(app: app)
                settings?.isReleasedWhenClosed = false
            }
            NSApp.activate(ignoringOtherApps: true)
            settings?.makeKeyAndOrderFront(nil)
        }
        defer { controller.hide(); settings?.close() }
        func selectGoogle() throws {
            guard let index = model.results.firstIndex(where: { $0.title.contains("Google") }) else {
                throw NSError(domain: "CommandActions", code: 1, userInfo: [NSLocalizedDescriptionKey: "missing Google query=\(model.query) results=\(model.results.map(\.title))"])
            }
            model.selection = index
        }
        func action(_ editing: Bool) throws -> LauncherAction {
            guard let action = model.secondaryActions.first(where: {
                if editing, case .editCommand("go") = $0.kind { return true }
                if !editing, case .disableCommand("go") = $0.kind { return true }
                return false
            }) else { throw NSError(domain: "CommandActions", code: 2) }
            return action
        }
        func focusedTrigger() -> String? {
            (settings?.firstResponder as? NSTextView)?.string
        }
        for keyword in ["go", "google"] {
            app.preferences.commandKeywords["go"] = keyword == "go" ? nil : keyword
            NSApp.activate(ignoringOtherApps: true)
            controller.show()
            (NSApp.windows.first { $0 is LauncherPanel && $0.isVisible } as? LauncherPanel)?.onBlur = {}
            try await Task.sleep(for: .milliseconds(350))
            model.query = keyword
            try await Task.sleep(for: .milliseconds(200))
            try selectGoogle()
            try require(model.toggleActionsMenu(), "command must offer More")
            let disable = try action(false)
            try require(disable.isNegative, "Disable must use negative presentation")
            try await Task.sleep(for: .milliseconds(250))
            let panel = NSApp.windows.first { $0 is LauncherPanel && $0.isVisible }!
            let capture = Process()
            capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-l", String(panel.windowNumber),
                                 "build/command-actions-\(NSApp.appearance!.name.rawValue)-\(keyword).png"]
            try capture.run(); capture.waitUntilExit()
            try require(capture.terminationStatus == 0, "command menu screenshot must succeed")
            model.performLauncherAction(try action(true))
            try await Task.sleep(for: .milliseconds(500))
            try require(app.settingsTab == SettingsPage.keywords.rawValue, "Edit must open command settings")
            let settingsCapture = Process()
            settingsCapture.executableURL = URL(filePath: "/usr/sbin/screencapture")
            settingsCapture.arguments = ["-x", "-l", String(settings!.windowNumber),
                                 "build/command-settings-\(NSApp.appearance!.name.rawValue)-\(keyword).png"]
            try settingsCapture.run(); settingsCapture.waitUntilExit()
            try require(settingsCapture.terminationStatus == 0, "settings screenshot must succeed")
            try require(focusedTrigger() == keyword, "Edit must focus the matching trigger field")
            // Requesting the same command again must also focus an existing settings window.
            settings?.makeFirstResponder(nil)
            app.editCommand("go")
            try await Task.sleep(for: .milliseconds(250))
            try require(focusedTrigger() == keyword, "repeat Edit must restore focus")
            settings?.orderOut(nil)
            model.query = keyword + " SwiftUI"
            try await Task.sleep(for: .milliseconds(200))
            try selectGoogle()
            model.performLauncherAction(try action(false))
            try require(app.preferences.disabledBuiltInCommands.contains("go"), "Disable must clear settings checkbox state")
            try require(!model.results.contains { $0.title.contains("Google") }, "Disable must refresh search results")
            let saved = app.store.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self)
            try require(saved?.disabledBuiltInCommands.contains("go") == true, "Disable must persist")
            app.preferences.disabledBuiltInCommands.remove("go")
            settings?.close()
            settings = nil
        }
        print("command actions: default/custom trigger, negative Disable, settings focus/repeat focus, scoped disable and persistence passed")
    }

    private static func checkLifecycle() async throws {
        let panel = LauncherPanel()
        let presenter = WindowPresentation()
        panel.alphaValue = 0.8
        try require(presenter.prepareForActivation(panel, reveal: nil) && panel.alphaValue == 0,
                    "a pending activation must start transparent")
        try await Task.sleep(for: .milliseconds(550))
        try require(abs(panel.alphaValue - 0.8) < 0.01 && !panel.isVisible,
                    "a denied activation must release transparency without ordering the panel")
        try require(presenter.prepareForActivation(panel, reveal: nil), "the watchdog must release the pending slot")
        presenter.yieldToAuthentication()
        try require(abs(panel.alphaValue - 0.8) < 0.01, "cancelling must restore the original alpha")

        let buttons = [NSButton(), NSButton(), NSButton()]
        buttons[1].keyEquivalent = "\r"
        buttons[2].keyEquivalent = "\u{1b}"
        func response(_ focus: NSButton?) -> NSApplication.ModalResponse? {
            let specs = AppDialogPresenter.makeButtonSpecs(from: buttons) { _ in }
            return AppDialogPresenter.returnResponse(buttons: specs, responder: focus) { buttons[$0] }
        }
        try require(response(nil) == .alertSecondButtonReturn, "Return must honor a non-first default")
        try require(response(buttons[2]) == .alertThirdButtonReturn, "a focused cancel button must win")
        buttons[2].isEnabled = false
        try require(response(buttons[2]) == .alertSecondButtonReturn, "disabled focus must fall back to the default")
        buttons[1].isEnabled = false
        try require(response(nil) == nil, "Return must never execute a disabled default")
        buttons[0].keyEquivalent = "\r"
        try require(response(nil) == .alertFirstButtonReturn, "the ordinary default must still work")

        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-lifecycle-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        try require(app.keychain.isIsolated, "Lifecycle checks require isolated credentials")
        let model = LauncherModel(app: app, searchProviders: [])
        model.results = [SearchResult(source: .file, target: TargetRef(kind: "file", identifier: root.path),
                                      title: "Fixture", actions: [.open, .revealInFinder], score: 1)]
        model.inputRevision += 1
        try require(!model.copySelectedPath() && !model.revealSelectionInFinder(), "reject stale paths")
        model.publishedRevision = model.inputRevision
        model.results = [SearchResult(source: .keyword, target: TargetRef(kind: "launcher-alias", identifier: root.path),
                                      title: "Removed alias", actions: [.open, .revealInFinder], score: 1)]
        try require(!model.copySelectedPath() && !model.revealSelectionInFinder(), "reject revoked aliases")
        let before = model.inputRevision
        model.chromeConfigurationChanged()
        try require(model.inputRevision == before, "provider notifications must not restart hidden search")
        model.prepareForPresentation()
        try require(model.inputRevision > before, "presenting must pick up deferred changes")
        model.menuAccessibilityChecker = { false }
        model.enterMenuSearch(directly: true)
        try require(model.isPresented, "a scope change must keep a presented launcher active")
        let actionRevision = model.inputRevision
        let chrome = Task<Void, Never> {}
        let transport = Task<Void, Never> {}
        let terminal = Task<Void, Never> {}
        model.chromeSwitchTask = chrome
        model.nowPlayingTransportTask = transport
        model.terminalTask = terminal
        var ran = false
        model.runWindowAction { _, _ in ran = true }
        let windowTask = model.windowActionTasks.values.first
        model.observeWindowTerminations()
        model.reset()
        await windowTask?.value
        try require(!ran && windowTask?.isCancelled == true && chrome.isCancelled && terminal.isCancelled && transport.isCancelled,
                    "reset must cancel pending actions")
        try require(!model.isCurrentAction(actionRevision) && model.windowTerminationObserver == nil && model.windowSpaceObserver == nil,
                    "reset must invalidate action revisions and remove observers")

        weak var released: SurfaceSpring?
        do {
            let spring = SurfaceSpring()
            spring.animate(to: 10, response: 0, damping: 1, in: panel)
            try require(spring.value == 10, "zero response must snap to the target")
            spring.animate(to: 20, response: 0.25, damping: 1, in: panel)
            released = spring
        }
        try require(released == nil, "display link must not retain a spring for a hidden window")
        let icon = NSImage(size: NSSize(width: 16, height: 16))
        let cached = LauncherActionAppIconCache.rasterized(icon)
        try require(LauncherActionAppIconCache.rasterized(icon) === cached, "a live image must reuse its bitmap")
        LauncherActionAppIconCache.purge()
        try require(LauncherActionAppIconCache.rasterized(icon) !== cached, "purge must release bitmaps")
        try require(!panel.isVisible && !NSApp.isActive, "lifecycle checks must stay offscreen")
        try require(Keychain.systemOperationCount == 0, "Lifecycle checks must not reach the system Keychain")
    }

    private static func checkShortcutKeyCaps() throws {
        let cases: [(String, [LauncherShortcutToken])] = [
            ("", []),
            ("   ", []),
            ("↵", [.icon("return")]),
            ("Return", [.icon("return")]),
            ("Enter", [.icon("return")]),
            ("⌫", [.icon("delete.left")]),
            ("Delete", [.icon("delete.left")]),
            ("←", [.icon("arrow.left")]),
            ("→", [.icon("arrow.right")]),
            ("↑", [.icon("arrow.up")]),
            ("↓", [.icon("arrow.down")]),
            ("Tab", [.text("Tab")]),
            ("Esc", [.text("Esc")]),
            ("⌘ K", [.icon("command"), .text("K")]),
            ("⌘K", [.icon("command"), .text("K")]),
            ("⌘ F", [.icon("command"), .text("F")]),
            ("⌘ ↵", [.icon("command"), .icon("return")]),
            ("⌘ Return", [.icon("command"), .icon("return")]),
            ("⇧⌘ ↵", [.icon("shift"), .icon("command"), .icon("return")]),
            ("⌥⌘ C", [.icon("option"), .icon("command"), .text("C")]),
            ("⌃ Space", [.icon("control"), .text("Space")]),
            ("⌘ ⌫", [.icon("command"), .icon("delete.left")]),
            ("⌘ Delete", [.icon("command"), .icon("delete.left")]),
            ("⇧ ←", [.icon("shift"), .icon("arrow.left")]),
            ("⇧ →", [.icon("shift"), .icon("arrow.right")]),
            ("⌘ ,", [.icon("command"), .text(",")]),
            ("⌘⇧ .", [.icon("command"), .icon("shift"), .text(".")]),
            ("⌃⌥⇧⌘ F12", [.icon("control"), .icon("option"), .icon("shift"), .icon("command"), .text("F12")]),
            ("🌐 E", [.icon("globe"), .text("E")]),
            ("🌐⌃ F", [.icon("globe"), .icon("control"), .text("F")]),
            ("⌥ Key 999", [.icon("option"), .text("Key 999")]),
        ]
        var seenSymbols: Set<String> = []
        for (input, expected) in cases {
            let actual = LauncherActionKeyCap.tokens(for: input)
            try require(actual == expected, "shortcut tokens mismatch for '\(input)': expected \(expected), got \(actual)")
            for token in actual {
                if case .icon(let symbol) = token { seenSymbols.insert(symbol) }
            }
        }
        let defaultLabels = LocalShortcutAction.allCases.map(\.defaultShortcut.label) + [
            LauncherActionShortcut.revealInFinder.label,
            LauncherActionShortcut.copyPath.label,
            LauncherModel.fillAnswerShortcut.label,
            LauncherModel.copyCalculationShortcut.label,
        ]
        for label in defaultLabels {
            let tokens = LauncherActionKeyCap.tokens(for: label)
            try require(!tokens.isEmpty, "default shortcut '\(label)' must produce at least one keycap token")
            for token in tokens {
                if case .icon(let symbol) = token { seenSymbols.insert(symbol) }
            }
        }
        let requiredSymbols: Set<String> = [
            "command", "shift", "option", "control", "globe", "return", "delete.left",
            "arrow.left", "arrow.right", "arrow.up", "arrow.down",
        ]
        try require(requiredSymbols.isSubset(of: seenSymbols), "shortcut token tests must exercise all icon symbols")
        for symbol in requiredSymbols {
            let image = MingCute.image(symbol, size: LauncherActionKeyCap.iconSize)
            try require(image.isTemplate, "shortcut MingCute icon '\(symbol)' must be a template image")
            try require(image.size == NSSize(width: LauncherActionKeyCap.iconSize, height: LauncherActionKeyCap.iconSize),
                        "shortcut MingCute icon '\(symbol)' must match keycap icon size")
        }
        try require(LauncherActionKeyCap.tagHeight == 20 && LauncherActionKeyCap.tagMinWidth == 20 &&
                    LauncherActionKeyCap.tagCornerRadius == 6 && LauncherActionKeyCap.tagSpacing == 4,
                    "keycap geometry constants must match design system")
    }

    private static func checkActionsLayout(hoverOnly: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-actions-layout-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [])
        model.results = [SearchResult(source: .app,
                                      target: TargetRef(kind: "app", identifier: "/System/Applications/Notes.app"),
                                      title: "Notes", actions: [.open, .revealInFinder], score: 1)]
        try require(model.filteredSecondaryActions.isEmpty, "Closed menus must not prepare application actions")
        guard case .menu = model.secondaryActionPresentation else { throw CocoaError(.coderValueNotFound) }
        try require(model.toggleActionsMenu(), "Application actions must open")
        let actions = model.filteredSecondaryActions
        let height = LauncherMorphingActions.menuHeight(for: actions, availableHeight: 460)
        let width = LauncherLayout.searchableActionsMenuWidth
        try require(width == 350 && height == 280, "Long menus must be capped including the search footer")
        try require(LauncherMorphingActions.menuHeight(for: actions, availableHeight: 220) == 220,
                    "Menu must fit shorter launcher windows")
        let panel = LauncherPanel()
        panel.setContentSize(NSSize(width: width, height: height))
        let view = NSHostingView(rootView: LauncherMorphingActions(model: model, menuHeight: height))
        panel.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        guard let scroll = scrollView(in: view), let document = scroll.documentView else {
            throw CocoaError(.coderValueNotFound)
        }
        try require(!panel.isVisible && !NSApp.isActive, "Menu layout test must stay offscreen")
        try require(abs(scroll.contentSize.width - width) < 1 && abs(document.frame.width - width) < 1,
                    "Scrolling must preserve the full row width even with always-visible scroll bars")
        try require(abs(scroll.contentSize.height + LauncherActionsSearchFooter.totalHeight - height) < 1,
                    "Search must sit below the scrollable list")
        for _ in 1..<actions.count { model.move(1) }
        try await Task.sleep(for: .milliseconds(150))
        try require(model.actionSelection == actions.count - 1 &&
                    scroll.documentVisibleRect.maxY >= document.bounds.maxY - 1,
                    "Keyboard navigation must scroll the last action and its bottom padding into view")
        func checkBoundary(_ step: Int, _ index: Int) async throws {
            let revision = model.actionNavigation.revision
            let origin = scroll.contentView.bounds.minY
            for _ in 0..<5 {
                model.move(step)
                try await Task.sleep(for: .milliseconds(16))
                try require(model.actionSelection == index && model.actionNavigation.revision == revision &&
                            scroll.contentView.bounds.minY == origin, "Repeated arrows must stop at the menu edge")
            }
        }
        try await checkBoundary(1, actions.count - 1)
        for _ in 1..<actions.count { model.move(-1) }
        try await Task.sleep(for: .milliseconds(150))
        try require(scroll.documentVisibleRect.minY < 1, "Returning to the first action must restore the top inset")
        try await checkBoundary(-1, 0)
        try await checkClippedActionHover(model, scroll: scroll, document: document)
        // Scrolling slides rows under a resting pointer. Highlighting one of them must never scroll
        // the list back, or the menu fights the user's scroll and never settles.
        for _ in 1..<actions.count { model.move(1) }
        try await Task.sleep(for: .milliseconds(150))
        let scrolledToBottom = scroll.documentVisibleRect
        model.actionSelection = 0
        try await Task.sleep(for: .milliseconds(200))
        try require(scroll.documentVisibleRect == scrolledToBottom,
                    "A row the pointer highlights must not scroll the menu: \(scroll.documentVisibleRect) moved from \(scrolledToBottom)")
        try checkPointerHoverGate()
        if hoverOnly { return }
        model.actionSearchQuery = "copy bundle"
        let filtered = model.filteredSecondaryActions
        let shortHeight = LauncherMorphingActions.menuHeight(for: filtered, availableHeight: 460)
        let singleRowHeight = 2 * SettingsChoiceLayout.menuPadding + 36 + LauncherActionsSearchFooter.totalHeight
        try require(filtered.count == 1 && shortHeight == singleRowHeight,
                    "Expected one filtered row at \(singleRowHeight) pt, got \(filtered.count) rows at \(shortHeight) pt")
        try await checkAppMenuLayout(app)
        try await checkOtherActions(app: app)
        try await checkSearchFade()
        try await checkLauncherScrollFade()
    }

    private static func checkAppMenuLayout(_ app: AppModel) async throws {
        var invoked: [String] = []
        var openedAppMenuURL: URL?
        let appMenuActions = LauncherAppMenuActions(
            settingsShortcut: "⌘ ,",
            openSettings: { invoked.append("settings") },
            openAbout: { invoked.append("about") },
            openURL: { openedAppMenuURL = $0; invoked.append($0.absoluteString) },
            quit: { invoked.append("quit") }
        )
        let appMenuItems = LauncherAppMenuCatalog.items(actions: appMenuActions)
        try require(appMenuItems.first?.id == "latest-release" && appMenuItems.count == 9,
                    "bottom-left app menu must start with latest release item and keep all 9 items")
        let chat = AgentView(model: AgentModel(app: app))
        for (local, count) in [([], 9), (chat.headerMenuItems, 13), (app.notepadModel.windowMenuItems, 20)] {
            let combined = LauncherAppMenuCatalog.filteredItems(query: "", actions: appMenuActions, windowItems: local)
            let shared = combined.suffix(9)
            try require(combined.count == count && Set(combined.map(\.id)).count == count
                        && shared.map(\.id) == ["latest-release", "feedback", "changelog", "about", "settings",
                                               "github", "x", "contact", "quit"]
                        && shared.map(\.icon) == appMenuItems.map(\.icon) && shared.map(\.group) == appMenuItems.map(\.group)
                        && shared.map(\.shortcut) == appMenuItems.map(\.shortcut), "Common app menu order and artwork")
            invoked.removeAll()
            shared.forEach { $0.action() }
            let urls = [LauncherAppMenuCatalog.latestReleaseURL, LauncherAppMenuCatalog.feedbackURL,
                        LauncherAppMenuCatalog.changelogURL, LauncherAppMenuCatalog.repositoryURL,
                        LauncherAppMenuCatalog.xProfileURL, LauncherAppMenuCatalog.contactAuthorURL].map(\.absoluteString)
            try require(invoked == Array(urls.prefix(3)) + ["about", "settings"] + Array(urls.suffix(3)) + ["quit"],
                        "App menu dispatch must preserve every callback")
        }
        appMenuItems.first?.action()
        try require(openedAppMenuURL == ToolService.appRepositoryURL.appendingPathComponent("releases/latest"),
                    "latest release item must open GitHub releases/latest")
        let fullListHeight = LauncherAppMenuCatalog.listHeight(for: appMenuItems)
        let fullMenuHeight = LauncherAppMenuCatalog.menuHeight(for: appMenuItems, availableHeight: 440)
        try require(fullMenuHeight == LauncherLayout.searchableActionsMenuMaxHeight &&
                    fullListHeight > fullMenuHeight - LauncherActionsSearchFooter.totalHeight,
                    "bottom-left app menu must cap at 280 pt and scroll above its bottom search bar")
        try require(LauncherAppMenuCatalog.filteredItems(query: "release", actions: appMenuActions).contains { $0.id == "latest-release" } &&
                    LauncherAppMenuCatalog.filteredItems(query: ToolService.currentAppVersion, actions: appMenuActions).contains { $0.id == "latest-release" } &&
                    LauncherAppMenuCatalog.filteredItems(query: "社区", actions: appMenuActions).map(\.id) == ["github", "x", "contact"] &&
                    LauncherAppMenuCatalog.filteredItems(query: "zzzz-no-match", actions: appMenuActions).isEmpty,
                    "bottom-left app menu search must filter by release, installed version, community keywords, and empty state")
        let panel = LauncherPanel()
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: 460))
        let host = NSHostingView(rootView: Color.clear
            .frame(width: LauncherLayout.toolbarWidth, height: 460)
            .overlay(alignment: .bottomLeading) {
                LauncherAppMenuTriggerPlaceholder()
                    .padding([.leading, .bottom], GlassWindowLayout.edgeInset)
            }
            .overlayPreferenceValue(LauncherAppMenuAnchorKey.self) { anchor in
                if let anchor {
                    LauncherAppMenuOverlay(anchor: anchor, isPresented: .constant(true), actions: appMenuActions)
                }
            })
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        try require(!panel.isVisible && !NSApp.isActive, "App menu layout test must stay offscreen")
        guard let scroll = scrollView(in: host), let document = scroll.documentView else {
            throw CocoaError(.coderValueNotFound)
        }
        let expectedWidth = AppMenuWidth.preferred(for: appMenuItems)
        try require(abs(scroll.contentSize.width - expectedWidth) < 1 &&
                    abs(document.frame.width - expectedWidth) < 1 && LauncherLayout.searchableActionsMenuWidth == 350,
                    "The compact app menu must preserve its row width independently of contextual actions")
        try require(abs(scroll.contentSize.height + LauncherActionsSearchFooter.totalHeight - fullMenuHeight) < 1 &&
                    document.bounds.height > scroll.contentSize.height,
                    "App menu search footer must sit below the scrolling menu list within 280 pt")
    }

    private static func checkClippedActionHover(_ model: LauncherModel, scroll: NSScrollView, document: NSView) async throws {
        func firstRow(_ view: NSView) -> MoreActionPointer.TrackingView? {
            if let row = view as? MoreActionPointer.TrackingView, row.row?.index == 0 { return row }
            return view.subviews.lazy.compactMap { firstRow($0) }.first
        }
        model.actionSelection = 1
        try await Task.sleep(for: .milliseconds(100))
        let revision = model.actionNavigation.revision
        let clip = scroll.contentView
        guard let first = firstRow(document) else { throw CocoaError(.coderValueNotFound) }
        var destination = clip.bounds
        destination.origin.y = first.convert(first.bounds, to: clip).midY
        clip.scroll(to: clip.constrainBoundsRect(destination).origin)
        scroll.reflectScrolledClipView(clip)
        try await Task.sleep(for: .milliseconds(100))
        guard let row = firstRow(document), let window = row.window else { throw CocoaError(.coderValueNotFound) }
        let offset = clip.bounds.origin
        let visible = row.convert(clip.bounds, from: clip).intersection(row.bounds)
        try require(visible.height > 0 && visible.height < row.bounds.height,
                    "Expected a clipped first row, got \(visible) in \(row.bounds), clip \(clip.bounds), requested \(destination)")
        try require(model.actionSelection == 1, "Scrolling under a stationary pointer changed the highlight")
        guard let owner = row.trackingAreas.first(where: { $0.options.contains(.mouseMoved) })?.owner as? NSView else {
            throw CocoaError(.coderValueNotFound)
        }
        // Deliver only to the offscreen row's tracking owner. The clipped portion must ignore motion.
        func move(to y: CGFloat) {
            let point = row.convert(NSPoint(x: visible.midX, y: y), to: nil)
            let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
            owner.mouseMoved(with: event)
        }
        move(to: visible.minY > row.bounds.minY ? row.bounds.minY + 1 : row.bounds.maxY - 1)
        try require(model.actionSelection == 1, "Clipped content must ignore pointer movement")
        move(to: visible.midY)
        try await Task.sleep(for: .milliseconds(150))
        try require(model.actionSelection == 0 && model.actionNavigation.revision == revision && clip.bounds.origin == offset,
                    "Hovering the visible part of the first action must highlight it without scrolling")
    }

    private static func checkPointerHoverGate() throws {
        var pointer = NSPoint.zero
        let gate = PointerHoverGate(location: { pointer })
        try require(gate.allowsHover(), "the first hover must count as pointer movement")
        try require(!gate.allowsHover(), "rows sliding under a resting pointer must not count as pointer movement")
        pointer.x += 1
        try require(gate.allowsHover(), "moving the pointer must allow hover again")
        gate.reset()
        try require(!gate.allowsHover(), "content appearing under a resting pointer must not count as pointer movement")
    }

    private static func checkLauncherScrollFade() async throws {
        let header = LauncherLayout.inputHeight
        let panel = LauncherPanel()
        panel.setContentSize(NSSize(width: 180, height: 160))
        let view = NSHostingView(rootView:
            VStack(spacing: 0) {
                Color.clear.frame(height: header)
                LauncherScrollView(headerHeight: header) {
                    VStack(spacing: 0) {
                        ForEach(0..<8, id: \.self) { _ in Color.white.frame(height: 40) }
                    }
                }
            }
            .frame(width: 180, height: 160)
            .background(Color.black)
        )
        view.sizingOptions = []
        panel.contentView = view
        view.layoutSubtreeIfNeeded()

        func sample(at offset: CGFloat, ys: [CGFloat] = [30, 50, 70]) async throws -> [CGFloat] {
            guard let view = panel.contentView, let scroll = scrollView(in: view) else {
                throw CocoaError(.coderValueNotFound)
            }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(100))
            view.layoutSubtreeIfNeeded()
            try require(!panel.isVisible && !NSApp.isActive, "Launcher fade test must stay offscreen")
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw CocoaError(.fileWriteUnknown)
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsHigh) / view.bounds.height
            return try ys.map { y in
                guard let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: Int(y * scale))?
                    .usingColorSpace(.sRGB) else { throw CocoaError(.coderValueNotFound) }
                return color.brightnessComponent
            }
        }
        let top = try await sample(at: 0)
        if let scroll = scrollView(in: view) {
            try require((scroll.layer?.filters ?? []).isEmpty && !scroll.layerUsesCoreImageFilters,
                        "Resting launcher scroll view must never attach Core Image filters that downscale Retina rows")
        }
        let scrolled = try await sample(at: 40, ys: [header / 2, header * 0.75, header + 10])
        if let scroll = scrollView(in: view) {
            try require((scroll.layer?.filters ?? []).isEmpty && !scroll.layerUsesCoreImageFilters,
                        "Scrolled launcher scroll view must keep the scroll view itself unfiltered at native Retina sharpness")
        }
        let edgeBlurHost = findView(in: view, ofType: ScrollEdgeBlurOverlay.EdgeBlurHostView.self)
        try require(edgeBlurHost != nil, "Launcher scroll view must mount scoped edge blur overlay")
        if let hostLayer = edgeBlurHost?.layer {
            let activeBackdrops = (hostLayer.sublayers ?? []).filter {
                !$0.isHidden && !($0.filters ?? []).isEmpty && $0.frame.height <= header + 0.5
            }
            try require(!activeBackdrops.isEmpty,
                        "Scrolled launcher view must activate a scoped edge-only variable blur backdrop within the header band")
        }
        try require(top[0] < 0.02 && top[1] < 0.02 && top[2] > 0.95,
                    "Resting launcher content below the header must stay opaque: \(top)")
        try require((0.15...0.42).contains(scrolled[0]) && scrolled[1] > scrolled[0] && scrolled[1] < 0.80,
                    "Scrolled launcher content must stay softly visible behind search chrome and ease in smoothly: \(scrolled)")
        try require(scrolled[2] > 0.95,
                    "Content leaving the header must reach full contrast at any scroll travel: \(scrolled)")

        // White content fills the header band at this offset: the fade must ease in
        // smoothly across the full header height instead of disappearing into a tiny sliver.
        let ys = (1...19).map { CGFloat($0) * header / 16 }
        let profile = try await sample(at: header, ys: ys)
        let band = Array(zip(ys, profile)).filter { $0.0 <= header }
        try require(band.first!.1 < 0.02,
                    "Content right at the top window rim must stay clear: \(profile)")
        try require((0.15...0.42).contains(band.first(where: { $0.0 == header / 2 })?.1 ?? 0),
                    "Content behind the search bar center must stay softly visible like Raycast: \(profile)")
        try require((0.40...0.68).contains(band.first(where: { $0.0 == header * 11 / 16 })?.1 ?? 0),
                    "Content across the lower half of the search bar must show a generous gradual peek: \(profile)")
        try require(zip(band, band.dropFirst()).allSatisfy { $0.1 <= $1.1 + 0.005 },
                    "Header fade must increase monotonically toward the header's lower edge: \(profile)")
        let maxStep = zip(band, band.dropFirst()).map { abs($1.1 - $0.1) }.max() ?? 1
        try require(maxStep < 0.16,
                    "Header fade must ease in without an abrupt opacity step (max 1/16 header step \(maxStep)): \(profile)")
        try require(profile.last! > 0.95, "Content below the header must stay opaque: \(profile)")

        let height = LauncherLayout.expandedHeight
        let edge = height - LauncherLayout.actionBarHeight
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: height))
        let form = NSHostingView(rootView:
            LauncherFormLayout(error: nil, cancel: {}, submit: {}) {
                LauncherSingleColumn { Color.white.frame(height: height) }
            }
            .background(Color.black)
        )
        form.sizingOptions = []
        panel.contentView = form
        form.layoutSubtreeIfNeeded()
        let footer = try await sample(at: 0, ys: [edge - 40, edge, edge + 16, height - 8])
        try require(footer[0] > 0.95 && footer[0] > footer[1] && footer[1] > footer[2] &&
                    footer[2] > 0.05 && footer[3] < 0.02,
                    "Single-column fields must fade through the action bar without a hard cut: \(footer)")
        guard let scroll = scrollView(in: form), let document = scroll.documentView else {
            throw CocoaError(.coderValueNotFound)
        }
        let bottomOffset = document.bounds.height - scroll.contentView.bounds.height
        let end = try await sample(at: bottomOffset, ys: [edge - 32, edge])
        try require(end[0] > 0.95 && end[1] < 0.02,
                    "The last field must scroll fully above the footer fade: \(end)")
    }

    private static func checkSearchFade() async throws {
        let panel = LauncherPanel()
        panel.setContentSize(NSSize(width: 180, height: 120))
        let view = NSHostingView(rootView: SearchResultsScrollView {
            Color.white.frame(height: 360)
        }.background(Color.black))
        view.sizingOptions = []
        panel.contentView = view
        view.layoutSubtreeIfNeeded()
        guard let scroll = scrollView(in: view) else { throw CocoaError(.coderValueNotFound) }

        func sample(at offset: CGFloat) async throws -> [CGFloat] {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(100))
            view.layoutSubtreeIfNeeded()
            try require(!panel.isVisible && !NSApp.isActive, "Search fade test must stay offscreen")
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw CocoaError(.fileWriteUnknown)
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsHigh) / view.bounds.height
            return try [2, 9, 20].map { y in
                guard let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: Int(CGFloat(y) * scale))?
                    .usingColorSpace(.sRGB) else { throw CocoaError(.coderValueNotFound) }
                return color.brightnessComponent
            }
        }
        let top = try await sample(at: 0)
        let scrolled = try await sample(at: 48)
        let returned = try await sample(at: 0)
        try require(top.allSatisfy { $0 > 0.95 } && returned.allSatisfy { $0 > 0.95 },
                    "Resting search results must stay opaque at the top")
        try require(scrolled[0] < 0.35 && scrolled[0] < scrolled[1] && scrolled[1] < scrolled[2] && scrolled[2] > 0.95,
                    "Scrolled content must fade into the surface only near its top edge: \(scrolled)")
    }

    private static func checkOtherActions(app: AppModel) async throws {
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        func search(in root: NSView, placeholder: String) throws -> NSTextField {
            guard let field = descendants(root).compactMap({ $0 as? NSTextField })
                .first(where: { $0.placeholderString == placeholder }) else { throw CocoaError(.coderValueNotFound) }
            try require(field.font?.pointSize == 14 && !field.isBordered && !field.drawsBackground,
                        "Menu search fields must be borderless and use the shared font")
            return field
        }
        let actionsPrompt = L10n.text("搜索操作…", table: .launcher)
        let clipboard = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
        clipboard.items = [ClipboardItem(kind: .text, text: "hello", byteSize: 5, contentHash: "menu")]
        let panel = LauncherPanel()
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
        // Mount each menu expanded so the measurement does not sample its opening animation.
        func clipboardSearch(_ prompt: String) async throws -> CGRect {
            let history = NSHostingView(rootView: ClipboardShellContentView(controller: clipboard, automaticallyFocus: false))
            history.sizingOptions = []
            panel.contentView = history
            history.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            let field = try search(in: history, placeholder: prompt)
            return field.convert(field.bounds, to: nil)
        }
        clipboard.toggleTypeMenu()
        let types = try await clipboardSearch(L10n.text("搜索…"))
        try require(panel.frame.height - types.midY < LauncherLayout.inputHeight,
                    "Clipboard type search must stay inside the launcher header")
        clipboard.typeMenu.close()
        clipboard.toggleActionsMenu()
        let actions = try await clipboardSearch(actionsPrompt)
        try require(abs(actions.midY - clipboard.actionsMenuFrame.minY - SettingsSearchField.menuHeight / 2) < 1,
                    "Clipboard action search must be centered in the pinned footer")
        clipboard.actionSelection = 2
        clipboard.actionSearchQuery = "复制"
        try require(clipboard.actionKinds == [.copy] && clipboard.actionSelection == 0 && clipboard.query.isEmpty,
                    "Clipboard filtering must reset selection without changing the main search")
        clipboard.actionSearchQuery = "no-match-987"
        clipboard.performSelectedAction(0)
        try require(clipboard.isActionsMenuPresented && clipboard.actionKinds.isEmpty,
                    "An empty filter must not invoke a clipboard action")
        clipboard.escape()
        try require(clipboard.actionSearchQuery.isEmpty && !clipboard.isActionsMenuPresented,
                    "Closing must clear the clipboard action filter")

        let preview = PreviewChromeState(origin: .launcher)
        preview.file = .image(URL(filePath: "/tmp/actions.png"))
        preview.zoom.isActive = true
        preview.toggleMenu()
        panel.setContentSize(NSSize(width: 320, height: 280))
        let host = NSHostingView(rootView: Color.clear.overlay(alignment: .bottom) {
            PreviewActionBar(state: preview, perform: { _ in })
        })
        host.sizingOptions = []
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        let field = try search(in: host, placeholder: actionsPrompt)
        let fieldRect = field.convert(field.bounds, to: nil)
        try require(!panel.isVisible && !NSApp.isActive && abs(fieldRect.minX - 48) < 1 &&
                    abs(fieldRect.maxX - 296) < 1 &&
                    abs(fieldRect.midY - GlassWindowLayout.edgeInset - SettingsSearchField.menuHeight / 2) < 1,
                    "A narrow preview must keep the action search inside the bottom insets")
        preview.actionSearchQuery = "默认"
        let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                     isARepeat: false, keyCode: 36)!
        var invoked: LocalShortcutAction?
        try require(preview.handleMenuKey(enter) { invoked = $0 } && invoked == .previewOpen,
                    "Return must invoke the filtered preview action by identity")
        preview.actionSearchQuery = "no-match-987"
        try require(preview.handleMenuKey(enter) { _ in preconditionFailure("Unexpected action") },
                    "An empty menu must consume Return")
        preview.toggleMenu()
        try require(preview.actionSearchQuery.isEmpty, "Preview must reopen unfiltered")
        try require(MoreActionsLayout.width(available: 304) == 304 &&
                    MoreActionsLayout.height(listHeight: MoreActionsLayout.flatListHeight(count: 6)) == 280,
                    "Narrow previews and long clipboard menus must stay inside their window")

        func checkCompactMenu(_ view: NSView) async throws {
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(350))
            view.layoutSubtreeIfNeeded()
            try require(!panel.isVisible && !NSApp.isActive, "Menu checks must stay offscreen")
            try require(!descendants(view).contains { $0 is NSTextField },
                        "Settings and chat actions must not mount a search field")
        }

        let attachment = PreviewChromeState(origin: .chat)
        attachment.file = preview.file
        attachment.toggleMenu()
        let attachmentHost = NSHostingView(rootView: PreviewActionBar(state: attachment, perform: { _ in }))
        attachmentHost.sizingOptions = []
        panel.contentView = attachmentHost
        try await checkCompactMenu(attachmentHost)

        let entries = [
            SettingsMoreMenuEntry(id: 0, kind: .action(title: "恢复默认指令", disabled: false, handler: {}), icon: "arrow.counterclockwise"),
            SettingsMoreMenuEntry(id: 1, kind: .action(title: "清除快捷键", disabled: true, handler: {}), icon: "xmark")
        ]
        let settings = SettingsMoreMenuOverlayModel(entries: entries,
            triggerRect: CGRect(x: 490, y: 410, width: 24, height: 24), containerSize: CGSize(width: 540, height: 460),
            topInset: 0, onInvoke: { _ in }, onRequestClose: {})
        settings.isExpanded = true
        let overlay = SettingsMoreMenuOverlay(model: settings)
        panel.setContentSize(NSSize(width: 540, height: 460))
        panel.contentView = overlay
        try await checkCompactMenu(overlay)
        let rect = settings.placement.menuRect
        let twoRows = SettingsChoiceLayout.menuPadding * 2 + SettingsChoiceLayout.rowHeight * 2 + SettingsChoiceLayout.rowSpacing
        try require(rect.width == AgentMenuLayout.width && rect.height == twoRows && rect.maxY == 434,
                    "Settings More must match the chat menu and stay aligned to the trigger")
        settings.moveHighlight(delta: -1)
        try require(settings.highlightedID == 0, "Settings More must skip disabled actions")

        let controller = ChatBubblePopoverController()
        let chat = NSHostingView(rootView: Color.clear.modifier(
            ChatBubblePopoverPresentation(controller: controller, headerHeight: 40)))
        chat.sizingOptions = []
        panel.contentView = chat
        chat.layoutSubtreeIfNeeded()
        func checkBubble(_ target: ChatBubblePopoverTarget, _ payload: ChatBubblePopoverPayload) async throws {
            controller.toggle(target, anchor: CGRect(x: 430, y: 280, width: 24, height: 24), payload: payload)
            try await checkCompactMenu(chat)
            try require(controller.isMorphOverlayMounted(target) && controller.expandedMoreTarget == target &&
                        descendants(chat).contains { $0.bounds.width == AgentMenuLayout.width },
                        "Chat bubble actions must open at the standard chat menu width")
            controller.dismiss()
            try await Task.sleep(for: .milliseconds(50))
            chat.layoutSubtreeIfNeeded()
            try require(controller.expandedMoreTarget == nil, "Chat trigger must return during contraction")
            try await Task.sleep(for: .milliseconds(450))
            chat.layoutSubtreeIfNeeded()
            try require(!controller.isMorphOverlayMounted(target), "Chat bubble menu must unmount")
        }
        try await checkBubble(.assistantMore(messageID: "a"), .assistantMore(timestamp: Date(), onCopy: {}, onShare: {}))
        try await checkBubble(.userMore(messageID: "u"), .userMore(timestamp: nil, canDelete: false, onReply: {}, onDelete: {}))
    }

    private static func checkFooterLabelAndIcons(scheme: ColorScheme, scale: Int) throws {
        func render(_ view: some View) throws -> NSBitmapImageRep {
            let renderer = ImageRenderer(content: view
                .environment(\.colorScheme, scheme)
                .environment(\.displayScale, CGFloat(scale)))
            renderer.scale = CGFloat(scale)
            guard let image = renderer.cgImage else { throw CocoaError(.fileReadUnknown) }
            return NSBitmapImageRep(cgImage: image)
        }
        let text = try render(LauncherActionLabel(title: "打开链接", shortcut: "↵"))
        let noShortcut = try render(LauncherActionLabel(title: "打开链接", shortcut: nil))
        try require(text.pixelsHigh == 36 * scale && noShortcut.pixelsHigh == 36 * scale && text.pixelsWide > noShortcut.pixelsWide,
                    "Footer buttons must preserve 36 pt height and omit leading icon slot")
        let keyed = DSSpacing.shortcutInsets(height: DSLauncherSizing.action, capsule: true)
        try require(keyed.leading == 18 && keyed.trailing == 9, "Launcher text and keycap clearance")
        let title = try render(Text(LauncherActionLabel(title: "打开链接", shortcut: nil).localizedTitle)
            .font(LauncherTypography.actionBarTitle))
        try require(abs(text.pixelsWide - title.pixelsWide - (18 + 7 + 20 + 9) * scale) <= 1 &&
                    abs(noShortcut.pixelsWide - title.pixelsWide - 28 * scale) <= 1, "Footer title and shortcut insets")
        let leadingMarginHasInk = (0..<text.pixelsHigh).contains { y in
            (0..<(18 * scale)).contains { x in
                (text.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25
            }
        }
        try require(!leadingMarginHasInk, "Footer button leading inset must not render an icon at \(scale)x")

        // Sample the label before glass compositing, so any fill is visible in the alpha channel.
        for primary in [false, true] {
            let label = try render(LauncherActionLabel(title: primary ? "保存" : "更多",
                                                       shortcut: primary ? "⌘ ↩" : "⌘ K",
                                                       tableName: primary ? "Localizable" : "Launcher", isPrimary: primary))
            let opacity = scheme == .dark ? (primary ? 0.24 : 0.18) : 0.14
            for index in 0..<2 {
                let x = label.pixelsWide - (9 + 10 + index * 24) * scale
                let edge = (8 * scale..<(9 * scale)).reduce(CGFloat.zero) { sum, y in
                    sum + (label.colorAt(x: x, y: y)?.alphaComponent ?? 0)
                }
                try require(abs(edge / CGFloat(scale) - 0.75 * opacity) < 0.02, "Unexpected action keycap stroke")
                try require(label.colorAt(x: x, y: 10 * scale)?.alphaComponent == 0, "Filled action keycap")
            }
        }
        let standalone = try render(LauncherActionKeyCap(value: "K"))
        try require((standalone.colorAt(x: 10 * scale, y: 2 * scale)?.alphaComponent ?? 0) > 0,
                    "Standalone shortcuts must keep their fill")

        func ink(_ pixels: NSBitmapImageRep, center: Int) -> [Range<Int>] {
            let area = (-12 * scale)..<(12 * scale)
            var left = area.upperBound, top = area.upperBound
            var right = area.lowerBound, bottom = area.lowerBound
            for y in area {
                for x in area {
                    let color = pixels.colorAt(x: center * scale + x, y: pixels.pixelsHigh / 2 + y)
                    guard (color?.alphaComponent ?? 0) > 0.5 else { continue }
                    left = min(left, x)
                    top = min(top, y)
                    right = max(right, x + 1)
                    bottom = max(bottom, y + 1)
                }
            }
            guard right > left else { return [] }
            return [left..<right, top..<bottom]
        }
        func check(_ icon: LauncherActionIcon, _ name: String, row: SearchResult? = nil) throws {
            let iconPixels = try render(LauncherActionIconView(icon: icon, size: 16))
            try require(iconPixels.pixelsWide == 16 * scale && iconPixels.pixelsHigh == 16 * scale,
                        "Action icon \(name) must preserve 16 pt size at \(scale)x")
            let hasPixels = (0..<iconPixels.pixelsHigh).contains { y in
                (0..<iconPixels.pixelsWide).contains { x in
                    (iconPixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25
                }
            }
            try require(hasPixels, "Action icon \(name) must render non-empty pixels at \(scale)x")
            if let row {
                let result = try render(ResultRow(result: row, selected: false, keyword: nil).frame(width: 300))
                let center = Int(LauncherLayout.rowHorizontalPadding + LauncherLayout.rowIconSize / 2)
                let rowBounds = ink(result, center: center)
                try require(rowBounds.count == 2 && rowBounds.allSatisfy {
                    $0 == (-11 * scale)..<(11 * scale)
                }, "Expected centered 22 pt \(name) in result row at \(scale)x, got \(rowBounds)")
            }
        }
        for rect in [CGRect(x: 0, y: 0, width: 64, height: 64), CGRect(x: 6, y: 16, width: 40, height: 40)] {
            let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { bounds in
                NSColor.black.withAlphaComponent(0.15).setFill()
                bounds.fill()
                NSColor.red.setFill()
                rect.fill()
                return true
            }
            try check(.appImage(image), "app \(rect)")
        }
        let finder = "/System/Library/CoreServices/Finder.app"
        _ = ToolService.launcherIcon(filePath: finder)
        try check(.application(bundleID: "com.apple.finder"), "Finder", row: SearchResult(
            source: .app, target: TargetRef(kind: "app", identifier: finder), title: "Finder", actions: [.open]))
        try check(.applicationBundle(path: finder), "application path")
        try check(.application(bundleID: "com.google.Chrome"), "switch tab")
        try check(.defaultAppForURL(URL(string: "https://github.com")!), "URL handler")
        try check(.defaultAppForFile(path: "/tmp/asky.txt"), "file handler")
        try check(.asky, "Asky")
        for brand in CommandIcon.Brand.allCases {
            try check(.asset(brand.asset), brand.asset)
        }
        try check(.command(.tabs), "tabs")
        try check(.command(.settingsPageFallback), "command without artwork")
        try check(.command(.bookmark), "bookmark", row: SearchResult(
            source: .keyword, target: TargetRef(kind: "search-command", identifier: "bookmark"),
            title: "搜索书签", actions: [.open]))
    }

    private static func checkContactForm() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-contact-form-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        var hides = 0
        model.onHide = { hides += 1 }
        model.contactsPermission = { .denied }
        model.saveContact = { _, _ in preconditionFailure("Denied access must never write a contact") }
        func key(_ code: Int, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                            isARepeat: false, keyCode: UInt16(code))!
        }
        let create = model.matchSearchCommands(for: "newcontact", pinyinQuery: nil).first!
        model.executeSearchCommand(create)
        guard case .contact(let form) = model.activeForm else { preconditionFailure("Expected launcher contact editor") }
        try require(!form.direct && !form.canSave && form.input.phones.count == 1 && form.input.emails.count == 1,
                    "Contact editor from launcher must start blank and return to launcher")
        form.input.familyName = " \n "
        form.input.jobTitle = "Designer"
        form.input.phones[0].value = "123"
        try require(!form.canSave, "Phone and job alone cannot identify a contact")
        form.input.nickname = "Alex"
        try require(form.canSave && model.activeForm?.handle(key(kVK_Return, .command), model: model) == true,
                    "Command Return should submit a named contact")
        for _ in 0..<100 where form.isSaving { try await Task.sleep(for: .milliseconds(10)) }
        try require(form.needsAccess && form.error != nil, "Missing permission feedback")
        try require(model.activeForm?.handle(key(kVK_Escape), model: model) == true && model.activeForm == nil && hides == 0,
                    "Escape from launcher creation form should return to launcher")
        for keyword in ["qlc", "caln", "snc"] {
            let command = model.matchSearchCommands(for: keyword, pinyinQuery: nil).first!
            model.executeSearchCommand(command)
            try require(model.activeForm != nil, "Expected launcher form for \(keyword)")
            try require(model.activeForm?.handle(key(kVK_Escape), model: model) == true && model.activeForm == nil && hides == 0,
                        "Escape from \(keyword) should return to launcher")
        }
        app.preferences.windowManagementEnabled = false
        model.executeWindowRoomCapture()
        try require(model.activeForm == nil, "Disabled window management must not open capture")
        app.preferences.windowManagementEnabled = true
        model.executeWindowRoomCapture()
        try require(model.activeForm != nil && model.activeForm?.handle(key(kVK_Escape), model: model) == true &&
                    model.activeForm == nil && hides == 0,
                    "Escape from window room capture should return to launcher")
        model.createContact(direct: true)
        try require(model.activeForm?.handle(key(kVK_Escape), model: model) == true && model.activeForm == nil && hides == 1,
                    "Escape should close a direct contact editor")
        model.contactsPermission = { .authorized }
        model.setFilter(.contacts, query: "")
        try require(model.handleActionKey(key(kVK_ANSI_N, .command)), "Missing scoped create shortcut")
        guard case .contact(let scoped) = model.activeForm else { preconditionFailure("Expected scoped contact editor") }
        model.contactsPermission = { .notDetermined }
        model.requestContactsPermission = { [weak model] in
            model?.contactsPermission = { .authorized }
            return .authorized
        }
        model.saveContact = { _, input in precondition(input.organizationName == "Example") }
        scoped.input.organizationName = "Example"
        scoped.submit(model)
        for _ in 0..<100 where scoped.isSaving { try await Task.sleep(for: .milliseconds(10)) }
        try require(model.activeForm == nil && model.filter == .contacts && hides == 1 &&
                    model.toast?.message == L10n.text("已添加联系人"), "Scoped save must return to contacts")
        model.setFilter(.all, query: "")
        let manage = model.matchSearchCommands(for: "contacts", pinyinQuery: nil).first!
        model.results = [manage]
        try require(model.secondaryActions.contains { $0.actionIcon == .application(bundleID: "com.apple.AddressBook") },
                    "Manage Contacts must offer the system app")
        model.executeSearchCommand(manage)
        try require(app.settingsRouter.selectedTab == .contacts && hides == 2, "Manage Contacts must open Settings")
    }

    private static func checkSecondaryActions() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-secondary-actions-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [])
        model.results = [
            SearchResult(source: .bookmark, target: TargetRef(kind: LauncherModel.bookmarkSearchKind, identifier: "orca"),
                         title: "搜索书签", actions: [.open], score: 1),
            SearchResult(source: .calculator, target: TargetRef(kind: "calculator-history", identifier: "1"),
                         title: "1+1 = 2", actions: [.open], score: 1),
            SearchResult(source: .askAI, target: TargetRef(kind: "test", identifier: "orca"),
                         title: "AI", actions: [.askAI(prompt: "orca")], score: 1),
        ]
        guard case .menu = model.secondaryActionPresentation,
              let action = model.secondaryActions.first, case .copyCommandLink(let url) = action.kind else {
            throw NSError(domain: "LauncherWindowRegression", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Bookmark search must expose Copy Deep Link in More"])
        }
        try require(url == model.commandLink(for: model.results[0])?.url &&
                    action.shortcut == app.preferences.shortcut(.copyCommandLink).label,
                    "Menu action must preserve the selected command URL and shortcut")
        try require(action.actionIcon == .glyph("copy") && SnippetOperation.copy.action.actionIcon == action.actionIcon,
                    "Copy Deep Link and Copy Expanded Text must share the copy icon")
        try require(SnippetOperation.edit.action.actionIcon == .glyph("edit-3") &&
                    MingCute.assets["edit-3"] == "MingCute-edit_3", "Edit Snippet must use the MingCute edit-3 glyph")
        let create = SnippetOperation.create.action
        try require(create.actionIcon == .command(.snippetCreate) &&
                    LauncherActionsMenu.icon(for: create) == .glyph("add-circle-dash"),
                    "New Snippet must keep command artwork in the footer and use the add glyph in More")
        let ask = LauncherAction(action: .askAI(prompt: "test"), source: .askAI)
        try require(ask.actionIcon == .command(.ai) && LauncherActionsMenu.icon(for: ask) == .glyph("sparkles") &&
                    ClipboardHistoryAction.askAI.actionIcon(destinationIcon: nil) == .glyph("sparkles"),
                    "Launcher and Clipboard More menus must use the Ask AI glyph")
        let finder = LauncherAction(action: .revealInFinder, source: .file)
        try require(LauncherActionsMenu.icon(for: finder) == .application(bundleID: "com.apple.finder"),
                    "Reveal in Finder must keep the target application logo in More")
        try require(model.toggleActionsMenu() && model.isActionsMenuPresented, "Deep links must always be available in More")
        model.selection = 1
        try require(model.toggleActionsMenu() && model.isActionsMenuPresented, "Two actions must keep More")
        model.selection = 2
        try require(!model.isActionsMenuPresented && !model.toggleActionsMenu(), "No empty More menu")

        model.results.append(SearchResult(source: .app, target: TargetRef(kind: "app", identifier: "/System/Applications/Notes.app"),
                                          title: "Notes", actions: [.open, .revealInFinder], score: 1))
        model.selection = 3
        let appFinderAction = model.secondaryActions.first {
            if case .result(.revealInFinder) = $0.kind { return true }; return false
        }
        try require(model.finderLauncherAction == nil && appFinderAction != nil && model.toggleActionsMenu(),
                    "Reveal in Finder must live in More rather than the footer")
        for action in [model.primaryLauncherAction, appFinderAction] {
            guard let request = action?.actionIcon.artworkRequest else { throw CocoaError(.coderValueNotFound) }
            let artwork = await ToolService.loadLauncherPresentation(for: request)
            try require(artwork?.icon?.size.width ?? 0 > 0, "Application actions must load their logo")
        }
        // Rendering can start .task immediately. Check cache-only body evaluation
        // before mounting, then verify that the worker publishes a reusable bitmap.
        let cold = LauncherActionIcon.defaultAppForFile(path: "/tmp/\(UUID()).txt")
        let request = cold.artworkRequest!
        let coldView = LauncherActionIconView(icon: cold)
        _ = coldView.body
        try require(ToolService.cachedLauncherPresentation(for: request) == nil,
                    "Cold action body evaluation must be cache-only")
        let renderer = ImageRenderer(content: coldView)
        try require(renderer.cgImage != nil, "Cold action must render a placeholder")
        let loaded = await ToolService.loadLauncherPresentation(for: request)
        try require(loaded?.icon != nil && ToolService.cachedLauncherPresentation(for: request)?.icon === loaded?.icon,
                    "File handler must load asynchronously and reuse its bitmap")
        for artwork in [LauncherArtworkRequest.file(path: "/System/Library/CoreServices/Finder.app"),
                        .application(bundleID: "com.google.Chrome"), .defaultAppForURL(URL(string: "https://github.com")!),
                        .defaultAppForFile(path: "/tmp/asky.txt")] {
            _ = await ToolService.loadLauncherPresentation(for: artwork)
        }
        let initial = model.secondaryActions
        try require(initial.first { $0.title == "拷贝" }?.actionIcon == .glyph("copy"),
                    "Copying the app itself must keep the double-page icon")
        for title in ["复制路径", "复制文件名", "复制 Bundle ID"] {
            try require(initial.first { $0.title == title }?.actionIcon == .glyph("doc.on.clipboard"),
                        "Expected the clipboard icon for \(title)")
        }
        try require(initial.first { $0.title == "展示文件信息" }?.actionIcon == .glyph("info.circle") &&
                    initial.first { $0.title == "显示包内容" }?.actionIcon == .glyph("package"),
                    "Inspection actions must keep their information and package icons")
        try require(initial.first { $0.title == "设置应用别名" }?.actionIcon == .glyph("gearshape") &&
                    initial.first { $0.title == "设置全局快捷键" }?.actionIcon == .glyph("gearshape"),
                    "Unconfigured actions must share the settings icon")
        let path = model.results[model.selection].target.identifier
        app.preferences.aliases = [LauncherAlias(alias: "notes", kind: "app", target: path)]
        app.preferences.setApplicationHotKey(SnippetOperation.edit.shortcut, forPath: path)
        let actions = model.secondaryActions
        try require(actions.first { $0.title == "编辑应用别名" }?.actionIcon == .glyph("edit-3") &&
                    actions.first { $0.title == "编辑全局快捷键" }?.actionIcon == .glyph("edit-3"),
                    "Configured actions must share the edit-3 icon")
        let scheme: ColorScheme = NSApp.appearance?.name == .darkAqua ? .dark : .light
        for scale in [1, 2] {
            try checkFooterLabelAndIcons(scheme: scheme, scale: scale)
            let renderer = ImageRenderer(content: LauncherActionsMenu(model: model)
                .environment(\.colorScheme, scheme)
                .environment(\.displayScale, CGFloat(scale)))
            renderer.scale = CGFloat(scale)
            guard let image = renderer.cgImage else { throw CocoaError(.fileReadUnknown) }
            let pixels = NSBitmapImageRep(cgImage: image)
            var rowTop: CGFloat = 8
            for index in actions.indices {
                if index > 0 {
                    rowTop += actions[index - 1].group != actions[index].group
                        ? (12 + SettingsChoiceLayout.dividerHeight)
                        : 4
                }
                let iconTop = Int(floor((rowTop + 9) * CGFloat(scale)))
                let iconBottom = Int(ceil((rowTop + 27) * CGFloat(scale)))
                let hasIcon = (iconTop..<min(pixels.pixelsHigh, iconBottom)).contains { y in
                    (18 * scale..<min(pixels.pixelsWide, 36 * scale)).contains { x in
                        (pixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25
                    }
                }
                try require(hasIcon, "Missing menu icon for \(actions[index].title) at \(scale)x")
                rowTop += 36
            }

            let barRenderer = ImageRenderer(content: LauncherActionBar(model: model)
                .frame(width: 750)
                .environment(\.colorScheme, scheme)
                .environment(\.displayScale, CGFloat(scale)))
            barRenderer.scale = CGFloat(scale)
            guard let barImage = barRenderer.cgImage else { throw CocoaError(.fileReadUnknown) }
            let barPixels = NSBitmapImageRep(cgImage: barImage)
            let maxBarY = min(barPixels.pixelsHigh, 48 * scale)
            var hasTrailingPrimaryButton = false
            for y in (12 * scale)..<maxBarY where !hasTrailingPrimaryButton {
                for x in (420 * scale)..<barPixels.pixelsWide where (barPixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25 {
                    hasTrailingPrimaryButton = true
                    break
                }
            }
            try require(hasTrailingPrimaryButton, "Right primary action button must render at \(scale)x")

            let previewState = PreviewChromeState()
            previewState.file = .image(URL(filePath: "/System/Applications/Notes.app"))
            previewState.zoom.isActive = true
            previewState.isMenuPresented = true
            let previewRenderer = ImageRenderer(content: PreviewActionBar(state: previewState, perform: { _ in })
                .frame(width: 750)
                .environment(\.colorScheme, scheme)
                .environment(\.displayScale, CGFloat(scale)))
            previewRenderer.scale = CGFloat(scale)
            try require(previewRenderer.cgImage != nil, "PreviewActionBar must render at \(scale)x")

            for kind in [ClipboardHistoryAction.preview, .copy, .pinImage, .revealInFinder, .pasteImage(.png), .pasteImage(.tiff),
                         .copyColor(.hex), .copyColor(.rgba), .pasteKeepingOpen, .pastePlainText, .askAI, .delete, .clearAll] {
                let iconRenderer = ImageRenderer(
                    content: LauncherActionIconView(icon: kind.actionIcon(destinationIcon: NSApp.applicationIconImage), size: 18)
                        .environment(\.colorScheme, scheme)
                        .environment(\.displayScale, CGFloat(scale))
                )
                iconRenderer.scale = CGFloat(scale)
                guard let iconCG = iconRenderer.cgImage else { throw CocoaError(.fileReadUnknown) }
                let iconPixels = NSBitmapImageRep(cgImage: iconCG)
                var hasPixels = false
                for y in 0..<iconPixels.pixelsHigh where !hasPixels {
                    for x in 0..<iconPixels.pixelsWide where (iconPixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25 {
                        hasPixels = true
                        break
                    }
                }
                try require(hasPixels, "Clipboard menu action \(kind.title) must render non-empty icon at \(scale)x")
            }
        }
    }

    private static func checkActionBar() async throws {
        try await checkSecondaryActions()
        try checkShortcutKeyCaps()
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-actions-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = root.appending(path: "Design reference.md")
        try Data("Action menu regression".utf8).write(to: fixture)
        let app = try AppModel(root: root.appending(path: "store"))
        var rows: [SearchResult] = []
        for index in 0..<15 {
            let path = index == 0 ? fixture.path : root.appending(path: "Design \(index).pdf").path
            let title = index == 0 ? "Design reference.md" : "Design \(index).pdf"
            rows.append(SearchResult(source: .file, target: TargetRef(kind: "file", identifier: path),
                                     title: title, actions: [.open, .revealInFinder], score: Double(100 - index)))
        }
        let provider = CompactProvider(source: .file, results: rows)
        struct AppCopyProvider: SearchProvider {
            let source = SearchSource.app
            func search(_ query: String, limit: Int) async -> [SearchResult] {
                guard query == "Notes" else { return [] }
                return [SearchResult(source: .app,
                    target: TargetRef(kind: "app", identifier: "/System/Applications/Notes.app"),
                    title: "Notes", actions: [.open, .revealInFinder], score: 100)]
            }
        }
        let model = LauncherModel(app: app, searchProviders: [provider, AppCopyProvider()])
        let controller = LauncherController(model: model)
        NSApp.activate(ignoringOtherApps: true)
        model.query = "Design"
        controller.show()
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel else {
            throw NSError(domain: "ActionBar", code: 1)
        }
        panel.onBlur = {}
        defer { controller.hide() }
        for _ in 0..<80 {
            if !model.results.isEmpty && !model.isSearching { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(!model.results.isEmpty, "action fixtures must finish loading: query=\(model.query), searching=\(model.isSearching)")
        try await Task.sleep(for: .milliseconds(400))
        let responder = panel.firstResponder
        let resultID = model.results[model.selection].id
        let input = model.inputText
        let frame = panel.frame
        func key(_ code: UInt16, modifiers: NSEvent.ModifierFlags = [], repeatKey: Bool = false) {
            let character: String = switch code {
            case 8: "c"
            case 40: "k"
            case 125: "\u{F701}"
            case 126: "\u{F700}"
            case 36: "\r"
            case 53: "\u{1B}"
            default: ""
            }
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                        timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                        characters: character, charactersIgnoringModifiers: character,
                                        isARepeat: repeatKey, keyCode: code)!
            panel.sendEvent(event)
        }
        func capture(_ name: String, window: NSWindow? = nil) throws {
            let window = window ?? panel
            let process = Process()
            process.executableURL = URL(filePath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-l", String(window.windowNumber),
                                 "build/launcher-actions-\(NSApp.appearance!.name.rawValue)-\(name).png"]
            try process.run()
            process.waitUntilExit()
            try require(process.terminationStatus == 0, "action screenshot must succeed")
        }
        try require(model.primaryLauncherAction?.title == "打开", "file primary action must be Open")
        try require(model.finderLauncherAction == nil, "file footer must keep only the primary action beside More")
        let fileFinderAction = model.secondaryActions.first {
            if case .result(.revealInFinder) = $0.kind { return true }; return false
        }
        try require(fileFinderAction?.title == "在访达中显示" &&
                    fileFinderAction?.shortcut == model.actionPreferences.revealInFinderHotKey.label &&
                    fileFinderAction?.group == .finder,
                    "file More menu must expose Finder action with configured shortcut")
        try require(model.secondaryActions.count == 6 && model.secondaryActions.first?.title == "快速预览",
                    "supported file menu must put preview before the file operations")
        if CommandLine.arguments.contains("--more-inspect") {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            print("More inspection ready")
            fflush(stdout)
            try await Task.sleep(for: .seconds(45))
            return
        }
        try capture("closed")
        key(40, modifiers: .command)
        try await Task.sleep(for: .milliseconds(200))
        try require(model.isActionsMenuPresented && model.actionSelection == 0, "Cmd K must open on first action")
        key(40, modifiers: .command, repeatKey: true)
        try require(model.isActionsMenuPresented, "held Cmd K must not flicker")
        key(125)
        try require(model.actionSelection == 1 && model.results[model.selection].id == resultID, "Down must navigate menu only")
        key(126)
        try require(model.actionSelection == 0, "Up must navigate menu")
        try require(model.inputText == input, "menu must retain launcher query")
        try require(panel.frame == frame, "menu must overlay without resizing launcher")
        try require(panel.childWindows?.contains { $0.isVisible && abs($0.frame.width - LauncherLayout.searchableActionsMenuWidth) < 2 } != true,
                    "More must transform inside the shell instead of opening a child window")
        try require(model.actionsMenuFrame.width == LauncherLayout.searchableActionsMenuWidth &&
                    abs(model.actionsMenuFrame.minY - 12) <= 1 &&
                    model.actionsMenuFrame.maxY < panel.frame.height,
                    "menu must grow upward from the original footer button within the shell")
        try capture("open")
        key(40, modifiers: .command)
        try await Task.sleep(for: .milliseconds(100))
        try require(!model.isActionsMenuPresented && panel.firstResponder === responder,
                    "second Cmd K must dismiss menu and restore main search responder")
        if CommandLine.arguments.contains("--more-motion") {
            let recording = Process()
            recording.executableURL = URL(filePath: "/usr/sbin/screencapture")
            let recordingPath = "build/launcher-more-morph-\(NSApp.appearance!.name.rawValue)-\(UUID()).mov"
            recording.arguments = ["-x", "-v", "-V", "4", "-l", String(panel.windowNumber), recordingPath]
            try recording.run()
            try await Task.sleep(for: .milliseconds(700))
            key(40, modifiers: .command)
            try await Task.sleep(for: .milliseconds(900))
            key(53)
            try await Task.sleep(for: .milliseconds(900))
            key(40, modifiers: .command)
            try await Task.sleep(for: .milliseconds(900))
            key(53)
            while recording.isRunning { try await Task.sleep(for: .milliseconds(100)) }
            try require(recording.terminationStatus == 0, "morph recording must succeed")
            print("More morph recording: \(recordingPath)")
            // The system recording UI can temporarily take key status from this fixture.
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(responder)
        }
        key(125)
        try require(model.selection == 1, "Down must resume result navigation")
        model.selection = 0
        key(40, modifiers: .command)
        key(125)
        key(125)
        key(36)
        try require(!model.isActionsMenuPresented && NSPasteboard.general.string(forType: .string) == fixture.path,
                    "Return on Copy path must execute the selected menu action")
        try require(controller.isVisible, "Copy path must retain launcher")
        func copiedURLs() -> [URL] {
            (NSPasteboard.general.readObjects(forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        }
        guard let editor = panel.firstResponder as? NSTextView else {
            throw NSError(domain: "ActionBarEditor", code: 1)
        }
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        key(47, modifiers: [.command, .shift])
        try require(NSPasteboard.general.string(forType: .string) == fixture.lastPathComponent && copiedURLs().isEmpty,
                    "Cmd Shift period must copy the full filename including extension")
        key(40, modifiers: .command)
        key(47, modifiers: [.command, .shift])
        try require(!model.isActionsMenuPresented && controller.isVisible && model.inputText == input,
                    "filename shortcut must close More and retain the launcher query")
        key(40, modifiers: .command)
        key(125)
        key(125)
        key(125)
        key(36)
        try require(!model.isActionsMenuPresented && NSPasteboard.general.string(forType: .string) == fixture.lastPathComponent,
                    "Return on Copy filename must copy filename")
        try require(model.secondaryActions.contains {
            if case .showFileInfo = $0.kind { return $0.shortcut == "⌘ I" }; return false
        }, "file info action must advertise Cmd I")
        key(8, modifiers: .command)
        try require(copiedURLs() == [fixture], "Cmd C must copy a file URL, not path text")
        try require(controller.isVisible && model.inputText == input && model.results[model.selection].id == resultID,
                    "file copy must retain launcher, query and selection")
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        let textCopy = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "c",
            charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8)!
        try require(!model.handleActionKey(textCopy), "selected text must fall through to native Copy")
        // This harness dispatches directly to the panel, bypassing the application's Edit menu.
        editor.copy(nil)
        try require(NSPasteboard.general.string(forType: .string) == "Des" && copiedURLs().isEmpty,
                    "Cmd C must preserve selected search text copying")
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        key(40, modifiers: .command)
        key(125)
        key(36)
        try require(!model.isActionsMenuPresented && copiedURLs() == [fixture],
                    "Return on Copy must copy file and close menu")
        key(40, modifiers: .command)
        key(8, modifiers: .command)
        try require(!model.isActionsMenuPresented && copiedURLs() == [fixture],
                    "Cmd C must also work with More open")
        let appURL = URL(fileURLWithPath: "/System/Applications/Notes.app")
        model.query = "Notes"
        try await Task.sleep(for: .milliseconds(400))
        model.selection = 0
        let expectedGroups: [LauncherActionGroup] = [.copy, .finder, .configure, .process]
        var deduplicatedGroups: [LauncherActionGroup] = []
        for group in model.secondaryActions.map(\.group) where deduplicatedGroups.last != group {
            deduplicatedGroups.append(group)
        }
        try require(model.finderLauncherAction == nil && model.secondaryActions.count >= 10 && deduplicatedGroups == expectedGroups,
                    "app must expose Finder inside More and keep grouped actions in menu: groups=\(deduplicatedGroups)")
        try capture("app")
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        key(8, modifiers: .command)
        try require(copiedURLs() == [appURL], "Cmd C on app must copy app bundle URL")
        try require(model.secondaryActions.contains {
            if case .showFileInfo = $0.kind { return $0.shortcut == "⌘ I" }; return false
        }, "app info action must advertise Cmd I")
        try require(!model.secondaryActions.contains {
            if case .enterFolder = $0.kind { return true }; return false
        }, "app bundles must not offer folder search")
        key(47, modifiers: [.command, .shift])
        try require(NSPasteboard.general.string(forType: .string) == appURL.lastPathComponent && copiedURLs().isEmpty,
                    "app filename shortcut must copy the bundle name including .app")
        key(40, modifiers: .command)
        key(125)
        key(125)
        key(36)
        try require(!model.isActionsMenuPresented && controller.isVisible && model.inputText == "Notes" &&
                    NSPasteboard.general.string(forType: .string) == appURL.lastPathComponent,
                    "app Copy filename menu action must retain the launcher query: visible=\(controller.isVisible), query=\(model.inputText), clipboard=\(NSPasteboard.general.string(forType: .string) ?? "nil")")
        key(40, modifiers: .command)
        model.actionSearchQuery = "Bundle"
        try require(model.filteredSecondaryActions.map(\.title) == ["复制 Bundle ID"] && model.actionSelection == 0,
                    "bottom action search must filter app actions by title/keywords")
        model.actionSearchQuery = "包内容"
        try require(model.filteredSecondaryActions.map(\.title) == ["显示包内容"],
                    "bottom action search must filter app actions by localized Chinese text")
        key(53)
        try require(!model.isActionsMenuPresented && model.actionSearchQuery.isEmpty,
                    "closing actions menu must reset actionSearchQuery")
        model.hideApplicationFromSearch(path: appURL.path, displayName: "Notes")
        try await Task.sleep(for: .milliseconds(250))
        try require(!model.results.contains { $0.source == .app && $0.target.identifier == appURL.path },
                    "hidden application must disappear from launcher search results")
        model.app.preferences.unhideApplication(path: appURL.path)
        model.update()
        try await Task.sleep(for: .milliseconds(250))
        try require(model.results.contains { $0.source == .app && $0.target.identifier == appURL.path },
                    "unhiding application must restore it in launcher search results")
        model.query = "Design"
        try await Task.sleep(for: .milliseconds(400))
        model.selection = 1
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("preserve clipboard", forType: .string)
        key(8, modifiers: .command)
        try require(NSPasteboard.general.string(forType: .string) == "preserve clipboard",
                    "missing original must not erase clipboard")
        model.selection = 0


        key(40, modifiers: .command)
        key(53)
        try require(!model.isActionsMenuPresented && controller.isVisible, "Escape must close only menu")
        key(40, modifiers: .command)
        model.inputText = "Design new"
        try require(!model.isActionsMenuPresented, "query changes must dismiss stale actions")
        try await Task.sleep(for: .milliseconds(400))
        guard let lastFile = model.results.lastIndex(where: { $0.source == .file }) else {
            throw NSError(domain: "ActionBar", code: 2)
        }
        model.selection = lastFile
        try await Task.sleep(for: .milliseconds(300))
        try capture("last-row")
        model.selection = model.results.firstIndex(where: { $0.source == .askAI })!
        try require(model.primaryLauncherAction?.title == "询问 AI" && model.secondaryActions.isEmpty && model.finderLauncherAction == nil,
                    "AI must have its own primary action and no empty More button")
        key(40, modifiers: .command)
        try require(!model.isActionsMenuPresented, "Cmd K must not open an empty menu")
        try await Task.sleep(for: .milliseconds(200))
        try capture("ai")
        model.query = "1+2"
        try await Task.sleep(for: .milliseconds(400))
        try require(model.primaryLauncherAction?.title == "复制结果", "calculator must offer Copy result")
        try capture("calculation")
        model.inputText = ""
        try await Task.sleep(for: .milliseconds(400))
        try require(abs(panel.frame.height - LauncherLayout.inputHeight) <= 1 && !model.isActionsMenuPresented,
                    "clearing root search must remove action surfaces and collapse")
        print("action bar: keyboard toggle/navigation, focus, path execution, query dismissal, final row, AI/calculation passed")
    }

    private static func checkCompactResults() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-compact-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pdf = root.appending(path: "项目说明.pdf")
        try Data().write(to: pdf)
        let folder = root.appending(path: "Design.assets")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try require(ToolService.launcherFileType(filePath: pdf.path) == "PDF", "PDF must show its format")
        try require(ToolService.launcherFileType(filePath: folder.path) != "ASSETS", "directory extension must not become file format")
        let app = try AppModel(root: root.appending(path: "store"))
        let model = LauncherModel(app: app, searchProviders: [
            CompactProvider(source: .app, results: [
                SearchResult(source: .app, target: TargetRef(kind: "app", identifier: "/System/Applications/Notes.app"),
                             title: "备忘录", subtitle: "/System/Applications/Notes.app", actions: [.open], score: 100),
                SearchResult(source: .app, target: TargetRef(kind: "app", identifier: "/System/Applications/Utilities/Terminal.app"),
                             title: "终端", subtitle: "/System/Applications/Utilities/Terminal.app", actions: [.open], score: 99)]),
            CompactProvider(source: .file, results: [pdf, folder].enumerated().map { index, url in
                SearchResult(source: .file, target: TargetRef(kind: "file", identifier: url.path),
                             title: url.lastPathComponent, subtitle: root.path, actions: [.open], score: Double(90 - index))
            } + [SearchResult(source: .file, target: TargetRef(kind: "file", identifier: root.appending(path: "readme.md").path),
                              title: String(repeating: "很长的中英文项目名称 Design reference ", count: 4) + ".md",
                              subtitle: root.path, actions: [.open], score: 80)])
        ])
        let controller = LauncherController(model: model)
        model.query = "design"
        controller.show()
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel else {
            throw NSError(domain: "CompactResults", code: 1)
        }
        panel.onBlur = {}
        defer { controller.hide() }
        try await Task.sleep(for: .milliseconds(800))
        try require(model.results.contains { $0.source == .file }, "file fixture must render")
        guard let view = panel.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw NSError(domain: "CompactResults", code: 2)
        }
        try require(panel.contentView?.layer?.cornerRadius == 24, "expanded shell must retain the 24 pt radius")
        try require(panel.contentView?.layer?.cornerCurve == .circular, "expanded shell must retain circular corners")
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to:
            URL(filePath: "build/launcher-compact-\(NSApp.appearance!.name.rawValue).png"))
        model.inputText = ""
        try await Task.sleep(for: .milliseconds(1000))
        try require(abs(panel.frame.height - LauncherLayout.inputHeight) <= 1, "cleared root shell must collapse")
        try require(panel.contentView?.layer?.cornerRadius == 24, "empty shell must use a 24 pt radius")
        try require(panel.contentView?.layer?.cornerCurve == .circular, "empty shell must retain circular corners")
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-l", String(panel.windowNumber),
                             "build/launcher-compact-empty-\(NSApp.appearance!.name.rawValue).png"]
        try capture.run()
        capture.waitUntilExit()
        try require(capture.terminationStatus == 0, "empty shell screenshot must succeed")
        print("compact results: PDF/folder types and mixed native rows rendered")
    }

    private static func expectBrowserCommand(_ model: LauncherModel, _ id: String, _ token: String, _ visible: Bool) throws {
        model.inputText = token
        let target = TargetRef(kind: "search-command", identifier: id)
        try require(visible ? model.results.first?.target == target : !model.results.contains { $0.target == target },
                    "\(token) expected visible=\(visible), got \(model.results.prefix(3).map(\.target))")
    }

    private static func checkBrowserCommandRefresh() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-browser-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root, permissionSettings: .init(readState: { _ in .denied }))
        try require(app.keychain.isIsolated && !NSApp.isActive, "Browser test must stay isolated")
        app.settings.enabledSources.insert(.chrome)
        app.browserSearch.enabled = []
        app.preferences.disabledSearchCommands.formUnion(BuiltInSearchFeature.browserSearch.commandIDs)
        let tab = SearchResult(source: .chromeTab, target: TargetRef(kind: "chromeTab", identifier: "1:2"),
                               title: "Fixture tab", actions: [.switchTo])
        let model = LauncherModel(app: app, searchProviders: [CompactProvider(source: .chromeTab, results: [tab])])
        app.onChromeConfigurationChange = { [weak model] in model?.chromeConfigurationChanged() }
        try expectBrowserCommand(model, "tabs", "st", false)
        model.reset()
        app.settingsRouter.selectTab(.chrome)
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        app.browserSearch.enabled = [.chrome]
        var request = BrowserSearchAuthorization(app: app, browser: .chrome, scheme: .light)
        request.running = { _ in true }
        request.automation = { _, prompt in prompt ? .authorized : .notDetermined }
        await request.enable(.tabs)
        try expectBrowserCommand(model, "tabs", "st", false)
        app.preferences.disabledSearchCommands.remove("tabs")
        window.close()
        model.rebuildProviders()
        model.prepareForPresentation()
        try expectBrowserCommand(model, "tabs", "st", true)
        let cache = model.chrome.cache
        cache.lock.withLock { cache.at = .now } // Root search cached an empty response before Automation was granted.
        model.submit(.executeSelection)
        try require(model.isTabScope && cache.lock.withLock { cache.at == .distantPast },
                    "Return on st must enter tab search with fresh Automation access")
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        try require(model.results.first == tab, "First search must return the authorized tab")
        app.preferences.disabledSearchCommands.insert("tabs")
        try require(!model.isTabScope, "Disabling tabs must leave the scope")
        try expectBrowserCommand(model, "tabs", "st", false)
        app.preferences.disabledSearchCommands.remove("tabs")
        try expectBrowserCommand(model, "tabs", "st", true)
        app.browserSearch.enabled = []
        try expectBrowserCommand(model, "tabs", "st", false)
        app.browserSearch.enabled = [.chrome]
        try expectBrowserCommand(model, "tabs", "st", true)
        print("PASS browser selection, command checks, close, st, Return and first tab")
        app.browserSearch.tabsEnabled.remove(.chrome)
        try expectBrowserCommand(model, "tabs", "st", false)
        // Simulate the settings row going away while the authorization request completes.
        let row = Task {
            let grant = request.start(.tabs) {}
            withUnsafeCurrentTask { $0?.cancel() }
            await grant.value
        }
        await row.value
        try expectBrowserCommand(model, "tabs", "st", true)
        app.browserSearch.tabsEnabled.remove(.chrome)
        var opened = false
        request.openAutomationSettings = { opened = true }
        request.automation = { _, prompt in
            precondition(!prompt)
            return opened ? .authorized : .denied
        }
        var completed = false
        let pending = request.start(.tabs) { completed = true }
        defer { pending.cancel() }
        for _ in 0..<100 where !opened { try await Task.sleep(for: .milliseconds(10)) }
        try require(opened && !completed, "Retry should wait for return from System Settings")
        let panel = LauncherPanel()
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: panel)
        for _ in 0..<100 where !completed { try await Task.sleep(for: .milliseconds(10)) }
        try require(completed && !panel.isVisible, "A nonactivating Launcher must finish the permission check")
        try require(model.results.first?.target.identifier == "tabs", "Refresh st already on screen without retyping")
        try require(app.store.codableSetting(BrowserSearchSettings.key, as: BrowserSearchSettings.self)?.tabSources == [.chrome],
                    "Grant was not persisted")
        app.browserSearch.tabsEnabled.remove(.chrome)
        model.inputText = "st fixture"
        try require(!model.isTabScope, "No scope before a grant")
        request.automation = { _, _ in .authorized }
        await request.enable(.tabs)
        try require(model.isTabScope && model.inputText == "fixture", "Resume the scoped query after authorization")
        app.browserSearch.tabsEnabled.remove(.chrome)
        request.automation = { _, _ in
            app.browserSearch.enabled = []
            app.browserSearch.enabled = [.chrome]
            return .authorized
        }
        await request.enable(.tabs)
        try expectBrowserCommand(model, "tabs", "st", false)
        try require(!NSApp.isActive && Keychain.systemOperationCount == 0, "Offscreen browser isolation")
        print("PASS browser permission return, existing query and scope entry, isActive=false, Keychain=0")
    }

    private static func checkBrowserFolderCommands(_ folder: URL) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        app.browserSearch.enabled = []
        let leaf: [String: Any] = ["WebBookmarkType": "WebBookmarkTypeLeaf", "URIDictionary": ["title": "Fixture"],
                                   "URLString": "https://fixture.invalid/bookmark"]
        try PropertyListSerialization.data(fromPropertyList: ["Children": [leaf]], format: .binary, options: 0)
            .write(to: folder.appending(path: "Bookmarks.plist"))
        let grant = try folder.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                            includingResourceValuesForKeys: nil, relativeTo: nil)
        let model = LauncherModel(app: app)
        app.onChromeConfigurationChange = { [weak model] in model?.chromeConfigurationChanged() }
        app.browserSearch.enabled = [.safari]
        var request = BrowserSearchAuthorization(app: app, browser: .safari, scheme: .light)
        request.chooseFolder = { _, _ in grant }
        try expectBrowserCommand(model, "bookmark", "bm", false)
        await request.enable(.bookmarks)
        try expectBrowserCommand(model, "bookmark", "bm", true)
        try expectBrowserCommand(model, "browserHistory", "hy", false)
        await request.enable(.history)
        try expectBrowserCommand(model, "browserHistory", "hy", true)
        _ = try app.commandCoordinator.saveLauncherKeyword("web", for: "browserHistory").get()
        for (id, token, source) in [("bookmark", "bm", SearchSource.bookmark), ("browserHistory", "web", .browserHistory)] {
            app.preferences.disabledSearchCommands.insert(id)
            try expectBrowserCommand(model, id, token, false)
            app.preferences.disabledSearchCommands.remove(id)
            try expectBrowserCommand(model, id, token, true)
            app.browserSearch.enabled = []
            try expectBrowserCommand(model, id, token, false)
            app.browserSearch.enabled = [.safari]
            try expectBrowserCommand(model, id, token, true)
            model.submit(.executeSelection)
            for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
            try require(model.results.first?.source == source, "First \(token) search must read the fixture")
            model.reset()
        }
        print("PASS immediate bm, hy and custom web, command and browser toggles, first folder results")
    }

    private static func checkBrowserHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-history-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let folder = root.appending(path: "Fixture")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let database = folder.appending(path: "History.db")
        var db: OpaquePointer?
        try require(sqlite3_open(database.path, &db) == SQLITE_OK, "Create history fixture")
        let rc = sqlite3_exec(db, """
            CREATE TABLE history_items(id INTEGER PRIMARY KEY, url TEXT);
            CREATE TABLE history_visits(history_item, title, visit_time);
            INSERT INTO history_items VALUES (1, 'https://fixture.invalid/page');
            INSERT INTO history_visits VALUES (1, 'Fixture page', \(Date.now.timeIntervalSinceReferenceDate));
            """, nil, nil, nil)
        sqlite3_close(db)
        try require(rc == SQLITE_OK, "Write synthetic visit")
        try await checkBrowserFolderCommands(folder)
        app.browserSearch.enabled = [.safari]
        app.browserSearch.historyFolders[.safari] = try folder.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil)
        let snapshot = app.browserSearch
        let provider = BrowserHistoryProvider(load: {
            var settings = snapshot
            settings.historyEnabled = [.safari]
            return try settings.history(chromeAccess: nil)
        })
        var opened: [URL] = []
        var targeted: [(URL, URL)] = []
        let application = URL(filePath: "/Applications/Fixture.app")
        var copied: [String] = []
        let model = LauncherModel(app: app, searchProviders: [provider],
            transientCopier: { copied.append($0); return true },
            resultCopier: { _ in preconditionFailure("History copy must be transient") },
            urlOpener: { opened.append($0); return true },
            resolveWebBrowser: { $0 == "fixture" ? application : nil },
            quicklinkTargetOpener: { targeted.append(($0, $1)) })
        app.onChromeConfigurationChange = { [weak model] in model?.chromeConfigurationChanged() }
        model.onAskAI = { _ in preconditionFailure("History cannot reach AI") }
        model.onAskAIHandoff = { _ in preconditionFailure("History cannot reach AI") }
        model.prepareForPresentation()
        try require(AppModel.searchCommands.filter { $0.2 == "hy" }.map { $0.0 } == ["browserHistory"] &&
                    !KeywordCommand.builtIn.contains { $0.keyword == "hy" }, "Unique history keyword")
        try require(BuiltInSearchFeature.browserSearch.commandIDs.contains("browserHistory") &&
                    PanelCommand.standalone.contains { $0.id == "browserHistory" }, "History in both settings lists")
        model.query = "hy fixture"
        try require(!model.isBrowserHistoryScope && !model.canSearchBrowserHistory, "History must default to off")
        app.browserSearch.historyEnabled = [.safari]
        model.query = "hy"
        try require(!model.results.contains { $0.target.identifier == "browserHistory" }, "No command before authorization")
        await app.refreshBrowserHistoryAccess()
        try require(model.canSearchBrowserHistory, "A readable synthetic folder enables the command")
        for query in ["fixture", "hy", "搜索浏览器历史记录"] {
            model.query = query
            try await Task.sleep(for: .milliseconds(130))
            try require(!model.results.contains { $0.source == .browserHistory }, "History escaped its scope")
            if query != "fixture" {
                try require(model.results.contains { $0.target.identifier == "browserHistory" }, "Missing command")
            }
        }
        guard let command = model.results.first(where: { $0.target.identifier == "browserHistory" }) else {
            throw CocoaError(.coderValueNotFound)
        }
        model.execute(command, action: .open)
        try await Task.sleep(for: .milliseconds(200))
        try require(model.isBrowserHistoryScope && model.results.count == 1, "Command must show recent visits")
        try require(model.showsBackButton && !model.showsScopeIcon, "History must show only the back button")
        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        presentation.hasExpanded = true
        let panel = LauncherPanel()
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
        var searchField: NSTextField?
        let view = NSHostingView(rootView: LauncherView(model: model, presentation: presentation,
                                                       onSearchFieldCreated: { searchField = $0 }))
        panel.contentView = view
        view.layoutSubtreeIfNeeded()
        guard let field = searchField else { throw CocoaError(.coderValueNotFound) }
        let textX = field.convert(field.bounds, to: nil).minX + field.alignmentRectInsets.left
        let titleX = LauncherLayout.listHorizontalPadding + LauncherLayout.rowHorizontalPadding
            + LauncherLayout.rowIconSize + LauncherLayout.rowIconSpacing
        try require(abs(textX - titleX) <= 1, "History search text must align with result titles")
        let trailingSpace = view.bounds.maxX - field.convert(field.bounds, to: view).maxX
        try require(trailingSpace <= GlassWindowLayout.contentInset + 2, "History must not reserve space for a filter")
        try require(!panel.isVisible && !NSApp.isActive, "History layout check must stay offscreen")
        panel.contentView = nil
        let copyKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: 0, context: nil, characters: "c", charactersIgnoringModifiers: "c", isARepeat: false,
            keyCode: UInt16(kVK_ANSI_C))!
        model.inputText = "no-match"
        try require(model.results.isEmpty, "Previous history rows must be removed synchronously")
        try require(!model.handleActionKey(copyKey), "Copy must ignore a previous history selection")
        try await Task.sleep(for: .milliseconds(170))
        try require(model.results.isEmpty && model.emptySearchTitle != nil, "Empty history has no AI fallback")
        model.query = "hy fixture"
        try await Task.sleep(for: .milliseconds(200))
        guard let row = model.selectedActionResult, row.source == .browserHistory,
              case .direct(let copy) = model.secondaryActionPresentation,
              case .result(.copy) = copy.kind else { throw CocoaError(.coderValueNotFound) }
        try require(copy.shortcut == "⌘ C", "History copy button must display Command-C")
        guard case .text(let target, _, let copyText, true) = model.quickPreviewPayload else {
            throw CocoaError(.coderValueNotFound)
        }
        try require(target == row.subtitle && copyText == target, "Preview the URL and keep history copies transient")
        try require(model.commandLink(for: row) == nil && model.currentAICapabilityTag(includingSelection: true) == nil,
                    "No command links or AI context for visits")
        let activityCount = ActivityStore(app.store).count()
        model.submit(.submitToAI)
        try require(model.handleActionKey(copyKey), "Command-C must copy the selected history URL")
        for _ in 0..<40 where copied.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        try require(copied == [row.subtitle], "Command-C must transiently copy only the URL")
        model.performLauncherAction(copy)
        try await Task.sleep(for: .milliseconds(200))
        model.submit(.executeSelection)
        try await Task.sleep(for: .milliseconds(200))
        try require(ActivityStore(app.store).count() == activityCount, "History actions must not create activity records")
        try require(copied == [row.subtitle, row.subtitle] && opened.count == 1 && opened.first?.absoluteString == row.subtitle,
                    "Expected transient copy and default-browser open")
        app.webSearchBrowserID = "fixture"
        model.submit(.executeSelection)
        for _ in 0..<40 where targeted.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        try require(targeted.count == 1 && targeted.first?.0.absoluteString == row.subtitle && targeted.first?.1 == application
                    && ActivityStore(app.store).count() == activityCount, "Selected browser must preserve history privacy")
        app.browserSearch.historyEnabled.remove(.safari)
        try require(!model.isBrowserHistoryScope && !model.results.contains(row), "Disable clears visible results")
        try require(!model.handleActionKey(copyKey), "Disabled history must not intercept Command-C")
        model.execute(command, action: .open)
        model.execute(row, action: row.primaryAction)
        model.execute(row, action: .copy(row.subtitle))
        try require(!model.isBrowserHistoryScope, "Stale command must be rejected")
        var retry = BrowserSearchAuthorization(app: app, browser: .safari, scheme: .light)
        retry.chooseFolder = { _, _ in preconditionFailure("A valid history grant must be reused") }
        await retry.enable(.history)
        try require(app.hasBrowserHistory && !app.hasBrowserBookmarks, "History grant must only enable history")
        model.query = "hy "
        try await Task.sleep(for: .milliseconds(150))
        guard let current = model.selectedActionResult, current.source == .browserHistory else {
            throw CocoaError(.coderValueNotFound)
        }
        try FileManager.default.removeItem(at: database)
        model.execute(current, action: current.primaryAction)
        for _ in 0..<40 where model.isBrowserHistoryScope { try await Task.sleep(for: .milliseconds(50)) }
        try require(!model.isBrowserHistoryScope && !model.canSearchBrowserHistory, "Lost permission must invalidate the scope")
        try require(copied.count == 2 && opened.count == 1 && targeted.count == 1, "Stale results must block opening and copying")
        try await checkCombinedBrowserHistory()
        print("Combined browser history, scope, isolation, authorization, open and copy passed")
    }

    private static func checkCombinedBrowserHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-combined-history-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        var settings = BrowserSearchSettings()
        settings.enabled = Set(SearchBrowser.allCases)
        settings.historyEnabled = [.chrome, .dia, .ego]
        let now = Int64(Date.now.timeIntervalSince1970 + 11_644_473_600) * 1_000_000
        for (index, browser) in [SearchBrowser.chrome, .dia, .ego].enumerated() {
            let folder = root.appending(path: browser.rawValue)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var db: OpaquePointer?
            try require(sqlite3_open(folder.appending(path: "History").path, &db) == SQLITE_OK, "Create browser fixture")
            defer { sqlite3_close(db) }
            let url = browser == .ego ? "other" : "shared"
            try require(sqlite3_exec(db, """
                CREATE TABLE urls(url, title, last_visit_time);
                INSERT INTO urls VALUES ('https://fixture.invalid/\(url)', '\(browser.name)', \(now - Int64(index) * 1_000_000));
                """, nil, nil, nil) == SQLITE_OK, "Write browser fixture")
            settings.historyFolders[browser] = try folder.bookmarkData(
                options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        app.browserSearch = settings
        await app.refreshBrowserHistoryAccess()
        let model = LauncherModel(app: app, chromeBookmarkAccessAllowed: false)
        func expectSources(_ expected: [SearchBrowser]) async throws {
            for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(20)) }
            try require(!model.isSearching && model.results.count == expected.count &&
                        model.results.compactMap(SearchBrowser.source(for:)) == expected, "Expected sources \(expected)")
        }

        // Chrome and Dia share a URL. Keep its newest visit alongside ego's distinct URL.
        model.enterBrowserSearch("browserHistory", query: "")
        try await expectSources([.chrome, .ego])
        let shortcut = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: 0, context: nil, characters: "p", charactersIgnoringModifiers: "p", isARepeat: false,
            keyCode: UInt16(kVK_ANSI_P))!
        try require(!model.handleActionKey(shortcut), "Browser history should not intercept the filter shortcut")
        model.inputText = "fixture"
        try await expectSources([.chrome, .ego])
        model.inputText = "other"
        try await expectSources([.ego])
    }

    private static func checkBookmarks(offscreen: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-bookmarks-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        app.browserSearch.bookmarkEnabled = [.chrome]
        app.browserSearch.tabsEnabled = [.chrome]
        let fixture = Data(#"{"roots":{"bookmark_bar":{"type":"folder","children":[{"type":"url","name":"DeepSeek 开放平台","url":"https://platform.deepseek.com/usage"}]}}}"#.utf8)
        let provider = ChromeBookmarksProvider(load: { ChromeBookmarkService.decode(fixture) })
        let denied = LauncherModel(app: app, searchProviders: [provider,
            WindowSearchProvider(source: .link, delay: .milliseconds(10), count: 1),
            WindowSearchProvider(source: .app, delay: .milliseconds(10), count: 1)],
            chromeBookmarkAccessAllowed: false)
        for text in ["deepseek", "https://deepseek.com", "bm deepseek"] {
            denied.query = text
            try await Task.sleep(for: .milliseconds(250))
            try require(!denied.isBookmarkScope, "ungranted bm must stay out of bookmark scope")
            try require(!denied.results.contains { [.link, .bookmark].contains($0.source) },
                        "ungranted link and bookmark features must not appear")
        }
        let staleEntry = SearchResult(source: .bookmark,
            target: TargetRef(kind: "bookmark-search", identifier: "deepseek"), title: "搜索书签", actions: [.open])
        denied.execute(staleEntry, action: .open)
        try require(!denied.isBookmarkScope, "stale bookmark entry cannot bypass authorization")
        // The standalone link command needs no Chrome grant: what it shows must also open.
        var openedWithoutGrant: [URL] = []
        let linkOnly = LauncherModel(app: app, searchProviders: [provider], chromeBookmarkAccessAllowed: false,
                                     urlOpener: { openedWithoutGrant.append($0); return true })
        linkOnly.query = "link https://example.com/docs?q=1"
        try await Task.sleep(for: .milliseconds(250))
        try require(linkOnly.isLinkScope, "link token must enter link scope without the bookmark grant")
        try require(linkOnly.results.count == 1 && linkOnly.results[0].source == .link,
                    "a typed URL must stay visible in the link command")
        linkOnly.submit(.executeSelection)
        try require(openedWithoutGrant.map(\.absoluteString) == ["https://example.com/docs?q=1"],
                    "a plain link must open while bookmarks are unauthorized")
        let staleBookmark = SearchResult(source: .bookmark,
            target: TargetRef(kind: "url", identifier: "https://example.com/docs?q=1"),
            title: "书签", actions: [.openURL(URL(string: "https://example.com/docs?q=1")!)])
        linkOnly.execute(staleBookmark, action: staleBookmark.primaryAction)
        try require(openedWithoutGrant.count == 1, "bookmark results must stay blocked without the bookmark grant")
        let model = LauncherModel(app: app, searchProviders: [provider,
            WindowSearchProvider(source: .app, delay: .milliseconds(10), count: 1)])
        let controller = offscreen ? nil : LauncherController(model: model)
        controller?.show()
        (NSApp.windows.first { $0 is LauncherPanel && $0.isVisible } as? LauncherPanel)?.onBlur = {}
        defer { controller?.hide() }
        model.query = "deepseek"
        try await Task.sleep(for: .milliseconds(350))
        guard let entry = model.results.first(where: { $0.target.kind == "bookmark-search" }) else {
            throw NSError(domain: "LauncherWindowRegression", code: 1, userInfo: [NSLocalizedDescriptionKey: "bookmark entry must be available"])
        }
        model.execute(entry, action: entry.primaryAction)
        try await Task.sleep(for: .milliseconds(350))
        try require(model.isBookmarkScope && model.results.count == 1, "bookmark keyword must show matching result")
        print("Bookmark entry results", model.results.map(\.title))
        model.inputText = "deep"
        model.inputText = "deepseek"
        try await Task.sleep(for: .milliseconds(350))
        try require(model.results.count == 1 && !model.isSearching, "replacement bookmark queries must finish")
        if CommandLine.arguments.contains("--live-bookmarks") {
            let live = LauncherModel(app: app)
            for _ in 0..<40 {
                if live.chromeBookmarkAccessAllowed { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            live.query = "bm deepseek"
            try await Task.sleep(for: .milliseconds(500))
            try require(live.results.contains { $0.title == "DeepSeek 开放平台" }, "local Chrome DeepSeek bookmark must be delivered")
            live.query = "kimi"
            try await Task.sleep(for: .milliseconds(500))
            try require(live.results.contains { $0.source == .link }, "authorized known-site link search must be restored")
        }
        // Turning the Chrome data source off must not break the link command either.
        let offRoot = FileManager.default.temporaryDirectory.appending(path: "Asky-link-source-off-\(UUID())")
        defer { try? FileManager.default.removeItem(at: offRoot) }
        let offApp = try AppModel(root: offRoot)
        offApp.settings.enabledSources.remove(.chrome)
        var openedWithSourceOff: [URL] = []
        let sourceOff = LauncherModel(app: offApp, searchProviders: [provider], chromeBookmarkAccessAllowed: true,
                                      urlOpener: { openedWithSourceOff.append($0); return true })
        sourceOff.query = "link example.com"
        try await Task.sleep(for: .milliseconds(250))
        try require(sourceOff.isLinkScope && sourceOff.results.count == 1 && sourceOff.results[0].source == .link,
                    "link command must show a typed URL with the Chrome source off")
        sourceOff.submit(.executeSelection)
        try require(openedWithSourceOff.map(\.absoluteString) == ["https://example.com"],
                    "a plain link must open while the Chrome data source is off")
        let offBookmark = SearchResult(source: .bookmark,
            target: TargetRef(kind: "url", identifier: "https://example.com"), title: "书签",
            actions: [.openURL(URL(string: "https://example.com")!)])
        sourceOff.execute(offBookmark, action: offBookmark.primaryAction)
        try require(openedWithSourceOff.count == 1, "bookmark results must stay blocked with the Chrome source off")
    }

    /// Slow scoped provider whose rows are query-specific, so a superseded query is
    /// recognisable if it ever lands. Cancellation is deliberately ignored.
    /// The primary action is `askAI`, which only reaches the injected observer and therefore
    /// never writes the pasteboard, opens a browser or changes any other user-visible state.
    private struct ScopedDelayProvider: SearchProvider {
        let source: SearchSource
        let delay: Duration

        func search(_ query: String, limit: Int) async -> [SearchResult] {
            try? await Task.sleep(for: delay)
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return [] }
            return [SearchResult(source: source, target: TargetRef(kind: "scoped-fixture", identifier: "row-\(trimmed)"),
                                 title: "row-\(trimmed)", subtitle: "https://example.com/\(trimmed)",
                                 actions: [.askAI(prompt: "executed-\(trimmed)")], score: 1)]
        }
    }

    /// Records executed prompts, so the check can assert which row ran without any system side effect.
    private final class ExecuteRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String] = []
        func record(_ prompt: String) { lock.withLock { storage.append(prompt) } }
        var prompts: [String] { lock.withLock { storage } }
    }

    /// Return must never run a row that belongs to a superseded query, and a late batch
    /// from a superseded query must never replace the newest query's rows.
    private static func checkStaleSelection() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-stale-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        app.browserSearch.bookmarkEnabled = [.chrome]
        app.browserSearch.tabsEnabled = [.chrome]
        func settle(_ model: LauncherModel) async throws {
            for _ in 0..<80 {
                if !model.isSearching, !model.results.isEmpty { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            throw NSError(domain: "StaleSelection", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "scoped search did not settle: \(model.results.map(\.title))"])
        }
        let longWord = String(repeating: "x", count: 500)
        let matcher = BuiltInCommandMatcher(longWord)
        try require(matcher.matches(in: [longWord]) && !matcher.matches(in: ["xylophone"]),
                    "A long exact trigger remains valid without matching unrelated short aliases")
        try require(BuiltInCommandMatcher("con cre").matches(in: ["Create Contact"]) &&
                    BuiltInCommandMatcher("联系人").matches(in: ["创建联系人"]),
                    "Aliases preserve unordered word prefixes and localized substring matches")

        let zones = LauncherModel(app: app, searchProviders: [])
        zones.query = "UTC 8"
        for _ in 0..<200 where zones.timeZoneConversion == nil { try await Task.sleep(for: .milliseconds(10)) }
        try require(zones.timeZoneConversion?.source.formattedTime == "08:00",
                    "A current cold-start time zone query must resolve after warmup")

        // Superseded root queries must not probe Contacts or leak old results.
        let contacts = LauncherModel(app: app, searchProviders: [CompactProvider(source: .contact, results: [])])
        var checks = 0
        contacts.contactsPermission = { checks += 1; return .denied }
        contacts.query = "pr"
        contacts.query = "proj"
        contacts.query = "project"
        try require(checks == 0, "Contact authorization must stay off the synchronous setter path")
        for _ in 0..<100 where contacts.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        try require(checks == 1 && !contacts.isSearching && contacts.remainingSearchProviders == 0,
                    "Only the latest query checks authorization, and denial must finish an all-contact search")
        try require(contacts.batches.isEmpty && contacts.query == "project", "No stale contact or time zone results")

        // A concrete file match precedes the grouped generic browser searches.
        let folderURL = root.appending(path: "orca", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let folder = SearchResult(source: .file, target: TargetRef(kind: "file", identifier: folderURL.path),
                                  title: "orca", actions: [.open], score: 1)
        let grouped = LauncherModel(app: app, searchProviders: [
            CompactProvider(source: .bookmark, results: []),
            CompactProvider(source: .chromeTab, results: []),
            CompactProvider(source: .file, results: [folder]),
        ])
        grouped.query = "orca"
        try await settle(grouped)
        try require(grouped.selectedActionResult?.target == folder.target, "Local matches must precede generic searches")
        grouped.move(1)
        try require(grouped.selectedActionResult?.target.kind == "bookmark-search", "Down must cross into browser searches")
        grouped.move(1)
        try require(grouped.selectedActionResult?.target.kind == "tab-search", "Down must reach tab search after bookmarks")
        grouped.move(-1)
        try require(grouped.selectedActionResult?.target.kind == "bookmark-search", "Up must return to bookmarks")
        grouped.move(-1)
        try require(grouped.selectedActionResult?.target == folder.target, "Up must cross the header to the folder")
        grouped.move(2)
        grouped.submit(.executeSelection)
        try require(grouped.isTabScope && grouped.inputText == "orca", "Return must search open tabs with the original query")

        for (name, source, keyword) in [("bookmark", SearchSource.bookmark, app.commandKeyword("bookmark")),
                                       ("tab", SearchSource.chromeTab, app.commandKeyword("tabs"))] {
            let model = LauncherModel(app: app, searchProviders: [ScopedDelayProvider(source: source, delay: .milliseconds(300))])
            let recorder = ExecuteRecorder()
            model.onAskAI = { recorder.record($0) }
            model.query = "\(keyword) alpha"
            try require(source == .bookmark ? model.isBookmarkScope : model.isTabScope, "\(name): token must enter its scope")
            try await settle(model)
            try require(model.results.map(\.title) == ["row-alpha"], "\(name): first scoped query must settle")
            try require(recorder.prompts.isEmpty, "\(name): nothing may execute before Return")
            model.submit(.executeSelection)
            try require(recorder.prompts == ["executed-alpha"], "\(name): a current row must still execute")

            // Retype: the debounce and the provider wait are both still ahead of us.
            model.inputText = "beta"
            try require(model.results.isEmpty, "\(name): superseded rows must not survive a query change: \(model.results.map(\.title))")
            try require(model.selectedActionResult == nil, "\(name): no superseded row may stay selected")
            model.submit(.executeSelection)
            try require(recorder.prompts == ["executed-alpha"],
                        "\(name): Return during debounce/provider wait must not run the superseded row: \(recorder.prompts)")

            // Let the newest query finish and give any late batch a chance to land.
            try await settle(model)
            try await Task.sleep(for: .milliseconds(500))
            try require(model.results.map(\.title) == ["row-beta"],
                        "\(name): a late batch from the superseded query must not land: \(model.results.map(\.title))")
            try require(recorder.prompts == ["executed-alpha"],
                        "\(name): the superseded row must not execute later either: \(recorder.prompts)")
            model.submit(.executeSelection)
            try require(recorder.prompts == ["executed-alpha", "executed-beta"], "\(name): the newest row must execute")

            // Rapid retype: the superseded query is still inside its provider wait.
            model.inputText = "gamma"
            try await Task.sleep(for: .milliseconds(120))
            model.inputText = "delta"
            try require(model.results.isEmpty, "\(name): rapid retype must clear the previous rows: \(model.results.map(\.title))")
            model.submit(.executeSelection)
            try require(recorder.prompts == ["executed-alpha", "executed-beta"],
                        "\(name): Return mid-retype must not run a superseded row: \(recorder.prompts)")
            try await settle(model)
            try await Task.sleep(for: .milliseconds(500))
            try require(model.results.map(\.title) == ["row-delta"],
                        "\(name): only the newest query may be published: \(model.results.map(\.title))")
            model.submit(.executeSelection)
            try require(recorder.prompts == ["executed-alpha", "executed-beta", "executed-delta"],
                        "\(name): only the newest row may execute after the rapid retype: \(recorder.prompts)")
            print("\(name) scope: superseded rows dropped during debounce/provider wait, late batches discarded, Return safe")
        }
    }

    private static func previewAccessories() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-preview-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [
            WindowSearchProvider(source: .app, delay: .milliseconds(10), count: 3),
            WindowSearchProvider(source: .file, delay: .milliseconds(250), count: 2),
            WindowSearchProvider(source: .shortcut, delay: .milliseconds(10), count: 2),
        ])
        let controller = LauncherController(model: model)
        defer { controller.hide() }
        if CommandLine.arguments.contains("--reveal-open") {
            let savedMouse = CGEvent(source: nil)?.location ?? .zero
            let mainBounds = CGDisplayBounds(CGMainDisplayID())
            CGWarpMouseCursorPosition(CGPoint(x: mainBounds.midX, y: mainBounds.midY))
            try await Task.sleep(for: .milliseconds(100))
            defer { CGWarpMouseCursorPosition(savedMouse) }
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            let visible = screen?.visibleFrame ?? .zero
            let side = LauncherLayout.inputHeight
            let originX = visible.midX - LauncherLayout.toolbarWidth / 2
            let top = visible.maxY - visible.height * LauncherLayout.topInsetFraction
            let capture = Process()
            capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
            let screenHeight = screen?.frame.maxY ?? 0
            let region = "\(Int(originX - 20)),\(Int(screenHeight - top - 10)),\(Int(LauncherLayout.toolbarWidth + 60)),\(Int(side + 30))"
            let recording = "build/reveal-open-\(NSApp.appearance!.name.rawValue).mov"
            if FileManager.default.fileExists(atPath: recording) {
                try FileManager.default.removeItem(atPath: recording)
            }
            capture.arguments = ["-x", "-v", "-V", "4", "-R", region, recording]
            try capture.run()
            try await Task.sleep(for: .milliseconds(300))
            controller.show()
            (NSApp.windows.first { $0 is LauncherPanel && $0.isVisible } as? LauncherPanel)?.onBlur = {}
            NSApp.activate(ignoringOtherApps: true)
            try await Task.sleep(for: .seconds(2.5))
            capture.waitUntilExit()
        } else if CommandLine.arguments.contains("--reveal-motion") {
            let savedMouse = CGEvent(source: nil)?.location ?? .zero
            let mainBounds = CGDisplayBounds(CGMainDisplayID())
            CGWarpMouseCursorPosition(CGPoint(x: mainBounds.midX, y: mainBounds.midY))
            try await Task.sleep(for: .milliseconds(100))
            defer { CGWarpMouseCursorPosition(savedMouse) }
            controller.show()
            guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) else {
                throw NSError(domain: "RevealMotion", code: 1)
            }
            (panel as? LauncherPanel)?.onBlur = {}
            NSApp.activate(ignoringOtherApps: true)
            try await Task.sleep(for: .seconds(2))
            let capture = Process()
            capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
            let screenHeight = NSScreen.screens[0].frame.maxY
            let side = LauncherLayout.inputHeight
            let surfaceRight = panel.frame.maxX
            let region = "\(Int(surfaceRight - 2 * side - 20)),\(Int(screenHeight - panel.frame.maxY - 10)),\(Int(2 * side + 60)),\(Int(side + 30))"
            let recording = "build/reveal-motion-\(NSApp.appearance!.name.rawValue).mov"
            if FileManager.default.fileExists(atPath: recording) {
                try FileManager.default.removeItem(atPath: recording)
            }
            capture.arguments = ["-x", "-v", "-V", "4", "-R", region, recording]
            try capture.run()
            try await Task.sleep(for: .seconds(1))
            model.inputText = "Safari"
            try await Task.sleep(for: .seconds(0.8))
            model.inputText = ""
            try await Task.sleep(for: .seconds(0.8))
            capture.waitUntilExit()
        } else if CommandLine.arguments.contains("--motion") {
            try await Task.sleep(for: .seconds(1))
            for _ in 0..<3 {
                controller.show()
                (NSApp.windows.first { $0 is LauncherPanel && $0.isVisible } as? LauncherPanel)?.onBlur = {}
                NSApp.activate(ignoringOtherApps: true)
                try await Task.sleep(for: .seconds(2))
                model.inputText = "Safari"
                try await Task.sleep(for: .seconds(2))
                model.inputText = ""
                try await Task.sleep(for: .seconds(2))
                controller.hide()
                try await Task.sleep(for: .seconds(1))
            }
        } else {
            controller.show()
            (NSApp.windows.first { $0 is LauncherPanel && $0.isVisible } as? LauncherPanel)?.onBlur = {}
            NSApp.activate(ignoringOtherApps: true)
            try await Task.sleep(for: .seconds(180))
        }
    }

    private static func checkAccessories() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-accessories-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [
            WindowSearchProvider(source: .app, delay: .milliseconds(10), count: 3),
            WindowSearchProvider(source: .file, delay: .milliseconds(250), count: 2),
            WindowSearchProvider(source: .shortcut, delay: .milliseconds(10), count: 2),
        ])
        let controller = LauncherController(model: model)
        controller.show()
        defer { controller.hide() }
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel else {
            throw NSError(domain: "LauncherAccessories", code: 1)
        }
        try require(model.filter == .all, "launcher must default to root search")
        let dismissOnBlur = panel.onBlur
        // Keep the user's typing in their own app while checking this isolated window.
        panel.onBlur = {}
        NSApp.deactivate()
        try await Task.sleep(for: .milliseconds(80))
        try require(!NSApp.windows.contains { $0 is SurfacePanel && $0.isVisible },
                    "inline controls must not create separate visible surface windows")
        try require(abs(panel.frame.width - 750) <= 1 && abs(panel.frame.height - 60) <= 1,
                    "empty launcher must be a single 750 × 60 pt shell")
        try require(panel.hasShadow, "shell must retain its native shadow")
        let capture = Process()
        capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-l", String(panel.windowNumber), "build/launcher-search-icon-\(NSApp.appearance!.name.rawValue).png"]
        try capture.run()
        capture.waitUntilExit()
        try require(capture.terminationStatus == 0, "static search icon capture must succeed")
        let field = searchField(in: panel.contentView!)!
        let inputTop = panel.convertToScreen(field.convert(field.bounds, to: nil)).maxY
        let emptyFieldWidth = field.frame.width
        controller.show()
        try await Task.sleep(for: .milliseconds(100))
        try require(abs(panel.frame.width - LauncherLayout.toolbarWidth) <= 1,
                    "showing a visible launcher must preserve its full width")
        model.inputText = "Safari"
        try await Task.sleep(for: .milliseconds(300))
        try require(abs(field.frame.width - emptyFieldWidth) <= 1, "static search icon must keep field width stable while typing")
        try require(abs(panel.frame.width - LauncherLayout.toolbarWidth) <= 1, "typing must give the shell the full toolbar width")
        model.inputText = ""
        // A response of 0.18 is not a 180 ms completion deadline. Wait for the
        // existing spring to settle rather than sampling an arbitrary animation frame.
        for _ in 0..<60 {
            if abs(panel.frame.height - LauncherLayout.inputHeight) <= 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try require(abs(panel.frame.height - LauncherLayout.inputHeight) <= 1, "clearing root input must collapse")
        try require(abs(field.frame.width - emptyFieldWidth) <= 4, "clearing must restore the empty field width promptly: \(field.frame.width) vs \(emptyFieldWidth)")
        try await Task.sleep(for: .milliseconds(400))
        try require(abs(field.frame.width - emptyFieldWidth) <= 1, "clearing input must preserve the original field width")

        for filter in [LauncherFilter.applications, .files, .shortcuts, .quickLinks] {
            model.setFilter(filter)
            model.inputText = filter == .quickLinks ? "go" : "Safari"
            try await Task.sleep(for: .milliseconds(450))
            try require(!model.results.isEmpty && model.results.allSatisfy { filter.includes($0.source) }, "filter must return only requested category: \(filter)")
            let top = panel.convertToScreen(field.convert(field.bounds, to: nil)).maxY
            try require(abs(top - inputTop) <= 1, "filter/menu/result resizing must preserve field position")
        }
        model.setFilter(.files)
        model.inputText = "go query"
        try require(model.hasScope && model.commandInput == nil && model.inputText == "go query", "category scope must keep command-like filenames literal")
        model.inputText = "1+1"
        try require(model.calculation == nil, "files-only query must not display calculation")
        model.setFilter(.applications)
        model.inputText = "empty"
        try await Task.sleep(for: .milliseconds(450))
        try require(model.results.isEmpty, "empty filtered results must not fall back to AI")
        dismissOnBlur()
        try require(!controller.isVisible, "search must dismiss on blur")
        controller.show()
        panel.onEscape()
        try require(!controller.isVisible && model.filter == .all, "Escape must dismiss root search and reset session")
        for cycle in 0..<6 {
            controller.show()
            panel.onBlur = {}
            try await Task.sleep(for: .milliseconds(cycle.isMultiple(of: 2) ? 30 : 120))
            controller.show()
            try await Task.sleep(for: .milliseconds(650))
            try require(!NSApp.windows.contains { $0 is SurfacePanel && $0.isVisible },
                        "reopen cycle \(cycle) must not create accessory windows")
            try require(panel.frame.size == NSSize(width: 750, height: LauncherLayout.inputHeight) && panel.hasShadow,
                        "reopening must preserve the single shell geometry and shadow")
            controller.hide()
        }
        print("search icon: category isolation, stable field geometry, blur/Escape and repeated show passed")
    }

    private static func checkCommandIcons() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-command-icons-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [])
        let controller = LauncherController(model: model)
        controller.show()
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) else {
            throw NSError(domain: "CommandIconsRegression", code: 1)
        }
        (panel as? LauncherPanel)?.onBlur = {}
        defer { controller.hide() }
        for command in app.keywords.commands {
            model.reset()
            panel.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            guard let field = commandSearchField(in: panel.contentView),
                  panel.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else {
                throw NSError(domain: "CommandIconsRegression", code: 2)
            }
            for text in [command.keyword, " ", "SwiftUI"] {
                editor.insertText(text, replacementRange: editor.selectedRange())
                field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            }
            try require(model.commandInput?.command.keyword == command.keyword && model.inputText == "SwiftUI",
                        "native field must consume \(command.keyword) on Space")
            try require(field.stringValue == "SwiftUI" && editor.string == "SwiftUI",
                        "the native editor must hide the command token")
            try require(model.results.count == 1 && model.keyword(for: model.results[0]) == command.keyword,
                        "scoped result must retain the matching command")
            try require(NSImage(named: CommandIcon.Brand(rawValue: command.keyword)!.asset) != nil,
                        "missing bundled logo for \(command.keyword)")
            try await Task.sleep(for: .milliseconds(200))
            panel.contentView?.layoutSubtreeIfNeeded()
            guard let view = panel.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw NSError(domain: "CommandIconsRegression", code: 3)
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let appearance = NSApp.appearance?.name.rawValue ?? "default"
            try bitmap.representation(using: .png, properties: [:])?.write(
                to: URL(filePath: "build/command-icon-\(appearance)-\(command.keyword).png"))
            model.inputText = ""
            try require(model.backspaceOnEmptyInput() && !model.hasScope,
                        "empty Backspace must leave \(command.keyword) mode")
        }
        model.query = "> pwd"
        try require(model.isTerminalScope && model.inputText == "pwd", "terminal scope must still work")
        try await Task.sleep(for: .milliseconds(200))
        panel.contentView?.layoutSubtreeIfNeeded()
        if let view = panel.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath:
                "build/command-icon-\(NSApp.appearance!.name.rawValue)-terminal.png"))
        }
        print("All \(app.keywords.commands.count) native command fields, bundled logos, scoped results and Backspace passed")
    }

    private static func commandSearchField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { commandSearchField(in: $0) }.first
    }

    private static func checkSystemAppNames() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-system-names-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [AppsProvider()])
        let controller = LauncherController(model: model)
        controller.show()
        let panel = NSApp.windows.first { $0 is LauncherPanel && $0.isVisible }
        (panel as? LauncherPanel)?.onBlur = {}
        defer { controller.hide() }
        for (query, file) in [("电话", "Phone.app"), ("备忘录", "Notes.app"),
                              ("计算器", "Calculator.app"), ("系统设置", "System Settings.app"),
                              ("音频MIDI设置", "Audio MIDI Setup.app"), ("活动监视器", "Activity Monitor.app"),
                              ("终端", "Terminal.app"), ("日历", "Calendar.app")] {
            model.query = query
            for _ in 0..<60 {
                if !model.isSearching { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            try require(!model.isSearching, "system app search must finish")
            try require(model.results.contains { $0.source == .app &&
                URL(fileURLWithPath: $0.target.identifier).lastPathComponent == file },
                "missing system app for \(query)")
            let result = model.results.first { URL(fileURLWithPath: $0.target.identifier).lastPathComponent == file }
            try require(result?.title == query, "expected Chinese title \(query), got \(result?.title ?? "nil")")
            print("\(query) => \(file), title=\(result!.title) passed")
            if query == "系统设置", let view = panel?.contentView,
               let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                if let png = bitmap.representation(using: .png, properties: [:]) {
                    try png.write(to: URL(filePath: "build/launcher-system-names-" +
                        (NSApp.appearance?.name.rawValue ?? "default") + ".png"))
                }
            }
        }
    }

    private static func checkFileIndexRefresh() async throws {
        // /private/tmp stays indexable without Full Disk Access, unlike the var/folders temp dir.
        let root = URL(filePath: "/tmp").appending(path: "Asky-file-index-refresh-\(UUID())")
        let scope = root.appending(path: "scope")
        let store = root.appending(path: "store")
        try FileManager.default.createDirectory(at: scope, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<5 {
            try Data().write(to: scope.appending(path: "needle-project-\(index).txt"))
        }
        let app = try AppModel(root: store)
        app.settings.fileScopes = [scope.path]
        app.settings.excludedDirectories = []
        let model = LauncherModel(app: app)
        await model.pluginCatalogTask?.value
        for _ in 0..<200 {
            if model.files.localIndex.hasReadySnapshot { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try require(model.files.localIndex.hasReadySnapshot, "isolated file index must finish its snapshot")
        let controller = LauncherController(model: model)
        #if DEBUG
        controller.suppressAutoDismiss = true
        #endif
        controller.show()
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel,
              let content = panel.contentView else { throw NSError(domain: "FileIndexRefresh", code: 1) }
        panel.onBlur = {}
        defer { controller.hide() }
        model.query = "needle"
        for _ in 0..<240 {
            if model.results.filter({ $0.source == .file }).count == 5, !model.isSearching { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try require(model.results.filter({ $0.source == .file }).count == 5,
                    "all indexed files must appear in root search: \(model.results.map(\.title))")
        try await Task.sleep(for: .milliseconds(200))
        guard let scroll = scrollView(in: content),
              let victim = model.results.last(where: { $0.source == .file }) else {
            throw NSError(domain: "FileIndexRefresh", code: 2)
        }
        let selectionIndex = min(3, model.results.count - 1)
        model.selection = selectionIndex
        try await Task.sleep(for: .milliseconds(400))
        let listRect = scroll.convert(scroll.bounds, to: nil)
        let wheelPoint = NSPoint(x: listRect.midX, y: listRect.midY)
        for _ in 0..<2 {
            let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                             wheel1: -60, wheel2: 0, wheel3: 0)!
            _ = panel.routeScrollWheel(NSEvent(cgEvent: cg)!, at: wheelPoint)
            try await Task.sleep(for: .milliseconds(80))
        }
        try await Task.sleep(for: .milliseconds(150))
        let before = scroll.contentView.bounds.origin
        try require(before.y > 40, "fixture list must scroll away from the top: \(before)")
        try FileManager.default.removeItem(atPath: victim.target.identifier)
        try Data().write(to: scope.appending(path: "needle-project-extra.txt"))
        model.files.localIndex.syncDirectories([scope.path])
        var refreshed = false
        for _ in 0..<120 {
            try await Task.sleep(for: .milliseconds(25))
            try require(model.selection == selectionIndex,
                        "file index refresh must preserve the selection: \(model.selection) expected \(selectionIndex)")
            try require(abs(scroll.contentView.bounds.origin.y - before.y) < 0.5,
                        "file index refresh must preserve the scroll position: \(scroll.contentView.bounds.origin.y) expected \(before.y)")
            let titles = model.results.filter { $0.source == .file }.map(\.title)
            if !titles.contains(URL(filePath: victim.target.identifier).lastPathComponent),
               titles.contains("needle-project-extra.txt") {
                refreshed = true
                break
            }
        }
        try require(refreshed, "in-place file index refresh must update the visible file rows: \(model.results.map(\.title))")
        print("file index refresh: deleted and added files refreshed in place without moving selection or scroll")
    }

    private static func checkAliasResults() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-alias-results-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let appearance = NSApp.appearance?.name ?? .aqua
        let app = try AppModel(root: root)
        app.preferences.appearance = appearance == .darkAqua ? "dark" : "light"
        let target = "/System/Applications/Notes.app"
        app.preferences.aliases = [LauncherAlias(alias: "codex", kind: "app", target: target)]
        let model = LauncherModel(app: app, searchProviders: [CompactProvider(source: .app, results: [
            SearchResult(source: .app, target: TargetRef(kind: "app", identifier: target),
                         title: "Codex", actions: [.open, .revealInFinder]),
            SearchResult(source: .app, target: TargetRef(kind: "app", identifier: "/System/Applications/Safari.app"),
                         title: "Codex Helper", actions: [.open, .revealInFinder])
        ])])
        let controller = LauncherController(model: model)
        controller.show()
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel,
              let content = panel.contentView else { throw NSError(domain: "AliasResults", code: 1) }
        panel.onBlur = {}
        defer { controller.hide() }
        model.query = "codex"
        try await Task.sleep(for: .milliseconds(700))
        try require(model.results.first?.target.kind == "launcher-alias", "alias must remain first: query=\(model.query), rows=\(model.results.map { $0.target.kind })")
        try require(model.results.filter { $0.target.identifier == target }.count == 1,
                    "alias target must appear only once after provider delivery")
        let commands = model.results.filter { $0.source == .keyword && $0.target.kind == "url" }
        let expectedURLs = app.keywords.commands.filter { $0.urlTemplate.contains("{query}") }
            .compactMap { $0.url(for: "codex")?.absoluteString }
        try require(!expectedURLs.isEmpty && commands.map(\.target.identifier) == expectedURLs,
                    "all query-capable search commands must remain available with the current query")
        try require(model.results.count == commands.count + 3 && model.results.last?.source == .askAI,
                    "alias, distinct app, search commands, and AI must remain available")
        guard let scroll = scrollView(in: content) else { throw NSError(domain: "AliasResults", code: 2) }
        let before = scroll.contentView.bounds.origin
        let oldPointer = CGEvent(source: nil)!.location
        defer { CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: oldPointer,
                        mouseButton: .left)?.post(tap: .cghidEventTap) }
        // Second section: one header and row, then its own header and row.
        let rect = panel.convertToScreen(scroll.convert(scroll.bounds, to: nil))
        let point = CGPoint(x: rect.midX,
                            y: NSScreen.screens[0].frame.maxY - rect.maxY + 2 * LauncherLayout.sectionHeaderHeight + 1.5 * LauncherLayout.rowHeight)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point,
                mouseButton: .left)?.post(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(300))
        try require(model.selection == 1, "moving pointer down must select the distinct app row")
        try require(scroll.contentView.bounds.origin == before, "hover must not scroll the row away")
        model.move(1)
        try await Task.sleep(for: .milliseconds(200))
        try require(model.results[model.selection].target.kind == "url" &&
                    model.results[model.selection].source == .keyword,
                    "keyboard must continue from hovered application into the default search commands")
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-l", String(panel.windowNumber),
                             "build/launcher-alias-results-\(appearance.rawValue).png"]
        try capture.run()
        capture.waitUntilExit()
        try require(capture.terminationStatus == 0, "alias screenshot must succeed")
        model.move(model.results.count)
        try await Task.sleep(for: .milliseconds(300))
        try require(model.results[model.selection].source == .askAI && scroll.contentView.bounds.origin.y > before.y,
                    "keyboard must reveal results below the search commands")
        guard let document = scroll.documentView else { throw NSError(domain: "AliasResults", code: 3) }
        try require(abs(document.bounds.maxY - scroll.contentView.bounds.maxY) <= 1,
                    "last row must retain clearance above the floating action bar")
        print("alias results: search commands retained with current query, unique target, pointer/keyboard selection and bottom clearance passed")
    }

    private static func checkAliasRouting() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-alias-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [
            WindowSearchProvider(source: .app, delay: .milliseconds(10), count: 2),
            WindowSearchProvider(source: .shortcut, delay: .milliseconds(250), count: 1),
        ])
        let controller = LauncherController(model: model)
        controller.show()
        let panel = NSApp.windows.first { $0 is LauncherPanel && $0.isVisible }
        (panel as? LauncherPanel)?.onBlur = {}
        defer { controller.hide() }
        model.query = "GO"
        try require(model.results.first?.target.kind == "keyword-match" && model.selection == 0,
                    "exact case-insensitive keyword must be selected before provider batches")
        try require(model.keyword(for: model.results[0]) == "go", "exact match must retain its badge")
        try require(model.results[0].target.identifier == "https://www.google.com/search?q=",
                    "bare keyword must open its command without searching for the alias itself")
        for _ in 0..<60 {
            if !model.isSearching { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(!model.isSearching, "search providers must finish within three seconds")
        try require(model.results.prefix(2).map(\.source) == [.keyword, .shortcut] && model.selection == 0,
                    "late app and shortcut batches must leave the alias first and selected")
        if let view = panel?.contentView,
           let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if let png = bitmap.representation(using: .png, properties: [:]) {
                let file = "build/launcher-alias-" + (NSApp.appearance?.name.rawValue ?? "default") + ".png"
                try png.write(to: URL(filePath: file))
            }
        }
        for custom in [false, true] {
            app.preferences.commandKeywords["go"] = custom ? "google" : nil
            for command in app.keywords.commands {
                model.reset()
                try await Task.sleep(for: .milliseconds(80))
                guard let field = commandSearchField(in: panel?.contentView),
                      panel?.makeFirstResponder(field) == true,
                      let editor = field.currentEditor() as? NSTextView else {
                    throw NSError(domain: "CommandEntry", code: 1)
                }
                editor.insertText(command.keyword.uppercased(), replacementRange: editor.selectedRange())
                field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
                try require(model.results.first?.target.kind == "keyword-match" && model.results.first?.primaryAction == .open,
                            "bare trigger must offer command entry: \(command.keyword)")
                try await Task.sleep(for: .milliseconds(80))
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                            windowNumber: panel!.windowNumber, context: nil, characters: "\r",
                                            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
                panel!.sendEvent(event)
                try await Task.sleep(for: .milliseconds(80))
                try require(field.stringValue.isEmpty && editor.string.isEmpty, "native editor must consume the trigger")
                try require(model.commandInput?.command.keyword == command.keyword && model.inputText.isEmpty,
                            "Return must enter command with empty input: \(command.keyword)")
                try require(panel?.isVisible == true, "entering command must keep launcher visible")
                model.inputText = "SwiftUI"
                try require(model.results.first?.primaryAction == command.url(for: "SwiftUI").map { .openURL($0) },
                            "entered command must offer its query URL")
                model.inputText = ""
                try require(model.backspaceOnEmptyInput() && !model.hasScope, "Backspace must leave entered command")
                model.query = command.keyword + " SwiftUI"
                try require(model.commandInput?.command.keyword == command.keyword && model.inputText == "SwiftUI",
                            "Space must retain existing command entry")
            }
        }
        app.preferences.commandKeywords["go"] = nil
        if CommandLine.arguments.contains("--command-entry") {
            print("Command entry: all website commands, native Return, custom trigger, case folding, query URLs, Space and Backspace passed")
            return
        }
        model.query = "Safari"
        for _ in 0..<60 {
            if !model.isSearching { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(!model.isSearching, "search providers must finish within three seconds")
        try require(model.results.first?.source == .shortcut && model.selection == 0,
                    "shortcut results must precede apps")
        model.query = "go SwiftUI"
        try require(model.commandInput != nil && model.results.count == 1 &&
                    model.results[0].target.identifier.contains("q=SwiftUI"),
                    "space must still enter the explicit keyword query mode")
        model.query = "gopher"
        for _ in 0..<60 {
            if !model.isSearching { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(!model.isSearching, "search providers must finish within three seconds")
        try require(!model.results.contains { $0.target.kind == "keyword-match" },
                    "partial keywords must not count as exact aliases")
        // Use a valid custom alias; `sc` is reserved by the shortcuts search command.
        app.preferences.aliases = [LauncherAlias(alias: "daily", kind: "shortcut", target: "Daily")]
        model.query = "DAILY"
        try await Task.sleep(for: .milliseconds(500))
        try require(model.results.first?.target.kind == "launcher-alias" &&
                    model.results.first?.primaryAction == .runShortcut(name: "Daily"),
                    "configured shortcut aliases must survive late search batches and remain selected")
        let restored = try AppModel(root: root)
        try require(restored.preferences.aliases == app.preferences.aliases,
                    "aliases must survive app reload")
        app.preferences.appearance = "dark"
        app.preferences.hotKeyLabel = "⌃⌥ Space"
        let reloaded = try AppModel(root: root)
        try require(reloaded.preferences.appearance == "dark" && reloaded.preferences.hotKeyLabel == "⌃⌥ Space",
                    "appearance and hotkey preferences must survive reload")
        NSApp.appearance = NSAppearance(named: .aqua)
        let credentials = ModelCredentialSession()
        let fakeKeychain = Keychain(service: "app.asky.nonexistent-regression")
        await credentials.remember("synthetic", account: "model")
        for _ in 0..<2 {
            let value = try await credentials.read(account: "model", keychain: fakeKeychain,
                started: { fatalError("cached credentials must not request authorization") }, finished: {})
            try require(value == "synthetic", "capability checks and runtime must share session credentials")
        }
        await credentials.remember("replacement", account: "model")
        let replacement = try await credentials.read(account: "model", keychain: fakeKeychain,
            started: { fatalError("a freshly saved key must not request authorization") }, finished: {})
        try require(replacement == "replacement", "saving a new key must update the session credential")
        print("Exact alias, case folding, late batches, shortcut priority and spaced command passed")
    }

    private static func checkAIRouting(offscreen: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-routing-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        app.browserSearch.bookmarkEnabled = [.chrome]
        app.browserSearch.tabsEnabled = [.chrome]
        let model = LauncherModel(app: app, searchProviders: [
            WindowSearchProvider(source: .app, delay: .milliseconds(300), count: 8,
                                 matchingQueries: ["Safari", "kimi"]),
            WindowSearchProvider(source: .file, delay: .milliseconds(10), count: 0),
            WindowSearchProvider(source: .chromeTab, delay: .milliseconds(10), count: 0),
            WindowSearchProvider(source: .bookmark, delay: .milliseconds(10), count: 4),
        ])
        var submitted: [String] = []
        model.onAskAI = { submitted.append($0) }
        let controller = offscreen ? nil : LauncherController(model: model)
        controller?.show()
        if let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel {
            panel.onBlur = {}
            // Keep the routing test independent of typing in the user's app.
            panel.orderOut(nil)
        }
        defer { controller?.hide() }
        let prompt = "帮我梳理一下日程"
        func waitForSearch() async throws {
            for _ in 0..<120 {
                if !model.isSearching { return }
                try require(model.results.isEmpty, "fast empty sources must not publish fallback actions ahead of app search")
                try await Task.sleep(for: .milliseconds(10))
            }
            try require(!model.isSearching, "timed out waiting for the app search")
        }
        func checkFallback(for text: String) throws {
            try require(!model.isSearching && model.selection == 0 && model.results.first?.primaryAction == .askAI(prompt: text),
                        "AI must be selected first after all providers report no matches")
            let commands = model.results.dropFirst()
            try require(commands.prefix(2).map(\.target.kind) == ["bookmark-search", "tab-search"]
                        && commands.prefix(2).allSatisfy { $0.target.identifier == text },
                        "browser searches must follow AI with the current query")
            let urls = app.keywords.commands.filter { $0.urlTemplate.contains("{query}") }.compactMap { $0.url(for: text) }
            try require(!urls.isEmpty && commands.dropFirst(2).map(\.primaryAction) == urls.map { .openURL($0) },
                        "enabled website searches must retain the current query and command order")
        }
        model.query = "Safari"
        try require(model.isSearching && model.results.isEmpty,
                    "debounce must not publish premature fallback actions")
        try await waitForSearch()
        try require(model.results.first?.source == .app && model.results.last?.source == .askAI,
                    "local matches and AI action must appear together")
        model.query = "Saf"
        try require(model.results.first?.source == .app,
                    "matching concrete targets must remain visible during replacement search")
        model.query = "empty"
        try require(model.results.isEmpty && model.isSearching,
                    "an unrelated replacement must wait for its own results")
        model.submit(.executeSelection)
        try require(submitted.isEmpty, "Return during pending search must not submit premature AI")
        try await waitForSearch()
        try checkFallback(for: "empty")
        model.query = "Safari"
        try await Task.sleep(for: .milliseconds(150))
        model.query = prompt
        try require(submitted.isEmpty, "typing must not submit AI")
        try require(model.results.count == 1 && model.results[0].source == .askAI,
                    "conversation must show only the AI action, with no bookmark fallback")
        try require(model.selection == 0 && !model.isSearching, "AI must be the default selection")
        try require(model.results[0].subtitle.isEmpty, "AI row must have no shortcut subtitle")
        try await Task.sleep(for: .milliseconds(450))
        try require(model.results.count == 1, "cancelled local batches must not replace the AI selection")
        if let panel = NSApp.windows.first(where: { $0 is LauncherPanel }) as? LauncherPanel {
            let expectedHeight = LauncherLayout.inputHeight + 1 + LauncherLayout.rowHeight
            try require(abs(panel.frame.height - expectedHeight) <= 1,
                        "single AI category must omit the section header from native window height")
        }
        model.submit(.executeSelection)
        try require(submitted == [prompt], "ordinary Return must hand the prompt to AI once")
        for text in ["你看了三分啦", "你是谁啊", "你好", "随便聊聊", "我今天有点累", "明天有什么安排"] {
            model.query = text
            try require(model.isSearching && model.results.isEmpty,
                        "plain text must wait for local search before defaulting to AI")
            try await waitForSearch()
            try checkFallback(for: text)
            try require(submitted.last != text, "typing plain text must not send")
            model.submit(.executeSelection)
            try require(submitted.last == text, "Return must submit unmatched plain text: expected \(text), got \(submitted.last ?? "nil")")
        }
        model.query = "kimi"
        try await waitForSearch()
        try require(model.results.first?.source == .app, "bare names must keep local search first")
        try require(model.results.filter { $0.source == .askAI }.count == 1, "local search retains one AI action")
        model.query = "go " + prompt
        try require(model.commandInput != nil && model.results.first?.source == .keyword,
                    "explicit keyword must keep its command result")
        print("Deferred AI fallback, mixed-speed sources, retained matches, Return handoff, cancelled batches and explicit scopes passed")
    }

    private static func searchField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.delegate is LauncherSearchField.Coordinator { return field }
        return view.subviews.lazy.compactMap { searchField(in: $0) }.first
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    private static func findView<T: NSView>(in view: NSView, ofType type: T.Type) -> T? {
        if let match = view as? T { return match }
        return view.subviews.lazy.compactMap { findView(in: $0, ofType: type) }.first
    }

    private static func checkSearchScroll() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-search-scroll-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        try require(app.keychain.isIsolated, "search scroll requires isolated credentials")
        app.preferences.launcherWindowMode = .expanded
        let model = LauncherModel(app: app, searchProviders: [
            WindowSearchProvider(source: .app, delay: .milliseconds(20), count: 48),
            WindowSearchProvider(source: .file, delay: .milliseconds(65), count: 48)
        ], chromeBookmarkAccessAllowed: false)
        await model.pluginCatalogTask?.value
        model.inputText = ""
        let clipboard = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        presentation.hasExpanded = true
        let panel = LauncherPanel()
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
        let view = NSHostingView(rootView: LauncherView(model: model, presentation: presentation, clipboard: clipboard))
        panel.contentView = view
        func settle() async throws {
            for _ in 0..<150 where model.isSearching || clipboard.isLoading {
                try await Task.sleep(for: .milliseconds(20))
            }
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            view.layoutSubtreeIfNeeded()
            try require(!model.isSearching && !clipboard.isLoading && !panel.isVisible && !NSApp.isActive,
                        "search must finish offscreen")
        }
        try await settle()
        guard let field = searchField(in: view), let delegate = field.delegate as? LauncherSearchField.Coordinator
        else { throw CocoaError(.coderValueNotFound) }
        func typeText(_ text: String) {
            field.stringValue = text
            delegate.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        func list() throws -> NSScrollView {
            guard let scroll = scrollView(in: view) else { throw CocoaError(.coderValueNotFound) }
            return scroll
        }
        func scrollDown() async throws {
            let scroll = try list()
            let clip = scroll.contentView
            let bottom = clip.documentRect.maxY - clip.bounds.height
            clip.scroll(to: NSPoint(x: 0, y: bottom))
            scroll.reflectScrolledClipView(clip)
            try await settle()
            print("manual offset=\(clip.bounds.minY), bottom=\(bottom)")
            let selection = presentation.isClipboard ? clipboard.selection : model.selection
            try require(clip.bounds.minY > clip.bounds.height && selection == 0,
                        "manual scrolling must leave the first selection far above the viewport")
        }
        // Native mouse overlays occupy the exact row bounds. Lazy containers
        // can retain hidden views for prior results even when no new row is visible.
        func rows(_ view: NSView, in clip: NSClipView) -> [NSRect] {
            if (view is LauncherSecondaryClick.Target || view is ClipboardCardMouseView) && !view.isHiddenOrHasHiddenAncestor {
                return [view.convert(view.bounds, to: clip)]
            }
            return view.subviews.flatMap { rows($0, in: clip) }
        }
        func checkTop(_ label: String) throws {
            let scroll = try list()
            let clip = scroll.contentView
            let visible = clip.bounds
            let top = visible.minY + LauncherLayout.inputHeight
            let bottom = visible.maxY - LauncherLayout.actionBarHeight
            let first = rows(clip, in: clip).min { $0.minY < $1.minY } ?? .zero
            let selection = presentation.isClipboard ? clipboard.selection : model.selection
            let count = presentation.isClipboard ? clipboard.items.count : model.results.count
            print("\(label) results=\(count) selection=\(selection) offset=\(visible.minY) row=\(first) viewport=\(top)...\(bottom)")
            try require(selection == 0 && count > 0 && (presentation.isClipboard || searchField(in: view) === field),
                        "\(label) must keep the search field and select the first result")
            try require(abs(visible.minY) <= 1 && first.height >= LauncherLayout.rowHeight - 1 &&
                        first.minY >= top - 1 && first.maxY <= bottom + 1, "\(label) first row must be fully visible")
            if !presentation.isClipboard && model.groupedResultSections?.showsHeaders == true {
                let header = DSLauncherSizing.firstSectionTopGap + DSLauncherSizing.sectionType.fontSize
                    + DSLauncherSizing.sectionToFirstRowGap
                try require(abs(first.minY - top - header) <= 1, "\(label) must include the full first section header")
            }
        }
        try require(model.isShowingDefaultExpandedResults, "expected expanded home")
        try checkTop("home")
        try await scrollDown()
        typeText("a")
        view.layoutSubtreeIfNeeded()
        try await settle()
        try require(model.results.count > 12, "expected a long search result")
        try checkTop("many")
        let atTop = try list()
        typeText("ab")
        try await settle()
        try require(try list() === atTop, "typing at the top must reuse the scroll view")
        try checkTop("prefix")
        try await scrollDown()
        typeText("a")
        typeText("ab")
        typeText("abc")
        try await settle()
        try checkTop("rapid")
        try await scrollDown()
        typeText("")
        try await settle()
        try require(model.isShowingDefaultExpandedResults, "clearing must restore expanded home")
        try checkTop("clear")
        try await scrollDown()
        typeText("help me test")
        try await settle()
        try require((1...2).contains(model.results.count), "expected a short search result")
        try checkTop("short")
        model.setFilter(.files, query: "")
        try await settle()
        try await scrollDown()
        typeText("abc")
        try await settle()
        try require(model.usesSplitResultLayout, "expected file split view")
        try checkTop("files")
        let editor = NSTextView()
        for _ in 0..<16 {
            try require(delegate.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))),
                        "Down must navigate")
            try await Task.sleep(for: .milliseconds(20))
        }
        try await settle()
        let clip = try list().contentView
        let offset = clip.bounds.minY
        let expectedY = LauncherLayout.inputHeight + LauncherLayout.listTopPadding
            + 16 * (LauncherLayout.rowHeight + LauncherLayout.rowSpacing)
        let selected = rows(clip, in: clip).first { abs($0.minY - expectedY) <= 1 } ?? .zero
        print("Down selection=\(model.selection) offset=\(offset)")
        try require(model.selection == 16 && offset > 0 && selected.minY >= offset + LauncherLayout.inputHeight &&
                    selected.maxY <= clip.bounds.maxY - LauncherLayout.actionBarHeight, "Down must reveal the selected row")
        for _ in 0..<16 {
            try require(delegate.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveUp(_:))),
                        "Up must navigate")
            try await Task.sleep(for: .milliseconds(20))
        }
        try await settle()
        try checkTop("Up")
        try await scrollDown()
        typeText("")
        try await settle()
        try checkTop("clear files")

        model.setFilter(.applications, query: "")
        try await settle()
        try await scrollDown()
        model.setFilter(.all, query: "")
        try await settle()
        try checkTop("return home")
        app.preferences.windowManagementEnabled = true
        model.setFilter(.windowManagement, query: "")
        try await settle()
        try await scrollDown()
        typeText("sixths")
        try await settle()
        try checkTop("window management")
        for index in 0..<32 {
            var snippet = Snippet(name: "Scroll \(index)", content: "fixture")
            snippet.attributes = [SnippetCommand.categoryField: "test"]
            app.upsertSnippet(snippet)
        }
        model.setFilter(.snippets, query: "")
        try await settle()
        try await scrollDown()
        typeText("Scroll")
        try await settle()
        try checkTop("snippets")
        try await scrollDown()
        model.toggleTag("test")
        try await settle()
        try checkTop("tag")
        try await scrollDown()
        typeText("Scroll 31")
        try await settle()
        try checkTop("short snippet")
        typeText("")
        try await settle()
        try await scrollDown()
        typeText("no-such-snippet")
        try await settle()
        try require(model.results.isEmpty && model.snippetRows.isEmpty && scrollView(in: view) == nil, "expected no matches")
        typeText("")
        try await settle()
        try checkTop("recover")

        let store = ClipboardStore(app.store)
        for i in 0..<60 {
            let text = "Scroll fixture \(i)"
            try store.insert(ClipboardItem(kind: .text, text: text, byteSize: text.utf8.count, contentHash: "row-\(i)"))
        }
        clipboard.enterScope(.all)
        presentation.isClipboard = true
        try await settle()
        let page = clipboard.items.count
        try await scrollDown()
        try await settle()
        try require(clipboard.items.count > page && (try list()).contentView.bounds.minY > 0,
                    "appending clipboard pages must preserve manual scrolling")
        clipboard.query = "fixture"
        try await settle()
        try require(clipboard.items.count == page, "a new clipboard query must replace the appended page")
        try checkTop("clipboard")
        try await scrollDown()
        clipboard.query = "fixture 59"
        try await settle()
        try require(clipboard.items.count == 1, "one clipboard match expected")
        try checkTop("short clipboard")
    }

    private static func checkSearchEdge(_ appearance: NSAppearance.Name) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-edge-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        // Finish plugin discovery before installing fixed rows without starting a new search.
        await model.pluginCatalogTask?.value
        model.inputState.replaceRawQuery("orca", keywords: app.keywords)
        model.results = (0..<24).map { index in
            let title = "orca-\(index)-project.png"
            return SearchResult(source: .file, target: TargetRef(kind: "file", identifier: root.appending(path: title).path),
                                title: title, actions: [.open], score: 1)
        }
        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        presentation.hasExpanded = true
        let panel = LauncherPanel()
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
        let clipboard = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
        let view = NSHostingView(rootView: LauncherView(model: model, presentation: presentation, clipboard: clipboard)
            .background(Color(nsColor: .windowBackgroundColor)))
        panel.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        guard let scroll = scrollView(in: view), let field = searchField(in: view) else {
            throw CocoaError(.coderValueNotFound)
        }
        let fieldRect = field.convert(field.bounds, to: nil)
        let listRect = scroll.convert(scroll.bounds, to: nil)
        try require(listRect.contains(fieldRect), "results must scroll behind the search field")
        try require(abs(listRect.maxY - fieldRect.midY - LauncherLayout.inputHeight / 2) <= 1,
                    "expanding the results must preserve input position")

        @discardableResult
        func capture(_ state: String) async throws -> NSBitmapImageRep {
            try await Task.sleep(for: .milliseconds(120))
            view.layoutSubtreeIfNeeded()
            try require(!panel.isVisible && !NSApp.isActive, "search edge regression must stay offscreen")
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw CocoaError(.fileWriteUnknown)
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to:
                URL(filePath: "build/launcher-edge-\(appearance.rawValue)-\(state).png"))
            return bitmap
        }
        // Compare the indicator with the empty margin beside it in either appearance.
        func indicatorContrast(_ image: NSBitmapImageRep, y: CGFloat) throws -> CGFloat {
            let scale = CGFloat(image.pixelsWide) / view.bounds.width
            func brightness(_ inset: CGFloat) throws -> CGFloat {
                guard let color = image.colorAt(x: image.pixelsWide - Int(inset * scale), y: Int(y * scale))?
                    .usingColorSpace(.sRGB) else { throw CocoaError(.coderValueNotFound) }
                return color.brightnessComponent
            }
            return try abs(brightness(4) - brightness(7))
        }
        let top = try await capture("top")
        try require(try indicatorContrast(top, y: 120) < 0.02, "the indicator must be hidden at rest")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: LauncherLayout.rowHeight * 1.5))
        scroll.reflectScrolledClipView(scroll.contentView)
        let scrolled = try await capture("scrolled")
        try require((0.03...0.20).contains(try indicatorContrast(scrolled, y: 120)),
                    "scrolling should show a subtle indicator")
        try require(try indicatorContrast(scrolled, y: 360) < 0.02, "there should be no track")
        try await Task.sleep(for: .milliseconds(600))
        let idle = try await capture("idle")
        try require(try indicatorContrast(idle, y: 120) < 0.02, "the indicator must fade out after scrolling")
        try require(scroll.contentView.bounds.minY > 0 && field.convert(field.bounds, to: nil) == fieldRect,
                    "only the results should move")
        guard let parent = view.superview else { throw CocoaError(.coderValueNotFound) }
        let point = parent.convert(NSPoint(x: fieldRect.midX, y: fieldRect.midY), from: nil)
        try require(view.hitTest(point) === field, "results behind the field must not intercept input")
        model.selection = model.results.count - 1
        try await Task.sleep(for: .milliseconds(150))
        guard let document = scroll.documentView else { throw CocoaError(.coderValueNotFound) }
        try require(abs(document.bounds.maxY - scroll.contentView.bounds.maxY) <= 1, "last row must clear the footer")
        let bottom = try await capture("bottom")
        try require(try indicatorContrast(bottom, y: 120) < 0.02 && indicatorContrast(bottom, y: 360) > 0.03,
                    "the indicator must follow keyboard scrolling to the bottom")
        model.selection = 0
        try await Task.sleep(for: .milliseconds(150))
        try require(abs(scroll.contentView.bounds.minY) <= 1, "first selection must restore the top inset")

        func panes(_ parent: NSView) -> [NSScrollView] {
            if let scroll = parent as? NSScrollView { return [scroll] }
            return parent.subviews.flatMap { panes($0) }
        }
        func checkPage(_ name: String, count: Int, search: Bool = true) async throws {
            try await capture(name + "-top")
            // PreviewDetailPane adds a separate metadata scroller below its fixed
            // preview. Only the result list extends behind the search field.
            let all = panes(view)
            let metadataCount = ["files", "clipboard", "snippets"].contains(name) ? 1 : 0
            try require(all.count == count + metadataCount, "\(name) unexpected pane count: \(all.count)")
            let lists = all.sorted {
                $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY
            }.prefix(count)
            if !search || name == "clipboard" {
                // ClipboardWindow explicitly scrolls on appearance. Wait for that or the form's
                // initial focus scroll. PluginList must accept the first scroll immediately.
                try await Task.sleep(for: .milliseconds(450))
                view.layoutSubtreeIfNeeded()
            }
            for (index, list) in lists.enumerated() {
                let rect = list.convert(list.bounds, to: nil)
                if index == 0 {
                    try require(abs(rect.maxY - panel.contentLayoutRect.maxY) < 1, "\(name) must extend behind its header: \(rect)")
                }
                let offset = LauncherLayout.rowHeight + CGFloat(index) * 18
                list.contentView.scroll(to: NSPoint(x: 0, y: offset))
                list.reflectScrolledClipView(list.contentView)
            }
            try await capture(name + "-scrolled")
            for (index, list) in lists.enumerated() {
                let expected = LauncherLayout.rowHeight + CGFloat(index) * 18
                try require(abs(list.contentView.bounds.minY - expected) < 1, "\(name) pane \(index) expected \(expected), got \(list.contentView.bounds.minY)")
            }
            if search {
                guard let input = searchField(in: view) else { throw CocoaError(.coderValueNotFound) }
                let rect = input.convert(input.bounds, to: nil)
                for x in [rect.minX + 40, rect.midX] {
                    let hit = parent.convert(NSPoint(x: x, y: rect.midY), from: nil)
                    try require(view.hitTest(hit) === input, "\(name) must keep the field above every pane")
                }
            }
        }
        model.filter = .files
        try await checkPage("files", count: 1)
        let text = String(repeating: "A long line of selectable content.\n", count: 40)
        clipboard.items = (0..<24).map {
            ClipboardItem(kind: .text, text: "Entry \($0)\n" + text, byteSize: text.utf8.count, contentHash: "edge-\($0)")
        }
        presentation.isClipboard = true
        try await checkPage("clipboard", count: 2)
        presentation.isClipboard = false
        model.filter = .snippets
        model.snippetRows = (0..<24).map { Snippet(name: "Snippet \($0)", content: text) }
        // The detail pane resolves the selected ID against the isolated snippet store.
        for snippet in model.snippetRows { app.upsertSnippet(snippet) }
        model.results = model.snippetRows.map {
            SearchResult(source: .keyword, target: TargetRef(kind: "snippet", identifier: $0.id),
                         title: $0.name, actions: [.open], score: 1)
        }
        try await checkPage("snippets", count: 2)
        let template = (0..<18).map { "{argument:Field \($0)}" }.joined()
        model.snippetForm = SnippetForm(name: "Arguments", arguments: SnippetRenderer.render(template: template).missingArguments,
                                       direct: false) { _ in }
        try await checkPage("arguments", count: 1, search: false)

        model.snippetForm = nil
        model.filter = .all
        model.terminal = TerminalSession(command: "example", output: text, exitCode: 0)
        try await capture("terminal-top")
        guard let output = scrollView(in: view) else { throw CocoaError(.coderValueNotFound) }
        output.contentView.scroll(to: NSPoint(x: 0, y: LauncherLayout.rowHeight))
        output.reflectScrolledClipView(output.contentView)
        try await capture("terminal-scrolled")
        try require(output.contentView.bounds.minY > 0, "terminal output must scroll under its command")
    }

    private static func checkScrolling(panel: LauncherPanel, content: NSView,
                                       model: LauncherModel, editor: NSTextView) async throws {
        guard let scroll = scrollView(in: content) else {
            throw NSError(domain: "LauncherWindowRegression", code: 3)
        }
        let listRect = scroll.convert(scroll.bounds, to: nil)
        let inputPoint = NSPoint(x: listRect.midX, y: content.convert(content.bounds, to: nil).maxY - LauncherLayout.inputHeight / 2)
        let rowPoint = NSPoint(x: listRect.midX, y: listRect.midY)
        let selection = model.selection
        let text = editor.string
        for units in [CGScrollEventUnit.line, .pixel] {
            for point in [rowPoint, inputPoint] {
                let before = scroll.contentView.bounds.origin.y
                let cg = CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 1,
                                 wheel1: units == .line ? -4 : -80, wheel2: 0, wheel3: 0)!
                let event = NSEvent(cgEvent: cg)!
                try require(panel.routeScrollWheel(event, at: point), "shell must route wheel events")
                try await Task.sleep(for: .milliseconds(200))
                let after = scroll.contentView.bounds.origin.y
                try require(after > before, "mouse/precise scrolling must move actual results")
                let reverse = CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 1,
                                      wheel1: units == .line ? 4 : 80, wheel2: 0, wheel3: 0)!
                panel.routeScrollWheel(NSEvent(cgEvent: reverse)!, at: point)
                try await Task.sleep(for: .milliseconds(200))
                try require(scroll.contentView.bounds.origin.y < after, "reverse scrolling must work")
            }
        }
        let event = NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .line,
                                           wheelCount: 1, wheel1: -4, wheel2: 0, wheel3: 0)!)!
        try require(!panel.routeScrollWheel(event, at: NSPoint(x: -1, y: -1)), "points outside the shell must not intercept scrolling")
        try require(model.selection == selection && editor.string == text && panel.firstResponder === editor,
                    "scrolling must preserve selection, text and input focus: selection \(model.selection)/\(selection), text \(editor.string == text), responder \(String(describing: panel.firstResponder)), key \(panel.isKeyWindow)")
        let target = model.results.lastIndex { $0.source == .file }!
        let steps = target - selection
        func pressArrow(_ keyCode: UInt16 = 125) async throws {
            let character = keyCode == 125 ? "\u{F701}" : "\u{F700}"
            let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: character, charactersIgnoringModifiers: character,
                isARepeat: false, keyCode: keyCode)!
            // Dispatch through NSApplication so currentEvent is this key, not
            // the wheel event left by the preceding scroll checks.
            NSApp.postEvent(down, atStart: false)
            try await Task.sleep(for: .milliseconds(20))
        }
        for _ in 0..<steps {
            try await pressArrow()
        }
        try await Task.sleep(for: .milliseconds(200))
        try require(model.selection == target, "keyboard navigation must remain available")
        try require(scroll.contentView.bounds.origin.y > 0, "keyboard must reveal an offscreen selection")
        for _ in 0..<(model.results.count + 3) {
            try await pressArrow()
        }
        try await Task.sleep(for: .milliseconds(200))
        try require(model.selection == model.results.count - 1, "repeated Down must stop at the last result")
        guard let document = scroll.documentView else {
            throw NSError(domain: "LauncherWindowRegression", code: 3)
        }
        let remaining = document.bounds.maxY - scroll.contentView.bounds.maxY
        try require(abs(remaining) <= 1,
                    "last selection must reveal the full document including bottom clearance, remaining=\(remaining)")
        let bottom = scroll.contentView.bounds.origin.y
        try await pressArrow()
        try await Task.sleep(for: .milliseconds(200))
        try require(scroll.contentView.bounds.origin.y == bottom, "Down at the last result must not scroll back to the top")
        try await pressArrow(126)
        try require(model.selection == model.results.count - 2, "Up must move away from the last result")
        try await Task.sleep(for: .milliseconds(200))
        let beforeLast = scroll.contentView.bounds.origin.y
        try await pressArrow()
        try await Task.sleep(for: .milliseconds(200))
        let lastReveal = scroll.contentView.bounds.origin.y - beforeLast
        try require(lastReveal >= -1 && lastReveal <= LauncherLayout.rowHeight + LauncherLayout.listBottomPadding + 1,
                    "returning to the final row must use minimal reveal, delta=\(lastReveal)")
        try require(abs(document.bounds.maxY - scroll.contentView.bounds.maxY) <= 1,
                    "returning to the final row must preserve bottom clearance")
        for _ in 0..<(model.results.count + 3) {
            try await pressArrow(126)
        }
        try await Task.sleep(for: .milliseconds(200))
        try require(model.selection == 0, "repeated Up must stop at the first result")
        let top = scroll.contentView.bounds.origin.y
        try await pressArrow(126)
        try await Task.sleep(for: .milliseconds(200))
        try require(scroll.contentView.bounds.origin.y == top, "Up at the first result must not scroll back to the bottom")
        try await pressArrow()
        try require(model.selection == 1 && panel.firstResponder === editor,
                    "Down must move away from the first result while preserving input focus")
        model.selection = selection
        try await Task.sleep(for: .milliseconds(200))
        print("wheel/precise forward/reverse over rows/input, focus and bounded keyboard navigation checks passed")
    }

    private static func runScrollBackground() {
        let args = CommandLine.arguments
        let report = URL(fileURLWithPath: args[2])
        let frame = NSRect(x: Double(args[3])!, y: Double(args[4])!,
                           width: Double(args[5])!, height: Double(args[6])!)
        NSApp.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: NSRect(origin: .zero, size: frame.size))
        let document = NSTextView(frame: NSRect(x: 0, y: 0, width: frame.width, height: 5000))
        document.string = String(repeating: "Synthetic background scroll target\n", count: 200)
        scroll.documentView = document
        window.contentView = scroll
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 200))
        scroll.reflectScrolledClipView(scroll.contentView)
        let timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated {
                try? String(describing: scroll.contentView.bounds.origin.y).write(to: report, atomically: true, encoding: .utf8)
            }
        }
        withExtendedLifetime((window, timer)) { NSApp.run() }
    }

    private static func checkSystemDelivery(controller: LauncherController, panel: LauncherPanel, content: NSView) async throws {
        try require(CGPreflightPostEventAccess(), "system scroll test requires existing event-post access")
        let report = FileManager.default.temporaryDirectory.appending(path: "Asky-scroll-\(UUID())")
        let background = Process()
        background.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        background.arguments = ["--scroll-background", report.path, String(describing: panel.frame.minX),
                                String(describing: panel.frame.minY), String(describing: panel.frame.width), String(describing: panel.frame.height)]
        background.terminationHandler = { _ in try? FileManager.default.removeItem(at: report) }
        try background.run()
        defer { background.terminate() }
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: report.path) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(200))
        controller.show()
        NSApp.activate(ignoringOtherApps: true)
        let foreground = scrollView(in: content)!
        foreground.contentView.scroll(to: NSPoint(x: 0, y: 200))
        foreground.reflectScrolledClipView(foreground.contentView)
        let oldPointer = CGEvent(source: nil)!.location
        defer { CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: oldPointer,
                        mouseButton: .left)?.post(tap: .cghidEventTap) }
        let rect = panel.convertToScreen(foreground.convert(foreground.bounds, to: nil))
        let points = [NSPoint(x: rect.midX, y: rect.midY),
                      NSPoint(x: rect.midX, y: rect.maxY + 32),
                      NSPoint(x: rect.minX + 3, y: rect.midY)]
        for units in [CGScrollEventUnit.line, .pixel] {
            for location in points {
                foreground.contentView.scroll(to: NSPoint(x: 0, y: 200))
                foreground.reflectScrolledClipView(foreground.contentView)
                let point = CGPoint(x: location.x, y: NSScreen.screens[0].frame.maxY - location.y)
                CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point,
                        mouseButton: .left)?.post(tap: .cghidEventTap)
                try await Task.sleep(for: .milliseconds(200))
                print("hit point=\(location) panelFrame=\(panel.frame) key=\(panel.isKeyWindow) active=\(NSApp.isActive)")
                let backBefore = try String(contentsOf: report, encoding: .utf8)
                let frontBefore = foreground.contentView.bounds.origin.y
                let event = CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 1,
                                    wheel1: units == .line ? -5 : -80, wheel2: 0, wheel3: 0)!
                event.location = point
                event.post(tap: .cghidEventTap)
                try await Task.sleep(for: .milliseconds(700))
                let backAfter = try String(contentsOf: report, encoding: .utf8)
                print("system delivery front=\(frontBefore)->\(foreground.contentView.bounds.origin.y) background=\(backBefore)->\(backAfter)")
                try require(foreground.contentView.bounds.origin.y != frontBefore, "system wheel must reach launcher")
                try require(backAfter == backBefore, "background app must not scroll under launcher")
            }
        }
    }

    private static func checkResultMotion() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-result-motion-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [
            WindowSearchProvider(source: .app, delay: .milliseconds(10), count: 8),
            WindowSearchProvider(source: .file, delay: .milliseconds(100), count: 4),
        ])
        let controller = LauncherController(model: model)
        controller.show()
        defer { controller.hide() }
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel,
              let content = panel.contentView, let field = searchField(in: content) else {
            throw NSError(domain: "LauncherWindowRegression", code: 2)
        }
        panel.onBlur = {}
        panel.makeFirstResponder(field)
        try await Task.sleep(for: .milliseconds(50))
        let editor = field.currentEditor()
        let inputTop = panel.convertToScreen(field.convert(field.bounds, to: nil)).maxY
        let windowTop = panel.frame.maxY
        // Measure from the first visible change so provider latency and refresh
        // rate do not dictate how many intermediate frames we expect to see.
        func checkTransition(from start: CGFloat, to target: CGFloat) async throws -> Duration {
            var firstChange: ContinuousClock.Instant?
            var elapsed: Duration?
            for _ in 0..<65 {
                try await Task.sleep(for: .milliseconds(8))
                let now = ContinuousClock.now
                let height = panel.frame.height
                if firstChange == nil && height != start { firstChange = now }
                if let firstChange, elapsed == nil, abs(height - target) <= 1 {
                    elapsed = firstChange.duration(to: now)
                }
                let top = panel.convertToScreen(field.convert(field.bounds, to: nil)).maxY
                try require(abs(top - inputTop) < 0.01 && abs(panel.frame.maxY - windowTop) < 0.01,
                            "result motion must preserve the input and window anchor")
            }
            guard let elapsed else {
                throw NSError(domain: "LauncherWindowRegression", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "Launcher never reached height \(target)"])
            }
            try require(elapsed <= .milliseconds(100) && abs(panel.frame.height - target) <= 1,
                        "result motion must settle quickly: target=\(target), elapsed=\(elapsed)")
            return elapsed
        }
        model.inputText = "s"
        let expansion = try await checkTransition(from: LauncherLayout.inputHeight, to: LauncherLayout.expandedHeight)
        model.selection = 0
        model.move(1)
        try require(model.selection == 1 && field.currentEditor() === editor,
                    "keyboard selection must stay immediate and preserve the editor: selection=\(model.selection), editor=\(field.currentEditor() === editor), count=\(model.results.count)")
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-l", String(panel.windowNumber),
                             "build/launcher-result-motion-\(NSApp.appearance!.name.rawValue).png"]
        try capture.run()
        capture.waitUntilExit()
        try require(capture.terminationStatus == 0, "result motion screenshot must succeed")
        model.inputText = ""
        let collapse = try await checkTransition(from: LauncherLayout.expandedHeight, to: LauncherLayout.inputHeight)
        try require(field.currentEditor() === editor, "clear must preserve the editor")
        model.inputText = "s"
        try await Task.sleep(for: .milliseconds(500))
        model.inputText = ""
        try await Task.sleep(for: .milliseconds(25))
        model.inputText = "sa"
        try await Task.sleep(for: .milliseconds(500))
        try require(abs(panel.frame.height - LauncherLayout.expandedHeight) <= 1,
                    "typing again must retain expanded height")
        model.inputText = ""
        try await Task.sleep(for: .milliseconds(500))
        model.inputText = "sa"
        try await Task.sleep(for: .milliseconds(25))
        model.inputText = ""
        try await Task.sleep(for: .milliseconds(400))
        try require(abs(panel.frame.height - LauncherLayout.inputHeight) <= 1, "clear must collapse even during expansion")
        model.inputText = "s"
        try await Task.sleep(for: .milliseconds(25))
        controller.hide()
        controller.show()
        panel.onBlur = {}
        try await Task.sleep(for: .milliseconds(400))
        try require(abs(panel.frame.height - LauncherLayout.inputHeight) <= 1, "reopen must not resume a stale reveal")
        print("result motion: expand=\(expansion), collapse=\(collapse), keyboard/clear/fixed-height/interruption/reopen passed")
    }

    private static func checkCommandTransition() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-command-transition-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [])
        let controller = LauncherController(model: model)
        NSApp.activate(ignoringOtherApps: true)
        controller.show()
        defer { controller.hide() }
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel else {
            throw NSError(domain: "LauncherWindowRegression", code: 2)
        }
        panel.onBlur = {}
        model.inputText = "sw"
        try await Task.sleep(for: .milliseconds(500))
        let commandHeight = panel.frame.height
        try require(model.results.first?.target.identifier == "windows", "sw must select the window command")
        model.submit(.executeSelection)
        try require(model.filter == .windows && model.isSearching && model.results.isEmpty,
                    "Return must enter the window search loading state")
        // Window enumeration starts after 100 ms; sample the real panel during
        // that empty interval to catch a collapse before results arrive.
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(8))
            try require(abs(panel.frame.height - commandHeight) <= 1,
                        "entering sw must retain list height while loading: before=\(commandHeight), now=\(panel.frame.height)")
        }
        try await Task.sleep(for: .milliseconds(500))
        model.reset()
        try await Task.sleep(for: .milliseconds(500))
        try require(abs(panel.frame.height - LauncherLayout.inputHeight) <= 1, "reset to empty root must collapse")
        print("PASS: sw retains expanded height; reset to empty root collapses")
    }

    private static func checkFixedExpanded() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-fixed-expanded-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [WindowSearchProvider(source: .app, delay: .milliseconds(100), count: 8)])
        let controller = LauncherController(model: model)
        NSApp.activate(ignoringOtherApps: true)
        controller.show()
        defer { controller.hide() }
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel,
              let content = panel.contentView, let field = searchField(in: content) else {
            throw NSError(domain: "LauncherWindowRegression", code: 2)
        }
        panel.onBlur = {}
        panel.makeFirstResponder(field)
        try await Task.sleep(for: .milliseconds(100))
        try require(panel.frame.height == LauncherLayout.inputHeight, "new presentation must start compact")
        model.inputText = "help me test"
        try await Task.sleep(for: .milliseconds(650))
        try require(model.results.count == 1 && panel.frame.height == LauncherLayout.expandedHeight,
                    "a single result must open the full expanded height: height=\(panel.frame.height), results=\(model.results.count), query=\(model.query)")
        let expanded = panel.frame.height
        let top = panel.frame.maxY
        let inputTop = panel.convertToScreen(field.convert(field.bounds, to: nil)).maxY
        let editor = field.currentEditor()
        for query in ["many", "help me test", "1+2", "sw"] {
            model.inputText = query
            for _ in 0..<35 {
                try await Task.sleep(for: .milliseconds(16))
                try require(panel.frame.height == expanded && panel.frame.maxY == top,
                            "result counts and cards must retain expanded geometry")
                try require(abs(panel.convertToScreen(field.convert(field.bounds, to: nil)).maxY - inputTop) < 0.01 &&
                            field.currentEditor() === editor, "content changes must preserve editor and input position")
            }
        }
        model.submit(.executeSelection)
        try require(model.filter == .windows, "Return must enter window mode")
        for _ in 0..<35 {
            try await Task.sleep(for: .milliseconds(16))
            try require(panel.frame.height == expanded, "sw loading and completion must keep expanded height")
        }
        model.inputText = ""
        try await Task.sleep(for: .milliseconds(400))
        try require(panel.frame.height == expanded, "empty query inside sw must stay expanded")
        model.leaveCommand()
        try await Task.sleep(for: .milliseconds(500))
        try require(panel.frame.height == LauncherLayout.inputHeight,
                    "leaving empty sw for empty root must collapse")
        model.inputText = "help me test"
        try await Task.sleep(for: .milliseconds(500))
        model.inputText = "   "
        try await Task.sleep(for: .milliseconds(500))
        try require(panel.frame.height == LauncherLayout.inputHeight && field.currentEditor() === editor,
                    "whitespace-only root must collapse and retain the editor")
        model.inputText = "help me test"
        try await Task.sleep(for: .milliseconds(400))
        let capture = Process()
        capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-l", String(panel.windowNumber),
                             "build/launcher-fixed-expanded-\(NSApp.appearance!.name.rawValue).png"]
        try capture.run(); capture.waitUntilExit()
        try require(capture.terminationStatus == 0, "fixed expanded screenshot must succeed")
        controller.hide()
        controller.show()
        panel.onBlur = {}
        try await Task.sleep(for: .milliseconds(400))
        try require(panel.frame.height == LauncherLayout.inputHeight, "hide and reopen must reset to compact")

        // Expanded window mode: open directly at expanded height with default list,
        // keep expanded on empty/cleared input, support keyboard navigation/Cmd+K/Return,
        // and switch seamlessly to live search results.
        controller.hide()
        app.preferences.launcherWindowMode = .expanded
        controller.show()
        panel.onBlur = {}
        panel.makeFirstResponder(field)
        try require(panel.frame.height == LauncherLayout.expandedHeight,
                    "expanded mode must open immediately at expandedHeight: height=\(panel.frame.height)")
        try require(!model.results.isEmpty, "expanded mode must populate default list on empty root")
        try require(model.results.contains { $0.target.kind == "search-command" },
                    "expanded mode default list must include enabled built-in commands")
        let defaultCount = model.results.count
        if defaultCount > 1 {
            model.move(1)
            try require(model.selection == 1, "down arrow must advance selection in default list")
            model.move(-1)
            try require(model.selection == 0, "up arrow must move selection back in default list")
        }
        if let actionableIndex = model.results.indices.first(where: { index in
            model.selection = index
            return model.secondaryActions.count > 1
        }) {
            model.selection = actionableIndex
            model.toggleActionsMenu()
            try require(model.isActionsMenuPresented, "Cmd+K must open more actions menu on default list")
            model.closeActionsMenu()
            try require(!model.isActionsMenuPresented, "closing actions menu must dismiss it")
            model.selection = 0
        }

        model.inputText = "Safari"
        try await Task.sleep(for: .milliseconds(450))
        try require(panel.frame.height == LauncherLayout.expandedHeight,
                    "typing in expanded mode must retain expanded height")
        try require(model.results.contains { $0.title.hasPrefix("Safari") },
                    "typing in expanded mode must switch to live search results")

        model.inputText = ""
        try await Task.sleep(for: .milliseconds(300))
        try require(panel.frame.height == LauncherLayout.expandedHeight,
                    "clearing input in expanded mode must keep window expanded")
        try require(!model.results.isEmpty && model.results.contains { $0.target.kind == "search-command" },
                    "clearing input in expanded mode must restore default list")

        model.inputText = "   "
        try await Task.sleep(for: .milliseconds(300))
        try require(panel.frame.height == LauncherLayout.expandedHeight && !model.results.isEmpty,
                    "whitespace-only input in expanded mode must stay expanded with default list")

        model.inputText = ""
        if let windowsIndex = model.results.firstIndex(where: { $0.target.kind == "search-command" && $0.target.identifier == "windows" }) {
            model.selection = windowsIndex
            model.submit(.executeSelection)
            try require(model.filter == .windows, "Return on default list search command must enter command mode")
            model.leaveCommand()
            try await Task.sleep(for: .milliseconds(300))
            try require(panel.frame.height == LauncherLayout.expandedHeight && !model.results.isEmpty,
                        "leaving command mode to empty root in expanded mode must stay expanded with default list")
        }

        controller.hide()
        try require(model.results.isEmpty, "hiding launcher in expanded mode must clear results")
        controller.show()
        panel.onBlur = {}
        try require(panel.frame.height == LauncherLayout.expandedHeight && !model.results.isEmpty,
                    "reopening in expanded mode must immediately restore expanded height and default list")
        print("PASS: fixed expanded height, single/many/calculation/sw, empty-root collapse, stable editor, compact reopen, expanded window mode")
    }

    private static func checkWindowMode() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-window-mode-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        try require(app.preferences.launcherWindowMode == .compact, "default window mode must be compact")

        let model = LauncherModel(app: app, chromeBookmarkAccessAllowed: false)
        let controller = LauncherController(model: model)
        controller.show()
        defer { controller.hide() }
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel,
              let content = panel.contentView, let field = searchField(in: content) else {
            throw NSError(domain: "LauncherWindowRegression", code: 2)
        }
        panel.onBlur = {}
        try require(panel.frame.height == LauncherLayout.inputHeight, "compact mode must open at search bar height")
        try require(model.results.isEmpty, "compact mode must not show default results on empty root")
        try require(panel.hasShadow, "launcher shell must preserve Spotlight system shadow")

        controller.hide()
        app.preferences.launcherWindowMode = .expanded
        controller.show()
        panel.onBlur = {}
        panel.makeFirstResponder(field)

        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let expectedExpandedHeight: CGFloat
        if let f = screen?.visibleFrame {
            expectedExpandedHeight = min(LauncherLayout.expandedHeight, floor(f.height * (1 - LauncherLayout.topInsetFraction) - LauncherLayout.bottomClearance))
        } else {
            expectedExpandedHeight = LauncherLayout.expandedHeight
        }
        try require(abs(panel.frame.height - expectedExpandedHeight) <= 1,
                    "expanded mode must open directly at availableShellHeight: actual=\(panel.frame.height) expected=\(expectedExpandedHeight)")
        for _ in 0..<40 where !model.results.contains(where: { $0.source == .app }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(model.results.contains { $0.source == .app },
                    "expanded mode default list must include recent/common apps")
        try require(model.results.contains { $0.target.kind == "search-command" },
                    "expanded mode default list must include enabled built-in commands")
        try require(model.results.first?.source == .app,
                    "expanded mode default list must rank apps ahead of built-in search commands")

        if model.results.count > 1 {
            model.move(1)
            try require(model.selection == 1, "down arrow must move selection in default list")
            model.move(-1)
            try require(model.selection == 0, "up arrow must move selection back in default list")
        }
        try require(!model.secondaryActions.isEmpty, "default app item must expose secondary actions for Cmd+K")
        model.toggleActionsMenu()
        try require(model.isActionsMenuPresented, "Cmd+K must open actions menu on default list")
        model.closeActionsMenu()
        try require(!model.isActionsMenuPresented, "closing actions menu must dismiss it")

        model.inputText = "Finder"
        for _ in 0..<30 where !model.results.contains(where: { $0.source == .app && $0.target.identifier.hasSuffix("Finder.app") }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(abs(panel.frame.height - expectedExpandedHeight) <= 1,
                    "typing in expanded mode must keep expanded height")
        try require(model.results.contains { $0.source == .app && $0.target.identifier.hasSuffix("Finder.app") },
                    "typing in expanded mode must switch to live search results")

        model.inputText = ""
        try await Task.sleep(for: .milliseconds(100))
        try require(abs(panel.frame.height - expectedExpandedHeight) <= 1,
                    "clearing input in expanded mode must keep expanded height")
        try require(!model.results.isEmpty && model.results.contains { $0.target.kind == "search-command" },
                    "clearing input in expanded mode must restore default list")

        model.inputText = "   "
        try await Task.sleep(for: .milliseconds(100))
        try require(abs(panel.frame.height - expectedExpandedHeight) <= 1 && !model.results.isEmpty,
                    "whitespace-only input in expanded mode must stay expanded with default list")

        model.inputText = ""
        if let windowsIndex = model.results.firstIndex(where: { $0.target.kind == "search-command" && $0.target.identifier == "windows" }) {
            model.selection = windowsIndex
            model.submit(.executeSelection)
            try require(model.filter == .windows, "Return on default list command must enter command mode")
            model.leaveCommand()
            try await Task.sleep(for: .milliseconds(100))
            try require(abs(panel.frame.height - expectedExpandedHeight) <= 1 && !model.results.isEmpty,
                        "leaving command mode in expanded mode must stay expanded with default list")
        }

        controller.hide()
        try require(model.results.isEmpty, "hiding in expanded mode must clear results")
        controller.show()
        panel.onBlur = {}
        try require(abs(panel.frame.height - expectedExpandedHeight) <= 1 && !model.results.isEmpty,
                    "reopening in expanded mode must immediately restore expanded height and default list")
        print("PASS: window-mode (compact default, expanded direct open, default list navigation/Cmd+K/Return, search/clear, hide/reopen)")
    }

    private static func checkShellLifecycle() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-shell-lifecycle-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [
            WindowSearchProvider(source: .app, delay: .milliseconds(20), count: 8),
            WindowSearchProvider(source: .file, delay: .milliseconds(100), count: 4)
        ])
        let controller = LauncherController(model: model)
        controller.show()
        defer { controller.hide() }
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel,
              let surface = panel.contentView, let field = searchField(in: surface) else {
            throw NSError(domain: "LauncherWindowRegression", code: 2)
        }
        panel.onBlur = {}
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        guard let retainedHost = descendants(surface).first(where: {
            String(describing: type(of: $0)).contains("NSHostingView<AnyView>")
        }) else { throw NSError(domain: "LauncherWindowRegression", code: 3) }
        func residentKB() throws -> Int {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(filePath: "/bin/ps")
            process.arguments = ["-o", "rss=", "-p", String(ProcessInfo.processInfo.processIdentifier)]
            process.standardOutput = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let value = Int(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            else { throw NSError(domain: "LauncherWindowRegression", code: 4) }
            return value
        }
        var memorySamples: [Int] = []
        let baselineWindowCount = NSApp.windows.count
        var releasedScrollViews = 0
        for iteration in 0..<100 {
            controller.show()
            try require(panel.contentView === surface && searchField(in: surface) === field,
                        "shell and search input identities must remain stable")
            try require(descendants(surface).contains { $0 === retainedHost }, "hosting identity must remain stable")
            try require(field.currentEditor() != nil, "reopen must synchronously restore input focus")
            try require(panel.frame.height == LauncherLayout.inputHeight && model.inputText.isEmpty,
                        "each session starts with compact, empty input")
            if iteration % 10 == 0 {
                model.inputText = "s"
                for _ in 0..<100 {
                    if !model.results.isEmpty && panel.frame.height > LauncherLayout.inputHeight { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
                try require(!model.results.isEmpty && panel.frame.height > LauncherLayout.inputHeight,
                            "fresh result content must mount and expand: iteration=\(iteration) results=\(model.results.count) height=\(panel.frame.height) query=\(model.inputText)")
                weak var scroll: NSView?
                scroll = descendants(surface).first { $0 is NSScrollView }
                try require(scroll != nil, "expanded results must own a scroll view")
                controller.hide()
                try await Task.sleep(for: .milliseconds(50))
                try require(scroll == nil, "hidden results must release their native scroll view")
                releasedScrollViews += 1
                memorySamples.append(try residentKB())
            } else {
                // Close while a provider and the resize callback may still be in flight.
                model.inputText = "s"
                controller.hide()
                try await Task.sleep(for: .milliseconds(3))
            }
            try require(!panel.isVisible && panel.contentView === surface && model.results.isEmpty,
                        "hidden shell must retain no results")
            try require(field.currentEditor() == nil, "hidden input must not retain active editing")
            try require(!descendants(surface).contains { $0 is NSScrollView }, "hidden result content must unmount")
            try require(panel.frame.height == LauncherLayout.inputHeight, "stale layouts must not expand hidden shell")
            try require((panel.childWindows ?? []).isEmpty, "hidden shell must remove child windows")
        }
        try await Task.sleep(for: .milliseconds(150))
        try require(model.results.isEmpty && !panel.isVisible, "late provider results cannot revive a closed session")
        try require(NSApp.windows.count <= baselineWindowCount + 2, "repeated show must not accumulate auxiliary windows")
        // Different screen sizes update the stable canvas, without replacing the field.
        for screen in NSScreen.screens {
            controller.show(on: screen)
            try require(panel.screen === screen && searchField(in: surface) === field,
                        "cross-screen show must reuse input and target the requested screen")
            controller.hide()
        }
        // Losing/reopening input must not commit an old IME composition into the next session.
        controller.show()
        if let editor = field.currentEditor() as? NSTextView {
            editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            try require(editor.hasMarkedText(), "test must establish marked text")
            controller.hide()
            controller.show()
            try require((field.currentEditor() as? NSTextView)?.hasMarkedText() == false && field.stringValue.isEmpty,
                        "new session must clear old IME composition")
        }
        controller.hide()
        // A separate controller exercises actual first construction again.
        let cold = LauncherController(model: LauncherModel(app: app, searchProviders: []))
        cold.show()
        guard let coldPanel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }),
              let coldSurface = coldPanel.contentView, let coldField = searchField(in: coldSurface) else {
            throw NSError(domain: "LauncherWindowRegression", code: 2)
        }
        try require(coldSurface !== surface && coldField !== field, "new controller must create a separate shell")
        cold.hide()
        print("shell lifecycle RSS KiB after each 10-session group: \(memorySamples)")
        print("shell lifecycle: 100 sessions, \(releasedScrollViews) released scroll views, stable shell/input, cancellation, screens and marked text passed")
    }

    private static func checkFirstPresentation() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-first-presentation-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [])
        let controller = LauncherController(model: model)
        defer { controller.hide() }
        var retainedSurface: NSView?
        var retainedField: NSTextField?
        for iteration in 0..<10 {
            controller.show()
            guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel,
                  let surface = panel.contentView, let field = searchField(in: surface) else {
                throw NSError(domain: "LauncherWindowRegression", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "first presentation must already contain the search field"])
            }
            panel.onBlur = {}
            if let retainedSurface, let retainedField {
                try require(surface === retainedSurface && field === retainedField,
                            "reopen must reuse the original glass and input field")
            } else {
                retainedSurface = surface
                retainedField = field
            }
            try require(field.currentEditor() != nil, "editor must be ready before show returns")
            try require(panel.animationBehavior == .none, "shell presentation must not use an AppKit window transition")
            try require(panel.frame.width == LauncherLayout.toolbarWidth && panel.frame.height == LauncherLayout.inputHeight,
                        "first presentation must already have final shell geometry")
            for view in [surface, surface.superview].compactMap({ $0 }) {
                try require(view.layer?.masksToBounds == true && view.layer?.cornerRadius == LauncherLayout.shellCornerRadius,
                            "content and frame must be clipped before first presentation")
            }
            try await Task.sleep(for: .milliseconds(80))
            try require(field.currentEditor() != nil, "search must acquire its editor after presentation")
            if iteration == 0 {
                let capture = Process()
                capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-l", String(panel.windowNumber),
                                     "build/launcher-first-presentation-\(NSApp.appearance!.name.rawValue).png"]
                try capture.run()
                capture.waitUntilExit()
                let imageURL = URL(filePath: capture.arguments!.last!)
                try require(capture.terminationStatus == 0 && FileManager.default.fileExists(atPath: imageURL.path),
                            "first presentation screenshot must actually exist")
            }
            controller.show()
            try require(panel.isVisible, "a repeated show request must keep the shell visible")
            controller.hide()
            try require(!panel.isVisible && panel.contentView === surface && model.results.isEmpty,
                        "hide must keep the shell while releasing result payloads")
            try require(field.currentEditor() == nil, "hidden input must end field editing")
        }
        print("first presentation: one cold shell, 9 reused shells, initial geometry/clipping and synchronous editor passed")
    }

    private static func checkWindow() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-window-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [
            WindowSearchProvider(source: .app, delay: .milliseconds(10), count: 8),
            WindowSearchProvider(source: .file, delay: .milliseconds(300), count: 4),
        ])
        let controller = LauncherController(model: model)
        model.inputText = "s"
        controller.show()
        defer { controller.hide() }
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel else {
            throw NSError(domain: "LauncherWindowRegression", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "launcher panel not available"])
        }
        // This standalone accessory process is not the user's foreground app.
        // A desktop focus change must not dismiss the geometry test halfway through.
        panel.onBlur = {}
        try await Task.sleep(for: .milliseconds(50))
        guard let content = panel.contentView, let field = searchField(in: content) else {
            throw NSError(domain: "LauncherWindowRegression", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "launcher field not available"])
        }
        panel.makeFirstResponder(field)
        guard let editor = field.currentEditor() as? NSTextView else {
            throw NSError(domain: "LauncherWindowRegression", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "launcher editor not available"])
        }
        let initialTop = panel.convertToScreen(field.convert(field.bounds, to: nil)).maxY
        var initialInputDrift: CGFloat = 0
        for _ in 0..<70 {
            try await Task.sleep(for: .milliseconds(5))
            let top = panel.convertToScreen(field.convert(field.bounds, to: nil)).maxY
            initialInputDrift = max(initialInputDrift, abs(top - initialTop))
        }
        print("initialDeliverySamples=70 inputDrift=\(initialInputDrift)")
        try require(initialInputDrift <= 1, "first asynchronous results must preserve input position")
        try require(model.results.contains { $0.source == .app }, "initial search must finish")
        let baseline = panel.frame
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let visibleFrame = screen?.visibleFrame {
            try require(abs(baseline.width - 750) <= 1, "expanded launcher must be 750 pt wide")
            let expectedTop = (visibleFrame.maxY - visibleFrame.height * LauncherLayout.topInsetFraction).rounded()
            try require(abs(baseline.maxY - expectedTop) <= 1, "launcher must open at the unified screen anchor")
            let availableHeight = floor(visibleFrame.height * (1 - LauncherLayout.topInsetFraction) - LauncherLayout.bottomClearance)
            let expectedHeight = min(LauncherLayout.expandedHeight, availableHeight)
            try require(abs(baseline.height - expectedHeight) <= 1,
                        "long results must use the expanded height budget within screen bounds")
        }
        print("launcherFrame=\(baseline)")
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-l", String(panel.windowNumber),
                             "build/launcher-sizing-\(NSApp.appearance!.name.rawValue).png"]
        try capture.run()
        capture.waitUntilExit()
        try require(capture.terminationStatus == 0, "launcher sizing screenshot must succeed")
        if !CommandLine.arguments.contains("--bottom-clearance") {
            try await checkSystemDelivery(controller: controller, panel: panel, content: content)
        }
        try await checkScrolling(panel: panel, content: content, model: model, editor: editor)
        if CommandLine.arguments.contains("--bottom-clearance") { return }
        let inputTop = panel.convertToScreen(field.convert(field.bounds, to: nil)).maxY
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        var minHeight = baseline.height
        var maxInputDrift: CGFloat = 0
        let initialAppCount = model.results.filter { $0.source == .app }.count
        var minAppCount = initialAppCount
        var snapshots = 0
        for character in "afari" {
            editor.insertText(String(character), replacementRange: editor.selectedRange())
            // AppKit may defer its delegate notification for programmatic insertText.
            (field.delegate as? LauncherSearchField.Coordinator)?.controlTextDidChange(
                Notification(name: NSControl.textDidChangeNotification, object: field))
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(5))
                minHeight = min(minHeight, panel.frame.height)
                let top = panel.convertToScreen(field.convert(field.bounds, to: nil)).maxY
                maxInputDrift = max(maxInputDrift, abs(top - inputTop))
                snapshots += 1
                minAppCount = min(minAppCount, model.results.filter { $0.source == .app }.count)
            }
        }
        for _ in 0..<80 {
            try await Task.sleep(for: .milliseconds(5))
            minHeight = min(minHeight, panel.frame.height)
            let top = panel.convertToScreen(field.convert(field.bounds, to: nil)).maxY
            maxInputDrift = max(maxInputDrift, abs(top - inputTop))
            snapshots += 1
        }
        print("samples=\(snapshots) baselineHeight=\(baseline.height) minHeight=\(minHeight) inputDrift=\(maxInputDrift) model=\(model.inputText) editor=\(editor.string)")
        try require(model.inputText == "safari" && editor.string == "safari", "native typing must preserve text")
        try require(abs(minHeight - baseline.height) <= 1, "results must not collapse while the replacement search is pending")
        try require(maxInputDrift <= 1, "input screen position must stay fixed during result delivery")
        try require(minAppCount == initialAppCount, "still-matching rows must remain visible between search batches")
        try require(field.currentEditor() === editor, "result delivery must preserve the editor")

        model.inputText = "empty"
        try await Task.sleep(for: .milliseconds(250))
        try require(model.isSearching, "slow source must still be pending")
        try require(abs(panel.frame.height - baseline.height) <= 1, "slow pending search must retain the result footprint")
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(5))
            let top = panel.convertToScreen(field.convert(field.bounds, to: nil)).maxY
            maxInputDrift = max(maxInputDrift, abs(top - inputTop))
        }
        try require(panel.frame.height == baseline.height, "settled smaller results must retain expanded height")
        try require(!model.results.contains { $0.source == .app || $0.source == .file }, "empty provider batches must remove old results")
        model.inputText = ""
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(5))
            let top = panel.convertToScreen(field.convert(field.bounds, to: nil)).maxY
            maxInputDrift = max(maxInputDrift, abs(top - inputTop))
        }
        try require(abs(panel.frame.height - LauncherLayout.inputHeight) <= 1, "clearing root input must collapse")
        print("settledChangeSamples=160 inputDrift=\(maxInputDrift)")
        try require(maxInputDrift <= 1, "shrinking/clearing results must preserve input position")

        model.inputText = "go "
        try await Task.sleep(for: .milliseconds(200))
        try require(model.commandInput != nil && editor.string.isEmpty, "keyword entry must consume its token")
        editor.insertText("safari", replacementRange: editor.selectedRange())
        (field.delegate as? LauncherSearchField.Coordinator)?.controlTextDidChange(
            Notification(name: NSControl.textDidChangeNotification, object: field))
        try await Task.sleep(for: .milliseconds(200))
        try require(model.commandInput?.text == "safari", "keyword query must remain editable")
    }

    private static func checkUnifiedClipboard() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-unified-clipboard-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let store = ClipboardStore(app.store)
        try store.insert(ClipboardItem(kind: .text, text: "WeChat reply", byteSize: 12, contentHash: "wechat", createdAt: Date()))
        try store.insert(ClipboardItem(kind: .text, text: "Design token #FF8800", byteSize: 20, contentHash: "design", createdAt: Date().addingTimeInterval(1)))

        let model = LauncherModel(app: app, searchProviders: [
            CompactProvider(source: .app, results: [
                SearchResult(source: .app, target: TargetRef(kind: "app", identifier: "/Applications/Safari.app"),
                             title: "设计规范", actions: [.open], score: 1)
            ])
        ])
        var enteredClipboardQueries: [String] = []
        model.onEnterClipboard = { query in enteredClipboardQueries.append(query) }

        // 1. Search command discovery ("cb", localized title, pinyin) and "cb <query>" prefix transition.
        model.inputText = "cb"
        try require(model.results.first?.target.kind == "search-command"
                    && model.results.first?.target.identifier == "clipboard",
                    "typing cb must match the built-in Clipboard History search command")
        model.submit(.executeSelection)
        try require(enteredClipboardQueries == [""] && model.isClipboardScope && model.hasScope && model.inputText.isEmpty,
                    "executing Clipboard History command must enter clipboard scope cleanly with empty query")
        try require(model.backspaceOnEmptyInput() && !model.isClipboardScope && !model.hasScope,
                    "empty backspace in clipboard scope must return to root search")

        model.inputText = "cb token"
        try require(enteredClipboardQueries == ["", "token"] && model.isClipboardScope && model.inputText == "token",
                    "typing cb prefix with space must hand off trailing query to Clipboard")
        model.leaveCommand()
        try require(!model.isClipboardScope && !model.hasScope, "leaveCommand must exit clipboard scope")

        // Customizing and disabling the Clipboard History launcher keyword in Settings.
        guard case .success(let savedKeyword) = app.commandCoordinator.saveLauncherKeyword("clip", for: "clipboard") else {
            throw NSError(domain: "LauncherWindowRegression", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "saving custom clipboard keyword must succeed"])
        }
        try require(savedKeyword == "clip" && app.commandKeyword("clipboard") == "clip",
                    "custom clipboard launcher keyword must persist")
        model.inputText = "clip hello"
        try require(enteredClipboardQueries == ["", "token", "hello"] && model.isClipboardScope && model.inputText == "hello",
                    "custom clipboard keyword prefix must enter Clipboard")
        model.leaveCommand()
        app.preferences.disabledSearchCommands.insert("clipboard")
        model.inputText = "clip blocked"
        try require(enteredClipboardQueries.count == 3 && model.inputText == "clip blocked",
                    "disabling Clipboard search command in Settings must stop prefix trigger")
        app.preferences.disabledSearchCommands.remove("clipboard")
        _ = app.commandCoordinator.resetLauncherKeyword(for: "clipboard")
        try require(app.commandKeyword("clipboard") == "cb", "resetting clipboard launcher keyword must restore cb")
        model.inputText = ""

        // 2. Offscreen unified shell state machine: Search <-> Clipboard in-place switching without opening windows.
        let clipboard = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        try require(presentation.maxShellHeight == 480, "Launcher should expand to 480 pt")
        let shortScreen = NSRect(x: 0, y: 0, width: 1024, height: 500)
        let limitedHeight = LauncherLayout.expandedHeight(forVisibleHeight: shortScreen.height)
        try require(limitedHeight == 411, "the expanded shell must leave space below the top anchor")
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 901)
        let expanded = NSRect(x: 345, y: 304, width: 750, height: 480)
        let moved = expanded.offsetBy(dx: -80, dy: -50)
        let short = NSRect(x: 137, y: 24, width: 750, height: limitedHeight)
        for (owner, bounds) in [(expanded, screen), (moved, screen), (short, shortScreen)] {
            try require(ContentPreviewWindow.quickPreviewFrame(over: owner, in: bounds) == owner,
                        "Quick Preview must match the expanded panel's position and size")
        }
        let opening = NSRect(x: 345, y: 584, width: 750, height: 200)
        try require(ContentPreviewWindow.quickPreviewFrame(over: opening, in: screen) == expanded,
                    "opening during expansion must keep the top edge and use the full height")
        let narrow = NSRect(x: -640, y: 30, width: 640, height: 800)
        let wideOwner = NSRect(x: -695, y: 246, width: 750, height: 480)
        try require(ContentPreviewWindow.quickPreviewFrame(over: wideOwner, in: narrow) ==
                    NSRect(x: -624, y: 246, width: 608, height: 480),
                    "Quick Preview must still fit a narrow secondary screen")

        var hostVisible = true
        var leftToSearchCount = 0
        var hiddenCount = 0
        let dummyHostWindow = NSPanel(contentRect: NSRect(x: 0, y: 0, width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight),
                                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        clipboard.attachHost(window: dummyHostWindow, callbacks: .init(
            isVisible: { hostVisible },
            isClipboardActive: { presentation.isClipboard },
            show: { _ in presentation.isClipboard = true },
            toggle: {
                if presentation.isClipboard {
                    hostVisible = false
                    hiddenCount += 1
                } else {
                    presentation.isClipboard = true
                }
            },
            hide: {
                hostVisible = false
                hiddenCount += 1
            },
            leaveToSearch: {
                presentation.isClipboard = false
                leftToSearchCount += 1
            },
            setKeepingOpenHidden: { _ in },
            updateDismissal: {},
            handleBlur: {}
        ))

        var observedHeights: [CGFloat] = []
        var observedChrome = LauncherChrome()
        let hostView = NSHostingView(rootView: LauncherView(
            model: model,
            presentation: presentation,
            clipboard: clipboard,
            onHeightChange: { _, h in observedHeights.append(h) },
            onChromeChange: { _, c in observedChrome = c }
        ))
        hostView.frame = NSRect(x: 0, y: 0, width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
        hostView.layoutSubtreeIfNeeded()

        // Type in Search, then switch in-place to Clipboard via hotkey (openedDirectly = true).
        model.inputText = "设计"
        try await Task.sleep(for: .milliseconds(100))
        presentation.hasExpanded = true
        hostView.layoutSubtreeIfNeeded()

        try require(observedHeights.last == LauncherLayout.expandedHeight, "Search must expand before switching")
        observedHeights.removeAll()
        clipboard.startHostedSession(pasteTarget: .unavailable, query: nil, scope: .all, openedDirectly: true)
        presentation.isClipboard = true
        hostView.layoutSubtreeIfNeeded()
        for _ in 0..<80 where clipboard.isLoading || !clipboard.hasLoadedOnce {
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(clipboard.items.count == 2 && clipboard.isVisible,
                    "hosted clipboard session must load items inside the unified launcher shell")
        try require(observedHeights.allSatisfy { $0 == LauncherLayout.expandedHeight },
                    "switching to Clipboard must not change the expanded height")

        // Direct Clipboard entry also fills the shell when Search itself is compact.
        presentation.hasExpanded = false
        presentation.maxShellHeight = limitedHeight
        hostView.layoutSubtreeIfNeeded()
        try require(observedHeights.last == limitedHeight, "Clipboard must honor the same small-screen limit")
        presentation.maxShellHeight = LauncherLayout.expandedHeight
        hostView.layoutSubtreeIfNeeded()
        try require(observedHeights.last == LauncherLayout.expandedHeight, "Clipboard must fill the expanded shell")
        presentation.hasExpanded = true

        let copied = StatusToast(message: "已复制", kind: .success)
        clipboard.status = copied
        hostView.layoutSubtreeIfNeeded()
        try require(observedChrome.toast == copied,
                    "hosted clipboard status must route through LauncherChrome toast")
        try require(WindowRoomHUD.shared.current == copied && WindowRoomHUD.shared.toastWindow.parent == nil,
                    "clipboard status must present via standalone screen-bottom HUD")
        WindowRoomHUD.shared.dismiss()

        // Filter clipboard, switch back to Search, then switch back to Clipboard: both states must survive.
        clipboard.query = "Design"
        for _ in 0..<80 where clipboard.isLoading {
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(clipboard.items.count == 1 && clipboard.items.first?.contentHash == "design",
                    "clipboard query must filter records")

        clipboard.suspendHostedSession()
        presentation.isClipboard = false
        hostView.layoutSubtreeIfNeeded()
        try require(model.inputText == "设计" && !clipboard.isVisible,
                    "returning to Search in-place must preserve the Search query")

        clipboard.resumeHostedSession(openedDirectly: true)
        presentation.isClipboard = true
        hostView.layoutSubtreeIfNeeded()
        try require(clipboard.query == "Design" && clipboard.items.count == 1,
                    "switching back to Clipboard in-place must preserve query and items")

        // Search-entered Clipboard (openedDirectly = false): sub-scope pops first, then root pops back to Search.
        clipboard.resumeHostedSession(query: "", scope: .all, openedDirectly: false)
        presentation.isClipboard = true
        clipboard.enterScope(.image)
        try require(clipboard.scope == .image, "must enter image sub-scope")
        clipboard.escape()
        try require(clipboard.scope == .all && presentation.isClipboard && leftToSearchCount == 0,
                    "Escape inside clipboard sub-scope must return to Clipboard root first")
        try require(clipboard.backspaceOnEmpty() && !presentation.isClipboard && leftToSearchCount == 1,
                    "empty backspace at root of search-entered Clipboard must return to Search")

        presentation.isClipboard = true
        clipboard.escape()
        try require(!presentation.isClipboard && leftToSearchCount == 2 && hiddenCount == 0,
                    "Escape at root of search-entered Clipboard must return to Search instead of hiding")

        // Direct hotkey Clipboard: Backspace and Escape both step out one level at a time back to Search.
        clipboard.resumeHostedSession(query: "", scope: .all, openedDirectly: true)
        presentation.isClipboard = true
        clipboard.enterScope(.image)
        try require(clipboard.backspaceOnEmpty() && clipboard.scope == .all && presentation.isClipboard && leftToSearchCount == 2,
                    "empty backspace in direct hotkey clipboard sub-scope must clear type filter first")
        try require(clipboard.backspaceOnEmpty() && !presentation.isClipboard && hostVisible
                    && leftToSearchCount == 3 && hiddenCount == 0 && model.inputText == "设计",
                    "empty backspace at root of direct hotkey clipboard must return to Search")
        clipboard.resumeHostedSession(query: "", scope: .all, openedDirectly: true)
        presentation.isClipboard = true
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: 0, context: nil, characters: "\u{1b}",
                                      charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        clipboard.query = "Design"
        clipboard.isActionsMenuPresented = true
        try require(clipboard.handleActionKey(escape) && !clipboard.isActionsMenuPresented && presentation.isClipboard,
                    "Escape must dismiss only the clipboard actions menu")
        try require(clipboard.handleActionKey(escape) && clipboard.query.isEmpty && presentation.isClipboard
                    && leftToSearchCount == 3 && hiddenCount == 0,
                    "Escape must clear a hosted Clipboard query before returning to Search")
        try require(clipboard.handleActionKey(escape) && !presentation.isClipboard && hostVisible
                    && leftToSearchCount == 4 && hiddenCount == 0 && model.inputText == "设计",
                    "Escape from direct Clipboard must restore Search without hiding or replacing its query")

        clipboard.endHostedSession()
        try require(clipboard.items.isEmpty && clipboard.query.isEmpty && clipboard.scope == .all,
                    "ending hosted session must clear clipboard items and query")

        // Copy actions must dismiss immediately and keep the screen-bottom green HUD alive,
        // while direct open / Finder actions must dismiss silently without any HUD toast.
        var hideCallCount = 0
        let actionModel = LauncherModel(
            app: app,
            searchProviders: [],
            resultCopier: { _ in true },
            urlOpener: { _ in true }
        )
        actionModel.onHide = { hideCallCount += 1 }
        WindowRoomHUD.shared.dismiss()
        let calcResult = SearchResult(
            source: .calculator,
            target: TargetRef(kind: "calculator", identifier: "42"),
            title: "42",
            actions: [.copy("42")],
            score: 100
        )
        actionModel.copyLauncherResult("42", for: calcResult)
        try require(hideCallCount == 1 && WindowRoomHUD.shared.current?.kind == .success,
                    "copying a calculation must dismiss immediately and show a green HUD toast")

        WindowRoomHUD.shared.dismiss()
        let urlResult = SearchResult(
            source: .link,
            target: TargetRef(kind: "url", identifier: "https://example.com"),
            title: "Example",
            actions: [.openURL(URL(string: "https://example.com")!)],
            score: 100
        )
        // Without Chrome access, only a URL explicitly entered in the link scope may execute.
        actionModel.query = "link https://example.com"
        try require(actionModel.isLinkScope && actionModel.isPermitted(urlResult), "typed URL must be actionable")
        actionModel.execute(urlResult, action: .openURL(URL(string: "https://example.com")!))
        try require(hideCallCount == 2 && WindowRoomHUD.shared.current == nil,
                    "opening a URL must dismiss silently without showing a HUD toast")
        WindowRoomHUD.shared.dismiss()

        // Route Escape through an unshown launcher panel, without activating the test application.
        let existingWindows = Set(NSApp.windows)
        let controller = LauncherController(model: model)
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && !existingWindows.contains($0) }) as? LauncherPanel else {
            throw NSError(domain: "LauncherWindowRegression", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "Missing offscreen launcher panel"])
        }
        model.menuAccessibilityChecker = { false }
        model.enterMenuSearch(directly: true)
        try require(model.isDirectFilterSession, "Menu Search must start in a direct session")
        panel.sendEvent(escape)
        try require(!model.hasScope && !model.isDirectFilterSession, "Escape must leave direct Menu Search")
        model.enterWindowSearch()
        try require(model.isWindowSearch, "Window Search must start in its own scope")
        panel.sendEvent(escape)
        try require(!model.hasScope, "Escape must leave Window Search")
        try require(app.keychain.isIsolated && Keychain.systemOperationCount == 0, "Navigation must use isolated credentials")
        try require(!controller.isVisible, "Offscreen navigation must not present the panel")
    }

    private static func checkPopToRoot() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-pop-to-root-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        try require(app.preferences.launcherPopToRootBehavior == .fiveMinutes, "default pop-to-root must be 5 minutes")
        let legacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
        try require(legacy.launcherPopToRootBehavior == .fiveMinutes, "legacy decode must default pop-to-root to 5 minutes")
        try require(SettingsSearchIndex.search("自动返回首页", app: app).contains { $0.id == "general-pop-to-root" },
                    "Settings search index must expose general-pop-to-root")

        var clock = Date(timeIntervalSince1970: 1_760_000_000)
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        let controller = LauncherController(model: model)
        controller.nowProvider = { clock }
        defer { controller.hide() }

        // 1. Passive hide retains search query within timeout and resets once timeout passes.
        controller.show()
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel else {
            throw NSError(domain: "LauncherWindowRegression", code: 10)
        }
        panel.onBlur = {}
        model.inputText = "calendar"
        controller.hide(preservingState: true)
        try require(!controller.isVisible && model.inputText == "calendar", "passive hide must preserve search query")

        clock = clock.addingTimeInterval(4 * 60)
        controller.show()
        panel.onBlur = {}
        try require(model.inputText == "calendar", "reopening before timeout must restore query")

        controller.hide(preservingState: true)
        clock = clock.addingTimeInterval(5 * 60 + 1)
        controller.show()
        panel.onBlur = {}
        try require(model.inputText.isEmpty, "reopening after timeout must pop to root")

        // 2. Passive hide retains a prefilled reminder calendar draft and its in-progress edits;
        // explicit hide / Escape resets immediately.
        let draft = MessageCalendarDraft(title: "评审会", start: Date().addingTimeInterval(3600))
        let choices = [MessageCalendarChoice(id: "work", name: "工作", account: "iCloud", isDefault: true)]
        let form = LauncherCalendar(
            draft: draft,
            calendars: choices,
            source: "带上原型",
            submission: .init(sourceID: "draft-1", submit: { _ in .init(requestID: "draft-1", status: .completed) }, onComplete: { _ in })
        )
        model.activeForm = .calendar(form)
        form.title = "修改后的评审会"
        controller.hide(preservingState: true)
        guard case .calendar(let retained) = model.activeForm, retained === form, retained.title == "修改后的评审会" else {
            throw NSError(domain: "LauncherWindowRegression", code: 11,
                          userInfo: [NSLocalizedDescriptionKey: "passive hide must preserve calendar draft and edits"])
        }
        controller.show()
        panel.onBlur = {}
        guard case .calendar(let resumed) = model.activeForm, resumed === form, panel.editingForm else {
            throw NSError(domain: "LauncherWindowRegression", code: 12,
                          userInfo: [NSLocalizedDescriptionKey: "reopen must resume calendar draft in editing mode"])
        }

        // Explicit hide (Cancel / Escape / Submit) resets immediately.
        controller.hide()
        try require(model.activeForm == nil, "explicit hide must reset form immediately")

        // 3. Immediately mode resets even on passive hide; Never mode retains past long elapsed time.
        app.preferences.launcherPopToRootBehavior = .immediately
        controller.show()
        panel.onBlur = {}
        model.inputText = "immediate"
        controller.hide(preservingState: true)
        try require(model.inputText.isEmpty, "immediately mode must reset on passive hide")

        app.preferences.launcherPopToRootBehavior = .never
        controller.show()
        panel.onBlur = {}
        model.inputText = "forever"
        controller.hide(preservingState: true)
        clock = clock.addingTimeInterval(24 * 3600)
        controller.show()
        panel.onBlur = {}
        try require(model.inputText == "forever", "never mode must keep state indefinitely")
        controller.hide()
        print("PASS: Launcher pop-to-root retention, timeout expiry, calendar draft preservation, immediately/never modes")
    }
}

extension LauncherWindowRegression {
    private static func checkMaximizeMargins(_ preferences: SettingsPreferences) throws {
        let options = preferences.windowTilingOptions
        let primary = WindowTilingEngine.Screen(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                               visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 820))
        let secondary = WindowTilingEngine.Screen(id: 2, frame: CGRect(x: -1920, y: -180, width: 1920, height: 1080),
                                                 visibleFrame: CGRect(x: -1920, y: -155, width: 1920, height: 1055))
        var frame = secondary.visibleFrame.insetBy(dx: 200, dy: 100)
        for command in [WindowTilingCommandID.nextDisplay, .previousDisplay, .maximize] {
            guard let placement = WindowTilingEngine.placement(for: .init(
                command: command, windowFrame: frame, screens: [primary, secondary],
                gap: CGFloat(options.gap), screenGap: CGFloat(options.screenGap), cycle: options.cycle,
                wrapsDisplays: options.wrapsDisplays, keepsProportions: options.keepsProportions
            )) else { throw CocoaError(.coderValueNotFound) }
            try require(placement.screenID == (command == .nextDisplay ? primary.id : secondary.id),
                        "Display round trip selected the wrong screen")
            frame = placement.frame
        }
        try require(frame == secondary.visibleFrame, "Maximize must ignore window and screen margins")
    }

    private static func checkIntegerScrubbing() throws {
        try require(!DSIntegerScrub.accepts(prefix: false, option: false), "plain click must reach the editor")
        try require(DSIntegerScrub.accepts(prefix: true, option: false) &&
                    DSIntegerScrub.accepts(prefix: false, option: true), "prefix and Option must start drags")
        var width = DSIntegerScrub(anchor: 0, value: 50, limits: 8...100)
        for x in [0.25, 0.5, 1.75, 1.5, 2.49] {
            try require(width.move(to: x) == nil, "fractional jitter changed a percentage")
        }
        try require(width.move(to: 2.5) == 51 && width.move(to: 0) == 50 && width.move(to: -2.5) == 49,
                    "each 2.5 points must step by one in either direction")
        try require(width.move(to: -500) == 8 && width.move(to: -497.5) == 9 &&
                    width.move(to: 500) == 100, "size bounds and reversal")
        var origin = DSIntegerScrub(anchor: 10, value: 90, limits: 0...92)
        try require(origin.move(to: 22) == 92 && origin.move(to: -300) == 0, "origin bounds")
    }

    private static func checkWindowLayouts() async throws {
        try checkIntegerScrubbing()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        try require(app.keychain.isIsolated && NSApp.activationPolicy() == .prohibited &&
                    !NSApp.isActive && Keychain.systemOperationCount == 0, "Offscreen isolation")
        let activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                object: NSApp, queue: .main) { _ in
            preconditionFailure("Window regression activated the test host")
        }
        DSDialogActionView.isProbing = true
        defer {
            NotificationCenter.default.removeObserver(activation)
            DSDialogActionView.isProbing = false
        }
        app.preferences.windowManagementEnabled = true
        let model = LauncherModel(app: app, searchProviders: [])
        let window = SearchResult(source: .app, target: TargetRef(kind: "application-window", identifier: "test"),
                                  title: "Editor", actions: [.open], score: 1)
        let domain = WindowManagementLauncherDomain()
        let menu = domain.secondaryActions(for: window, in: model) ?? []
        let tiles = menu.compactMap { action -> WindowTilingCommandID? in
            if case .tileWindow(let id) = action.kind { return id }
            return nil
        }
        try require(tiles == WindowTilingCatalog.menu && tiles.contains(.almostMaximize)
                    && tiles.contains(.centerThird) && tiles.contains(.lastTwoThirds), "Window More actions")
        for query in ["六分屏", "liufenping", "sixths", "fourths", "四等列", "top left sixth"] {
            let matches = model.matchWindowCommandsAndRooms(for: query, pinyinQuery: PinyinMatcher.normalizeQuery(query))
            try require(!matches.isEmpty, "Missing tiling query " + query)
        }
        try checkMaximizeMargins(app.preferences)
        let withMargin = try JSONDecoder().decode(SettingsPreferences.self, from: Data(#"{"windowScreenGap":4}"#.utf8))
        try checkMaximizeMargins(withMargin)
        let legacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data(#"{"windowGap":12}"#.utf8))
        try require(legacy.windowScreenGap == 12, "preserve legacy margins")
        try checkMaximizeMargins(legacy)
        app.preferences.windowGap = 8
        app.preferences.windowScreenGap = 18
        let restored = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(app.preferences))
        try require(restored.windowGap == 8 && restored.windowScreenGap == 18, "independent margins must persist")
        try checkMaximizeMargins(restored)

        let room = WindowRoom(name: "Design", items: [
            WindowRoomItem(bundleIdentifier: "com.apple.Safari", applicationName: "Safari", placement: .preset(.leftHalf)),
            WindowRoomItem(bundleIdentifier: "com.apple.TextEdit", applicationName: "TextEdit", placement: .preset(.rightHalf))
        ], keyword: "desk")
        let displays = [1, 2].map { id in
            let frame = CGRect(x: (id - 1) * 1440, y: 0, width: 1440, height: 900)
            return WindowRoomScreen(id: id, frame: frame, visibleFrame: frame, isPrimary: id == 1, localizedName: "Display \(id)")
        }
        let multi = WindowRoomCaptureForm(app: app, initial: room)
        multi.browse(displays[1], in: displays)
        try require(multi.selectedID == nil && multi.room == room, "browsing an empty display moved a window")
        let safari = WindowRoomApplicationPick(bundleIdentifier: "com.apple.Safari", name: "Safari", path: "/Applications/Safari.app")
        multi.insertionRows(apps: [safari]).last?.insert?()
        let added = multi.selectedID
        try require(added != nil && added != room.items.first?.id &&
                    WindowRoomEngine.resolveScreen(for: multi.previewDisplay, in: displays)?.screen.id == 2,
                    "new application did not use the browsed display")
        multi.browse(displays[0], in: displays)
        try require(multi.selectedID == room.items.first?.id, "primary display selection")
        multi.browse(displays[1], in: displays)
        try require(multi.selectedID == added, "same app on second display")
        guard let added else { throw CocoaError(.coderValueNotFound) }
        multi.remove(added, in: displays)
        try require(multi.room == room && multi.selectedID == room.items.first?.id, "selection after removal")
        var hidden = WindowRoom(name: "Hidden", items: room.items)
        hidden.isEnabled = false
        app.preferences.windowRooms = [room, hidden]
        try checkRoomIconSurface()
        let manual = WindowRoomCaptureForm(app: app, captureOnOpen: false)
        try await renderWindowScene(WindowRoomEditorDialog(app: app, form: manual, onSave: { _ in }, close: {}),
                                    size: CGSize(width: 800, height: 580), name: "settings-empty")
        try require(!manual.canSave && manual.room.items.isEmpty, "manual creation starts empty")
        let captured = WindowRoomCaptureForm(app: app, direct: false) {
            [false, true].map { full in
                WindowRoomCapturedWindow(id: String(full), bundleIdentifier: "com.apple.Safari", applicationName: "Safari",
                    applicationPath: "", windowTitle: "Docs", frame: .zero, display: .primary, displayName: "Screen",
                    normalizedRect: .leftHalf, isFullScreen: full, appRank: 0)
            }
        }
        await captured.start()
        await captured.start()
        try require(captured.canSave && captured.room.items.count == 1, "capture once, exclude full-screen windows")
        // A fresh profile may have no assigned key to exercise the hover-clear control.
        GlobalHotKeySlot.windowSearch.write(GlobalHotKeySlot.windowSearch.defaultShortcut, into: &app.preferences)
        app.preferences.windowCommandHotKeys = [:]
        app.preferences.windowRooms = []
        try await renderWindowScene(WindowManagementSettingsView(app: app), size: CGSize(width: 568, height: 1460),
                                    name: "window-empty")
        app.preferences.windowRooms = [room, hidden]
        try await renderWindowScene(WindowManagementSettingsView(app: app), size: CGSize(width: 568, height: 1460),
                                    name: "window-settings", settings: app)
        let sample = VStack(spacing: DSSpacing.sectionGap) {
            WindowRoomsSection(app: app)
            DSSectionCard { WindowCommandRows(app: app, commands: Array(WindowTilingCatalog.all.prefix(2))) }
        }
        try await renderWindowScene(sample, size: CGSize(width: 520, height: 370), name: "room-rows")
        try checkRoomDuplication(app, room: room)
        model.setFilter(.windowManagement, query: "")
        try require(model.usesSplitResultLayout && model.selectedSplitResult?.target.identifier == room.id.uuidString,
                    "window management opens in split view with the first enabled room")
        try require(!model.results.contains { $0.target.identifier == hidden.id.uuidString }, "disabled room leaked")
        guard let source = model.results.first else { throw CocoaError(.coderValueNotFound) }
        var copied: URL?
        model.onCopyCommandLink = { copied = $0 }
        let copy = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift, .command], timestamp: 0,
                                   windowNumber: 0, context: nil, characters: "C", charactersIgnoringModifiers: "C",
                                   isARepeat: false, keyCode: UInt16(kVK_ANSI_C))!
        for (index, row) in model.results.enumerated() {
            model.selection = index
            copied = nil
            try require(model.handleActionKey(copy) && copied != nil && copied == model.commandLinkURL(for: row),
                        "missing Shift-Command-C for " + row.title)
            if let url = copied, case .success(.command(let link)) = AskyURLRoute.parse(url) {
                try require(link.requiresConsent, "window actions require consent")
            } else { throw CocoaError(.coderInvalidValue) }
        }
        model.selection = 0
        model.setFilter(.windowManagement, query: "TextEdit")
        try require(model.selectedSplitResult?.target.identifier == room.id.uuidString, "find a scene by app name")
        model.setFilter(.windowManagement, query: "desk")
        guard let edit = model.secondaryActions.first(where: { $0.kind == .editWindowRoom(room.id) }) else {
            throw CocoaError(.coderValueNotFound)
        }
        model.performLauncherAction(edit)
        guard case .capture(let draft) = model.activeForm else { throw CocoaError(.coderValueNotFound) }
        draft.room.name = "Working"
        draft.usesGap = false
        try require(!draft.room.items.contains(where: \.usesPreferredGap), "scene gap switch")
        try await renderWindowScene(WindowRoomCaptureView(model: model, form: draft), size: CGSize(width: 750, height: 480),
                                    name: "launcher-editor")
        model.closeForm()
        try require(app.preferences.windowRooms.first == room, "cancel must discard the draft")
        model.performLauncherAction(edit)
        guard case .capture(let saved) = model.activeForm else { throw CocoaError(.coderValueNotFound) }
        saved.room.name = "  Focus  "
        saved.room.hideOtherWindows = true
        let submit = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                     windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                     isARepeat: false, keyCode: UInt16(kVK_Return))!
        try require(model.activeForm?.handle(submit, model: model) == true && model.activeForm == nil, "submit edit")
        guard let updated = app.preferences.enabledWindowRoom(id: room.id) else { throw CocoaError(.coderValueNotFound) }
        try require(updated.name == "Focus" && updated.keyword == "desk" && updated.hideOtherWindows &&
                    app.preferences.windowRooms.count == 2, "save in place and retain alias")
        WindowRoomHUD.shared.dismiss()
        let editorPath = "/System/Applications/TextEdit.app"
        app.launcherApps = AppsProvider(roots: [], extraApps: [URL(filePath: editorPath)])
        let settingsDraft = WindowRoomCaptureForm(app: app, initial: updated) {
            [false, true].map { full in
                WindowRoomCapturedWindow(id: String(full), bundleIdentifier: "com.apple.Safari", applicationName: "Safari",
                    applicationPath: "", windowTitle: "Atlas Notes", frame: .zero, display: .primary, displayName: "Screen",
                    normalizedRect: .leftHalf, isFullScreen: full, appRank: 0)
            }
        }
        try await renderWindowScene(WindowRoomEditorDialog(app: app, form: settingsDraft, onSave: {
            app.preferences.upsertWindowRoom($0)
        }, close: { preconditionFailure("Menu Escape closed the room dialog") }),
            size: CGSize(width: 800, height: 720), name: "settings-editor", draft: settingsDraft)
        let reopened = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(app.preferences))
        try require(reopened.windowRoom(id: room.id)?.items.map(\.placement) == [.preset(.topLeftQuarter), .preset(.rightHalf)],
                    "settings submit must persist only the changed tile, got \(String(describing: reopened.windowRoom(id: room.id)?.items.map(\.placement)))")
        let retiring = settingsDraft.binding(for: settingsDraft.room.items[0])
        settingsDraft.room.items.removeFirst()
        retiring.wrappedValue.placement = .preset(.maximize)
        try require(settingsDraft.room.items == [updated.items[1]], "retired editor overwrote another window")
        model.setFilter(.windowManagement, query: "")
        try await renderWindowScene(LauncherResultListView(model: model, maxHeight: 416),
                                    size: CGSize(width: 750, height: 416), name: "window-browser")
        var restoredID: UUID?
        model.onHide = {}
        app.onRestoreWindowRoom = { restoredID = $0.id }
        model.executeWindowRoom(source)
        try require(restoredID == room.id, "route restore through the host")
        restoredID = nil
        app.preferences.windowRooms[0].isEnabled = false
        model.executeWindowRoom(source)
        model.performLauncherAction(edit)
        try require(restoredID == nil && model.activeForm == nil && model.commandLinkURL(for: source) == nil,
                    "stale result must not restore, edit or copy a disabled room")
        print("PASS window rooms: margins, search, edit, cancel, save, deep links and restore gating, isActive=false")
        app.preferences.windowManagementEnabled = false
        let disabled = domain.secondaryActions(for: window, in: model) ?? []
        try require(!disabled.contains { if case .tileWindow = $0.kind { return true }; return false }, "Disabled window actions")
    }

    private static func checkRoomIconSurface() throws {
        let previous = SurfaceCompatibility.state.liquidGlassEnabled
        defer { SurfaceCompatibility.state.liquidGlassEnabled = previous }
        let symbols = WindowRoomIconCatalog.curatedSymbols
        // Every offered icon needs a MingCute glyph, a unique readable name and search keywords.
        try require(symbols.allSatisfy(MingCute.hasSymbol), "room icons must resolve to MingCute glyphs")
        try require(Set(symbols.map(DSIconCatalog.name(for:))).count == symbols.count, "room icon names must be unique")
        try require(symbols.allSatisfy { !DSIconCatalog.keywords(for: $0).isEmpty }, "room icons need search keywords")

        let model = SettingsChoiceOverlayModel(
            options: symbols.enumerated().map { index, symbol in
                SettingsChoiceOption(id: index, title: DSIconCatalog.name(for: symbol),
                                     image: DSIconCatalog.image(for: symbol),
                                     searchKeywords: DSIconCatalog.keywords(for: symbol))
            },
            selectedIndex: 0,
            triggerRect: CGRect(x: 0, y: 0, width: 32, height: 32),
            containerSize: CGSize(width: 640, height: 480),
            topInset: 0,
            searchable: true,
            onSelect: { _ in }, onRequestClose: {}
        )
        // The pinned search field filters by Chinese alias, English name and keyword.
        model.searchQuery = "终端"
        try require(model.filteredOptions.map(\.title) == [DSIconCatalog.name(for: "terminal")], "icon search by Chinese alias")
        model.searchQuery = "paint"
        try require(model.filteredOptions.map(\.title) == [DSIconCatalog.name(for: "paintbrush")], "icon search by English name")
        model.searchQuery = "video movie"
        try require(model.filteredOptions.map(\.title) == [DSIconCatalog.name(for: "video")], "icon search by keyword")
        model.searchQuery = ""
        try require(model.filteredOptions.count == symbols.count, "clearing the query restores every icon")

        let controller = FormPickerOverlayController()
        for glass in [false, true] {
            SurfaceCompatibility.state.liquidGlassEnabled = glass
            let (surface, host) = controller.pickerSurface(scheme: NSApp.appearance?.name == .darkAqua ? .dark : .light,
                glassOverride: nil, preferredSize: CGSize(width: 0, height: 82), radius: DSRadius.popover,
                content: SettingsChoiceMenuContent(model: model))
            try require(host.frame.size.height > 0 && surface.window == nil, "anchored icon menu size")
            if #available(macOS 26, *), WindowSurface.usesNativeGlass(for: .control) {
                try require((surface as? NSGlassEffectView)?.cornerRadius == DSRadius.popover, "icon menu glass radius")
            } else {
                try require((surface as? LegacySurfaceContainerView)?.effectView.blendingMode == .behindWindow,
                            "icon menu must keep a background without glass")
            }
        }
    }

    private static func checkRoomDuplication(_ app: AppModel, room: WindowRoom) throws {
        let original = app.preferences.windowRooms
        defer {
            app.preferences.windowRooms = original
            app.settingsRouter.triggerHighlight(nil)
        }
        let row = WindowRoomSettingsRow(app: app, room: room, enabled: true,
            shortcutWidth: app.preferences.windowCommandColumnWidth, onRestore: {}, onEdit: {}, onDelete: {})
        app.preferences.windowRooms[0].hotKey = .init(code: 18, modifiers: 256, label: "⌘ 1")
        guard case let .action(_, _, _, _, false, duplicate) = row.menuItems[2] else {
            throw CocoaError(.coderValueNotFound)
        }
        duplicate()
        duplicate()
        let rooms = app.preferences.windowRooms
        try require(rooms.count == 4 && Set(rooms.map(\.name)).count == 4 && Set(rooms.map(\.id)).count == 4,
                    "duplicates need distinct names and IDs")
        var itemIDs = Set(room.items.map(\.id))
        for copy in rooms.suffix(2) {
            try require(copy.keyword == nil && copy.hotKey == nil && itemIDs.isDisjoint(with: copy.items.map(\.id)),
                        "duplicates must not share bindings or item IDs")
            itemIDs.formUnion(copy.items.map(\.id))
            try require(copy.items.map(\.placement) == room.items.map(\.placement), "duplicate lost window geometry")
        }
        try require(rooms[0].hotKey != nil && rooms[0].keyword == room.keyword, "duplicate mutated original")
    }

    private static func renderWindowScene(_ view: some View, size: CGSize, name: String,
                                          settings: AppModel? = nil, draft: WindowRoomCaptureForm? = nil) async throws {
        let probe = DSActionProbe()
        func tree(_ node: NSView) -> [NSView] { [node] + node.subviews.flatMap { tree($0) } }
        // A deferred LauncherPanel has no window number for synthetic dialog key events.
        let panel: NSWindow = name.hasPrefix("settings-")
            ? SettingsEditingWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
            : LauncherPanel()
        panel.setContentSize(size)
        let dark = NSApp.appearance?.name == .darkAqua
        var measurements: [String: [CGRect]] = [:]
        DSSettingsMeasurement.record = { measurements[$0, default: []].append($1) }
        defer { DSSettingsMeasurement.record = nil }
        let host = NSHostingView(rootView: view.environment(\.dsActionProbe, probe).frame(width: size.width, height: size.height)
            .background(DSColor.Background.canvas).environment(\.colorScheme, dark ? .dark : .light))
        host.sizingOptions = []
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        try require(!panel.isVisible && !NSApp.isActive && Keychain.systemOperationCount == 0, "offscreen scene isolation")
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.fileWriteUnknown) }
        host.cacheDisplay(in: host.bounds, to: image)
        try require(host.bounds.size == size && image.pixelsWide >= Int(size.width), "scene host size")
        let choices = tree(host).compactMap { $0 as? SettingsChoiceAnchorView }
        if name == "window-empty" || name == "window-settings" {
            let count = name == "window-empty" ? 0 : 2
            guard let first = probe.frames[L10n.text("新建窗口场景")],
                  let second = probe.frames[L10n.text("从当前窗口创建", table: .windowManagement)] else {
                throw CocoaError(.coderValueNotFound)
            }
            let cards = measurements["card"] ?? []
            try require(first.height == 46 && second.height == 46 && second.minY == first.maxY &&
                        cards.contains { $0.minY == first.minY && $0.height == CGFloat(2 + count) * 46 },
                        "inline room card should only contain creation actions and rooms: \(first) \(second) \(cards)")
            let menus = tree(host).compactMap { $0 as? SettingsMoreMenuAnchorView }
                .filter { $0.itemTitles.first == L10n.text("恢复") }
                .sorted { $0.convert($0.bounds, to: host).midY < $1.convert($1.bounds, to: host).midY }
            try require(menus.count == count, "unexpected inline room menus")
            for (index, menu) in menus.enumerated() {
                let toggle = index == 0 ? L10n.text("停用", table: .launcher) : L10n.text("启用")
                try require(menu.itemTitles == [L10n.text("恢复"), L10n.text("编辑"), L10n.text("复制"), toggle, L10n.text("删除")],
                            "inline room menu: \(menu.itemTitles)")
            }
            print("PASS inline rooms=\(count) dark=\(dark) active=\(NSApp.isActive) keychain=\(Keychain.systemOperationCount)")
        }
        if let settings {
            let slots = tree(host).compactMap { $0 as? HotKeyRecorderField }
            try require(measurements["resetEnabled"] == nil && measurements["resetDisabled"] == nil,
                        "command table contains a factory reset")
            let label = settings.preferences.windowSearchHotKey.label
            guard !label.isEmpty, let search = slots.first(where: { $0.label == label }) else {
                throw CocoaError(.coderValueNotFound)
            }
            search.onHover?(true)
            try await Task.sleep(for: .milliseconds(60))
            try require(search.destination?.showsClear == true, "window search must expose hover clear")
            search.onHover?(false)
            let titles = [L10n.text("自定义", table: .windowManagement), "Rectangle / Magnet", "Spectacle"]
            guard let preset = choices.first(where: { $0.itemTitles == titles }) else {
                throw CocoaError(.coderValueNotFound)
            }
            func checkSelection(_ index: Int, _ expected: WindowShortcutPreset?) async throws {
                try await Task.sleep(for: .milliseconds(80))
                host.layoutSubtreeIfNeeded()
                try require(!panel.isVisible && !NSApp.isActive && Keychain.systemOperationCount == 0, "preset isolation")
                try require(preset.window === panel && preset.selectedIndex == index &&
                            settings.preferences.windowShortcutPreset == expected,
                            "expected \(titles[index]), got index \(preset.selectedIndex)")
                if let expected {
                    try require(settings.preferences.windowShortcutSpecs == expected.bindings,
                                "preset selection must apply all bindings")
                }
            }
            try await checkSelection(0, nil)
            preset.selectItem(at: 1)
            try await checkSelection(1, .rectangle)
            let maximize = settings.preferences.windowHotKey(for: .maximize)
            try require(maximize?.code == UInt32(kVK_Return) && maximize?.modifiers == UInt32(controlKey | optionKey)
                        && settings.preferences.windowHotKey(for: .makeLarger)?.code == UInt32(kVK_ANSI_Equal),
                        "Control-Option-Return must maximize independently of incremental resizing")
            let rectangleKeys = settings.preferences.windowCommandHotKeys
            preset.selectItem(at: 0)
            try await checkSelection(0, nil)
            let custom = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(settings.preferences))
            try require(custom.windowShortcutPreset == nil && custom.windowCommandHotKeys == rectangleKeys,
                        "explicit Custom must retain all shortcuts after reopening")
            preset.selectItem(at: 1)
            try await checkSelection(1, .rectangle)
            let coordinator = settings.shortcutCoordinator
            coordinator.clearWindowCommand(.leftHalf)
            try await checkSelection(0, nil)
            preset.selectItem(at: 1)
            try await checkSelection(1, .rectangle)
            let recorded = coordinator.applyWindowCommand(.rightHalf, code: UInt32(kVK_ANSI_9),
                                                           modifiers: UInt32(controlKey | optionKey | shiftKey), label: "⌃⌥⇧ 9")
            try require(recorded == .accepted, "manual window shortcut recording")
            try await checkSelection(0, nil)
            coordinator.clearAllWindowHotKeys()
            preset.selectItem(at: 2)
            try await checkSelection(2, .spectacle)
            try require(coordinator.applyWindowCommand(.topLeftSixth, code: UInt32(kVK_ANSI_9),
                                                        modifiers: UInt32(controlKey | optionKey | shiftKey), label: "⌃⌥⇧ 9") == .accepted,
                        "add a binding outside the preset")
            try await checkSelection(0, nil)
            print("PASS window presets: default, apply, Custom retains keys, clear, edit and add")
        }
        if name == "launcher-editor" || name.hasPrefix("settings-") {
            let title = DSTypography.Token.body
            try require(title.font == NSFont.systemFont(ofSize: 14, weight: .regular) && title.lineHeight == 22,
                        "room labels must use regular 14/22 text")
            let axes = name == "settings-empty" ? [] : ["W", "H", "X", "Y"]
            for label in axes + ["其他窗口", "自动启动应用", "使用首选间距"].map({ L10n.text($0, table: .windowManagement) }) {
                guard let text = measurements["roomLabel-" + label]?.last,
                      let control = measurements["roomControl-" + label]?.last else {
                    throw NSError(domain: "Missing room row " + label, code: 4)
                }
                try require(abs(text.height - title.lineHeight) <= 0.5 && abs(text.midY - control.midY) <= 0.5,
                            "room label geometry \(label) \(text) vs \(control)")
            }
            if !axes.isEmpty {
                guard let appRow = measurements["roomAppRow"]?.last,
                      let position = measurements["roomPosition"]?.last,
                      let grid = measurements["positionGrid"]?.last,
                      let widthField = measurements["roomControl-W"]?.last,
                      let origin = measurements["roomControl-X"]?.last else { throw CocoaError(.coderValueNotFound) }
                let gaps = [position.minY - appRow.maxY, grid.minY - position.minY - title.lineHeight,
                            widthField.minY - grid.maxY, origin.minY - widthField.maxY]
                let compact = name == "launcher-editor"
                let expected: [CGFloat] = compact ? [20, 12, 12, 12] : [24, 16, 16, 16]
                try require(grid.width > 200 && grid.width <= 300 && grid.height == (compact ? 120 : 128) &&
                            gaps == expected, "room placement grid \(grid), vertical gaps \(gaps)")
            }
        }
        if name == "launcher-editor" {
            guard let inspector = measurements["roomInspector"]?.last, let footer = measurements["roomFooter"]?.last else {
                throw CocoaError(.coderValueNotFound)
            }
            try require(inspector.width == 300 && footer.width == size.width && footer.height == 56 &&
                        abs(footer.midX - size.width / 2) < 0.5, "launcher inspector and footer")
        }
        if name.hasPrefix("settings-") {
            let actions = tree(host).compactMap { $0 as? DSDialogActionView }
            guard let inspector = measurements["roomInspector"]?.last, let dialog = measurements["dialog"]?.last,
                  let cancel = actions.first(where: { !$0.submit }), let submit = actions.first(where: \.submit) else {
                throw CocoaError(.coderValueNotFound)
            }
            let left = cancel.convert(cancel.bounds, to: host)
            let right = submit.convert(submit.bounds, to: host)
            try require(measurements["roomFooter"] == nil && inspector.width == 300 &&
                        dialog.width == 752 && dialog.height <= size.height - 2 * DSSpacing.xxl + 0.5 &&
                        left.minX > dialog.midX && left.height == 32 && right.height == 32 &&
                        abs(left.midY - right.midY) < 0.5 && abs(right.minX - left.maxX - 8) < 0.5,
                        "settings action geometry \(dialog) \(left) \(right)")
            try require((submit.action != nil) == (draft != nil), "empty room submit gating")
            try require(!tree(host).contains { $0 is HotKeyRecorderField }, "shortcuts belong in the scene list")
            if draft == nil {
                try require(probe.frames[L10n.text("添加")]?.width == inspector.width,
                            "empty room needs a full-width add button")
            }
            if let draft {
                let id = draft.room.items[0].id
                let key = "sceneWindow-" + id.uuidString
                let other = draft.room.items[1]
                func settle() async throws {
                    try await Task.sleep(for: .milliseconds(80))
                    host.layoutSubtreeIfNeeded()
                    try require(!NSApp.isActive && !panel.isVisible && Keychain.systemOperationCount == 0, "inactive editor")
                }
                func press(_ action: String) async throws -> CGRect {
                    guard let perform = probe.actions[action] else {
                        throw NSError(domain: "Missing tile " + action, code: 1)
                    }
                    perform()
                    try await settle()
                    guard let frame = measurements[key]?.last else { throw CocoaError(.coderValueNotFound) }
                    try require(draft.room.items[1] == other, "changing one tile changed its neighbor")
                    return frame
                }
                let commands: [WindowTilingCommandID] = [.topLeftQuarter, .topHalf, .topRightQuarter,
                    .leftHalf, .maximize, .rightHalf, .bottomLeftQuarter, .bottomHalf, .bottomRightQuarter]
                var previews: [CGRect] = []
                for (index, command) in commands.enumerated() {
                    let frame = try await press("room-tile-" + command.rawValue)
                    try require(draft.room.items[0].placement == .preset(command) && !previews.contains(frame),
                                "distinct position preview and placement for " + command.rawValue)
                    previews.append(frame)
                    let values = tree(host).compactMap { $0 as? NSTextField }.filter(\.isEditable).compactMap { field -> (CGRect, Int)? in
                        guard let value = Int(field.stringValue) else { return nil }
                        return (field.convert(field.bounds, to: host), value)
                    }.sorted { a, b in a.0.minY == b.0.minY ? a.0.minX < b.0.minX : a.0.minY < b.0.minY }
                    try require(values.count == 4 && abs(values[0].0.minX - values[2].0.minX) < 0.5 &&
                                abs(values[1].0.minX - values[3].0.minX) < 0.5, "unaligned W/X or H/Y fields")
                    let column = index % 3, row = index / 3
                    let expected = [column == 1 ? 100 : 50, row == 1 ? 100 : 50, column == 2 ? 50 : 0, row == 2 ? 50 : 0]
                    try require(values.map { $0.1 } == expected, "live W/H/X/Y for \(command): \(values)")
                }
                let maximum = previews[4], half = previews[3], rightHalf = previews[5]
                try require(half.width < maximum.width && rightHalf.minX > half.minX && rightHalf.height == half.height,
                            "half tile did not update preview \(maximum) \(half) \(rightHalf)")
                let scrubbers = tree(host).compactMap { $0 as? DSIntegerScrubber.Surface }.sorted {
                    let a = $0.convert($0.bounds, to: host), b = $1.convert($1.bounds, to: host)
                    return a.minY == b.minY ? a.minX < b.minX : a.minY < b.minY
                }
                try require(scrubbers.count == 4, "four scrub targets")
                let widthScrubber = scrubbers[0]
                func mouse(_ type: NSEvent.EventType, x: CGFloat, option: Bool = true) -> NSEvent {
                    let point = widthScrubber.convert(CGPoint(x: x, y: widthScrubber.bounds.midY), to: nil)
                    return NSEvent.mouseEvent(with: type, location: point, modifierFlags: option ? .option : [],
                        timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                        clickCount: 1, pressure: 1)!
                }
                let initial = draft.room
                let prefix = widthScrubber.convert(CGPoint(x: 8, y: widthScrubber.bounds.midY), to: host.superview)
                try require(host.hitTest(prefix) === widthScrubber, "prefix must receive the mouse down")
                widthScrubber.mouseDown(with: mouse(.leftMouseDown, x: 55, option: false))
                try require(!DSIntegerScrubber.cancel(in: panel), "ordinary field click intercepted")
                let unit = widthScrubber.bounds.maxX - 4
                widthScrubber.mouseDown(with: mouse(.leftMouseDown, x: unit))
                try require(DSIntegerScrubber.cancel(in: panel), "Option drag must include the unit")
                widthScrubber.mouseDown(with: mouse(.leftMouseDown, x: 55))
                widthScrubber.flagsChanged(with: NSEvent.keyEvent(with: .flagsChanged, location: .zero,
                    modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                    characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_Option))!)
                try require(draft.room == initial && !DSIntegerScrubber.cancel(in: panel), "release Option to stop")
                widthScrubber.mouseDown(with: mouse(.leftMouseDown, x: 55))
                NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
                try require(!DSIntegerScrubber.cancel(in: panel), "losing focus must end a drag")
                widthScrubber.mouseDown(with: mouse(.leftMouseDown, x: 55))
                widthScrubber.mouseDragged(with: mouse(.leftMouseDragged, x: 57.5))
                try await settle()
                guard case .relative(let live) = draft.room.items[0].placement,
                      let wider = measurements[key]?.last else { throw CocoaError(.coderValueNotFound) }
                try require(live.width == 0.51 && live.x == 0.49 && wider.width > previews[8].width &&
                            draft.room.items[1] == other, "Option drag must update the preview and clamp origin")
                let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: UInt16(kVK_Escape))!
                try require(escape.window === panel, "Escape must target the offscreen settings window")
                NSApp.sendEvent(escape)
                try await settle()
                try require(draft.room == initial, "Escape must restore the exact preset: \(draft.room.items[0].placement)")
                widthScrubber.mouseDown(with: mouse(.leftMouseDown, x: 8, option: false))
                widthScrubber.mouseDragged(with: mouse(.leftMouseDragged, x: 5.5, option: false))
                widthScrubber.mouseUp(with: mouse(.leftMouseUp, x: 5.5, option: false))
                try await settle()
                guard case .relative(let narrower) = draft.room.items[0].placement else { throw CocoaError(.coderValueNotFound) }
                try require(narrower.width == 0.49 && !DSIntegerScrubber.cancel(in: panel), "prefix drag and release")
                print("PASS room label centers, Option and prefix drags, live preview, bounds and Escape")
                let grid = L10n.text("九宫格", table: .windowManagement)
                try require(!choices.contains { $0.itemTitles.contains(grid) }, "redundant placement selector")
                _ = try await press("room-grid")
                var positions: [CGRect] = []
                for index in 0..<9 {
                    let frame = try await press("room-ninth-" + String(index))
                    try require(frame.width < half.width && frame.height < half.height / 2, "ninth size")
                    if !positions.contains(frame) { positions.append(frame) }
                }
                try require(positions.count == 9, "nine positions must be distinct")
                _ = try await press("room-relative")
                let fields = tree(host).compactMap { $0 as? NSTextField }.filter { $0.isEditable && $0.stringValue == "33" }
                guard let width = fields.min(by: { $0.convert($0.bounds, to: host).minX < $1.convert($1.bounds, to: host).minX }),
                      panel.makeFirstResponder(width), let editor = width.currentEditor() as? NSTextView else {
                    throw NSError(domain: "Missing percentage editor", code: 2)
                }
                editor.insertText("25", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                try await settle()
                guard case .relative(let rect) = draft.room.items[0].placement, let resized = measurements[key]?.last else {
                    throw CocoaError(.coderValueNotFound)
                }
                try require(rect.width == 0.25 && resized.width < positions[8].width, "live percentage binding")
                panel.makeFirstResponder(nil)
                let quarter = try await press("room-tile-" + WindowTilingCommandID.topLeftQuarter.rawValue)
                try require(quarter.height < half.height && abs(quarter.width - half.width) < 1, "quarter geometry")
                let menu = draft.addMenu
                let original = draft.room
                try require(original.items[0].placement == .preset(.topLeftQuarter), "quarter before menu \(original.items[0].placement)")
                func menuKey(_ code: UInt16) {
                    precondition(!panel.isVisible && !NSApp.isActive)
                    NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                        windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                        isARepeat: false, keyCode: code)!)
                }
                func openMenu(line: Int = #line) async throws {
                    // Selection reveals the newly inserted window. Scroll the trigger back into view before reopening.
                    if let anchor = menu.anchor.view {
                        anchor.scrollToVisible(anchor.bounds)
                    }
                    try await settle()
                    guard let add = probe.actions[L10n.text("添加")] else {
                        throw NSError(domain: "Missing Add at \(line)", code: 4)
                    }
                    add()
                    try await settle()
                    for _ in 0..<20 where menu.isLoading { try await settle() }
                    try await settle()
                    try require(menu.expanded && menu.items.count == 2 && menu.items[0].id == "capture" &&
                                menu.items[0].group == nil && menu.items[1].group != nil &&
                                menu.items[1].artwork != nil && measurements["listSearch"]?.last?.height ==
                                SettingsChoiceLayout.searchHeaderTotalHeight,
                                "window and app groups at \(line), expanded=\(menu.expanded), rows=\(menu.items.count)")
                }
                try await openMenu()
                if let output = ProcessInfo.processInfo.environment["ASKY_WINDOW_SCENE_PREVIEWS"],
                   let overlay = SettingsListMenu.activeOverlay(in: panel),
                   let rendered = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) {
                    overlay.cacheDisplay(in: overlay.bounds, to: rendered)
                    let file = dark ? "room-menu-dark.png" : "room-menu-light.png"
                    try rendered.representation(using: .png, properties: [:])?.write(to: URL(filePath: output).appending(path: file))
                }
                menuKey(125)
                try require(menu.highlighted == menu.items[1].id, "Down must skip group headers")
                menuKey(126)
                try require(menu.highlighted == menu.items[0].id, "Up must return to capture")
                menuKey(53)
                try await settle()
                try require(!menu.expanded && draft.room == original, "Esc must dismiss only the insertion menu")
                menu.dismiss()
                try await openMenu()
                try require(panel.firstResponder is NSTextView, "Window insertion search focus")
                menuKey(36)
                try await settle()
                try require(draft.room.items.count == 3 && draft.room.items.last?.placement == .relative(.leftHalf) &&
                            draft.room.items.last?.windowTitleHint == "Atlas Notes", "capture selected window coordinates")
                menu.dismiss()
                try await Task.sleep(for: .milliseconds(320))
                let windows = draft.windowMenu
                guard let selector = windows.anchor.view else { throw CocoaError(.coderValueNotFound) }
                selector.openMenu()
                try await settle()
                try await Task.sleep(for: .milliseconds(320))
                try require(windows.expanded && windows.items.count == 3 &&
                            windows.items.allSatisfy { $0.remove != nil && $0.artwork != nil }, "window menu actions")
                if let output = ProcessInfo.processInfo.environment["ASKY_WINDOW_SCENE_PREVIEWS"],
                   let overlay = SettingsListMenu.activeOverlay(in: panel),
                   let rendered = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) {
                    overlay.cacheDisplay(in: overlay.bounds, to: rendered)
                    let file = dark ? "room-selector-dark.png" : "room-selector-light.png"
                    try rendered.representation(using: .png, properties: [:])?.write(to: URL(filePath: output).appending(path: file))
                }
                guard let search = panel.firstResponder as? NSTextView else { throw CocoaError(.coderValueNotFound) }
                search.insertText("atlas", replacementRange: NSRange(location: 0, length: 0))
                try await settle()
                try require(windows.matches.count == 1 && windows.matches.first?.id == draft.selectedID?.uuidString,
                            "search by window title")
                windows.remove(windows.matches[0].id)
                try await settle()
                try require(draft.room == original && draft.selectedID == id, "remove filtered selected window")
                windows.dismiss()
                try await Task.sleep(for: .milliseconds(320))
                try await openMenu()
                menu.query = menu.items[1].title
                try require(menu.matches.count == 1, "search installed application by name")
                menuKey(36)
                try await settle()
                try require(draft.room.items.count == 3 && draft.room.items.last?.bundleIdentifier == "com.apple.TextEdit",
                            "insert installed app")
                menu.dismiss()
                try await Task.sleep(for: .milliseconds(320))
                guard let inserted = draft.room.items.last else { throw CocoaError(.coderValueNotFound) }
                selector.openMenu()
                try await settle()
                windows.choose(other.id.uuidString)
                try await settle()
                windows.dismiss()
                try await Task.sleep(for: .milliseconds(320))
                selector.openMenu()
                try await settle()
                windows.remove(inserted.id.uuidString)
                try await settle()
                windows.dismiss()
                try require(draft.selectedID == other.id, "select second window")
                probe.actions[key]?()
                try await settle()
                try require(draft.selectedID == id && selector.selectedIndex == 0, "preview must switch the inspector")
                try require(draft.room == original && draft.canSave && submit.action != nil, "scene changed during menu close")
                submit.action?()
                print("PASS editor surfaces, position grid, live W/H/X/Y, grouped window/app search, arrow keys, Return, Esc and submit")
            }
        }
        if name == "room-rows" {
            let aliases = measurements["windowAlias"] ?? []
            let artwork = measurements["artwork"] ?? []
            let cells = measurements["cell"] ?? []
            let fields = tree(host).compactMap { $0 as? HotKeyRecorderField }
            let slots = fields.map { $0.convert($0.bounds, to: host) }
            try require(aliases.count >= 4 && Set(aliases.map(\.minX)).count == 1, "unaligned aliases")
            try require(slots.count == 4 && Set(slots.map(\.minX)).count == 1, "unaligned shortcuts")
            try require(artwork.count >= 4 && artwork.allSatisfy { $0.size == CGSize(width: 16, height: 16) }, "row icon size")
            try require(cells.count >= 2 && cells.allSatisfy { $0.height == 46 }, "scene row height")
        }
        if let output = ProcessInfo.processInfo.environment["ASKY_WINDOW_SCENE_PREVIEWS"] {
            let file = name + (dark ? "-dark.png" : "-light.png")
            try image.representation(using: .png, properties: [:])?.write(to: URL(filePath: output).appending(path: file))
        }
        panel.contentView = nil
    }
}

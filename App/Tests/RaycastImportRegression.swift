import AppKit
import Carbon.HIToolbox
import Contracts
import DirectActions
import LocalStore
import ToolService

extension SettingsInteractionRegression {
    static func raycastImport(_ home: URL) async throws {
        var pages = [NSBitmapImageRep]()
        var sheets = [NSBitmapImageRep]()
        let archive = home.appending(path: RaycastFixture.fileName)
        try RaycastFixture.archive().write(to: archive)
        defer { SettingsFileSelectionFixture.url = nil }

        for style in ["light", "dark"] {
            let app = try AppModel(root: home.appending(path: "raycast-" + style))
            guard app.keychain.isIsolated, !app.cloudSync.preferences.isEnabled else { throw Failure("Isolation") }
            app.preferences.appearance = style
            app.preferences.windowManagementEnabled = true
            app.upsertSnippet(Snippet(name: "Local", content: "Keep"))
            let window = SettingsWindow.make(app: app)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: style == "dark" ? .darkAqua : .aqua)
            let root = window.contentView!
            let router = app.settingsRouter
            router.selectTab(.backup)
            window.setContentSize(NSSize(width: SettingsMetrics.windowWidth, height: 1040))
            root.layoutSubtreeIfNeeded()
            try await pause(350)
            let sidebar = SettingsMetrics.sidebarWidth + 1
            pages.append(try captureOffscreen(root, in: root.bounds.divided(atDistance: sidebar, from: .minXEdge).remainder))
            window.setContentSize(SettingsMetrics.windowInitialSize)
            router.selectTab(.general)
            try await pause(100)
            var mounted = false
            router.didMountHighlight = { id, _ in if id == "backup-raycast" { mounted = true } }
            for query in ["raycast", ".rayconfig", "从 Raycast 导入"] {
                guard let match = SettingsSearchIndex.search(query, app: app).first(where: { $0.id == "backup-raycast" }),
                      match.destination == .tab(.backup, highlightID: "backup-raycast") else { throw Failure(query) }
                router.navigate(to: match.destination)
            }
            root.layoutSubtreeIfNeeded()
            try await wait("Raycast row highlight") { mounted && router.highlightTargetID == "backup-raycast" }
            router.triggerHighlight(nil)
            try await pause(450)
            SettingsFileSelectionFixture.url = archive
            try await click(style == "light" ? "backup-import-raycast" : "general-import-configuration", root)
            // SettingsDialog assigns the first responder on the next main queue turn.
            try await wait("Password autofocus") {
                views(NSSecureTextField.self, root).first?.currentEditor() != nil
            }
            guard let overlay = views(SettingsDialogOverlay.self, root).first,
                  let field = views(NSSecureTextField.self, overlay).first, field.currentEditor() != nil else {
                throw Failure("Password autofocus")
            }
            func confirm() throws {
                guard let button = views(NSButton.self, overlay).first(where: { $0.keyEquivalent == "\r" && $0.isEnabled }) else {
                    throw Failure("Missing primary action")
                }
                button.performClick(nil)
            }
            func captureSheet(preview: Bool = false) throws -> NSBitmapImageRep {
                root.layoutSubtreeIfNeeded()
                let rect = overlay.card.frame.integral.insetBy(dx: -26, dy: -26)
                let bitmap = try captureOffscreen(overlay, in: rect)
                guard let close = views(NSButton.self, overlay).first(where: {
                    $0.accessibilityIdentifier() == "settings-dialog-close"
                }) else { throw Failure("Missing dialog close button") }
                let button = close.convert(close.bounds, to: overlay)
                // Sample the glyph inside the bezel. The overlay is unflipped, the bitmap is top-down.
                let x = Int((button.midX - rect.minX) * 2)
                let y = Int((rect.maxY - button.midY) * 2)
                let background = bitmap.colorAt(x: x - 14, y: y)!.redComponent
                let ink = (x - 10...x + 10).filter {
                    abs(bitmap.colorAt(x: $0, y: y)!.redComponent - background) > 0.2
                }
                guard !ink.isEmpty else { throw Failure("Invisible \(style) close glyph") }
                if preview {
                    guard let choice = views(SettingsChoiceAnchorView.self, overlay).first,
                          abs(choice.convert(choice.bounds, to: overlay).maxX - button.maxX) <= 0.5
                    else { throw Failure("Restore mode must align with the trailing edge of the header") }
                }
                return bitmap
            }
            func enterPassword(_ password: String) async throws {
                guard field.window?.makeFirstResponder(field) == true, let editor = field.currentEditor() as? NSTextView
                else { throw Failure("Secure field editor") }
                editor.insertText(password, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                try await pause(50)
            }
            func waitForUnlock(_ condition: () -> Bool) async throws {
                for _ in 0..<600 {
                    if condition() { return }
                    try await pause(50)
                }
                throw Failure("Unlock timeout")
            }
            guard app.settingsToast.current == nil else { throw Failure("Unexpected password toast") }
            let size = overlay.card.bounds.size
            sheets.append(try captureSheet())
            if style == "light" {
                for password in ["short", "incorrect"] {
                    let count = app.settingsToast.presentationCount
                    try await enterPassword(password)
                    try confirm()
                    try await waitForUnlock { app.settingsToast.presentationCount > count }
                    try await pause(120)
                    let expected = password == "short" ? L10n.text("密码至少需要 8 个字符") : L10n.text("密码错误或文件已损坏")
                    guard app.settingsToast.current?.kind == .error, app.settingsToast.current?.message == expected,
                          overlay.card.bounds.size == size,
                          field.window != nil, root.subviews.last !== overlay else { throw Failure("Password error layout") }
                }
            }
            try await enterPassword(RaycastFixture.password)
            try confirm()
            try await waitForUnlock { element("backup-section-snippets", overlay) != nil }
            try await pause(420)
            sheets.append(try captureSheet(preview: true))
            for section in ["commands", "quicklinks", "clipboard", "snippets"] {
                guard element("backup-section-" + section, overlay) != nil else { throw Failure(section) }
            }
            try await click("backup-select-all", overlay)
            try await click("backup-select-all", overlay)
            guard !views(NSButton.self, overlay).contains(where: { $0.keyEquivalent == "\r" && $0.isEnabled }) else {
                throw Failure("Empty selection")
            }
            try await click("backup-select-all", overlay)
            if style == "dark" { try await click("backup-section-clipboard", overlay) }
            try confirm()
            try await wait("Commit") { views(SettingsDialogOverlay.self, root).isEmpty }
            guard app.settingsToast.current?.kind == .success else { throw Failure("Missing import summary") }

            let reopened = try LocalStore(root: app.store.root)
            let snippets = SnippetStore(reopened).all()
            let clips = ClipboardStore(reopened).recent(limit: 10)
            let calculator = "/System/Applications/Calculator.app"
            guard let prefs = reopened.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self),
                  snippets.count == 3, snippets.contains(where: { $0.keyword == ";sig" && $0.content.contains("{uuid}") }),
                  snippets.contains(where: { $0.name == "Today" && $0.content == "{date} {time} {datetime}" }),
                  prefs.quicklinks.last?.applicationPath == calculator,
                  prefs.quicklinks.first?.template == "https://example.org/?q={query}",
                  prefs.quicklinks.first?.keyword == "rql", prefs.quicklinks.first?.applicationPath?.hasSuffix("Safari.app") == true,
                  prefs.aliases.contains(where: { $0.alias == "rcalc" && $0.target == calculator }),
                  prefs.applicationHotKey(forPath: calculator)?.code == UInt32(kVK_ANSI_K),
                  prefs.applicationHotKey(forPath: calculator)?.modifiers == UInt32(controlKey | optionKey | shiftKey | cmdKey),
                  prefs.windowCommandAliases["left-half"] == "rleft", prefs.windowCommandHotKeys["left-half"]?.code == 123,
                  prefs.commandKeywords[PanelCommand.snippets.id] == "rsn", prefs.snippetsHotKey?.code == 1,
                  style == "light" ? clips.first?.pinned == true && clips.first?.text == "Sample clip"
                    && clips.first?.createdAt == (try? Date("2026-12-30T01:29:53Z", strategy: .iso8601))
                    && clips.last?.text == "https://example.org/" : clips.isEmpty
            else { throw Failure("Persisted Raycast assets") }
            print("PASS Raycast \(style) search, password, selection, reopened stores")
            if style == "dark" {
                try await raycastFailures(app, root)
                try await raycastLargeExport(app, root)
            }
        }
        if let folder = ProcessInfo.processInfo.environment["ASKY_RAYCAST_IMAGES"] {
            let directory = URL(filePath: folder)
            try stackRaycast(pages, to: directory.appending(path: "backup-page-raycast-row-light-dark@2x.png"))
            try stackRaycast(sheets, to: directory.appending(path: "raycast-password-and-preview-sheets-light-dark@2x.png"))
        }
    }

    private static func raycastLargeExport(_ app: AppModel, _ root: NSView) async throws {
        let folder = app.store.root
        let file = folder.appending(path: RaycastFixture.fileName)
        let filter = BackupFileFilter.shared
        guard filter.panel(root, shouldEnable: file), filter.panel(root, shouldEnable: folder.appending(path: "A.JSON")),
              !filter.panel(root, shouldEnable: folder.appending(path: "A.txt")) else { throw Failure("File filter") }
        let header = RaycastFixture.gzip(#"{"schemaVersion":3}"#)
        let body = RaycastFixture.gzip("{}")
        let errors: [(Data, String)] = [
            (try RaycastFixture.archive(version: 4), L10n.format("暂不支持 Raycast 导出版本 %d", 4)),
            (RaycastFixture.container(RaycastFixture.gzip(#"{"version":2,"encryption":{}}"#), body: body),
             L10n.text("Raycast 文件头无效或缺少加密信息")),
            (RaycastFixture.container(Data([0]), body: body), L10n.text("无法解压 Raycast 文件头")),
            (RaycastFixture.container(header, body: Data([0])), L10n.text("无法解压 Raycast 数据")),
            (RaycastFixture.gzip("{"), L10n.text("Raycast 配置的 JSON 格式无效"))
        ]
        SettingsFileSelectionFixture.url = file
        for (data, message) in errors {
            try data.write(to: file)
            let count = app.settingsToast.presentationCount
            try await click("backup-import-raycast", root)
            try await wait("Archive error") { app.settingsToast.presentationCount > count }
            guard app.settingsToast.current?.message == message, views(SettingsDialogOverlay.self, root).isEmpty else {
                throw Failure("Expected " + message)
            }
            app.settingsToast.dismiss()
        }
        let large = RaycastFixture.largeJSON()
        try RaycastFixture.gzip(large).write(to: file)
        try await click("backup-import-raycast", root)
        try await wait("Large Classic preview") { element("backup-section-snippets", root) != nil }
        guard views(NSSecureTextField.self, root).isEmpty else { throw Failure("Classic password prompt") }
        try await click("settings-dialog-close", root)
        try await wait("Close large preview") { views(SettingsDialogOverlay.self, root).isEmpty }

        let assets = try await Task.detached {
            try writeLargeArchive(large, to: file)
            guard case .locked(let archive) = try BackupImportFile.read(file, raycastOnly: true),
                  case .assets(let assets) = try await PendingRaycast(archive).unlock(RaycastFixture.password)
            else { throw Failure("Large encrypted archive") }
            return assets
        }.value
        guard assets.readCounts[.commands] == 2_505, assets.commands.count == 3,
              assets.commands.first(where: { $0.target == .windowCommand(.leftHalf) })?.shortcut?.code == 123,
              assets.snippets.count == 2_000, assets.links.count == 2, assets.clips.count == 5_000,
              assets.clips.first?.pinned == true, assets.clips.last?.text == "clip4",
              assets.summary(.clipboard) == L10n.format("已读取 %d 条，可导入 %d 条，跳过 %d 条", 5_005, 5_000, 5)
        else { throw Failure("Large archive limits or command merge") }
        let result = try ConfigurationBackupService.applyRaycast(assets, mode: .merge, into: app, selection: [.snippets, .clipboard])
        let reopened = try LocalStore(root: folder)
        guard SnippetStore(reopened).all().count == 2_000, result.skipped >= 9,
              ClipboardStore(reopened).recent(limit: 5_001).count == 5_000 else { throw Failure("Large merge") }

        let windowRows = WindowTilingCommandID.allCases.map {
            ["id": "c:r:window-management::-::" + $0.rawValue, "alias": "w" + $0.rawValue]
        }
        let emoji = ["id": "c:r:emoji::-::searchEmoji", "alias": "remoji", "hotkey": "⌃⌥⇧⌘E"]
        let json = try JSONSerialization.data(withJSONObject: ["commands": windowRows + [emoji]])
        let mapped = try RaycastImport(RaycastPayload(json: json))
        guard mapped.commands.count == windowRows.count + 1,
              mapped.commands.last?.target == .applicationHotKey("/System/Library/Input Methods/CharacterPalette.app"),
              mapped.commands.last?.shortcut?.code == UInt32(kVK_ANSI_E) else { throw Failure("Window or emoji mapping") }
        print("PASS large Raycast preview, merged bindings, limits, timestamps, persisted snippets and clipboard")
    }

    nonisolated private static func writeLargeArchive(_ json: String, to file: URL) throws {
        // Incompressible synthetic image data keeps the archive close to 7.8 MB on disk.
        var image = Data(count: 7_600_000)
        image.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        let payload = json.replacingOccurrences(of: "missing.png", with: image.base64EncodedString(),
                                                range: json.range(of: "missing.png"))
        let archive = try RaycastFixture.archive(payload: payload)
        guard (7_500_000...8_500_000).contains(archive.count) else { throw Failure("Unexpected archive size") }
        try archive.write(to: file)
    }

    private static func raycastFailures(_ app: AppModel, _ root: NSView) async throws {
        let json = app.store.root.appending(path: "Snippets.json")
        try Data(#"[{"name":"New","text":"New","keyword":";sig"}]"#.utf8).write(to: json)
        SettingsFileSelectionFixture.url = json
        try await click("backup-import-raycast", root)
        try await wait("Plain JSON preview") { element("backup-section-snippets", root) != nil }
        guard views(NSSecureTextField.self, root).isEmpty else { throw Failure("Plaintext password prompt") }
        try await click("settings-dialog-close", root)
        try await wait("Close") { views(SettingsDialogOverlay.self, root).isEmpty }
        let payload = try RaycastPayload(json: Data(#"""
        {"snippets":[{"name":"New","text":"New","keyword":";sig"}],
         "settings":{"commands":[{"id":"Right Half","alias":"rcalc","hotkey":"⌃⌥⇧⌘K"},
                                  {"id":"Center","alias":"centerme","hotkey":{"keyCode":4,"modifiers":["command","unknown"]}}]},
         "clipboardHistory":[{"text":"Rollback"}]}
        """#.utf8))
        let assets = try RaycastImport(payload)
        let selection = Set(assets.counts.keys)
        let previous = app.preferences
        enum Abort: Error { case test }
        do {
            _ = try ConfigurationBackupService.applyRaycast(assets, mode: .replace, into: app, selection: selection) {
                throw Abort.test
            }
            throw Failure("Commit not aborted")
        } catch Abort.test {}
        let store = try LocalStore(root: app.store.root)
        guard store.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self) == previous,
              SnippetStore(store).all().count == 3, ClipboardStore(store).recent(limit: 10).isEmpty else { throw Failure("Rollback") }
        let result = try ConfigurationBackupService.applyRaycast(assets, mode: .merge, into: app, selection: [.commands, .snippets])
        guard result.conflicts == 3, app.snippets.first(where: { $0.name == "New" })?.keyword == "",
              app.preferences.windowCommandHotKeys["right-half"] == nil, app.preferences.windowCommandAliases["right-half"] == nil,
              app.preferences.windowCommandHotKeys["center"] == nil, app.preferences.windowCommandAliases["center"] == "centerme"
        else { throw Failure("Conflict handling") }
        let big = String(repeating: "X", count: ClipboardMonitor.maxTextBytes + 1)
        let duplicate = try JSONSerialization.data(withJSONObject: [
            "snippets": Array(repeating: ["name": "Keep", "text": "Keep"], count: 2_501),
            "quicklinks": Array(repeating: ["name": "Keep", "url": "https://example.org"], count: 2_501),
            "clipboardHistory": [["text": big], ["text": "Same", "createdAt": 100, "pinned": true],
                                 ["text": "Same", "createdAt": 200], ["text": "Other", "createdAt": 300]]
        ] as [String: Any])
        let deduplicated = try RaycastImport(RaycastPayload(json: duplicate))
        guard deduplicated.snippets.count == 1, deduplicated.links.count == 1,
              deduplicated.clips.count == 2, deduplicated.clips.first?.pinned == true,
              deduplicated.clips.first?.createdAt == Date(timeIntervalSince1970: 200)
        else { throw Failure("Duplicate or oversized items") }
        let commands = try RaycastImport(RaycastPayload(json: Data(#"""
        {"settings":{"aliases":{"Clipboard History":"rcb","Search Quicklinks":"rqlist","Search Files":"rfiles",
                    "Calculator":"rmath","Notes":"rnotes","Almost Maximize":"ralmost","Top Right":"rtr"},
         "hotkeys":{"Clipboard History":"⌃⌥⇧⌘J","Search Quicklinks":"⌥⌘7","Search Files":"⌃⌥⇧⌘U",
                    "Calculator":"⌃⌥⇧⌘M","Notes":"⌃⌥⇧⌘N","Almost Maximize":"⌃⌥⇧⌘8","Top Right":"⌃⌥⇧⌘9"},
         "commands":[{"id":"Center","hotkey":{"scope":"local","keyCode":8,"modifiers":["command"]}},
                     {"id":"Bottom Left","hotkey":{"steps":[{},{}],"keyCode":9,"modifiers":["command"]}},
                     {"id":"c:r:third-party::-::searchFiles","alias":"bad"}]}}
        """#.utf8)))
        guard commands.commands.count == 7 else { throw Failure("Unsafe command mapping") }
        _ = try ConfigurationBackupService.applyRaycast(commands, mode: .replace, into: app, selection: [.commands])
        let prefs = app.preferences
        guard prefs.clipboardHotKey.code == UInt32(kVK_ANSI_J),
              prefs.commandKeywords["clipboard"] == "rcb", prefs.commandKeywords["files"] == "rfiles",
              PanelCommand.files.hotKey(in: prefs)?.code == UInt32(kVK_ANSI_U),
              PanelCommand.quickLinks.hotKey(in: prefs)?.code == UInt32(kVK_ANSI_7),
              PanelCommand.calculator.hotKey(in: prefs)?.code == UInt32(kVK_ANSI_M),
              prefs.notepadHotKey?.code == UInt32(kVK_ANSI_N), prefs.windowCommandAliases["almost-maximize"] == "ralmost",
              prefs.windowCommandHotKeys["top-right-quarter"]?.code == UInt32(kVK_ANSI_9),
              prefs.windowCommandHotKeys["left-half"]?.code == 123
        else { throw Failure("Built-in and window command coverage") }
        print("PASS Raycast plain JSON, rollback, conflicts, overwrite, built-ins and rejected gestures")
    }

    static func captureOffscreen(_ root: NSView, in rect: CGRect) throws -> NSBitmapImageRep {
        root.layoutSubtreeIfNeeded()
        guard root.window?.isVisible == false, !NSApp.isActive, root.bounds.contains(rect),
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(rect.width * 2),
                pixelsHigh: Int(rect.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw Failure("Offscreen bounds") }
        bitmap.size = rect.size
        func redraw(_ layer: CALayer) {
            if String(describing: Swift.type(of: layer)) == "CGDrawingLayer", layer.contentsScale < 2 {
                layer.contentsScale = 2
                layer.setNeedsDisplay()
                layer.displayIfNeeded()
            }
            layer.sublayers?.forEach { redraw($0) }
        }
        if let layer = root.layer { redraw(layer) }
        root.cacheDisplay(in: rect, to: bitmap)
        return bitmap
    }

    private static func stackRaycast(_ images: [NSBitmapImageRep], to url: URL) throws {
        let width = images.map(\.pixelsWide).max()!
        let height = images.map(\.pixelsHigh).reduce(0, +)
        guard let output = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                           isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let graphics = NSGraphicsContext(bitmapImageRep: output) else { throw Failure("Image context") }
        var y = height
        for (index, image) in images.enumerated() {
            y -= image.pixelsHigh
            let background: CGFloat = index < images.count / 2 ? 0.95 : 0.11
            graphics.cgContext.setFillColor(CGColor(gray: background, alpha: 1))
            graphics.cgContext.fill(CGRect(x: 0, y: y, width: width, height: image.pixelsHigh))
            graphics.cgContext.draw(image.cgImage!, in: CGRect(x: (width - image.pixelsWide) / 2, y: y,
                                                               width: image.pixelsWide, height: image.pixelsHigh))
        }
        output.size = NSSize(width: width / 2, height: height / 2)
        try output.representation(using: .png, properties: [:])!.write(to: url)
    }
}

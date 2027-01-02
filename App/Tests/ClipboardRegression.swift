import AppKit
import SwiftUI
import LocalStore
import ToolService
import AVKit
import Search
import Vision

@main @MainActor
enum ClipboardRegression {
    static var receiverWindow: NSWindow?
    static var receiverTimer: Timer?

    static func main() {
        let application = NSApplication.shared
        let defaultRun = CommandLine.arguments.count == 1
        let offscreen = defaultRun || ["--pagination", "--toast-surfaces", "--read-gate", "--lifecycle-offscreen"].contains(where: CommandLine.arguments.contains)
        application.setActivationPolicy(offscreen ? .prohibited : .accessory)
        if CommandLine.arguments.contains("--toast-surfaces") {
            precondition(!NSApp.isActive && Keychain().isIsolated)
            _ = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                       object: NSApp, queue: .main) { _ in
                preconditionFailure("Offscreen feedback test activated the application")
            }
        }
        if let index = CommandLine.arguments.firstIndex(of: "--paste-receiver") {
            startPasteReceiver(at: URL(filePath: CommandLine.arguments[index + 1]))
            application.run()
            return
        }
        Task { @MainActor in
            do {
                if defaultRun || CommandLine.arguments.contains("--lifecycle-offscreen") {
                    try await verifyPreviewAndPolling()
                }
                if CommandLine.arguments.contains("--lifecycle-offscreen") {
                    try await verifyClipboardReadGate()
                    try await verifyLifecycle()
                    exit(0)
                }
                if CommandLine.arguments.contains("--pagination") {
                    precondition(!NSApp.isActive && Keychain().isIsolated)
                    try await verifyPagination()
                    try verifySearchPageFiltering()
                    precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
                    print("PASS clipboard searchPage isActive=false, Keychain.systemOperationCount=0")
                    exit(0)
                }
                if CommandLine.arguments.contains("--availability") {
                    try await verifyAvailability()
                    exit(0)
                }
                if CommandLine.arguments.contains("--delete-shortcut") {
                    try await verifyDeleteShortcut()
                    exit(0)
                }
                if CommandLine.arguments.contains("--clear-all") {
                    try await verifyClearAll()
                    exit(0)
                }
                if CommandLine.arguments.contains("--local-paste-target") {
                    try await verifyLocalPasteTarget()
                    exit(0)
                }
                if CommandLine.arguments.contains("--paste-target") {
                    try await verifyPasteTarget()
                    exit(0)
                }
                if CommandLine.arguments.contains("--drag-paste-target") {
                    try await verifyDragPasteTarget()
                    exit(0)
                }
                if CommandLine.arguments.contains("--external-drag") {
                    try await verifyExternalDrag()
                    exit(0)
                }
                if CommandLine.arguments.contains("--external-paste") {
                    try await verifyExternalPaste()
                    exit(0)
                }
                if CommandLine.arguments.contains("--toast-surfaces") {
                    precondition(Keychain().isIsolated && !NSApp.isActive)
                    try await verifyToastSurfaces()
                    precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
                    print("Toast surfaces isActive=false, system Keychain operations=0")
                    exit(0)
                }
                if CommandLine.arguments.contains("--reveal-in-finder") {
                    try await verifyRevealInFinder()
                    exit(0)
                }
                if CommandLine.arguments.contains("--read-gate") {
                    try await verifyClipboardReadGate()
                    exit(0)
                }
                if CommandLine.arguments.contains("--detail-image-loading") {
                    try await verifyDetailImageLoading()
                    exit(0)
                }
                if CommandLine.arguments.contains("--detail-layout") {
                    try await verifyPreviewDetailLayout()
                    exit(0)
                }
                if CommandLine.arguments.contains("--links") {
                    try await verifyLinkPresentation()
                    exit(0)
                }
                if CommandLine.arguments.contains("--type-actions") {
                    try await verifyTypeSpecificActions()
                    exit(0)
                }
                let root = FileManager.default.temporaryDirectory.appending(path: "Asky-clipboard-\(UUID())")
                let app = try AppModel(root: root)
                let store = ClipboardStore(app.store)
                let text = ClipboardItem(kind: .text, text: "Paste anywhere, this is one example text", byteSize: 42,
                                         sourceApp: "Safari", contentHash: "short", createdAt: Date().addingTimeInterval(4))
                let image = NSImage(size: NSSize(width: 640, height: 360))
                image.lockFocus()
                NSGradient(starting: .systemBlue, ending: .systemTeal)?.draw(in: NSRect(x: 0, y: 0, width: 640, height: 360), angle: 35)
                NSColor.white.setFill()
                NSBezierPath(ovalIn: NSRect(x: 220, y: 80, width: 200, height: 200)).fill()
                image.unlockFocus()
                let path = root.appending(path: "fixture.tiff")
                try image.tiffRepresentation!.write(to: path)
                if CommandLine.arguments.contains("--chat-images") {
                    let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
                    let monitor = ClipboardMonitor(app: app)
                    monitor.start()
                    for fileOnly in [false, true] {
                        let original = root.appending(path: "img_v3_02167_827d327e.jpg")
                        try bitmap.representation(using: .jpeg, properties: [:])!.write(to: original)
                        NSPasteboard.general.clearContents()
                        if fileOnly {
                            NSPasteboard.general.writeObjects([original as NSURL])
                        } else {
                            NSPasteboard.general.setData(image.tiffRepresentation!, forType: .tiff)
                        }
                        NSPasteboard.general.setString(original.lastPathComponent, forType: .string)
                        let expectedCount = fileOnly ? 2 : 1
                        for _ in 0..<50 {
                            if store.recent(limit: 10).count == expectedCount { break }
                            try await Task.sleep(for: .milliseconds(100))
                        }
                        let items = store.recent(limit: 10)
                        precondition(items.count == expectedCount && items.allSatisfy { $0.kind == .image },
                                     "chat image plus filename must record an image")
                        let recorded = items.first!
                        try FileManager.default.removeItem(at: original)
                        precondition(recorded.thumbPath.flatMap(NSImage.init(contentsOfFile:)) != nil,
                                     "chat image must have a usable thumbnail")
                        precondition(ClipboardAccess.copy(recorded), "image must copy after source file removal")
                        let restored = NSBitmapImageRep(data: ClipboardAccess.snapshot().image!)!
                        precondition(restored.pixelsWide == bitmap.pixelsWide && restored.pixelsHigh == bitmap.pixelsHigh,
                                     "copy must restore image pixels instead of filename")
                        try await Task.sleep(for: .milliseconds(1200))
                        precondition(store.recent(limit: 10).count == expectedCount, "restore must not add a text row")
                    }
                    monitor.stop()
                    let controller = ClipboardController(app: app)
                    controller.suppressAutoDismiss = true
                    controller.show()
                    try await waitForSearch(controller)
                    try await Task.sleep(for: .milliseconds(500))
                    let view = application.windows.first { $0.title == "剪贴板历史" }!.contentView!
                    view.layoutSubtreeIfNeeded()
                    let capture = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                    view.cacheDisplay(in: view.bounds, to: capture)
                    try capture.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/clipboard-chat-images.png"))
                    print("Chat image monitoring, thumbnails, temporary-file survival and image copy passed")
                    application.terminate(nil)
                    return
                }
                let picture = ClipboardItem(kind: .image, filePath: path.path, byteSize: 1000, sourceApp: "Safari",
                                            contentHash: "picture", createdAt: Date().addingTimeInterval(3))
                try store.insert(text)
                try store.insert(picture)
                try store.insert(ClipboardItem(kind: .text, text: String(repeating: "完整文字可以滚动查看。\n", count: 60), byteSize: 2000,
                                               contentHash: "long", createdAt: Date().addingTimeInterval(2)))
                try store.insert(ClipboardItem(kind: .text, text: "Another clipboard card", byteSize: 22, contentHash: "fourth"))
                if CommandLine.arguments.contains("--colors") {
                    for (input, expected) in [("#f80", "#FF8800"), (" #aBcD\n", "#AABBCCDD"),
                                              ("#123456", "#123456"), ("#12345678", "#12345678"),
                                              ("rgb(255, 147, 23)", "#FF9317"), ("RGB(100% 0% 0% / 50%)", "#FF000080"),
                                              ("rgba(255, 0, 0, .5)", "#FF000080"), ("rgb(1e2 0 0)", "#640000"),
                                              ("hsl(120, 100%, 50%)", "#00FF00"), ("hsla(240 100% 50% / .5)", "#0000FF80"),
                                              ("hsl(-.5turn 100% 50%)", "#00FFFF"), ("hsl(200grad 100% 50%)", "#00FFFF"),
                                              ("oklch(62.7955% 0.257683 29.2338)", "#FF0000"),
                                              ("oklch(62.7955% 64.42075% 29.2338 / 50%)", "#FF000080")] {
                        let original = ClipboardItem(kind: .text, text: input, byteSize: input.utf8.count, contentHash: input)
                        let parsed = ClipboardColor(item: original)
                        precondition(parsed?.hex == expected, "Wrong color for \(input): \(parsed?.hex ?? "nil")")
                        precondition(parsed?.text == input && original.text == input, "Preview must preserve original notation")
                    }
                    for input in ["hello #ff8800", "#12345", "#gg8800", "FF9317", "34C467", "123456", "12345678",
                                  "f80", "abcd", "#１２３", "rgb(nan 0 0)", "rgb(inf 0 0)", "rgb(0xFF 0 0)",
                                  "rgb(255,,0,0)", "rgb(255 0 / .5)", "rgb(255 0 0 .5)", "rgb(1,2,3 / .5)",
                                  "hsl(120 100 50)", "hsl(120% 100% 50%)", "oklch(50%, .1, 20)",
                                  "rgb(255 0 0) extra", "red", String(repeating: " ", count: 2049) + "#fff"] {
                        precondition(ClipboardColor(item: ClipboardItem(kind: .text, text: input, byteSize: input.utf8.count, contentHash: input)) == nil,
                                     "Must stay plain text: \(input.prefix(100))")
                    }
                    precondition(ClipboardColor(item: ClipboardItem(kind: .file, text: "#FF8800", byteSize: 7, contentHash: "file-color")) == nil)
                    _ = try store.delete(ids: store.recent(limit: 20).map(\.id))
                    for value in ["rgb(255, 147, 23)", "hsl(120 100% 50%)", "oklch(62.7955% .257683 29.2338)", "FF9317", "#FFFFFF", "#000000", "#48A0FF80", "ordinary text"] {
                        try store.insert(ClipboardItem(kind: .text, text: value, byteSize: value.utf8.count, sourceApp: "Asky", contentHash: value))
                    }
                }
                let fileTest = CommandLine.arguments.contains("--files")
                let fileURLs = [root.appending(path: "复制文件.txt"), root.appending(path: "second.pdf")]
                if fileTest {
                    _ = try store.delete(ids: store.recent(limit: 20).map(\.id))
                    for url in fileURLs { try Data("real file: \(url.lastPathComponent)".utf8).write(to: url) }
                    let monitor = ClipboardMonitor(app: app)
                    monitor.start()
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects(fileURLs.map { $0 as NSURL })
                    NSPasteboard.general.setString("复制文件.txt\nsecond.pdf", forType: .string)
                    for _ in 0..<30 {
                        if store.recent(limit: 1).first?.kind == .file { break }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    monitor.stop()
                    let recorded = store.recent(limit: 1).first!
                    precondition(recorded.kind == .file && recorded.filePaths == fileURLs.map(\.path), "monitor must prioritize complete file selection")
                    monitor.start()
                    precondition(ClipboardAccess.copy(recorded), "file selection must copy")
                    precondition(ClipboardAccess.snapshot().fileURLs == fileURLs, "copy must restore all URLs")
                    try await Task.sleep(for: .milliseconds(1200))
                    monitor.stop()
                    let afterRestore = store.recent(limit: 1).first!
                    precondition(afterRestore.id == recorded.id && afterRestore.createdAt == recorded.createdAt &&
                        afterRestore.sourceApp == recorded.sourceApp && afterRestore.sourceBundleID == recorded.sourceBundleID,
                        "restoring history must not overwrite source metadata or reorder the card")
                }
                let controller = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
                let dragPreview = CommandLine.arguments.contains("--drag-preview")
                let dragTest = CommandLine.arguments.contains("--drag") || fileTest
                if CommandLine.arguments.contains("--preview") || CommandLine.arguments.contains("--layouts") || dragPreview || dragTest { controller.suppressAutoDismiss = true }
                let hiddenPanel = defaultRun ? controller.preparePanel() : nil
                if !defaultRun { controller.show() }
                try await waitForSearch(controller)
                if !CommandLine.arguments.contains("--preview"), !dragPreview { controller.suppressAutoDismiss = true }
                try await Task.sleep(for: .milliseconds(400))
                @MainActor func panel() -> NSWindow { hiddenPanel ?? application.windows.first { $0.title == "剪贴板历史" }! }
                @MainActor func shellFrame() -> NSRect { panel().frame }
                if let screen = panel().screen {
                    precondition(shellFrame().width == min(750, screen.visibleFrame.width - 32),
                                 "Clipboard must open at 750 pt within the available screen width")
                }
                @MainActor func snapshot(_ window: NSWindow, _ name: String) throws {
                    if CommandLine.arguments.contains("--video-preview") || name.hasPrefix("layout-actions-") {
                        // AVPlayer renders in a composited layer, absent from cacheDisplay bitmaps.
                        let capture = Process()
                        capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
                        capture.arguments = ["-x", "-l", String(window.windowNumber), "build/clipboard-\(name).png"]
                        try capture.run()
                        capture.waitUntilExit()
                        precondition(capture.terminationStatus == 0)
                        return
                    }
                    let view = window.contentView!
                    view.layoutSubtreeIfNeeded()
                    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/clipboard-\(name).png"))
                }
                if CommandLine.arguments.contains("--search-only") {
                    controller.updateLayout()
                    for word in ["img", "txt", "vid", "file", "src"] {
                        let literal = ClipboardItem(kind: .text, text: "\(word) literal sample", byteSize: 20,
                                                    contentHash: "literal-\(word)-list")
                        try store.insert(literal)
                        controller.query = word + " literal"
                        try await waitForSearch(controller)
                        precondition(controller.query == word + " literal")
                        precondition(controller.items.contains { $0.id == literal.id }, "former commands search as literal text")
                        controller.query = word
                        try await waitForSearch(controller)
                        precondition(controller.items.contains { $0.id == literal.id }, "bare keywords show history results")
                    }
                    controller.query = "\(picture.imageTitle) Safari"
                    try await waitForSearch(controller)
                    precondition(!controller.items.contains { $0.id == picture.id }, "source app metadata must not match")
                    for query in [String(picture.imageTitle.prefix(4)), String(picture.imageTitle.prefix(10)),
                                  picture.imageTitle] {
                        controller.query = query
                        try await waitForSearch(controller)
                        precondition(controller.items.contains { $0.id == picture.id },
                                     "image names must be searchable by year and partial/full timestamp")
                    }
                    try await Task.sleep(for: .milliseconds(250))
                    try snapshot(panel(), "image-name-search-list")
                    controller.query = ""
                    try await waitForSearch(controller)
                    try await Task.sleep(for: .milliseconds(250))
                    try snapshot(panel(), "search-only-list")
                    controller.query = "img literal"
                    try await waitForSearch(controller)
                    controller.escape()
                    precondition(!controller.isVisible, "Escape closes clipboard without a type scope")
                    controller.show()
                    try await waitForSearch(controller)
                    precondition(controller.query.isEmpty && !controller.items.isEmpty)
                    controller.hide()
                    print("Clipboard search-only passed: list layout, literal keywords, Escape and reopen")
                    application.terminate(nil)
                    return
                }
                if CommandLine.arguments.contains("--colors") {
                    for appearance in ["light", "dark"] {
                        app.preferences.appearance = appearance
                        controller.updateLayout()
                        controller.query = "rgb(255, 147, 23)"
                        try await waitForSearch(controller)
                        try await Task.sleep(for: .milliseconds(350))
                        try snapshot(panel(), "color-\(appearance)-list")
                    }
                    print("Color parsing, non-color rejection, list previews passed")
                    application.terminate(nil)
                    return
                }
                if CommandLine.arguments.contains("--video-preview") {
                    let url = URL(filePath: ProcessInfo.processInfo.environment["ASKY_CLIPBOARD_VIDEO_FIXTURE"]!)
                    let movie = ClipboardItem(kind: .file, text: url.lastPathComponent, filePath: url.path,
                        filePaths: [url.path], byteSize: 220, sourceApp: "微信", contentHash: "movie")
                    try store.insert(movie)
                    controller.query = url.lastPathComponent
                    try await waitForSearch(controller)
                    precondition(controller.selectedItem?.id == movie.id)
                    @MainActor func previews(in view: NSView) -> [AVPlayerView] {
                        (view as? AVPlayerView).map { [$0] } ?? view.subviews.flatMap { previews(in: $0) }
                    }
                    @MainActor func verifyControlInsets(_ preview: AVPlayerView) async throws {
                        @MainActor func glass(in view: NSView) -> NSView? {
                            if view is NSGlassEffectView, view.bounds.width > 100, view.bounds.height >= 40 { return view }
                            return view.subviews.lazy.compactMap { glass(in: $0) }.first
                        }
                        let center = preview.window!.convertPoint(toScreen: preview.convert(
                            NSPoint(x: preview.bounds.midX, y: preview.bounds.midY), to: nil))
                        CGWarpMouseCursorPosition(CGPoint(x: center.x, y: NSScreen.screens[0].frame.maxY - center.y))
                        preview.mouseEntered(with: NSEvent.mouseEvent(with: .mouseMoved, location: .zero,
                            modifierFlags: [], timestamp: 0, windowNumber: preview.window!.windowNumber,
                            context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
                        let windowFrame = preview.window!.frame
                        let playerFrame = preview.convert(preview.bounds, to: nil)
                        @MainActor final class Frames {
                            var firstControlsFrame: NSRect?
                            var count = 0
                        }
                        let frames = Frames()
                        // Sample after the player's pre-display layout observer,
                        // rather than midway through AVKit's asynchronous updates.
                        let observer = CFRunLoopObserverCreateWithHandler(nil,
                            CFRunLoopActivity.beforeWaiting.rawValue, true, 1000) { _, _ in
                            MainActor.assumeIsolated {
                                precondition(preview.window!.frame == windowFrame &&
                                    preview.convert(preview.bounds, to: nil) == playerFrame,
                                    "hover window and video must not move when controls appear")
                                if let surface = glass(in: preview) {
                                    let frame = preview.convert(surface.bounds, from: surface)
                                    if let first = frames.firstControlsFrame {
                                        precondition(abs(frame.minY - first.minY) < 0.5,
                                            "controls must not jump between displayed frames")
                                    } else { frames.firstControlsFrame = frame }
                                    frames.count += 1
                                }
                            }
                        }
                        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
                        try await Task.sleep(for: .milliseconds(400))
                        CFRunLoopObserverInvalidate(observer)
                        precondition(frames.count > 0, "must sample displayed playback controls")
                        preview.layoutSubtreeIfNeeded()
                        guard let surface = glass(in: preview) else {
                            preconditionFailure("native floating controls must have a glass surface")
                        }
                        let frame = preview.convert(surface.bounds, from: surface)
                        let left = frame.minX - preview.bounds.minX
                        let right = preview.bounds.maxX - frame.maxX
                        let bottom = preview.isFlipped ? preview.bounds.maxY - frame.maxY : frame.minY - preview.bounds.minY
                        precondition(abs(left - right) < 1 && abs(left - bottom) < 1,
                            "floating controls must have equal left/right/bottom gaps: \(left), \(right), \(bottom)")
                        print("Video control gaps: \(left), \(right), \(bottom) pt")
                    }
                    controller.updateLayout()
                    try await Task.sleep(for: .seconds(3))
                    let listPreview = previews(in: panel().contentView!)
                    precondition(listPreview.count == 1 && (listPreview[0].player?.currentItem?.asset as? AVURLAsset)?.url == url)
                    let player = listPreview[0].player!
                    precondition(player.currentItem?.status == .readyToPlay && player.rate == 0)
                    player.play()
                    try await Task.sleep(for: .milliseconds(600))
                    precondition(player.currentTime().seconds > 0.1, "video playback must advance")
                    player.pause()
                    precondition(listPreview[0].bounds.height > 100)
                    let listSize = listPreview[0].bounds.size
                    precondition(listSize.height > 200, "list video must fill the preview height before controls appear")
                    try await verifyControlInsets(listPreview[0])
                    try await Task.sleep(for: .seconds(2))
                    precondition(listPreview[0].bounds.size == listSize,
                        "floating controls must not change the list video size")
                    print("Stable list video size: \(listSize)")
                    try snapshot(panel(), "video-list")
                    controller.query = "Another"
                    try await waitForSearch(controller)
                    try await Task.sleep(for: .milliseconds(300))
                    precondition(previews(in: panel().contentView!).isEmpty && player.currentItem == nil,
                        "switching selection removes movie preview and releases its asset")
                    controller.query = url.lastPathComponent
                    try await waitForSearch(controller)
                    controller.copySelection()
                    try await waitForSearch(controller)
                    precondition(ClipboardAccess.snapshot().fileURLs == [url], "video copies as original file")
                    controller.hide()
                    print("Video list previews, selection switching, dismissal and original-file copy passed")
                    application.terminate(nil)
                    return
                }

                if CommandLine.arguments.contains("--floating-actions") {
                    for index in 0..<24 {
                        try store.insert(ClipboardItem(kind: .text, text: "Floating actions row \(index + 1)",
                            byteSize: 24, contentHash: "floating-\(index)",
                            createdAt: Date().addingTimeInterval(Double(100 - index))))
                    }
                    controller.refresh()
                    try await waitForSearch(controller)
                    controller.updateLayout()
                    controller.suppressAutoDismiss = true
                    panel().makeFirstResponder(nil)
                    panel().ignoresMouseEvents = true
                    for appearance in ["light", "dark"] {
                        app.preferences.appearance = appearance
                        controller.selection = 0
                        try await Task.sleep(for: .milliseconds(400))
                        for position in ["top", "last"] {
                            if position == "last" {
                                controller.moveSelection(controller.items.count - 1)
                                try await Task.sleep(for: .milliseconds(400))
                            }
                            let capture = Process()
                            capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
                            capture.arguments = ["-x", "-l", String(panel().windowNumber),
                                "build/clipboard-floating-\(appearance)-\(position).png"]
                            try capture.run()
                            capture.waitUntilExit()
                            precondition(capture.terminationStatus == 0)
                        }
                    }
                    print("Floating clipboard actions captured in light/dark at the top and final selection")
                    controller.hide()
                    application.terminate(nil)
                    return
                }
                if CommandLine.arguments.contains("--layouts") {
                    let legacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
                    let savedCards = try JSONDecoder().decode(SettingsPreferences.self,
                        from: Data(#"{"clipboardLayout":"cards","appearance":"dark"}"#.utf8))
                    precondition(savedCards.appearance == "dark", "retired layout must not discard other preferences")
                    let encoded = try JSONEncoder().encode(savedCards)
                    precondition(!String(decoding: encoded, as: UTF8.self).contains("clipboardLayout"))
                    precondition(legacy.appearance == "system")
                    precondition(panel().frame.height == LauncherLayout.expandedHeight)
                    // Layout callbacks run directly; isolate them from concurrent desktop input.
                    panel().makeFirstResponder(nil)
                    panel().resignKey()
                    panel().ignoresMouseEvents = true
                    controller.query = ""
                    try await waitForSearch(controller)
                    controller.selection = 1
                    let selectedID = controller.selectedItem!.id
                    controller.updateLayout()
                    try await Task.sleep(for: .milliseconds(400))
                    precondition(controller.selectedItem?.id == selectedID && panel().frame.height == LauncherLayout.expandedHeight)
                    guard let glass = panel().contentView as? GlassSurfaceView else {
                        preconditionFailure("clipboard list must use the search shell's AppKit glass")
                    }
                    precondition(glass.style == .regular && glass.tintColor == nil && panel().hasShadow)
                    try snapshot(panel(), "layout-list-image")
                    controller.selection = 2
                    try await Task.sleep(for: .milliseconds(200))
                    try snapshot(panel(), "layout-list-text")
                    // Exercise the rendered row mouse surface and the search field's Return delegate.
                    @MainActor func descendants<T: NSView>(_ view: NSView, of type: T.Type) -> [T] {
                        (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, of: type) }
                    }
                    controller.selection = controller.items.firstIndex { $0.contentHash == "long" }!
                    try await Task.sleep(for: .milliseconds(300))
                    let detailScroll = descendants(panel().contentView!, of: NSScrollView.self)
                        .first { $0.bounds.width > 300 }!
                    let viewport = detailScroll.convert(detailScroll.bounds, to: panel().contentView!)
                    precondition(abs(viewport.maxX - panel().contentView!.bounds.maxX) < 1,
                                 "text scroll viewport must reach the right pane edge")
                    let document = detailScroll.documentView!
                    precondition(document.bounds.height > detailScroll.contentSize.height,
                                 "long text must remain scrollable")
                    detailScroll.flashScrollers()
                    try await Task.sleep(for: .milliseconds(120))
                    try snapshot(panel(), "layout-list-long-text-scroller")
                    let scrollerCapture = Process()
                    scrollerCapture.executableURL = URL(filePath: "/usr/sbin/screencapture")
                    scrollerCapture.arguments = ["-x", "-l", String(panel().windowNumber),
                                                "build/clipboard-layout-list-long-text-native.png"]
                    try scrollerCapture.run()
                    scrollerCapture.waitUntilExit()
                    precondition(scrollerCapture.terminationStatus == 0)
                    detailScroll.contentView.scroll(to: NSPoint(x: 0, y: 120))
                    detailScroll.reflectScrolledClipView(detailScroll.contentView)
                    precondition(detailScroll.contentView.bounds.minY > 0, "long text must scroll")
                    let rows = descendants(panel().contentView!, of: ClipboardCardMouseView.self)
                    precondition(!rows.isEmpty)
                    controller.status = nil
                    let down = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
                        timestamp: 0, windowNumber: panel().windowNumber, context: nil, eventNumber: 0,
                        clickCount: 1, pressure: 1)!
                    let up = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [],
                        timestamp: 0, windowNumber: panel().windowNumber, context: nil, eventNumber: 0,
                        clickCount: 1, pressure: 0)!
                    let beforeClick = NSPasteboard.general.changeCount
                    rows[0].mouseDown(with: down)
                    rows[0].mouseUp(with: up)
                    precondition(controller.selectedItem?.id == controller.items[0].id)
                    precondition(NSPasteboard.general.changeCount == beforeClick && controller.status == nil,
                                 "single click must only select the row")
                    let expectedCopyText = controller.items[0].text
                    let doubleUp = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [],
                        timestamp: 0, windowNumber: panel().windowNumber, context: nil, eventNumber: 0,
                        clickCount: 2, pressure: 0)!
                    rows[0].mouseDown(with: down)
                    rows[0].mouseUp(with: doubleUp)
                    precondition(NSPasteboard.general.string(forType: .string) == expectedCopyText,
                                 "double click must copy the selected row")
                    precondition(!controller.isVisible,
                                 "double click copy must immediately dismiss the clipboard window")
                    precondition(WindowRoomHUD.shared.current == StatusToast(message: NSLocalizedString("已复制", comment: ""), kind: .success)
                                 && WindowRoomHUD.shared.isVisible
                                 && WindowRoomHUD.shared.toastWindow.parent == nil,
                                 "double click copy must present the standalone screen-bottom green HUD toast")
                    WindowRoomHUD.shared.dismiss()
                    controller.show()
                    try await waitForSearch(controller)
                    panel().makeFirstResponder(nil)
                    panel().resignKey()
                    panel().ignoresMouseEvents = true
                    @MainActor func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
                        panel().sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                            timestamp: 0, windowNumber: panel().windowNumber, context: nil,
                            characters: code == 40 ? "k" : "", charactersIgnoringModifiers: code == 40 ? "k" : "",
                            isARepeat: false, keyCode: code)!)
                    }
                    let targetID = controller.selectedItem!.id
                    key(35, [.option, .command])
                    precondition(controller.selectedItem?.id == targetID && controller.selectedItem?.pinned == false,
                                 "removed pin shortcut must not change the record")
                    precondition(controller.actionKinds == [.preview, .copy, .delete, .clearAll],
                                 "More offers Preview, Copy, Delete and Clear All")
                    key(40, .command)
                    try await Task.sleep(for: .milliseconds(200))
                    precondition(controller.isActionsMenuPresented)
                    let shellFrame = panel().frame
                    let editor = panel().firstResponder
                    precondition(!(panel().childWindows ?? []).contains { $0.isVisible && abs($0.frame.width - LauncherLayout.searchableActionsMenuWidth) < 1 },
                                 "More must share the main window instead of opening a child window")
                    precondition(panel().contentView!.bounds.contains(controller.actionsMenuFrame), "menu must fit inside the shell")
                    try snapshot(panel(), "layout-actions-menu")
                    for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                        panel().appearance = NSAppearance(named: appearance)
                        try await Task.sleep(for: .milliseconds(220))
                        try snapshot(panel(), "layout-actions-menu-\(name)")
                        key(53)
                        try await Task.sleep(for: .milliseconds(220))
                        precondition(!controller.isActionsMenuPresented && panel().frame == shellFrame)
                        precondition(panel().firstResponder === editor, "closing More must preserve search focus")
                        try snapshot(panel(), "layout-actions-footer-\(name)")
                        key(40, .command)
                        try await Task.sleep(for: .milliseconds(220))
                    }
                    panel().appearance = nil
                    if CommandLine.arguments.contains("--more-motion") {
                        let recording = Process()
                        recording.executableURL = URL(filePath: "/usr/sbin/screencapture")
                        let path = "build/clipboard-more-morph-\(UUID()).mov"
                        recording.arguments = ["-x", "-v", "-V", "4", "-l", String(panel().windowNumber), path]
                        try recording.run()
                        try await Task.sleep(for: .milliseconds(700))
                        key(53)
                        try await Task.sleep(for: .milliseconds(900))
                        key(40, .command)
                        try await Task.sleep(for: .milliseconds(900))
                        key(53)
                        try await Task.sleep(for: .milliseconds(900))
                        key(40, .command)
                        while recording.isRunning { try await Task.sleep(for: .milliseconds(100)) }
                        precondition(recording.terminationStatus == 0)
                        print("Clipboard More morph recording: \(path)")
                    }
                    // Appearance snapshots may let pointer hover choose a menu row.
                    controller.actionSelection = 1
                    key(125)
                    precondition(controller.actionSelection == 2, "menu must select Delete after moving down")
                    key(53)
                    precondition(!controller.isActionsMenuPresented && controller.isVisible, "Escape only closes the menu")
                    key(40, .command)
                    key(40, .command)
                    precondition(!controller.isActionsMenuPresented, "Cmd K toggles the menu")
                    key(40, .command)
                    controller.query = "Another"
                    try await waitForSearch(controller)
                    precondition(!controller.isActionsMenuPresented)
                    key(40, .command)
                    key(125)
                    key(125)
                    key(36)
                    precondition(controller.items.isEmpty && !controller.isActionsMenuPresented)
                    key(40, .command)
                    precondition(!controller.isActionsMenuPresented, "empty results have no actions")
                    try store.insert(ClipboardItem(kind: .text, text: "Another clipboard card", byteSize: 22, contentHash: "replacement"))
                    controller.refresh()
                    try await waitForSearch(controller)
                    controller.query = "Another"
                    try await waitForSearch(controller)
                    try await Task.sleep(for: .milliseconds(200))
                    controller.status = nil
                    NSPasteboard.general.clearContents()
                    // Exercise Return through the panel's actual event routing.
                    key(36)
                    precondition(NSPasteboard.general.string(forType: .string) == nil,
                                 "Return without an input must leave the clipboard untouched")
                    precondition(controller.status == nil && controller.isVisible && !controller.hasPasteTarget,
                                 "Return without a target must leave the list open without pasting")
                    key(36, .command)
                    let expectedCopiedToast = StatusToast(message: NSLocalizedString("已复制", comment: ""), kind: .success)
                    precondition(!controller.isVisible,
                                 "Cmd Return must immediately dismiss the clipboard panel after copying")
                    precondition(controller.status == expectedCopiedToast
                                 && WindowRoomHUD.shared.current == expectedCopiedToast,
                                 "Cmd Return must present the green copied HUD toast")
                    try await Task.sleep(for: .milliseconds(200))
                    let toast = WindowRoomHUD.shared.toastWindow
                    precondition(toast.isVisible && toast.parent == nil,
                                 "copy toast must stay visible as a standalone screen-bottom HUD after panel dismissal")
                    if let screen = toast.screen ?? NSScreen.main {
                        precondition(abs(toast.frame.minY - (screen.visibleFrame.minY + 48)) <= 2,
                                     "copy toast must sit 48 pt above the screen bottom visibleFrame")
                    }
                    try snapshot(toast, "layout-list-copy-toast")
                    try await Task.sleep(for: .milliseconds(1200))
                    controller.show(query: "Another")
                    try await waitForSearch(controller)
                    panel().makeFirstResponder(nil)
                    panel().resignKey()
                    panel().ignoresMouseEvents = true
                    try snapshot(panel(), "layout-list-copy")
                    controller.copySelection()
                    precondition(!controller.isVisible && NSPasteboard.general.string(forType: .string) == "Another clipboard card",
                                 "copySelection must copy and close immediately")
                    try await Task.sleep(for: .milliseconds(1400))
                    precondition(WindowRoomHUD.shared.current == expectedCopiedToast && toast.isVisible,
                                 "repeated copies must restart the standalone HUD toast lifetime")
                    try await Task.sleep(for: .milliseconds(1300))
                    precondition(controller.status == nil && WindowRoomHUD.shared.current == nil && !toast.isVisible,
                                 "standalone HUD toast must disappear automatically after its duration")
                    controller.show(query: "Another")
                    try await waitForSearch(controller)
                    precondition(controller.items.count == 1)
                    try snapshot(panel(), "layout-list")
                    print("Clipboard list selection, filtering, copy and More passed")
                    if CommandLine.arguments.contains("--layout-preview") {
                        try await Task.sleep(for: .seconds(300))
                    }
                    controller.hide()
                    app.settingsTab = SettingsPage.clipboard.rawValue
                    let settingsWindow = SettingsWindow.make(app: app)
                    settingsWindow.makeKeyAndOrderFront(nil)
                    try await Task.sleep(for: .milliseconds(500))
                    @MainActor func scrollToClipboard(_ view: NSView) {
                        if let scroll = view as? NSScrollView, scroll.frame.width > 300,
                           let document = scroll.documentView {
                            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, document.bounds.height - scroll.contentSize.height)))
                            scroll.reflectScrolledClipView(scroll.contentView)
                        }
                        for child in view.subviews { scrollToClipboard(child) }
                    }
                    scrollToClipboard(settingsWindow.contentView!)
                    try await Task.sleep(for: .milliseconds(200))
                    try snapshot(settingsWindow, "layout-settings")
                    settingsWindow.orderOut(nil)
                    application.terminate(nil)
                    return
                }
                if dragPreview || dragTest {
                    // Keep the initial launch stable, then enable the real unpinned outside-click observer.
                    panel().makeKey()
                    controller.suppressAutoDismiss = false
                }
                if dragTest {
                    let externalPoint = ProcessInfo.processInfo.environment["ASKY_CLIPBOARD_DROP_POINT"]?
                        .split(separator: ",").compactMap { Double($0) }
                    let draggingImage = ProcessInfo.processInfo.environment["ASKY_CLIPBOARD_DRAG_IMAGE"] == "1"
                    let screen = panel().screen!.visibleFrame
                    let destination = NSWindow(contentRect: NSRect(x: screen.minX + 24, y: screen.minY + 24,
                        width: 240, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
                    destination.title = "Clipboard drag destination"
                    let fileReceiver = ClipboardFileDropReceiver(frame: NSRect(x: 0, y: 0, width: 240, height: 160))
                    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 160))
                    editor.isRichText = false
                    destination.contentView = fileTest ? fileReceiver : editor
                    if externalPoint == nil { destination.orderFrontRegardless() }
                    controller.suppressAutoDismiss = false
                    panel().level = .popUpMenu
                    panel().makeKeyAndOrderFront(nil)
                    try await Task.sleep(for: .milliseconds(200))
                    func mouse(_ type: CGEventType, _ point: NSPoint) {
                        let location = CGPoint(x: point.x, y: NSScreen.screens[0].frame.maxY - point.y)
                        CGWarpMouseCursorPosition(location)
                        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location,
                            mouseButton: .left)
                        event?.flags = []
                        event?.post(tap: .cghidEventTap)
                    }
                    @MainActor func dragCards(_ view: NSView) -> [ClipboardCardMouseView] {
                        if let card = view as? ClipboardCardMouseView { return [card] }
                        return view.subviews.flatMap(dragCards)
                    }
                    let sourceCards = dragCards(panel().contentView!).sorted {
                        $0.convert(.zero, to: nil).x < $1.convert(.zero, to: nil).x
                    }
                    let sourceCard = sourceCards[draggingImage ? 1 : 0]
                    let sourceRect = panel().convertToScreen(sourceCard.convert(sourceCard.bounds, to: nil))
                    let start = NSPoint(x: sourceRect.midX, y: sourceRect.midY)
                    let end: NSPoint
                    if let externalPoint {
                        precondition(externalPoint.count == 2, "ASKY_CLIPBOARD_DROP_POINT must be screen x,y")
                        end = NSPoint(x: externalPoint[0], y: NSScreen.screens[0].frame.maxY - externalPoint[1])
                    } else {
                        end = destination.convertToScreen(NSRect(x: 40, y: 80, width: 1, height: 1)).origin
                    }
                    let clipboardChangeBeforeDrag = ClipboardAccess.changeCount
                    mouse(.leftMouseDown, start)
                    try await Task.sleep(for: .milliseconds(150))
                    for step in 1...30 {
                        let progress = CGFloat(step) / 30
                        mouse(.leftMouseDragged, NSPoint(x: start.x + (end.x - start.x) * progress,
                            y: start.y + (end.y - start.y) * progress))
                        try await Task.sleep(for: .milliseconds(30))
                    }
                    try await Task.sleep(for: .milliseconds(150))
                    mouse(.leftMouseUp, end)
                    for _ in 0..<150 {
                        if !controller.isDragging { break }
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    try await Task.sleep(for: .milliseconds(500))
                    if externalPoint != nil {
                        print("External drop clipboard matches fixture:", NSPasteboard.general.string(forType: .string) == text.text)
                        try await Task.sleep(for: .seconds(3))
                    }
                    if externalPoint == nil {
                        precondition(ClipboardAccess.changeCount == clipboardChangeBeforeDrag,
                            "dragging must leave the system clipboard unchanged")
                        if fileTest {
                            precondition(fileReceiver.urls == fileURLs, "native destination must receive every original URL")
                            for url in fileReceiver.urls {
                                let received = try Data(contentsOf: url)
                                precondition(received == Data("real file: \(url.lastPathComponent)".utf8))
                            }
                        } else {
                            precondition(editor.string == text.text, "native text destination must receive the card contents")
                        }
                    }
                    if panel().isVisible {
                        fputs("Drag not accepted: source=\(start), destination=\(end), status=\(controller.status?.message ?? "none")\n", stderr)
                    }
                    precondition(!panel().isVisible, "accepted unpinned drag must close the source panel")
                    destination.orderOut(nil)
                    try? FileManager.default.removeItem(at: root)
                    if fileTest { print("File monitor, history copy, real mouse multi-file drag and destination byte readback passed") }
                    print(externalPoint == nil ? "Clipboard real mouse drag, destination text and unpinned panel dismissal passed"
                        : "External destination accepted the clipboard drag; verify destination contents separately")
                    exit(0)
                }


                // Direct-callback regressions must not consume concurrent desktop keyboard/pointer input.
                panel().makeFirstResponder(nil)
                panel().resignKey()
                panel().ignoresMouseEvents = true
                controller.query = ""
                try await waitForSearch(controller)
                var settingsOpened = 0
                app.onOpenSettings = { settingsOpened += 1 }
                let comma = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                            timestamp: 0, windowNumber: panel().windowNumber,
                                            context: nil, characters: ",", charactersIgnoringModifiers: ",",
                                            isARepeat: false, keyCode: 43)!
                panel().sendEvent(comma)
                precondition(settingsOpened == 1, "clipboard Cmd-comma must reach Settings")
                let launcher = LauncherPanel()
                launcher.onOpenSettings = { settingsOpened += 1 }
                launcher.sendEvent(comma)
                precondition(settingsOpened == 2, "launcher Cmd-comma must reach Settings")
                let modifiedComma = NSEvent.keyEvent(with: .keyDown, location: .zero,
                    modifierFlags: [.command, .shift], timestamp: 0, windowNumber: 0, context: nil,
                    characters: "<", charactersIgnoringModifiers: ",", isARepeat: false, keyCode: 43)!
                precondition(!launcher.actionPreferences().shortcut(.settings).matches(modifiedComma),
                             "extra modifiers must not open Settings")
                if CommandLine.arguments.contains("--settings-shortcut") {
                    controller.hide()
                    try? FileManager.default.removeItem(at: root)
                    print("Launcher and clipboard Cmd-comma event routing passed")
                    exit(0)
                }
                precondition(controller.items.count == 4)
                precondition(panel().frame.height == LauncherLayout.expandedHeight && panel().hasShadow, "panel is exactly the shadowed glass shell")
                precondition(controller.selection == 0, "first row is selected by default")
                controller.moveSelection(1)
                precondition(controller.selection == 1)
                controller.moveSelection(-5)
                precondition(controller.selection == 0)
                let notes = await ClipboardAccess.sourceIcon(bundleID: "com.apple.Notes", name: "备忘录")
                precondition(notes != nil, "bundle ID resolves icons for apps that are not running")
                panel().makeFirstResponder(nil)
                for appearance in ["light", "dark"] {
                    controller.query = ""
                    try await waitForSearch(controller)
                    app.preferences.appearance = appearance
                    try await Task.sleep(for: .milliseconds(250))
                    try snapshot(panel(), appearance)
                }
                controller.query = "example"
                try await waitForSearch(controller)
                precondition(controller.items.count == 1 && controller.items.first?.id == text.id)
                controller.query = ""
                try await waitForSearch(controller)
                controller.hide()
                if let hiddenPanel { precondition(!hiddenPanel.isVisible && !NSApp.isActive) }
                try? FileManager.default.removeItem(at: root)
                print("Clipboard list selection, search and appearance passed")
                application.terminate(nil)
            } catch { fputs("Clipboard regression failed: \(error)\n", stderr); exit(1) }
        }
        application.run()
    }

    private static func waitForSearch(_ controller: ClipboardController) async throws {
        let deadline = Date().addingTimeInterval(10)
        while controller.isLoading, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        precondition(!controller.isLoading, "Background clipboard search timed out")
    }

    private static func verifyPreviewAndPolling() async throws {
        let hex = "#FF573380"
        let swatch = ClipboardItem(kind: .text, text: hex, byteSize: hex.utf8.count, contentHash: hex)
        guard case .color(let color, _, let originalText) = ClipboardController.previewPayload(for: swatch, file: .text(hex)) else {
            preconditionFailure("Clipboard color must open a swatch")
        }
        precondition(color.alpha == 128 && color.formatted(.hex) == "#FF5733" && originalText == hex)
        let limit = ClipboardTextPreview.byteLimit
        let large = String(repeating: "x", count: ClipboardMonitor.maxTextBytes)
        let preview = ClipboardTextPreview.bounded(large)
        precondition(preview.utf8.count == limit && preview.hasSuffix("…"))
        let boundary = String(repeating: "x", count: limit)
        precondition(ClipboardTextPreview.bounded(boundary) == boundary)
        let unicode = String(repeating: "📝", count: limit)
        let clipped = ClipboardTextPreview.bounded(unicode)
        precondition(clipped.utf8.count <= limit && !clipped.contains("�") && clipped.hasSuffix("…"))
        let combining = "a" + String(repeating: "\u{301}", count: limit)
        precondition(ClipboardTextPreview.bounded(combining).utf8.count <= limit)

        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-poll-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let item = ClipboardItem(kind: .text, text: large, byteSize: large.utf8.count, contentHash: "large")
        precondition(ClipboardAccess.copy(item, to: board) && board.string(forType: .string) == large)
        let store = app.clipboardStore
        try store.insert(item)
        let previewController = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
        previewController.refresh()
        try await waitForSearch(previewController)
        let row = previewController.items[0]
        precondition(row.isTextPreview && row.text == preview && row.byteSize == large.utf8.count)
        let original = row.original(in: store)!
        precondition(ClipboardInformationModel(item: original).characterCount == large.count)
        precondition(ClipboardAccess.copy(original, to: board) && board.string(forType: .string) == large)
        precondition(ClipboardAccess.dragItem(for: original)?.string(forType: .string) == large)
        try store.delete(ids: [item.id])
        precondition(row.original(in: store) == nil)
        previewController.hide()
        let monitor = ClipboardMonitor(app: app, pasteboard: board)
        func expectInterval(_ expected: TimeInterval?) async throws {
            for _ in 0..<100 where monitor.pollingInterval != expected {
                try await Task.sleep(for: .milliseconds(10))
            }
            precondition(monitor.pollingInterval == expected)
        }
        app.settings.clipboardEnabled = false
        monitor.start()
        precondition(monitor.pollingInterval == nil)
        board.clearContents()
        board.setString("disabled", forType: .string)
        app.settings.clipboardEnabled = true
        try await expectInterval(0.75)
        monitor.poll(pasteboard: board, now: Date().addingTimeInterval(31))
        precondition(monitor.pollingInterval == 2)
        monitor.resume()
        precondition(monitor.pollingInterval == 0.75)
        monitor.poll(pasteboard: board, now: Date().addingTimeInterval(31))
        board.clearContents()
        board.setString("active", forType: .string)
        monitor.poll(pasteboard: board)
        precondition(monitor.pollingInterval == 0.75)
        monitor.pause(.lock)
        monitor.pause(.display)
        monitor.pause(.system)
        board.clearContents()
        board.setString("awake", forType: .string)
        monitor.resume(.system)
        monitor.resume(.display)
        monitor.resume()
        precondition(monitor.pollingInterval == nil, "activation cannot bypass the lock")
        monitor.resume(.lock)
        precondition(monitor.pollingInterval == 0.75)
        await ClipboardWrites.finishPending()
        precondition(app.clipboardStore.recent(limit: 5).compactMap(\.text) == ["awake", "active"])
        app.settings.clipboardEnabled = false
        try await expectInterval(nil)
        monitor.resume()
        precondition(monitor.pollingInterval == nil)
        app.settings.clipboardEnabled = true
        try await expectInterval(0.75)
        monitor.stop()
        precondition(monitor.pollingInterval == nil)

        // Deliberately hold the writer until search returns. The old search barrier
        // would time out, and a stale page must not resurrect a pending deletion.
        let (stream, release) = AsyncStream<Void>.makeStream()
        ClipboardWrites.enqueue { for await _ in stream {} }
        let controller = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
        controller.query = "active"
        try await waitForSearch(controller)
        precondition(controller.items.count == 1)
        controller.delete(controller.items[0])
        controller.query = ""
        try await waitForSearch(controller)
        precondition(controller.items.compactMap(\.text) == ["awake"])
        release.finish()
        await ClipboardWrites.finishPending()
        print("PASS: bounded 4 MiB preview, full copy, adaptive polling, sleep/lock/disable and search during pending writes")
    }

    private static func verifyPagination() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-pages-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let store = ClipboardStore(app.store)
        for index in 0..<165 {
            try store.insert(ClipboardItem(kind: .text, text: "fixture \(index)", byteSize: 1,
                contentHash: "page-\(index)", createdAt: Date().addingTimeInterval(Double(-index))))
        }
        let controller = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
        // No visible list: exercise exactly one page request at a time.
        controller.refresh()
        try await waitForSearch(controller)
        precondition(controller.items.count == 40 && controller.hasMore)
        let selected = controller.selectedItem?.id
        while controller.hasMore {
            controller.loadMore()
            try await waitForSearch(controller)
        }
        precondition(controller.items.count == 165 && Set(controller.items.map(\.id)).count == 165)
        precondition(controller.selectedItem?.id == selected)
        controller.query = "no match"
        controller.query = "fixture 164"
        try await waitForSearch(controller)
        precondition(controller.items.count == 1 && controller.items[0].text == "fixture 164")
        controller.query = "obsolete"
        controller.hide()
        try await Task.sleep(for: .milliseconds(200))
        precondition(controller.items.isEmpty && !controller.isLoading)
        precondition(!LocalShortcutAction.allCases.contains { $0.rawValue == "history" })
        print("Clipboard pagination passed: 165 records, stable selection, latest query wins, hide cancels search")
    }

    private static func verifySearchPageFiltering() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-search-page-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let local = try LocalStore(root: root)
        let store = ClipboardStore(local)
        let missing = root.appending(path: "fixture.txt")
        let now = Date()
        for (index, value) in ["missing", "fixture 1", "fixture 2", "unrelated", "missing", "fixture 3", "missing"].enumerated() {
            let file = value == "missing"
            try store.insert(ClipboardItem(kind: file ? .file : .text, text: file ? "fixture.txt" : value,
                filePaths: file ? [missing.path] : [], byteSize: 1, contentHash: "page-\(index)",
                createdAt: now.addingTimeInterval(-Double(index))))
        }

        let first = ClipboardAccess.searchPage(in: store, query: "fixture", limit: 2)
        precondition(first.items.compactMap(\.text) == ["fixture 1", "fixture 2"] && first.hasMore)
        precondition(first.cursor?.id == first.items.last?.id)
        let next = ClipboardAccess.searchPage(in: store, query: "fixture", limit: 3, before: first.cursor)
        precondition(next.items.compactMap(\.text) == ["fixture 3"] && !next.hasMore)
        precondition(next.cursor?.contentHash == "page-6", "Cursor must advance over trailing unavailable files")
        let files = ClipboardAccess.searchPage(in: store, query: "fixture", scope: .file, limit: 1)
        precondition(files.items.isEmpty && !files.hasMore && files.cursor?.id == next.cursor?.id)
        try Data("restored".utf8).write(to: missing)
        let restored = ClipboardAccess.searchPage(in: store, query: "fixture", scope: .file, limit: 1)
        precondition(restored.items.first?.contentHash == "page-0" && restored.hasMore)
        precondition(store.recent(limit: 10).count == 7, "Availability filtering must preserve stored history")
    }

    private static func verifyAvailability() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-availability-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let store = ClipboardStore(app.store)
        let file = root.appending(path: "fixture.txt")
        let item = ClipboardItem(kind: .file, text: "fixture.txt", filePaths: [file.path], byteSize: 1, contentHash: "file")
        let text = ClipboardItem(kind: .text, text: "fixture text", byteSize: 1, contentHash: "text",
                                 createdAt: Date().addingTimeInterval(-1))
        try store.insert(item)
        try store.insert(text)
        let controller = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
        controller.suppressAutoDismiss = true
        controller.show()
        try await waitForSearch(controller)
        precondition(controller.items.map(\.id) == [text.id])
        try await Task.sleep(for: .milliseconds(150))
        let panel = NSApp.windows.first { $0.title == "剪贴板历史" }!
        let view = panel.contentView!
        view.layoutSubtreeIfNeeded()
        let capture = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: capture)
        try capture.representation(using: .png, properties: [:])!.write(
            to: URL(filePath: "build/clipboard-availability-list.png"))
        try Data("restored".utf8).write(to: file)
        controller.refresh()
        try await waitForSearch(controller)
        precondition(controller.items.count == 2 && controller.selectedItem?.id == text.id,
                     "returning file must not change the selected text")
        controller.selection = controller.items.firstIndex { $0.id == item.id }!
        // Disappear after display but before copy: remove stale row and preserve pasteboard.
        try FileManager.default.removeItem(at: file)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("keep", forType: .string)
        controller.copySelection()
        try await waitForSearch(controller)
        precondition(controller.items.map(\.id) == [text.id])
        precondition(NSPasteboard.general.string(forType: .string) == "keep")
        controller.query = "fixture.txt"
        try await waitForSearch(controller)
        controller.refresh()
        try await waitForSearch(controller)
        precondition(controller.items.isEmpty)
        precondition(store.recent(limit: 10).count == 2, "hidden rows must remain recoverable")
        controller.hide()
        let results = await ClipboardProvider(store: store).search("fixture", limit: 1)
        precondition(results.map { $0.target.identifier } == [text.id], "ClipboardProvider skips missing files before applying its result limit")
        let monitor = ClipboardMonitor(app: app)
        monitor.start()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([file as NSURL])
        try await Task.sleep(for: .milliseconds(1500))
        monitor.stop()
        precondition(store.recent(limit: 10).count == 2, "monitor must not record missing file references")
        print("PASS: unavailable originals hidden in list and search; recovery, selection, copy race and monitor verified")
    }

    private static func verifyDeleteShortcut() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-delete-shortcut-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let store = ClipboardStore(app.store)
        let controller = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
        controller.suppressAutoDismiss = true
        for i in 0..<3 {
            try store.insert(ClipboardItem(kind: .text, text: "delete fixture \(i)", byteSize: 1,
                contentHash: "list-\(i)"))
        }
        controller.show()
        try await waitForSearch(controller)
        controller.query = "delete fixture"
        try await waitForSearch(controller)
        let panel = NSApp.windows.first { $0.title == "剪贴板历史" }!
        @MainActor func key(_ modifiers: NSEvent.ModifierFlags, repeatKey: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}",
                isARepeat: repeatKey, keyCode: 51)!
        }
        precondition(!controller.handleActionKey(key([])), "plain Backspace remains available for search")
        precondition(!controller.handleActionKey(key([.command, .shift])), "extra modifiers must not delete")
        let firstID = controller.selectedItem!.id
        panel.sendEvent(key(.command))
        await ClipboardWrites.finishPending()
        precondition(!store.recent(limit: 10).contains { $0.id == firstID }, "Cmd Backspace deletes selected record")
        precondition(controller.items.count == 2 && controller.query == "delete fixture" && controller.isVisible)
        panel.sendEvent(key(.command, repeatKey: true))
        precondition(controller.items.count == 2, "holding shortcut must not delete additional records")
        controller.toggleActionsMenu()
        let nextID = controller.selectedItem!.id
        panel.sendEvent(key(.command))
        await ClipboardWrites.finishPending()
        precondition(!controller.isActionsMenuPresented && controller.items.count == 1)
        precondition(!store.recent(limit: 10).contains { $0.id == nextID })
        panel.sendEvent(key(.command))
        panel.sendEvent(key(.command))
        precondition(controller.items.isEmpty, "shortcut is safe without a selection")
        controller.hide()
        print("PASS: Cmd Backspace deletes selection in list, closes More, ignores repeat and preserves query")
    }

    private static func verifyClearAll() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-clear-all-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let store = ClipboardStore(app.store)
        let original = root.appending(path: "original.txt")
        try Data("keep".utf8).write(to: original)
        let controller = ClipboardController(app: app)
        for i in 0..<125 {
            try store.insert(ClipboardItem(kind: .text, text: "history \(i)", byteSize: 1,
                pinned: i == 0, contentHash: "text-\(i)"))
        }
        let image = root.appending(path: "owned.png")
        let thumb = root.appending(path: "thumb.png")
        try Data([1]).write(to: image)
        try Data([2]).write(to: thumb)
        try store.insert(ClipboardItem(kind: .image, filePath: image.path, thumbPath: thumb.path,
            byteSize: 1, contentHash: "image"))
        try store.insert(ClipboardItem(kind: .file, filePath: original.path, byteSize: 4, contentHash: "file"))
        controller.show()
        try await waitForSearch(controller)
        controller.query = "history 124"
        try await waitForSearch(controller)
        let panel = NSApp.windows.first { $0.title == "剪贴板历史" }!
        for approved in [false, true] {
            let task = Task { await controller.clearAll() }
            var overlay: AppDialogOverlay?
            for _ in 0..<50 {
                if let found = AppDialogPresenter.shared.activeOverlay(in: panel),
                   found.button(at: 0) != nil, found.button(at: 1) != nil {
                    overlay = found
                    break
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            guard let overlay else { preconditionFailure("Clear All must present an in-window Liquid Glass dialog") }
            try await Task.sleep(for: .milliseconds(350))
            precondition(store.recent(limit: 1000).count == 127, "Opening confirmation must preserve history")
            if !approved {
                let url = URL(filePath: FileManager.default.currentDirectoryPath)
                    .appending(path: "build/clipboard-clear-all-list.png")
                let capture = Process()
                capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-o", "-l", String(panel.windowNumber), url.path]
                try capture.run()
                capture.waitUntilExit()
                precondition(capture.terminationStatus == 0)
            }
            overlay.button(at: approved ? 0 : 1)!.performClick(nil)
            await task.value
            if approved {
                precondition(store.recent(limit: 1000).isEmpty && store.search("history").isEmpty)
                precondition(controller.items.isEmpty)
                precondition(!FileManager.default.fileExists(atPath: image.path))
                precondition(!FileManager.default.fileExists(atPath: thumb.path))
            } else {
                precondition(store.recent(limit: 1000).count == 127)
                precondition(FileManager.default.fileExists(atPath: image.path))
            }
            precondition(FileManager.default.fileExists(atPath: original.path))
            precondition(panel.isVisible)
        }
        controller.hide()
        print("Clipboard Clear All: list confirmation, cancel, filtered >100 history, pinned items, assets and original files passed")
    }

    private static func startPasteReceiver(at root: URL) {
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        EditMenu.install()
        let window = NSWindow(contentRect: NSRect(x: 120, y: 160, width: 440, height: 220),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Asky paste receiver"
        let rejectsDrag = CommandLine.arguments.contains("--reject-drag")
        if rejectsDrag { window.level = .statusBar }
        let text = rejectsDrag ? ClipboardPasteOnlyTextView(frame: NSRect(x: 20, y: 60, width: 400, height: 140))
            : NSTextView(frame: NSRect(x: 20, y: 60, width: 400, height: 140))
        text.string = rejectsDrag ? "" : "LeftRight"
        text.setSelectedRange(NSRange(location: rejectsDrag ? 0 : 4, length: 0))
        window.contentView!.addSubview(text)
        let button = NSButton(title: "Non-input focus", target: nil, action: nil)
        button.frame = NSRect(x: 20, y: 10, width: 160, height: 32)
        window.contentView!.addSubview(button)
        window.makeFirstResponder(text)
        window.makeKeyAndOrderFront(nil)
        application.activate()
        receiverWindow = window
        let drop = window.convertToScreen(text.frame)
        try? "\(drop.midX),\(drop.midY)".write(to: root.appending(path: "drop-point"), atomically: true, encoding: .utf8)
        let nonInput = window.convertToScreen(button.frame)
        try? "\(nonInput.midX),\(nonInput.midY)".write(to: root.appending(path: "noninput-point"), atomically: true, encoding: .utf8)
        var previous = ""
        receiverTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { _ in
            MainActor.assumeIsolated {
                let control = (try? String(contentsOf: root.appending(path: "control"), encoding: .utf8)) ?? ""
                if control != previous {
                    previous = control
                    if control == "blur" { window.makeFirstResponder(button) }
                    if control == "focus" { window.makeFirstResponder(text) }
                    if control == "quit" { exit(0) }
                }
                try? text.string.write(to: root.appending(path: "text"), atomically: true, encoding: .utf8)
                try? control.write(to: root.appending(path: "ack"), atomically: true, encoding: .utf8)
            }
        }
        try? "ready".write(to: root.appending(path: "ready"), atomically: true, encoding: .utf8)
    }

    private static func verifyPasteTarget() async throws {
        func descendants<T: NSView>(_ view: NSView, of type: T.Type) -> [T] {
            (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, of: type) }
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-paste-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let receiver = Process()
        receiver.executableURL = URL(filePath: ProcessInfo.processInfo.environment["ASKY_CLIPBOARD_RECEIVER"]!)
        receiver.arguments = ["--paste-receiver", root.path]
        try receiver.run()
        defer {
            receiver.terminate()
            try? FileManager.default.removeItem(at: root)
        }
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: root.appending(path: "ready").path) { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        let targetApp = NSRunningApplication(processIdentifier: receiver.processIdentifier)!
        targetApp.activate(options: [])
        for _ in 0..<100 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == receiver.processIdentifier { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        precondition(NSWorkspace.shared.frontmostApplication?.processIdentifier == receiver.processIdentifier,
                     "receiver must be the frontmost app")
        let target = ClipboardPasteTarget.capture()
        precondition(target.canPaste, "must detect the receiver's native text input (requires Accessibility)")
        let app = try AppModel(root: root.appending(path: "model"))
        let item = ClipboardItem(kind: .text, text: "PASTE", byteSize: 5, contentHash: "paste")
        try ClipboardStore(app.store).insert(item)
        let controller = ClipboardController(app: app)
        controller.show()
        try await waitForSearch(controller)
        controller.suppressAutoDismiss = true
        try await Task.sleep(for: .milliseconds(150))
        precondition(controller.hasPasteTarget && controller.actionKinds.first == .copy)
        controller.toggleActionsMenu()
        precondition(controller.isActionsMenuPresented)
        try await Task.sleep(for: .milliseconds(250))
        let panel = NSApp.windows.first { $0.title == "剪贴板历史" }!
        if let bitmap = panel.contentView!.bitmapImageRepForCachingDisplay(in: panel.contentView!.bounds) {
            panel.contentView!.cacheDisplay(in: panel.contentView!.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/clipboard-focused-footer.png"))
        }
        let menuCapture = Process()
        menuCapture.executableURL = URL(filePath: "/usr/sbin/screencapture")
        menuCapture.arguments = ["-x", "-l", String(panel.windowNumber), "build/clipboard-keep-open-menu.png"]
        try menuCapture.run()
        menuCapture.waitUntilExit()
        precondition(menuCapture.terminationStatus == 0)
        controller.performSelectedAction(0)
        try await Task.sleep(for: .milliseconds(120))
        let afterCopy = try String(contentsOf: root.appending(path: "text"), encoding: .utf8)
        precondition(afterCopy == "LeftRight",
                     "copy in More must not insert text")
        // Use the menu with normal auto-dismiss enabled: releasing key focus must not destroy it.
        controller.suppressAutoDismiss = false
        controller.query = "PASTE"
        try await waitForSearch(controller)
        let keptFrame = panel.frame
        let keptItem = controller.selectedItem?.id
        controller.toggleActionsMenu()
        controller.performSelectedAction(controller.actionKinds.firstIndex(of: .pasteKeepingOpen)!)
        try await Task.sleep(for: .milliseconds(650))
        let afterKeepOpen = try String(contentsOf: root.appending(path: "text"), encoding: .utf8)
        precondition(afterKeepOpen == "LeftPASTERight",
                     "keep-open menu action must insert at the external cursor")
        precondition(controller.isVisible && panel.contentView != nil && panel.frame == keptFrame,
                     "panel must remain available at the same position")
        precondition(controller.query == "PASTE" && controller.selectedItem?.id == keptItem,
                     "keep-open paste must preserve query and selection")
        precondition(!controller.isActionsMenuPresented && !panel.isKeyWindow,
                     "close only More and leave keyboard focus with the destination")
        panel.makeKey()
        controller.toggleActionsMenu()
        controller.actionSelection = 2
        let keepOpenKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option,
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        precondition(controller.handleActionKey(keepOpenKey))
        try await Task.sleep(for: .milliseconds(650))
        let afterKeepOpenKey = try String(contentsOf: root.appending(path: "text"), encoding: .utf8)
        precondition(afterKeepOpenKey == "LeftPASTEPASTERight",
                     "Option Return must paste and keep window open even when Delete is highlighted in More")
        precondition(controller.isVisible && panel.contentView != nil && panel.frame == keptFrame,
                     "Option Return keep-open paste must leave the panel open at the same position")
        precondition(controller.query == "PASTE" && controller.selectedItem?.id == keptItem,
                     "Option Return keep-open paste must preserve query and selection")
        precondition(!controller.isActionsMenuPresented && !panel.isKeyWindow,
                     "Option Return keep-open paste must close More and leave keyboard focus with the destination")
        panel.makeKey()
        controller.toggleActionsMenu()
        controller.actionSelection = 2
        let copyKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        precondition(controller.handleActionKey(copyKey))
        precondition(controller.items.count == 1 && !controller.isActionsMenuPresented,
                     "Cmd Return must copy even when Delete is highlighted in More")
        // Deliver a real Return event: the delegate consults NSApp.currentEvent, so calling
        // it directly can accidentally reuse an earlier activation or Command Return event.
        let returnKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        NSApp.postEvent(returnKey, atStart: false)
        for _ in 0..<100 {
            if (try? String(contentsOf: root.appending(path: "text"), encoding: .utf8)) == "LeftPASTEPASTEPASTERight" { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        let afterPaste = try String(contentsOf: root.appending(path: "text"), encoding: .utf8)
        precondition(afterPaste == "LeftPASTEPASTEPASTERight",
                     "Return must insert at the original cursor in another process")
        precondition(!controller.isVisible)
        // A clipboard change between copy and dispatch must prevent an unrelated paste.
        let stale = ClipboardAccess.changeCount
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("OTHER", forType: .string)
        let staleResult = await target.paste(expectedChangeCount: stale)
        precondition(staleResult == .unavailable)
        try "blur".write(to: root.appending(path: "control"), atomically: true, encoding: .utf8)
        for _ in 0..<100 {
            if (try? String(contentsOf: root.appending(path: "ack"), encoding: .utf8)) == "blur" { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        controller.show()
        try await waitForSearch(controller)
        precondition(!controller.hasPasteTarget && controller.actionKinds == [.copy, .delete, .clearAll],
                     "no input must retain Copy and omit automatic paste in More")
        let before = ClipboardAccess.changeCount
        controller.submitSelection(copyOnly: false)
        precondition(ClipboardAccess.changeCount == before && controller.isVisible)
        controller.submitSelection(copyOnly: true)
        precondition(NSPasteboard.general.string(forType: .string) == "PASTE" && controller.isVisible)
        controller.hide()
        print("Clipboard paste passed: external cursor insertion, keep-open menu paste, preserved panel state, copy-only, no input, clipboard race")
    }

    private static func verifyLocalPasteTarget() async throws {
        NSApp.setActivationPolicy(.regular)
        func descendants<T: NSView>(_ view: NSView, of type: T.Type) -> [T] {
            (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, of: type) }
        }
        let original = NSPasteboard.general.pasteboardItems?.map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        } ?? []
        defer {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(original.map { values in
                let item = NSPasteboardItem()
                for (type, data) in values { item.setData(data, forType: type) }
                return item
            })
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-local-paste-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        try ClipboardStore(app.store).insert(ClipboardItem(kind: .text, text: "PASTE", byteSize: 5,
                                                         contentHash: "local-paste"))
        var draft = "LeftRight"
        var attachmentPastes = 0
        let host = NSHostingView(rootView: ComposerTextEditor(
            height: .constant(80), isFocused: .constant(true), resetRevision: 0,
            pendingTextInsertions: [], consumeTextInsertions: { _ in },
            onTextChanged: { text in
                draft = text
            }, pasteAttachment: { pasteboard in
                if pasteboard.availableType(from: [.png, .tiff]) != nil {
                    attachmentPastes += 1
                    return true
                }
                return false
            }, pasteLongText: { _ in false },
            submit: { preconditionFailure("paste must never submit the message") }))
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 500, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(250))
        let editor = descendants(host, of: NSTextView.self).first!
        editor.string = draft
        NSApp.activate(ignoringOtherApps: true)
        for _ in 0..<30 {
            window.makeKeyAndOrderFront(nil)
            if NSApp.keyWindow === window { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(window.makeFirstResponder(editor) && NSApp.keyWindow === window,
                     "the composer window must own keyboard focus before capture")
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        let controller = ClipboardController(app: app)
        controller.show()
        try await waitForSearch(controller)
        try await Task.sleep(for: .milliseconds(100))
        precondition(controller.hasPasteTarget, "our own composer must be a paste target")
        let textActions: [ClipboardHistoryAction] = [.preview, .copy, .pasteKeepingOpen, .pastePlainText,
                                                     .askAI, .delete, .clearAll]
        precondition(controller.actionKinds == textActions,
                     "text items with a paste target offer plain-text paste: \(controller.actionKinds)")
        controller.submitSelection(copyOnly: false)
        try await Task.sleep(for: .milliseconds(500))
        precondition(!controller.isVisible && editor.string == "LeftPASTERight" && draft == editor.string,
                     "Return must insert at the composer cursor and update its draft binding")
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        controller.show()
        try await waitForSearch(controller)
        try await Task.sleep(for: .milliseconds(100))
        precondition(controller.hasPasteTarget)
        controller.performSelectedAction(controller.actionKinds.firstIndex(of: .pastePlainText)!)
        try await Task.sleep(for: .milliseconds(500))
        precondition(!controller.isVisible && editor.string == "LeftPASTEPASTERight" && draft == editor.string,
                     "Paste as Plain Text must insert the item text at the composer cursor")
        editor.string = "LeftPASTERight"
        draft = editor.string
        editor.setSelectedRange(NSRange(location: 4, length: 5))
        controller.show()
        try await waitForSearch(controller)
        controller.pasteSelection(keepingOpen: true)
        try await Task.sleep(for: .milliseconds(350))
        precondition(controller.isVisible && editor.string == "LeftPASTERight",
                     "keep-open paste must replace the selection once")
        controller.hide()
        window.makeKeyAndOrderFront(nil)
        precondition(window.makeFirstResponder(editor))
        let target = ClipboardPasteTarget.capture()
        precondition(target.canPaste && target.prepare() == .posted)
        let stale = ClipboardAccess.changeCount
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(Data([1]), forType: .png)
        let staleResult = await target.paste(expectedChangeCount: stale)
        precondition(staleResult == .unavailable && attachmentPastes == 0)
        let imageResult = await target.paste(expectedChangeCount: ClipboardAccess.changeCount)
        precondition(imageResult == .posted && attachmentPastes == 1 && draft == "LeftPASTERight",
                     "local paste must invoke the composer's existing image attachment handler")
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 36,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = bitmap.representation(using: .png, properties: [:])!
        let file = root.appending(path: "paste.png")
        try png.write(to: file)
        let image = ClipboardItem(kind: .image, filePath: file.path, byteSize: png.count, contentHash: "paste-image")
        try ClipboardStore(app.store).insert(image)
        for format in ClipboardImageFormat.allCases {
            controller.show()
            try await waitForSearch(controller)
            controller.select(image)
            controller.toggleActionsMenu()
            controller.actionSearchQuery = format.rawValue
            precondition(controller.actionKinds == [.pasteImage(format)])
            let previousCount = attachmentPastes
            controller.performSelectedAction(0)
            try await Task.sleep(for: .milliseconds(500))
            let type: NSPasteboard.PasteboardType = format == .png ? .png : .tiff
            precondition(!controller.isVisible && attachmentPastes == previousCount + 1,
                         "Paste as must deliver the image to the captured editor exactly once")
            // The pasteboard can advertise synthesized TIFF for PNG. Check the item's declared types.
            let declared = NSPasteboard.general.pasteboardItems?.first?.types
            precondition(declared?.filter { $0 == .png || $0 == .tiff } == [type])
            precondition(NSPasteboard.general.data(forType: type).flatMap { NSBitmapImageRep(data: $0)?.pixelsWide } == 64)
        }
        let delivered = attachmentPastes
        editor.isEditable = false
        precondition(!ClipboardPasteTarget.capture().canPaste, "read-only text is not an input")
        editor.isEditable = true
        window.orderOut(nil)
        let closedResult = await target.paste(expectedChangeCount: ClipboardAccess.changeCount)
        precondition(closedResult == .unavailable && attachmentPastes == delivered,
                     "a hidden target must not be reopened by a stale paste")
        print("PASS: local composer cursor insertion, binding, selection replacement, keep-open, attachment dispatch, clipboard race, read-only and hidden target")
    }

    private static func verifyDragPasteTarget() async throws {
        let originalClipboard = NSPasteboard.general.pasteboardItems?.map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        } ?? []
        defer {
            let writers = originalClipboard.map { values in
                let item = NSPasteboardItem()
                for (type, data) in values { item.setData(data, forType: type) }
                return item
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(writers)
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-drag-paste-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let receiver = Process()
        receiver.executableURL = URL(filePath: ProcessInfo.processInfo.environment["ASKY_CLIPBOARD_RECEIVER"]!)
        receiver.arguments = ["--paste-receiver", root.path, "--reject-drag"]
        try receiver.run()
        defer { receiver.terminate(); try? FileManager.default.removeItem(at: root) }
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: root.appending(path: "ready").path) { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        let coordinates = try String(contentsOf: root.appending(path: "drop-point"), encoding: .utf8)
            .split(separator: ",").map { Double($0)! }
        let inputPoint = NSPoint(x: coordinates[0], y: coordinates[1])
        let buttonCoordinates = try String(contentsOf: root.appending(path: "noninput-point"), encoding: .utf8)
            .split(separator: ",").map { Double($0)! }
        let buttonPoint = NSPoint(x: buttonCoordinates[0], y: buttonCoordinates[1])
        let app = try AppModel(root: root.appending(path: "model"))
        let item = ClipboardItem(kind: .text, text: "DROP", byteSize: 4, contentHash: "drop")
        try ClipboardStore(app.store).insert(item)
        let controller = ClipboardController(app: app)
        let oldPointer = CGEvent(source: nil)!.location
        defer { CGWarpMouseCursorPosition(oldPointer) }
        func mouse(_ type: CGEventType, _ point: NSPoint) {
            let location = CGPoint(x: point.x, y: NSScreen.screens[0].frame.maxY - point.y)
            CGWarpMouseCursorPosition(location)
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location, mouseButton: .left)?
                .post(tap: .cghidEventTap)
        }
        for scenario in ["cancel", "button", "paste"] {
            let cancel = scenario == "cancel"
            let end = scenario == "button" ? buttonPoint : inputPoint
            controller.suppressAutoDismiss = true
            controller.show()
            try await waitForSearch(controller)
            try await Task.sleep(for: .milliseconds(300))
            let panel = NSApp.windows.first { $0.title == "剪贴板历史" }!
            panel.makeKeyAndOrderFront(nil)
            controller.suppressAutoDismiss = false
            // Becoming key applies the production floating level; raise the fixture after it.
            panel.level = .popUpMenu
            func surfaces(_ view: NSView) -> [ClipboardCardMouseView] {
                (view as? ClipboardCardMouseView).map { [$0] } ?? view.subviews.flatMap(surfaces)
            }
            let surface = surfaces(panel.contentView!).first!
            let rect = panel.convertToScreen(surface.convert(surface.bounds, to: nil))
            let start = NSPoint(x: rect.midX, y: rect.midY)
            NSLog("Drag test: visible=%d key=%d card=%@ destination=%@", panel.isVisible, panel.isKeyWindow,
                  NSStringFromRect(rect), NSStringFromPoint(end))
            let before = ClipboardAccess.changeCount
            mouse(.leftMouseDown, start)
            try await Task.sleep(for: .milliseconds(100))
            for step in 1...25 {
                let fraction = CGFloat(step) / 25
                mouse(.leftMouseDragged, NSPoint(x: start.x + (end.x - start.x) * fraction,
                                                y: start.y + (end.y - start.y) * fraction))
                try await Task.sleep(for: .milliseconds(25))
            }
            if cancel {
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)
                    event?.flags = []
                    event?.post(tap: .cghidEventTap)
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            mouse(.leftMouseUp, end)
            for _ in 0..<100 {
                if !controller.isDragging { break }
                try await Task.sleep(for: .milliseconds(30))
            }
            precondition(!controller.isDragging, "the native drag must finish before checking side effects")
            if scenario != "paste" {
                try await Task.sleep(for: .milliseconds(300))
                let value = try String(contentsOf: root.appending(path: "text"), encoding: .utf8)
                precondition(value.isEmpty && ClipboardAccess.changeCount == before,
                             "cancelled drops and drops on buttons must not paste or rewrite the clipboard")
            } else {
                for _ in 0..<100 {
                    if (try? String(contentsOf: root.appending(path: "text"), encoding: .utf8)) == "DROP",
                       !controller.isVisible { break }
                    try await Task.sleep(for: .milliseconds(30))
                }
                let value = try String(contentsOf: root.appending(path: "text"), encoding: .utf8)
                precondition(value == "DROP", "a rejected native drop must paste once into the editor under the release point")
                precondition(!controller.isVisible && NSPasteboard.general.string(forType: .string) == "DROP")
            }
            controller.hide()
        }
        print("Clipboard drag paste passed: native rejection, external editor insertion, Escape cancellation, non-input rejection, no duplicate insertion")
    }

    /// Opt-in native drag into a live app; verify the resulting draft separately, never send it.
    private static func verifyExternalDrag() async throws {
        let bundle = ProcessInfo.processInfo.environment["ASKY_CLIPBOARD_TARGET_BUNDLE"]!
        let target = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first {
            bundle != "com.stablyai.orca" || $0.bundleURL?.path == "/Applications/Orca.app"
        }!
        target.activate()
        for _ in 0..<100 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        precondition(NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier)
        let coordinates = ProcessInfo.processInfo.environment["ASKY_CLIPBOARD_DROP_POINT"]!
            .split(separator: ",").map { Double($0)! }
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-live-drag-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        try ClipboardStore(app.store).insert(ClipboardItem(kind: .text, text: "AskyDragProbe", byteSize: 13, contentHash: "live-drag"))
        let controller = ClipboardController(app: app)
        controller.suppressAutoDismiss = true
        controller.show()
        try await waitForSearch(controller)
        try await Task.sleep(for: .milliseconds(300))
        let panel = NSApp.windows.first { $0.title == "剪贴板历史" }!
        controller.suppressAutoDismiss = false
        panel.level = .popUpMenu
        panel.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(200))
        func cards(_ view: NSView) -> [ClipboardCardMouseView] {
            if let card = view as? ClipboardCardMouseView { return [card] }
            return view.subviews.flatMap(cards)
        }
        target.activate(options: [.activateAllWindows])
        let targetAX = AXUIElementCreateApplication(target.processIdentifier)
        var targetWindow: CFTypeRef?
        if AXUIElementCopyAttributeValue(targetAX, kAXMainWindowAttribute as CFString, &targetWindow) == .success,
           let targetWindow, CFGetTypeID(targetWindow) == AXUIElementGetTypeID() {
            AXUIElementPerformAction(targetWindow as! AXUIElement, kAXRaiseAction as CFString)
        }
        try await Task.sleep(for: .milliseconds(300))
        panel.makeKeyAndOrderFront(nil)
        print("Live drag frontmost before mouse:", NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none")
        let card = cards(panel.contentView!).first!
        let rect = panel.convertToScreen(card.convert(card.bounds, to: nil))
        let start = CGPoint(x: rect.midX, y: NSScreen.screens[0].frame.maxY - rect.midY)
        let end = CGPoint(x: coordinates[0], y: coordinates[1])
        func mouse(_ type: CGEventType, _ point: CGPoint) {
            CGWarpMouseCursorPosition(point)
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            event?.flags = []
            event?.post(tap: .cghidEventTap)
        }
        mouse(.leftMouseDown, start)
        try await Task.sleep(for: .milliseconds(150))
        for step in 1...30 {
            let progress = CGFloat(step) / 30
            mouse(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * progress,
                y: start.y + (end.y - start.y) * progress))
            try await Task.sleep(for: .milliseconds(30))
        }
        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(end.x), Float(end.y), &hit)
        var hitPID: pid_t = 0
        if let hit { AXUIElementGetPid(hit, &hitPID) }
        print("Live drag actual destination:", NSRunningApplication(processIdentifier: hitPID)?.bundleIdentifier ?? "none")
        mouse(.leftMouseUp, end)
        for _ in 0..<150 {
            if !controller.isDragging { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .seconds(3))
        print("Live drag finished; fixture on clipboard:", NSPasteboard.general.string(forType: .string) == "AskyDragProbe")
        var focused: CFTypeRef?
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(targetAX, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
           let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() {
            AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXValueAttribute as CFString, &value)
        }
        print("Live drag focused value contains fixture:", (value as? String)?.contains("AskyDragProbe") == true)
        controller.hide()
    }

    /// Opt-in live app check: only inserts a unique draft string; never sends Return to the receiver.
    private static func verifyExternalPaste() async throws {
        guard let bundle = ProcessInfo.processInfo.environment["ASKY_CLIPBOARD_TARGET_BUNDLE"],
              let target = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else {
            throw NSError(domain: "ClipboardExternalPaste", code: 1)
        }
        let original = NSPasteboard.general.pasteboardItems?.map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        } ?? []
        defer {
            let items = original.map { values in
                let item = NSPasteboardItem()
                for (type, data) in values { item.setData(data, forType: type) }
                return item
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(items)
        }
        target.activate(options: [])
        for _ in 0..<100 {
            if target.isActive { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        precondition(target.isActive, "live app must be active before capture")
        let captured = ClipboardPasteTarget.capture()
        print("External paste target:", bundle, "focus:", captured.focusState, "canPaste:", captured.canPaste)
        precondition(captured.canPaste)
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-live-paste-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        try ClipboardStore(app.store).insert(ClipboardItem(kind: .text, text: "AskyPasteProbe", byteSize: 14, contentHash: "live-paste"))
        let controller = ClipboardController(app: app)
        controller.show()
        try await waitForSearch(controller)
        controller.suppressAutoDismiss = true
        try await Task.sleep(for: .milliseconds(250))
        precondition(controller.hasPasteTarget)
        controller.submitSelection(copyOnly: false)
        try await Task.sleep(for: .seconds(10))
        precondition(!controller.isVisible && controller.status == nil, "paste dispatch must finish without fallback")
        print("External paste dispatched. Verify AskyPasteProbe in the receiver before claiming insertion success.")
    }

    private static func verifyToastSurfaces() async throws {
        for language in ["zh-Hans", "zh-Hant"] {
            let locale = Locale(identifier: language)
            precondition(DSFeedback.displayMessage("第一句。第二句。\n", locale: locale) == "第一句。第二句")
            precondition(DSFeedback.displayMessage("正在加载…", locale: locale) == "正在加载…")
        }
        precondition(DSFeedback.displayMessage("エラー。", locale: Locale(identifier: "ja")) == "エラー。")

        let panel = SurfacePanel()
        let samples: [(StatusToastKind, String, String?)] = [
            (.neutral, "未安装", "info.circle.fill"),
            (.success, "Copied", "checkmark.circle.fill"),
            (.warning, "该项已存在", "exclamationmark.circle.fill"),
            (.error, "无法复制：原始内容已不可用", "xmark.circle.fill"),
            (.error, "无法打开链接，\n请检查默认浏览器或邮件应用", "xmark.circle.fill"),
            (.loading, "安装插件", nil)
        ]
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            panel.appearance = NSAppearance(named: appearance)
            for (kind, message, symbol) in samples {
                precondition(kind.symbol == symbol)
                let size = panel.setToast(StatusToast(message: message, kind: kind), maxWidth: 672)
                try await Task.sleep(for: .milliseconds(100))
                let host = panel.contentView!
                host.layoutSubtreeIfNeeded()
                precondition(!panel.isVisible && !panel.canBecomeKey && !panel.isKeyWindow)
                precondition(panel.locksKeyAppearance && !panel.matchesActiveAppearance,
                             "standalone toast panel must use genuine key-appearance glass rather than fake tint overlay")
                _ = panel.perform(NSSelectorFromString("resignKeyAppearance"))
                host.layoutSubtreeIfNeeded()
                precondition((panel.value(forKey: "hasKeyAppearance") as? Bool) == true,
                             "standalone toast panel must retain key appearance across resignKeyAppearance")
                precondition(panel.frame.size == size, "hosting must preserve the measured surface size")
                let multiline = message.contains("\n")
                precondition(multiline ? size.height > 40 : size.height == 40)
                precondition(host.layer?.cornerRadius == (multiline ? 16 : 20))
                precondition(host.layer?.cornerCurve == (multiline ? .continuous : .circular))
                if #available(macOS 26, *), WindowSurface.usesNativeGlass {
                    precondition(host is GlassSurfaceView, "standalone toast must use panel glass")
                    var specularRimOpacity: Float = -1
                    var refractionOpacity: Double = -1
                    func inspectGlassLayers(_ layer: CALayer) {
                        if String(describing: type(of: layer)).contains("CASDFLayer"), layer.name == "@2" {
                            specularRimOpacity = layer.opacity
                        }
                        for rawFilter in layer.filters ?? [] {
                            let filter = rawFilter as AnyObject
                            if (filter.value(forKey: "name") as? String) == "glassBackground",
                               let amount = filter.value(forKey: "inputRefractionOpacity") as? NSNumber {
                                refractionOpacity = amount.doubleValue
                            }
                        }
                        for child in layer.sublayers ?? [] { inspectGlassLayers(child) }
                    }
                    if let rootLayer = host.layer { inspectGlassLayers(rootLayer) }
                    precondition(specularRimOpacity == 1.0 && refractionOpacity > 0.5,
                                 "toast glass must engage active Liquid Glass refraction (rim=\(specularRimOpacity), refract=\(refractionOpacity))")
                } else {
                    precondition(host is LegacySurfaceContainerView)
                }
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                precondition(bitmap.colorAt(x: 0, y: 0)!.alphaComponent < 0.1,
                             "toast corner must remain transparent rather than overflow as a rectangle")
                if kind == .error {
                    // Only the small status glyph uses semantic error ink.
                    let scale = CGFloat(bitmap.pixelsWide) / size.width
                    let x = Int((multiline ? 19 : 25) * scale)
                    let redRows = (0..<bitmap.pixelsHigh).filter { y in
                        guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                        return c.alphaComponent > 0.8 && c.redComponent - c.greenComponent > 0.25
                    }
                    guard let top = redRows.first, let bottom = redRows.last else {
                        preconditionFailure("missing red error icon")
                    }
                    let center = CGFloat(top + bottom) / (2 * scale)
                    precondition(abs(center - (multiline ? 21 : 20)) <= 1, "icon must stay centered on the first line")
                }
                let variant = multiline ? "multiline" : String(describing: kind)
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "build/clipboard-toast-\(name)-\(variant).png"))
                print("PASS: toast \(name) \(variant) \(size)")
                panel.remove()
            }
        }
    }

    private static func verifyRevealInFinder() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-clipboard-reveal-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let doc = root.appending(path: "本地文档.pdf")
        try Data("pdf".utf8).write(to: doc)

        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = bitmap.representation(using: .png, properties: [:])!
        let localImage = root.appending(path: "本地图片.png")
        try png.write(to: localImage)

        let app = try AppModel(root: root.appending(path: "data"))
        let store = app.clipboardStore
        let now = Date()
        try store.insert(ClipboardItem(kind: .file, text: doc.lastPathComponent, filePath: doc.path,
                                       filePaths: [doc.path], byteSize: 3, sourceApp: "访达",
                                       contentHash: "file-doc", createdAt: now.addingTimeInterval(4)))
        ClipboardAccess.storeImage(png, in: app.store.clipboardDirectory, store: store,
                                   sourceApp: "访达", sourceBundleID: "com.apple.finder",
                                   contentHash: "local-img", sourceFilePaths: [localImage.path])
        ClipboardAccess.storeImage(png, in: app.store.clipboardDirectory, store: store,
                                   sourceApp: "截屏", sourceBundleID: nil,
                                   contentHash: "screenshot-img")
        try store.insert(ClipboardItem(kind: .text, text: "普通文本", byteSize: 12, sourceApp: "备忘录",
                                       contentHash: "plain-text", createdAt: now.addingTimeInterval(-4)))

        var revealed: [[URL]] = []
        let controller = ClipboardController(app: app, revealInFinder: { revealed.append($0) })
        controller.show()
        try await waitForSearch(controller)
        precondition(controller.items.count == 4, "expected 4 items, got \(controller.items.count)")

        func keyEvent(_ code: UInt16, _ flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                             windowNumber: 0, context: nil, characters: "f",
                             charactersIgnoringModifiers: "f", isARepeat: false, keyCode: code)!
        }

        // 1. Existing local file: revealable, Cmd+F reveals and hides unpinned panel.
        let docItem = controller.items.first { $0.contentHash == "file-doc" }!
        controller.select(docItem)
        precondition(controller.canRevealSelectedInFinder)
        precondition(controller.actionKinds.contains(.revealInFinder), "More must offer Reveal in Finder for local files")
        precondition(controller.handleActionKey(keyEvent(3, .command)))
        precondition(revealed == [[doc]])
        precondition(!controller.isVisible, "unpinned panel must hide after revealing in Finder")

        // Reopen to capture UI screenshot & test reveal behavior.
        controller.show()
        controller.suppressAutoDismiss = true
        try await waitForSearch(controller)
        controller.select(controller.items.first { $0.contentHash == "file-doc" }!)
        try await Task.sleep(for: .milliseconds(300))
        if let window = NSApplication.shared.windows.first(where: { $0.title == "剪贴板历史" }),
           let content = window.contentView {
            for (name, appearance) in [("light", "light"), ("dark", "dark")] {
                app.preferences.appearance = appearance
                try await Task.sleep(for: .milliseconds(200))
                content.layoutSubtreeIfNeeded()
                let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
                content.cacheDisplay(in: content.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "build/clipboard-reveal-\(name).png"))
            }
        }
        precondition(controller.handleActionKey(keyEvent(3, .command)))
        precondition(revealed.count == 2 && !controller.isVisible, "panel must hide after revealing in Finder")
        controller.show()
        controller.suppressAutoDismiss = true
        try await waitForSearch(controller)

        // 2. Local image file: revealable while file exists, not after removal.
        let localImageItem = controller.items.first { $0.contentHash == "local-img" }!
        controller.select(localImageItem)
        precondition(controller.canRevealSelectedInFinder)
        precondition(controller.handleActionKey(keyEvent(3, .command)))
        precondition(revealed.last == [localImage] && !controller.isVisible)
        controller.show()
        controller.suppressAutoDismiss = true
        try await waitForSearch(controller)
        controller.select(controller.items.first { $0.contentHash == "local-img" }!)
        try FileManager.default.removeItem(at: localImage)
        precondition(!controller.canRevealSelectedInFinder)
        precondition(!controller.handleActionKey(keyEvent(3, .command)))

        // 3. Screenshot image & plain text: never revealable.
        let screenshotItem = controller.items.first { $0.contentHash == "screenshot-img" }!
        controller.select(screenshotItem)
        precondition(!controller.canRevealSelectedInFinder)
        precondition(!controller.handleActionKey(keyEvent(3, .command)))

        let textItem = controller.items.first { $0.contentHash == "plain-text" }!
        controller.select(textItem)
        precondition(!controller.canRevealSelectedInFinder)
        precondition(!controller.handleActionKey(keyEvent(3, .command)))

        // 4. Custom unified .reveal shortcut updates clipboard dispatch too.
        controller.select(controller.items.first { $0.contentHash == "file-doc" }!)
        precondition(app.preferences.setShortcut(.reveal, .init(code: 3, modifiers: 768, label: "⌘⇧ F")))
        precondition(!controller.handleActionKey(keyEvent(3, .command)), "old Cmd+F must stop firing after customization")
        precondition(controller.handleActionKey(keyEvent(3, [.command, .shift])))
        precondition(revealed.count == 4 && !controller.isVisible)
        controller.show()
        controller.suppressAutoDismiss = true
        try await waitForSearch(controller)
        controller.select(controller.items.first { $0.contentHash == "file-doc" }!)

        // 5. Deleting the local file after selection disables reveal and shows unavailable status on button click.
        try FileManager.default.removeItem(at: doc)
        precondition(!controller.canRevealSelectedInFinder)
        precondition(!controller.revealSelectionInFinder(showUnavailableStatus: true))
        precondition(controller.status != nil)

        controller.hide()
        print("Clipboard reveal in Finder: local file, local image, deleted file, screenshot, text and custom shortcut passed")
    }

    /// Recording-off, excluded-source, concealed and history-restore changes must be decided from cheap
    /// metadata, never materialise clipboard content, and never be backfilled after a setting change.
    private static func verifyLifecycle() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-clipboard-lifecycle-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let store = app.clipboardStore
        let monitor = ClipboardMonitor(app: app)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = bitmap.representation(using: .png, properties: [:])!
        func capture() {
            board.clearContents()
            precondition(board.setData(png, forType: .png))
            monitor.poll(pasteboard: board)
        }
        func assertEmpty() throws {
            precondition(store.recent(limit: 10).isEmpty, "a cancelled write must not resurrect a row")
            let directory = app.store.clipboardDirectory
            if FileManager.default.fileExists(atPath: directory.path) {
                let paths = try FileManager.default.contentsOfDirectory(atPath: directory.path)
                precondition(paths.isEmpty, "a cancelled write must not leak assets: \(paths)")
            }
        }

        // The first gate of each queued write runs on the main actor after this turn.
        capture()
        app.settings.clipboardEnabled = false
        await ClipboardWrites.finishPending()
        try assertEmpty()
        app.settings.clipboardEnabled = true
        capture()
        monitor.stop()
        await ClipboardWrites.finishPending()
        try assertEmpty()
        capture()
        try await ClipboardWrites.clear(store)
        try assertEmpty()
        capture()
        await ClipboardWrites.finishPending()
        guard let image = store.recent(limit: 1).first, let original = image.filePath else {
            preconditionFailure("a subsequent image must still record")
        }
        let localImage = root.appending(path: "copied.png")
        try png.write(to: localImage)
        board.clearContents()
        precondition(board.writeObjects([localImage as NSURL]))
        monitor.poll(pasteboard: board)
        await ClipboardWrites.finishPending()
        let copies = store.recent(limit: 10)
        precondition(copies.count == 1 && FileManager.default.fileExists(atPath: original))
        precondition(copies[0].id == image.id && copies[0].filePath == original && copies[0].thumbPath == image.thumbPath)
        precondition(copies[0].filePaths == [localImage.path], "deferred file read must promote the original and bump the bitmap")
        let controller = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
        controller.startHostedSession(pasteTarget: .unavailable, openedDirectly: true)
        try await waitForSearch(controller)
        precondition(controller.items.first?.id == image.id)
        controller.query = "different"
        precondition(controller.isLoading)
        controller.suspendHostedSession()
        try await Task.sleep(for: .milliseconds(120))
        precondition(!controller.isLoading && controller.items.first?.id == image.id, "suspended search must not publish")
        controller.resumeHostedSession(openedDirectly: true)
        try await waitForSearch(controller)
        precondition(controller.items.isEmpty, "resume must reissue the interrupted query")
        controller.delete(image)
        await ClipboardWrites.finishPending()
        try assertEmpty()
        controller.endHostedSession()
        monitor.stop()
        precondition(!NSApp.isActive)
        print("PASS: private clipboard clear, disable, stop, deduplication, deletion and hosted search suspension")
    }

    private static func verifyClipboardReadGate() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-clipboard-gate-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root.appending(path: "data"))
        let store = app.clipboardStore
        let monitor = ClipboardMonitor(app: app)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 36,
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = bitmap.representation(using: .png, properties: [:])!
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let restoreType = NSPasteboard.PasteboardType("app.asky.clipboard-history-restore")

        @MainActor func publish(_ text: String, types: [NSPasteboard.PasteboardType] = [.png, .string]) -> ClipboardReadProbe {
            let probe = ClipboardReadProbe(image: png, text: text)
            let item = NSPasteboardItem()
            item.setDataProvider(probe, forTypes: types)
            board.clearContents()
            precondition(board.writeObjects([item]), "lazy pasteboard item must be published")
            return probe
        }
        @MainActor func rows() -> Int { store.recent(limit: 20).count }

        // 1. Recording off: the change is consumed without reading any content.
        app.settings.clipboardEnabled = false
        let disabled = publish("skipped while recording is off")
        monitor.poll(pasteboard: board)
        precondition(disabled.requestedTypes.isEmpty, "a disabled recorder must not read clipboard content")
        precondition(rows() == 0, "a disabled recorder must not record")

        // 2. Re-enabling recording must not backfill the skipped change.
        app.settings.clipboardEnabled = true
        monitor.poll(pasteboard: board)
        precondition(disabled.requestedTypes.isEmpty, "re-enabling recording must not backfill skipped content")
        precondition(rows() == 0, "re-enabling recording must not record skipped content")

        // 3. A new allowed change is still read and recorded.
        let allowed = publish("recorded while recording is on", types: [.string])
        monitor.poll(pasteboard: board)
        precondition(allowed.requestedTypes.contains(NSPasteboard.PasteboardType.string.rawValue),
                     "an allowed change must still be read")
        precondition(rows() == 1, "an allowed text change must be recorded")

        // 4. Excluded source: exclude every running app so no frontmost app can slip through.
        app.settings.clipboardExcludedApps = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        precondition(!app.settings.clipboardExcludedApps.isEmpty, "exclusion list must not be empty")
        let excluded = publish("skipped because the source app is excluded")
        monitor.poll(pasteboard: board)
        precondition(excluded.requestedTypes.isEmpty, "an excluded source must not read clipboard content")
        precondition(rows() == 1, "an excluded source must not be recorded")

        // 5. Editing exclusions must not backfill the skipped change.
        app.settings.clipboardExcludedApps = []
        monitor.poll(pasteboard: board)
        precondition(excluded.requestedTypes.isEmpty, "editing exclusions must not backfill skipped content")
        precondition(rows() == 1, "editing exclusions must not record skipped content")

        // 6. Concealed and history-restore payloads stay unread and unrecorded.
        let concealed = publish("skipped because it is concealed", types: [.png, .string, concealedType])
        monitor.poll(pasteboard: board)
        precondition(concealed.requestedTypes.isEmpty, "concealed content must not be read")
        let restored = publish("skipped because it restores history", types: [.png, .string, restoreType])
        monitor.poll(pasteboard: board)
        precondition(!restored.requestedTypes.contains(NSPasteboard.PasteboardType.png.rawValue),
                     "a history restore must not read image data")
        precondition(rows() == 1, "concealed and restored payloads must not be recorded")

        // 7. A later allowed change still records, proving the gate does not over-block.
        let last = publish("recorded after every skip", types: [.string])
        monitor.poll(pasteboard: board)
        precondition(!last.requestedTypes.isEmpty, "a later allowed change must still be read")
        precondition(rows() == 2, "a later allowed change must be recorded")

        // 8. A newer change published while screening must never be recorded against the older screening.
        let screeningFollowUp = ClipboardReadProbe(image: png, text: "unscreened restore change")
        let screeningRace = ClipboardRaceProbe(board: board, followUp: screeningFollowUp,
                                               followUpTypes: [.string, restoreType])
        let screeningItem = NSPasteboardItem()
        screeningItem.setDataProvider(screeningRace, forTypes: [.string, restoreType])
        board.clearContents()
        precondition(board.writeObjects([screeningItem]))
        monitor.poll(pasteboard: board)
        precondition(rows() == 2, "a change that arrives while screening must not be recorded")
        monitor.poll(pasteboard: board)
        precondition(!screeningFollowUp.requestedTypes.contains(NSPasteboard.PasteboardType.string.rawValue),
                     "the newer history-restore change must be re-screened without reading its content")
        precondition(rows() == 2, "the newer history-restore change must not be recorded")

        // 9. A newer change published while reading must be discarded and re-screened next round.
        let readingFollowUp = ClipboardReadProbe(image: png, text: "unscreened restore change")
        let readingRace = ClipboardRaceProbe(board: board, followUp: readingFollowUp,
                                             followUpTypes: [.string, restoreType])
        let readingItem = NSPasteboardItem()
        readingItem.setDataProvider(readingRace, forTypes: [.string])
        board.clearContents()
        precondition(board.writeObjects([readingItem]))
        monitor.poll(pasteboard: board)
        precondition(rows() == 2, "content read across a pasteboard change must not be recorded")
        monitor.poll(pasteboard: board)
        precondition(!readingFollowUp.requestedTypes.contains(NSPasteboard.PasteboardType.string.rawValue),
                     "the newer history-restore change must be re-screened without reading its content")
        precondition(rows() == 2, "the newer history-restore change must not be recorded")
        print("Clipboard read gate: disabled, excluded, concealed and restored changes read no content and are never backfilled; changes arriving mid-screen or mid-read are discarded and re-screened")
    }

    static func verifyTypeSpecificActions() async throws {
        func label(_ key: String, table: String? = nil) -> String {
            NSLocalizedString(key, tableName: table, comment: "")
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-type-actions-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 36,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = bitmap.representation(using: .png, properties: [:])!
        let imageFile = root.appending(path: "fixture.png")
        try png.write(to: imageFile)
        let textItem = ClipboardItem(kind: .text, text: "Plain text", byteSize: 10, contentHash: "text")
        let linkItem = ClipboardItem(kind: .text, text: "https://example.com/page", byteSize: 24, contentHash: "link")
        let colorItem = ClipboardItem(kind: .text, text: "#8257F3", byteSize: 7, contentHash: "color")
        let imageItem = ClipboardItem(kind: .image, filePath: imageFile.path, byteSize: png.count, contentHash: "image")
        let items = [textItem, linkItem, colorItem, imageItem]
        let controller = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
        func reset(_ index: Int) {
            controller.items = items
            controller.selection = index
        }

        reset(0)
        precondition(controller.actionKinds == [.preview, .copy, .askAI, .delete, .clearAll],
                     "plain text keeps the shared actions: \(controller.actionKinds)")
        reset(1)
        precondition(controller.actionKinds == [.preview, .copy, .askAI, .delete, .clearAll],
                     "links are plain text and keep the shared actions: \(controller.actionKinds)")
        reset(2)
        let colorActions: [ClipboardHistoryAction] = [.preview, .copy]
            + ScreenColorFormat.allCases.map { .copyColor($0) }
            + [.askAI, .delete, .clearAll]
        precondition(controller.actionKinds == colorActions,
                     "colors add a copy action per color format: \(controller.actionKinds)")
        reset(3)
        precondition(controller.actionKinds == [.preview, .copy, .pinImage, .askAI, .delete, .clearAll],
                     "pinning a history image does not require a paste target")
        precondition(ClipboardHistoryAction.pinImage.actionIcon(destinationIcon: nil) == .glyph("image-plus"))
        let destination = NSImage(size: NSSize(width: 16, height: 16))
        for format in ClipboardImageFormat.allCases {
            let action = ClipboardHistoryAction.pasteImage(format)
            precondition(action.localizedTitle == L10n.format("粘贴为 %@", table: .clipboard, format.rawValue))
            precondition(action.actionIcon(destinationIcon: destination) == .appImage(destination))
            precondition(action.actionIcon(destinationIcon: nil) == .glyph("paste"))
        }
        precondition(ClipboardHistoryAction.copyColor(.rgba).localizedTitle == L10n.format("复制为 %@", "RGBA"))
        precondition(ClipboardHistoryAction.pastePlainText.localizedTitle == label("粘贴为纯文本", table: "Clipboard"))

        guard let color = ClipboardColor(item: colorItem) else { preconditionFailure("color fixture must parse") }
        let opaque = ScreenColor(red: 0x82, green: 0x57, blue: 0xF3)
        for format in ScreenColorFormat.allCases {
            let expected = format == .hex ? "#8257F3" : opaque.formatted(format)
            precondition(color.formatted(format) == expected, "Clipboard color format \(format.rawValue)")
        }
        let translucent = ClipboardItem(kind: .text, text: "#FF880080", byteSize: 9, contentHash: "alpha-color")
        guard let alphaColor = ClipboardColor(item: translucent) else { preconditionFailure("alpha color must parse") }
        let alphaScreen = ScreenColor(red: 255, green: 136, blue: 0, alpha: 128)
        precondition(alphaColor.formatted(.hex) == "#FF880080", "HEX keeps alpha for translucent colors")
        precondition(alphaColor.formatted(.rgba) == alphaScreen.formatted(.rgba))
        precondition(alphaColor.formatted(.hsla) == alphaScreen.formatted(.hsla))

        // A color notation published with a swatch image must stay a color text record.
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        app.settings.clipboardEnabled = true
        app.settings.clipboardExcludedApps = []
        let monitor = ClipboardMonitor(app: app)
        let monitorStore = ClipboardStore(app.store)
        board.clearContents()
        board.setData(png, forType: .png)
        board.setString("#8257F3", forType: .string)
        monitor.poll(pasteboard: board)
        await ClipboardWrites.finishPending()
        let recordedColor = monitorStore.recent(limit: 10).first { $0.text == "#8257F3" }
        precondition(recordedColor?.kind == .text && ClipboardColor(item: recordedColor!)?.hex == "#8257F3",
                     "a color with a swatch image must record as a color text item")
        board.clearContents()
        board.setData(png, forType: .png)
        board.setString("photo_2026.png", forType: .string)
        monitor.poll(pasteboard: board)
        await ClipboardWrites.finishPending()
        precondition(monitorStore.recent(limit: 10).contains { $0.kind == .image },
                     "an image with an ordinary filename text must remain an image item")

        reset(2)
        controller.isActionsMenuPresented = true
        controller.actionSearchQuery = "rgba"
        precondition(controller.actionKinds == [.copyColor(.rgba)], "color format actions are searchable")
        controller.actionSearchQuery = "only-missing"
        precondition(controller.actionKinds.isEmpty)
        controller.actionSearchQuery = ""
        controller.isActionsMenuPresented = false

        let originalClipboard = NSPasteboard.general.pasteboardItems?.map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        } ?? []
        defer {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(originalClipboard.map { values in
                let item = NSPasteboardItem()
                for (type, data) in values { item.setData(data, forType: type) }
                return item
            })
            WindowRoomHUD.shared.dismiss()
        }
        reset(2)
        controller.performSelectedAction(controller.actionKinds.firstIndex(of: .copyColor(.rgba))!)
        precondition(NSPasteboard.general.string(forType: .string) == color.formatted(.rgba) &&
                     NSPasteboard.general.data(forType: .png) == nil,
                     "Copy Color as RGBA writes the formatted color text")
        print("Clipboard type-specific actions passed: text, links, colors, images and copy results")
    }

    static func verifyLinkPresentation() async throws {
        func containsText(_ rootView: NSView, _ needle: String) -> Bool {
            var visited = Set<ObjectIdentifier>()
            func inspect(_ node: AnyObject) -> Bool {
                guard visited.insert(ObjectIdentifier(node)).inserted else { return false }
                if let element = node as? NSAccessibilityProtocol {
                    if let label = element.accessibilityLabel(), label.contains(needle) { return true }
                    if let value = element.accessibilityValue() as? String, value.contains(needle) { return true }
                    if let title = element.accessibilityTitle(), title.contains(needle) { return true }
                    if let children = element.accessibilityChildren() as? [AnyObject] {
                        for child in children where inspect(child) { return true }
                    }
                }
                if let field = node as? NSTextField, field.stringValue.contains(needle) { return true }
                if let text = node as? NSTextView, text.string.contains(needle) { return true }
                if let view = node as? NSView {
                    for subview in view.subviews where inspect(subview) { return true }
                }
                return false
            }
            return inspect(rootView)
        }

        // Only a whole-item http(s) link is treated as a link; prose, emails, colors and files stay plain text.
        let xURL = URL(string: "https://x.com/biggernyabela/status/123")!
        let douyinURL = URL(string: "https://www.douyin.com/?recommend=1")!
        let link = ClipboardItem(kind: .text, text: xURL.absoluteString, byteSize: xURL.absoluteString.utf8.count,
                                 sourceApp: "Google Chrome", sourceBundleID: "com.google.Chrome", contentHash: "link-x")
        precondition(ClipboardAccess.linkURL(for: link)?.absoluteString == xURL.absoluteString)
        let bareLink = ClipboardItem(kind: .text, text: " www.douyin.com/video/1 ", byteSize: 1, contentHash: "link-bare")
        precondition(ClipboardAccess.linkURL(for: bareLink)?.absoluteString == "https://www.douyin.com/video/1")
        for value in ["Read https://x.com/a", "hello@example.org", "#FF8800", "plain text"] {
            let item = ClipboardItem(kind: .text, text: value, byteSize: 1, contentHash: value)
            precondition(ClipboardAccess.linkURL(for: item) == nil, "Must stay plain text: \(value)")
        }
        let fileLink = ClipboardItem(kind: .file, text: xURL.absoluteString, filePath: "/tmp/a",
                                     byteSize: 1, contentHash: "file-link")
        precondition(ClipboardAccess.linkURL(for: fileLink) == nil)

        // Known websites reuse bundled brand artwork; unknown hosts fall back to fetched favicons.
        precondition(CommandIcon.siteKeyword(for: xURL) == "x")
        precondition(CommandIcon.brandAsset(for: xURL) == "CommandX")
        precondition(CommandIcon.brandAsset(for: douyinURL) == "CommandDouyin")
        precondition(CommandIcon.brandAsset(for: URL(string: "https://www.bilibili.com/video/BV1")!) == "CommandBilibili")
        precondition(CommandIcon.brandAsset(for: URL(string: "https://news.example.org/post")!) == nil)

        // Info panel rows vary by item type.
        let linkModel = ClipboardInformationModel(item: link)
        precondition(linkModel.isLink && !linkModel.isColor)
        precondition(linkModel.linkURLText == xURL.absoluteString)
        precondition(linkModel.characterCount == nil && linkModel.colorHex == nil
                        && linkModel.dimensionsText == nil && !linkModel.showsSizeRow)

        let textValue = "Hello, Asky!"
        let textItem = ClipboardItem(kind: .text, text: textValue, byteSize: textValue.utf8.count, contentHash: "text-info")
        let textModel = ClipboardInformationModel(item: textItem)
        precondition(!textModel.isLink && !textModel.isColor)
        precondition(textModel.characterCount == textValue.count)
        precondition(textModel.linkURLText == nil && textModel.colorHex == nil
                        && textModel.dimensionsText == nil && !textModel.showsSizeRow)

        let colorValue = "#FF8800"
        let colorItem = ClipboardItem(kind: .text, text: colorValue, byteSize: colorValue.utf8.count, contentHash: "color-info")
        let colorModel = ClipboardInformationModel(item: colorItem)
        precondition(colorModel.isColor && !colorModel.isLink && colorModel.colorHex == "#FF8800")
        precondition(colorModel.characterCount == nil && colorModel.linkURLText == nil && !colorModel.showsSizeRow)

        let imageItem = ClipboardItem(kind: .image, filePath: "/tmp/missing-info.png", byteSize: 2048, contentHash: "img-info")
        let imageModel = ClipboardInformationModel(item: imageItem)
        precondition(imageModel.dimensionsText != nil && imageModel.showsSizeRow && imageModel.byteSize == 2048)
        precondition(imageModel.characterCount == nil && imageModel.linkURLText == nil && !imageModel.isLink)

        let fileItem = ClipboardItem(kind: .file, filePath: "/tmp/missing-info-file", byteSize: 12, contentHash: "file-info")
        let fileModel = ClipboardInformationModel(item: fileItem)
        precondition(fileModel.dimensionsText == nil && fileModel.showsSizeRow && fileModel.characterCount == nil)

        // Link detail renders the copied link text itself: even with OG metadata available, no preview is fetched.
        let ogURL = URL(string: "https://og.example.test/article")!
        let coverURL = URL(string: "https://og.example.test/cover.png")!
        let cover = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 360,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let coverData = cover.representation(using: .png, properties: [:])!
        _ = try await ChatImageService.shared.seedImageData(coverData, for: coverURL)
        let ogDescription = "A longer open graph description for the clipboard link preview."
        ChatLinkService.shared.seed(url: ogURL, title: "OG Title", description: ogDescription,
                                    image: coverURL, markCompleted: true)
        let ogPreview = ChatLinkService.shared.cachedPreview(for: ogURL)
        precondition(ogPreview?.image == coverURL && ogPreview?.title == "OG Title"
                        && ogPreview?.description == ogDescription)

        let ogItem = ClipboardItem(kind: .text, text: ogURL.absoluteString, byteSize: 1, contentHash: "og-link")
        precondition(ClipboardInformationModel(item: ogItem).linkURLText == ogURL.absoluteString)
        let ogHost = NSHostingView(rootView: ClipboardListDetail(item: ogItem))
        ogHost.frame = NSRect(x: 0, y: 0, width: 460, height: 480)
        let ogWindow = NSWindow(contentRect: ogHost.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        ogWindow.contentView = ogHost
        ogHost.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        ogHost.layoutSubtreeIfNeeded()
        precondition(ChatLinkCard.cachedCoverImage(for: coverURL) == nil,
                     "clipboard link detail must never decode an OG cover image")
        precondition(!containsText(ogHost, "OG Title"),
                     "clipboard link detail must not render OG metadata")
        precondition(containsText(ogHost, ogURL.absoluteString),
                     "clipboard link detail must show the copied link text itself")
        ogWindow.contentView = nil

        print("Clipboard link classification, brand icons, type-specific info rows and plain link text passed")
    }

    static func verifyDetailImageLoading() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-clipboard-detail-image-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let imageURL = root.appending(path: "valid.png")
        let image = NSImage(size: NSSize(width: 320, height: 180))
        image.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 320, height: 180).fill()
        image.unlockFocus()
        try image.tiffRepresentation!.write(to: imageURL)

        let validItem = ClipboardItem(kind: .image, filePath: imageURL.path, byteSize: 1000, contentHash: "valid-img")
        let missingPathItem = ClipboardItem(kind: .image, filePath: nil, byteSize: 1000, contentHash: "nil-path")
        let deletedFileItem = ClipboardItem(kind: .image, filePath: root.appending(path: "missing.img").path,
                                            byteSize: 1000, contentHash: "deleted-img")

        // 1. State resolution: uncached image with path starts in .loading, never .unavailable.
        if case .loading = ClipboardDetailImageState.resolve(item: validItem, loadedKey: nil, loadedState: nil, cachedImage: nil) {
        } else { preconditionFailure("uncached image with filePath must start in .loading") }

        if case .unavailable = ClipboardDetailImageState.resolve(item: missingPathItem, loadedKey: nil, loadedState: nil, cachedImage: nil) {
        } else { preconditionFailure("image without filePath must be .unavailable") }

        // 2. Host ClipboardListDetail for an uncached valid image and check frame 0 BEFORE .task completes.
        let unavailableText = NSLocalizedString("原始图片已不可用", comment: "")
        func containsText(_ rootView: NSView, _ needle: String) -> Bool {
            var visited = Set<ObjectIdentifier>()
            func inspect(_ node: AnyObject) -> Bool {
                guard visited.insert(ObjectIdentifier(node)).inserted else { return false }
                if let element = node as? NSAccessibilityProtocol {
                    if let label = element.accessibilityLabel(), label.contains(needle) { return true }
                    if let value = element.accessibilityValue() as? String, value.contains(needle) { return true }
                    if let title = element.accessibilityTitle(), title.contains(needle) { return true }
                    if let children = element.accessibilityChildren() as? [AnyObject] {
                        for child in children where inspect(child) { return true }
                    }
                }
                if let field = node as? NSTextField, field.stringValue.contains(needle) { return true }
                if let text = node as? NSTextView, text.string.contains(needle) { return true }
                if let view = node as? NSView {
                    for subview in view.subviews where inspect(subview) { return true }
                }
                return false
            }
            return inspect(rootView)
        }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 480),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let validHost = NSHostingView(rootView: ClipboardListDetail(item: validItem))
        validHost.frame = NSRect(x: 0, y: 0, width: 420, height: 480)
        window.contentView = validHost
        validHost.layoutSubtreeIfNeeded()
        precondition(!containsText(validHost, unavailableText),
                     "valid uncached image must never flash unavailable text on initial frame")

        // Wait for async thumbnail load and verify cache population + immediate synchronous cache hit.
        for _ in 0..<40 {
            if ClipboardAccess.cachedThumbnail(at: imageURL.path, maxPixelSize: 1600) != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let cached = ClipboardAccess.cachedThumbnail(at: imageURL.path, maxPixelSize: 1600)
        precondition(cached != nil, "detail view must decode and cache valid image")
        validHost.layoutSubtreeIfNeeded()
        precondition(!containsText(validHost, unavailableText),
                     "valid image must not show unavailable text after loading")

        if case .loaded = ClipboardDetailImageState.resolve(item: validItem, loadedKey: nil, loadedState: nil, cachedImage: cached) {
        } else { preconditionFailure("cached image must resolve immediately to .loaded on frame 0") }

        // Changing filePath on the same item id invalidates a previous unavailable state.
        let repointed = ClipboardItem(id: deletedFileItem.id, kind: .image, filePath: imageURL.path,
                                      byteSize: 1000, contentHash: deletedFileItem.contentHash)
        let oldKey = ClipboardDetailImageState.loadKey(for: deletedFileItem)
        if case .loaded = ClipboardDetailImageState.resolve(item: repointed, loadedKey: oldKey,
                                                            loadedState: .unavailable, cachedImage: cached) {
        } else { preconditionFailure("repointed filePath must invalidate stale unavailable state") }

        // 3. Genuinely missing image file shows unavailable text once async load completes.
        let deletedHost = NSHostingView(rootView: ClipboardListDetail(item: deletedFileItem))
        deletedHost.frame = NSRect(x: 0, y: 0, width: 420, height: 480)
        window.contentView = deletedHost
        deletedHost.layoutSubtreeIfNeeded()
        var showedUnavailable = false
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(25))
            deletedHost.layoutSubtreeIfNeeded()
            if containsText(deletedHost, unavailableText) {
                showedUnavailable = true
                break
            }
        }
        precondition(showedUnavailable, "missing original image file must show unavailable text after load fails")
        window.orderOut(nil)
        print("Clipboard detail image loading & unavailable state passed")
    }

    static func verifyPreviewDetailLayout() async throws {
        // 1. Standard 360 pt detail pane height resolves to the exact fixed preview stage height;
        // shorter viewports clamp gracefully while preserving minimum metadata room.
        let fixedStage = PreviewDetailPane<EmptyView, EmptyView>.previewStageHeight
        precondition(PreviewDetailPane<EmptyView, EmptyView>.resolvedPreviewStageHeight(forAvailableHeight: 360) == fixedStage,
                     "standard detail pane must preserve fixed preview stage height")
        let clampedStage = PreviewDetailPane<EmptyView, EmptyView>.resolvedPreviewStageHeight(forAvailableHeight: 240)
        precondition(clampedStage > 0 && clampedStage < fixedStage,
                     "short viewport must clamp preview stage height without collapsing metadata")

        @MainActor
        final class LayoutProbe {
            var previewHeight: CGFloat = 0
        }

        struct ProbePane: View {
            let rowCount: Int
            let probe: LayoutProbe

            var body: some View {
                PreviewDetailPane {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { probe.previewHeight = $0 }
                } metadata: {
                    PreviewInformation(rows: (0..<rowCount).map { index in
                        .init("字段 \(index + 1)") { Text("值 \(index + 1)") }
                    })
                }
            }
        }

        func scrollViews(in root: NSView) -> [NSScrollView] {
            var result: [NSScrollView] = []
            func walk(_ view: NSView) {
                if let scroll = view as? NSScrollView { result.append(scroll) }
                for child in view.subviews { walk(child) }
            }
            walk(root)
            return result
        }

        func measure(rowCount: Int) async throws -> (previewHeight: CGFloat, docHeight: CGFloat, clipHeight: CGFloat) {
            let probe = LayoutProbe()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 360),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: ProbePane(rowCount: rowCount, probe: probe))
            host.frame = NSRect(x: 0, y: 0, width: 420, height: 360)
            window.contentView = host
            for _ in 0..<20 {
                host.layoutSubtreeIfNeeded()
                if probe.previewHeight > 0, let scroll = scrollViews(in: host).last,
                   let doc = scroll.documentView, doc.frame.height > 0 {
                    let result = (probe.previewHeight, doc.frame.height, scroll.contentView.bounds.height)
                    window.orderOut(nil)
                    return result
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            window.orderOut(nil)
            preconditionFailure("detail layout probe did not settle for \(rowCount) rows")
        }

        let twoRows = try await measure(rowCount: 2)
        let fiveRows = try await measure(rowCount: 5)
        let twelveRows = try await measure(rowCount: 12)

        precondition(abs(twoRows.previewHeight - fixedStage) < 0.5,
                     "2-row detail preview height \(twoRows.previewHeight) must equal \(fixedStage)")
        precondition(abs(fiveRows.previewHeight - fixedStage) < 0.5,
                     "5-row detail preview height \(fiveRows.previewHeight) must equal \(fixedStage)")
        precondition(abs(twelveRows.previewHeight - fixedStage) < 0.5,
                     "12-row detail preview height \(twelveRows.previewHeight) must stay fixed at \(fixedStage) instead of being squeezed")
        precondition(fiveRows.docHeight <= fiveRows.clipHeight + 0.5,
                     "5 standard metadata rows (\(fiveRows.docHeight) pt) should fit inside \(fiveRows.clipHeight) pt without scrolling")
        precondition(twelveRows.docHeight > twelveRows.clipHeight + 40,
                     "12 metadata rows (\(twelveRows.docHeight) pt) must overflow \(twelveRows.clipHeight) pt and scroll independently")

        // 2. Verify PluginDetail with many metadata rows keeps its preview scroll view fixed and makes metadata scrollable.
        let pluginWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 416),
                                    styleMask: [.borderless], backing: .buffered, defer: false)
        let pluginMetadata = (0..<12).map { PluginPage.Metadata(label: "项 \($0)", value: "内容 \($0)") }
        let pluginHost = NSHostingView(rootView: PluginDetail(text: "Preview body", metadata: pluginMetadata))
        pluginHost.frame = NSRect(x: 0, y: 0, width: 420, height: 416)
        pluginWindow.contentView = pluginHost
        var pluginSettled = false
        for _ in 0..<20 {
            pluginHost.layoutSubtreeIfNeeded()
            let scrolls = scrollViews(in: pluginHost)
            if scrolls.count >= 2, let metadataScroll = scrolls.last,
               let doc = metadataScroll.documentView,
               doc.frame.height > metadataScroll.contentView.bounds.height + 40 {
                pluginSettled = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        pluginWindow.orderOut(nil)
        precondition(pluginSettled, "PluginDetail metadata must scroll independently when overflowing")

        print("PreviewDetailPane fixed preview height & scrollable metadata passed")
    }
}


@MainActor
final class ClipboardFileDropReceiver: NSView {
    var urls: [URL] = []
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        urls = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        return !urls.isEmpty
    }
}

@MainActor
final class ClipboardPasteOnlyTextView: NSTextView {
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { [] }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { [] }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { false }
}

/// Publishes a newer pasteboard change while one of its own reads is in flight, simulating another
/// app writing between screening, reading and recording. It deliberately provides no data of its own,
/// so the change being screened still looks recordable.
final class ClipboardRaceProbe: NSObject, NSPasteboardItemDataProvider {
    private(set) var requestedTypes: [String] = []
    private let board: NSPasteboard
    private let followUp: ClipboardReadProbe
    private let followUpTypes: [NSPasteboard.PasteboardType]

    init(board: NSPasteboard, followUp: ClipboardReadProbe, followUpTypes: [NSPasteboard.PasteboardType]) {
        self.board = board
        self.followUp = followUp
        self.followUpTypes = followUpTypes
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        requestedTypes.append(type.rawValue)
        let next = NSPasteboardItem()
        next.setDataProvider(followUp, forTypes: followUpTypes)
        board.clearContents()
        _ = board.writeObjects([next])
    }
}
/// Publishes pasteboard data lazily and records every type a reader materialises.
final class ClipboardReadProbe: NSObject, NSPasteboardItemDataProvider {
    private(set) var requestedTypes: [String] = []
    private let image: Data
    private let text: String

    init(image: Data, text: String) {
        self.image = image
        self.text = text
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        requestedTypes.append(type.rawValue)
        if type == .png || type == .tiff {
            item.setData(image, forType: type)
        } else {
            item.setString(text, forType: type)
        }
    }
}

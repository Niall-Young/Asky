import AppKit
import Contracts
import LocalStore
import ScreenshotCore
import SwiftUI
import ToolService

@main @MainActor
enum PinFromClipboardRegression {
    final class OffscreenPin: ScreenshotPinPanel {
        var presentations = 0
        override var canBecomeKey: Bool { false }
        override func orderFrontRegardless() { presentations += 1 }
        override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
    }

    static func main() async throws {
        precondition(NSApplication.shared.setActivationPolicy(.prohibited))
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            WindowRoomHUD.shared.dismiss()
            try? FileManager.default.removeItem(at: root)
        }
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated && !NSApp.isActive)
        verifyCommand(app)
        let agent = AgentWindowController(model: AgentModel(app: app), presentation: WindowPresentation())
        var panels: [OffscreenPin] = []
        let coordinator = ScreenshotCoordinator(
            app: app, agentWindow: agent, clipboard: ClipboardMonitor(app: app, pasteboard: board),
            pinPasteboard: board,
            checkScreenRecordingPermission: { fatalError("Clipboard pins must not request screen recording") },
            makePinPanel: { rect in
                let panel = OffscreenPin(contentRect: rect)
                panels.append(panel)
                return panel
            }, hideLauncher: {}
        )
        defer { coordinator.pinManager.closeAll() }

        board.setString("no image", forType: .string)
        _ = await coordinator.executeFromRoute(.pinFromClipboard)
        precondition(panels.isEmpty && !WindowRoomHUD.shared.isVisible)
        precondition(WindowRoomHUD.shared.current == StatusToast(message: L10n.text("当前剪贴板中没有可用图片"), kind: .warning))
        print("Empty clipboard HUD: \(WindowRoomHUD.shared.current?.message ?? "")")
        WindowRoomHUD.shared.dismiss()

        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 200,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = bitmap.representation(using: .png, properties: [:])!
        board.clearContents()
        precondition(board.setData(png, forType: .png))
        _ = await coordinator.executeFromRoute(.pinFromClipboard)
        precondition(panels.count == 1)
        let file = root.appending(path: "photo.jpg")
        try bitmap.representation(using: .jpeg, properties: [:])!.write(to: file)
        board.clearContents()
        precondition(board.writeObjects([file as NSURL]))
        _ = await coordinator.executeFromRoute(.pinFromClipboard)
        precondition(panels.count == 2 && WindowRoomHUD.shared.current == nil)

        board.clearContents()
        board.setString("preserve", forType: .string)
        let revision = board.changeCount
        let directory = app.store.clipboardDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var image = ClipboardItem(kind: .image, byteSize: png.count, contentHash: ClipboardMonitor.hash(png))
        let original = directory.appending(path: image.id + ".img")
        try png.write(to: original)
        image.filePath = original.path
        _ = try app.clipboardStore.insert(image)
        let controller = ClipboardController(app: app, pasteTargetProvider: { .unavailable }, imagePasteboard: board)
        var pending: Task<OpenRouteOutcome, Never>?
        controller.onPinImage = { id in
            precondition(id == image.id)
            pending = Task { await coordinator.pinClipboardImage(historyID: id) }
        }
        controller.items = [
            ClipboardItem(kind: .text, text: "plain text", byteSize: 10, contentHash: "text"),
            ClipboardItem(kind: .file, filePath: file.path, byteSize: 42, contentHash: "file"),
            image,
        ]
        for i in controller.items.indices {
            controller.selection = i
            controller.toggleActionsMenu()
            precondition(controller.actionKinds.contains(.pinImage) == (i == 2))
            if i < 2 { controller.toggleActionsMenu() }
        }
        controller.actionSearchQuery = L10n.text("贴图")
        precondition(controller.actionKinds == [.pinImage])
        precondition(controller.actionKinds[0].actionIcon(destinationIcon: nil) == .glyph("image-plus"))
        precondition(MingCute.hasSymbol("image-plus") && MingCute.image("image-plus").isTemplate)
        for appearance in [ColorScheme.light, .dark] {
            let glyph = LauncherActionIconView(icon: ClipboardHistoryAction.pinImage.actionIcon(destinationIcon: nil), size: 16)
                .environment(\.colorScheme, appearance)
            let renderer = ImageRenderer(content: glyph)
            renderer.scale = 2
            guard let rendered = renderer.cgImage else { fatalError("Missing menu icon") }
            let pixels = NSBitmapImageRep(cgImage: rendered)
            precondition((0..<pixels.pixelsHigh).contains { y in
                (0..<pixels.pixelsWide).contains { x in (pixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25 }
            })
        }
        controller.performSelectedAction(0)
        _ = await pending?.value
        precondition(panels.count == 3 && panels.allSatisfy { $0.presentations == 1 && !$0.isVisible })
        precondition(board.changeCount == revision && board.string(forType: .string) == "preserve")
        // A history copy writes PNG/TIFF plus a restore marker. Simulate another app
        // replacing that copy immediately when Launcher returns focus.
        let prepared = await ClipboardAccess.prepareImage(image)
        precondition(prepared?.write(to: board) == true)
        let launcher = LauncherModel(app: app, searchProviders: [])
        launcher.query = "pinfixture"
        launcher.onExecuteScreenshot = { command, hidden, pid in
            coordinator.execute(command, afterHidingLauncher: hidden, preferredExternalPID: pid)
        }
        launcher.onHide = {
            board.clearContents()
            board.setString("new owner", forType: .string)
        }
        launcher.executeSearchCommand(launcher.results.first { $0.target.identifier == ScreenshotCommand.pinFromClipboard.rawValue }!)
        for _ in 0..<200 {
            if !coordinator.screenBusy { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(!coordinator.screenBusy && panels.count == 4 && panels.last?.presentations == 1)
        precondition(board.string(forType: .string) == "new owner" && WindowRoomHUD.shared.current == nil)
        precondition(!controller.isActionsMenuPresented && !NSApp.windows.contains(where: \.isVisible))
        precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
        print("PASS command, alias, shortcut, empty HUD, bitmap, file, image-plus menu, history restore and Launcher focus race. isActive=false Keychain.systemOperationCount=0")
    }

    static func verifyCommand(_ app: AppModel) {
        let command = ScreenshotCommand.pinFromClipboard
        let id = command.rawValue
        let panel = PanelCommand.command(id: id, titleKey: command.defaultTitleKey)
        precondition(PanelCommand.standalone.contains { $0.id == id })
        precondition(HotKeyManager.bindings(in: app.preferences)[.panel(panel)] == nil)
        let shortcut = LauncherActionShortcut(code: 18, modifiers: 0x1800, label: "⌘⇧1")
        app.preferences.searchCommandHotKeys = [id: shortcut]
        app.preferences.commandKeywords[id] = "pinfixture"
        precondition(HotKeyManager.bindings(in: app.preferences)[.panel(panel)] == shortcut)
        let launcher = LauncherModel(app: app, searchProviders: [])
        for query in ["Pin from Clipboard", "从剪贴板贴图", "pinfixture"] {
            launcher.query = query
            precondition(launcher.results.contains { $0.target.identifier == id }, query)
        }
        var dispatched = false
        launcher.onExecuteScreenshot = { action, _, _ in dispatched = action == command }
        launcher.executeSearchCommand(launcher.results.first { $0.target.identifier == id }!)
        precondition(dispatched)
        app.preferences.disabledSearchCommands.insert(id)
        precondition(HotKeyManager.bindings(in: app.preferences)[.panel(panel)] == nil)
        app.preferences.disabledSearchCommands.remove(id)
    }
}

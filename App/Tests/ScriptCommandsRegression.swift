import AppKit
import Contracts
import LocalStore
import Router
import SwiftUI
import Theme
import ToolService

/// Uses the Debug app's real views offscreen without activating the app or registering shortcuts.
@main @MainActor
enum ScriptCommandsRegression {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        precondition(NSApp.activationPolicy() == .prohibited && !NSApp.isActive)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated)
        if CommandLine.arguments.contains("--input-centering") {
            try await inputCenteringChecks()
            precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
            print("PASS offscreen input centering, system Keychain operations=0")
            return
        }
        if CommandLine.arguments.contains("--hotkey-recorder") {
            try await hotKeyRecorderChecks(app)
            precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
            print("PASS offscreen hotkey recorder, system Keychain operations=0")
            return
        }
        if CommandLine.arguments.contains("--action-menus") {
            try await actionMenus(app, target: URL(filePath: ProcessInfo.processInfo.environment["ASKY_SCRIPT_IMAGES"]!))
            precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
            print("PASS offscreen action menus, system Keychain operations=0")
            return
        }
        if CommandLine.arguments.contains("--settings-scroll-samples") {
            NSApp.finishLaunching()
            let target = URL(filePath: ProcessInfo.processInfo.environment["ASKY_SCRIPT_IMAGES"]!)
            try await settingsScrollSamples(app, target: target)
            precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive)
            print("PASS settings scroll samples, system Keychain operations=0")
            return
        }
        if CommandLine.arguments.contains("--launcher-visuals") {
            try await launcherVisuals(app)
            precondition(Keychain.systemOperationCount == 0)
            precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
            print("PASS launcher visuals, system SecItem calls:", Keychain.systemOperationCount)
            return
        }
        if CommandLine.arguments.contains("--select-samples") {
            try await selectSamples(app, target: URL(filePath: ProcessInfo.processInfo.environment["ASKY_SCRIPT_IMAGES"]!))
            precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
            print("PASS offscreen select samples, system Keychain operations=0")
            return
        }
        if CommandLine.arguments.contains("--form-polish") {
            try await polishChecks(app)
            precondition(Keychain.systemOperationCount == 0)
            print("PASS form polish, system Keychain operations=0")
            return
        }
        try await retirementChecks(app)
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        precondition(Keychain.systemOperationCount == 0)
        print("PASS Script Commands retirement, isActive=false, Keychain.systemOperationCount=0")
    }

    static func render(_ view: some View, _ scheme: ColorScheme) async throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.background(SolidWindowPalette.settingsWindowBackground(scheme))
            .environment(\.displayScale, 2).environment(\.colorScheme, scheme))
        let size = NSSize(width: ceil(host.fittingSize.width), height: ceil(host.fittingSize.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        return try await snapshot(window)
    }

    static func bitmap(_ size: NSSize) -> NSBitmapImageRep {
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        image.size = size
        return image
    }

    static func snapshot(_ window: NSWindow) async throws -> NSBitmapImageRep {
        try await Task.sleep(for: .milliseconds(220))
        let view = window.contentView!
        view.layoutSubtreeIfNeeded()
        precondition(!window.isVisible && !NSApp.isActive)
        let image = bitmap(view.bounds.size)
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: view.bounds, to: image)
        }
        return image
    }

    static func save(_ rows: [[NSBitmapImageRep]], to url: URL) throws {
        let size = NSSize(width: rows[0].reduce(0) { $0 + $1.size.width }, height: rows.reduce(0) { $0 + $1[0].size.height })
        let result = bitmap(size)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: result)
        var y = size.height
        for row in rows {
            y -= row[0].size.height
            var x: CGFloat = 0
            for image in row {
                NSGraphicsContext.current!.cgContext.draw(image.cgImage!, in: CGRect(origin: CGPoint(x: x, y: y), size: image.size))
                x += image.size.width
            }
            precondition(x == size.width)
        }
        NSGraphicsContext.restoreGraphicsState()
        try result.representation(using: .png, properties: [:])!.write(to: url)
        print(url.lastPathComponent, result.pixelsWide, result.pixelsHigh)
    }
}

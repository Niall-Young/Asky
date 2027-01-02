import AppKit
import SwiftUI

/// Run alongside the real Launcher hit tests, both normally and with --preview-legacy-material.
@MainActor enum GlassScopeRegression {
    static var supported: Bool {
        guard #available(macOS 26, *) else { return false }
        return !CommandLine.arguments.contains("--preview-legacy-material")
            && !CommandLine.arguments.contains("--preview-macos14")
    }

    static var nativeControls: Bool {
        let workspace = NSWorkspace.shared
        return supported && !workspace.accessibilityDisplayShouldReduceTransparency
            && !workspace.accessibilityDisplayShouldIncreaseContrast
    }

    static func checkPolicy(glass: Bool) {
        precondition(SurfaceCompatibility.supportsLiquidGlass == supported)
        precondition(WindowSurface.usesNativeGlass == (glass && nativeControls))
        precondition(WindowSurface.usesNativeGlass(for: .control) == nativeControls)
        precondition(SurfaceCompatibility.usesNativeGlassControl(
            reduceTransparency: false, contrast: .standard) == supported)
        precondition(!SurfaceCompatibility.usesNativeGlassControl(
            reduceTransparency: true, contrast: .standard))
        precondition(!SurfaceCompatibility.usesNativeGlassControl(
            reduceTransparency: false, contrast: .increased))
        precondition(!SurfaceCompatibility.usesNativeGlassControl(
            forceOpaque: true, reduceTransparency: false, contrast: .standard))
        precondition(!GlassScope.control.allowsGlass(override: false))
        precondition(GlassScope.control.allowsGlass(override: true) == supported)
        print("Glass scope: backdrop=\(glass), supported=\(supported), nativeControls=\(nativeControls)")
    }

    static func capture(_ name: String, _ window: NSWindow, controls: NSView? = nil) throws {
        let image = try OffscreenWindowRenderer.capture(window)
        // Inspect the hosted content, excluding the AppKit window material itself.
        func layers(_ layer: CALayer) -> [CALayer] {
            let type = String(describing: type(of: layer))
            if type.contains("Glass") || type.contains("SDF") { return [layer] }
            return (layer.sublayers ?? []).flatMap { layers($0) }
        }
        let root = controls ?? window.contentView!
        let glass = root.layer.map { layers($0) } ?? []
        print("\(name) glass layers: \(glass.map { "\(type(of: $0)) \($0.bounds.size)" })")
        if let path = ProcessInfo.processInfo.environment["ASKY_GLASS_IMAGES"] {
            let mode = supported ? (SurfaceCompatibility.state.liquidGlassEnabled ? "on" : "off") : "legacy"
            let theme = NSApp.appearance?.name == .darkAqua ? "dark" : "light"
            let output = URL(filePath: path).appending(path: "\(name)-\(mode)-\(theme)@2x.png")
            try image.representation(using: .png, properties: [:])!.write(to: output)
        }
        guard nativeControls else {
            precondition(glass.isEmpty, "Unexpected glass in \(name)")
            return
        }
        // Check each family, not just the presence of a search field or composer.
        let sizes = glass.map { $0.bounds.size }
        let circles = sizes.filter { $0.width == 36 && $0.height == 36 }
        let capsules = sizes.filter { $0.width > 36 && $0.height == 36 }
        switch name {
        case "settings":
            precondition(sizes.filter { $0 == CGSize(width: 32, height: 32) }.count >= 2)
        case "ai", "notes":
            precondition(!circles.isEmpty && !capsules.isEmpty)
        case "launcher":
            precondition(!circles.isEmpty && capsules.count >= 2)
        case "launcher-logo", "launcher-more":
            let width = name == "launcher-logo"
                ? AppMenuWidth.preferred(for: LauncherAppMenuCatalog.items(actions: .preview))
                : LauncherLayout.searchableActionsMenuWidth
            precondition(sizes.contains { abs($0.width - width) < 2 && abs($0.height - 280) < 2 })
            precondition(!capsules.isEmpty && (name == "launcher-logo" || !circles.isEmpty))
        default:
            preconditionFailure("Unverified control group \(name)")
        }
    }

    static func checkWorkspaces(_ app: AppModel) async throws {
        app.preferences.appearance = NSApp.appearance?.name == .darkAqua ? "dark" : "light"
        app.settingsRouter.selectTab(.builtIn)
        let settings = SettingsWindow.make(app: app)
        settings.isReleasedWhenClosed = false
        let ai = AgentWindowController.makeWindow(model: DSAIConversation(.window))
        let controller = NotepadWindowController(app: app)
        let notes = controller.preparePanelForTesting()
        defer {
            settings.close()
            ai.close()
            controller.releaseIfHidden()
        }
        let windows = [("settings", settings as NSWindow), ("ai", ai), ("notes", notes)]
        for (_, window) in windows {
            window.appearance = NSApp.appearance
            window.contentView?.layoutSubtreeIfNeeded()
        }
        try await Task.sleep(for: .milliseconds(450))
        precondition(app.settingsRouter.extensionPath == [.builtInWebSearch])
        for (name, window) in windows {
            window.contentView?.layoutSubtreeIfNeeded()
            try capture(name, window)
        }
    }
}

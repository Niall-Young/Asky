import AppKit
import LocalStore
import SwiftUI

/// ASKY_INTERACTION_GROUP=documentation python3 App/Tests/run-settings-regression.py --settings-interactions
@MainActor
enum SettingsDocumentationRegression {
    static let excluded: Set<SettingsTab> = [.general, .shortcuts, .permissions, .usage, .about]

    static func run() async throws {
        SurfaceCompatibility.state.liquidGlassEnabled = !CommandLine.arguments.contains("--glass-off")
        let published: Set<String> = [
            "what-is-asky", "quick-start", "search", "web-and-terminal", "clipboard", "screenshot",
            "notepad", "snippets", "script-commands", "quick-actions", "ai", "models", "memory",
            "system-integrations", "reminders", "plugins", "plugin-development", "mcp", "shortcuts",
            "url-scheme", "settings", "privacy", "faq"
        ]
        let expected: [String: [SettingsTab]] = [
            "settings": [.iCloudSync, .settingsPages, .backup],
            "search": [.apps, .systemActions, .systemSettings, .shortcutAliases, .calendar, .contacts,
                       .chrome, .search, .windows, .commands],
            "web-and-terminal": [.builtIn, .quicklinks, .calculator, .colorPicker, .terminal],
            "clipboard": [.clipboard], "screenshot": [.screenshot], "snippets": [.snippets],
            "notepad": [.notepad], "models": [.model], "quick-actions": [.quickActions], "ai": [.agent],
            "shortcuts": [.voiceInput], "system-integrations": [.aiCapabilities, .dataAndMCP],
            "mcp": [.mcp], "plugins": [.extensions], "script-commands": [.scriptCommands]
        ]
        let tabs = SettingsTab.allCases + [.builtIn, .commands, .scriptCommands]
        let routes = Dictionary(uniqueKeysWithValues: expected.flatMap { slug, pages in pages.map { ($0, slug) } })
        precondition(Set(routes.keys) == Set(tabs).subtracting(excluded))
        precondition(Set(tabs.filter { $0.documentation == nil }) == excluded)
        for (tab, slug) in routes {
            guard let article = tab.documentation else { preconditionFailure(tab.id) }
            var opened: [URL] = []
            article.button { opened.append($0) }.action()
            precondition(published.contains(slug) && opened.map(\.absoluteString) == ["https://asky.work/docs/\(slug)"], tab.id)
        }
        precondition(SettingsDocumentation.memory.url.absoluteString == "https://asky.work/docs/memory")
        precondition(SettingsDocumentation.label(language: "de-DE") == "Dokumentation anzeigen")
        precondition(SettingsDocumentation.search.button().title == "查看文档教程")
        for scheme in [ColorScheme.light, .dark] {
            try await preview(scheme)
        }
        precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
        print("PASS documentation routes, five exclusions, header spacing and expanded search, isActive=false Keychain.systemOperationCount=0")
    }

    private static func preview(_ scheme: ColorScheme) async throws {
        let probes = (0..<4).map { _ in DSActionProbe() }
        let width = SettingsMetrics.detailMinimumWidth
        let height = SettingsMetrics.headerHeight
        let plus = SettingsPageIconAction(image: Image(mingCute: "plus"), title: L10n.text("添加"),
                                          identifier: "add", action: {})
        var searchFrames: [String: CGRect] = [:]
        var expand: (() -> Void)?
        SettingsPageSearch.onSearchFrame = { searchFrames[$0] = $1 }
        SettingsPageSearch.onSearchButton = { id, _, action in if id == "multi" { expand = action } }
        defer {
            SettingsPageSearch.onSearchFrame = nil
            SettingsPageSearch.onSearchButton = nil
        }
        func search(_ id: String) -> SettingsPageSearch {
            .init(query: .constant(""), prompt: L10n.text("搜索指令或名称"), identifier: id)
        }
        let headers = VStack(spacing: 0) {
            SettingsPageScaffold(tab: .clipboard) { Color.clear }
                .environment(\.dsActionProbe, probes[0])
            SettingsPageScaffold(tab: .apps, search: search("apps")) { Color.clear }
                .environment(\.dsActionProbe, probes[1])
            SettingsPageScaffold(iconAction: plus) {
                SettingsSubpageHeader(title: L10n.text("包含的文件夹"), onBack: {})
            } content: { Color.clear }
                .environment(\.settingsDocumentation, SettingsTab.search.documentation)
                .environment(\.dsActionProbe, probes[2])
            SettingsPageScaffold(tab: .apps, search: search("multi"), iconAction: plus) { Color.clear }
                .environment(\.dsActionProbe, probes[3])
        }
        .frame(width: width, height: 4 * height)
        .background(DSColor.Background.grouped)
        .environment(\.colorScheme, scheme)
        .environment(\.displayScale, 2)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 4 * height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: headers)
        host.wantsLayer = true
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await SettingsInteractionRegression.wait("documentation controls") {
            probes.allSatisfy { $0.frames["settings-documentation"] != nil } && searchFrames.count == 2 && expand != nil
        }
        func verify(expanded: Bool) {
            for (i, probe) in probes.enumerated() {
                guard let docs = probe.frames["settings-documentation"] else { preconditionFailure() }
                precondition(probe.mounts["settings-documentation"] == 1)
                precondition(docs == CGRect(x: width - 18 - 32, y: CGFloat(i) * height + 12, width: 32, height: 32))
                var right = docs.minX
                if i == 1 || i == 3 {
                    let search = searchFrames[i == 1 ? "apps" : "multi"]!
                    precondition(search.midY == docs.midY && right - search.maxX == 8)
                    precondition(search.width == (expanded && i == 3 ? SettingsMetrics.searchFieldWidth : 32))
                    right = search.minX
                }
                if i >= 2 {
                    let add = probe.frames["add"]!
                    precondition(add.midY == docs.midY && right - add.maxX == 8 && add.minX > 0)
                }
            }
        }
        try await SettingsInteractionRegression.pause(200)
        verify(expanded: false)
        host.displayIfNeeded()
        CATransaction.flush()
        let native = WindowSurface.usesNativeGlass(for: .control)
        guard let root = host.layer else { preconditionFailure("Missing Settings header layer") }
        func hasGlass(_ layer: CALayer, at frame: CGRect) -> Bool {
            let name = String(describing: type(of: layer))
            if (name.contains("Glass") || name.contains("SDF")) && layer.convert(layer.bounds, to: root) == frame {
                return true
            }
            return layer.sublayers?.contains { hasGlass($0, at: frame) } == true
        }
        for probe in probes {
            precondition(hasGlass(root, at: probe.frames["settings-documentation"]!) == native)
        }
        print("Documentation buttons: backdrop=\(WindowSurface.usesNativeGlass), nativeControls=\(native)")
        if let path = ProcessInfo.processInfo.environment["ASKY_SETTINGS_IMAGES"] {
            let bitmap = try OffscreenWindowRenderer.capture(window)
            let crop = CGRect(x: bitmap.pixelsWide - 336, y: 0, width: 336, height: bitmap.pixelsHigh)
            let image = NSBitmapImageRep(cgImage: bitmap.cgImage!.cropping(to: crop)!)
            let material = native ? "glass" : "fallback"
            let file = "docs-\(scheme == .dark ? "dark" : "light")-\(material)@2x.png"
            try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: path).appending(path: file))
        }
        expand?()
        try await SettingsInteractionRegression.wait("expanded search") {
            searchFrames["multi"]?.width == SettingsMetrics.searchFieldWidth
        }
        verify(expanded: true)
        precondition(!window.isVisible && !NSApp.isActive)
    }
}

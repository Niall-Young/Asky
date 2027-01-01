import Contracts
import DirectActions
import Router
import LocalStore
import ScreenshotCore
import SwiftUI
import Theme
import ToolService

/// Exercises the real catalog and SwiftUI view without opening a panel or registering hot keys.
@main
@MainActor
enum LauncherCommandArtworkRegression {
    typealias Kind = LauncherFunctionIcon.Kind

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        precondition(Keychain().isIsolated && !NSApp.isActive)
        defer {
            precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive)
            print("Keychain.systemOperationCount = \(Keychain.systemOperationCount), isActive = \(NSApp.isActive)")
        }
        guard let mark = NSImage(named: "AskyLauncherMark") else { fatalError("Missing Asky launcher mark") }
        let size: CGFloat = 22 // Native SVG canvas, independent of the display size.
        precondition(mark.isTemplate && mark.size == NSSize(width: size, height: size))
        verifySettingsSidebar()
        verifyCommandModules()
        try verifySettingsPageArtwork()
        var kinds = AppModel.searchCommands.map { Kind.searchCommand($0.0) }
        precondition(Snippet.listGlyph == "news" && MingCute.hasSymbol(Snippet.listGlyph) && MingCute.image(Snippet.listGlyph).isTemplate)
        precondition(AskyCommandLink.retiredScriptCommandIDs.isDisjoint(with: AppModel.searchCommands.map { $0.0 }))
        precondition(!SettingsTab.allCases.contains(.scriptCommands))
        kinds += QuickAction.Preset.allCases.map { Kind.quickAction($0) }
        kinds += [.quickAction(nil), .quit, .timeZone, .windowRoom(), .windowRoomCapture, .snippetAsk, .nowPlaying, .plugin]
        kinds += SystemActionCatalog.all.map(Kind.systemAction)
        kinds += WindowTilingCatalog.all.map(Kind.windowTiling)

        var names = Set<String>()
        for kind in kinds {
            guard let name = kind.assetName, let image = NSImage(named: name) else {
                fatalError("Missing launcher artwork for \(kind.assetName ?? kind.symbol)")
            }
            precondition(!image.isTemplate && image.size == NSSize(width: 20, height: 20), name)
            precondition(MingCute.hasSymbol(kind.symbol), "Missing fallback for \(name)")
            names.insert(name)
        }
        // Include the four Space navigation and window move commands.
        precondition(names.count == 157 && names.count == kinds.count,
                     "Expected 157 distinct command assets, got \(names.count) for \(kinds.count) commands")
        precondition(names.contains("Launcher-screenshotPinFromClipboard"))
        precondition(ScreenshotCommand.allCommandIDs.count == 7)
        precondition(Kind.searchCommand("newChat").assetName == "Launcher-newChat")
        precondition(Kind.searchCommand("ai").assetName == "Launcher-ai")
        precondition(Kind.searchCommand("ai") == .ai)
        precondition(LauncherAction(action: .askAI(prompt: "test"), source: .askAI).actionIcon == .command(.ai))
        precondition(Kind.searchCommand("clipboard").assetName == "Launcher-clipboard")
        precondition(Kind.searchCommand("colorPicker").assetName == "Launcher-colorPicker")
        precondition(Kind.searchCommand("colorHistory").assetName == "Launcher-colorHistory")
        for id in ScreenshotCommand.allCommandIDs {
            precondition(Kind.searchCommand(id).assetName == "Launcher-" + id)
        }
        for command in ContactsCommand.allCases {
            precondition(Kind.searchCommand(command.rawValue).assetName == "Launcher-" + command.rawValue)
        }
        precondition(Kind.searchCommand("snippets").assetName == "Launcher-snippets")
        precondition(Kind.searchCommand("link").assetName == "Launcher-link")
        precondition(Kind.searchCommand("quickLinks").assetName == "Launcher-quickLinks")
        precondition(Kind.searchCommand("quicklink-create").assetName == "Launcher-quicklink-create")
        precondition(MingCute.hasSymbol(Kind.searchCommand("quicklink-create").symbol))
        precondition(QuicklinkIconCatalog.resolve(nil) == "link" && QuicklinkIconCatalog.resolve("unavailable") == "link")
        precondition(QuicklinkIconCatalog.symbols.allSatisfy(MingCute.hasSymbol))
        for symbol in WindowRoomIconCatalog.curatedSymbols {
            precondition(QuicklinkIconCatalog.resolve(symbol) == symbol)
        }
        precondition(Kind.searchCommand("snippet-create").assetName == "Launcher-snippet-create")
        precondition(Kind.searchCommand("snippet-manage").assetName == "Launcher-snippet-manage")
        precondition(Kind.searchCommand("plugins").assetName == "Launcher-plugins")
        for panel in PanelCommand.calculations + PanelCommand.calendarCommands {
            precondition(Kind.searchCommand(panel.id).assetName == "Launcher-\(panel.id)")
        }
        let custom = Kind.windowRoom("square.grid.2x2")
        precondition(custom.assetName == nil && custom.symbol == "picker-grid")
        kinds.append(custom)
        kinds += SystemSettingCatalog.all.map(Kind.systemSetting)
        try verifyPluginIcons()
        verifyPrivateTabSiteIcons()
        await verifySystemSettings()

        let sources: [(DataSourceID, Kind)] = [
            (.calendar, .calendar), (.contacts, .contacts), (.snippets, .snippets), (.quicklinks, .quickLinks), (.windowManagement, .windowManagement),
            (.systemActions, .systemActions), (.askySettings, .calculator), (.clipboard, .clipboard),
            (.memory, .aiChat), (.notepad, .notepad), (.web, .link), (.plugins, .plugin),
            (.launcher, .applications), (.conversations, .aiChat)
        ]
        var nativeIcons = [DataSourceID: NSImage]()
        for source in DataSourceID.allCases {
            if let id = ToolService.dataSourceApplicationBundleID(source) {
                let icon = await ToolService.loadLauncherPresentation(for: .application(bundleID: id))?.icon
                guard let image = icon ?? (source == .chrome ? NSImage(named: "Browser-chrome") : nil)
                else { fatalError("Missing native artwork for \(source)") }
                nativeIcons[source] = image
            } else {
                precondition(sources.contains { $0.0 == source }, "Missing command artwork for \(source)")
            }
        }
        precondition(NSImage(named: "Browser-chrome") != nil)
        precondition(ConfirmationCenter.dataSource(for: "unrecognized") == nil)
        precondition(ConfirmationCenter.dataSource(for: "mcp_project") == .plugins)
        precondition(ConfirmationCenter.dataSource(for: "calculator_evaluate") == .askySettings)
        let tags = AgentCapabilityCatalog.mentionOrder
            .filter { $0 != .chrome && (DataSourceIcon.commandIcon(for: $0) != nil
                || ToolService.dataSourceApplicationIcon($0) != nil) }
            .map { AgentCapabilityCatalog.tag(for: $0) }
            + ChromeCapability.allCases.map { $0.option.makeTag() }
        for scheme in [ColorScheme.light, .dark] {
            verifyLinkRows(scheme)
            verifyCommandTagsAndMetadata(scheme)
            for id in ScreenshotCommand.allCommandIDs {
                verifyResultIcon(id, scheme)
            }
            for id in ["bookmark", "tabs", "browserHistory", "colorHistory", "link", "quickLinks", "quicklink-create", "contacts", "contacts-create", "contacts-manage"] {
                verifyResultIcon(id, scheme)
            }
            for scale in [1, 2] {
                let tile = LauncherFunctionIcon(kind: .systemAction(SystemActionCatalog.action(for: .darkMode)))
                    .settingsListIcon().padding(2)
                let bitmap = NSBitmapImageRep(data: pixels(tile, scheme, scale))!
                let iconWidth = Int(DSSizing.cellIconSize)
                let paddedWidth = (iconWidth + 4) * scale
                precondition(bitmap.pixelsWide == paddedWidth && bitmap.pixelsHigh == paddedWidth)
                for x in 0..<bitmap.pixelsWide {
                    let visible = bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)!.alphaComponent > 0.5
                    precondition(visible == (2 * scale..<(2 + iconWidth) * scale).contains(x), "Expected a \(iconWidth) pt settings icon")
                }
                let link = Quicklink(name: "Docs", template: "~/Documents", iconSymbol: "book")
                let expectedIcon = LauncherFunctionIcon(kind: .quicklinkIcon("book"))
                let expectedPixels = pixels(expectedIcon, scheme, scale)
                precondition(pixels(QuicklinkArtwork(item: link), scheme, scale) == expectedPixels)
                let defaultPixels = pixels(LauncherFunctionIcon(kind: .quicklinkIcon(nil)), scheme, scale)
                precondition(expectedPixels != defaultPixels)
                precondition(pixels(QuicklinkArtwork(item: link).settingsListIcon(), scheme, scale)
                             == pixels(expectedIcon.settingsListIcon(), scheme, scale))
                let web = Quicklink(name: "Web", template: "https://example.org", applicationPath: "/Applications/Safari.app")
                precondition(pixels(QuicklinkArtwork(item: web), scheme, scale) == defaultPixels)
                let reference = pixels(LauncherFunctionIcon(kind: .quickLinks), scheme, scale)
                for artwork in [defaultPixels, expectedPixels] {
                    verifyQuicklinkTile(artwork, reference: reference, scale: scale)
                }
                for scope in ClipboardAccess.SearchScope.allCases {
                    let icon = scope.typeLabel.label.fixedSize()
                        .frame(width: 16, height: 16, alignment: .leading).clipped()
                    let renderer = ImageRenderer(content: icon
                        .environment(\.colorScheme, scheme)
                        .environment(\.displayScale, CGFloat(scale)))
                    renderer.scale = CGFloat(scale)
                    let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
                    var visible = false
                    for y in 0..<bitmap.pixelsHigh {
                        for x in 0..<bitmap.pixelsWide {
                            let color = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                            guard color.alphaComponent > 0.5 else { continue }
                            visible = true
                            precondition(color.saturationComponent < 0.05, "Colored clipboard filter: \(scope)")
                        }
                    }
                    precondition(visible, "Missing clipboard filter: \(scope)")
                }
                for (source, kind) in sources {
                    guard let name = kind.assetName, let artwork = NSImage(named: name), !artwork.isTemplate
                    else { fatalError("Missing color artwork for \(source)") }
                    let settings = DataAndMCPSettingsView.sourceIcon(source).frame(width: 24, height: 24)
                    let expected = LauncherFunctionIcon(kind: kind)
                    precondition(
                        pixels(settings, scheme, scale) == pixels(expected, scheme, scale),
                        "Incorrect settings artwork for \(source)"
                    )
                    if source != .plugins && ToolService.dataSourceApplicationBundleID(source) == nil {
                        let card = DataSourceIcon(source: source).frame(width: 24, height: 24)
                        precondition(pixels(card, scheme, scale) == pixels(expected, scheme, scale),
                                     "Incorrect chat artwork for \(source)")
                    }
                }
                for (source, icon) in nativeIcons {
                    let card = DataSourceIcon(source: source).frame(width: 24, height: 24)
                    let expected = Image(nsImage: icon).renderingMode(.original).resizable().scaledToFit()
                        .frame(width: 24, height: 24)
                    precondition(pixels(card, scheme, scale) == pixels(expected, scheme, scale),
                                 "Incorrect native chat artwork for \(source)")
                }
                for source in [DataSourceID.plugins, nil] {
                    let tile = DataSourceIcon(source: source)
                    let image = NSBitmapImageRep(data: pixels(tile, scheme, scale))!
                    precondition(image.pixelsWide == 24 * scale && image.pixelsHigh == 24 * scale)
                    let backing = image.colorAt(x: 3 * scale, y: 12 * scale)!
                    precondition(backing.alphaComponent > 0 && backing.alphaComponent < 0.5)
                    precondition(image.colorAt(x: 0, y: 0)!.alphaComponent < backing.alphaComponent)
                }
                for tag in tags {
                    for size in [16, Int(AgentMenuLayout.iconSlotWidth)] {
                        let capability = CapabilityLogo(tag: tag, size: CGFloat(size))
                        let expectedKind: Kind? = switch tag.source {
                        case .snippets: .snippetAsk
                        case .windowManagement: .windowManagement
                        case .systemActions: .systemActions
                        default: nil
                        }
                        if let expectedKind {
                            let expected = LauncherFunctionIcon(kind: expectedKind)
                                .scaleEffect(CGFloat(size) / LauncherIconTile.size)
                                .frame(width: CGFloat(size), height: CGFloat(size)).clipped()
                            precondition(pixels(capability, scheme, scale) == pixels(expected, scheme, scale),
                                         "Incorrect command artwork or position for \(tag.id)")
                        }
                        let logo = capability
                            .padding(2) // Include overflow outside the slot in the measurement.
                            .environment(\.colorScheme, scheme)
                            .environment(\.displayScale, CGFloat(scale))
                        let renderer = ImageRenderer(content: logo)
                        renderer.scale = CGFloat(scale)
                        let pixels = NSBitmapImageRep(cgImage: renderer.cgImage!)
                        let width = (size + 4) * scale
                        precondition(pixels.pixelsWide == width && pixels.pixelsHigh == width)
                        let inset = 2 * scale
                        for i in 0..<width {
                            let inside = (inset..<(width - inset)).contains(i)
                            let horizontal = pixels.colorAt(x: i, y: width / 2)!.alphaComponent > 0.5
                            let vertical = pixels.colorAt(x: width / 2, y: i)!.alphaComponent > 0.5
                            precondition(horizontal == inside && vertical == inside,
                                         "Incorrect visible bounds for \(tag.id) at \(size)pt @\(scale)x, pixel \(i)")
                        }
                        if tag.id == ChromeCapability.bookmarks.rawValue {
                            let edge = pixels.colorAt(x: inset + 2 * scale, y: width / 2)!.usingColorSpace(.sRGB)!
                            precondition(edge.blueComponent > edge.redComponent, "Expected blue bookmark artwork")
                        }
                    }
                }
                for kind in kinds {
                    let view = LauncherFunctionIcon(kind: kind)
                        .foregroundStyle(scheme == .light ? Color.black : Color.white)
                        .environment(\.colorScheme, scheme)
                        .environment(\.displayScale, CGFloat(scale))
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = CGFloat(scale)
                    guard let image = renderer.cgImage, image.width == 24 * scale, image.height == 24 * scale else {
                        fatalError("Incorrect launcher icon layout for \(kind.symbol)")
                    }
                    let pixels = NSBitmapImageRep(cgImage: image)
                    let mid = 12 * scale
                    precondition(pixels.colorAt(x: 0, y: mid)?.alphaComponent == 0, "Missing row inset")
                    precondition(pixels.colorAt(x: mid, y: mid)?.alphaComponent == 1, "Empty tile")
                    if let name = kind.assetName {
                        // Sample the tile corners inside the transparent 24 pt slot.
                        let inset = mid - Int(LauncherIconTile.size) * scale / 2
                        let edges = [inset, image.width - inset - 1]
                        for x in edges {
                            for y in edges {
                                // Allow slight antialiasing at 1×.
                                precondition(pixels.colorAt(x: x, y: y)!.alphaComponent < 0.05,
                                             "Opaque corner in \(name) @\(scale)x at (\(x), \(y))")
                            }
                        }
                    }
                }
            }
        }
        if let dumpFlag = CommandLine.arguments.firstIndex(of: "--dump-preview"),
           CommandLine.arguments.indices.contains(dumpFlag + 1) {
            try await dumpRowPreview(to: URL(filePath: CommandLine.arguments[dumpFlag + 1]))
        }
        print("Verified \(names.count) command icons, \(sources.count) command sources, \(nativeIcons.count) native sources and custom window artwork at 1x and 2x in both appearances")
    }

    private static func verifyCommandModules() {
        let groups: [SettingsTab: [String]] = [
            .agent: ["ai", "newChat"], .apps: ["applications", "menuItems"],
            .search: ["files"], .chrome: ["tabs", "bookmark", "browserHistory", "link"],
            .clipboard: ["clipboard"], .windows: ["windows", "windowManagement"],
            .systemActions: ["systemActions"], .systemSettings: ["systemSettings"], .extensions: ["plugins"],
            .quicklinks: AppModel.quicklinkCommandIDs,
            .shortcutAliases: ["shortcuts"], .screenshot: ScreenshotCommand.allCommandIDs,
            .colorPicker: ["colorPicker", "colorHistory"], .calculator: ["calculator", "conversion", "currency", "calculatorHistory"],
            .calendar: CalendarCommand.allCases.map(\.rawValue), .notepad: NotepadCommand.allCases.map(\.rawValue),
            .contacts: ContactsCommand.allCases.map(\.rawValue), .snippets: SnippetCommand.allCases.map(\.rawValue)
        ]
        precondition(Set(groups.values.joined()) == Set(AppModel.searchCommands.map { $0.0 }))
        for (tab, ids) in groups {
            precondition(SettingsTab.allCases.contains(tab) && !tab.title.isEmpty)
            for id in ids {
                let module = ResultRow.commandModule(id)
                if id == "menuItems" {
                    // SettingsDetailHost redirects the legacy Commands route to the command's owner.
                    precondition(module == .commands && !SettingsTab.commands.title.isEmpty)
                    precondition(CommandsAndAliasesExtensionDescriptor.owner(id) == tab)
                } else {
                    precondition(module == tab, id)
                }
            }
        }
        for site in KeywordCommand.builtIn {
            for kind in ["url", "keyword-match"] {
                let target = TargetRef(kind: kind, identifier: site.url(for: kind == "url" ? "orca" : "")!.absoluteString)
                let result = SearchResult(source: .keyword, target: target, title: site.name, actions: [])
                precondition(ResultRow(result: result, selected: false, keyword: site.keyword).commandModule == .chrome)
            }
        }
        let special: [String: SettingsTab] = [
            LauncherModel.fileSearchKind: .search, "tab-search": .chrome, LauncherModel.bookmarkSearchKind: .chrome,
            LauncherModel.browserHistorySearchKind: .chrome, "quick-action": .quickActions, "window-command": .windows,
            "system-action": .systemActions, SystemSettingsLauncherDomain.resultKind: .systemSettings,
            SettingsPageCommands.resultKind: .settingsPages, "terminal-command": .terminal, "ai": .agent
        ]
        for (kind, tab) in special {
            let result = SearchResult(source: .keyword, target: .init(kind: kind, identifier: "test"), title: "Test", actions: [])
            precondition(ResultRow(result: result, selected: false, keyword: nil).commandModule == tab, kind)
        }
        print("Launcher modules: \(AppModel.searchCommands.count) commands, \(KeywordCommand.builtIn.count) websites, \(special.count) direct kinds")
    }

    private static func verifySettingsSidebar() {
        let titleX = SettingsMetrics.sidebarContentInset + SettingsMetrics.sidebarIconSize + SettingsMetrics.sidebarIconSpacing
        precondition(titleX == 52 && SettingsMetrics.rowTitleSize == 14)
        precondition(Set(SettingsTab.allCases.map(\.iconAsset)).count == SettingsTab.allCases.count)
        precondition(SettingsTab.contacts.iconAsset == "SettingsSidebar-contacts" && !SettingsTab.contacts.iconNeedsDarkSurfaceRim)
        precondition(SettingsTab.screenshot.iconAsset == "SettingsSidebar-screenshot" && SettingsTab.screenshot.iconNeedsDarkSurfaceRim)
        precondition(SettingsTab.settingsPages.iconAsset == "SettingsSidebar-settingsPages")
        precondition(SettingsTab.voiceInput.iconAsset == "SettingsSidebar-VoiceInput")
        let voiceHeader = NSImage(named: SettingsTab.voiceInput.headerIconAsset)
        precondition(voiceHeader?.isTemplate == false && voiceHeader?.size == NSSize(width: 48, height: 48))
        // The gray tiles use cool shadows. Distinguish them from the saturated accent colors.
        let neutral: Set<SettingsTab> = [.general, .shortcuts, .permissions, .iCloudSync, .systemSettings,
                                         .settingsPages, .about]
        for tab in SettingsTab.allCases {
            let name = tab.sidebarIconAsset
            guard let asset = NSImage(named: name) else { fatalError("Missing sidebar icon: \(name)") }
            precondition(!asset.isTemplate && asset.size == NSSize(width: 16, height: 16), name)
            for scheme in [ColorScheme.light, .dark] {
                for scale in [1, 2] {
                    let image = NSBitmapImageRep(data: pixels(SettingsSidebarIcon(tab: tab), scheme, scale))!
                    let edge = 20 * scale
                    precondition(image.pixelsWide == edge && image.pixelsHigh == edge, name)
                    precondition(image.colorAt(x: edge / 2, y: edge / 2)!.alphaComponent > 0.9, name)
                    for x in [0, edge - 1] {
                        for y in [0, edge - 1] {
                            precondition(image.colorAt(x: x, y: y)!.alphaComponent < 0.05, "Opaque corner: \(name)")
                        }
                    }
                    var colored = false
                    for y in 0..<edge {
                        for x in 0..<edge {
                            let color = image.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                            if color.alphaComponent > 0.5 && color.saturationComponent > 0.35 { colored = true }
                        }
                    }
                    precondition(colored == !neutral.contains(tab), "Unexpected sidebar palette: \(name)")
                    let search = SettingsSidebarIcon.searchResult(tab.iconAsset)
                    let result = NSBitmapImageRep(data: pixels(search, scheme, scale))!
                    let expected = NSBitmapImageRep(data: pixels(SettingsSidebarIcon(tab: tab, size: 15), scheme, scale))!
                    precondition(result.pixelsWide == 15 * scale && result.pixelsHigh == 15 * scale, name)
                    // Fractional dark-mode outlines can round differently in a conditional SwiftUI view.
                    let interior = (2 * scale)..<(13 * scale)
                    for y in interior {
                        for x in interior {
                            precondition(result.colorAt(x: x, y: y) == expected.colorAt(x: x, y: y), name)
                        }
                    }
                }
            }
        }
        print("Verified \(SettingsTab.allCases.count) settings sidebar icons and search results at 1x and 2x in both appearances")
    }

    /// Launcher results for "Asky 设置" pages must show each page's own artwork.
    private static func verifySettingsPageArtwork() throws {
        let unknown = Kind.settingsPage("missing-page")
        precondition(unknown.assetName == nil && unknown.symbol == "gearshape")
        let tabs = [SettingsTab.settingsPages] + SettingsPageCommands.allTabs
        precondition(!tabs.isEmpty)
        var rowIcons = Set<Data>()
        for tab in tabs {
            let kind = Kind.settingsPage(tab.rawValue)
            precondition(kind.assetName == tab.headerIconAsset, tab.rawValue)
            precondition(kind.needsDarkSurfaceRim == tab.iconNeedsDarkSurfaceRim, tab.rawValue)
            guard let image = kind.assetName.flatMap({ NSImage(named: $0) }) else {
                fatalError("Missing launcher settings artwork: \(tab.headerIconAsset)")
            }
            precondition(!image.isTemplate, tab.headerIconAsset)
            let result = SearchResult(
                source: .keyword,
                target: TargetRef(kind: SettingsPageCommands.resultKind, identifier: tab.rawValue),
                title: tab.title, subtitle: SettingsPageCommands.groupTitle, actions: [.open]
            )
            for scheme in [ColorScheme.light, .dark] {
                for scale in [1, 2] {
                    let rendered = NSBitmapImageRep(data: pixels(
                        LauncherFunctionIcon(kind: kind)
                            .environment(\.colorScheme, scheme)
                            .environment(\.displayScale, CGFloat(scale)), scheme, scale
                    ))!
                    precondition(rendered.pixelsWide == 24 * scale && rendered.pixelsHigh == 24 * scale)
                    let mid = 12 * scale
                    precondition(rendered.colorAt(x: 0, y: mid)!.alphaComponent == 0, "Missing row inset")
                    precondition(rendered.colorAt(x: mid, y: mid)!.alphaComponent == 1,
                                 "Empty settings tile: \(tab.rawValue)")
                    let inset = mid - Int(LauncherIconTile.size) * scale / 2
                    for x in [inset, rendered.pixelsWide - inset - 1] {
                        for y in [inset, rendered.pixelsHigh - inset - 1] {
                            precondition(rendered.colorAt(x: x, y: y)!.alphaComponent < 0.05,
                                         "Opaque corner in \(tab.headerIconAsset) @\(scale)x at (\(x), \(y))")
                        }
                    }
                }
            }
            let row = ResultRow(result: result, selected: false, keyword: nil, category: .command)
                .frame(width: 300)
            let bitmap = NSBitmapImageRep(data: pixels(row, .light, 2))!
            let glyph = bitmap.cgImage!.cropping(to: CGRect(
                x: Int(LauncherLayout.rowHorizontalPadding * 2),
                y: Int(LauncherLayout.rowHeight - LauncherLayout.rowIconSize),
                width: Int(LauncherLayout.rowIconSize * 2), height: Int(LauncherLayout.rowIconSize * 2)
            ))!
            guard let pixels = glyph.dataProvider?.data as Data? else {
                fatalError("Unable to read settings page row artwork: \(tab.rawValue)")
            }
            rowIcons.insert(pixels)
        }
        precondition(rowIcons.count == tabs.count, "Settings pages share launcher artwork")
        print("Verified \(tabs.count) settings page launcher icons at 1x and 2x in both appearances")
    }

    private static func verifyPluginIcons() throws {
        let root = URL(filePath: FileManager.default.currentDirectoryPath)
        let example = root.appending(path: "examples/plugins/bookmarks")
        let data = try Data(contentsOf: example.appending(path: "asky-plugin.json"))
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: data)
        let logo = NSImage(contentsOf: example.appending(path: manifest.icon!))!
        var command = manifest.commands!.first!
        let tile = Kind.pluginCommand(command, logo: logo)
        precondition(tile.logo == nil && tile.assetName == nil && tile.symbol == "bookmark")
        precondition(tile.background == ToolIconPalette.orange)
        command.iconColor = nil
        precondition(Kind.pluginCommand(command, logo: logo).background == ToolIconPalette.blue)
        command.icon = nil
        let original = Kind.pluginCommand(command, logo: logo)
        let fallback = Kind.pluginCommand(command, logo: nil)
        precondition(original.logo === logo && fallback.assetName == Kind.plugin.assetName)
        for icon in PluginIcon.allCases {
            precondition(MingCute.hasSymbol(icon.symbol))
            _ = MingCute.image(icon.symbol)
        }
        for scheme in [ColorScheme.light, .dark] {
            let expected = Image(nsImage: logo).renderingMode(.original).resizable().scaledToFit()
                .frame(width: 20, height: 20).frame(width: 24, height: 24)
            for scale in [1, 2] {
                precondition(pixels(LauncherFunctionIcon(kind: original), scheme, scale) == pixels(expected, scheme, scale))
                precondition(pixels(LauncherFunctionIcon(kind: fallback), scheme, scale)
                             == pixels(LauncherFunctionIcon(kind: .plugin), scheme, scale))
            }
            let result = SearchResult(source: .keyword, target: .init(kind: "plugin-command", identifier: "bookmarks/main"),
                                      title: command.title, actions: [.open])
            let row = ResultRow(result: result, selected: false, keyword: nil, pluginIcon: tile, category: .command)
                .frame(width: 300)
            let image = NSBitmapImageRep(data: pixels(row, scheme, 2))!
            for x in -4..<48 {
                let pixel = image.colorAt(x: Int(LauncherLayout.rowHorizontalPadding * 2) + x, y: image.pixelsHigh / 2)!
                precondition((pixel.alphaComponent > 0.5) == (0..<44).contains(x))
            }
            let strip = HStack(spacing: 12) {
                LauncherFunctionIcon(kind: original)
                LauncherFunctionIcon(kind: tile)
                LauncherFunctionIcon(kind: fallback)
            }
            .padding(12)
            .background(scheme == .light ? Color.white : Color.black)
            let file = scheme == .light ? "plugin-icons-light.png" : "plugin-icons-dark.png"
            try pixels(strip, scheme, 3).write(to: root.appending(path: "build/" + file))
        }
        print("Verified \(PluginIcon.allCases.count) bundled plugin glyphs, logo, command tile and fallback")
    }

    private static func verifyPrivateTabSiteIcons() {
        let safariURL = URL(string: "https://private-safari.example.test/secret")!
        let safariBrandURL = URL(string: "https://github.com/private/repo")!
        let diaURL = URL(string: "https://private-dia.example.test/secret")!
        let chromeURL = URL(string: "https://public-chrome.example.test/page")!
        let egoURL = URL(string: "https://public-ego.example.test/page")!
        let safariBookmarkURL = URL(string: "https://safari-bm.example.test/")!
        let diaBookmarkURL = URL(string: "https://dia-bm.example.test/")!

        let safariTab = SearchResult(source: .chromeTab, target: .init(kind: "chromeTab", identifier: "safari:1:2"),
                                     title: "Private Safari", subtitle: safariURL.absoluteString, actions: [.switchTo])
        let safariBrandTab = SearchResult(source: .chromeTab, target: .init(kind: "chromeTab", identifier: "safari:1:3"),
                                          title: "GitHub", subtitle: safariBrandURL.absoluteString, actions: [.switchTo])
        let diaTab = SearchResult(source: .chromeTab, target: .init(kind: "chromeTab", identifier: "dia:win-1:tab-2"),
                                  title: "Private Dia", subtitle: diaURL.absoluteString, actions: [.switchTo])
        let chromeTab = SearchResult(source: .chromeTab, target: .init(kind: "chromeTab", identifier: "1:4"),
                                     title: "Public Chrome", subtitle: chromeURL.absoluteString, actions: [.switchTo])
        let egoTab = SearchResult(source: .chromeTab, target: .init(kind: "chromeTab", identifier: "ego:2:5"),
                                  title: "Public Ego", subtitle: egoURL.absoluteString, actions: [.switchTo])
        let safariBookmark = SearchResult(source: .bookmark,
                                          target: .init(kind: "bookmark.safari", identifier: safariBookmarkURL.absoluteString),
                                          title: "Safari Bookmark", subtitle: safariBookmarkURL.absoluteString,
                                          actions: [.openURL(safariBookmarkURL)])
        let diaBookmark = SearchResult(source: .bookmark,
                                       target: .init(kind: "bookmark.dia", identifier: diaBookmarkURL.absoluteString),
                                       title: "Dia Bookmark", subtitle: diaBookmarkURL.absoluteString,
                                       actions: [.openURL(diaBookmarkURL)])

        let targets = LauncherModel.siteIconPrefetchTargets(
            for: [safariTab, safariBrandTab, diaTab, chromeTab, egoTab, safariBookmark, diaBookmark]
        )
        precondition(targets.urls == [chromeURL, egoURL, safariBookmarkURL, diaBookmarkURL],
                     "Private-capable browser tabs must never enter site icon prefetch")
        precondition(targets.byBrowser[.safari] == nil, "Safari has no local favicon database")
        precondition(targets.byBrowser[.chrome] == [chromeURL])
        precondition(targets.byBrowser[.ego] == [egoURL])
        precondition(targets.byBrowser[.dia] == [diaBookmarkURL], "Dia tabs must not query or seed shared favicons")

        precondition(ResultRow.siteIconURL(for: safariTab, category: .browser) == nil)
        precondition(ResultRow.siteIconURL(for: safariBrandTab, category: .browser) == nil)
        precondition(ResultRow.siteIconURL(for: diaTab, category: .browser) == nil)
        precondition(ResultRow.siteIconURL(for: chromeTab, category: .browser) == chromeURL)
        precondition(ResultRow.siteIconURL(for: egoTab, category: .browser) == egoURL)
        precondition(ResultRow.siteIconURL(for: safariBookmark, category: .browser) == safariBookmarkURL)
        precondition(ResultRow.siteIconURL(for: diaBookmark, category: .browser) == diaBookmarkURL)
        precondition(ResultRow.siteIconURL(for: chromeTab, category: .standard) == nil)

        // Even when an origin favicon is already cached or matches a bundled brand, Safari/Dia tabs draw the generic tab icon.
        let swatch = pixels(Color.red.frame(width: 20, height: 20), .light, 1)
        for url in [safariURL, diaURL, chromeURL] {
            ChatLinkService.shared.seedFavicon(swatch, for: url)
        }
        let genericTab = SearchResult(source: .chromeTab, target: .init(kind: "chromeTab", identifier: "1:9"),
                                      title: "Generic", subtitle: "about:blank", actions: [.switchTo])
        func iconPixels(for result: SearchResult, scheme: ColorScheme) -> Data {
            let row = ResultRow(result: result, selected: false, keyword: nil, category: .browser).frame(width: 320)
            let bitmap = NSBitmapImageRep(data: pixels(row, scheme, 2))!
            let crop = bitmap.cgImage!.cropping(to: CGRect(
                x: Int(LauncherLayout.rowHorizontalPadding * 2),
                y: 0,
                width: Int(LauncherLayout.rowIconSize * 2),
                height: bitmap.pixelsHigh
            ))!
            return (crop.dataProvider?.data as Data?)!
        }
        for scheme in [ColorScheme.light, .dark] {
            let expected = iconPixels(for: genericTab, scheme: scheme)
            precondition(iconPixels(for: safariTab, scheme: scheme) == expected,
                         "Safari tabs must use the generic tab icon")
            precondition(iconPixels(for: safariBrandTab, scheme: scheme) == expected,
                         "Safari tabs on bundled brands must still use the generic tab icon")
            precondition(iconPixels(for: diaTab, scheme: scheme) == expected,
                         "Dia tabs must use the generic tab icon")
            precondition(iconPixels(for: chromeTab, scheme: scheme) != expected,
                         "Non-private Chrome tabs should still display cached site favicons")
        }
        print("Verified Safari and Dia tab rows stay off favicon prefetch and render generic tab icons")
    }

    private static func verifySystemSettings() async {
        var native = 0
        for pane in SystemSettingCatalog.all {
            let request = LauncherArtworkRequest.systemSetting(pane.id)
            guard let loaded = await ToolService.loadLauncherPresentation(for: request),
                  let cached = ToolService.cachedLauncherPresentation(for: request) else {
                fatalError("Uncached system setting: \(pane.id)")
            }
            precondition(cached.icon === loaded.icon)
            if loaded.icon != nil { native += 1 }
            if pane.id == .wifi {
                let path = "/System/Library/ExtensionKit/Extensions/Wi-Fi.appex"
                if FileManager.default.fileExists(atPath: path) {
                    let expected = ToolService.rasterizedIcon(NSWorkspace.shared.icon(forFile: path),
                                                             pixelSize: ToolService.launcherArtworkPixels)
                    precondition(loaded.icon?.tiffRepresentation == expected.tiffRepresentation,
                                 "Wi-Fi must use its own extension artwork")
                }
            }
            if pane.id == .headphones { precondition(loaded.icon == nil) }
            let view = LauncherSystemArtwork.systemSetting(pane)
            precondition(view.request == request && view.fallback.symbol == Kind.systemSetting(pane).symbol)
            for scheme in [ColorScheme.light, .dark] {
                for scale in [1, 2] {
                    let actual = pixels(view, scheme, scale)
                    if let icon = loaded.icon {
                        let expected = Image(nsImage: icon).renderingMode(.original).resizable().scaledToFit()
                            .frame(width: 24, height: 24)
                        precondition(actual == pixels(expected, scheme, scale), "Wrong native icon for \(pane.id)")
                    } else {
                        let tile = NSBitmapImageRep(data: actual)!
                        let mid = 12 * scale
                        precondition(tile.pixelsWide == 24 * scale && tile.pixelsHigh == 24 * scale)
                        precondition(tile.colorAt(x: 0, y: mid)?.alphaComponent == 0)
                        precondition(tile.colorAt(x: mid, y: mid)?.alphaComponent == 1,
                                     "Missing fallback for \(pane.id)")
                    }
                }
            }
        }
        print("Native System Settings artwork: \(native)/\(SystemSettingCatalog.all.count)")
    }

    private static func verifyQuicklinkTile(_ artwork: Data, reference: Data, scale: Int) {
        let tile = NSBitmapImageRep(data: artwork)!
        let command = NSBitmapImageRep(data: reference)!
        // Compare both ends of the gradient outside the glyph and search badge.
        for y in [3, 20] {
            let pixel = tile.colorAt(x: 8 * scale, y: y * scale)!.usingColorSpace(.sRGB)!
            let expected = command.colorAt(x: 8 * scale, y: y * scale)!.usingColorSpace(.sRGB)!
            precondition(pixel.alphaComponent == 1 && abs(pixel.redComponent - expected.redComponent) < 0.05
                         && abs(pixel.greenComponent - expected.greenComponent) < 0.05
                         && abs(pixel.blueComponent - expected.blueComponent) < 0.05, "Quicklink gradient mismatch")
        }
        for y in (4 * scale)..<(20 * scale) {
            for x in (4 * scale)..<(20 * scale) {
                let pixel = tile.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                if min(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) > 0.9 { return }
            }
        }
        preconditionFailure("Expected a white Quicklink glyph")
    }

    private static func verifyLinkRows(_ scheme: ColorScheme) {
        // Both hosts use the same bundled icon. Changing the URL must not change the row.
        let short = "https://github.com"
        let long = "https://docs.github.com/articles/using-the-api?section=authentication"
        let sources: [(SearchSource, String)] = [
            (.browserHistory, "history.chrome"), (.bookmark, "bookmark.chrome"), (.chromeTab, "chromeTab")
        ]
        for (source, kind) in sources {
            func result(_ address: String, title: String = "API reference") -> SearchResult {
                SearchResult(source: source, target: .init(kind: kind, identifier: "1:2"),
                             title: title, subtitle: address, actions: [])
            }
            for selected in [true, false] {
                func render(_ address: String) -> Data {
                    let row = ResultRow(result: result(address), selected: selected, keyword: nil, category: .browser)
                    return pixels(row.frame(width: 600), scheme, 2)
                }
                precondition(render(short) == render(long), "Unexpected address in \(kind)")
            }
            precondition(result(long, title: long).launcherRowTitle == "docs.github.com",
                         "Untitled pages should use the host")
        }
        for template in [long, "obsidian://open?vault=Notes", "~/Projects"] {
            let link = Quicklink(name: "Project", template: template)
            func render(_ subtitle: String) -> Data {
                let result = SearchResult(source: .keyword, target: .init(kind: "quicklink", identifier: link.id.uuidString),
                                          title: link.name, subtitle: subtitle, actions: [.open])
                let row = ResultRow(result: result, selected: false, keyword: nil, quicklink: link)
                return pixels(row.frame(width: 600), scheme, 2)
            }
            precondition((render(template) != render("")) == (link.targetKind == .localPath),
                         "Only local paths should appear beside a Quicklink name")
        }
    }

    private static func verifyCommandTagsAndMetadata(_ scheme: ColorScheme) {
        precondition(LauncherLayout.rowHeight == 40 && LauncherLayout.sectionHeaderHeight == 34,
                     "Expected upgraded Launcher row and section header geometry")
        precondition(LauncherTypography.rowTitleSize > LauncherTypography.rowSubtitleSize
                     && LauncherTypography.rowSubtitleSize == 13 && LauncherTypography.rowTagSize == 13
                     && LauncherTypography.rowAccessorySize == 13 && LauncherTypography.sectionHeaderSize == 12,
                     "Expected consistent Launcher metadata and smaller section headings")

        // Filled command tags must paint their interior surface without a bordered keycap outline.
        for text in ["ss", "newcontact", "note", "cb"] {
            let tag = NSBitmapImageRep(data: pixels(LauncherCommandTag(text: text), scheme, 2))!
            let label = Text(verbatim: text).font(LauncherTypography.rowTag).fixedSize()
            let labelWidth = NSBitmapImageRep(data: pixels(label, scheme, 2))!.pixelsWide
            precondition(tag.pixelsHigh == 36 && tag.pixelsWide == labelWidth + 20,
                         "Expected an 18 pt tag with 5 pt padding on each side")
        }
        for permission in [MCPToolPermission.readOnly, .write, .destructive] {
            let reference = DSTag(title: permission.title, tone: .neutral)
            precondition(pixels(permission.tag, scheme, 2) == pixels(reference, scheme, 2),
                         "All MCP permissions must use the neutral Settings tag style")
        }
        let normalTagPixels = pixels(LauncherCommandTag(text: "go", emphasized: false), scheme, 2)
        let tagBitmap = NSBitmapImageRep(data: normalTagPixels)!
        let interiorAlpha = tagBitmap.colorAt(x: 4, y: tagBitmap.pixelsHigh / 2)?.alphaComponent ?? 0
        precondition(interiorAlpha > 0.05, "Expected filled background inside LauncherCommandTag")
        let selectedTagPixels = pixels(LauncherCommandTag(text: "go", emphasized: true), scheme, 2)
        precondition(selectedTagPixels != normalTagPixels, "Selected LauncherCommandTag should lift its fill")

        // Website search rows show the Browser Search module and filled command tag.
        let google = SearchResult(source: .keyword, target: .init(kind: "url", identifier: "https://www.google.com/search?q=orca"),
                                  title: "Google 搜索", actions: [])
        let googleWithTag = ResultRow(result: google, selected: false, keyword: "go", commandTag: "go")
        let googleWithoutTag = ResultRow(result: google, selected: false, keyword: "go", commandTag: "")
        precondition(pixels(googleWithTag.frame(width: 600), scheme, 2) != pixels(googleWithoutTag.frame(width: 600), scheme, 2),
                     "Expected command tag to render on built-in web search row")

        // File rows show abbreviated parent path beside filename.
        let homeFile = SearchResult(source: .file, target: .init(kind: "file", identifier: NSHomeDirectory() + "/orca"),
                                    title: "orca", actions: [])
        let rootFile = SearchResult(source: .file, target: .init(kind: "file", identifier: "/orca"),
                                    title: "orca", actions: [])
        precondition(pixels(ResultRow(result: homeFile, selected: false, keyword: nil).frame(width: 600), scheme, 2)
                     != pixels(ResultRow(result: rootFile, selected: false, keyword: nil).frame(width: 600), scheme, 2),
                     "Expected file row to render parent directory metadata")

        // Search commands show module subtitle and creation commands use semantic accent color.
        let createContact = SearchResult(source: .keyword, target: .init(kind: "search-command", identifier: ContactsCommand.create.rawValue),
                                         title: "新建联系人", actions: [])
        let searchContact = SearchResult(source: .keyword, target: .init(kind: "search-command", identifier: ContactsCommand.search.rawValue),
                                         title: "新建联系人", actions: [])
        precondition(pixels(ResultRow(result: createContact, selected: false, keyword: nil, commandTag: "newcontact").frame(width: 600), scheme, 2)
                     != pixels(ResultRow(result: searchContact, selected: false, keyword: nil, commandTag: "newcontact").frame(width: 600), scheme, 2),
                     "Expected creation commands to differentiate type label color")
    }

    private static func dumpRowPreview(to directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let appPath = "/System/Applications/Notes.app"
        let filePath = URL(filePath: #filePath).path
        for request in [LauncherArtworkRequest.file(path: appPath), .file(path: filePath, includeType: true)] {
            let presentation = await ToolService.loadLauncherPresentation(for: request)
            precondition(presentation?.icon != nil, "Missing preview artwork for \(request)")
        }
        let sampleRows: [(section: String?, row: ResultRow)] = [
            ("常用推荐", ResultRow(
                result: SearchResult(source: .keyword, target: .init(kind: "search-command", identifier: "notepad"),
                                     title: "记事本", actions: []),
                selected: false, keyword: nil, commandTag: "note")),
            (nil, ResultRow(
                result: SearchResult(source: .app, target: .init(kind: "app", identifier: appPath),
                                     title: "备忘录", actions: []),
                selected: false, keyword: nil)),
            ("最近文件", ResultRow(
                result: SearchResult(source: .file, target: .init(kind: "file", identifier: filePath),
                                     title: URL(filePath: filePath).lastPathComponent, actions: []),
                selected: false, keyword: nil)),
            ("搜索指令", ResultRow(
                result: SearchResult(source: .bookmark, target: .init(kind: LauncherModel.bookmarkSearchKind, identifier: "orca"),
                                     title: "搜索书签", subtitle: "orca", actions: []),
                selected: false, keyword: nil, commandTag: "bm")),
            (nil, ResultRow(
                result: SearchResult(source: .chromeTab, target: .init(kind: "tab-search", identifier: "orca"),
                                     title: "搜索开启的标签页", subtitle: "orca", actions: []),
                selected: false, keyword: nil, commandTag: "st")),
            (nil, ResultRow(
                result: SearchResult(source: .keyword, target: .init(kind: "search-command", identifier: ContactsCommand.create.rawValue),
                                     title: "新建联系人", actions: []),
                selected: false, keyword: nil, commandTag: "newcontact")),
            (nil, ResultRow(
                result: SearchResult(source: .keyword, target: .init(kind: "search-command", identifier: SnippetCommand.search.rawValue),
                                     title: "搜索文本片段", actions: []),
                selected: false, keyword: nil, commandTag: "sn")),
            ("系统动作", ResultRow(
                result: SearchResult(source: .keyword, target: .init(kind: "system-action", identifier: SystemActionID.darkMode.rawValue),
                                     title: "深色模式", subtitle: "已开启", actions: []),
                selected: false, keyword: nil, commandTag: "dark")),
            ("AI 扩展", ResultRow(
                result: SearchResult(source: .keyword, target: .init(kind: AICapabilitiesLauncherDomain.targetKind, identifier: "source:calendar"),
                                     title: "询问日历", subtitle: "@calendar", actions: []),
                selected: false, keyword: nil)),
            ("默认搜索", ResultRow(
                result: SearchResult(source: .keyword, target: .init(kind: "url", identifier: "https://www.google.com/search?q=orca"),
                                     title: "Google 搜索", actions: []),
                selected: true, keyword: "go", commandTag: "go")),
            (nil, ResultRow(
                result: SearchResult(source: .keyword, target: .init(kind: "url", identifier: "https://www.youtube.com/results?search_query=orca"),
                                     title: "YouTube 搜索", actions: []),
                selected: false, keyword: "yt", commandTag: "yt")),
            (nil, ResultRow(
                result: SearchResult(source: .keyword, target: .init(kind: "url", identifier: "https://www.douyin.com/search/orca"),
                                     title: "抖音搜索", actions: []),
                selected: false, keyword: "dy", commandTag: "dy")),
        ]
        for scheme in [ColorScheme.dark, .light] {
            let surface = scheme == .dark
                ? Color(.sRGB, red: 0.14, green: 0.14, blue: 0.15, opacity: 1)
                : Color(.sRGB, red: 0.96, green: 0.96, blue: 0.97, opacity: 1)
            let preview = VStack(spacing: 0) {
                ForEach(Array(sampleRows.enumerated()), id: \.offset) { index, item in
                    if let header = item.section {
                        DSLauncherSectionHeader(title: header, isFirst: index == 0)
                    }
                    item.row
                }
            }
            .padding(.horizontal, LauncherLayout.listHorizontalPadding)
            .padding(.bottom, LauncherLayout.listBottomPadding)
            .frame(width: LauncherLayout.toolbarWidth)
            .background(surface)
            let name = scheme == .dark ? "launcher-rows-dark.png" : "launcher-rows-light.png"
            try pixels(preview, scheme, 2).write(to: directory.appending(path: name))
        }
    }

    private static func verifyResultIcon(_ id: String, _ scheme: ColorScheme) {
        let result = SearchResult(source: .keyword, target: .init(kind: "search-command", identifier: id),
                                  title: id, actions: [])
        let row = ResultRow(result: result, selected: false, keyword: nil, category: .command)
            .frame(width: 300)
        let image = NSBitmapImageRep(data: pixels(row, scheme, 2))!
        let start = Int(LauncherLayout.rowHorizontalPadding * 2)
        let mid = image.pixelsHigh / 2
        for i in -4..<48 {
            let visible = image.colorAt(x: start + i, y: mid)!.alphaComponent > 0.5
            precondition(visible == (0..<44).contains(i), "Incorrect result icon bounds for \\(id) at pixel \\(i)")
        }
    }

    private static func pixels(_ view: some View, _ scheme: ColorScheme, _ scale: Int) -> Data {
        let renderer = ImageRenderer(content: view
            .environment(\.colorScheme, scheme)
            .environment(\.displayScale, CGFloat(scale)))
        renderer.scale = CGFloat(scale)
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            fatalError("Unable to render command artwork")
        }
        return data
    }
}

import ApplicationServices
import Carbon.HIToolbox
import Contracts
import Testing
@testable import ToolService

@Suite("ApplicationMenuSearch")
struct ApplicationMenuSearchTests {
    @Test("Flattens nested menus with breadcrumbs and filters disabled, separator, empty, and non-menu items")
    func flattensTreeAndFiltersIneligibleItems() {
        let tree: [ApplicationMenuNode] = [
            ApplicationMenuNode(
                id: "file-bar",
                title: "文件",
                role: kAXMenuBarItemRole as String,
                children: [
                    ApplicationMenuNode(
                        id: "new-window",
                        title: "新建窗口",
                        shortcut: ApplicationMenuShortcutSpec(cmdChar: "N", modifiers: 0)
                    ),
                    ApplicationMenuNode(id: "sep-1", title: "", isSeparator: true),
                    ApplicationMenuNode(id: "sep-2", title: "-", subrole: "AXMenuItemSeparator"),
                    ApplicationMenuNode(id: "empty", title: "   "),
                    ApplicationMenuNode(id: "disabled-leaf", title: "保存", isEnabled: false),
                    ApplicationMenuNode(
                        id: "disabled-sub",
                        title: "停用的子菜单",
                        isEnabled: false,
                        children: [
                            ApplicationMenuNode(id: "disabled-child", title: "不应出现"),
                        ]
                    ),
                    ApplicationMenuNode(
                        id: "export-sub",
                        title: "导出",
                        children: [
                            ApplicationMenuNode(
                                id: "export-pdf",
                                title: "导出为 PDF…",
                                shortcut: ApplicationMenuShortcutSpec(
                                    cmdChar: "E",
                                    modifiers: ApplicationMenuShortcutFormatter.shiftModifierMask
                                )
                            ),
                            ApplicationMenuNode(id: "empty-sub", title: "空子菜单", hasSubmenu: true, children: []),
                        ]
                    ),
                ]
            ),
            ApplicationMenuNode(
                id: "help-bar",
                title: "帮助",
                role: kAXMenuBarItemRole as String,
                children: [
                    ApplicationMenuNode(id: "help-search", title: "搜索", role: kAXTextFieldRole as String),
                    ApplicationMenuNode(id: "help-docs", title: "用户手册"),
                ]
            ),
        ]

        let flattened = ApplicationMenuTreeFlattener.flatten(
            topLevelMenus: tree,
            applicationName: "Preview",
            applicationPath: "/System/Applications/Preview.app",
            processIdentifier: 4242
        )

        #expect(!flattened.isTruncated)
        #expect(flattened.entries.map(\.id) == ["new-window", "export-pdf", "help-docs"])

        let pdf = flattened.entries[1]
        #expect(pdf.title == "导出为 PDF…")
        #expect(pdf.path == ["文件", "导出"])
        #expect(pdf.breadcrumb == "文件 › 导出")
        #expect(pdf.fullPath == "文件 › 导出 › 导出为 PDF…")
        #expect(pdf.shortcut == "⇧⌘E")
        #expect(pdf.applicationName == "Preview")
        #expect(pdf.processIdentifier == 4242)
    }

    @Test("Excludes macOS Apple menu and app Services submenu while preserving app menus")
    func excludesAppleMenuAndAppServicesSubmenu() {
        let tree: [ApplicationMenuNode] = [
            ApplicationMenuNode(
                id: "apple-bar",
                title: "Apple",
                role: kAXMenuBarItemRole as String,
                children: [
                    ApplicationMenuNode(id: "about", title: "关于本机"),
                    ApplicationMenuNode(id: "settings", title: "系统设置…"),
                    ApplicationMenuNode(
                        id: "recent-items",
                        title: "最近使用的项目",
                        children: [
                            ApplicationMenuNode(id: "recent-wechat", title: "微信"),
                            ApplicationMenuNode(id: "recent-figma", title: "Figma"),
                        ]
                    ),
                    ApplicationMenuNode(id: "sleep", title: "睡眠"),
                    ApplicationMenuNode(id: "shutdown-en", title: "Shut Down..."),
                ]
            ),
            ApplicationMenuNode(
                id: "app-bar",
                title: "Xcode",
                role: kAXMenuBarItemRole as String,
                children: [
                    ApplicationMenuNode(id: "about-app", title: "关于 Xcode"),
                    ApplicationMenuNode(
                        id: "app-services",
                        title: "服务",
                        children: [
                            ApplicationMenuNode(id: "service-item", title: "用终端打开"),
                        ]
                    ),
                    ApplicationMenuNode(id: "app-prefs", title: "设置…"),
                ]
            ),
            ApplicationMenuNode(
                id: "debug-bar",
                title: "Debug",
                role: kAXMenuBarItemRole as String,
                children: [
                    ApplicationMenuNode(id: "debug-restart", title: "Restart"),
                    ApplicationMenuNode(
                        id: "non-app-services",
                        title: "Services",
                        children: [
                            ApplicationMenuNode(id: "cloud-service", title: "Deploy Worker"),
                        ]
                    ),
                ]
            ),
        ]

        let flattened = ApplicationMenuTreeFlattener.flatten(
            topLevelMenus: tree,
            applicationName: "Xcode",
            applicationPath: "/Applications/Xcode.app"
        )

        #expect(flattened.entries.map(\.id) == ["about-app", "app-prefs", "debug-restart", "cloud-service"])
    }

    @Test("Enforces depth cap, per-menu child cap, node cap, and immediate cancellation")
    func enforcesTraversalLimitsAndCancellation() {
        // Depth cap: maxDepth = 2 allows top-level (depth 1) and one submenu (depth 2), truncates depth 3.
        let deepTree = [
            ApplicationMenuNode(
                id: "bar",
                title: "View",
                role: kAXMenuBarItemRole as String,
                children: [
                    ApplicationMenuNode(id: "d1", title: "Level 1"),
                    ApplicationMenuNode(
                        id: "sub1",
                        title: "Sub 1",
                        children: [
                            ApplicationMenuNode(id: "d2", title: "Level 2"),
                            ApplicationMenuNode(
                                id: "sub2",
                                title: "Sub 2",
                                children: [
                                    ApplicationMenuNode(id: "d3", title: "Level 3"),
                                ]
                            ),
                        ]
                    ),
                ]
            ),
        ]
        let depthResult = ApplicationMenuTreeFlattener.flatten(
            topLevelMenus: deepTree,
            applicationName: "App",
            applicationPath: "/Applications/App.app",
            limits: ApplicationMenuTraversalLimits(maxDepth: 2, maxNodes: 100, maxItems: 100, maxChildrenPerMenu: 50)
        )
        #expect(depthResult.isTruncated)
        #expect(depthResult.entries.map(\.id) == ["d1", "d2"])

        // Per-menu child cap prevents an oversized History menu from starving sibling Window menu.
        let historyChildren = (0..<20).map { ApplicationMenuNode(id: "h-\($0)", title: "Page \($0)") }
        let wideTree = [
            ApplicationMenuNode(id: "history", title: "History", role: kAXMenuBarItemRole as String, children: historyChildren),
            ApplicationMenuNode(
                id: "window",
                title: "Window",
                role: kAXMenuBarItemRole as String,
                children: [ApplicationMenuNode(id: "zoom", title: "Zoom")]
            ),
        ]
        let wideResult = ApplicationMenuTreeFlattener.flatten(
            topLevelMenus: wideTree,
            applicationName: "Safari",
            applicationPath: "/Applications/Safari.app",
            limits: ApplicationMenuTraversalLimits(maxDepth: 5, maxNodes: 100, maxItems: 100, maxChildrenPerMenu: 3)
        )
        #expect(wideResult.isTruncated)
        #expect(wideResult.entries.map(\.id) == ["h-0", "h-1", "h-2", "zoom"])

        // Cancellation stops immediately.
        var checks = 0
        let cancelledResult = ApplicationMenuTreeFlattener.flatten(
            topLevelMenus: wideTree,
            applicationName: "Safari",
            applicationPath: "/Applications/Safari.app",
            isCancelled: {
                checks += 1
                return checks > 2
            }
        )
        #expect(cancelledResult.entries.count < 2)
    }

    @Test("Formats Carbon Menu Manager modifiers, glyphs, cmdChars, and virtual keys")
    func formatsMenuShortcutsAccurately() {
        // Default modifiers (0) implies Command ⌘.
        #expect(ApplicationMenuShortcutFormatter.format(.init(cmdChar: "s", modifiers: 0)) == "⌘S")
        #expect(ApplicationMenuShortcutFormatter.format(.init(cmdChar: "E", modifiers: ApplicationMenuShortcutFormatter.shiftModifierMask)) == "⇧⌘E")
        #expect(ApplicationMenuShortcutFormatter.format(.init(
            cmdChar: "I",
            modifiers: ApplicationMenuShortcutFormatter.optionModifierMask | ApplicationMenuShortcutFormatter.controlModifierMask
        )) == "⌃⌥⌘I")
        // Bit 3 (noCommandModifierMask) omits Command ⌘.
        #expect(ApplicationMenuShortcutFormatter.format(.init(
            cmdChar: "F",
            modifiers: ApplicationMenuShortcutFormatter.controlModifierMask | ApplicationMenuShortcutFormatter.noCommandModifierMask
        )) == "⌃F")
        // Carbon menu glyphs (Delete Left = 0x17, Return = 0x0B, F5 = 0x73, Escape = 0x1B).
        #expect(ApplicationMenuShortcutFormatter.format(.init(modifiers: 0, glyph: 0x17)) == "⌘⌫")
        #expect(ApplicationMenuShortcutFormatter.format(.init(modifiers: 0, glyph: 0x0B)) == "⌘↩")
        #expect(ApplicationMenuShortcutFormatter.format(.init(
            modifiers: ApplicationMenuShortcutFormatter.noCommandModifierMask,
            glyph: 0x73
        )) == "F5")
        #expect(ApplicationMenuShortcutFormatter.format(.init(modifiers: 0, glyph: 0x1B)) == "⌘⎋")
        // Virtual key fallback when cmdChar & glyph absent.
        #expect(ApplicationMenuShortcutFormatter.format(.init(modifiers: 0, virtualKey: kVK_LeftArrow)) == "⌘←")
        #expect(ApplicationMenuShortcutFormatter.format(.init(modifiers: 0, virtualKey: kVK_Space)) == "⌘Space")
        // Bit 4 (functionModifierMask) emits Globe 🌐 (e.g. Emoji & Symbols, Full Screen, Window Fill/Center).
        #expect(ApplicationMenuShortcutFormatter.format(.init(
            cmdChar: "E",
            modifiers: ApplicationMenuShortcutFormatter.functionModifierMask | ApplicationMenuShortcutFormatter.noCommandModifierMask
        )) == "🌐E")
        #expect(ApplicationMenuShortcutFormatter.format(.init(
            cmdChar: "F",
            modifiers: ApplicationMenuShortcutFormatter.functionModifierMask | ApplicationMenuShortcutFormatter.noCommandModifierMask
        )) == "🌐F")
        #expect(ApplicationMenuShortcutFormatter.format(.init(
            cmdChar: "F",
            modifiers: ApplicationMenuShortcutFormatter.functionModifierMask | ApplicationMenuShortcutFormatter.controlModifierMask | ApplicationMenuShortcutFormatter.noCommandModifierMask
        )) == "🌐⌃F")
        #expect(ApplicationMenuShortcutFormatter.format(.init(
            modifiers: ApplicationMenuShortcutFormatter.functionModifierMask | ApplicationMenuShortcutFormatter.controlModifierMask | ApplicationMenuShortcutFormatter.shiftModifierMask | ApplicationMenuShortcutFormatter.noCommandModifierMask,
            virtualKey: kVK_LeftArrow
        )) == "🌐⌃⇧←")
        // Empty / nil shortcut yields nil.
        #expect(ApplicationMenuShortcutFormatter.format(nil) == nil)
        #expect(ApplicationMenuShortcutFormatter.format(.init(cmdChar: "", modifiers: 8, virtualKey: 0, glyph: 0)) == nil)
    }

    @Test("Extracts tab-delimited shortcuts from Electron/custom menu titles without breaking non-shortcut tabs")
    func parsesTabEmbeddedShortcutsInMenuTitles() {
        #expect(ApplicationMenuTitleParser.parse("强制重新加载\t⌘⇧R") == .init(title: "强制重新加载", embeddedShortcut: "⇧⌘R"))
        #expect(ApplicationMenuTitleParser.parse("设置\t⌘,") == .init(title: "设置", embeddedShortcut: "⌘,"))
        #expect(ApplicationMenuTitleParser.parse("重置尺寸\t⌘0") == .init(title: "重置尺寸", embeddedShortcut: "⌘0"))
        #expect(ApplicationMenuTitleParser.parse("放大\t⌘=, ⌘⇧+, ⌘Numpad +") == .init(title: "放大", embeddedShortcut: "⌘="))
        #expect(ApplicationMenuTitleParser.parse("缩小\t⌘-, ⌘Numpad -") == .init(title: "缩小", embeddedShortcut: "⌘-"))
        #expect(ApplicationMenuTitleParser.parse("打开工作树面板\t⌘J") == .init(title: "打开工作树面板", embeddedShortcut: "⌘J"))
        #expect(ApplicationMenuTitleParser.parse("Save\tCmd+Shift+S") == .init(title: "Save", embeddedShortcut: "⇧⌘S"))
        #expect(ApplicationMenuTitleParser.parse("Toggle\tCtrl+Alt+I") == .init(title: "Toggle", embeddedShortcut: "⌃⌥I"))
        #expect(ApplicationMenuTitleParser.parse("Item\t12 MB") == .init(title: "Item 12 MB", embeddedShortcut: nil))
        #expect(ApplicationMenuTitleParser.parse("普通标题") == .init(title: "普通标题", embeddedShortcut: nil))

        // Tree flattener uses embedded shortcut when AX shortcut is absent, and prefers AX shortcut when both exist.
        let tree = [
            ApplicationMenuNode(
                id: "view",
                title: "查看",
                role: kAXMenuBarItemRole as String,
                children: [
                    ApplicationMenuNode(id: "force-reload", title: "强制重新加载\t⌘⇧R"),
                    ApplicationMenuNode(id: "zoom-in", title: "放大\t⌘=, ⌘⇧+, ⌘Numpad +"),
                    ApplicationMenuNode(
                        id: "ax-preferred",
                        title: "开发者工具\t⌘⇧I",
                        shortcut: ApplicationMenuShortcutSpec(
                            cmdChar: "I",
                            modifiers: ApplicationMenuShortcutFormatter.optionModifierMask
                        )
                    ),
                ]
            ),
        ]
        let flattened = ApplicationMenuTreeFlattener.flatten(
            topLevelMenus: tree,
            applicationName: "Orca",
            applicationPath: "/Applications/Orca.app"
        )
        #expect(flattened.entries.map(\.title) == ["强制重新加载", "放大", "开发者工具"])
        #expect(flattened.entries.map(\.shortcut) == ["⇧⌘R", "⌘=", "⌥⌘I"])
    }

    @Test("Ranks Chinese, English, Pinyin, initials, and breadcrumb path queries accurately")
    func ranksSearchQueriesByTitlePinyinAndBreadcrumb() {
        let entries = [
            ApplicationMenuSnapshot.Entry(
                id: "export-pdf",
                title: "导出为 PDF…",
                path: ["文件", "导出"],
                shortcut: "⇧⌘E",
                applicationName: "Pages"
            ),
            ApplicationMenuSnapshot.Entry(
                id: "export-epub",
                title: "EPUB…",
                path: ["文件", "导出"],
                applicationName: "Pages"
            ),
            ApplicationMenuSnapshot.Entry(
                id: "hide-sidebar",
                title: "隐藏侧边栏",
                path: ["显示"],
                shortcut: "⌥⌘S",
                applicationName: "Pages"
            ),
            ApplicationMenuSnapshot.Entry(
                id: "clear-cache",
                title: "Empty Caches",
                path: ["Develop"],
                shortcut: "⌥⌘E",
                applicationName: "Safari"
            ),
        ]

        // Empty query preserves original menu order.
        let all = ApplicationMenuSnapshot.results(from: entries, query: "")
        #expect(all.map(\.target.identifier) == ["export-pdf", "export-epub", "hide-sidebar", "clear-cache"])

        // Pinyin initials match title above parent-path-only match.
        let dcResults = ApplicationMenuSnapshot.results(from: entries, query: "dc")
        #expect(dcResults.first?.target.identifier == "export-pdf")
        #expect(dcResults.map(\.target.identifier).contains("export-epub"))

        // Full Pinyin initials for Chinese phrase.
        let sidebarResults = ApplicationMenuSnapshot.results(from: entries, query: "yccbl")
        #expect(sidebarResults.map(\.target.identifier) == ["hide-sidebar"])

        // Multi-term path + title search (Chinese Pinyin + English).
        let multiTerm = ApplicationMenuSnapshot.results(from: entries, query: "wj pdf")
        #expect(multiTerm.map(\.target.identifier) == ["export-pdf"])

        // Breadcrumb + title search in English.
        let englishPath = ApplicationMenuSnapshot.results(from: entries, query: "develop cache")
        #expect(englishPath.map(\.target.identifier) == ["clear-cache"])
    }
}

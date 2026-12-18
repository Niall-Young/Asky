import Carbon.HIToolbox
import Contracts
import Testing
@testable import ToolService

@Suite("ApplicationMenuSearch")
struct ApplicationMenuSearchTests {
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

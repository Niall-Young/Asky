import AppKit
import Testing
import Contracts
import ApplicationServices
@testable import ToolService

struct LauncherWindowsTests {
    @Test func excludesChromeHelperSurfacesWithoutDroppingUntitledDocumentWindows() {
        #expect(!LauncherWindowSnapshot.isSearchableWindow(subrole: kAXUnknownSubrole, title: "", hasCloseButton: false))
        #expect(!LauncherWindowSnapshot.isSearchableWindow(subrole: nil, title: " \n", hasCloseButton: false))
        #expect(LauncherWindowSnapshot.isSearchableWindow(subrole: kAXStandardWindowSubrole, title: "", hasCloseButton: false))
        #expect(LauncherWindowSnapshot.isSearchableWindow(subrole: kAXDialogSubrole, title: "", hasCloseButton: false))
        #expect(LauncherWindowSnapshot.isSearchableWindow(subrole: kAXUnknownSubrole, title: "网页", hasCloseButton: false))
        #expect(LauncherWindowSnapshot.isSearchableWindow(subrole: kAXUnknownSubrole, title: "", hasCloseButton: true))
        #expect(LauncherWindowSnapshot.isSearchableWindow(subrole: kAXUnknownSubrole, title: "", hasCloseButton: false, isMinimized: true, canMinimize: true))
        #expect(!LauncherWindowSnapshot.isSearchableWindow(subrole: kAXUnknownSubrole, title: "", hasCloseButton: false, isMinimized: true, canMinimize: false))
    }

    @Test func ordersNonMinimizedByRecencyRankAndMinimizedLast() {
        let unordered: [LauncherWindowSnapshot.Entry] = [
            .init(id: "min-recent", title: "Minimized", application: "Alpha", applicationPath: "", isMinimized: true, appRank: 0),
            .init(id: "back-b", title: "Second", application: "Beta", applicationPath: "", isMinimized: false, appRank: 5),
            .init(id: "front-1", title: "Front A", application: "Gamma", applicationPath: "", isMinimized: false, appRank: 1),
            .init(id: "front-2", title: "Front B", application: "Gamma", applicationPath: "", isMinimized: false, appRank: 1),
            .init(id: "back-a", title: "First", application: "Alpha", applicationPath: "", isMinimized: false, appRank: 5),
        ]
        let ordered = LauncherWindowSnapshot.ordered(unordered)
        #expect(ordered.map(\.id) == ["front-1", "front-2", "back-a", "back-b", "min-recent"])
        let filtered = LauncherWindowSnapshot.results(from: ordered, query: "Gamma")
        #expect(filtered.map(\.target.identifier) == ["front-1", "front-2"])
        let badged = LauncherWindowSnapshot.results(from: ordered, query: "", minimizedLabel: "已最小化")
        #expect(badged.last?.subtitle == "Alpha (已最小化)")
        #expect(badged.first?.subtitle == "Gamma")
    }
    private let entries: [LauncherWindowSnapshot.Entry] = [
        .init(id: "editor-1", title: "README.md", application: "Editor", applicationPath: "/Applications/Editor.app"),
        .init(id: "editor-2", title: "README.md", application: "Editor", applicationPath: "/Applications/Editor.app"),
        .init(id: "browser-1", title: "文档", application: "Browser", applicationPath: "/Applications/Browser.app"),
        .init(id: "untitled", title: "", application: "Editor", applicationPath: "/Applications/Editor.app")
    ]

    @Test func listsDistinctWindowsEvenWhenTitlesMatch() {
        let rows = LauncherWindowSnapshot.results(from: entries, query: "")
        #expect(rows.count == 4)
        #expect(Set(rows.map(\.id)).count == 4)
        #expect(rows[0].target.identifier != rows[1].target.identifier)
        #expect(rows.allSatisfy { $0.primaryAction == .switchTo })
        #expect(rows.last?.title == "Editor")
    }

    @Test func matchesApplicationAndWindowTitleTogether() {
        #expect(LauncherWindowSnapshot.results(from: entries, query: "EDITOR readme").count == 2)
        #expect(LauncherWindowSnapshot.results(from: entries, query: "文档").map(\.target.identifier) == ["browser-1"])
        #expect(LauncherWindowSnapshot.results(from: entries, query: "missing").isEmpty)
    }
}

/// No ordering, activation or Dock animation. Only the state observed by the snapshot changes.
@MainActor private final class SearchWindowFixture: NSWindow {
    var shown = false
    var minimized = false
    override var isVisible: Bool { shown }
    override var isMiniaturized: Bool { minimized }
    override func close() { shown = false; minimized = false }
    override func miniaturize(_ sender: Any?) { shown = false; minimized = true }
}

extension LauncherWindowsTests {
    @Test @MainActor func ownWindowsMatchAndSwitchByIdentityWithoutReopeningClosedWindows() async throws {
        _ = NSApplication.shared
        func fixture() -> SearchWindowFixture {
            SearchWindowFixture(contentRect: .zero, styleMask: [.miniaturizable], backing: .buffered, defer: true)
        }
        let ai = fixture(), settings = fixture(), prewarmed = fixture()
        ai.shown = true
        settings.minimized = true
        var presented: NSWindow?
        let snapshot = LauncherWindowSnapshot.ownSnapshot([
            .init(ai, application: "Asky", title: "Asky AI") { presented = $0 },
            .init(settings, application: "Asky", title: "通用 — Asky 设置") { presented = $0 },
            .init(prewarmed, application: "Asky", title: "Hidden") { _ in Issue.record("Hidden window") }
        ], rank: 2)
        let rows = LauncherWindowSnapshot.results(from: snapshot.entries, query: "asky")
        #expect(rows.count == 2)
        #expect(snapshot.entries.allSatisfy { $0.appRank == 2 && $0.processIdentifier == getpid() })
        let aiID = try #require(LauncherWindowSnapshot.results(from: snapshot.entries, query: "ai").first?.target.identifier)
        let settingsID = try #require(LauncherWindowSnapshot.results(from: snapshot.entries, query: "Asky 设置").first?.target.identifier)
        #expect(snapshot.isOwnWindow(aiID) && !snapshot.isMinimized(aiID))
        #expect(snapshot.isMinimized(settingsID))
        try await ToolService.activateLauncherWindow(settingsID, in: snapshot)
        #expect(presented === settings)
        let updated = try await ToolService.minimizeLauncherWindow(aiID, in: snapshot)
        #expect(updated.isMinimized(aiID) && ai.minimized)
        try await ToolService.activateLauncherWindow(aiID, in: updated)
        #expect(presented === ai)
        try await ToolService.closeLauncherWindow(settingsID, in: updated)
        #expect(await ToolService.waitForLauncherWindowClosed(settingsID, in: updated))
        await #expect(throws: WindowSearchError.unavailable) {
            try await ToolService.activateLauncherWindow(settingsID, in: updated)
        }
        #expect(presented === ai)
        #expect(!updated.removing(id: settingsID).isOwnWindow(settingsID))
    }
}

import Foundation
import LocalStore
import Search
import Testing
import ToolService

struct LauncherCacheTests {
    @Test func cachedSearchUsesOnlyWarmIndexUntilBackgroundRefresh() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "Alpha.app"), withIntermediateDirectories: true)
        let apps = AppsProvider(roots: [root], extraApps: [])
        #expect(await apps.search("Alpha", limit: 3).count == 1)
        try FileManager.default.removeItem(at: root)
        for _ in 0..<10 {
            #expect(apps.searchCached("Alpha", limit: 3)?.first?.title == "Alpha")
        }
        #expect(await apps.search("Alpha", limit: 3).isEmpty)
        #expect(apps.searchCached("Alpha", limit: 3)?.isEmpty == true)
    }

    @Test func calculatorSearchAndDetailsStayInMemoryUntilReload() async throws {
        let store = try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory)
        ToolService.saveCalculatorHistory(expression: "10 USD", result: "70", equation: "10 USD = 70 CNY", in: store)
        let snapshot = await CalculatorHistorySnapshot.load(from: store, retention: .unlimited)
        #expect(snapshot.isCurrent(in: store, retention: .unlimited))
        #expect(!snapshot.isCurrent(in: store, retention: .oneDay))
        try ToolService.clearCalculatorHistory(in: store)
        #expect(!snapshot.isCurrent(in: store, retention: .unlimited))
        let row = try #require(snapshot.search(" CNY ").first)
        #expect(snapshot.record(id: row.id)?.expression == "10 USD")
        #expect(snapshot.search("70").first?.id == row.id)
        let cleared = await CalculatorHistorySnapshot.load(from: store, retention: .unlimited)
        #expect(cleared.search("").isEmpty)
    }
}

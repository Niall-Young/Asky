import Testing
import Foundation
import LocalStore
@testable import ToolService

struct CalculatorHistoryTests {
    @Test func persistsSearchesDeduplicatesAndDeletes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        ToolService.saveCalculatorHistory(expression: "2 + 3", result: "5", in: store)
        ToolService.saveCalculatorHistory(expression: "6 * 7", result: "42", in: store)
        ToolService.saveCalculatorHistory(expression: "2 + 3", result: "5", in: store)
        let reopened = try LocalStore(root: root)
        let records = ToolService.calculatorHistory(in: reopened)
        #expect(records.map(\.result) == ["5", "42"])
        #expect(ToolService.calculatorHistory(in: reopened, query: "6 *").count == 1)
        #expect(ToolService.calculatorHistory(in: reopened, query: "42").count == 1)
        ToolService.deleteCalculatorHistory(id: records[0].id, in: reopened)
        #expect(ToolService.calculatorHistory(in: store).map(\.result) == ["42"])
    }

    @Test func preservesLegacyCalculationsAndConversionSnapshots() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        store.setCodableSetting("launcher.calculatorHistory", [["id": "old", "expression": "1+2", "result": "3"]])
        for code in ["USD", "EUR", "USD"] {
            ToolService.saveCalculatorHistory(expression: "10 CNY", result: "1.00",
                                              equation: "10 CNY = 1.00 \(code)", in: store)
        }
        let reopened = try LocalStore(root: root)
        let records = ToolService.calculatorHistory(in: reopened)
        #expect(records.map(\.equation) == ["10 CNY = 1.00 USD", "10 CNY = 1.00 EUR", nil])
        #expect(records.last?.id == "old")
        #expect(records.last?.createdAt == nil)
        #expect(records.first?.createdAt != nil)
        #expect(ToolService.calculatorHistoryRecord(id: records[0].id, in: reopened)?.equation == "10 CNY = 1.00 USD")
        #expect(ToolService.calculatorHistory(in: reopened, query: "usd").count == 1)
    }

    @Test func timedRetentionFiltersBetweenCleanupsAndPersistsExpiry() throws {
        let store = try LocalStore(inMemoryWithRoot: URL(filePath: "/tmp/calculator-retention-tests"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cutoff = now.addingTimeInterval(-7 * 86400)
        store.setCodableSetting("launcher.calculatorHistory", [
            CalculatorHistoryRecord(id: "new", expression: "1 km", result: "1000", equation: "1 km = 1000 m",
                                    createdAt: cutoff.addingTimeInterval(1)),
            CalculatorHistoryRecord(id: "boundary", expression: "1+1", result: "2", createdAt: cutoff),
            CalculatorHistoryRecord(id: "legacy", expression: "2+2", result: "4")
        ])
        #expect(try !ToolService.cleanupCalculatorHistory(in: store, retention: .unlimited, now: now))
        #expect(ToolService.calculatorHistory(in: store).count == 3)
        let matches = ToolService.calculatorHistory(in: store, query: "1", retention: .sevenDays, now: now)
        #expect(matches.map(\.id) == ["new"])
        #expect(try ToolService.cleanupCalculatorHistory(in: store, retention: .sevenDays, now: now))
        #expect(ToolService.calculatorHistory(in: store).map(\.id) == ["new", "legacy"])
        #expect(ToolService.calculatorHistoryRecord(id: "legacy", in: store)?.createdAt == nil)
        #expect(try !ToolService.cleanupCalculatorHistory(in: store, retention: .sevenDays, now: now))
        #expect(try ToolService.cleanupCalculatorHistory(in: store, retention: .sevenDays, now: now.addingTimeInterval(7 * 86400)))
        #expect(ToolService.calculatorHistory(in: store).isEmpty)
    }

    @Test func clearingHistoryOnlyDeletesCalculatorRecords() throws {
        let store = try LocalStore(inMemoryWithRoot: URL(filePath: "/tmp/calculator-clear-tests"))
        store.setSetting("unrelated", "keep")
        ToolService.saveCalculatorHistory(expression: "1+1", result: "2", in: store)
        ToolService.saveCalculatorHistory(expression: "1 USD", result: "7", equation: "1 USD = 7 CNY", in: store)
        try ToolService.clearCalculatorHistory(in: store)
        try ToolService.clearCalculatorHistory(in: store)
        #expect(store.setting("launcher.calculatorHistory") == nil)
        #expect(store.setting("unrelated") == "keep")
    }

    @Test func retainsOnlyNewest200() throws {
        let store = try LocalStore(inMemoryWithRoot: URL(filePath: "/tmp/calculator-history-tests"))
        for index in 0..<205 {
            ToolService.saveCalculatorHistory(expression: "\(index) + 1", result: "\(index + 1)", in: store)
        }
        let records = ToolService.calculatorHistory(in: store)
        #expect(records.count == 200)
        #expect(records.first?.result == "205")
        #expect(records.last?.result == "6")
    }
}

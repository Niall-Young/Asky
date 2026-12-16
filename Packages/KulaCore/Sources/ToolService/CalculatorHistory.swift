import AppKit
import LocalStore

public enum CalculatorHistoryRetention: Int, Sendable {
    case oneDay = 1, sevenDays = 7, thirtyDays = 30, ninetyDays = 90, unlimited = 0

    fileprivate func cutoff(at now: Date) -> Date? {
        self == .unlimited ? nil : now.addingTimeInterval(-Double(rawValue) * 86400)
    }
}

public struct CalculatorHistoryRecord: Codable, Sendable, Identifiable {
    public let id: String
    public let expression: String
    public let result: String
    /// Conversion snapshot with both units or currencies. Legacy arithmetic records have no snapshot.
    public let equation: String?
    public let createdAt: Date?
    // Undated legacy records start aging when timed retention is first enabled.
    // Keep the actual creation date unknown in the history preview.
    fileprivate var retentionStartedAt: Date?

    fileprivate func expired(beforeOrAt cutoff: Date) -> Bool {
        guard let date = createdAt ?? retentionStartedAt else { return false }
        return date <= cutoff
    }

    public init(id: String, expression: String, result: String, equation: String? = nil, createdAt: Date? = nil) {
        self.id = id
        self.expression = expression
        self.result = result
        self.equation = equation
        self.createdAt = createdAt
    }
}

extension ToolService {
    private static let calculatorHistoryKey = "launcher.calculatorHistory"

    private static let calculatorHistoryLimit = 200

    @discardableResult
    public static func cleanupCalculatorHistory(in store: LocalStore, retention: CalculatorHistoryRetention,
                                                now: Date = Date()) throws -> Bool {
        guard let cutoff = retention.cutoff(at: now),
              var records = store.codableSetting(calculatorHistoryKey, as: [CalculatorHistoryRecord].self) else { return false }
        let previousCount = records.count
        records.removeAll { $0.expired(beforeOrAt: cutoff) }
        var changed = records.count != previousCount
        for index in records.indices where records[index].createdAt == nil && records[index].retentionStartedAt == nil {
            records[index].retentionStartedAt = now
            changed = true
        }
        guard changed else { return false }
        let data = try JSONEncoder().encode(records)
        try store.replaceSettings([(calculatorHistoryKey, String(decoding: data, as: UTF8.self))])
        return true
    }

    public static func clearCalculatorHistory(in store: LocalStore) throws {
        try store.replaceSettings([(calculatorHistoryKey, nil)])
    }

    /// A bounded local history, newest first. Search preserves recency order.
    public static func calculatorHistory(in store: LocalStore, query: String = "",
                                         retention: CalculatorHistoryRetention = .unlimited, now: Date = Date()) -> [CalculatorHistoryRecord] {
        let records = store.codableSetting(calculatorHistoryKey, as: [CalculatorHistoryRecord].self) ?? []
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let cutoff = retention.cutoff(at: now)
        return records.prefix(calculatorHistoryLimit).filter { record in
            if let cutoff, record.expired(beforeOrAt: cutoff) { return false }
            return text.isEmpty || record.expression.localizedStandardContains(text) || record.result.localizedStandardContains(text)
                || record.equation?.localizedStandardContains(text) == true
        }
    }

    public static func saveCalculatorHistory(expression: String, result: String, equation: String? = nil, in store: LocalStore,
                                             retention: CalculatorHistoryRetention = .unlimited) {
        let expression = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expression.isEmpty, !result.isEmpty else { return }
        var records = calculatorHistory(in: store, retention: retention)
        records.removeAll { $0.expression == expression && $0.result == result && $0.equation == equation }
        records.insert(CalculatorHistoryRecord(id: UUID().uuidString, expression: expression, result: result, equation: equation, createdAt: Date()), at: 0)
        store.setCodableSetting(calculatorHistoryKey, Array(records.prefix(calculatorHistoryLimit)))
    }

    public static func calculatorHistoryRecord(id: String, in store: LocalStore) -> CalculatorHistoryRecord? {
        let records = store.codableSetting(calculatorHistoryKey, as: [CalculatorHistoryRecord].self) ?? []
        return records.first { $0.id == id }
    }

    public static func deleteCalculatorHistory(id: String, in store: LocalStore) {
        store.setCodableSetting(calculatorHistoryKey, calculatorHistory(in: store).filter { $0.id != id })
    }

    @MainActor
    public static func copyCalculatorResult(_ value: String) -> Bool {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(value, forType: .string)
    }
}

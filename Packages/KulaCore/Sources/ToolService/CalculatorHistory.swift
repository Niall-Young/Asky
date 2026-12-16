import AppKit
import LocalStore

public struct CalculatorHistoryRecord: Codable, Sendable, Identifiable {
    public let id: String
    public let expression: String
    public let result: String
    /// Conversion snapshot with both units or currencies. Legacy arithmetic records have no snapshot.
    public let equation: String?
    public let createdAt: Date?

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

    /// A bounded local history, newest first. Search preserves recency order.
    public static func calculatorHistory(in store: LocalStore, query: String = "") -> [CalculatorHistoryRecord] {
        let records = store.codableSetting(calculatorHistoryKey, as: [CalculatorHistoryRecord].self) ?? []
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return Array(records.prefix(200)).filter {
            text.isEmpty || $0.expression.localizedStandardContains(text) || $0.result.localizedStandardContains(text)
                || $0.equation?.localizedStandardContains(text) == true
        }
    }

    public static func saveCalculatorHistory(expression: String, result: String, equation: String? = nil, in store: LocalStore) {
        let expression = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expression.isEmpty, !result.isEmpty else { return }
        var records = calculatorHistory(in: store)
        records.removeAll { $0.expression == expression && $0.result == result && $0.equation == equation }
        records.insert(CalculatorHistoryRecord(id: UUID().uuidString, expression: expression, result: result, equation: equation, createdAt: Date()), at: 0)
        store.setCodableSetting(calculatorHistoryKey, Array(records.prefix(200)))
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

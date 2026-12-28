import Contracts
import DirectActions
import Foundation
import Router
import Search
import ToolService

extension CalculatorHistoryRecord {
    private static let currencyCodes = Set(CurrencyPresentation.allCodes)

    // Use the saved equation, including its original currency pair, even if the
    // preferred target has changed since the calculation was made.
    var launcherCategory: LauncherFilter {
        guard let equation else { return .calculator }
        let parts = equation.split(separator: " ")
        if parts.count == 5, parts[2] == "=", Self.currencyCodes.contains(String(parts[1])),
           Self.currencyCodes.contains(String(parts[4])) { return .currency }
        return .conversion
    }
}

extension LauncherModel {
    /// Calculator, unit, currency and timezone results share the same answer actions.
    struct CalculationAnswer: Equatable {
        /// Re-enterable answer for ⌘↵, e.g. `0.04 CNY`.
        let answer: String
        /// Whole calculation for ⇧⌘↵, e.g. `1 JPY = 0.04 CNY`.
        let expression: String
    }

    var defaultCurrencyCode: String { app.preferences.defaultCurrencyCode }
    var defaultTimeZoneIdentifier: String { app.preferences.defaultTimeZoneIdentifier }
    var useNumberGroupingSeparator: Bool { app.preferences.useNumberGroupingSeparator }

    func refreshConversionDefaults() {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        switch router.route(query) {
        case .currency, .timeZone:
            update()
        default:
            break
        }
    }

    func refreshNumberFormatting() {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        switch router.route(query) {
        case .calculation, .conversion, .currency:
            update()
        default:
            break
        }
    }

    /// In a dedicated panel, partial input must never fall through to general search or other tools.
    var scopedCalculationRoute: Route? {
        switch filter {
        case .calculator, .conversion, .currency:
            let route = router.route(query)
            switch (filter, route) {
            case (.calculator, .calculation), (.calculator, .timestamp), (.conversion, .timestamp), (.conversion, .conversion), (.currency, .currency):
                return route
            default:
                return .empty
            }
        default:
            return nil
        }
    }

    var timestampConversion: UnixTimestampConversion? {
        guard case .timestamp(let value) = cachedRoute else { return nil }
        return value
    }

    var calculation: (expression: String, result: String)? {
        if let timestampConversion { return (timestampConversion.input, timestampConversion.output) }
        guard case .calculation(_, let value) = cachedRoute else { return nil }
        return (query, Calculator.format(value, groupingSeparator: useNumberGroupingSeparator))
    }

    var unitConversion: ConversionResult? {
        guard case .conversion(let value) = cachedRoute else { return nil }
        return value
    }

    var hasAnswerCard: Bool {
        if case .calculation = cachedRoute { return true }
        return timestampConversion != nil || unitConversion != nil || currencyConversion != nil || timeZoneConversions.count == 1
    }

    var calculationCompletion: String? { calculation.map { "= " + $0.result } }

    static func currencyAmountText(_ value: Double, groupingSeparator: Bool = false) -> String {
        Calculator.format(value, fractionDigits: 2, groupingSeparator: groupingSeparator)
    }

    static func currencyRow(_ r: CurrencyResult, groupingSeparator: Bool) -> SearchResult? {
        guard case .converted(let value, _, _, _, let q) = r else { return nil }
        let v = currencyAmountText(value, groupingSeparator: groupingSeparator)
        return SearchResult(source: .currency, target: TargetRef(kind: "fx", identifier: q.to),
                            title: "\(CurrencyPresentation.name(for: q.to)) \(q.to) \(v)",
                            subtitle: "",
                            actions: [.copy(v)], score: 100)
    }

    static func timeZoneRow(_ r: TimeZoneConversionResult) -> SearchResult {
        let offset = r.target.offsetText == r.target.name ? "" : " \(r.target.offsetText)"
        let badge = r.target.badgeText.map { " \($0)" } ?? ""
        return SearchResult(
            source: .timeZone,
            target: TargetRef(kind: "tz", identifier: r.target.identifier),
            title: "\(r.target.name)\(offset) \(r.target.formattedTime)\(badge)",
            subtitle: "",
            actions: [.copy(r.target.formattedTime)],
            score: 100
        )
    }

    private func applyCurrencyResult(_ result: CurrencyResult?) {
        guard let result, let row = Self.currencyRow(result, groupingSeparator: useNumberGroupingSeparator) else {
            currencyConversion = nil
            direct = []
            if case .unavailable(let reason) = result { status = reason }
            return
        }
        currencyConversion = result
        direct = [row]
    }

    func copyLauncherResult(_ text: String, for result: SearchResult) {
        let copied = (result.mayBePrivateTab || result.source == .browserHistory) ? transientCopier(text) : resultCopier(text)
        guard copied else { return }
        if [.calculator, .currency, .conversion].contains(result.source),
           let answer = calculationAnswer(for: result), case .copy(let value) = result.primaryAction {
            // Retain the original input for replay and the conversion result for display.
            ToolService.saveCalculatorHistory(expression: query, result: value,
                equation: result.source == .calculator ? nil : answer.expression, in: app.store,
                retention: app.settings.calculatorHistoryRetention)
        }
        onHide()
        showToast(L10n.text("已复制"), kind: .success)
    }

    func searchCalculatorHistory() {
        batches = []
        isSearching = false
        remainingSearchProviders = 0
        let source: SearchSource = switch filter {
        case .conversion: .conversion
        case .currency: .currency
        default: .calculator
        }
        let retention = app.settings.calculatorHistoryRetention
        guard let calculatorSnapshot, calculatorSnapshot.isCurrent(in: app.store, retention: retention) else {
            isSearching = true
            direct = []
            publish()
            guard calculatorHistoryTask == nil else { return }
            calculatorHistoryTask = Task { [weak self, store = app.store] in
                let snapshot = await CalculatorHistorySnapshot.load(from: store, retention: retention)
                guard let self else { return }
                self.calculatorHistoryTask = nil
                self.calculatorSnapshot = snapshot
                guard self.filter == .calculatorHistory ||
                    ([.calculator, .conversion, .currency].contains(self.filter) &&
                     self.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) else { return }
                self.searchCalculatorHistory()
            }
            return
        }
        direct = calculatorSnapshot.search(inputText).compactMap { record in
            guard filter == .calculatorHistory || record.launcherCategory == filter else { return nil }
            return SearchResult(source: source,
                         target: TargetRef(kind: "calculator-history", identifier: record.id),
                         title: record.equation ?? "\(record.expression) = \(record.result)",
                         actions: [.copy(record.result)], score: 100)
        }
        publish()
        if let previous = historySelectionAfterDelete {
            historySelectionAfterDelete = nil
            selection = min(previous, max(0, results.count - 1))
        }
    }

    // The router already resolved the user's preferred target (or an explicit "in" pair).
    // Keep explicit multi-city comparisons, but never expand a default into every preset.
    func handleTimeZoneRoute(_ query: TimeZoneQuery) {
        var pair = query
        pair.showsAllTimeZones = false
        timeZoneConversions = TimeZoneConverter.conversions(pair)
        direct = timeZoneConversions.map(Self.timeZoneRow)
    }

    func handleCurrencyRoute(_ query: CurrencyQuery) {
        var pair = query
        pair.showsAllCurrencies = false
        let exchange = app.exchange
        let cached = ToolService.cachedLauncherCurrencyResults(pair, service: exchange)
        if let cached {
            applyCurrencyResult(cached.results.first)
            guard cached.needsRefresh else { return }
        } else {
            isSearching = true
        }
        currencyTask = Task { [weak self, pair] in
            let loadingHint = Task { @MainActor [weak self] in
                guard cached == nil else { return }
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                self?.status = L10n.text("正在获取汇率…")
            }
            defer { loadingHint.cancel() }
            let rows = await withTaskCancellationHandler {
                await ToolService.launcherCurrencyResults(pair, service: exchange)
            } onCancel: {
                loadingHint.cancel()
            }
            guard !Task.isCancelled, let self else { return }
            self.isSearching = false
            self.status = nil
            self.applyCurrencyResult(rows.first)
            self.publish()
        }
    }

    var answerCardLabel: String {
        results.first.flatMap { calculationAnswer(for: $0)?.expression } ?? ""
    }

    var selectedCalculationAnswer: CalculationAnswer? {
        selectedActionResult.flatMap { calculationAnswer(for: $0) }
    }

    private func calculationAnswer(for result: SearchResult) -> CalculationAnswer? {
        switch result.source {
        case .calculator:
            guard result.target.kind == "calc", let calculation else { return nil }
            return CalculationAnswer(answer: calculation.result,
                                     expression: "\(calculation.expression) = \(calculation.result)")
        case .conversion:
            guard let conversion = unitConversion else { return nil }
            let grouping = useNumberGroupingSeparator
            return CalculationAnswer(answer: "\(conversion.formattedValue(groupingSeparator: grouping)) \(conversion.toSymbol)",
                                     expression: conversion.display(groupingSeparator: grouping))
        case .currency:
            let grouping = useNumberGroupingSeparator
            guard case .converted(let value, _, _, _, let query) = currencyConversion,
                  query.to == result.target.identifier else { return nil }
            let amount = Self.currencyAmountText(value, groupingSeparator: grouping)
            return CalculationAnswer(answer: "\(amount) \(query.to)",
                                     expression: "\(Calculator.format(query.amount, groupingSeparator: grouping)) \(query.from) = \(amount) \(query.to)")
        case .timeZone:
            guard let conversion = timeZoneConversions.first(where: { $0.target.identifier == result.target.identifier }) else { return nil }
            let source = conversion.source, target = conversion.target
            let badge = target.badgeText.map { " \($0)" } ?? ""
            return CalculationAnswer(answer: "\(target.name) \(target.formattedTime)",
                                     expression: "\(source.name) \(source.formattedTime) = \(target.name) \(target.formattedTime)\(badge)")
        default:
            return nil
        }
    }
}

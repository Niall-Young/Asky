import Contracts
import DirectActions
import Foundation
import ToolService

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
        case .calculation, .conversion:
            update()
        case .currency:
            if !currencyConversions.isEmpty {
                let grouping = useNumberGroupingSeparator
                direct = currencyConversions.compactMap { Self.currencyRow($0, groupingSeparator: grouping) }
                publish()
            } else {
                update()
            }
        default:
            break
        }
    }

    var calculation: (expression: String, result: String)? {
        guard filter == .all, !hasScope, case .calculation(_, let value) = cachedRoute else { return nil }
        return (query, Calculator.format(value, groupingSeparator: useNumberGroupingSeparator))
    }

    var unitConversion: ConversionResult? {
        guard filter == .all, !hasScope, case .conversion(let value) = cachedRoute else { return nil }
        return value
    }

    var explicitCurrencyConversion: (query: CurrencyQuery, value: Double)? {
        guard !currencyShowsAll, currencyConversions.count == 1,
              case .converted(let value, _, _, _, let query) = currencyConversion else { return nil }
        return (query, value)
    }

    var explicitTimeZoneConversion: TimeZoneConversionResult? {
        guard timeZoneConversions.count == 1, let conversion = timeZoneConversion,
              !conversion.showsAllTimeZones else { return nil }
        return conversion
    }

    var isCardOnlyConversion: Bool {
        unitConversion != nil || explicitCurrencyConversion != nil || explicitTimeZoneConversion != nil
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

    func applyCurrencyResults(_ rows: [CurrencyResult], showsAll: Bool) {
        let converted = rows.filter {
            if case .converted = $0 { return true }
            return false
        }
        currencyShowsAll = showsAll
        currencyConversions = converted
        currencyConversion = converted.first
        let grouping = useNumberGroupingSeparator
        direct = converted.compactMap { Self.currencyRow($0, groupingSeparator: grouping) }
    }

    func searchCalculatorHistory() {
        batches = []
        isSearching = false
        remainingSearchProviders = 0
        direct = ToolService.calculatorHistory(in: app.store, query: inputText).map { record in
            SearchResult(source: .calculator,
                         target: TargetRef(kind: "calculator-history", identifier: record.id),
                         title: "\(record.expression) = \(record.result)",
                         actions: [.copy(record.result)], score: 100)
        }
        status = direct.isEmpty ? L10n.text("暂无计算记录", table: .launcher) : nil
        publish()
    }

    func handleTimeZoneRoute(_ q: TimeZoneQuery) {
        let conversions = TimeZoneConverter.conversions(q, preferredTarget: app.preferences.defaultTimeZoneIdentifier)
        timeZoneConversions = conversions
        timeZoneConversion = conversions.first
        direct = conversions.map(Self.timeZoneRow)
    }

    func handleCurrencyRoute(
        _ q: CurrencyQuery,
        previousConversion: CurrencyResult?,
        previousConversions: [CurrencyResult],
        previousShowsAll: Bool,
        previousDirect: [SearchResult]
    ) {
        status = nil
        let exchange = app.exchange
        let preferredCurrency = app.preferences.defaultCurrencyCode
        if let cached = ToolService.cachedLauncherCurrencyResults(q, preferredTarget: preferredCurrency, service: exchange) {
            applyCurrencyResults(cached.results, showsAll: q.showsAllCurrencies)
            isSearching = false
            if cached.needsRefresh {
                let expectedQuery = query
                currencyTask = Task { [weak self] in
                    let rows = await ToolService.launcherCurrencyResults(q, preferredTarget: preferredCurrency, service: exchange)
                    guard !Task.isCancelled, let self, self.query == expectedQuery else { return }
                    self.applyCurrencyResults(rows, showsAll: q.showsAllCurrencies)
                    self.publish()
                }
            }
        } else {
            isSearching = true
            // Keep the previous currency cards/rows on screen while a refresh runs so editing
            // an existing currency query never flashes empty.
            if !previousConversions.isEmpty {
                currencyShowsAll = previousShowsAll
                currencyConversions = previousConversions
                currencyConversion = previousConversion
                direct = previousDirect
            }
            currencyTask = Task { [weak self] in
                let loadingHint = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                    self?.status = L10n.text("正在获取汇率…")
                }
                defer { loadingHint.cancel() }
                let rows = await withTaskCancellationHandler {
                    await ToolService.launcherCurrencyResults(q, preferredTarget: preferredCurrency, service: exchange)
                } onCancel: {
                    loadingHint.cancel()
                }
                guard !Task.isCancelled, let self else { return }
                self.isSearching = false
                self.status = nil
                self.applyCurrencyResults(rows, showsAll: q.showsAllCurrencies)
                self.publish()
            }
        }
    }

    var selectedCalculationAnswer: CalculationAnswer? {
        guard let result = selectedActionResult else { return nil }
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
            for entry in currencyConversions {
                guard case .converted(let value, _, _, _, let query) = entry, query.to == result.target.identifier else { continue }
                let amount = Self.currencyAmountText(value, groupingSeparator: grouping)
                return CalculationAnswer(answer: "\(amount) \(query.to)",
                                         expression: "\(Calculator.format(query.amount, groupingSeparator: grouping)) \(query.from) = \(amount) \(query.to)")
            }
            return nil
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

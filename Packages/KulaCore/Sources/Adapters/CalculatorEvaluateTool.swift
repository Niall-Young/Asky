import Contracts
import DirectActions
import Foundation
import ToolService

public struct CalculatorEvaluateTool: ToolAdapter {
    let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "calculator_evaluate",
            summary: CoreLocalization.text("执行数学计算、单位换算、实时汇率换算或查询本机计算换算历史"),
            inputSchema: Args.schema([
                "expression": Args.stringProp,
                "historyQuery": Args.stringProp,
                "limit": Args.intProp,
            ], required: []),
            source: .askySettings,
            effect: .read,
            confirmation: .never,
            externallyExposable: true
        )
    }

    static let modes = ["auto", "math", "unit", "currency", "timeZone", "timestamp", "history"]

    public func definition(for origin: CallerOrigin) -> ToolDefinition {
        var def = definition
        guard case .agent = origin else { return def }
        def.summary = CoreLocalization.text("计算、换算与历史续算")
        var props = def.inputSchema["properties"]?.objectValue ?? [:]
        props["mode"] = choices(Self.modes)
        for key in ["fromZone", "toZone", "instant", "recordRef"] { props[key] = Args.stringProp }
        def.inputSchema = Args.schema(props, required: [])
        return def
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let enhanced = ["mode", "fromZone", "toZone", "instant", "recordRef"].contains { a[$0] != nil }
        if enhanced && !ToolAccess.inChat { throw invalidTarget("mode") }
        let mode = a["mode"]?.stringValue ?? "auto"
        guard Self.modes.contains(mode), !enhanced || a["mode"] == nil || a["mode"]?.stringValue != nil else { throw invalidTarget("mode") }
        if enhanced {
            let clockKeys = ["instant", "fromZone", "toZone"]
            for key in clockKeys + ["recordRef"] where a[key] != nil {
                guard let value = a[key]?.stringValue, !value.isEmpty else { throw invalidTarget(key) }
            }
            guard (mode != "history" || (a["expression"] == nil && a["recordRef"] == nil)),
                  (a["instant"] == nil || (a["expression"] == nil && a["recordRef"] == nil)),
                  ["auto", "timeZone", "timestamp"].contains(mode) || clockKeys.allSatisfy({ a[$0] == nil })
            else { throw invalidTarget("mode") }
        }
        var expression = try Args.string(a["expression"], "expression", required: false)
        if let ref = a["recordRef"]?.stringValue {
            let record = try continuationRecord(ref)
            if let suffix = expression {
                guard let op = suffix.first, "+-*/^%".contains(op),
                      let number = Double(record.result.replacingOccurrences(of: ",", with: "")), number.isFinite else {
                    throw invalidTarget("recordRef")
                }
                expression = "(" + Calculator.format(number) + ")" + suffix
            } else { expression = record.expression }
        }
        let prefs = enhanced ? config.settingsSnapshot()["general"] : nil
        let grouping = prefs?["useNumberGroupingSeparator"]?.boolValue ?? false
        let currency = prefs?["defaultCurrency"]?.stringValue ?? CurrencyPresentation.defaultCode
        let zone = prefs?["defaultTimeZone"]?.stringValue ?? TimeZonePresentation.defaultIdentifier
        if mode == "timeZone" || mode == "timestamp" ||
            (mode == "auto" && (a["instant"] != nil || a["fromZone"] != nil || a["toZone"] != nil ||
                (enhanced && UnixTimestampConversion(expression ?? "") != nil))) {
            return try convertTime(a, expression: expression, defaultZone: zone, mode: mode)
        }
        if mode == "history" { expression = nil }
        if expression == nil && !["auto", "history"].contains(mode) { throw invalidTarget("expression") }
        let historyQuery = try Args.string(a["historyQuery"], "historyQuery", required: false)
        let limit = Args.int(a["limit"], default: 20, max: 100)

        if let expression {
            if ["auto", "unit"].contains(mode), let unit = UnitConverter.convert(expression) {
                return AdapterOutput(
                    output: [
                        "kind": "unit",
                        "expression": .string(expression),
                        "result": .string("\(unit.formattedValue(groupingSeparator: grouping)) \(unit.toAbbreviation ?? unit.toSymbol)"),
                        "equation": .string(unit.display(groupingSeparator: grouping)),
                        "fromUnit": .string(unit.fromName),
                        "toUnit": .string(unit.toName),
                    ],
                    targets: [TargetRef(kind: "calculation", identifier: expression)]
                )
            }
            if ["auto", "currency"].contains(mode), let exchange = config.exchange, let currencyQuery = CurrencyQuery.parse(expression, defaultTarget: currency) {
                let results = await ToolService.launcherCurrencyResults(currencyQuery, service: exchange)
                let converted: [JSONValue] = results.compactMap { item in
                    guard case .converted(let value, let rate, let rateDate, _, let q) = item else { return nil }
                    let formatted = Calculator.format(value, fractionDigits: 2, groupingSeparator: grouping)
                    return [
                        "from": .string(q.from),
                        "to": .string(q.to),
                        "amount": .number(q.amount),
                        "result": .string("\(formatted) \(q.to)"),
                        "equation": .string("\(Calculator.format(q.amount, groupingSeparator: grouping)) \(q.from) = \(formatted) \(q.to)"),
                        "rate": .number(rate),
                        "rateDate": .string(rateDate),
                    ]
                }
                if let primary = converted.first {
                    return AdapterOutput(
                        output: [
                            "kind": "currency",
                            "expression": .string(expression),
                            "result": primary["result"] ?? .null,
                            "equation": primary["equation"] ?? .null,
                            "conversions": .array(converted),
                        ],
                        targets: [TargetRef(kind: "calculation", identifier: expression)]
                    )
                }
            }
            if ["auto", "math"].contains(mode), let numeric = Calculator.evaluate(expression) {
                let formatted = Calculator.format(numeric, groupingSeparator: grouping)
                return AdapterOutput(
                    output: [
                        "kind": "math",
                        "expression": .string(expression),
                        "result": .string(formatted),
                        "equation": .string("\(expression) = \(formatted)"),
                    ],
                    targets: [TargetRef(kind: "calculation", identifier: expression)]
                )
            }
            if enhanced, mode == "auto", TimeZoneConverter.parse(expression, defaultTarget: zone) != nil {
                return try convertTime(a, expression: expression, defaultZone: zone, mode: "timeZone")
            }
            throw ToolError(.invalidArguments, CoreLocalization.format("无法解析算式或换算表达式：%@", expression))
        }

        let records = ToolService.calculatorHistory(in: config.store, query: historyQuery ?? "", retention: enhanced ? retention : .unlimited)
        let historyRows: [JSONValue] = records.prefix(limit).map { rec in
            var obj: [String: JSONValue] = [
                "id": .string(rec.id),
                "expression": .string(rec.expression),
                "result": .string(rec.result),
            ]
            if ToolAccess.inChat, let ref = try? config.windowBridge.issue(.operation(.record("calculation", rec.id, rec.snapshot))) {
                obj["recordRef"] = .string(ref)
            }
            if let eq = rec.equation { obj["equation"] = .string(eq) }
            if let created = rec.createdAt { obj["createdAt"] = .string(Args.iso(created)) }
            return .object(obj)
        }
        return AdapterOutput(output: ["kind": "history", "records": .array(historyRows)])
    }
}

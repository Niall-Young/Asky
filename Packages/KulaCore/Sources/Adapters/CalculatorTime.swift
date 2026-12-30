import Contracts
import DirectActions
import Foundation
import ToolService

extension CalculatorHistoryRecord {
    var snapshot: String {
        operationRevision(JSONValue.array([.string(id), .string(expression), .string(result), .string(equation ?? ""),
                                           .number(createdAt?.timeIntervalSince1970 ?? 0)]).canonicalData())
    }
}

extension CalculatorEvaluateTool {
    var retention: CalculatorHistoryRetention {
        (config.desktopBridges.operations as? DesktopOperations)?.retention() ?? .unlimited
    }

    func continuationRecord(_ ref: String) throws -> CalculatorHistoryRecord {
        guard case .record("calculation", let id, let revision) = try config.windowBridge.operation(ref),
              let record = ToolService.calculatorHistory(in: config.store, retention: retention).first(where: { $0.id == id }),
              record.snapshot == revision else { throw staleTarget() }
        return record
    }

    func convertTime(_ a: JSONValue, expression: String?, defaultZone: String, mode: String) throws -> AdapterOutput {
        let input = a["instant"]?.stringValue ?? expression ?? ""
        let timestamp = mode == "timestamp" || (mode == "auto" && a["fromZone"] == nil && a["toZone"] == nil)
        guard let from = TimeZone(identifier: a["fromZone"]?.stringValue ?? defaultZone),
              let to = TimeZone(identifier: a["toZone"]?.stringValue ?? defaultZone) else { throw invalidTarget("zone") }
        let dates: [Date]
        var outputEpoch = false
        if let value = Int64(input), abs(Double(value)) <= 253_402_300_799_999 {
            dates = [Date(timeIntervalSince1970: Double(value) / (input.filter(\.isNumber).count >= 13 ? 1000 : 1))]
        } else if let date = try? Date(input, strategy: .iso8601) {
            dates = [date]
            outputEpoch = timestamp
        } else if let local = localInstants(input, from: from) {
            dates = local
            outputEpoch = timestamp
        } else if !timestamp, let query = TimeZoneConverter.parse(input, defaultTarget: defaultZone),
                  let conversion = TimeZoneConverter.conversions(query, preferredTarget: defaultZone).first {
            return AdapterOutput(output: ["kind": "timeZone", "result": .string(conversion.target.formattedTime),
                "offset": .string(conversion.target.offsetText), "fromZone": .string(conversion.source.identifier),
                "toZone": .string(conversion.target.identifier)])
        } else { throw invalidTarget("instant") }

        let formatter = Self.clock(to)
        let alternatives: [JSONValue] = dates.map { instant in
            let epoch = instant.timeIntervalSince1970
            let result = outputEpoch ? String(Int64(epoch)) : formatter.string(from: instant)
            return ["instant": .string(Args.iso(instant, timeZone: to)), "timestamp": .number(epoch),
                    "fromOffset": .string(TimeZonePresentation.offsetText(for: from, at: instant)),
                    "offset": .string(TimeZonePresentation.offsetText(for: to, at: instant)),
                    "result": .string(result), "equation": .string(input + " = " + result)]
        }
        var response: [String: JSONValue] = ["kind": .string(timestamp ? "timestamp" : "timeZone"),
            "fromZone": .string(from.identifier), "toZone": .string(to.identifier), "alternatives": .array(alternatives),
            "ambiguity": .string(dates.isEmpty ? "gap" : dates.count > 1 ? "overlap" : "none")]
        if alternatives.count == 1 { response.merge(alternatives[0].objectValue ?? [:]) { _, new in new } }
        return AdapterOutput(output: .object(response))
    }

    private static func clock(_ zone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.isLenient = false
        return formatter
    }

    // A civil clock may have zero, one or two UTC preimages. Round-trip the actual offsets
    // on both sides of the transition, including half-hour changes.
    private func localInstants(_ input: String, from zone: TimeZone) -> [Date]? {
        let text = input.replacingOccurrences(of: "T", with: " ") + (input.count == 16 ? ":00" : "")
        let utc = Self.clock(.gmt)
        guard let wall = utc.date(from: text), utc.string(from: wall) == text else { return nil }
        let local = Self.clock(zone)
        let offsets = Set([-86400.0, 0, 86400].map { zone.secondsFromGMT(for: wall.addingTimeInterval($0)) })
        return offsets.map { wall.addingTimeInterval(-Double($0)) }.filter { local.string(from: $0) == text }.sorted()
    }
}

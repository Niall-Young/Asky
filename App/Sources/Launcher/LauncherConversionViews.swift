import DirectActions
import SwiftUI
import Theme

/// The pair occupies one selectable result. Keep the two values equidistant from the divider.
struct AnswerPairView: View {
    static let valueFont = DSLauncherType.answerFont
    let model: LauncherModel
    let selected: Bool
    var hovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let grouping = model.useNumberGroupingSeparator
        Group {
            if let timestamp = model.timestampConversion {
                let unix = L10n.text("Unix 时间戳", table: .launcher)
                let local = L10n.text("本地时间", table: .launcher)
                pair(source: timestamp.input, sourceLabel: timestamp.fromDate ? local : unix,
                     target: timestamp.output, targetLabel: timestamp.fromDate ? unix : local)
            } else if let calculation = model.calculation {
                pair(source: calculation.expression, sourceLabel: L10n.text("算式", table: .launcher),
                     target: calculation.result, targetLabel: L10n.text("结果", table: .launcher),
                     isCalculation: true)
            } else if let unit = model.unitConversion {
                let input = Calculator.format(unit.input, groupingSeparator: grouping)
                let output = unit.formattedValue(groupingSeparator: grouping)
                pair(source: "\(input) \(unit.fromAbbreviation ?? unit.fromSymbol)", sourceLabel: unit.fromName,
                     target: "\(output) \(unit.toAbbreviation ?? unit.toSymbol)", targetLabel: unit.toName)
            } else if case .converted(let value, _, let date, _, let query) = model.currencyConversion {
                let input = Calculator.format(query.amount, groupingSeparator: grouping)
                let output = LauncherModel.currencyAmountText(value, groupingSeparator: grouping)
                let name = CurrencyPresentation.name(for: query.from)
                let source = name.count <= 3 && name.first?.isASCII == false ? "\(input)\(name)" : "\(input) \(query.from)"
                pair(source: source, sourceLabel: name,
                     target: currencyValue(output, code: query.to), targetLabel: CurrencyPresentation.name(for: query.to),
                     detail: date)
            } else if let zone = model.timeZoneConversion {
                pair(source: zone.source.formattedTime, sourceLabel: zoneLabel(zone.source),
                     target: zone.target.formattedTime, targetLabel: zoneLabel(zone.target),
                     detail: zone.target.badgeText)
            }
        }
    }

    private func currencyValue(_ amount: String, code: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = code
        guard let symbol = formatter.currencySymbol, symbol != code else { return "\(amount) \(code)" }
        return amount.hasPrefix("-") ? "-\(symbol)\(amount.dropFirst())" : symbol + amount
    }

    private func zoneLabel(_ zone: TimeZoneEndpoint) -> String {
        zone.name == zone.offsetText ? zone.name : "\(zone.name)  \(zone.offsetText)"
    }

    private func pair(source: String, sourceLabel: String, target: String, targetLabel: String,
                      detail: String? = nil, isCalculation: Bool = false) -> some View {
        DSLauncherAnswerPair(source: source, sourceLabel: sourceLabel, target: target, targetLabel: targetLabel,
                             detail: detail, expression: isCalculation ? Self.formattedExpression(source, in: colorScheme) : nil,
                             compact: isCalculation || model.timestampConversion != nil, selected: selected, hovered: hovered)
    }

    /// Only the preview uses mathematical glyphs. Editing, history and copying keep the input.
    static func formattedExpression(_ expression: String, in scheme: ColorScheme) -> AttributedString {
        let display = expression.folding(options: .widthInsensitive, locale: nil)
            .replacingOccurrences(of: "*", with: "×")
            .replacingOccurrences(of: "/", with: "÷")
            .replacingOccurrences(of: "-", with: "−")
            .replacingOccurrences(of: "–", with: "−")
            .replacingOccurrences(of: "—", with: "−")
        var text = AttributedString(display)
        let subtle = ThemeColor.kTextSubtlest.color(for: scheme)
        for range in display.ranges(of: #/[^0-9.,eE\s]+/#) {
            if let indices = Range(range, in: text) {
                text[indices].foregroundColor = subtle
            }
        }
        return text
    }
}

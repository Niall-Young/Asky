import DirectActions
import SwiftUI
import Theme

/// The input field owns editing and Return still copies the computed result.
struct CalculationView: View {
    let expression: String
    let result: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(expression)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .lineLimit(2)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(expression)
            Text(result)
                .font(.system(size: 28, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(ThemeColor.kText)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .help(result)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemeColor.kBackgroundNeutral,
                    in: RoundedRectangle(cornerRadius: LauncherLayout.cardCornerRadius))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(expression) = \(result)")
        .padding(.horizontal, LauncherLayout.inputLeadingPadding)
        .padding(.top, 16)
        .padding(.bottom, 20)
    }
}

/// The pair occupies one selectable result. Keep the two values equidistant from the divider.
struct ConversionPairView: View {
    let model: LauncherModel
    let selected: Bool

    var body: some View {
        let grouping = model.useNumberGroupingSeparator
        let shape = RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius)
        Group {
            if let unit = model.unitConversion {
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
        .frame(height: 124)
        .background {
            shape.fill(ThemeColor.kBackgroundNeutralHover).opacity(selected ? 1 : 0.5)
        }
        .contentShape(shape)
        .padding(.bottom, 6)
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
                      detail: String? = nil) -> some View {
        HStack(spacing: 0) {
            column(value: source, label: sourceLabel)
            VStack(spacing: 6) {
                Rectangle().fill(ThemeColor.kBorder).frame(width: 1)
                Image(mingCute: "arrow.up", size: 16)
                    .rotationEffect(.degrees(90))
                    .foregroundStyle(ThemeColor.kText)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Rectangle().fill(ThemeColor.kBorder).frame(width: 1)
            }
            .frame(width: 120)
            column(value: target, label: targetLabel)
        }
    }

    private func column(value: String, label: String) -> some View {
        VStack(spacing: 0) {
            Text(value)
                .font(.system(size: 25, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .help(value)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(ThemeColor.kBorder, in: RoundedRectangle(cornerRadius: 6))
        }
        .foregroundStyle(ThemeColor.kText)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .frame(minWidth: 0, maxWidth: .infinity)
    }
}

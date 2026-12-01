import Foundation
import Contracts

public struct ConversionResult: Sendable, Equatable {
    public var input: Double
    public var fromSymbol: String
    public var fromName: String
    public var fromAbbreviation: String?
    public var value: Double
    public var toSymbol: String
    public var toName: String
    public var toAbbreviation: String?

    public init(
        input: Double,
        fromSymbol: String,
        fromName: String? = nil,
        fromAbbreviation: String? = nil,
        value: Double,
        toSymbol: String,
        toName: String? = nil,
        toAbbreviation: String? = nil
    ) {
        self.input = input
        self.fromSymbol = fromSymbol
        self.fromName = fromName ?? fromSymbol
        self.fromAbbreviation = fromAbbreviation
        self.value = value
        self.toSymbol = toSymbol
        self.toName = toName ?? toSymbol
        self.toAbbreviation = toAbbreviation
    }

    public func formattedValue(groupingSeparator: Bool) -> String {
        if value != 0, abs(value) < 1e-6 || abs(value) >= 1e15 { return String(format: "%.8g", value) }
        return Calculator.format((value * 1e6).rounded() / 1e6, groupingSeparator: groupingSeparator)
    }

    public func display(groupingSeparator: Bool) -> String {
        "\(Calculator.format(input, groupingSeparator: groupingSeparator)) \(fromSymbol) = \(formattedValue(groupingSeparator: groupingSeparator)) \(toSymbol)"
    }

    public var formattedValue: String { formattedValue(groupingSeparator: false) }
    public var display: String { display(groupingSeparator: false) }
}

/// Length, mass, temperature and volume conversion, e.g. "10 km mi", "5 kg to lb", "100 °F in C".
public enum UnitConverter {
    private struct UnitEntry {
        let dimension: Dimension
        let nameKey: String
        let abbreviation: String?
    }

    private static let units: [String: UnitEntry] = {
        var m: [String: UnitEntry] = [:]
        func add(_ unit: Dimension, nameKey: String, abbreviation: String?, _ names: String...) {
            let entry = UnitEntry(dimension: unit, nameKey: nameKey, abbreviation: abbreviation)
            names.forEach { m[$0] = entry }
        }
        // Length
        add(UnitLength.millimeters, nameKey: "毫米", abbreviation: "mm", "mm", "毫米")
        add(UnitLength.centimeters, nameKey: "厘米", abbreviation: "cm", "cm", "厘米")
        add(UnitLength.meters, nameKey: "米", abbreviation: "m", "m", "米", "meter", "meters")
        add(UnitLength.kilometers, nameKey: "千米", abbreviation: "km", "km", "公里", "千米")
        add(UnitLength.inches, nameKey: "英寸", abbreviation: "in", "in", "inch", "inches", "英寸")
        add(UnitLength.feet, nameKey: "英尺", abbreviation: "ft", "ft", "foot", "feet", "英尺")
        add(UnitLength.yards, nameKey: "码", abbreviation: "yd", "yd", "yard", "yards", "码")
        add(UnitLength.miles, nameKey: "英里", abbreviation: "mi", "mi", "mile", "miles", "英里")
        // Mass
        add(UnitMass.milligrams, nameKey: "毫克", abbreviation: "mg", "mg", "毫克")
        add(UnitMass.grams, nameKey: "克", abbreviation: "g", "g", "克")
        add(UnitMass.kilograms, nameKey: "千克", abbreviation: "kg", "kg", "公斤", "千克")
        add(UnitMass.ounces, nameKey: "盎司", abbreviation: "oz", "oz", "盎司")
        add(UnitMass.pounds, nameKey: "磅", abbreviation: "lb", "lb", "lbs", "磅")
        add(UnitMass.metricTons, nameKey: "吨", abbreviation: "t", "t", "吨")
        add(UnitMass(symbol: "斤", converter: UnitConverterLinear(coefficient: 0.5)), nameKey: "斤", abbreviation: nil, "斤")
        add(UnitMass(symbol: "两", converter: UnitConverterLinear(coefficient: 0.05)), nameKey: "两", abbreviation: nil, "两")
        // Temperature
        add(UnitTemperature.celsius, nameKey: "摄氏度", abbreviation: "°C", "c", "°c", "℃", "摄氏度")
        add(UnitTemperature.fahrenheit, nameKey: "华氏度", abbreviation: "°F", "f", "°f", "℉", "华氏度")
        add(UnitTemperature.kelvin, nameKey: "开尔文", abbreviation: "K", "k", "kelvin")
        // Volume
        add(UnitVolume.milliliters, nameKey: "毫升", abbreviation: "mL", "ml", "毫升")
        add(UnitVolume.liters, nameKey: "升", abbreviation: "L", "l", "升")
        add(UnitVolume.gallons, nameKey: "加仑", abbreviation: "gal", "gal", "gallon", "gallons")
        add(UnitVolume.fluidOunces, nameKey: "液盎司", abbreviation: "fl oz", "floz", "fl oz")
        add(UnitVolume.cups, nameKey: "杯", abbreviation: "cup", "cup", "cups")
        return m
    }()

    public static func convert(_ input: String) -> ConversionResult? {
        guard let (amount, from, to) = QuantityParser.parse(input) else { return nil }
        guard let fe = units[from.lowercased()], let te = units[to.lowercased()] else { return nil }
        let fu = fe.dimension
        let tu = te.dimension
        guard type(of: fu) == type(of: tu) || (fu is UnitMass && tu is UnitMass) else { return nil }
        let value = Measurement(value: amount, unit: fu).converted(to: tu).value
        guard value.isFinite else { return nil }
        return ConversionResult(
            input: amount,
            fromSymbol: from,
            fromName: CoreLocalization.text(fe.nameKey),
            fromAbbreviation: fe.abbreviation,
            value: value,
            toSymbol: to,
            toName: CoreLocalization.text(te.nameKey),
            toAbbreviation: te.abbreviation
        )
    }
}

/// Parses "<number> <unitA> [to|in|=|→|转|换成] <unitB>".
enum QuantityParser {
    static func parse(_ input: String) -> (Double, String, String)? {
        var s = input.trimmingCharacters(in: .whitespaces)
        for sep in ["=", "→", "->", " 转 ", "转", "换成"] {
            s = s.replacingOccurrences(of: sep, with: " ")
        }
        s = s.replacingOccurrences(of: "fl oz", with: "floz")
        // Split number prefix from the rest ("10km mi" → "10", "km mi").
        var idx = s.startIndex
        // Restrict digits to those accepted by Double; Chinese mass unit “两” is also isNumber.
        while idx < s.endIndex, (s[idx].isASCII && s[idx].isNumber) || s[idx] == "." || s[idx] == "," || (idx == s.startIndex && s[idx] == "-") {
            idx = s.index(after: idx)
        }
        let numStr = s[s.startIndex..<idx].replacingOccurrences(of: ",", with: "")
        guard !numStr.isEmpty, let amount = Double(numStr), amount.isFinite else { return nil }
        let rest = s[idx...].split(whereSeparator: \.isWhitespace).map(String.init)
        if rest.count == 3, ["to", "in"].contains(rest[1].lowercased()) { return (amount, rest[0], rest[2]) }
        guard rest.count == 2 else { return nil }
        return (amount, rest[0], rest[1])
    }
}

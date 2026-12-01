import Foundation

/// Currency order and regional flags shared by the launcher and its tests.
public enum CurrencyPresentation {
    public static let defaultCode = "CNY"

    private static let regionOverrides: [String: String] = [
        "EUR": "EU",
        "TWD": "CN",
        "ANG": "CW",
        "XCG": "CW",
        "XAF": "CM",
        "XOF": "SN",
        "XCD": "AG",
        "XPF": "PF",
    ]

    private static let preferredOrder = [
        "CNY", "USD", "EUR", "JPY", "GBP", "HKD", "TWD", "KRW", "SGD", "AUD", "CAD", "CHF", "NZD",
        "THB", "MYR", "VND", "IDR", "INR", "AED", "SAR", "ZAR", "RUB", "BRL", "MXN",
    ]

    public static var allCodes: [String] {
        preferredOrder + CurrencyQuery.known.subtracting(preferredOrder).sorted()
    }

    public static func normalizedCode(_ code: String) -> String {
        let upper = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return CurrencyQuery.known.contains(upper) ? upper : defaultCode
    }

    public static func targetCodes(from: String, preferredTarget: String = defaultCode) -> [String] {
        let primary = normalizedCode(preferredTarget)
        var ordered: [String] = []
        for code in [primary] + preferredOrder + CurrencyQuery.known.subtracting(preferredOrder).sorted() {
            if code != from, !ordered.contains(code) {
                ordered.append(code)
            }
        }
        return ordered
    }

    public static func flag(for code: String) -> String? {
        let upper = code.uppercased()
        guard CurrencyQuery.known.contains(upper) else { return nil }
        if upper == "XDR" { return "🌐" }
        let region: String
        if let override = regionOverrides[upper] {
            region = override
        } else {
            region = String(upper.prefix(2))
        }
        guard region.count == 2, region.unicodeScalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }) else {
            return nil
        }
        return String(String.UnicodeScalarView(region.unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }))
    }

    public static func name(for code: String) -> String {
        Locale.current.localizedString(forCurrencyCode: code) ?? code
    }
}

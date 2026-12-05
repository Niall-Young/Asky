import Foundation
import os
import Contracts

/// EUR-based daily reference exchange rates (Open ExchangeRate-API primary with ECB XML fallback).
public struct ExchangeRates: Sendable, Codable, Equatable {
    public var date: String // yyyy-MM-dd
    public var perEUR: [String: Double]
    public var fetchedAt: Date

    public init(date: String, perEUR: [String: Double], fetchedAt: Date) {
        self.date = date
        var r = perEUR
        r["EUR"] = 1
        self.perEUR = r
        self.fetchedAt = fetchedAt
    }

    public func supports(_ code: String) -> Bool {
        let upper = code.uppercased()
        return upper == "EUR" || perEUR[upper] != nil
    }

    /// Open ExchangeRate-API covers 160+ ISO 4217 currencies; legacy ECB XML only carries ~30.
    var hasFullCurrencyCoverage: Bool {
        perEUR.count >= 100
    }

    public func convert(_ amount: Double, from: String, to: String) -> (value: Double, rate: Double)? {
        func rate(_ c: String) -> Double? { c.uppercased() == "EUR" ? 1 : perEUR[c.uppercased()] }
        guard let f = rate(from), let t = rate(to), f > 0 else { return nil }
        let rate = t / f
        return (amount * rate, rate)
    }

    /// Parses either Open ExchangeRate-API JSON or ECB daily XML.
    public static func parse(_ data: Data, fetchedAt: Date = Date()) -> ExchangeRates? {
        parseOpenER(data, fetchedAt: fetchedAt) ?? parseECB(data, fetchedAt: fetchedAt)
    }

    /// Parses https://open.er-api.com/v6/latest/EUR (160+ ISO 4217 fiat currencies).
    public static func parseOpenER(_ data: Data, fetchedAt: Date = Date()) -> ExchangeRates? {
        struct Payload: Decodable {
            let result: String
            let base_code: String
            let time_last_update_unix: TimeInterval?
            let rates: [String: Double]
        }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.result == "success",
              payload.base_code.uppercased() == "EUR",
              !payload.rates.isEmpty else { return nil }

        var cleaned: [String: Double] = [:]
        cleaned.reserveCapacity(payload.rates.count)
        for (code, rate) in payload.rates where rate > 0 && rate.isFinite {
            cleaned[code.uppercased()] = rate
        }
        guard !cleaned.isEmpty else { return nil }

        let updateDate = payload.time_last_update_unix.map { Date(timeIntervalSince1970: $0) } ?? fetchedAt
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let comps = cal.dateComponents([.year, .month, .day], from: updateDate)
        let dateStr = String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
        return ExchangeRates(date: dateStr, perEUR: cleaned, fetchedAt: fetchedAt)
    }

    /// Parses https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml
    public static func parseECB(_ data: Data, fetchedAt: Date = Date()) -> ExchangeRates? {
        let delegate = ECBParser()
        let p = XMLParser(data: data)
        p.delegate = delegate
        guard p.parse(), let date = delegate.date, !delegate.rates.isEmpty else { return nil }
        return ExchangeRates(date: date, perEUR: delegate.rates, fetchedAt: fetchedAt)
    }

    private final class ECBParser: NSObject, XMLParserDelegate {
        var date: String?
        var rates: [String: Double] = [:]
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes: [String: String] = [:]) {
            guard elementName == "Cube" else { return }
            if let t = attributes["time"] { date = t }
            if let c = attributes["currency"], let r = attributes["rate"], let v = Double(r) { rates[c] = v }
        }
    }
}

public struct CurrencyQuery: Sendable, Equatable {
    public var amount: Double
    public var from: String
    public var to: String
    public var showsAllCurrencies: Bool = false

    public init(amount: Double, from: String, to: String, showsAllCurrencies: Bool = false) {
        self.amount = amount
        self.from = from
        self.to = to
        self.showsAllCurrencies = showsAllCurrencies
    }

    /// Prefix symbols ordered longest-first so "HK$" / "NT$" match before "$".
    private static let prefixSymbols: [(symbol: String, code: String)] = [
        ("US$", "USD"), ("HK$", "HKD"), ("NT$", "TWD"), ("CA$", "CAD"),
        ("AU$", "AUD"), ("NZ$", "NZD"), ("S$", "SGD"),
        ("$", "USD"), ("€", "EUR"), ("£", "GBP"), ("¥", "CNY"), ("￥", "CNY"),
        ("₩", "KRW"), ("₹", "INR"), ("₽", "RUB"), ("฿", "THB"), ("₫", "VND"),
        ("₪", "ILS"), ("₴", "UAH"), ("₺", "TRY"), ("₱", "PHP"),
    ]

    static let aliases: [String: String] = [
        "人民币": "CNY", "rmb": "CNY", "renminbi": "CNY", "yuan": "CNY", "元": "CNY", "¥": "CNY", "￥": "CNY",
        "美元": "USD", "美金": "USD", "dollar": "USD", "dollars": "USD", "$": "USD", "us$": "USD",
        "欧元": "EUR", "euro": "EUR", "euros": "EUR", "€": "EUR",
        "英镑": "GBP", "pound": "GBP", "pounds": "GBP", "£": "GBP",
        "日元": "JPY", "日币": "JPY", "yen": "JPY",
        "港币": "HKD", "港元": "HKD", "hk$": "HKD",
        "台币": "TWD", "新台币": "TWD", "ntd": "TWD", "nt$": "TWD",
        "澳门元": "MOP", "澳门币": "MOP",
        "韩元": "KRW", "won": "KRW", "₩": "KRW",
        "澳元": "AUD", "澳币": "AUD", "au$": "AUD",
        "加元": "CAD", "加币": "CAD", "ca$": "CAD",
        "新加坡元": "SGD", "新币": "SGD", "s$": "SGD",
        "瑞士法郎": "CHF", "瑞郎": "CHF", "franc": "CHF", "francs": "CHF",
        "新西兰元": "NZD", "纽元": "NZD", "纽币": "NZD", "nz$": "NZD",
        "泰铢": "THB", "฿": "THB",
        "印度卢比": "INR", "卢比": "INR", "rupee": "INR", "rupees": "INR", "₹": "INR",
        "马来西亚林吉特": "MYR", "林吉特": "MYR", "马币": "MYR",
        "印尼盾": "IDR", "印度尼西亚盾": "IDR",
        "越南盾": "VND", "₫": "VND",
        "菲律宾比索": "PHP", "₱": "PHP",
        "卢布": "RUB", "俄罗斯卢布": "RUB", "ruble": "RUB", "rubles": "RUB", "₽": "RUB",
        "阿联酋迪拉姆": "AED", "迪拉姆": "AED", "dirham": "AED", "dirhams": "AED",
        "沙特里亚尔": "SAR", "里亚尔": "SAR", "riyal": "SAR", "riyals": "SAR",
        "南非兰特": "ZAR", "兰特": "ZAR", "rand": "ZAR",
        "巴西雷亚尔": "BRL", "雷亚尔": "BRL",
        "墨西哥比索": "MXN", "比索": "MXN", "peso": "MXN", "pesos": "MXN",
        "土耳其里拉": "TRY", "里拉": "TRY", "₺": "TRY",
        "以色列新谢克尔": "ILS", "谢克尔": "ILS", "₪": "ILS",
        "波兰兹罗提": "PLN", "兹罗提": "PLN",
        "乌克兰格里夫纳": "UAH", "格里夫纳": "UAH", "₴": "UAH",
    ]

    /// All 166 ISO 4217 fiat currencies supported by Open ExchangeRate-API (superset of ECB's 30).
    static let known: Set<String> = [
        "AED", "AFN", "ALL", "AMD", "ANG", "AOA", "ARS", "AUD", "AWG", "AZN", "BAM", "BBD", "BDT", "BGN", "BHD",
        "BIF", "BMD", "BND", "BOB", "BRL", "BSD", "BTN", "BWP", "BYN", "BZD", "CAD", "CDF", "CHF", "CLF", "CLP",
        "CNH", "CNY", "COP", "CRC", "CUP", "CVE", "CZK", "DJF", "DKK", "DOP", "DZD", "EGP", "ERN", "ETB", "EUR",
        "FJD", "FKP", "FOK", "GBP", "GEL", "GGP", "GHS", "GIP", "GMD", "GNF", "GTQ", "GYD", "HKD", "HNL", "HRK",
        "HTG", "HUF", "IDR", "ILS", "IMP", "INR", "IQD", "IRR", "ISK", "JEP", "JMD", "JOD", "JPY", "KES", "KGS",
        "KHR", "KID", "KMF", "KRW", "KWD", "KYD", "KZT", "LAK", "LBP", "LKR", "LRD", "LSL", "LYD", "MAD", "MDL",
        "MGA", "MKD", "MMK", "MNT", "MOP", "MRU", "MUR", "MVR", "MWK", "MXN", "MYR", "MZN", "NAD", "NGN", "NIO",
        "NOK", "NPR", "NZD", "OMR", "PAB", "PEN", "PGK", "PHP", "PKR", "PLN", "PYG", "QAR", "RON", "RSD", "RUB",
        "RWF", "SAR", "SBD", "SCR", "SDG", "SEK", "SGD", "SHP", "SLE", "SLL", "SOS", "SRD", "SSP", "STN", "SYP",
        "SZL", "THB", "TJS", "TMT", "TND", "TOP", "TRY", "TTD", "TVD", "TWD", "TZS", "UAH", "UGX", "USD", "UYU",
        "UZS", "VES", "VND", "VUV", "WST", "XAF", "XCD", "XCG", "XDR", "XOF", "XPF", "YER", "ZAR", "ZMW", "ZWG",
        "ZWL",
    ]

    /// Foundation localized currency names across all 166 codes in supported languages.
    private static let localizedAliases: [String: String] = {
        var map: [String: String] = [:]
        let locales = [
            Locale(identifier: "zh_Hans"),
            Locale(identifier: "zh_Hant"),
            Locale(identifier: "en_US_POSIX"),
            Locale(identifier: "ja"),
            Locale(identifier: "ko"),
            Locale(identifier: "es"),
            Locale(identifier: "fr"),
            Locale(identifier: "pt"),
        ]
        for code in known.sorted() {
            for locale in locales {
                guard let name = locale.localizedString(forCurrencyCode: code), !name.isEmpty else { continue }
                let lower = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                if map[lower] == nil { map[lower] = code }
                let compact = lower.replacingOccurrences(of: " ", with: "")
                if compact != lower, map[compact] == nil { map[compact] = code }
            }
        }
        return map
    }()

    /// Prewarms localized currency aliases off the main thread so the first currency parse is instant.
    public static func prewarm() {
        _ = localizedAliases
    }

    static func code(_ token: String) -> String? {
        let lower = token.lowercased()
        if let a = aliases[lower] ?? aliases[token] { return a }
        let u = token.uppercased()
        if known.contains(u) { return u }
        return localizedAliases[lower]
    }

    /// Rewrites prefix-symbol currency expressions ("$100", "€20 to cny", "HK$500 转 人民币")
    /// into amount-first form ("100 USD", "20 EUR to cny", "500 HKD 转 人民币").
    private static func normalizePrefixSymbol(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = trimmed.uppercased()
        for (symbol, code) in prefixSymbols {
            let matches: Bool
            if symbol.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "$") }) {
                matches = upper.hasPrefix(symbol)
            } else {
                matches = trimmed.hasPrefix(symbol)
            }
            guard matches else { continue }
            let rest = String(trimmed.dropFirst(symbol.count)).trimmingCharacters(in: .whitespaces)
            guard !rest.isEmpty else { continue }
            var idx = rest.startIndex
            while idx < rest.endIndex,
                  (rest[idx].isASCII && rest[idx].isNumber) || rest[idx] == "." || rest[idx] == "," || (idx == rest.startIndex && (rest[idx] == "-" || rest[idx] == "+")) {
                idx = rest.index(after: idx)
            }
            let numStr = String(rest[..<idx])
            guard !numStr.isEmpty, Double(numStr.replacingOccurrences(of: ",", with: "")) != nil else { continue }
            let tail = String(rest[idx...]).trimmingCharacters(in: .whitespaces)
            return tail.isEmpty ? "\(numStr) \(code)" : "\(numStr) \(code) \(tail)"
        }
        return trimmed
    }

    private static let singleCurrencyRegex = try! NSRegularExpression(
        pattern: #"^([+-]?(?:[0-9]+(?:,[0-9]{3})*)(?:\.[0-9]+)?|[+-]?\.[0-9]+)\s*([^\s0-9]+)$"#
    )

    /// "100 USD CNY", "100 usd to cny", "100美元 人民币", "$100", "€20 to cny", "100南非兰特".
    public static func parse(_ input: String, defaultTarget: String = CurrencyPresentation.defaultCode) -> CurrencyQuery? {
        let text = normalizePrefixSymbol(input)
        if let (amount, a, b) = QuantityParser.parse(text), amount.isFinite,
           let f = code(a), let t = code(b), f != t {
            return CurrencyQuery(amount: amount, from: f, to: t)
        }
        // Full-string match keeps partial pairs and ordinary searches out of currency mode.
        guard let match = singleCurrencyRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let numberRange = Range(match.range(at: 1), in: text),
              let currencyRange = Range(match.range(at: 2), in: text),
              let amount = Double(text[numberRange].replacingOccurrences(of: ",", with: "")), amount.isFinite,
              let from = code(String(text[currencyRange])) else { return nil }
        let target = CurrencyPresentation.targetCodes(from: from, preferredTarget: defaultTarget).first ?? (from == "CNY" ? "USD" : "CNY")
        return CurrencyQuery(amount: amount, from: from, to: target, showsAllCurrencies: true)
    }
}

public enum CurrencyResult: Sendable, Equatable {
    case converted(value: Double, rate: Double, rateDate: String, fromCache: Bool, query: CurrencyQuery)
    case unavailable(reason: String)
}

/// Fetches daily fiat rates (Open ExchangeRate-API primary, ECB XML fallback) with an on-disk cache.
/// Network failure falls back to the dated cache; with no cache it reports unavailable rather than inventing a rate.
public actor ExchangeRateService {
    public static let openERURL = URL(string: "https://open.er-api.com/v6/latest/EUR")!
    public static let ecbURL = URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!
    private let cacheURL: URL
    private let fetcher: @Sendable (URL) async throws -> Data
    private var cached: ExchangeRates?
    private let memoryCache = OSAllocatedUnfairLock<ExchangeRates?>(initialState: nil)
    private var refreshTask: Task<ExchangeRates?, Never>?
    private let maxAge: TimeInterval

    public init(cacheURL: URL, maxAge: TimeInterval = 6 * 3600,
                fetcher: @escaping @Sendable (URL) async throws -> Data = { url in
                    var req = URLRequest(url: url)
                    req.timeoutInterval = 5
                    let (data, _) = try await URLSession.shared.data(for: req)
                    return data
                }) {
        self.cacheURL = cacheURL
        self.fetcher = fetcher
        self.maxAge = maxAge
    }

    public func cachedRates() -> ExchangeRates? {
        if let cached { return cached }
        if let d = try? Data(contentsOf: cacheURL), let r = try? JSONDecoder().decode(ExchangeRates.self, from: d) {
            cached = r
            memoryCache.withLock { $0 = r }
        }
        return cached
    }

    /// Pure in-memory conversion when rates are already loaded; never touches disk or hops to the actor.
    /// Returns `nil` if the cache is cold or lacks a required currency code.
    public nonisolated func cachedConversions(_ q: CurrencyQuery, preferredTarget: String? = nil) -> (results: [CurrencyResult], needsRefresh: Bool)? {
        guard let snapshot = memoryCache.withLock({ $0 }) else { return nil }
        let targets = q.showsAllCurrencies
            ? CurrencyPresentation.targetCodes(from: q.from, preferredTarget: preferredTarget ?? q.to)
            : [q.to]
        let required = [q.from, targets.first].compactMap { $0 }
        if required.contains(where: { !snapshot.supports($0) }) { return nil }
        let results: [CurrencyResult] = targets.compactMap { target in
            guard let (value, rate) = snapshot.convert(q.amount, from: q.from, to: target),
                  value.isFinite, rate.isFinite else { return nil }
            let query = CurrencyQuery(amount: q.amount, from: q.from, to: target)
            return .converted(value: value, rate: rate, rateDate: snapshot.date, fromCache: true, query: query)
        }
        guard !results.isEmpty else { return nil }
        let needsRefresh = !snapshot.hasFullCurrencyCoverage || Date().timeIntervalSince(snapshot.fetchedAt) >= maxAge
        return (results, needsRefresh)
    }

    /// Preload once at launch without holding up app startup.
    /// Legacy ECB-only caches (<100 currencies) are upgraded eagerly so non-ECB currencies like TWD work immediately.
    public func prefetch() async {
        if let existing = cachedRates(),
           existing.hasFullCurrencyCoverage,
           Date().timeIntervalSince(existing.fetchedAt) < maxAge {
            return
        }
        _ = await refresh().value
    }

    /// All callers share the same refresh, including typing while launch prefetch is in flight.
    private func refresh() -> Task<ExchangeRates?, Never> {
        if let refreshTask { return refreshTask }
        let fetcher = fetcher
        let task = Task { () -> ExchangeRates? in
            var fresh: ExchangeRates?
            if let data = try? await fetcher(Self.openERURL) {
                fresh = ExchangeRates.parse(data)
            }
            if fresh == nil, let data = try? await fetcher(Self.ecbURL) {
                fresh = ExchangeRates.parse(data)
            }
            if var fresh {
                // Never downgrade a full 160+ currency cache to a 30-currency ECB fallback.
                if let previous = cached, previous.perEUR.count > fresh.perEUR.count {
                    var merged = previous.perEUR
                    for (code, rate) in fresh.perEUR {
                        merged[code] = rate
                    }
                    fresh = ExchangeRates(date: fresh.date, perEUR: merged, fetchedAt: fresh.fetchedAt)
                }
                let updated = fresh
                cached = updated
                memoryCache.withLock { $0 = updated }
                try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? JSONEncoder().encode(fresh).write(to: cacheURL, options: .atomic)
            }
            refreshTask = nil
            return fresh
        }
        refreshTask = task
        return task
    }

    public func rates(allowNetwork: Bool = true) async -> (ExchangeRates, fromCache: Bool)? {
        await rates(requiring: [], allowNetwork: allowNetwork)
    }

    private func rates(requiring requiredCodes: [String], allowNetwork: Bool) async -> (ExchangeRates, fromCache: Bool)? {
        if let existing = cachedRates() {
            let missingRequired = requiredCodes.contains { !existing.supports($0) }
            if allowNetwork, missingRequired {
                if let fresh = await refresh().value {
                    return (fresh, false)
                }
            } else if allowNetwork, (!existing.hasFullCurrencyCoverage || Date().timeIntervalSince(existing.fetchedAt) >= maxAge) {
                _ = refresh()
            }
            return (existing, true)
        }
        guard allowNetwork, let fresh = await refresh().value else { return nil }
        return (fresh, false)
    }

    public func conversions(_ q: CurrencyQuery, preferredTarget: String? = nil, allowNetwork: Bool = true) async -> [CurrencyResult] {
        let targets = q.showsAllCurrencies
            ? CurrencyPresentation.targetCodes(from: q.from, preferredTarget: preferredTarget ?? q.to)
            : [q.to]
        let required = [q.from, targets.first].compactMap { $0 }
        guard let (snapshot, fromCache) = await rates(requiring: required, allowNetwork: allowNetwork) else {
            return [.unavailable(reason: CoreLocalization.text("无可用汇率缓存，且无法连接汇率服务"))]
        }
        let results: [CurrencyResult] = targets.compactMap { target in
            guard let (value, rate) = snapshot.convert(q.amount, from: q.from, to: target),
                  value.isFinite, rate.isFinite else { return nil }
            let query = CurrencyQuery(amount: q.amount, from: q.from, to: target)
            return .converted(value: value, rate: rate, rateDate: snapshot.date, fromCache: fromCache, query: query)
        }
        return results.isEmpty ? [.unavailable(reason: CoreLocalization.text("参考汇率不含该币种"))] : results
    }

    public func convert(_ q: CurrencyQuery, allowNetwork: Bool = true) async -> CurrencyResult {
        guard let (rates, fromCache) = await rates(requiring: [q.from, q.to], allowNetwork: allowNetwork) else {
            return .unavailable(reason: CoreLocalization.text("无可用汇率缓存，且无法连接汇率服务"))
        }
        guard let (v, r) = rates.convert(q.amount, from: q.from, to: q.to) else {
            return .unavailable(reason: CoreLocalization.format("参考汇率不含 %@ 或 %@", String(describing: q.from), String(describing: q.to)))
        }
        return .converted(value: v, rate: r, rateDate: rates.date, fromCache: fromCache, query: q)
    }
}

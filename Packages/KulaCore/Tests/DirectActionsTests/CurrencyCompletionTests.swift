import Foundation
import Testing
@testable import DirectActions

@Suite struct CurrencyCompletionTests {
    @Test(arguments: ["1美元", "1 美金", "1 usd", "1USD"])
    func singleCurrency(_ text: String) throws {
        let query = try #require(CurrencyQuery.parse(text))
        #expect(query.amount == 1 && query.from == "USD" && query.showsAllCurrencies)
        #expect(CurrencyPresentation.targetCodes(from: query.from).first == "CNY")
    }

    @Test func explicitPairAndYuan() throws {
        let pair = try #require(CurrencyQuery.parse("100美元换成人民币"))
        #expect(pair.to == "CNY" && !pair.showsAllCurrencies)
        let yuan = try #require(CurrencyQuery.parse("100人民币"))
        #expect(yuan.from == "CNY" && yuan.showsAllCurrencies)
        #expect(!CurrencyPresentation.targetCodes(from: "CNY").contains("CNY"))
        #expect(CurrencyPresentation.flag(for: "CNY") == "🇨🇳")
        #expect(CurrencyPresentation.flag(for: "TWD") == "🇨🇳")
        #expect(CurrencyQuery.known.allSatisfy { CurrencyPresentation.flag(for: $0) != nil })
    }

    @Test(arguments: ["美元", "1美元abc", "1USD to", "1USD USD", "1foo", "1/0", "1e999 USD", "1美元 人民币 多余"])
    func incompleteQueriesStaySearch(_ text: String) {
        #expect(CurrencyQuery.parse(text) == nil)
    }

    @Test func batchOfflineSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("rates.json")
        let snapshot = ExchangeRates(date: "2026-10-08", perEUR: ["USD": 1.1, "CNY": 7.7, "JPY": 165], fetchedAt: .distantPast)
        try JSONEncoder().encode(snapshot).write(to: cache)
        let service = ExchangeRateService(cacheURL: cache, fetcher: { _ in throw URLError(.notConnectedToInternet) })
        let results = await service.conversions(try #require(CurrencyQuery.parse("1美元")))
        #expect(results.count == 3)
        guard case .converted(let value, let rate, let date, let cached, let query) = results[0] else {
            Issue.record("Expected CNY first"); return
        }
        #expect(abs(value - 7) < 1e-9 && abs(rate - 7) < 1e-9)
        #expect(date == snapshot.date && cached && query.to == "CNY")
        let unavailable = await service.conversions(CurrencyQuery(amount: 1, from: "GBP", to: "CNY", showsAllCurrencies: true))
        #expect(unavailable.count == 1)
        guard case .unavailable = unavailable[0] else { Issue.record("Missing source must not fabricate values"); return }
    }

    @Test func configurableDefaultTargetCurrency() async throws {
        let query = try #require(CurrencyQuery.parse("10 EUR", defaultTarget: "USD"))
        #expect(query.from == "EUR" && query.to == "USD" && query.showsAllCurrencies)
        #expect(CurrencyPresentation.targetCodes(from: "EUR", preferredTarget: "USD").first == "USD")
        #expect(CurrencyPresentation.targetCodes(from: "USD", preferredTarget: "USD").first == "CNY")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("rates.json")
        let snapshot = ExchangeRates(date: "2026-10-08", perEUR: ["USD": 1.1, "CNY": 7.7, "JPY": 165], fetchedAt: .distantPast)
        try JSONEncoder().encode(snapshot).write(to: cache)
        let service = ExchangeRateService(cacheURL: cache, fetcher: { _ in throw URLError(.notConnectedToInternet) })
        let results = await service.conversions(query, preferredTarget: "USD")
        guard case .converted(_, _, _, _, let firstQuery) = results.first else {
            Issue.record("Expected USD first"); return
        }
        #expect(firstQuery.to == "USD")
    }

    @Test func globalCurrenciesAndPrefixSymbols() throws {
        let zar = try #require(CurrencyQuery.parse("100南非兰特"))
        #expect(zar.from == "ZAR" && zar.amount == 100 && zar.showsAllCurrencies)

        let twd = try #require(CurrencyQuery.parse("500新台币"))
        #expect(twd.from == "TWD" && twd.amount == 500)

        let vnd = try #require(CurrencyQuery.parse("100000 越南盾 转 人民币"))
        #expect(vnd.from == "VND" && vnd.to == "CNY" && !vnd.showsAllCurrencies)

        let aed = try #require(CurrencyQuery.parse("50 AED"))
        #expect(aed.from == "AED" && aed.amount == 50)

        let rub = try #require(CurrencyQuery.parse("1000卢布"))
        #expect(rub.from == "RUB" && rub.amount == 1000)

        // Prefix currency symbols
        let usdPrefix = try #require(CurrencyQuery.parse("$100"))
        #expect(usdPrefix.from == "USD" && usdPrefix.amount == 100 && usdPrefix.showsAllCurrencies)

        let eurPair = try #require(CurrencyQuery.parse("€20 to cny"))
        #expect(eurPair.from == "EUR" && eurPair.to == "CNY" && eurPair.amount == 20 && !eurPair.showsAllCurrencies)

        let hkdPrefix = try #require(CurrencyQuery.parse("HK$250"))
        #expect(hkdPrefix.from == "HKD" && hkdPrefix.amount == 250)

        let ntPrefix = try #require(CurrencyQuery.parse("NT$300 转 USD"))
        #expect(ntPrefix.from == "TWD" && ntPrefix.to == "USD" && ntPrefix.amount == 300)

        let cnyFullWidth = try #require(CurrencyQuery.parse("￥500"))
        #expect(cnyFullWidth.from == "CNY" && cnyFullWidth.amount == 500)
    }

    @Test func openERJSONParsingAndFallback() throws {
        let json = Data("""
        {"result":"success","base_code":"EUR","time_last_update_unix":1796083200,"rates":{"EUR":1,"USD":1.1,"CNY":7.7,"ZAR":20.0,"TWD":35.0,"VND":27500}}
        """.utf8)
        let rates = try #require(ExchangeRates.parse(json))
        #expect(rates.date == "2026-12-01")
        let zarToCny = try #require(rates.convert(100, from: "ZAR", to: "CNY"))
        #expect(abs(zarToCny.value - 38.5) < 1e-9)
        let twdToUsd = try #require(rates.convert(35, from: "TWD", to: "USD"))
        #expect(abs(twdToUsd.value - 1.1) < 1e-9)
    }

    @Test func legacyECBCacheUpgradesWhenMissingRequestedOrPreferredCurrency() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cacheURL = dir.appendingPathComponent("ecb-rates.json")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Seed a fresh legacy ECB-only cache (no TWD).
        let legacy = ExchangeRates(date: "2026-11-30", perEUR: ["USD": 1.1, "CNY": 7.7], fetchedAt: Date())
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(legacy).write(to: cacheURL)

        let openERJSON = Data("""
        {"result":"success","base_code":"EUR","time_last_update_unix":1796083200,"rates":{"EUR":1,"USD":1.1,"CNY":7.7,"TWD":35.0}}
        """.utf8)
        let service = ExchangeRateService(cacheURL: cacheURL) { url in
            if url == ExchangeRateService.openERURL { return openERJSON }
            throw URLError(.badURL)
        }

        // Preferred target TWD must not be silently dropped because of legacy cache.
        let usdQuery = try #require(CurrencyQuery.parse("110 USD", defaultTarget: "TWD"))
        let usdRows = await service.conversions(usdQuery, preferredTarget: "TWD")
        guard case .converted(let value, _, _, let fromCache, let q) = usdRows.first else {
            Issue.record("Expected upgraded conversion to TWD, got \(usdRows)")
            return
        }
        #expect(!fromCache)
        #expect(q.to == "TWD")
        #expect(abs(value - 3500.0) < 1e-6)

        // Direct TWD query should also succeed now.
        let twdQuery = try #require(CurrencyQuery.parse("350 TWD", defaultTarget: "CNY"))
        let twdRows = await service.conversions(twdQuery, preferredTarget: "CNY")
        guard case .converted(let cnyValue, _, _, _, let twdQ) = twdRows.first else {
            Issue.record("Expected TWD->CNY conversion, got \(twdRows)")
            return
        }
        #expect(twdQ.from == "TWD" && twdQ.to == "CNY")
        #expect(abs(cnyValue - 77.0) < 1e-6)
    }

    @Test func ecbFallbackDoesNotDropNonECBCurrenciesFromExistingCache() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cacheURL = dir.appendingPathComponent("ecb-rates.json")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Seed an expired full cache that includes TWD.
        let expired = ExchangeRates(
            date: "2026-11-29",
            perEUR: ["USD": 1.0, "CNY": 7.0, "TWD": 34.0],
            fetchedAt: Date().addingTimeInterval(-12 * 3600)
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(expired).write(to: cacheURL)

        let ecbXML = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
            <Cube><Cube time="2026-12-01"><Cube currency="USD" rate="1.1"/><Cube currency="CNY" rate="7.7"/></Cube></Cube>
        </gesmes:Envelope>
        """.utf8)
        let service = ExchangeRateService(cacheURL: cacheURL) { url in
            if url == ExchangeRateService.ecbURL { return ecbXML }
            throw URLError(.cannotConnectToHost)
        }

        await service.prefetch()
        let cached = try #require(await service.cachedRates())
        #expect(cached.perEUR["USD"] == 1.1)
        #expect(cached.perEUR["TWD"] == 34.0)
    }
}

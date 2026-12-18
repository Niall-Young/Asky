import Foundation
import Testing
@testable import DirectActions

@Suite struct CurrencyLoadingTests {
    private static let xml = Data("<Cube><Cube time=\"2026-10-12\"><Cube currency=\"USD\" rate=\"1.1\"/><Cube currency=\"CNY\" rate=\"7.7\"/></Cube></Cube>".utf8)

    @Test func staleCacheReturnsWhileRefreshIsBlocked() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("rates.json")
        let old = ExchangeRates(date: "2026-10-08", perEUR: ["USD": 1, "CNY": 6], fetchedAt: .distantPast)
        try JSONEncoder().encode(old).write(to: url)
        let gate = RateFetchGate()
        let service = ExchangeRateService(cacheURL: url, fetcher: { _ in await gate.fetch() })
        let result = await service.convert(CurrencyQuery(amount: 1, from: "USD", to: "CNY"))
        guard case .converted(let value, _, let date, let cached, _) = result else {
            Issue.record("Expected immediate cached conversion"); return
        }
        #expect(value == 6 && date == old.date && cached)
        await gate.waitUntilStarted()
        // Launch prefetch joins the refresh already triggered by the stale conversion.
        await Self.joinRefresh(on: service, gate: gate) { await $0.prefetch() }
        #expect(await gate.count == 1)
        #expect(await service.cachedRates()?.date == "2026-10-12")
    }

    @Test func coldPrefetchPersistsRatesForNextLaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("rates.json")
        let gate = RateFetchGate()
        let service = ExchangeRateService(cacheURL: url, fetcher: { _ in await gate.fetch() })
        let warmup = Task { await service.prefetch() }
        await gate.waitUntilStarted()
        let conversion = await Self.joinRefresh(on: service, gate: gate) {
            await $0.convert(CurrencyQuery(amount: 1, from: "USD", to: "CNY"))
        }
        await warmup.value
        guard case .converted(let value, _, _, let fromCache, _) = conversion else {
            Issue.record("Expected prefetched rates"); return
        }
        #expect(!fromCache)
        #expect(abs(value - 7) < 1e-9)
        #expect(await gate.count == 1)
        let offline = ExchangeRateService(cacheURL: url, fetcher: { _ in throw URLError(.notConnectedToInternet) })
        #expect(await offline.rates(allowNetwork: false)?.0.date == "2026-10-12")
    }

    private static func joinRefresh<T: Sendable>(
        on service: isolated ExchangeRateService, gate: RateFetchGate,
        _ join: @Sendable (isolated ExchangeRateService) async -> T
    ) async -> T {
        // Schedule release on the same actor. It cannot run until the second caller
        // suspends on the in-flight refresh. A later call would upgrade the partial ECB cache.
        Task {
            service.assertIsolated()
            await gate.finish(Self.xml)
        }
        return await join(service)
    }

    @Test func synchronousCachedConversionsReturnsWithoutActorHop() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("rates.json")
        let snapshot = ExchangeRates(date: "2026-10-12", perEUR: ["USD": 1.1, "CNY": 7.7, "JPY": 165], fetchedAt: Date())
        try JSONEncoder().encode(snapshot).write(to: url)
        let service = ExchangeRateService(cacheURL: url, fetcher: { _ in throw URLError(.notConnectedToInternet) })
        let query = CurrencyQuery(amount: 100, from: "USD", to: "CNY")
        // Cold memory cache returns nil without touching disk.
        #expect(service.cachedConversions(query) == nil)
        // Once loaded into memory, subsequent conversions resolve synchronously.
        _ = await service.cachedRates()
        let warm = try #require(service.cachedConversions(query))
        guard case .converted(let value, _, let date, let fromCache, _) = warm.results.first else {
            Issue.record("Expected synchronous converted result"); return
        }
        #expect(abs(value - 700) < 1e-9 && date == "2026-10-12" && fromCache)
        // Missing currency still returns nil so async network upgrade can run.
        #expect(service.cachedConversions(CurrencyQuery(amount: 100, from: "USD", to: "TWD")) == nil)
    }
}

private actor RateFetchGate {
    private var continuation: CheckedContinuation<Data, Never>?
    private var started: [CheckedContinuation<Void, Never>] = []
    private(set) var count = 0

    func fetch() async -> Data {
        count += 1
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            started.forEach { $0.resume() }
            started.removeAll()
        }
    }

    func waitUntilStarted() async {
        if count > 0 { return }
        await withCheckedContinuation { started.append($0) }
    }

    func finish(_ data: Data) {
        continuation?.resume(returning: data)
        continuation = nil
    }
}

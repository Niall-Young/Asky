import Foundation
import AgentHost
import Contracts
import Search
import LocalStore
import ToolService

@main @MainActor
enum Engine {
    static func main() async {
        do { try await execute() }
        catch {
            FileHandle.standardError.write(Data("Stress error: \(error)\n".utf8))
            exit(1)
        }
    }

    static func execute() async throws {
        let run = try StressRun()
        defer { try? FileManager.default.removeItem(at: run.root) }
        switch run.suite {
        case "clipboard": try await run.clipboard()
        case "launcher": try await run.launcher()
        case "agent":
            try await run.agent()
            try await run.concurrentAgent()
        case "files": try await run.files()
        case "storage":
            try await run.storage()
            try await run.syncStorage()
        case "screenshot": try await run.screenshot()
        case "plugins": try await run.plugins()
        default: throw StressFailure("Unknown suite")
        }
        try run.export()
    }
}

extension StressRun {
    func clipboard() async throws {
        let db = try LocalStore(root: root)
        try StressFixtures.clipboard(db, full: full)
        let store = ClipboardStore(db)
        let searches: [(String, String, ClipboardAccess.SearchScope)] = [
            ("miss", "zzzznomatch", .all), ("sparse", "rareprobe", .all),
            ("common", "project", .all), ("initials", "cqyh", .all), ("pinyin", "chongqing", .all),
            ("all", "", .all), ("text", "", .text), ("link", "", .link), ("email", "", .email),
            ("image", "invoice", .image), ("file", "", .file)
        ]
        for (name, query, scope) in searches {
            try await engine("search." + name, count: full ? 20 : 2) { _ in
                let page = ClipboardAccess.searchPage(in: store, query: query, scope: scope)
                guard page.items.isEmpty == (name == "miss") else { throw StressFailure("Bad \(name) search") }
                return page.items.count
            }
        }
        let blob = StressFixtures.ascii("trace\n", 512 << 10)
        try await engine("insert", count: 500) { i in
            let key = i % 5 == 4 ? i - 1 : i
            let text = (key % 100 == 0 ? blob : "clipboard burst ") + String(key)
            let outcome = try store.insert(.init(id: "write-\(i)", kind: .text, text: text,
                                                byteSize: text.utf8.count, contentHash: "key-\(key)"))
            if case .deduplicated = outcome { return 1 }
            return 0
        }
        guard rows.last?.details["checksum"] == 100 else { throw StressFailure("Unexpected duplicates") }
        try await engine("prune", count: 1) { _ in try store.cleanup(budget: 2 << 20).count }
        guard store.totalBytes() <= 2 << 20 else { throw StressFailure("Cleanup failed") }
    }

    func launcher() async throws {
        let providers = StressProvider.sources.map(StressProvider.init)
        let candidates = providers.flatMap(\.prepared)
        let batches = providers.map { SearchBatch(queryID: QueryID(1), provider: $0.source, results: $0.rows) }
        let titles = batches.flatMap { $0.results.map(\.title) }
        let pinyin = titles.compactMap { PinyinCandidate($0) }
        let count = full ? 30 : 3
        try await engine("prepare", count: count) { _ in
            titles.map { FuzzyMatch.PreparedCandidate($0) }.count
        }
        try await engine("fuzzy", count: count) { _ in
            candidates.reduce(0) { $0 + (FuzzyMatch.score(normalizedQuery: "proj", pinyinQuery: nil, in: $1) == nil ? 0 : 1) }
        }
        try await engine("pinyin", count: count) { _ in
            let q = PinyinMatcher.normalizeQuery("chongqing")!
            return pinyin.reduce(0) { $0 + (PinyinMatcher.matches(queryBytes: q, in: $1) ? 1 : 0) }
        }
        try await engine("merge", count: count) { _ in ResultMerger.merge(batches).count }
        let coordinator = SearchCoordinator(providers: providers)
        let probe = StressProbe(ping: true)
        var submit: [Double] = [], first: [Double] = []
        var stale = 0, delivered = 0, lastCount = 0
        let keys = Array(repeating: StressFixtures.keys, count: full ? 6 : 1).flatMap { $0 }
        let epoch = Tick.now
        for (i, key) in keys.enumerated() {
            try await Task.sleep(until: epoch + .milliseconds(i * 50), clock: .continuous)
            lastCount = 0
            let start = Tick.now
            coordinator.query(key) { batch in
                guard coordinator.isCurrent(batch.queryID) else { stale += 1; return }
                if lastCount == 0 { first.append(elapsed(start)) }
                delivered += 1
                lastCount += 1
            }
            submit.append(elapsed(start))
        }
        let deadline = Tick.now + .seconds(5)
        while lastCount < providers.count && Tick.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        coordinator.cancel()
        try await Task.sleep(for: .milliseconds(100))
        guard lastCount == providers.count else { throw StressFailure("Missing final batch") }
        let row = try await probe.finish("query", submit, ["stale": Double(stale), "delivered": Double(delivered),
            "superseded": Double(keys.count * providers.count - delivered), "firstBatchSamples": Double(first.count)])
        rows.append(row)
        guard !first.isEmpty else { throw StressFailure("No batches") }
        rows.append(StressRow(name: "firstBatch", latency: StressMetrics(first), startMB: row.startMB,
                              peakMB: row.peakMB, endMB: row.endMB, deltaMB: row.deltaMB, hitch: row.hitch,
                              details: [:]))
    }

    func agent() async throws {
        let languages: [(SyntaxLanguage, String)] = [
            (.swift, "let result = run(value: 42) // note\n"),
            (.json, "{\"value\":123,\"enabled\":true},\n"),
            (.typescript, "const add = (n: number) => n + 1;\n"),
            (.javascript, "function f(n){return n+1;}")
        ]
        for (language, line) in languages {
            for kb in [50, 200] {
                let text = StressFixtures.ascii(line, kb * 1024)
                try await engine("highlight.\(language.rawValue).\(kb)", count: full ? 30 : 3) { _ in
                    SyntaxHighlighter.highlight(text, as: language).count
                }
            }
        }
        let db = try LocalStore(root: root)
        let id = try StressFixtures.conversation(db, full: full)
        let store = ConversationStore(db)
        let history = ConversationHistoryService(store: db)
        let messages: [JSONValue] = store.messages(conversationID: id, limit: 1000).map {
            ["role": .string($0.role), "content": .string($0.text)]
        }
        guard messages.count >= 500 else { throw StressFailure("Incomplete history") }
        try await engine("messages", count: full ? 30 : 4) { _ in
            store.messages(conversationID: id, limit: 1000).count
        }
        try await engine("compact", count: full ? 30 : 3) { _ in
            let input = NativeContextCompactor.projectForRequest(messages)
            guard NativeContextCompactor.shouldCompact(messages: input, lastPromptTokens: nil),
                  let plan = NativeContextCompactor.splitPlan(for: input)
            else { throw StressFailure("Expected compaction") }
            return NativeContextCompactor.prepareCompactionInput(input).count +
                NativeContextCompactor.applySummary("summary", to: input, plan: plan).count
        }
        let probe = StressProbe(ping: false)
        let start = Tick.now
        let deleted = try await history.cleanup(retention: .sevenDays, now: Date().addingTimeInterval(864000))
        let duration = elapsed(start)
        guard deleted.deletedIDs.contains(id) else { throw StressFailure("History cleanup") }
        rows.append(try await probe.finish("historyCleanup", [duration]))
    }
}

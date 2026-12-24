import Contracts
import Foundation
import LocalStore

extension StressRun {
    func storage() async throws {
        let root = root
        let store = try await background { try LocalStore(root: root) }
        let notes = NotepadStore(store)
        let block = "## Project 项目\n\n```swift\n" + String(repeating: "let name = \"测试\"\n", count: 100) + "```\n"
        let text = String(repeating: block, count: 204_800 / block.utf8.count) + "END_MARKER"
        let note = try notes.createNote(content: text)
        let rounds = full ? 30 : 5
        try await engine("note.write", count: rounds) { i in
            guard let updated = try notes.updateNote(id: note.id, content: text + String(i))
            else { throw StressFailure("Missing note") }
            return updated.content.utf8.count
        }
        try await engine("note.read", count: rounds) { _ in
            guard let first = notes.notes().first, first.content == text + String(rounds - 1)
            else { throw StressFailure("Failed note round trip") }
            return first.content.utf8.count
        }
        try await engine("note.format", count: rounds) { _ in
            NotepadMarkdownFormatter.apply(.bold, to: text, selectedRange: NSRange(location: 3, length: 7)).text.utf8.count
        }
        try await engine("note.search", count: rounds) { _ in
            guard NotepadStore.search("end_marker", in: [note]).count == 1 else { throw StressFailure("Note search") }
            return 1
        }
        let snippets = try await background {
            let repository = SnippetStore(store)
            repository.saveAll((0..<5000).map { i in
                let name = i % 20 == 0 ? "项目报告" : "Response"
                return Snippet(id: String(i), name: "\(name) \(i) #team\(i % 17)",
                               content: "Reply \(i) {clipboard} {date} {cursor}", keyword: "/msg\(i)")
            })
            return repository.all()
        }
        guard snippets.count == 5000 else { throw StressFailure("Snippet round trip") }
        for (name, query) in [("keyword", "/msg4312"), ("tag", "#team13"), ("pinyin", "xiangmubaogao"), ("miss", "xyzabsent")] {
            try await engine("snippet.\(name)", count: full ? 12 : 3) { _ in
                let results = SnippetSearch.search(query, in: snippets)
                guard results.isEmpty == (name == "miss") else { throw StressFailure("Snippet search \(name)") }
                return results.count
            }
        }
        let candidates = snippets.map { SnippetKeywordCandidate(id: $0.id, keyword: $0.keyword) }
        try await engine("snippet.expand", count: full ? 200 : 30) { i in
            let snippet = snippets[(i * 37) % snippets.count]
            var buffer = SnippetKeywordBuffer()
            guard buffer.handleText(snippet.keyword, candidates: candidates)?.snippetID == snippet.id
            else { throw StressFailure("Snippet keyword resolution") }
            let result = SnippetRenderer.render(snippet, allSnippets: snippets, context: .init(clipboardText: { "fixture" }))
            guard result.text.contains("fixture"), result.cursorUTF16Offset != nil else { throw StressFailure("Snippet expansion") }
            return result.text.utf8.count
        }
        try await wal(store.db)
    }

    private func wal(_ db: Database) async throws {
        let handles = try await background { try (0..<8).map { _ in try Database(path: db.path) } }
        guard try db.query("PRAGMA journal_mode").first?.string("journal_mode") == "wal"
        else { throw StressFailure("WAL disabled") }
        let count = full ? 250 : 50
        let probe = StressProbe(ping: false)
        var reads = [Double](), writes = [Double]()
        try await withThrowingTaskGroup(of: (Bool, [Double]).self) { group in
            for (worker, handle) in handles.enumerated() {
                group.addTask {
                    try await background {
                        let usage = UsageStore(handle)
                        let values = try (0..<count).map { i in
                            let start = Tick.now
                            if worker < 3 {
                                try usage.recordLauncherOpen()
                            } else if i.isMultiple(of: 2) {
                                _ = try usage.days()
                            } else {
                                guard try handle.scalarInt("SELECT length(content) FROM notepad_notes") > 0,
                                      try handle.scalarInt("SELECT length(value) FROM settings WHERE key = ?", [SnippetStore.storageKey]) > 0
                                else { throw StressFailure("Missing stored data") }
                            }
                            return elapsed(start)
                        }
                        return (worker < 3, values)
                    }
                }
            }
            for try await (writer, samples) in group {
                if writer { writes += samples } else { reads += samples }
            }
        }
        guard try UsageStore(db).days().map(\.launcher).reduce(0, +) == count * 3,
              try db.query("PRAGMA integrity_check").first?.string("integrity_check") == "ok"
        else { throw StressFailure("Lost writes or integrity failure") }
        let row = try await probe.finish("wal.write", writes, ["busyErrors": 0])
        rows.append(row)
        rows.append(StressRow(name: "wal.read", latency: StressMetrics(reads), startMB: row.startMB,
                              peakMB: row.peakMB, endMB: row.endMB, deltaMB: row.deltaMB,
                              hitch: nil, details: ["busyErrors": 0]))
    }
}

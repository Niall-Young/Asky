import Foundation
import os
import Testing
@testable import Adapters
@testable import ToolService

struct PreparedBrowserSearchTests {
    private func sharesStorage<T>(_ a: [T], _ b: [T]) -> Bool {
        !a.isEmpty && a.withUnsafeBufferPointer { lhs in
            b.withUnsafeBufferPointer { $0.baseAddress == lhs.baseAddress }
        }
    }

    @Test func historyReusesMergeAndPreparedTitlesUntilSourceChanges() async throws {
        let url = URL(string: "https://example.org/read")!
        let first = BrowserHistoryEntry(title: "中文文档", url: url, lastVisitedAt: .now, browser: .chrome)
        let older = BrowserHistoryEntry(title: "Old", url: url, lastVisitedAt: .distantPast, browser: .safari)
        let cache = BrowserSearchSnapshots()
        let entries = OSAllocatedUnfairLock(initialState: [first])
        let provider = BrowserHistoryProvider(load: {
            try cache.mergeHistory([entries.withLock { $0 }.filter { _ in true }, [older]])
        })
        #expect(await provider.search("zhongwen", limit: 5).first?.title == first.title)
        let prepared = provider.preparedCache.candidates
        #expect(await provider.search("example", limit: 5).count == 1)
        #expect(sharesStorage(prepared, provider.preparedCache.candidates))
        entries.withLock { $0.removeAll() }
        #expect(await provider.search("old", limit: 5).first?.title == older.title)
        #expect(!sharesStorage(prepared, provider.preparedCache.candidates))
    }

    @Test func bookmarksReuseStorageAndInvalidateOnMiddleReplacement() async throws {
        let items = (0..<3).map { ChromeBookmark(title: "中文", url: URL(string: "https://example.org/\($0)")!) }
        let secondary = [items[0]]
        let current = OSAllocatedUnfairLock(initialState: items)
        let cache = BrowserSearchSnapshots()
        let provider = ChromeBookmarksProvider(load: {
            try cache.mergeBookmarks([current.withLock { $0 }, secondary])
        })
        #expect(await provider.search("zhongwen", limit: 5).count == 4)
        let prepared = provider.preparedCache.candidates
        #expect(await provider.search("example", limit: 5).count == 4)
        #expect(sharesStorage(prepared, provider.preparedCache.candidates))
        current.withLock { $0[1] = ChromeBookmark(title: "Changed", url: items[1].url) }
        #expect(await provider.search("changed", limit: 5).first?.title == "Changed")
        #expect(!sharesStorage(prepared, provider.preparedCache.candidates))
    }

    @Test func cancelledPreparationDoesNotPublishPartialIndex() async {
        let cache = PreparedWebSnapshot<Int>()
        let task = Task {
            cache.prepare([1, 2, 3]) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return ("title", URL(string: "https://example.org")!)
            }
        }
        #expect(await task.value == nil)
        #expect(cache.candidates.isEmpty)
    }
}

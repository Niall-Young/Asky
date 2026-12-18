import Foundation
import Testing
import Contracts
import ToolService
@testable import Adapters

@Suite struct WebLocalAndFallbackTests {
    @Test func extremeNumbersAreBoundedAndInvalidOffsetsRejectedBeforeFetch() async throws {
        let tool = WebReadPageTool(call: { _, _, _ in throw CancellationError() },
                                   localFetch: { _ in
                                       Issue.record("invalid offset reached fetch")
                                       return .fallbackNeeded(fallback: nil, reason: "invalid offset")
                                   })
        for n in [1e30, -1e30, Double.nan, .infinity, -.infinity, Double(Int.max)] {
            let value = JSONValue.number(n)
            #expect(Args.int(value, default: 8, max: 20) == (n.isFinite ? (n > 0 ? 20 : 1) : 8))
            #expect(value.clampedInt(in: 1...Int.max) == (n.isFinite ? (n > 0 ? Int.max : 1) : nil))
            await #expect(throws: ToolError.self) {
                try await tool.execute(["url": "https://example.com", "offset": value])
            }
        }
        #expect(JSONValue.number(42.5).clampedInt(in: 0...100, rounding: .toNearestOrAwayFromZero) == 43)
    }

    @Test func localSuccessSkipsRemoteProvidersAndReturnsMetadata() async throws {
        let tool = WebReadPageTool(
            call: { _, _, _ in
                Issue.record("Remote provider must not be called when local fetch succeeds")
                throw CancellationError()
            },
            localFetch: { url in
                .ok(LocalWebPage(
                    title: "公众号文章标题",
                    author: "作者名",
                    publishedAt: "2026-03-01T00:00:00Z",
                    finalURL: url,
                    content: "这是一篇通过本机直连读取的微信公众号文章正文，包含图片 ![封面](https://mmbiz.qpic.cn/a.jpg) 。",
                    source: "wechat"
                ))
            }
        )
        let out = try await tool.execute(["url": "https://mp.weixin.qq.com/s/test"]).output
        #expect(out["status"] == "read")
        #expect(out["provider"] == "wechat")
        #expect(out["author"] == "作者名")
        #expect(out["publishedAt"] == "2026-03-01T00:00:00Z")
        #expect(out["images"]?.arrayValue?.count == 1)
        #expect(out["attempts"]?.arrayValue?.count == 1)
    }

    @Test func localBlockedFallsBackToRemoteIncludingAnySearchAndJina() async throws {
        let tool = WebReadPageTool(
            call: { provider, name, _ in
                if provider == .jina {
                    #expect(name == "jina")
                    return try FreeWebMCP.parseJinaBody(
                        "Title: Jina Rendered\nURL Source: https://example.com/spa\n\nMarkdown Content:\nRendered SPA full content.",
                        fallbackURL: "https://example.com/spa"
                    )
                }
                throw FreeWebFailure(status: "unavailable", message: "blocked")
            },
            localFetch: { _ in
                .fallbackNeeded(fallback: nil, reason: "local extraction returned blocked or thin content")
            }
        )
        let out = try await tool.execute(["url": "https://example.com/spa"]).output
        #expect(out["status"] == "read")
        #expect(out["provider"] == "Jina")
        #expect(out["title"] == "Jina Rendered")
        #expect(out["text"] == "Rendered SPA full content.")
        #expect(out["attempts"]?.arrayValue?.first?["status"] == "fallback")
    }

    @Test func thinLocalContentUsedAsLastResortWhenAllRemoteProvidersFail() async throws {
        let tool = WebReadPageTool(
            call: { _, _, _ in throw FreeWebFailure(status: "unavailable", message: "offline") },
            localFetch: { url in
                .fallbackNeeded(
                    fallback: LocalWebPage(title: "Short Page", finalURL: url, content: "Brief local snippet.", source: "local-html"),
                    reason: "thin content"
                )
            }
        )
        let out = try await tool.execute(["url": "https://example.com/short"]).output
        #expect(out["status"] == "read")
        #expect(out["provider"] == "local-html")
        #expect(out["text"] == "Brief local snippet.")
    }

    @Test func offsetPaginationReusesCacheAndObjectiveExtractsRelevantPassages() async throws {
        let p1 = (0..<42).map { "Section \($0): " + String(repeating: "alpha ", count: 98) }.joined(separator: "\n\n") // > 25,000 chars across many chunks
        let p2 = "Target section about Swift concurrency TaskGroup and structured cancellation."
        let full = p1 + "\n\n" + p2
        let fetchCount = PageCallCounter()
        let tool = WebReadPageTool(
            call: { _, _, _ in Issue.record("Unexpected remote call"); throw CancellationError() },
            localFetch: { url in
                await fetchCount.increment()
                return .ok(LocalWebPage(title: "Long Doc", finalURL: url, content: full, source: "local-html"))
            }
        )

        let first = try await tool.execute(["url": "https://example.com/long"]).output
        #expect(first["status"] == "read")
        #expect(first["truncated"] == true)
        #expect(first["offset"] == 0)
        #expect(first["nextOffset"] == 24000)
        #expect(first["text"]?.stringValue?.count == 24000)
        #expect(await fetchCount.value == 1)

        let second = try await tool.execute(["url": "https://example.com/long", "offset": 24000]).output
        #expect(second["cached"] == true)
        #expect(second["offset"] == 24000)
        #expect(second["truncated"] == false)
        #expect(second["nextOffset"] == nil)
        #expect(second["text"]?.stringValue?.contains("TaskGroup") == true)
        #expect(await fetchCount.value == 1)

        let focused = try await tool.execute(["url": "https://example.com/long", "objective": "TaskGroup cancellation"]).output
        #expect(focused["objectiveApplied"] == true)
        #expect(focused["text"]?.stringValue?.contains("TaskGroup") == true)
        #expect(await fetchCount.value == 1)
    }

    @Test func searchDemotesContentFarmsShellsExcludesNegativeSiteAndDedupesTrackingURLs() async throws {
        let quality = WebSearchQuality(query: "Swift async -site:example.org")
        #expect(quality.excludedDomains == ["example.org"])
        #expect(quality.rejectionReason(["title": "Swift", "url": "https://sub.example.org/post"]) == "excluded_site")
        #expect(WebSearchQuality.normalizedDedupURL("http://www.Swift.org/docs/?utm_source=x&id=1") == "https://swift.org/docs?id=1")
        #expect(WebSearchQuality.normalizedDedupURL("https://swift.org/docs/") == WebSearchQuality.normalizedDedupURL("http://www.swift.org/docs"))

        let tool = WebSearchTool(call: { provider, _, _ in
            if provider == .parallel {
                return ["structuredContent": ["results": [
                    ["title": "Swift async guide", "url": "https://blog.csdn.net/u1/article/1", "excerpts": ["Swift async"]],
                    ["title": "Just a moment...", "url": "https://blocked.example.com/swift", "excerpts": ["Swift async"]],
                    ["title": "Swift async official", "url": "https://swift.org/async?utm_source=ref", "excerpts": ["Swift async"]],
                    ["title": "Swift async duplicate", "url": "http://www.swift.org/async/", "excerpts": ["Swift async"]]
                ]]]
            }
            return ["results": []]
        })
        let out = try await tool.execute(["query": "Swift async"]).output
        let urls = (out["results"]?.arrayValue ?? []).compactMap { $0["url"]?.stringValue }
        #expect(urls.count == 3)
        #expect(urls.first == "https://swift.org/async?utm_source=ref")
        #expect(urls.last == "https://blocked.example.com/swift")
    }

    @Test func anySearchParsingAndRequestShapeStayAnonymous() throws {
        let req = try FreeWebMCP.anysearchRequest(name: "search", arguments: ["query": "swift", "numResults": 5])
        #expect(req.url?.absoluteString == "https://api.anysearch.com/v1/search")
        #expect(req.value(forHTTPHeaderField: "Authorization") == nil)
        let payload: JSONValue = [
            "code": 0,
            "data": [
                "results": [
                    ["title": "Swift", "url": "https://swift.org", "snippet": "Official Swift site", "published_at": "2026-01-01"]
                ]
            ]
        ]
        let hits = try FreeWebMCP.searchResults(payload, provider: .anysearch)
        #expect(hits.count == 1)
        #expect(hits.first?["provider"] == "AnySearch")
    }
}

private actor PageCallCounter {
    var value = 0
    func increment() { value += 1 }
}

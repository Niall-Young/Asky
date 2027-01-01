import Foundation
import Testing
import Contracts
@testable import AgentHost

@Suite struct NativeReplyLinksTests {
    @Test func urlBoundariesInReplyAndCompaction() {
        let base = "https://example.com/item"
        let full = base + "?id=1&v=(a)"
        for suffix in ["", "))", ".,;:!?", "。；！？", ").，"] {
            let source = full + suffix
            let reply = NativeReplyLinks.restoringQueryParameters(in: base + suffix, messages: [], userText: source)
            #expect(reply == source)
            #expect(CompactionFactGuard.extract(from: [["role": "user", "content": .string(source)]]).queryURLs == [full])
        }
        let url = base + "?id=1"
        for (text, expected) in [("~~~\n\(base)\n~~~", "~~~\n\(base)\n~~~"), ("[来源](\(base))", "[来源](\(url))")] {
            #expect(NativeReplyLinks.restoringQueryParameters(in: text, messages: [], userText: url) == expected)
            let source = text.replacingOccurrences(of: base, with: url)
            #expect(CompactionFactGuard.extract(from: [["role": "user", "content": .string(source)]]).queryURLs == [url])
        }
    }

    @Test func restoresXiaohongshuXsecTokenFromUserTextAndToolOutput() {
        let fullURL = "https://www.xiaohongshu.com/discovery/item/6b17c737000000002503a9ea?source=webshare&xhsshare=pc_web&xsec_token=ABi9dfPslnpZN3NIE9Gzv5PRVoJ50ef3H4conGKopsvC8=&xsec_source=pc_share"
        let stripped = "https://www.xiaohongshu.com/discovery/item/6b17c737000000002503a9ea"
        let reply = """
        核心思路是把设计规范写成 Skill。[来源](\(stripped))

        直达链接：\(stripped)。
        """
        func tool(_ value: JSONValue) -> JSONValue {
            ["role": "tool", "content": .string(String(decoding: value.canonicalData(), as: UTF8.self))]
        }
        let messages: [JSONValue] = [
            tool(["status": "completed", "output": ["url": .string(fullURL), "title": "一份 Skill - 小红书"]])
        ]
        let restored = NativeReplyLinks.restoringQueryParameters(
            in: reply,
            messages: messages,
            userText: "帮我总结 \(fullURL)"
        )
        #expect(restored == """
        核心思路是把设计规范写成 Skill。[来源](\(fullURL))

        直达链接：\(fullURL)。
        """)
    }

    @Test func restoresPartialQueryAutolinkReferenceAndPreservesFragment() {
        let full = "https://mp.weixin.qq.com/s?__biz=MzA1&mid=265&idx=1&sn=abc123"
        let reply = """
        见 [来源](https://mp.weixin.qq.com/s?__biz=MzA1) 与 <https://mp.weixin.qq.com/s#section-2> 以及 [参考][r1]

        [r1]: https://mp.weixin.qq.com/s
        """
        let restored = NativeReplyLinks.restoringQueryParameters(
            in: reply,
            knownURLs: [URL(string: full)!]
        )
        #expect(restored.contains("[来源](\(full))"))
        #expect(restored.contains("<\(full)#section-2>"))
        #expect(restored.contains("[r1]: \(full)"))
    }

    @Test func doesNotRewriteAmbiguousDifferentQueryCodeOrImageURLs() {
        let a = URL(string: "https://example.com/item?token=1")!
        let b = URL(string: "https://example.com/item?token=2")!
        let unique = URL(string: "https://www.xiaohongshu.com/discovery/item/abc?xsec_token=XYZ")!
        let reply = """
        歧义：[来源](https://example.com/item)
        自定义参数：[来源](https://www.xiaohongshu.com/discovery/item/abc?page=2)
        缺 www：[来源](https://xiaohongshu.com/discovery/item/abc)
        行内代码：`https://www.xiaohongshu.com/discovery/item/abc`
        ![图](https://www.xiaohongshu.com/discovery/item/abc)
        ```
        https://www.xiaohongshu.com/discovery/item/abc
        ```
        """
        let restored = NativeReplyLinks.restoringQueryParameters(in: reply, knownURLs: [a, b, unique])
        #expect(restored.contains("歧义：[来源](https://example.com/item)"))
        #expect(restored.contains("自定义参数：[来源](https://www.xiaohongshu.com/discovery/item/abc?page=2)"))
        #expect(restored.contains("缺 www：[来源](\(unique.absoluteString))"))
        #expect(restored.contains("行内代码：`https://www.xiaohongshu.com/discovery/item/abc`"))
        #expect(restored.contains("![图](https://www.xiaohongshu.com/discovery/item/abc)"))
        #expect(restored.contains("```\nhttps://www.xiaohongshu.com/discovery/item/abc\n```"))
    }
}

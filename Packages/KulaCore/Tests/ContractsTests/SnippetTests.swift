import Foundation
import Testing
@testable import Contracts

@Suite
struct SnippetTests {
    private static func fixedDate(year: Int = 2026, month: Int = 4, day: Int = 15, hour: Int = 9, minute: Int = 7, second: Int = 3) -> Date {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return components.date!
    }

    private static func fixedContext(clipboard: String = "copied-value") -> SnippetRenderContext {
        SnippetRenderContext(
            clipboardText: { clipboard },
            now: fixedDate(),
            timeZone: TimeZone(secondsFromGMT: 0)!,
            locale: Locale(identifier: "en_US_POSIX")
        )
    }

    @Test
    func rendersClipboardDateTimeAndDatetimePlaceholders() {
        let template = "Clip: {clipboard} | D: {date} | T: {time} | DT: {datetime} | Custom: {date:yyyy/MM/dd} {time:HH:mm:ss} {datetime:MM-dd HH:mm}"
        let result = SnippetRenderer.render(template: template, context: Self.fixedContext(clipboard: "hello"))
        #expect(result.text == "Clip: hello | D: 2026-04-15 | T: 09:07 | DT: 2026-04-15 09:07 | Custom: 2026/04/15 09:07:03 04-15 09:07")
        #expect(result.cursorStepsFromEnd == nil)
        #expect(result.cursorUTF16Offset == nil)
        #expect(!result.truncatedCycle)
        #expect(!result.truncatedLength)
    }

    @Test
    func preservesUnknownBracesAndCodeBlocks() {
        let template = "if (ok) { return {unknown}; } // {date:yyyy}"
        let result = SnippetRenderer.render(template: template, context: Self.fixedContext())
        #expect(result.text == "if (ok) { return {unknown}; } // 2026")
    }

    @Test
    func computesCursorOffsetsWithASCIIAndMultibyteCharacters() {
        let ascii = SnippetRenderer.render(template: "Hello {cursor}World!", context: Self.fixedContext())
        #expect(ascii.text == "Hello World!")
        #expect(ascii.cursorStepsFromEnd == 6)
        #expect(ascii.cursorUTF16Offset == 6)
        #expect(ascii.trailingUTF16Count == 6)

        // Multiple {cursor} markers: keep the first, strip subsequent ones.
        let multi = SnippetRenderer.render(template: "Hi {cursor}你好🚀{cursor}!", context: Self.fixedContext())
        #expect(multi.text == "Hi 你好🚀!")
        #expect(multi.cursorStepsFromEnd == 4) // 你, 好, 🚀, !
        #expect(multi.cursorUTF16Offset == 3) // "Hi "
        #expect(multi.trailingUTF16Count == 5) // 你(1) + 好(1) + 🚀(2) + !(1)
    }

    @Test
    func expandsNestedSnippetsByNameAndKeyword() {
        let sig = Snippet(id: "sig", name: "Email Signature", content: "Best,\nNiall ({date:yyyy})", keyword: ";sig")
        let greet = Snippet(id: "greet", name: "Greeting", content: "Hi {cursor},\n\n{snippet:;sig}", keyword: ";hi")
        let wrapper = Snippet(id: "wrap", name: "Wrapper", content: "[{snippet:Greeting}]", keyword: ";w")

        let byKeyword = SnippetRenderer.render(greet, allSnippets: [sig, greet, wrapper], context: Self.fixedContext())
        #expect(byKeyword.text == "Hi ,\n\nBest,\nNiall (2026)")
        #expect(byKeyword.cursorStepsFromEnd == ",\n\nBest,\nNiall (2026)".count)
        #expect(!byKeyword.truncatedCycle)

        let byName = SnippetRenderer.render(wrapper, allSnippets: [sig, greet, wrapper], context: Self.fixedContext())
        #expect(byName.text == "[Hi ,\n\nBest,\nNiall (2026)]")
        #expect(!byName.truncatedCycle)
    }

    @Test
    func guardsDirectAndIndirectCyclesWithoutLooping() {
        let selfRef = Snippet(id: "self", name: "Self", content: "A{snippet:;self}B", keyword: ";self")
        let selfResult = SnippetRenderer.render(selfRef, allSnippets: [selfRef], context: Self.fixedContext())
        #expect(selfResult.text == "AB")
        #expect(selfResult.truncatedCycle)

        let a = Snippet(id: "a", name: "A", content: "1-{snippet:;b}-2", keyword: ";a")
        let b = Snippet(id: "b", name: "B", content: "3-{snippet:;a}-4", keyword: ";b")
        let cycleResult = SnippetRenderer.render(a, allSnippets: [a, b], context: Self.fixedContext())
        #expect(cycleResult.text == "1-3--4-2")
        #expect(cycleResult.truncatedCycle)
    }

    @Test
    func guardsDeepChainsAndExponentialExpansion() {
        var chain: [Snippet] = []
        for i in 0...12 {
            let content = i < 12 ? "\(i)>{snippet:s\(i + 1)}" : "END"
            chain.append(Snippet(id: "s\(i)", name: "s\(i)", content: content, keyword: ";s\(i)"))
        }
        let deep = SnippetRenderer.render(chain[0], allSnippets: chain, context: Self.fixedContext())
        #expect(deep.truncatedCycle)
        #expect(!deep.text.contains("END"))

        // Exponential expansion guard: each level doubles the previous level.
        var bomb: [Snippet] = [Snippet(id: "b0", name: "b0", content: String(repeating: "x", count: 5000))]
        for i in 1...7 {
            let prev = "b\(i - 1)"
            bomb.append(Snippet(id: "b\(i)", name: "b\(i)", content: "{snippet:\(prev)}{snippet:\(prev)}{snippet:\(prev)}"))
        }
        let bounded = SnippetRenderer.render(bomb.last!, allSnippets: bomb, context: Self.fixedContext())
        #expect(bounded.truncatedLength)
        #expect(bounded.text.count == SnippetRenderer.maxOutputLength)
    }

    @Test
    func preservesUnmatchedSnippetReferenceLiterally() {
        let snippet = Snippet(id: "x", name: "X", content: "Ref: {snippet:nonexistent}")
        let result = SnippetRenderer.render(snippet, allSnippets: [snippet], context: Self.fixedContext())
        #expect(result.text == "Ref: {snippet:nonexistent}")
        #expect(!result.truncatedCycle)
    }

    @Test
    func searchesByKeywordNamePinyinAndContent() {
        let s1 = Snippet(id: "1", name: "工作邮箱", content: "niall@example.com", keyword: ";mail")
        let s2 = Snippet(id: "2", name: "周报模板", content: "本周完成：{cursor}", keyword: ";zb")
        let s3 = Snippet(id: "3", name: "已停用", content: "hidden", keyword: ";off", enabled: false)

        let byExactKeyword = SnippetSearch.search(";mail", in: [s1, s2, s3])
        #expect(byExactKeyword.first?.snippet.id == "1")
        #expect(byExactKeyword.first?.isExactKeyword == true)

        let byPinyinFull = SnippetSearch.search("zhoubao", in: [s1, s2, s3])
        #expect(byPinyinFull.first?.snippet.id == "2")

        let byPinyinInitials = SnippetSearch.search("gzyx", in: [s1, s2, s3])
        #expect(byPinyinInitials.first?.snippet.id == "1")

        let byContent = SnippetSearch.search("example.com", in: [s1, s2, s3])
        #expect(byContent.first?.snippet.id == "1")

        // Disabled snippets are excluded unless includeDisabled is true.
        #expect(SnippetSearch.search(";off", in: [s1, s2, s3]).isEmpty)
        #expect(SnippetSearch.search(";off", in: [s1, s2, s3], includeDisabled: true).first?.snippet.id == "3")
    }

    @Test
    func keywordBufferMatchesSuffixesRespectsBackspaceTimeoutAndClear() {
        let candidates = [
            SnippetKeywordCandidate(id: "short", keyword: ";dt"),
            SnippetKeywordCandidate(id: "long", keyword: ";;dt"),
            SnippetKeywordCandidate(id: "email", keyword: ";mail")
        ]
        var buffer = SnippetKeywordBuffer(idleTimeout: 5.0)
        let t0 = Self.fixedDate()

        // Typing unrelated prefix followed by keyword triggers match and clears buffer.
        #expect(buffer.handleText("h", at: t0, candidates: candidates) == nil)
        #expect(buffer.handleText("i", at: t0, candidates: candidates) == nil)
        #expect(buffer.handleText(";", at: t0, candidates: candidates) == nil)
        #expect(buffer.handleText("d", at: t0, candidates: candidates) == nil)
        let match = buffer.handleText("t", at: t0, candidates: candidates)
        #expect(match == SnippetKeywordMatch(snippetID: "short", keyword: ";dt", backspaceCount: 3))
        #expect(buffer.isEmpty)

        // Longest keyword wins when suffixes overlap (`;;dt` vs `;dt`).
        _ = buffer.handleText(";", at: t0, candidates: candidates)
        _ = buffer.handleText(";", at: t0, candidates: candidates)
        _ = buffer.handleText("d", at: t0, candidates: candidates)
        let longest = buffer.handleText("t", at: t0, candidates: candidates)
        #expect(longest == SnippetKeywordMatch(snippetID: "long", keyword: ";;dt", backspaceCount: 4))

        // Backspace edits the buffer so fixing a typo still expands.
        _ = buffer.handleText(";", at: t0, candidates: candidates)
        _ = buffer.handleText("m", at: t0, candidates: candidates)
        _ = buffer.handleText("x", at: t0, candidates: candidates)
        buffer.handleBackspace(at: t0)
        _ = buffer.handleText("a", at: t0, candidates: candidates)
        _ = buffer.handleText("i", at: t0, candidates: candidates)
        let afterBackspace = buffer.handleText("l", at: t0, candidates: candidates)
        #expect(afterBackspace == SnippetKeywordMatch(snippetID: "email", keyword: ";mail", backspaceCount: 5))

        // Idle timeout clears stale prefix before appending new character.
        _ = buffer.handleText(";", at: t0, candidates: candidates)
        _ = buffer.handleText("d", at: t0.addingTimeInterval(1), candidates: candidates)
        #expect(buffer.handleText("t", at: t0.addingTimeInterval(10), candidates: candidates) == nil)
        #expect(buffer.currentLength == 1)

        // Explicit clear (Esc, arrows, mouse click, app switch, disable) drops everything.
        buffer.clear()
        #expect(buffer.isEmpty)
        #expect(buffer.currentLength == 0)

        // Buffer length never exceeds the longest active keyword.
        for ch in "abcdefghijklmnopqrstuvwxyz" {
            _ = buffer.handleText(String(ch), at: t0, candidates: candidates)
        }
        #expect(buffer.currentLength == 5)
    }

    @Test
    func exclusionPolicyProtectsPasswordManagersSecureInputAndSecureFields() {
        let policy = SnippetExclusionPolicy(excludedBundleIDs: [
            "com.1password.1password",
            "com.bitwarden.desktop",
            "com.apple.Passwords",
            "com.example.CustomVault"
        ])

        // Case-insensitive bundle ID match.
        #expect(policy.isExcluded(bundleID: "COM.1PASSWORD.1PASSWORD", isSecureInputEnabled: false))
        #expect(policy.isExcluded(bundleID: "com.example.customvault", isSecureInputEnabled: false))
        // Built-in macOS SecurityAgent is always excluded.
        #expect(policy.isExcluded(bundleID: "com.apple.SecurityAgent", isSecureInputEnabled: false))
        // macOS Secure Event Input (password fields, sudo, etc.) is always excluded.
        #expect(policy.isExcluded(bundleID: "com.apple.Notes", isSecureInputEnabled: true))
        // Accessibility AXSecureTextField is always excluded.
        #expect(policy.isExcluded(bundleID: "com.apple.Safari", isSecureInputEnabled: false, focusedElementSubrole: "AXSecureTextField"))
        // Normal app without secure input is allowed.
        #expect(!policy.isExcluded(bundleID: "com.apple.Notes", isSecureInputEnabled: false, focusedElementRole: "AXTextArea", focusedElementSubrole: nil))
    }

    @Test func promptsOnceAcrossReferencesAndInsertsLiteralValues() {
        let child = Snippet(name: "Child", content: #"{argument name="客户"} {argument name="类型" options="邮件, 消息"}"#)
        let template = #"{snippet:Child} {argument:客户} {argument name="地址" default="杭州"}{cursor}!"#
        var context = Self.fixedContext()
        let draft = SnippetRenderer.render(template: template, allSnippets: [child], context: context)
        #expect(draft.missingArguments.map(\.name) == ["客户", "类型"])
        #expect(draft.missingArguments.last?.options == ["邮件", "消息"])
        context.arguments = ["客户": "{date}", "类型": "消息"]
        let result = SnippetRenderer.render(template: template, allSnippets: [child], context: context)
        #expect(result.text == "{date} 消息 {date} 杭州!")
        #expect(result.cursorStepsFromEnd == 1)
        #expect(result.missingArguments.isEmpty)
    }

    @Test func dynamicTokensAndInvalidSyntax() {
        var context = Self.fixedContext()
        context.selection = "  Hello world  "
        context.history = [1: "previous", 2: "older"]
        context.uuid = { "id" }
        let result = SnippetRenderer.render(template:
            #"{selection | trim | uppercase} {clipboard offset=1} {clipboard:2} {clipboard offset=8}{day} {date offset="+1d" format="MM/dd"} {time offset="+1h +30m"} {uuid}"#, context: context)
        #expect(result.text == "HELLO WORLD previous older Wednesday 04/16 10:37 id")
        let invalid = #"{selection | unknown} {date offset="bad"} {clipboard:-1} {argument bad=1}"#
        #expect(SnippetRenderer.render(template: invalid, context: context).text == invalid)
    }

    @Test func legacyPinDoesNotChangeOrderingOrContent() throws {
        let old = Snippet(name: "Old", content: "正文", keyword: ";mail", updatedAt: .distantPast)
        var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        legacy["pinned"] = true
        let decoded = try JSONDecoder().decode(Snippet.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(decoded == old && decoded.textStyles == nil)
        let recent = Snippet(name: "Recent", content: "正文")
        #expect(SnippetSearch.search("", in: [decoded, recent]).first?.snippet == recent)
        #expect(SnippetSearch.search("正文", in: [decoded, recent]).first?.snippet == recent)
    }

    @Test func rendersRichTextStylesThroughPlaceholders() {
        let bold = SnippetTextStyle(bold: true)
        let linked = SnippetTextStyle(underline: true, link: "https://example.com")
        let stamped = SnippetTextStyle(italic: true, strikethrough: true)
        let snippet = Snippet(
            name: "Rich",
            content: "Hi {date} there",
            textStyles: [
                SnippetTextStyleRun(location: 0, length: 3, style: bold),
                SnippetTextStyleRun(location: 3, length: 6, style: linked),
                SnippetTextStyleRun(location: 10, length: 5, style: stamped)
            ]
        )
        let result = SnippetRenderer.render(snippet, context: Self.fixedContext())
        #expect(result.text == "Hi 2026-04-15 there")
        #expect(result.styleRuns == [
            SnippetTextStyleRun(location: 0, length: 3, style: bold),
            SnippetTextStyleRun(location: 3, length: 10, style: linked),
            SnippetTextStyleRun(location: 14, length: 5, style: stamped)
        ])
        #expect(SnippetRenderer.render(template: "Hi {date}", context: Self.fixedContext()).styleRuns == nil)
    }
}

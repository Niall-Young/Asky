import Foundation
import Testing
import Contracts
import DirectActions
@testable import Router

@Suite struct RouterTests {
    let router = IntentRouter()

    @Test func emptyInput() {
        #expect(router.route("   ") == .empty)
        #expect(router.askAIResult(for: " ") == nil)
    }

    @Test func terminalOnlyWithExplicitPrefix() {
        #expect(router.route("> ls -la") == .terminal(command: "ls -la"))
        #expect(router.route("ls -la") == .search(query: "ls -la"))
        #expect(router.route(">") == .search(query: ">"))
        #expect(router.route(">pwd") == .search(query: ">pwd"))
        #expect(router.route("> ") == .search(query: ">"))
        #expect(router.route(">\u{3000}pwd") == .terminal(command: "pwd"))
    }

    @Test func calculationBeatsSearch() {
        #expect(router.route("1+2*3") == .calculation(expression: "1+2*3", value: 7))
        #expect(!router.includesSearch(router.route("1+2")))
    }

    @Test func unixTimestamps() throws {
        let zone = try #require(TimeZone(secondsFromGMT: 8 * 3600))
        let local = "2026-12-28 16:00:00"
        for input in ["1798444800", "1798444800000", "1798444800999"] {
            #expect(UnixTimestampConversion(input, timeZone: zone)?.output == local)
            let route = router.route(input)
            guard case .timestamp(let value) = route else { Issue.record("Missing timestamp"); return }
            #expect(!router.includesSearch(route))
            #expect(router.directResults(for: route).first?.primaryAction == .copy(value.output))
        }
        #expect(UnixTimestampConversion(local, timeZone: zone)?.output == "1798444800")
        for input in ["0946684800", "0946684800000", "4102444800", "4102444800000"] {
            #expect(UnixTimestampConversion(input, timeZone: zone) != nil)
        }
        for input in ["0946684799", "4102444801", "4102444800001", "13800138000", "946684800",
                      "123456", "1234567", "12345678", "123456789012", "1798444800+1", "+1798444800",
                      "2026-02-30 12:00:00", "2026-12-28 24:00:00", "2026-12-28"] {
            #expect(UnixTimestampConversion(input, timeZone: zone) == nil)
        }
        #expect(router.route("1798444800+1") == .calculation(expression: "1798444800+1", value: 1798444801))
    }

    @Test func numberGroupingSeparatorInDirectResults() throws {
        let grouped = IntentRouter(useNumberGroupingSeparator: true)
        let calcRoute = grouped.route("1234567 + 1")
        let calcRow = try #require(grouped.directResults(for: calcRoute).first)
        #expect(calcRow.title == "1,234,568")
        #expect(calcRow.primaryAction == .copy("1,234,568"))

        let ungroupedCalcRow = try #require(router.directResults(for: calcRoute).first)
        #expect(ungroupedCalcRow.title == "1234568")
        #expect(ungroupedCalcRow.primaryAction == .copy("1234568"))

        let convRoute = grouped.route("1000 km in m")
        let convRow = try #require(grouped.directResults(for: convRoute).first)
        #expect(convRow.title == "1,000,000 m")
        #expect(convRow.primaryAction == .copy("1,000,000"))
        #expect(convRow.subtitle.contains("1,000 km = 1,000,000 m"))

        let ungroupedConvRow = try #require(router.directResults(for: convRoute).first)
        #expect(ungroupedConvRow.title == "1000000 m")
        #expect(ungroupedConvRow.primaryAction == .copy("1000000"))
    }

    @Test(arguments: ["(12-1)*3", "(12–1)*3", "(12−1)×3", "（１２－１）＊３"])
    func parenthesizedCalculationKeepsOriginalExpression(_ expression: String) throws {
        let route = router.route(expression)
        #expect(route == .calculation(expression: expression, value: 33))
        #expect(!router.includesSearch(route))
        let result = try #require(router.directResults(for: route).first)
        #expect(result.source == .calculator)
        #expect(result.subtitle == expression)
        #expect(result.primaryAction == .copy("33"))
    }

    @Test(arguments: ["【 (12-12) +1】*12", "[(12-12)+1]*12", "{(12-12)+1}*12"])
    func nestedGroupingRoutesToCalculator(_ expression: String) throws {
        let route = router.route(expression)
        #expect(route == .calculation(expression: expression, value: 12))
        #expect(!router.includesSearch(route))
        let result = try #require(router.directResults(for: route).first)
        #expect(result.subtitle == expression)
        #expect(result.primaryAction == .copy("12"))
    }

    @Test func conversionAndCurrency() {
        if case .conversion(let c) = router.route("10 km mi") {
            #expect(abs(c.value - 6.21371) < 0.001)
        } else { Issue.record("expected conversion") }
        if case .currency(let q) = router.route("100 usd to cny") {
            #expect(q.from == "USD" && q.to == "CNY" && q.amount == 100)
        } else { Issue.record("expected currency") }
    }

    @Test func coldRoutingDefersOnlyZoneLookup() {
        #expect(router.route("pr", includeTimeZone: false) == .search(query: "pr"))
        #expect(router.route("1+2", includeTimeZone: false) == router.route("1+2"))
        #expect(router.route("UTC 8", includeTimeZone: false) == .search(query: "UTC 8"))
        #expect(TimeZoneConverter.isEntryKeyword("World Clock"))
        #expect(TimeZoneConverter.isEntryKeyword("时区"))
        #expect(!TimeZoneConverter.isEntryKeyword("project"))
    }

    @Test func timeZoneAndCustomDefaults() {
        if case .timeZone(let q) = router.route("UTC 8") {
            #expect(q.source.identifier == "UTC" && q.target.identifier == "Asia/Shanghai" && q.hour == 8 && q.minute == 0)
            #expect(!router.includesSearch(.timeZone(q)))
            let rows = router.directResults(for: .timeZone(q))
            #expect(rows.first?.source == .timeZone)
            #expect(rows.first?.target.identifier == "Asia/Shanghai")
        } else { Issue.record("expected timezone") }

        let custom = IntentRouter(defaultCurrencyCode: "JPY", defaultTimeZoneIdentifier: "America/New_York")
        if case .currency(let cq) = custom.route("10 USD") {
            #expect(cq.to == "JPY")
        } else { Issue.record("expected currency with custom default") }
        if case .timeZone(let tz) = custom.route("UTC 8") {
            #expect(tz.target.identifier == "America/New_York")
        } else { Issue.record("expected timezone with custom default") }
    }

    @Test func keywordRoute() {
        guard case .keyword(let cmd, let q) = router.route("go swift testing") else {
            Issue.record("expected keyword"); return
        }
        #expect(cmd.keyword == "go" && q == "swift testing")
        let rows = router.directResults(for: .keyword(cmd, query: q))
        #expect(rows.first?.target.identifier.contains("swift%20testing") == true)
    }

    @Test(arguments: ["yt", "dy", "tb", "jd", "bl", "gh", "bd", "hb", "zh", "xhs", "wb", "x"])
    func builtInSiteSearchCarriesEncodedQuery(_ keyword: String) throws {
        let query = "中文 & + # / ?"
        var state = LauncherInputState()
        state.edit("\(keyword.uppercased()) ", keywords: KeywordRegistry())
        #expect(state.command?.keyword == keyword)
        #expect(state.text.isEmpty)
        state.edit(query, keywords: KeywordRegistry())
        guard case .keyword(let command, let routedQuery) = router.route(state.rawQuery) else {
            Issue.record("expected site search command"); return
        }
        #expect(routedQuery == query)
        let row = try #require(router.directResults(for: .keyword(command, query: routedQuery)).first)
        let url = try #require(URL(string: row.target.identifier))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let destinations: [String: (String, String)] = [
            "yt": ("www.youtube.com", "search_query"), "tb": ("s.taobao.com", "q"),
            "jd": ("search.jd.com", "keyword"), "bl": ("search.bilibili.com", "keyword"),
            "gh": ("github.com", "q"), "bd": ("www.baidu.com", "wd"),
            "hb": ("huaban.com", "q"), "zh": ("www.zhihu.com", "q"),
            "xhs": ("www.xiaohongshu.com", "keyword"), "wb": ("s.weibo.com", "q"), "x": ("x.com", "q"),
        ]
        if keyword == "dy" {
            #expect(url.host == "www.douyin.com")
            #expect(components.percentEncodedPath.removingPercentEncoding == "/search/" + query)
            #expect(components.percentEncodedPath.contains("%2F"))
            #expect(components.query == nil)
        } else {
            let destination = try #require(destinations[keyword])
            #expect(url.host == destination.0)
            let expectedItems = (keyword == "zh" ? [URLQueryItem(name: "type", value: "content")] : [])
                + [URLQueryItem(name: destination.1, value: query)]
            #expect(components.queryItems == expectedItems)
        }
        #expect(components.fragment == nil)
        #expect(row.actions == [.openURL(url)])
    }

    @Test func commandInputRequiresCompletedTokenAndPreservesEmptyScope() {
        let registry = KeywordRegistry()
        #expect(registry.matchInput("go") == nil)
        #expect(registry.matchInput("google query") == nil)
        #expect(registry.matchInput("GO ")?.0.keyword == "go")
        #expect(registry.matchInput("go ")?.1 == "")
        #expect(registry.match("go ") == nil)
        #expect(registry.matchInput("go Who ")?.1 == "Who ")
        #expect(registry.match("go Who ")?.1 == "Who")
        #expect(registry.matchInput(" go Who is fantuan?")?.1 == "Who is fantuan?")
        let custom = KeywordRegistry(triggerKeywords: ["go": "saf"])
        #expect(custom.matchInput("saf Who is fantuan?")?.0.name == "Google 搜索")
        #expect(custom.matchInput("saf Who is fantuan?")?.1 == "Who is fantuan?")
    }

    @Test func plainTextIsSearchWithAskAIAction() {
        #expect(router.route("Safari") == .search(query: "Safari"))
        let ai = router.askAIResult(for: "Safari")
        #expect(ai?.source == .askAI)
        #expect(ai?.actions == [.askAI(prompt: "Safari")])
        #expect(ai?.subtitle == "")
    }

    @Test(arguments: ["帮我梳理一下日程", "帮我安排明天下午的工作", "请问明天有什么安排", "怎么安排今天的工作", "今天有会议吗？", "help me plan my day", "How can I organize my calendar?"])
    func conversationalRequestsPrepareAIAction(_ prompt: String) {
        let route = router.route(prompt)
        #expect(route == .conversation(prompt: prompt))
        #expect(!router.includesSearch(route))
        let rows = router.directResults(for: route)
        #expect(rows.count == 1)
        #expect(rows.first?.source == .askAI)
        #expect(rows.first?.primaryAction == .askAI(prompt: prompt))
    }

    @Test(arguments: ["日程", "日程安排.pdf", "Calendar", "kimi", "Safari", "https://example.com/help", "ls -la"])
    func namesAndFragmentsStayLocal(_ query: String) {
        #expect(router.route(query) == .search(query: query))
    }

    @Test func explicitCommandsTakePriorityOverConversation() {
        guard case .keyword(_, let query) = router.route("go 帮我梳理一下日程") else {
            Issue.record("explicit keyword must win"); return
        }
        #expect(query == "帮我梳理一下日程")
        #expect(router.route("> explain command") == .terminal(command: "explain command"))
        let custom = IntentRouter(keywords: KeywordRegistry(triggerKeywords: ["go": "please"]))
        guard case .keyword = custom.route("please help me plan") else {
            Issue.record("renamed built-in keyword must win"); return
        }
    }
}

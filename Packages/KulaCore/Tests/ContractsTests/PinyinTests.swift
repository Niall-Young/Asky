import Testing
import Contracts

@Suite struct PinyinTests {
    @Test func fullPinyinInitialsAndMixedMatching() throws {
        let exact = try #require(PinyinMatcher.score("weixin", in: "微信"))
        let spaced = try #require(PinyinMatcher.score("wei xin", in: "微信"))
        let upper = try #require(PinyinMatcher.score("WEIXIN", in: "微信"))
        let prefixFull = try #require(PinyinMatcher.score("weixin", in: "微信读书"))
        let partialLast = try #require(PinyinMatcher.score("weix", in: "微信"))
        let initialsExact = try #require(PinyinMatcher.score("wx", in: "微信"))
        let initialsPrefix = try #require(PinyinMatcher.score("wx", in: "微信读书"))
        let subFull = try #require(PinyinMatcher.score("weixin", in: "企业微信"))
        let subInitials = try #require(PinyinMatcher.score("wx", in: "企业微信"))

        #expect(exact == spaced)
        #expect(exact == upper)
        #expect(exact > prefixFull)
        #expect(prefixFull > partialLast)
        #expect(partialLast > initialsExact)
        #expect(initialsExact > initialsPrefix)
        #expect(initialsPrefix > subFull)
        #expect(subFull > subInitials)

        #expect(PinyinMatcher.matches("qiyewx", in: "企业微信"))
        #expect(PinyinMatcher.matches("qywx", in: "企业微信"))
        #expect(PinyinMatcher.matches("qqyinyue", in: "QQ音乐"))
        #expect(PinyinMatcher.matches("qqyy", in: "QQ音乐"))
        #expect(PinyinMatcher.matches("vscodechajian", in: "VSCode插件"))
    }

    @Test func polyphonicAndUmlautReadings() {
        #expect(PinyinMatcher.matches("wangyiyunyinyue", in: "网易云音乐"))
        #expect(PinyinMatcher.matches("wyyyy", in: "网易云音乐"))
        #expect(PinyinMatcher.matches("zhaoshangyinhang", in: "招商银行"))
        #expect(PinyinMatcher.matches("chongqing", in: "重庆"))
        #expect(PinyinMatcher.matches("lvxing", in: "旅行"))
        #expect(PinyinMatcher.matches("luxing", in: "旅行"))
        #expect(PinyinMatcher.matches("lvcha", in: "绿茶"))
    }

    @Test func avoidsSyllableInternalFalsePositivesAndHomophones() {
        #expect(PinyinMatcher.score("in", in: "微信") == nil)
        #expect(PinyinMatcher.score("ei", in: "微信") == nil)
        #expect(PinyinMatcher.score("ex", in: "微信") == nil)
        #expect(PinyinMatcher.score("safari", in: "微信") == nil)
        // Queries containing Hanzi must not match homophones via Pinyin.
        #expect(PinyinMatcher.score("微", in: "唯品会") == nil)
        // Pure ASCII candidates produce no Pinyin candidate.
        #expect(PinyinCandidate("Safari") == nil)
    }

    @Test func commandNameMatcherAvoidsShortPrefixHijack() {
        #expect(PinyinMatcher.matchesCommandName("jiantieban", in: "剪贴板"))
        #expect(PinyinMatcher.matchesCommandName("jtb", in: "剪贴板"))
        #expect(PinyinMatcher.matchesCommandName("pingmuquse", in: "屏幕取色"))
        #expect(PinyinMatcher.matchesCommandName("wenjian", in: "文件"))

        #expect(!PinyinMatcher.matchesCommandName("w", in: "文件"))
        #expect(!PinyinMatcher.matchesCommandName("we", in: "文件"))
        #expect(!PinyinMatcher.matchesCommandName("weixin", in: "文件"))
        #expect(!PinyinMatcher.matchesCommandName("s", in: "搜索指令"))
        #expect(!PinyinMatcher.matchesCommandName("sa", in: "搜索指令"))
        #expect(!PinyinMatcher.matchesCommandName("safari", in: "搜索指令"))
    }

    @Test func preparedBooleanMatchAndLargeInputBound() throws {
        PinyinMatcher.prewarm()
        let query = try #require(PinyinMatcher.normalizeQuery("wx"))
        let candidate = try #require(PinyinCandidate("企业微信"))
        #expect(PinyinMatcher.matches(queryBytes: query, in: candidate))
        let nonMatch = try #require(PinyinMatcher.normalizeQuery("zfb"))
        #expect(!PinyinMatcher.matches(queryBytes: nonMatch, in: candidate))

        // Huge text must stay bounded without dropping early matches.
        let large = "微信 " + String(repeating: "普通文本内容", count: 5000)
        let bounded = try #require(PinyinCandidate(large, maxSegments: 64))
        #expect(PinyinMatcher.matches(queryBytes: query, in: bounded))
    }
}

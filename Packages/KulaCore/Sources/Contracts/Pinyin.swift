import Foundation
import os

/// Pre-tokenized Pinyin representation of a candidate string containing at least one Han character.
public struct PinyinCandidate: Sendable, Equatable {
    struct Segment: Sendable, Equatable {
        /// Lowercased ASCII byte readings for this segment (multiple for polyphonic Hanzi or `ü`/`v`).
        let readings: [[UInt8]]
        let isHan: Bool
    }

    let segments: [Segment]

    public init?(_ text: String, maxSegments: Int = 2048) {
        let maxScalars = maxSegments * 4
        let source: String
        if text.utf8.count > maxScalars {
            source = String(text.unicodeScalars.prefix(maxScalars))
        } else {
            source = text
        }
        guard PinyinMatcher.containsHan(source) else { return nil }
        let folded = source.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        var built: [Segment] = []
        built.reserveCapacity(min(folded.unicodeScalars.count, maxSegments))
        var asciiRun: [UInt8] = []

        func flushASCII() {
            guard !asciiRun.isEmpty, built.count < maxSegments else {
                asciiRun.removeAll(keepingCapacity: true)
                return
            }
            built.append(Segment(readings: [asciiRun], isHan: false))
            asciiRun.removeAll(keepingCapacity: true)
        }

        for scalar in folded.unicodeScalars {
            if built.count >= maxSegments { break }
            if PinyinMatcher.isHan(scalar) {
                flushASCII()
                guard built.count < maxSegments else { break }
                let readings = PinyinMatcher.readings(for: scalar)
                if !readings.isEmpty {
                    built.append(Segment(readings: readings, isHan: true))
                }
            } else if scalar.isASCII, let byte = UInt8(exactly: scalar.value),
                      PinyinMatcher.isASCIIAlphanumeric(byte) {
                asciiRun.append(byte)
            } else {
                flushASCII()
            }
        }
        flushASCII()

        guard !built.isEmpty else { return nil }
        self.segments = built
    }
}

/// Syllable-aware Chinese Pinyin matcher with per-character ICU transliteration caching.
///
/// Supports:
/// - Full Pinyin (`weixin` -> `微信`, `wangyiyunyinyue` -> `网易云音乐`)
/// - Initials / 首字母 (`wx` -> `微信`, `wyyyy` -> `网易云音乐`, `qywx` -> `企业微信`)
/// - Prefix and mixed full + initials (`weix` -> `微信`, `qiyewx` -> `企业微信`)
/// - Mixed ASCII + Chinese (`qqyy` / `qqyinyue` -> `QQ音乐`)
/// - Space/apostrophe separated Pinyin (`wei xin` -> `微信`, `xi'an` -> `西安`)
/// - `ü`/`v` equivalence (`lvxing` / `luxing` -> `旅行`)
/// - Common polyphonic characters (`音乐` -> `yinyue`/`yinle`, `银行` -> `yinhang`/`yinxing`, `重庆` -> `chongqing`/`zhongqing`)
public enum PinyinMatcher {
    public struct MatchResult: Sendable, Equatable {
        public let score: Double
        public let startsAtBeginning: Bool
        public let reachesEnd: Bool
        public let allFullSyllables: Bool
    }

    private static let scalarCache = OSAllocatedUnfairLock<[Unicode.Scalar: [[UInt8]]]>(initialState: [:])

    /// High-frequency polyphonic characters whose alternate reading differs in base spelling
    /// from ICU's default `mandarinToLatin` output.
    private static let polyphonicReadings: [Unicode.Scalar: [String]] = [
        "乐": ["yue", "le"],
        "行": ["hang", "xing"],
        "重": ["chong", "zhong"],
        "长": ["chang", "zhang"],
        "调": ["tiao", "diao"],
        "会": ["hui", "kuai"],
        "单": ["dan", "shan"],
        "解": ["jie", "xie"],
        "觉": ["jue", "jiao"],
        "藏": ["cang", "zang"],
        "弹": ["tan", "dan"],
        "校": ["xiao", "jiao"],
        "率": ["lv", "lu", "shuai"],
        "传": ["chuan", "zhuan"],
        "还": ["hai", "huan"],
        "秘": ["mi", "bi"],
        "模": ["mo", "mu"],
        "奇": ["qi", "ji"],
        "省": ["sheng", "xing"],
        "宿": ["su", "xiu"],
        "朝": ["chao", "zhao"],
        "都": ["dou", "du"],
        "降": ["jiang", "xiang"],
        "卡": ["ka", "qia"],
        "屏": ["ping", "bing"],
        "系": ["xi", "ji"],
        "血": ["xue", "xie"],
        "折": ["zhe", "she"],
        "区": ["qu", "ou"],
        "厦": ["sha", "xia"],
        "曾": ["ceng", "zeng"],
        "查": ["cha", "zha"],
        "盛": ["sheng", "cheng"],
        "员": ["yuan", "yun"],
        "角": ["jiao", "jue"],
        "着": ["zhe", "zhao", "zhuo"],
        "给": ["gei", "ji"],
        "落": ["luo", "la"],
        "没": ["mei", "mo"],
        "泊": ["bo", "po"],
        "塞": ["sai", "se"],
        "说": ["shuo", "shui"],
        "称": ["cheng", "chen"],
        "度": ["du", "duo"],
        "数": ["shu", "shuo"],
        "便": ["bian", "pian"],
        "和": ["he", "huo"],
        "参": ["can", "shen"],
        "差": ["cha", "chai"],
        "圈": ["quan", "juan"],
        "强": ["qiang", "jiang"],
        "仇": ["chou", "qiu"],
        "朴": ["pu", "piao"],
        "爪": ["zhua", "zhao"],
    ]

    public static func containsHan(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isHan)
    }

    static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF,     // CJK Unified Ideographs
             0x3400...0x4DBF,     // CJK Unified Ideographs Extension A
             0x20000...0x2A6DF,   // Extension B
             0x2A700...0x2B73F,   // Extension C
             0x2B740...0x2B81F,   // Extension D
             0x2B820...0x2CEAF,   // Extension E
             0x2CEB0...0x2EBEF,   // Extension F
             0x30000...0x3134F,   // Extension G
             0xF900...0xFAFF,     // CJK Compatibility Ideographs
             0x2F800...0x2FA1F:   // CJK Compatibility Ideographs Supplement
            return true
        default:
            return false
        }
    }

    static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x30 && byte <= 0x39)
    }

    private static func isASCIILetter(_ byte: UInt8) -> Bool {
        byte >= 0x61 && byte <= 0x7A
    }

    /// Converts a query to compact lowercase ASCII bytes for Pinyin matching.
    /// Returns `nil` when the query contains Han characters (to avoid matching homophones),
    /// contains non-alphanumeric characters (other than whitespace / `'`), or has no ASCII letters.
    public static func normalizeQuery(_ query: String) -> [UInt8]? {
        guard !query.isEmpty, !containsHan(query) else { return nil }
        let folded = query.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(folded.utf8.count)
        var hasLetter = false
        for scalar in folded.unicodeScalars {
            if scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" || scalar == "'" || scalar == "’" {
                continue
            }
            guard scalar.isASCII, let byte = UInt8(exactly: scalar.value), isASCIIAlphanumeric(byte) else {
                return nil
            }
            if isASCIILetter(byte) { hasLetter = true }
            bytes.append(byte)
        }
        return hasLetter && !bytes.isEmpty ? bytes : nil
    }

    /// Returns a score in `0.55...0.95` when `query` matches `text` by Pinyin, or `nil` otherwise.
    public static func score(_ query: String, in text: String) -> Double? {
        guard let queryBytes = normalizeQuery(query),
              let candidate = PinyinCandidate(text) else { return nil }
        return match(queryBytes: queryBytes, in: candidate)?.score
    }

    /// Returns a score in `0.55...0.95` when `queryBytes` matches a prepared `PinyinCandidate`.
    public static func score(queryBytes: [UInt8], in candidate: PinyinCandidate) -> Double? {
        match(queryBytes: queryBytes, in: candidate)?.score
    }

    /// Convenience boolean Pinyin match for filtering lists (windows, clipboard, folders, settings).
    public static func matches(_ query: String, in text: String) -> Bool {
        guard let queryBytes = normalizeQuery(query),
              let candidate = PinyinCandidate(text) else { return false }
        return matches(queryBytes: queryBytes, in: candidate)
    }

    /// Short-circuiting boolean Pinyin match against a prepared candidate.
    public static func matches(queryBytes: [UInt8], in candidate: PinyinCandidate) -> Bool {
        guard !queryBytes.isEmpty else { return false }
        let segments = candidate.segments
        let segCount = segments.count
        let qCount = queryBytes.count
        let firstByte = queryBytes[0]
        for startSeg in 0..<segCount {
            guard segments[startSeg].readings.contains(where: { $0.first == firstByte }) else { continue }
            if matchAnyFrom(startSeg: startSeg, segments: segments, queryBytes: queryBytes, qCount: qCount) {
                return true
            }
        }
        return false
    }

    /// Warms ICU's Mandarin-to-Latin transliterator off the main thread so the first search never stalls.
    public static func prewarm() {
        _ = readings(for: "中")
    }

    /// Stricter Pinyin matcher for built-in launcher category commands so short ASCII prefixes
    /// (e.g. `w`, `we`, `s`) do not hijack normal app or web searches.
    public static func matchesCommandName(_ query: String, in text: String) -> Bool {
        guard let queryBytes = normalizeQuery(query), queryBytes.count >= 2,
              let candidate = PinyinCandidate(text) else { return false }
        return matchesCommandName(queryBytes: queryBytes, in: candidate)
    }

    public static func matchesCommandName(queryBytes: [UInt8], in candidate: PinyinCandidate) -> Bool {
        guard queryBytes.count >= 2,
              let result = match(queryBytes: queryBytes, in: candidate),
              result.startsAtBeginning else { return false }
        if result.allFullSyllables { return true }
        return result.reachesEnd && queryBytes.count >= 3
    }

    public static func match(queryBytes: [UInt8], in candidate: PinyinCandidate) -> MatchResult? {
        guard !queryBytes.isEmpty else { return nil }
        let segments = candidate.segments
        let segCount = segments.count
        let qCount = queryBytes.count
        let firstByte = queryBytes[0]
        var best: MatchResult?

        for startSeg in 0..<segCount {
            // Fast skip: first segment must have a reading starting with queryBytes[0].
            guard segments[startSeg].readings.contains(where: { $0.first == firstByte }) else { continue }
            if let result = matchFrom(startSeg: startSeg, segments: segments, queryBytes: queryBytes, qCount: qCount) {
                if best == nil || result.score > best!.score {
                    best = result
                    if result.score >= 0.95 { return result }
                }
            }
        }
        return best
    }

    private static func matchFrom(startSeg: Int, segments: [PinyinCandidate.Segment],
                                  queryBytes: [UInt8], qCount: Int) -> MatchResult? {
        let segCount = segments.count
        let startsAtBeginning = (startSeg == 0)
        // Memoize dead states: state key = (seg - startSeg) * (qCount + 1) + qPos, bit 0/1 for allFull.
        let maxSteps = segCount - startSeg + 1
        var visited = Set<Int>()
        var best: MatchResult?

        func record(endSeg: Int, allFull: Bool, allFullBeforeLast: Bool, partialLast: Bool) {
            let reachesEnd = (endSeg == segCount)
            let s: Double
            if startsAtBeginning {
                if allFull {
                    s = reachesEnd ? 0.95 : 0.88
                } else if allFullBeforeLast && partialLast {
                    s = 0.85
                } else {
                    s = reachesEnd ? 0.82 : 0.75
                }
            } else {
                if allFull {
                    s = 0.65
                } else if allFullBeforeLast && partialLast {
                    s = 0.60
                } else {
                    s = 0.55
                }
            }
            let candidateResult = MatchResult(
                score: s,
                startsAtBeginning: startsAtBeginning,
                reachesEnd: reachesEnd,
                allFullSyllables: allFull
            )
            if best == nil || candidateResult.score > best!.score {
                best = candidateResult
            }
        }

        func dfs(seg: Int, qPos: Int, allFull: Bool) {
            if qPos == qCount {
                record(endSeg: seg, allFull: allFull, allFullBeforeLast: allFull, partialLast: false)
                return
            }
            guard seg < segCount else { return }
            let stateKey = (((seg - startSeg) * (qCount + 1)) + qPos) * 2 + (allFull ? 1 : 0)
            guard visited.insert(stateKey).inserted else { return }

            let remaining = qCount - qPos
            let targetFirst = queryBytes[qPos]
            for reading in segments[seg].readings {
                guard !reading.isEmpty, reading[0] == targetFirst else { continue }
                let rCount = reading.count
                // 1. Full syllable / segment match.
                if remaining >= rCount, matchesPrefix(queryBytes, at: qPos, reading: reading, length: rCount) {
                    dfs(seg: seg + 1, qPos: qPos + rCount, allFull: allFull)
                }
                // 2. Partial prefix of the final segment (e.g. "weix" or "weixi" for "weixin").
                if remaining < rCount, matchesPrefix(queryBytes, at: qPos, reading: reading, length: remaining) {
                    record(endSeg: seg + 1, allFull: false, allFullBeforeLast: allFull, partialLast: true)
                }
                // 3. Initial-only match (e.g. "wx" for "weixin", "qiyewx" for "qiyeweixin").
                if rCount > 1 && remaining > 1 {
                    dfs(seg: seg + 1, qPos: qPos + 1, allFull: false)
                }
            }
        }

        if maxSteps > 0 {
            dfs(seg: startSeg, qPos: 0, allFull: true)
        }
        return best
    }

    private static func matchAnyFrom(startSeg: Int, segments: [PinyinCandidate.Segment],
                                     queryBytes: [UInt8], qCount: Int) -> Bool {
        let segCount = segments.count
        var visited = Set<Int>()

        func dfs(seg: Int, qPos: Int) -> Bool {
            if qPos == qCount { return true }
            guard seg < segCount else { return false }
            let stateKey = (seg - startSeg) * (qCount + 1) + qPos
            guard visited.insert(stateKey).inserted else { return false }

            let remaining = qCount - qPos
            let targetFirst = queryBytes[qPos]
            for reading in segments[seg].readings {
                guard !reading.isEmpty, reading[0] == targetFirst else { continue }
                let rCount = reading.count
                if remaining >= rCount, matchesPrefix(queryBytes, at: qPos, reading: reading, length: rCount) {
                    if dfs(seg: seg + 1, qPos: qPos + rCount) { return true }
                }
                if remaining < rCount, matchesPrefix(queryBytes, at: qPos, reading: reading, length: remaining) {
                    return true
                }
                if rCount > 1 && remaining > 1 {
                    if dfs(seg: seg + 1, qPos: qPos + 1) { return true }
                }
            }
            return false
        }

        return dfs(seg: startSeg, qPos: 0)
    }

    private static func matchesPrefix(_ query: [UInt8], at offset: Int, reading: [UInt8], length: Int) -> Bool {
        for i in 0..<length where query[offset + i] != reading[i] {
            return false
        }
        return true
    }

    static func readings(for scalar: Unicode.Scalar) -> [[UInt8]] {
        if let cached = scalarCache.withLock({ $0[scalar] }) {
            return cached
        }
        var results: [String] = []
        let source = String(scalar)
        if let latin = source.applyingTransform(.mandarinToLatin, reverse: false) {
            let hasUmlautU = latin.unicodeScalars.contains { s in
                // Precomposed ü / ǖ / ǘ / ǚ / ǜ or combining diaeresis (U+0308).
                switch s.value {
                case 0x00FC, 0x01D6, 0x01D8, 0x01DA, 0x01DC, 0x0308: return true
                default: return false
                }
            }
            let stripped = (latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin)
                .lowercased()
                .filter { $0.isASCII && $0.isLetter }
            if !stripped.isEmpty {
                results.append(stripped)
                if hasUmlautU && stripped.contains("u") {
                    results.append(stripped.replacingOccurrences(of: "u", with: "v"))
                }
            }
        }
        if let extras = polyphonicReadings[scalar] {
            for extra in extras where !results.contains(extra) {
                results.append(extra)
            }
        }
        let byteReadings = results.map { Array($0.utf8) }
        scalarCache.withLock { $0[scalar] = byteReadings }
        return byteReadings
    }
}

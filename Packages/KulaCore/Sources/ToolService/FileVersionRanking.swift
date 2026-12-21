import Contracts
import Foundation
import LocalStore

/// Parsed version family metadata for designer/document iterations (e.g. `首页_V4.fig`, `user-doc-v0.3.html`).
public struct ParsedFileVersion: Sendable, Equatable {
    public let stem: String
    public let fileExtension: String
    public let familyKey: String
    public let versionTuple: [Int]
    public let isFinalTag: Bool

    public init(stem: String, fileExtension: String, versionTuple: [Int], isFinalTag: Bool) {
        self.stem = stem
        self.fileExtension = fileExtension
        self.familyKey = "\(stem)|\(fileExtension)"
        self.versionTuple = versionTuple
        self.isFinalTag = isFinalTag
    }
}

/// Fast, regex-free filename version suffix parser designed to run on small top-K candidate pools.
public enum FileVersionParser {
    private static let separators: Set<Character> = [" ", "-", "_", "."]
    private static let finalTags: [String] = ["final", "最终版", "终稿", "定稿"]

    public static func parse(_ rawFileName: String, isDirectory: Bool = false) -> ParsedFileVersion? {
        let folded = fold(rawFileName)
        guard !folded.isEmpty else { return nil }

        let (base, ext) = splitExtension(folded, isDirectory: isDirectory)
        guard !base.isEmpty else { return nil }

        var working = trimTrailingWhitespace(base)
        var isFinalTag = false
        var versionTuple: [Int]?

        // Strip trailing final tag if present (e.g. `poster_v3_final` or `方案_最终版2`).
        if let stripped = stripTrailingFinalTag(working) {
            working = stripped.remaining
            isFinalTag = true
            if let trailingNum = stripped.trailingNumber {
                versionTuple = [trailingNum]
            }
        }

        // Strip primary version token (v1 / v0.3 / ver2 / 第3版 / YYYYMMDD / trailing separator number).
        if let parsed = stripVersionToken(working) {
            working = parsed.remaining
            versionTuple = parsed.version
        }

        // Handle `poster_final_v2` where final sits before the version token.
        if !isFinalTag, let stripped = stripTrailingFinalTag(working) {
            working = stripped.remaining
            isFinalTag = true
        }

        guard versionTuple != nil || isFinalTag else { return nil }

        let stem = trimTrailingSeparators(working)
        guard !stem.isEmpty else { return nil }

        return ParsedFileVersion(
            stem: stem,
            fileExtension: ext,
            versionTuple: versionTuple ?? [],
            isFinalTag: isFinalTag
        )
    }

    /// True when the user's query specifies tokens beyond the shared family stem
    /// (for instance typing `user-doc-v0.1` or `海报 v2`), disabling family supersede suppression.
    public static func querySpecifiesBeyondStem(_ rawQuery: String, stem: String) -> Bool {
        let query = fold(rawQuery)
        guard !query.isEmpty else { return false }
        if stem.contains(query) { return false }
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        if terms.count > 1, terms.allSatisfy({ stem.contains($0) }) {
            return false
        }
        return true
    }

    static func compareVersionTuples(_ lhs: [Int], _ rhs: [Int]) -> Int {
        let count = max(lhs.count, rhs.count)
        for i in 0..<count {
            let l = i < lhs.count ? lhs[i] : 0
            let r = i < rhs.count ? rhs[i] : 0
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }

    private static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Splits a real file extension while keeping numeric suffixes like `user-doc-v0.3` intact.
    private static func splitExtension(_ folded: String, isDirectory: Bool) -> (base: String, ext: String) {
        guard !isDirectory, let dot = folded.lastIndex(of: "."), dot != folded.startIndex else {
            return (folded, "")
        }
        let ext = String(folded[folded.index(after: dot)...])
        guard !ext.isEmpty, ext.count <= 12,
              ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              ext.contains(where: \.isLetter) else {
            return (folded, "")
        }
        return (String(folded[..<dot]), ext)
    }

    private static func trimTrailingWhitespace(_ text: String) -> String {
        var result = text
        while let last = result.last, last.isWhitespace { result.removeLast() }
        return result
    }

    private static func trimTrailingSeparators(_ text: String) -> String {
        var result = text
        while let last = result.last, separators.contains(last) { result.removeLast() }
        return result
    }

    private static func stripTrailingFinalTag(_ text: String) -> (remaining: String, trailingNumber: Int?)? {
        let working = trimTrailingSeparators(text)
        var trailingNumber: Int?

        // Optional small number after final tag, e.g. `final2`, `最终版 2`.
        if let (withoutNum, digits) = stripTrailingDigits(working), digits.count <= 3, let num = Int(digits) {
            let trimmedBeforeNum = trimTrailingSeparators(withoutNum)
            for tag in finalTags where trimmedBeforeNum.hasSuffix(tag) {
                let candidate = String(trimmedBeforeNum.dropLast(tag.count))
                if isValidTagBoundary(before: candidate, tag: tag) {
                    return (trimTrailingSeparators(candidate), num)
                }
            }
        }

        for tag in finalTags where working.hasSuffix(tag) {
            let candidate = String(working.dropLast(tag.count))
            if isValidTagBoundary(before: candidate, tag: tag) {
                trailingNumber = nil
                return (trimTrailingSeparators(candidate), trailingNumber)
            }
        }
        return nil
    }

    private static func isValidTagBoundary(before prefix: String, tag: String) -> Bool {
        guard !prefix.isEmpty else { return false }
        guard let last = prefix.last else { return false }
        if separators.contains(last) || last == "(" || last == "[" { return true }
        // Chinese tags like `首页最终版` often attach directly without a separator.
        return !tag.allSatisfy(\.isASCII) || !last.isASCII
    }

    private static func stripVersionToken(_ text: String) -> (remaining: String, version: [Int])? {
        let trimmed = trimTrailingWhitespace(text)
        guard !trimmed.isEmpty else { return nil }

        // 1. Parenthesized copy/version index: `设计稿 (2)` or `设计稿(3)`.
        if trimmed.hasSuffix(")"), let open = trimmed.lastIndex(of: "("), open > trimmed.startIndex {
            let inside = trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)]
            if !inside.isEmpty, inside.count <= 3, inside.allSatisfy(\.isASCII), inside.allSatisfy(\.isNumber),
               let num = Int(inside) {
                let before = trimTrailingSeparators(String(trimmed[..<open]))
                if !before.isEmpty { return (before, [num]) }
            }
        }

        // 2. Chinese iteration suffix: `第3版`, `第12稿`.
        if let last = trimmed.last, last == "版" || last == "稿" {
            let withoutUnit = String(trimmed.dropLast())
            if let (beforeDigits, digits) = stripTrailingDigits(withoutUnit),
               digits.count <= 4, let num = Int(digits), beforeDigits.hasSuffix("第") {
                let before = trimTrailingSeparators(String(beforeDigits.dropLast()))
                if !before.isEmpty { return (before, [num]) }
            }
        }

        // 3. Explicit dashed/underscored date suffix: `YYYY-MM-DD` or `YYYY_MM_DD`.
        if let dateParsed = stripDelimitedDateSuffix(trimmed) {
            return dateParsed
        }

        // 4. Dotted version numbers with `v` / `ver` / `version` / `版本` prefix: `v0.3`, `V4`, `ver2.1`, `版本2`.
        if let dotted = stripDottedVersionNumber(trimmed) {
            let prefix = dotted.beforeNumber
            let tuple = dotted.tuple
            if let matched = matchVersionPrefix(prefix) {
                return (matched, tuple)
            }
            // 5. Compact 8-digit date suffix after separator: `20261221`.
            if tuple.count == 1, dotted.rawToken.count == 8,
               let dateTuple = parseCompactDate(dotted.rawToken),
               let last = prefix.last, separators.contains(last) {
                let before = trimTrailingSeparators(prefix)
                if !before.isEmpty { return (before, dateTuple) }
            }
            // 6. Plain separator + small number: `poster_2`, `doc-3`.
            if tuple.count == 1, dotted.rawToken.count <= 3,
               let last = prefix.last, last == "_" || last == "-" || last == " " {
                let before = trimTrailingSeparators(prefix)
                if !before.isEmpty { return (before, tuple) }
            }
        }

        return nil
    }

    private static func stripTrailingDigits(_ text: String) -> (before: String, digits: String)? {
        var idx = text.endIndex
        while idx > text.startIndex {
            let prev = text.index(before: idx)
            let ch = text[prev]
            if ch.isASCII && ch.isNumber {
                idx = prev
            } else {
                break
            }
        }
        guard idx < text.endIndex else { return nil }
        return (String(text[..<idx]), String(text[idx...]))
    }

    private static func stripDottedVersionNumber(_ text: String) -> (beforeNumber: String, rawToken: String, tuple: [Int])? {
        var idx = text.endIndex
        while idx > text.startIndex {
            let prev = text.index(before: idx)
            let ch = text[prev]
            if (ch.isASCII && ch.isNumber) || ch == "." {
                idx = prev
            } else {
                break
            }
        }
        guard idx < text.endIndex else { return nil }
        let raw = String(text[idx...])
        guard !raw.hasPrefix("."), !raw.hasSuffix(".") else { return nil }
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 4 else { return nil }
        var nums: [Int] = []
        nums.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty, part.count <= 8, let val = Int(part) else { return nil }
            nums.append(val)
        }
        return (String(text[..<idx]), raw, nums)
    }

    private static func matchVersionPrefix(_ prefix: String) -> String? {
        let trimmed = trimTrailingSeparators(prefix)
        for marker in ["version", "ver", "v", "版本"] {
            guard trimmed.hasSuffix(marker) else { continue }
            let beforeMarker = String(trimmed.dropLast(marker.count))
            guard !beforeMarker.isEmpty, let boundary = beforeMarker.last else { continue }
            let allowedBoundary = separators.contains(boundary) || boundary == "(" || boundary == "["
                || !boundary.isASCII || !marker.allSatisfy(\.isASCII)
            if allowedBoundary {
                let stem = trimTrailingSeparators(beforeMarker)
                if !stem.isEmpty { return stem }
            }
        }
        return nil
    }

    private static func parseCompactDate(_ digits: String) -> [Int]? {
        guard digits.count == 8,
              let year = Int(digits.prefix(4)), (2000...2099).contains(year),
              let month = Int(digits.dropFirst(4).prefix(2)), (1...12).contains(month),
              let day = Int(digits.suffix(2)), (1...31).contains(day) else { return nil }
        return [year, month, day]
    }

    private static func stripDelimitedDateSuffix(_ text: String) -> (remaining: String, version: [Int])? {
        guard text.count >= 11 else { return nil }
        let tail = String(text.suffix(10))
        let chars = Array(tail)
        guard chars.count == 10,
              (chars[4] == "-" && chars[7] == "-") || (chars[4] == "_" && chars[7] == "_") else { return nil }
        let compact = String(chars[0...3]) + String(chars[5...6]) + String(chars[8...9])
        guard let tuple = parseCompactDate(compact) else { return nil }
        let prefix = String(text.dropLast(10))
        guard let boundary = prefix.last, separators.contains(boundary) || !boundary.isASCII else { return nil }
        let stem = trimTrailingSeparators(prefix)
        guard !stem.isEmpty else { return nil }
        return (stem, tuple)
    }
}

/// Candidate input for top-K file re-ranking.
public struct FileRankingCandidate: Sendable {
    public let path: String
    public let fileName: String
    public let baseScore: Double
    public let tier: UInt8
    public let isDirectory: Bool
    public let mtime: TimeInterval
    public let stableOrder: Int

    public init(
        path: String,
        fileName: String,
        baseScore: Double,
        tier: UInt8,
        isDirectory: Bool,
        mtime: TimeInterval,
        stableOrder: Int
    ) {
        self.path = path
        self.fileName = fileName
        self.baseScore = baseScore
        self.tier = tier
        self.isDirectory = isDirectory
        self.mtime = mtime
        self.stableOrder = stableOrder
    }
}

/// Re-ranks a bounded top-K file candidate pool using recency, short-half-life frecency,
/// soft path tiering, and same-family version supersede rules without crossing match-relevance buckets.
public enum FileResultRanker {
    /// Maximum tie-breaker added within a match bucket (< 0.05 gap between 0.90 prefix and 0.85 multi-term prefix).
    private static let maxTieBreaker = 0.045
    private static let recencyWeight = 0.022
    private static let usageWeight = 0.018
    private static let newestVersionBonus = 0.0022
    private static let supersededUsageFactor = 0.12

    public static func rank(
        candidates: [FileRankingCandidate],
        query: String,
        usageStore: LauncherUsageStore?,
        limit: Int,
        now: Date = Date()
    ) -> [(candidate: FileRankingCandidate, finalScore: Double)] {
        guard limit > 0, !candidates.isEmpty else { return [] }

        let nowSeconds = now.timeIntervalSince1970
        let signals = usageStore?.fileSignals(for: candidates.map(\.path), query: query, at: now) ?? [:]

        // Step 1: Identify version families within the same relevance bucket.
        struct BucketFamilyKey: Hashable {
            let bucket: Int
            let familyKey: String
        }
        var parsedVersions: [ParsedFileVersion?] = []
        parsedVersions.reserveCapacity(candidates.count)
        var familyMembers: [BucketFamilyKey: [Int]] = [:]

        for (index, candidate) in candidates.enumerated() {
            let parsed = FileVersionParser.parse(candidate.fileName, isDirectory: candidate.isDirectory)
            parsedVersions.append(parsed)
            if let parsed {
                let bucket = Int((candidate.baseScore * 100).rounded())
                familyMembers[BucketFamilyKey(bucket: bucket, familyKey: parsed.familyKey), default: []].append(index)
            }
        }

        // Step 2: Determine newest member per multi-version family and mark stale older versions as superseded
        // unless the user actively opened the older version *after* the newer version was modified,
        // or the query explicitly narrows beyond the shared stem.
        var newestIndices = Set<Int>()
        var supersededIndices = Set<Int>()

        for (_, members) in familyMembers where members.count >= 2 {
            guard let sampleParsed = parsedVersions[members[0]] else { continue }
            if FileVersionParser.querySpecifiesBeyondStem(query, stem: sampleParsed.stem) {
                continue
            }
            guard let newestIdx = members.max(by: { lhsIdx, rhsIdx in
                let lhs = candidates[lhsIdx]
                let rhs = candidates[rhsIdx]
                if abs(lhs.mtime - rhs.mtime) > 1.5 {
                    return lhs.mtime < rhs.mtime
                }
                let lVer = parsedVersions[lhsIdx]?.versionTuple ?? []
                let rVer = parsedVersions[rhsIdx]?.versionTuple ?? []
                let cmp = FileVersionParser.compareVersionTuples(lVer, rVer)
                if cmp != 0 { return cmp < 0 }
                let lFinal = parsedVersions[lhsIdx]?.isFinalTag ?? false
                let rFinal = parsedVersions[rhsIdx]?.isFinalTag ?? false
                if lFinal != rFinal { return !lFinal && rFinal }
                return lhs.mtime < rhs.mtime
            }) else { continue }

            newestIndices.insert(newestIdx)
            let newestMtime = candidates[newestIdx].mtime

            for idx in members where idx != newestIdx {
                let candidate = candidates[idx]
                // Only supersede strictly older revisions.
                guard candidate.mtime < newestMtime else { continue }
                let lastUsed = signals[candidate.path]?.lastUsedAt?.timeIntervalSince1970
                if lastUsed == nil || lastUsed! <= newestMtime {
                    supersededIndices.insert(idx)
                }
            }
        }

        // Step 3: Score every candidate strictly within its relevance bucket.
        struct ScoredCandidate {
            let index: Int
            let sortScore: Double
            let publishedScore: Double
        }

        var scored: [ScoredCandidate] = []
        scored.reserveCapacity(candidates.count)

        for (index, candidate) in candidates.enumerated() {
            let age = max(0, nowSeconds - candidate.mtime)
            let recencyCurve = candidate.mtime > 0
                ? 1.0 / (1.0 + pow(age / 86_400.0, 0.7))
                : 0
            // Monotonic micro-signal keeps strict mtime ordering even for ancient files.
            let mtimeTail = candidate.mtime > 0 ? min(0.001, candidate.mtime / 1e13) : 0
            let recencyScore = recencyCurve * recencyWeight + mtimeTail

            let signal = signals[candidate.path]
            let isSuperseded = supersededIndices.contains(index)
            let rawFrecency = signal?.frecencyScore ?? 0
            let rawAffinity = signal?.queryAffinityScore ?? 0
            let effectiveUsage = (rawFrecency + rawAffinity * 1.5) * (isSuperseded ? supersededUsageFactor : 1.0)
            let usageScore = effectiveUsage > 0
                ? min(1.0, log2(1.0 + effectiveUsage) / 4.0) * usageWeight
                : 0

            let tierBonus: Double = switch candidate.tier {
            case 2: 0.0015
            case 1: 0.0007
            default: 0
            }
            let directoryBonus: Double = candidate.isDirectory ? 0.0004 : 0
            let newestBonus: Double = newestIndices.contains(index) ? newestVersionBonus : 0

            let tieBreaker = min(maxTieBreaker, recencyScore + usageScore + tierBonus + directoryBonus + newestBonus)
            let sortScore = candidate.baseScore + tieBreaker
            // Preserve exact score == 1.0 contract for exact filename matches.
            let publishedScore = candidate.baseScore >= 1.0 ? 1.0 : sortScore
            scored.append(ScoredCandidate(index: index, sortScore: sortScore, publishedScore: publishedScore))
        }

        scored.sort { lhs, rhs in
            if abs(lhs.sortScore - rhs.sortScore) > 1e-9 {
                return lhs.sortScore > rhs.sortScore
            }
            let lc = candidates[lhs.index]
            let rc = candidates[rhs.index]
            if lc.mtime != rc.mtime { return lc.mtime > rc.mtime }
            return lc.stableOrder < rc.stableOrder
        }

        return scored.prefix(limit).map { entry in
            (candidates[entry.index], entry.publishedScore)
        }
    }
}

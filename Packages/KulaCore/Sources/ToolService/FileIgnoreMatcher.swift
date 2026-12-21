import Darwin
import Foundation
import os

/// Compiled file & directory exclusion matcher supporting literal segment names, absolute/`~` prefixes,
/// single-segment wildcards (`*.tmp`, `[Cc]ache`), and multi-segment globs (`**/conductor/workspaces/**`).
public struct LauncherFileExclusions: Sendable, Equatable {
    struct SingleSegmentGlob: Sendable, Equatable {
        let pattern: String
        let directoryOnly: Bool
    }

    struct AbsolutePrefix: Sendable, Equatable {
        let prefix: String
        let directoryOnly: Bool
    }

    enum PathToken: Sendable, Equatable {
        case doubleStar
        case literal(String)
        case wildcard(String)
    }

    struct CompiledPathGlob: Sendable, Equatable {
        let anchored: Bool
        let directoryOnly: Bool
        let tokens: [PathToken]
        let requiredLiterals: [String]
    }

    let normalizedPatterns: [String]
    let excludesRoot: Bool
    let excludedNames: Set<String>
    let excludedDirectoryNames: Set<String>
    let singleSegmentGlobs: [SingleSegmentGlob]
    let absolutePrefixes: [AbsolutePrefix]
    let complexPathGlobs: [CompiledPathGlob]

    public init(_ excluded: [String], homeDirectoryPath: String = FileManager.default.homeDirectoryForCurrentUser.path) {
        let cleanHome: String = {
            let std = URL(fileURLWithPath: homeDirectoryPath).standardizedFileURL.path
            return std.count > 1 && std.hasSuffix("/") ? String(std.dropLast()) : std
        }()
        let canonicalHome = Self.canonicalPath(cleanHome)

        var recordedPatterns: [String] = []
        var rootExcluded = false
        var names = Set<String>()
        var dirNames = Set<String>()
        var segGlobs: [SingleSegmentGlob] = []
        var absPrefixes: [AbsolutePrefix] = []
        var pathGlobs: [CompiledPathGlob] = []

        func appendPrefix(_ rawPrefix: String, directoryOnly: Bool) {
            let trimmed = rawPrefix.count > 1 && rawPrefix.hasSuffix("/") ? String(rawPrefix.dropLast()) : rawPrefix
            if trimmed == "/" {
                rootExcluded = true
                return
            }
            let entry = AbsolutePrefix(prefix: trimmed, directoryOnly: directoryOnly)
            if !absPrefixes.contains(entry) {
                absPrefixes.append(entry)
            }
            if let real = Self.canonicalPath(trimmed) {
                let realEntry = AbsolutePrefix(prefix: real, directoryOnly: directoryOnly)
                if !absPrefixes.contains(realEntry) {
                    absPrefixes.append(realEntry)
                }
            }
        }

        for raw in excluded {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            recordedPatterns.append(trimmed)

            // Expand leading `~` into home directory (plus canonical home if symlinked, e.g. /var -> /private/var).
            var candidateVariants: [String] = []
            if trimmed == "~" || trimmed == "~/" {
                candidateVariants.append(cleanHome)
                if let canonicalHome, canonicalHome != cleanHome { candidateVariants.append(canonicalHome) }
            } else if trimmed.hasPrefix("~/") {
                let suffix = String(trimmed.dropFirst(2))
                candidateVariants.append(cleanHome == "/" ? "/\(suffix)" : "\(cleanHome)/\(suffix)")
                if let canonicalHome, canonicalHome != cleanHome {
                    candidateVariants.append(canonicalHome == "/" ? "/\(suffix)" : "\(canonicalHome)/\(suffix)")
                }
            } else {
                candidateVariants.append(trimmed)
            }

            for variant in candidateVariants {
                if variant == "/" || variant == "/**" || variant == "**" || variant == "**/**" {
                    rootExcluded = true
                    continue
                }

                var working = variant
                var directoryOnly = false

                if working.hasSuffix("/**") {
                    directoryOnly = true
                    working.removeLast(3)
                }
                while working.count > 1 && working.hasSuffix("/") {
                    directoryOnly = true
                    working.removeLast()
                }
                if working.isEmpty || working == "**" {
                    rootExcluded = true
                    continue
                }

                let anchored = working.hasPrefix("/")
                if !anchored && working.hasPrefix("**/") {
                    working.removeFirst(3)
                }
                while working.hasPrefix("**/") && !anchored {
                    working.removeFirst(3)
                }

                let hasWildcard = Self.containsGlobMeta(working)
                let hasSlash = working.contains("/")

                // Fast path 1: single segment without `/` (e.g. `node_modules`, `*.tmp`, `**/tmp/**`, `**/[Cc]ache/**`).
                if !anchored && !hasSlash {
                    if !hasWildcard {
                        if directoryOnly {
                            dirNames.insert(working)
                        } else {
                            names.insert(working)
                        }
                    } else {
                        let glob = SingleSegmentGlob(pattern: working, directoryOnly: directoryOnly)
                        if !segGlobs.contains(glob) {
                            segGlobs.append(glob)
                        }
                    }
                    continue
                }

                // Fast path 2: anchored literal path without wildcards (e.g. `/Users/test/private`).
                if anchored && !hasWildcard {
                    let standardized = URL(fileURLWithPath: working).standardizedFileURL.path
                    appendPrefix(standardized, directoryOnly: directoryOnly)
                    continue
                }

                // General path glob (e.g. `**/conductor/workspaces/**`, `conductor/workspaces`, `/Users/*/build`).
                let rawSegments = working.split(separator: "/", omittingEmptySubsequences: true)
                guard !rawSegments.isEmpty else { continue }
                var tokens: [PathToken] = []
                if !anchored {
                    tokens.append(.doubleStar)
                }
                var literals: [String] = []
                for seg in rawSegments {
                    if seg == "**" {
                        if tokens.last != .doubleStar {
                            tokens.append(.doubleStar)
                        }
                    } else if Self.containsGlobMeta(seg) {
                        tokens.append(.wildcard(String(seg)))
                    } else {
                        let lit = String(seg)
                        tokens.append(.literal(lit))
                        if !literals.contains(lit) {
                            literals.append(lit)
                        }
                    }
                }
                let compiled = CompiledPathGlob(
                    anchored: anchored,
                    directoryOnly: directoryOnly,
                    tokens: tokens,
                    requiredLiterals: literals
                )
                if !pathGlobs.contains(compiled) {
                    pathGlobs.append(compiled)
                }
            }
        }

        self.normalizedPatterns = recordedPatterns
        self.excludesRoot = rootExcluded
        self.excludedNames = names
        self.excludedDirectoryNames = dirNames
        self.singleSegmentGlobs = segGlobs
        self.absolutePrefixes = absPrefixes.sorted { $0.prefix < $1.prefix }
        self.complexPathGlobs = pathGlobs
    }

    /// Fast single-step exclusion check during top-down directory crawl where ancestor directories
    /// have already been checked and pruned.
    @inline(__always)
    func shouldExcludeChild(name: String, fullPath: String, isDirectory: Bool) -> Bool {
        if excludesRoot { return true }
        if excludedNames.contains(name) { return true }
        if isDirectory && excludedDirectoryNames.contains(name) { return true }
        for glob in singleSegmentGlobs {
            if glob.directoryOnly && !isDirectory { continue }
            if GlobSegmentMatcher.matches(name[...], pattern: glob.pattern) {
                return true
            }
        }
        for entry in absolutePrefixes {
            if fullPath == entry.prefix {
                if !entry.directoryOnly || isDirectory { return true }
            } else if fullPath.hasPrefix(entry.prefix + "/") {
                return true
            }
        }
        guard !complexPathGlobs.isEmpty else { return false }
        return matchesComplexGlobs(path: fullPath, isDirectory: isDirectory)
    }

    /// Full-path exclusion check (including all ancestor segments) for Spotlight hits, recents, and root validation.
    public func contains(_ path: String, isDirectory: Bool? = nil) -> Bool {
        if excludesRoot { return true }
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        let effectiveIsDir = isDirectory ?? (path.count > 1 && path.hasSuffix("/") ? true : nil)

        for entry in absolutePrefixes {
            if trimmed == entry.prefix {
                if !entry.directoryOnly || effectiveIsDir != false { return true }
            } else if trimmed.hasPrefix(entry.prefix + "/") {
                return true
            }
        }

        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: true)
        if !segments.isEmpty {
            let lastIdx = segments.count - 1
            for (idx, seg) in segments.enumerated() {
                let isAncestor = idx < lastIdx
                let segIsDirAllowed = isAncestor || effectiveIsDir != false
                if !excludedNames.isEmpty && excludedNames.contains(String(seg)) {
                    return true
                }
                if segIsDirAllowed && !excludedDirectoryNames.isEmpty && excludedDirectoryNames.contains(String(seg)) {
                    return true
                }
                for glob in singleSegmentGlobs {
                    if glob.directoryOnly && !segIsDirAllowed { continue }
                    if GlobSegmentMatcher.matches(seg, pattern: glob.pattern) {
                        return true
                    }
                }
            }
        }

        guard !complexPathGlobs.isEmpty else { return false }
        return matchesComplexGlobs(segments: segments, rawPath: trimmed, isDirectory: effectiveIsDir)
    }

    private func matchesComplexGlobs(path: String, isDirectory: Bool?) -> Bool {
        // Fast literal pre-check before splitting path into segments.
        let runnable = complexPathGlobs.contains { glob in
            glob.requiredLiterals.allSatisfy { path.contains($0) }
        }
        guard runnable else { return false }
        let segments = path.split(separator: "/", omittingEmptySubsequences: true)
        return matchesComplexGlobs(segments: segments, rawPath: path, isDirectory: isDirectory)
    }

    private func matchesComplexGlobs(segments: [Substring], rawPath: String, isDirectory: Bool?) -> Bool {
        guard !segments.isEmpty else { return false }
        for glob in complexPathGlobs {
            guard glob.requiredLiterals.allSatisfy({ rawPath.contains($0) }) else { continue }
            if Self.matchesPrefixOfPath(
                segments: segments,
                tokens: glob.tokens,
                directoryOnlyAtTarget: glob.directoryOnly,
                targetIsDirectory: isDirectory
            ) {
                return true
            }
        }
        return false
    }

    /// Returns true if `tokens` matches `segments[0..<k]` for any `1 <= k <= segments.count`,
    /// enforcing `directoryOnlyAtTarget` only when `k == segments.count`.
    static func matchesPrefixOfPath(
        segments: [Substring],
        tokens: [PathToken],
        directoryOnlyAtTarget: Bool,
        targetIsDirectory: Bool?
    ) -> Bool {
        guard !tokens.isEmpty, !segments.isEmpty else { return false }
        // DP over token index: `active[t]` means `tokens[0..<t]` has matched the current segment prefix.
        var active = [Bool](repeating: false, count: tokens.count + 1)
        active[0] = true
        for t in 0..<tokens.count where active[t] {
            if case .doubleStar = tokens[t] {
                active[t + 1] = true
            }
        }

        for segIdx in 0..<segments.count {
            let seg = segments[segIdx]
            var next = [Bool](repeating: false, count: tokens.count + 1)
            for t in 0..<tokens.count where active[t] {
                switch tokens[t] {
                case .doubleStar:
                    next[t] = true
                    next[t + 1] = true
                case .literal(let lit):
                    if seg == lit {
                        next[t + 1] = true
                    }
                case .wildcard(let pat):
                    if GlobSegmentMatcher.matches(seg, pattern: pat) {
                        next[t + 1] = true
                    }
                }
            }
            // Propagate zero-segment `**` transitions.
            for t in 0..<tokens.count where next[t] {
                if case .doubleStar = tokens[t] {
                    next[t + 1] = true
                }
            }
            active = next
            if active[tokens.count] {
                let isTarget = segIdx == segments.count - 1
                if !isTarget || !directoryOnlyAtTarget || targetIsDirectory != false {
                    return true
                }
            }
            if !active.contains(true) {
                return false
            }
        }
        return false
    }

    static func containsGlobMeta<S: StringProtocol>(_ text: S) -> Bool {
        for b in text.utf8 {
            if b == 0x2A || b == 0x3F || b == 0x5B { // *, ?, [
                return true
            }
        }
        return false
    }

    static func canonicalPath(_ rawPath: String) -> String? {
        guard let ptr = realpath(rawPath, nil) else { return nil }
        defer { free(ptr) }
        let str = String(cString: ptr)
        return str.count > 1 && str.hasSuffix("/") ? String(str.dropLast()) : str
    }
}

// MARK: - Single-Segment Wildcard Matcher (`*`, `?`, `[abc]`, `[a-z]`, `[!a-z]`, `\x`)

enum GlobSegmentMatcher {
    static func matches(_ text: Substring, pattern: String) -> Bool {
        let s = Array(text.unicodeScalars)
        let p = Array(pattern.unicodeScalars)
        var si = 0
        var pi = 0
        var starPatIdx = -1
        var starTextIdx = 0

        while si < s.count {
            if pi < p.count {
                let pc = p[pi]
                if pc == "*" {
                    starPatIdx = pi
                    pi += 1
                    starTextIdx = si
                    continue
                } else if pc == "?" {
                    si += 1
                    pi += 1
                    continue
                } else if pc == "[", let (matched, nextPi) = matchBracket(scalar: s[si], pattern: p, from: pi + 1) {
                    if matched {
                        si += 1
                        pi = nextPi
                        continue
                    }
                } else if pc == "\\" {
                    let escaped = (pi + 1 < p.count) ? p[pi + 1] : pc
                    if s[si] == escaped {
                        si += 1
                        pi += (pi + 1 < p.count) ? 2 : 1
                        continue
                    }
                } else if s[si] == pc {
                    si += 1
                    pi += 1
                    continue
                }
            }

            if starPatIdx != -1 {
                pi = starPatIdx + 1
                starTextIdx += 1
                si = starTextIdx
            } else {
                return false
            }
        }

        while pi < p.count && p[pi] == "*" {
            pi += 1
        }
        return pi == p.count
    }

    /// Parses `[...]` starting immediately after `[`. Returns `(didMatch, indexAfterClosingBracket)` or `nil` if unclosed.
    private static func matchBracket(scalar: UnicodeScalar, pattern: [UnicodeScalar], from start: Int) -> (Bool, Int)? {
        guard start < pattern.count else { return nil }
        var i = start
        var negated = false
        if pattern[i] == "!" || pattern[i] == "^" {
            negated = true
            i += 1
        }
        guard i < pattern.count else { return nil }

        var matched = false
        var first = true
        while i < pattern.count {
            let c = pattern[i]
            if c == "]" && !first {
                return (negated ? !matched : matched, i + 1)
            }
            first = false

            let low: UnicodeScalar
            if c == "\\" && i + 1 < pattern.count {
                low = pattern[i + 1]
                i += 2
            } else {
                low = c
                i += 1
            }

            if i + 1 < pattern.count && pattern[i] == "-" && pattern[i + 1] != "]" {
                i += 1 // consume '-'
                let high: UnicodeScalar
                if pattern[i] == "\\" && i + 1 < pattern.count {
                    high = pattern[i + 1]
                    i += 2
                } else {
                    high = pattern[i]
                    i += 1
                }
                if scalar.value >= low.value && scalar.value <= high.value {
                    matched = true
                }
            } else if scalar == low {
                matched = true
            }
        }
        return nil
    }
}

// MARK: - `.gitignore`, `.ignore`, and `.git/info/exclude` Rule Evaluation

struct GitignoreRuleSet: Sendable {
    struct Rule: Sendable {
        let isNegated: Bool
        let directoryOnly: Bool
        let anchored: Bool
        /// Fast path when `!anchored` and single segment without `/`.
        let singleSegmentLiteral: String?
        let singleSegmentWildcard: String?
        /// General token sequence anchored to `basePath` (prefixed with `.doubleStar` if unanchored).
        let tokens: [LauncherFileExclusions.PathToken]
    }

    let basePath: String
    let rules: [Rule]

    var isEmpty: Bool { rules.isEmpty }

    init?(basePath: String, filePath: String, maxBytes: Int = 256 * 1024, keepEmpty: Bool = false) {
        guard let content = Self.readTextWithoutMaterializing(at: filePath, maxBytes: maxBytes) else {
            return nil
        }
        self.init(basePath: basePath, content: content)
        if !keepEmpty && rules.isEmpty { return nil }
    }

    init(basePath: String, content: String) {
        let cleanBase = basePath.count > 1 && basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath
        self.basePath = cleanBase

        var parsed: [Rule] = []
        for rawLine in content.split(separator: "\n", omittingEmptySubsequences: true) {
            var line = rawLine.hasSuffix("\r") ? rawLine.dropLast() : rawLine
            guard !line.isEmpty else { continue }
            if line.first == "#" { continue }

            // Trim unescaped trailing spaces.
            while line.hasSuffix(" ") {
                let beforeSpace = line.dropLast()
                if beforeSpace.hasSuffix("\\") {
                    break
                }
                line = beforeSpace
            }
            guard !line.isEmpty else { continue }

            var isNegated = false
            if line.first == "!" {
                isNegated = true
                line = line.dropFirst()
            } else if line.hasPrefix("\\#") || line.hasPrefix("\\!") {
                line = line.dropFirst()
            }

            // Unescape `\ ` if present.
            var pattern = line.replacingOccurrences(of: "\\ ", with: " ")
            var directoryOnly = false
            while pattern.count > 1 && pattern.hasSuffix("/") {
                directoryOnly = true
                pattern.removeLast()
            }
            // Per gitignore(5), trailing `/**` matches everything inside the folder (1+ segments) without pruning the folder itself so `!folder/keep` works.
            if pattern.hasSuffix("/**") {
                pattern = String(pattern.dropLast(3)) + "/*/**"
            }
            guard !pattern.isEmpty, pattern != "/" else { continue }

            // Per gitignore(5): a slash anywhere (after stripping trailing slash) anchors the pattern to `basePath`.
            let hadNonTrailingSlash = pattern.contains("/")
            var body = pattern
            if body.hasPrefix("/") {
                body.removeFirst()
            }
            guard !body.isEmpty else { continue }

            if !hadNonTrailingSlash {
                if LauncherFileExclusions.containsGlobMeta(body) {
                    parsed.append(Rule(
                        isNegated: isNegated,
                        directoryOnly: directoryOnly,
                        anchored: false,
                        singleSegmentLiteral: nil,
                        singleSegmentWildcard: body,
                        tokens: []
                    ))
                } else {
                    parsed.append(Rule(
                        isNegated: isNegated,
                        directoryOnly: directoryOnly,
                        anchored: false,
                        singleSegmentLiteral: body,
                        singleSegmentWildcard: nil,
                        tokens: []
                    ))
                }
                continue
            }

            let rawSegments = body.split(separator: "/", omittingEmptySubsequences: true)
            guard !rawSegments.isEmpty else { continue }
            var tokens: [LauncherFileExclusions.PathToken] = []
            for seg in rawSegments {
                if seg == "**" {
                    if tokens.last != .doubleStar {
                        tokens.append(.doubleStar)
                    }
                } else if LauncherFileExclusions.containsGlobMeta(seg) {
                    tokens.append(.wildcard(String(seg)))
                } else {
                    tokens.append(.literal(String(seg)))
                }
            }
            parsed.append(Rule(
                isNegated: isNegated,
                directoryOnly: directoryOnly,
                anchored: true,
                singleSegmentLiteral: nil,
                singleSegmentWildcard: nil,
                tokens: tokens
            ))
        }
        self.rules = parsed
    }

    /// Evaluates this file's rules on a single immediate or descendant target whose ancestors are already allowed.
    /// Returns `true` if ignored, `false` if negated (re-included), or `nil` if no rule matched.
    func decision(for targetPath: String, name: Substring, isDirectory: Bool) -> Bool? {
        let relativePrefix = basePath == "/" ? "/" : basePath + "/"
        guard targetPath.hasPrefix(relativePrefix) else { return nil }
        let relSlice = targetPath.dropFirst(relativePrefix.count)
        guard !relSlice.isEmpty else { return nil }

        var relSegments: [Substring]?
        var outcome: Bool?

        for rule in rules {
            if rule.directoryOnly && !isDirectory { continue }

            let matched: Bool
            if let lit = rule.singleSegmentLiteral {
                matched = (name == lit)
            } else if let wild = rule.singleSegmentWildcard {
                matched = GlobSegmentMatcher.matches(name, pattern: wild)
            } else {
                let segs = relSegments ?? {
                    let s = relSlice.split(separator: "/", omittingEmptySubsequences: true)
                    relSegments = s
                    return s
                }()
                matched = Self.matchesExactSegments(segs, tokens: rule.tokens)
            }
            if matched {
                outcome = !rule.isNegated
            }
        }
        return outcome
    }

    /// Matches `tokens` against the full `segments` array (since ancestor pruning is already handled step-by-step).
    private static func matchesExactSegments(
        _ segments: [Substring],
        tokens: [LauncherFileExclusions.PathToken]
    ) -> Bool {
        guard !tokens.isEmpty, !segments.isEmpty else { return false }
        var active = [Bool](repeating: false, count: tokens.count + 1)
        active[0] = true
        for t in 0..<tokens.count where active[t] {
            if case .doubleStar = tokens[t] { active[t + 1] = true }
        }

        for seg in segments {
            var next = [Bool](repeating: false, count: tokens.count + 1)
            for t in 0..<tokens.count where active[t] {
                switch tokens[t] {
                case .doubleStar:
                    next[t] = true
                    next[t + 1] = true
                case .literal(let lit):
                    if seg == lit { next[t + 1] = true }
                case .wildcard(let pat):
                    if GlobSegmentMatcher.matches(seg, pattern: pat) { next[t + 1] = true }
                }
            }
            for t in 0..<tokens.count where next[t] {
                if case .doubleStar = tokens[t] { next[t + 1] = true }
            }
            active = next
            if !active.contains(true) { return false }
        }
        return active[tokens.count]
    }

    /// Reads regular UTF-8 text files without materializing iCloud dataless placeholders or following symlinks.
    private static func readTextWithoutMaterializing(at path: String, maxBytes: Int) -> String? {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let prev = getiopolicy_np(type, IOPOL_SCOPE_THREAD)
        _ = setiopolicy_np(type, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer {
            if prev >= 0 { _ = setiopolicy_np(type, IOPOL_SCOPE_THREAD, prev) }
        }

        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size > 0,
              st.st_size <= off_t(maxBytes) else {
            return nil
        }

        let size = Int(st.st_size)
        var bytes = [UInt8](repeating: 0, count: size)
        var total = 0
        let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress else { return false }
            while total < size {
                let n = read(fd, base + total, size - total)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { break }
                total += n
            }
            return true
        }
        guard ok, total > 0 else { return nil }
        return String(decoding: bytes.prefix(total), as: UTF8.self)
    }
}

/// A path may be replaced atomically or edited in place. Cache only successful
/// reads and keep all filesystem work outside the lock.
final class GitignoreRuleCache: Sendable {
    static let shared = GitignoreRuleCache()

    private struct Stamp: Equatable, Sendable {
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanoseconds: Int
    }

    private struct Storage: Sendable {
        var entries: [String: (Stamp, GitignoreRuleSet)] = [:]
        var keys: [String] = []
        var next = 0
    }

    private let storage = OSAllocatedUnfairLock(initialState: Storage())
    private let capacity: Int

    init(capacity: Int = 512) {
        self.capacity = max(1, capacity)
    }

    func rules(basePath: String, filePath: String) -> GitignoreRuleSet? {
        var st = stat()
        guard lstat(filePath, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        let stamp = Stamp(inode: st.st_ino, size: st.st_size,
                          seconds: st.st_mtimespec.tv_sec, nanoseconds: st.st_mtimespec.tv_nsec)
        if let (old, rules) = storage.withLock({ $0.entries[filePath] }), old == stamp {
            return rules.isEmpty ? nil : rules
        }
        guard let rules = GitignoreRuleSet(basePath: basePath, filePath: filePath, keepEmpty: true) else {
            return nil
        }
        storage.withLock { cache in
            if cache.entries[filePath] == nil {
                if cache.keys.count == capacity {
                    cache.entries.removeValue(forKey: cache.keys[cache.next])
                    cache.keys[cache.next] = filePath
                    cache.next = (cache.next + 1) % capacity
                } else {
                    cache.keys.append(filePath)
                }
            }
            cache.entries[filePath] = (stamp, rules)
        }
        return rules.isEmpty ? nil : rules
    }
}

/// Immutable parent-to-child stack of `.git/info/exclude`, `.gitignore`, and `.ignore` rule sets.
struct GitignoreStack: Sendable {
    static let empty = GitignoreStack(inGitRepository: false, layers: [])

    let inGitRepository: Bool
    let layers: [GitignoreRuleSet]

    /// Returns a child stack extended with markers discovered inside `directoryPath`.
    func appendingDirectory(
        _ directoryPath: String,
        hasGitDirectory: Bool,
        hasGitFile: Bool,
        hasGitignore: Bool,
        hasIgnore: Bool
    ) -> GitignoreStack {
        let nowInGit = inGitRepository || hasGitDirectory || hasGitFile
        var updated = layers
        let join = { (sub: String) -> String in
            directoryPath == "/" ? "/\(sub)" : "\(directoryPath)/\(sub)"
        }
        if hasGitDirectory,
           let infoExclude = GitignoreRuleCache.shared.rules(basePath: directoryPath, filePath: join(".git/info/exclude")) {
            updated.append(infoExclude)
        }
        if nowInGit && hasGitignore,
           let gitignore = GitignoreRuleCache.shared.rules(basePath: directoryPath, filePath: join(".gitignore")) {
            updated.append(gitignore)
        }
        if hasIgnore,
           let dotIgnore = GitignoreRuleCache.shared.rules(basePath: directoryPath, filePath: join(".ignore")) {
            updated.append(dotIgnore)
        }
        if nowInGit == inGitRepository && updated.count == layers.count {
            return self
        }
        return GitignoreStack(inGitRepository: nowInGit, layers: updated)
    }

    /// Evaluates whether a child `(name, fullPath, isDirectory)` is ignored by the active stack.
    func isExcluded(name: Substring, fullPath: String, isDirectory: Bool) -> Bool {
        guard !layers.isEmpty else { return false }
        var excluded = false
        for layer in layers {
            if let decision = layer.decision(for: fullPath, name: name, isDirectory: isDirectory) {
                excluded = decision
            }
        }
        return excluded
    }

    /// Builds the inherited stack from ancestors of `rootPath` (e.g. when a crawl scope is a subdirectory inside a Git repository).
    static func ancestorStack(above rootPath: String) -> GitignoreStack {
        let segments = rootPath.split(separator: "/", omittingEmptySubsequences: true)
        guard segments.count > 1 else {
            return probeSingleDirectory("/", onto: .empty)
        }
        // Build ancestor paths from `/` up to the parent of `rootPath`.
        var ancestors: [String] = []
        var current = ""
        for idx in 0..<(segments.count - 1) {
            current += "/" + segments[idx]
            ancestors.append(current)
        }
        // Only start loading `.gitignore` from the outermost ancestor containing `.git` (while `.ignore` always loads).
        var stack = GitignoreStack.empty
        for anc in ancestors {
            stack = probeSingleDirectory(anc, onto: stack)
        }
        return stack
    }

    /// Builds the full stack up to and including `directoryPath` (used for incremental FSEvents / ad-hoc path checks).
    static func stackForDirectory(_ directoryPath: String) -> GitignoreStack {
        let base = ancestorStack(above: directoryPath)
        return probeSingleDirectory(directoryPath, onto: base)
    }

    /// Checks an arbitrary path (including all ancestor directories under `boundaryRoot`) against `.gitignore` / `.ignore`.
    static func isPathIgnored(_ fullPath: String, boundaryRoot: String? = nil, isDirectory: Bool? = nil) -> Bool {
        allowedParentStack(for: fullPath, boundaryRoot: boundaryRoot, isDirectory: isDirectory) == nil
    }

    /// Owned by one serial event batch. Reuse directory probes (including
    /// missing markers) only within that batch so the next one observes edits.
    final class Batch {
        var stacks: [String: GitignoreStack] = [:]
    }

    /// A nil stack means an ancestor or the target was excluded. A successful
    /// lookup already contains everything needed to enumerate the target.
    static func allowedParentStack(for fullPath: String, boundaryRoot: String?, isDirectory: Bool?,
                                   batch: Batch? = nil) -> GitignoreStack? {
        let trimmed = fullPath.count > 1 && fullPath.hasSuffix("/") ? String(fullPath.dropLast()) : fullPath
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: true)
        guard !segments.isEmpty else { return .empty }

        let startDepth: Int
        var stack: GitignoreStack
        if let boundaryRoot, boundaryRoot != "/", trimmed.hasPrefix(boundaryRoot + "/") {
            let rootSegCount = boundaryRoot.split(separator: "/", omittingEmptySubsequences: true).count
            startDepth = rootSegCount
            stack = batch?.stacks[boundaryRoot] ?? stackForDirectory(boundaryRoot)
            batch?.stacks[boundaryRoot] = stack
        } else {
            startDepth = 0
            stack = probeSingleDirectory("/", onto: .empty)
        }

        var currentPath = startDepth == 0 ? "" : (boundaryRoot ?? "")
        for idx in startDepth..<segments.count {
            let seg = segments[idx]
            currentPath += "/" + seg
            let isTarget = idx == segments.count - 1
            let itemIsDir: Bool
            if !isTarget {
                itemIsDir = true
            } else if let isDirectory {
                itemIsDir = isDirectory
            } else {
                var st = stat()
                itemIsDir = lstat(currentPath, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
            }
            if stack.isExcluded(name: seg, fullPath: currentPath, isDirectory: itemIsDir) {
                return nil
            }
            if !isTarget {
                stack = batch?.stacks[currentPath] ?? probeSingleDirectory(currentPath, onto: stack)
                batch?.stacks[currentPath] = stack
            }
        }
        return stack
    }

    private static func probeSingleDirectory(_ dirPath: String, onto stack: GitignoreStack) -> GitignoreStack {
        let join = { (sub: String) -> String in
            dirPath == "/" ? "/\(sub)" : "\(dirPath)/\(sub)"
        }
        var st = stat()
        var hasGitDir = false
        var hasGitFile = false
        if lstat(join(".git"), &st) == 0 {
            let fmt = st.st_mode & S_IFMT
            hasGitDir = fmt == S_IFDIR
            hasGitFile = fmt == S_IFREG
        }
        // The cache probes each marker once for both existence and freshness.
        return stack.appendingDirectory(
            dirPath,
            hasGitDirectory: hasGitDir,
            hasGitFile: hasGitFile,
            hasGitignore: true,
            hasIgnore: true
        )
    }
}

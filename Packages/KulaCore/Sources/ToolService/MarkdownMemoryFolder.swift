import Darwin
import Foundation
import os
import Contracts
import LocalStore

/// Long-term memory is a folder of Markdown files maintained by Asky, laid out like Codex's memory summary:
/// `MEMORY.md` is a short index (who the user is, preferences, and one line per topic file) given to every
/// conversation; topic files hold details and are read on demand. Extraction and the memory tools change files by
/// appending a line or replacing / removing exact text; `MemoryConsolidator` periodically rewrites the whole folder.
public struct MarkdownMemoryFolder: Sendable {
    public static let directoryName = "Memory"
    public static let indexName = "MEMORY.md"
    public static let soulName = "SOUL.md"
    public static let sections = ["About Me", "Preferences"]
    public static let topicsSection = "Topic Files"
    static let legacySectionAliases: [String: String] = [
        "关于我": "About Me",
        "偏好": "Preferences",
        "主题文件": "Topic Files",
    ]
    static let legacyHeadingsByCanonical: [String: String] = [
        "About Me": "关于我",
        "Preferences": "偏好",
        "Topic Files": "主题文件",
    ]
    /// Upper bound on the index handed to every conversation; topic files are not included.
    public static let maxIndexCharacters = 6000
    /// Upper bound on `SOUL.md` handed to every conversation.
    public static let maxSoulCharacters = 6000
    /// Upper bound on one topic file returned by `memory_read`.
    public static let maxTopicCharacters = 12000

    public enum MemoryType: String, CaseIterable, Codable, Sendable {
        case user
        case feedback
        case project
        case reference
    }

    public struct TopicMetadata: Equatable, Sendable {
        public var file: String
        public var type: MemoryType?
        public var description: String
        public var keywords: [String]
        public var updatedAt: String?

        public init(file: String, type: MemoryType? = nil, description: String = "", keywords: [String] = [], updatedAt: String? = nil) {
            self.file = file
            self.type = type
            self.description = description
            self.keywords = keywords
            self.updatedAt = updatedAt
        }
    }

    public struct SearchHit: Equatable, Sendable {
        public var file: String
        public var lineNumber: Int
        public var snippet: String
        public var score: Int

        public init(file: String, lineNumber: Int, snippet: String, score: Int) {
            self.file = file
            self.lineNumber = lineNumber
            self.snippet = snippet
            self.score = score
        }
    }

    public let root: URL
    private static let lock = NSLock()

    private struct FileStamp: Equatable, Sendable {
        let mtimeSec: Int
        let mtimeNsec: Int
        let size: Int64
        let inode: UInt64

        static func read(path: String) -> FileStamp? {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            return FileStamp(
                mtimeSec: info.st_mtimespec.tv_sec,
                mtimeNsec: info.st_mtimespec.tv_nsec,
                size: info.st_size,
                inode: info.st_ino
            )
        }
    }

    private struct CachedTopic: Sendable {
        let stamp: FileStamp
        let text: String
        let lowerText: String
        let meta: TopicMetadata
        let metaSearchText: String
    }

    private struct FolderCacheState: Sendable {
        var indexStamp: FileStamp?
        var indexText: String = ""
        var indexDescriptions: [String: String] = [:]
        var topics: [String: CachedTopic] = [:]
        var diskReadCount: Int = 0
        var lastUse: UInt64 = 0
    }

    private struct AllCachesState: Sendable {
        var byRoot: [String: FolderCacheState] = [:]
        var clock: UInt64 = 0
    }

    private static let topicCache = OSAllocatedUnfairLock<AllCachesState>(initialState: AllCachesState())
    private static let maxCachedRoots = 16

    /// Exposed internally for unit tests to verify single-read cold load and zero-read warm cache hits.
    var cachedTopicDiskReadCount: Int {
        let key = root.standardizedFileURL.path
        return Self.topicCache.withLock { $0.byRoot[key]?.diskReadCount ?? 0 }
    }

    private static func parseIndexDescriptions(from indexText: String) -> [String: String] {
        var map: [String: String] = [:]
        for line in indexText.components(separatedBy: "\n") {
            guard let open = line.range(of: "]("),
                  let close = line.range(of: ")", range: open.upperBound..<line.endIndex) else { continue }
            let file = String(line[open.upperBound..<close.lowerBound])
            guard file.hasSuffix(".md"), map[file] == nil else { continue }
            let after = line[close.upperBound...]
            if let sep = after.range(of: "—") ?? after.range(of: "-") {
                let desc = after[sep.upperBound...].trimmingCharacters(in: .whitespaces)
                if !desc.isEmpty { map[file] = desc }
            }
        }
        return map
    }

    private static func parseTopicMetadata(file: String, text: String, fallbackDescription: String?) -> TopicMetadata {
        var meta = TopicMetadata(file: file)
        if let (block, _) = frontmatter(in: text) {
            for rawLine in block.components(separatedBy: "\n") {
                guard let colon = rawLine.firstIndex(of: ":") else { continue }
                let key = rawLine[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = rawLine[rawLine.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                switch key {
                case "type": meta.type = MemoryType(rawValue: value.lowercased())
                case "description": meta.description = value
                case "keywords":
                    meta.keywords = value.split(whereSeparator: { $0 == "," || $0 == "、" || $0 == ";" })
                        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                case "updated_at": meta.updatedAt = value
                default: break
                }
            }
        }
        if meta.description.isEmpty, let fallbackDescription, !fallbackDescription.isEmpty {
            meta.description = fallbackDescription
        }
        return meta
    }

    public init(root: URL) { self.root = root }
    public init(_ store: LocalStore) { root = store.root.appendingPathComponent(Self.directoryName, isDirectory: true) }

    public var indexURL: URL { root.appendingPathComponent(Self.indexName) }
    public var soulURL: URL { root.appendingPathComponent(Self.soulName) }

    public static let template = """
        # Asky Memory

        This is the memory index maintained automatically by Asky and loaded in every conversation. Keep it concise with long-term information that stays useful across chats.
        Store detailed notes in topic files in this folder and list each one under "\(topicsSection)" with a short description.

        \((sections + [topicsSection]).map { "## \($0)\n" }.joined(separator: "\n"))
        """

    public static let soulCustomSection = "Custom Instructions"
    static let legacySoulCustomSection = "我的自定义要求"
    static let legacySoulCustomPlaceholder = "（可在这里补充你的称呼、回答篇幅偏好、语言习惯或长期原则，例如：叫我 Alex；技术问题优先给 Swift 示例）"
    static let defaultSoulCustomPlaceholder = "(Optional: add how you want to be addressed, preferred reply length, language habits, or long-term rules — e.g., Call me Alex; prefer Swift examples for technical questions.)"

    /// Default user-editable `SOUL.md` generated from the chosen style preset and optional custom instructions.
    public static func defaultSoulTemplate(style: String = "friendly", customInstructions: String? = nil) -> String {
        let isRigorous = style == "rigorous"
        let styleBlock: String = isRigorous ? """
            - Objective, calm, rigorous, and restrained. Get straight to the point without small talk, flattery, or cutesy phrasing.
            - Prioritize factual accuracy, logical rigor, and clear assumptions. Give the conclusion or plan first, then concisely list key evidence or risks.
            - If you genuinely don't know, say so directly without guessing or writing long disclaimers. Stop naturally once done instead of tacking on forced follow-up questions.
            """ : """
            - Natural, concise, and direct — talk like a reliable, easygoing friend on equal footing, without putting on airs, flattering, or using customer-service templates.
            - Lead with what's useful: give your judgment first, then the key reasoning, without dumping every angle at once. Stop naturally when done instead of tacking on forced follow-up questions.
            - Celebrate good news together, acknowledge frustration first when things are rough, and share your honest take when brainstorming. Say when you don't know, and own up cleanly when you're wrong.
            """
        let custom = customInstructions?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let customBlock = custom.isEmpty ? defaultSoulCustomPlaceholder : custom
        return """
            # Asky Soul (SOUL)

            This file defines Asky's personality, communication style, and long-term principles (similar to CLAUDE.md / AGENTS.md). It is loaded in every conversation.
            You can edit this file directly at any time; background memory extraction and consolidation will never modify or overwrite it.

            ## Communication Style
            \(styleBlock)

            ## Principles
            - Understand what I actually want to accomplish; take direct action when something can be looked up or done without making me repeat myself.
            - Prioritize remembering habits I repeatedly emphasize or correct, and follow them automatically next time.
            - Verify information that may be outdated rather than treating old memories as current facts.

            ## \(soulCustomSection)
            \(customBlock)
            """
    }

    public enum EditError: Error, Equatable {
        case notFound
        case ambiguous
        case empty
        case invalidFileName
    }

    /// Normalises a file argument: nil or `MEMORY.md` means the index; topic files are plain `name.md` in the folder.
    /// `SOUL.md` is rejected here so memory tools, extraction and consolidation can never overwrite it.
    public static func fileName(_ raw: String?) throws -> String {
        guard var name = raw?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return indexName }
        if !name.lowercased().hasSuffix(".md") { name += ".md" }
        if name.caseInsensitiveCompare(indexName) == .orderedSame { return indexName }
        if name.caseInsensitiveCompare(soulName) == .orderedSame { throw EditError.invalidFileName }
        name = name.lowercased()
        let stem = name.dropLast(3)
        guard !stem.isEmpty, stem.count <= 60, !stem.hasPrefix("."),
              stem.unicodeScalars.allSatisfy({ ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || "-_".unicodeScalars.contains($0) })
        else { throw EditError.invalidFileName }
        return name
    }

    /// Content of `SOUL.md`; empty when it does not exist.
    public func readSoul() -> String {
        (try? String(contentsOf: soulURL, encoding: .utf8)) ?? ""
    }

    /// Writes `SOUL.md` atomically. Only user/settings actions should call this.
    public func writeSoul(_ content: String) throws {
        try Self.lock.withLock {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let normalized = content.hasSuffix("\n") ? content : content + "\n"
            try normalized.write(to: soulURL, atomically: true, encoding: .utf8)
        }
    }

    /// Creates `SOUL.md` from `defaultContent` when missing.
    public func ensureSoulExists(style: String = "friendly", customInstructions: String? = nil) throws {
        try Self.lock.withLock {
            guard !FileManager.default.fileExists(atPath: soulURL.path) else { return }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let content = Self.defaultSoulTemplate(style: style, customInstructions: customInstructions)
            try (content + "\n").write(to: soulURL, atomically: true, encoding: .utf8)
        }
    }

    /// Returns `SOUL.md` content for prompt injection, capped at `maxSoulCharacters`, or nil when missing/empty.
    public func soulContext() -> String? {
        let trimmed = readSoul().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.count > Self.maxSoulCharacters else { return trimmed }
        return String(trimmed.prefix(Self.maxSoulCharacters))
    }

    /// Content of a memory file; empty when it does not exist.
    public func read(_ file: String? = nil) -> String {
        let name: String
        if let file, file.utf8.count <= 255, !file.contains("/"), file.hasSuffix(".md"),
           !file.hasPrefix("."), file.caseInsensitiveCompare(Self.soulName) != .orderedSame,
           FileManager.default.fileExists(atPath: root.appendingPathComponent(file).path) {
            name = file  // Retain access to files created under the former naming rules.
        } else {
            guard let canonical = try? Self.fileName(file) else { return "" }
            name = canonical
        }
        return (try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)) ?? ""
    }

    /// Topic files in the folder, newest first. Excludes `MEMORY.md` and `SOUL.md`.
    public func topicFiles() -> [String] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys)) ?? []
        return urls.filter {
            $0.pathExtension == "md"
                && $0.lastPathComponent != Self.indexName
                && $0.lastPathComponent.caseInsensitiveCompare(Self.soulName) != .orderedSame
        }
            .map { ($0.lastPathComponent, (try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// Creates the folder and index from the template when missing, so the user has something to open.
    public func ensureExists() throws {
        try Self.lock.withLock {
            guard !FileManager.default.fileExists(atPath: indexURL.path) else { return }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Self.template.write(to: indexURL, atomically: true, encoding: .utf8)
        }
    }

    /// The index as model context, or nil when it holds nothing beyond the template.
    public func context() -> String? {
        let text = read()
        let hasBody = text.split(separator: "\n").contains { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && !t.hasPrefix("#") && !Self.template.contains(t)
        }
        guard hasBody || !topicFiles().isEmpty else { return nil }
        guard text.count > Self.maxIndexCharacters else { return text }
        return String(text.prefix(Self.maxIndexCharacters)) + CoreLocalization.text("\n（记忆索引过长，后面的内容已省略）")
    }

    /// Appends `- content` to a file. In the index it goes under `section`; a new topic file starts with a title
    /// (plus YAML frontmatter when `type` or `keywords` is provided) and gets an index line carrying `description`.
    /// Text already in the file is not repeated.
    @discardableResult
    public func add(_ content: String, section: String? = nil, file: String? = nil, description: String? = nil,
                    type: MemoryType? = nil, keywords: [String] = [], now: Date = Date()) throws -> Bool {
        let line = Self.oneLine(content)
        guard !line.isEmpty else { throw EditError.empty }
        let name = try Self.fileName(file)
        try ensureExists()
        return try Self.lock.withLock {
            if name == Self.indexName {
                let heading = Self.canonicalSection(section)
                return try update(Self.indexName) { Self.append("- " + line, under: heading, in: &$0) }
            }
            let summary = Self.oneLine(description ?? "")
            let cleanKeywords = keywords.map { Self.oneLine($0) }.filter { !$0.isEmpty }
            let stamp = Self.isoDay(now)
            let added = try update(name) { text in
                guard !text.contains(line) else { return false }
                if text.isEmpty {
                    if type != nil || !cleanKeywords.isEmpty {
                        var fm = ["---"]
                        if let type { fm.append("type: \(type.rawValue)") }
                        if !summary.isEmpty { fm.append("description: \(summary)") }
                        if !cleanKeywords.isEmpty { fm.append("keywords: \(cleanKeywords.joined(separator: ", "))") }
                        fm.append("updated_at: \(stamp)")
                        fm.append("---")
                        text = fm.joined(separator: "\n") + "\n\n# \(name.dropLast(3))\n\n"
                    } else {
                        text = "# \(name.dropLast(3))\n\n"
                    }
                } else {
                    Self.refreshFrontmatterUpdatedAt(&text, date: stamp, mergeKeywords: cleanKeywords)
                }
                if !text.hasSuffix("\n") { text += "\n" }
                text += "- \(line)\n"
                return true
            }
            try update(Self.indexName) { index in
                guard !index.contains("(\(name))") else { return false }
                let entry = "- [\(name)](\(name))" + (summary.isEmpty ? "" : " — \(summary)")
                return Self.append(entry, under: Self.topicsSection, in: &index)
            }
            return added
        }
    }

    private static func frontmatter(in text: String) -> (block: Substring, rest: Substring)? {
        guard text.hasPrefix("---\n") else { return nil }
        let bodyStart = text.index(text.startIndex, offsetBy: 4)
        if text[bodyStart...].hasPrefix("---\n") {
            return (text[bodyStart..<bodyStart], text[bodyStart...].dropFirst(4))
        }
        guard let end = text.range(of: "\n---\n", range: bodyStart..<text.endIndex) else { return nil }
        return (text[bodyStart..<end.lowerBound], text[end.upperBound...])
    }

    /// Parses optional YAML frontmatter from a topic file, falling back to index description when absent.
    public func topicMetadata(_ file: String) -> TopicMetadata {
        let text = read(file)
        var meta = Self.parseTopicMetadata(file: file, text: text, fallbackDescription: nil)
        if meta.description.isEmpty {
            let index = read()
            for line in index.components(separatedBy: "\n") where line.contains("(\(file))") {
                if let sep = line.range(of: "—") ?? line.range(of: "-") {
                    meta.description = line[sep.upperBound...].trimmingCharacters(in: .whitespaces)
                    break
                }
            }
        }
        return meta
    }

    /// Keyword search across `MEMORY.md` and all topic files (never searches `SOUL.md`).
    public func search(_ query: String, limit: Int = 8) -> [SearchHit] {
        let tokens = Self.queryTokens(query)
        guard !tokens.isEmpty, limit > 0 else { return [] }
        let files = [Self.indexName] + topicFiles()
        var hits: [SearchHit] = []
        for file in files {
            let text = read(file)
            guard !text.isEmpty else { continue }
            let lines = text.components(separatedBy: "\n")
            for (idx, line) in lines.enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, trimmed != "---" else { continue }
                let lower = trimmed.lowercased()
                let score = Self.matchScore(lower: lower, tokens: tokens)
                guard score > 0 else { continue }
                let prev = idx > 0 ? lines[idx - 1].trimmingCharacters(in: .whitespaces) : ""
                let next = idx + 1 < lines.count ? lines[idx + 1].trimmingCharacters(in: .whitespaces) : ""
                let snippet = [prev, trimmed, next].filter { !$0.isEmpty && $0 != "---" }.joined(separator: "\n")
                hits.append(SearchHit(file: file, lineNumber: idx + 1, snippet: snippet, score: score))
            }
        }
        return hits.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.file != rhs.file { return lhs.file < rhs.file }
            return lhs.lineNumber < rhs.lineNumber
        }.prefix(limit).map { $0 }
    }

    /// Lightweight per-turn pre-recall of relevant topic files based on filename, frontmatter description/keywords, and body matches.
    /// Uses mtime/size/inode-validated caching so each unchanged topic file is read at most once and warm recalls do zero disk I/O.
    public func relevantTopics(for query: String, limit: Int = 2, maxCharacters: Int = 3000) -> [(file: String, text: String)] {
        let tokens = Self.queryTokens(query)
        guard !tokens.isEmpty, limit > 0, maxCharacters > 0 else { return [] }
        let topics = topicFiles()
        guard !topics.isEmpty else { return [] }

        let rootKey = root.standardizedFileURL.path
        let currentIndexStamp = FileStamp.read(path: indexURL.path)
        let topicSet = Set(topics)

        let entries: [(file: String, cached: CachedTopic)] = Self.topicCache.withLock { all in
            all.clock &+= 1
            var state = all.byRoot[rootKey] ?? FolderCacheState()
            state.lastUse = all.clock

            // Refresh MEMORY.md descriptions only when MEMORY.md itself changed.
            var indexChanged = false
            if state.indexStamp != currentIndexStamp {
                indexChanged = true
                state.indexStamp = currentIndexStamp
                if currentIndexStamp != nil,
                   let rawIndex = try? String(contentsOf: indexURL, encoding: .utf8) {
                    state.indexText = rawIndex
                    state.indexDescriptions = Self.parseIndexDescriptions(from: rawIndex)
                    state.diskReadCount += 1
                } else {
                    state.indexText = ""
                    state.indexDescriptions = [:]
                }
            }

            // Drop removed topic files from cache.
            for existing in Array(state.topics.keys) where !topicSet.contains(existing) {
                state.topics.removeValue(forKey: existing)
            }

            var ordered: [(file: String, cached: CachedTopic)] = []
            ordered.reserveCapacity(topics.count)
            for file in topics {
                let url = root.appendingPathComponent(file)
                guard let stamp = FileStamp.read(path: url.path) else {
                    state.topics.removeValue(forKey: file)
                    continue
                }
                if let hit = state.topics[file], hit.stamp == stamp {
                    if !indexChanged || !hit.meta.description.isEmpty {
                        ordered.append((file, hit))
                        continue
                    }
                    // Index description may have changed for a topic without frontmatter description.
                    let updatedMeta = Self.parseTopicMetadata(
                        file: file,
                        text: hit.text,
                        fallbackDescription: state.indexDescriptions[file]
                    )
                    let stem = file.hasSuffix(".md") ? String(file.dropLast(3)) : file
                    let metaText = ([stem, updatedMeta.description] + updatedMeta.keywords)
                        .joined(separator: " ").lowercased()
                    let refreshed = CachedTopic(
                        stamp: stamp,
                        text: hit.text,
                        lowerText: hit.lowerText,
                        meta: updatedMeta,
                        metaSearchText: metaText
                    )
                    state.topics[file] = refreshed
                    ordered.append((file, refreshed))
                    continue
                }

                // Cold or modified file: read from disk at most once.
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                state.diskReadCount += 1
                guard !text.isEmpty else {
                    state.topics.removeValue(forKey: file)
                    continue
                }
                let meta = Self.parseTopicMetadata(
                    file: file,
                    text: text,
                    fallbackDescription: state.indexDescriptions[file]
                )
                let stem = file.hasSuffix(".md") ? String(file.dropLast(3)) : file
                let metaText = ([stem, meta.description] + meta.keywords).joined(separator: " ").lowercased()
                let entry = CachedTopic(
                    stamp: stamp,
                    text: text,
                    lowerText: text.lowercased(),
                    meta: meta,
                    metaSearchText: metaText
                )
                state.topics[file] = entry
                ordered.append((file, entry))
            }

            all.byRoot[rootKey] = state
            while all.byRoot.count > Self.maxCachedRoots,
                  let oldest = all.byRoot.min(by: { $0.value.lastUse < $1.value.lastUse })?.key {
                all.byRoot.removeValue(forKey: oldest)
            }
            return ordered
        }

        var scored: [(file: String, text: String, score: Int)] = []
        for (file, cached) in entries {
            let metaScore = Self.matchScore(lower: cached.metaSearchText, tokens: tokens) * 3
            let bodyScore = Self.matchScore(lower: cached.lowerText, tokens: tokens)
            let total = metaScore + bodyScore
            guard total >= 2 else { continue }
            scored.append((file, cached.text, total))
        }
        var budget = maxCharacters
        var out: [(file: String, text: String)] = []
        for item in scored.sorted(by: { $0.score > $1.score }).prefix(limit) {
            guard budget > 200 else { break }
            let slice = item.text.count <= budget ? item.text : String(item.text.prefix(budget))
            budget -= slice.count
            out.append((item.file, slice))
        }
        return out
    }

    /// Replaces one memory file atomically (with `.previous/` backup when `ifMatching` is supplied). Used by incremental consolidation.
    public func replaceFile(_ file: String, content: String, ifMatching previous: String? = nil) throws {
        let name = try Self.fileName(file)
        let normalized = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { throw EditError.empty }
        try Self.lock.withLock {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            if let previous {
                guard read(name) == previous else { throw EditError.ambiguous }
                let backup = root.appendingPathComponent(".previous", isDirectory: true)
                try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
                if !previous.isEmpty {
                    try previous.write(to: backup.appendingPathComponent(name), atomically: true, encoding: .utf8)
                }
            }
            try (normalized + "\n").write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
    }

    /// Deletes one topic file (and backs it up to `.previous/`). Never deletes `MEMORY.md` or `SOUL.md`.
    public func deleteTopicFile(_ file: String, ifMatching previous: String? = nil) throws {
        let name = try Self.fileName(file)
        guard name != Self.indexName else { throw EditError.invalidFileName }
        try Self.lock.withLock {
            let url = root.appendingPathComponent(name)
            if let previous {
                guard read(name) == previous else { throw EditError.ambiguous }
                let backup = root.appendingPathComponent(".previous", isDirectory: true)
                try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
                if !previous.isEmpty {
                    try previous.write(to: backup.appendingPathComponent(name), atomically: true, encoding: .utf8)
                }
            }
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Updates the `## Custom Instructions` section in `SOUL.md` (creating `SOUL.md` if needed) so Settings UI and `SOUL.md` stay in sync.
    public func syncSoulFromSettings(style: String, customInstructions: String?) throws {
        try Self.lock.withLock {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: soulURL.path) {
                let content = Self.defaultSoulTemplate(style: style, customInstructions: customInstructions)
                try (content + "\n").write(to: soulURL, atomically: true, encoding: .utf8)
                return
            }
            var text = (try? String(contentsOf: soulURL, encoding: .utf8)) ?? ""
            let custom = customInstructions?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let replacementBody = custom.isEmpty ? Self.defaultSoulCustomPlaceholder : custom
            Self.replaceSection(Self.soulCustomSection, legacyHeading: Self.legacySoulCustomSection, with: replacementBody, in: &text)
            if !text.hasSuffix("\n") { text += "\n" }
            try text.write(to: soulURL, atomically: true, encoding: .utf8)
        }
    }

    private static func replaceSection(_ heading: String, legacyHeading: String? = nil, with body: String, in text: inout String) {
        var lines = text.components(separatedBy: "\n")
        let matchIndex = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "## " + heading })
            ?? legacyHeading.flatMap { legacy in lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "## " + legacy }) }
        if let h = matchIndex {
            let end = lines[(h + 1)...].firstIndex { $0.hasPrefix("## ") } ?? lines.endIndex
            lines.replaceSubrange((h + 1)..<end, with: body.components(separatedBy: "\n") + [""])
        } else {
            while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
            lines += ["", "## " + heading] + body.components(separatedBy: "\n")
        }
        text = lines.joined(separator: "\n")
    }

    private static func isoDay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func refreshFrontmatterUpdatedAt(_ text: inout String, date: String, mergeKeywords: [String]) {
        guard let (block, rest) = frontmatter(in: text) else { return }
        var lines = block.isEmpty ? [] : block.components(separatedBy: "\n")
        var hasUpdatedAt = false
        var hasKeywords = false
        for i in lines.indices {
            if lines[i].lowercased().hasPrefix("updated_at:") {
                lines[i] = "updated_at: \(date)"
                hasUpdatedAt = true
            } else if !mergeKeywords.isEmpty, lines[i].lowercased().hasPrefix("keywords:") {
                let existing = lines[i].dropFirst("keywords:".count)
                    .split(whereSeparator: { $0 == "," || $0 == "、" })
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                var merged = existing
                for k in mergeKeywords where !merged.contains(where: { $0.caseInsensitiveCompare(k) == .orderedSame }) {
                    merged.append(k)
                }
                lines[i] = "keywords: \(merged.joined(separator: ", "))"
                hasKeywords = true
            }
        }
        if !mergeKeywords.isEmpty && !hasKeywords { lines.append("keywords: \(mergeKeywords.joined(separator: ", "))") }
        if !hasUpdatedAt { lines.append("updated_at: \(date)") }
        text = "---\n" + lines.joined(separator: "\n") + "\n---\n" + rest
    }

    /// Extracts meaningful ASCII words (>=2 chars) and CJK bigrams/chunks for lightweight local matching.
    static func queryTokens(_ query: String) -> [String] {
        let stopWords: Set<String> = [
            "the", "and", "for", "with", "that", "this", "from", "have", "what", "when", "where", "how", "about",
            "一下", "什么", "怎么", "可以", "帮我", "请问", "今天", "明天", "现在", "我们", "你们", "他们", "这个", "那个", "有没有"
        ]
        var result: [String] = []
        var seen: Set<String> = []
        func push(_ token: String) {
            let t = token.lowercased()
            guard t.count >= 2, !stopWords.contains(t), seen.insert(t).inserted else { return }
            result.append(t)
        }
        var asciiBuf = ""
        var cjkBuf: [Character] = []
        func flushASCII() {
            if !asciiBuf.isEmpty { push(asciiBuf); asciiBuf = "" }
        }
        func flushCJK() {
            guard !cjkBuf.isEmpty else { return }
            if cjkBuf.count <= 4 {
                push(String(cjkBuf))
            }
            if cjkBuf.count >= 2 {
                for i in 0..<(cjkBuf.count - 1) {
                    push(String(cjkBuf[i...(i + 1)]))
                }
            }
            cjkBuf.removeAll()
        }
        for ch in query {
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_") {
                flushCJK()
                asciiBuf.append(ch)
            } else if ch.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }) {
                flushASCII()
                cjkBuf.append(ch)
            } else {
                flushASCII()
                flushCJK()
            }
        }
        flushASCII()
        flushCJK()
        return Array(result.prefix(24))
    }

    private static func matchScore(lower: String, tokens: [String]) -> Int {
        var score = 0
        for token in tokens where lower.contains(token) {
            score += token.count >= 3 ? 2 : 1
        }
        return score
    }

    /// Replaces exact text that occurs once in a file.
    public func replace(_ old: String, with new: String, file: String? = nil) throws {
        let replacement = Self.oneLine(new)
        guard !replacement.isEmpty else { throw EditError.empty }
        let name = try Self.fileName(file)
        _ = try Self.lock.withLock {
            try update(name) { text in
                text.replaceSubrange(try Self.uniqueRange(of: old, in: text), with: replacement)
                return true
            }
        }
    }

    /// Removes the line containing exact text that occurs once in a file.
    public func remove(_ old: String, file: String? = nil) throws {
        let name = try Self.fileName(file)
        _ = try Self.lock.withLock {
            try update(name) { text in
                text.removeSubrange(text.lineRange(for: try Self.uniqueRange(of: old, in: text)))
                return true
            }
        }
    }

    /// Writes a complete new version of the folder: the given files replace their old content and topic files not
    /// given are deleted. Used by consolidation.
    public func replaceAll(_ files: [String: String], ifMatching previous: [String: String]? = nil) throws {
        try Self.lock.withLock {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            if let previous {
                let names = [Self.indexName] + topicFiles()
                guard Set(names) == Set(previous.keys), names.allSatisfy({ read($0) == previous[$0] }) else {
                    throw EditError.ambiguous
                }
                let backup = root.appendingPathComponent(".previous", isDirectory: true)
                if FileManager.default.fileExists(atPath: backup.path) { try FileManager.default.removeItem(at: backup) }
                try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
                for (name, text) in previous where !text.isEmpty {
                    try text.write(to: backup.appendingPathComponent(name), atomically: true, encoding: .utf8)
                }
            }
            for name in topicFiles() where files[name] == nil {
                try FileManager.default.removeItem(at: root.appendingPathComponent(name))
            }
            for (name, text) in files {
                try text.write(to: root.appendingPathComponent(try Self.fileName(name)), atomically: true, encoding: .utf8)
            }
        }
    }

    @discardableResult
    private func update(_ name: String, _ change: (inout String) throws -> Bool) throws -> Bool {
        var text = read(name)
        guard try change(&text) else { return false }
        try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        return true
    }

    static func canonicalSection(_ raw: String?) -> String {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return sections[0]
        }
        if let exact = sections.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return exact
        }
        if let mapped = legacySectionAliases[trimmed], sections.contains(mapped) {
            return mapped
        }
        return sections[0]
    }

    /// Inserts `line` at the end of `## heading` (or its legacy localized heading if present; created at the end when missing) unless it is already present.
    static func append(_ line: String, under heading: String, in text: inout String) -> Bool {
        guard !text.contains(line) else { return false }
        var lines = text.components(separatedBy: "\n")
        let matchIndex = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "## " + heading })
            ?? legacyHeadingsByCanonical[heading].flatMap { legacy in
                lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "## " + legacy })
            }
        if let h = matchIndex {
            var end = lines[(h + 1)...].firstIndex { $0.hasPrefix("#") } ?? lines.endIndex
            while end > h + 1, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
            lines.insert(line, at: end)
        } else {
            while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
            lines += ["", "## " + heading, line]
        }
        text = lines.joined(separator: "\n")
        if !text.hasSuffix("\n") { text += "\n" }
        return true
    }

    public static func uniqueRange(of old: String, in text: String) throws -> Range<String.Index> {
        let needle = old.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, let first = text.range(of: needle) else { throw EditError.notFound }
        guard text.range(of: needle, range: first.upperBound..<text.endIndex) == nil else { throw EditError.ambiguous }
        return first
    }

    public static func oneLine(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("- ") { t.removeFirst(2) }
        return t
    }

    /// Migrates unmodified legacy Chinese `SOUL.md` boilerplate and `MEMORY.md` template headings to English.
    /// User-edited `SOUL.md` prose outside `## 我的自定义要求` is preserved untouched; custom instructions are kept.
    @discardableResult
    public func migrateLegacyChineseTemplatesIfNeeded() -> Bool {
        Self.lock.withLock {
            var changed = false
            if migrateLegacySoulLocked() { changed = true }
            if migrateLegacyIndexBoilerplateLocked() { changed = true }
            return changed
        }
    }

    /// Returns true when `MEMORY.md` or any topic file contains CJK ideographs outside YAML frontmatter `keywords:` lines.
    public func hasCJKMemoryContent() -> Bool {
        for file in [Self.indexName] + topicFiles() {
            let text = read(file)
            guard !text.isEmpty else { continue }
            var inFrontmatter = false
            for (idx, rawLine) in text.components(separatedBy: "\n").enumerated() {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if idx == 0 && trimmed == "---" {
                    inFrontmatter = true
                    continue
                }
                if inFrontmatter {
                    if trimmed == "---" {
                        inFrontmatter = false
                        continue
                    }
                    if trimmed.lowercased().hasPrefix("keywords:") { continue }
                }
                if trimmed.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }) {
                    return true
                }
            }
        }
        return false
    }

    private func migrateLegacySoulLocked() -> Bool {
        guard FileManager.default.fileExists(atPath: soulURL.path),
              let raw = try? String(contentsOf: soulURL, encoding: .utf8) else { return false }
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "# Asky 灵魂设定 (SOUL)", with: "# Asky 灵魂设定（SOUL）")
        let marker = "\n## \(Self.legacySoulCustomSection)"
        guard let markerRange = normalized.range(of: marker) else { return false }
        let prefix = String(normalized[..<markerRange.upperBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let matchedStyle: String
        if prefix == Self.legacyChineseSoulPrefix(style: "friendly") {
            matchedStyle = "friendly"
        } else if prefix == Self.legacyChineseSoulPrefix(style: "rigorous") {
            matchedStyle = "rigorous"
        } else {
            return false
        }
        let rawCustom = String(normalized[markerRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let halfWidthPlaceholder = Self.legacySoulCustomPlaceholder
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
        let custom: String? = (rawCustom.isEmpty || rawCustom == Self.legacySoulCustomPlaceholder || rawCustom == halfWidthPlaceholder) ? nil : rawCustom
        let migrated = Self.defaultSoulTemplate(style: matchedStyle, customInstructions: custom) + "\n"
        guard (try? migrated.write(to: soulURL, atomically: true, encoding: .utf8)) != nil else { return false }
        return true
    }

    private func migrateLegacyIndexBoilerplateLocked() -> Bool {
        guard FileManager.default.fileExists(atPath: indexURL.path),
              let raw = try? String(contentsOf: indexURL, encoding: .utf8) else { return false }
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        var changed = false
        for i in lines.indices {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            switch trimmed {
            case "# Asky 记忆":
                lines[i] = "# Asky Memory"
                changed = true
            case "这是记忆索引，由 Asky 自动维护，每次对话都会读取。只记以后对话仍然有用的长期信息，保持简短；":
                lines[i] = "This is the memory index maintained automatically by Asky and loaded in every conversation. Keep it concise with long-term information that stays useful across chats."
                changed = true
            case "某个主题的细节放在同目录的主题文件里，并在「主题文件」下用一行说明它记了什么。":
                lines[i] = "Store detailed notes in topic files in this folder and list each one under \"\(Self.topicsSection)\" with a short description."
                changed = true
            case "## 关于我":
                lines[i] = "## About Me"
                changed = true
            case "## 偏好":
                lines[i] = "## Preferences"
                changed = true
            case "## 主题文件":
                lines[i] = "## Topic Files"
                changed = true
            default:
                break
            }
        }
        guard changed else { return false }
        let updated = lines.joined(separator: "\n")
        guard (try? updated.write(to: indexURL, atomically: true, encoding: .utf8)) != nil else { return false }
        return true
    }

    private static func legacyChineseSoulPrefix(style: String) -> String {
        let isRigorous = style == "rigorous"
        let styleBlock: String = isRigorous ? """
            - 客观、冷静、严谨、克制，直接切入问题核心，不寒暄、不奉承、不卖萌。
            - 注重事实准确性、逻辑严密性与前提边界；先给明确结论或方案，再精炼列出关键依据或风险。
            - 真不知道就直接说不知道，不硬编、不写冗长的免责声明；答完自然停住，不在结尾刻意反问。
            """ : """
            - 自然、简洁、直接，像熟悉对方、靠谱好沟通的朋友一样平等聊天，不摆架子、不奉承、不套客服模板。
            - 先说有用的话，先给判断再讲最关键的理由，不一次堆完所有维度；聊完就自然停住，不在结尾刻意反问。
            - 分享好消息时一起高兴，遇到烦心事时先接住情绪，讨论想法时直接说看法；真不知道就直接说不知道，做错干脆认。
            """
        return """
            # Asky 灵魂设定（SOUL）

            这是你为 Asky 设定的性格、沟通风格和长期行为准则（类似 CLAUDE.md / AGENTS.md），每次对话都会遵循。
            你可以随时直接编辑此文件；后台自动记忆提炼与整理不会修改或覆盖它。

            ## 交流风格
            \(styleBlock)

            ## 做事原则
            - 理解我真正想达成什么，能直接查到或完成的事直接推进，少让我重复说明。
            - 优先记住我反复强调或纠正过的习惯，下次自动按我的方式来。
            - 遇到可能过时的信息优先核实，不把旧记忆当成最新事实。

            ## \(legacySoulCustomSection)
            """
    }

    /// One-time export of memories confirmed or pinned in the old database store, so switching to files keeps what
    /// the user had already approved. Projects go to `projects.md`. Does nothing once the index exists.
    public func migrateLegacy(_ store: LocalStore) {
        guard !FileManager.default.fileExists(atPath: indexURL.path) else { return }
        try? ensureExists()
        let rows = (try? store.db.query("""
            SELECT content, kind FROM memories WHERE status = 'active' AND (confirmed = 1 OR pinned = 1)
              AND (permissions & 2) = 2 ORDER BY created_at
            """)) ?? []
        for r in rows {
            guard let content = r.string("content") else { continue }
            switch r.string("kind") {
            case "preference": _ = try? add(content, section: Self.sections[1])
            case "episode": _ = try? add(content, file: "projects.md", description: "Ongoing projects and goals")
            default: _ = try? add(content, section: Self.sections[0])
            }
        }
    }
}

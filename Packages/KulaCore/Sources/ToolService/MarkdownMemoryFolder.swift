import Darwin
import Foundation
import NaturalLanguage
import os
import Contracts
import LocalStore

/// Long-term memory is a folder of Markdown files maintained by Asky, laid out like Codex's memory summary:
/// `MEMORY.md` is a short index (who the user is, preferences, and one line per topic file) given to every
/// conversation; topic files hold details and are read on demand. Extraction and the memory tools change files by
/// appending a line or replacing / removing exact text; `MemoryConsolidator` applies verified line operations.
public struct MarkdownMemoryFolder: Sendable {
    public static let directoryName = "Memory"
    public static let indexName = "MEMORY.md"
    public static let soulName = "SOUL.md"
    public static let archiveDirectoryName = ".archive"
    /// Soft-archived memory entries and retired topic files are retained for 30 days before auto-purge.
    public static let archiveRetention: TimeInterval = 30 * 24 * 3600
    /// Minimum session idle duration (30 minutes) before background automatic updates may write `SOUL.md`,
    /// preventing mid-conversation System Prompt mutations from busting prompt prefix KV cache.
    public static let soulQuietPeriod: TimeInterval = 30 * 60
    public static let pendingSoulContentKey = "memory.soul.pendingContent"
    public static let pendingSoulBaseHashKey = "memory.soul.pendingBaseHash"
    public static let lastActiveConversationAtKey = "memory.soul.lastActiveConversationAt"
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

    public struct ArchivedMemoryItem: Equatable, Sendable, Identifiable {
        public enum Kind: String, Codable, Sendable {
            case topicFile = "topic"
            case entry = "entry"
        }

        public var id: String
        public var archiveFile: String
        public var originalFile: String
        public var section: String?
        public var kind: Kind
        public var archivedAt: Date
        public var content: String

        public init(
            id: String,
            archiveFile: String,
            originalFile: String,
            section: String? = nil,
            kind: Kind,
            archivedAt: Date,
            content: String
        ) {
            self.id = id
            self.archiveFile = archiveFile
            self.originalFile = originalFile
            self.section = section
            self.kind = kind
            self.archivedAt = archivedAt
            self.content = content
        }
    }

    public enum SoulBackgroundWriteOutcome: Sendable, Equatable {
        case applied
        case deferredUntilQuiet(lastActiveAt: Date)
        case unchanged
    }

    public let root: URL
    let localStore: LocalStore?
    static let lock = NSLock()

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

    public init(root: URL) { self.root = root; localStore = nil }
    public init(_ store: LocalStore) { localStore = store; root = store.root.appendingPathComponent(Self.directoryName, isDirectory: true) }

    public var indexURL: URL { root.appendingPathComponent(Self.indexName) }
    public var soulURL: URL { root.appendingPathComponent(Self.soulName) }
    public var archiveDirectoryURL: URL { root.appendingPathComponent(Self.archiveDirectoryName, isDirectory: true) }

    public static let template = """
        # Asky Memory

        This is the memory index maintained automatically by Asky and loaded in every conversation. Keep it concise with long-term information that stays useful across chats.
        Store detailed notes in topic files in this folder and list each one under "\(topicsSection)" with a short description.

        \((sections + [topicsSection]).map { "## \($0)\n" }.joined(separator: "\n"))
        """

    public static let soulCustomSection = "Custom Instructions"
    static let legacySoulCustomSection = "我的自定义要求"
    static let legacySoulCustomPlaceholder = "（可在这里补充你的称呼、回答篇幅偏好、语言习惯或长期原则，例如：叫我 Alex；技术问题优先给 Swift 示例）"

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

    /// Writes `SOUL.md` atomically. Foreground user/settings actions should call this directly.
    /// Background automatic updates MUST go through `writeSoulAutomatically(_:in:quietPeriod:now:)` so they
    /// respect the 30-minute conversation quiet gate and never bust KV cache mid-conversation.
    public func writeSoul(_ content: String) throws {
        try Self.lock.withLock {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let normalized = content.hasSuffix("\n") ? content : content + "\n"
            try normalized.write(to: soulURL, atomically: true, encoding: .utf8)
        }
    }

    /// Returns the most recent conversation activity timestamp recorded in `store`, if any.
    public static func latestConversationActivity(in store: LocalStore) -> Date? {
        let msgDate = (try? store.db.query(
            "SELECT MAX(created_at) AS latest FROM messages WHERE role IN ('user', 'assistant', 'tool')"
        ))?.first?.date("latest")
        let convDate = (try? store.db.query(
            "SELECT MAX(updated_at) AS latest FROM conversations"
        ))?.first?.date("latest")
        let explicitDate = store.setting(lastActiveConversationAtKey)
            .flatMap(Double.init)
            .map(Date.init(timeIntervalSince1970:))
        return [msgDate, convDate, explicitDate].compactMap { $0 }.max()
    }

    /// Returns true when at least `quietPeriod` (default 30 minutes) has elapsed since the most recent active conversation,
    /// or when no conversation activity has been recorded yet.
    public static func isSoulQuietPeriodSatisfied(
        in store: LocalStore,
        quietPeriod: TimeInterval = soulQuietPeriod,
        now: Date = Date()
    ) -> Bool {
        guard let lastActive = latestConversationActivity(in: store) else { return true }
        return now.timeIntervalSince(lastActive) >= quietPeriod
    }

    /// Background automatic write gate for `SOUL.md`: writes to disk only when the user has been idle from
    /// active dialogue for at least `quietPeriod` (default 30 minutes). Otherwise stages the update in `store`
    /// without mutating `SOUL.md` on disk, preserving System Prompt prefix KV cache during active chats.
    @discardableResult
    public func writeSoulAutomatically(
        _ content: String,
        in store: LocalStore,
        quietPeriod: TimeInterval = soulQuietPeriod,
        now: Date = Date()
    ) throws -> SoulBackgroundWriteOutcome {
        let normalized = content.hasSuffix("\n") ? content : content + "\n"
        let current = readSoul()
        if current == normalized {
            store.setSetting(Self.pendingSoulContentKey, nil)
            store.setSetting(Self.pendingSoulBaseHashKey, nil)
            return .unchanged
        }
        if let lastActive = Self.latestConversationActivity(in: store),
           now.timeIntervalSince(lastActive) < quietPeriod {
            store.setSetting(Self.pendingSoulContentKey, normalized)
            store.setSetting(Self.pendingSoulBaseHashKey, Self.contentDigest(current))
            return .deferredUntilQuiet(lastActiveAt: lastActive)
        }
        try writeSoul(normalized)
        store.setSetting(Self.pendingSoulContentKey, nil)
        store.setSetting(Self.pendingSoulBaseHashKey, nil)
        return .applied
    }

    /// Flushes any staged background `SOUL.md` update once the 30-minute conversation quiet period has elapsed.
    /// Drops the staged update without clobbering if the user manually edited `SOUL.md` in the meantime.
    @discardableResult
    public func flushPendingSoulIfQuiet(
        in store: LocalStore,
        quietPeriod: TimeInterval = soulQuietPeriod,
        now: Date = Date()
    ) throws -> Bool {
        guard let pending = store.setting(Self.pendingSoulContentKey), !pending.isEmpty else { return false }
        guard Self.isSoulQuietPeriodSatisfied(in: store, quietPeriod: quietPeriod, now: now) else { return false }
        let current = readSoul()
        if let expectedBaseHash = store.setting(Self.pendingSoulBaseHashKey),
           Self.contentDigest(current) != expectedBaseHash {
            // User manually edited SOUL.md while the background update was deferred; keep user's edit.
            store.setSetting(Self.pendingSoulContentKey, nil)
            store.setSetting(Self.pendingSoulBaseHashKey, nil)
            return false
        }
        try writeSoul(pending)
        store.setSetting(Self.pendingSoulContentKey, nil)
        store.setSetting(Self.pendingSoulBaseHashKey, nil)
        return true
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

    /// Topic files in the folder, newest first. Excludes `MEMORY.md`, `SOUL.md`, and hidden entries (`.archive`, `.previous`).
    public func topicFiles() -> [String] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys)) ?? []
        return urls.filter {
            !$0.lastPathComponent.hasPrefix(".")
                && $0.pathExtension == "md"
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
                    type: MemoryType? = nil, keywords: [String] = [], now: Date = Date(),
                    provenanceSource: String? = nil, isExplicitUserRequest: Bool = true,
                    guardStore: LocalStore? = nil) throws -> Bool {
        guard !MemoryExtractionSanitizer.unstamped(content).isEmpty else { throw EditError.empty }
        let normalized = MemoryLineKindParser.normalizeForStorage(MemoryExtractionSanitizer.unstamped(content), defaultSection: section)
        let line = try MemoryExtractionSanitizer.stamped(normalized, source: provenanceSource)
        let name = try Self.fileName(file)
        try ensureExists()
        let added = try Self.lock.withLock {
            if name == Self.indexName && !isExplicitUserRequest {
                let store = guardStore ?? localStore
                if MemoryEphemeralDetector.isEphemeralProgress(line) || store.map({ readdGuard(line, in: $0, now: now) }) == true {
                    try journalLocked(["- " + line], in: store, now: now)
                    return false
                }
            }
            let wrote = try update(name) { text in
                let incoming = MemoryLineKindParser.parse(line)
                let explicitTag = MemoryLineKindParser.parse(content).hasExplicitTag
                let duplicate = MemoryLineAddress.entries(in: text, file: name).contains {
                    let existing = $0.parsed
                    return existing.body == incoming.body && (!explicitTag || existing.kind == incoming.kind)
                }
                if name == Self.indexName {
                    return !duplicate && Self.append("- " + line, under: Self.canonicalSection(section), in: &text)
                }
                let before = text
                Self.enrichTopic(&text, file: name, content: line, keywords: keywords,
                                 type: type, description: description, now: now)
                if duplicate { return before != text }
                if !text.hasSuffix("\n") { text += "\n" }
                text += "- \(line)\n"
                return true
            }
            if name != Self.indexName {
                try update(Self.indexName) { index in
                    let before = index
                    Self.registerTopic(name, description: description, in: &index)
                    return index != before
                }
            }
            return wrote
        }
        if added {
            MemorySemanticEngine.shared.invalidate(rootPath: root.path, file: name)
        }
        return added
    }

    static func frontmatter(in text: String) -> (block: Substring, rest: Substring)? {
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

    /// Hybrid cross-lingual search across `MEMORY.md` and all topic files (never searches `SOUL.md` or `.archive/`).
    /// Combines bilingual lexical matching, cross-lingual stem/concept expansion, and cached macOS `NaturalLanguage`
    /// (`NLEmbedding`) cosine similarity without ever blocking the main thread or Swift's cooperative pool (E27/E30).
    /// Cold embeddings are warmed asynchronously on a GCD utility queue; use `searchAsync(_:limit:)` to await fresh
    /// `NLEmbedding` scoring off the cooperative pool.
    public func search(_ query: String, limit: Int = 8) -> [SearchHit] {
        performSearch(query, limit: limit, allowSynchronousEmbedding: false)
    }

    /// Labeled `query:` convenience overload for `search(_:limit:)`.
    public func search(query: String, limit: Int = 8) -> [SearchHit] {
        search(query, limit: limit)
    }

    /// Offloads filesystem reads and batched `NaturalLanguage` embedding similarity to a GCD utility queue (E27).
    public func searchAsync(_ query: String, limit: Int = 8) async -> [SearchHit] {
        (try? await blockingWork {
            self.performSearch(query, limit: limit, allowSynchronousEmbedding: true)
        }) ?? []
    }

    private func performSearch(_ query: String, limit: Int, allowSynchronousEmbedding: Bool) -> [SearchHit] {
        let profile = MemoryCrossLingualQuery(query: query)
        guard !profile.isEmpty, limit > 0 else { return [] }
        let files = [Self.indexName] + topicFiles()
        var snapshots: [(file: String, text: String, meta: TopicMetadata)] = []
        for file in files {
            let text = read(file)
            guard !text.isEmpty else { continue }
            snapshots.append((file, text, topicMetadata(file)))
        }
        guard !snapshots.isEmpty else { return [] }

        if !allowSynchronousEmbedding {
            MemorySemanticEngine.shared.scheduleWarmUp(
                rootPath: root.path,
                files: snapshots.map { ($0.file, $0.text, $0.meta) },
                query: profile
            )
        }

        var hits: [SearchHit] = []
        for snap in snapshots {
            let lines = snap.text.components(separatedBy: "\n")
            let metaText = ([snap.file.hasSuffix(".md") ? String(snap.file.dropLast(3)) : snap.file,
                             snap.meta.description] + snap.meta.keywords).joined(separator: " ").lowercased()

            var bodyLines: [(index: Int, trimmed: String)] = []
            var inFrontmatter = false
            for (idx, line) in lines.enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if idx == 0 && trimmed == "---" {
                    inFrontmatter = true
                    continue
                }
                if inFrontmatter {
                    if trimmed == "---" { inFrontmatter = false }
                    continue
                }
                guard !trimmed.isEmpty, trimmed != "---" else { continue }
                bodyLines.append((idx, trimmed))
            }

            // Prepare topic + all body-line vectors in at most ONE batched `queue.sync` per file (only when
            // `allowSynchronousEmbedding == true` inside GCD `blockingWork`; pure lock-read otherwise).
            let batch = MemorySemanticEngine.shared.prepareFileSearchBatch(
                rootPath: root.path,
                file: snap.file,
                text: snap.text,
                description: metaText,
                keywords: snap.meta.keywords,
                bodyLines: bodyLines,
                query: profile,
                allowSynchronousEmbedding: allowSynchronousEmbedding
            )
            let fileMetaBoost = MemorySemanticEngine.fileTopicBoost(
                metaText: metaText,
                query: profile,
                fileCache: batch.fileCache,
                queryCache: batch.queryCache
            )

            for (idx, trimmed) in bodyLines {
                let lower = trimmed.lowercased()
                let lexical = Self.hybridLexicalScore(lower: lower, query: profile)
                let semantic = MemorySemanticEngine.lineSemanticBonus(
                    lineIndex: idx,
                    fileCache: batch.fileCache,
                    queryCache: batch.queryCache
                )
                // When the file's bilingual frontmatter strongly matches the query (e.g. Chinese keywords
                // pointing to an English topic file), surface its bullet lines even if the line itself is English-only.
                let bulletMetaBonus = (trimmed.hasPrefix("- ") && fileMetaBoost >= 4 && (lexical > 0 || semantic > 0 || lines.count <= 25))
                    ? min(3, fileMetaBoost / 2)
                    : 0
                let score = lexical + semantic + bulletMetaBonus
                guard score > 0 else { continue }
                let prev = idx > 0 ? lines[idx - 1].trimmingCharacters(in: .whitespaces) : ""
                let next = idx + 1 < lines.count ? lines[idx + 1].trimmingCharacters(in: .whitespaces) : ""
                let snippet = [prev, trimmed, next].filter { !$0.isEmpty && $0 != "---" }.joined(separator: "\n")
                hits.append(SearchHit(file: snap.file, lineNumber: idx + 1, snippet: snippet, score: score))
            }
        }
        return hits.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.file != rhs.file { return lhs.file < rhs.file }
            return lhs.lineNumber < rhs.lineNumber
        }.prefix(limit).map { $0 }
    }

    /// Lightweight per-turn pre-recall of relevant topic files based on bilingual frontmatter description/keywords,
    /// cross-lingual stem/concept expansion, body matches, and cached `NaturalLanguage` (`NLEmbedding`) similarity.
    /// Uses mtime/size/inode-validated caching so unchanged topic files do zero disk I/O; cold embeddings warm asynchronously on GCD (E27/E30).
    public func relevantTopics(for query: String, limit: Int = 2, maxCharacters: Int = 3000) -> [(file: String, text: String)] {
        performRelevantTopics(for: query, limit: limit, maxCharacters: maxCharacters, allowSynchronousEmbedding: false)
    }

    /// Offloads topic pre-recall and `NaturalLanguage` semantic scoring to a GCD utility queue (E27).
    public func relevantTopicsAsync(for query: String, limit: Int = 2, maxCharacters: Int = 3000) async -> [(file: String, text: String)] {
        (try? await blockingWork {
            self.performRelevantTopics(for: query, limit: limit, maxCharacters: maxCharacters, allowSynchronousEmbedding: true)
        }) ?? []
    }

    private func performRelevantTopics(
        for query: String,
        limit: Int,
        maxCharacters: Int,
        allowSynchronousEmbedding: Bool
    ) -> [(file: String, text: String)] {
        let profile = MemoryCrossLingualQuery(query: query)
        guard !profile.isEmpty, limit > 0, maxCharacters > 0 else { return [] }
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
        guard !entries.isEmpty else { return [] }

        if !allowSynchronousEmbedding {
            MemorySemanticEngine.shared.scheduleWarmUp(
                rootPath: root.path,
                files: entries.map { ($0.file, $0.cached.text, $0.cached.meta) },
                query: profile
            )
        }

        var scored: [(file: String, text: String, score: Int)] = []
        for (file, cached) in entries {
            let metaLexical = Self.hybridLexicalScore(lower: cached.metaSearchText, query: profile) * 3
            let bodyLexical = Self.hybridLexicalScore(lower: cached.lowerText, query: profile)
            let semanticScore = MemorySemanticEngine.shared.topicSemanticScore(
                rootPath: root.path,
                file: file,
                text: cached.text,
                description: cached.meta.description,
                keywords: cached.meta.keywords,
                query: profile,
                allowSynchronousEmbedding: allowSynchronousEmbedding
            )
            let total = metaLexical + bodyLexical + semanticScore
            guard total >= 2 else { continue }
            scored.append((file, cached.text, total))
        }
        var budget = maxCharacters
        var out: [(file: String, text: String)] = []
        for item in scored.sorted(by: {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.file < $1.file
        }).prefix(limit) {
            guard budget > 200 else { break }
            let slice = item.text.count <= budget ? item.text : String(item.text.prefix(budget))
            budget -= slice.count
            out.append((item.file, slice))
        }
        return out
    }

    /// Replaces one memory file atomically (with `.previous/` backup and `.archive/YYYY-MM.md` soft-archiving
    /// of removed entries when `ifMatching` is supplied). Used by incremental consolidation.
    public func replaceFile(_ file: String, content: String, ifMatching previous: String? = nil, now: Date = Date(),
                            authorizedRemovals: Set<String>? = nil) throws {
        let name = try Self.fileName(file)
        var normalized = content.trimmingCharacters(in: .whitespacesAndNewlines)
        try Self.lock.withLock {
            if let authorizedRemovals {
                normalized = MemoryPutBackGuard.putBackDroppedLines(before: read(name), after: normalized, file: name,
                                                                    authorizedRemovals: authorizedRemovals).reconciled
            }
            guard !normalized.isEmpty else { throw EditError.empty }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            if let previous {
                guard read(name) == previous else { throw EditError.ambiguous }
                let backup = root.appendingPathComponent(".previous", isDirectory: true)
                try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
                if !previous.isEmpty {
                    try previous.write(to: backup.appendingPathComponent(name), atomically: true, encoding: .utf8)
                }
                let removedEntries = Self.diffRemovedBulletEntries(from: previous, to: normalized + "\n", file: name)
                for entry in removedEntries {
                    try archiveRecordLocked(
                        kind: .entry,
                        originalFile: name,
                        section: entry.section,
                        content: entry.line,
                        now: now
                    )
                }
            }
            try (normalized + "\n").write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
            _ = try? purgeExpiredArchivesLocked(now: now)
        }
        MemorySemanticEngine.shared.invalidate(rootPath: root.path, file: name)
    }

    /// Deletes one topic file, backing it up to `.previous/` and soft-archiving its full contents to
    /// `Memory/.archive/YYYY-MM.md` (retained 30 days). Never deletes `MEMORY.md` or `SOUL.md`.
    public func deleteTopicFile(_ file: String, ifMatching previous: String? = nil, now: Date = Date()) throws {
        let name = try Self.fileName(file)
        guard name != Self.indexName else { throw EditError.invalidFileName }
        try Self.lock.withLock {
            let url = root.appendingPathComponent(name)
            let existingContent = read(name)
            if let previous {
                guard existingContent == previous else { throw EditError.ambiguous }
                let backup = root.appendingPathComponent(".previous", isDirectory: true)
                try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
                if !previous.isEmpty {
                    try previous.write(to: backup.appendingPathComponent(name), atomically: true, encoding: .utf8)
                }
            }
            if !existingContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try archiveRecordLocked(
                    kind: .topicFile,
                    originalFile: name,
                    section: nil,
                    content: existingContent,
                    now: now
                )
            }
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            try update(Self.indexName) { index in
                let before = index
                index = index.components(separatedBy: "\n").filter {
                    !$0.hasPrefix("- [\(name)](\(name))")
                }.joined(separator: "\n")
                return before != index
            }
            _ = try? purgeExpiredArchivesLocked(now: now)
        }
        MemorySemanticEngine.shared.invalidate(rootPath: root.path, file: name)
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
            Self.replaceSection(Self.soulCustomSection, legacyHeading: Self.legacySoulCustomSection, with: custom, in: &text)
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

    static func isoDay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func refreshFrontmatterUpdatedAt(_ text: inout String, date: String, mergeKeywords: [String]) {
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

    /// Extracts meaningful Unicode words (>=2 chars), NLTokenizer segmented words, and CJK bigrams/chunks for local matching.
    static func queryTokens(_ query: String) -> [String] {
        let stopWords: Set<String> = [
            "the", "and", "for", "with", "that", "this", "from", "have", "what", "when", "where", "how", "about",
            "一下", "什么", "怎么", "怎么样", "可以", "帮我", "请问", "今天", "明天", "现在", "我们", "你们", "他们",
            "这个", "那个", "有没有", "能不能", "行不行", "是不是", "需要注意", "注意"
        ]
        var result: [String] = []
        var seen: Set<String> = []
        func push(_ token: String) {
            let t = token.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.count >= 2, !stopWords.contains(t), seen.insert(t).inserted else { return }
            result.append(t)
        }

        // First collect linguistic word segments via macOS NaturalLanguage tokenizer so multi-char CJK words
        // (e.g. "燕麦奶", "乳糖不耐", "饮食", "禁忌") stay intact alongside bigrams.
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = query
        tokenizer.enumerateTokens(in: query.startIndex..<query.endIndex) { range, _ in
            push(String(query[range]))
            return true
        }

        var asciiBuf = ""
        var cjkBuf: [Character] = []
        func flushASCII() {
            if !asciiBuf.isEmpty { push(asciiBuf); asciiBuf = "" }
        }
        func flushCJK() {
            guard !cjkBuf.isEmpty else { return }
            if cjkBuf.count <= 4 || cjkBuf.contains(where: { $0.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) } }) {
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
            if ch.unicodeScalars.contains(where: { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }) {
                flushASCII()
                cjkBuf.append(ch)
            } else if ch.isLetter || ch.isNumber || ch == "-" || ch == "_" {
                flushCJK()
                asciiBuf.append(ch)
            } else {
                flushASCII()
                flushCJK()
            }
        }
        flushASCII()
        flushCJK()
        return Array(result.prefix(36))
    }

    private static func matchScore(lower: String, tokens: [String]) -> Int {
        var score = 0
        for token in tokens where lower.contains(token) {
            score += token.count >= 3 ? 2 : 1
        }
        return score
    }

    private static func hybridLexicalScore(lower: String, query: MemoryCrossLingualQuery) -> Int {
        var score = matchScore(lower: lower, tokens: query.directTokens)
        if !query.englishStems.isEmpty {
            for stem in query.englishStems where lower.contains(stem) {
                score += 1
            }
        }
        if !query.bridgedTokens.isEmpty {
            var bridgedHits = 0
            for bridged in query.bridgedTokens where lower.contains(bridged) {
                bridgedHits += 1
            }
            if bridgedHits > 0 {
                score += min(6, bridgedHits * 2)
            }
        }
        return score
    }

    /// Replaces exact text that occurs once in a file.
    public func replace(_ old: String, with new: String, file: String? = nil,
                        provenanceSource: String? = nil, isExplicitUserRequest: Bool = true) throws {
        let name = try Self.fileName(file)
        _ = try Self.lock.withLock {
            try update(name) { text in
                let entry = try Self.matchingEntry(old, in: text, file: name)
                if !isExplicitUserRequest {
                    let requested = MemoryLineKindParser.parse(old)
                    guard !entry.parsed.isProtected, entry.parsed.body == requested.body else { throw EditError.ambiguous }
                }
                let changed = try Self.correctedLine(entry, old: old, new: new, source: provenanceSource)
                guard isExplicitUserRequest || !MemoryEphemeralDetector.isEphemeralProgress(changed) else { throw EditError.empty }
                var lines = text.components(separatedBy: "\n")
                lines[entry.lineNumber - 1] = changed
                let proposed = lines.joined(separator: "\n")
                text = MemoryPutBackGuard.putBackDroppedLines(before: text, after: proposed, file: name,
                                                             authorizedRemovals: [entry.id]).reconciled
                if name != Self.indexName {
                    Self.enrichTopic(&text, file: name, content: changed, keywords: [], now: Date())
                }
                return true
            }
        }
        MemorySemanticEngine.shared.invalidate(rootPath: root.path, file: name)
    }

    /// Removes the line containing exact text that occurs once in a file, soft-archiving the removed line to
    /// `Memory/.archive/YYYY-MM.md` (retained 30 days).
    public func remove(_ old: String, file: String? = nil, now: Date = Date()) throws {
        let name = try Self.fileName(file)
        try Self.lock.withLock {
            var removedLine: String?
            var removedSection: String?
            try update(name) { text in
                let target = try Self.matchingEntry(old, in: text, file: name)
                let range = try Self.uniqueRange(of: target.raw, in: text)
                let lineRange = text.lineRange(for: range)
                removedLine = String(text[lineRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                if name == Self.indexName {
                    removedSection = Self.enclosingSectionHeading(before: lineRange.lowerBound, in: text)
                }
                text.removeSubrange(lineRange)
                return true
            }
            if let removedLine, !removedLine.isEmpty {
                try? archiveRecordLocked(
                    kind: .entry,
                    originalFile: name,
                    section: removedSection,
                    content: removedLine,
                    now: now
                )
                _ = try? purgeExpiredArchivesLocked(now: now)
            }
        }
        MemorySemanticEngine.shared.invalidate(rootPath: root.path, file: name)
    }

    /// Writes a complete new version of the folder: the given files replace their old content and topic files not
    /// given are retired into `Memory/.archive/YYYY-MM.md` (30-day retention) before removal. Used by consolidation.
    public func replaceAll(_ files: [String: String], ifMatching previous: [String: String]? = nil, now: Date = Date(),
                           authorizedRemovals: Set<String>? = nil, relocatedLines: Set<String> = []) throws {
        try Self.lock.withLock {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let currentTopicNames = topicFiles()
            let existingByName: [String: String] = Dictionary(
                uniqueKeysWithValues: ([Self.indexName] + currentTopicNames).map { ($0, read($0)) }
            )
            var files = files
            if let authorizedRemovals {
                for (name, before) in existingByName {
                    files[name] = MemoryPutBackGuard.putBackDroppedLines(
                        before: before, after: files[name] ?? before, file: name,
                        authorizedRemovals: authorizedRemovals, relocatedLines: relocatedLines).reconciled
                }
            }
            if let previous {
                let names = [Self.indexName] + currentTopicNames
                guard Set(names) == Set(previous.keys), names.allSatisfy({ existingByName[$0] == previous[$0] }) else {
                    throw EditError.ambiguous
                }
                let backup = root.appendingPathComponent(".previous", isDirectory: true)
                try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
                for (name, text) in previous where !text.isEmpty && files[name] != text {
                    try text.write(to: backup.appendingPathComponent(name), atomically: true, encoding: .utf8)
                }
            }
            for name in currentTopicNames where files[name] == nil {
                if let retiringContent = existingByName[name],
                   !retiringContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try archiveRecordLocked(
                        kind: .topicFile,
                        originalFile: name,
                        section: nil,
                        content: retiringContent,
                        now: now
                    )
                }
                try FileManager.default.removeItem(at: root.appendingPathComponent(name))
            }
            // Destination topics must be persisted before removing demoted entries from the index.
            for name in files.keys.sorted(by: { $0 != Self.indexName && ($1 == Self.indexName || $0 < $1) }) {
                guard let text = files[name], text != existingByName[name] else { continue }
                let canonical = try Self.fileName(name)
                if let before = existingByName[canonical], !before.isEmpty {
                    let removedEntries = Self.diffRemovedBulletEntries(from: before, to: text, file: canonical, relocatedLines: relocatedLines)
                    for entry in removedEntries {
                        try archiveRecordLocked(
                            kind: .entry,
                            originalFile: canonical,
                            section: entry.section,
                            content: entry.line,
                            now: now
                        )
                    }
                }
                try text.write(to: root.appendingPathComponent(canonical), atomically: true, encoding: .utf8)
            }
            _ = try? purgeExpiredArchivesLocked(now: now)
        }
        MemorySemanticEngine.shared.invalidateAll(rootPath: root.path)
    }

    @discardableResult
    func update(_ name: String, _ change: (inout String) throws -> Bool) throws -> Bool {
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
        guard !text.components(separatedBy: "\n").contains(line) else { return false }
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
        var t = s.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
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

    /// Background-safe migration that respects the 30-minute conversation quiet gate before writing `SOUL.md`.
    @discardableResult
    public func migrateLegacyChineseTemplatesIfNeeded(
        in store: LocalStore,
        quietPeriod: TimeInterval = soulQuietPeriod,
        now: Date = Date()
    ) -> Bool {
        var changed = false
        if let migratedSoul = Self.lock.withLock({ proposedLegacySoulMigrationLocked() }) {
            if let outcome = try? writeSoulAutomatically(migratedSoul, in: store, quietPeriod: quietPeriod, now: now),
               outcome == .applied {
                changed = true
            }
        }
        if Self.lock.withLock({ migrateLegacyIndexBoilerplateLocked() }) {
            changed = true
        }
        return changed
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

    private func proposedLegacySoulMigrationLocked() -> String? {
        guard FileManager.default.fileExists(atPath: soulURL.path),
              let raw = try? String(contentsOf: soulURL, encoding: .utf8) else { return nil }
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "# Asky 灵魂设定 (SOUL)", with: "# Asky 灵魂设定（SOUL）")
        let marker = "\n## \(Self.legacySoulCustomSection)"
        guard let markerRange = normalized.range(of: marker) else { return nil }
        let prefix = String(normalized[..<markerRange.upperBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let matchedStyle: String
        if prefix == Self.legacyChineseSoulPrefix(style: "friendly") {
            matchedStyle = "friendly"
        } else if prefix == Self.legacyChineseSoulPrefix(style: "rigorous") {
            matchedStyle = "rigorous"
        } else {
            return nil
        }
        let rawCustom = String(normalized[markerRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let halfWidthPlaceholder = Self.legacySoulCustomPlaceholder
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
        let custom: String? = (rawCustom.isEmpty || rawCustom == Self.legacySoulCustomPlaceholder || rawCustom == halfWidthPlaceholder) ? nil : rawCustom
        return Self.defaultSoulTemplate(style: matchedStyle, customInstructions: custom) + "\n"
    }

    private func migrateLegacySoulLocked() -> Bool {
        guard let migrated = proposedLegacySoulMigrationLocked() else { return false }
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

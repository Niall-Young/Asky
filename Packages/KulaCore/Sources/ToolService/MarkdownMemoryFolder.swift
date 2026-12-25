import Darwin
import Foundation
import NaturalLanguage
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
                    type: MemoryType? = nil, keywords: [String] = [], now: Date = Date()) throws -> Bool {
        let line = Self.oneLine(content)
        guard !line.isEmpty else { throw EditError.empty }
        let name = try Self.fileName(file)
        try ensureExists()
        let added = try Self.lock.withLock {
            if name == Self.indexName {
                let heading = Self.canonicalSection(section)
                return try update(Self.indexName) { Self.append("- " + line, under: heading, in: &$0) }
            }
            let summary = Self.oneLine(description ?? "")
            let cleanKeywords = keywords.map { Self.oneLine($0) }.filter { !$0.isEmpty }
            let stamp = Self.isoDay(now)
            let wrote = try update(name) { text in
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
            return wrote
        }
        if added {
            MemorySemanticEngine.shared.invalidate(rootPath: root.path, file: name)
        }
        return added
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
    public func replaceFile(_ file: String, content: String, ifMatching previous: String? = nil, now: Date = Date()) throws {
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

    /// Extracts meaningful ASCII words (>=2 chars), NLTokenizer segmented words, and CJK bigrams/chunks for local matching.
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
                let range = try Self.uniqueRange(of: old, in: text)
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
    public func replaceAll(_ files: [String: String], ifMatching previous: [String: String]? = nil, now: Date = Date()) throws {
        try Self.lock.withLock {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let currentTopicNames = topicFiles()
            let existingByName: [String: String] = Dictionary(
                uniqueKeysWithValues: ([Self.indexName] + currentTopicNames).map { ($0, read($0)) }
            )
            if let previous {
                let names = [Self.indexName] + currentTopicNames
                guard Set(names) == Set(previous.keys), names.allSatisfy({ existingByName[$0] == previous[$0] }) else {
                    throw EditError.ambiguous
                }
                let backup = root.appendingPathComponent(".previous", isDirectory: true)
                if FileManager.default.fileExists(atPath: backup.path) { try FileManager.default.removeItem(at: backup) }
                try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
                for (name, text) in previous where !text.isEmpty {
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
            for (name, text) in files {
                let canonical = try Self.fileName(name)
                if let before = existingByName[canonical], !before.isEmpty {
                    let removedEntries = Self.diffRemovedBulletEntries(from: before, to: text, file: canonical)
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

    // MARK: - 30-day .archive/YYYY-MM.md soft archiving

    /// Lists all non-expired soft-archived topic files and entries, newest first, auto-purging records older than 30 days.
    public func listArchived(now: Date = Date()) -> [ArchivedMemoryItem] {
        Self.lock.withLock {
            _ = try? purgeExpiredArchivesLocked(now: now)
            return loadArchivedItemsLocked().sorted { lhs, rhs in
                if lhs.archivedAt != rhs.archivedAt { return lhs.archivedAt > rhs.archivedAt }
                return lhs.id < rhs.id
            }
        }
    }

    /// Removes archived records older than `archiveRetention` (30 days) and deletes empty monthly archive files.
    @discardableResult
    public func purgeExpiredArchives(now: Date = Date()) throws -> Int {
        try Self.lock.withLock {
            try purgeExpiredArchivesLocked(now: now)
        }
    }

    /// Restores a soft-archived topic file or entry by `id` back into active memory and removes it from `.archive/`.
    @discardableResult
    public func restoreArchived(id: String, now: Date = Date()) throws -> ArchivedMemoryItem {
        let target: ArchivedMemoryItem = try Self.lock.withLock {
            _ = try? purgeExpiredArchivesLocked(now: now)
            guard let found = loadArchivedItemsLocked().first(where: { $0.id == id }) else {
                throw EditError.notFound
            }
            return found
        }
        return try restoreArchived(target, now: now)
    }

    /// Restores a soft-archived `ArchivedMemoryItem` back into active memory and removes it from `.archive/`.
    @discardableResult
    public func restoreArchived(_ item: ArchivedMemoryItem, now: Date = Date()) throws -> ArchivedMemoryItem {
        try ensureExists()
        try Self.lock.withLock {
            let items = loadArchivedItemsLocked()
            guard items.contains(where: { $0.id == item.id }) else {
                throw EditError.notFound
            }
            let targetName = try Self.fileName(item.originalFile)
            switch item.kind {
            case .topicFile:
                guard targetName != Self.indexName else { throw EditError.invalidFileName }
                let existing = read(targetName)
                if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let normalized = item.content.hasSuffix("\n") ? item.content : item.content + "\n"
                    try normalized.write(to: root.appendingPathComponent(targetName), atomically: true, encoding: .utf8)
                } else {
                    // Merge non-duplicate bullet lines from the archived file into the existing topic file.
                    var merged = existing
                    if !merged.hasSuffix("\n") { merged += "\n" }
                    for rawLine in item.content.components(separatedBy: "\n") {
                        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                        guard trimmed.hasPrefix("- "), !merged.contains(trimmed) else { continue }
                        merged += trimmed + "\n"
                    }
                    try merged.write(to: root.appendingPathComponent(targetName), atomically: true, encoding: .utf8)
                }
                let restoredMeta = Self.parseFrontmatter(from: item.content)
                try update(Self.indexName) { index in
                    guard !index.contains("(\(targetName))") else { return false }
                    let summary = Self.oneLine(restoredMeta.description)
                    let entry = "- [\(targetName)](\(targetName))" + (summary.isEmpty ? "" : " — \(summary)")
                    return Self.append(entry, under: Self.topicsSection, in: &index)
                }
            case .entry:
                let bullet = Self.oneLine(item.content)
                guard !bullet.isEmpty else { throw EditError.empty }
                if targetName == Self.indexName {
                    let heading = Self.canonicalSection(item.section)
                    try update(Self.indexName) { Self.append("- " + bullet, under: heading, in: &$0) }
                } else {
                    try update(targetName) { text in
                        guard !text.contains(bullet) else { return false }
                        if text.isEmpty {
                            text = "# \(targetName.dropLast(3))\n\n"
                        }
                        if !text.hasSuffix("\n") { text += "\n" }
                        text += "- \(bullet)\n"
                        return true
                    }
                    try update(Self.indexName) { index in
                        guard !index.contains("(\(targetName))") else { return false }
                        return Self.append("- [\(targetName)](\(targetName))", under: Self.topicsSection, in: &index)
                    }
                }
            }
            try removeArchiveItemLocked(id: item.id, from: item.archiveFile)
        }
        MemorySemanticEngine.shared.invalidateAll(rootPath: root.path)
        return item
    }

    private func archiveRecordLocked(
        kind: ArchivedMemoryItem.Kind,
        originalFile: String,
        section: String?,
        content: String,
        now: Date
    ) throws {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try FileManager.default.createDirectory(at: archiveDirectoryURL, withIntermediateDirectories: true)
        let monthFile = Self.archiveMonthFileName(for: now)
        let item = ArchivedMemoryItem(
            id: "arch_" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12),
            archiveFile: monthFile,
            originalFile: originalFile,
            section: section,
            kind: kind,
            archivedAt: now,
            content: trimmed
        )
        let url = archiveDirectoryURL.appendingPathComponent(monthFile)
        var existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if !existing.isEmpty && !existing.hasSuffix("\n\n") {
            existing += existing.hasSuffix("\n") ? "\n" : "\n\n"
        }
        existing += Self.serializeArchiveItem(item)
        try existing.write(to: url, atomically: true, encoding: .utf8)
    }

    private func purgeExpiredArchivesLocked(now: Date) throws -> Int {
        guard FileManager.default.fileExists(atPath: archiveDirectoryURL.path) else { return 0 }
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: archiveDirectoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        let cutoff = now.addingTimeInterval(-Self.archiveRetention)
        var purgedCount = 0
        for url in urls where url.pathExtension == "md" {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let parsed = Self.parseArchiveFile(text, archiveFile: url.lastPathComponent)
            if parsed.isEmpty {
                let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if mtime < cutoff {
                    try? FileManager.default.removeItem(at: url)
                    purgedCount += 1
                }
                continue
            }
            let kept = parsed.filter { $0.archivedAt >= cutoff }
            let removed = parsed.count - kept.count
            guard removed > 0 else { continue }
            purgedCount += removed
            if kept.isEmpty {
                try? FileManager.default.removeItem(at: url)
            } else {
                let rewritten = kept.map(Self.serializeArchiveItem).joined(separator: "\n")
                try rewritten.write(to: url, atomically: true, encoding: .utf8)
            }
        }
        return purgedCount
    }

    private func loadArchivedItemsLocked() -> [ArchivedMemoryItem] {
        guard FileManager.default.fileExists(atPath: archiveDirectoryURL.path) else { return [] }
        let urls = (try? FileManager.default.contentsOfDirectory(at: archiveDirectoryURL, includingPropertiesForKeys: nil)) ?? []
        var all: [ArchivedMemoryItem] = []
        for url in urls where url.pathExtension == "md" {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            all.append(contentsOf: Self.parseArchiveFile(text, archiveFile: url.lastPathComponent))
        }
        return all
    }

    private func removeArchiveItemLocked(id: String, from archiveFile: String) throws {
        let url = archiveDirectoryURL.appendingPathComponent(archiveFile)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let kept = Self.parseArchiveFile(text, archiveFile: archiveFile).filter { $0.id != id }
        if kept.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else {
            let rewritten = kept.map(Self.serializeArchiveItem).joined(separator: "\n")
            try rewritten.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private static let archiveHeaderPrefix = "<!-- asky-archive "

    private static func serializeArchiveItem(_ item: ArchivedMemoryItem) -> String {
        let iso = Self.isoTimestamp(item.archivedAt)
        var header = "\(archiveHeaderPrefix)id=\(item.id) kind=\(item.kind.rawValue) file=\(item.originalFile) archived_at=\(iso)"
        if let section = item.section, !section.isEmpty {
            let encodedSection = section.replacingOccurrences(of: " ", with: "%20")
            header += " section=\(encodedSection)"
        }
        header += " -->\n"
        return header + "## [\(iso)] \(item.originalFile) (\(item.kind.rawValue))\n" + item.content + "\n"
    }

    private static func parseArchiveFile(_ text: String, archiveFile: String) -> [ArchivedMemoryItem] {
        let lines = text.components(separatedBy: "\n")
        var items: [ArchivedMemoryItem] = []
        var currentMeta: (id: String, kind: ArchivedMemoryItem.Kind, file: String, section: String?, date: Date)?
        var currentBody: [String] = []

        func flush() {
            guard let meta = currentMeta else { return }
            // Drop the human-readable `## [iso] file (kind)` display line right below the marker if present.
            var bodyLines = currentBody
            if let first = bodyLines.first, first.hasPrefix("## [") {
                bodyLines.removeFirst()
            }
            let body = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty {
                items.append(ArchivedMemoryItem(
                    id: meta.id,
                    archiveFile: archiveFile,
                    originalFile: meta.file,
                    section: meta.section,
                    kind: meta.kind,
                    archivedAt: meta.date,
                    content: body
                ))
            }
            currentMeta = nil
            currentBody.removeAll(keepingCapacity: true)
        }

        for line in lines {
            if line.hasPrefix(archiveHeaderPrefix), line.hasSuffix(" -->") {
                flush()
                let inner = line.dropFirst(archiveHeaderPrefix.count).dropLast(4)
                var attrs: [String: String] = [:]
                for pair in inner.split(separator: " ") {
                    guard let eq = pair.firstIndex(of: "=") else { continue }
                    let k = String(pair[..<eq])
                    let v = String(pair[pair.index(after: eq)...])
                    attrs[k] = v
                }
                if let id = attrs["id"],
                   let kindRaw = attrs["kind"],
                   let kind = ArchivedMemoryItem.Kind(rawValue: kindRaw),
                   let file = attrs["file"],
                   let dateRaw = attrs["archived_at"],
                   let date = Self.parseISOTimestamp(dateRaw) {
                    let section = attrs["section"]?.replacingOccurrences(of: "%20", with: " ")
                    currentMeta = (id, kind, file, section, date)
                }
            } else if currentMeta != nil {
                currentBody.append(line)
            }
        }
        flush()
        return items
    }

    private static func diffRemovedBulletEntries(from oldText: String, to newText: String, file: String) -> [(line: String, section: String?)] {
        let newLines = Set(
            newText.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.hasPrefix("- ") }
        )
        var removed: [(line: String, section: String?)] = []
        var currentSection: String?
        var inFrontmatter = false
        for (idx, rawLine) in oldText.components(separatedBy: "\n").enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if idx == 0 && trimmed == "---" { inFrontmatter = true; continue }
            if inFrontmatter {
                if trimmed == "---" { inFrontmatter = false }
                continue
            }
            if trimmed.hasPrefix("## ") {
                currentSection = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                continue
            }
            guard trimmed.hasPrefix("- ") else { continue }
            // Skip topic file index links under `## Topic Files` (those are structural links, not user memory bullets).
            if file == Self.indexName,
               let sec = currentSection,
               sec == Self.topicsSection || sec == Self.legacyHeadingsByCanonical[Self.topicsSection] {
                continue
            }
            if !newLines.contains(trimmed) {
                removed.append((trimmed, file == Self.indexName ? currentSection : nil))
            }
        }
        return removed
    }

    private static func enclosingSectionHeading(before position: String.Index, in text: String) -> String? {
        let prefix = text[..<position]
        for line in prefix.components(separatedBy: "\n").reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("## ") {
                return String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func parseFrontmatter(from text: String) -> (description: String, keywords: [String]) {
        guard let (block, _) = frontmatter(in: text) else { return ("", []) }
        var desc = ""
        var kws: [String] = []
        for rawLine in block.components(separatedBy: "\n") {
            guard let colon = rawLine.firstIndex(of: ":") else { continue }
            let key = rawLine[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = rawLine[rawLine.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key == "description" { desc = value }
            if key == "keywords" {
                kws = value.split(whereSeparator: { $0 == "," || $0 == "、" || $0 == ";" })
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }
        }
        return (desc, kws)
    }

    private static func archiveMonthFileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM"
        return formatter.string(from: date) + ".md"
    }

    private static func isoTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    private static func parseISOTimestamp(_ raw: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let d = formatter.date(from: raw) { return d }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: raw)
    }

    private static func fnv1a64(_ text: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in text.utf8 {
            h = (h ^ UInt64(b)) &* 0x100_0000_01b3
        }
        return h
    }

    private static func contentDigest(_ text: String) -> String {
        String(fnv1a64(text), radix: 16)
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

// MARK: - Hybrid Cross-Lingual & Native NaturalLanguage Semantic Recall

private struct MemoryCrossLingualQuery: Sendable {
    let raw: String
    let directTokens: [String]
    let englishStems: [String]
    let bridgedTokens: [String]
    let chineseTokens: [String]
    let englishTokens: [String]

    var isEmpty: Bool {
        directTokens.isEmpty && bridgedTokens.isEmpty
    }

    init(query: String) {
        self.raw = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = MarkdownMemoryFolder.queryTokens(query)
        self.directTokens = tokens

        var zh: [String] = []
        var en: [String] = []
        var stems: [String] = []
        var seenStems: Set<String> = []

        for token in tokens {
            if Self.containsCJK(token) {
                zh.append(token)
            } else {
                en.append(token)
                let stemmed = Self.englishStem(token)
                if stemmed.count >= 4, stemmed != token, seenStems.insert(stemmed).inserted {
                    stems.append(stemmed)
                }
            }
        }

        let bridged = Self.expandCrossLingual(raw: self.raw.lowercased(), tokens: tokens)
        var seenEN = Set(en)
        var seenZH = Set(zh)
        for term in bridged {
            if Self.containsCJK(term) {
                if seenZH.insert(term).inserted { zh.append(term) }
            } else {
                if seenEN.insert(term).inserted { en.append(term) }
            }
        }

        self.englishStems = stems
        self.bridgedTokens = bridged
        self.chineseTokens = Array(zh.prefix(24))
        self.englishTokens = Array(en.prefix(24))
    }

    static func containsCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains {
            (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value)
        }
    }

    /// Lightweight morphological English stemmer so inflected forms (`prefers`, `flights`, `allergic`) match cleanly.
    static func englishStem(_ word: String) -> String {
        let w = word.lowercased()
        guard w.count >= 5, w.unicodeScalars.allSatisfy({ $0.isASCII && $0.properties.isAlphabetic }) else { return w }
        if w.hasSuffix("ies"), w.count > 5 { return String(w.dropLast(3)) + "y" }
        if w.hasSuffix("ing"), w.count > 6 { return String(w.dropLast(3)) }
        if w.hasSuffix("ied"), w.count > 5 { return String(w.dropLast(3)) + "y" }
        if w.hasSuffix("ed"), w.count > 5 { return String(w.dropLast(2)) }
        if w.hasSuffix("es"), w.count > 5 { return String(w.dropLast(2)) }
        if w.hasSuffix("s"), !w.hasSuffix("ss"), w.count > 4 { return String(w.dropLast()) }
        if w.hasSuffix("ly"), w.count > 5 { return String(w.dropLast(2)) }
        return w
    }

    /// High-precision bidirectional ZH ↔ EN concept bridge for graceful fallback when system embeddings are absent
    /// and for bridging pure Chinese colloquial queries into English-only memory files.
    private static let conceptGroups: [(zh: [String], en: [String])] = [
        (["咖啡", "拿铁", "美式", "意式", "冷萃", "饮品", "饮料", "奶茶", "喝茶"],
         ["coffee", "latte", "espresso", "americano", "tea", "drink", "beverage", "oat milk", "milk"]),
        (["牛奶", "燕麦奶", "燕麦", "豆浆", "奶制品", "乳糖", "乳糖不耐", "鲜奶"],
         ["milk", "oat", "oat milk", "lactose", "dairy", "intolerant", "soy"]),
        (["忌口", "过敏", "不吃", "饮食", "口味", "素食", "香菜", "吃辣", "海鲜", "坚果", "花生"],
         ["diet", "dietary", "allergy", "allergic", "intolerant", "lactose", "food", "avoid", "vegetarian", "vegan", "spicy", "peanut", "seafood"]),
        (["出差", "旅行", "旅游", "出行", "行程", "机票", "飞机", "航班", "机场", "航司"],
         ["travel", "trip", "flight", "airline", "airport", "plane", "seat", "aisle", "window"]),
        (["高铁", "火车", "动车", "车票", "座位", "靠窗", "过道", "早班", "晚班"],
         ["train", "rail", "high-speed", "ticket", "seat", "window", "aisle", "morning", "commute"]),
        (["酒店", "住宿", "房间", "宾馆", "民宿"],
         ["hotel", "stay", "room", "quiet", "booking", "accommodation"]),
        (["工作", "职业", "职位", "公司", "上班", "团队", "同事", "老板", "职业规划"],
         ["work", "job", "role", "career", "company", "team", "manager", "engineer", "architect"]),
        (["代码", "编程", "开发", "技术", "项目", "架构", "重构", "调试", "仓库", "前端", "后端"],
         ["code", "coding", "programming", "developer", "software", "project", "architecture", "refactor", "swift", "debug", "repo"]),
        (["回复", "回答", "总结", "周报", "汇报", "篇幅", "简洁", "精简", "结论", "风格", "语气", "格式", "语言"],
         ["reply", "response", "summary", "report", "weekly", "concise", "brief", "conclusion", "style", "tone", "format", "language"]),
        (["偏好", "习惯", "喜欢", "不喜欢", "要求", "原则"],
         ["prefer", "preference", "habit", "like", "dislike", "style", "rule"]),
        (["住在", "居住", "城市", "搬家", "老家", "定居", "地址"],
         ["live", "lives", "city", "home", "location", "moved", "reside"]),
        (["上海"], ["shanghai"]),
        (["北京"], ["beijing"]),
        (["杭州"], ["hangzhou"]),
        (["深圳"], ["shenzhen"]),
        (["广州"], ["guangzhou"]),
        (["成都"], ["chengdu"]),
        (["东京"], ["tokyo"]),
        (["新加坡"], ["singapore"]),
        (["纽约"], ["new york"]),
        (["家人", "家庭", "父母", "老婆", "妻子", "老公", "丈夫", "孩子", "女儿", "儿子", "伴侣", "朋友"],
         ["family", "parents", "wife", "husband", "partner", "child", "kids", "daughter", "son", "friend"]),
        (["宠物", "养猫", "养狗", "猫咪", "小狗"],
         ["pet", "cat", "dog"]),
        (["日程", "会议", "作息", "早起", "熬夜", "睡眠", "健身", "运动", "跑步", "健康", "生日"],
         ["schedule", "meeting", "routine", "morning", "night", "sleep", "fitness", "workout", "exercise", "health", "birthday"]),
        (["设备", "电脑", "手机", "浏览器", "编辑器", "工具", "键盘", "快捷键"],
         ["device", "mac", "macos", "iphone", "browser", "editor", "tool", "keyboard", "shortcut"]),
        (["记忆", "笔记", "备忘", "文档", "资料"],
         ["memory", "note", "notes", "document", "reference"]),
    ]

    private static func expandCrossLingual(raw: String, tokens: [String]) -> [String] {
        var expanded: [String] = []
        var seen = Set(tokens)
        let tokenSet = Set(tokens)
        for group in conceptGroups {
            let hitZH = group.zh.contains { term in
                tokenSet.contains(term) || raw.contains(term)
            }
            let hitEN = group.en.contains { term in
                tokenSet.contains(term) || (term.count >= 4 && raw.contains(term))
            }
            if hitZH {
                for en in group.en where seen.insert(en).inserted {
                    expanded.append(en)
                }
            }
            if hitEN {
                for zh in group.zh where seen.insert(zh).inserted {
                    expanded.append(zh)
                }
            }
        }
        return Array(expanded.prefix(32))
    }
}

/// Thread-safe, non-blocking `NaturalLanguage` (`NLEmbedding`) semantic scoring & vector cache.
/// - All `NLEmbedding` loading and vector extraction runs strictly on a dedicated serial GCD queue (`.utility`),
///   ensuring zero Swift 6 data races and zero main-thread / cooperative-pool blocking (E27 / E30).
/// - All cached entries store pure `[Float]` unit vectors inside `OSAllocatedUnfairLock`.
/// - Gracefully degrades to 0 semantic bonus when an OS language embedding asset is unavailable.
private final class MemorySemanticEngine: @unchecked Sendable {
    static let shared = MemorySemanticEngine()

    struct FileVectorCache: Sendable {
        var contentHash: UInt64
        var enKeywordVectors: [[Float]]
        var zhKeywordVectors: [[Float]]
        var enSentenceVector: [Float]?
        var lineWordVectorsEN: [Int: [[Float]]]
        var lineWordVectorsZH: [Int: [[Float]]]
        var lineVectorsPopulated: Bool
    }

    struct QueryVectorCache: Sendable {
        var enWordVectors: [[Float]]
        var zhWordVectors: [[Float]]
        var enSentenceVector: [Float]?
    }

    private struct CacheState: Sendable {
        var files: [String: FileVectorCache] = [:]
        var queries: [String: QueryVectorCache] = [:]
        var warmUpInFlight: Set<String> = []
    }

    private let cache = OSAllocatedUnfairLock(initialState: CacheState())
    private let queue = DispatchQueue(label: "app.asky.memory.nl-embedding", qos: .utility)

    // Accessed ONLY on `queue`.
    // Note: macOS `NLEmbedding.sentenceEmbedding(for: .simplifiedChinese)` is strongly anisotropic
    // on short phrases (unrelated pairs score ~0.88–0.92), whereas `.english` sentence embeddings and
    // both `.english` and `.simplifiedChinese` word embeddings have clean cosine separation and sub-ms lookup.
    private var embeddingsLoaded = false
    private var enWord: NLEmbedding?
    private var zhWord: NLEmbedding?
    private var enSentence: NLEmbedding?

    private static let maxCachedFiles = 128
    private static let maxCachedQueries = 128

    private init() {}

    func invalidate(rootPath: String, file: String) {
        let key = "\(rootPath)/\(file)"
        cache.withLock { state in
            _ = state.files.removeValue(forKey: key)
        }
    }

    func invalidateAll(rootPath: String) {
        let prefix = rootPath + "/"
        cache.withLock { state in
            state.files = state.files.filter { !$0.key.hasPrefix(prefix) }
        }
    }

    func scheduleWarmUp(
        rootPath: String,
        files: [(String, String, MarkdownMemoryFolder.TopicMetadata)],
        query: MemoryCrossLingualQuery? = nil
    ) {
        let shouldLaunch = cache.withLock { state -> Bool in
            let needsQuery = query.map { state.queries[$0.raw.lowercased()] == nil } ?? false
            let needsAnyFile = files.contains { file, text, _ in
                let key = "\(rootPath)/\(file)"
                guard let entry = state.files[key] else { return true }
                return entry.contentHash != Self.fnv1a64(text) || !entry.lineVectorsPopulated
            }
            guard needsQuery || needsAnyFile else { return false }
            guard state.warmUpInFlight.insert(rootPath).inserted else { return false }
            return true
        }
        guard shouldLaunch else { return }
        queue.async { [weak self] in
            guard let self else { return }
            defer {
                self.cache.withLock { _ = $0.warmUpInFlight.remove(rootPath) }
            }
            self.loadEmbeddingsOnQueueIfNeeded()
            if let query {
                _ = self.computeAndStoreQueryCacheOnQueue(query)
            }
            for (file, text, meta) in files {
                let bodyLines = Self.extractBodyLines(from: text)
                _ = self.computeAndStoreFileCacheOnQueue(
                    rootPath: rootPath,
                    file: file,
                    text: text,
                    description: meta.description,
                    keywords: meta.keywords,
                    bodyLines: bodyLines
                )
            }
        }
    }

    /// Prepares file + batched line vectors and query vectors for `performSearch`.
    /// - When `allowSynchronousEmbedding == false`: reads strictly from `OSAllocatedUnfairLock` (0 blocking).
    /// - When `allowSynchronousEmbedding == true` (only inside GCD `blockingWork`): computes all missing
    ///   file, line, and query vectors in a SINGLE `queue.sync` batch per file (never per line).
    func prepareFileSearchBatch(
        rootPath: String,
        file: String,
        text: String,
        description: String,
        keywords: [String],
        bodyLines: [(index: Int, trimmed: String)],
        query: MemoryCrossLingualQuery,
        allowSynchronousEmbedding: Bool
    ) -> (fileCache: FileVectorCache?, queryCache: QueryVectorCache?) {
        let fileKey = "\(rootPath)/\(file)"
        let queryKey = query.raw.lowercased()
        let hash = Self.fnv1a64(text)

        let cached = cache.withLock { state -> (FileVectorCache?, QueryVectorCache?) in
            let f = state.files[fileKey].flatMap { $0.contentHash == hash ? $0 : nil }
            let q = state.queries[queryKey]
            return (f, q)
        }
        let hasCompleteFile = cached.0?.lineVectorsPopulated == true
        if hasCompleteFile, cached.1 != nil {
            return cached
        }
        guard allowSynchronousEmbedding else {
            return cached
        }
        return queue.sync {
            self.loadEmbeddingsOnQueueIfNeeded()
            let resolvedQuery = cached.1 ?? self.computeAndStoreQueryCacheOnQueue(query)
            let resolvedFile: FileVectorCache
            if let existing = cached.0, existing.lineVectorsPopulated {
                resolvedFile = existing
            } else {
                resolvedFile = self.computeAndStoreFileCacheOnQueue(
                    rootPath: rootPath,
                    file: file,
                    text: text,
                    description: description,
                    keywords: keywords,
                    bodyLines: bodyLines
                )
            }
            return (resolvedFile, resolvedQuery)
        }
    }

    static func fileTopicBoost(
        metaText: String,
        query: MemoryCrossLingualQuery,
        fileCache: FileVectorCache?,
        queryCache: QueryVectorCache?
    ) -> Int {
        var score = 0
        for token in query.directTokens where metaText.contains(token) {
            score += token.count >= 3 ? 2 : 1
        }
        for bridged in query.bridgedTokens where metaText.contains(bridged) {
            score += 2
        }
        score += topicSemanticScore(fileCache: fileCache, queryCache: queryCache)
        return score
    }

    func topicSemanticScore(
        rootPath: String,
        file: String,
        text: String,
        description: String,
        keywords: [String],
        query: MemoryCrossLingualQuery,
        allowSynchronousEmbedding: Bool
    ) -> Int {
        let fileKey = "\(rootPath)/\(file)"
        let queryKey = query.raw.lowercased()
        let hash = Self.fnv1a64(text)
        let cached = cache.withLock { state -> (FileVectorCache?, QueryVectorCache?) in
            let f = state.files[fileKey].flatMap { $0.contentHash == hash ? $0 : nil }
            let q = state.queries[queryKey]
            return (f, q)
        }
        let resolved: (FileVectorCache?, QueryVectorCache?)
        if cached.0 != nil && cached.1 != nil {
            resolved = cached
        } else if allowSynchronousEmbedding {
            resolved = queue.sync {
                self.loadEmbeddingsOnQueueIfNeeded()
                let q = cached.1 ?? self.computeAndStoreQueryCacheOnQueue(query)
                let f = cached.0 ?? self.computeAndStoreFileCacheOnQueue(
                    rootPath: rootPath,
                    file: file,
                    text: text,
                    description: description,
                    keywords: keywords,
                    bodyLines: nil
                )
                return (f, q)
            }
        } else {
            return 0
        }
        return Self.topicSemanticScore(fileCache: resolved.0, queryCache: resolved.1)
    }

    static func topicSemanticScore(fileCache: FileVectorCache?, queryCache: QueryVectorCache?) -> Int {
        guard let fileCache, let queryCache else { return 0 }
        var bestWordSim: Float = 0
        for qv in queryCache.zhWordVectors {
            for fv in fileCache.zhKeywordVectors {
                bestWordSim = max(bestWordSim, Self.dot(qv, fv))
            }
        }
        for qv in queryCache.enWordVectors {
            for fv in fileCache.enKeywordVectors {
                bestWordSim = max(bestWordSim, Self.dot(qv, fv))
            }
        }

        var bestSentenceSim: Float = 0
        if let qSent = queryCache.enSentenceVector, let fSent = fileCache.enSentenceVector {
            bestSentenceSim = max(bestSentenceSim, Self.dot(qSent, fSent))
        }

        var bonus = 0
        if bestWordSim >= 0.70 { bonus += 4 }
        else if bestWordSim >= 0.58 { bonus += 3 }
        else if bestWordSim >= 0.52 { bonus += 2 }

        if bestSentenceSim >= 0.58 { bonus += 3 }
        else if bestSentenceSim >= 0.48 { bonus += 2 }
        return bonus
    }

    /// Pure lock-free cosine similarity over pre-fetched line & query `[Float]` vectors (zero `queue.sync` per line).
    static func lineSemanticBonus(
        lineIndex: Int,
        fileCache: FileVectorCache?,
        queryCache: QueryVectorCache?
    ) -> Int {
        guard let fileCache, let queryCache else { return 0 }
        let lineEN = fileCache.lineWordVectorsEN[lineIndex] ?? []
        let lineZH = fileCache.lineWordVectorsZH[lineIndex] ?? []
        guard !lineEN.isEmpty || !lineZH.isEmpty else { return 0 }

        var bestSim: Float = 0
        for qv in queryCache.enWordVectors {
            for lv in lineEN {
                bestSim = max(bestSim, Self.dot(qv, lv))
            }
        }
        for qv in queryCache.zhWordVectors {
            for lv in lineZH {
                bestSim = max(bestSim, Self.dot(qv, lv))
            }
        }
        if bestSim >= 0.70 { return 4 }
        if bestSim >= 0.58 { return 3 }
        if bestSim >= 0.52 { return 2 }
        return 0
    }

    private func loadEmbeddingsOnQueueIfNeeded() {
        guard !embeddingsLoaded else { return }
        embeddingsLoaded = true
        enWord = NLEmbedding.wordEmbedding(for: .english)
        zhWord = NLEmbedding.wordEmbedding(for: .simplifiedChinese)
        enSentence = NLEmbedding.sentenceEmbedding(for: .english)
    }

    private func computeAndStoreQueryCacheOnQueue(_ query: MemoryCrossLingualQuery) -> QueryVectorCache {
        let key = query.raw.lowercased()
        let enWords = query.englishTokens.prefix(12).compactMap { self.wordVectorOnQueue($0, embedding: self.enWord) }
        let zhWords = query.chineseTokens.prefix(12).compactMap { self.wordVectorOnQueue($0, embedding: self.zhWord) }
        let enQueryText = query.englishTokens.prefix(10).joined(separator: " ")
        let enSent = enQueryText.isEmpty ? nil : self.sentenceVectorOnQueue(enQueryText, embedding: self.enSentence)
        let built = QueryVectorCache(
            enWordVectors: enWords,
            zhWordVectors: zhWords,
            enSentenceVector: enSent
        )
        cache.withLock { state in
            if state.queries.count >= Self.maxCachedQueries {
                state.queries.removeAll(keepingCapacity: true)
            }
            state.queries[key] = built
        }
        return built
    }

    private func computeAndStoreFileCacheOnQueue(
        rootPath: String,
        file: String,
        text: String,
        description: String,
        keywords: [String],
        bodyLines: [(index: Int, trimmed: String)]?
    ) -> FileVectorCache {
        let key = "\(rootPath)/\(file)"
        let hash = Self.fnv1a64(text)

        var enTerms: [String] = []
        var zhTerms: [String] = []
        for kw in keywords {
            if MemoryCrossLingualQuery.containsCJK(kw) {
                zhTerms.append(kw)
            } else {
                enTerms.append(contentsOf: kw.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
            }
        }
        // Also extract top body words so English-only files without Chinese keywords get semantic vectors.
        let bodyTokens = MarkdownMemoryFolder.queryTokens(description + " " + String(text.prefix(1200)))
        for token in bodyTokens.prefix(20) {
            if MemoryCrossLingualQuery.containsCJK(token) {
                if !zhTerms.contains(token) { zhTerms.append(token) }
            } else {
                if !enTerms.contains(token) { enTerms.append(token) }
            }
        }

        let enWordVecs = Array(enTerms.prefix(16)).compactMap { wordVectorOnQueue($0, embedding: enWord) }
        let zhWordVecs = Array(zhTerms.prefix(16)).compactMap { wordVectorOnQueue($0, embedding: zhWord) }

        let enSummary = ([description] + enTerms.prefix(12)).filter { !$0.isEmpty }.joined(separator: " ")
        let enSentVec = enSummary.isEmpty ? nil : sentenceVectorOnQueue(enSummary, embedding: enSentence)

        var lineWordEN: [Int: [[Float]]] = [:]
        var lineWordZH: [Int: [[Float]]] = [:]
        if let bodyLines {
            for (idx, trimmed) in bodyLines {
                let tokens = MarkdownMemoryFolder.queryTokens(trimmed)
                var enVecs: [[Float]] = []
                var zhVecs: [[Float]] = []
                for token in tokens.prefix(12) {
                    if MemoryCrossLingualQuery.containsCJK(token) {
                        if let v = wordVectorOnQueue(token, embedding: zhWord) { zhVecs.append(v) }
                    } else {
                        if let v = wordVectorOnQueue(token, embedding: enWord) { enVecs.append(v) }
                    }
                }
                if !enVecs.isEmpty { lineWordEN[idx] = enVecs }
                if !zhVecs.isEmpty { lineWordZH[idx] = zhVecs }
            }
        }

        let entry = FileVectorCache(
            contentHash: hash,
            enKeywordVectors: enWordVecs,
            zhKeywordVectors: zhWordVecs,
            enSentenceVector: enSentVec,
            lineWordVectorsEN: lineWordEN,
            lineWordVectorsZH: lineWordZH,
            lineVectorsPopulated: bodyLines != nil
        )
        cache.withLock { state in
            if state.files.count >= Self.maxCachedFiles {
                state.files.removeAll(keepingCapacity: true)
            }
            state.files[key] = entry
        }
        return entry
    }

    private static func extractBodyLines(from text: String) -> [(index: Int, trimmed: String)] {
        let lines = text.components(separatedBy: "\n")
        var out: [(index: Int, trimmed: String)] = []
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
            out.append((idx, trimmed))
        }
        return out
    }

    private func wordVectorOnQueue(_ word: String, embedding: NLEmbedding?) -> [Float]? {
        guard let embedding, !word.isEmpty, let raw = embedding.vector(for: word) else { return nil }
        return Self.normalize(raw)
    }

    private func sentenceVectorOnQueue(_ text: String, embedding: NLEmbedding?) -> [Float]? {
        guard let embedding, !text.isEmpty, let raw = embedding.vector(for: text) else { return nil }
        return Self.normalize(raw)
    }

    private static func normalize(_ raw: [Double]) -> [Float]? {
        guard !raw.isEmpty else { return nil }
        var sumSq: Double = 0
        for v in raw { sumSq += v * v }
        let norm = sqrt(sumSq)
        guard norm > 1e-9 else { return nil }
        return raw.map { Float($0 / norm) }
    }

    private static func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var sum: Float = 0
        for i in 0..<a.count { sum += a[i] * b[i] }
        return sum
    }

    private static func fnv1a64(_ text: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in text.utf8 {
            h = (h ^ UInt64(b)) &* 0x100_0000_01b3
        }
        return h
    }
}

import Foundation
import Contracts
import LocalStore

/// Two user-owned documents plus a local monthly journal.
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
    public static let maxIndexCharacters = 6000
    /// Limit live mutations. User-written documents are always read in full.
    public static let maxSoulCharacters = 6000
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

    public init(root: URL) { self.root = root; localStore = nil }
    public init(_ store: LocalStore) { localStore = store; root = store.root.appendingPathComponent(Self.directoryName, isDirectory: true) }

    public var indexURL: URL { root.appendingPathComponent(Self.indexName) }
    public var soulURL: URL { root.appendingPathComponent(Self.soulName) }
    public var archiveDirectoryURL: URL { root.appendingPathComponent(Self.archiveDirectoryName, isDirectory: true) }

    public static let template = ""

    public static let soulCustomSection = "Custom Instructions"
    static let legacySoulCustomSection = "我的自定义要求"

    public enum EditError: Error, Equatable {
        case notFound
        case ambiguous
        case empty
        case invalidFileName
    }

    /// Validate legacy tool arguments, but never let a caller select a destination.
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
        return indexName
    }

    /// Content of `SOUL.md`; empty when it does not exist.
    public func readSoul() -> String {
        (try? String(contentsOf: soulURL, encoding: .utf8)) ?? ""
    }

    /// Writes `SOUL.md` atomically. Foreground user/settings actions should call this directly.
    /// Background automatic updates MUST go through `writeSoulAutomatically(_:in:quietPeriod:now:)` so they
    /// respect the 30-minute conversation quiet gate and never bust KV cache mid-conversation.
    public func writeSoul(_ content: String, ifMatching previous: String? = nil) throws {
        try Self.lock.withLock {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            if let previous, readSoul() != previous { throw EditError.ambiguous }
            let normalized = content.isEmpty || content.hasSuffix("\n") ? content : content + "\n"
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
        let normalized = content.isEmpty || content.hasSuffix("\n") ? content : content + "\n"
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

    /// Returns the personal prompt, omitting an empty document.
    public func soulContext() -> String? {
        let trimmed = readSoul().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed
    }

    public func read(_ file: String? = nil) -> String {
        guard (try? Self.fileName(file)) != nil else { return "" }
        try? migrateLegacyDocuments()
        return (try? currentDocument()) ?? ""
    }

    func currentDocument() throws -> String {
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return "" }
        return try String(contentsOf: indexURL, encoding: .utf8)
    }

    public func ensureExists() throws {
        try migrateLegacyDocuments()
        try Self.lock.withLock {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: indexURL.path) {
                try Self.template.write(to: indexURL, atomically: true, encoding: .utf8)
            }
        }
    }

    public func context() -> String? {
        let text = read().trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    @discardableResult
    public func add(_ content: String, section: String? = nil, file: String? = nil, now: Date = Date(),
                    provenanceSource: String? = nil, isExplicitUserRequest: Bool = true,
                    guardStore: LocalStore? = nil) throws -> Bool {
        _ = try Self.fileName(file)
        let line = try Self.storageLine(content, section: section, now: now, source: provenanceSource)
        try ensureExists()
        return try Self.lock.withLock {
            let store = guardStore ?? localStore
            if try divertLocked(line, store: store, now: now, explicit: isExplicitUserRequest) { return false }
            let text = try currentDocument()
            let merged = Self.merging([line], into: text)
            guard merged != text else { return false }
            try merged.write(to: indexURL, atomically: true, encoding: .utf8)
            return true
        }
    }

    private func divertLocked(_ line: String, store: LocalStore?, now: Date, explicit: Bool) throws -> Bool {
        guard MemoryEphemeralDetector.isEphemeralProgress(line)
                || (!explicit && store.map { readdGuard(line, in: $0, now: now) } == true) else { return false }
        try journalLocked([line], in: store, now: now)
        return true
    }

    @discardableResult
    public func replace(_ old: String, with new: String, file: String? = nil,
                        provenanceSource: String? = nil, isExplicitUserRequest: Bool = true,
                        now: Date = Date(), guardStore: LocalStore? = nil) throws -> Bool {
        let name = try Self.fileName(file)
        try migrateLegacyDocuments()
        return try Self.lock.withLock {
            let text = try currentDocument()
            let entry = try Self.matchingEntry(old, in: text, file: name)
            if !isExplicitUserRequest {
                let requested = MemoryLineKindParser.parse(MemoryExtractionSanitizer.unstamped(old))
                guard !entry.parsed.isProtected,
                      MemoryExtractionSanitizer.unstamped(entry.parsed.body) == requested.body else { throw EditError.ambiguous }
            }
            let changed = try Self.correctedLine(entry, old: old, new: new, source: provenanceSource, now: now)
            if try divertLocked(changed, store: guardStore ?? localStore, now: now, explicit: isExplicitUserRequest) {
                return false
            }
            var lines = text.components(separatedBy: "\n")
            lines.remove(at: entry.lineNumber - 1)
            let proposed = Self.merging([changed], into: lines.joined(separator: "\n"))
            let result = MemoryPutBackGuard.putBackDroppedLines(before: text, after: proposed, file: name,
                                                                authorizedRemovals: [entry.id])
            try result.reconciled.write(to: indexURL, atomically: true, encoding: .utf8)
            return true
        }
    }

    public func remove(_ old: String, file: String? = nil, now: Date = Date()) throws {
        let name = try Self.fileName(file)
        try migrateLegacyDocuments()
        try Self.lock.withLock {
            let text = try currentDocument()
            let entry = try Self.matchingEntry(old, in: text, file: name)
            try archiveRecordLocked(kind: .entry, originalFile: name, section: entry.section, content: entry.raw, now: now)
            var lines = text.components(separatedBy: "\n")
            lines.remove(at: entry.lineNumber - 1)
            try lines.joined(separator: "\n").write(to: indexURL, atomically: true, encoding: .utf8)
            _ = try? purgeExpiredArchivesLocked(now: now)
        }
    }

    /// Replaces one memory file atomically (with `.previous/` backup and `.archive/YYYY-MM.md` soft-archiving
    /// of removed entries when `ifMatching` is supplied). Used by incremental consolidation.
    public func replaceFile(_ file: String, content: String, ifMatching previous: String? = nil, now: Date = Date(),
                            authorizedRemovals: Set<String>? = nil) throws {
        let name = try Self.fileName(file)
        guard file.caseInsensitiveCompare(name) == .orderedSame else { throw EditError.invalidFileName }
        var normalized = content
        try Self.lock.withLock {
            if let authorizedRemovals {
                normalized = MemoryPutBackGuard.putBackDroppedLines(before: try currentDocument(), after: normalized, file: name,
                                                                    authorizedRemovals: authorizedRemovals).reconciled
            }
            if !normalized.isEmpty && !normalized.hasSuffix("\n") { normalized += "\n" }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            if let previous {
                guard try currentDocument() == previous else { throw EditError.ambiguous }
                let backup = root.appendingPathComponent(".previous", isDirectory: true)
                try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
                if !previous.isEmpty {
                    try previous.write(to: backup.appendingPathComponent(name), atomically: true, encoding: .utf8)
                }
                let removedEntries = Self.diffRemovedBulletEntries(from: previous, to: normalized, file: name)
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
            try normalized.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
            _ = try? purgeExpiredArchivesLocked(now: now)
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
            var text = try String(contentsOf: soulURL, encoding: .utf8)
            // Change only an untouched default style line. Never replace user-authored prose.
            let templates = Self.soulLanguages.flatMap { language in
                ["friendly", "rigorous"].map { Self.defaultSoulTemplate(style: $0, language: language) }
            }
            let defaults = templates.map { $0.components(separatedBy: "\n")[3] }
            var lines = text.components(separatedBy: "\n")
            if let i = lines.firstIndex(of: "## Communication Style"), i + 1 < lines.count,
               defaults.contains(lines[i + 1]) {
                lines[i + 1] = Self.defaultSoulTemplate(style: style).components(separatedBy: "\n")[3]
                text = lines.joined(separator: "\n")
            }
            let custom = customInstructions?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            Self.replaceSection(Self.soulCustomSection, legacyHeading: Self.legacySoulCustomSection, with: custom, in: &text)
            if !text.hasSuffix("\n") { text += "\n" }
            try text.write(to: soulURL, atomically: true, encoding: .utf8)
        }
    }

    public static func customInstructions(in soul: String) -> String? {
        let lines = soul.components(separatedBy: "\n")
        guard let i = lines.firstIndex(where: {
            let heading = $0.trimmingCharacters(in: .whitespaces)
            return heading == "## " + soulCustomSection || heading == "## " + legacySoulCustomSection
        }) else { return nil }
        let body = lines.dropFirst(i + 1).prefix { !$0.hasPrefix("## ") }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? nil : body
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

    /// One-time export of memories confirmed or pinned in the old database store, so switching to files keeps what
    /// the user had already approved. Does nothing once the index exists.
    public func migrateLegacy(_ store: LocalStore) {
        let existed = FileManager.default.fileExists(atPath: indexURL.path)
        do { try ensureExists() } catch { return }
        guard !existed else { return }
        let rows = (try? store.db.query("""
            SELECT content, kind FROM memories WHERE status = 'active' AND (confirmed = 1 OR pinned = 1)
              AND (permissions & 2) = 2 ORDER BY created_at
            """)) ?? []
        for r in rows {
            guard let content = r.string("content") else { continue }
            switch r.string("kind") {
            case "preference": _ = try? add(content, section: "Preferences")
            default: _ = try? add(content)
            }
        }
    }
}

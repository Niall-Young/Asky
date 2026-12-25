import Darwin
import Foundation
import NaturalLanguage
import os
import Contracts
import LocalStore

extension MarkdownMemoryFolder {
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

    func archiveRecordLocked(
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

    func purgeExpiredArchivesLocked(now: Date) throws -> Int {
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

    static func diffRemovedBulletEntries(from oldText: String, to newText: String, file: String) -> [(line: String, section: String?)] {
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

    static func enclosingSectionHeading(before position: String.Index, in text: String) -> String? {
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

    static func contentDigest(_ text: String) -> String {
        String(fnv1a64(text), radix: 16)
    }
}

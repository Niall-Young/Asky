import CryptoKit
import Foundation

extension MarkdownMemoryFolder {
    static func storageLine(_ content: String, section: String? = nil, now: Date, source: String?) throws -> String {
        let clean = MemoryExtractionSanitizer.unstamped(content)
        let parsed = MemoryLineKindParser.parse(clean)
        let tagged = MemoryLineKindParser.normalizeForStorage(clean, defaultSection: section)
        let stamped = try MemoryExtractionSanitizer.stamped(tagged, source: source)
        return "- [\(parsed.day ?? isoDay(now))] " + stamped
    }

    /// Manual deletion is intentional. Preserve headings and unmodified original entries.
    public func saveEditedMemory(_ text: String, ifMatching previous: String, now: Date = Date()) throws {
        let existing = Set(previous.components(separatedBy: "\n"))
        var result = [String]()
        var progress = [String]()
        for line in text.components(separatedBy: "\n") {
            let value = line.trimmingCharacters(in: .whitespaces)
            if existing.contains(line) || value.isEmpty || value.hasPrefix("#") {
                result.append(line)
                continue
            }
            let normalized = try Self.storageLine(value, now: now, source: nil)
            if MemoryEphemeralDetector.isEphemeralProgress(normalized) { progress.append(normalized) }
            else { result.append(normalized) }
        }
        if !progress.isEmpty {
            try Self.lock.withLock {
                guard try currentDocument() == previous else { throw EditError.ambiguous }
                try journalLocked(progress, in: localStore, now: now)
            }
        }
        try replaceFile(Self.indexName, content: result.joined(separator: "\n"), ifMatching: previous, now: now)
    }

    static func merging(_ incoming: [String], into text: String) -> String {
        func key(_ line: String) -> String {
            MemoryLineKindParser.parse(MemoryExtractionSanitizer.unstamped(line)).canonicalLine
        }
        var known = Set(MemoryLineAddress.entries(in: text, file: indexName).map { key($0.raw) })
        let fresh = incoming.filter { known.insert(key($0)).inserted }
        guard !fresh.isEmpty else { return text }
        var lines = text.components(separatedBy: "\n")
        let start = lines.first?.hasPrefix("# ") == true ? 1 : 0
        lines.insert(contentsOf: fresh, at: start)
        return lines.joined(separator: "\n") + (text.isEmpty || text.hasSuffix("\n") ? "" : "\n")
    }

    /// Strip only the generated catalog. Handwritten sections and non-link prose survive.
    public static func removingLegacyCatalog(_ text: String) -> String {
        guard text.contains("## Topic Files") || text.contains("## 主题文件")
                || text.contains("Store detailed notes in topic files") else { return text }
        var catalog = false
        let cleaned = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").filter { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                catalog = ["## Topic Files", "## 主题文件"].contains(line)
                return !catalog
            }
            if line.hasPrefix("This is the memory index maintained automatically by Asky")
                || line.hasPrefix("Store detailed notes in topic files in this folder")
                || line.hasPrefix("这是记忆索引，由 Asky 自动维护")
                || line.hasPrefix("某个主题的细节放在同目录的主题文件里") { return false }
            return !(catalog && line.range(of: #"^- \[([^\]]+\.md)\]\(\1\)"#, options: .regularExpression) != nil)
        }.joined(separator: "\n")
        let headings = cleaned.components(separatedBy: .newlines).filter { !$0.isEmpty }
        if headings == ["# Asky Memory", "## About Me", "## Preferences"] { return "" }
        return cleaned
    }

    /// Preserve unstructured notes while reconciling two independent imports made on different dates.
    public static func joiningConcurrentEdits(newer: String, older: String) -> String {
        func key(_ raw: String) -> String {
            guard raw.hasPrefix("- ") else { return raw }
            return "- " + MemoryLineKindParser.parse(raw).canonicalLine
        }
        var seen = Set(newer.components(separatedBy: "\n").map(key))
        let extra = older.components(separatedBy: "\n").filter { !$0.isEmpty && seen.insert(key($0)).inserted }
        guard !extra.isEmpty else { return newer }
        return newer + (newer.isEmpty || newer.hasSuffix("\n") ? "" : "\n") + extra.joined(separator: "\n") + "\n"
    }

    /// No YAML dependency. Only a complete header at the start of an old document is skipped.
    func importLocked(_ content: String, now: Date, section: String? = nil) throws {
        var rows = Self.removingLegacyCatalog(content).replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")[...]
        if rows.first == "---", let end = rows.dropFirst().firstIndex(of: "---") { rows = rows[(end + 1)...] }
        var facts = [String]()
        var progress = [String]()
        var heading = section
        for raw in rows {
            var value = raw.trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("## ") { heading = String(value.dropFirst(3)) }
            guard !value.isEmpty, !value.hasPrefix("#"), value != "---", !value.hasPrefix("<!--") else { continue }
            if value.hasPrefix("* ") || value.hasPrefix("+ ") { value.removeFirst(2) }
            guard !MemoryLineKindParser.parse(value).body.isEmpty else { continue }
            let source = value.components(separatedBy: " · from: ").dropFirst().first
            let line = try Self.storageLine(value, section: heading, now: now, source: source)
            if MemoryEphemeralDetector.isEphemeralProgress(line) { progress.append(line) }
            else { facts.append(line) }
        }
        if !progress.isEmpty { try journalLocked(progress, in: localStore, now: now, migrating: true) }
        let before = try currentDocument()
        let after = Self.merging(facts, into: Self.removingLegacyCatalog(before))
        if before != after { try after.write(to: indexURL, atomically: true, encoding: .utf8) }
    }

    /// Persist both destinations before moving the untouched source. The digest doubles as
    /// a receipt for replayed cloud records, even after the user forgets a migrated fact.
    private func absorbLocked(_ content: String, name: String, local: URL?, now: Date) throws {
        let digest = SHA256.hash(data: Data(content.utf8)).map { String(format: "%02x", $0) }.joined()
        let directory = archiveDirectoryURL.appendingPathComponent("legacy").appendingPathComponent(digest)
        let target = directory.appendingPathComponent(name)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if fm.fileExists(atPath: target.path) {
            guard try String(contentsOf: target, encoding: .utf8) == content else { throw EditError.ambiguous }
            if let local, try String(contentsOf: local, encoding: .utf8) == content { try fm.removeItem(at: local) }
            return
        }
        try importLocked(content, now: now)
        if let local {
            guard try String(contentsOf: local, encoding: .utf8) == content else { throw EditError.ambiguous }
            try fm.moveItem(at: local, to: target)
        } else {
            try content.write(to: target, atomically: true, encoding: .utf8)
        }
    }

    public func absorbLegacyCloudDocument(_ content: String, name: String, now: Date = Date()) throws {
        guard !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
              name.lowercased().hasSuffix(".md"), !["memory.md", "soul.md"].contains(name.lowercased())
        else { throw EditError.invalidFileName }
        try Self.lock.withLock { try absorbLocked(content, name: name, local: nil, now: now) }
    }

    public func migrateLegacyDocuments(now: Date = Date()) throws {
        try Self.lock.withLock {
            let fm = FileManager.default
            guard fm.fileExists(atPath: root.path) else { return }
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
            let urls = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
            let original = try currentDocument()
            let cleaned = Self.removingLegacyCatalog(original)
            if original != cleaned {
                let backup = archiveDirectoryURL.appendingPathComponent("legacy")
                try fm.createDirectory(at: backup, withIntermediateDirectories: true)
                try original.write(to: backup.appendingPathComponent(Self.contentDigest(original) + ".md"),
                                   atomically: true, encoding: .utf8)
                try cleaned.write(to: indexURL, atomically: true, encoding: .utf8)
            }
            for url in urls.sorted(by: { $0.path < $1.path }) where url.pathExtension.lowercased() == "md" {
                let name = url.lastPathComponent
                guard !["memory.md", "soul.md"].contains(name.lowercased()) else { continue }
                let props = try url.resourceValues(forKeys: keys)
                guard props.isRegularFile == true && props.isSymbolicLink != true else { continue }
                // Leave undecodable files in place. They must neither block unrelated writes nor be tombstoned.
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                try absorbLocked(text, name: name, local: url, now: now)
            }
        }
    }
}

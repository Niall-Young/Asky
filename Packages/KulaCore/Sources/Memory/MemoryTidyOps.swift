import Foundation
import ToolService

public struct MemoryTidyPlan: Codable, Equatable, Sendable {
    public enum OpKind: String, Codable, Sendable { case merge, retire, demote }
    public struct Operation: Codable, Equatable, Sendable {
        public var op: OpKind
        public var file: String
        public var keep: String?
        public var archive: [String]?
        public var target: String?
        public var toFile: String?
        public var topicType: MemoryFolder.MemoryType?
        public var topicDescription: String?
        public var keywords: [String]?
        public var reason: String?
    }
    public var ops: [Operation]
    public var enrichKeywords: [String: [String]]?
}

enum MemoryTidyOps {
    enum Failure: Error { case excessiveReduction, oversizedTopic }

    static func parse(_ reply: String) -> MemoryTidyPlan? {
        let text = MemoryExtractor.stripThinking(reply)
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONDecoder().decode(MemoryTidyPlan.self, from: Data(text[start...end].utf8))
    }

    static func annotated(_ name: String, text: String) -> String {
        let entries = MemoryLineAddress.entries(in: text, file: name)
        var lines = text.components(separatedBy: "\n")
        for entry in entries {
            let parsed = entry.parsed
            let label = (parsed.isProtected ? "PROTECTED:" : "") + parsed.kind.rawValue
            lines[entry.lineNumber - 1] = "[\(entry.id)] [\(label)] \(entry.raw)"
        }
        return "=== \(name) ===\n" + lines.joined(separator: "\n")
    }

    /// Validate every operand against the immutable input. No operation can target another operation's output.
    static func apply(_ plan: MemoryTidyPlan, snapshot: [String: String], participating: Set<String>,
                      memory: MemoryFolder, now: Date) throws {
        var files = snapshot
        var addresses = [String: [String: MemoryLineAddress]]()
        var total = 0
        for name in participating {
            guard let text = snapshot[name], (try? MemoryFolder.fileName(name)) == name else { continue }
            let entries = MemoryLineAddress.entries(in: text, file: name)
            total += entries.count
            addresses[name] = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        }
        var reserved = [String: Set<String>]()
        var removed = [String: Set<Int>]()
        var authorized = Set<String>()
        var relocated = Set<String>()
        var demotions = [(MemoryLineAddress, MemoryTidyPlan.Operation, String)]()

        for op in plan.ops {
            let file = op.file
            guard let candidates = addresses[file] else { continue }
            let used = reserved[file] ?? []
            var victims = [MemoryLineAddress]()
            switch op.op {
            case .merge:
                guard let keep = op.keep, let survivor = candidates[keep], !used.contains(keep),
                      let ids = op.archive, !ids.isEmpty, !ids.contains(keep),
                      Set(ids).count == ids.count, used.isDisjoint(with: ids) else { continue }
                victims = ids.compactMap { candidates[$0] }
                guard victims.count == ids.count, victims.allSatisfy({
                    !$0.parsed.isProtected || (survivor.parsed.isProtected && $0.raw.utf8.elementsEqual(survivor.raw.utf8))
                }) else { continue }
                reserved[file, default: []].insert(keep)
            case .retire:
                guard let id = op.target, !used.contains(id), let victim = candidates[id],
                      !victim.parsed.isProtected else { continue }
                victims = [victim]
            case .demote:
                guard file == MemoryFolder.indexName, let id = op.target, !used.contains(id),
                      let victim = candidates[id], !victim.parsed.isProtected,
                      let target = op.toFile, (try? MemoryFolder.fileName(target)) == target,
                      target != file else { continue }
                victims = [victim]
                demotions.append((victim, op, target))
            }
            for entry in victims {
                reserved[file, default: []].insert(entry.id)
                removed[file, default: []].insert(entry.lineNumber)
                if op.op == .demote {
                    relocated.insert("\(file):\(entry.id)")
                } else {
                    authorized.insert("\(file):\(entry.id)")
                }
            }
        }

        guard authorized.count * 4 <= total else { throw Failure.excessiveReduction }
        for (name, numbers) in removed {
            var lines = (snapshot[name] ?? "").components(separatedBy: "\n")
            for number in numbers.sorted(by: >) { lines.remove(at: number - 1) }
            files[name] = lines.joined(separator: "\n")
        }
        for (entry, op, target) in demotions {
            var text = files[target] ?? ""
            MemoryFolder.enrichTopic(&text, file: target, content: entry.raw, keywords: op.keywords ?? [],
                                     type: op.topicType, description: op.topicDescription, now: now)
            if !text.hasSuffix("\n") { text += "\n" }
            text += entry.raw + "\n"
            files[target] = text
            MemoryFolder.registerTopic(target, description: op.topicDescription, in: &files[MemoryFolder.indexName, default: ""])
        }
        for (name, tags) in plan.enrichKeywords ?? [:] {
            guard name != MemoryFolder.indexName, addresses[name] != nil, !tags.isEmpty, var text = files[name] else { continue }
            MemoryFolder.enrichTopic(&text, file: name, content: "", keywords: tags, now: now)
            files[name] = text
        }
        for (name, text) in files where text != snapshot[name] {
            let limit = name == MemoryFolder.indexName ? MemoryFolder.maxIndexCharacters : MemoryFolder.maxTopicCharacters
            guard text.count <= max(limit, snapshot[name]?.count ?? 0) else { throw Failure.oversizedTopic }
        }
        try memory.replaceAll(files, ifMatching: snapshot, now: now,
                              authorizedRemovals: authorized, relocatedLines: relocated)
    }
}

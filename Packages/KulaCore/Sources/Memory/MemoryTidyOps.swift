import Foundation
import ToolService

public struct MemoryTidyPlan: Codable, Equatable, Sendable {
    public enum OpKind: String, Codable, Sendable { case merge, retire }
    public struct Operation: Codable, Equatable, Sendable {
        public var op: OpKind
        public var file: String?
        public var keep: String?
        public var archive: [String]?
        public var target: String?
        public var reason: String?
    }
    public var ops: [Operation]
}

enum MemoryTidyOps {
    enum Failure: Error { case excessiveReduction }

    static func parse(_ reply: String) -> MemoryTidyPlan? {
        let text = MemoryExtractor.stripThinking(reply)
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONDecoder().decode(MemoryTidyPlan.self, from: Data(text[start...end].utf8))
    }

    /// Validate every operand against the immutable input. No operation can target another operation's output.
    static func apply(_ plan: MemoryTidyPlan, snapshot: String, allowed: Set<String>,
                      memory: MemoryFolder, now: Date) throws {
        let file = MemoryFolder.indexName
        let entries = MemoryLineAddress.entries(in: snapshot, file: file)
        let candidates = Dictionary(uniqueKeysWithValues: entries.filter { allowed.contains($0.id) }.map { ($0.id, $0) })
        var used = Set<String>()
        var removed = Set<Int>()
        var authorized = Set<String>()
        for op in plan.ops {
            guard op.file == nil || op.file == file else { continue }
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
                used.insert(keep)
            case .retire:
                guard let id = op.target, !used.contains(id), let victim = candidates[id],
                      !victim.parsed.isProtected else { continue }
                victims = [victim]
            }
            for entry in victims {
                used.insert(entry.id)
                removed.insert(entry.lineNumber)
                authorized.insert(entry.id)
            }
        }
        guard removed.count * 4 <= entries.count else { throw Failure.excessiveReduction }
        var lines = snapshot.components(separatedBy: "\n")
        for number in removed.sorted(by: >) { lines.remove(at: number - 1) }
        guard !removed.isEmpty else {
            guard memory.read() == snapshot else { throw MemoryFolder.EditError.ambiguous }
            return
        }
        try memory.replaceFile(file, content: lines.joined(separator: "\n"), ifMatching: snapshot,
                               now: now, authorizedRemovals: authorized)
    }
}

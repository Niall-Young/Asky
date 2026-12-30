import Foundation

public struct ScriptRunRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let scriptID: UUID
    public let scriptTitle: String
    public let argument: String?
    public let exitCode: Int32
    public let errorMessage: String?
    public let durationMs: Int
    public let startedAt: Date
    public let output: String

    public var succeeded: Bool { exitCode == 0 && errorMessage == nil }

    public init(command: ScriptCommand, argument: String?, exitCode: Int32, errorMessage: String?,
                durationMs: Int, startedAt: Date, output: String) {
        id = UUID()
        scriptID = command.id
        scriptTitle = command.title
        self.argument = command.requiresArgument && argument != "" ? argument : nil
        self.exitCode = exitCode
        self.errorMessage = errorMessage
        self.durationMs = durationMs
        self.startedAt = startedAt
        // Drop an incomplete trailing scalar instead of introducing a replacement character.
        var bytes = output.utf8.prefix(64 * 1024)
        while String(bytes: bytes, encoding: .utf8) == nil { bytes = bytes.dropLast() }
        self.output = String(decoding: bytes, as: UTF8.self)
    }
}

/// One writer per LocalStore. Run logs are local working data, independent of settings and sync.
public actor ScriptRunHistoryStore {
    private let file: URL
    private var cache: [ScriptRunRecord]?
    private var observers: [UUID: AsyncStream<[ScriptRunRecord]>.Continuation] = [:]

    public init(root: URL) {
        file = root.appending(path: "script-run-history.json")
    }

    public func records() throws -> [ScriptRunRecord] {
        if let cache { return cache }
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let saved = try JSONDecoder().decode([ScriptRunRecord].self, from: Data(contentsOf: file))
        let latest = Array(saved.prefix(200))
        cache = latest
        return latest
    }

    public func snapshots() throws -> AsyncStream<[ScriptRunRecord]> {
        let initial = try records()
        let id = UUID()
        let (stream, subscriber) = AsyncStream<[ScriptRunRecord]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        subscriber.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        observers[id] = subscriber
        subscriber.yield(initial)
        return stream
    }

    private func unsubscribe(_ id: UUID) { observers[id] = nil }

    public func append(_ record: ScriptRunRecord) throws {
        var updated = try records()
        let index = updated.firstIndex { $0.startedAt <= record.startedAt } ?? updated.count
        updated.insert(record, at: index)
        try save(Array(updated.prefix(200)))
    }

    public func delete(_ id: UUID) throws { try save(records().filter { $0.id != id }) }
    package func clearMatching(_ expected: [ScriptRunRecord]) throws {
        guard try records() == expected else { throw CocoaError(.fileWriteFileExists) }
        try clear()
    }

    public func clear() throws { try save([]) }

    private func save(_ updated: [ScriptRunRecord]) throws {
        try JSONEncoder().encode(updated).write(to: file, options: .atomic)
        cache = updated
        for observer in observers.values { observer.yield(updated) }
    }
}

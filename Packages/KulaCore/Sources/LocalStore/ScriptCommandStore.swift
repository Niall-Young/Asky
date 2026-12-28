import Foundation

public struct ScriptCommand: Identifiable, Codable, Equatable, Sendable {
    public enum Interpreter: String, Codable, CaseIterable, Sendable {
        case zsh = "/bin/zsh"
        case bash = "/bin/bash"
        case python = "/usr/bin/env python3"
        case appleScript = "/usr/bin/osascript"
        case node = "/usr/bin/env node"
        case sh = "/bin/sh"
    }

    public enum OutputMode: String, Codable, CaseIterable, Sendable {
        case silentToast, previewPanel, silent, clipboard
    }

    public let id: UUID
    public var title: String
    public var script: String
    public var interpreter: Interpreter
    public var outputMode: OutputMode
    public var argumentPlaceholder: String?
    public var workingDirectory: String?
    public var isEnabled: Bool
    public let createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), title: String = "", script: String = "", interpreter: Interpreter = .zsh,
                outputMode: OutputMode = .silentToast, argumentPlaceholder: String? = nil,
                workingDirectory: String? = nil, isEnabled: Bool = true,
                createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.script = script
        self.interpreter = interpreter
        self.outputMode = outputMode
        self.argumentPlaceholder = argumentPlaceholder
        self.workingDirectory = workingDirectory
        self.isEnabled = isEnabled
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var effectiveInterpreter: String {
        guard script.hasPrefix("#!") else { return interpreter.rawValue }
        return String(script.dropFirst(2).prefix { !$0.isNewline }).trimmingCharacters(in: .whitespaces)
    }

    public var requiresArgument: Bool {
        !(argumentPlaceholder ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var isValid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        effectiveInterpreter.hasPrefix("/") &&
        ![title, script, argumentPlaceholder ?? "", workingDirectory ?? ""].contains { $0.utf8.contains(0) }
    }

    public static let fileExtensions = ["sh", "zsh", "py", "applescript", "js"]

    public static func importing(_ url: URL) throws -> Self {
        let data = try Data(contentsOf: url)
        guard fileExtensions.contains(url.pathExtension.lowercased()),
              var source = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        if source.first == "\u{feff}" { source.removeFirst() }
        source = source.replacingOccurrences(of: "\r\n", with: "\n")
        let fallback: Interpreter = switch url.pathExtension.lowercased() {
        case "py": .python
        case "js": .node
        case "applescript": .appleScript
        case "sh": .bash
        default: .zsh
        }
        var item = Self(title: url.deletingPathExtension().lastPathComponent, script: source, interpreter: fallback)
        if let known = Interpreter(rawValue: item.effectiveInterpreter) { item.interpreter = known }
        struct Argument: Decodable { let placeholder: String? }
        for line in source.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty { continue }
            guard let prefix = ["#", "//", "--"].first(where: { text.hasPrefix($0) }) else { break }
            let parts = text.dropFirst(prefix.count).split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            switch parts[0] {
            case "@raycast.title": item.title = value
            case "@raycast.mode": item.outputMode = ["fullOutput", "inline"].contains(value) ? .previewPanel : .silentToast
            case "@raycast.argument1":
                item.argumentPlaceholder = (try? JSONDecoder().decode(Argument.self, from: Data(value.utf8)))?.placeholder
            case "@raycast.currentDirectoryPath": item.workingDirectory = value
            default: break
            }
        }
        guard item.isValid else { throw CocoaError(.fileReadCorruptFile) }
        return item
    }
}

public struct ScriptCommandStore: Sendable {
    private let store: LocalStore
    public init(_ store: LocalStore) { self.store = store }

    public func all() throws -> [ScriptCommand] {
        try store.db.query("SELECT * FROM script_commands ORDER BY created_at DESC, id").map(Self.decode)
    }

    public func command(id: UUID) throws -> ScriptCommand? {
        try store.db.query("SELECT * FROM script_commands WHERE id = ?", [id.uuidString]).first.map(Self.decode)
    }

    public func upsert(_ item: ScriptCommand) throws {
        guard item.isValid else { throw CocoaError(.fileWriteUnknown) }
        try store.db.run("""
            INSERT INTO script_commands
                (id, title, script, interpreter, output_mode, argument_placeholder, working_directory, enabled, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET title=excluded.title, script=excluded.script, interpreter=excluded.interpreter,
                output_mode=excluded.output_mode, argument_placeholder=excluded.argument_placeholder,
                working_directory=excluded.working_directory, enabled=excluded.enabled, updated_at=excluded.updated_at
            """, [item.id.uuidString, item.title, item.script, item.interpreter.rawValue, item.outputMode.rawValue,
                  item.argumentPlaceholder, item.workingDirectory, item.isEnabled,
                  item.createdAt.timeIntervalSinceReferenceDate, item.updatedAt.timeIntervalSinceReferenceDate])
    }

    public func delete(id: UUID) throws {
        try store.db.run("DELETE FROM script_commands WHERE id = ?", [id.uuidString])
    }

    public func replaceAll(_ items: [ScriptCommand]) throws {
        try store.db.transaction {
            try store.db.run("DELETE FROM script_commands")
            for item in items { try upsert(item) }
        }
    }

    private static func decode(_ row: Row) throws -> ScriptCommand {
        guard let id = UUID(uuidString: row.string("id") ?? ""),
              let title = row.string("title"), let script = row.string("script"),
              let interpreter = ScriptCommand.Interpreter(rawValue: row.string("interpreter") ?? ""),
              let mode = ScriptCommand.OutputMode(rawValue: row.string("output_mode") ?? ""),
              let created = row.double("created_at"), let updated = row.double("updated_at")
        else { throw CocoaError(.fileReadCorruptFile) }
        return ScriptCommand(id: id, title: title, script: script, interpreter: interpreter, outputMode: mode,
                             argumentPlaceholder: row.string("argument_placeholder"), workingDirectory: row.string("working_directory"),
                             // Legacy backups and databases may carry a retired per-record switch.
                             isEnabled: true, createdAt: Date(timeIntervalSinceReferenceDate: created),
                             updatedAt: Date(timeIntervalSinceReferenceDate: updated))
    }
}

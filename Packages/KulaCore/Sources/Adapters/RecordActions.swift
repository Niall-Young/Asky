import AppKit
import Contracts
import DirectActions
import Foundation
import LocalStore
import Router
import ToolService

enum RecordKind: String, CaseIterable {
    case clipboard, snippet, quicklink, notepad, calculation, scriptRun, calendar

    var actions: Set<String> {
        switch self {
        case .clipboard: ["preview", "copy", "reveal", "paste", "attach", "delete", "clear"]
        case .snippet: ["render", "copy", "paste"]
        case .quicklink: ["preview", "copy", "reveal", "open"]
        case .notepad: ["preview", "copy", "attach", "open"]
        case .calculation: ["copy", "rerun", "delete"]
        case .scriptRun: ["preview", "edit", "copy", "rerun", "delete", "clear"]
        case .calendar: ["open", "copy"]
        }
    }

    var source: DataSourceID {
        switch self {
        case .clipboard: .clipboard
        case .snippet: .snippets
        case .quicklink: .quicklinks
        case .notepad: .notepad
        case .calculation: .askySettings
        case .scriptRun: .launcher
        case .calendar: .calendar
        }
    }
    var allowed: Bool { ToolAccess.denial(for: source, feature: AskyFeature.allCases.first { $0.source == source }) == nil }
}

private struct Record: Sendable {
    let id: String
    let revision: String
    let text: String
    var clip: ClipboardItem?
    var link: URL?
    var run: ScriptRunRecord?
    var missing: [String] = []
}

func snapshot<T: Encodable>(_ value: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return operationRevision(try encoder.encode(value))
}

extension OperationTool {
    private var clips: ClipboardStore { ClipboardStore(config.store, retention: host.clipRetention()) }

    private func recordKind(_ action: String, _ a: JSONValue) throws -> RecordKind {
        guard let kind = RecordKind(rawValue: a.text("kind")), kind.actions.contains(action),
              a["fields"] == nil || [.snippet, .quicklink].contains(kind),
              a["format"] == nil || [.calculation, .notepad, .clipboard].contains(kind),
              a["occurrence"] == nil || kind == .calendar,
              a["id"] == nil || a["ref"] == nil && (["render", "preview"].contains(action) || kind == .calendar),
              a["limit"] == nil && a["query"] == nil || (kind == .scriptRun && a["ref"] == nil && a["id"] == nil)
        else { throw invalidTarget("kind") }
        guard kind.allowed else { throw DesktopStop(.sourceDisabled(kind.source)) }
        return kind
    }

    private func loadRecord(_ kind: RecordKind, _ a: JSONValue) async throws -> Record {
        let id: String
        let expected: String?
        if let ref = a["ref"]?.stringValue {
            guard case .record(let type, let key, let version) = try refs.operation(ref), type == kind.rawValue else { throw staleTarget() }
            id = key
            expected = version
        } else {
            id = try Args.requiredString(a, "id")
            expected = nil
        }
        let value = try await resolveRecord(kind, id: id, a)
        guard expected == nil || expected == value.revision else { throw staleTarget() }
        return value
    }

    private func resolveRecord(_ kind: RecordKind, id: String, _ a: JSONValue) async throws -> Record {
        let format = a.text("format")
        switch kind {
        case .clipboard:
            guard ["", "plainText"].contains(format), let item = clips.item(id: id),
                  item.pinned || item.createdAt > Date().addingTimeInterval(-clips.retentionInterval) else { throw staleTarget() }
            let revision = try snapshot([item.contentHash, String(item.createdAt.timeIntervalSince1970), item.text ?? ""] + item.filePaths)
            return Record(id: id, revision: revision, text: item.kind == .file ? item.filePaths.joined(separator: "\n") : item.text ?? item.imageTitle, clip: item)
        case .notepad:
            guard let note = NotepadStore(config.store).note(id: id), let link = AskyURLRoute.noteURL(id: id) else { throw staleTarget() }
            let text: String
            switch format {
            case "", "markdown": text = note.content
            case "plainText":
                guard let plain = await host.host()?.plainText(note.content) else { throw staleTarget() }
                text = plain
            case "link": text = link.absoluteString
            default: throw invalidTarget("format")
            }
            return Record(id: id, revision: try snapshot(note), text: text, link: link)
        case .scriptRun:
            guard let run = try await config.store.scriptRunHistory.records().first(where: { $0.id.uuidString == id }) else { throw staleTarget() }
            return Record(id: id, revision: try snapshot(run), text: run.output, run: run)
        case .calculation:
            guard ["", "equation", "result"].contains(format),
                  let item = ToolService.calculatorHistory(in: config.store, retention: host.retention()).first(where: { $0.id == id })
            else { throw staleTarget() }
            let equation = item.equation ?? item.expression + " = " + item.result
            return Record(id: id, revision: item.snapshot, text: format == "equation" ? equation : item.result)
        case .snippet:
            let library = SnippetStore(config.store).all()
            guard let snippet = library.first(where: { $0.id == id && $0.enabled }) else { throw staleTarget() }
            let probe = SnippetRenderer.render(snippet, allSnippets: library)
            let fields = a["fields"]?.objectValue ?? [:]
            guard fields.allSatisfy({ key, value in
                guard let field = probe.missingArguments.first(where: { $0.name == key }), let text = value.stringValue else { return false }
                return field.options.isEmpty || field.options.contains(text)
            }), !probe.readsSelection else { throw invalidTarget("fields") }
            if probe.readsClipboard || !probe.historyOffsets.isEmpty { try checkClipboard() }
            let clipboard = probe.readsClipboard ? await host.clipboard() : ""
            var context = SnippetRenderContext(clipboardText: { clipboard }, formats: config.snippetFormats())
            context.arguments = fields.compactMapValues(\.stringValue)
            for offset in probe.historyOffsets { context.history[offset] = clips.textClip(at: offset) }
            let output = SnippetRenderer.render(snippet, allSnippets: library, context: context)
            guard !output.truncatedCycle, !output.truncatedLength else { throw invalidTarget("snippet") }
            return Record(id: id, revision: try snapshot(library), text: output.text, missing: output.missingArguments.map(\.name))
        case .quicklink:
            guard let item = config.quicklinks().first(where: { $0.id.uuidString == id }) else { throw staleTarget() }
            let fields = a["fields"]?.objectValue ?? [:]
            guard fields.keys.allSatisfy({ $0 == "query" && item.supportsQuery && fields[$0]?.stringValue != nil }) else { throw invalidTarget("fields") }
            let query = fields["query"]?.stringValue ?? ""
            if item.supportsQuery && query.isEmpty { return Record(id: id, revision: try snapshot(item), text: "", missing: ["query"]) }
            if item.usesClipboard { try checkClipboard() }
            let clipboard = item.usesClipboard ? await host.clipboard() : ""
            let result = try await desktopIO { try item.resolve(with: .init(query: query, clipboard: clipboard)).get() }
            guard safeWebURL(result.url) || result.kind == .localPath else { throw invalidTarget("url") }
            return Record(id: id, revision: try snapshot(item), text: result.displayTarget, link: result.url)
        case .calendar:
            let occurrence = try a["occurrence"].map { _ in try Args.requiredDate(a, "occurrence") }
            let event = try await host.event(id, occurrence)
            let text = ["title", "calendar", "start", "end", "location"].compactMap { event[$0]?.stringValue }.joined(separator: "\n")
            var url = URLComponents()
            url.scheme = "ical"
            url.host = "ekevent"
            url.path = "/" + id
            return Record(id: id, revision: operationRevision(event.canonicalData()), text: text, link: url.url)
        }
    }

    private func checkClipboard() throws {
        if let denial = ToolAccess.denial(for: .clipboard) { throw DesktopStop(denial) }
    }

    func recordRead(_ action: String, _ a: JSONValue) async throws -> AdapterOutput {
        let kind = try recordKind(action, a)
        guard ["preview", "render"].contains(action) else { throw invalidTarget("action") }
        if kind == .scriptRun && a["ref"] == nil && a["id"] == nil {
            let query = a.text("query")
            let items: [JSONValue] = try await config.store.scriptRunHistory.records().filter {
                query.isEmpty || $0.scriptTitle.localizedStandardContains(query)
            }.prefix(a.pageLimit).map { run in
                let ref = try refs.issue(.operation(.record(kind.rawValue, run.id.uuidString, snapshot(run))))
                return ["ref": .string(ref), "title": .string(run.scriptTitle), "startedAt": .string(Args.iso(run.startedAt))]
            }
            return desktopResult(action, "completed", ["items": .array(items)])
        }
        let value = try await loadRecord(kind, a)
        let ref = try refs.issue(.operation(.record(kind.rawValue, value.id, value.revision)))
        return desktopResult(action, "completed", ["ref": .string(ref), "revision": .string(value.revision),
            "preview": .string(String(value.text.prefix(4096))), "missing": .array(value.missing.map(JSONValue.string)),
            "resolved": .bool(value.missing.isEmpty)])
    }

    func recordPlan(_ action: String, _ a: JSONValue) async throws -> DesktopWrite {
        let kind = try recordKind(action, a)
        if action == "clear" { return try await clearPlan(kind) }
        let record = try await loadRecord(kind, a)
        guard record.missing.isEmpty else { throw invalidTarget("fields") }
        let check: @Sendable () async throws -> Void = {
            _ = try recordKind(action, a)
            guard try await loadRecord(kind, a).revision == record.revision else { throw staleTarget() }
        }
        if action == "rerun", let run = record.run {
            return try await scriptPlan(id: run.scriptID, argument: run.argument, check: check)
        }
        if action == "paste" || action == "copy" { try checkClipboard() }
        let target = action == "paste" ? try await pasteTarget(a) : nil
        let title = target?.label ?? kind.rawValue
        let label = record.run?.scriptTitle ?? String(record.text.prefix(180))
        let local = try await localFile(record.link, action)
        let attachment: DesktopFile?
        if action == "attach", let clip = record.clip, clip.kind == .file {
            try refs.check(.files)
            guard clip.filePaths.count == 1, let path = clip.filePaths.first else { throw invalidTarget("ref") }
            attachment = try await desktopIO { try DesktopFile(path, policy: refs.files().policy) }
        } else { attachment = nil }
        return DesktopWrite(definition, .init(target: title, changes: [action, label])) {
            try await check()
            switch action {
            case "delete":
                if kind == .scriptRun, let run = record.run { try await config.store.scriptRunHistory.delete(run.id) }
                else if kind == .calculation { ToolService.deleteCalculatorHistory(id: record.id, in: config.store) }
                else { try await removeClipFiles(clips.delete(ids: [record.id])) }
                return desktopResult(action, "completed", ["count": 1])
            case "rerun":
                return try await CalculatorEvaluateTool(config).execute(["mode": "auto", "recordRef": .string(a.text("ref"))])
            case "copy", "paste":
                try checkClipboard()
                if let target { guard try await pasteTarget(a).matches(target) else { throw staleTarget() } }
                let ok = try await host.deliver(record.clip, record.text, a.text("format"), target)
                if target != nil {
                    return desktopResult(action, ok ? "pending" : "failed", ["submitted": .bool(ok), "verification": "pendingVerification"])
                }
                return desktopResult(action, ok ? "completed" : "failed", ["copied": .bool(ok)])
            case "attach":
                guard case .agent(let session) = ToolAccess.origin else { throw staleTarget() }
                let file: (String, Data)?
                if let attachment {
                    try refs.check(.files)
                    _ = try await refs.validate(attachment)
                    let data = try await desktopIO { try attachment.attachmentData() }
                    _ = try await refs.validate(attachment)
                    file = (attachment.url.lastPathComponent, data)
                } else { file = nil }
                let ok = try await host.host()?.attachRecord(text: record.text, clip: record.clip, file: file, session: session) == true
                return desktopResult(action, ok ? "completed" : "failed", ["attached": .bool(ok), "sent": false])
            case "edit":
                guard let id = record.run?.scriptID, let command = try ScriptCommandStore(config.store).command(id: id) else { throw staleTarget() }
                let ok = await host.host()?.editScript(command) == true
                return desktopResult(action, ok ? "opened" : "failed", ["opened": .bool(ok)])
            case "open", "reveal":
                if let local {
                    try refs.check(.files)
                    _ = try await refs.validate(local)
                    if action == "open" { try await desktopIO { try local.requireSafeOpen() } }
                    return try await refs.runtime.fileAction(action, local.url, nil)
                }
                if action == "reveal" {
                    guard let clip = record.clip, let urls = try await desktopIO({ ClipboardAccess.revealableFiles(for: clip) }) else { throw staleTarget() }
                    await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting(urls) }
                    return desktopResult(action, "pending", ["submitted": true])
                }
                guard let url = record.link else { throw invalidTarget("url") }
                if kind == .notepad, let open = config.openRoute { return AdapterOutput(route: try await open(url.absoluteString), url: nil) }
                let ok = await host.open(url)
                return desktopResult(action, ok ? "opened" : "failed", ["opened": .bool(ok)])
            default: throw invalidTarget("action")
            }
        }
    }

    private func localFile(_ url: URL?, _ action: String) async throws -> DesktopFile? {
        guard let url, url.isFileURL, ["open", "reveal"].contains(action) else { return nil }
        try refs.check(.files)
        return try await desktopIO {
            let file = try DesktopFile(url.path, policy: refs.files().policy)
            if action == "open" { try file.requireSafeOpen() }
            return file
        }
    }

    private func pasteTarget(_ a: JSONValue) async throws -> DesktopProcess {
        try refs.check(.apps)
        guard refs.runtime.trusted() else { throw axDenied() }
        guard case .instance(let process) = try refs.target(a.text("targetRef")) else { throw staleTarget() }
        return try await refs.validate(process)
    }

    private func removeClipFiles(_ deleted: [String]) async throws {
        try await desktopIO {
            let root = config.store.clipboardDirectory.standardizedFileURL
            ClipboardAccess.removeFiles(deleted.filter { URL(filePath: $0).standardizedFileURL.deletingLastPathComponent().path == root.path })
        }
    }

    private func clearPlan(_ kind: RecordKind) async throws -> DesktopWrite {
        let runs = kind == .scriptRun ? try await config.store.scriptRunHistory.records() : []
        let candidates = kind == .clipboard ? try clips.clearCandidates() : []
        let count = runs.count + candidates.count
        return DesktopWrite(definition, .init(target: kind.rawValue, changes: [CoreLocalization.text("清空"), String(count)]), fresh: true) {
            if kind == .scriptRun {
                try await config.store.scriptRunHistory.clearMatching(runs)
            } else {
                guard let paths = try clips.deleteMatching(candidates) else { throw staleTarget() }
                try await removeClipFiles(paths)
            }
            return desktopResult("clear", "completed", ["count": .number(Double(count))])
        }
    }

    func scriptPlan(id: UUID, argument: String?, check: @escaping @Sendable () async throws -> Void) async throws -> DesktopWrite {
        let tool = ScriptCommandTool(config: config, operation: .run)
        let args: JSONValue = ["id": .string(id.uuidString), "argument": argument.map(JSONValue.string) ?? .null]
        let approval = try await tool.preview(args)
        let script = try ScriptCommandStore(config.store).command(id: id)
        return DesktopWrite(definition, approval, fresh: true) {
            try await check()
            guard try ScriptCommandStore(config.store).command(id: id) == script else { throw staleTarget() }
            return try await ScriptTool.$approvedPreview.withValue(approval) { try await host.runScript(tool, args) }
        }
    }
}

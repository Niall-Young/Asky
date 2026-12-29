import Contracts
import Foundation

/// Keep platform lookups out of the JSON reader. Only named export categories are traversed.
public struct RaycastPayload: Sendable {
    public struct Binding: Sendable {
        public let id: String
        public let application: String?
        public let alias: String?
        public let key: String?
        public let code: Int?
        public let modifiers: [String]
    }

    public struct Clip: Sendable {
        public let text: String
        public let pinned: Bool
        public let created: Date?
    }

    public private(set) var snippets: [Snippet] = []
    public private(set) var links: [(link: Quicklink, application: String?)] = []
    public private(set) var bindings: [Binding] = []
    public private(set) var clips: [Clip] = []

    private typealias Object = [String: Any]

    public init(json: Data, standalone: Bool = false) throws {
        guard let object = try? JSONSerialization.jsonObject(with: json) else { throw RaycastArchive.Failure.malformed }
        let envelope = object as? Object ?? [:]
        let root = envelope["data"] as? Object ?? envelope
        let entries = object as? [Any] ?? root["data"] as? [Any] ?? [root]
        let single = entries.compactMap { $0 as? Object }
        let group = root["quicklinks"] as? Object ?? [:]
        let settings = root["settings"] as? Object ?? [:]
        let aliases = settings["aliases"] as? [String: String] ?? [:]
        var apps: [String: String] = [:]
        for platform in Self.rows(group["openWithPlatforms"] ?? root["openWithPlatforms"], key: "openWithPlatforms") {
            if let id = platform.string("id"), let app = platform.appReference { apps[id] = app }
        }
        for (id, value) in group["openWithPlatforms"] as? Object ?? [:] {
            apps[id] = (value as? Object)?.appReference ?? value as? String
        }
        let snippetRows = Self.rows(root["snippets"], key: "snippets")
        let linkRows = Self.rows(root["quicklinks"] ?? root["quickLinks"], key: "quicklinks")
        let snippetSource = root["snippets"] == nil ? single : snippetRows
        let linkSource = root["quicklinks"] == nil && root["quickLinks"] == nil ? single : linkRows
        for row in snippetSource {
            guard let name = row.string("title", "name"), let content = row["text"] as? String,
                  !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            // Both renderers use {clipboard}, {date}, {time}, {datetime}, {cursor} and {uuid}.
            snippets.append(Snippet(name: name, content: content, keyword: row.trigger ?? ""))
        }
        for row in linkSource {
            guard let name = row.string("name", "title"), let url = row.string("link", "url", "template") else { continue }
            let template = url.replacingOccurrences(
                of: #"(?i)\{(?:query|argument(?:\s+name\s*=\s*(?:"[^"{}]*"|'[^'{}]*'))?)\}"#,
                with: "{query}", options: .regularExpression)
            var source = row
            if source.trigger == nil, let id = row.string("id") {
                source["alias"] = aliases[id] ?? aliases["c:r:quicklinks::-::" + id]
            }
            let link = Quicklink(name: name, template: template, keyword: source.trigger)
            guard link.targetKind != nil else { continue }
            let app = row.string("openWith", "openWithPlatformId", "openWithPlatformID") ?? (row["openWith"] as? Object)?.appReference
            links.append((link, app.flatMap { apps[$0] ?? $0 }))
        }
        guard !standalone else { return }
        let history = Self.rows(root["clipboardHistory"], key: "items")
        for row in history {
            let representations = Self.rows(row["representations"], key: "items")
            let plain = representations.first {
                ["text/plain", "public.utf8-plain-text", "text"].contains($0.string("type", "mimeType", "uti") ?? "")
            }
            guard let text = (row["text"] ?? plain?["text"] ?? plain?["value"] ?? plain?["data"]) as? String,
                  !text.isEmpty else { continue }
            let date = row.string("createdAt").flatMap {
                (try? Date($0, strategy: .iso8601.time(includingFractionalSeconds: true))) ?? (try? Date($0, strategy: .iso8601))
            }
            clips.append(.init(text: text, pinned: row["pinned"] as? Bool == true, created: date))
        }

        for section in [settings, root] {
            for category in ["commands", "applications", "aliases", "commandAliases", "hotkeys", "hotKeys", "KeyShortcut", "keyShortcuts"] {
                let input = section[category]
                var records = Self.rows(input, key: "items")
                if let map = input as? Object, records.isEmpty {
                    for id in map.keys.sorted() {
                        var record = map[id] as? Object ?? [:]
                        record["commandId"] = id
                        if let string = map[id] as? String {
                            record[category.lowercased().contains("alias") ? "alias" : "hotkey"] = string
                        }
                        records.append(record)
                    }
                }
                for row in records {
                    guard var id = row.string("commandId", "commandID", "command", "id", "bundleIdentifier", "path", "name") else { continue }
                    if let group = row.string("extensionId", "extensionID"), !id.contains("::-::") {
                        id = group + "::-::" + id
                    }
                    let app = category == "applications" ? (row.appReference ?? id) : nil
                    let raw = row["hotkey"] ?? row["hotKey"] ?? row["shortcut"] ?? row["keyShortcut"]
                    let chord = raw as? Object ?? row
                    let steps = chord["steps"] as? [Any] ?? chord["keyEquivalents"] as? [Any] ?? raw as? [Any]
                    let step = steps?.first as? Object ?? chord
                    let global = [row, chord, step].allSatisfy { item in
                        item["isGlobal"] as? Bool != false && item["global"] as? Bool != false &&
                        (item.string("scope") ?? "global").lowercased() == "global" &&
                        ["key", "keydown", "shortcut", "keyboard", "keyshortcut", "global"].contains((item.string("gesture", "type") ?? "key").lowercased())
                    } && (steps?.count ?? 1) == 1
                    let code = step["keyCode"] as? Int ?? step["keycode"] as? Int
                    let key = step.string("key", "character") ?? raw as? String
                    let mods = step["modifiers"] as? [String] ?? step.string("modifiers").map { [$0] } ?? []
                    let alias = row.trigger
                    guard alias != nil || (global && (key != nil || code != nil)) else { continue }
                    bindings.append(.init(id: id, application: app, alias: alias, key: global ? key : nil,
                                          code: global ? code : nil, modifiers: mods))
                }
            }
        }
    }

    private static func rows(_ value: Any?, key: String) -> [Object] {
        let container = value as? Object
        if let array = value as? [Any] ?? container?[key] as? [Any] ?? container?["items"] as? [Any] {
            return array.compactMap { $0 as? Object }
        }
        if let container, let entries = container["entries"] as? [Any] {
            return entries.compactMap { $0 as? Object }
        }
        if let container, container["name"] != nil || container["title"] != nil { return [container] }
        return []
    }
}

private extension Dictionary where Key == String, Value == Any {
    func string(_ keys: String...) -> String? {
        for key in keys {
            if let value = (self[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    var appReference: String? { string("path", "applicationPath", "bundleIdentifier", "bundleId", "bundleID") }

    var trigger: String? {
        guard let value = string("keyword", "alias"), value.count <= SnippetKeywordBuffer.maxAllowedLength,
              !value.contains(where: \.isWhitespace), value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value
    }
}

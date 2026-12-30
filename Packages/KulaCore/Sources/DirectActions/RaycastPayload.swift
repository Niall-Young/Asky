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

    public private(set) var snippetCount = 0
    public private(set) var linkCount = 0
    public private(set) var clipCount = 0
    public private(set) var bindingCount = 0

    private typealias Object = [String: Any]

    public init(json: Data, standalone: Bool = false) throws {
        guard let object = try? JSONSerialization.jsonObject(with: json),
              object is Object || object is [Any] else { throw RaycastArchive.Failure.invalidJSON }
        let envelope = object as? Object ?? [:]
        let root = envelope["data"] as? Object ?? envelope
        let single = object as? [Any] ?? root["data"] as? [Any] ?? [root]
        var snippetRows = Self.rows(root["snippets"], keys: ["snippets", "packSnippets"])
        snippetRows += Self.rows(root["builtin_package_snippets"], keys: ["snippets"])
        var linkRows: [Any] = []
        var apps = [String: String]()
        Self.indexApps(root["openWithPlatforms"], into: &apps)
        for key in ["quicklinks", "quickLinks", "builtin_package_quicklinks"] {
            linkRows += Self.rows(root[key], keys: ["quicklinks", "quickLinks", "packQuicklinks"])
            Self.indexApps((root[key] as? Object)?["openWithPlatforms"], into: &apps)
        }
        for case let row as Object in single {
            if row["text"] != nil { snippetRows.append(row) }
            if row.string("link", "url", "template") != nil { linkRows.append(row) }
        }
        snippetCount = snippetRows.count
        linkCount = linkRows.count
        for case let row as Object in snippetRows {
            guard let name = row.string("title", "name"), let content = row["text"] as? String,
                  !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            snippets.append(Snippet(name: name, content: content, keyword: row.trigger ?? ""))
        }
        let settings = root["settings"] as? Object ?? [:]
        let aliases = settings["aliases"] as? Object ?? [:]
        for case let row as Object in linkRows {
            guard let name = row.string("name", "title"), let url = row.string("link", "url", "template") else { continue }
            let template = url.replacingOccurrences(
                of: #"(?i)\{(?:query|argument(?:\s+[^{}]*)?)\}"#, with: "{query}", options: .regularExpression)
            var source = row
            if source.trigger == nil, let id = row.string("id") {
                source["alias"] = aliases[id] ?? aliases["c:r:quicklinks::-::" + id]
            }
            let link = Quicklink(name: name, template: template, keyword: source.trigger)
            guard link.targetKind != nil else { continue }
            let reference = Self.macApp(row["openWith"] ?? row["openWithPlatforms"])
                ?? row.string("openWithPlatformId", "openWithPlatformID")
            let app = reference.flatMap { apps[$0] ?? $0 } ?? row.string("id").flatMap { apps[$0] }
            links.append((link, app))
        }
        guard !standalone else { return }
        let history = Self.rows(root["clipboardHistory"], keys: ["clipboardEntries"])
        clipCount = history.count
        for case let row as Object in history {
            guard let text = Self.clipText(row) else { continue }
            clips.append(.init(text: text, pinned: row["pinned"] as? Bool == true, created: Self.date(row["createdAt"])))
        }
        scan(settings)
        scan(root, topLevel: true)
    }

    private static func rows(_ value: Any?, keys: [String] = []) -> [Any] {
        if let array = value as? [Any] { return array }
        guard let object = value as? Object else { return [] }
        let groups = keys.compactMap { object[$0] }
        if !groups.isEmpty { return groups.flatMap { rows($0) } }
        if let items = object["items"] ?? object["entries"] { return rows(items) }
        return object["name"] != nil || object["title"] != nil ? [object] : []
    }

    private static func date(_ value: Any?) -> Date? {
        if let text = value as? String,
           let date = (try? Date(text, strategy: .iso8601.time(includingFractionalSeconds: true)))
                ?? (try? Date(text, strategy: .iso8601)) { return date }
        guard let number = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init),
              number.isFinite else { return nil }
        let seconds = number >= 1e12 ? number / 1000 : number
        guard (0...253402300799).contains(seconds) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    private static func clipText(_ row: Object) -> String? {
        if let text = row["text"] as? String, !text.isEmpty { return text }
        for case let item as Object in [row] + rows(row["items"]) {
            for case let rep as Object in rows(item["representations"]) {
                let kind = rep.string("contentType", "type", "mimeType", "uti")?.lowercased() ?? ""
                guard ["text", "url", "text/plain", "text/uri-list", "public.url", "public.text",
                       "public.utf8-plain-text", "public.plain-text"].contains(kind) || kind.hasPrefix("text/plain;")
                else { continue }
                for key in ["content", "text", "value", "data"] {
                    if let text = rep[key] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return text
                    }
                }
            }
        }
        return nil
    }

    private static let macKeys = ["macOS", "macos", "mac", "darwin", "osx"]
    private static func macApp(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        if let rows = value as? [Any] {
            for row in rows {
                if let app = macApp(row) { return app }
            }
        }
        guard let row = value as? Object else { return nil }
        if let platform = row.string("platform", "os", "osName"),
           !macKeys.contains(platform.lowercased()) { return nil }
        for key in macKeys + ["application", "app", "openWith", "platforms", "value"] {
            if let child = row[key], let app = macApp(child) { return app }
        }
        return row.appReference ?? row.string("platformId", "id")
    }

    private static func indexApps(_ value: Any?, into apps: inout [String: String]) {
        if let array = value as? [Any] {
            for child in array { indexApps(child, into: &apps) }
        }
        guard let map = value as? Object else { return }
        if let id = map.string("id", "quicklinkId", "platformId"), let app = macApp(map), app != id {
            apps[id] = app
            return
        }
        for (id, child) in map where !["windows", "linux"].contains(id.lowercased()) {
            if macKeys.contains(id) || ["items", "entries", "openWithPlatforms"].contains(id) {
                indexApps(child, into: &apps)
            } else if let app = macApp(child) {
                apps[id] = app
            }
        }
    }

    private static let bindingKeys = ["commands", "applications", "aliases", "commandAliases", "hotkeys", "hotKeys", "KeyShortcut", "keyShortcuts"]
    private static let sectionKeys = ["internalExtensions", "nodeExtensions", "general", "builtin_package_rootSearch", "rootSearch"]

    // Only descend into named sections from the root. Inside settings, find command lists
    // even when an extension or the general preferences wrap them in another object.
    private mutating func scan(_ section: Object, group: String? = nil, topLevel: Bool = false) {
        for category in Self.bindingKeys {
            guard let value = section[category] else { continue }
            let records = Self.rows(value)
            if let map = value as? Object, records.isEmpty, map["items"] == nil, map["entries"] == nil {
                for id in map.keys.sorted() {
                    var record = map[id] as? Object ?? [:]
                    record["commandId"] = id
                    if let text = map[id] as? String {
                        record[category.lowercased().contains("alias") ? "alias" : "hotkey"] = text
                    }
                    readBinding(record, group: group, application: category == "applications")
                }
            } else {
                for case let record as Object in records {
                    readBinding(record, group: group, application: category == "applications")
                    scan(record, group: group)
                }
            }
        }
        for key in Self.sectionKeys {
            guard let value = section[key] else { continue }
            let extensions = key.hasSuffix("Extensions")
            if extensions, let map = value as? Object, map["id"] == nil, map["commands"] == nil {
                for id in map.keys.sorted() {
                    if let child = map[id] as? Object { scan(child, group: id) }
                }
                continue
            }
            for case let row as Object in value as? [Any] ?? [value] {
                let id = extensions ? row.string("extensionId", "extensionID", "id", "name") : group
                readBinding(row, group: group, application: false)
                scan(row, group: id)
            }
        }
        guard !topLevel else { return }
        for key in section.keys.sorted() where !Self.bindingKeys.contains(key) && !Self.sectionKeys.contains(key) {
            guard let value = section[key], value is Object || value is [Any] else { continue }
            for case let nested as Object in value as? [Any] ?? [value] {
                if nested.string("commandId", "commandID") != nil || nested.string("id")?.contains("::-::") == true {
                    readBinding(nested, group: group, application: false)
                }
                scan(nested, group: group)
            }
        }
    }

    private mutating func readBinding(_ row: Object, group: String?, application: Bool) {
        let raw = row["hotkey"] ?? row["hotKey"] ?? row["shortcut"] ?? row["keyShortcut"]
        guard raw != nil || row["alias"] != nil || row["keyword"] != nil || row["key"] != nil ||
              row["keyCode"] != nil || row["keycode"] != nil || row["steps"] != nil || row["keyEquivalents"] != nil else { return }
        bindingCount += 1
        guard var id = row.string("commandId", "commandID", "command", "id", "bundleIdentifier", "path", "name") else { return }
        if let prefix = row.string("extensionId", "extensionID") ?? group, !id.contains("::-::"), !application {
            id = prefix + "::-::" + id
        }
        let app = application ? (row.appReference ?? id) : nil
        let chord = raw as? Object ?? row
        let steps = chord["steps"] as? [Any] ?? chord["keyEquivalents"] as? [Any] ?? raw as? [Any]
        let step = steps?.first as? Object ?? chord
        let global = [row, chord, step].allSatisfy { item in
            item["isGlobal"] as? Bool != false && item["global"] as? Bool != false &&
            (item.string("scope") ?? "global").lowercased() == "global" &&
            ["key", "keydown", "shortcut", "keyboard", "keyshortcut", "global"].contains((item.string("gesture", "type") ?? "key").lowercased())
        } && (steps?.count ?? 1) == 1
        let code = step["keyCode"] as? Int ?? step["keycode"] as? Int
        let key = step.string("key", "character", "keyEquivalent") ?? raw as? String
        let mods = step["modifiers"] as? [String] ?? step.string("modifiers").map { [$0] } ?? []
        let alias = row.trigger
        guard alias != nil || (global && (key != nil || code != nil)) else { return }
        bindings.append(.init(id: id, application: app, alias: alias, key: global ? key : nil,
                              code: global ? code : nil, modifiers: mods))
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

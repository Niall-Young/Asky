import AppKit
import Carbon.HIToolbox
import Contracts
import DirectActions
import LocalStore
import ToolService

/// Both entry points read a bounded file once, off the main actor.
enum BackupImportFile: Sendable {
    case native(AskyConfigurationBackup)
    case locked(RaycastArchive)
    case assets(RaycastImport)

    static func read(_ url: URL, raycastOnly: Bool) throws -> Self {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize else { throw RaycastArchive.Failure.malformed }
        let encrypted = url.pathExtension.lowercased() == "rayconfig"
        let maximum = encrypted ? RaycastArchive.maximumSize : AskyConfigurationBackup.maxImportFileBytes
        guard size <= maximum else {
            if encrypted || raycastOnly { throw RaycastArchive.Failure.tooLarge }
            throw ConfigurationBackupError.fileTooLarge(maxMegabytes: maximum / (1024 * 1024))
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: size + 1) ?? Data()
        guard data.count == size else { throw RaycastArchive.Failure.malformed }
        if encrypted { return .locked(try RaycastArchive(data)) }
        if !raycastOnly {
            // Never reinterpret a damaged or newer Asky backup as a standalone export.
            let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let native = ["schemaVersion", "appSettings", "preferences", "sections"]
            if !native.contains(where: { root?[$0] != nil }),
               let payload = try? RaycastPayload(json: data, standalone: true),
               !payload.snippets.isEmpty || !payload.links.isEmpty {
                return .assets(try RaycastImport(payload))
            }
            return .native(try ConfigurationBackupCodec.decodeAndValidate(data))
        }
        return .assets(try RaycastImport(RaycastPayload(json: data, standalone: true)))
    }
}

/// Only supported assets survive into the preview. No password or decrypted archive is retained.
struct RaycastImport: Sendable {
    struct Command: Sendable {
        let target: ShortcutBindingID
        var alias: String?
        var shortcut: LauncherActionShortcut?
    }

    let snippets: [Snippet]
    let links: [Quicklink]
    let commands: [Command]
    let clips: [ClipboardItem]

    var counts: [BackupSection: Int] {
        [.snippets: snippets.count, .quicklinks: links.count, .commands: commands.count,
         .clipboard: clips.count].filter { $0.value > 0 }
    }

    init(_ payload: RaycastPayload) throws {
        for count in [payload.snippets.count, payload.links.count, payload.bindings.count] {
            try ConfigurationBackupCodec.validateCollectionCount(count, field: "Raycast")
        }
        snippets = payload.snippets.filter { (try? ConfigurationBackupCodec.validateSnippets([$0])) != nil }
        links = payload.links.compactMap { item in
            var link = item.link
            link.applicationPath = item.application.flatMap(Self.installedApp)
            guard (try? ConfigurationBackupCodec.validateQuicklinks([link])) != nil else { return nil }
            return link
        }
        var targets: [ShortcutBindingID: Command] = [:]
        var order: [ShortcutBindingID] = []
        for binding in payload.bindings {
            guard let target = Self.resolve(binding) else { continue }
            var command = targets[target] ?? Command(target: target)
            if command.alias == nil { command.alias = binding.alias }
            if command.shortcut == nil { command.shortcut = Self.shortcut(binding) }
            guard command.alias != nil || command.shortcut != nil else { continue }
            if targets[target] == nil { order.append(target) }
            targets[target] = command
        }
        commands = order.compactMap { targets[$0] }
        let now = Date()
        var seen = Set<String>()
        clips = payload.clips.compactMap { clip in
            guard var item = ClipboardMonitor.textItem(clip.text, sourceApp: nil, sourceBundleID: nil,
                    createdAt: clip.pinned ? now : min(clip.created ?? now, now)),
                  seen.insert(item.contentHash).inserted else { return nil }
            item.pinned = clip.pinned
            return item
        }
    }

    private static func installedApp(_ reference: String) -> String? {
        let url: URL
        if reference.hasPrefix("/") {
            guard reference.hasSuffix(".app"), !reference.hasPrefix("/Volumes/"),
                  (try? ConfigurationBackupCodec.validateSafePath(reference, field: "application")) != nil else { return nil }
            url = URL(fileURLWithPath: reference)
        } else {
            guard !reference.isEmpty, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: reference) else { return nil }
            url = app
        }
        guard url.pathExtension == "app", let bundle = Bundle(url: url), bundle.bundleIdentifier != nil,
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        return url.path
    }

    private static func resolve(_ binding: RaycastPayload.Binding) -> ShortcutBindingID? {
        if let app = binding.application { return installedApp(app).map(ShortcutBindingID.applicationHotKey) }
        if binding.id.hasPrefix("/") || (!binding.id.contains(":") && binding.id.contains(".")) {
            return installedApp(binding.id).map(ShortcutBindingID.applicationHotKey)
        }
        let parts = binding.id.components(separatedBy: "::-::")
        guard parts.count <= 2 else { return nil }
        let group = parts.count == 2 ? parts[0] : ""
        guard parts.count == 2 || !binding.id.contains(":") else { return nil }
        if group == "c:r:applications", let app = parts.last?.components(separatedBy: "::=::").last {
            return installedApp(app).map(ShortcutBindingID.applicationHotKey)
        }
        let name = (parts.last ?? "").lowercased().filter(\.isLetter)
        if group == "c:r:window-management" || group.isEmpty {
            let corners = ["topleft": "topleftquarter", "topright": "toprightquarter",
                           "bottomleft": "bottomleftquarter", "bottomright": "bottomrightquarter"]
            if let command = WindowTilingCommandID.allCases.first(where: {
                $0.rawValue.filter(\.isLetter) == (corners[name] ?? name)
            }) { return .windowCommand(command) }
        }
        let groups: [String: (String, ShortcutBindingID)] = [
            "clipboardhistory": ("clipboard-history", .global(.clipboard)),
            "searchclipboardhistory": ("clipboard-history", .global(.clipboard)),
            "snippets": ("snippets", .panel(.snippets)),
            "quicklinks": ("quicklinks", .panel(.quickLinks)),
            "searchsnippets": ("snippets", .panel(.snippets)),
            "searchquicklinks": ("quicklinks", .panel(.quickLinks)),
            "searchfiles": ("file-search", .panel(.files)),
            "filesearch": ("file-search", .panel(.files)),
            "calculator": ("calculator", .panel(.calculator)),
            "notes": ("notes", .panel(.notepad)),
            "opennotes": ("notes", .panel(.notepad)),
            "raycastnotes": ("notes", .panel(.notepad))
        ]
        guard let (expected, target) = groups[name], group.isEmpty || group == "c:r:" + expected else { return nil }
        return target
    }

    private static let keyNames: [Int: String] = {
        var names = [36:"Return", 48:"Tab", 49:"Space", 50:"\u{60}", 51:"Delete", 53:"Esc", 115:"Home", 116:"Page Up",
                     117:"⌦", 119:"End", 121:"Page Down", 123:"←", 124:"→", 125:"↓", 126:"↑"]
        for (code, key) in "ASDFHGZXCV§BQWERYT123465=97-80]OU[IP_LJ'K;\\,/NM.".enumerated() where key != "_" {
            names[code] = String(key)
        }
        for (index, code) in [122,120,99,118,96,97,98,100,101,109,103,111].enumerated() { names[code] = "F\(index + 1)" }
        return names
    }()

    private static func shortcut(_ binding: RaycastPayload.Binding) -> LauncherActionShortcut? {
        var key = binding.key ?? ""
        var modifiers = binding.modifiers
        while let first = key.first, "⌃⌥⇧⌘".contains(first) {
            modifiers.append(String(key.removeFirst()))
        }
        key = key.trimmingCharacters(in: .whitespaces)
        if key.contains("+"), key != "+" {
            let parts = key.components(separatedBy: "+")
            modifiers += parts.dropLast()
            key = parts.last ?? ""
        }
        var flags: UInt32 = 0
        for value in modifiers {
            if !value.isEmpty, value.allSatisfy({ "⌃⌥⇧⌘".contains($0) }) {
                for (symbol, mask) in [("⌃", controlKey), ("⌥", optionKey), ("⇧", shiftKey), ("⌘", cmdKey)] where value.contains(symbol) {
                    flags |= UInt32(mask)
                }
                continue
            }
            for token in value.lowercased().split(whereSeparator: { "+, ".contains($0) }) {
                switch token {
                case "ctrl", "control", "⌃": flags |= UInt32(controlKey)
                case "option", "alt", "⌥": flags |= UInt32(optionKey)
                case "shift", "⇧": flags |= UInt32(shiftKey)
                case "cmd", "command", "meta", "⌘": flags |= UInt32(cmdKey)
                case "hyper": flags |= UInt32(cmdKey | controlKey | shiftKey | optionKey)
                default: return nil
                }
            }
        }
        guard flags & UInt32(cmdKey | controlKey | optionKey) != 0,
              let code = binding.code ?? keyNames.first(where: { $0.value.caseInsensitiveCompare(key) == .orderedSame })?.key,
              let label = keyNames[code] else { return nil }
        let prefix = [(controlKey,"⌃"), (optionKey,"⌥"), (shiftKey,"⇧"), (cmdKey,"⌘")]
            .filter { flags & UInt32($0.0) != 0 }.map(\.1).joined()
        let shortcut = LauncherActionShortcut(code: UInt32(code), modifiers: flags, label: prefix + " " + label)
        return (try? ConfigurationBackupCodec.validateCommandShortcut(shortcut, "Raycast")) == nil ? nil : shortcut
    }
}

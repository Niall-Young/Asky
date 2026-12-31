import Foundation

/// IDs come from the command catalog, never from a display name or a configurable trigger.
public struct AskyCommandLink: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case command, quicklink, script, snippet, plugin, contact
        case windowCommand = "window-command"
        case windowRoom = "window-room"
        case systemAction = "system-action"
        case systemSetting = "system-setting"
        case quickAction = "quick-action"
        case shortcut, application
        case shortcutID = "shortcut-id"
        case aiExtension = "ai-extension"
        case quicklinkSelection = "quicklink-selection"
        case fileSearch = "file-search"
    }

    /// Keep parsing old links so the app and asky_open can stop them before consent.
    public static let retiredScriptCommandIDs: Set<String> = ["script-search", "script-create", "script-history"]

    public var isRetiredScript: Bool {
        kind == .script || (kind == .command && Self.retiredScriptCommandIDs.contains(id))
    }

    /// The display moves used to have a duplicate search command. Old links open the canonical window command.
    public static let retiredDisplayCommandIDs: [String: String] = [
        "windowPreviousDisplay": "previous-display",
        "windowNextDisplay": "next-display",
    ]

    public let kind: Kind
    public let id: String
    public let query: String?

    public init(_ kind: Kind, _ id: String, query: String? = nil) {
        if kind == .command, let canonical = Self.retiredDisplayCommandIDs[id] {
            self.kind = .windowCommand
            self.id = canonical
        } else {
            self.kind = kind
            self.id = id
        }
        self.query = query?.isEmpty == true ? nil : query
    }

    /// Never offer to copy a malformed, truncated or lossy link.
    public var url: URL? {
        var components = URLComponents()
        components.scheme = AskyURLRoute.scheme
        components.host = kind.rawValue
        components.path = "/" + id
        if let query {
            components.queryItems = [URLQueryItem(name: "q", value: query)]
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url, AskyURLRoute.parse(url) == .success(.command(self)) else { return nil }
        return url
    }

    public var requiresConsent: Bool {
        if query != nil { return true }
        switch kind {
        case .command: return id == "window-room-capture"
        default: return true
        }
    }
}

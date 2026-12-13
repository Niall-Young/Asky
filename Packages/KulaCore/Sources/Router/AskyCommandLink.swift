import Foundation

/// IDs come from the command catalog, never from a display name or a configurable trigger.
public struct AskyCommandLink: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case command, quicklink, snippet, plugin
        case windowCommand = "window-command"
        case windowRoom = "window-room"
        case systemAction = "system-action"
        case quickAction = "quick-action"
        case clipboardCommand = "clipboard-command"
        case shortcut
    }

    public let kind: Kind
    public let id: String
    public let query: String?

    public init(_ kind: Kind, _ id: String, query: String? = nil) {
        self.kind = kind
        self.id = id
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
        case .command: return ["windowPreviousDisplay", "windowNextDisplay", "window-room-capture"].contains(id)
        case .clipboardCommand: return false
        default: return true
        }
    }
}

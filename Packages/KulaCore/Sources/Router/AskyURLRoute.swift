import Foundation

/// Settings sidebar tabs addressable via `asky://settings/<tab>`.
public enum AskyURLSettingsTab: String, CaseIterable, Sendable, Equatable {
    case general
    case iCloudSync
    case extensions
    case search, commands, clipboard, terminal
    case apps, builtIn, systemActions, systemSettings, quicklinks, scriptCommands, shortcutAliases, snippets, calendar, contacts, windows, calculator, mcp, backup, usage
    case shortcuts
    case screenshot, notepad, colorPicker, chrome, aiCapabilities, settingsPages
    case model, quickActions, voiceInput
    case agent
    case dataAndMCP
    case permissions
    case about

    public init?(urlSegment raw: String) {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "general":
            self = .general
        case "icloudsync", "icloud-sync", "icloud":
            self = .iCloudSync
        case "search": self = .search
        case "commands": self = .commands
        case "clipboard": self = .clipboard
        case "terminal": self = .terminal
        case "plugins", "extensions":
            self = .extensions
        case "apps": self = .apps
        case "builtin": self = .builtIn
        case "systemactions": self = .systemActions
        case "systemsettings", "system-settings": self = .systemSettings
        case "quicklinks": self = .quicklinks
        case "scriptcommands", "script-commands": self = .general
        case "shortcutaliases": self = .shortcutAliases
        case "contacts": self = .contacts
        case "snippets": self = .snippets
        case "calendar": self = .calendar
        case "windows", "windowrooms", "window-rooms", "windows-rooms": self = .windows
        case "calculator": self = .calculator
        case "mcp": self = .mcp
        case "usage": self = .usage
        case "backup": self = .backup
        case "shortcuts":
            self = .shortcuts
        case "voiceinput", "voice-input": self = .voiceInput
        case "quickactions": self = .quickActions
        case "model":
            self = .model
        case "agent":
            self = .agent
        case "sources", "dataandmcp", "data-and-mcp":
            self = .dataAndMCP
        case "permissions":
            self = .permissions
        case "screenshot": self = .screenshot
        case "notepad": self = .notepad
        case "colorpicker": self = .colorPicker
        case "chrome": self = .chrome
        case "aicapabilities": self = .aiCapabilities
        case "settingspages": self = .settingsPages
        case "about":
            self = .about
        default:
            return nil
        }
    }
}

/// Validation failure produced when parsing an untrusted external `asky://` URL.
public enum AskyURLRouteError: Error, Sendable, Equatable {
    case unsupportedScheme
    case malformedURL
    case emptyRoute
    case unknownRoute(String)
    case unknownSettingsTab(String)
    case unexpectedPath(String)
    case invalidParameter(name: String)
    case queryTooLong(name: String, limit: Int)
    case forbiddenTerminalCommand
}

/// Strongly-typed, strictly validated external URL routes for the `asky://` URL scheme.
///
/// Security boundary:
/// - Command links are requests only. The app resolves enabled catalog entries and checks
///   consent before dispatch. There is no arbitrary shell, file, tool or AI submission route.
/// - `.chat` intentionally exposes only prefill parameters (`prompt`, `startNewConversation`)
///   and never an auto-send flag.
public enum AskyURLRoute: Sendable, Equatable {
    case search(query: String?)
    case clipboard(query: String?)
    case windows(query: String?)
    case chat(prompt: String?, startNewConversation: Bool)
    case settings(tab: AskyURLSettingsTab?)
    case colorPicker
    case command(AskyCommandLink)
    case note(id: String)

    public static func noteURL(id: String) -> URL? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        return URL(string: "\(scheme)://note/\(uuid.uuidString)")
    }

    public static let scheme = "asky"
    public static let maxURLLength = 8192
    public static let maxSearchQueryLength = 512
    public static let maxChatPromptLength = 4096

    /// Parses and validates an external URL string into a safe `AskyURLRoute` without silently re-encoding malformed escapes.
    public static func parse(
        _ rawString: String,
        terminalKeyword: String = LauncherInputState.defaultTerminalKeyword
    ) -> Result<AskyURLRoute, AskyURLRouteError> {
        guard !rawString.isEmpty, rawString.count <= Self.maxURLLength else {
            return .failure(.malformedURL)
        }
        guard let url = URL(string: rawString, encodingInvalidCharacters: false) else {
            return .failure(.malformedURL)
        }
        return parse(url, terminalKeyword: terminalKeyword)
    }

    /// Parses and validates an external URL into a safe `AskyURLRoute`.
    public static func parse(
        _ url: URL,
        terminalKeyword: String = LauncherInputState.defaultTerminalKeyword
    ) -> Result<AskyURLRoute, AskyURLRouteError> {
        guard let scheme = url.scheme?.lowercased(), scheme == Self.scheme else {
            return .failure(.unsupportedScheme)
        }
        let raw = url.absoluteString
        guard raw.count <= Self.maxURLLength else {
            return .failure(.malformedURL)
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .failure(.malformedURL)
        }
        guard components.user == nil, components.password == nil, components.port == nil else {
            return .failure(.malformedURL)
        }
        if !hasValidPercentEncoding(components.percentEncodedPath) {
            return .failure(.malformedURL)
        }
        if let encodedQuery = components.percentEncodedQuery, !hasValidPercentEncoding(encodedQuery) {
            return .failure(.malformedURL)
        }
        if components.path.contains("//") {
            return .failure(.malformedURL)
        }

        guard let rawHost = components.host, !rawHost.isEmpty else {
            let trimmedPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if trimmedPath.isEmpty && components.percentEncodedQuery == nil {
                return .failure(.emptyRoute)
            }
            return .failure(.malformedURL)
        }
        if containsDisallowedControlCharacters(rawHost, allowMultiline: false) {
            return .failure(.malformedURL)
        }

        let host = rawHost.lowercased()
        let pathSegments = components.path.split(separator: "/").map(String.init)
        let queryItems = components.queryItems ?? []

        if let kind = AskyCommandLink.Kind(rawValue: host) {
            guard components.fragment == nil,
                  !components.percentEncodedPath.lowercased().contains("%2f"),
                  pathSegments.count == (kind == .plugin ? 2 : 1),
                  pathSegments.allSatisfy({ segment in
                      segment != "." && segment != ".." && !segment.contains("\\")
                          && !containsDisallowedControlCharacters(segment, allowMultiline: false)
                          && !segment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  }) else { return .failure(.malformedURL) }
            let id = pathSegments.joined(separator: "/")
            switch kind {
            case .windowRoom, .quicklink, .quicklinkSelection, .script:
                guard UUID(uuidString: id) != nil else { return .failure(.malformedURL) }
            case .shortcut:
                guard !id.hasPrefix("-") else { return .failure(.malformedURL) }
            case .command:
                guard !["terminal", "shell", "quit", "exec"].contains(id.lowercased()) else {
                    return .failure(.unknownRoute(host))
                }
            case .systemAction, .windowCommand, .systemSetting, .quickAction, .snippet, .contact,
                 .plugin, .application, .aiExtension, .fileSearch, .shortcutID: break
            }
            guard queryItems.isEmpty || (
                ([.command, .quicklink, .quicklinkSelection, .script, .plugin, .aiExtension, .fileSearch].contains(kind)
                    || (kind == .systemAction && id == "set-volume"))
                    && queryItems.count == 1 && queryItems[0].name.lowercased() == "q"
            ) else { return .failure(.invalidParameter(name: "q")) }
            return validateTextParameter(named: "q", in: queryItems, maxLength: maxSearchQueryLength,
                                         allowMultiline: false).flatMap { query in
                if kind == .systemAction, !queryItems.isEmpty {
                    guard let query, let volume = Int(query), (0...100).contains(volume),
                          String(volume) == query else { return .failure(.invalidParameter(name: "q")) }
                }
                return .success(.command(AskyCommandLink(kind, id, query: query)))
            }
        }

        switch host {
        case "note":
            guard components.fragment == nil, components.query == nil, pathSegments.count == 1,
                  let uuid = UUID(uuidString: pathSegments[0]),
                  components.percentEncodedPath == "/" + pathSegments[0] else { return .failure(.malformedURL) }
            return .success(.note(id: uuid.uuidString))

        case "search":
            guard pathSegments.isEmpty else {
                return .failure(.unexpectedPath(components.path))
            }
            switch validateTextParameter(
                named: "q",
                in: queryItems,
                maxLength: Self.maxSearchQueryLength,
                allowMultiline: false
            ) {
            case .failure(let error):
                return .failure(error)
            case .success(let query):
                if let query, isTerminalPrefixed(query, terminalKeyword: terminalKeyword) {
                    return .failure(.forbiddenTerminalCommand)
                }
                return .success(.search(query: query))
            }

        case "clipboard":
            guard pathSegments.isEmpty else {
                return .failure(.unexpectedPath(components.path))
            }
            switch validateTextParameter(
                named: "q",
                in: queryItems,
                maxLength: Self.maxSearchQueryLength,
                allowMultiline: false
            ) {
            case .failure(let error):
                return .failure(error)
            case .success(let query):
                return .success(.clipboard(query: query))
            }

        case "windows":
            guard pathSegments.isEmpty else {
                return .failure(.unexpectedPath(components.path))
            }
            switch validateTextParameter(
                named: "q",
                in: queryItems,
                maxLength: Self.maxSearchQueryLength,
                allowMultiline: false
            ) {
            case .failure(let error):
                return .failure(error)
            case .success(let query):
                return .success(.windows(query: query))
            }

        case "chat":
            guard pathSegments.isEmpty else {
                return .failure(.unexpectedPath(components.path))
            }
            let prompt: String?
            switch validateTextParameter(
                named: "prompt",
                in: queryItems,
                maxLength: Self.maxChatPromptLength,
                allowMultiline: true
            ) {
            case .failure(let error):
                return .failure(error)
            case .success(let value):
                prompt = value
            }
            let startNew: Bool
            switch parseBooleanParameter(named: "new", in: queryItems) {
            case .failure(let error):
                return .failure(error)
            case .success(let value):
                startNew = value
            }
            return .success(.chat(prompt: prompt, startNewConversation: startNew))

        case "settings":
            if pathSegments.isEmpty {
                return .success(.settings(tab: nil))
            }
            guard pathSegments.count == 1 else {
                return .failure(.unexpectedPath(components.path))
            }
            let segment = pathSegments[0]
            guard let tab = AskyURLSettingsTab(urlSegment: segment) else {
                return .failure(.unknownSettingsTab(segment))
            }
            return .success(.settings(tab: tab))

        case "color-picker":
            guard pathSegments.isEmpty else {
                return .failure(.unexpectedPath(components.path))
            }
            return .success(.colorPicker)

        default:
            return .failure(.unknownRoute(host))
        }
    }

    private static func queryValue(named name: String, in items: [URLQueryItem]) -> String? {
        for item in items where item.name.caseInsensitiveCompare(name) == .orderedSame {
            return item.value ?? ""
        }
        return nil
    }

    private static func validateTextParameter(
        named name: String,
        in items: [URLQueryItem],
        maxLength: Int,
        allowMultiline: Bool
    ) -> Result<String?, AskyURLRouteError> {
        guard let value = queryValue(named: name, in: items) else {
            return .success(nil)
        }
        if containsDisallowedControlCharacters(value, allowMultiline: allowMultiline) {
            return .failure(.invalidParameter(name: name))
        }
        if value.count > maxLength {
            return .failure(.queryTooLong(name: name, limit: maxLength))
        }
        if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .success(nil)
        }
        return .success(value)
    }

    private static func parseBooleanParameter(
        named name: String,
        in items: [URLQueryItem]
    ) -> Result<Bool, AskyURLRouteError> {
        guard let raw = queryValue(named: name, in: items) else {
            return .success(false)
        }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "", "0", "false":
            return .success(false)
        case "1", "true":
            return .success(true)
        default:
            return .failure(.invalidParameter(name: name))
        }
    }

    private static func isTerminalPrefixed(_ query: String, terminalKeyword: String) -> Bool {
        if LauncherInputState.matchTerminal(query, keyword: LauncherInputState.defaultTerminalKeyword) != nil {
            return true
        }
        if LauncherInputState.isValidTerminalKeyword(terminalKeyword),
           LauncherInputState.matchTerminal(query, keyword: terminalKeyword) != nil {
            return true
        }
        return false
    }

    private static func containsDisallowedControlCharacters(_ text: String, allowMultiline: Bool) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v == 0x7F {
                return true
            }
            if v < 0x20 {
                if allowMultiline && (v == 0x0A || v == 0x0D || v == 0x09) {
                    continue
                }
                return true
            }
        }
        return false
    }

    private static func hasValidPercentEncoding(_ encoded: String) -> Bool {
        let bytes = Array(encoded.utf8)
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x25 { // '%'
                guard i + 2 < bytes.count,
                      isASCIIHexDigit(bytes[i + 1]),
                      isASCIIHexDigit(bytes[i + 2]) else {
                    return false
                }
                i += 3
            } else {
                i += 1
            }
        }
        return encoded.removingPercentEncoding != nil
    }

    private static func isASCIIHexDigit(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
    }
}

/// Bounded cold-start queue that buffers external URLs received before the app finishes launching.
public struct AskyPendingURLBuffer: Sendable {
    public static let defaultCapacity = 16

    public private(set) var isReady = false
    private var queued: [URL] = []
    public let capacity: Int

    public init(capacity: Int = Self.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    /// Returns URLs to dispatch immediately when ready; otherwise buffers them up to `capacity`.
    public mutating func receive(_ urls: [URL]) -> [URL] {
        guard !urls.isEmpty else { return [] }
        if isReady {
            return urls
        }
        let remaining = max(0, capacity - queued.count)
        if remaining > 0 {
            queued.append(contentsOf: urls.prefix(remaining))
        }
        return []
    }

    /// Marks the receiver ready and drains any URLs buffered during cold start in FIFO order.
    public mutating func markReadyAndDrain() -> [URL] {
        isReady = true
        let drained = queued
        queued.removeAll()
        return drained
    }
}

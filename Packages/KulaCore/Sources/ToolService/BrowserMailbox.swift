import Foundation

// The extension can answer only a live, unguessable request. No URL index or
// browsing history is retained. Safari's sandbox requires a shared container.
enum BrowserMailbox {
    static var safari: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "V8GVW783CK.app.asky.browser")
    }

    static var dia: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Asky/DiaTabs")
    }

    /// A shared lock lives only as long as a connected native host.
    static var hasDiaConnection: Bool {
        let fd = open(dia.path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return flock(fd, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }

    static func reply(_ message: [String: Any], in base: URL) throws {
        guard let token = message["token"] as? String, UUID(uuidString: token)?.uuidString == token,
              let items = message["items"] as? [[String: Any]] else { return }
        let folder = base.appending(path: token)
        guard FileManager.default.fileExists(atPath: folder.appending(path: "ready").path) else { return }
        let data = try JSONSerialization.data(withJSONObject: items)
        guard data.count <= 1_048_576 else { return }
        try data.write(to: folder.appending(path: "response"), options: .atomic)
    }
}

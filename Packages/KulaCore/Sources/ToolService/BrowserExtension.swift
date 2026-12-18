import AppKit
import Foundation

public enum BrowserExtension {
    @MainActor
    public static func configureDia() throws {
        guard let executable = Bundle.main.url(forAuxiliaryExecutable: "asky-dia"),
              let resources = Bundle.main.resourceURL else { throw CocoaError(.fileNoSuchFile) }
        let fm = FileManager.default
        let package = BrowserMailbox.dia.deletingLastPathComponent().appending(path: "DiaExtension")
        try fm.createDirectory(at: package, withIntermediateDirectories: true)
        for file in ["manifest.json", "background.js"] {
            let data = try Data(contentsOf: resources.appending(path: "DiaExtension/" + file))
            try data.write(to: package.appending(path: file), options: .atomic)
        }
        try registerDiaHost(executable: executable, diaRoot: SearchBrowser.dia.bookmarkRoot,
                            chromeRoot: SearchBrowser.chrome.bookmarkRoot)
        NSWorkspace.shared.activateFileViewerSelecting([package])
    }

    static func registerDiaHost(executable: URL, diaRoot: URL, chromeRoot: URL) throws {
        let fm = FileManager.default
        let hosts = diaRoot.appending(path: "NativeMessagingHosts")
        try fm.createDirectory(at: hosts, withIntermediateDirectories: true)
        let name = "app.asky.browser_search"
        let manifest: [String: Any] = [
            "name": name, "description": "Asky Browser Search", "type": "stdio",
            "path": executable.path, "allowed_origins": ["chrome-extension://cneechjkheckmikpgbdafmopopkcfeim/"]
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest)
        try data.write(to: hosts.appending(path: name + ".json"), options: .atomic)

        // Dia can look up native hosts in Chrome's shared registry. Never create a Chrome profile.
        let shared = chromeRoot.appending(path: "NativeMessagingHosts")
        var directory: ObjCBool = false
        if fm.fileExists(atPath: shared.path, isDirectory: &directory), directory.boolValue,
           fm.isWritableFile(atPath: shared.path) {
            try data.write(to: shared.appending(path: name + ".json"), options: .atomic)
        }
    }

    struct Item: Codable {
        let windowID: Int
        let tabID: Int
        let title: String
        let url: String
    }

    static func requestDia(target: BrowserTabTarget? = nil, url: String? = nil) async throws -> [LauncherChromeBridge.Tab] {
        guard SearchBrowser.dia.isRunning, BrowserMailbox.hasDiaConnection else { return [] }
        let base = BrowserMailbox.dia
        let token = UUID().uuidString
        let fm = FileManager.default
        let staging = base.appending(path: "." + token)
        let folder = base.appending(path: token)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer {
            try? fm.removeItem(at: staging)
            try? fm.removeItem(at: folder)
        }
        let timeout = Date().addingTimeInterval(1.5)
        var request: [String: Any] = ["action": "list", "token": token, "deadline": timeout.timeIntervalSince1970 * 1000]
        if let target {
            guard let w = Int(target.windowID), let t = Int(target.tabID), let url else { return [] }
            request["action"] = "focus"
            request["tabID"] = t
            request["windowID"] = w
            request["url"] = url
        }
        try JSONSerialization.data(withJSONObject: request).write(to: staging.appending(path: "ready"))
        try Task.checkCancellation()
        try fm.moveItem(at: staging, to: folder)
        while Date() < timeout {
            try Task.checkCancellation()
            if let data = try? Data(contentsOf: folder.appending(path: "response")) {
                return try JSONDecoder().decode([Item].self, from: data).compactMap { item in
                    guard item.url.hasPrefix("http://") || item.url.hasPrefix("https://") else { return nil }
                    return LauncherChromeBridge.Tab(windowID: String(item.windowID), tabID: String(item.tabID),
                                                    title: item.title, url: item.url, browser: .dia)
                }
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        return []
    }
}

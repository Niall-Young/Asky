import AppKit
import LocalStore

/// Opening a web result requires no permission to read the browser's local data.
public struct WebSearchBrowser: Sendable, Equatable {
    public let bundleID: String
    public let name: String
    public let url: URL

    // Launch Services also returns URL routers, testing bundles and stale registrations.
    static func candidate(url: URL, bundleID: String, name: String, info: [String: Any]) -> Self? {
        guard !bundleID.isEmpty, bundleID != Bundle.main.bundleIdentifier,
              bundleID != "com.google.chrome.for.testing", !name.isEmpty,
              info["LSBackgroundOnly"] as? Bool != true, info["LSUIElement"] as? Bool != true,
              !url.pathComponents.contains(".Trash") else { return nil }
        let types = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
        let schemes = Set(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.map { $0.lowercased() })
        let documents = info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        let html = documents.contains {
            ($0["LSItemContentTypes"] as? [String])?.contains("public.html") == true ||
            ($0["CFBundleTypeExtensions"] as? [String])?.contains("html") == true
        }
        guard SearchBrowser.allCases.contains(where: { $0.bundleID == bundleID }) ||
              (schemes.isSuperset(of: ["http", "https"]) && (html || schemes.contains("file"))) else { return nil }
        return Self(bundleID: bundleID, name: name, url: url)
    }

    static func discover(at urls: [URL], inspect: (URL) -> Self?) -> [Self] {
        var seen = Set<String>()
        return urls.compactMap(inspect).filter { seen.insert($0.bundleID).inserted }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.bundleID < $1.bundleID : order == .orderedAscending
        }
    }

    @concurrent public static func installed() async -> [Self] {
        let urls = NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!)
        return discover(at: urls) { url in
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
                  let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path)
            else { return nil }
            let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? url.deletingPathExtension().lastPathComponent
            return candidate(url: url, bundleID: id, name: name, info: bundle.infoDictionary ?? [:])
        }
    }

    public static func resolve(_ bundleID: String, in browsers: [Self]) -> URL? {
        browsers.first { $0.bundleID == bundleID }?.url
    }

    // An installed application is a per-Mac preference, separate from synced command settings.
    private static let key = "browser.webSearchBundleID"

    public static func selection(in store: LocalStore) -> String {
        store.setting(key) ?? ""
    }

    public static func save(_ bundleID: String, in store: LocalStore) {
        store.setSetting(key, bundleID.isEmpty ? nil : bundleID)
    }
}

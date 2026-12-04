import Foundation
import Contracts

public struct LinksProvider: SearchProvider {
    public let source = SearchSource.link
    /// Sites the user already knows (bookmarks, open tabs). Bare words only complete against these.
    private let knownSites: @Sendable () -> [URL]

    public init(knownSites: @escaping @Sendable () -> [URL] = { [] }) {
        self.knownSites = knownSites
    }

    public func search(_ query: String, limit: Int) async -> [SearchResult] {
        guard limit > 0, !Task.isCancelled else { return [] }
        let resolved: URL?
        if let parsed = LauncherWebURL.parse(query) {
            resolved = parsed
        } else if let word = Self.completionWord(for: query) {
            resolved = Self.complete(word: word, from: knownSites())
        } else {
            resolved = nil
        }
        guard let url = resolved else { return [] }
        return [SearchResult(source: .link, target: TargetRef(kind: "url", identifier: url.absoluteString),
                             title: CoreLocalization.text("打开链接"), subtitle: url.absoluteString,
                             actions: [.openURL(url), .copy(url.absoluteString)], score: 1)]
    }

    private static func completionWord(for query: String) -> String? {
        let word = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard word.count >= 2, word.count <= 63,
              word.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" }),
              word.contains(where: \.isLetter) else { return nil }
        return word
    }

    /// A single ASCII word such as `happy` completes to the root of a known site whose
    /// host starts with it (`https://www.happyoyster.com`). Unknown words produce no link.
    static func complete(_ query: String, from sites: [URL]) -> URL? {
        guard let word = completionWord(for: query) else { return nil }
        return complete(word: word, from: sites)
    }

    private static func complete(word: String, from sites: [URL]) -> URL? {
        var best: (host: String, root: URL)?
        for site in sites {
            guard let host = site.host()?.lowercased(), let scheme = site.scheme else { continue }
            let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            guard bare.hasPrefix(word), best.map({ bare.count < $0.host.count }) ?? true,
                  let root = URL(string: "\(scheme)://\(host)") else { continue }
            best = (bare, root)
        }
        return best?.root
    }
}

import Foundation
import Contracts

/// A published GitHub Release for a plugin repository.
/// Releases may attach a macOS ZIP asset (with optional `.sha256` sidecar) or distribute solely by Git tag.
public struct PluginRelease: Sendable, Equatable, Hashable {
    public let tag: String
    public let version: String
    public let name: String
    public let pageURL: URL
    public let archiveURL: URL?
    public let checksumURL: URL?

    public init(tag: String, version: String, name: String, pageURL: URL, archiveURL: URL?, checksumURL: URL?) {
        self.tag = tag
        self.version = version
        self.name = name
        self.pageURL = pageURL
        self.archiveURL = archiveURL
        self.checksumURL = checksumURL
    }

    public static func validPageURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == "github.com" &&
            url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    /// True only when this release is strictly newer than what is currently installed.
    public func isUpdate(for plugin: InstalledPlugin) -> Bool {
        guard !plugin.isLocal else { return false }
        if plugin.releaseTag == tag { return false }
        return AppUpdate.isNewer(version, than: plugin.installedVersion)
    }
}

public enum PluginUpdateOutcome: Sendable, Equatable {
    case updated(InstalledPlugin)
    case upToDate
}

public struct PluginUpdateCheckReport: Sendable, Equatable {
    public let available: [String: PluginRelease]
    public let failures: [String: String]
    public let checkedCount: Int

    public init(available: [String: PluginRelease], failures: [String: String], checkedCount: Int) {
        self.available = available
        self.failures = failures
        self.checkedCount = checkedCount
    }
}

/// Looks up the latest GitHub Release for any public plugin repository.
/// Shares an API rate-limit cooldown across plugins and falls back to the public GitHub Releases page.
actor PluginReleaseLookup {
    static let shared = PluginReleaseLookup()
    private var apiRetryAt = Date.distantPast
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static func repositorySlug(from repository: String) throws -> String {
        let normalized = try PluginManager.repositoryURL(repository)
        guard let components = URLComponents(string: normalized) else {
            throw ToolError(.invalidArguments, CoreLocalization.text("GitHub 仓库链接无效"))
        }
        let pieces = components.path.split(separator: "/").map(String.init)
        guard pieces.count == 2 else {
            throw ToolError(.invalidArguments, CoreLocalization.text("GitHub 仓库链接无效"))
        }
        return "\(pieces[0])/\(pieces[1])"
    }

    static func apiLatestReleaseURL(for slug: String) -> URL {
        URL(string: "https://api.github.com/repos/\(slug)/releases/latest")!
    }

    static func webLatestReleaseURL(for slug: String) -> URL {
        URL(string: "https://github.com/\(slug)/releases/latest")!
    }

    private struct ReleasePayload: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
        }
        let tag_name: String
        let name: String?
        let html_url: URL
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]
    }

    static func preferredZipAsset<T>(from assets: [T], name: (T) -> String) -> T? {
        let zips = assets.filter { name($0).lowercased().hasSuffix(".zip") }
        guard !zips.isEmpty else { return nil }
        #if arch(arm64)
        let currentArchTokens = ["arm64", "aarch64", "universal"]
        let otherArchTokens = ["x86_64", "amd64", "x64", "intel"]
        #else
        let currentArchTokens = ["x86_64", "amd64", "x64", "universal"]
        let otherArchTokens = ["arm64", "aarch64"]
        #endif
        let macTokens = ["macos", "darwin", "osx"]
        let nonMacTokens = ["linux", "windows", "win32", "win64"]
        let hasAny: (String, [String]) -> Bool = { lowered, tokens in
            tokens.contains { lowered.contains($0) }
        }
        return zips.first {
            let lowered = name($0).lowercased()
            return hasAny(lowered, macTokens) && hasAny(lowered, currentArchTokens)
        } ?? zips.first {
            let lowered = name($0).lowercased()
            return hasAny(lowered, macTokens) && !hasAny(lowered, otherArchTokens)
        } ?? zips.first {
            let lowered = name($0).lowercased()
            return !hasAny(lowered, nonMacTokens) && !hasAny(lowered, otherArchTokens)
        } ?? zips.first
    }

    static func parseRelease(_ data: Data) throws -> PluginRelease {
        let payload = try JSONDecoder().decode(ReleasePayload.self, from: data)
        guard !payload.tag_name.isEmpty, payload.draft != true, payload.prerelease != true,
              PluginRelease.validPageURL(payload.html_url) else { throw PluginManifest.invalidUI }
        let httpsAssets = payload.assets.filter { $0.browser_download_url.scheme?.lowercased() == "https" }
        let archive = preferredZipAsset(from: httpsAssets, name: \.name)
        let checksum = archive.flatMap { selected in
            httpsAssets.first { $0.name == selected.name + ".sha256" }
        }
        let version = AppUpdate.normalizedVersion(payload.tag_name)
        return PluginRelease(
            tag: payload.tag_name,
            version: version,
            name: payload.name ?? payload.tag_name,
            pageURL: payload.html_url,
            archiveURL: archive?.browser_download_url,
            checksumURL: checksum?.browser_download_url
        )
    }

    /// Extracts the release tag from a redirected GitHub release URL; returns `nil` when GitHub
    /// redirects `/releases/latest` to `/releases` because no release exists yet.
    static func releaseTag(from pageURL: URL, slug: String) -> String? {
        guard PluginRelease.validPageURL(pageURL) else { return nil }
        let prefix = "/\(slug)/releases/tag/"
        guard pageURL.path.lowercased().hasPrefix(prefix.lowercased()) else { return nil }
        let tag = String(pageURL.path.dropFirst(prefix.count))
        guard !tag.isEmpty, !tag.contains("/") else { return nil }
        return tag
    }

    /// Only accepts download links belonging to this repository and release tag, excluding source archives.
    static func parseWebRelease(slug: String, pageURL: URL, assetsHTML: Data) -> PluginRelease? {
        guard let tag = releaseTag(from: pageURL, slug: slug) else { return nil }
        let prefix = "/\(slug)/releases/download/\(tag)/".lowercased()
        let html = String(decoding: assetsHTML, as: UTF8.self)
        guard let expression = try? NSRegularExpression(pattern: #"href=["']([^"']+)["']"#) else { return nil }
        let baseURL = webLatestReleaseURL(for: slug)
        let links = expression.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap { match -> URL? in
            guard let range = Range(match.range(at: 1), in: html),
                  let url = URL(string: String(html[range]), relativeTo: baseURL)?.absoluteURL,
                  PluginRelease.validPageURL(url),
                  url.query == nil, url.fragment == nil,
                  url.path.lowercased().hasPrefix(prefix) else { return nil }
            return url
        }
        let archive = preferredZipAsset(from: links, name: \.lastPathComponent)
        let checksum = archive.flatMap { selected in
            links.first { $0.lastPathComponent == selected.lastPathComponent + ".sha256" }
        }
        let version = AppUpdate.normalizedVersion(tag)
        return PluginRelease(
            tag: tag,
            version: version,
            name: tag,
            pageURL: pageURL,
            archiveURL: archive,
            checksumURL: checksum
        )
    }

    func latest(for repository: String, fetch: Fetch = { try await PluginPackage.fetch($0, limit: 4 * 1024 * 1024) }) async throws -> PluginRelease? {
        let slug = try Self.repositorySlug(from: repository)
        do {
            if Date() >= apiRetryAt {
                let (data, response) = try await fetch(AppUpdate.request(Self.apiLatestReleaseURL(for: slug), timeoutInterval: 20))
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 403 || status == 429 {
                    let http = response as? HTTPURLResponse
                    let reset = http?.value(forHTTPHeaderField: "x-ratelimit-reset").flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
                    let retry = http?.value(forHTTPHeaderField: "retry-after").flatMap(Double.init) ?? 60
                    apiRetryAt = max(reset ?? .distantPast, Date().addingTimeInterval(max(60, retry)))
                } else if status == 404 {
                    return nil
                } else {
                    guard (200..<300).contains(status) else {
                        throw ToolError(.adapterFailure, CoreLocalization.format("无法连接 GitHub：%@", "HTTP \(status)"))
                    }
                    return try Self.parseRelease(data)
                }
            }
            let (_, pageResponse) = try await fetch(AppUpdate.request(Self.webLatestReleaseURL(for: slug), timeoutInterval: 20))
            let status = (pageResponse as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 { return nil }
            guard (200..<300).contains(status) else {
                throw ToolError(.adapterFailure, CoreLocalization.format("无法连接 GitHub：%@", "HTTP \(status)"))
            }
            guard let pageURL = pageResponse.url, Self.releaseTag(from: pageURL, slug: slug) != nil else {
                return nil
            }
            guard var components = URLComponents(url: pageURL, resolvingAgainstBaseURL: false),
                  let tag = Self.releaseTag(from: pageURL, slug: slug) else { return nil }
            components.path = "/\(slug)/releases/expanded_assets/\(tag)"
            components.query = nil
            components.fragment = nil
            guard let assetsURL = components.url else { return nil }
            let (assets, assetsResponse) = try await fetch(AppUpdate.request(assetsURL, timeoutInterval: 20))
            let assetsStatus = (assetsResponse as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(assetsStatus) else {
                throw ToolError(.adapterFailure, CoreLocalization.format("无法连接 GitHub：%@", "HTTP \(assetsStatus)"))
            }
            return Self.parseWebRelease(slug: slug, pageURL: pageURL, assetsHTML: assets)
        } catch let error as ToolError {
            throw error
        } catch where AppUpdate.isCancellation(error) {
            throw CancellationError()
        } catch {
            throw ToolError(.adapterFailure, CoreLocalization.format("无法连接 GitHub：%@", error.localizedDescription))
        }
    }
}

import Contracts
import Foundation
import Testing
@testable import ToolService

@Suite struct AppUpdateTests {
    private static let page = URL(string: "https://github.com/Niall-Young/Asky/releases/tag/v0.0.9")!
    private static let assets = Data("""
    <a href="/Niall-Young/Asky/archive/refs/tags/v0.0.9.zip">Source</a>
    <a href="https://example.com/Niall-Young/Asky/releases/download/v0.0.9/Fake.zip">Other host</a>
    <a href="/Niall-Young/Asky/releases/download/v0.0.8/Old.zip">Old</a>
    <a href="/Niall-Young/Asky/releases/download/v0.0.9/Asky-0.0.9-macos-arm64.zip">ZIP</a>
    <a href="/Niall-Young/Asky/releases/download/v0.0.9/Asky-0.0.9-macos-arm64.zip.sha256">SHA</a>
    """.utf8)

    @Test func webFallbackExcludesSourceArchivesAndUnrelatedDownloads() throws {
        let release = try AppUpdate.parseWebRelease(pageURL: Self.page, assetsHTML: Self.assets)
        #expect(release.version == "0.0.9")
        #expect(release.archiveURL.lastPathComponent == "Asky-0.0.9-macos-arm64.zip")
        #expect(release.checksumURL?.lastPathComponent == "Asky-0.0.9-macos-arm64.zip.sha256")
        #expect(throws: AppUpdateError.missingArchive) {
            try AppUpdate.parseWebRelease(pageURL: Self.page, assetsHTML: Data(#"<a href="/Niall-Young/Asky/archive/refs/tags/v0.0.9.zip">Source</a>"#.utf8))
        }
        #expect(throws: AppUpdateError.noRelease) {
            try AppUpdate.parseWebRelease(pageURL: AppUpdate.latestPageURL, assetsHTML: Self.assets)
        }
    }

    private actor Server {
        var apiCalls = 0
        let status: Int
        init(status: Int) { self.status = status }
        func fetch(_ request: URLRequest) throws -> (Data, URLResponse) {
            let url = try #require(request.url)
            if url == AppUpdate.latestReleaseURL {
                apiCalls += 1
                return (Data(), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                    headerFields: ["x-ratelimit-reset": String(Date().addingTimeInterval(3600).timeIntervalSince1970)])!)
            }
            #expect(request.value(forHTTPHeaderField: "Accept") == nil)
            if url == AppUpdate.latestPageURL {
                return (Data(), HTTPURLResponse(url: AppUpdateTests.page, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            #expect(url.absoluteString == "https://github.com/Niall-Young/Asky/releases/expanded_assets/v0.0.9")
            return (AppUpdateTests.assets, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    @Test(arguments: [403, 429]) func limitedAPIFallsBackAndHonorsCooldown(status: Int) async throws {
        let server = Server(status: status)
        let lookup = AppReleaseLookup()
        for _ in 0..<2 {
            let release = try await lookup.latest(fetch: { try await server.fetch($0) })
            #expect(release.version == "0.0.9")
            #expect(release.checksumURL != nil)
        }
        #expect(await server.apiCalls == 1)
    }

    @Test func missingReleaseRemainsAnError() async {
        let server = Server(status: 404)
        await #expect(throws: AppUpdateError.noRelease) {
            try await AppReleaseLookup().latest(fetch: { try await server.fetch($0) })
        }
    }

    @Test func parsesReleaseAndPrefersMacArchiveWithChecksum() throws {
        let json = """
        {"tag_name":"v0.0.3","name":"Asky 0.0.3","html_url":"https://github.com/Niall-Young/Asky/releases/tag/v0.0.3",
         "assets":[
          {"name":"Source.zip","browser_download_url":"https://example.com/Source.zip"},
          {"name":"Asky-0.0.3-macos-arm64.zip","browser_download_url":"https://example.com/Asky-0.0.3-macos-arm64.zip"},
          {"name":"Asky-0.0.3-macos-arm64.zip.sha256","browser_download_url":"https://example.com/Asky-0.0.3-macos-arm64.zip.sha256"}]}
        """
        let release = try AppUpdate.parseRelease(Data(json.utf8))
        #expect(release.version == "0.0.3")
        #expect(release.name == "Asky 0.0.3")
        #expect(release.archiveURL.lastPathComponent == "Asky-0.0.3-macos-arm64.zip")
        #expect(release.checksumURL?.lastPathComponent == "Asky-0.0.3-macos-arm64.zip.sha256")
    }

    @Test func releaseWithoutArchiveIsRejected() {
        let json = #"{"tag_name":"v1","html_url":"https://example.com","assets":[]}"#
        #expect(throws: AppUpdateError.missingArchive) { try AppUpdate.parseRelease(Data(json.utf8)) }
    }

    @Test func onlyHigherVersionsAreUpdates() {
        #expect(AppUpdate.isNewer("v0.0.3", than: "0.0.2"))
        #expect(AppUpdate.isNewer("0.0.10", than: "0.0.9"))
        #expect(AppUpdate.isNewer("1.0", than: "0.9.9"))
        #expect(!AppUpdate.isNewer("v0.0.2", than: "0.0.2"))
        #expect(!AppUpdate.isNewer("1.0", than: "1.0.0"))
        #expect(!AppUpdate.isNewer("0.0.2", than: "0.1.0"))
    }

    @Test func checksumParsingAndHashing() throws {
        let line = "623573c5f1258067bf39043c4ed68a00836f7a5a72b053947bb6710b723fe0d3  Asky-0.0.2-macos-arm64.zip\n"
        #expect(AppUpdate.parseChecksum(line) == "623573c5f1258067bf39043c4ed68a00836f7a5a72b053947bb6710b723fe0d3")
        #expect(AppUpdate.parseChecksum("Not Found") == nil)
        let file = FileManager.default.temporaryDirectory.appending(path: "asky-update-\(UUID()).txt")
        try Data("abc".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try AppUpdate.sha256(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func sessionConfigurationUsesBoundedTimeoutsAndNoConnectivityWait() {
        let lookup = AppUpdate.sessionConfiguration(requestTimeout: 20, resourceTimeout: 30)
        #expect(lookup.timeoutIntervalForRequest == 20)
        #expect(lookup.timeoutIntervalForResource == 30)
        #expect(!lookup.waitsForConnectivity)

        let download = AppUpdate.sessionConfiguration(requestTimeout: 30, resourceTimeout: 600)
        #expect(download.timeoutIntervalForRequest == 30)
        #expect(download.timeoutIntervalForResource == 600)
        #expect(!download.waitsForConnectivity)
    }

    @Test func downloadProgressFormatsPercentagesAndUnknownTotals() {
        let base = CoreLocalization.text("正在下载…")
        #expect(AppUpdate.downloadProgressText(written: 0, expected: -1) == base)
        #expect(AppUpdate.downloadProgressText(written: 42, expected: 100) == "\(base) 42%")
        #expect(AppUpdate.downloadProgressText(written: 150, expected: 100) == "\(base) 100%")
        let unknownTotal = AppUpdate.downloadProgressText(written: 1_500_000, expected: -1)
        #expect(unknownTotal.hasPrefix("\(base) "))
        #expect(unknownTotal.count > "\(base) ".count)
    }

    @Test func cancellationDetectionPreservesCancellationError() async {
        #expect(AppUpdate.isCancellation(CancellationError()))
        #expect(AppUpdate.isCancellation(URLError(.cancelled)))
        #expect(!AppUpdate.isCancellation(URLError(.timedOut)))

        await #expect(throws: CancellationError.self) {
            try await AppReleaseLookup().latest(fetch: { _ in throw CancellationError() })
        }
    }

    @Test func parsesReleaseNotesBodyAndPublishedDate() throws {
        let json = """
        {"tag_name":"v0.4.3","name":"Asky 0.4.3","html_url":"https://github.com/Niall-Young/Asky/releases/tag/v0.4.3",
         "body":"## 新功能\\n\\n- **记事本** 支持 Markdown 预览",
         "published_at":"2026-12-22T15:07:49Z",
         "assets":[
          {"name":"Asky-0.4.3-macos-arm64.zip","browser_download_url":"https://example.com/Asky-0.4.3-macos-arm64.zip"}]}
        """
        let release = try AppUpdate.parseRelease(Data(json.utf8))
        let notes = try #require(release.releaseNotes)
        #expect(notes.version == "0.4.3")
        #expect(notes.title == "Asky 0.4.3")
        #expect(notes.body.contains("记事本"))
        #expect(notes.publishedAt != nil)

        let notesOnlyJSON = """
        {"tag_name":"v0.4.3","name":"","html_url":"https://github.com/Niall-Young/Asky/releases/tag/v0.4.3",
         "body":"  Hello release  ","published_at":"2026-12-22T15:07:49Z"}
        """
        let parsed = try AppUpdate.parseReleaseNotes(Data(notesOnlyJSON.utf8))
        #expect(parsed.title == "Asky 0.4.3")
        #expect(parsed.body == "Hello release")
    }

    @Test func parsesWebReleaseNotesHTMLFallback() throws {
        let pageURL = URL(string: "https://github.com/Niall-Young/Asky/releases/tag/v0.4.3")!
        let html = """
        <html><body>
        <h1 class="d-inline mr-3">Asky 0.4.3</h1>
        <relative-time datetime="2026-12-22T15:07:49Z">Dec 22, 2026</relative-time>
        <div class="markdown-body my-3">
          <h2>新功能</h2>
          <ul>
            <li><strong>记事本</strong> 按 <code>⌥N</code> 打开 &amp; 编辑</li>
          </ul>
          <p><a href="https://github.com/Niall-Young/Asky/compare/v0.4.2...v0.4.3">查看完整变更</a></p>
        </div>
        </body></html>
        """
        let notes = try AppUpdate.parseWebReleaseNotes(pageURL: pageURL, html: Data(html.utf8))
        #expect(notes.version == "0.4.3")
        #expect(notes.title == "Asky 0.4.3")
        #expect(notes.publishedAt != nil)
        #expect(notes.body.contains("## 新功能"))
        #expect(notes.body.contains("- **记事本** 按 `⌥N` 打开 & 编辑"))
        #expect(notes.body.contains("[查看完整变更](https://github.com/Niall-Young/Asky/compare/v0.4.2...v0.4.3)"))
    }

    @Test func releaseNotesLookupFallsBackFromMissingTagAndRateLimit() async throws {
        let lookup = AppReleaseLookup()
        let latestJSON = Data("""
        {"tag_name":"v0.4.3","name":"Asky 0.4.3","html_url":"https://github.com/Niall-Young/Asky/releases/tag/v0.4.3",
         "body":"Latest notes","published_at":"2026-12-22T15:07:49Z"}
        """.utf8)
        let notes = try await lookup.releaseNotes(forVersion: "0.1.0", fallbackToLatest: true) { request in
            let url = try #require(request.url)
            if url == AppUpdate.releaseAPIURL(forVersion: "0.1.0") {
                return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            }
            #expect(url == AppUpdate.latestReleaseURL)
            return (latestJSON, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        #expect(notes.version == "0.4.3")
        #expect(notes.body == "Latest notes")

        await #expect(throws: AppUpdateError.noRelease) {
            try await AppReleaseLookup().releaseNotes(forVersion: "0.1.0", fallbackToLatest: false) { request in
                let url = try #require(request.url)
                return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            }
        }

        let webHTML = Data("""
        <h1 class="d-inline">Asky 0.4.3</h1>
        <div class="markdown-body"><p>Fallback body</p></div>
        """.utf8)
        let webNotes = try await AppReleaseLookup().releaseNotes(forVersion: "0.4.3", fallbackToLatest: false) { request in
            let url = try #require(request.url)
            if url.host == "api.github.com" {
                return (Data(), HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!)
            }
            return (webHTML, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        #expect(webNotes.version == "0.4.3")
        #expect(webNotes.body == "Fallback body")
    }

    @Test func cachesAndLoadsReleaseNotesOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "asky-release-notes-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sample = AppReleaseNotes(
            version: "0.4.3",
            title: "Asky 0.4.3",
            body: "## 新功能\n\n- 更新日志",
            publishedAt: Date(timeIntervalSince1970: 1_797_952_069),
            pageURL: URL(string: "https://github.com/Niall-Young/Asky/releases/tag/v0.4.3")!
        )
        #expect(AppUpdate.loadCachedReleaseNotes(forVersion: "0.4.3", baseDirectory: dir) == nil)
        AppUpdate.saveCachedReleaseNotes(sample, baseDirectory: dir)
        let loaded = AppUpdate.loadCachedReleaseNotes(forVersion: "v0.4.3", baseDirectory: dir)
        #expect(loaded == sample)
    }
}

import Foundation
import Testing
import Contracts
import LocalStore
@testable import ToolService

private func writeNativePlugin(at directory: URL, id: String = "rel_echo", version: String, responseText: String) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let manifest = """
    {"id":"\(id)","name":"Release Echo","version":"\(version)","apiVersion":2,"entry":"bin/run.sh",
    "configuration":[{"key":"mode","label":"Mode","type":"text","defaultValue":"default"}],
    "commands":[{"name":"say","title":"Say","tool":"say","mode":"action"}],
    "tools":[{"name":"say","description":"Say","effect":"read","confirmation":"never","timeoutSeconds":10,
    "inputSchema":{"type":"object","properties":{},"additionalProperties":false}}]}
    """
    try manifest.write(to: directory.appending(path: "asky-plugin.json"), atomically: true, encoding: .utf8)
    let bin = directory.appending(path: "bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let script = bin.appending(path: "run.sh")
    try "#!/bin/sh\nread -r _line\nprintf '%s\\n' '{\"type\":\"result\",\"value\":{\"text\":\"\(responseText)\"}}'\n"
        .write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
}

private func makeZip(from directory: URL, to archive: URL, wrapParent: Bool) async throws {
    let args = wrapParent
        ? ["-c", "-k", "--keepParent", directory.path, archive.path]
        : ["-c", "-k", directory.path, archive.path]
    let result = try await PluginProcess.command("/usr/bin/ditto", args, seconds: 30)
    #expect(result.exitCode == 0, "ditto failed: \(result.stderr)")
}

private actor MutableReleaseBox {
    var release: PluginRelease?
    init(_ release: PluginRelease? = nil) { self.release = release }
    func set(_ value: PluginRelease?) { release = value }
    func get() -> PluginRelease? { release }
}

private actor RecordedGitCalls {
    var calls: [[String]] = []
    func append(_ args: [String]) { calls.append(args) }
    func all() -> [[String]] { calls }
}

@Suite struct PluginReleaseTests {
    @Test func rejectsUnsafeOrUnpublishedReleasePages() {
        let base = #"{"tag_name":"v1","html_url":"https://github.com/a/b/releases/tag/v1","assets":[]}"#
        for host in ["http://github.com", "https://other.org", "https://user@github.com", "file://github.com"] {
            let payload = base.replacingOccurrences(of: "https://github.com", with: host)
            #expect(throws: Error.self) { try PluginReleaseLookup.parseRelease(Data(payload.utf8)) }
        }
        for flag in ["draft", "prerelease"] {
            let payload = base.dropLast() + ",\"\(flag)\":true}"
            #expect(throws: Error.self) { try PluginReleaseLookup.parseRelease(Data(payload.utf8)) }
        }
    }

    @Test func zipBudgetIsCumulativeAndRejectsLinks() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let source = root.appending(path: "source")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        for name in ["one", "two"] { try Data(count: 1024).write(to: source.appending(path: name)) }
        let zip = root.appending(path: "package.zip")
        let result = try await PluginProcess.command("/usr/bin/zip", ["-q", "-X", zip.path, "one", "two"], cwd: source, seconds: 30)
        #expect(result.exitCode == 0)
        #expect(throws: Error.self) { try PluginPackage.extract(zip, to: root.appending(path: "short"), limit: 2047) }
        try PluginPackage.extract(zip, to: root.appending(path: "ok"), limit: 2048)
        try fm.createSymbolicLink(at: source.appending(path: "escape"), withDestinationURL: root)
        let links = root.appending(path: "links.zip")
        try await makeZip(from: source, to: links, wrapParent: false)
        #expect(throws: Error.self) { try PluginPackage.extract(links, to: root.appending(path: "bad")) }
    }

    @Test func parsesReleaseAssetsPrefersMacArchiveAndAllowsTagOnlyReleases() throws {
        let withAssets = """
        {"tag_name":"v1.2.3","name":"Release 1.2.3",
         "html_url":"https://github.com/example/plugin/releases/tag/v1.2.3",
         "assets":[
          {"name":"plugin-1.2.3-linux-x86_64.zip","browser_download_url":"https://github.com/example/plugin/releases/download/v1.2.3/plugin-1.2.3-linux-x86_64.zip"},
          {"name":"plugin-1.2.3-macos-arm64.zip","browser_download_url":"https://github.com/example/plugin/releases/download/v1.2.3/plugin-1.2.3-macos-arm64.zip"},
          {"name":"plugin-1.2.3-macos-arm64.zip.sha256","browser_download_url":"https://github.com/example/plugin/releases/download/v1.2.3/plugin-1.2.3-macos-arm64.zip.sha256"}]}
        """
        let release = try PluginReleaseLookup.parseRelease(Data(withAssets.utf8))
        #expect(release.tag == "v1.2.3")
        #expect(release.version == "1.2.3")
        #expect(release.archiveURL?.lastPathComponent == "plugin-1.2.3-macos-arm64.zip")
        #expect(release.checksumURL?.lastPathComponent == "plugin-1.2.3-macos-arm64.zip.sha256")

        let tagOnly = """
        {"tag_name":"v0.4.0","html_url":"https://github.com/example/plugin/releases/tag/v0.4.0","assets":[]}
        """
        let tagRelease = try PluginReleaseLookup.parseRelease(Data(tagOnly.utf8))
        #expect(tagRelease.tag == "v0.4.0")
        #expect(tagRelease.version == "0.4.0")
        #expect(tagRelease.archiveURL == nil)
        #expect(tagRelease.checksumURL == nil)
    }

    @Test func webFallbackExcludesSourceArchivesAndHandlesRateLimitAndMissingReleases() async throws {
        let slug = "Example/Plugin"
        let tagPage = URL(string: "https://github.com/Example/Plugin/releases/tag/v0.3.0")!
        let assetsHTML = Data("""
        <a href="/Example/Plugin/archive/refs/tags/v0.3.0.zip">Source</a>
        <a href="https://evil.example/Example/Plugin/releases/download/v0.3.0/Fake.zip">External</a>
        <a href="/Example/Plugin/releases/download/v0.2.0/Old.zip">Old</a>
        <a href="/Example/Plugin/releases/download/v0.3.0/plugin-0.3.0-macos-arm64.zip">ZIP</a>
        <a href="/Example/Plugin/releases/download/v0.3.0/plugin-0.3.0-macos-arm64.zip.sha256">SHA</a>
        """.utf8)
        let parsed = try #require(PluginReleaseLookup.parseWebRelease(slug: slug, pageURL: tagPage, assetsHTML: assetsHTML))
        #expect(parsed.tag == "v0.3.0")
        #expect(parsed.version == "0.3.0")
        #expect(parsed.archiveURL?.lastPathComponent == "plugin-0.3.0-macos-arm64.zip")
        #expect(parsed.checksumURL?.lastPathComponent == "plugin-0.3.0-macos-arm64.zip.sha256")

        // Redirect to /releases means the repository has no published releases yet.
        let noReleasesPage = URL(string: "https://github.com/Example/Plugin/releases")!
        #expect(PluginReleaseLookup.releaseTag(from: noReleasesPage, slug: slug) == nil)

        actor MockServer {
            var apiCalls = 0
            let apiStatus: Int
            let redirectURL: URL
            let assets: Data
            init(apiStatus: Int, redirectURL: URL, assets: Data) {
                self.apiStatus = apiStatus
                self.redirectURL = redirectURL
                self.assets = assets
            }
            func fetch(_ request: URLRequest) throws -> (Data, URLResponse) {
                let url = try #require(request.url)
                if url.host == "api.github.com" {
                    apiCalls += 1
                    return (Data(), HTTPURLResponse(url: url, statusCode: apiStatus, httpVersion: nil,
                        headerFields: ["x-ratelimit-reset": String(Date().addingTimeInterval(3600).timeIntervalSince1970)])!)
                }
                if url.path.hasSuffix("/releases/latest") {
                    return (Data(), HTTPURLResponse(url: redirectURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (assets, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        // Rate-limited API falls back to HTML and honors cooldown on repeated calls.
        let limitedServer = MockServer(apiStatus: 403, redirectURL: tagPage, assets: assetsHTML)
        let lookup = PluginReleaseLookup()
        for _ in 0..<2 {
            let release = try await lookup.latest(for: "https://github.com/Example/Plugin",
                                                  fetch: { try await limitedServer.fetch($0) })
            #expect(release?.tag == "v0.3.0")
            #expect(release?.checksumURL != nil)
        }
        #expect(await limitedServer.apiCalls == 1)

        // API 404 means no release exists (returns nil, not an error).
        let missingServer = MockServer(apiStatus: 404, redirectURL: noReleasesPage, assets: Data())
        let missing = try await PluginReleaseLookup().latest(for: "https://github.com/Example/Plugin",
                                                             fetch: { try await missingServer.fetch($0) })
        #expect(missing == nil)

        // Rate-limited API + web redirect to /releases also returns nil.
        let webMissingServer = MockServer(apiStatus: 429, redirectURL: noReleasesPage, assets: Data())
        let webMissing = try await PluginReleaseLookup().latest(for: "https://github.com/Example/Plugin",
                                                                fetch: { try await webMissingServer.fetch($0) })
        #expect(webMissing == nil)
    }

    @Test func installUpdateChecksumVerificationAndRollbackFromReleaseArchive() async throws {
        let temp = FileManager.default.temporaryDirectory.appending(path: "asky-plugin-release-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let storeRoot = temp.appending(path: "store")

        // Build v1 (flat ZIP) and v2 (wrapped top-level directory ZIP).
        let v1Src = temp.appending(path: "src-v1")
        let v2Src = temp.appending(path: "rel-echo-1.1.0")
        try writeNativePlugin(at: v1Src, version: "1.0.0", responseText: "from-v1")
        try writeNativePlugin(at: v2Src, version: "1.1.0", responseText: "from-v2")
        let v1Zip = temp.appending(path: "rel-echo-1.0.0-macos-arm64.zip")
        let v2Zip = temp.appending(path: "rel-echo-1.1.0-macos-arm64.zip")
        try await makeZip(from: v1Src, to: v1Zip, wrapParent: false)
        try await makeZip(from: v2Src, to: v2Zip, wrapParent: true)
        let v1Sha = try AppUpdate.sha256(of: v1Zip)
        let v2Sha = try AppUpdate.sha256(of: v2Zip)

        let repo = "https://github.com/example/rel-echo"
        let v1URL = URL(string: "\(repo)/releases/download/v1.0.0/rel-echo-1.0.0-macos-arm64.zip")!
        let v1ShaURL = URL(string: "\(repo)/releases/download/v1.0.0/rel-echo-1.0.0-macos-arm64.zip.sha256")!
        let v1Page = URL(string: "\(repo)/releases/tag/v1.0.0")!
        let v2URL = URL(string: "\(repo)/releases/download/v1.1.0/rel-echo-1.1.0-macos-arm64.zip")!
        let v2ShaURL = URL(string: "\(repo)/releases/download/v1.1.0/rel-echo-1.1.0-macos-arm64.zip.sha256")!
        let v2Page = URL(string: "\(repo)/releases/tag/v1.1.0")!
        let badShaURL = URL(string: "\(repo)/releases/download/v1.2.0/rel-echo-1.2.0-macos-arm64.zip.sha256")!

        let v1Release = PluginRelease(tag: "v1.0.0", version: "1.0.0", name: "v1.0.0",
                                      pageURL: v1Page, archiveURL: v1URL, checksumURL: v1ShaURL)
        let v2Release = PluginRelease(tag: "v1.1.0", version: "1.1.0", name: "v1.1.0",
                                      pageURL: v2Page, archiveURL: v2URL, checksumURL: v2ShaURL)
        let badRelease = PluginRelease(tag: "v1.2.0", version: "1.2.0", name: "v1.2.0",
                                       pageURL: URL(string: "\(repo)/releases/tag/v1.2.0")!,
                                       archiveURL: v2URL, checksumURL: badShaURL)

        let releaseBox = MutableReleaseBox(v1Release)
        let store = try LocalStore(root: storeRoot)
        let service = ToolService(store: store, policy: { PolicySnapshot(enabledSources: [.plugins]) }, presenter: { _ in .rejected })

        // Release ZIP installation must not require git.
        await service.plugins.setInstallationCommand { executable, _, _, _ in
            throw ToolError(.adapterFailure, "unexpected command: \(executable)")
        }
        await service.plugins.setReleaseLookup { _ in await releaseBox.get() }
        await service.plugins.setReleaseDownloader { url, destination in
            let source = url == v1URL ? v1Zip : v2Zip
            try FileManager.default.copyItem(at: source, to: destination)
        }
        await service.plugins.setReleaseFetcher { request in
            let url = try #require(request.url)
            let body: String
            if url == v1ShaURL {
                body = "\(v1Sha)  rel-echo-1.0.0-macos-arm64.zip\n"
            } else if url == v2ShaURL {
                body = "\(v2Sha)  rel-echo-1.1.0-macos-arm64.zip\n"
            } else {
                body = String(repeating: "0", count: 64) + "  rel-echo-1.2.0-macos-arm64.zip\n"
            }
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        // Install v1.0.0 from Release ZIP.
        try await service.plugins.install(repository: repo)
        let installedV1 = try #require(await service.plugins.installed().first)
        #expect(installedV1.id == "rel_echo")
        #expect(installedV1.manifest.version == "1.0.0")
        #expect(installedV1.releaseTag == "v1.0.0")
        #expect(installedV1.releasePageURL == v1Page)
        #expect(installedV1.previousCommit == nil)
        #expect(installedV1.enabled == false)

        await service.plugins.setEnabled("rel_echo", true)
        try await service.plugins.configure("rel_echo", values: ["mode": .string("custom")])
        let out1 = await service.submit(ActionRequest(tool: "plugin_rel_echo__say", arguments: [:], origin: .launcher, intent: .explicitRequest))
        #expect(out1.status == .completed)
        #expect(out1.output?["text"] == .string("from-v1"))

        // Already on latest release: checkForUpdates finds nothing, update returns .upToDate.
        let initialReport = await service.plugins.checkForUpdates()
        #expect(initialReport.available.isEmpty)
        #expect(initialReport.failures.isEmpty)
        #expect(initialReport.checkedCount == 1)
        let sameOutcome = try await service.plugins.update("rel_echo")
        #expect(sameOutcome == .upToDate)
        #expect(await service.plugins.installed().first?.previousCommit == nil)

        // Publish v1.1.0: checkForUpdates finds it, update installs it and preserves config/enabled.
        await releaseBox.set(v2Release)
        let updateReport = await service.plugins.checkForUpdates()
        #expect(updateReport.available["rel_echo"] == v2Release)
        let updatedOutcome = try await service.plugins.update("rel_echo")
        guard case .updated(let installedV2) = updatedOutcome else {
            Issue.record("Expected updated outcome")
            return
        }
        #expect(installedV2.manifest.version == "1.1.0")
        #expect(installedV2.releaseTag == "v1.1.0")
        #expect(installedV2.releasePageURL == v2Page)
        #expect(installedV2.previousReleaseTag == "v1.0.0")
        #expect(installedV2.previousReleasePageURL == v1Page)
        #expect(installedV2.enabled == true)
        #expect(installedV2.configuration["mode"] == .string("custom"))

        let out2 = await service.submit(ActionRequest(tool: "plugin_rel_echo__say", arguments: [:], origin: .launcher, intent: .explicitRequest))
        #expect(out2.status == .completed)
        #expect(out2.output?["text"] == .string("from-v2"))

        // Checksum mismatch on v1.2.0 fails and keeps v1.1.0 intact.
        await releaseBox.set(badRelease)
        await #expect(throws: ToolError.self) {
            try await service.plugins.update("rel_echo")
        }
        #expect(await service.plugins.installed().first?.releaseTag == "v1.1.0")

        // Rollback restores v1.0.0 metadata and executable, and v1.1.0 shows up as an available update again.
        await releaseBox.set(v2Release)
        try await service.plugins.rollback("rel_echo")
        let rolled = try #require(await service.plugins.installed().first)
        #expect(rolled.releaseTag == "v1.0.0")
        #expect(rolled.releasePageURL == v1Page)
        #expect(rolled.manifest.version == "1.0.0")
        #expect(rolled.previousReleaseTag == "v1.1.0")
        let out3 = await service.submit(ActionRequest(tool: "plugin_rel_echo__say", arguments: [:], origin: .launcher, intent: .explicitRequest))
        #expect(out3.status == .completed)
        #expect(out3.output?["text"] == .string("from-v1"))
        #expect(try await service.plugins.checkForUpdate("rel_echo") == v2Release)
    }

    @Test func tagOnlyReleaseClonesTagAndMissingReleaseFallsBackToDefaultBranch() async throws {
        let temp = FileManager.default.temporaryDirectory.appending(path: "asky-plugin-tag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = try LocalStore(root: temp.appending(path: "store"))
        let manager = PluginManager(store: store)
        let repo = "https://github.com/example/tag-plugin"

        let gitCalls = RecordedGitCalls()
        let releaseBox = MutableReleaseBox(nil)
        await manager.setReleaseLookup { _ in await releaseBox.get() }
        await manager.setInstallationCommand { _, args, _, _ in
            await gitCalls.append(args)
            if args.first == "clone" {
                let target = URL(filePath: args.last!)
                let version = args.contains("v2.0.0") ? "2.0.0" : "1.0.0"
                try writeNativePlugin(at: target, id: "tag_plugin", version: version, responseText: version)
            }
            return PluginCommandResult(stdout: args.contains("v2.0.0") ? "commit-v2" : "commit-v1", stderr: "", exitCode: 0)
        }

        // No Release published yet: falls back to default branch clone.
        try await manager.install(repository: repo)
        let first = try #require(await manager.installed().first)
        #expect(first.releaseTag == nil)
        #expect(first.commit == "commit-v1")
        let callsAfterInstall = await gitCalls.all()
        #expect(callsAfterInstall.first?.contains("--branch") == false)

        // Updating without new commit on default branch returns .upToDate and preserves previousCommit == nil.
        #expect(try await manager.update("tag_plugin") == .upToDate)
        #expect(await manager.installed().first?.previousCommit == nil)

        // Older Release does not downgrade a newer git checkout.
        let olderRelease = PluginRelease(tag: "v0.9.0", version: "0.9.0", name: "v0.9.0",
                                         pageURL: URL(string: "\(repo)/releases/tag/v0.9.0")!,
                                         archiveURL: nil, checksumURL: nil)
        await releaseBox.set(olderRelease)
        #expect(try await manager.checkForUpdate("tag_plugin") == nil)
        #expect(try await manager.update("tag_plugin") == .upToDate)

        // Tag-only Release v2.0.0 clones that tag and migrates cleanly from git default branch.
        let tagRelease = PluginRelease(tag: "v2.0.0", version: "2.0.0", name: "v2.0.0",
                                       pageURL: URL(string: "\(repo)/releases/tag/v2.0.0")!,
                                       archiveURL: nil, checksumURL: nil)
        await releaseBox.set(tagRelease)
        #expect(try await manager.checkForUpdate("tag_plugin") == tagRelease)
        let outcome = try await manager.update("tag_plugin")
        guard case .updated(let upgraded) = outcome else {
            Issue.record("Expected tag release upgrade")
            return
        }
        #expect(upgraded.releaseTag == "v2.0.0")
        #expect(upgraded.releasePageURL == tagRelease.pageURL)
        #expect(upgraded.previousCommit == "commit-v1")
        #expect(upgraded.previousReleaseTag == nil)
        let allCalls = await gitCalls.all()
        #expect(allCalls.contains { $0.contains("--branch") && $0.contains("v2.0.0") })
    }

    @Test func legacyInstalledPluginRecordDecodesWithoutReleaseFields() throws {
        let json = """
        {"manifest":{"id":"legacy","name":"Legacy","version":"0.2.1","apiVersion":2,"entry":"bin/run",
         "tools":[{"name":"ping","description":"Ping","effect":"read","confirmation":"never",
         "inputSchema":{"type":"object","properties":{}}}]},
         "repository":"https://github.com/example/legacy","commit":"abc123","enabled":true,"configuration":{}}
        """
        let decoded = try JSONDecoder().decode(InstalledPlugin.self, from: Data(json.utf8))
        #expect(decoded.id == "legacy")
        #expect(decoded.releaseTag == nil)
        #expect(decoded.releasePageURL == nil)
        #expect(decoded.installedVersion == "0.2.1")
    }
}

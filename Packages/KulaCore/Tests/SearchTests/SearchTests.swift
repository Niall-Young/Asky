import Testing
import Foundation
import Contracts
import LocalStore
@testable import Search

struct StubProvider: SearchProvider {
    let source: SearchSource
    let delay: Duration
    let title: String
    func search(_ query: String, limit: Int) async -> [SearchResult] {
        try? await Task.sleep(for: delay)
        if Task.isCancelled { return [] }
        return [SearchResult(source: source, target: TargetRef(kind: "x", identifier: "\(title)-\(query)"),
                             title: "\(title) \(query)", actions: [.open], score: 0.5)]
    }
}

@MainActor
final class BatchSink {
    var batches: [SearchBatch] = []
}

@Suite struct SearchTests {
    @Test @MainActor func directPathMissDefersToProviderEvenWithAuthoritativeIndex() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let scope = root.appending(path: "Scope")
        try FileManager.default.createDirectory(at: scope, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = root.appending(path: "Outside.pdf")
        try Data().write(to: outside)
        let provider = SpotlightProvider(hasFullDiskAccess: { true }, settings: { ([scope], []) })
        #expect(provider.searchCached(outside.path, limit: 1) == nil)
        #expect(await provider.search(outside.path, limit: 1).first?.title == "Outside.pdf")
        provider.refreshIndex()
        for _ in 0..<100 where !provider.isAuthoritativeCache { try await Task.sleep(for: .milliseconds(25)) }
        #expect(provider.isAuthoritativeCache)
        #expect(provider.searchCached(outside.path, limit: 1) == nil)
        #expect(provider.searchCached("~/", limit: 1) == nil)
        #expect(await provider.search("~/", limit: 1).first?.target.identifier == NSHomeDirectory())
        #expect(await provider.search("/", limit: 1).first?.title == "/")
        #expect(await provider.filtered(by: .folder).search(outside.path, limit: 1).isEmpty)
        #expect(await provider.filtered(by: .pdf).search(outside.path, limit: 1).first?.score == 1)
        #expect(await provider.search(outside.path, limit: 0).isEmpty)
    }

    @Test @MainActor func lateBatchesFromSupersededQueriesAreDropped() async throws {
        let coord = SearchCoordinator(providers: [StubProvider(source: .file, delay: .milliseconds(150), title: "slow"),
                                                  StubProvider(source: .app, delay: .milliseconds(1), title: "fast")])
        let sink = BatchSink()
        let first = coord.query("a") { b in sink.batches.append(b) }
        let second = coord.query("ab") { b in sink.batches.append(b) }
        #expect(second > first)
        try await Task.sleep(for: .milliseconds(400))
        #expect(!sink.batches.isEmpty)
        #expect(sink.batches.allSatisfy { $0.queryID == second })
        #expect(sink.batches.count == 2)
    }

    @Test @MainActor func emptyQueryDeliversNothing() async throws {
        let coord = SearchCoordinator(providers: [StubProvider(source: .app, delay: .zero, title: "x")])
        let sink = BatchSink()
        coord.query("   ") { b in sink.batches.append(b) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(sink.batches.isEmpty)
    }

    @Test @MainActor func previewBatchesArriveBeforeFinalAndDropSuperseded() async throws {
        struct ProgressiveStubProvider: SearchProvider {
            let source: SearchSource = .file
            func search(_ query: String, limit: Int) async -> [SearchResult] { [] }
            func search(_ query: String, limit: Int,
                        onPreview: @escaping @Sendable ([SearchResult]) async -> Void) async -> [SearchResult] {
                await onPreview([SearchResult(source: .file, target: TargetRef(kind: "file", identifier: "/preview-\(query)"),
                                              title: "preview-\(query)", actions: [.open], score: 0.9)])
                try? await Task.sleep(for: .milliseconds(80))
                if Task.isCancelled { return [] }
                return [
                    SearchResult(source: .file, target: TargetRef(kind: "file", identifier: "/preview-\(query)"),
                                 title: "preview-\(query)", actions: [.open], score: 0.9),
                    SearchResult(source: .file, target: TargetRef(kind: "file", identifier: "/final-\(query)"),
                                 title: "final-\(query)", actions: [.open], score: 0.6),
                ]
            }
        }
        let coord = SearchCoordinator(providers: [ProgressiveStubProvider()])
        let previews = BatchSink()
        let finals = BatchSink()
        _ = coord.query("or", onPreview: { previews.batches.append($0) }) { finals.batches.append($0) }
        let current = coord.query("orca", onPreview: { previews.batches.append($0) }) { finals.batches.append($0) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(previews.batches.allSatisfy { $0.queryID == current })
        #expect(finals.batches.map(\.queryID) == [current])
        #expect(finals.batches.first?.results.count == 2)
    }

    @Test func fuzzyRanking() throws {
        let exact = try #require(FuzzyMatch.score("safari", in: "Safari"))
        let prefix = try #require(FuzzyMatch.score("saf", in: "Safari"))
        let initials = try #require(FuzzyMatch.score("vsc", in: "Visual Studio Code"))
        let sub = try #require(FuzzyMatch.score("sfr", in: "Safari"))
        #expect(exact > prefix && prefix > initials && initials > sub)
        #expect(FuzzyMatch.score("xyz", in: "Safari") == nil)
    }

    @Test func mergerDedupesAndOrders() {
        let a = SearchResult(source: .app, target: TargetRef(kind: "app", identifier: "/A.app"), title: "A", actions: [.open], score: 0.5)
        let calc = SearchResult(source: .calculator, target: TargetRef(kind: "calc", identifier: "1"), title: "1", actions: [.open], score: 0.5)
        let merged = ResultMerger.merge([SearchBatch(queryID: QueryID(1), provider: .app, results: [a, a]),
                                         SearchBatch(queryID: QueryID(1), provider: .calculator, results: [calc])])
        #expect(merged.map(\.source) == [.calculator, .app])
    }

    @Test func appsProviderScansGivenRoots() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for n in ["Kula Notes.app", "Other.app", "readme.txt"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(n), withIntermediateDirectories: true)
        }
        let p = AppsProvider(roots: [root])
        let r = await p.search("kula", limit: 5)
        #expect(r.map(\.title) == ["Kula Notes"])
    }

    @Test func appsProviderSeesAppsInstalledAfterIndexing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Other.app"), withIntermediateDirectories: true)
        let p = AppsProvider(roots: [root])
        #expect(await p.search("cursor", limit: 5).isEmpty)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Cursor.app"), withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: root.path)
        #expect(await p.search("cursor", limit: 5).map(\.title) == ["Cursor"])
    }

    @Test func appsProviderScansVendorSubfoldersAndTheirChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let vendor = root.appendingPathComponent("Adobe Suite")
        try FileManager.default.createDirectory(at: vendor.appendingPathComponent("Photoshop.app"), withIntermediateDirectories: true)
        let p = AppsProvider(roots: [root], extraApps: [])
        #expect(await p.search("photoshop", limit: 5).map(\.title) == ["Photoshop"])
        try FileManager.default.createDirectory(at: vendor.appendingPathComponent("Illustrator.app"), withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: vendor.path)
        #expect(await p.search("illustrator", limit: 5).map(\.title) == ["Illustrator"])
    }

    @Test func appsProviderReparsesOnlyUpdatedBundles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func install(_ file: String, name: String, at date: Date) throws {
            let contents = root.appendingPathComponent("\(file).app/Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let plist = contents.appendingPathComponent("Info.plist")
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleName": name], format: .xml, options: 0).write(to: plist)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: plist.path)
        }
        let start = Date()
        try install("Editor", name: "Old Editor", at: start)
        let p = AppsProvider(roots: [root], extraApps: [])
        #expect(await p.search("old editor", limit: 5).map(\.title) == ["Old Editor"])
        try install("Editor", name: "New Editor", at: start.addingTimeInterval(10))
        try install("Viewer", name: "Viewer", at: start)
        try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(10)], ofItemAtPath: root.path)
        #expect(await p.search("new editor", limit: 5).map(\.title) == ["New Editor"])
        #expect(await p.search("viewer", limit: 5).map(\.title) == ["Viewer"])
    }

    @Test func appsProviderReusesDiskIndexAcrossInstancesAndSeesOfflineUpdates() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let apps = root.appendingPathComponent("Apps")
        let cache = root.appendingPathComponent("Caches/app-index.json")
        func install(_ name: String, at date: Date) throws {
            let contents = apps.appendingPathComponent("Editor.app/Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let plist = contents.appendingPathComponent("Info.plist")
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleName": name], format: .xml, options: 0).write(to: plist)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: plist.path)
        }
        let start = Date()
        try install("Old Editor", at: start)
        let first = AppsProvider(roots: [apps], extraApps: [], cacheURL: cache)
        #expect(await first.search("old editor", limit: 5).map(\.title) == ["Old Editor"])
        #expect(FileManager.default.fileExists(atPath: cache.path))

        // A new process loads the stored names without re-reading unchanged bundles.
        let cachedPlist = apps.appendingPathComponent("Editor.app/Contents/Info.plist")
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleName": "Ignored"], format: .xml, options: 0).write(to: cachedPlist)
        try FileManager.default.setAttributes([.modificationDate: start], ofItemAtPath: cachedPlist.path)
        let relaunched = AppsProvider(roots: [apps], extraApps: [], cacheURL: cache)
        #expect(await relaunched.search("old editor", limit: 5).map(\.title) == ["Old Editor"])

        // An in-place update while not running leaves the folder date alone but is still found.
        try install("New Editor", at: start.addingTimeInterval(10))
        let updated = AppsProvider(roots: [apps], extraApps: [], cacheURL: cache)
        #expect(await updated.search("new editor", limit: 5).map(\.title) == ["New Editor"])

        // A corrupt cache file falls back to a full parse.
        try "{".write(to: cache, atomically: true, encoding: .utf8)
        let corrupt = AppsProvider(roots: [apps], extraApps: [], cacheURL: cache)
        #expect(await corrupt.search("new editor", limit: 5).map(\.title) == ["New Editor"])
    }

    @Test func appsProviderIncludesExtraApps() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let finder = root.appendingPathComponent("CoreServices/Finder.app")
        try FileManager.default.createDirectory(at: finder, withIntermediateDirectories: true)
        let p = AppsProvider(roots: [], extraApps: [finder, root.appendingPathComponent("Missing.app")])
        #expect(await p.search("finder", limit: 5).map(\.title) == ["Finder"])
        #expect(await p.search("missing", limit: 5).isEmpty)
    }

    @Test func appsProviderMatchesLocalizedAndEnglishNames() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for (english, chinese, localization) in [("WeChat", "微信", "zh-Hans"), ("DingTalk", "钉钉", "zh_CN")] {
            let contents = root.appendingPathComponent("\(english).app/Contents")
            let resources = contents.appendingPathComponent("Resources/\(localization).lproj")
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            let info: [String: String] = ["CFBundleName": english, "CFBundleIdentifier": "test.\(english)",
                                         "CFBundleDevelopmentRegion": "en", "CFBundlePackageType": "APPL"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            if english == "DingTalk" {
                try "\"CFBundleDisplayName\" = \"\(chinese)\";".data(using: .utf16)!
                    .write(to: resources.appendingPathComponent("InfoPlist.strings"))
            } else {
                try PropertyListSerialization.data(fromPropertyList: ["CFBundleDisplayName": chinese], format: .xml, options: 0)
                    .write(to: resources.appendingPathComponent("InfoPlist.strings"))
            }
        }
        let provider = AppsProvider(roots: [root, root], preferredLanguages: ["zh-Hans-CN"])
        for (english, chinese) in [("WeChat", "微信"), ("DingTalk", "钉钉")] {
            for query in [english, chinese] {
                let results = await provider.search(query, limit: 5)
                #expect(results.count == 1)
                #expect(results.first.map { URL(fileURLWithPath: $0.target.identifier).lastPathComponent } == "\(english).app")
            }
        }
        #expect(await provider.search("不存在的应用", limit: 5).isEmpty)
    }

    @Test func appsProviderMatchesSystemLoctableNames() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for (app, format) in [("Phone", PropertyListSerialization.PropertyListFormat.binary),
                              ("Notes", PropertyListSerialization.PropertyListFormat.xml)] {
            let contents = root.appendingPathComponent("\(app).app/Contents")
            let resources = contents.appendingPathComponent("Resources")
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleName": app], format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            let table: [String: Any] = [
                "en": ["CFBundleDisplayName": app],
                "zh_CN": ["CFBundleDisplayName": app == "Phone" ? "电话" : "备忘录"],
                "zh_TW": ["CFBundleName": app == "Phone" ? "電話" : "備忘錄"],
                "fr": ["CFBundleDisplayName": ""],
                "meta": "ignored", "invalid": ["CFBundleName": 42],
                "copyright": ["NSHumanReadableCopyright": "DoNotIndexThis"]
            ]
            try PropertyListSerialization.data(fromPropertyList: table, format: format, options: 0)
                .write(to: resources.appendingPathComponent("InfoPlist.loctable"))
        }
        let provider = AppsProvider(roots: [root], preferredLanguages: ["zh-Hans-CN"])
        for (query, app) in [("电话", "Phone"), ("電話", "Phone"), ("Phone", "Phone"),
                             ("备忘录", "Notes"), ("備忘錄", "Notes"), ("Notes", "Notes")] {
            let results = await provider.search(query, limit: 5)
            #expect(results.count == 1)
            #expect(results.first.map { URL(fileURLWithPath: $0.target.identifier).lastPathComponent } == "\(app).app")
        }
        #expect(await provider.search("DoNotIndexThis", limit: 5).isEmpty)
    }

    @Test func appsProviderUsesUserLanguageAndMacPlatformNames() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let resources = root.appendingPathComponent("Settings.app/Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let table: [String: Any] = [
            "en": ["CFBundleDisplayName": "Settings"],
            "en~mac": ["CFBundleDisplayName": "System Settings"],
            "en_AU~appletv": ["CFBundleDisplayName": "Sprocket"],
            "zh_CN": ["CFBundleDisplayName": "通用设置"],
            "zh_CN~mac": ["CFBundleDisplayName": "系统设置"],
            "zh_CN~iphone": ["CFBundleDisplayName": "手机设置"],
            "zh_TW~mac": ["CFBundleDisplayName": "系統設定"]
        ]
        try PropertyListSerialization.data(fromPropertyList: table, format: .binary, options: 0)
            .write(to: resources.appendingPathComponent("InfoPlist.loctable"))
        for (languages, title) in [(["zh-Hans-CN"], "系统设置"), (["zh-Hant-TW"], "系統設定"),
                                   (["en-AU"], "System Settings")] {
            let provider = AppsProvider(roots: [root], preferredLanguages: languages)
            #expect(await provider.search("Settings", limit: 5).first?.title == title)
            let chineseHit = await provider.search("系统设置", limit: 5).first?.title
            #expect(chineseHit == (languages[0].hasPrefix("zh") ? title : nil))
            #expect(await provider.search("Sprocket", limit: 5).isEmpty)
            #expect(await provider.search("手机设置", limit: 5).isEmpty)
        }
        let strings = resources.appendingPathComponent("zh_CN.lproj")
        try FileManager.default.createDirectory(at: strings, withIntermediateDirectories: true)
        try "\"CFBundleDisplayName\" = \"本地设置\";".data(using: .utf16)!
            .write(to: strings.appendingPathComponent("InfoPlist.strings"))
        let provider = AppsProvider(roots: [root], preferredLanguages: ["zh-Hans-CN"])
        #expect(await provider.search("Settings", limit: 5).first?.title == "本地设置")
    }

    @Test func appsProviderIgnoresTranslationsOutsideUserLanguages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let resources = root.appendingPathComponent("Activity Monitor.app/Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let table: [String: Any] = [
            "en": ["CFBundleDisplayName": "Activity Monitor"],
            "zh_CN": ["CFBundleDisplayName": "活动监视器"],
            "tr": ["CFBundleDisplayName": "Etkinlik Monitörü"],
            "nb": ["CFBundleDisplayName": "Aktivitetsmonitor"]
        ]
        try PropertyListSerialization.data(fromPropertyList: table, format: .binary, options: 0)
            .write(to: resources.appendingPathComponent("InfoPlist.loctable"))
        let provider = AppsProvider(roots: [root], preferredLanguages: ["zh-Hans-CN"])
        #expect(await provider.search("kimi", limit: 5).isEmpty)
        #expect(await provider.search("活动监视器", limit: 5).count == 1)
        #expect(await provider.search("Activity", limit: 5).count == 1)
    }

    @Test func appsProviderIncludesFinderHiddenAppsButSkipsDotEntries() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var app = root.appendingPathComponent("VisibleSearch.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isHidden = true
        try app.setResourceValues(values)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".Internal.app"), withIntermediateDirectories: true)
        let provider = AppsProvider(roots: [root])
        #expect(await provider.search("VisibleSearch", limit: 5).count == 1)
        #expect(await provider.search("Internal", limit: 5).isEmpty)
    }

    @Test func appsProviderDefaultResultsPreferRecentLaunchesAndCacheInMemory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let alpha = root.appendingPathComponent("Alpha.app")
        let beta = root.appendingPathComponent("Beta.app")
        let gamma = root.appendingPathComponent("Gamma.app")
        for app in [alpha, beta, gamma] {
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        }
        let provider = AppsProvider(roots: [root], extraApps: [])
        #expect(provider.cachedDefaultResults(limit: 5) == nil)
        let initial = await provider.defaultResults(limit: 2)
        #expect(initial.map(\.title) == ["Alpha", "Beta"])
        #expect(initial.allSatisfy { $0.source == .app && $0.actions == [.open, .revealInFinder] })

        let earlier = Date(timeIntervalSinceNow: -60)
        let later = Date()
        provider.recordLaunch(path: beta.path, at: earlier)
        provider.recordLaunch(path: gamma.path, at: later)

        let cached = provider.cachedDefaultResults(limit: 3)
        #expect(cached?.map(\.title) == ["Gamma", "Beta", "Alpha"])
        #expect(await provider.search("", limit: 2).map(\.title) == ["Gamma", "Beta"])
        let refreshed = await provider.defaultResults(limit: 3)
        #expect(refreshed.map(\.title) == ["Gamma", "Beta", "Alpha"])
    }

    @Test func appsProviderMatchesChineseAppNamesByPinyin() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for appName in ["微信.app", "微信读书.app", "企业微信.app", "网易云音乐.app", "Safari.app"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(appName), withIntermediateDirectories: true)
        }
        let provider = AppsProvider(roots: [root], extraApps: [])

        let full = await provider.search("weixin", limit: 5)
        #expect(full.map(\.title) == ["微信", "微信读书", "企业微信"])

        let initials = await provider.search("wx", limit: 5)
        #expect(initials.map(\.title) == ["微信", "微信读书", "企业微信"])

        let polyphonic = await provider.search("wangyiyunyinyue", limit: 5)
        #expect(polyphonic.map(\.title) == ["网易云音乐"])

        let musicInitials = await provider.search("wyyyy", limit: 5)
        #expect(musicInitials.map(\.title) == ["网易云音乐"])

        // Direct Chinese query still matches without homophone pollution.
        let hanzi = await provider.search("微信", limit: 5)
        #expect(hanzi.map(\.title) == ["微信", "微信读书", "企业微信"])

        // Warm cached search returns matching apps synchronously without touching disk.
        let cached = provider.searchCached("wx", limit: 5)
        #expect(cached?.map(\.title) == ["微信", "微信读书", "企业微信"])
    }

    @Test @MainActor func coordinatorExcludesAlreadyResolvedSources() async throws {
        let coord = SearchCoordinator(providers: [
            StubProvider(source: .app, delay: .zero, title: "App"),
            StubProvider(source: .file, delay: .zero, title: "File")
        ])
        let sink = BatchSink()
        coord.query("test", excluding: [.app]) { b in sink.batches.append(b) }
        try await Task.sleep(for: .milliseconds(80))
        #expect(sink.batches.map(\.provider) == [.file])
    }

    @Test func appsProviderDiscoversNewlyInstalledAndRemovedAppsImmediately() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("apps-watch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Alpha.app"), withIntermediateDirectories: true)

        let provider = AppsProvider(roots: [root], extraApps: [])
        provider.prewarm()
        for _ in 0..<40 where provider.searchCached("Alpha", limit: 5) == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(provider.searchCached("Alpha", limit: 5)?.map(\.title) == ["Alpha"])
        #expect(provider.searchCached("ZetaStudio", limit: 5)?.isEmpty == true)

        // Ensure directory mtime advances by >=1s or touches filesystem and FSEvents fires.
        try await Task.sleep(for: .milliseconds(50))
        let newAppContents = root.appendingPathComponent("ZetaStudio.app/Contents")
        try FileManager.default.createDirectory(at: newAppContents, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleDisplayName": "Zeta Studio", "CFBundleName": "ZetaStudio"]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: newAppContents.appendingPathComponent("Info.plist"))

        // Even before FSEvents latency elapses, `await provider.search` finds the newly installed app immediately,
        // and the live FSEvents watcher warms `searchCached` automatically.
        let immediate = await provider.search("Zeta", limit: 5)
        #expect(immediate.map(\.title) == ["Zeta Studio"])

        for _ in 0..<40 where provider.searchCached("Zeta", limit: 5)?.first?.title != "Zeta Studio" {
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(provider.searchCached("Zeta", limit: 5)?.map(\.title) == ["Zeta Studio"])

        // Removing an app drops it from live cached search as well.
        try FileManager.default.removeItem(at: root.appendingPathComponent("Alpha.app"))
        for _ in 0..<40 where provider.searchCached("Alpha", limit: 5)?.isEmpty != true {
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(provider.searchCached("Alpha", limit: 5)?.isEmpty == true)
    }

    @Test func appsProviderExcludesHiddenPathsAndBackfillsLimit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("apps-hidden-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["Alpha.app", "Beta.app", "Gamma.app"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let alphaPath = root.appendingPathComponent("Alpha.app").path
        let provider = AppsProvider(roots: [root], extraApps: [])
        let initialDefaults = await provider.defaultResults(limit: 2)
        #expect(initialDefaults.map(\.title) == ["Alpha", "Beta"])

        provider.setHiddenPaths([alphaPath])
        let filteredDefaults = await provider.defaultResults(limit: 2)
        #expect(filteredDefaults.map(\.title) == ["Beta", "Gamma"])
        let alphaSearch = await provider.search("Alpha", limit: 5)
        #expect(alphaSearch.isEmpty)

        provider.setHiddenPaths([])
        let restoredSearch = await provider.search("Alpha", limit: 5)
        #expect(restoredSearch.map(\.title) == ["Alpha"])
    }

    @Test func appsProviderPersistsFrecencyAndQueryAffinityAndSupportsResetRanking() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("apps-persist-\(UUID().uuidString)")
        let dbRoot = FileManager.default.temporaryDirectory.appendingPathComponent("apps-persist-db-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: dbRoot)
        }
        let alpha = root.appendingPathComponent("DesignAlpha.app")
        let beta = root.appendingPathComponent("DesignBeta.app")
        for app in [alpha, beta] {
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        }

        let store = try LocalStore(root: dbRoot)
        let usage = LauncherUsageStore(database: store.db)
        usage.loadSynchronously()
        let now = Date()
        usage.recordUse(kind: .app, targetID: beta.path, title: "DesignBeta", query: "design", at: now, persistSynchronously: true)
        usage.recordUse(kind: .app, targetID: beta.path, title: "DesignBeta", query: "design", at: now.addingTimeInterval(5), persistSynchronously: true)

        // Fresh AppsProvider & LauncherUsageStore simulating process restart.
        let reloadedUsage = LauncherUsageStore(database: try LocalStore(root: dbRoot).db)
        reloadedUsage.loadSynchronously()
        let provider = AppsProvider(roots: [root], extraApps: [], usageStore: reloadedUsage)
        #expect(await provider.defaultResults(limit: 2).map(\.title) == ["DesignBeta", "DesignAlpha"])
        #expect(await provider.search("design", limit: 2).map(\.title) == ["DesignBeta", "DesignAlpha"])

        // Resetting ranking restores neutral alphabetical order.
        reloadedUsage.resetRanking(kind: .app, targetID: beta.path, persistSynchronously: true)
        #expect(await provider.defaultResults(limit: 2).map(\.title) == ["DesignAlpha", "DesignBeta"])
    }

    @Test func spotlightMergeRanksNewerSpotlightVersionAheadOfOlderLocalCacheHit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("spotlight-merge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let older = root.appendingPathComponent("user-doc-v0.2.html")
        let newer = root.appendingPathComponent("user-doc-v0.3.html")
        try Data("v2".utf8).write(to: older)
        try Data("v3".utf8).write(to: newer)
        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-3600)], ofItemAtPath: older.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-10)], ofItemAtPath: newer.path)

        let localHit = SearchResult(
            source: .file,
            target: TargetRef(kind: "file", identifier: older.path),
            title: "user-doc-v0.2.html",
            subtitle: root.path,
            actions: [.open, .revealInFinder],
            score: 0.92
        )
        let spotlightHit = SearchResult(
            source: .file,
            target: TargetRef(kind: "file", identifier: newer.path),
            title: "user-doc-v0.3.html",
            subtitle: root.path,
            actions: [.open, .revealInFinder],
            score: 0.9
        )

        let merged = SpotlightProvider.mergeResults(
            primary: [localHit],
            secondary: [spotlightHit],
            query: "user-doc",
            usageStore: nil,
            limit: 5
        )
        #expect(merged.map(\.title) == ["user-doc-v0.3.html", "user-doc-v0.2.html"])
    }

}

@Test func failedApplicationRootRetainsOnlyItsOwnCacheAndRecovers() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let vendor = root.appendingPathComponent("JetBrains/Toolbox/apps")
    let other = root.appendingPathComponent("Applications")
    let cache = root.appendingPathComponent("cache.json")
    try fm.createDirectory(at: vendor.appendingPathComponent("IDE/channel/build/Deep.APP/Contents/Helper.app"), withIntermediateDirectories: true)
    try fm.createDirectory(at: other.appendingPathComponent("Old.app"), withIntermediateDirectories: true)
    let provider = AppsProvider(roots: [vendor, other], extraApps: [], cacheURL: cache)
    #expect(Set(provider.applicationCatalog().map(\.name)) == ["Deep", "Old"])
    try fm.removeItem(at: vendor)
    try Data().write(to: vendor)
    try fm.removeItem(at: other.appendingPathComponent("Old.app"))
    try fm.createDirectory(at: other.appendingPathComponent("New.app"), withIntermediateDirectories: true)
    provider.invalidate()
    #expect(Set(provider.applicationCatalog().map(\.name)) == ["Deep", "New"])
    let cold = AppsProvider(roots: [vendor, other], extraApps: [], cacheURL: cache)
    #expect(Set(cold.applicationCatalog().map(\.name)) == ["Deep", "New"])
    try fm.removeItem(at: vendor)
    try fm.createDirectory(at: vendor, withIntermediateDirectories: true)
    let manual = root.appendingPathComponent("External.app")
    try fm.createDirectory(at: manual, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: other.appendingPathComponent("Linked"), withDestinationURL: manual)
    try fm.createSymbolicLink(at: other.appendingPathComponent("Broken.app"), withDestinationURL: root.appendingPathComponent("Missing.app"))
    cold.invalidate()
    #expect(Set(cold.applicationCatalog().map(\.name)) == ["External", "New"])
    try fm.removeItem(at: other.appendingPathComponent("Linked"))
    let alias = other.appendingPathComponent("Finder Alias")
    let bookmark = try manual.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
    try URL.writeBookmarkData(bookmark, to: alias)
    cold.invalidate()
    #expect(Set(cold.applicationCatalog().map(\.name)) == ["External", "New"])
    try fm.removeItem(at: alias)
    cold.setAddedApplications([manual.path])
    #expect(Set(cold.applicationCatalog().map(\.name)) == ["External", "New"])
}

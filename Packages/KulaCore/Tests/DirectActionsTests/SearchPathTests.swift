import Foundation
import Testing
@testable import DirectActions

@Suite struct SearchPathTests {
    @Test func versionManagedNodeBinsPrecedeHardCodedBins() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(
            at: home.appending(path: ".nvm/versions/node/v24.22.1/bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: home.appending(path: ".nvm/versions/node/v24.16.0/bin"), withIntermediateDirectories: true)

        let paths = TerminalRunner.buildSearchPath(
            home: home.path,
            inherited: ["/usr/bin", "/usr/local/bin"],
            loginDirectories: []
        )
        let newest = try #require(paths.firstIndex(of: home.path + "/.nvm/versions/node/v24.22.1/bin"))
        let older = try #require(paths.firstIndex(of: home.path + "/.nvm/versions/node/v24.16.0/bin"))
        let homebrew = try #require(paths.firstIndex(of: "/opt/homebrew/bin"))
        let localBin = try #require(paths.firstIndex(of: "/usr/local/bin"))

        #expect(newest < older)
        #expect(older < localBin)
        #expect(older < homebrew)
    }

    @Test func loginDirectoriesStayAuthoritativeAndOrderIsDeduplicated() {
        let home = "/tmp/asky-searchpath-test-home"
        let paths = TerminalRunner.buildSearchPath(
            home: home,
            inherited: ["/usr/bin", "/bin"],
            loginDirectories: ["/custom/bin", "/usr/bin"]
        )
        #expect(paths.first == "/custom/bin")
        #expect(paths.filter { $0 == "/usr/bin" }.count == 1)
        #expect(paths.filter { $0 == "/bin" }.count == 1)
    }

    @Test func explicitInheritedPathsStayBeforeVersionManagersWhileStaleGlobalsAreDemoted() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(
            at: home.appending(path: ".nvm/versions/node/v24.10.0/bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: home.appending(path: ".nvm/versions/node/v24.9.0/bin"), withIntermediateDirectories: true)

        let paths = TerminalRunner.buildSearchPath(
            home: home.path,
            inherited: ["/custom/bin", "/usr/bin", "/opt/homebrew/bin/", "/usr/local/bin"],
            loginDirectories: []
        )
        let custom = try #require(paths.firstIndex(of: "/custom/bin"))
        let system = try #require(paths.firstIndex(of: "/usr/bin"))
        let newest = try #require(paths.firstIndex(of: home.path + "/.nvm/versions/node/v24.10.0/bin"))
        let older = try #require(paths.firstIndex(of: home.path + "/.nvm/versions/node/v24.9.0/bin"))
        let homebrew = try #require(paths.firstIndex(of: "/opt/homebrew/bin"))
        let localBin = try #require(paths.firstIndex(of: "/usr/local/bin"))

        #expect(custom < system)
        #expect(system < newest)
        #expect(newest < older)
        #expect(older < homebrew)
        #expect(older < localBin)
        #expect(paths.filter { $0 == "/opt/homebrew/bin" || $0 == "/opt/homebrew/bin/" }.count == 1)
        #expect(paths.filter { $0 == "/usr/local/bin" }.count == 1)
    }

    @Test func noVersionManagerPreservesExplicitOrderAndFiltersRelativeEntries() {
        let home = "/tmp/asky-searchpath-no-node-versions-" + UUID().uuidString
        let paths = TerminalRunner.buildSearchPath(
            home: home,
            inherited: ["/custom/bin", "/usr/local/bin", "relative/bin", "/usr/bin", "/custom/bin"],
            loginDirectories: []
        )
        #expect(paths.first == "/custom/bin")
        #expect(paths.firstIndex(of: "/usr/local/bin")! < paths.firstIndex(of: "/usr/bin")!)
        #expect(!paths.contains("relative/bin"))
        #expect(paths.allSatisfy { $0.hasPrefix("/") })
        #expect(Set(paths).count == paths.count)
        #expect(paths.contains("/opt/homebrew/bin"))
    }

    @Test func fnmVersionBinsAreIncludedAndOrderedNumerically() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(
            at: home.appending(path: ".local/share/fnm/node-versions/v20.10.0/installation/bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: home.appending(path: ".local/share/fnm/node-versions/v20.9.0/installation/bin"), withIntermediateDirectories: true)

        let paths = TerminalRunner.buildSearchPath(home: home.path, inherited: [], loginDirectories: [])
        let newer = try #require(paths.firstIndex(of: home.path + "/.local/share/fnm/node-versions/v20.10.0/installation/bin"))
        let older = try #require(paths.firstIndex(of: home.path + "/.local/share/fnm/node-versions/v20.9.0/installation/bin"))
        let homebrew = try #require(paths.firstIndex(of: "/opt/homebrew/bin"))
        #expect(newer < older)
        #expect(older < homebrew)
    }
}

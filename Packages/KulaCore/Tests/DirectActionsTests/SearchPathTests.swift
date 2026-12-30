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
}

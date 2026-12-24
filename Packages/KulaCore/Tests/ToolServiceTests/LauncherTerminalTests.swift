import Foundation
import DirectActions
import Testing
@testable import ToolService

@Suite struct LauncherTerminalTests {
    @Test func shellExitDoesNotWaitForInheritedPipes() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appending(path: "terminal-expired.log")
        try Data().write(to: old)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-90000)], ofItemAtPath: old.path)
        let runner = TerminalRunner(spillDirectory: root)
        let start = ContinuousClock.now
        var exited = false
        for await event in runner.run("sleep 4 & echo done", workingDirectory: root) {
            if case .exited(let code, _) = event { exited = code == 0 }
        }
        #expect(exited)
        #expect(start.duration(to: .now) < .seconds(3))
        #expect(!FileManager.default.fileExists(atPath: old.path))
    }

    @Test func removedTerminalBundleIsRejected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = root.appendingPathComponent("Ghostty.app")
        let contents = url.appendingPathComponent("Contents")
        let executable = contents.appendingPathComponent("MacOS/ghostty")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": LauncherTerminalApplication.ghostty.rawValue,
            "CFBundleExecutable": "ghostty",
            "CFBundlePackageType": "APPL",
        ], format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        #expect(ToolService.validatedLauncherTerminalURL(url, application: .ghostty) == url)
        #expect(ToolService.validatedLauncherTerminalURL(url, application: .iTerm) == nil)
        try FileManager.default.removeItem(at: executable)
        #expect(ToolService.validatedLauncherTerminalURL(url, application: .ghostty) == nil)
        try FileManager.default.removeItem(at: url)
        #expect(ToolService.validatedLauncherTerminalURL(url, application: .ghostty) == nil)
        #expect(ToolService.validatedLauncherTerminalURL(nil, application: .ghostty) == nil)
    }

    @Test @MainActor func missingTerminalIsReportedInsteadOfFallingBack() async {
        guard let missing = LauncherTerminalApplication.allCases.first(where: {
            ToolService.launcherTerminalApplicationURL($0) == nil
        }) else { return }
        do {
            try await ToolService.openLauncherTerminal(command: "echo test", workingDirectory: URL(filePath: "/tmp"), application: missing)
            Issue.record("An uninstalled terminal must not execute through another app")
        } catch {
            #expect((error as NSError).domain == "LauncherTerminal")
            #expect((error as NSError).code == 2)
            #expect(error.localizedDescription.contains(missing.name))
        }
    }

    @Test func thirdPartyDispatchUsesTheirNativeCommandInterfaces() throws {
        let directory = URL(filePath: "/tmp/test folder")
        let iterm = try #require(LauncherTerminalScript.source(command: "echo hello", directory: directory, application: .iTerm))
        #expect(iterm.contains("com.googlecode.iterm2"))
        #expect(iterm.contains("tell current session of win to write text"))
        let ghostty = try #require(LauncherTerminalScript.source(command: "echo hello", directory: directory, application: .ghostty))
        #expect(ghostty.contains("com.mitchellh.ghostty"))
        #expect(ghostty.contains("set initial working directory of cfg to \"/tmp/test folder\""))
        #expect(ghostty.contains("set initial input of cfg to \"echo hello\n\""))
    }

    @Test func scriptPreservesCommandAndQuotesDirectory() throws {
        let command = "printf '%s\\n' \"hello\" > result.txt"
        let source = try #require(LauncherTerminalScript.source(command: command, directory: URL(filePath: "/tmp/Asky's folder")))
        #expect(source.contains("cd '/tmp/Asky'\\\\''s folder' && printf"))
        #expect(source.contains("\\\"hello\\\" > result.txt"))
        #expect(NSAppleScript(source: source)?.compileAndReturnError(nil) == true)
    }

    @Test func ottyUsesDoScriptAndKeroUsesCLI() throws {
        let directory = URL(filePath: "/tmp/中文 folder's")
        let command = "printf '%s\\n' \"hello\" > result.txt\necho done"
        let otty = try #require(LauncherTerminalScript.source(command: command, directory: directory, application: .otty))
        #expect(otty.contains("tell application id \"io.appmakes.otty\""))
        #expect(otty.contains("do script"))
        #expect(otty.contains("cd '/tmp/中文 folder'\\\\''s'"))
        #expect(LauncherTerminalScript.source(command: command, directory: directory, application: .kero) == nil)
        #expect(LauncherTerminalCLI.keroArguments(command: command, directory: directory)
                == ["new", "--focus", "--dir", directory.path, "--", command])
        #expect(LauncherTerminalApplication(rawValue: "io.appmakes.otty") == .otty)
        #expect(LauncherTerminalApplication(rawValue: "sh.kero") == .kero)
    }
}

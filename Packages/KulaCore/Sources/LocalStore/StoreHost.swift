import Darwin
import Foundation

/// HOME and the Foundation user domain can both be redirected by a test runner.
/// Only the actual application may use the login user's database or credentials.
enum StoreHost {
    static let loginHome: String? = {
        var entry = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16_384)
        return buffer.withUnsafeMutableBufferPointer { storage in
            guard getpwuid_r(getuid(), &entry, storage.baseAddress, storage.count, &result) == 0,
                  result != nil, let directory = entry.pw_dir else { return nil }
            return String(cString: directory)
        }
    }()

    static let isApplication: Bool = {
        let env = ProcessInfo.processInfo.environment
        guard let home = loginHome, let id = Bundle.main.bundleIdentifier,
              ["app.kulahere.KulaHere", "app.kulahere.KulaHere.Debug"].contains(id),
              Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.executableURL?.path == Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/Asky").path,
              env["XCTestConfigurationFilePath"] == nil, env["XCTestBundlePath"] == nil,
              env["ASKY_STRESS_HOME"] == nil, env["ASKY_TEST_MODE"] == nil,
              env["ASKY_ISOLATED_CREDENTIALS"] == nil, env["CFFIXED_USER_HOME"] == nil,
              !CommandLine.arguments.contains(where: {
                  $0 == "--offscreen" || $0.hasPrefix("--test-") || $0.hasPrefix("--diagnose-")
              }) else { return false }
        return home == NSHomeDirectory() && (env["HOME"] ?? home) == home
    }()

    static func checkDatabase(_ path: String) throws {
        guard path != ":memory:", !isApplication else { return }
        guard let loginHome else { throw CocoaError(.fileWriteNoPermission) }
        let database = URL(fileURLWithPath: loginHome)
            .appendingPathComponent("Library/Application Support/KulaHere/kulahere.sqlite")
        try rejectAlias(URL(fileURLWithPath: path), of: database)
    }

    static func rejectAlias(_ candidate: URL, of database: URL) throws {
        func resolved(_ url: URL) -> String {
            let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
            let path = parent.appendingPathComponent(url.lastPathComponent).resolvingSymlinksInPath().path
            let prefix = "/System/Volumes/Data"
            return path.hasPrefix(prefix + "/") ? String(path.dropFirst(prefix.count)) : path
        }
        let path = resolved(candidate)
        let protected = database.standardizedFileURL.path
        if path.caseInsensitiveCompare(protected) == .orderedSame {
            throw CocoaError(.fileWriteNoPermission)
        }
        // Existing hard links share a file identity even if their paths differ.
        var source = stat(), target = stat()
        if stat(path, &source) == 0, source.st_nlink > 1, stat(protected, &target) == 0,
           source.st_dev == target.st_dev, source.st_ino == target.st_ino {
            throw CocoaError(.fileWriteNoPermission)
        }
    }
}

import Darwin
import Foundation
import Testing
@testable import DirectActions

@Suite struct LauncherShortcutProcessTests {
    // Exercise the actual CLI wrapper and its pipes without running a personal shortcut.
    @Test(arguments: [true, false])
    func cleanProcessTree(cancel: Bool) async throws {
        let record = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: record) }
        let script = #"""
        (trap '' TERM; exec /bin/sleep 15) &
        printf '%s\n%s\n' "$$" "$!" > "$1"
        wait
        """#
        let run = Task {
            try await ShortcutsService.runTool(["-c", script, "fixture", record.path],
                                               executable: URL(filePath: "/bin/sh"), timeout: cancel ? 5 : 1)
        }
        defer { run.cancel() }
        var ids: [pid_t] = []
        for _ in 0..<200 {
            if let text = try? String(contentsOf: record, encoding: .utf8) {
                ids = text.split(separator: "\n").compactMap { pid_t($0) }
                if ids.count == 2 { break }
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(ids.count == 2 && ids.allSatisfy { $0 > 1 })
        try #require(getpgid(ids[1]) == ids[0])
        if cancel { run.cancel() }
        do {
            let result = try await run.value
            #expect(!cancel && result.status != 0)
        } catch is CancellationError {
            #expect(cancel)
        }
        for pid in ids {
            #expect(kill(pid, 0) == -1 && errno == ESRCH)
        }
    }
}

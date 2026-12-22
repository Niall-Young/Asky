import Foundation
import Testing
@testable import ToolService

struct LauncherSystemPerformanceTests {
    @Test func commandDrainsBothPipesBeyondBufferCapacity() async throws {
        let command = """
        test -p /dev/fd/1 && test -p /dev/fd/2 || exit 42
        /usr/bin/yes stdout | /usr/bin/head -n 30000
        /usr/bin/yes stderr | /usr/bin/head -n 30000 >&2
        exit 7
        """
        let output = try await SystemActionCommandRunner.execute(
            .init(executablePath: "/bin/sh", arguments: ["-c", command], timeout: 10)
        )
        #expect(output.exitCode == 7)
        #expect(output.stdout == String(repeating: "stdout\n", count: 30000).dropLast())
        #expect(output.stderr == String(repeating: "stderr\n", count: 30000).dropLast())
    }

    @Test func commandCancellationStopsRunningChild() async throws {
        let task = Task {
            try await SystemActionCommandRunner.execute(.init(executablePath: "/bin/sleep", arguments: ["20"]))
        }
        try await Task.sleep(for: .milliseconds(150))
        let start = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(start.duration(to: .now) < .seconds(4))
    }

    @Test func commandTimeoutIsDistinctFromCancellation() async throws {
        do {
            _ = try await SystemActionCommandRunner.run(.init(executablePath: "/bin/sleep", arguments: ["20"], timeout: 0.1))
            Issue.record("Expected a timeout")
        } catch let error as SystemActionError {
            #expect(error.code == .timedOut)
        }
    }

    @MainActor @Test func cleaningDeinitRemovesRunLoopSourceAndTimerWithoutTappingInput() throws {
        var context = CFRunLoopSourceContext()
        context.perform = { _ in }
        let source = try #require(CFRunLoopSourceCreate(nil, 0, &context))
        var controller: SystemCleaningController? = SystemCleaningController()
        controller?.installKeyboardSource(source)
        let timer = try #require(controller?.startEscapeTimer())
        #expect(timer.isValid)
        #expect(CFRunLoopContainsSource(CFRunLoopGetMain(), source, .commonModes))
        controller = nil
        #expect(!timer.isValid)
        #expect(!CFRunLoopContainsSource(CFRunLoopGetMain(), source, .commonModes))
    }
}

import AppKit
@testable import ToolService

extension VisualToolsStress {
    static func windowAndColorChecks() async throws {
        let main = CGRect(x: 0, y: 23, width: 1511, height: 981)
        let panel = WindowRoomScreen(id: 1, frame: main, visibleFrame: main, isPrimary: true, localizedName: "A")
        let frame = CGRect(x: 120, y: 122, width: 333, height: 249)
        var placements = 0
        for other in [CGRect(x: -1237, y: -345, width: 1237, height: 2223),
                      CGRect(x: 1511, y: -90, width: 5121, height: 719)] {
            let displays = [panel.tilingScreen, WindowTilingEngine.Screen(id: 2, frame: other, visibleFrame: other)]
            for command in WindowTilingCommandID.allCases {
                for step in 0..<50 {
                    let input = WindowTilingEngine.Input(command: command, windowFrame: frame, screens: displays,
                        gap: CGFloat(step % 19), step: step, restoreFrame: frame)
                    let result = WindowTilingEngine.placement(for: input)
                    if command == .toggleFullscreen {
                        guard result == nil else { throw StressFailure("Native fullscreen placement") }
                        continue
                    }
                    guard let result, let target = displays.first(where: { $0.id == result.screenID }),
                          result.frame.width > 0, result.frame.height > 0,
                          target.visibleFrame.insetBy(dx: -1, dy: -1).contains(result.frame)
                    else { throw StressFailure("Invalid \(command) at step \(step)") }
                    placements += 1
                }
            }
        }
        // Simulate an external process consuming its entire AX sweep timeout.
        // No accessibility permission, screen capture, activation or real AX target is involved.
        var prepared = false
        var heartbeats = 0
        let pulse = Task { @MainActor in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
                heartbeats += 1
            }
        }
        defer { pulse.cancel() }
        let runtime = WindowRoomRuntime(isAccessibilityTrusted: { true }, connectedScreens: { [panel] },
            isAppRunning: { _ in true }, launchApp: { _, _ in false }, windowsForApp: { bundle in
                if bundle == "hung" {
                    return await WindowAXHandle.run {
                        precondition(!Thread.isMainThread)
                        Thread.sleep(forTimeInterval: Double(AXWindowHelper.sweepTimeout))
                        return []
                    }
                }
                return [WindowRoomLiveWindow(windowID: "min", title: "Min", frame: frame, isMinimized: true)]
            }, prepareWindow: { _, id in prepared = id == "min" },
            writeWindowFrame: { _, id, _, _, _ in prepared && id == "min" }, hideOtherApps: { _ in 0 })
        let room = WindowRoom(name: "fixtures", items: ["hung", "ready"].map {
            WindowRoomItem(bundleIdentifier: $0, applicationName: $0, display: .primary, placement: .preset(.rightHalf))
        }, autoLaunchMissingApps: false, hideOtherWindows: false)
        let result = try await WindowRoomOrchestrator(runtime: runtime).restore(room, options: WindowTilingOptions(gap: 0))
        pulse.cancel()
        guard heartbeats > 1, result.placedCount == 1, result.skippedUnavailableCount == 1 else {
            throw StressFailure("AX responsiveness and minimized recovery")
        }
        log("placements=\(placements), commands=\(WindowTilingCommandID.allCases.count), 200ms AX simulation main ticks=\(heartbeats)")

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("sentinel", forType: .string)
        let initial = board.changeCount
        var copied = 0
        for _ in 0..<100 {
            for (sample, allow) in [(nil as NSColor?, true), (.red, false),
                                    (NSColor(patternImage: NSImage(size: NSSize(width: 2, height: 2))), true)] {
                let ok = ToolService.finishSampling(sample, format: .hex, to: board,
                    shouldCopy: { allow }, onCopy: { _ in copied += 1 })
                guard ok != true, copied == 0, board.changeCount == initial else { throw StressFailure("Sample cancellation") }
            }
        }
        for format in ScreenColorFormat.allCases {
            guard ToolService.finishSampling(.blue, format: format, to: board,
                shouldCopy: { true }, onCopy: { _ in copied += 1 }) == true else { throw StressFailure("Sample \(format)") }
        }
        guard copied == ScreenColorFormat.allCases.count else { throw StressFailure("Color callback count") }
        log("300 cancelled, disabled or invalid samples, \(copied) valid private copies")
    }
}

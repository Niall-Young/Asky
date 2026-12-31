import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import ToolService

struct WindowRoomTests {
    private let laptopPrimary = WindowRoomScreen(
        id: 1,
        frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875),
        isPrimary: true,
        localizedName: "Built-in Retina Display"
    )

    private let studioExternal = WindowRoomScreen(
        id: 2,
        frame: CGRect(x: 1440, y: -300, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 1440, y: -275, width: 2560, height: 1415),
        isPrimary: false,
        localizedName: "Studio Display"
    )

    private let leftNegativeExternal = WindowRoomScreen(
        id: 3,
        frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
        visibleFrame: CGRect(x: -1920, y: 25, width: 1920, height: 1055),
        isPrimary: false,
        localizedName: "Dell U2723QE"
    )

    @Test func independentGapsMatchPresetsRelativeWindowsAndDisplayMoves() throws {
        let screens = [laptopPrimary, studioExternal]
        var item = WindowRoomItem(bundleIdentifier: "example.app", applicationName: "Example", placement: .relative(.leftHalf))
        for (gap, edge) in [(CGFloat(0), CGFloat(18)), (12, 0), (8, 20)] {
            func placed(_ item: WindowRoomItem) throws -> CGRect {
                try #require(WindowRoomEngine.resolvePlacement(for: item, screens: screens, gap: gap, screenGap: edge)).frame
            }
            item.usesPreferredGap = true
            item.placement = .preset(.maximize)
            #expect(try placed(item) == laptopPrimary.visibleFrame)
            item.placement = .relative(.leftHalf)
            let left = try placed(item)
            #expect(left.minX == edge && left.minY == 25 + edge)
            item.placement = .preset(.leftHalf)
            #expect(try placed(item) == left)
            item.placement = .preset(.rightHalf)
            let right = try placed(item)
            #expect(right.minX - left.maxX == gap && right.maxX == 1440 - edge)
            let move = try #require(WindowTilingEngine.placement(for: .init(
                command: .nextDisplay, windowFrame: left, screens: screens.map(\.tilingScreen),
                gap: gap, screenGap: edge, lastTileCommand: .leftHalf)))
            item.display = .display(id: 2, localizedName: nil, orderedIndex: 1)
            item.placement = .preset(.leftHalf)
            #expect(try placed(item) == move.frame)
            item.display = .primary
            item.usesPreferredGap = false
            #expect(try placed(item) == CGRect(x: 0, y: 25, width: 720, height: 875))
        }
    }

    @Test func roomSearchIncludesAppsAndExcludesDisabledRooms() {
        let item = WindowRoomItem(bundleIdentifier: "example.app", applicationName: "Example")
        let room = WindowRoom(name: "Design", items: [item])
        let disabled = WindowRoom(name: "Example", items: [item], isEnabled: false)
        #expect(WindowRoomMatcher.match(query: "example", in: [room, disabled]).map(\.room) == [room])
    }

    @Test func itemGapOverridePreservesLegacyRooms() throws {
        let original = WindowRoomItem(bundleIdentifier: "example.app", applicationName: "Example", placement: .relative(.leftHalf))
        var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        legacy.removeValue(forKey: "usesPreferredGap")
        var item = try JSONDecoder().decode(WindowRoomItem.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(item.usesPreferredGap)
        let spaced = try #require(WindowRoomEngine.resolvePlacement(for: item, screens: [laptopPrimary], gap: 12))
        item.usesPreferredGap = false
        let saved = try JSONDecoder().decode(WindowRoomItem.self, from: JSONEncoder().encode(item))
        let flush = try #require(WindowRoomEngine.resolvePlacement(for: saved, screens: [laptopPrimary], gap: 12))
        #expect(flush.frame.minX == 0)
        #expect(spaced.frame.minX > flush.frame.minX)
    }

    // MARK: - Normalized Relative Coordinates & Cross-Resolution Mapping

    @Test func relativeCoordinatesRoundTripAcrossDifferentResolutions() {
        // Capture a right-half window on 1440x900 laptop visible frame
        let sourceFrame = CGRect(x: 720, y: 25, width: 720, height: 875)
        let normalized = WindowRoomEngine.normalize(frame: sourceFrame, on: laptopPrimary)
        #expect(abs(normalized.x - 0.5) < 0.001)
        #expect(abs(normalized.y - 0.0) < 0.001)
        #expect(abs(normalized.width - 0.5) < 0.001)
        #expect(abs(normalized.height - 1.0) < 0.001)

        // Restore onto a 2560x1440 external display (visibleFrame width 2560, height 1415)
        let item = WindowRoomItem(
            bundleIdentifier: "com.apple.Safari",
            applicationName: "Safari",
            display: .display(id: studioExternal.id, localizedName: studioExternal.localizedName, orderedIndex: 1),
            placement: .relative(normalized)
        )
        let placement = WindowRoomEngine.resolvePlacement(
            for: item,
            screens: [laptopPrimary, studioExternal],
            gap: 0
        )!
        #expect(!placement.fellBackToPrimary)
        #expect(placement.screen.id == studioExternal.id)
        #expect(placement.frame == CGRect(x: 1440 + 1280, y: -275, width: 1280, height: 1415))

        // Restore onto a negative-origin external display
        let negItem = WindowRoomItem(
            bundleIdentifier: "com.apple.Terminal",
            applicationName: "Terminal",
            display: .display(id: leftNegativeExternal.id, localizedName: leftNegativeExternal.localizedName, orderedIndex: 0),
            placement: .relative(WindowRoomNormalizedRect(x: 0.25, y: 0.2, width: 0.5, height: 0.6))
        )
        let negPlacement = WindowRoomEngine.resolvePlacement(
            for: negItem,
            screens: [laptopPrimary, leftNegativeExternal],
            gap: 0
        )!
        #expect(negPlacement.screen.id == leftNegativeExternal.id)
        #expect(negPlacement.frame.minX >= leftNegativeExternal.visibleFrame.minX)
        #expect(negPlacement.frame.maxX <= leftNegativeExternal.visibleFrame.maxX)
        #expect(negPlacement.frame.minY >= leftNegativeExternal.visibleFrame.minY)
        #expect(negPlacement.frame.maxY <= leftNegativeExternal.visibleFrame.maxY)
        #expect(abs(negPlacement.frame.width - 960) <= 1)
        #expect(abs(negPlacement.frame.height - 633) <= 1)
    }

    @Test func malformedNormalizedRectsClampSafelyInsideVisibleBounds() {
        let wild = WindowRoomNormalizedRect(x: -5, y: .nan, width: 99, height: -2).clamped()
        #expect(wild.x >= 0 && wild.x <= 1)
        #expect(wild.y >= 0 && wild.y <= 1)
        #expect(wild.width >= WindowRoomNormalizedRect.minimumExtent && wild.width <= 1)
        #expect(wild.height >= WindowRoomNormalizedRect.minimumExtent && wild.height <= 1)
        #expect(wild.x + wild.width <= 1.0001)
        #expect(wild.y + wild.height <= 1.0001)
    }

    // MARK: - Window Gap Application

    @Test func relativeAndPresetPlacementsRespectWindowGap() {
        let gap: CGFloat = 12
        let leftRelative = WindowRoomItem(
            bundleIdentifier: "com.apple.dt.Xcode",
            applicationName: "Xcode",
            display: .primary,
            placement: .relative(.leftHalf)
        )
        let rightRelative = WindowRoomItem(
            bundleIdentifier: "com.apple.Safari",
            applicationName: "Safari",
            display: .primary,
            placement: .relative(.rightHalf)
        )

        let leftPlaced = WindowRoomEngine.resolvePlacement(for: leftRelative, screens: [laptopPrimary], gap: gap)!
        let rightPlaced = WindowRoomEngine.resolvePlacement(for: rightRelative, screens: [laptopPrimary], gap: gap)!

        #expect(leftPlaced.frame.minX == laptopPrimary.visibleFrame.minX + gap)
        #expect(rightPlaced.frame.maxX == laptopPrimary.visibleFrame.maxX - gap)
        #expect(rightPlaced.frame.minX - leftPlaced.frame.maxX == gap)
        #expect(leftPlaced.frame.minY == laptopPrimary.visibleFrame.minY + gap)
        #expect(leftPlaced.frame.maxY == laptopPrimary.visibleFrame.maxY - gap)

        // Preset placement matches WindowTilingEngine directly
        let presetItem = WindowRoomItem(
            bundleIdentifier: "com.apple.Terminal",
            applicationName: "Terminal",
            display: .primary,
            placement: .preset(.topRightQuarter)
        )
        let presetPlaced = WindowRoomEngine.resolvePlacement(for: presetItem, screens: [laptopPrimary], gap: gap)!
        let directTiling = WindowTilingEngine.placement(for: .init(
            command: .topRightQuarter,
            windowFrame: CGRect(x: 100, y: 100, width: 600, height: 400),
            screens: [laptopPrimary.tilingScreen],
            gap: gap
        ))!
        #expect(presetPlaced.frame == directTiling.frame)
    }

    // MARK: - Multi-Display Resolution & Primary Fallback

    @Test func disconnectedExternalDisplayFallsBackGracefullyToPrimary() {
        let externalItem = WindowRoomItem(
            bundleIdentifier: "com.apple.Safari",
            applicationName: "Safari",
            display: .display(id: studioExternal.id, localizedName: studioExternal.localizedName, orderedIndex: 1),
            placement: .preset(.leftHalf)
        )

        // External display disconnected -> only primary remains
        let fallback = WindowRoomEngine.resolvePlacement(
            for: externalItem,
            screens: [laptopPrimary],
            gap: 8
        )!
        #expect(fallback.fellBackToPrimary)
        #expect(fallback.screen.id == laptopPrimary.id)
        #expect(laptopPrimary.visibleFrame.contains(fallback.frame))

        // Reconnected with new CGDirectDisplayID but matching unique localizedName -> resolves without fallback
        let reconnectedExternal = WindowRoomScreen(
            id: 99,
            frame: studioExternal.frame,
            visibleFrame: studioExternal.visibleFrame,
            isPrimary: false,
            localizedName: "Studio Display"
        )
        let reconnected = WindowRoomEngine.resolvePlacement(
            for: externalItem,
            screens: [laptopPrimary, reconnectedExternal],
            gap: 0
        )!
        #expect(!reconnected.fellBackToPrimary)
        #expect(reconnected.screen.id == 99)
        #expect(reconnectedExternal.visibleFrame.contains(reconnected.frame))
    }

    // MARK: - Duplicate App Multi-Window Matching

    @Test func duplicateAppItemsMatchDistinctWindowsByTitleHintThenIndex() {
        let itemDocs = WindowRoomItem(
            bundleIdentifier: "com.google.Chrome",
            applicationName: "Google Chrome",
            windowTitleHint: "Swift Documentation",
            windowIndex: 0,
            display: .primary,
            placement: .preset(.leftHalf)
        )
        let itemPR = WindowRoomItem(
            bundleIdentifier: "com.google.Chrome",
            applicationName: "Google Chrome",
            windowTitleHint: "Pull Request #58",
            windowIndex: 1,
            display: .primary,
            placement: .preset(.rightHalf)
        )
        let itemExtra = WindowRoomItem(
            bundleIdentifier: "com.google.Chrome",
            applicationName: "Google Chrome",
            windowTitleHint: nil,
            windowIndex: 2,
            display: .primary,
            placement: .preset(.bottomRightQuarter)
        )

        let winA = WindowRoomLiveWindow(windowID: "w-pr", title: "Niall-Young/Asky - Pull Request #58", frame: CGRect(x: 0, y: 25, width: 800, height: 600))
        let winB = WindowRoomLiveWindow(windowID: "w-docs", title: "Swift Documentation", frame: CGRect(x: 100, y: 50, width: 800, height: 600))

        let matched = WindowRoomEngine.matchWindows(items: [itemDocs, itemPR, itemExtra], candidates: [winA, winB])
        #expect(matched[itemDocs.id]?.windowID == "w-docs")
        #expect(matched[itemPR.id]?.windowID == "w-pr")
        // Third item must NOT reuse an already-claimed window
        #expect(matched[itemExtra.id] == nil)
    }

    // MARK: - Orchestration State Machine

    @Test @MainActor func restoresDistinctWindowsWhenTheSecondAppearsAfterLaunch() async throws {
        let screen = laptopPrimary
        let specs: [(String, WindowTilingCommandID)] = [("Docs", .leftHalf), ("Code", .rightHalf)]
        let items = specs.enumerated().map { index, spec in
            WindowRoomItem(bundleIdentifier: "test.editor", applicationName: "Editor",
                           windowTitleHint: spec.0, windowIndex: index, placement: .preset(spec.1))
        }
        let saved = try JSONEncoder().encode(WindowRoom(name: "Split", items: items))
        let room = try JSONDecoder().decode(WindowRoom.self, from: saved)
        let docs = WindowRoomLiveWindow(windowID: "docs", title: "Docs", frame: screen.visibleFrame)
        let code = WindowRoomLiveWindow(windowID: "code", title: "Code", frame: screen.visibleFrame)
        var polls = 0
        var writes: [String: CGRect] = [:]
        let runtime = WindowRoomRuntime(
            isAccessibilityTrusted: { true }, connectedScreens: { [screen] }, isAppRunning: { _ in false },
            launchApp: { _, _ in true },
            windowsForApp: { _ in
                polls += 1
                return polls < 3 ? [code] : [code, docs]
            },
            prepareWindow: { _, _ in },
            writeWindowFrame: { _, id, target, current, resize in
                #expect(resize)
                #expect(!target.matches(current, canResize: resize))
                #expect(target.matches(target.frame, canResize: resize))
                #expect(writes.updateValue(target.frame, forKey: id) == nil)
                return true
            },
            hideOtherApps: { _ in 0 }, sleep: { _ in }
        )
        let result = try await WindowRoomOrchestrator(runtime: runtime).restore(room, options: .init(gap: 8, screenGap: 18))
        #expect(result.placedCount == 2)
        let left = try #require(writes["docs"])
        let right = try #require(writes["code"])
        #expect(left.minX == 18 && right.maxX == 1422 && right.minX - left.maxX == 8)
        for (index, rect) in [left, right].enumerated() {
            let preview = try #require(WindowRoomEngine.resolvePlacement(for: room.items[index], screens: [screen],
                                                                         gap: 8, screenGap: 18))
            #expect(preview.frame == rect)
            let fixed = preview.anchor.place(CGSize(width: 300, height: 400), in: rect)
            #expect(preview.matches(WindowTilingEngine.rounded(fixed), canResize: false))
        }
    }

    @Test @MainActor func orchestratorThrowsAccessibilityWhenUntrusted() async {
        let room = WindowRoom(
            name: "Coding",
            items: [WindowRoomItem(bundleIdentifier: "com.apple.Terminal", applicationName: "Terminal")]
        )
        var launched = false
        let runtime = WindowRoomRuntime(
            isAccessibilityTrusted: { false },
            connectedScreens: { [laptopPrimary] },
            isAppRunning: { _ in false },
            launchApp: { _, _ in
                launched = true
                return true
            },
            windowsForApp: { _ in [] },
            prepareWindow: { _, _ in },
            writeWindowFrame: { _, _, _, _, _ in true },
            hideOtherApps: { _ in 0 },
            sleep: { _ in }
        )

        let orchestrator = WindowRoomOrchestrator(runtime: runtime, perAppLaunchTimeout: .milliseconds(50), pollInterval: .milliseconds(5))
        await #expect(throws: WindowSearchError.accessibility) {
            _ = try await orchestrator.restore(room, options: WindowTilingOptions(gap: 0))
        }
        #expect(!launched)
    }

    @Test @MainActor func orchestratorLaunchesMissingAppsHandlesTimeoutFullScreenAndDegradation() async throws {
        let ideItem = WindowRoomItem(
            bundleIdentifier: "com.apple.dt.Xcode",
            applicationName: "Xcode",
            display: .primary,
            placement: .preset(.leftHalf)
        )
        let browserItem = WindowRoomItem(
            bundleIdentifier: "com.apple.Safari",
            applicationName: "Safari",
            display: .display(id: studioExternal.id, localizedName: studioExternal.localizedName, orderedIndex: 1),
            placement: .preset(.rightHalf)
        )
        let slowAppItem = WindowRoomItem(
            bundleIdentifier: "com.example.SlowApp",
            applicationName: "SlowApp",
            display: .primary,
            placement: .preset(.bottomRightQuarter)
        )
        let fullScreenItem = WindowRoomItem(
            bundleIdentifier: "com.example.VideoPlayer",
            applicationName: "VideoPlayer",
            display: .primary,
            placement: .preset(.maximize)
        )
        let fixedSizeItem = WindowRoomItem(
            bundleIdentifier: "com.apple.calculator",
            applicationName: "Calculator",
            display: .primary,
            placement: .preset(.topRightQuarter)
        )

        let room = WindowRoom(
            name: "Work",
            items: [ideItem, browserItem, slowAppItem, fullScreenItem, fixedSizeItem],
            autoLaunchMissingApps: true,
            hideOtherWindows: true
        )

        var running: Set<String> = [
            "com.apple.dt.Xcode",
            "com.example.VideoPlayer",
            "com.apple.calculator",
        ]
        var safariPolls = 0
        var writtenCanResize: [String: Bool] = [:]
        var hiddenKeptBundles: Set<String>?

        let runtime = WindowRoomRuntime(
            isAccessibilityTrusted: { true },
            connectedScreens: { [laptopPrimary] }, // studioExternal is disconnected -> browser falls back to primary
            isAppRunning: { running.contains($0) },
            launchApp: { bundleID, _ in
                running.insert(bundleID)
                return true
            },
            windowsForApp: { bundleID in
                switch bundleID {
                case "com.apple.dt.Xcode":
                    return [WindowRoomLiveWindow(windowID: "xcode-1", title: "Asky", frame: CGRect(x: 0, y: 25, width: 600, height: 600))]
                case "com.apple.Safari":
                    safariPolls += 1
                    // Appears on second poll after launch
                    guard safariPolls >= 2 else { return [] }
                    return [WindowRoomLiveWindow(windowID: "safari-1", title: "Docs", frame: CGRect(x: 50, y: 50, width: 800, height: 600))]
                case "com.example.SlowApp":
                    // Never produces a window -> should hit perAppLaunchTimeout gracefully
                    return []
                case "com.example.VideoPlayer":
                    return [WindowRoomLiveWindow(windowID: "vid-1", title: "Movie", frame: laptopPrimary.frame, isFullScreen: true)]
                case "com.apple.calculator":
                    return [WindowRoomLiveWindow(windowID: "calc-1", title: "Calculator", frame: CGRect(x: 0, y: 25, width: 240, height: 320), canMove: true, canResize: false)]
                default:
                    return []
                }
            },
            prepareWindow: { _, _ in },
            writeWindowFrame: { bundleID, _, _, _, canResize in
                writtenCanResize[bundleID] = canResize
                return true
            },
            hideOtherApps: { kept in
                hiddenKeptBundles = kept
                return 2
            },
            sleep: { _ in
                try await Task.sleep(for: .milliseconds(5))
            }
        )

        let orchestrator = WindowRoomOrchestrator(
            runtime: runtime,
            perAppLaunchTimeout: .milliseconds(40),
            pollInterval: .milliseconds(5)
        )
        let report = try await orchestrator.restore(room, options: WindowTilingOptions(gap: 8))

        #expect(report.results.count == 5)
        #expect(report.results[0].outcome == .placed(fellBackToPrimary: false))
        #expect(report.results[1].outcome == .launchedAndPlaced(fellBackToPrimary: true))
        #expect(report.results[2].outcome == .skippedUnavailable)
        #expect(report.results[3].outcome == .skippedFullScreen)
        #expect(report.results[4].outcome == .degradedNotResizable(fellBackToPrimary: false))

        #expect(report.placedCount == 3)
        #expect(report.launchedCount == 1)
        #expect(report.primaryFallbackCount == 1)
        #expect(report.degradedCount == 1)
        #expect(report.skippedFullScreenCount == 1)
        #expect(report.skippedUnavailableCount == 1)
        #expect(report.hiddenOtherAppCount == 2)
        #expect(writtenCanResize["com.apple.calculator"] == false)
        #expect(writtenCanResize["com.example.VideoPlayer"] == nil)
        #expect(hiddenKeptBundles?.contains("com.apple.dt.Xcode") == true)
    }

    @Test @MainActor func orchestratorSkipsMissingAppsAndKeepsOtherAppsWhenDisabled() async throws {
        let missingItem = WindowRoomItem(bundleIdentifier: "com.apple.Notes", applicationName: "Notes")
        let room = WindowRoom(
            name: "Minimal",
            items: [missingItem],
            autoLaunchMissingApps: false,
            hideOtherWindows: false
        )

        var launchCalled = false
        var hideCalled = false
        let runtime = WindowRoomRuntime(
            isAccessibilityTrusted: { true },
            connectedScreens: { [laptopPrimary] },
            isAppRunning: { _ in false },
            launchApp: { _, _ in
                launchCalled = true
                return true
            },
            windowsForApp: { _ in [] },
            prepareWindow: { _, _ in },
            writeWindowFrame: { _, _, _, _, _ in true },
            hideOtherApps: { _ in
                hideCalled = true
                return 0
            },
            sleep: { _ in }
        )

        let orchestrator = WindowRoomOrchestrator(runtime: runtime)
        let report = try await orchestrator.restore(room, options: WindowTilingOptions(gap: 0))

        #expect(!launchCalled)
        #expect(!hideCalled)
        #expect(report.skippedNotRunningCount == 1)
        #expect(report.placedCount == 0)
    }

    // MARK: - Persistence & Search Matching

    @Test func codableRoundTripAndBackwardCompatibility() throws {
        let room = WindowRoom(
            name: "Coding",
            iconSymbol: "terminal",
            items: [
                WindowRoomItem(
                    bundleIdentifier: "com.apple.dt.Xcode",
                    applicationName: "Xcode",
                    windowTitleHint: "Asky.xcodeproj",
                    windowIndex: 0,
                    display: .display(id: 2, localizedName: "Studio Display", orderedIndex: 1),
                    placement: .relative(WindowRoomNormalizedRect(x: 0, y: 0, width: 0.6, height: 1))
                ),
                WindowRoomItem(
                    bundleIdentifier: "com.apple.Safari",
                    applicationName: "Safari",
                    display: .primary,
                    placement: .preset(.lastThird)
                ),
            ],
            autoLaunchMissingApps: true,
            hideOtherWindows: false,
            hotKey: WindowShortcutSpec(code: UInt32(kVK_ANSI_1), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥ 1")
        )

        let data = try JSONEncoder().encode(room)
        let decoded = try JSONDecoder().decode(WindowRoom.self, from: data)
        #expect(decoded == room)

        // Minimal legacy-style JSON fills safe defaults without failing decode
        let minimalJSON = Data(#"{"name":"写作","items":[{"bundleIdentifier":"com.apple.Notes","applicationName":"Notes"}]}"#.utf8)
        let minimal = try JSONDecoder().decode(WindowRoom.self, from: minimalJSON)
        #expect(minimal.name == "写作")
        #expect(minimal.autoLaunchMissingApps == true)
        #expect(minimal.hideOtherWindows == false)
        #expect(minimal.iconSymbol == WindowRoom.defaultIconSymbol)
        #expect(minimal.items.count == 1)
        #expect(minimal.items[0].display == .primary)
    }

    @Test func roomKeywordSurvivesEditingAndTakesPriorityOverName() throws {
        let room = WindowRoom(name: "Coding", keyword: "dev")
        let decoded = try JSONDecoder().decode(WindowRoom.self, from: JSONEncoder().encode(room))
        let matches = WindowRoomMatcher.match(query: "DEV", in: [WindowRoom(name: "Dev"), decoded])
        #expect(matches.first?.room.id == room.id)
        #expect(WindowRoomMatcher.match(query: "de", in: [decoded]).isEmpty)
    }

    @Test func matcherFindsRoomsByExactNamePinyinAndDiscoveryKeywords() {
        let rooms = [
            WindowRoom(name: "Coding", items: []),
            WindowRoom(name: "写作调研", items: []),
        ]

        let exact = WindowRoomMatcher.match(query: "coding", in: rooms)
        #expect(exact.first?.room.name == "Coding")
        #expect(exact.first?.score == 115)

        let pinyinFull = WindowRoomMatcher.match(query: "xiezuo", in: rooms)
        #expect(pinyinFull.map(\.room.name) == ["写作调研"])

        let pinyinInitials = WindowRoomMatcher.match(query: "xzdy", in: rooms)
        #expect(pinyinInitials.map(\.room.name) == ["写作调研"])

        let discovery = WindowRoomMatcher.match(query: "room", in: rooms)
        #expect(discovery.count == 2)

        #expect(WindowRoomMatcher.matchesCaptureCommand("room"))
        #expect(WindowRoomMatcher.matchesCaptureCommand("捕获场景"))
        #expect(WindowRoomMatcher.matchesCaptureCommand("xinjianchangjing"))
    }
}

import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import ToolService

struct WindowTilingTests {
    private let mainScreen = WindowTilingEngine.Screen(
        id: 1,
        frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875)
    )

    private let rightScreen = WindowTilingEngine.Screen(
        id: 2,
        frame: CGRect(x: 1440, y: -180, width: 1920, height: 1080),
        visibleFrame: CGRect(x: 1440, y: -155, width: 1920, height: 1055)
    )

    private let leftNegativeScreen = WindowTilingEngine.Screen(
        id: 3,
        frame: CGRect(x: -1280, y: 0, width: 1280, height: 800),
        visibleFrame: CGRect(x: -1280, y: 25, width: 1280, height: 775)
    )

    @Test func lockedWidthUsesActualSizeOnBothSidesOfTile() {
        let bounds = CGRect(x: -2800, y: 25, width: 2800, height: 900)
        for width in [CGFloat(700), 1400] {
            for (axis, x) in [(WindowTilingAnchor.Axis.min, bounds.minX), (.max, bounds.maxX - 800)] {
                let anchor = WindowTilingAnchor(horizontal: axis, vertical: .center)
                let slot = CGRect(x: axis == .min ? bounds.minX : -width, y: 25, width: width, height: 900)
                let result = anchor.fitted(CGSize(width: 800, height: 900), in: slot, bounds: bounds)
                #expect(result == CGRect(x: x, y: 25, width: 800, height: 900))
                #expect(anchor.fitted(result.size, in: slot, bounds: bounds) == result)
            }
        }
        #expect(WindowTilingAnchor.centered.fitted(CGSize(width: 800, height: 900),
                                                  in: bounds, bounds: bounds).midX == bounds.midX)
    }

    // MARK: - Catalog & Presets

    @Test func catalogCoversAllCommandIDsInGroupOrder() {
        #expect(WindowTilingCatalog.all.count == WindowTilingCommandID.allCases.count)
        let groupedIDs = WindowTilingCatalog.grouped().flatMap { $0.commands.map(\.id) }
        #expect(groupedIDs == WindowTilingCommandID.allCases)
        for cmd in WindowTilingCatalog.all {
            #expect(!cmd.titleKey.isEmpty)
            #expect(!cmd.englishTitle.isEmpty)
            #expect(!cmd.sfSymbol.isEmpty)
            #expect(!cmd.titleKey.hasSuffix("。"))
        }
    }

    @Test func shortcutPresetsHaveUniqueKeysAndCommandingModifiers() {
        let commandingMask = UInt32(controlKey | optionKey | cmdKey)
        for preset in WindowShortcutPreset.allCases {
            var seen: Set<String> = []
            #expect(!preset.bindings.isEmpty)
            for (cmd, spec) in preset.bindings {
                #expect((spec.modifiers & commandingMask) != 0, "Preset \(preset.rawValue) command \(cmd.rawValue) lacks modifier")
                let key = "\(spec.code):\(spec.modifiers)"
                #expect(seen.insert(key).inserted, "Duplicate shortcut \(spec.label) in preset \(preset.rawValue)")
            }
            #expect(WindowShortcutPreset.matching(preset.bindings) == preset)
        }
    }

    @Test func presetPlanTracksAssignmentsDisplacedAndOverwritten() {
        let initial: [WindowTilingCommandID: WindowShortcutSpec] = [
            .leftHalf: WindowShortcutSpec(code: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥ A"),
            // Holds Rectangle's rightHalf key on a command outside Rectangle's preset
            .moveLeft: WindowShortcutSpec(code: UInt32(kVK_RightArrow), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥ →"),
            // Unrelated command outside preset with non-conflicting key
            .toggleFullscreen: WindowShortcutSpec(code: UInt32(kVK_ANSI_M), modifiers: UInt32(controlKey | optionKey | shiftKey), label: "⌃⌥⇧ M"),
        ]
        let plan = WindowShortcutPresetPlan(preset: .rectangle, current: initial)
        #expect(plan.assignments.count == WindowShortcutPreset.rectangle.bindings.count)
        #expect(plan.displaced == [.moveLeft])
        #expect(plan.overwritten == [.leftHalf, .moveLeft])
        #expect(!plan.overwritten.contains(.toggleFullscreen))

        // Repeat apply after applying preset produces empty diff
        let repeatPlan = WindowShortcutPresetPlan(preset: .rectangle, current: WindowShortcutPreset.rectangle.bindings)
        #expect(repeatPlan.assignments.isEmpty)
        #expect(repeatPlan.displaced.isEmpty)
        #expect(repeatPlan.overwritten.isEmpty)
    }

    @Test func blockedPresetKeysProtectPriorBindingsAndReassignmentChains() {
        let bindings = WindowShortcutPreset.rectangle.bindings
        let current: [WindowTilingCommandID: WindowShortcutSpec] = [
            .leftHalf: bindings[.rightHalf]!, .rightHalf: bindings[.topHalf]!,
            .moveLeft: bindings[.leftHalf]!, .moveRight: bindings[.bottomHalf]!
        ]
        let plan = WindowShortcutPresetPlan(preset: .rectangle, current: current, conflicts: { id, _ in id == .leftHalf })
        #expect(plan.skipped == [.leftHalf, .rightHalf, .topHalf])
        #expect(plan.assignments.count == bindings.count - 3)
        #expect(plan.displaced == [.moveRight])
        #expect(plan.overwritten == [.moveRight])

        let swap = WindowShortcutPresetPlan(preset: .rectangle, current: [
            .leftHalf: bindings[.rightHalf]!, .rightHalf: bindings[.leftHalf]!
        ])
        #expect(swap.skipped.isEmpty)
        #expect(swap.assignments == bindings)
        #expect(swap.displaced.isEmpty)
    }

    // MARK: - Fractional Tiles & Gaps

    @Test func maximizeIgnoresScreenMarginWhileTilesKeepBothGapsOnEitherDisplay() throws {
        let geometry = AXDisplayGeometry(anchorHeight: 956)
        let laptop = WindowTilingEngine.Screen(id: 1,
            frame: geometry.flip(CGRect(x: 0, y: 0, width: 1470, height: 956)),
            visibleFrame: geometry.flip(CGRect(x: 0, y: 106, width: 1470, height: 817)))
        let external = WindowTilingEngine.Screen(id: 2,
            frame: geometry.flip(CGRect(x: -2560, y: 0, width: 2560, height: 1440)),
            visibleFrame: geometry.flip(CGRect(x: -2560, y: 0, width: 2560, height: 1410)))
        let unobstructed = WindowTilingEngine.Screen(id: 2, frame: external.frame, visibleFrame: external.frame)
        #expect(laptop.visibleFrame == CGRect(x: 0, y: 33, width: 1470, height: 817))
        #expect(external.frame.minY == -484)
        #expect(external.visibleFrame == CGRect(x: -2560, y: -454, width: 2560, height: 1410))

        for (screen, other) in [(laptop, external), (external, laptop), (unobstructed, laptop), (laptop, unobstructed)] {
            let visible = screen.visibleFrame
            let screens = [screen, other]
            func place(_ command: WindowTilingCommandID) throws -> CGRect {
                try #require(WindowTilingEngine.placement(for: .init(
                    command: command, windowFrame: visible.insetBy(dx: 200, dy: 100),
                    screens: screens, gap: 12, screenGap: 4))).frame
            }
            let maximum = try place(.maximize)
            #expect(maximum.minX - visible.minX == 0.0)
            #expect(maximum.minY - visible.minY == 0.0)
            #expect(maximum.maxX - visible.maxX == 0.0)
            #expect(maximum.maxY - visible.maxY == 0.0)
            let moved = try #require(WindowTilingEngine.placement(for: .init(
                command: .nextDisplay, windowFrame: maximum, screens: screens,
                gap: 12, screenGap: 4, lastTileCommand: .maximize)))
            #expect(moved.frame == other.visibleFrame && moved.tile == .maximize)

            let left = try place(.leftHalf), right = try place(.rightHalf)
            #expect(left.minX == visible.minX + 4 && right.maxX == visible.maxX - 4)
            #expect(left.maxX == visible.midX - 6 && right.minX == visible.midX + 6)
            for half in [left, right] {
                #expect(half.minY == visible.minY + 4 && half.maxY == visible.maxY - 4)
            }
            #expect(try place(.topLeftQuarter).minX == visible.minX + 4)
            #expect(try place(.lastThird).maxX == visible.maxX - 4)
        }
    }

    @Test func halvesAndQuartersMeetCleanlyWithZeroAndPositiveGap() {
        let initial = CGRect(x: 100, y: 100, width: 600, height: 500)

        let left0 = WindowTilingEngine.placement(for: .init(command: .leftHalf, windowFrame: initial, screens: [mainScreen], gap: 0))!
        let right0 = WindowTilingEngine.placement(for: .init(command: .rightHalf, windowFrame: initial, screens: [mainScreen], gap: 0))!
        #expect(left0.frame == CGRect(x: 0, y: 25, width: 720, height: 875))
        #expect(right0.frame == CGRect(x: 720, y: 25, width: 720, height: 875))
        #expect(left0.frame.maxX == right0.frame.minX)

        let gap: CGFloat = 12
        let leftG = WindowTilingEngine.placement(for: .init(command: .leftHalf, windowFrame: initial, screens: [mainScreen], gap: gap))!
        let rightG = WindowTilingEngine.placement(for: .init(command: .rightHalf, windowFrame: initial, screens: [mainScreen], gap: gap))!
        #expect(leftG.frame.minX == mainScreen.visibleFrame.minX + gap)
        #expect(rightG.frame.maxX == mainScreen.visibleFrame.maxX - gap)
        #expect(rightG.frame.minX - leftG.frame.maxX == gap)

        let tl = WindowTilingEngine.placement(for: .init(command: .topLeftQuarter, windowFrame: initial, screens: [mainScreen], gap: gap))!
        let br = WindowTilingEngine.placement(for: .init(command: .bottomRightQuarter, windowFrame: initial, screens: [mainScreen], gap: gap))!
        #expect(tl.frame.minX == mainScreen.visibleFrame.minX + gap)
        #expect(tl.frame.minY == mainScreen.visibleFrame.minY + gap)
        #expect(br.frame.maxX == mainScreen.visibleFrame.maxX - gap)
        #expect(br.frame.maxY == mainScreen.visibleFrame.maxY - gap)
        #expect(br.frame.minX - tl.frame.maxX == gap)
        #expect(br.frame.minY - tl.frame.maxY == gap)
    }

    @Test func thirdsAndFourthsTileWithoutOverlap() {
        let initial = CGRect(x: 50, y: 50, width: 600, height: 500)
        let first = WindowTilingEngine.placement(for: .init(command: .firstThird, windowFrame: initial, screens: [mainScreen]))!
        let center = WindowTilingEngine.placement(for: .init(command: .centerThird, windowFrame: initial, screens: [mainScreen]))!
        let last = WindowTilingEngine.placement(for: .init(command: .lastThird, windowFrame: initial, screens: [mainScreen]))!
        #expect(first.frame.maxX == center.frame.minX)
        #expect(center.frame.maxX == last.frame.minX)
        #expect(first.frame.width + center.frame.width + last.frame.width == mainScreen.visibleFrame.width)

        let f34 = WindowTilingEngine.placement(for: .init(command: .firstThreeFourths, windowFrame: initial, screens: [mainScreen]))!
        let l34 = WindowTilingEngine.placement(for: .init(command: .lastThreeFourths, windowFrame: initial, screens: [mainScreen]))!
        #expect(f34.frame.width == 1080)
        #expect(l34.frame.minX == 360)
        #expect(l34.frame.width == 1080)
    }

    @Test func offOriginAndNegativeCoordinateScreensTileCorrectly() {
        let win = CGRect(x: -900, y: 100, width: 400, height: 300)
        let left = WindowTilingEngine.placement(for: .init(
            command: .leftHalf,
            windowFrame: win,
            screens: [leftNegativeScreen, mainScreen, rightScreen]
        ))!
        #expect(left.screenID == leftNegativeScreen.id)
        #expect(left.frame == CGRect(x: -1280, y: 25, width: 640, height: 775))
    }

    // MARK: - Sizing, Nudging, Edge Moves & Restore

    @Test func oneMaximizeAfterDisplayRoundTripRecoversClippedResize() throws {
        for start in [mainScreen, leftNegativeScreen] {
            let screens = [start, rightScreen]
            var frame = start.visibleFrame.insetBy(dx: 240, dy: 160)
            let original = frame
            var memory = WindowActionMemory<Int>()
            let now = Date()
            for command in [WindowTilingCommandID.nextDisplay, .previousDisplay, .maximize] {
                let host = try #require(WindowTilingEngine.screen(containing: frame, in: screens))
                let length = WindowTilingEngine.cycleLength(for: command, cycle: .displays, screenCount: screens.count)
                let decision = memory.decide(key: 1, command: command, currentFrame: frame,
                    currentScreenID: host.id, cycleLength: length, now: now)
                let placement = try #require(WindowTilingEngine.placement(for: .init(
                    command: command, windowFrame: frame, screens: screens, step: decision.step, cycle: .displays,
                    originScreenID: decision.originScreenID, restoreFrame: decision.restoreFrame,
                    lastTileCommand: decision.lastTileCommand)))
                let destination = command == .nextDisplay ? rightScreen : start
                #expect(placement.screenID == destination.id)
                let visible = destination.visibleFrame
                var writes: [String] = []
                var sizes = 0
                let result = AXWindowHelper.writeResizableFrame(placement.frame, current: frame,
                    bounds: visible, anchor: placement.anchor,
                    setPosition: { writes.append("position"); frame.origin = $0; return true },
                    setSize: { requested in
                        writes.append("size")
                        sizes += 1
                        frame.size = requested
                        if command == .maximize && sizes == 1 {
                            // A successful AX write can leave 10 pt missing on both axes.
                            frame.size.width -= 10
                            frame.size.height -= 10
                        }
                        return true
                    }, readFrame: { frame })
                let actual = try #require(result)
                #expect(actual == frame)
                if command == .maximize {
                    #expect(decision.step == 0 && decision.restoreFrame == original)
                    #expect(placement.tile == .maximize && placement.frame == visible)
                    #expect(writes == ["position", "size", "size"])
                    #expect(actual.minX - visible.minX == 0.0)
                    #expect(actual.minY - visible.minY == 0.0)
                    #expect(actual.maxX - visible.maxX == 0.0)
                    #expect(actual.maxY - visible.maxY == 0.0)
                }
                memory.commit(key: 1, command: command, tile: placement.tile, decision: decision,
                              appliedFrame: actual, screenID: destination.id, now: now)
            }
        }
    }

    @Test func maximizePreservesFractionalVisibleEdgesAndCorrectsResizeDrift() throws {
        let geometry = AXDisplayGeometry(anchorHeight: 900)
        let visible = geometry.flip(CGRect(x: -1600, y: 60.5, width: 1600, height: 965))
        let screen = WindowTilingEngine.Screen(id: 3, frame: CGRect(x: -1600, y: -160, width: 1600, height: 1060),
                                               visibleFrame: visible)
        var frame = visible.insetBy(dx: 50, dy: 50)
        let placement = try #require(WindowTilingEngine.placement(for: .init(
            command: .maximize, windowFrame: frame, screens: [screen])))
        #expect(placement.frame == visible)
        #expect(placement.anchor.fitted(visible.size, in: visible, bounds: visible) == visible)
        var writes: [String] = []
        let result = AXWindowHelper.writeResizableFrame(placement.frame, current: frame,
            bounds: visible, anchor: placement.anchor,
            setPosition: { writes.append("position"); frame.origin = $0; return true },
            setSize: { writes.append("size"); frame.size = $0; frame.origin.y += 1; return true },
            readFrame: { frame })
        #expect(result == visible)
        #expect(writes == ["position", "size", "position"])
    }

    @Test func permanentSizeConstraintStopsAfterOneRetryAndHonorsAnchor() {
        let bounds = mainScreen.visibleFrame
        var frame = bounds.insetBy(dx: 300, dy: 100)
        var attempts = 0
        let result = AXWindowHelper.writeResizableFrame(bounds, current: frame, bounds: bounds,
            anchor: .init(horizontal: .max, vertical: .min),
            setPosition: { frame.origin = $0; return true },
            setSize: { size in
                attempts += 1
                frame.size = CGSize(width: 800, height: size.height)
                return true
            }, readFrame: { frame })
        #expect(attempts == 2)
        #expect(result == CGRect(x: bounds.maxX - 800, y: bounds.minY, width: 800, height: bounds.height))
    }

    @Test func makeLargerAndMakeSmallerRoundTripCleanly() {
        let initial = CGRect(x: 400, y: 200, width: 600, height: 400)
        let larger = WindowTilingEngine.placement(for: .init(command: .makeLarger, windowFrame: initial, screens: [mainScreen]))!
        #expect(larger.frame.width > initial.width)
        #expect(larger.frame.height > initial.height)

        let back = WindowTilingEngine.placement(for: .init(command: .makeSmaller, windowFrame: larger.frame, screens: [mainScreen]))!
        #expect(back.frame == initial)
    }

    @Test func nudgesAndEdgeMovesDoNotResize() {
        let initial = CGRect(x: 400, y: 200, width: 500, height: 300)
        let movedLeft = WindowTilingEngine.placement(for: .init(command: .moveLeft, windowFrame: initial, screens: [mainScreen]))!
        #expect(!movedLeft.resizes)
        #expect(movedLeft.frame.size == initial.size)
        #expect(movedLeft.frame.minX < initial.minX)

        let rightEdge = WindowTilingEngine.placement(for: .init(command: .moveToRightEdge, windowFrame: initial, screens: [mainScreen], gap: 10))!
        #expect(!rightEdge.resizes)
        #expect(rightEdge.frame.size == initial.size)
        #expect(rightEdge.frame.maxX == mainScreen.visibleFrame.maxX - 10)

        let centered = WindowTilingEngine.placement(for: .init(command: .center, windowFrame: initial, screens: [mainScreen]))!
        #expect(!centered.resizes)
        #expect(centered.frame.size == initial.size)
        #expect(abs(centered.frame.midX - mainScreen.visibleFrame.midX) <= 1)
        #expect(abs(centered.frame.midY - mainScreen.visibleFrame.midY) <= 1)
    }

    @Test func reasonableSizeCapsOnLargeDisplay() {
        let fiveK = WindowTilingEngine.Screen(
            id: 9,
            frame: CGRect(x: 0, y: 0, width: 5120, height: 2880),
            visibleFrame: CGRect(x: 0, y: 25, width: 5120, height: 2855)
        )
        let placement = WindowTilingEngine.placement(for: .init(
            command: .reasonableSize,
            windowFrame: CGRect(x: 100, y: 100, width: 400, height: 400),
            screens: [fiveK]
        ))!
        #expect(placement.frame.width <= 1025)
        #expect(placement.frame.height <= 900)
    }

    // MARK: - Repeat Cycling

    @Test func sizeCycleStepsThroughHalfThirdTwoThirds() {
        let initial = CGRect(x: 200, y: 200, width: 500, height: 400)
        let step0 = WindowTilingEngine.placement(for: .init(command: .leftHalf, windowFrame: initial, screens: [mainScreen], step: 0, cycle: .sizes))!
        let step1 = WindowTilingEngine.placement(for: .init(command: .leftHalf, windowFrame: step0.frame, screens: [mainScreen], step: 1, cycle: .sizes))!
        let step2 = WindowTilingEngine.placement(for: .init(command: .leftHalf, windowFrame: step1.frame, screens: [mainScreen], step: 2, cycle: .sizes))!
        #expect(step0.frame.width == 720)
        #expect(step1.frame.width == 480)
        #expect(step2.frame.width == 960)
        #expect(step0.tile == .leftHalf)
        #expect(step1.tile == .firstThird)
        #expect(step2.tile == .firstTwoThirds)
    }

    @Test func displayCycleVisitsEveryHalfSlotAcrossTwoDisplays() {
        let screens = [mainScreen, rightScreen]
        let initial = CGRect(x: 100, y: 100, width: 500, height: 400)
        var visited: [(Int, WindowTilingCommandID?)] = []
        var current = initial
        for step in 0..<4 {
            let p = WindowTilingEngine.placement(for: .init(
                command: .rightHalf,
                windowFrame: current,
                screens: screens,
                step: step,
                cycle: .displays,
                originScreenID: mainScreen.id
            ))!
            visited.append((p.screenID, p.tile))
            current = p.frame
        }
        #expect(visited.count == 4)
        #expect(visited[0].0 == mainScreen.id && visited[0].1 == .rightHalf)
        #expect(visited[1].0 == rightScreen.id && visited[1].1 == .leftHalf)
        #expect(visited[2].0 == rightScreen.id && visited[2].1 == .rightHalf)
        #expect(visited[3].0 == mainScreen.id && visited[3].1 == .leftHalf)
    }

    // MARK: - Display Moves & Wrapping

    @Test func displayMoveRederivesTileAndRespectsWrapAndExclusion() {
        let screens = [mainScreen, rightScreen]
        let leftOnMain = WindowTilingEngine.placement(for: .init(command: .leftHalf, windowFrame: CGRect(x: 10, y: 50, width: 500, height: 400), screens: screens))!

        // Moving to next display re-derives leftHalf cleanly on rightScreen
        let moved = WindowTilingEngine.placement(for: .init(
            command: .nextDisplay,
            windowFrame: leftOnMain.frame,
            screens: screens,
            lastTileCommand: leftOnMain.tile,
            wrapsDisplays: true,
            keepsProportions: true
        ))!
        #expect(moved.screenID == rightScreen.id)
        #expect(moved.frame == CGRect(x: 1440, y: -155, width: 960, height: 1055))
        #expect(moved.tile == .leftHalf)

        // When wrapsDisplays == false, moving past the rightmost screen returns nil
        let noWrap = WindowTilingEngine.placement(for: .init(
            command: .nextDisplay,
            windowFrame: moved.frame,
            screens: screens,
            wrapsDisplays: false
        ))
        #expect(noWrap == nil)

        // When destination display is excluded (fullscreen occupied), returns nil
        let excluded = WindowTilingEngine.placement(for: .init(
            command: .nextDisplay,
            windowFrame: leftOnMain.frame,
            screens: screens,
            excludedDisplayIDs: [rightScreen.id]
        ))
        #expect(excluded == nil)

        // When keepsProportions == false, keeps point size on destination display
        let rawWin = CGRect(x: 100, y: 100, width: 500, height: 400)
        let keptSize = WindowTilingEngine.placement(for: .init(
            command: .nextDisplay,
            windowFrame: rawWin,
            screens: screens,
            keepsProportions: false
        ))!
        #expect(keptSize.screenID == rightScreen.id)
        #expect(keptSize.frame.size == rawWin.size)
        #expect(!keptSize.resizes)
    }

    // MARK: - WindowActionMemory

    @Test func actionMemoryTracksCycleRestoreManualDragAndEviction() {
        var memory = WindowActionMemory<String>(capacity: 2)
        let t0 = Date(timeIntervalSince1970: 1000)
        let original = CGRect(x: 100, y: 120, width: 640, height: 480)
        let tiled = CGRect(x: 0, y: 25, width: 720, height: 875)

        // First sight: cannot restore yet
        let d0 = memory.decide(key: "w1", command: .leftHalf, currentFrame: original, currentScreenID: 1, cycleLength: 3, now: t0)
        #expect(d0.step == 0)
        #expect(!d0.canRestore)
        #expect(d0.restoreFrame == original)

        memory.commit(key: "w1", command: .leftHalf, tile: .leftHalf, decision: d0, appliedFrame: tiled, screenID: 1, now: t0)

        // Repeat same command while untouched advances cycle step & preserves original restoreFrame
        let d1 = memory.decide(key: "w1", command: .leftHalf, currentFrame: tiled, currentScreenID: 1, cycleLength: 3, now: t0.addingTimeInterval(1))
        #expect(d1.step == 1)
        #expect(d1.canRestore)
        #expect(d1.restoreFrame == original)
        #expect(d1.lastTileCommand == .leftHalf)

        // Manual drag breaks cycle and resets restoreFrame for a new tile
        let dragged = CGRect(x: 300, y: 200, width: 600, height: 500)
        let dDrag = memory.decide(key: "w1", command: .leftHalf, currentFrame: dragged, currentScreenID: 1, cycleLength: 3, now: t0.addingTimeInterval(2))
        #expect(dDrag.step == 0)
        #expect(dDrag.restoreFrame == dragged)
        #expect(dDrag.lastTileCommand == nil)

        // Restore after manual drag still recalls original restoreFrame
        let dRestore = memory.decide(key: "w1", command: .restore, currentFrame: dragged, currentScreenID: 1, cycleLength: 1, now: t0.addingTimeInterval(2))
        #expect(dRestore.canRestore)
        #expect(dRestore.restoreFrame == original)

        // LRU eviction at capacity 2
        let d2 = memory.decide(key: "w2", command: .maximize, currentFrame: original, currentScreenID: 1, cycleLength: 1, now: t0)
        memory.commit(key: "w2", command: .maximize, tile: .maximize, decision: d2, appliedFrame: tiled, screenID: 1, now: t0)
        let d3 = memory.decide(key: "w3", command: .maximize, currentFrame: original, currentScreenID: 1, cycleLength: 1, now: t0)
        memory.commit(key: "w3", command: .maximize, tile: .maximize, decision: d3, appliedFrame: tiled, screenID: 1, now: t0)
        #expect(memory.count == 2)
        #expect(memory.record(for: "w1") == nil)
        #expect(memory.record(for: "w2") != nil)
        #expect(memory.record(for: "w3") != nil)
    }

    // MARK: - Fuzz Sweep

    @Test func allCommandsProduceFinitePositiveOnScreenRects() {
        let screens = [leftNegativeScreen, mainScreen, rightScreen]
        let frames = [
            CGRect(x: 100, y: 100, width: 600, height: 400),
            CGRect(x: -1000, y: 50, width: 400, height: 300),
            CGRect(x: 1500, y: 0, width: 800, height: 600),
        ]
        for command in WindowTilingCommandID.allCases where command != .toggleFullscreen && command != .restore {
            for gap in [0, 8, 64, 999] {
                for frame in frames {
                    for cycle in WindowCycleMode.allCases {
                        if let p = WindowTilingEngine.placement(for: .init(
                            command: command,
                            windowFrame: frame,
                            screens: screens,
                            gap: CGFloat(gap),
                            step: 0,
                            cycle: cycle
                        )) {
                            #expect(p.frame.origin.x.isFinite && p.frame.origin.y.isFinite)
                            #expect(p.frame.width > 0 && p.frame.height > 0)
                            let targetScreen = screens.first { $0.id == p.screenID }!
                            #expect(p.frame.minX >= targetScreen.visibleFrame.minX - 1)
                            #expect(p.frame.minY >= targetScreen.visibleFrame.minY - 1)
                            #expect(p.frame.maxX <= targetScreen.visibleFrame.maxX + 1)
                            #expect(p.frame.maxY <= targetScreen.visibleFrame.maxY + 1)
                        }
                    }
                }
            }
        }
    }
}

extension WindowTilingTests {
    @Test func largerFirstAndCornerCycles() throws {
        let screen = WindowTilingEngine.Screen(id: 1, frame: CGRect(x: 0, y: 0, width: 1200, height: 900),
                                               visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 900))
        for command in WindowTilingCatalog.cyclingCommandIDs {
            for (step, width) in [600, 800, 400, 600].enumerated() {
                let placement = try #require(WindowTilingEngine.placement(for: .init(
                    command: command, windowFrame: screen.frame, screens: [screen], step: step, cycle: .largerFirst)))
                let frame = placement.frame
                if command == .topHalf || command == .bottomHalf {
                    #expect(frame.height == CGFloat(width) * 0.75)
                    continue
                }
                #expect(frame.width == CGFloat(width))
                if WindowTilingCatalog.command(command).group == .quarters {
                    #expect(frame.height == 450)
                    #expect(frame.minY == (command == .topLeftQuarter || command == .topRightQuarter ? 0 : 450))
                    #expect(frame.minX == (command == .topLeftQuarter || command == .bottomLeftQuarter ? 0 : CGFloat(1200 - width)))
                }
            }
        }
        let unavailable = WindowShortcutPresetPlan(preset: .rectangle, current: [:],
            conflicts: { id, _ in id == .center }, canRegister: { id, _ in id != .leftHalf })
        #expect(unavailable.unavailable == [.leftHalf])
        #expect(unavailable.skipped == [.leftHalf, .center])
        #expect(unavailable.assignments.count == WindowShortcutPreset.rectangle.bindings.count - 2)
        #expect(WindowCycleMode.off.afterApplyingPreset == .largerFirst)
        #expect(WindowCycleMode.sizes.afterApplyingPreset == .sizes)
        #expect(WindowCycleMode.displays.afterApplyingPreset == .displays)
        #expect(WindowShortcutPreset.spectacle.bindings[.center]?.modifiers != UInt32(optionKey | cmdKey))
    }

    @Test func gridGapsAndDisplayTransfer() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let screen = WindowTilingEngine.Screen(id: 1, frame: bounds, visibleFrame: bounds)
        let sixths: [WindowTilingCommandID] = [.topLeftSixth, .topCenterSixth, .topRightSixth,
                                               .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth]
        let columns: [WindowTilingCommandID] = [.firstFourth, .secondFourth, .thirdFourth, .lastFourth]
        for gap: CGFloat in [0, 12] {
            for (i, command) in (sixths + columns + [.centerThreeFourths]).enumerated() {
                let placed = try #require(WindowTilingEngine.placement(for: .init(
                    command: command, windowFrame: bounds, screens: [screen], gap: gap)))
                let raw: CGRect
                if i < 6 {
                    raw = CGRect(x: i % 3 * 400, y: i / 3 * 450, width: 400, height: 450)
                } else if i < 10 {
                    raw = CGRect(x: (i - 6) * 300, y: 0, width: 300, height: 900)
                } else {
                    raw = CGRect(x: 150, y: 0, width: 900, height: 900)
                }
                #expect(placed.frame.minX == raw.minX + (raw.minX == 0 ? gap : gap / 2))
                #expect(placed.frame.maxX == raw.maxX - (raw.maxX == 1200 ? gap : gap / 2))
                #expect(placed.frame.minY == raw.minY + (raw.minY == 0 ? gap : gap / 2))
                #expect(placed.frame.maxY == raw.maxY - (raw.maxY == 900 ? gap : gap / 2))
                #expect(placed.tile == command)
                let moved = WindowTilingEngine.placement(for: .init(command: .nextDisplay, windowFrame: placed.frame,
                    screens: [screen, rightScreen], gap: gap, lastTileCommand: placed.tile))
                let direct = WindowTilingEngine.placement(for: .init(command: command, windowFrame: rightScreen.frame,
                    screens: [rightScreen], gap: gap))
                #expect(moved?.frame == direct?.frame)
                let restored = WindowTilingEngine.placement(for: .init(command: .restore, windowFrame: placed.frame,
                    screens: [screen], restoreFrame: bounds))
                #expect(restored?.frame == bounds)
            }
        }
    }

    @Test func applicationHotKeyChoosesVisibleThenMostRecentMinimizedWindow() {
        func window(_ id: String, minimized: Bool) -> LauncherWindowSnapshot.Entry {
            .init(id: id, title: "", application: "", applicationPath: "", isMinimized: minimized)
        }
        let first = window("recent", minimized: true)
        let other = window("other", minimized: true)
        let normal = window("normal", minimized: false)
        for mode in ApplicationHotKeyMode.allCases {
            func action(_ windows: [LauncherWindowSnapshot.Entry], active: Bool = true, hidden: Bool = false,
                        finder: Bool = false, onScreen: Bool = true) -> ApplicationHotKeyMode.Action {
                mode.action(active: active, hidden: hidden, finder: finder, onScreen: onScreen, windows: windows)
            }
            #expect(action([]) == .reopen)
            #expect(action([first, other]) == .activate("recent"))
            #expect(action([first, normal], active: false) == .activate("normal"))
            #expect(action([normal], hidden: true) == .activate("normal"))
            #expect(action([normal], finder: true) == .activate("normal"))
            #expect(action([normal], onScreen: false) == .activate("normal"))
            #expect(action([normal]) == (mode == .toggleVisibility ? .hide : .activate("normal")))
        }
    }
}

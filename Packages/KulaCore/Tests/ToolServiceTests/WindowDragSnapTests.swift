import CoreGraphics
import Foundation
import LocalStore
import Testing
@testable import ToolService

struct WindowDragSnapTests {
    typealias Screen = WindowTilingEngine.Screen
    private let main = Screen(id: 1, frame: CGRect(x: 0, y: 0, width: 1200, height: 900),
                              visibleFrame: CGRect(x: 0, y: 38, width: 1200, height: 800))
    private let initial = CGRect(x: 150, y: 160, width: 720, height: 490)
    private let start = CGPoint(x: 690, y: 176)

    private func gesture(_ others: [Screen] = [], preSnap: CGSize? = nil) -> WindowDragSnap {
        WindowDragSnap(start: start, initialFrame: initial, preSnapSize: preSnap, screens: [main] + others, gap: 13)
    }

    @discardableResult
    private func move(_ drag: inout WindowDragSnap, _ x: CGFloat, _ y: CGFloat,
                      at time: TimeInterval = 0) -> WindowTilingCommandID? {
        drag.track(CGPoint(x: x, y: y), at: time)
        _ = drag.observe(frame: initial.offsetBy(dx: x - start.x, dy: y - start.y))
        return drag.preview?.tile
    }

    @Test func allEdgesUseTheExistingTileGeometryAndGap() throws {
        let samples: [(CGFloat, CGFloat, WindowTilingCommandID)] = [
            (0, 0, .topLeftQuarter), (1199, 0, .topRightQuarter),
            (0, 899, .bottomLeftQuarter), (1199, 899, .bottomRightQuarter),
            (600, 2, .maximize), (3, 400, .leftHalf), (1194, 400, .rightHalf),
            (1, 100, .topHalf), (1198, 115, .topHalf),
            (4, 800, .bottomHalf), (1197, 790, .bottomHalf),
            (150, 899, .firstThird), (590, 897, .centerThird), (1090, 898, .lastThird)
        ]
        for (x, y, command) in samples {
            var drag = gesture()
            #expect(move(&drag, x, y) == command)
            let expected = try #require(WindowTilingEngine.placement(for: .init(
                command: command, windowFrame: initial, screens: [main], gap: 13)))
            #expect(drag.preview == expected)
            if command == .maximize {
                #expect(expected.frame == main.visibleFrame)
            } else {
                #expect(main.visibleFrame.insetBy(dx: 13, dy: 13).contains(expected.frame))
            }
            #expect(drag.release(at: CGPoint(x: x, y: y), time: 0.1) == expected)
            #expect(drag.preview == nil)
        }
        #if DEBUG
        #expect(Keychain().isIsolated && Keychain.systemOperationCount == 0)
        #endif
    }

    @Test func bottomEntrySurvivesSlidingButNotLeavingTheBand() {
        for (x, command) in [(220.0, WindowTilingCommandID.firstTwoThirds), (980.0, .lastTwoThirds)] {
            var drag = gesture()
            move(&drag, x, 899)
            #expect(move(&drag, 540, 895) == command)
            #expect(move(&drag, 610, 899) == command)
            #expect(move(&drag, 610, 850) == nil)
            #expect(move(&drag, 610, 899) == .centerThird)
        }
    }

    @Test func sharedLeftAndRightEdgesRequireFreshDwellOnEachDisplay() {
        let other = Screen(id: 2, frame: CGRect(x: 1200, y: 0, width: 1440, height: 900),
                           visibleFrame: CGRect(x: 1250, y: 24, width: 1390, height: 876))
        var drag = gesture([other])
        #expect(move(&drag, 1191, 400) == nil)
        #expect(move(&drag, 1194, 400) == nil)
        #expect(move(&drag, 1199, 400, at: 0.219) == nil)
        #expect(move(&drag, 1198, 400, at: 0.220) == .rightHalf)
        drag.track(CGPoint(x: 1200, y: 400), at: 0.3)
        #expect(drag.preview == nil)
        #expect(move(&drag, 1202, 400, at: 0.5) == nil)
        #expect(move(&drag, 1202, 400, at: 0.521) == .leftHalf)
        #expect(drag.preview?.screenID == 2)
        #expect(drag.preview?.frame.minX == 1263)
        #expect(move(&drag, 1207, 400, at: 0.6) == nil)
        #expect(move(&drag, 1201, 400, at: 0.7) == nil)
    }

    @Test func fastCrossingAndPartialVerticalSeams() {
        let top = Screen(id: 3, frame: CGRect(x: -360, y: -900, width: 1200, height: 900),
                         visibleFrame: CGRect(x: -360, y: -868, width: 1200, height: 868))
        var drag = gesture([top])
        for (i, y) in [12, 5, 0, -1, -4, -20].enumerated() {
            #expect(move(&drag, 600, CGFloat(y), at: Double(i) * 0.01) == nil)
        }
        #expect(move(&drag, 600, -1, at: 1) == nil)
        #expect(move(&drag, 600, -1, at: 1.22) == .lastThird)
        #expect(move(&drag, 600, 1, at: 1.3) == nil)
        #expect(move(&drag, 600, 1, at: 1.53) == .maximize)
        #expect(move(&drag, 1000, 1, at: 1.54) == .maximize)
        #expect(move(&drag, 0, 0, at: 1.55) == nil)
    }

    @Test func rapidHorizontalCrossingNeverArmsRelease() {
        let left = Screen(id: 4, frame: CGRect(x: -1200, y: 100, width: 1200, height: 800),
                          visibleFrame: CGRect(x: -1200, y: 125, width: 1200, height: 775))
        var drag = gesture([left])
        for (i, x) in [8, 4, 0, -2, -7].enumerated() {
            #expect(move(&drag, CGFloat(x), 500, at: Double(i) * 0.01) == nil)
        }
        #expect(drag.release(at: CGPoint(x: -7, y: 500), time: 1) == nil)
    }

    @Test func textSelectionStopsAllFurtherReadsEvenOnAReturnPath() {
        var drag = gesture()
        var reads = 0
        for dx in [12, 0, 2, 100, 300, 500] where !drag.cancelled {
            drag.track(CGPoint(x: start.x + CGFloat(dx), y: start.y), at: 0)
            reads += 1
            _ = drag.observe(frame: initial.offsetBy(dx: 1, dy: 1))
        }
        #expect(reads == 3)
        #expect(drag.cancelled && drag.preview == nil)
        #expect(move(&drag, 0, 400) == nil)
    }

    @Test func resizingEitherEdgeOrLosingTargetCancelsPreview() {
        for frame in [initial.insetBy(dx: 2, dy: 0), initial.insetBy(dx: 0, dy: -2), nil] {
            var drag = gesture()
            #expect(move(&drag, 0, 450) == .leftHalf)
            _ = drag.observe(frame: frame)
            #expect(drag.cancelled && drag.preview == nil)
            #expect(drag.release(at: CGPoint(x: 0, y: 450), time: 1) == nil)
        }
    }

    @Test func dragOutKeepsTheGrabRatioAndAcceptsOnlyItsOwnResize() throws {
        let original = CGSize(width: 1000, height: 610)
        var drag = gesture(preSnap: original)
        drag.track(CGPoint(x: start.x + 15, y: start.y), at: 0)
        #expect(drag.observe(frame: initial.offsetBy(dx: 15, dy: 0)) == nil)
        let pointer = CGPoint(x: start.x + 16, y: start.y + 7)
        drag.track(pointer, at: 0.01)
        let write = drag.observe(frame: initial.offsetBy(dx: 16, dy: 7))
        let restored = try #require(write)
        #expect(restored.size == original)
        #expect(restored.minX + 0.75 * restored.width == pointer.x)
        #expect(restored.minY + 16 == pointer.y)
        #expect(drag.observe(frame: restored) == nil)
        drag.track(CGPoint(x: 0, y: 450), at: 0.02)
        #expect(drag.observe(frame: restored.offsetBy(dx: -700, dy: 0)) == nil)
        #expect(drag.preview?.tile == .leftHalf)
    }

    @Test func escapeAndReleaseOutsidePreviewNeverCommit() {
        var drag = gesture()
        move(&drag, 1, 400)
        drag.cancel()
        #expect(move(&drag, 1199, 400) == nil)
        #expect(drag.release(at: CGPoint(x: 1199, y: 400), time: 0.5) == nil)
        drag = gesture()
        move(&drag, 1, 400)
        #expect(drag.release(at: CGPoint(x: 60, y: 400), time: 0.5) == nil)
    }

    @Test func onlyUnmodifiedTilesShareRestoreMemoryWithShortcuts() {
        var ledger = WindowActionMemory<Int>()
        let tile = CGRect(x: 0, y: 38, width: 600, height: 800)
        let now = Date()
        let decision = ledger.decide(key: 1, command: .leftHalf, currentFrame: initial,
                                     currentScreenID: 1, cycleLength: 1, now: now)
        ledger.commit(key: 1, command: .leftHalf, tile: .leftHalf, decision: decision,
                      appliedFrame: tile, screenID: 1, now: now)
        #expect(ledger.preSnapFrame(key: 1, matching: tile) == initial)
        #expect(ledger.preSnapFrame(key: 2, matching: tile) == nil)
        #expect(ledger.preSnapFrame(key: 1, matching: tile.offsetBy(dx: 3, dy: 0)) == nil)
        #expect(ledger.decide(key: 1, command: .restore, currentFrame: tile,
                              currentScreenID: 1, cycleLength: 1, now: now).restoreFrame == initial)
        ledger.forget(key: 1)
        #expect(ledger.preSnapFrame(key: 1, matching: tile) == nil)
    }
}

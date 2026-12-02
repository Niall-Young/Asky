import Foundation
import Testing
@testable import ToolService

struct LauncherWindowDisplayLayoutTests {
    @Test func horizontalOrderAndWrapIgnorePrimaryDisplayOrder() {
        let screens = [CGRect(x: 0, y: 0, width: 1200, height: 900),
                       CGRect(x: -1200, y: 20, width: 1200, height: 900),
                       CGRect(x: 1200, y: 0, width: 1200, height: 900)]
        let window = CGRect(x: 100, y: 100, width: 600, height: 400)
        #expect(LauncherWindowDisplayLayout.target(for: window, displays: screens, direction: -1) == 1)
        #expect(LauncherWindowDisplayLayout.target(for: window, displays: screens, direction: 1) == 2)
        #expect(LauncherWindowDisplayLayout.target(for: screens[2], displays: screens, direction: 1) == 1)
        #expect(LauncherWindowDisplayLayout.target(for: screens[1], displays: screens, direction: -1) == 2)
    }

    @Test func verticalOrderUsesTopAsPreviousEvenWithHorizontalOffsets() {
        let screens = [CGRect(x: 0, y: 0, width: 1200, height: 900),
                       CGRect(x: 100, y: -900, width: 1200, height: 900),
                       CGRect(x: -100, y: 900, width: 1200, height: 900)]
        let window = CGRect(x: 100, y: 100, width: 600, height: 400)
        #expect(LauncherWindowDisplayLayout.target(for: window, displays: screens, direction: -1) == 1)
        #expect(LauncherWindowDisplayLayout.target(for: window, displays: screens, direction: 1) == 2)
        #expect(LauncherWindowDisplayLayout.target(for: window, displays: [screens[0]], direction: 1) == nil)
        #expect(LauncherWindowDisplayLayout.target(for: window, displays: [], direction: -1) == nil)
    }

    @Test func spanningAndOffscreenWindowsResolveTheirOwnDisplay() {
        let screens = [CGRect(x: 0, y: 0, width: 1200, height: 900),
                       CGRect(x: 1200, y: 0, width: 1200, height: 900)]
        #expect(LauncherWindowDisplayLayout.source(for: CGRect(x: 1100, y: 50, width: 800, height: 500), displays: screens) == 1)
        #expect(LauncherWindowDisplayLayout.source(for: CGRect(x: -500, y: 50, width: 100, height: 100), displays: screens) == 0)
    }

    @Test func retainsRelativePositionAndFitsSmallerWorkArea() {
        let source = CGRect(x: 0, y: 25, width: 1200, height: 875)
        let target = CGRect(x: -800, y: -600, width: 800, height: 575)
        let frame = LauncherWindowDisplayLayout.frame(for: CGRect(x: 300, y: 262.5, width: 600, height: 400), source: source, destination: target)
        #expect(frame == CGRect(x: -700, y: -512.5, width: 600, height: 400))
        let oversized = LauncherWindowDisplayLayout.frame(for: source, source: source, destination: target)
        #expect(oversized == target)
    }

    @Test func axGeometryFlipIsAnInvolution() {
        let geometry = AXDisplayGeometry(anchorHeight: 900)
        let cocoa = CGRect(x: 120, y: 150, width: 800, height: 500)
        let ax = geometry.flip(cocoa)
        #expect(ax == CGRect(x: 120, y: 250, width: 800, height: 500))
        #expect(geometry.flip(ax) == cocoa)
    }

    @Test func proportionalFrameScalesRoundsAndClampsToDestination() {
        let source = CGRect(x: 0, y: 25, width: 1600, height: 1000)
        let destination = CGRect(x: 1600, y: 25, width: 1200, height: 750)
        let window = CGRect(x: 400, y: 275, width: 800, height: 500)
        let moved = LauncherWindowDisplayLayout.proportionalFrame(for: window, source: source, destination: destination)
        #expect(moved == CGRect(x: 1900, y: 213, width: 600, height: 375))
        let clamped = LauncherWindowDisplayLayout.clamped(CGRect(x: 2600, y: 700, width: 400, height: 300), into: destination)
        #expect(clamped == CGRect(x: 2400, y: 475, width: 400, height: 300))
    }

    @Test func skipsExcludedFullScreenDisplaysAndStopsWhenNoneAvailable() {
        let screens = [CGRect(x: 0, y: 0, width: 1200, height: 900),
                       CGRect(x: 1200, y: 0, width: 1200, height: 900),
                       CGRect(x: 2400, y: 0, width: 1200, height: 900)]
        let window = CGRect(x: 100, y: 100, width: 600, height: 400)
        // Middle display (index 1) is fullscreen -> skip to right display (index 2).
        #expect(LauncherWindowDisplayLayout.target(for: window, displays: screens, direction: 1, excluded: [1]) == 2)
        // Right display (index 2) is fullscreen -> going backwards wraps past index 2 to index 1.
        #expect(LauncherWindowDisplayLayout.target(for: window, displays: screens, direction: -1, excluded: [2]) == 1)
        // Both other displays are fullscreen -> no destination.
        #expect(LauncherWindowDisplayLayout.target(for: window, displays: screens, direction: 1, excluded: [1, 2]) == nil)
        // Two displays where the other is fullscreen -> no destination.
        let twoScreens = Array(screens.prefix(2))
        #expect(LauncherWindowDisplayLayout.target(for: window, displays: twoScreens, direction: 1, excluded: [1]) == nil)
        #expect(LauncherWindowDisplayLayout.target(for: window, displays: twoScreens, direction: -1, excluded: [1]) == nil)
    }

    @Test func coversDisplayMatchesFullScreenBoundsWithinTolerance() {
        let display = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        #expect(LauncherWindowDisplayLayout.coversDisplay(display, display: display))
        #expect(LauncherWindowDisplayLayout.coversDisplay(CGRect(x: 1441, y: 0, width: 1919, height: 1080), display: display))
        #expect(!LauncherWindowDisplayLayout.coversDisplay(CGRect(x: 1440, y: 25, width: 1920, height: 1055), display: display))
        #expect(!LauncherWindowDisplayLayout.coversDisplay(CGRect(x: 0, y: 0, width: 1440, height: 900), display: display))
    }
}

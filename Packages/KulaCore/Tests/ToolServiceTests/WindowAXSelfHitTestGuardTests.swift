import AppKit
import ApplicationServices
import Testing
@testable import ToolService

/// Regression cover for the P0 crash where a background `app.asky.window-ax` hit-test over one of
/// Asky's own windows re-entered `NSApplication.accessibilityHitTest(_:)` and a `@MainActor`
/// SwiftUI body, tripping `_dispatch_assert_queue_fail` (EXC_BREAKPOINT / SIGTRAP).
///
/// HIServices answers same-process `AXUIElement*` requests in-process on the calling thread, so a
/// background queue must never start a hit-test that can land on this process.
struct WindowAXSelfHitTestGuardTests {
    private static let point = CGPoint(x: 120, y: 80)
    private static let ownRect = CGRect(x: 0, y: 0, width: 400, height: 300)
    private static let behindRect = CGRect(x: 0, y: 0, width: 800, height: 600)

    private static func window(_ pid: pid_t, _ rect: CGRect) -> [String: Any] {
        [
            kCGWindowOwnerPID as String: pid,
            kCGWindowLayer as String: 0,
            kCGWindowBounds as String: NSDictionary(dictionary: [
                "X": rect.minX, "Y": rect.minY, "Width": rect.width, "Height": rect.height,
            ]),
        ]
    }

    @Test func ownTopmostWindowBlocksBackgroundHitTest() {
        let listing = [Self.window(501, Self.ownRect)]
        #expect(AXWindowHelper.blocksBackgroundHitTest(at: Self.point, ownPID: 501, listing: listing))
        #expect(!AXWindowHelper.blocksBackgroundHitTest(at: Self.point, ownPID: 502, listing: listing))
    }

    @Test func externalTopmostWindowKeepsHitTestAvailable() {
        let listing = [Self.window(501, Self.ownRect), Self.window(777, Self.behindRect)]
        #expect(!AXWindowHelper.blocksBackgroundHitTest(at: Self.point, ownPID: 777, listing: listing))
        #expect(AXWindowHelper.blocksBackgroundHitTest(at: Self.point, ownPID: 501, listing: listing))
    }

    @Test func missingListingFailsClosed() {
        #expect(AXWindowHelper.blocksBackgroundHitTest(at: Self.point, ownPID: 501, listing: nil))
    }

    @Test func pointOutsideEveryWindowDoesNotBlock() {
        let listing = [Self.window(501, Self.ownRect)]
        #expect(!AXWindowHelper.blocksBackgroundHitTest(at: CGPoint(x: 5_000, y: 5_000),
                                                       ownPID: 501, listing: listing))
        #expect(AXWindowHelper.topmostWindowOwnerPID(at: CGPoint(x: 5_000, y: 5_000), listing: listing) == nil)
    }

    @Test func frontToBackOrderDecidesTheOwner() {
        let listing = [Self.window(777, Self.behindRect), Self.window(501, Self.ownRect)]
        #expect(AXWindowHelper.topmostWindowOwnerPID(at: Self.point, listing: listing) == 777)
    }

    @Test func dragCaptureNeverIssuesHitTestOverOwnWindow() {
        var hitTests = 0
        let resolved = WindowDragTarget.resolveDragHit(
            at: Self.point,
            listing: [Self.window(getpid(), Self.ownRect)],
            hitTest: { _ in hitTests += 1; return nil }
        )
        #expect(resolved == nil)
        #expect(hitTests == 0)
    }

    @Test func dragCaptureStillIssuesHitTestOverExternalWindow() {
        var hitTests = 0
        _ = WindowDragTarget.resolveDragHit(
            at: Self.point,
            listing: [Self.window(getpid() + 1, Self.ownRect)],
            hitTest: { _ in hitTests += 1; return nil }
        )
        #expect(hitTests == 1)
    }

    @Test func liveWindowServerListingNeverBlocksAnImpossibleOwner() {
        guard let listing = AXWindowHelper.onScreenWindowListing() else {
            Issue.record("CGWindowListCopyWindowInfo returned no listing")
            return
        }
        #expect(!AXWindowHelper.blocksBackgroundHitTest(at: Self.point, ownPID: -1, listing: listing))
    }

    @Test func ownProcessSnapshotIsRefusedBeforeAnyAXRead() async {
        #expect(await WindowAccessibilitySnapshot.capture(pid: getpid()) == nil)
    }
}

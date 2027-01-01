import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import ToolService

struct WindowSpacesTests {
    private func raw(_ displays: [(String, current: Int, spaces: [(Int, Int)])]) -> [[String: Any]] {
        displays.map { identifier, current, spaces in
            [
                "Display Identifier": identifier,
                "Current Space": ["ManagedSpaceID": current, "type": 0],
                "Spaces": spaces.map { ["ManagedSpaceID": $0.0, "type": $0.1] as [String: Any] },
            ] as [String: Any]
        }
    }

    @Test func catalogGroupsSpaceCommandsWithoutGeometry() {
        let ids: [WindowTilingCommandID] = [.previousSpace, .nextSpace, .moveToPreviousSpace, .moveToNextSpace]
        for id in ids {
            let command = WindowTilingCatalog.command(id)
            #expect(command.group == .spaces)
            #expect(command.kind == .space)
            #expect(!command.resizes)
            #expect(WindowTilingEngine.placement(for: .init(
                command: id, windowFrame: CGRect(x: 0, y: 0, width: 400, height: 300),
                screens: [.init(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875))],
                gap: 0, step: 0, cycle: .off
            )) == nil)
        }
        #expect(ids.map(\.spaceDirection) == [-1, 1, -1, 1])
        #expect(ids.map(\.movesWindowAcrossSpaces) == [false, false, true, true])
        #expect(WindowTilingCommandID.leftHalf.spaceDirection == nil)
        #expect(WindowTilingCommandID(rawValue: "move-to-next-space") == .moveToNextSpace)
    }

    @Test func parsesDisplaysAndFullScreenSpaces() {
        let displays = WindowSpaceLayout.parse(raw([
            ("A", current: 5, spaces: [(1, 0), (5, 0), (9, 4)]),
            ("B", current: 7, spaces: [(7, 0)]),
        ]))
        #expect(displays.count == 2)
        #expect(displays[0].spaces.map(\.isFullScreen) == [false, false, true])
        #expect(displays[0].currentIndex == 1)
        #expect(WindowSpaceLayout.display(identifier: "b", activeSpaceID: nil, in: displays)?.currentID == 7)
        #expect(WindowSpaceLayout.display(identifier: nil, activeSpaceID: 5, in: displays)?.displayIdentifier == "A")
        #expect(WindowSpaceLayout.display(identifier: "missing", activeSpaceID: nil, in: displays) == nil)
        // A single shared "Main" entry when displays don't have separate Spaces.
        let shared = WindowSpaceLayout.parse(raw([("Main", current: 1, spaces: [(1, 0)])]))
        #expect(WindowSpaceLayout.display(identifier: "UUID-OF-SECOND", activeSpaceID: nil, in: shared)?.displayIdentifier == "Main")
        #expect(WindowSpaceLayout.parse([["Display Identifier": "X"]]).isEmpty)
    }

    @Test func switchDisplayRespectsPointerBoundaries() {
        let displays = WindowSpaceLayout.parse(raw([
            ("A", current: 5, spaces: [(1, 0), (5, 0)]),
            ("B", current: 7, spaces: [(7, 0)]),
        ]))
        // The pointer's display wins when it has Spaces to switch between.
        #expect(WindowSpaceLayout.switchDisplay(pointerIdentifier: "a", activeSpaceID: 7, displays: displays)?.displayIdentifier == "A")
        // A single-Space pointer display stays at its own boundary.
        #expect(WindowSpaceLayout.switchDisplay(pointerIdentifier: "B", activeSpaceID: 5, displays: displays)?.displayIdentifier == "B")
        #expect(WindowSpaceLayout.switchDisplay(pointerIdentifier: "B", activeSpaceID: 7, displays: displays)?.displayIdentifier == "B")
        #expect(WindowSpaceLayout.switchDisplay(pointerIdentifier: "missing", activeSpaceID: 5, displays: displays)?.displayIdentifier == nil)
        // A single display stays the target so the boundary error is reported.
        let single = WindowSpaceLayout.parse(raw([("A", current: 1, spaces: [(1, 0)])]))
        #expect(WindowSpaceLayout.switchDisplay(pointerIdentifier: "A", activeSpaceID: 1, displays: single)?.displayIdentifier == "A")
    }

    @Test func spaceCreationOptionDefaultsOnAndBelongsToMoveNext() {
        #expect(WindowTilingOptions().createsSpaceAtEnd)
        #expect(!WindowTilingOptions(createsSpaceAtEnd: false).createsSpaceAtEnd)
        #expect(WindowTilingCommandID.moveToNextSpace.offersSpaceCreationOption)
        #expect(!WindowTilingCommandID.moveToPreviousSpace.offersSpaceCreationOption)
        #expect(!WindowTilingCommandID.nextSpace.offersSpaceCreationOption)
    }

    @Test func stepsCreateOnlyWhenMovingPastTheLastSpace() throws {
        let display = DisplaySpaces(displayIdentifier: "A", spaces: [
            .init(id: 1, isFullScreen: false), .init(id: 2, isFullScreen: false),
        ], currentID: 2)
        #expect(try WindowSpaceLayout.step(on: display, direction: -1, createsAtEnd: true) == .neighbor(.init(id: 1, isFullScreen: false)))
        #expect(try WindowSpaceLayout.step(on: display, direction: 1, createsAtEnd: true) == .createSpace)
        #expect(throws: WindowSpaceError.lastSpace) {
            try WindowSpaceLayout.step(on: display, direction: 1, createsAtEnd: false)
        }
        let first = DisplaySpaces(displayIdentifier: "A", spaces: display.spaces, currentID: 1)
        #expect(throws: WindowSpaceError.firstSpace) {
            try WindowSpaceLayout.step(on: first, direction: -1, createsAtEnd: true)
        }
        let stale = DisplaySpaces(displayIdentifier: "A", spaces: display.spaces, currentID: 99)
        #expect(throws: WindowSpaceError.spacesUnavailable) {
            try WindowSpaceLayout.step(on: stale, direction: 1, createsAtEnd: true)
        }
        // A window on the first Space moves from its own Space even when another Space is current.
        #expect(try WindowSpaceLayout.step(on: display, from: 0, direction: 1, createsAtEnd: false)
            == .neighbor(.init(id: 2, isFullScreen: false)))
        #expect(try WindowSpaceLayout.step(on: display, from: 1, direction: 1, createsAtEnd: true) == .createSpace)
        #expect(throws: WindowSpaceError.spacesUnavailable) {
            try WindowSpaceLayout.step(on: display, from: nil, direction: 1, createsAtEnd: true)
        }
    }

    @Test func movingNeverEntersFullscreenOrCreatesOnTheLeft() throws {
        let layout = WindowSpaceLayout.parse(raw([("A", current: 1, spaces: [(1, 0), (2, 4), (3, 0)])]))[0]
        #expect(throws: WindowSpaceError.moveBeforeFirst) {
            try WindowSpaceLayout.moveStep(on: layout, direction: -1, createsAtEnd: true)
        }
        #expect(throws: WindowSpaceError.targetSpaceFullScreen) {
            try WindowSpaceLayout.moveStep(on: layout, direction: 1, createsAtEnd: true)
        }
        let full = DisplaySpaces(displayIdentifier: "A", spaces: layout.spaces, currentID: 2)
        #expect(throws: WindowSpaceError.fullScreenWindow) {
            try WindowSpaceLayout.moveStep(on: full, direction: -1, createsAtEnd: false)
        }
        #expect(try WindowSpaceLayout.step(on: layout, direction: 1, createsAtEnd: false) == .neighbor(layout.spaces[1]))
    }

    @Test func onlyAcceptVerifiedAppendOnSameDisplay() throws {
        let before = WindowSpaceLayout.parse(raw([("Main", current: 3, spaces: [(1, 0), (3, 0)])]))[0]
        #expect(try WindowSpaceLayout.moveStep(on: before, direction: 1, createsAtEnd: true) == .createSpace)
        #expect(throws: WindowSpaceError.lastSpace) {
            try WindowSpaceLayout.moveStep(on: before, direction: 1, createsAtEnd: false)
        }
        let after = WindowSpaceLayout.parse(raw([
            ("Main", current: 3, spaces: [(1, 0), (3, 0), (9, 0)]),
            ("B", current: 3, spaces: [(1, 0), (3, 0), (9, 0)]),
            ("Main", current: 3, spaces: [(3, 0), (1, 0), (9, 0)]),
            ("Main", current: 3, spaces: [(1, 0), (3, 0), (9, 4)]),
        ]))
        #expect(WindowSpaceLayout.appendedDesktop(before: before, after: after[0])?.id == 9)
        for invalid in after.dropFirst() {
            #expect(WindowSpaceLayout.appendedDesktop(before: before, after: invalid) == nil)
        }
    }

    @Test func requiresStableWindowMembershipAndMenuOwner() {
        var state = SpaceTransition(destination: 4, owner: 42)
        func observe(current: UInt64, membership: [UInt64]?, frontmost: pid_t) -> Bool {
            state.observe(current: current, membership: membership, frontmost: frontmost)
        }
        for membership: [UInt64]? in [nil, [1], [1, 4], [4]] {
            #expect(!observe(current: 4, membership: membership, frontmost: 42))
        }
        #expect(!observe(current: 4, membership: [4], frontmost: 7))
        #expect(!observe(current: 3, membership: [4], frontmost: 42))
        #expect(!observe(current: 4, membership: [4], frontmost: 42))
        #expect(!observe(current: 4, membership: [4], frontmost: 42))
        #expect(observe(current: 4, membership: [4], frontmost: 42))
    }

    @Test func readsMissionControlShortcuts() {
        let defaultFlags = CGEventFlags.maskControl.rawValue | CGEventFlags.maskSecondaryFn.rawValue
        #expect(WindowSpaceLayout.shortcut(direction: -1, symbolicHotKeys: nil)
            == SpaceSwitchShortcut(keyCode: CGKeyCode(kVK_LeftArrow), flags: defaultFlags))
        #expect(WindowSpaceLayout.shortcut(direction: 1, symbolicHotKeys: ["81": ["enabled": 1]])
            == SpaceSwitchShortcut(keyCode: CGKeyCode(kVK_RightArrow), flags: defaultFlags))
        #expect(WindowSpaceLayout.shortcut(direction: 1, symbolicHotKeys: ["81": ["enabled": 0]]) == nil)
        let custom: [String: Any] = ["79": ["enabled": 1, "value": ["parameters": [65535, 18, 0x100000], "type": "standard"]]]
        #expect(WindowSpaceLayout.shortcut(direction: -1, symbolicHotKeys: custom)
            == SpaceSwitchShortcut(keyCode: 18, flags: 0x100000))
        let unbound: [String: Any] = ["79": ["enabled": 1, "value": ["parameters": [65535, 65535, 0]]]]
        #expect(WindowSpaceLayout.shortcut(direction: -1, symbolicHotKeys: unbound) == nil)
    }

    @Test func dragHandlesStayInsideTheTitleBar() {
        let frame = CGRect(x: 100, y: 50, width: 800, height: 600)
        let lights = CGRect(x: 108, y: 56, width: 52, height: 14)
        let points = WindowSpaceLayout.dragHandleCandidates(frame: frame, trafficLights: lights)
        #expect(points.first == CGPoint(x: lights.maxX + 14, y: lights.midY))
        #expect(points.allSatisfy { frame.contains($0) && $0.y < frame.minY + 40 })
        #expect(!WindowSpaceLayout.dragHandleCandidates(frame: frame, trafficLights: nil).isEmpty)
    }

    @Test func everySpaceErrorHasCopyWithoutFullStop() {
        let errors: [WindowSpaceError] = [
            .accessibility, .spacesUnavailable, .shortcutDisabled(direction: -1), .shortcutDisabled(direction: 1),
            .firstSpace, .moveBeforeFirst, .busy, .lastSpace, .fullScreenWindow, .targetSpaceFullScreen, .noDragHandle, .spaceCreationFailed, .moveFailed,
        ]
        #expect(Set(errors.map(\.messageKey)).count == errors.count)
        #expect(errors.allSatisfy { !$0.messageKey.isEmpty && !$0.messageKey.hasSuffix("。") })
    }
}

import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Failures surfaced to the user as a toast. `messageKey` is a Chinese base key in the App's `Localizable` table.
public enum WindowSpaceError: Error, Equatable, Sendable {
    case accessibility
    case spacesUnavailable
    case shortcutDisabled(direction: Int)
    case firstSpace
    case moveBeforeFirst
    case busy
    case lastSpace
    case fullScreenWindow
    case targetSpaceFullScreen
    case noDragHandle
    case spaceCreationFailed
    case moveFailed

    public var messageKey: String {
        switch self {
        case .accessibility: "窗口操作需要辅助功能权限，请在系统设置中允许 Asky"
        case .spacesUnavailable: "无法读取桌面空间信息，请稍后重试"
        case .shortcutDisabled(let direction):
            direction < 0
                ? "请在系统设置 › 键盘 › 键盘快捷键 › 调度中心中启用「向左移动一个空间」"
                : "请在系统设置 › 键盘 › 键盘快捷键 › 调度中心中启用「向右移动一个空间」"
        case .firstSpace: "已是第一个桌面空间"
        case .moveBeforeFirst: "已在第一个空间，如需左侧空间，请在调度中心新建桌面并拖到最左侧"
        case .busy: "请等空间切换或拖拽结束后重试"
        case .lastSpace: "已是最后一个桌面空间"
        case .fullScreenWindow: "请先退出全屏，再将窗口移到其他空间"
        case .targetSpaceFullScreen: "相邻空间是全屏 App，无法移入窗口"
        case .noDragHandle: "该窗口没有可拖动的标题栏，无法移到其他空间"
        case .spaceCreationFailed: "无法新建桌面空间，请打开调度中心手动添加"
        case .moveFailed: "无法将窗口移到其他空间"
        }
    }
}

/// One Mission Control Space as reported by the window server.
public struct ManagedSpace: Equatable, Sendable {
    public let id: UInt64
    public let isFullScreen: Bool

    public init(id: UInt64, isFullScreen: Bool) {
        self.id = id
        self.isFullScreen = isFullScreen
    }
}

/// Ordered Spaces of one display (or of all displays when "Displays have separate Spaces" is off).
public struct DisplaySpaces: Equatable, Sendable {
    public let displayIdentifier: String
    public let spaces: [ManagedSpace]
    public let currentID: UInt64

    public init(displayIdentifier: String, spaces: [ManagedSpace], currentID: UInt64) {
        self.displayIdentifier = displayIdentifier
        self.spaces = spaces
        self.currentID = currentID
    }

    public var currentIndex: Int? { spaces.firstIndex { $0.id == currentID } }
    public var current: ManagedSpace? { currentIndex.map { spaces[$0] } }
}

/// Keyboard shortcut bound to the system "Move left/right a space" Mission Control action.
public struct SpaceSwitchShortcut: Equatable, Sendable {
    public let keyCode: CGKeyCode
    public let flags: UInt64

    public init(keyCode: CGKeyCode, flags: UInt64) {
        self.keyCode = keyCode
        self.flags = flags
    }
}

/// Pure decisions shared by the runtime and the unit tests.
public enum WindowSpaceLayout {
    /// What a Space command does next on a display.
    public enum Step: Equatable, Sendable {
        case neighbor(ManagedSpace)
        /// The display has no Space in that direction; Mission Control must add one first.
        case createSpace
    }

    /// Symbolic hotkey IDs in `com.apple.symbolichotkeys` for "Move left a space" and "Move right a space".
    public static func symbolicHotKeyID(direction: Int) -> String { direction < 0 ? "79" : "81" }

    /// Parses the window server's `ManagedDisplaySpaces` payload.
    public static func parse(_ raw: [[String: Any]]) -> [DisplaySpaces] {
        raw.compactMap { entry in
            guard let identifier = entry["Display Identifier"] as? String,
                  let rawSpaces = entry["Spaces"] as? [[String: Any]],
                  let current = entry["Current Space"] as? [String: Any],
                  let currentID = spaceID(current) else { return nil }
            let spaces = rawSpaces.compactMap { space -> ManagedSpace? in
                guard let id = spaceID(space) else { return nil }
                // Type 0 is a user desktop; type 4 is a native fullscreen or tiled app Space.
                let type = (space["type"] as? NSNumber)?.intValue
                return ManagedSpace(id: id, isFullScreen: type != 0 || space["TileLayoutManager"] != nil)
            }
            guard spaces.count == rawSpaces.count, spaces.contains(where: { $0.id == currentID }),
                  Set(spaces.map(\.id)).count == spaces.count else { return nil }
            return DisplaySpaces(displayIdentifier: identifier, spaces: spaces, currentID: currentID)
        }
    }

    private static func spaceID(_ space: [String: Any]) -> UInt64? {
        ((space["ManagedSpaceID"] ?? space["id64"]) as? NSNumber)?.uint64Value
    }

    /// Picks the display entry for a window or for the active Space.
    public static func display(identifier: String?, activeSpaceID: UInt64?, in displays: [DisplaySpaces]) -> DisplaySpaces? {
        if displays.count == 1, displays.first?.displayIdentifier == "Main" { return displays.first }
        if let identifier {
            return displays.first { $0.displayIdentifier.caseInsensitiveCompare(identifier) == .orderedSame }
        }
        guard let activeSpaceID else { return nil }
        return displays.first { $0.currentID == activeSpaceID }
    }

    /// Mission Control shortcuts follow the pointer. Never borrow another display at a boundary.
    public static func switchDisplay(pointerIdentifier: String?, activeSpaceID: UInt64?, displays: [DisplaySpaces]) -> DisplaySpaces? {
        display(identifier: pointerIdentifier, activeSpaceID: activeSpaceID, in: displays)
    }

    static func moveStep(on display: DisplaySpaces, direction: Int, createsAtEnd: Bool) throws -> Step {
        guard let index = display.currentIndex else { throw WindowSpaceError.spacesUnavailable }
        if display.spaces[index].isFullScreen { throw WindowSpaceError.fullScreenWindow }
        if index == 0 && direction < 0 { throw WindowSpaceError.moveBeforeFirst }
        let result = try step(on: display, direction: direction, createsAtEnd: createsAtEnd)
        if case .neighbor(let space) = result, space.isFullScreen { throw WindowSpaceError.targetSpaceFullScreen }
        return result
    }

    static func appendedDesktop(before: DisplaySpaces, after: DisplaySpaces) -> ManagedSpace? {
        guard before.displayIdentifier == after.displayIdentifier, before.currentID == after.currentID,
              after.spaces.dropLast().elementsEqual(before.spaces), let last = after.spaces.last,
              !last.isFullScreen, !before.spaces.contains(where: { $0.id == last.id }) else { return nil }
        return last
    }

    /// Resolves the adjacent Space. Only moving a window forward past the last Space creates a new one.
    public static func step(on display: DisplaySpaces, direction: Int, createsAtEnd: Bool) throws -> Step {
        try step(on: display, from: display.currentIndex, direction: direction, createsAtEnd: createsAtEnd)
    }

    /// Resolves the adjacent Space of the Space at `index`.
    public static func step(on display: DisplaySpaces, from index: Int?, direction: Int, createsAtEnd: Bool) throws -> Step {
        guard let index, display.spaces.indices.contains(index) else { throw WindowSpaceError.spacesUnavailable }
        let target = index + (direction < 0 ? -1 : 1)
        guard display.spaces.indices.contains(target) else {
            if direction > 0 && createsAtEnd { return .createSpace }
            throw direction < 0 ? WindowSpaceError.firstSpace : WindowSpaceError.lastSpace
        }
        return .neighbor(display.spaces[target])
    }

    /// Reads the user's binding. `nil` means the action is disabled or has no key.
    public static func shortcut(direction: Int, symbolicHotKeys: [String: Any]?) -> SpaceSwitchShortcut? {
        let fallback = SpaceSwitchShortcut(
            keyCode: CGKeyCode(direction < 0 ? kVK_LeftArrow : kVK_RightArrow),
            flags: CGEventFlags.maskControl.rawValue | CGEventFlags.maskSecondaryFn.rawValue
        )
        guard let entry = symbolicHotKeys?[symbolicHotKeyID(direction: direction)] as? [String: Any] else { return fallback }
        if let enabled = entry["enabled"] as? NSNumber, !enabled.boolValue { return nil }
        guard let value = entry["value"] else { return fallback }
        guard let value = value as? [String: Any],
              let parameters = value["parameters"] as? [NSNumber], parameters.count >= 3 else { return nil }
        let keyCode = parameters[1].intValue
        guard keyCode >= 0, keyCode <= 127 else { return nil }
        return SpaceSwitchShortcut(keyCode: CGKeyCode(keyCode), flags: parameters[2].uint64Value)
    }

    /// Title bar points tried for the window-drag handoff, in AX (top-left) coordinates.
    public static func dragHandleCandidates(frame: CGRect, trafficLights: CGRect?) -> [CGPoint] {
        let y = trafficLights.map { $0.midY } ?? frame.minY + 12
        let rows = [y, frame.minY + 6].filter { $0 > frame.minY && $0 < frame.minY + 40 }
        var columns: [CGFloat] = []
        if let trafficLights { columns.append(trafficLights.maxX + 14) }
        columns += [0.5, 0.35, 0.65, 0.2, 0.8].map { frame.minX + frame.width * $0 }
        columns.append(frame.maxX - 24)
        let usable = columns.filter { $0 > frame.minX + 4 && $0 < frame.maxX - 4 }
        return rows.flatMap { row in usable.map { CGPoint(x: $0, y: row) } }
    }
}

// MARK: - Window Server Bridge

/// Read-only queries. Mission Control owns all changes to Spaces and menu bar focus.
enum SpacesServerBridge {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias ActiveSpace = @convention(c) (Int32) -> UInt64
    private typealias CopySpacesForWindows = @convention(c) (Int32, UInt32, CFArray) -> Unmanaged<CFArray>?

    nonisolated(unsafe) private static let handle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
        RTLD_LAZY
    )

    private static func symbol(_ names: String...) -> UnsafeMutableRawPointer? {
        guard let handle else { return nil }
        return names.lazy.compactMap { dlsym(handle, $0) }.first
    }

    private static var connection: Int32? {
        symbol("SLSMainConnectionID", "CGSMainConnectionID").map { unsafeBitCast($0, to: MainConnection.self)() }
    }

    static func displays() -> [DisplaySpaces]? {
        guard let connection, let sym = symbol("SLSCopyManagedDisplaySpaces", "CGSCopyManagedDisplaySpaces"),
              let raw = unsafeBitCast(sym, to: CopySpaces.self)(connection)?.takeRetainedValue() as? [[String: Any]] else {
            return nil
        }
        let parsed = WindowSpaceLayout.parse(raw)
        return parsed.isEmpty || parsed.count != raw.count ? nil : parsed
    }

    static func activeSpaceID() -> UInt64? {
        guard let connection, let sym = symbol("SLSGetActiveSpace", "CGSGetActiveSpace") else { return nil }
        let id = unsafeBitCast(sym, to: ActiveSpace.self)(connection)
        return id == 0 ? nil : id
    }

    /// Spaces the window currently belongs to. `nil` when the window server cannot answer.
    static func spaces(forWindow windowID: CGWindowID) -> [UInt64]? {
        guard let connection, let sym = symbol("SLSCopySpacesForWindows") else { return nil }
        let windows = [NSNumber(value: windowID)] as CFArray
        guard let raw = unsafeBitCast(sym, to: CopySpacesForWindows.self)(connection, 0x7, windows)?
            .takeRetainedValue() as? [NSNumber] else { return nil }
        return raw.map(\.uint64Value)
    }
}

/// Require stable observations after the mouse has been released, including the frontmost app.
struct SpaceTransition: Sendable {
    private let destination: UInt64
    private let owner: pid_t?
    private var matches = 0

    init(destination: UInt64, owner: pid_t? = nil) {
        self.destination = destination
        self.owner = owner
    }

    mutating func observe(current: UInt64?, membership: [UInt64]?, frontmost: pid_t?) -> Bool {
        guard current == destination, owner == nil || (membership == [destination] && frontmost == owner) else {
            matches = 0
            return false
        }
        matches += 1
        return matches >= 3
    }
}

@MainActor
enum WindowSpaceController {
    private static var inFlight = false

    struct MoveTarget {
        let pid: pid_t
        /// `nil` for Asky's own windows, which cannot be hit-tested through AX from the main thread.
        let window: AXUIElement?
        /// Window server ID used to verify exclusive ownership by the destination Space.
        let windowID: CGWindowID?
        let frame: CGRect
        let trafficLights: CGRect?
        let isFullScreen: Bool
    }

    private static func begin() throws {
        try Task.checkCancellation()
        guard AXIsProcessTrusted() else { throw WindowSpaceError.accessibility }
        guard !inFlight, !CGEventSource.buttonState(.combinedSessionState, button: .left) else {
            throw WindowSpaceError.busy
        }
        inFlight = true
    }

    static func switchSpace(_ direction: Int) async throws {
        try begin()
        defer { inFlight = false }
        guard let displays = SpacesServerBridge.displays(),
              let display = WindowSpaceLayout.switchDisplay(pointerIdentifier: cursorDisplayIdentifier(),
                  activeSpaceID: SpacesServerBridge.activeSpaceID(), displays: displays),
              case .neighbor(let destination) = try WindowSpaceLayout.step(on: display, direction: direction, createsAtEnd: false)
        else { throw WindowSpaceError.spacesUnavailable }
        try await post(shortcut(direction))
        try await settle(destination.id, on: display.displayIdentifier)
        HapticFeedback.perform(.medium)
    }

    static func moveWindow(_ target: MoveTarget, direction: Int, createsSpaceAtEnd: Bool) async throws {
        try begin()
        defer { inFlight = false }
        guard !target.isFullScreen else { throw WindowSpaceError.fullScreenWindow }
        guard let identifier = displayIdentifier(containing: target.frame),
              let display = currentDisplay(identifier) else { throw WindowSpaceError.spacesUnavailable }
        let step = try WindowSpaceLayout.moveStep(on: display, direction: direction, createsAtEnd: createsSpaceAtEnd)
        let binding = try shortcut(direction)
        guard let windowID = target.windowID, SpacesServerBridge.spaces(forWindow: windowID) == [display.currentID]
        else { throw WindowSpaceError.moveFailed }
        guard var grab = await dragHandle(for: target) else { throw WindowSpaceError.noDragHandle }
        let destination: ManagedSpace
        switch step {
        case .neighbor(let space): destination = space
        case .createSpace:
            try await addSpace(after: display, screenFrame: target.frame)
            guard let updated = currentDisplay(identifier),
                  let created = WindowSpaceLayout.appendedDesktop(before: display, after: updated)
            else { throw WindowSpaceError.spaceCreationFailed }
            destination = created
            guard let point = await dragHandle(for: target) else { throw WindowSpaceError.noDragHandle }
            grab = point
        }
        guard let latest = currentDisplay(identifier), latest.currentID == display.currentID,
              try WindowSpaceLayout.moveStep(on: latest, direction: direction, createsAtEnd: false) == .neighbor(destination),
              SpacesServerBridge.spaces(forWindow: windowID) == [display.currentID],
              displayID(containing: target.frame) == displayID(containing: CGRect(origin: grab, size: CGSize(width: 1, height: 1)))
        else { throw WindowSpaceError.moveFailed }
        try await carry(from: grab, with: binding, expecting: destination.id, on: display.displayIdentifier)
        try await settle(destination.id, on: display.displayIdentifier, windowID: windowID, owner: target.pid)
        HapticFeedback.perform(.medium)
    }

    private static func currentDisplay(_ identifier: String) -> DisplaySpaces? {
        guard let displays = SpacesServerBridge.displays() else { return nil }
        return WindowSpaceLayout.display(identifier: identifier, activeSpaceID: nil, in: displays)
    }

    private static func settle(_ destination: UInt64, on identifier: String,
                               windowID: CGWindowID? = nil, owner: pid_t? = nil) async throws {
        var state = SpaceTransition(destination: destination, owner: owner)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while clock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            if state.observe(current: currentDisplay(identifier)?.currentID,
                             membership: windowID.flatMap { SpacesServerBridge.spaces(forWindow: $0) },
                             frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier) { return }
        }
        throw owner == nil ? WindowSpaceError.spacesUnavailable : WindowSpaceError.moveFailed
    }

    private static func carry(from grab: CGPoint, with shortcut: SpaceSwitchShortcut,
                              expecting destination: UInt64, on identifier: String) async throws {
        try Task.checkCancellation()
        guard !CGEventSource.buttonState(.combinedSessionState, button: .left),
              let restore = CGEvent(source: nil)?.location else { throw WindowSpaceError.busy }
        let source = CGEventSource(stateID: .privateState)
        func mouse(_ type: CGEventType, _ point: CGPoint) throws -> CGEvent {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            else { throw WindowSpaceError.moveFailed }
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            return event
        }
        // Allocate the release event before pressing. Cancellation and timeout take the same cleanup path.
        let up = try mouse(.leftMouseUp, grab)
        let down = try mouse(.leftMouseDown, grab)
        try mouse(.mouseMoved, grab).post(tap: .cghidEventTap)
        defer { CGWarpMouseCursorPosition(restore) }
        try await Task.sleep(for: .milliseconds(50))
        down.post(tap: .cghidEventTap)
        defer { up.post(tap: .cghidEventTap) }
        try await Task.sleep(for: .milliseconds(80))
        try mouse(.leftMouseDragged, CGPoint(x: grab.x + 5, y: grab.y)).post(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(60))
        try mouse(.leftMouseDragged, grab).post(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(80))
        try await post(shortcut)
        try await settle(destination, on: identifier)
        try await Task.sleep(for: .milliseconds(250))
    }

    private static func dragHandle(for target: MoveTarget) async -> CGPoint? {
        let candidates = WindowSpaceLayout.dragHandleCandidates(frame: target.frame, trafficLights: target.trafficLights)
        guard let window = target.window else {
            guard let id = target.windowID else { return nil }
            let geometry = AXDisplayGeometry(screens: NSScreen.screens)
            return candidates.first { point in
                NSWindow.windowNumber(at: geometry.flip(CGRect(origin: point, size: .zero)).origin,
                                      belowWindowWithWindowNumber: 0) == Int(id)
            }
        }
        let pid = target.pid
        let box = AXBox(window)
        return await WindowAXHandle.run {
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, AXWindowHelper.sweepTimeout)
            let listing = AXWindowHelper.onScreenWindowListing()
            return candidates.first {
                !AXWindowHelper.blocksBackgroundHitTest(at: $0, listing: listing)
                    && isDragHandle(at: $0, of: box.element, pid: pid, system: system)
            }
        }
    }

    nonisolated private static func isDragHandle(at point: CGPoint, of window: AXUIElement, pid: pid_t, system: AXUIElement) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, let hit else { return false }
        var hitPID: pid_t = 0
        guard AXUIElementGetPid(hit, &hitPID) == .success, hitPID == pid else { return false }
        let role = AXWindowHelper.string(hit, kAXRoleAttribute) ?? ""
        let draggable: Set<String> = [kAXWindowRole, kAXToolbarRole, kAXStaticTextRole, kAXGroupRole]
        guard draggable.contains(role) else { return false }
        if CFEqual(hit, window) { return true }
        guard let owner = AXWindowHelper.element(hit, kAXWindowAttribute) else { return false }
        return CFEqual(owner, window)
    }

    /// Window server ID for an AX window, used to verify exclusive ownership by the destination Space.
    nonisolated static func windowID(of window: AXUIElement) -> CGWindowID? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        typealias Lookup = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
        var id: CGWindowID = 0
        return unsafeBitCast(symbol, to: Lookup.self)(window, &id) == .success && id != 0 ? id : nil
    }

    // MARK: Creating Spaces

    /// Use the Dock's add button only on the requested display.
    private static func addSpace(after display: DisplaySpaces, screenFrame: CGRect) async throws {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            throw WindowSpaceError.spaceCreationFailed
        }
        let displayID = displayID(containing: screenFrame)
        let pid = dock.processIdentifier
        guard !(await missionControlOpen(pid)), currentDisplay(display.displayIdentifier) == display,
              toggleMissionControl() else { throw WindowSpaceError.spaceCreationFailed }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        var pressed = false
        while clock.now < deadline {
            if await missionControlOpen(pid) {
                if !pressed && !Task.isCancelled {
                    pressed = await WindowAXHandle.run { pressAddSpaceButton(dockPID: pid, displayID: displayID) }
                }
                if Task.isCancelled || (pressed && currentDisplay(display.displayIdentifier) != display) { break }
            }
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { break }
        }
        if await missionControlOpen(pid) { _ = toggleMissionControl() }
        try Task.checkCancellation()
        guard pressed else { throw WindowSpaceError.spaceCreationFailed }
        try await Task.sleep(for: .milliseconds(600))
        guard !(await missionControlOpen(pid)) else { throw WindowSpaceError.spaceCreationFailed }
    }

    private static func missionControlOpen(_ pid: pid_t) async -> Bool {
        await WindowAXHandle.run {
            let dock = AXWindowHelper.application(for: pid, timeout: AXWindowHelper.sweepTimeout)
            return children(of: dock).contains { identifier($0) == "mc" }
        }
    }

    nonisolated private static func pressAddSpaceButton(dockPID: pid_t, displayID: CGDirectDisplayID?) -> Bool {
        let dock = AXWindowHelper.application(for: dockPID, timeout: AXWindowHelper.sweepTimeout)
        guard let missionControl = children(of: dock).first(where: { identifier($0) == "mc" }) else { return false }
        let displays = children(of: missionControl).filter { identifier($0) == "mc.display" }
        let display = displays.first { element in
            guard let displayID, let value = attribute(element, "AXDisplayID") as? NSNumber else { return false }
            return value.uint32Value == displayID
        } ?? (displays.count == 1 && attribute(displays[0], "AXDisplayID") == nil ? displays.first : nil)
        guard let root = display else { return false }
        let button = descendant(of: root, identifier: "mc.spaces.add", depth: 6)
            ?? descendant(of: root, matching: isAddDesktopButton, depth: 6)
        guard let button else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    /// macOS 26+ exposes Mission Control's add button by title ("Add Desktop") inside "Spaces Bar".
    nonisolated private static func isAddDesktopButton(_ element: AXUIElement) -> Bool {
        guard AXWindowHelper.string(element, kAXRoleAttribute) == kAXButtonRole else { return false }
        let titles: Set<String> = [
            "add desktop", "add space", "添加桌面", "添加空间", "新增桌面", "新增空间", "添加桌面空间", "新增桌面空间",
            "加入桌面", "加入空間", "デスクトップを追加", "スペースを追加", "데스크탑 추가", "공간 추가",
            "ajouter un bureau", "ajouter un espace", "añadir escritorio", "añadir un espacio",
            "adicionar área de trabalho", "adicionar um espaço",
        ]
        let title = (AXWindowHelper.string(element, kAXTitleAttribute) ?? "").lowercased()
        let description = (AXWindowHelper.string(element, kAXDescriptionAttribute) ?? "").lowercased()
        return titles.contains(title) || titles.contains(description)
    }

    nonisolated private static func descendant(of root: AXUIElement, identifier wanted: String, depth: Int) -> AXUIElement? {
        descendant(of: root, depth: depth) { identifier($0) == wanted }
    }

    nonisolated private static func descendant(of root: AXUIElement, matching predicate: (AXUIElement) -> Bool, depth: Int) -> AXUIElement? {
        descendant(of: root, depth: depth, matching: predicate)
    }

    nonisolated private static func descendant(of root: AXUIElement, depth: Int, matching predicate: (AXUIElement) -> Bool) -> AXUIElement? {
        var level = [root]
        for _ in 0..<depth {
            var next: [AXUIElement] = []
            for element in level {
                for child in children(of: element) {
                    if predicate(child) { return child }
                    next.append(child)
                }
            }
            level = next
        }
        return nil
    }

    nonisolated private static func children(of element: AXUIElement) -> [AXUIElement] {
        (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    nonisolated private static func identifier(_ element: AXUIElement) -> String? {
        AXWindowHelper.string(element, kAXIdentifierAttribute)
    }

    nonisolated private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func toggleMissionControl() -> Bool {
        DesktopRevealBridge.send("com.apple.expose.awake")
    }

    // MARK: Shortcut & Displays

    private static func shortcut(_ direction: Int) throws -> SpaceSwitchShortcut {
        let hotKeys = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
        guard let shortcut = WindowSpaceLayout.shortcut(direction: direction, symbolicHotKeys: hotKeys) else {
            throw WindowSpaceError.shortcutDisabled(direction: direction)
        }
        return shortcut
    }

    private static func post(_ shortcut: SpaceSwitchShortcut) async throws {
        try Task.checkCancellation()
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: shortcut.keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: shortcut.keyCode, keyDown: false)
        else { throw WindowSpaceError.spacesUnavailable }
        down.flags = CGEventFlags(rawValue: shortcut.flags)
        up.flags = down.flags
        down.post(tap: .cghidEventTap)
        defer { up.post(tap: .cghidEventTap) }
        try await Task.sleep(for: .milliseconds(20))
    }

    /// Display under the frame's center, in AX (top-left) coordinates.
    private static func screen(containing axFrame: CGRect) -> NSScreen? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        let geometry = AXDisplayGeometry(screens: screens)
        let center = CGPoint(x: axFrame.midX, y: axFrame.midY)
        return screens.first { geometry.flip($0.frame).contains(center) }
            ?? screens.max { geometry.flip($0.frame).intersection(axFrame).area < geometry.flip($1.frame).intersection(axFrame).area }
    }

    private static func displayID(containing axFrame: CGRect) -> CGDirectDisplayID? {
        screen(containing: axFrame).flatMap(displayID(of:))
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private static func uuid(of displayID: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    private static func displayIdentifier(containing axFrame: CGRect) -> String? {
        displayID(containing: axFrame).flatMap(uuid(of:))
    }

    private static func cursorDisplayIdentifier() -> String? {
        guard let location = CGEvent(source: nil)?.location else { return nil }
        return displayIdentifier(containing: CGRect(origin: location, size: CGSize(width: 1, height: 1)))
    }
}

/// Moves an AX element across the AX queue boundary.
private struct AXBox: @unchecked Sendable {
    let element: AXUIElement
    init(_ element: AXUIElement) { self.element = element }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import MachO

/// Failures surfaced to the user as a toast. `messageKey` is a Chinese base key in the App's `Localizable` table.
public enum WindowSpaceError: Error, Equatable, Sendable {
    case accessibility
    case spacesUnavailable
    case shortcutDisabled(direction: Int)
    case firstSpace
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
                let type = (space["type"] as? NSNumber)?.intValue ?? 0
                return ManagedSpace(id: id, isFullScreen: type == 4 || space["TileLayoutManager"] != nil)
            }
            return spaces.isEmpty ? nil : DisplaySpaces(displayIdentifier: identifier, spaces: spaces, currentID: currentID)
        }
    }

    private static func spaceID(_ space: [String: Any]) -> UInt64? {
        ((space["ManagedSpaceID"] ?? space["id64"]) as? NSNumber)?.uint64Value
    }

    /// Picks the display entry for a window or for the active Space.
    public static func display(identifier: String?, activeSpaceID: UInt64?, in displays: [DisplaySpaces]) -> DisplaySpaces? {
        if let identifier, let match = displays.first(where: { $0.displayIdentifier.caseInsensitiveCompare(identifier) == .orderedSame }) {
            return match
        }
        if let activeSpaceID, let match = displays.first(where: { $0.currentID == activeSpaceID }) { return match }
        // With "Displays have separate Spaces" off the window server reports a single "Main" entry.
        return displays.count == 1 ? displays.first : nil
    }

    /// Display a Space switch acts on. The pointer's display wins when it has several Spaces,
    /// matching the system shortcut; a single-Space display falls back to the active display,
    /// then to the first display with Spaces to switch between.
    public static func switchDisplay(pointerIdentifier: String?, activeSpaceID: UInt64?, displays: [DisplaySpaces]) -> DisplaySpaces? {
        if let pointerIdentifier,
           let pointer = displays.first(where: { $0.displayIdentifier.caseInsensitiveCompare(pointerIdentifier) == .orderedSame }) {
            if pointer.spaces.count > 1 { return pointer }
        } else if displays.count == 1 {
            return displays.first
        }
        if let activeSpaceID,
           let active = displays.first(where: { $0.currentID == activeSpaceID }),
           active.spaces.count > 1 {
            return active
        }
        return displays.first { $0.spaces.count > 1 } ?? displays.first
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
        guard let value = entry["value"] as? [String: Any],
              let parameters = value["parameters"] as? [NSNumber], parameters.count >= 3 else { return fallback }
        let keyCode = parameters[1].intValue
        guard keyCode >= 0, keyCode != 0xFFFF else { return nil }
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

/// Read-only SkyLight queries plus the direct display/Space switch. They work with SIP enabled
/// and degrade to `nil`/`false` when the symbols disappear.
enum SpacesServerBridge {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias ActiveSpace = @convention(c) (Int32) -> UInt64
    private typealias SetCurrentSpace = @convention(c) (Int32, CFString, UInt64) -> Int32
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
        return parsed.isEmpty ? nil : parsed
    }

    static func activeSpaceID() -> UInt64? {
        guard let connection, let sym = symbol("SLSGetActiveSpace", "CGSGetActiveSpace") else { return nil }
        let id = unsafeBitCast(sym, to: ActiveSpace.self)(connection)
        return id == 0 ? nil : id
    }

    /// Switches `displayIdentifier` to `spaceID` directly in the window server, without
    /// synthetic input. Returns `true` when the call was accepted; callers verify the result.
    static func setCurrentSpace(displayIdentifier: String, spaceID: UInt64) -> Bool {
        guard let connection,
              let sym = symbol("CGSManagedDisplaySetCurrentSpace", "SLSManagedDisplaySetCurrentSpace") else { return false }
        let set = unsafeBitCast(sym, to: SetCurrentSpace.self)
        return set(connection, displayIdentifier as CFString, spaceID) == 0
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

// MARK: - Bridged Window Management Operations

/// The bridged WindowServer operations introduced with macOS 26. They are ObjC classes plus a
/// local dispatch function in SkyLight, only dispatch while AppKit is loaded, and some later
/// releases refuse them. Callers always verify the outcome by re-querying the window server and
/// keep the synthetic-input/Mission Control fallbacks.
@MainActor
enum SpacesBridge {
    private typealias AsyncPerform = @convention(c) (UnsafeMutableRawPointer) -> Int64
    private typealias SyncPerform = @convention(c) (UnsafeMutableRawPointer) -> Unmanaged<AnyObject>?
    private typealias AllocFn = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
    private typealias MoveInitFn = @convention(c) (AnyObject, Selector, NSArray, UInt64) -> Unmanaged<AnyObject>?
    private typealias CreateInitFn = @convention(c) (AnyObject, Selector, UInt32, NSDictionary) -> Unmanaged<AnyObject>?
    private typealias DestroyInitFn = @convention(c) (AnyObject, Selector, UInt64) -> Unmanaged<AnyObject>?
    private typealias SpaceIDFn = @convention(c) (AnyObject, Selector) -> UInt64

    private static let skyLightPath = "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight"
    nonisolated(unsafe) private static let skyLightHandle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_LAZY
    )

    private static let asyncPerform: AsyncPerform? = symbol(
        "__ZL54SLSPerformAsynchronousBridgedWindowManagementOperationP47SLSAsynchronousBridgedWindowManagementOperation"
    ).map { unsafeBitCast($0, to: AsyncPerform.self) }

    private static let syncPerform: SyncPerform? = symbol(
        "__ZL54_SLSPerformSynchronousBridgedWindowManagementOperationP46SLSSynchronousBridgedWindowManagementOperation"
    ).map { unsafeBitCast($0, to: SyncPerform.self) }

    /// Operations are asynchronous; keep them alive until the window server applies them.
    private static var retained: [AnyObject] = []

    static var supportsMove: Bool {
        asyncPerform != nil && NSClassFromString("SLSBridgedMoveWindowsToManagedSpaceOperation") != nil
    }

    static var supportsSpaceCreation: Bool {
        syncPerform != nil && NSClassFromString("SLSBridgedSpaceCreateOperation") != nil
    }

    /// Asks the bridge to move `windowID` to `spaceID`. `true` means submitted, not applied.
    static func moveWindow(_ windowID: CGWindowID, to spaceID: UInt64) -> Bool {
        guard let asyncPerform,
              let cls = NSClassFromString("SLSBridgedMoveWindowsToManagedSpaceOperation"),
              let allocated = allocate(cls) else { return false }
        let selector = Selector(("initWithWindows:spaceID:"))
        guard let imp = class_getMethodImplementation(cls, selector),
              let initialized = unsafeBitCast(imp, to: MoveInitFn.self)(
                  allocated.takeUnretainedValue(), selector, [NSNumber(value: windowID)], spaceID
              ) else { return false }
        let operation = initialized.takeRetainedValue()
        _ = asyncPerform(Unmanaged.passUnretained(operation).toOpaque())
        retain(operation)
        return true
    }

    /// Creates a Space on the active display and returns its Space ID.
    static func createSpace() -> UInt64? {
        guard let syncPerform,
              let cls = NSClassFromString("SLSBridgedSpaceCreateOperation"),
              let allocated = allocate(cls) else { return nil }
        let selector = Selector(("initWithOptions:values:"))
        guard let imp = class_getMethodImplementation(cls, selector),
              let initialized = unsafeBitCast(imp, to: CreateInitFn.self)(
                  allocated.takeUnretainedValue(), selector, 0, [:]
              ) else { return nil }
        let operation = initialized.takeRetainedValue()
        // The bridge hands back an unowned (autoreleased) result object.
        guard let result = syncPerform(Unmanaged.passUnretained(operation).toOpaque())?.takeUnretainedValue() else { return nil }
        let spaceSelector = Selector(("spaceID"))
        guard result.responds(to: spaceSelector),
              let resultIMP = class_getMethodImplementation(type(of: result), spaceSelector) else { return nil }
        let id = unsafeBitCast(resultIMP, to: SpaceIDFn.self)(result, spaceSelector)
        return id == 0 ? nil : id
    }

    /// Removes a Space this process created, e.g. when it landed on another display.
    static func destroySpace(_ spaceID: UInt64) {
        guard let asyncPerform,
              let cls = NSClassFromString("SLSBridgedSpaceDestroyOperation"),
              let allocated = allocate(cls) else { return }
        let selector = Selector(("initWithSpaceID:"))
        guard let imp = class_getMethodImplementation(cls, selector),
              let initialized = unsafeBitCast(imp, to: DestroyInitFn.self)(
                  allocated.takeUnretainedValue(), selector, spaceID
              ) else { return }
        let operation = initialized.takeRetainedValue()
        _ = asyncPerform(Unmanaged.passUnretained(operation).toOpaque())
        retain(operation)
    }

    /// Raw `alloc` result. Ownership of the single +1 stays with the caller so the
    /// `init...` result below is never claimed twice.
    private static func allocate(_ cls: AnyClass) -> Unmanaged<AnyObject>? {
        let selector = Selector(("alloc"))
        guard let metaclass = object_getClass(cls),
              let imp = class_getMethodImplementation(metaclass, selector) else { return nil }
        return unsafeBitCast(imp, to: AllocFn.self)(cls, selector)
    }

    private static func retain(_ operation: AnyObject) {
        retained.append(operation)
        if retained.count > 4 { retained.removeFirst(retained.count - 4) }
    }

    /// Reads a local SkyLight symbol from the loaded shared-cache image. `dlsym` only sees
    /// exported symbols, and the bridge entry points are file-local C++ functions.
    private static func symbol(_ name: String) -> UnsafeMutableRawPointer? {
        _ = skyLightHandle
        for index in 0..<_dyld_image_count() {
            guard let image = _dyld_get_image_name(index), String(cString: image) == skyLightPath else { continue }
            let header = _dyld_get_image_header(index).withMemoryRebound(to: mach_header_64.self, capacity: 1) { $0 }
            let slide = UInt(_dyld_get_image_vmaddr_slide(index))
            var cursor = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
            var linkedit: segment_command_64?
            var symtab: symtab_command?
            for _ in 0..<Int(header.pointee.ncmds) {
                let command = cursor.load(as: load_command.self)
                if command.cmd == UInt32(LC_SEGMENT_64) {
                    let segment = cursor.load(as: segment_command_64.self)
                    let segmentName = withUnsafeBytes(of: segment.segname) {
                        String(cString: $0.bindMemory(to: CChar.self).baseAddress!)
                    }
                    if segmentName == "__LINKEDIT" { linkedit = segment }
                } else if command.cmd == UInt32(LC_SYMTAB) {
                    symtab = cursor.load(as: symtab_command.self)
                }
                cursor = cursor.advanced(by: Int(command.cmdsize))
            }
            guard let symtab, let linkedit else { break }
            let base = slide + UInt(linkedit.vmaddr) - UInt(linkedit.fileoff)
            guard let strings = UnsafePointer<CChar>(bitPattern: base + UInt(symtab.stroff)),
                  let symbols = UnsafePointer<nlist_64>(bitPattern: base + UInt(symtab.symoff)) else { break }
            for index in 0..<Int(symtab.nsyms) {
                let offset = symbols[index].n_un.n_strx
                guard offset != 0, String(cString: strings + Int(offset)) == name else { continue }
                return UnsafeMutableRawPointer(bitPattern: slide + UInt(symbols[index].n_value))
            }
            break
        }
        return nil
    }
}

// MARK: - Controller

/// Space switching without SIP changes: the window server's direct display switch, the bridged
/// window move operation, and synthetic-input/Mission Control fallbacks for older systems.
@MainActor
enum WindowSpaceController {
    static let switchSettleTimeout = Duration.milliseconds(900)
    static let bridgeApplyTimeout = Duration.milliseconds(800)
    static let pollInterval = Duration.milliseconds(40)

    struct MoveTarget {
        let pid: pid_t
        /// `nil` for Asky's own windows, which cannot be hit-tested through AX from the main thread.
        let window: AXUIElement?
        /// Window server ID used by the bridged move operation.
        let windowID: CGWindowID?
        let frame: CGRect
        let trafficLights: CGRect?
        let isFullScreen: Bool
    }

    // MARK: Switching

    static func switchSpace(_ direction: Int) async throws {
        guard AXIsProcessTrusted() else { throw WindowSpaceError.accessibility }
        guard let displays = SpacesServerBridge.displays() else {
            // Without the display list there is nothing to validate; post the system shortcut.
            post(try shortcut(direction))
            HapticFeedback.perform(.medium)
            return
        }
        let pointer = cursorDisplayIdentifier()
        guard let display = WindowSpaceLayout.switchDisplay(
            pointerIdentifier: pointer, activeSpaceID: SpacesServerBridge.activeSpaceID(), displays: displays
        ) else { throw WindowSpaceError.spacesUnavailable }
        guard case .neighbor(let destination) = try WindowSpaceLayout.step(on: display, direction: direction, createsAtEnd: false) else {
            throw WindowSpaceError.lastSpace
        }
        if SpacesServerBridge.setCurrentSpace(displayIdentifier: display.displayIdentifier, spaceID: destination.id),
           await waitForCurrentSpace(destination.id, on: display.displayIdentifier) {
            HapticFeedback.perform(.medium)
            return
        }
        // Fall back to the system shortcut on systems without the direct switch. The shortcut
        // only acts on the display under the pointer, so it helps when that is our target.
        if let pointer, pointer.caseInsensitiveCompare(display.displayIdentifier) == .orderedSame {
            post(try shortcut(direction))
            HapticFeedback.perform(.medium)
            return
        }
        throw WindowSpaceError.spacesUnavailable
    }

    // MARK: Moving

    static func moveWindow(_ target: MoveTarget, direction: Int, createsSpaceAtEnd: Bool) async throws {
        guard AXIsProcessTrusted() else { throw WindowSpaceError.accessibility }
        guard !target.isFullScreen else { throw WindowSpaceError.fullScreenWindow }
        let identifier = displayIdentifier(containing: target.frame)
        guard let displays = SpacesServerBridge.displays(),
              var display = WindowSpaceLayout.display(identifier: identifier, activeSpaceID: SpacesServerBridge.activeSpaceID(), in: displays)
        else { throw WindowSpaceError.spacesUnavailable }
        if display.current?.isFullScreen == true { throw WindowSpaceError.fullScreenWindow }

        var step = try WindowSpaceLayout.step(on: display, from: spaceIndex(of: target, in: display),
                                               direction: direction, createsAtEnd: createsSpaceAtEnd)
        if step == .createSpace {
            display = try await addSpace(after: display, screenFrame: target.frame)
            step = try WindowSpaceLayout.step(on: display, from: spaceIndex(of: target, in: display),
                                               direction: direction, createsAtEnd: false)
        }
        guard case .neighbor(let destination) = step else { throw WindowSpaceError.spaceCreationFailed }
        guard !destination.isFullScreen else { throw WindowSpaceError.targetSpaceFullScreen }

        if let windowID = target.windowID, await moveWithBridge(windowID, to: destination.id) {
            // Follow the window so it stays visible on the destination Space.
            if SpacesServerBridge.setCurrentSpace(displayIdentifier: display.displayIdentifier, spaceID: destination.id) {
                _ = await waitForCurrentSpace(destination.id, on: display.displayIdentifier)
            }
            HapticFeedback.perform(.medium)
            return
        }

        // Fallback for systems without the bridged move: hold the title bar while the Space changes.
        guard let grab = await dragHandle(for: target) else { throw WindowSpaceError.noDragHandle }
        try await carry(from: grab, with: try shortcut(direction), expecting: destination.id, on: display.displayIdentifier)
        HapticFeedback.perform(.medium)
    }

    /// Index of the Space the target window currently lives in. Falls back to the display's
    /// current Space when the window server cannot tell which Space holds the window.
    private static func spaceIndex(of target: MoveTarget, in display: DisplaySpaces) -> Int? {
        guard let windowID = target.windowID,
              let spaces = SpacesServerBridge.spaces(forWindow: windowID) else { return display.currentIndex }
        return spaces.lazy.compactMap { id in display.spaces.firstIndex { $0.id == id } }.first ?? display.currentIndex
    }

    private static func moveWithBridge(_ windowID: CGWindowID, to destination: UInt64) async -> Bool {
        guard SpacesBridge.supportsMove, SpacesBridge.moveWindow(windowID, to: destination) else { return false }
        let clock = ContinuousClock()
        let deadline = clock.now + bridgeApplyTimeout
        while clock.now < deadline {
            if SpacesServerBridge.spaces(forWindow: windowID)?.contains(destination) == true { return true }
            try? await Task.sleep(for: pollInterval)
        }
        return false
    }

    /// Holds the window by its title bar while the Space changes, so the window server takes it along.
    private static func carry(from grab: CGPoint, with shortcut: SpaceSwitchShortcut,
                              expecting destination: UInt64, on identifier: String) async throws {
        let restore = CGEvent(source: nil)?.location
        let source = CGEventSource(stateID: .privateState)
        func mouse(_ type: CGEventType, _ point: CGPoint) {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return }
            event.flags = []
            if type != .mouseMoved { event.setIntegerValueField(.mouseEventClickState, value: 1) }
            event.post(tap: .cghidEventTap)
        }
        mouse(.mouseMoved, grab)
        try? await Task.sleep(for: .milliseconds(50))
        mouse(.leftMouseDown, grab)
        defer {
            mouse(.leftMouseUp, grab)
            if let restore { CGWarpMouseCursorPosition(restore) }
        }
        try? await Task.sleep(for: .milliseconds(100))
        mouse(.leftMouseDragged, CGPoint(x: grab.x + 1, y: grab.y))
        try? await Task.sleep(for: .milliseconds(50))
        mouse(.leftMouseDragged, grab)
        try? await Task.sleep(for: .milliseconds(100))
        post(shortcut)
        guard await waitForCurrentSpace(destination, on: identifier) else { throw WindowSpaceError.moveFailed }
        // Let the Space animation finish before the drop.
        try? await Task.sleep(for: .milliseconds(250))
    }

    private static func waitForCurrentSpace(_ id: UInt64, on identifier: String) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + switchSettleTimeout
        while clock.now < deadline {
            if let displays = SpacesServerBridge.displays(),
               WindowSpaceLayout.display(identifier: identifier, activeSpaceID: nil, in: displays)?.currentID == id {
                return true
            }
            try? await Task.sleep(for: pollInterval)
        }
        return false
    }

    private static func dragHandle(for target: MoveTarget) async -> CGPoint? {
        let candidates = WindowSpaceLayout.dragHandleCandidates(frame: target.frame, trafficLights: target.trafficLights)
        guard let window = target.window else { return candidates.first }
        let pid = target.pid
        let box = AXBox(window)
        return await WindowAXHandle.run {
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, AXWindowHelper.sweepTimeout)
            return candidates.first { isDragHandle(at: $0, of: box.element, pid: pid, system: system) }
        }
    }

    nonisolated private static func isDragHandle(at point: CGPoint, of window: AXUIElement, pid: pid_t, system: AXUIElement) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, let hit else { return false }
        var hitPID: pid_t = 0
        guard AXUIElementGetPid(hit, &hitPID) == .success, hitPID == pid else { return false }
        let role = AXWindowHelper.string(hit, kAXRoleAttribute) ?? ""
        let draggable: Set<String> = [kAXWindowRole, kAXToolbarRole, kAXStaticTextRole, kAXGroupRole, kAXUnknownRole, kAXTabGroupRole]
        guard draggable.contains(role) else { return false }
        if CFEqual(hit, window) { return true }
        guard let owner = AXWindowHelper.element(hit, kAXWindowAttribute) else { return false }
        return CFEqual(owner, window)
    }

    /// Window server ID for an AX window, used by the bridged move operation.
    nonisolated static func windowID(of window: AXUIElement) -> CGWindowID? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        typealias Lookup = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
        var id: CGWindowID = 0
        return unsafeBitCast(symbol, to: Lookup.self)(window, &id) == .success && id != 0 ? id : nil
    }

    // MARK: Creating Spaces

    /// Adds a Space after the display's last Space and returns the refreshed list.
    private static func addSpace(after display: DisplaySpaces, screenFrame: CGRect) async throws -> DisplaySpaces {
        if let created = await createSpaceWithBridge(on: display) { return created }

        // Fallback: press Mission Control's "+" button for the window's display, then close it.
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            throw WindowSpaceError.spaceCreationFailed
        }
        let displayID = displayID(containing: screenFrame)
        let before = display.spaces.count
        guard toggleMissionControl() else { throw WindowSpaceError.spaceCreationFailed }
        var opened = true
        defer { if opened { _ = toggleMissionControl() } }

        let clock = ContinuousClock()
        var pressed = false
        let pressDeadline = clock.now + .seconds(2)
        while clock.now < pressDeadline, !pressed {
            pressed = await WindowAXHandle.run { pressAddSpaceButton(dockPID: dock.processIdentifier, displayID: displayID) }
            if !pressed { try? await Task.sleep(for: .milliseconds(100)) }
        }
        guard pressed else { throw WindowSpaceError.spaceCreationFailed }

        var updated: DisplaySpaces?
        let createDeadline = clock.now + .seconds(2)
        while clock.now < createDeadline {
            if let displays = SpacesServerBridge.displays(),
               let match = WindowSpaceLayout.display(identifier: display.displayIdentifier, activeSpaceID: nil, in: displays),
               match.spaces.count > before {
                updated = match
                break
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
        opened = false
        _ = toggleMissionControl()
        guard let updated else { throw WindowSpaceError.spaceCreationFailed }
        // Wait for Mission Control to close before handing the window over.
        try? await Task.sleep(for: .milliseconds(600))
        return updated
    }

    /// Creates the Space through the bridged window server operation when available and waits
    /// until it is attached to the window's display.
    private static func createSpaceWithBridge(on display: DisplaySpaces) async -> DisplaySpaces? {
        guard SpacesBridge.supportsSpaceCreation, let newID = SpacesBridge.createSpace() else { return nil }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(1.5)
        while clock.now < deadline {
            if let displays = SpacesServerBridge.displays(),
               let match = WindowSpaceLayout.display(identifier: display.displayIdentifier, activeSpaceID: nil, in: displays),
               match.spaces.contains(where: { $0.id == newID }) {
                return match
            }
            try? await Task.sleep(for: .milliseconds(60))
        }
        // The Space landed on another display: remove it again instead of leaking it.
        SpacesBridge.destroySpace(newID)
        return nil
    }

    nonisolated private static func pressAddSpaceButton(dockPID: pid_t, displayID: CGDirectDisplayID?) -> Bool {
        let dock = AXWindowHelper.application(for: dockPID, timeout: AXWindowHelper.sweepTimeout)
        guard let missionControl = children(of: dock).first(where: { identifier($0) == "mc" }) else { return false }
        let displays = children(of: missionControl).filter { identifier($0) == "mc.display" }
        let display = displays.first { element in
            guard let displayID, let value = attribute(element, "AXDisplayID") as? NSNumber else { return false }
            return value.uint32Value == displayID
        } ?? (displays.count == 1 ? displays.first : nil)
        let root = display ?? missionControl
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

    private static func post(_ shortcut: SpaceSwitchShortcut) {
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: shortcut.keyCode, keyDown: down) else { continue }
            event.flags = CGEventFlags(rawValue: shortcut.flags)
            event.post(tap: .cghidEventTap)
            if down { usleep(20_000) }
        }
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

import AppKit
import ApplicationServices
import Contracts
import os

/// Reads front-to-back app recency from the window server without reading `kCGWindowName`
/// (which avoids requiring Screen Recording permission).
enum LauncherWindowZOrder {
    private static let normalLayer = 0

    static func appRanks() -> [pid_t: Int] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let listing = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }
        var ranks: [pid_t: Int] = [:]
        for window in listing {
            guard window[kCGWindowLayer as String] as? Int == normalLayer,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t else { continue }
            if ranks[pid] == nil { ranks[pid] = ranks.count }
        }
        return ranks
    }
}

/// AX messaging is synchronous. Serialize external calls on a dedicated queue,
/// leaving AppKit window access and application activation on MainActor.
struct WindowAXHandle: @unchecked Sendable {
    let application: AXUIElement
    let window: AXUIElement

    private static let queue = DispatchQueue(label: "app.asky.window-ax", qos: .userInitiated)

    static func run<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: body()) }
        }
    }

    func read<T: Sendable>(_ body: @escaping @Sendable (AXUIElement) -> T) async -> T {
        await Self.run { body(window) }
    }

    func write(frame: CGRect, current: CGRect, canResize: Bool, bounds: CGRect,
               anchor: WindowTilingAnchor, voiceOver: Bool) async -> CGRect? {
        await Self.run {
            let restore = canResize && !voiceOver ? AXWindowHelper.suppressEnhancedUserInterface(on: application) : {}
            defer { restore() }
            return AXWindowHelper.writeFrame(frame, to: window, current: current,
                canResize: canResize, destinationBounds: bounds, anchor: anchor)
        }
    }
}

/// Low-level Accessibility helpers modeled after Tinycast's `AXWindowAccess` & `WindowMover`.
enum AXWindowHelper {
    static let messagingTimeout: Float = 1.0
    static let sweepTimeout: Float = 0.2
    static let fullScreenPollMessagingTimeout: Float = 0.5
    static let clampTolerance: CGFloat = 2
    static var fullScreenAttribute: CFString { "AXFullScreen" as CFString }
    static var fullScreenButtonAttribute: CFString { "AXFullScreenButton" as CFString }
    static var enhancedUIAttribute: CFString { "AXEnhancedUserInterface" as CFString }
    static let fullScreenSettleDelay = Duration.milliseconds(750)
    static let fullScreenPollInterval = Duration.milliseconds(100)
    static let fullScreenTimeout = Duration.seconds(2)

    enum FullScreenRequest { case sent, unconfirmed }

    static func application(for pid: pid_t, timeout: Float = messagingTimeout) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return app
    }

    /// On-screen window listing straight from the window server, front to back. Thread-safe and
    /// Accessibility-free, so a background queue can consult it before issuing any AX call.
    static func onScreenWindowListing() -> [[String: Any]]? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        return CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]
    }

    /// Owner PID of the frontmost on-screen window containing `point`, in the global
    /// top-left-origin space shared by `CGEvent` locations, `CGWindowList` bounds and
    /// `AXUIElementCopyElementAtPosition`. `nil` when no listed window covers the point.
    static func topmostWindowOwnerPID(at point: CGPoint, listing: [[String: Any]]) -> pid_t? {
        for info in listing {
            guard let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.contains(point),
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t else { continue }
            return pid
        }
        return nil
    }

    /// Hard defence for background AX hit-tests. HIServices answers same-process requests
    /// in-process on the calling thread, so `AXUIElementCopyElementAtPosition` can re-enter
    /// `NSApplication.accessibilityHitTest(_:)` and any `@MainActor` SwiftUI body, tripping the
    /// Swift Concurrency isolation assertion (SIGTRAP). Fails closed when the window server
    /// listing is unavailable.
    static func blocksBackgroundHitTest(at point: CGPoint, ownPID: pid_t = getpid(),
                                        listing: [[String: Any]]? = onScreenWindowListing()) -> Bool {
        guard let listing else { return true }
        return topmostWindowOwnerPID(at: point, listing: listing) == ownPID
    }

    /// System-wide AX hit-test. Only call from a path that already proved the point is not over
    /// this process — see `blocksBackgroundHitTest(at:ownPID:listing:)`.
    static func systemWideHitTest(at point: CGPoint) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.1)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success else {
            return nil
        }
        return hit
    }

    static func windows(in application: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return [] }
        return windows
    }

    static func targetWindow(in application: AXUIElement) -> AXUIElement? {
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let window = element(application, attribute), isEligibleMoveTarget(window) { return window }
        }
        return windows(in: application).first(where: isEligibleMoveTarget)
    }

    static func isEligibleMoveTarget(_ window: AXUIElement) -> Bool {
        guard AXUIElementSetMessagingTimeout(window, messagingTimeout) == .success else { return false }
        guard string(window, kAXRoleAttribute) == (kAXWindowRole as String) else { return false }
        if bool(window, kAXMinimizedAttribute) == true { return false }
        return frame(of: window) != nil
    }

    static func fullScreenState(_ window: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, fullScreenAttribute, &value) == .success else { return nil }
        return (value as? Bool) ?? false
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        guard let origin = point(window, kAXPositionAttribute),
              let size = size(window, kAXSizeAttribute) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func setPosition(_ origin: CGPoint, on window: AXUIElement) -> Bool {
        var origin = origin
        guard let value = AXValueCreate(.cgPoint, &origin) else { return false }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success
    }

    static func setSize(_ size: CGSize, on window: AXUIElement) -> Bool {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        return AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) == .success
    }

    static func point(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        guard let value = axValue(element, attribute, type: .cgPoint) else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(value, .cgPoint, &point) else { return nil }
        return point
    }

    static func size(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        guard let value = axValue(element, attribute, type: .cgSize) else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(value, .cgSize, &size) else { return nil }
        return size
    }

    static func axValue(_ element: AXUIElement, _ attribute: String, type: AXValueType) -> AXValue? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = value as! AXValue
        return AXValueGetType(axValue) == type ? axValue : nil
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? Bool
    }

    static func isSettable(_ attribute: String, on element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success else {
            return false
        }
        return settable.boolValue
    }

    /// Temporarily clears `AXEnhancedUserInterface` (never while VoiceOver is active) so Chrome/Electron
    /// apps do not lag or reject cross-display resize/move calls.
    static func suppressEnhancedUserInterface(on application: AXUIElement) -> () -> Void {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, enhancedUIAttribute, &value) == .success,
              (value as? Bool) == true else { return {} }
        AXUIElementSetAttributeValue(application, enhancedUIAttribute, kCFBooleanFalse)
        return { AXUIElementSetAttributeValue(application, enhancedUIAttribute, kCFBooleanTrue) }
    }

    static func writeFrame(
        _ target: CGRect, to window: AXUIElement, current: CGRect,
        canResize: Bool, destinationBounds: CGRect,
        anchor: WindowTilingAnchor = .centered
    ) -> CGRect? {
        guard canResize else {
            let slot = LauncherWindowDisplayLayout.clamped(
                anchor.place(current.size, in: target),
                into: destinationBounds
            )
            guard setPosition(LauncherWindowDisplayLayout.rounded(slot).origin, on: window) else { return nil }
            return frame(of: window) ?? current
        }

        return writeResizableFrame(target, current: current, bounds: destinationBounds, anchor: anchor,
            setPosition: { setPosition($0, on: window) }, setSize: { setSize($0, on: window) },
            readFrame: { frame(of: window) })
    }

    static func writeResizableFrame(
        _ target: CGRect, current: CGRect, bounds: CGRect, anchor: WindowTilingAnchor,
        setPosition: (CGPoint) -> Bool, setSize: (CGSize) -> Bool, readFrame: () -> CGRect?
    ) -> CGRect? {
        // Growing from the old origin can clip the size to the remaining space.
        // Retry once from the target origin even when already on the destination display.
        var actual = current
        for _ in 0..<2 {
            if actual.origin != target.origin && !setPosition(target.origin) { return nil }
            if actual.size != target.size { _ = setSize(target.size) }
            guard let measured = readFrame() else { return nil }
            actual = measured
            if actual.size == target.size { break }
        }
        // Only a persistent size constraint should change the requested anchor.
        let fitted = anchor.fitted(actual.size, in: target, bounds: bounds)
        guard actual.origin != fitted.origin else { return actual }
        guard setPosition(fitted.origin) else {
            if actual.size != current.size { _ = setSize(current.size) }
            return nil
        }
        return readFrame()
    }

    static func requestFullScreen(_ wanted: Bool, on window: AXUIElement) -> FullScreenRequest? {
        if isSettable(fullScreenAttribute as String, on: window) {
            let result = AXUIElementSetAttributeValue(
                window, fullScreenAttribute, wanted ? kCFBooleanTrue : kCFBooleanFalse
            )
            return result == .success ? .sent : .unconfirmed
        }
        guard let button = element(window, fullScreenButtonAttribute as String),
              AXUIElementSetMessagingTimeout(button, messagingTimeout) == .success,
              AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else { return nil }
        return .sent
    }

    @MainActor static func confirmFullScreen(
        _ request: FullScreenRequest, on handle: WindowAXHandle, wanted: Bool
    ) async -> Bool {
        guard request == .unconfirmed else { return true }
        let deadline = ContinuousClock.now + fullScreenTimeout
        while ContinuousClock.now < deadline {
            let state = await handle.read { element in
                AXUIElementSetMessagingTimeout(element, fullScreenPollMessagingTimeout)
                defer { AXUIElementSetMessagingTimeout(element, messagingTimeout) }
                return fullScreenState(element)
            }
            if state == wanted { return true }
            do { try await Task.sleep(for: fullScreenPollInterval) } catch { return false }
        }
        return false
    }

    @MainActor static func fullScreenOccupiedDisplays(
        displays: [CGRect], geometry: AXDisplayGeometry, excluding source: Int
    ) async -> Set<Int> {
        var occupied: Set<Int> = []
        let ownPID = getpid()

        // Check Asky's own fullscreen windows first (calling AX on our own process would stall main).
        for window in NSApp.windows where window.isVisible && window.styleMask.contains(.fullScreen) {
            let axFrame = geometry.flip(window.frame)
            if let display = LauncherWindowDisplayLayout.source(for: axFrame, displays: displays),
               display != source {
                occupied.insert(display)
            }
        }

        return await WindowAXHandle.run { [occupied] in
            externalOccupiedDisplays(displays: displays, excluding: source, occupied: occupied, ownPID: ownPID)
        }
    }

    private static func externalOccupiedDisplays(displays: [CGRect], excluding source: Int,
                                                 occupied initial: Set<Int>, ownPID: pid_t) -> Set<Int> {
        var occupied = initial
        // Narrow candidate PIDs using per-app layer-0 on-screen bounds union per display (no kCGWindowName read).
        // Aggregating per PID catches Chrome's immersive fullscreen (which splits toolbar and content into
        // separate layer-0 windows) as well as notch/menu-bar insets and Split View tiles.
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let listing = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return occupied
        }
        var unionByDisplayAndPID: [Int: [pid_t: CGRect]] = [:]
        for info in listing {
            guard info[kCGWindowLayer as String] as? Int == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  pid != ownPID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  !bounds.isEmpty,
                  let displayIndex = LauncherWindowDisplayLayout.source(for: bounds, displays: displays),
                  displayIndex != source,
                  !occupied.contains(displayIndex) else { continue }
            var byPID = unionByDisplayAndPID[displayIndex] ?? [:]
            if let existing = byPID[pid] {
                byPID[pid] = existing.union(bounds)
            } else {
                byPID[pid] = bounds
            }
            unionByDisplayAndPID[displayIndex] = byPID
        }
        var candidatesByDisplay: [Int: Set<pid_t>] = [:]
        for (displayIndex, byPID) in unionByDisplayAndPID {
            let display = displays[displayIndex]
            for (pid, unionBounds) in byPID where LauncherWindowDisplayLayout.isFullScreenCandidate(unionBounds, display: display) {
                candidatesByDisplay[displayIndex, default: []].insert(pid)
            }
        }

        for (displayIndex, pids) in candidatesByDisplay {
            for pid in pids {
                let app = application(for: pid, timeout: sweepTimeout)
                for window in windows(in: app) {
                    AXUIElementSetMessagingTimeout(window, sweepTimeout)
                    guard fullScreenState(window) == true,
                          let windowFrame = frame(of: window),
                          LauncherWindowDisplayLayout.source(for: windowFrame, displays: displays) == displayIndex
                    else { continue }
                    occupied.insert(displayIndex)
                    break
                }
                if occupied.contains(displayIndex) { break }
            }
        }
        return occupied
    }

    @MainActor static func moveExternalWindow(
        _ window: AXUIElement, in application: AXUIElement, direction: Int,
        revalidate: (() async throws -> Void)? = nil
    ) async throws {
        guard direction == -1 || direction == 1, NSScreen.screens.count > 1 else {
            throw WindowSearchError.unavailable
        }
        guard AXUIElementSetMessagingTimeout(window, messagingTimeout) == .success else { throw WindowSearchError.unavailable }
        let ax = WindowAXHandle(application: application, window: window)
        let wasFullScreen = await ax.read { fullScreenState($0) == true }

        // Verify a non-fullscreen destination exists before touching fullscreen state.
        func resolveDisplayPlan() async throws -> (current: CGRect, displays: [CGRect], source: Int, target: Int, destinationVisible: CGRect, desired: CGRect) {
            guard let original = await ax.read({ frame(of: $0) }) else { throw WindowSearchError.unavailable }
            let screens = NSScreen.screens
            guard screens.count > 1 else { throw WindowSearchError.unavailable }
            let geometry = AXDisplayGeometry(screens: screens)
            let displays = screens.map { geometry.flip($0.frame) }
            guard let source = LauncherWindowDisplayLayout.source(for: original, displays: displays) else {
                throw WindowSearchError.unavailable
            }
            let occupied = await fullScreenOccupiedDisplays(displays: displays, geometry: geometry, excluding: source)
            guard let target = LauncherWindowDisplayLayout.target(
                for: original, displays: displays, direction: direction, excluded: occupied
            ) else {
                throw occupied.isEmpty ? WindowSearchError.unavailable : WindowSearchError.targetDisplayFullScreen
            }
            let sourceVisible = geometry.flip(screens[source].visibleFrame)
            let destinationVisible = geometry.flip(screens[target].visibleFrame)
            let desired = LauncherWindowDisplayLayout.proportionalFrame(
                for: original, source: sourceVisible, destination: destinationVisible
            )
            return (original, displays, source, target, destinationVisible, desired)
        }

        _ = try await resolveDisplayPlan()

        if wasFullScreen {
            guard let request = await ax.read({ requestFullScreen(false, on: $0) }) else {
                throw WindowSearchError.fullScreenDisplayMove
            }
            guard await confirmFullScreen(request, on: ax, wanted: false) else {
                throw WindowSearchError.fullScreenDisplayMove
            }
            try await Task.sleep(for: fullScreenSettleDelay)
            try await revalidate?()
        }

        let plan = try await resolveDisplayPlan()
        let capabilities = await ax.read { (isSettable(kAXPositionAttribute, on: $0), isSettable(kAXSizeAttribute, on: $0)) }
        try Task.checkCancellation()
        guard capabilities.0 else { throw WindowSearchError.unavailable }
        let applied = await ax.write(frame: plan.desired, current: plan.current, canResize: capabilities.1,
            bounds: plan.destinationVisible, anchor: .centered, voiceOver: NSWorkspace.shared.isVoiceOverEnabled)
        guard let applied else { throw WindowSearchError.unavailable }

        // Confirm the window landed on the destination display (without rejecting app min-size/grid snaps).
        var landed = LauncherWindowDisplayLayout.source(for: applied, displays: plan.displays) == plan.target
        if !landed {
            for _ in 0..<8 {
                try await Task.sleep(for: .milliseconds(80))
                try await revalidate?()
                if let actual = await ax.read({ frame(of: $0) }),
                   LauncherWindowDisplayLayout.source(for: actual, displays: plan.displays) == plan.target {
                    landed = true
                    break
                }
            }
        }
        guard landed else { throw WindowSearchError.unavailable }

        if wasFullScreen {
            _ = await ax.read { requestFullScreen(true, on: $0) }
        }
    }

    @MainActor static func moveOwnWindow(_ window: NSWindow, direction: Int) async throws {
        guard direction == -1 || direction == 1, window.isVisible, window.isMovable else {
            throw WindowSearchError.unavailable
        }
        let screens = NSScreen.screens
        guard screens.count > 1 else { throw WindowSearchError.unavailable }

        func resolvePlan() async throws -> (geometry: AXDisplayGeometry, targetVisible: CGRect, desired: CGRect) {
            let liveScreens = NSScreen.screens
            guard liveScreens.count > 1 else { throw WindowSearchError.unavailable }
            let geometry = AXDisplayGeometry(screens: liveScreens)
            let current = geometry.flip(window.frame)
            let displays = liveScreens.map { geometry.flip($0.frame) }
            guard let source = LauncherWindowDisplayLayout.source(for: current, displays: displays) else {
                throw WindowSearchError.unavailable
            }
            let occupied = await fullScreenOccupiedDisplays(displays: displays, geometry: geometry, excluding: source)
            guard let target = LauncherWindowDisplayLayout.target(
                for: current, displays: displays, direction: direction, excluded: occupied
            ) else {
                throw occupied.isEmpty ? WindowSearchError.unavailable : WindowSearchError.targetDisplayFullScreen
            }
            let sourceVisible = geometry.flip(liveScreens[source].visibleFrame)
            let targetVisible = geometry.flip(liveScreens[target].visibleFrame)
            let desired = LauncherWindowDisplayLayout.proportionalFrame(
                for: current, source: sourceVisible, destination: targetVisible
            )
            return (geometry, targetVisible, desired)
        }

        _ = try await resolvePlan()
        let wasFullScreen = window.styleMask.contains(.fullScreen)
        if wasFullScreen {
            window.toggleFullScreen(nil)
            let deadline = ContinuousClock.now + fullScreenTimeout
            while window.styleMask.contains(.fullScreen), ContinuousClock.now < deadline {
                try await Task.sleep(for: fullScreenPollInterval)
            }
            guard !window.styleMask.contains(.fullScreen) else { throw WindowSearchError.fullScreenDisplayMove }
            try await Task.sleep(for: fullScreenSettleDelay)
        }

        let plan = try await resolvePlan()
        let canResize = window.styleMask.contains(.resizable)
        let currentAX = plan.geometry.flip(window.frame)
        var targetAX = canResize
            ? plan.desired
            : LauncherWindowDisplayLayout.clamped(
                LauncherWindowDisplayLayout.centered(currentAX.size, in: plan.desired),
                into: plan.targetVisible
            )
        targetAX = LauncherWindowDisplayLayout.rounded(targetAX)
        window.setFrame(plan.geometry.flip(targetAX), display: true)

        let actualAX = plan.geometry.flip(window.frame)
        if abs(actualAX.width - targetAX.width) > clampTolerance
            || abs(actualAX.height - targetAX.height) > clampTolerance
        {
            let reseated = LauncherWindowDisplayLayout.clamped(
                LauncherWindowDisplayLayout.centered(actualAX.size, in: plan.desired),
                into: plan.targetVisible
            )
            window.setFrameOrigin(plan.geometry.flip(LauncherWindowDisplayLayout.rounded(reseated)).origin)
        }

        if wasFullScreen, window.styleMask.contains(.resizable) {
            window.toggleFullScreen(nil)
        }
    }
}

/// A panel-scoped snapshot identifies exact windows even when titles match.
public final class LauncherWindowSnapshot: @unchecked Sendable {
    public struct Entry: Sendable {
        public let id: String
        public let title: String
        public let application: String
        public let applicationPath: String
        public let isMinimized: Bool
        public let appRank: Int
        public let processIdentifier: pid_t

        public init(
            id: String, title: String, application: String, applicationPath: String,
            isMinimized: Bool = false, appRank: Int = .max, processIdentifier: pid_t = 0
        ) {
            self.id = id
            self.title = title
            self.application = application
            self.applicationPath = applicationPath
            self.isMinimized = isMinimized
            self.appRank = appRank
            self.processIdentifier = processIdentifier
        }
    }
    /// Only the app knows which of its windows are user-facing. Never enumerate our own
    /// AX tree, or retain a closed window beyond its controller's normal lifetime.
    @MainActor public final class OwnWindow {
        fileprivate weak var window: NSWindow?
        fileprivate let application: String
        fileprivate let title: String
        fileprivate let present: @MainActor (NSWindow) -> Void

        public init(_ window: NSWindow, application: String, title: String,
                    present: @escaping @MainActor (NSWindow) -> Void) {
            self.window = window
            self.application = application
            self.title = title
            self.present = present
        }

        fileprivate var openWindow: NSWindow? {
            guard let window, window.isVisible || window.isMiniaturized else { return nil }
            return window
        }
    }

    private enum Target {
        case external(pid_t, AXUIElement, fullScreen: Bool?)
        case own(OwnWindow)
    }

    public let entries: [Entry]
    private let targets: [String: Target]

    private init(entries: [Entry], targets: [String: Target]) {
        self.entries = entries
        self.targets = targets
    }

    /// Deterministic switcher order (Tinycast `WindowSwitchOrder`):
    /// non-minimized first, most recently used app first, app name ascending, original order.
    public static func ordered(_ entries: [Entry]) -> [Entry] {
        entries.enumerated().sorted { left, right in
            if left.element.isMinimized != right.element.isMinimized {
                return !left.element.isMinimized
            }
            if left.element.appRank != right.element.appRank {
                return left.element.appRank < right.element.appRank
            }
            if left.element.application != right.element.application {
                return left.element.application.localizedCaseInsensitiveCompare(right.element.application) == .orderedAscending
            }
            return left.offset < right.offset
        }.map(\.element)
    }

    public static func results(from entries: [Entry], query: String, minimizedLabel: String? = nil) -> [SearchResult] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return entries.filter { entry in
            terms.allSatisfy { term in
                entry.title.localizedStandardContains(term)
                    || entry.application.localizedStandardContains(term)
                    || PinyinMatcher.matches(term, in: entry.title)
                    || PinyinMatcher.matches(term, in: entry.application)
            }
        }.map { entry in
            let subtitle: String
            if entry.isMinimized, let minimizedLabel, !minimizedLabel.isEmpty {
                subtitle = entry.application.isEmpty ? minimizedLabel : "\(entry.application) (\(minimizedLabel))"
            } else {
                subtitle = entry.application
            }
            return SearchResult(source: .app, target: TargetRef(kind: "application-window", identifier: entry.id),
                                title: entry.title.isEmpty ? entry.application : entry.title,
                                subtitle: subtitle, actions: [.switchTo], score: 100)
        }
    }

    public func isMinimized(_ id: String) -> Bool {
        entries.first { $0.id == id }?.isMinimized == true
    }

    public func markingMinimized(_ id: String) -> LauncherWindowSnapshot {
        guard let index = entries.firstIndex(where: { $0.id == id }), !entries[index].isMinimized else { return self }
        var updated = entries
        let entry = updated[index]
        updated[index] = Entry(
            id: entry.id, title: entry.title, application: entry.application,
            applicationPath: entry.applicationPath, isMinimized: true,
            appRank: entry.appRank, processIdentifier: entry.processIdentifier
        )
        return LauncherWindowSnapshot(entries: Self.ordered(updated), targets: targets)
    }

    public func removing(id: String) -> LauncherWindowSnapshot {
        let remainingEntries = entries.filter { $0.id != id }
        guard remainingEntries.count != entries.count else { return self }
        var remainingTargets = targets
        remainingTargets.removeValue(forKey: id)
        return LauncherWindowSnapshot(entries: remainingEntries, targets: remainingTargets)
    }

    public func removing(processIdentifier pid: pid_t) -> LauncherWindowSnapshot {
        let remainingEntries = entries.filter { $0.processIdentifier != pid }
        guard remainingEntries.count != entries.count else { return self }
        let remainingIDs = Set(remainingEntries.map(\.id))
        let remainingTargets = targets.filter { remainingIDs.contains($0.key) }
        return LauncherWindowSnapshot(entries: remainingEntries, targets: remainingTargets)
    }

    /// Chrome also exposes untitled AXUnknown helper surfaces as AXWindow objects.
    /// Keep real untitled windows and dialogs (plus minimized windows with a minimize button),
    /// while excluding inert helper surfaces.
    static func isSearchableWindow(
        subrole: String?, title: String, hasCloseButton: Bool,
        isMinimized: Bool = false, canMinimize: Bool = false
    ) -> Bool {
        subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole
            || !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasCloseButton
            || (isMinimized && canMinimize)
    }

    private struct CapturedAppWindows: @unchecked Sendable {
        var entries: [Entry]
        var targets: [String: Target]
    }

    private nonisolated(unsafe) static let windowAttributeNames: CFArray = [
        kAXRoleAttribute as CFString,
        kAXTitleAttribute as CFString,
        kAXSubroleAttribute as CFString,
        kAXCloseButtonAttribute as CFString,
        kAXMinimizedAttribute as CFString,
        kAXMinimizeButtonAttribute as CFString,
        AXWindowHelper.fullScreenAttribute,
    ] as CFArray

    typealias Candidate = (pid: pid_t, name: String, path: String, rank: Int)

    // Each lane issues at most one blocking AX request, even across overlapping searches.
    private static let sweepQueues = (0..<8).map {
        DispatchQueue(label: "app.asky.window-search.\($0)", qos: .userInitiated)
    }

    static func sweep<Batch: Sendable>(
        _ candidates: [Candidate],
        read: @escaping @Sendable (Candidate, OSAllocatedUnfairLock<Bool>) -> Batch
    ) async throws -> [Batch] {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: (Int, Batch?).self) { group in
                var remaining = candidates.lazy.filter { $0.pid != getpid() }.makeIterator()
                func enqueue(_ lane: Int, _ candidate: Candidate) {
                    group.addTask(priority: .userInitiated) {
                        try Task.checkCancellation()
                        return await withCheckedContinuation { continuation in
                            sweepQueues[lane].async {
                                let result = cancelled.withLock { $0 } ? nil : read(candidate, cancelled)
                                continuation.resume(returning: (lane, result))
                            }
                        }
                    }
                }
                try Task.checkCancellation()
                for lane in sweepQueues.indices {
                    guard let candidate = remaining.next() else { break }
                    enqueue(lane, candidate)
                }
                var batches: [Batch] = []
                for try await (lane, batch) in group {
                    try Task.checkCancellation()
                    if let batch { batches.append(batch) }
                    if let candidate = remaining.next() { enqueue(lane, candidate) }
                }
                return batches
            }
        } onCancel: { cancelled.withLock { $0 = true } }
    }

    private static func captureApp(pid: pid_t, name: String, path: String, rank: Int,
                                   standardOnly: Bool = false, cancelled: OSAllocatedUnfairLock<Bool>? = nil) -> CapturedAppWindows {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else {
            return CapturedAppWindows(entries: [], targets: [:])
        }
        var entries: [Entry] = []
        var targets: [String: Target] = [:]
        for window in windows {
            if cancelled?.withLock({ $0 }) == true { break }
            guard AXUIElementSetMessagingTimeout(window, AXWindowHelper.sweepTimeout) == .success else { continue }
            var valuesRef: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(window, windowAttributeNames, [], &valuesRef) == .success,
                  let values = valuesRef as? [AnyObject], values.count >= 7 else { continue }
            guard (values[0] as? String) == kAXWindowRole else { continue }
            let title = values[1] as? String ?? ""
            let subrole = values[2] as? String
            if standardOnly && (subrole != kAXStandardWindowSubrole || !(values[4] is Bool)) { continue }
            let hasCloseButton = CFGetTypeID(values[3]) == AXUIElementGetTypeID()
            let isMinimized = (values[4] as? Bool) == true
            let canMinimize = CFGetTypeID(values[5]) == AXUIElementGetTypeID()
            guard isSearchableWindow(
                subrole: subrole,
                title: title,
                hasCloseButton: hasCloseButton,
                isMinimized: isMinimized,
                canMinimize: canMinimize
            ) else { continue }
            let id = UUID().uuidString
            entries.append(Entry(
                id: id,
                title: title,
                application: name,
                applicationPath: path,
                isMinimized: isMinimized,
                appRank: rank,
                processIdentifier: pid
            ))
            targets[id] = .external(pid, window, fullScreen: values[6] as? Bool)
            // Hotkeys need only one visible target. Avoid round trips for every browser window.
            if standardOnly && !isMinimized { break }
        }
        return CapturedAppWindows(entries: entries, targets: targets)
    }

    /// Preserve the target application's AX order, including its minimized windows.
    static func hotKeySnapshot(pid: pid_t) async -> LauncherWindowSnapshot? {
        guard pid != getpid(), AXIsProcessTrusted() else { return nil }
        return await WindowAXHandle.run {
            let captured = captureApp(pid: pid, name: "", path: "", rank: 0, standardOnly: true)
            return LauncherWindowSnapshot(entries: captured.entries, targets: captured.targets)
        }
    }

    fileprivate static func capture(ownWindows: [OwnWindow]) async throws -> LauncherWindowSnapshot {
        guard AXIsProcessTrusted() else { throw WindowSearchError.accessibility }
        let ranks = LauncherWindowZOrder.appRanks()
        let ownPID = getpid()
        let candidates: [Candidate] = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != ownPID }
            .map { app in
                let pid = app.processIdentifier
                return (pid, app.localizedName ?? "", app.bundleURL?.path ?? "", ranks[pid] ?? .max)
            }
        var entries: [Entry] = []
        var targets: [String: Target] = [:]
        let batches = try await sweep(candidates) { candidate, cancelled in
            captureApp(pid: candidate.pid, name: candidate.name, path: candidate.path,
                       rank: candidate.rank, cancelled: cancelled)
        }
        for batch in batches {
            entries.append(contentsOf: batch.entries)
            targets.merge(batch.targets) { _, new in new }
        }
        try Task.checkCancellation()
        if !ownWindows.isEmpty {
            let local = await ownSnapshot(ownWindows, rank: ranks[ownPID] ?? .max)
            entries += local.entries
            targets.merge(local.targets) { _, new in new }
        }
        return LauncherWindowSnapshot(entries: ordered(entries), targets: targets)
    }

    @MainActor static func ownSnapshot(_ windows: [OwnWindow], rank: Int) -> LauncherWindowSnapshot {
        var entries: [Entry] = []
        var targets: [String: Target] = [:]
        for target in windows {
            guard let window = target.openWindow else { continue }
            let id = UUID().uuidString
            entries.append(Entry(id: id, title: target.title, application: target.application,
                                 applicationPath: Bundle.main.bundlePath, isMinimized: window.isMiniaturized,
                                 appRank: rank, processIdentifier: getpid()))
            targets[id] = .own(target)
        }
        return LauncherWindowSnapshot(entries: entries, targets: targets)
    }

    public func isOwnWindow(_ id: String) -> Bool {
        if case .own = targets[id] { return true }
        return false
    }

    @MainActor func ownWindow(_ id: String) throws -> NSWindow? {
        guard case .own(let target) = targets[id] else { return nil }
        guard let window = target.openWindow else { throw WindowSearchError.unavailable }
        return window
    }

    @MainActor private func validatedHandle(_ id: String) async throws -> WindowAXHandle {
        let (app, window) = try await validatedExternalTarget(id)
        return WindowAXHandle(application: AXWindowHelper.application(for: app.processIdentifier), window: window)
    }

    @MainActor fileprivate func close(_ id: String) async throws {
        if let window = try ownWindow(id) {
            window.close()
            return
        }
        let handle = try await validatedHandle(id)
        let closed = await handle.read { element in
            guard let button = AXWindowHelper.element(element, kAXCloseButtonAttribute),
                  AXUIElementSetMessagingTimeout(button, AXWindowHelper.messagingTimeout) == .success else { return false }
            return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
        }
        guard closed else { throw WindowSearchError.unavailable }
    }

    @MainActor fileprivate func waitUntilClosed(_ id: String, timeout: Duration) async -> Bool {
        if isOwnWindow(id) { return (try? ownWindow(id)) == nil }
        let deadline = ContinuousClock.now + timeout
        repeat {
            guard !Task.isCancelled else { return false }
            if (try? await validatedExternalTarget(id)) == nil { return !Task.isCancelled }
            guard ContinuousClock.now < deadline else { return false }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        } while true
    }

    @MainActor fileprivate func minimize(_ id: String) async throws -> LauncherWindowSnapshot {
        if let window = try ownWindow(id) {
            guard !window.isMiniaturized, window.styleMask.contains(.miniaturizable),
                  !window.styleMask.contains(.fullScreen) else { throw WindowSearchError.unavailable }
            window.miniaturize(nil)
            return markingMinimized(id)
        }
        let handle = try await validatedHandle(id)
        let minimized = await handle.read { window in
            AXWindowHelper.bool(window, kAXMinimizedAttribute) != true &&
                AXWindowHelper.fullScreenState(window) != true &&
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
        }
        guard minimized else { throw WindowSearchError.unavailable }
        return markingMinimized(id)
    }

    @MainActor fileprivate func hideApplication(_ id: String) async throws {
        let (app, _) = try await validatedExternalTarget(id)
        if !app.hide() {
            let pid = app.processIdentifier
            let hidden = await WindowAXHandle.run {
                let application = AXWindowHelper.application(for: pid)
                return AXUIElementSetAttributeValue(application, kAXHiddenAttribute as CFString, kCFBooleanTrue) == .success
            }
            guard hidden else { throw WindowSearchError.unavailable }
        }
    }

    @MainActor fileprivate func quitApplication(_ id: String) async throws {
        let (app, _) = try await validatedExternalTarget(id)
        guard app.terminate() else { throw WindowSearchError.unavailable }
    }

    @MainActor fileprivate func fullScreenState(_ id: String) throws -> Bool {
        if let window = try ownWindow(id) { return window.styleMask.contains(.fullScreen) }
        // Opening an action menu must never wait on a remote application. Minimize
        // checks this again on the AX queue immediately before changing the window.
        guard case .external(_, _, let state?) = targets[id] else { throw WindowSearchError.unavailable }
        return state
    }

    @MainActor fileprivate func moveDisplay(_ direction: Int, for id: String) async throws {
        guard direction == -1 || direction == 1, NSScreen.screens.count > 1 else { throw WindowSearchError.unavailable }
        if let window = try ownWindow(id) {
            try await activate(id)
            return try await AXWindowHelper.moveOwnWindow(window, direction: direction)
        }
        let (preApp, preWindow) = try await validatedExternalTarget(id)
        let ax = WindowAXHandle(application: AXWindowHelper.application(for: preApp.processIdentifier), window: preWindow)
        let frame = await ax.read { AXWindowHelper.bool($0, kAXMinimizedAttribute) == true ? nil : AXWindowHelper.frame(of: $0) }
        if let frame {
            let screens = NSScreen.screens
            let geometry = AXDisplayGeometry(screens: screens)
            let displays = screens.map { geometry.flip($0.frame) }
            if let source = LauncherWindowDisplayLayout.source(for: frame, displays: displays) {
                let occupied = await AXWindowHelper.fullScreenOccupiedDisplays(displays: displays, geometry: geometry, excluding: source)
                if LauncherWindowDisplayLayout.target(for: frame, displays: displays, direction: direction, excluded: occupied) == nil {
                    throw occupied.isEmpty ? WindowSearchError.unavailable : WindowSearchError.targetDisplayFullScreen
                }
            }
        }
        try await activate(id)
        let (app, window) = try await validatedExternalTarget(id)
        let application = AXWindowHelper.application(for: app.processIdentifier)
        try await AXWindowHelper.moveExternalWindow(window, in: application, direction: direction) {
            _ = try await self.validatedExternalTarget(id)
        }
    }

    @MainActor package func validateDesktopWindow(_ id: String) async throws {
        _ = try await validatedExternalTarget(id)
    }

    @MainActor package func desktopWindowState(_ id: String) async throws -> (focused: Bool, minimized: Bool) {
        let (app, window) = try await validatedExternalTarget(id)
        let handle = WindowAXHandle(application: AXWindowHelper.application(for: app.processIdentifier), window: window)
        let active = app.isActive
        return await WindowAXHandle.run {
            let focused = AXWindowHelper.element(handle.application, kAXFocusedWindowAttribute)
            return (active && focused.map { CFEqual($0, handle.window) } == true,
                    AXWindowHelper.bool(handle.window, kAXMinimizedAttribute) == true)
        }
    }

    @MainActor func validatedExternalTarget(_ id: String) async throws -> (NSRunningApplication, AXUIElement) {
        guard AXIsProcessTrusted() else { throw WindowSearchError.accessibility }
        guard case .external(let pid, let window, _) = targets[id], let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated else { throw WindowSearchError.unavailable }
        let ax = WindowAXHandle(application: AXWindowHelper.application(for: pid), window: window)
        let valid = await WindowAXHandle.run {
            AXUIElementSetMessagingTimeout(ax.window, AXWindowHelper.messagingTimeout) == .success &&
                AXWindowHelper.windows(in: ax.application).contains { CFEqual($0, ax.window) }
        }
        try Task.checkCancellation()
        guard valid, !app.isTerminated else { throw WindowSearchError.unavailable }
        return (app, window)
    }

    @MainActor func activate(_ id: String) async throws {
        if case .own(let target) = targets[id] {
            guard let window = target.openWindow else { throw WindowSearchError.unavailable }
            target.present(window)
            return
        }
        let (app, window) = try await validatedExternalTarget(id)
        let ax = WindowAXHandle(application: AXWindowHelper.application(for: app.processIdentifier), window: window)
        let restored = await ax.read { element in
            AXWindowHelper.bool(element, kAXMinimizedAttribute) != true ||
                AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
        }
        try Task.checkCancellation()
        guard restored, !app.isTerminated else { throw WindowSearchError.unavailable }
        app.unhide()
        await WindowAXHandle.run {
            _ = AXUIElementSetAttributeValue(ax.application, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        try Task.checkCancellation()
        guard app.activate(options: []) else { throw WindowSearchError.unavailable }
        // A minimized window may still be animating. Never retry a timed-out process ten times.
        for _ in 0..<10 {
            try Task.checkCancellation()
            let result = await ax.read { AXUIElementPerformAction($0, kAXRaiseAction as CFString) }
            if result == .success {
                await WindowAXHandle.run {
                    _ = AXUIElementSetAttributeValue(ax.application, kAXFocusedWindowAttribute as CFString, ax.window)
                }
                return
            }
            guard result != .cannotComplete else { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw WindowSearchError.unavailable
    }
}

public enum WindowSearchError: Error { case accessibility, unavailable, fullScreenDisplayMove, targetDisplayFullScreen }

extension ToolService {
    @MainActor public static var launcherHasMultipleDisplays: Bool { NSScreen.screens.count > 1 }

    @MainActor public static func frontmostExternalApplicationPID() -> pid_t? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              !app.isTerminated,
              app.processIdentifier != getpid() else { return nil }
        return app.processIdentifier
    }

    @MainActor public static func moveLauncherWindowDisplay(_ direction: Int, for id: String,
                                                           in snapshot: LauncherWindowSnapshot) async throws {
        try await snapshot.moveDisplay(direction, for: id)
    }

    /// Moves the focused/main window of the given external app to the previous (`-1`) or next (`1`) display.
    @MainActor public static func moveApplicationWindowDisplay(_ direction: Int, for processIdentifier: pid_t) async throws {
        guard AXIsProcessTrusted() else { throw WindowSearchError.accessibility }
        guard direction == -1 || direction == 1, NSScreen.screens.count > 1 else {
            throw WindowSearchError.unavailable
        }
        guard processIdentifier != getpid(),
              let app = NSRunningApplication(processIdentifier: processIdentifier),
              !app.isTerminated else { throw WindowSearchError.unavailable }
        let ax = await WindowAXHandle.run { () -> WindowAXHandle? in
            let application = AXWindowHelper.application(for: processIdentifier)
            guard let window = AXWindowHelper.targetWindow(in: application) else { return nil }
            return WindowAXHandle(application: application, window: window)
        }
        try Task.checkCancellation()
        guard let ax, !app.isTerminated else { throw WindowSearchError.unavailable }
        await WindowAXHandle.run {
            _ = AXUIElementSetAttributeValue(ax.application, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        _ = app.activate(options: [])
        try await AXWindowHelper.moveExternalWindow(ax.window, in: ax.application, direction: direction)
    }

    /// Moves one of Asky's own visible, movable windows to the previous (`-1`) or next (`1`) display.
    @MainActor public static func moveOwnWindowDisplay(_ direction: Int, window: NSWindow) async throws {
        try await AXWindowHelper.moveOwnWindow(window, direction: direction)
    }

    public static func launcherWindows(ownWindows: [LauncherWindowSnapshot.OwnWindow] = []) async throws -> LauncherWindowSnapshot {
        let task = Task.detached(priority: .userInitiated) { try await LauncherWindowSnapshot.capture(ownWindows: ownWindows) }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    @MainActor public static func activateLauncherWindow(_ id: String, in snapshot: LauncherWindowSnapshot) async throws {
        try await snapshot.activate(id)
    }
}

extension ToolService {
    @MainActor public static func closeLauncherWindow(_ id: String, in snapshot: LauncherWindowSnapshot) async throws {
        try await snapshot.close(id)
    }

    @MainActor public static func waitForLauncherWindowClosed(
        _ id: String, in snapshot: LauncherWindowSnapshot, timeout: Duration = .seconds(2)
    ) async -> Bool {
        await snapshot.waitUntilClosed(id, timeout: timeout)
    }

    @MainActor public static func minimizeLauncherWindow(_ id: String, in snapshot: LauncherWindowSnapshot) async throws -> LauncherWindowSnapshot {
        try await snapshot.minimize(id)
    }

    @MainActor public static func hideLauncherWindowApplication(_ id: String, in snapshot: LauncherWindowSnapshot) async throws {
        try await snapshot.hideApplication(id)
    }

    @MainActor public static func quitLauncherWindowApplication(_ id: String, in snapshot: LauncherWindowSnapshot) async throws {
        try await snapshot.quitApplication(id)
    }

    @MainActor public static func launcherWindowFullScreenState(_ id: String, in snapshot: LauncherWindowSnapshot) throws -> Bool {
        try snapshot.fullScreenState(id)
    }
}

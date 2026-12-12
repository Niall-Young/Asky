import AppKit
import ApplicationServices
import Contracts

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

/// Low-level Accessibility helpers modeled after Tinycast's `AXWindowAccess` & `WindowMover`.
@MainActor
enum AXWindowHelper {
    static let messagingTimeout: Float = 1.0
    static let sweepTimeout: Float = 0.2
    static let fullScreenPollMessagingTimeout: Float = 0.5
    static let clampTolerance: CGFloat = 2
    static let fullScreenAttribute = "AXFullScreen" as CFString
    static let fullScreenButtonAttribute = "AXFullScreenButton" as CFString
    static let enhancedUIAttribute = "AXEnhancedUserInterface" as CFString
    static let fullScreenSettleDelay = Duration.milliseconds(750)
    static let fullScreenPollInterval = Duration.milliseconds(100)
    static let fullScreenTimeout = Duration.seconds(2)

    enum FullScreenRequest { case sent, unconfirmed }

    static func application(for pid: pid_t, timeout: Float = messagingTimeout) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return app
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
        guard !NSWorkspace.shared.isVoiceOverEnabled else { return {} }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, enhancedUIAttribute, &value) == .success,
              (value as? Bool) == true else { return {} }
        AXUIElementSetAttributeValue(application, enhancedUIAttribute, kCFBooleanFalse)
        return { AXUIElementSetAttributeValue(application, enhancedUIAttribute, kCFBooleanTrue) }
    }

    /// Tinycast's battle-tested `size → position → size` write sequence with rollback, origin-shift fixup,
    /// and minimum-size re-seating respecting the placement anchor.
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

        let roundedTarget = LauncherWindowDisplayLayout.rounded(target)
        _ = setSize(roundedTarget.size, on: window)
        guard setPosition(roundedTarget.origin, on: window) else {
            _ = setSize(current.size, on: window)
            return nil
        }
        _ = setSize(roundedTarget.size, on: window)

        guard var actual = frame(of: window) else { return roundedTarget }

        // A second resize can shift the origin on apps anchored on another corner.
        if abs(actual.minX - roundedTarget.minX) > clampTolerance
            || abs(actual.minY - roundedTarget.minY) > clampTolerance
        {
            _ = setPosition(roundedTarget.origin, on: window)
            actual = frame(of: window) ?? actual
        }

        // If the app enforced a larger minimum size, re-seat once using the tile anchor and clamp.
        if actual.width > roundedTarget.width + clampTolerance
            || actual.height > roundedTarget.height + clampTolerance
        {
            let slot = LauncherWindowDisplayLayout.clamped(
                anchor.place(actual.size, in: roundedTarget),
                into: destinationBounds
            )
            _ = setPosition(LauncherWindowDisplayLayout.rounded(slot).origin, on: window)
            actual = frame(of: window) ?? actual
        }
        return actual
    }

    static func requestFullScreen(_ wanted: Bool, on window: AXUIElement) -> FullScreenRequest? {
        if isSettable(fullScreenAttribute as String, on: window) {
            let result = AXUIElementSetAttributeValue(
                window, fullScreenAttribute, wanted ? kCFBooleanTrue : kCFBooleanFalse
            )
            return result == .success ? .sent : .unconfirmed
        }
        guard let button = element(window, fullScreenButtonAttribute as String),
              AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else { return nil }
        return .sent
    }

    static func confirmFullScreen(
        _ request: FullScreenRequest, on window: AXUIElement, wanted: Bool
    ) async -> Bool {
        guard request == .unconfirmed else { return true }
        AXUIElementSetMessagingTimeout(window, fullScreenPollMessagingTimeout)
        defer { AXUIElementSetMessagingTimeout(window, messagingTimeout) }
        let deadline = ContinuousClock.now + fullScreenTimeout
        while ContinuousClock.now < deadline {
            if fullScreenState(window) == wanted { return true }
            do { try await Task.sleep(for: fullScreenPollInterval) } catch { return false }
        }
        return false
    }

    static func fullScreenOccupiedDisplays(
        displays: [CGRect], geometry: AXDisplayGeometry, excluding source: Int
    ) -> Set<Int> {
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

    static func moveExternalWindow(
        _ window: AXUIElement, in application: AXUIElement, direction: Int,
        revalidate: (() throws -> Void)? = nil
    ) async throws {
        guard direction == -1 || direction == 1, NSScreen.screens.count > 1 else {
            throw WindowSearchError.unavailable
        }
        AXUIElementSetMessagingTimeout(window, messagingTimeout)
        let wasFullScreen = fullScreenState(window) == true

        // Verify a non-fullscreen destination exists before touching fullscreen state.
        func resolveDisplayPlan() throws -> (current: CGRect, displays: [CGRect], source: Int, target: Int, destinationVisible: CGRect, desired: CGRect) {
            guard let original = frame(of: window) else { throw WindowSearchError.unavailable }
            let screens = NSScreen.screens
            guard screens.count > 1 else { throw WindowSearchError.unavailable }
            let geometry = AXDisplayGeometry(screens: screens)
            let displays = screens.map { geometry.flip($0.frame) }
            guard let source = LauncherWindowDisplayLayout.source(for: original, displays: displays) else {
                throw WindowSearchError.unavailable
            }
            let occupied = fullScreenOccupiedDisplays(displays: displays, geometry: geometry, excluding: source)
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

        _ = try resolveDisplayPlan()

        if wasFullScreen {
            guard let request = requestFullScreen(false, on: window) else {
                throw WindowSearchError.fullScreenDisplayMove
            }
            guard await confirmFullScreen(request, on: window, wanted: false) else {
                throw WindowSearchError.fullScreenDisplayMove
            }
            try await Task.sleep(for: fullScreenSettleDelay)
            try revalidate?()
        }

        let plan = try resolveDisplayPlan()
        guard isSettable(kAXPositionAttribute, on: window) else { throw WindowSearchError.unavailable }
        let canResize = isSettable(kAXSizeAttribute, on: window)

        let restoreEnhancedUI = canResize ? suppressEnhancedUserInterface(on: application) : {}
        let applied: CGRect?
        do {
            defer { restoreEnhancedUI() }
            applied = writeFrame(
                plan.desired, to: window, current: plan.current,
                canResize: canResize, destinationBounds: plan.destinationVisible
            )
        }
        guard let applied else { throw WindowSearchError.unavailable }

        // Confirm the window landed on the destination display (without rejecting app min-size/grid snaps).
        var landed = LauncherWindowDisplayLayout.source(for: applied, displays: plan.displays) == plan.target
        if !landed {
            for _ in 0..<8 {
                try await Task.sleep(for: .milliseconds(80))
                try revalidate?()
                if let actual = frame(of: window),
                   LauncherWindowDisplayLayout.source(for: actual, displays: plan.displays) == plan.target {
                    landed = true
                    break
                }
            }
        }
        guard landed else { throw WindowSearchError.unavailable }

        if wasFullScreen {
            _ = requestFullScreen(true, on: window)
        }
    }

    static func moveOwnWindow(_ window: NSWindow, direction: Int) async throws {
        guard direction == -1 || direction == 1, window.isVisible, window.isMovable else {
            throw WindowSearchError.unavailable
        }
        let screens = NSScreen.screens
        guard screens.count > 1 else { throw WindowSearchError.unavailable }

        func resolvePlan() throws -> (geometry: AXDisplayGeometry, targetVisible: CGRect, desired: CGRect) {
            let liveScreens = NSScreen.screens
            guard liveScreens.count > 1 else { throw WindowSearchError.unavailable }
            let geometry = AXDisplayGeometry(screens: liveScreens)
            let current = geometry.flip(window.frame)
            let displays = liveScreens.map { geometry.flip($0.frame) }
            guard let source = LauncherWindowDisplayLayout.source(for: current, displays: displays) else {
                throw WindowSearchError.unavailable
            }
            let occupied = fullScreenOccupiedDisplays(displays: displays, geometry: geometry, excluding: source)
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

        _ = try resolvePlan()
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

        let plan = try resolvePlan()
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
        if actualAX.width > targetAX.width + clampTolerance
            || actualAX.height > targetAX.height + clampTolerance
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
        case external(pid_t, AXUIElement)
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
                subtitle = entry.application.isEmpty ? minimizedLabel : "\(entry.application) · \(minimizedLabel)"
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
    ] as CFArray

    private static func captureApp(pid: pid_t, name: String, path: String, rank: Int) -> CapturedAppWindows {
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
            if Task.isCancelled { break }
            AXUIElementSetMessagingTimeout(window, 0.2)
            var valuesRef: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(window, windowAttributeNames, [], &valuesRef) == .success,
                  let values = valuesRef as? [AnyObject], values.count >= 6 else { continue }
            guard (values[0] as? String) == kAXWindowRole else { continue }
            let title = values[1] as? String ?? ""
            let subrole = values[2] as? String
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
            targets[id] = .external(pid, window)
        }
        return CapturedAppWindows(entries: entries, targets: targets)
    }

    fileprivate static func capture(ownWindows: [OwnWindow]) async throws -> LauncherWindowSnapshot {
        guard AXIsProcessTrusted() else { throw WindowSearchError.accessibility }
        let ranks = LauncherWindowZOrder.appRanks()
        let ownPID = getpid()
        let candidates: [(pid: pid_t, name: String, path: String, rank: Int)] = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != ownPID }
            .map { app in
                let pid = app.processIdentifier
                return (pid, app.localizedName ?? "", app.bundleURL?.path ?? "", ranks[pid] ?? .max)
            }
        var entries: [Entry] = []
        var targets: [String: Target] = [:]
        let maxConcurrency = 8
        try await withThrowingTaskGroup(of: CapturedAppWindows.self) { group in
            var next = 0
            while next < min(maxConcurrency, candidates.count) {
                let c = candidates[next]
                next += 1
                group.addTask(priority: .userInitiated) {
                    captureApp(pid: c.pid, name: c.name, path: c.path, rank: c.rank)
                }
            }
            for try await batch in group {
                if Task.isCancelled { throw CancellationError() }
                entries.append(contentsOf: batch.entries)
                targets.merge(batch.targets) { _, new in new }
                if next < candidates.count {
                    let c = candidates[next]
                    next += 1
                    group.addTask(priority: .userInitiated) {
                        captureApp(pid: c.pid, name: c.name, path: c.path, rank: c.rank)
                    }
                }
            }
        }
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

    @MainActor func validatedTarget(_ id: String) throws -> (NSRunningApplication, AXUIElement) {
        guard AXIsProcessTrusted() else { throw WindowSearchError.accessibility }
        guard case .external(let pid, let window) = targets[id], let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            throw WindowSearchError.unavailable
        }
        // Revalidate by AX identity; never fall back to another window in the same app.
        let application = AXWindowHelper.application(for: pid)
        guard AXWindowHelper.windows(in: application).contains(where: { CFEqual($0, window) }) else {
            throw WindowSearchError.unavailable
        }
        return (app, window)
    }

    @MainActor fileprivate func close(_ id: String) throws {
        if let window = try ownWindow(id) {
            window.close()
            return
        }
        let (_, window) = try validatedTarget(id)
        guard let button = AXWindowHelper.element(window, kAXCloseButtonAttribute),
              AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
            throw WindowSearchError.unavailable
        }
    }

    @MainActor fileprivate func waitUntilClosed(_ id: String, timeout: Duration) async -> Bool {
        if isOwnWindow(id) { return (try? ownWindow(id)) == nil }
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if (try? validatedTarget(id)) == nil { return true }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        return (try? validatedTarget(id)) == nil
    }

    @MainActor fileprivate func minimize(_ id: String) throws -> LauncherWindowSnapshot {
        if let window = try ownWindow(id) {
            guard !window.isMiniaturized, window.styleMask.contains(.miniaturizable),
                  !window.styleMask.contains(.fullScreen) else { throw WindowSearchError.unavailable }
            window.miniaturize(nil)
            return markingMinimized(id)
        }
        let (_, window) = try validatedTarget(id)
        guard AXWindowHelper.bool(window, kAXMinimizedAttribute) != true,
              AXWindowHelper.fullScreenState(window) != true,
              AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success else {
            throw WindowSearchError.unavailable
        }
        return markingMinimized(id)
    }

    @MainActor fileprivate func hideApplication(_ id: String) throws {
        let (app, _) = try validatedTarget(id)
        if !app.hide() {
            let application = AXWindowHelper.application(for: app.processIdentifier)
            guard AXUIElementSetAttributeValue(application, kAXHiddenAttribute as CFString, kCFBooleanTrue) == .success else {
                throw WindowSearchError.unavailable
            }
        }
    }

    @MainActor fileprivate func quitApplication(_ id: String) throws {
        let (app, _) = try validatedTarget(id)
        guard app.terminate() else { throw WindowSearchError.unavailable }
    }

    @MainActor fileprivate func fullScreenState(_ id: String) throws -> Bool {
        if let window = try ownWindow(id) { return window.styleMask.contains(.fullScreen) }
        let (_, window) = try validatedTarget(id)
        guard let state = AXWindowHelper.fullScreenState(window) else { throw WindowSearchError.unavailable }
        return state
    }

    @MainActor fileprivate func moveDisplay(_ direction: Int, for id: String) async throws {
        guard direction == -1 || direction == 1, NSScreen.screens.count > 1 else { throw WindowSearchError.unavailable }
        if let window = try ownWindow(id) {
            try await activate(id)
            return try await AXWindowHelper.moveOwnWindow(window, direction: direction)
        }
        let (_, preWindow) = try validatedTarget(id)
        if AXWindowHelper.bool(preWindow, kAXMinimizedAttribute) != true,
           let frame = AXWindowHelper.frame(of: preWindow) {
            let screens = NSScreen.screens
            let geometry = AXDisplayGeometry(screens: screens)
            let displays = screens.map { geometry.flip($0.frame) }
            if let source = LauncherWindowDisplayLayout.source(for: frame, displays: displays) {
                let occupied = AXWindowHelper.fullScreenOccupiedDisplays(displays: displays, geometry: geometry, excluding: source)
                if LauncherWindowDisplayLayout.target(for: frame, displays: displays, direction: direction, excluded: occupied) == nil {
                    throw occupied.isEmpty ? WindowSearchError.unavailable : WindowSearchError.targetDisplayFullScreen
                }
            }
        }
        try await activate(id)
        let (app, window) = try validatedTarget(id)
        let application = AXWindowHelper.application(for: app.processIdentifier)
        try await AXWindowHelper.moveExternalWindow(window, in: application, direction: direction) {
            _ = try self.validatedTarget(id)
        }
    }

    @MainActor func activate(_ id: String) async throws {
        if case .own(let target) = targets[id] {
            guard let window = target.openWindow else { throw WindowSearchError.unavailable }
            target.present(window)
            return
        }
        let (app, window) = try validatedTarget(id)
        let pid = app.processIdentifier
        let application = AXWindowHelper.application(for: pid)
        if AXWindowHelper.bool(window, kAXMinimizedAttribute) == true {
            guard AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success else {
                throw WindowSearchError.unavailable
            }
        }
        app.unhide()
        // Belt and braces with `activate()`: an accessory-policy app's request can occasionally be ignored.
        AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        guard app.activate(options: []) else { throw WindowSearchError.unavailable }
        // Restoring a minimized window is animated; AXRaise can temporarily fail until it finishes.
        var raised = false
        for _ in 0..<10 {
            try Task.checkCancellation()
            if AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success {
                raised = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard raised else { throw WindowSearchError.unavailable }
        AXUIElementSetAttributeValue(application, kAXFocusedWindowAttribute as CFString, window)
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
        let application = AXWindowHelper.application(for: processIdentifier)
        guard let window = AXWindowHelper.targetWindow(in: application) else {
            throw WindowSearchError.unavailable
        }
        AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        _ = app.activate(options: [])
        try await AXWindowHelper.moveExternalWindow(window, in: application, direction: direction)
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
    @MainActor public static func closeLauncherWindow(_ id: String, in snapshot: LauncherWindowSnapshot) throws {
        try snapshot.close(id)
    }

    @MainActor public static func waitForLauncherWindowClosed(
        _ id: String, in snapshot: LauncherWindowSnapshot, timeout: Duration = .seconds(2)
    ) async -> Bool {
        await snapshot.waitUntilClosed(id, timeout: timeout)
    }

    @MainActor public static func minimizeLauncherWindow(_ id: String, in snapshot: LauncherWindowSnapshot) throws -> LauncherWindowSnapshot {
        try snapshot.minimize(id)
    }

    @MainActor public static func hideLauncherWindowApplication(_ id: String, in snapshot: LauncherWindowSnapshot) throws {
        try snapshot.hideApplication(id)
    }

    @MainActor public static func quitLauncherWindowApplication(_ id: String, in snapshot: LauncherWindowSnapshot) throws {
        try snapshot.quitApplication(id)
    }

    @MainActor public static func launcherWindowFullScreenState(_ id: String, in snapshot: LauncherWindowSnapshot) throws -> Bool {
        try snapshot.fullScreenState(id)
    }
}

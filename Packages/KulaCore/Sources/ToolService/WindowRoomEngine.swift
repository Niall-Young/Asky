import CoreGraphics
import Foundation

/// Display descriptor in Accessibility coordinates used by `WindowRoomEngine`.
public struct WindowRoomScreen: Equatable, Hashable, Sendable {
    public let id: Int
    public let frame: CGRect
    public let visibleFrame: CGRect
    public let isPrimary: Bool
    public let localizedName: String

    public init(
        id: Int,
        frame: CGRect,
        visibleFrame: CGRect,
        isPrimary: Bool,
        localizedName: String
    ) {
        self.id = id
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.isPrimary = isPrimary
        self.localizedName = localizedName
    }

    public var tilingScreen: WindowTilingEngine.Screen {
        WindowTilingEngine.Screen(id: id, frame: frame, visibleFrame: visibleFrame)
    }
}

/// Pure representation of a live application window used for matching and orchestration tests.
public struct WindowRoomLiveWindow: Equatable, Sendable {
    public let windowID: String
    public let title: String
    public let frame: CGRect
    public let isFullScreen: Bool
    public let isMinimized: Bool
    public let canMove: Bool
    public let canResize: Bool

    public init(
        windowID: String,
        title: String,
        frame: CGRect,
        isFullScreen: Bool = false,
        isMinimized: Bool = false,
        canMove: Bool = true,
        canResize: Bool = true
    ) {
        self.windowID = windowID
        self.title = title
        self.frame = frame
        self.isFullScreen = isFullScreen
        self.isMinimized = isMinimized
        self.canMove = canMove
        self.canResize = canResize
    }
}

/// Resolved target geometry for a single Room item on a concrete screen.
public struct WindowRoomResolvedPlacement: Equatable, Sendable {
    public let screen: WindowRoomScreen
    public let fellBackToPrimary: Bool
    public let frame: CGRect
    public let destinationBounds: CGRect
    public let anchor: WindowTilingAnchor
    public let resizes: Bool

    public init(
        screen: WindowRoomScreen,
        fellBackToPrimary: Bool,
        frame: CGRect,
        destinationBounds: CGRect,
        anchor: WindowTilingAnchor,
        resizes: Bool
    ) {
        self.screen = screen
        self.fellBackToPrimary = fellBackToPrimary
        self.frame = frame
        self.destinationBounds = destinationBounds
        self.anchor = anchor
        self.resizes = resizes
    }

    /// AX can acknowledge a write before applying it, or ignore it entirely.
    func matches(_ actual: CGRect, canResize: Bool) -> Bool {
        let expected = canResize ? frame : anchor.fitted(actual.size, in: frame, bounds: destinationBounds)
        let tolerance = AXWindowHelper.clampTolerance
        return abs(actual.minX - expected.minX) <= tolerance && abs(actual.minY - expected.minY) <= tolerance
            && abs(actual.width - expected.width) <= tolerance && abs(actual.height - expected.height) <= tolerance
    }
}

/// Pure geometry, display-resolution, and multi-window matching engine for Rooms.
public enum WindowRoomEngine {
    private static let edgeSnapTolerance: Double = 0.005

    /// Finds the primary display among `screens` (explicit flag first, then origin `(0, 0)`, then first screen).
    public static func primaryScreen(in screens: [WindowRoomScreen]) -> WindowRoomScreen? {
        screens.first(where: \.isPrimary)
            ?? screens.first(where: { $0.frame.origin == .zero })
            ?? screens.first
    }

    /// Resolves a `WindowRoomDisplayTarget` against the currently connected `screens`.
    /// When an assigned external display is disconnected, gracefully falls back to the primary display.
    public static func resolveScreen(
        for target: WindowRoomDisplayTarget,
        in screens: [WindowRoomScreen]
    ) -> (screen: WindowRoomScreen, fellBackToPrimary: Bool)? {
        guard !screens.isEmpty, let primary = primaryScreen(in: screens) else { return nil }
        switch target {
        case .primary:
            return (primary, false)
        case .display(let id, let localizedName, _):
            if let exact = screens.first(where: { $0.id == id }) {
                return (exact, false)
            }
            if let name = localizedName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                let matchingName = screens.filter { $0.localizedName == name }
                if matchingName.count == 1, let match = matchingName.first {
                    return (match, false)
                }
            }
            return (primary, true)
        }
    }

    /// Converts a window frame in AX coordinates into a clamped normalized rect relative to `screen.visibleFrame`.
    public static func normalize(frame: CGRect, on screen: WindowRoomScreen) -> WindowRoomNormalizedRect {
        WindowRoomNormalizedRect(frame: frame, in: screen.visibleFrame)
    }

    /// Computes target AX placement for a Room item on the resolved screen, honoring window gap and screen bounds.
    public static func resolvePlacement(
        for item: WindowRoomItem,
        screens: [WindowRoomScreen],
        gap: CGFloat,
        screenGap: CGFloat? = nil,
        currentWindowSize: CGSize? = nil
    ) -> WindowRoomResolvedPlacement? {
        guard let resolved = resolveScreen(for: item.display, in: screens) else { return nil }
        let screen = resolved.screen
        let safeGap = WindowTilingEngine.sanitizedGap(item.usesPreferredGap ? gap : 0, in: screen.visibleFrame)
        let edge = WindowTilingEngine.sanitizedGap(item.usesPreferredGap ? (screenGap ?? gap) : 0, in: screen.visibleFrame)
        let canvas = WindowTilingEngine.canvas(screen.visibleFrame, gap: edge)
        guard canvas.width > 0, canvas.height > 0 else { return nil }

        switch item.placement {
        case .preset(let command):
            let seedSize = currentWindowSize ?? CGSize(
                width: min(canvas.width, 900),
                height: min(canvas.height, 640)
            )
            let seedFrame = CGRect(origin: canvas.origin, size: seedSize)
            let input = WindowTilingEngine.Input(
                command: command,
                windowFrame: seedFrame,
                screens: [screen.tilingScreen],
                gap: safeGap, screenGap: edge,
                step: 0,
                cycle: .off
            )
            if let placement = WindowTilingEngine.placement(for: input) {
                let catalogEntry = WindowTilingCatalog.command(command)
                let maximized = placement.tile == .maximize
                let clamped = maximized ? placement.frame
                    : WindowTilingEngine.rounded(WindowTilingEngine.clamped(placement.frame, into: canvas))
                return WindowRoomResolvedPlacement(
                    screen: screen,
                    fellBackToPrimary: resolved.fellBackToPrimary,
                    frame: clamped,
                    destinationBounds: maximized ? screen.visibleFrame : canvas,
                    anchor: placement.anchor,
                    resizes: placement.resizes && catalogEntry.resizes
                )
            }
            // Fallback for non-geometry presets: fill the screen canvas safely.
            return WindowRoomResolvedPlacement(
                screen: screen,
                fellBackToPrimary: resolved.fellBackToPrimary,
                frame: canvas,
                destinationBounds: canvas,
                anchor: .centered,
                resizes: true
            )

        case .relative(let rect):
            let c = rect.clamped()
            let x0 = c.x <= edgeSnapTolerance ? 0 : c.x
            let x1 = (c.x + c.width) >= (1 - edgeSnapTolerance) ? 1 : (c.x + c.width)
            let y0 = c.y <= edgeSnapTolerance ? 0 : c.y
            let y1 = (c.y + c.height) >= (1 - edgeSnapTolerance) ? 1 : (c.y + c.height)

            let rawFrame: CGRect
            if safeGap == 0 && edge == 0 {
                rawFrame = WindowTilingEngine.rounded(CGRect(
                    x: screen.visibleFrame.minX + CGFloat(x0) * screen.visibleFrame.width,
                    y: screen.visibleFrame.minY + CGFloat(y0) * screen.visibleFrame.height,
                    width: max(1, CGFloat(x1 - x0) * screen.visibleFrame.width),
                    height: max(1, CGFloat(y1 - y0) * screen.visibleFrame.height)
                ))
            } else {
                rawFrame = WindowTilingEngine.tile(
                    screen.visibleFrame,
                    x0: CGFloat(x0),
                    x1: CGFloat(x1),
                    y0: CGFloat(y0),
                    y1: CGFloat(y1),
                    gap: safeGap, screenGap: edge
                )
            }

            let clamped = WindowTilingEngine.rounded(WindowTilingEngine.clamped(
                CGRect(
                    origin: rawFrame.origin,
                    size: CGSize(
                        width: min(rawFrame.width, canvas.width),
                        height: min(rawFrame.height, canvas.height)
                    )
                ),
                into: canvas
            ))

            let hAxis: WindowTilingAnchor.Axis = x0 == 0 ? .min : (x1 == 1 ? .max : .center)
            let vAxis: WindowTilingAnchor.Axis = y0 == 0 ? .min : (y1 == 1 ? .max : .center)
            return WindowRoomResolvedPlacement(
                screen: screen,
                fellBackToPrimary: resolved.fellBackToPrimary,
                frame: clamped,
                destinationBounds: canvas,
                anchor: WindowTilingAnchor(horizontal: hAxis, vertical: vAxis),
                resizes: true
            )
        }
    }

    /// Deterministically pairs Room items belonging to the same application with distinct live windows.
    /// Priority: exact title hint → substring title hint → remaining windows in order.
    /// Never assigns the same live window to two different Room items.
    public static func matchWindows(
        items: [WindowRoomItem],
        candidates: [WindowRoomLiveWindow]
    ) -> [UUID: WindowRoomLiveWindow] {
        guard !items.isEmpty, !candidates.isEmpty else { return [:] }
        var matched: [UUID: WindowRoomLiveWindow] = [:]
        var usedWindowIDs: Set<String> = []

        func normalizedTitle(_ text: String?) -> String {
            (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Pass 1: exact case-insensitive title hint match
        for item in items {
            let hint = normalizedTitle(item.windowTitleHint)
            guard !hint.isEmpty else { continue }
            if let candidate = candidates.first(where: {
                !usedWindowIDs.contains($0.windowID)
                    && normalizedTitle($0.title).caseInsensitiveCompare(hint) == .orderedSame
            }) {
                matched[item.id] = candidate
                usedWindowIDs.insert(candidate.windowID)
            }
        }

        // Pass 2: partial title hint match (either contains the other)
        for item in items where matched[item.id] == nil {
            let hint = normalizedTitle(item.windowTitleHint)
            guard !hint.isEmpty else { continue }
            if let candidate = candidates.first(where: {
                guard !usedWindowIDs.contains($0.windowID) else { return false }
                let title = normalizedTitle($0.title)
                guard !title.isEmpty else { return false }
                return title.localizedCaseInsensitiveContains(hint) || hint.localizedCaseInsensitiveContains(title)
            }) {
                matched[item.id] = candidate
                usedWindowIDs.insert(candidate.windowID)
            }
        }

        // Pass 3: remaining unmatched items in windowIndex order paired with remaining non-fullscreen windows first, then any remaining
        let remainingItems = items
            .enumerated()
            .filter { matched[$0.element.id] == nil }
            .sorted { lhs, rhs in
                if lhs.element.windowIndex != rhs.element.windowIndex {
                    return lhs.element.windowIndex < rhs.element.windowIndex
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        let remainingCandidates = candidates.filter { !usedWindowIDs.contains($0.windowID) }
        let orderedCandidates = remainingCandidates.filter { !$0.isFullScreen }
            + remainingCandidates.filter(\.isFullScreen)

        for (item, candidate) in zip(remainingItems, orderedCandidates) {
            matched[item.id] = candidate
            usedWindowIDs.insert(candidate.windowID)
        }

        return matched
    }

    /// Builds `WindowRoomItem`s from selected desktop window snapshots with deterministic per-app `windowIndex`.
    public static func buildItems(from captured: [WindowRoomCapturedWindow]) -> [WindowRoomItem] {
        var countsByBundle: [String: Int] = [:]
        return captured.map { candidate in
            let index = countsByBundle[candidate.bundleIdentifier, default: 0]
            countsByBundle[candidate.bundleIdentifier] = index + 1
            let trimmedTitle = candidate.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return WindowRoomItem(
                bundleIdentifier: candidate.bundleIdentifier,
                applicationName: candidate.applicationName,
                applicationPath: candidate.applicationPath.isEmpty ? nil : candidate.applicationPath,
                windowTitleHint: trimmedTitle.isEmpty ? nil : trimmedTitle,
                windowIndex: index,
                display: candidate.display,
                placement: .relative(candidate.normalizedRect.clamped())
            )
        }
    }
}

/// Abstract runtime interface consumed by `WindowRoomOrchestrator` so live AX orchestration
/// and headless unit tests share the exact same state machine.
public struct WindowRoomRuntime: Sendable {
    public var isAccessibilityTrusted: @MainActor @Sendable () -> Bool
    public var connectedScreens: @MainActor @Sendable () -> [WindowRoomScreen]
    public var isAppRunning: @MainActor @Sendable (_ bundleID: String) -> Bool
    public var launchApp: @MainActor @Sendable (_ bundleID: String, _ fallbackPath: String?) async -> Bool
    public var windowsForApp: @MainActor @Sendable (_ bundleID: String) async -> [WindowRoomLiveWindow]
    public var prepareWindow: @MainActor @Sendable (_ bundleID: String, _ windowID: String) async -> Void
    public var writeWindowFrame: @MainActor @Sendable (
        _ bundleID: String,
        _ windowID: String,
        _ placement: WindowRoomResolvedPlacement,
        _ currentFrame: CGRect,
        _ canResize: Bool
    ) async -> Bool
    public var hideOtherApps: @MainActor @Sendable (_ keptBundleIDs: Set<String>) -> Int
    public var sleep: @Sendable (_ duration: Duration) async throws -> Void

    public init(
        isAccessibilityTrusted: @escaping @MainActor @Sendable () -> Bool,
        connectedScreens: @escaping @MainActor @Sendable () -> [WindowRoomScreen],
        isAppRunning: @escaping @MainActor @Sendable (_ bundleID: String) -> Bool,
        launchApp: @escaping @MainActor @Sendable (_ bundleID: String, _ fallbackPath: String?) async -> Bool,
        windowsForApp: @escaping @MainActor @Sendable (_ bundleID: String) async -> [WindowRoomLiveWindow],
        prepareWindow: @escaping @MainActor @Sendable (_ bundleID: String, _ windowID: String) async -> Void,
        writeWindowFrame: @escaping @MainActor @Sendable (
            _ bundleID: String,
            _ windowID: String,
            _ placement: WindowRoomResolvedPlacement,
            _ currentFrame: CGRect,
            _ canResize: Bool
        ) async -> Bool,
        hideOtherApps: @escaping @MainActor @Sendable (_ keptBundleIDs: Set<String>) -> Int,
        sleep: @escaping @Sendable (_ duration: Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.connectedScreens = connectedScreens
        self.isAppRunning = isAppRunning
        self.launchApp = launchApp
        self.windowsForApp = windowsForApp
        self.prepareWindow = prepareWindow
        self.writeWindowFrame = writeWindowFrame
        self.hideOtherApps = hideOtherApps
        self.sleep = sleep
    }
}

/// Orchestrates restoring a multi-window `WindowRoom` with bounded per-app launch timeouts,
/// multi-window matching, fullscreen skipping, and graceful non-resizable degradation.
public struct WindowRoomOrchestrator: Sendable {
    public let runtime: WindowRoomRuntime
    public let perAppLaunchTimeout: Duration
    public let pollInterval: Duration

    public init(
        runtime: WindowRoomRuntime,
        perAppLaunchTimeout: Duration = .seconds(5),
        pollInterval: Duration = .milliseconds(150)
    ) {
        self.runtime = runtime
        self.perAppLaunchTimeout = perAppLaunchTimeout
        self.pollInterval = pollInterval
    }

    @MainActor
    public func restore(
        _ room: WindowRoom,
        options: WindowTilingOptions
    ) async throws -> WindowRoomRestoreReport {
        guard runtime.isAccessibilityTrusted() else {
            throw WindowSearchError.accessibility
        }

        let screens = runtime.connectedScreens()
        guard !screens.isEmpty else {
            throw WindowSearchError.unavailable
        }

        guard !room.items.isEmpty else {
            return WindowRoomRestoreReport(roomID: room.id, roomName: room.name, results: [], hiddenOtherAppCount: 0)
        }

        // Preserve original bundle order while grouping duplicate-app items together.
        var orderedBundleIDs: [String] = []
        var itemsByBundle: [String: [WindowRoomItem]] = [:]
        for item in room.items {
            let key = item.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            if itemsByBundle[key] == nil {
                orderedBundleIDs.append(key)
            }
            itemsByBundle[key, default: []].append(item)
        }

        // Step 1: Identify missing apps and kick off launches concurrently if autoLaunchMissingApps is enabled.
        var launchedBundleIDs: Set<String> = []
        var failedLaunchBundleIDs: Set<String> = []
        var skippedNotRunningBundleIDs: Set<String> = []

        var bundlesToLaunch: [(bundleID: String, fallbackPath: String?)] = []
        for bundleID in orderedBundleIDs {
            let running = runtime.isAppRunning(bundleID)
            try Task.checkCancellation()
            let existingWindows = running && room.autoLaunchMissingApps ? await runtime.windowsForApp(bundleID) : []
            if !running {
                if room.autoLaunchMissingApps {
                    let fallbackPath = itemsByBundle[bundleID]?.compactMap(\.applicationPath).first
                    bundlesToLaunch.append((bundleID, fallbackPath))
                } else {
                    skippedNotRunningBundleIDs.insert(bundleID)
                }
            } else if existingWindows.isEmpty && room.autoLaunchMissingApps {
                // Running app with zero open windows (common on macOS): re-opening asks it to create a window.
                let fallbackPath = itemsByBundle[bundleID]?.compactMap(\.applicationPath).first
                bundlesToLaunch.append((bundleID, fallbackPath))
            }
        }

        if !bundlesToLaunch.isEmpty {
            let launchApp = runtime.launchApp
            let launchResults = await withTaskGroup(of: (String, Bool).self) { group in
                for target in bundlesToLaunch {
                    let bundleID = target.bundleID
                    let fallbackPath = target.fallbackPath
                    group.addTask {
                        let ok = await launchApp(bundleID, fallbackPath)
                        return (bundleID, ok)
                    }
                }
                var results: [String: Bool] = [:]
                for await (bundleID, ok) in group {
                    results[bundleID] = ok
                }
                return results
            }
            for (bundleID, ok) in launchResults {
                if ok {
                    launchedBundleIDs.insert(bundleID)
                } else {
                    failedLaunchBundleIDs.insert(bundleID)
                }
            }
        }

        // Step 2: Wait for each launched app to expose its requested windows, bounded by a single shared deadline
        // so one slow app never blocks the rest indefinitely.
        if !launchedBundleIDs.isEmpty {
            let deadline = ContinuousClock.now + perAppLaunchTimeout
            var waiting = launchedBundleIDs
            while !waiting.isEmpty && ContinuousClock.now < deadline {
                for id in waiting {
                    try Task.checkCancellation()
                    let windows = await runtime.windowsForApp(id)
                    let needed = itemsByBundle[id]?.count ?? 1
                    if windows.filter({ !$0.isFullScreen }).count >= needed { waiting.remove(id) }
                    if ContinuousClock.now >= deadline { break }
                }
                if !waiting.isEmpty && ContinuousClock.now < deadline { try await runtime.sleep(pollInterval) }
            }
        }

        // Step 3: Match and place windows per application.
        var outcomesByItemID: [UUID: WindowRoomItemOutcome] = [:]
        let gap = CGFloat(options.gap)
        let currentScreens = runtime.connectedScreens()
        let activeScreens = currentScreens.isEmpty ? screens : currentScreens

        for bundleID in orderedBundleIDs {
            let groupItems = itemsByBundle[bundleID] ?? []
            if skippedNotRunningBundleIDs.contains(bundleID) {
                for item in groupItems {
                    outcomesByItemID[item.id] = .skippedNotRunning
                }
                continue
            }
            if failedLaunchBundleIDs.contains(bundleID) {
                for item in groupItems {
                    outcomesByItemID[item.id] = .skippedUnavailable
                }
                continue
            }

            try Task.checkCancellation()
            let candidates = await runtime.windowsForApp(bundleID)
            let matched = WindowRoomEngine.matchWindows(items: groupItems, candidates: candidates)
            let wasLaunched = launchedBundleIDs.contains(bundleID)

            for item in groupItems {
                guard let candidate = matched[item.id] else {
                    outcomesByItemID[item.id] = .skippedUnavailable
                    continue
                }
                if candidate.isFullScreen {
                    outcomesByItemID[item.id] = .skippedFullScreen
                    continue
                }
                guard let resolved = WindowRoomEngine.resolvePlacement(
                    for: item,
                    screens: activeScreens,
                    gap: gap, screenGap: CGFloat(options.screenGap),
                    currentWindowSize: candidate.frame.size
                ) else {
                    outcomesByItemID[item.id] = .skippedUnavailable
                    continue
                }
                guard candidate.canMove else {
                    outcomesByItemID[item.id] = .skippedNotMovable
                    continue
                }

                try Task.checkCancellation()
                await runtime.prepareWindow(bundleID, candidate.windowID)
                let wantsResize = resolved.resizes
                let effectiveCanResize = wantsResize && candidate.canResize
                try Task.checkCancellation()
                let wrote = await runtime.writeWindowFrame(
                    bundleID,
                    candidate.windowID,
                    resolved,
                    candidate.frame,
                    effectiveCanResize
                )
                guard wrote else {
                    outcomesByItemID[item.id] = .skippedUnavailable
                    continue
                }

                if wantsResize && !candidate.canResize {
                    outcomesByItemID[item.id] = .degradedNotResizable(fellBackToPrimary: resolved.fellBackToPrimary)
                } else if wasLaunched {
                    outcomesByItemID[item.id] = .launchedAndPlaced(fellBackToPrimary: resolved.fellBackToPrimary)
                } else {
                    outcomesByItemID[item.id] = .placed(fellBackToPrimary: resolved.fellBackToPrimary)
                }
            }
        }

        // Step 4: Optionally hide non-room apps (default off).
        var hiddenCount = 0
        if room.hideOtherWindows {
            let keptBundleIDs = Set(orderedBundleIDs)
            hiddenCount = runtime.hideOtherApps(keptBundleIDs)
        }

        // Build final results preserving the room's original item ordering.
        let orderedResults: [WindowRoomItemResult] = room.items.map { item in
            let outcome = outcomesByItemID[item.id] ?? .skippedUnavailable
            return WindowRoomItemResult(
                itemID: item.id,
                applicationName: item.applicationName,
                bundleIdentifier: item.bundleIdentifier,
                outcome: outcome
            )
        }

        return WindowRoomRestoreReport(
            roomID: room.id,
            roomName: room.name,
            results: orderedResults,
            hiddenOtherAppCount: hiddenCount
        )
    }
}

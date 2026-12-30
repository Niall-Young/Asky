import AppKit
import CoreGraphics
import Foundation
import os
import ScreenCaptureKit
import ScreenshotCore

/// Frozen Retina snapshot of a single display along with on-screen window candidates in AppKit coordinates.
struct CapturedDisplayFrame: Sendable {
    let displayID: CGDirectDisplayID
    let screenFrame: CGRect
    let scaleFactor: CGFloat
    let image: CGImage
    let windows: [ScreenshotWindowCandidate]
}

/// Captured snapshot of a single external application window (used by AI chat "链接 {App}" and window capture).
struct CapturedWindowSnapshot: Sendable {
    let image: CGImage
    let ownerPID: Int32
    let appName: String
    let windowTitle: String
}

enum ScreenshotCaptureError: Error, LocalizedError {
    case permissionDenied
    case noDisplaysAvailable
    case windowNotFound
    case captureFailed
    case serviceUnresponsive

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return L10n.text("需要开启屏幕录制权限才能截图")
        case .noDisplaysAvailable:
            return L10n.text("未检测到可用显示器")
        case .windowNotFound:
            return L10n.text("未找到可捕获的应用窗口")
        case .captureFailed:
            return L10n.text("截图捕获失败，请重试")
        case .serviceUnresponsive:
            return Self.serviceUnresponsiveCopy
        }
    }

    private static var serviceUnresponsiveCopy: String {
        let key = "系统录屏服务无响应"
        let lang = Bundle.main.preferredLocalizations.first ?? "zh-Hans"
        let fallback: String
        if lang.hasPrefix("zh-Hant") || lang.hasPrefix("zh-HK") || lang.hasPrefix("zh-TW") {
            fallback = "系統錄屏服務無回應"
        } else if lang.hasPrefix("zh") {
            fallback = key
        } else if lang.hasPrefix("ja") {
            fallback = "画面収録サービスが応答していません"
        } else if lang.hasPrefix("ko") {
            fallback = "화면 기록 서비스가 응답하지 않습니다"
        } else if lang.hasPrefix("es") {
            fallback = "El servicio de grabación de pantalla no responde"
        } else if lang.hasPrefix("fr") {
            fallback = "Le service d’enregistrement d’écran ne répond pas"
        } else if lang.hasPrefix("pt") {
            fallback = "O serviço de gravação de tela não está respondendo"
        } else {
            fallback = "Screen recording service is not responding"
        }
        return Bundle.main.localizedString(forKey: key, value: fallback, table: nil)
    }
}

/// Safe transfer box for immutable/single-owner Objective-C ScreenCaptureKit handles across async boundaries.
struct ScreenCaptureTransferBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Thread-safe snapshot wrapper for `SCShareableContent` values across actor boundaries.
struct ShareableContentSnapshot: @unchecked Sendable {
    let displays: [SCDisplay]
    let windows: [SCWindow]
    let displaysFetchedAt: ContinuousClock.Instant
    let windowsFetchedAt: ContinuousClock.Instant
    let fromCache: Bool
}

/// Watchdog & circuit breaker protecting all `ScreenCaptureKit` XPC calls against `replayd` hangs.
///
/// - Enforces a 5-second hard timeout on each individual capture/enumeration call.
/// - Tracks in-flight operations; if any stalled operation has been wedged in-flight for > 6 seconds
///   (or a timed-out operation is still wedged), fast-fails immediately with
///   `ScreenshotCaptureError.serviceUnresponsive` without spawning additional suspended Tasks.
/// - Automatically recovers when the stalled operation eventually completes.
final class ScreenCaptureWatch: Sendable {
    static let shared = ScreenCaptureWatch()

    static let hardTimeout: Duration = .seconds(5)
    static let stallCircuitBreakThreshold: Duration = .seconds(6)

    private struct State {
        var inFlight: [UUID: (startedAt: ContinuousClock.Instant, timedOut: Bool)] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let hardTimeout: Duration
    private let stallThreshold: Duration

    init(
        hardTimeout: Duration = ScreenCaptureWatch.hardTimeout,
        stallThreshold: Duration = ScreenCaptureWatch.stallCircuitBreakThreshold
    ) {
        self.hardTimeout = hardTimeout
        self.stallThreshold = stallThreshold
    }

    var isCircuitOpen: Bool {
        let now = ContinuousClock.now
        return state.withLock { current in
            current.inFlight.values.contains { entry in
                entry.timedOut || (now - entry.startedAt >= stallThreshold)
            }
        }
    }

    func run<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let now = ContinuousClock.now
        let opID = UUID()

        let blocked: Bool = state.withLock { current in
            let hasStalled = current.inFlight.values.contains { entry in
                (now - entry.startedAt >= stallThreshold) || entry.timedOut
            }
            if hasStalled { return true }
            current.inFlight[opID] = (startedAt: now, timedOut: false)
            return false
        }
        if blocked {
            throw ScreenshotCaptureError.serviceUnresponsive
        }

        let timeout = hardTimeout
        return try await withCheckedThrowingContinuation { continuation in
            let gate = OSAllocatedUnfairLock<CheckedContinuation<T, Error>?>(initialState: continuation)
            let finish: @Sendable (Result<T, Error>) -> Void = { result in
                let pending = gate.withLock { slot -> CheckedContinuation<T, Error>? in
                    let current = slot
                    slot = nil
                    return current
                }
                pending?.resume(with: result)
            }

            let timerTask = Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    return
                }
                self?.state.withLock { current in
                    if var entry = current.inFlight[opID] {
                        entry.timedOut = true
                        current.inFlight[opID] = entry
                    }
                }
                finish(.failure(ScreenshotCaptureError.serviceUnresponsive))
            }

            Task.detached(priority: .userInitiated) { [weak self] in
                defer {
                    timerTask.cancel()
                    _ = self?.state.withLock { current in
                        current.inFlight.removeValue(forKey: opID)
                    }
                }
                do {
                    let value = try await operation()
                    finish(.success(value))
                } catch {
                    finish(.failure(error))
                }
            }
        }
    }

    func fetchShareableContent() async throws -> ShareableContentSnapshot {
        try await run {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let fetchedAt = ContinuousClock.now
            return ShareableContentSnapshot(
                displays: content.displays,
                windows: content.windows,
                displaysFetchedAt: fetchedAt,
                windowsFetchedAt: fetchedAt,
                fromCache: false
            )
        }
    }

    func captureImage(
        filter filterBox: ScreenCaptureTransferBox<SCContentFilter>,
        configuration configBox: ScreenCaptureTransferBox<SCStreamConfiguration>
    ) async throws -> CGImage {
        try await run {
            try await SCScreenshotManager.captureImage(
                contentFilter: filterBox.value,
                configuration: configBox.value
            )
        }
    }

    @available(macOS 26.0, *)
    func captureScreenshotSDRImage(
        filter filterBox: ScreenCaptureTransferBox<SCContentFilter>,
        configuration configBox: ScreenCaptureTransferBox<SCScreenshotConfiguration>
    ) async throws -> CGImage? {
        try await run {
            let output = try await SCScreenshotManager.captureScreenshot(
                contentFilter: filterBox.value,
                configuration: configBox.value
            )
            return output.sdrImage
        }
    }

    func startStream(_ streamBox: ScreenCaptureTransferBox<SCStream>) async throws {
        try await run {
            try await streamBox.value.startCapture()
        }
    }
}

/// Single-flight `SCShareableContent` cache with dual TTLs (displays 15s, windows 1.5s),
/// immediate invalidation on screen parameter changes, and single-pass miss refresh for window IDs.
actor ShareableContentCache {
    static let shared = ShareableContentCache()

    static let displayTTL: Duration = .seconds(15)
    static let windowTTL: Duration = .milliseconds(1500)

    private var cachedDisplays: [SCDisplay] = []
    private var cachedWindows: [SCWindow] = []
    private var displaysFetchedAt: ContinuousClock.Instant?
    private var windowsFetchedAt: ContinuousClock.Instant?
    private var inFlight: Task<ShareableContentSnapshot, Error>?
    private var generation: UInt64 = 0
    private var screenObserverInstalled = false

    private init() {}

    private func ensureScreenObserver() {
        guard !screenObserverInstalled else { return }
        screenObserverInstalled = true
        Task { @MainActor in
            _ = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task {
                    await ShareableContentCache.shared.invalidate()
                }
            }
        }
    }

    func invalidate() {
        generation &+= 1
        cachedDisplays = []
        cachedWindows = []
        displaysFetchedAt = nil
        windowsFetchedAt = nil
        inFlight?.cancel()
        inFlight = nil
    }

    func snapshot(
        requireFreshWindows: Bool = true,
        forceRefresh: Bool = false
    ) async throws -> ShareableContentSnapshot {
        ensureScreenObserver()
        let now = ContinuousClock.now

        if !forceRefresh, let dTime = displaysFetchedAt, let wTime = windowsFetchedAt, !cachedDisplays.isEmpty {
            let displaysFresh = (now - dTime) < Self.displayTTL
            let windowsFresh = (now - wTime) < Self.windowTTL
            if displaysFresh && (!requireFreshWindows || windowsFresh) {
                return ShareableContentSnapshot(
                    displays: cachedDisplays,
                    windows: cachedWindows,
                    displaysFetchedAt: dTime,
                    windowsFetchedAt: wTime,
                    fromCache: true
                )
            }
        }

        if let existing = inFlight {
            return try await existing.value
        }

        let currentGeneration = generation
        let task = Task<ShareableContentSnapshot, Error> {
            try await ScreenCaptureWatch.shared.fetchShareableContent()
        }
        inFlight = task

        do {
            let result = try await task.value
            inFlight = nil
            if generation == currentGeneration {
                cachedDisplays = result.displays
                cachedWindows = result.windows
                displaysFetchedAt = result.displaysFetchedAt
                windowsFetchedAt = result.windowsFetchedAt
            }
            return result
        } catch {
            inFlight = nil
            throw error
        }
    }

    /// Resolves a specific `CGWindowID`, performing at most one forced cache-miss penetration refresh
    /// if the initial hit came from cached data.
    func window(id windowID: CGWindowID) async throws -> ScreenCaptureTransferBox<SCWindow>? {
        let initial = try await snapshot(requireFreshWindows: true, forceRefresh: false)
        if let hit = initial.windows.first(where: { $0.windowID == windowID }) {
            return ScreenCaptureTransferBox(hit)
        }
        guard initial.fromCache else { return nil }
        let refreshed = try await snapshot(requireFreshWindows: true, forceRefresh: true)
        return refreshed.windows.first(where: { $0.windowID == windowID }).map(ScreenCaptureTransferBox.init)
    }
}

/// Native ScreenCaptureKit-backed capture engine supporting multi-display frozen frames,
/// transparent window captures, and silent background captures of external app windows.
enum ScreenshotCaptureEngine {
    static func displayConfiguration(frame: CGRect, scale: CGFloat, includeCursor: Bool) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = max(1, Int((frame.width * scale).rounded()))
        config.height = max(1, Int((frame.height * scale).rounded()))
        config.showsCursor = includeCursor
        config.capturesAudio = false
        // SCScreenshotManager also consults the single-window flag when composing
        // a display. Its default (true) strips every window's shadow on macOS 27.
        config.ignoreShadowsDisplay = false
        config.ignoreShadowsSingleWindow = false
        return config
    }

    /// Captures all connected displays at native Retina resolution while excluding specified window IDs.
    @MainActor
    static func captureAllDisplays(
        includeCursor: Bool,
        excludingWindowIDs: Set<CGWindowID> = []
    ) async throws -> [CapturedDisplayFrame] {
        guard CGPreflightScreenCaptureAccess() else {
            throw ScreenshotCaptureError.permissionDenied
        }

        let screens = NSScreen.screens
        guard !screens.isEmpty else { throw ScreenshotCaptureError.noDisplaysAvailable }

        let primaryMaxY = primaryScreenMaxY(from: screens)
        let screenEntries: [(displayID: CGDirectDisplayID, frame: CGRect, scale: CGFloat)] = screens.compactMap { screen in
            guard let id = displayID(for: screen) else { return nil }
            return (id, screen.frame, screen.backingScaleFactor)
        }

        let content = try await ShareableContentCache.shared.snapshot(
            requireFreshWindows: !excludingWindowIDs.isEmpty
        )
        let excludedSCWindows = content.windows.filter { window in
            excludingWindowIDs.contains(window.windowID)
        }
        let displayByID = Dictionary(uniqueKeysWithValues: content.displays.map { ($0.displayID, $0) })

        let allWindowCandidates = currentWindowCandidates(
            primaryMaxY: primaryMaxY,
            excludingPIDs: [],
            excludingWindowIDs: excludingWindowIDs,
            includeFloatingOverlays: true
        )

        var frames: [CapturedDisplayFrame] = []
        frames.reserveCapacity(screenEntries.count)

        for entry in screenEntries {
            guard let scDisplay = displayByID[entry.displayID] else { continue }
            let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedSCWindows)
            let config = displayConfiguration(frame: entry.frame, scale: entry.scale, includeCursor: includeCursor)

            let cgImage = try await ScreenCaptureWatch.shared.captureImage(
                filter: ScreenCaptureTransferBox(filter),
                configuration: ScreenCaptureTransferBox(config)
            )
            let displayWindows = allWindowCandidates.filter { $0.frame.intersects(entry.frame) }
            frames.append(CapturedDisplayFrame(
                displayID: entry.displayID,
                screenFrame: entry.frame,
                scaleFactor: entry.scale,
                image: cgImage,
                windows: displayWindows
            ))
        }

        guard !frames.isEmpty else { throw ScreenshotCaptureError.captureFailed }
        return frames
    }

    /// Captures a single display (by `NSScreen`) directly without showing a selection UI.
    @MainActor
    static func captureDisplay(
        _ screen: NSScreen,
        includeCursor: Bool,
        excludingWindowIDs: Set<CGWindowID> = []
    ) async throws -> CapturedDisplayFrame {
        guard CGPreflightScreenCaptureAccess() else {
            throw ScreenshotCaptureError.permissionDenied
        }
        guard let targetID = displayID(for: screen) else {
            throw ScreenshotCaptureError.noDisplaysAvailable
        }
        let content = try await ShareableContentCache.shared.snapshot(
            requireFreshWindows: !excludingWindowIDs.isEmpty
        )
        guard let scDisplay = content.displays.first(where: { $0.displayID == targetID }) else {
            throw ScreenshotCaptureError.noDisplaysAvailable
        }
        let excludedSCWindows = content.windows.filter { window in
            excludingWindowIDs.contains(window.windowID)
        }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedSCWindows)
        let config = displayConfiguration(frame: screen.frame, scale: screen.backingScaleFactor, includeCursor: includeCursor)

        let cgImage = try await ScreenCaptureWatch.shared.captureImage(
            filter: ScreenCaptureTransferBox(filter),
            configuration: ScreenCaptureTransferBox(config)
        )
        return CapturedDisplayFrame(
            displayID: targetID,
            screenFrame: screen.frame,
            scaleFactor: screen.backingScaleFactor,
            image: cgImage,
            windows: []
        )
    }

    /// Extra canvas headroom (in points) added when capturing a single window with drop shadow via
    /// `SCStreamConfiguration` (`scalesToFit = false`) so ScreenCaptureKit renders at 1:1 native pixels
    /// instead of shrinking and asymmetrically letterboxing the window inside its shadowless frame.
    static let shadowCanvasPaddingPoints: CGFloat = 320

    /// Captures a specific window cleanly with transparent rounded corners and optional drop shadow.
    @MainActor
    static func captureWindow(
        windowID: CGWindowID,
        expectedPID: pid_t? = nil,
        includeShadow: Bool,
        includeCursor: Bool
    ) async throws -> CGImage {
        guard CGPreflightScreenCaptureAccess() else {
            throw ScreenshotCaptureError.permissionDenied
        }
        guard let scWindowBox = try await ShareableContentCache.shared.window(id: windowID),
              expectedPID == nil || scWindowBox.value.owningApplication?.processID == expectedPID else {
            throw ScreenshotCaptureError.windowNotFound
        }
        return try await captureSingleWindow(scWindowBox.value, includeShadow: includeShadow, includeCursor: includeCursor)
    }

    @MainActor
    private static func captureSingleWindow(
        _ scWindow: SCWindow,
        includeShadow: Bool,
        includeCursor: Bool
    ) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        if includeShadow, #available(macOS 26.0, *) {
            let screenshotConfig = SCScreenshotConfiguration()
            screenshotConfig.showsCursor = includeCursor
            screenshotConfig.ignoreShadows = false
            screenshotConfig.includeChildWindows = false
            if let image = try await ScreenCaptureWatch.shared.captureScreenshotSDRImage(
                filter: ScreenCaptureTransferBox(filter),
                configuration: ScreenCaptureTransferBox(screenshotConfig)
            ) {
                return image
            }
        }
        let scale = filter.pointPixelScale > 0 ? CGFloat(filter.pointPixelScale) : scaleFactor(forCGRect: scWindow.frame)
        let config = windowConfiguration(frame: scWindow.frame, scale: scale,
                                         includeShadow: includeShadow, includeCursor: includeCursor)
        let image = try await ScreenCaptureWatch.shared.captureImage(
            filter: ScreenCaptureTransferBox(filter),
            configuration: ScreenCaptureTransferBox(config)
        )
        guard includeShadow else { return image }
        return await Task.detached(priority: .userInitiated) {
            ScreenshotImageEncoder.croppingPaddedShadowCapture(image)
        }.value
    }

    static func windowConfiguration(frame: CGRect, scale: CGFloat, includeShadow: Bool,
                                    includeCursor: Bool) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let padding = includeShadow ? shadowCanvasPaddingPoints : 0
        config.width = max(1, Int(((frame.width + padding) * scale).rounded()))
        config.height = max(1, Int(((frame.height + padding) * scale).rounded()))
        config.scalesToFit = !includeShadow
        config.showsCursor = includeCursor
        config.ignoreShadowsSingleWindow = !includeShadow
        config.shouldBeOpaque = false
        config.backgroundColor = .clear
        config.capturesAudio = false
        return config
    }

    /// Narrow accessory window penetration threshold: when a PID's frontmost `layer == 0` window has
    /// short edge `< 120 pt` (such as fullscreen Chrome's 41pt/81pt standalone toolbar), scan subsequent
    /// same-PID same-display `layer == 0` windows and select the largest main window if its area is `>= 4x`.
    static let narrowAccessoryShortEdgeLimit: CGFloat = 120
    static let primaryWindowAreaRatioThreshold: CGFloat = 4.0

    /// Selects the primary content window from z-ordered same-PID `layer == 0` candidates,
    /// penetrating narrow accessory strips (`min(width, height) < 120`) when a `>= 4x` area
    /// main window exists on the same display.
    static func selectPrimaryWindowCandidate(
        from candidates: [ScreenshotWindowCandidate],
        screenFrames: [CGRect]
    ) -> ScreenshotWindowCandidate? {
        guard let front = candidates.first else { return nil }
        let shortEdge = min(front.frame.width, front.frame.height)
        guard shortEdge < narrowAccessoryShortEdgeLimit, candidates.count > 1 else {
            return front
        }

        let frontArea = max(1, front.frame.width * front.frame.height)
        let frontDisplayIndex = dominantScreenIndex(for: front.frame, in: screenFrames)

        var bestMain: ScreenshotWindowCandidate?
        var bestMainArea: CGFloat = 0

        for candidate in candidates.dropFirst() where candidate.ownerPID == front.ownerPID && candidate.layer == 0 {
            let candidateDisplayIndex = dominantScreenIndex(for: candidate.frame, in: screenFrames)
            guard candidateDisplayIndex == frontDisplayIndex else { continue }
            let area = candidate.frame.width * candidate.frame.height
            if area >= frontArea * primaryWindowAreaRatioThreshold, area > bestMainArea {
                bestMain = candidate
                bestMainArea = area
            }
        }
        return bestMain ?? front
    }

    private static func dominantScreenIndex(for frame: CGRect, in screenFrames: [CGRect]) -> Int? {
        guard !screenFrames.isEmpty else { return nil }
        var bestIndex: Int?
        var bestArea: CGFloat = 0
        for (idx, screenFrame) in screenFrames.enumerated() {
            let inter = frame.intersection(screenFrame)
            if !inter.isNull {
                let area = inter.width * inter.height
                if area > bestArea {
                    bestArea = area
                    bestIndex = idx
                }
            }
        }
        if let bestIndex { return bestIndex }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return screenFrames.indices.min { a, b in
            let ca = CGPoint(x: screenFrames[a].midX, y: screenFrames[a].midY)
            let cb = CGPoint(x: screenFrames[b].midX, y: screenFrames[b].midY)
            return hypot(center.x - ca.x, center.y - ca.y) < hypot(center.x - cb.x, center.y - cb.y)
        }
    }

    /// Silently captures the frontmost primary content window of an external application PID
    /// without activating the target app or moving Asky windows.
    @MainActor
    static func captureFrontmostWindow(
        forPID pid: pid_t,
        fallbackAppName: String?,
        includeShadow: Bool = false
    ) async throws -> CapturedWindowSnapshot {
        guard CGPreflightScreenCaptureAccess() else {
            throw ScreenshotCaptureError.permissionDenied
        }
        let screens = NSScreen.screens
        let screenFrames = screens.map(\.frame)
        let primaryMaxY = primaryScreenMaxY(from: screens)
        let zOrdered = currentWindowCandidates(primaryMaxY: primaryMaxY, excludingPIDs: [], excludingWindowIDs: [])
            .filter { $0.ownerPID == pid && $0.layer == 0 && $0.alpha > 0.01 && $0.frame.width >= 80 && $0.frame.height >= 40 }

        var content = try await ShareableContentCache.shared.snapshot(requireFreshWindows: true)
        var scByID = Dictionary(uniqueKeysWithValues: content.windows.map { ($0.windowID, $0) })

        let matchedZOrdered = zOrdered.filter { scByID[CGWindowID($0.windowID)] != nil }
        let selectedCandidate = selectPrimaryWindowCandidate(from: matchedZOrdered.isEmpty ? zOrdered : matchedZOrdered, screenFrames: screenFrames)

        var targetSCWindow: SCWindow?
        if let candidate = selectedCandidate {
            if let hit = scByID[CGWindowID(candidate.windowID)] {
                targetSCWindow = hit
            } else if content.fromCache {
                // Single-pass cache-miss penetration when the newly opened window wasn't in the 1.5s cache.
                content = try await ShareableContentCache.shared.snapshot(requireFreshWindows: true, forceRefresh: true)
                scByID = Dictionary(uniqueKeysWithValues: content.windows.map { ($0.windowID, $0) })
                targetSCWindow = scByID[CGWindowID(candidate.windowID)]
            }
        }

        if targetSCWindow == nil {
            let scCandidates: [ScreenshotWindowCandidate] = content.windows.compactMap { window in
                guard window.owningApplication?.processID == pid,
                      window.isOnScreen,
                      window.windowLayer == 0,
                      window.frame.width >= 80,
                      window.frame.height >= 40 else { return nil }
                let appKitFrame = ScreenshotCropGeometry.cgToAppKitRect(window.frame, primaryScreenMaxY: primaryMaxY)
                return ScreenshotWindowCandidate(
                    windowID: window.windowID,
                    ownerPID: pid,
                    ownerName: window.owningApplication?.applicationName ?? "",
                    title: window.title ?? "",
                    frame: appKitFrame,
                    layer: window.windowLayer,
                    alpha: 1.0
                )
            }
            if let picked = selectPrimaryWindowCandidate(from: scCandidates, screenFrames: screenFrames) {
                targetSCWindow = scByID[CGWindowID(picked.windowID)]
            }
        }

        guard let scWindow = targetSCWindow else {
            throw ScreenshotCaptureError.windowNotFound
        }

        let cgImage = try await captureSingleWindow(scWindow, includeShadow: includeShadow, includeCursor: false)
        let appName = scWindow.owningApplication?.applicationName
            ?? fallbackAppName
            ?? NSRunningApplication(processIdentifier: pid)?.localizedName
            ?? L10n.text("应用窗口")
        return CapturedWindowSnapshot(
            image: cgImage,
            ownerPID: pid,
            appName: appName,
            windowTitle: scWindow.title ?? ""
        )
    }

    // MARK: - Helpers

    @MainActor
    static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) }
    }

    @MainActor
    static func primaryScreenMaxY(from screens: [NSScreen]) -> CGFloat {
        // Quartz global origin is top-left of the primary screen (the screen containing (0, 0)).
        let primary = screens.first { $0.frame.origin == .zero } ?? screens.first
        return primary?.frame.maxY ?? 0
    }

    @MainActor
    private static func scaleFactor(forCGRect cgRect: CGRect) -> CGFloat {
        let screens = NSScreen.screens
        let primaryMaxY = primaryScreenMaxY(from: screens)
        let appKitRect = ScreenshotCropGeometry.cgToAppKitRect(cgRect, primaryScreenMaxY: primaryMaxY)
        let center = CGPoint(x: appKitRect.midX, y: appKitRect.midY)
        if let screen = screens.first(where: { $0.frame.contains(center) }) {
            return screen.backingScaleFactor
        }
        return NSScreen.main?.backingScaleFactor ?? 2.0
    }

    private static let nonContentOverlayOwners: Set<String> = [
        "Window Server",
        "Dock",
        "Wallpaper",
    ]

    #if DEBUG
    private static let enumerations = OSAllocatedUnfairLock(initialState: 0)
    static var windowEnumerationCount: Int { enumerations.withLock { $0 } }
    #endif

    static func currentWindowCandidates(
        primaryMaxY: CGFloat,
        excludingPIDs: Set<Int32>,
        excludingWindowIDs: Set<UInt32>,
        includeFloatingOverlays: Bool = false
    ) -> [ScreenshotWindowCandidate] {
        #if DEBUG
        enumerations.withLock { $0 += 1 }
        #endif
        guard let rawList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        var results: [ScreenshotWindowCandidate] = []
        results.reserveCapacity(rawList.count)

        for entry in rawList {
            guard let idNumber = entry[kCGWindowNumber as String] as? NSNumber,
                  let pidNumber = entry[kCGWindowOwnerPID as String] as? NSNumber,
                  let layerNumber = entry[kCGWindowLayer as String] as? NSNumber,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let cgBounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            let windowID = idNumber.uint32Value
            let pid = pidNumber.int32Value
            let layer = layerNumber.intValue
            let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            let layerEligible = includeFloatingOverlays
                ? ScreenshotCropGeometry.isSelectableWindowLayer(layer)
                : layer == 0
            guard layerEligible,
                  alpha > 0.01,
                  !excludingPIDs.contains(pid),
                  !excludingWindowIDs.contains(windowID),
                  cgBounds.width >= 40,
                  cgBounds.height >= 40 else {
                continue
            }
            let ownerName = (entry[kCGWindowOwnerName as String] as? String) ?? ""
            if layer > 0 && (ownerName.isEmpty || nonContentOverlayOwners.contains(ownerName)) {
                continue
            }
            let title = (entry[kCGWindowName as String] as? String) ?? ""
            let appKitFrame = ScreenshotCropGeometry.cgToAppKitRect(cgBounds, primaryScreenMaxY: primaryMaxY)
            results.append(ScreenshotWindowCandidate(
                windowID: windowID,
                ownerPID: pid,
                ownerName: ownerName,
                title: title,
                frame: appKitFrame,
                layer: layer,
                alpha: alpha
            ))
        }
        return results
    }
}

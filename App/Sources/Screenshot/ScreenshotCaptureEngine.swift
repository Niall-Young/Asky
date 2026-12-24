import AppKit
import CoreGraphics
import Foundation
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
        }
    }
}

/// Native ScreenCaptureKit-backed capture engine supporting multi-display frozen frames,
/// transparent window captures, and silent background captures of external app windows.
enum ScreenshotCaptureEngine {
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

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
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
            let config = SCStreamConfiguration()
            config.width = max(1, Int((entry.frame.width * entry.scale).rounded()))
            config.height = max(1, Int((entry.frame.height * entry.scale).rounded()))
            config.showsCursor = includeCursor
            config.capturesAudio = false

            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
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
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = content.displays.first(where: { $0.displayID == targetID }) else {
            throw ScreenshotCaptureError.noDisplaysAvailable
        }
        let excludedSCWindows = content.windows.filter { window in
            excludingWindowIDs.contains(window.windowID)
        }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedSCWindows)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((screen.frame.width * screen.backingScaleFactor).rounded()))
        config.height = max(1, Int((screen.frame.height * screen.backingScaleFactor).rounded()))
        config.showsCursor = includeCursor
        config.capturesAudio = false

        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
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
        includeShadow: Bool,
        includeCursor: Bool
    ) async throws -> CGImage {
        guard CGPreflightScreenCaptureAccess() else {
            throw ScreenshotCaptureError.permissionDenied
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scWindow = content.windows.first(where: { $0.windowID == windowID }) else {
            throw ScreenshotCaptureError.windowNotFound
        }
        return try await captureSingleWindow(scWindow, includeShadow: includeShadow, includeCursor: includeCursor)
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
            let output = try await SCScreenshotManager.captureScreenshot(
                contentFilter: filter,
                configuration: screenshotConfig
            )
            if let image = output.sdrImage {
                return image
            }
        }
        let scale = filter.pointPixelScale > 0 ? CGFloat(filter.pointPixelScale) : scaleFactor(forCGRect: scWindow.frame)
        let config = windowConfiguration(frame: scWindow.frame, scale: scale,
                                         includeShadow: includeShadow, includeCursor: includeCursor)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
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
        let primaryMaxY = primaryScreenMaxY(from: screens)
        let zOrdered = currentWindowCandidates(primaryMaxY: primaryMaxY, excludingPIDs: [], excludingWindowIDs: [])
            .filter { $0.ownerPID == pid && $0.layer == 0 && $0.alpha > 0.01 && $0.frame.width >= 80 && $0.frame.height >= 60 }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let scByID = Dictionary(uniqueKeysWithValues: content.windows.map { ($0.windowID, $0) })

        let targetSCWindow: SCWindow? = zOrdered.compactMap { scByID[CGWindowID($0.windowID)] }.first
            ?? content.windows.first { window in
                window.owningApplication?.processID == pid
                    && window.isOnScreen
                    && window.windowLayer == 0
                    && window.frame.width >= 80
                    && window.frame.height >= 60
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

    static func currentWindowCandidates(
        primaryMaxY: CGFloat,
        excludingPIDs: Set<Int32>,
        excludingWindowIDs: Set<UInt32>,
        includeFloatingOverlays: Bool = false
    ) -> [ScreenshotWindowCandidate] {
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

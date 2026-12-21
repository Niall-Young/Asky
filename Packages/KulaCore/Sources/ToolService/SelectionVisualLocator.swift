import AppKit
import CoreGraphics
import ImageIO
@preconcurrency import ScreenCaptureKit
import TextRecognition
import UniformTypeIdentifiers

/// Fallback visual locator for apps whose Accessibility tree omits text geometry
/// (such as Qt-based WeChat 4.x, terminals, and canvas editors).
///
/// Runs strictly when Screen Recording is already authorized (`CGPreflightScreenCaptureAccess`),
/// never prompts for permission, captures only the target window at 1x logical resolution,
/// and delegates Vision OCR to the short-lived `asky-ocr` helper so no ML weights stay resident.
enum SelectionVisualLocator {
    @MainActor
    static func locate(
        text: String,
        in application: NSRunningApplication,
        preferredWindowFrame: NSRect?,
        pointer: NSPoint?,
        executable: URL? = OCRHelperClient.bundledExecutableURL
    ) async -> NSRect? {
        guard CGPreflightScreenCaptureAccess(),
              let executable,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let screens = NSScreen.screens.map(\.frame)
        guard let primaryTop = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.maxY
                ?? NSScreen.screens.first?.frame.maxY else { return nil }
        let pid = application.processIdentifier

        guard let capture = await captureWindowSnapshot(pid: pid, preferredAppKitFrame: preferredWindowFrame,
                                                        primaryScreenTop: primaryTop, screens: screens) else {
            return nil
        }
        defer { try? FileManager.default.removeItem(at: capture.tempURL) }

        let normalizedPointer: CGPoint? = if let pointer, capture.windowFrame.contains(pointer),
                                             capture.windowFrame.width > 0, capture.windowFrame.height > 0 {
            CGPoint(
                x: (pointer.x - capture.windowFrame.minX) / capture.windowFrame.width,
                y: (pointer.y - capture.windowFrame.minY) / capture.windowFrame.height
            )
        } else {
            nil
        }

        guard let located = await OCRHelperClient.locateSelection(
            in: capture.tempURL.path,
            text: text,
            pointer: normalizedPointer,
            executable: executable
        ) else { return nil }

        return screenRect(from: located, windowFrame: capture.windowFrame, screens: screens)
    }

    static func screenRect(
        from located: OCRHelperProtocol.LocateResult,
        windowFrame: NSRect,
        screens: [CGRect]
    ) -> NSRect? {
        guard windowFrame.width > 0, windowFrame.height > 0,
              located.x.isFinite, located.y.isFinite,
              located.width.isFinite, located.height.isFinite,
              located.width > 0, located.height > 0,
              located.x >= -0.05, located.y >= -0.05,
              located.x + located.width <= 1.05, located.y + located.height <= 1.05 else { return nil }
        let clampedMinX = max(0, min(1, located.x))
        let clampedMinY = max(0, min(1, located.y))
        let clampedMaxX = max(clampedMinX, min(1, located.x + located.width))
        let clampedMaxY = max(clampedMinY, min(1, located.y + located.height))
        let rect = NSRect(
            x: windowFrame.minX + clampedMinX * windowFrame.width,
            y: windowFrame.minY + clampedMinY * windowFrame.height,
            width: max((clampedMaxX - clampedMinX) * windowFrame.width, 1),
            height: max((clampedMaxY - clampedMinY) * windowFrame.height, 1)
        )
        return screens.contains(where: { $0.intersects(rect) }) ? rect : nil
    }

    private struct Snapshot: Sendable {
        let tempURL: URL
        let windowFrame: NSRect
    }

    private static func captureWindowSnapshot(
        pid: pid_t,
        preferredAppKitFrame: NSRect?,
        primaryScreenTop: CGFloat,
        screens: [CGRect]
    ) async -> Snapshot? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let candidates = content.windows.filter { window in
                window.owningApplication?.processID == pid
                    && window.windowLayer == 0
                    && window.isOnScreen
                    && window.frame.width >= 60
                    && window.frame.height >= 60
            }
            guard !candidates.isEmpty else { return nil }
            let targetWindow: SCWindow
            if let preferredAppKitFrame, !preferredAppKitFrame.isEmpty {
                targetWindow = candidates.min { lhs, rhs in
                    let lf = NSRect(x: lhs.frame.minX, y: primaryScreenTop - lhs.frame.maxY,
                                    width: lhs.frame.width, height: lhs.frame.height)
                    let rf = NSRect(x: rhs.frame.minX, y: primaryScreenTop - rhs.frame.maxY,
                                    width: rhs.frame.width, height: rhs.frame.height)
                    return frameDistance(lf, preferredAppKitFrame) < frameDistance(rf, preferredAppKitFrame)
                } ?? candidates[0]
            } else {
                targetWindow = candidates[0]
            }

            let windowFrame = NSRect(
                x: targetWindow.frame.minX,
                y: primaryScreenTop - targetWindow.frame.maxY,
                width: targetWindow.frame.width,
                height: targetWindow.frame.height
            )
            guard screens.contains(where: { $0.intersects(windowFrame) }) else { return nil }

            let filter = SCContentFilter(desktopIndependentWindow: targetWindow)
            let config = SCStreamConfiguration()
            config.width = max(1, Int(targetWindow.frame.width.rounded()))
            config.height = max(1, Int(targetWindow.frame.height.rounded()))
            config.scalesToFit = true
            config.showsCursor = false
            config.capturesAudio = false

            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let tempURL = FileManager.default.temporaryDirectory
                .appending(path: "asky-selection-locate-\(UUID().uuidString).png")
            guard writePNG(image, to: tempURL) else { return nil }
            return Snapshot(tempURL: tempURL, windowFrame: windowFrame)
        } catch {
            return nil
        }
    }

    private static func frameDistance(_ a: NSRect, _ b: NSRect) -> CGFloat {
        abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height)
    }

    private static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }
}

import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import ScreenshotCore
import Testing

@Suite("ScreenshotCore")
struct ScreenshotCoreTests {
    @Test func previewPositionRoundTrips() throws {
        for position in ScreenshotPreviewPosition.allCases {
            #expect(position.isEnabled == (position != .off))
            let data = try JSONEncoder().encode(position)
            #expect(try JSONDecoder().decode(ScreenshotPreviewPosition.self, from: data) == position)
        }
    }

    @Test func previewCardsStackInwardOnOffsetDisplay() {
        let screen = CGRect(x: -1200, y: 100, width: 1200, height: 800)
        let card = CGSize(width: 280, height: 168)
        func frame(_ position: ScreenshotPreviewPosition, _ index: Int) -> CGRect? {
            ScreenshotCropGeometry.previewCardFrame(index: index, position: position, cardSize: card, within: screen)
        }
        #expect(frame(.off, 0) == nil)
        #expect(frame(.topRight, -1) == nil)
        for index in 0...1 {
            let offset = CGFloat(index) * 178
            #expect(frame(.bottomLeft, index) == CGRect(x: -1182, y: 118 + offset, width: 280, height: 168))
            #expect(frame(.bottomRight, index) == CGRect(x: -298, y: 118 + offset, width: 280, height: 168))
            #expect(frame(.topLeft, index) == CGRect(x: -1182, y: 714 - offset, width: 280, height: 168))
            #expect(frame(.topRight, index) == CGRect(x: -298, y: 714 - offset, width: 280, height: 168))
        }
        #expect(frame(.topRight, 5) == frame(.bottomRight, 0))
        #expect(frame(.bottomLeft, 5) == frame(.topLeft, 0))
    }

    @Test func previewCardsFitTightScreens() {
        let screen = CGRect(x: 10, y: -200, width: 290, height: 160)
        let frame = ScreenshotCropGeometry.previewCardFrame(
            index: 3, position: .topRight, cardSize: CGSize(width: 280, height: 168), within: screen
        )
        #expect(frame == CGRect(x: 15, y: -200, width: 280, height: 160))
    }

    private func makeSolidImage(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws -> CGImage {
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        for index in stride(from: 0, to: buffer.count, by: 4) {
            buffer[index] = r
            buffer[index + 1] = g
            buffer[index + 2] = b
            buffer[index + 3] = 255
        }
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try #require(CGDataProvider(data: Data(buffer) as CFData))
        return try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
    }

    @Test func encodesAllNativeFormatsAndRoundTripsDimensions() throws {
        let image = try makeSolidImage(width: 64, height: 48, r: 42, g: 135, b: 245)
        for format in ScreenshotExportFormat.allCases {
            let data = try ScreenshotImageEncoder.encode(image, format: format)
            #expect(!data.isEmpty)
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(decoded.width == 64)
            #expect(decoded.height == 48)
        }
    }

    @Test func pixelCropConvertsAppKitSelectionToRetinaTopLeftPixels() throws {
        // Primary display 1440x900 @2x => 2880x1800 pixels
        let screenFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        // Selection near top-left in AppKit space (y from 700 to 900 => top 200 pt)
        let selection = CGRect(x: 100, y: 700, width: 300, height: 200)
        let crop = try #require(ScreenshotCropGeometry.pixelCropRect(
            selectionInScreen: selection,
            screenFrame: screenFrame,
            imagePixelSize: CGSize(width: 2880, height: 1800)
        ))
        #expect(crop == CGRect(x: 200, y: 0, width: 600, height: 400))
    }

    @Test func resizeAndMoveRespectBoundsAndMinimumSize() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let initial = CGRect(x: 100, y: 200, width: 200, height: 150)

        let shrunk = ScreenshotCropGeometry.resizedRect(
            from: initial,
            handle: .left,
            delta: CGSize(width: 500, height: 0),
            bounds: bounds,
            minimumSize: 20
        )
        #expect(shrunk.width == 20)
        #expect(shrunk.maxX == initial.maxX)

        let moved = ScreenshotCropGeometry.movedRect(
            from: initial,
            delta: CGSize(width: 2000, height: -500),
            bounds: bounds
        )
        #expect(moved == CGRect(x: 800, y: 0, width: 200, height: 150))
    }

    @Test func bestWindowSkipsExcludedAndHiddenCandidates() {
        let hidden = ScreenshotWindowCandidate(
            windowID: 1, ownerPID: 10, ownerName: "Ghost", title: "",
            frame: CGRect(x: 0, y: 0, width: 500, height: 500), layer: 0, alpha: 0
        )
        let ownOverlay = ScreenshotWindowCandidate(
            windowID: 2, ownerPID: 99, ownerName: "Asky", title: "",
            frame: CGRect(x: 0, y: 0, width: 500, height: 500), layer: 0, alpha: 1
        )
        let safari = ScreenshotWindowCandidate(
            windowID: 3, ownerPID: 20, ownerName: "Safari", title: "Docs",
            frame: CGRect(x: 50, y: 50, width: 400, height: 400), layer: 0, alpha: 1
        )
        let hit = ScreenshotCropGeometry.bestWindow(
            at: CGPoint(x: 120, y: 120),
            candidates: [hidden, ownOverlay, safari],
            excludingPIDs: [99]
        )
        #expect(hit?.windowID == 3)
    }

    @Test(arguments: [0, 3, 8, 101])
    func excludingScreenshotWindowsKeepsOtherWindowsOfTheSameProcess(layer: Int) {
        let rect = CGRect(x: 50, y: 50, width: 500, height: 300)
        let point = CGPoint(x: 100, y: 100)
        let tray = ScreenshotWindowCandidate(windowID: 1, ownerPID: 50, ownerName: "Asky", title: "",
                                            frame: rect, layer: 3)
        let target = ScreenshotWindowCandidate(windowID: 2, ownerPID: 50, ownerName: "Asky", title: "",
                                               frame: rect, layer: layer)
        let windows = [tray, target]
        #expect(ScreenshotCropGeometry.bestWindow(at: point, candidates: windows,
                                                  excludingWindowIDs: [tray.windowID]) == target)
        #expect(ScreenshotCropGeometry.bestWindow(at: point, candidates: windows,
                                                  excludingWindowIDs: [tray.windowID, target.windowID]) == nil)
        #expect(ScreenshotCropGeometry.canCaptureWindow(target, selection: rect))
    }

    @Test func bestWindowSelectsFloatingOverlaysAndSkipsSystemLayers() {
        let dock = ScreenshotWindowCandidate(
            windowID: 10, ownerPID: 1, ownerName: "Dock", title: "",
            frame: CGRect(x: 0, y: 0, width: 800, height: 600), layer: 20, alpha: 1
        )
        let mainMenu = ScreenshotWindowCandidate(
            windowID: 11, ownerPID: 1, ownerName: "Window Server", title: "",
            frame: CGRect(x: 0, y: 0, width: 800, height: 600), layer: 24, alpha: 1
        )
        let screenSaver = ScreenshotWindowCandidate(
            windowID: 12, ownerPID: 2, ownerName: "Overlay", title: "",
            frame: CGRect(x: 0, y: 0, width: 800, height: 600), layer: 1000, alpha: 1
        )
        let launcher = ScreenshotWindowCandidate(
            windowID: 13, ownerPID: 50, ownerName: "Asky", title: "",
            frame: CGRect(x: 200, y: 200, width: 500, height: 320), layer: 3, alpha: 1
        )
        let popupMenu = ScreenshotWindowCandidate(
            windowID: 14, ownerPID: 50, ownerName: "Asky", title: "",
            frame: CGRect(x: 220, y: 220, width: 200, height: 180), layer: 101, alpha: 1
        )
        let safari = ScreenshotWindowCandidate(
            windowID: 15, ownerPID: 20, ownerName: "Safari", title: "Docs",
            frame: CGRect(x: 50, y: 50, width: 700, height: 500), layer: 0, alpha: 1
        )
        let candidates = [screenSaver, mainMenu, dock, popupMenu, launcher, safari]

        #expect(ScreenshotCropGeometry.bestWindow(at: CGPoint(x: 260, y: 260), candidates: candidates)?.windowID == 14)
        #expect(ScreenshotCropGeometry.bestWindow(at: CGPoint(x: 500, y: 300), candidates: candidates)?.windowID == 13)
        #expect(ScreenshotCropGeometry.bestWindow(at: CGPoint(x: 100, y: 100), candidates: candidates)?.windowID == 15)
        for window in [launcher, popupMenu, safari] {
            #expect(ScreenshotCropGeometry.canCaptureWindow(window, selection: window.frame))
            #expect(!ScreenshotCropGeometry.canCaptureWindow(window, selection: window.frame.insetBy(dx: 1, dy: 0)))
        }
        #expect(!ScreenshotCropGeometry.canCaptureWindow(mainMenu, selection: mainMenu.frame))
        #expect(!ScreenshotCropGeometry.isSelectableWindowLayer(-1))
        #expect(!ScreenshotCropGeometry.isSelectableWindowLayer(20))
        #expect(!ScreenshotCropGeometry.isSelectableWindowLayer(24))
        #expect(!ScreenshotCropGeometry.isSelectableWindowLayer(102))
        #expect(ScreenshotCropGeometry.isSelectableWindowLayer(0))
        #expect(ScreenshotCropGeometry.isSelectableWindowLayer(3))
        #expect(ScreenshotCropGeometry.isSelectableWindowLayer(101))
    }

    @Test func toolbarFlipsAboveWhenSelectionTouchesBottomEdge() {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let lowSelection = CGRect(x: 300, y: 10, width: 400, height: 200)
        let toolbar = CGSize(width: 320, height: 40)
        let origin = ScreenshotCropGeometry.toolbarOrigin(for: lowSelection, toolbarSize: toolbar, within: bounds)
        #expect(origin.y >= lowSelection.maxY)
        #expect(origin.x >= bounds.minX + 12)
        #expect(origin.x + toolbar.width <= bounds.maxX - 12)
    }

    @Test func samplesPixelColorAndFormatsStrings() throws {
        let image = try makeSolidImage(width: 100, height: 100, r: 0x3A, g: 0x7B, b: 0xD5)
        let sampled = try #require(ScreenshotImageEncoder.sampleColor(
            in: image,
            at: CGPoint(x: 25, y: 25),
            screenFrame: CGRect(x: 0, y: 0, width: 50, height: 50)
        ))
        #expect(sampled.hexString == "#3A7BD5")
        #expect(sampled.rgbString == "rgb(58, 123, 213)")
    }

    @Test func filenameBuilderSanitizesAndDeduplicates() {
        let name = ScreenshotFilenameBuilder.makeFilename(
            prefix: "Asky",
            label: "Safari: Main/Window",
            date: Date(timeIntervalSince1970: 1_700_000_000),
            format: .heic
        )
        #expect(name.hasPrefix("Asky_Safari-Main-Window_"))
        #expect(name.hasSuffix(".heic"))

        let existing: Set<String> = ["/tmp/shot.png", "/tmp/shot-2.png"]
        let url = ScreenshotFilenameBuilder.uniqueURL(
            in: URL(filePath: "/tmp"),
            filename: "shot.png",
            exists: { existing.contains($0.path) }
        )
        #expect(url.lastPathComponent == "shot-3.png")
    }

    @Test func trimsOuterTransparentShadowPadding() throws {
        let width = 80
        let height = 60
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        // Outer soft shadow (alpha = 10) around a 40x30 opaque window body at (20, 15).
        for y in 10..<50 {
            for x in 12..<68 {
                let offset = y * bytesPerRow + x * 4
                let inBody = (20..<60).contains(x) && (15..<45).contains(y)
                buffer[offset] = inBody ? 240 : 0
                buffer[offset + 1] = inBody ? 240 : 0
                buffer[offset + 2] = inBody ? 240 : 0
                buffer[offset + 3] = inBody ? 255 : 10
            }
        }
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try #require(CGDataProvider(data: Data(buffer) as CFData))
        let image = try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))

        let trimmed = ScreenshotImageEncoder.trimmingTransparentPadding(image)
        #expect(trimmed.width == 40)
        #expect(trimmed.height == 30)
        let expected = try #require(image.cropping(to: CGRect(x: 20, y: 15, width: 40, height: 30)))
        #expect(try ScreenshotImageEncoder.encode(trimmed, format: .png) == ScreenshotImageEncoder.encode(expected, format: .png))
    }

    @Test func cropsPaddedShadowCaptureSymmetricallyWithoutClippingShadow() throws {
        // Oversized canvas (200x160) holding a 100x60 window at x=20..<120, y=12..<72
        // with soft shadow extending to x=2..<136 (slightly shorter on right due to AA) and y=2..<100.
        let width = 200
        let height = 160
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        for y in 2..<100 {
            for x in 2..<136 {
                let offset = y * bytesPerRow + x * 4
                let inBody = (20..<120).contains(x) && (12..<72).contains(y)
                buffer[offset] = inBody ? 220 : 0
                buffer[offset + 1] = inBody ? 220 : 0
                buffer[offset + 2] = inBody ? 220 : 0
                buffer[offset + 3] = inBody ? 255 : 12
            }
        }
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try #require(CGDataProvider(data: Data(buffer) as CFData))
        let image = try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))

        let cropped = ScreenshotImageEncoder.croppingPaddedShadowCapture(image)
        // Left margin = 20, window body width = 100 => right margin must also be 20 (total width = 140).
        #expect(cropped.width == 140)
        // Top shadow starts at y=2 and ends at y=99 => bottom safety margin mirrors top (99 + 1 + 2 = 102).
        #expect(cropped.height == 102)
        let expected = try #require(image.cropping(to: CGRect(x: 0, y: 0, width: 140, height: 102)))
        #expect(try ScreenshotImageEncoder.encode(cropped, format: .png) == ScreenshotImageEncoder.encode(expected, format: .png))
    }

    @Test func cropsPaddedShadowCaptureWhenWindowHasNoShadow() throws {
        let width = 160
        let height = 120
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        for y in 0..<80 {
            for x in 0..<100 {
                let offset = y * bytesPerRow + x * 4
                buffer[offset] = 200
                buffer[offset + 1] = 200
                buffer[offset + 2] = 200
                buffer[offset + 3] = 255
            }
        }
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try #require(CGDataProvider(data: Data(buffer) as CFData))
        let image = try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))

        let cropped = ScreenshotImageEncoder.croppingPaddedShadowCapture(image)
        #expect(cropped.width == 100)
        #expect(cropped.height == 80)
    }

    @Test func detectsUnobstructedWindowOnScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let topNonOverlapping = ScreenshotWindowCandidate(
            windowID: 1, ownerPID: 10, ownerName: "TopAside", title: "",
            frame: CGRect(x: 20, y: 20, width: 160, height: 120), layer: 3, alpha: 1
        )
        let launcher = ScreenshotWindowCandidate(
            windowID: 2, ownerPID: 20, ownerName: "Asky", title: "",
            frame: CGRect(x: 300, y: 200, width: 600, height: 380), layer: 3, alpha: 1
        )
        let occludedBehind = ScreenshotWindowCandidate(
            windowID: 3, ownerPID: 30, ownerName: "Safari", title: "",
            frame: CGRect(x: 250, y: 150, width: 800, height: 500), layer: 0, alpha: 1
        )
        let partialOffscreen = ScreenshotWindowCandidate(
            windowID: 4, ownerPID: 40, ownerName: "Offscreen", title: "",
            frame: CGRect(x: -50, y: 200, width: 200, height: 200), layer: 0, alpha: 1
        )
        let windows = [topNonOverlapping, launcher, occludedBehind, partialOffscreen]

        #expect(ScreenshotCropGeometry.isWindowUnobstructed(topNonOverlapping, in: windows, screenFrame: screen))
        #expect(ScreenshotCropGeometry.isWindowUnobstructed(launcher, in: windows, screenFrame: screen))
        #expect(!ScreenshotCropGeometry.isWindowUnobstructed(occludedBehind, in: windows, screenFrame: screen))
        #expect(!ScreenshotCropGeometry.isWindowUnobstructed(partialOffscreen, in: windows, screenFrame: screen))
    }

    private func makeRGBAImage(width: Int, height: Int, fill: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) throws -> CGImage {
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b, a) = fill(x, y)
                let off = y * bytesPerRow + x * 4
                buffer[off] = r
                buffer[off + 1] = g
                buffer[off + 2] = b
                buffer[off + 3] = a
            }
        }
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try #require(CGDataProvider(data: Data(buffer) as CFData))
        return try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
    }

    private func readRGBA(_ image: CGImage, x: Int, y: Int) throws -> (UInt8, UInt8, UInt8, UInt8) {
        let bytesPerRow = image.width * 4
        var buffer = [UInt8](repeating: 0, count: image.height * bytesPerRow)
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try #require(CGContext(
            data: &buffer,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let off = y * bytesPerRow + x * 4
        return (buffer[off], buffer[off + 1], buffer[off + 2], buffer[off + 3])
    }

    @Test func compositesDisplayBackdropWithRoundedMaskAndShadow() throws {
        // Real on-screen Liquid Glass appearance (bright frosted light gray ~238).
        let displayCrop = try makeRGBAImage(width: 40, height: 30) { _, _ in (238, 240, 242, 255) }

        // Isolated shadowless window capture: darkened opaque interior (118) with transparent corners
        // and a 1px anti-aliased edge at (1, 1) with alpha = 128.
        let windowMask = try makeRGBAImage(width: 40, height: 30) { x, y in
            if x == 0 && y == 0 { return (0, 0, 0, 0) }
            if x == 1 && y == 1 { return (59, 59, 59, 128) }
            return (118, 118, 118, 255)
        }

        // Shadowless composite: keeps transparent corner, bright frosted interior, anti-aliased edge.
        let shadowless = ScreenshotImageEncoder.compositingDisplayWindowBackdrop(
            displayCrop: displayCrop, windowMask: windowMask, shadowedWindow: nil
        )
        #expect(shadowless.width == 40 && shadowless.height == 30)
        #expect(try readRGBA(shadowless, x: 0, y: 0) == (0, 0, 0, 0))
        #expect(try readRGBA(shadowless, x: 20, y: 15) == (238, 240, 242, 255))
        let aaShadowless = try readRGBA(shadowless, x: 1, y: 1)
        #expect(aaShadowless.3 == 128)
        #expect(abs(Int(aaShadowless.0) - 119) <= 2)

        // Shadowed capture (60x50): window sits at offset (10, 8), surrounded by black shadow (alpha = 80).
        let shadowed = try makeRGBAImage(width: 60, height: 50) { x, y in
            let cx = x - 10
            let cy = y - 8
            if (0..<40).contains(cx) && (0..<30).contains(cy) {
                if cx == 0 && cy == 0 { return (0, 0, 0, 80) }
                if cx == 1 && cy == 1 { return (59, 59, 59, 168) } // 128 + 80 * (1 - 128/255)
                return (118, 118, 118, 255)
            }
            if (4..<56).contains(x) && (2..<46).contains(y) {
                return (0, 0, 0, 80)
            }
            return (0, 0, 0, 0)
        }

        let composited = ScreenshotImageEncoder.compositingDisplayWindowBackdrop(
            displayCrop: displayCrop, windowMask: windowMask, shadowedWindow: shadowed
        )
        #expect(composited.width == 60 && composited.height == 50)
        // Outer shadow and corner shadow remain untouched.
        #expect(try readRGBA(composited, x: 5, y: 5) == (0, 0, 0, 80))
        #expect(try readRGBA(composited, x: 10, y: 8) == (0, 0, 0, 80))
        // Interior switches from darkened (118) to real screen Liquid Glass (238, 240, 242).
        #expect(try readRGBA(composited, x: 30, y: 23) == (238, 240, 242, 255))
        // Anti-aliased edge keeps shadow alpha behind bright glass RGB without dark fringe.
        let aaShadowed = try readRGBA(composited, x: 11, y: 9)
        #expect(aaShadowed.3 == 168)
        #expect(abs(Int(aaShadowed.0) - 119) <= 2)
    }

    @Test func preservesPureAlphaTransparentWindowWithoutSubstitutingDisplayCrop() throws {
        let displayCrop = try makeRGBAImage(width: 40, height: 30) { _, _ in (250, 250, 250, 255) }
        // Pure semi-transparent window (alphaValue = 0.5, no opaque CABackdropLayer).
        let windowMask = try makeRGBAImage(width: 40, height: 30) { _, _ in (64, 64, 64, 128) }
        let result = ScreenshotImageEncoder.compositingDisplayWindowBackdrop(
            displayCrop: displayCrop, windowMask: windowMask, shadowedWindow: nil
        )
        #expect(try readRGBA(result, x: 20, y: 15) == (64, 64, 64, 128))
    }

    // The app loupe uses ScreenshotOverlayTextRenderer.Style, covered by ScreenshotAnnotationRegression.checkReadoutStyle.
    @Test func offlineCoreTextRendererMeasuresAndDrawsSampleLinesWithoutCrash() throws {
        let width = 160
        let height = 80
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("Failed to create offscreen CGContext")
            return
        }

        ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let colorFont = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium) as CTFont
        let hintFont = NSFont.systemFont(ofSize: 10, weight: .regular) as CTFont
        let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium) as CTFont

        let measured = ScreenshotCoreTextRenderer.measureLine("1440 × 900", font: badgeFont)
        #expect(measured.width > 0 && measured.height > 0)

        ScreenshotCoreTextRenderer.drawLine(
            "#1A2B3C",
            font: colorFont,
            color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
            in: CGRect(x: 12, y: 44, width: 136, height: 16),
            ctx: ctx
        )
        ScreenshotCoreTextRenderer.drawLine(
            "(120, 240) · C 复制色值",
            font: hintFont,
            color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.65),
            in: CGRect(x: 10, y: 14, width: 140, height: 16),
            ctx: ctx
        )
        ScreenshotCoreTextRenderer.drawLine(
            "1440 × 900",
            font: badgeFont,
            color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
            at: CGPoint(x: 10, y: 62),
            in: ctx
        )

        guard let rendered = ctx.makeImage(), let data = rendered.dataProvider?.data else {
            Issue.record("Failed to extract offscreen rendered image")
            return
        }
        let bytes = CFDataGetBytePtr(data)!
        let totalBytes = CFDataGetLength(data)
        var brightPixels = 0
        for offset in stride(from: 0, to: totalBytes, by: 4) {
            if bytes[offset] > 120 { brightPixels += 1 }
        }
        #expect(brightPixels > 20)
    }

    @Test func pinFromClipboardHasItsOwnScreenshotCommand() {
        let command = ScreenshotCommand.pinFromClipboard
        #expect(command.rawValue == "screenshotPinFromClipboard")
        #expect(command.defaultTitleKey == "从剪贴板贴图")
        #expect(ScreenshotCommand.allCommandIDs.filter { $0 == command.rawValue }.count == 1)
        #expect(command != .pin)
    }

    @Test func askAICommandIsRegisteredInScreenshotFamily() {
        #expect(ScreenshotCommand.askAI.rawValue == "screenshotAskAI")
        #expect(ScreenshotCommand.askAI.defaultTitleKey == "截图问 AI")
        #expect(ScreenshotCommand.allCases.contains(.askAI))
        #expect(ScreenshotCommand.allCommandIDs.contains("screenshotAskAI"))
    }

    @Test func targetWindowResolverSkipsAskyAndPicksFrontmostOrPreferredExternalApp() {
        let ownPID: Int32 = 100
        let chromePID: Int32 = 200
        let vscodePID: Int32 = 300
        let finderPID: Int32 = 400

        let askyOverlay = ScreenshotWindowCandidate(
            windowID: 1, ownerPID: ownPID, ownerName: "Asky", title: "Launcher",
            frame: CGRect(x: 200, y: 200, width: 680, height: 420), layer: 0, alpha: 1
        )
        let floatingStatus = ScreenshotWindowCandidate(
            windowID: 2, ownerPID: chromePID, ownerName: "Chrome", title: "Overlay",
            frame: CGRect(x: 0, y: 0, width: 300, height: 200), layer: 25, alpha: 1
        )
        let tinyStrip = ScreenshotWindowCandidate(
            windowID: 3, ownerPID: finderPID, ownerName: "Finder", title: "",
            frame: CGRect(x: 0, y: 0, width: 40, height: 20), layer: 0, alpha: 1
        )
        let hiddenWindow = ScreenshotWindowCandidate(
            windowID: 4, ownerPID: finderPID, ownerName: "Finder", title: "Hidden",
            frame: CGRect(x: 0, y: 0, width: 800, height: 600), layer: 0, alpha: 0
        )
        let vscodeWindow = ScreenshotWindowCandidate(
            windowID: 5, ownerPID: vscodePID, ownerName: "Code", title: "Editor",
            frame: CGRect(x: 100, y: 100, width: 1200, height: 800), layer: 0, alpha: 1
        )
        let chromeWindow = ScreenshotWindowCandidate(
            windowID: 6, ownerPID: chromePID, ownerName: "Chrome", title: "Docs",
            frame: CGRect(x: 50, y: 50, width: 1100, height: 750), layer: 0, alpha: 1
        )

        let zOrder = [askyOverlay, floatingStatus, tinyStrip, hiddenWindow, vscodeWindow, chromeWindow]

        // 1. Global hotkey triggered while Chrome is frontmost -> picks Chrome despite Asky/VSCode in list.
        #expect(ScreenshotTargetWindowResolver.resolveTargetPID(
            ownPID: ownPID,
            frontmostPID: chromePID,
            preferredExternalPID: vscodePID,
            candidates: zOrder
        ) == chromePID)

        // 2. Triggered from Asky Launcher (Asky is frontmost) -> skips ownPID and picks behind-launcher preferred app.
        #expect(ScreenshotTargetWindowResolver.resolveTargetPID(
            ownPID: ownPID,
            frontmostPID: ownPID,
            preferredExternalPID: chromePID,
            candidates: zOrder
        ) == chromePID)

        // 3. Frontmost app (Finder desktop) has no valid visible window -> falls back to topmost visible external window.
        #expect(ScreenshotTargetWindowResolver.resolveTargetPID(
            ownPID: ownPID,
            frontmostPID: finderPID,
            preferredExternalPID: nil,
            candidates: zOrder
        ) == vscodePID)

        // 4. Only Asky windows exist -> returns nil so we never capture Asky itself.
        #expect(ScreenshotTargetWindowResolver.resolveTargetPID(
            ownPID: ownPID,
            frontmostPID: ownPID,
            preferredExternalPID: ownPID,
            candidates: [askyOverlay]
        ) == nil)
    }
}

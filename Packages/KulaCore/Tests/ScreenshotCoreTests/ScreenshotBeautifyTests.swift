import CoreGraphics
import Foundation
import ScreenshotCore
import Testing

@Suite("Screenshot beautification")
struct ScreenshotBeautifyTests {
    private let red = ScreenshotRGBColor(hex: 0xff0000)
    private let blue = ScreenshotRGBColor(hex: 0x0000ff)

    private func image(split: Int = 0, width: Int = 160) throws -> CGImage {
        let ctx = try #require(CGContext(data: nil, width: width, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(blue.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: 100))
        ctx.setFillColor(red.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: split, height: 100))
        return try #require(ctx.makeImage())
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> SampledRGB {
        try #require(ScreenshotImageEncoder.samplePixel(in: image, x: x, y: y))
    }

    private func alpha(_ image: CGImage, _ x: Int, _ y: Int) throws -> UInt8 {
        try #require(image.alphaInfo == .premultipliedLast && image.bitsPerPixel == 32)
        let data = try #require(image.dataProvider?.data)
        return CFDataGetBytePtr(data)[y * image.bytesPerRow + x * 4 + 3]
    }

    @Test func settingsDecodeLegacyAndRoundTrip() throws {
        let legacy = Data("""
        {"isEnabled":true,"backdrop":{"adaptive":{}},"padding":19,"cornerRadius":22,"shadowIntensity":0.7,
         "inset":6,"aspectRatio":"4:5","wallpaperBlur":9,"noiseAmount":0.03}
        """.utf8)
        var settings = try JSONDecoder().decode(ScreenshotBeautifySettings.self, from: legacy)
        #expect(settings.outerCornerRadius == 0 && settings.shadowBlur == 34 && settings.position == .center)
        #expect(settings == ScreenshotBeautifySettings(isEnabled: true, backdrop: .adaptive, padding: 19,
            cornerRadius: 22, shadowIntensity: 0.7, inset: 6, aspectRatio: .ratio4x5, wallpaperBlur: 9, noiseAmount: 0.03))
        settings.outerCornerRadius = 41
        settings.shadowBlur = 60
        settings.position = .bottomRight
        let encoded = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(ScreenshotBeautifySettings.self, from: encoded) == settings)
    }

    @Test func dockedGeometryAndCornerPixels() throws {
        let base = try image()
        let positions: [ScreenshotBeautifyPosition] = [
            .topLeft, .topCenter, .topRight, .middleLeft, .center, .middleRight, .bottomLeft, .bottomCenter, .bottomRight
        ]
        #expect(ScreenshotBeautifyPosition.allCases == positions)
        // Each row/column has one of three exact placements with 16 px padding and 4 px inset.
        let columns: [(frame: Int, width: Int, content: Int, canvas: Int)] = [
            (0, 164, 0, 180), (16, 168, 20, 200), (16, 164, 20, 180)
        ]
        let rows: [(frame: Int, height: Int, content: Int, canvas: Int)] = [
            (16, 104, 20, 120), (16, 108, 20, 140), (0, 104, 0, 120)
        ]
        for (index, position) in positions.enumerated() {
            let col = index % 3, row = index / 3
            let x = columns[col], y = rows[row]
            var settings = ScreenshotBeautifySettings(isEnabled: true, backdrop: .solid(red), padding: 16,
                cornerRadius: 14, shadowIntensity: 0, inset: 4, position: position)
            let layout = ScreenshotBeautifyLayout(image: base, settings: settings)
            #expect(layout.canvas == CGRect(x: 0, y: 0, width: x.canvas, height: y.canvas))
            #expect(layout.frame == CGRect(x: x.frame, y: y.frame, width: x.width, height: y.height))
            #expect(layout.content == CGRect(x: x.content, y: y.content, width: 160, height: 100))
            let expected = ScreenshotCornerRadii(topLeft: row == 0 || col == 0 ? 0 : 14,
                topRight: row == 0 || col == 2 ? 0 : 14, bottomLeft: row == 2 || col == 0 ? 0 : 14,
                bottomRight: row == 2 || col == 2 ? 0 : 14)
            #expect(layout.cornerRadii == expected)

            // Remove the inset so every corner samples the screenshot or backdrop directly.
            settings.inset = 0
            let result = try #require(ScreenshotBeautifyRenderer.render(baseImage: base, annotations: nil,
                                                                        settings: settings, backdropImage: nil))
            let left = x.frame, right = left + base.width - 1
            let top = result.height - y.frame - base.height, bottom = top + base.height - 1
            for (px, py, radius) in [(left, top, expected.topLeft), (right, top, expected.topRight),
                                     (left, bottom, expected.bottomLeft), (right, bottom, expected.bottomRight)] {
                #expect(try pixel(result, px, py) == (radius == 0 ? blue : red), "Position \(position) at \(px), \(py)")
            }
        }
    }

    @Test func radiiRespectBoundsAndInactiveSettings() throws {
        let base = try image()
        var settings = ScreenshotBeautifySettings(isEnabled: true, padding: 0, cornerRadius: 90,
            aspectRatio: .auto, outerCornerRadius: 90, position: .topLeft)
        let layout = ScreenshotBeautifyLayout(image: base, settings: settings)
        #expect(layout.radius == 48 && layout.outerRadius == 48)
        let narrow = ScreenshotBeautifyLayout(image: try image(width: 25), settings: settings)
        #expect(narrow.radius == 12.5 && narrow.outerRadius == 12.5)
        settings.backdrop = .none
        settings.padding = 30
        settings.inset = 8
        settings.aspectRatio = .ratio4x5
        let inactive = ScreenshotBeautifyLayout(image: base, settings: settings)
        #expect(inactive.canvas == CGRect(x: 0, y: 0, width: 160, height: 100))
        #expect(inactive.frame == inactive.canvas && inactive.content == inactive.canvas)
        #expect(inactive.radius == 0 && inactive.outerRadius == 0 && inactive.cornerRadii == .zero)
    }

    @Test func dominantColors() throws {
        let solid = ScreenshotBeautifyRenderer.extractDominantColors(from: try image())
        #expect(solid.primary == blue && solid.secondary == blue)
        let pair = ScreenshotBeautifyRenderer.extractDominantColors(from: try image(split: 120))
        #expect(pair.primary == red && pair.secondary == blue)
    }

    @Test func ratiosAndInsets() throws {
        let base = try image()
        for (ratio, w, h) in [(ScreenshotCanvasAspectRatio.auto, 200, 140), (.ratio16x9, 256, 144),
                              (.ratio4x3, 200, 150), (.ratio1x1, 200, 200), (.ratio3x2, 210, 140),
                              (.ratio4x5, 200, 250), (.ratio9x16, 207, 368)] {
            let settings = ScreenshotBeautifySettings(isEnabled: true, backdrop: .solid(red), padding: 16, inset: 4, aspectRatio: ratio)
            let layout = ScreenshotBeautifyLayout(image: base, settings: settings)
            let content = CGRect(x: (w - base.width) / 2, y: (h - base.height) / 2, width: base.width, height: base.height)
            #expect(layout.canvas == CGRect(x: 0, y: 0, width: w, height: h))
            #expect(layout.content == content && layout.frame == content.insetBy(dx: -4, dy: -4))
            let result = try #require(ScreenshotBeautifyRenderer.render(baseImage: base, annotations: nil,
                                                                        settings: settings, backdropImage: nil))
            #expect(result.width == w && result.height == h)
            #expect(try pixel(result, (w - 160) / 2 - 2, h / 2) == blue)
        }
    }

    @Test func backgroundsAndBlur() throws {
        let base = try image()
        let backdrop = try image(split: 80)
        let variants: [ScreenshotBackdropStyle] = [.solid(red), .adaptive, .grid(dark: true), .grid(dark: false),
            .bundledWallpaper(id: "Iris"), .customImage(id: "photo"), .desktopWallpaper(blurred: true)]
            + ScreenshotGradientPreset.allCases.map { .gradient($0) }
        for style in variants {
            let settings = ScreenshotBeautifySettings(isEnabled: true, backdrop: style, shadowIntensity: 0,
                                                       wallpaperBlur: 12, noiseAmount: 0)
            let result = try #require(ScreenshotBeautifyRenderer.render(baseImage: base, annotations: nil,
                                                                        settings: settings, backdropImage: backdrop))
            let corner = try pixel(result, 2, 2)
            #expect(corner != blue)
            #expect(try pixel(result, 144, 114) == blue)
            if style.usesImage {
                #expect(corner.red > 240)
                let middle = try pixel(result, 144, 2)
                #expect(middle.red > 30 && middle.blue > 30)
            } else if style == .solid(red) {
                #expect(corner == red)
            }
            let encoded = try JSONEncoder().encode(settings)
            #expect(try JSONDecoder().decode(ScreenshotBeautifySettings.self, from: encoded) == settings)
        }
    }

    @Test func previewMatchesExportOutsideTheEditableCanvas() throws {
        let base = try image()
        var settings = ScreenshotBeautifySettings(isEnabled: true, padding: 25, cornerRadius: 24, inset: 2, aspectRatio: .ratio4x5)
        let preview = try #require(ScreenshotBeautifyRenderer.previewBackground(baseImage: base, settings: settings, backdropImage: nil))
        let output = try #require(ScreenshotBeautifyRenderer.render(baseImage: base, annotations: nil, settings: settings, backdropImage: nil))
        #expect(preview.width == output.width && preview.height == output.height)
        for (x, y) in [(1, 1), (19, 90), (90, 42)] {
            #expect(try pixel(preview, x, y) == pixel(output, x, y))
        }
        let topLeft = try pixel(output, (output.width - 160) / 2, (output.height - 100) / 2)
        #expect(topLeft != blue)
        settings.backdrop = .customImage(id: "deleted")
        let fallback = try #require(ScreenshotBeautifyRenderer.render(baseImage: base, annotations: nil, settings: settings, backdropImage: nil))
        #expect(try pixel(fallback, 1, 1) == pixel(output, 1, 1))
        settings.isEnabled = false
        #expect(ScreenshotBeautifyRenderer.previewBackground(baseImage: base, settings: settings, backdropImage: nil) == nil)
    }

    @Test func outerClipAndLargePreviewMatchExport() throws {
        let base = try image(width: 4096)
        var settings = ScreenshotBeautifySettings(isEnabled: true, backdrop: .solid(red), padding: 40,
            shadowIntensity: 1, inset: 20, outerCornerRadius: 24, shadowBlur: 60, position: .topLeft)
        let preview = try #require(ScreenshotBeautifyRenderer.previewBackground(baseImage: base,
            settings: settings, backdropImage: nil))
        let output = try #require(ScreenshotBeautifyRenderer.render(baseImage: base, annotations: nil,
            settings: settings, backdropImage: nil))
        #expect(output.width == 4156 && output.height == 160)
        #expect(max(preview.width, preview.height) == 1600)
        let scale = Double(preview.width) / Double(output.width)
        #expect(abs(Double(preview.height) - Double(output.height) * scale) <= 0.5)
        for result in [preview, output] {
            #expect(try alpha(result, 0, 0) == 0)
            #expect(try alpha(result, result.width - 1, result.height - 1) == 0)
            // Sample both sides of the right and bottom frame edges in export coordinates.
            func x(_ px: Int) -> Int { px * result.width / output.width }
            func y(_ px: Int) -> Int { px * result.height / output.height }
            #expect(try pixel(result, x(base.width + 10), y(50)) == blue)
            #expect(try pixel(result, x(base.width + 30), y(50)).blue == 0)
            #expect(try pixel(result, result.width / 2, y(base.height + 10)) == blue)
            #expect(try pixel(result, result.width / 2, y(base.height + 30)).red > 0)
            #expect(try alpha(result, result.width / 2, y(base.height + 30)) == 255)
        }
        settings.outerCornerRadius = 0
        let square = try #require(ScreenshotBeautifyRenderer.render(baseImage: base, annotations: nil,
            settings: settings, backdropImage: nil))
        #expect(try alpha(square, 0, 0) == 255)
    }

    @Test func shadowBlurSpreadsIntoPadding() throws {
        let base = try image()
        func sample(_ blur: Double) throws -> Int {
            let settings = ScreenshotBeautifySettings(isEnabled: true, backdrop: .solid(red), padding: 64,
                shadowIntensity: 1, shadowBlur: blur)
            let output = try #require(ScreenshotBeautifyRenderer.render(baseImage: base, annotations: nil,
                settings: settings, backdropImage: nil))
            // Sample 16 pixels below the screenshot, past both hard shadow offsets.
            return try Int(pixel(output, output.width / 2, 64 + base.height + 16).red)
        }
        let sharp = try sample(0)
        let soft = try sample(60)
        #expect(sharp == 255 && sharp - soft > 10)
        #expect(try sample(-1) == sharp)
        #expect(try sample(100) == sample(80))
    }

    @Test func dockedAnnotationsWithFixedRatios() throws {
        let base = try image()
        let viewport = CGRect(x: 310, y: 20, width: 80, height: 50)
        var doc = ScreenshotAnnotationDocument()
        var box = ScreenshotAnnotation(tool: .rectangle, start: CGPoint(x: 320, y: 25), end: CGPoint(x: 330, y: 35))
        box.style.filled = true
        doc.put(box)
        let cases: [(ScreenshotCanvasAspectRatio, ScreenshotBeautifyPosition, Int, Int, Int, Int)] = [
            // Canvas width, height and bottom-up content origin, including odd free-axis margins.
            (.ratio16x9, .topLeft, 224, 126, 0, 26), (.ratio16x9, .bottomRight, 224, 126, 64, 0),
            (.ratio16x9, .topCenter, 224, 126, 32, 26), (.ratio16x9, .middleRight, 272, 153, 112, 26),
            (.ratio4x5, .topLeft, 188, 235, 0, 135), (.ratio4x5, .bottomRight, 188, 235, 28, 0),
            (.ratio4x5, .topCenter, 212, 265, 26, 165), (.ratio4x5, .middleRight, 188, 235, 28, 67)
        ]
        for (ratio, position, w, h, x, y) in cases {
            let settings = ScreenshotBeautifySettings(isEnabled: true, padding: 19, inset: 6,
                aspectRatio: ratio, position: position)
            let layout = ScreenshotBeautifyLayout(image: base, settings: settings)
            #expect(layout.content == CGRect(x: x, y: y, width: 160, height: 100))
            let result = try #require(ScreenshotBeautifyRenderer.render(baseImage: base, annotations: doc,
                settings: settings, backdropImage: nil, viewport: viewport))
            #expect(result.width == w && result.height == h)
            #expect(try pixel(result, x + 30, h - y - 20).red > 230)
            #expect(try pixel(result, x + 70, h - y - 20) == blue)
        }
    }

    @Test func annotationCoordinatesSurviveReframing() throws {
        let base = try image()
        let viewport = CGRect(x: 310, y: 20, width: 80, height: 50)
        var doc = ScreenshotAnnotationDocument()
        var box = ScreenshotAnnotation(tool: .rectangle, start: CGPoint(x: 320, y: 25), end: CGPoint(x: 330, y: 35))
        box.style.filled = true
        doc.put(box)
        let original = doc
        for ratio in ScreenshotCanvasAspectRatio.allCases {
            let settings = ScreenshotBeautifySettings(isEnabled: true, padding: 19, inset: 6, aspectRatio: ratio)
            let result = try #require(ScreenshotBeautifyRenderer.render(baseImage: base, annotations: doc, settings: settings,
                                                                        backdropImage: nil, viewport: viewport))
            let x = (result.width - 160) / 2 + 30
            let y = result.height - (result.height - 100) / 2 - 20
            #expect(try pixel(result, x, y).red > 230)
            #expect(try pixel(result, x + 40, y) == blue)
        }
        #expect(doc == original)
        #expect(try pixel(base, 30, 80) == blue)
        for settings in [ScreenshotBeautifySettings(), .init(isEnabled: true, backdrop: .none)] {
            let marked = try #require(ScreenshotBeautifyRenderer.render(baseImage: base, annotations: doc, settings: settings,
                                                                        backdropImage: nil, viewport: viewport))
            #expect(marked.width == base.width && marked.height == base.height)
            #expect(try pixel(marked, 30, 80).red > 230)
            #expect(ScreenshotBeautifyRenderer.render(baseImage: base, annotations: nil, settings: settings, backdropImage: nil) === base)
        }
    }
}

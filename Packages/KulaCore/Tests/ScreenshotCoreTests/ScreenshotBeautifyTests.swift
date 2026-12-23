import CoreGraphics
import Foundation
import ScreenshotCore
import Testing

@Suite("Screenshot beautification")
struct ScreenshotBeautifyTests {
    private let red = ScreenshotRGBColor(hex: 0xff0000)
    private let blue = ScreenshotRGBColor(hex: 0x0000ff)

    private func image(split: Int = 0) throws -> CGImage {
        let ctx = try #require(CGContext(data: nil, width: 160, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(blue.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 100))
        ctx.setFillColor(red.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: split, height: 100))
        return try #require(ctx.makeImage())
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> SampledRGB {
        try #require(ScreenshotImageEncoder.samplePixel(in: image, x: x, y: y))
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

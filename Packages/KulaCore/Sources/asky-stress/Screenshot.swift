import CoreGraphics
import CoreText
import ToolService
import DirectActions
import TextRecognition
import Foundation
import ScreenshotCore

private func syntheticImage(_ width: Int, _ height: Int) throws -> CGImage {
    guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw StressFailure("Synthetic canvas") }
    var seed = StressSeed()
    for y in 0..<height {
        for x in stride(from: 0, to: width, by: 128) {
            let n = seed.next()
            ctx.setFillColor(red: CGFloat(n >> 56) / 255, green: CGFloat(n >> 48 & 255) / 255,
                             blue: CGFloat(n >> 40 & 255) / 255, alpha: 1)
            ctx.fill(CGRect(x: x, y: y, width: 128, height: 1))
        }
    }
    guard let result = ctx.makeImage() else { throw StressFailure("Canvas image") }
    return result
}

private func annotations(_ viewport: CGRect) -> ScreenshotAnnotationDocument {
    var document = ScreenshotAnnotationDocument()
    let tools: [ScreenshotAnnotationTool] = [.arrow, .ellipse, .rectangle, .text, .mosaic]
    for i in 0..<100 {
        let start = CGPoint(x: CGFloat(i * 97).truncatingRemainder(dividingBy: viewport.width - 150),
                            y: CGFloat(i * 131).truncatingRemainder(dividingBy: viewport.height - 90))
        var item = ScreenshotAnnotation(tool: tools[i % tools.count], start: start,
                                        end: CGPoint(x: start.x + 110, y: start.y + 55))
        item.style.privacy = .blur
        item.text = "标注 \(i)"
        document.put(item)
    }
    return document
}

extension StressRun {
    func screenshot() async throws {
        let width = full ? 5120 : 2560
        let height = width * 9 / 16
        let rounds = full ? 5 : 2
        let source = try await background { try syntheticImage(width, height) }
        let viewport = CGRect(x: 0, y: 0, width: width / 2, height: height / 2)
        let document = annotations(viewport)
        try await engine("beautify", count: rounds) { _ in
            try autoreleasepool {
                guard let rendered = ScreenshotBeautifyRenderer.render(baseImage: source, annotations: nil,
                    settings: .init(isEnabled: true), backdropImage: nil), rendered.width > width
                else { throw StressFailure("Beautify") }
                return rendered.width
            }
        }
        for format in [ScreenshotExportFormat.png, .jpeg] {
            try await engine(format.rawValue, count: rounds) { _ in
                try autoreleasepool { try ScreenshotImageEncoder.encode(source, format: format).count }
            }
        }
        try await engine("annotate", count: rounds) { _ in
            try autoreleasepool {
                let renderer = ScreenshotAnnotationRenderer(image: source, viewport: viewport)
                guard document.annotations.count == 100, let rendered = renderer.render(document),
                      rendered.width == width else { throw StressFailure("Annotation rendering") }
                return rendered.height
            }
        }

        try await ocr()

        let frames = full ? 20 : 12
        let total = 900 + (frames - 1) * 300
        let page = try await background { try syntheticImage(1200, total) }
        try await engine("stitch", count: rounds) { _ in
            try autoreleasepool {
                let stitcher = ScreenshotScrollStitcher()
                for i in 0..<frames {
                    guard let frame = page.cropping(to: CGRect(x: 0, y: i * 300, width: 1200, height: 900))
                    else { throw StressFailure("Frame crop") }
                    _ = stitcher.append(image: frame)
                }
                guard let image = stitcher.takeStitchedImage(), image.height == total
                else { throw StressFailure("Stitched image mismatch") }
                return image.height
            }
        }
    }

    private func ocr() async throws {
        guard let helper = OCRHelperClient.bundledExecutableURL else { throw StressFailure("Build asky-ocr first") }
        let url = root.appending(path: "ocr.png")
        try await background {
            guard let ctx = CGContext(data: nil, width: 1024, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw StressFailure("OCR canvas") }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 1024, height: 180))
            ctx.textPosition = CGPoint(x: 40, y: 60)
            let font = CTFontCreateWithName("Helvetica" as CFString, 62, nil)
            let text = NSAttributedString(string: "Project Notes 2026",
                                          attributes: [.init(kCTFontAttributeName as String): font])
            CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
            guard let image = ctx.makeImage() else { throw StressFailure("OCR fixture") }
            try ScreenshotImageEncoder.encode(image, format: .png).write(to: url)
        }
        let probe = StressProbe(ping: false)
        var values = [Double]()
        for _ in 0..<(full ? 3 : 1) {
            values.append(try await background {
                let start = Tick.now
                let process = Process()
                process.executableURL = helper
                process.arguments = [OCRHelperProtocol.fastFlag, url.path]
                let output = try CommandPipe(limit: 4096)
                process.standardOutput = output.pipe
                let done = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in done.signal() }
                try process.run()
                guard done.wait(timeout: .now() + 10) == .success else {
                    PluginProcessTree.terminate(process, wait: true)
                    throw StressFailure("OCR timeout")
                }
                guard process.terminationStatus == 0,
                      let text = OCRHelperProtocol.decode(output.finishData()).first?.text,
                      text.lowercased().contains("project") else { throw StressFailure("OCR recognition failed") }
                return elapsed(start)
            })
        }
        rows.append(try await probe.finish("ocr", values))
    }
}

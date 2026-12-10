import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import TextRecognition
import UniformTypeIdentifiers

/// Extracts readable text from local PDF attachments using PDFKit, automatically detecting scanned
/// pages or missing-ToUnicode CJK garbled text layers and falling back to on-device Vision OCR.
public enum PDFAttachmentExtractor {
    public enum FallbackReason: String, Sendable, Equatable {
        case scannedOrThin
        case garbledTextLayer
    }

    public enum Method: Sendable, Equatable {
        case text
        case ocr(scannedPages: Int, reason: FallbackReason)
        case unreadable(String)
    }

    public struct Result: Sendable, Equatable {
        public let text: String
        public let pageCount: Int
        public let method: Method
        public let truncated: Bool

        public init(text: String, pageCount: Int, method: Method, truncated: Bool = false) {
            self.text = text
            self.pageCount = pageCount
            self.method = method
            self.truncated = truncated
        }
    }

    /// Batch OCR recognizer mapping temporary PNG file paths to recognized text.
    public typealias OCRBatchRecognizer = @Sendable ([String]) async -> [String: String]

    public static let charsPerPageMinimum: Double = 40.0
    public static let maxOCRPages = 8
    public static let maxExtractedCharacters = 64_000
    public static let rasterDPI: CGFloat = 150.0
    public static let maxRasterPixelEdge: CGFloat = 2400.0

    private static let minHanziToJudge = 30
    private static let garbledCommonHanziThreshold = 0.15

    // Top ~300 high-frequency simplified Chinese characters used to distinguish normal Chinese PDF text
    // from garbled glyphs produced by embedded fonts missing a ToUnicode CMap.
    private static let commonHanzi: Set<Unicode.Scalar> = Set((
        "的一是不了在人有我他这个们中来上大为和国地到以说时要就出会可也你对生能而子那得于" +
        "着下自之年过发后作里用道行所然家种事成方多经么去法学如都同现当没动面起看定天分还进" +
        "好小部其些主样理心她本前开但因只从想实日军者意无力它与长把机十民第公此已工使情明性" +
        "知全三又关点正业外将两高间由问很最重并物手应战向头文体政美相见被利什二等产或新己制" +
        "身果加西斯月话合回特代内信表化老给世位次度门任常先海通教儿原东声提立及比员解水名真" +
        "论处走义各入几口认条平系气题活尔更别打女变四神总何电数安少报才结反受目太量再感建务" +
        "做接必场件计管期市直德资命山金指克许统区保至队形社便空决治展马科司五基眼书非则听白" +
        "却界达光放"
    ).unicodeScalars)

    /// Returns true when extracted Chinese text has enough Hanzi to judge (`>= 30`) yet almost none
    /// belong to common Chinese characters (`< 15%`), indicating a missing ToUnicode CMap.
    public static func looksGarbledCJK(_ text: String) -> Bool {
        var hanziTotal = 0
        var commonCount = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v >= 0x4E00 && v <= 0x9FFF {
                hanziTotal += 1
                if commonHanzi.contains(scalar) {
                    commonCount += 1
                }
            }
        }
        guard hanziTotal >= minHanziToJudge else { return false }
        return Double(commonCount) / Double(hanziTotal) < garbledCommonHanziThreshold
    }

    public static func extract(
        from url: URL,
        maxOCRPages: Int = maxOCRPages,
        maxCharacters: Int = maxExtractedCharacters,
        ocrBatch: OCRBatchRecognizer? = nil
    ) async -> Result {
        guard let document = PDFDocument(url: url) else {
            return Result(text: "", pageCount: 0, method: .unreadable("无法打开 PDF 文件"))
        }
        if document.isLocked {
            return Result(text: "", pageCount: document.pageCount, method: .unreadable("PDF 已加密，无法读取内容"))
        }
        let pageCount = document.pageCount
        guard pageCount > 0 else {
            return Result(text: "", pageCount: 0, method: .unreadable("PDF 无可读取页面"))
        }

        var pageTexts: [(index: Int, text: String)] = []
        var nonWhitespaceCount = 0
        for i in 0..<pageCount {
            let raw = (document.page(at: i)?.string ?? "")
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty {
                pageTexts.append((i + 1, raw))
                nonWhitespaceCount += raw.unicodeScalars.filter { !$0.properties.isWhitespace }.count
            }
        }

        let joinedText = formatPageTexts(pageTexts, totalPages: pageCount)
        let avgCharsPerPage = Double(nonWhitespaceCount) / Double(max(pageCount, 1))
        let isGarbled = looksGarbledCJK(joinedText)
        let isThin = nonWhitespaceCount == 0 || avgCharsPerPage < charsPerPageMinimum

        if !isGarbled && !isThin {
            let (bounded, truncated) = bound(joinedText, maxCharacters: maxCharacters)
            return Result(text: bounded, pageCount: pageCount, method: .text, truncated: truncated)
        }

        // Fallback: rasterize the first N pages and run on-device Vision OCR.
        let pagesToRender = min(max(1, maxOCRPages), pageCount)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("asky-pdf-ocr-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let renderedPaths = rasterizePages(document: document, count: pagesToRender, into: tempDir)
        let reason: FallbackReason = isGarbled ? .garbledTextLayer : .scannedOrThin

        var ocrPageTexts: [(index: Int, text: String)] = []
        var ocrNonWhitespaceCount = 0
        if !renderedPaths.isEmpty {
            let recognizer = ocrBatch ?? defaultOCRBatchRecognizer()
            let recognized = await recognizer(renderedPaths.map(\.path))
            for item in renderedPaths {
                let text = (recognized[item.path] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    ocrPageTexts.append((item.pageNumber, text))
                    ocrNonWhitespaceCount += text.unicodeScalars.filter { !$0.properties.isWhitespace }.count
                }
            }
        }

        let ocrJoined = formatPageTexts(ocrPageTexts, totalPages: pageCount)
        if !ocrJoined.isEmpty && (isGarbled || ocrNonWhitespaceCount >= nonWhitespaceCount) {
            let (bounded, truncated) = bound(ocrJoined, maxCharacters: maxCharacters)
            return Result(
                text: bounded,
                pageCount: pageCount,
                method: .ocr(scannedPages: renderedPaths.count, reason: reason),
                truncated: truncated || pagesToRender < pageCount
            )
        }

        // Non-garbled short text PDF (e.g. a brief 1-page receipt) where text layer beat OCR.
        if !isGarbled && !joinedText.isEmpty {
            let (bounded, truncated) = bound(joinedText, maxCharacters: maxCharacters)
            return Result(text: bounded, pageCount: pageCount, method: .text, truncated: truncated)
        }

        let notice = isGarbled
            ? "PDF 文字层疑似乱码（缺少字体编码映射），且本地 OCR 未能识别出有效文字"
            : "PDF 为扫描件或纯图像，本地 OCR 未能识别出有效文字"
        return Result(text: "", pageCount: pageCount, method: .unreadable(notice))
    }

    private static func formatPageTexts(_ pages: [(index: Int, text: String)], totalPages: Int) -> String {
        guard !pages.isEmpty else { return "" }
        if totalPages == 1 && pages.count == 1 {
            return pages[0].text
        }
        return pages.map { "--- Page \($0.index) ---\n\($0.text)" }.joined(separator: "\n\n")
    }

    private static func bound(_ text: String, maxCharacters: Int) -> (String, Bool) {
        guard text.count > maxCharacters else { return (text, false) }
        return (String(text.prefix(maxCharacters)), true)
    }

    private static func rasterizePages(
        document: PDFDocument,
        count: Int,
        into directory: URL
    ) -> [(pageNumber: Int, path: String)] {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return []
        }

        var results: [(pageNumber: Int, path: String)] = []
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        for i in 0..<count {
            guard let page = document.page(at: i) else { continue }
            let mediaBox = page.bounds(for: .mediaBox)
            guard mediaBox.width > 0, mediaBox.height > 0 else { continue }

            let rotation = ((page.rotation % 360) + 360) % 360
            let orientedSize = (rotation == 90 || rotation == 270)
                ? CGSize(width: mediaBox.height, height: mediaBox.width)
                : mediaBox.size

            let rawScale = rasterDPI / 72.0
            let maxEdge = max(orientedSize.width, orientedSize.height)
            let scale = min(rawScale, maxRasterPixelEdge / max(maxEdge, 1.0))
            let width = max(1, Int(ceil(orientedSize.width * scale)))
            let height = max(1, Int(ceil(orientedSize.height * scale)))

            guard let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { continue }

            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.scaleBy(x: scale, y: scale)
            let transform = page.transform(for: .mediaBox)
            ctx.concatenate(transform)
            page.draw(with: .mediaBox, to: ctx)

            guard let cgImage = ctx.makeImage() else { continue }
            let outURL = directory.appendingPathComponent(String(format: "page-%03d.png", i + 1))
            guard let dest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                continue
            }
            CGImageDestinationAddImage(dest, cgImage, nil)
            if CGImageDestinationFinalize(dest) {
                results.append((i + 1, outURL.path))
            }
        }
        return results
    }

    private static func defaultOCRBatchRecognizer() -> OCRBatchRecognizer {
        { paths in
            if let helper = OCRHelperClient.bundledExecutableURL,
               let recognized = await OCRHelperClient.recognize(paths: paths, executable: helper) {
                return recognized
            }
            var out: [String: String] = [:]
            for path in paths {
                if Task.isCancelled { break }
                if let text = ImageTextRecognizer.recognizeText(at: URL(filePath: path)) {
                    out[path] = text
                }
            }
            return out
        }
    }
}

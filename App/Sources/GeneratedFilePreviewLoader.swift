import AppKit
import AVFoundation
import Foundation
import PDFKit
import Resources
import SwiftUI
import ToolService
import UniformTypeIdentifiers
import WebKit

/// Rendered or structured miniature preview content displayed inside `ChatGeneratedFileCard`.
enum GeneratedFilePreviewContent {
    struct CodeSegment: Hashable {
        let text: String
        let role: SolidWindowPalette.CodePreviewTokenRole
        let isBold: Bool
    }

    struct CodeLine: Identifiable, Hashable {
        let id: Int
        let number: Int
        let segments: [CodeSegment]
    }

    struct CodePreview: Hashable {
        let lines: [CodeLine]
        let totalLineCount: Int
        let isSourceCode: Bool
    }

    struct TablePreview: Hashable {
        let headers: [String]
        let rows: [[String]]
        let totalColumnCount: Int
        let totalRowCount: Int
    }

    case markdown(excerpt: String, directory: URL)
    case htmlSnapshot(NSImage)
    case pdfPage(NSImage)
    case richText(String)
    case code(CodePreview)
    case table(TablePreview)
    case image(NSImage)
    case video(NSImage)
    case none

    var hasVisualStage: Bool {
        switch self {
        case .none: false
        default: true
        }
    }
}

/// Main-actor LRU cache and async loader for inline generated-file card previews.
@MainActor
final class GeneratedFilePreviewCache {
    static let shared = GeneratedFilePreviewCache()

    private struct CacheKey: Hashable {
        let path: String
        let fileSize: Int64
        let modifiedTime: TimeInterval
    }

    private static let limit = 48
    private var entries: [CacheKey: GeneratedFilePreviewContent] = [:]
    private var order: [CacheKey] = []
    private var inFlight: [CacheKey: Task<GeneratedFilePreviewContent, Never>] = [:]
    private let htmlSnapshotter = HTMLFileSnapshotter()

    private init() {}

    func purge() {
        entries.removeAll()
        order.removeAll()
    }

    func loadPreview(for url: URL, fileExtension: String) async -> GeneratedFilePreviewContent {
        guard let key = await Self.cacheKey(for: url), !Task.isCancelled else { return .none }
        if let hit = entries[key] {
            touch(key)
            return hit
        }
        if let existing = inFlight[key] {
            return await existing.value
        }

        let ext = fileExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let task = Task<GeneratedFilePreviewContent, Never> { @MainActor in
            let content = await self.buildPreview(for: url, ext: ext)
            self.inFlight.removeValue(forKey: key)
            if content.hasVisualStage {
                self.store(content, for: key)
            }
            return content
        }
        inFlight[key] = task
        return await task.value
    }

    private func touch(_ key: CacheKey) {
        if order.last != key, let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
            order.append(key)
        }
    }

    private func store(_ content: GeneratedFilePreviewContent, for key: CacheKey) {
        if entries[key] != nil {
            touch(key)
        } else {
            order.append(key)
        }
        entries[key] = content
        while order.count > Self.limit {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
    }

    @concurrent private static func cacheKey(for url: URL) async -> CacheKey? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
              values.isRegularFile == true else {
            return nil
        }
        let size = Int64(values.fileSize ?? 0)
        let modified = values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
        return CacheKey(path: url.path, fileSize: size, modifiedTime: modified)
    }

    private func buildPreview(for url: URL, ext: String) async -> GeneratedFilePreviewContent {
        let utType = UTType(filenameExtension: ext)

        // 1. HTML: render live webpage snapshot via offscreen WKWebView; fall back to syntax-highlighted source.
        if ext == "html" || ext == "htm" {
            if let snapshot = await htmlSnapshotter.snapshot(fileURL: url) {
                return .htmlSnapshot(snapshot)
            }
            return await Task.detached(priority: .utility) {
                Self.loadCodePreview(url: url, forceSourceCode: true)
            }.value
        }

        // 2. Markdown: extract clean opening excerpt for miniature rendered document preview.
        if ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn"].contains(ext) {
            let excerpt = await Task.detached(priority: .utility) {
                Self.loadMarkdownExcerpt(url: url)
            }.value
            guard let excerpt, !excerpt.isEmpty else { return .none }
            return .markdown(excerpt: excerpt, directory: url.deletingLastPathComponent())
        }

        // 3. PDF: rasterize first page header onto crisp white paper.
        if ext == "pdf" || utType?.conforms(to: .pdf) == true {
            let image = await Task.detached(priority: .utility) {
                Self.renderPDFPreview(url: url)
            }.value
            return image.map { .pdfPage($0) } ?? .none
        }

        // 4. DOCX / RTF: extract clean opening text off the main thread so preview adapts natively to Light and Dark surfaces.
        if ext == "docx" || ext == "rtf" {
            let excerpt = await Task.detached(priority: .utility) {
                Self.loadRichDocumentExcerpt(url: url)
            }.value
            if let excerpt {
                return .richText(excerpt)
            }
            return .none
        }

        // 5. Images & sanitized SVG visual preview.
        if ext == "svg" {
            let sanitizedURL = await Task.detached(priority: .utility) {
                SVGSanitizer.prepareSanitizedFile(from: url)
            }.value
            if let sanitizedURL {
                if let vectorImage = await Task.detached(priority: .utility, operation: {
                    SVGSanitizer.rasterizeVectorImage(at: sanitizedURL, maxPixelSize: 960)
                }).value {
                    return .image(vectorImage)
                }
                if let snapshot = await htmlSnapshotter.snapshot(fileURL: sanitizedURL) {
                    return .htmlSnapshot(snapshot)
                }
            }
            return await Task.detached(priority: .utility) {
                Self.loadCodePreview(url: url, forceSourceCode: true)
            }.value
        }

        if utType?.conforms(to: .image) == true {
            let image = await Task.detached(priority: .utility) { () -> NSImage? in
                guard let cg = ThumbnailService.decode(url: url, maxPixelSize: 960) else { return nil }
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }.value
            return image.map { .image($0) } ?? .none
        }

        // 6. Video: extract opening frame thumbnail.
        if utType?.conforms(to: .movie) == true {
            let image = await Self.renderVideoThumbnail(url: url)
            return image.map { .video($0) } ?? .none
        }

        // 7. CSV / TSV: parse miniature spreadsheet table preview.
        if ext == "csv" || ext == "tsv" {
            let table = await Task.detached(priority: .utility) {
                Self.loadTablePreview(url: url, delimiter: ext == "tsv" ? "\t" : ",")
            }.value
            if let table { return .table(table) }
        }

        // 8. Code, config, SVG source, and plain text files.
        return await Task.detached(priority: .utility) {
            Self.loadCodePreview(url: url, forceSourceCode: false)
        }.value
    }

    // MARK: - Markdown Excerpt

    private nonisolated static func readTextPrefix(url: URL, maxBytes: Int = 64 * 1024) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes), !data.isEmpty else { return nil }
        let encoding: String.Encoding = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
            ? .utf16 : .utf8
        // Trim any partial trailing UTF-8 sequence when the file exceeded `maxBytes`.
        var slice = data
        if encoding == .utf8, slice.count == maxBytes {
            while !slice.isEmpty, String(data: slice, encoding: .utf8) == nil {
                slice.removeLast()
            }
        }
        guard var text = String(data: slice, encoding: encoding), !text.utf8.contains(0) else { return nil }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }

    private nonisolated static func loadMarkdownExcerpt(url: URL) -> String? {
        guard let raw = readTextPrefix(url: url, maxBytes: 16 * 1024) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let limit = 2400
        if trimmed.count <= limit { return trimmed }
        let prefix = String(trimmed.prefix(limit))
        if let lastNewline = prefix.lastIndex(of: "\n") {
            let clean = String(prefix[..<lastNewline]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { return clean }
        }
        return prefix
    }

    // MARK: - Code & Plain Text Preview

    private nonisolated static func loadCodePreview(url: URL, forceSourceCode: Bool) -> GeneratedFilePreviewContent {
        guard let raw = readTextPrefix(url: url, maxBytes: 64 * 1024) else { return .none }
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .none }

        var allLines = normalized.components(separatedBy: "\n")
        while allLines.last?.isEmpty == true && allLines.count > 1 {
            allLines.removeLast()
        }
        let totalLineCount = allLines.count
        let maxPreviewLines = 11
        let maxCharsPerLine = 160
        let clippedLines = allLines.prefix(maxPreviewLines).map { line -> String in
            let expanded = line.replacingOccurrences(of: "\t", with: "    ")
            return expanded.count > maxCharsPerLine ? String(expanded.prefix(maxCharsPerLine)) + "…" : expanded
        }

        let snippet = clippedLines.joined(separator: "\n")
        let language = SyntaxLanguage(url: url, text: snippet)
        let highlights: [SyntaxHighlight] = language.map { SyntaxHighlighter.highlight(snippet, as: $0) } ?? []
        let nsSnippet = snippet as NSString
        var codeLines: [GeneratedFilePreviewContent.CodeLine] = []
        codeLines.reserveCapacity(clippedLines.count)

        var lineStartUTF16 = 0
        var highlightCursor = 0
        let sortedHighlights = highlights.sorted { $0.location < $1.location }

        for (index, lineText) in clippedLines.enumerated() {
            let lineLenUTF16 = (lineText as NSString).length
            let lineEndUTF16 = lineStartUTF16 + lineLenUTF16

            while highlightCursor < sortedHighlights.count &&
                    sortedHighlights[highlightCursor].location + sortedHighlights[highlightCursor].length <= lineStartUTF16 {
                highlightCursor += 1
            }

            var segments: [GeneratedFilePreviewContent.CodeSegment] = []
            var pos = lineStartUTF16
            var scan = highlightCursor

            while scan < sortedHighlights.count {
                let h = sortedHighlights[scan]
                if h.location >= lineEndUTF16 { break }
                let hStart = max(h.location, lineStartUTF16)
                let hEnd = min(h.location + h.length, lineEndUTF16)
                if hStart > pos {
                    let plainRange = NSRange(location: pos, length: hStart - pos)
                    segments.append(.init(text: nsSnippet.substring(with: plainRange), role: .plain, isBold: false))
                }
                if hEnd > hStart {
                    let tokenRange = NSRange(location: hStart, length: hEnd - hStart)
                    let role = Self.tokenRole(for: h.kind)
                    segments.append(.init(text: nsSnippet.substring(with: tokenRange), role: role, isBold: h.kind == .keyword))
                    pos = hEnd
                }
                if h.location + h.length <= lineEndUTF16 {
                    scan += 1
                } else {
                    break
                }
            }

            if pos < lineEndUTF16 {
                let tailRange = NSRange(location: pos, length: lineEndUTF16 - pos)
                segments.append(.init(text: nsSnippet.substring(with: tailRange), role: .plain, isBold: false))
            }
            if segments.isEmpty {
                segments.append(.init(text: " ", role: .plain, isBold: false))
            }

            codeLines.append(.init(id: index + 1, number: index + 1, segments: segments))
            lineStartUTF16 = lineEndUTF16 + 1 // +1 for "\n"
        }

        let isSourceCode = forceSourceCode || language != nil
        return .code(.init(lines: codeLines, totalLineCount: totalLineCount, isSourceCode: isSourceCode))
    }

    private nonisolated static func tokenRole(for kind: SyntaxHighlight.Kind) -> SolidWindowPalette.CodePreviewTokenRole {
        switch kind {
        case .comment: .comment
        case .string: .string
        case .number: .number
        case .keyword, .literal, .tag: .keyword
        case .type: .type
        case .function: .function
        case .attribute: .attribute
        case .property: .property
        case .inserted: .inserted
        case .deleted: .deleted
        case .meta: .meta
        }
    }

    // MARK: - CSV / TSV Miniature Table

    private nonisolated static func loadTablePreview(url: URL, delimiter: Character) -> GeneratedFilePreviewContent.TablePreview? {
        guard let raw = readTextPrefix(url: url, maxBytes: 48 * 1024) else { return nil }
        let rows = parseDelimitedRows(raw, delimiter: delimiter, maxRows: 32)
            .filter { row in row.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
        guard rows.count >= 2 else { return nil }
        let headerRow = rows[0]
        let totalCols = max(headerRow.count, rows.prefix(7).map(\.count).max() ?? 0)
        guard totalCols >= 2 else { return nil }
        let visibleCols = min(totalCols, 4)

        func pad(_ row: [String]) -> [String] {
            (0..<visibleCols).map { idx in
                idx < row.count ? row[idx].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            }
        }

        let headers = pad(headerRow)
        let dataRows = rows.dropFirst().prefix(5).map(pad)
        return .init(headers: headers, rows: dataRows, totalColumnCount: totalCols, totalRowCount: rows.count - 1)
    }

    private nonisolated static func parseDelimitedRows(_ text: String, delimiter: Character, maxRows: Int) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false
        let chars = Array(text)
        var i = 0

        while i < chars.count && rows.count < maxRows {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 2
                        continue
                    }
                    inQuotes = false
                } else {
                    currentField.append(c)
                }
            } else {
                if c == "\"" && currentField.isEmpty {
                    inQuotes = true
                } else if c == delimiter {
                    currentRow.append(currentField)
                    currentField = ""
                } else if c == "\r" || c == "\n" {
                    if c == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" {
                        i += 1
                    }
                    currentRow.append(currentField)
                    rows.append(currentRow)
                    currentRow = []
                    currentField = ""
                } else {
                    currentField.append(c)
                }
            }
            i += 1
        }
        if (!currentField.isEmpty || !currentRow.isEmpty) && rows.count < maxRows {
            currentRow.append(currentField)
            rows.append(currentRow)
        }
        return rows
    }

    // MARK: - PDF First Page Snapshot

    private nonisolated static func renderPDFPreview(url: URL) -> NSImage? {
        guard let document = PDFDocument(url: url), let page = document.page(at: 0) else { return nil }
        let mediaBox = page.bounds(for: .cropBox)
        guard mediaBox.width > 0, mediaBox.height > 0 else { return nil }

        let targetWidthPx: CGFloat = 656
        let targetHeightPx: CGFloat = 240
        let scale = targetWidthPx / mediaBox.width
        let scaledPageHeight = mediaBox.height * scale

        guard let context = CGContext(
            data: nil,
            width: Int(targetWidthPx),
            height: Int(targetHeightPx),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: targetWidthPx, height: targetHeightPx))
        context.interpolationQuality = .high

        // Align the top of the PDF page to the top of the preview viewport.
        context.saveGState()
        context.translateBy(x: 0, y: targetHeightPx - scaledPageHeight)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -mediaBox.minX, y: -mediaBox.minY)
        page.draw(with: .cropBox, to: context)
        context.restoreGState()

        guard let cgImage = context.makeImage() else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: targetWidthPx / 2, height: targetHeightPx / 2))
    }

    // MARK: - DOCX / RTF Excerpt

    private nonisolated static func loadRichDocumentExcerpt(url: URL) -> String? {
        guard let loaded = try? NSAttributedString(url: url, options: [:], documentAttributes: nil) else {
            return nil
        }
        let trimmed = loaded.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(1200))
    }

    // MARK: - Video First-Frame Thumbnail

    private static func renderVideoThumbnail(url: URL) async -> NSImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 420)
        let time = CMTime(seconds: 0.1, preferredTimescale: 600)
        return await withCheckedContinuation { continuation in
            generator.generateCGImageAsynchronously(for: time) { cgImage, _, _ in
                if let cgImage {
                    continuation.resume(returning: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

/// Both viewers wait for the same compiled rules before loading any untrusted content.
/// If WebKit cannot compile the rules the preview stays closed.
@MainActor
enum HTMLPreviewPolicy {
    static let rules = Task { @MainActor in
        // WebKit's content blocker regex subset rejects alternation (the | operator).
        let source = #"""
        [
          {"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}}
        ]
        """#
        return try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "AskyOfflinePreview-v1", encodedContentRuleList: source
        )
    }

    static func allows(_ target: URL?, file: URL?) -> Bool {
        guard let target, let file else { return false }
        if target.absoluteString == "about:blank" { return true }
        guard target.isFileURL, file.isFileURL else { return false }
        return target.resolvingSymlinksInPath().standardizedFileURL.path ==
            file.resolvingSymlinksInPath().standardizedFileURL.path
    }
}

/// Serialized offscreen `WKWebView` snapshotter for local `.html` files so prototypes render
/// into crisp cached images without embedding live WebViews in the chat scroll transcript.
@MainActor
private final class HTMLFileSnapshotter: NSObject, WKNavigationDelegate {
    private static let viewportSize = CGSize(width: 720, height: 410)
    private static let snapshotPixelWidth: NSNumber = 672

    private var queue: [(URL, CheckedContinuation<NSImage?, Never>)] = []
    private var activeURL: URL?
    private var activeWebView: WKWebView?
    private var activeContinuation: CheckedContinuation<NSImage?, Never>?
    private var activeTimeoutTask: Task<Void, Never>?
    private var isCapturing = false
    private var activeSettleTask: Task<Void, Never>?

    func snapshot(fileURL: URL) async -> NSImage? {
        await withCheckedContinuation { continuation in
            queue.append((fileURL, continuation))
            pumpIfIdle()
        }
    }

    private func pumpIfIdle() {
        guard activeContinuation == nil, !queue.isEmpty else { return }
        let (url, continuation) = queue.removeFirst()
        activeContinuation = continuation

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.suppressesIncrementalRendering = true

        let webView = WKWebView(frame: CGRect(origin: .zero, size: Self.viewportSize), configuration: config)
        webView.navigationDelegate = self
        webView.setValue(true, forKey: "drawsBackground")
        activeWebView = webView

        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        activeURL = resolved
        Task { [weak self, weak webView] in
            let rules = await HTMLPreviewPolicy.rules.value
            guard let self, let webView, self.activeWebView === webView else { return }
            guard let rules, resolved.isFileURL else { self.finish(with: nil); return }
            webView.configuration.userContentController.add(rules)
            webView.loadFileURL(resolved, allowingReadAccessTo: resolved)
        }

        activeTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            self?.captureAndFinish(from: webView)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let allowed = activeWebView === webView && HTMLPreviewPolicy.allows(navigationAction.request.url, file: activeURL)
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard activeWebView === webView, !isCapturing else { return }
        activeSettleTask?.cancel()
        activeSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            self?.captureAndFinish(from: webView)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard activeWebView === webView else { return }
        finish(with: nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard activeWebView === webView else { return }
        finish(with: nil)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard activeWebView === webView else { return }
        finish(with: nil)
    }

    private func captureAndFinish(from webView: WKWebView) {
        guard activeWebView === webView, !isCapturing else { return }
        isCapturing = true
        activeTimeoutTask?.cancel()
        activeTimeoutTask = Task { @MainActor [weak self, weak webView] in
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled, let self, let webView, self.activeWebView === webView else { return }
            self.finish(with: nil)
        }
        activeSettleTask?.cancel()
        activeSettleTask = nil

        let snapshotConfig = WKSnapshotConfiguration()
        snapshotConfig.rect = CGRect(origin: .zero, size: Self.viewportSize)
        snapshotConfig.snapshotWidth = Self.snapshotPixelWidth
        webView.takeSnapshot(with: snapshotConfig) { [weak self, weak webView] image, _ in
            guard let self, let webView, self.activeWebView === webView else { return }
            self.finish(with: image)
        }
    }

    private func finish(with image: NSImage?) {
        guard let continuation = activeContinuation else { return }
        activeContinuation = nil
        isCapturing = false
        activeTimeoutTask?.cancel()
        activeTimeoutTask = nil
        activeSettleTask?.cancel()
        activeSettleTask = nil

        let webView = activeWebView
        activeWebView = nil
        activeURL = nil
        webView?.navigationDelegate = nil
        webView?.stopLoading()

        continuation.resume(returning: image)
        pumpIfIdle()
    }
}

/// Pure Swift strict XML sanitizer for untrusted local `.svg` previews (E28 compliant).
///
/// Strips `<!DOCTYPE>` / `<!ENTITY>` declarations, `<script>`, `<foreignObject>`, active/embedded
/// elements, all `on*=` event handler attributes, and any external `http(s)/ws(s)/file/javascript`
/// references before writing a managed single-file static `.svg` for safe rendering.
enum SVGSanitizer {
    private static let maxInputBytes = 4 * 1024 * 1024
    private static let maxCachedFiles = 32
    private static let tempDirectory: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("AskySanitizedSVG", isDirectory: true)

    private static let forbiddenElements: Set<String> = [
        "script",
        "foreignobject",
        "iframe",
        "object",
        "embed",
        "applet",
        "audio",
        "video",
        "link",
        "meta",
        "base",
    ]

    private static let urlAttributes: Set<String> = [
        "href",
        "src",
        "action",
        "formaction",
        "data",
        "poster",
    ]

    /// Sanitizes raw SVG XML data and returns clean UTF-8 SVG bytes, or `nil` if malformed.
    static func sanitizeSVGData(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= maxInputBytes,
              var text = String(data: data, encoding: .utf8) else {
            return nil
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }

        // Strip DOCTYPE / ENTITY blocks before XML parsing to prevent entity expansion.
        if let doctypeRegex = try? NSRegularExpression(
            pattern: #"<!DOCTYPE[\s\S]*?(?:\[[\s\S]*?\]\s*)?>"#,
            options: [.caseInsensitive]
        ) {
            let range = NSRange(location: 0, length: (text as NSString).length)
            text = doctypeRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }
        if let entityRegex = try? NSRegularExpression(
            pattern: #"<!ENTITY[\s\S]*?>"#,
            options: [.caseInsensitive]
        ) {
            let range = NSRange(location: 0, length: (text as NSString).length)
            text = entityRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }

        guard let cleanInput = text.data(using: .utf8),
              let doc = try? XMLDocument(data: cleanInput, options: [.nodeLoadExternalEntitiesNever]),
              let root = doc.rootElement(),
              root.localName?.lowercased() == "svg" else {
            return nil
        }

        sanitizeElement(root)
        return doc.xmlData(options: [.nodeCompactEmptyElement])
    }

    /// Sanitizes `sourceURL` and writes it to a managed private single `.svg` file (`0o600`).
    static func prepareSanitizedFile(from sourceURL: URL) -> URL? {
        let resolved = sourceURL.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.isFileURL,
              let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
              values.isRegularFile == true,
              let size = values.fileSize, size > 0, size <= maxInputBytes,
              let rawData = try? Data(contentsOf: resolved, options: .mappedIfSafe),
              let sanitized = sanitizeSVGData(rawData) else {
            return nil
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: tempDirectory, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        } catch {
            return nil
        }

        let mtime = Int64((values.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)
        let digest = stableHash("\(resolved.path)#\(size)#\(mtime)")
        let outputURL = tempDirectory.appendingPathComponent("svg_\(digest).svg")

        if !fm.fileExists(atPath: outputURL.path) {
            guard fm.createFile(atPath: outputURL.path, contents: sanitized, attributes: [.posixPermissions: 0o600]) else {
                return nil
            }
            pruneOldFiles(in: tempDirectory, keeping: outputURL.lastPathComponent)
        }
        return outputURL
    }

    /// Attempts native CoreSVG vector decoding via `NSImage` into a Retina raster bitmap.
    static func rasterizeVectorImage(at sanitizedSVGURL: URL, maxPixelSize: CGFloat) -> NSImage? {
        guard let nsImage = NSImage(contentsOf: sanitizedSVGURL) else { return nil }
        let sourceSize = nsImage.size
        guard sourceSize.width.isFinite, sourceSize.height.isFinite,
              sourceSize.width >= 4, sourceSize.height >= 4 else {
            return nil
        }
        let maxEdge = max(sourceSize.width, sourceSize.height)
        let scale = min(2.0, maxPixelSize / max(1, maxEdge))
        let targetW = max(1, Int((sourceSize.width * scale).rounded()))
        let targetH = max(1, Int((sourceSize.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetW,
            pixelsHigh: targetH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        rep.size = NSSize(width: CGFloat(targetW) / 2, height: CGFloat(targetH) / 2)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = graphics
        graphics.imageInterpolation = .high
        nsImage.draw(
            in: NSRect(origin: .zero, size: rep.size),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )
        let result = NSImage(size: rep.size)
        result.addRepresentation(rep)
        return result
    }

    private static func sanitizeElement(_ element: XMLElement) {
        // 1. Sanitize attributes
        if let attributes = element.attributes {
            for attr in attributes {
                guard let name = attr.name else { continue }
                let lowerName = name.lowercased()
                let localName = (attr.localName ?? name).lowercased()

                // Strip all on* event handlers (onload, onclick, onerror, onbegin, ...).
                if localName.hasPrefix("on") || lowerName.hasPrefix("on") {
                    element.removeAttribute(forName: name)
                    continue
                }

                let val = attr.stringValue ?? ""
                if urlAttributes.contains(localName) || lowerName.hasSuffix(":href") {
                    if !isSafeURLAttributeValue(val) {
                        element.removeAttribute(forName: name)
                    }
                    continue
                }

                if localName == "style" {
                    let cleanedStyle = sanitizeStyleString(val)
                    if cleanedStyle.isEmpty {
                        element.removeAttribute(forName: name)
                    } else {
                        attr.stringValue = cleanedStyle
                    }
                    continue
                }

                if containsUnsafeExternalReference(val) {
                    let cleaned = stripUnsafeURLFunctions(in: val)
                    if cleaned.isEmpty || containsUnsafeExternalReference(cleaned) {
                        element.removeAttribute(forName: name)
                    } else {
                        attr.stringValue = cleaned
                    }
                }
            }
        }

        // 2. Sanitize inline <style> text
        if element.localName?.lowercased() == "style" {
            let cleaned = sanitizeStyleString(element.stringValue ?? "")
            element.stringValue = cleaned
        }

        // 3. Recurse on child nodes and strip forbidden elements / processing instructions
        guard let children = element.children else { return }
        for child in children.reversed() {
            if child.kind == .processingInstruction {
                child.detach()
                continue
            }
            guard let childElem = child as? XMLElement else { continue }
            let tag = (childElem.localName ?? childElem.name ?? "").lowercased()
            if forbiddenElements.contains(tag) {
                childElem.detach()
            } else {
                sanitizeElement(childElem)
            }
        }
    }

    private static func isSafeURLAttributeValue(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if trimmed.hasPrefix("#") { return true }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("data:image/png;")
            || lower.hasPrefix("data:image/jpeg;")
            || lower.hasPrefix("data:image/jpg;")
            || lower.hasPrefix("data:image/webp;")
            || lower.hasPrefix("data:image/gif;") {
            return true
        }
        return false
    }

    private static func containsUnsafeExternalReference(_ value: String) -> Bool {
        let lower = value.lowercased()
        let forbiddenTokens = [
            "http://", "https://", "ws://", "wss://",
            "javascript:", "vbscript:", "file://", "ftp://",
            "data:text/html", "data:image/svg", "@import", "expression(",
        ]
        if forbiddenTokens.contains(where: { lower.contains($0) }) { return true }
        return lower.contains("url(") && !lower.contains("url(#") && !lower.contains("url('#") && !lower.contains("url(\"#")
    }

    private static func sanitizeStyleString(_ raw: String) -> String {
        var result = raw
        if let importRegex = try? NSRegularExpression(pattern: #"@import[^;]*;?"#, options: [.caseInsensitive]) {
            let range = NSRange(location: 0, length: (result as NSString).length)
            result = importRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        if let exprRegex = try? NSRegularExpression(pattern: #"expression\s*\([^)]*\)"#, options: [.caseInsensitive]) {
            let range = NSRange(location: 0, length: (result as NSString).length)
            result = exprRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        result = stripUnsafeURLFunctions(in: result)
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripUnsafeURLFunctions(in raw: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"url\s*\(\s*([^)]*)\)"#, options: [.caseInsensitive]) else {
            return raw
        }
        let ns = raw as NSString
        let matches = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return raw }
        var mutable = raw
        for match in matches.reversed() {
            let inner = ns.substring(with: match.range(at: 1))
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
            if !inner.hasPrefix("#") {
                if let swiftRange = Range(match.range, in: mutable) {
                    mutable.replaceSubrange(swiftRange, with: "none")
                }
            }
        }
        return mutable
    }

    private static func stableHash(_ input: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "%016llx", hash)
    }

    private static func pruneOldFiles(in directory: URL, keeping currentName: String) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ), urls.count > maxCachedFiles else { return }
        let sorted = urls.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }
        let overflow = urls.count - maxCachedFiles
        for url in sorted.prefix(overflow) where url.lastPathComponent != currentName {
            try? fm.removeItem(at: url)
        }
    }
}

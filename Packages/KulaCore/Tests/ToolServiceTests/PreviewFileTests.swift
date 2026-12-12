import AppKit
import LocalStore
import Testing
import UniformTypeIdentifiers
import ToolService

struct PreviewFileTests {
    @Test(arguments: ["png", "jpeg", "tiff"])
    func exportsCachedImagesWithTheirOriginalFormat(_ format: String) async throws {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let data = try #require(bitmap.representation(using: format == "png" ? .png : format == "jpeg" ? .jpeg : .tiff,
                                                      properties: [:]))
        let original = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).img")
        defer { try? FileManager.default.removeItem(at: original) }
        try data.write(to: original)
        let item = ClipboardItem(kind: .image, filePath: original.path, byteSize: data.count, contentHash: format)
        let file = try #require(PreviewFile(clipboardItem: item))
        let exported = try await file.urlForExternalOpen()
        defer { try? FileManager.default.removeItem(at: exported) }
        let expected = exported.pathExtension
        #expect(UTType(filenameExtension: expected) == UTType(filenameExtension: format))
        #expect(try file.suggestedSaveName("2026_12_12") == "2026_12_12." + expected)
        #expect(try Data(contentsOf: exported) == data)
        try Data().write(to: exported)
        #expect(try Data(contentsOf: original) == data)
    }

    @Test func neverHandsAnUnrecognizedCacheFileToDiskImageMounter() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).img")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("invalid".utf8).write(to: url)
        await #expect(throws: CocoaError.self) { try await PreviewFile.image(url).urlForExternalOpen() }
        #expect(throws: CocoaError.self) { try PreviewFile.image(url).suggestedSaveName("image") }
        let regular = url.deletingPathExtension().appendingPathExtension("png")
        #expect(try await PreviewFile.image(regular).urlForExternalOpen() == regular)
    }

    @Test(arguments: ["notes.txt", "events.log", "table.TSV", "settings.yaml", "Cargo.toml",
                      "index.html", "main.tsx", "query.sql", "Makefile", "Dockerfile", ".gitignore"])
    func recognizesCommonTextFiles(_ name: String) {
        let file = PreviewFile(url: URL(filePath: "/tmp").appending(path: name))
        guard case .plainText? = file else {
            Issue.record("Expected plain text for \(name)")
            return
        }
    }

    @Test func checksTextBeforeDisplayingIt() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try #require(PreviewFile(url: url))
        for data in [Data([65, 0, 66]), Data([0xC0, 0xAF]), Data(repeating: 65, count: 2 * 1024 * 1024 + 1)] {
            try data.write(to: url)
            await #expect(throws: CocoaError.self) { try await file.load() }
        }
        try Data().write(to: url)
        guard case .plainText(let text, let highlights) = try await file.load() else {
            Issue.record("Expected an empty text preview")
            return
        }
        #expect(text.isEmpty && highlights.isEmpty)
    }

    @Test func highlightsSourceFilesOnly() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "main.swift"), notes = root.appending(path: "notes.txt")
        try Data("let name = \"Asky\"".utf8).write(to: source)
        try Data("let name = \"Asky\"".utf8).write(to: notes)
        guard case .plainText(_, let code)? = try await PreviewFile(url: source)?.load(),
              case .plainText(_, let prose)? = try await PreviewFile(url: notes)?.load() else {
            Issue.record("Expected text previews")
            return
        }
        #expect(code.first == SyntaxHighlight(.keyword, location: 0, length: 3))
        #expect(prose.isEmpty)
    }

    @Test(arguments: ["clip.mp4", "screen.mov", "demo.m4v"])
    func recognizesVideoFiles(_ name: String) {
        let file = PreviewFile(url: URL(filePath: "/tmp").appending(path: name))
        guard case .video? = file else {
            Issue.record("Expected video for \(name)")
            return
        }
    }

    @Test func loadsVideoAndClipboardTextPreviews() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let movie = root.appending(path: "clip.mp4")
        try Data([0x00, 0x00, 0x00, 0x18]).write(to: movie)
        let videoItem = ClipboardItem(kind: .file, text: movie.lastPathComponent, filePaths: [movie.path], byteSize: 4, contentHash: "video")
        let videoPreview = try #require(PreviewFile(clipboardItem: videoItem))
        #expect(videoPreview.isAvailable)
        guard case .video(let resolvedURL) = try await videoPreview.load() else {
            Issue.record("Expected video preview content")
            return
        }
        #expect(resolvedURL.standardizedFileURL == movie.resolvingSymlinksInPath().standardizedFileURL)

        let textItem = ClipboardItem(kind: .text, text: "# Prompt\nLine 2", byteSize: 15, contentHash: "text")
        let textPreview = try #require(PreviewFile(clipboardItem: textItem))
        #expect(textPreview.isAvailable)
        #expect(textPreview.url == nil)
        guard case .wrappedText(let text) = try await textPreview.load() else {
            Issue.record("Expected wrapped text preview content")
            return
        }
        #expect(text == "# Prompt\nLine 2")

        let emptyText = ClipboardItem(kind: .text, text: "", byteSize: 0, contentHash: "empty")
        #expect(PreviewFile(clipboardItem: emptyText) == nil)
    }
}

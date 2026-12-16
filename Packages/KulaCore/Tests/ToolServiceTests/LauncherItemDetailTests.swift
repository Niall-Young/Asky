import AppKit
import Foundation
import Testing
@testable import ToolService

struct LauncherItemDetailTests {
    @Test func loadsTextImageAndFolderDetailWithCache() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AskyDetail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            ToolService.purgeLauncherFileDetailCache()
            try? FileManager.default.removeItem(at: root)
        }

        let codeURL = root.appendingPathComponent("example.swift")
        try "let answer = 42\nprint(answer)\n".write(to: codeURL, atomically: true, encoding: .utf8)

        let codeDetail = await ToolService.loadLauncherFileDetail(at: codeURL.path)
        #expect(codeDetail?.name == "example.swift")
        #expect(codeDetail?.isDirectory == false)
        #expect((codeDetail?.byteSize ?? 0) > 0)
        #expect(codeDetail?.textExcerpt?.contains("let answer = 42") == true)
        #expect(codeDetail?.isMonospacedExcerpt == true)
        #expect(codeDetail?.largeIcon != nil)
        #expect(ToolService.cachedLauncherFileDetail(at: codeURL.path)?.name == "example.swift")

        let folderURL = root.appendingPathComponent("Subfolder")
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let folderDetail = await ToolService.loadLauncherFileDetail(at: folderURL.path)
        #expect(folderDetail?.name == "Subfolder")
        #expect(folderDetail?.isDirectory == true)
        #expect(folderDetail?.isPackage == false)
        #expect(folderDetail?.byteSize != nil)
        #expect(folderDetail?.textExcerpt == nil)

        let pngURL = root.appendingPathComponent("dot.png")
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 24,
            pixelsHigh: 16,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let pngData = try #require(rep.representation(using: .png, properties: [:]))
        try pngData.write(to: pngURL)

        let imageDetail = await ToolService.loadLauncherFileDetail(at: pngURL.path)
        #expect(imageDetail?.pixelDimensions == "24 × 16 px")
        #expect(imageDetail?.imageThumbnail != nil)
        #expect(imageDetail?.textExcerpt == nil)

        ToolService.purgeLauncherFileDetailCache()
        #expect(ToolService.cachedLauncherFileDetail(at: codeURL.path) == nil)
    }
}

import AppKit
import ScreenshotCore
import SwiftUI
import ToolService

@MainActor
private func makeTable() -> ChatMarkdownTableData {
    let headers = (0..<14).map { "Column \($0)" }
    var rows = [[String]]()
    for row in 0..<100 {
        var cells = (0..<14).map { "\(row):\($0)" }
        cells[0] = "中文, \"\(row)\"\nsecond line"
        rows.append(cells)
    }
    return ChatMarkdownTableData(headers: headers, alignments: Array(repeating: .leading, count: 14), rows: rows)
}

extension StressRun {
    func tablePreview() async throws {
        let table = makeTable()
        try await sample("csv", count: full ? 60 : 10) { _ in
            let data = table.csvExportData
            let text = table.csvString
            let parsed = GeneratedFilePreviewCache.parseDelimitedRows(text, delimiter: ",", maxRows: 102)
            guard data == CSVTableFormatter.utf8BOM + Data(text.utf8),
                  parsed == [table.headers] + table.rows else { throw StressFailure("CSV round trip") }
        }
        try await sample("expand", count: full ? 20 : 5, settle: true) { _ in try self.expand(table) }
    }

    func previewCycle() throws { try expand(makeTable()) }

    private func expand(_ table: ChatMarkdownTableData) throws {
        try autoreleasepool {
            let state = PreviewChromeState()
            state.configureTable(csvText: table.csvString, csvFileData: table.csvExportData)
            let window = panel(PreviewWindowChrome(title: state.title, chromeState: state, perform: { _ in }, close: {}) {
                PreviewExpandedTableView(headers: table.headers, alignments: table.alignments, rows: table.rows)
            })
            defer { _ = teardown(window) }
            try draw(window)
            var closed = false
            guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: 0, windowNumber: 0, context: nil, characters: "y", charactersIgnoringModifiers: "y",
                    isARepeat: false, keyCode: 16),
                  state.handleShortcut(key, preview: state.shortcut(.launcherPreview), firstResponder: nil,
                                       perform: { _ in }, close: { closed = true }), closed,
                  state.customSavePayload?.data == table.csvExportData else { throw StressFailure("Table preview") }
        }
    }

    func screenshotAsk(_ app: AppModel) async throws {
        let size = full ? 5120 : 2560
        let bounds = CGRect(x: 0, y: 0, width: size, height: size * 9 / 16)
        let candidates = (1...500).map { n in
            ScreenshotWindowCandidate(windowID: UInt32(n), ownerPID: Int32(n), ownerName: "App",
                                      title: "Window \(n)", frame: bounds, layer: n == 2 ? 1 : 0)
        }
        try await sample("resolve", count: full ? 500 : 100) { i in
            let preferred: Int32? = i % 2 == 0 ? 500 : nil
            let pid = ScreenshotTargetWindowResolver.resolveTargetPID(ownPID: 1, frontmostPID: 2,
                                                                    preferredExternalPID: preferred, candidates: candidates)
            guard pid == (preferred ?? 3) else { throw StressFailure("Window priority") }
        }

        let model = AgentModel(app: app)
        let output = ScreenshotOutputStore(directory: root.appending(path: "staging"))
        try await sample("inject", count: full ? 20 : 6, settle: true) { i in
            let staged = try await output.stage(Self.image(bounds, i), label: "Fixture")
            let metadata = LinkedWindowMetadata(ownerPID: 500, bundleIdentifier: "app.test", appName: "Fixture",
                windowTitle: "Window 500", stagedFileName: staged.lastPathComponent, capturedAt: Date(),
                accessibilitySnapshot: nil)
            try autoreleasepool {
                model.handleLinkedWindowMetadata(metadata)
                model.attach(fileURL: staged)
                guard model.attachments.count == 1, let ref = model.attachments.first,
                      model.linkedAttachmentSources[ref.id]?.windowTitle == "Window 500",
                      model.attachmentThumbnails[ref.id] != nil else { throw StressFailure("Image injection") }
                model.removeAttachment(ref)
                guard model.attachments.isEmpty, model.attachmentThumbnails.isEmpty, model.linkedAttachmentSources.isEmpty,
                      !FileManager.default.fileExists(atPath: ref.path) else { throw StressFailure("Draft retained") }
            }
            await output.remove(staged)
            guard !FileManager.default.fileExists(atPath: staged.path) else { throw StressFailure("Staging leak") }
        }
    }

    private static func image(_ bounds: CGRect, _ seed: Int) throws -> CGImage {
        guard let ctx = CGContext(data: nil, width: Int(bounds.width), height: Int(bounds.height),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw StressFailure("No bitmap context")
        }
        for y in stride(from: 0, to: Int(bounds.height), by: 16) {
            ctx.setFillColor(red: CGFloat((y + seed) % 255) / 255, green: 0.3, blue: 0.7, alpha: 1)
            ctx.fill(CGRect(x: 0, y: CGFloat(y), width: bounds.width, height: 16))
        }
        guard let image = ctx.makeImage() else { throw StressFailure("No bitmap") }
        return image
    }
}

import AppKit
import Observation
import ScreenshotCore
import TextRecognition
import ToolService

@MainActor @Observable
final class ScreenshotOCRSession {
    enum State {
        case idle, loading, ready([OCRHelperProtocol.TextBlock]), failed
    }

    private(set) var state: State = .idle
    private(set) var selectedBlockIndices: Set<Int> = []
    private(set) var marqueeNormalizedRect: CGRect?
    var textViewSelectedText = ""
    @ObservationIgnored weak var textView: OCRExtractedTextView?
    @ObservationIgnored private var source: ScreenshotArtwork?
    @ObservationIgnored private var task: Task<Void, Never>?
    private var selection = ScreenshotOCRSelection([])

    var blocks: [OCRHelperProtocol.TextBlock] { selection.blocks }
    var fullText: String { selection.text() }
    var boxedText: String { selection.text(indices: selectedBlockIndices) }
    var displayedText: String { selectedBlockIndices.isEmpty ? fullText : boxedText }
    var preferredSelectedCopyText: String? {
        if !textViewSelectedText.isEmpty { return textViewSelectedText }
        guard !selectedBlockIndices.isEmpty else { return nil }
        let text = boxedText
        return text.isEmpty ? nil : text
    }

    func recognize(_ artwork: ScreenshotArtwork) {
        // Compare the rendered revision, ignoring selection, undo history and backdrop changes.
        if let source, source.image === artwork.image, source.viewport == artwork.viewport,
           source.document.annotations == artwork.document.annotations {
            switch state {
            case .loading, .ready: return
            case .idle, .failed: break
            }
        }
        source = artwork
        reRecognize()
    }

    func reRecognize() {
        guard let source else { return }
        cancel()
        self.source = source
        clearSelection()
        selection = ScreenshotOCRSelection([])
        state = .loading
        task = Task { [weak self] in
            let result = await Self.extract(source)
            guard !Task.isCancelled else { return }
            self?.finish(result)
        }
    }

    func dismiss() {
        cancel()
        clearSelection()
    }

    func cancel() {
        task?.cancel()
        task = nil
        if case .loading = state {
            state = .idle
            source = nil
        }
    }

    func finish(_ blocks: [OCRHelperProtocol.TextBlock]?) {
        task = nil
        selection = ScreenshotOCRSelection(blocks ?? [])
        state = blocks.map(State.ready) ?? .failed
    }

    private nonisolated static func extract(_ source: ScreenshotArtwork) async -> [OCRHelperProtocol.TextBlock]? {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try Task.checkCancellation()
            let renderer = ScreenshotAnnotationRenderer(image: source.image, viewport: source.viewport)
            guard let image = renderer.render(source.document) else { return nil }
            try Task.checkCancellation()
            try ScreenshotImageEncoder.encode(image, format: .png).write(to: url, options: .atomic)
            try Task.checkCancellation()
            return await OCRHelperClient.recognizeBlocks(at: url)
        } catch {
            return nil
        }
    }

    func selectBlock(at point: CGPoint) {
        clearSelection()
        if let index = blocks.firstIndex(where: { $0.topLeftRect.contains(point) }) {
            selectedBlockIndices = [index]
        }
    }

    func updateMarquee(_ rect: CGRect) {
        if marqueeNormalizedRect == nil { clearSelection() }
        marqueeNormalizedRect = rect.standardized
        let hits = Set(selection.indices(intersecting: rect))
        if selectedBlockIndices != hits { selectedBlockIndices = hits }
    }

    func endMarquee() {
        marqueeNormalizedRect = nil
    }

    func clearSelection() {
        marqueeNormalizedRect = nil
        selectedBlockIndices = []
        textView?.setSelectedRange(NSRange(location: 0, length: 0))
        textViewSelectedText = ""
    }

    func selectAllDisplayedText() {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
        textView.selectAll(nil)
    }

    func copySelection() {
        guard let text = preferredSelectedCopyText else { return }
        copy(text)
    }

    func copyAll() {
        copy(fullText)
    }

    private func copy(_ text: String) {
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

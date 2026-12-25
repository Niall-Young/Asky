import AppKit
import SwiftUI
import Theme

struct ScreenshotOCRInspector: View {
    let ocr: ScreenshotOCRSession
    private var boxed: Bool { !ocr.selectedBlockIndices.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(L10n.text("提取文字")).font(.system(size: 13, weight: .semibold))
                Spacer()
                if boxed {
                    action(L10n.text("清除框选"), perform: ocr.clearSelection)
                } else {
                    Button(action: ocr.reRecognize) {
                        Image(mingCute: "arrow.counterclockwise", size: 14)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                            .glassHoverFeedback(in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.pressScale)
                    .accessibilityLabel(L10n.text("重新识别"))
                    .screenshotTooltip(L10n.text("重新识别"))
                    .disabled(loading)
                    .opacity(loading ? 0.45 : 1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(14)
            Divider()
            HStack(spacing: 8) {
                action(boxed && ocr.textViewSelectedText.isEmpty ? L10n.text("复制框选") : L10n.text("复制选中"),
                       expands: true, perform: ocr.copySelection)
                    .disabled(ocr.preferredSelectedCopyText == nil)
                    .opacity(ocr.preferredSelectedCopyText == nil ? 0.45 : 1)
                action(L10n.text("复制全部"), expands: true, perform: ocr.copyAll)
                    .disabled(ocr.fullText.isEmpty)
                    .opacity(ocr.fullText.isEmpty ? 0.45 : 1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .foregroundStyle(ThemeColor.kText)
        .font(.system(size: 12))
    }

    private var loading: Bool {
        if case .loading = ocr.state { return true }
        return false
    }

    @ViewBuilder private var content: some View {
        switch ocr.state {
        case .idle, .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.text("正在识别文字…"))
            }
        case .failed:
            retry(L10n.text("文字识别失败"))
        case .ready(let blocks) where blocks.isEmpty:
            retry(L10n.text("未识别到文字"))
        case .ready:
            VStack(alignment: .leading, spacing: 10) {
                Text(boxed ? L10n.format("已框选 %d 处文字", ocr.selectedBlockIndices.count)
                           : L10n.text("拖动左侧图片框选，或在下方划选文字"))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .fixedSize(horizontal: false, vertical: true)
                OCRTextScrollView(ocr: ocr, text: ocr.displayedText)
                    .background(ThemeColor.kInteractionHover.opacity(0.55))
                    .clipShape(RoundedRectangle(cornerRadius: 9))
            }
        }
    }

    private func retry(_ message: String) -> some View {
        VStack(spacing: 12) {
            Text(message).foregroundStyle(ThemeColor.kTextSubtle)
            action(L10n.text("重新识别"), perform: ocr.reRecognize)
        }
    }

    private func action(_ title: String, expands: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title)
                .fontWeight(.medium)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 8)
                .frame(maxWidth: expands ? .infinity : nil)
                .frame(height: expands ? 32 : 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(ThemeColor.kInteractionHover))
                .contentShape(Rectangle())
                .glassHoverFeedback(in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.pressScale)
    }
}

private struct OCRTextScrollView: NSViewRepresentable {
    let ocr: ScreenshotOCRSession
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        let view = OCRExtractedTextView(frame: scroll.contentView.bounds)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 10, height: 10)
        view.textContainer?.lineFragmentPadding = 0
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.containerSize = NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.delegate = context.coordinator
        scroll.documentView = view
        scroll.installAskyScrollIndicator(axes: .vertical)
        ocr.textView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? OCRExtractedTextView else { return }
        let scheme = context.environment.colorScheme
        view.selectedTextAttributes = ChatTextSelection.attributes(for: scheme)
        let color = ThemeColor.kText.nsColor(for: scheme)
        guard view.string != text else {
            if view.textColor != color { view.textColor = color }
            return
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        view.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 14), .foregroundColor: color, .paragraphStyle: paragraph
        ]))
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.scrollToBeginningOfDocument(nil)
    }

    func makeCoordinator() -> Coordinator { Coordinator(ocr: ocr) }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        let ocr: ScreenshotOCRSession
        init(ocr: ScreenshotOCRSession) { self.ocr = ocr }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? OCRExtractedTextView, view === ocr.textView else { return }
            let string = view.string as NSString
            let selected = view.selectedRanges.compactMap { value -> String? in
                let range = value.rangeValue
                guard range.length > 0, NSMaxRange(range) <= string.length else { return nil }
                return string.substring(with: range)
            }.joined(separator: "\n")
            if ocr.textViewSelectedText != selected { ocr.textViewSelectedText = selected }
        }
    }
}

private extension ActionArrowCursor {
    static func applyIfCovered(by view: NSView, event: NSEvent) -> Bool {
        applyIfCovered(event, in: view.window)
    }
}

final class OCRExtractedTextView: NSTextView {
    override func cursorUpdate(with event: NSEvent) {
        if ActionArrowCursor.applyIfCovered(by: self, event: event) { return }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        if ActionArrowCursor.applyIfCovered(by: self, event: event) { return }
        super.mouseMoved(with: event)
    }
}

/// Resides inside the same content frame and clip as EditorCanvas, before any stage transform.
struct ScreenshotOCROverlayView: View {
    let ocr: ScreenshotOCRSession

    var body: some View {
        let blocks = ocr.blocks
        let selected = ocr.selectedBlockIndices
        let marquee = ocr.marqueeNormalizedRect
        let tint = BrandTheme.shared.color.tint
        Canvas { context, size in
            let scale = CGAffineTransform(scaleX: size.width, y: size.height)
            for (index, block) in blocks.enumerated() {
                let rect = Path(block.topLeftRect.applying(scale))
                let active = selected.contains(index)
                context.fill(rect, with: .color(tint.opacity(active ? 0.28 : 0.07)))
                context.stroke(rect, with: .color(tint.opacity(active ? 0.95 : 0.36)), lineWidth: 1)
            }
            if let marquee {
                let rect = Path(marquee.applying(scale))
                context.fill(rect, with: .color(tint.opacity(0.1)))
                context.stroke(rect, with: .color(tint), lineWidth: 1)
            }
        }
        .overlay { OCRMarqueeInput(ocr: ocr) }
    }
}

private struct OCRMarqueeInput: NSViewRepresentable {
    let ocr: ScreenshotOCRSession

    func makeNSView(context: Context) -> InputView {
        let view = InputView()
        view.ocr = ocr
        return view
    }

    func updateNSView(_ view: InputView, context: Context) {}

    final class InputView: NSView {
        weak var ocr: ScreenshotOCRSession?
        private var start: CGPoint?
        override var isFlipped: Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .crosshair)
        }

        private func normalized(_ event: NSEvent) -> CGPoint {
            let point = convert(event.locationInWindow, from: nil)
            return CGPoint(x: min(1, max(0, point.x / max(1, bounds.width))),
                           y: min(1, max(0, point.y / max(1, bounds.height))))
        }

        override func mouseDown(with event: NSEvent) {
            start = normalized(event)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let point = normalized(event)
            let dx = point.x - start.x, dy = point.y - start.y
            guard hypot(dx * bounds.width, dy * bounds.height) >= 2 || ocr?.marqueeNormalizedRect != nil else { return }
            // Give horizontal and vertical drags a one-point hit band.
            ocr?.updateMarquee(CGRect(x: min(point.x, start.x), y: min(point.y, start.y),
                                      width: max(abs(dx), 1 / max(1, bounds.width)),
                                      height: max(abs(dy), 1 / max(1, bounds.height)))
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1)))
        }

        override func mouseUp(with event: NSEvent) {
            guard let start else { return }
            mouseDragged(with: event)
            if ocr?.marqueeNormalizedRect == nil { ocr?.selectBlock(at: start) }
            ocr?.endMarquee()
            self.start = nil
        }
    }
}

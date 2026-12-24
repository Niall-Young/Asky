import AppKit
import CoreGraphics
import ScreenshotCore
import SwiftUI
import Theme

struct ScreenshotPreviewItem: Identifiable {
    let id = UUID()
    let cgImage: CGImage
    let artwork: ScreenshotArtwork?
    let thumbnail: NSImage
    let scaleFactor: CGFloat
    let format: ScreenshotExportFormat
    let fileURL: URL?
    let label: String?
    let pixelWidth: Int
    let pixelHeight: Int
    let isSavedToDestination: Bool
}

struct ScreenshotPreviewCallbacks {
    let onEdit: (ScreenshotPreviewItem, Bool) -> Void
    let onCopy: (ScreenshotPreviewItem) -> Void
    let onSave: (ScreenshotPreviewItem) -> Void
    let onPin: (ScreenshotPreviewItem) -> Void
    let onOCR: (ScreenshotPreviewItem) -> Void
    let onAskAI: (ScreenshotPreviewItem) -> Void
    let onDismiss: (UUID) -> Void
}

/// Manages Quick Access floating cards that let users drag screenshots
/// straight into WeChat, Feishu, Finder, browsers, or Asky AI chat.
@MainActor
final class ScreenshotPreviewTrayController {
    private static let maxVisibleCards = 4
    private static let cardSize = CGSize(width: 280, height: 168)

    private var entries: [CardEntry] = []
    private var currentPosition: ScreenshotPreviewPosition = .bottomLeft
    private var anchoredVisibleFrame: CGRect?
    private let callbacks: ScreenshotPreviewCallbacks

    private final class CardEntry {
        let item: ScreenshotPreviewItem
        let panel: ScreenshotPreviewPanel
        var dismissTimer: Timer?
        var isHovered = false
        var isDragging = false
        let autoDismissSeconds: Double

        init(item: ScreenshotPreviewItem, panel: ScreenshotPreviewPanel, autoDismissSeconds: Double) {
            self.item = item
            self.panel = panel
            self.autoDismissSeconds = autoDismissSeconds
        }
    }

    init(callbacks: ScreenshotPreviewCallbacks) {
        self.callbacks = callbacks
    }

    var windowIDs: Set<CGWindowID> {
        Set(entries.compactMap { entry in
            let number = entry.panel.windowNumber
            return number > 0 ? CGWindowID(number) : nil
        })
    }

    func updatePosition(_ position: ScreenshotPreviewPosition) {
        currentPosition = position
        if position.isEnabled {
            relayout(animated: true)
        } else {
            dismissAll()
        }
    }

    func show(item: ScreenshotPreviewItem, position: ScreenshotPreviewPosition, autoDismissSeconds: Double) {
        guard position.isEnabled else { return }
        currentPosition = position
        // Keep the stack on its original display when the pointer follows a drag elsewhere.
        if entries.isEmpty {
            let pointer = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main ?? NSScreen.screens.first
            guard let screen else { return }
            anchoredVisibleFrame = screen.visibleFrame
        }
        while entries.count >= Self.maxVisibleCards, let oldest = entries.first(where: { !$0.isDragging }) {
            dismiss(id: oldest.item.id)
        }

        let panel = ScreenshotPreviewPanel(contentRect: CGRect(origin: .zero, size: Self.cardSize))
        let entry = CardEntry(item: item, panel: panel, autoDismissSeconds: autoDismissSeconds)

        let cardView = ScreenshotPreviewCardView(
            item: item,
            onHoverChange: { [weak self, weak entry] hovered in
                guard let self, let entry else { return }
                entry.isHovered = hovered
                self.scheduleAutoDismiss(for: entry)
            },
            onDragBegin: { [weak self, weak entry] in
                guard let self, let entry else { return }
                entry.isDragging = true
                self.scheduleAutoDismiss(for: entry)
            },
            onDragEnd: { [weak self, weak entry] succeeded in
                guard let self, let entry else { return }
                entry.isDragging = false
                if succeeded {
                    // The destination may read the file after the drag session ends.
                    self.dismiss(id: item.id)
                } else {
                    self.scheduleAutoDismiss(for: entry)
                }
            },
            onEdit: { [weak self] beautify in
                self?.callbacks.onEdit(item, beautify)
                self?.dismiss(id: item.id)
            },
            onCopy: { [weak self] in self?.callbacks.onCopy(item) },
            onSave: { [weak self] in self?.callbacks.onSave(item) },
            onPin: { [weak self] in
                self?.callbacks.onPin(item)
                self?.dismiss(id: item.id)
            },
            onOCR: { [weak self] in self?.callbacks.onOCR(item) },
            onAskAI: { [weak self] in
                self?.callbacks.onAskAI(item)
                self?.dismiss(id: item.id)
            },
            onClose: { [weak self] in self?.dismiss(id: item.id) }
        )

        let hosting = NSHostingView(rootView: cardView)
        hosting.frame = CGRect(origin: .zero, size: Self.cardSize)
        panel.contentView = hosting
        entries.append(entry)
        relayout(animated: true)
        panel.orderFrontRegardless()
        scheduleAutoDismiss(for: entry)
    }

    func dismiss(id: UUID) {
        guard let idx = entries.firstIndex(where: { $0.item.id == id }) else { return }
        let entry = entries.remove(at: idx)
        if entries.isEmpty { anchoredVisibleFrame = nil }
        entry.dismissTimer?.invalidate()
        entry.panel.orderOut(nil)
        entry.panel.contentView = nil
        if !entry.item.isSavedToDestination, let url = entry.item.fileURL {
            try? FileManager.default.removeItem(at: url)
        }
        callbacks.onDismiss(id)
        relayout(animated: true)
    }

    func dismissAll() {
        let ids = entries.map(\.item.id)
        for id in ids { dismiss(id: id) }
    }

    private func scheduleAutoDismiss(for entry: CardEntry) {
        entry.dismissTimer?.invalidate()
        entry.dismissTimer = nil
        guard entry.autoDismissSeconds > 0, !entry.isHovered, !entry.isDragging else { return }
        let targetID = entry.item.id
        entry.dismissTimer = Timer.scheduledTimer(withTimeInterval: entry.autoDismissSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.dismiss(id: targetID)
            }
        }
    }

    private func relayout(animated: Bool) {
        guard let visible = anchoredVisibleFrame else { return }

        for (index, entry) in entries.enumerated() {
            guard let frame = ScreenshotCropGeometry.previewCardFrame(
                index: index, position: currentPosition, cardSize: Self.cardSize, within: visible
            ) else { continue }
            if animated && entry.panel.isVisible {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.18
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    entry.panel.animator().setFrame(frame, display: true)
                }
            } else {
                entry.panel.setFrame(frame, display: true)
            }
        }
    }
}

private final class ScreenshotPreviewPanel: NSPanel {
    init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Draggable Thumbnail + Hover Actions Card

private struct ScreenshotPreviewCardView: View {
    let item: ScreenshotPreviewItem
    let onHoverChange: (Bool) -> Void
    let onDragBegin: () -> Void
    let onDragEnd: (Bool) -> Void
    let onEdit: (Bool) -> Void
    let onCopy: () -> Void
    let onSave: () -> Void
    let onPin: () -> Void
    let onOCR: () -> Void
    let onAskAI: () -> Void
    let onClose: () -> Void

    @State private var hovered = false
    @State private var isDragging = false

    var body: some View {
        ZStack(alignment: .bottom) {
            DraggableScreenshotSurface(
                item: item,
                onDragBegin: {
                    isDragging = true
                    onDragBegin()
                },
                onDragEnd: { succeeded in
                    isDragging = false
                    onDragEnd(succeeded)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            // Top-left size badge & top-right close button
            VStack {
                HStack {
                    Text("\(item.pixelWidth) × \(item.pixelHeight)")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(ThemeColor.kText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .nativeGlassBackground(
                            in: Capsule(),
                            followsLiquidGlassSetting: true,
                            matchesActiveAppearance: true
                        )

                    Spacer()

                    PreviewCardCircleButton(symbol: "xmark", tooltip: L10n.text("关闭"), action: onClose)
                        .opacity(hovered ? 1 : 0.85)
                }
                .padding(8)
                Spacer()
            }

            // Bottom quick action strip
            HStack(spacing: 3) {
                PreviewCardActionButton(symbol: "line-squiggle", tooltip: L10n.text("编辑标注")) { onEdit(false) }
                PreviewCardActionButton(symbol: "magic-3", tooltip: L10n.text("美化")) { onEdit(true) }
                PreviewCardActionButton(symbol: "copy", tooltip: L10n.text("复制"), action: onCopy)
                PreviewCardActionButton(symbol: "arrow.down.to.line", tooltip: L10n.text("保存"), action: onSave)
                PreviewCardActionButton(symbol: "pin", tooltip: L10n.text("贴图"), action: onPin)
                PreviewCardActionButton(symbol: LauncherFunctionIcon.Kind.screenshotOCR.symbol, tooltip: L10n.text("提取文字"), action: onOCR)
                PreviewCardActionButton(symbol: "sparkles", tooltip: L10n.text("问 Asky"), action: onAskAI)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .nativeGlassBackground(
                in: Capsule(),
                interactive: true,
                followsLiquidGlassSetting: true,
                matchesActiveAppearance: true
            )
            .legacyFloatingShadow(radius: 10, y: 3)
            .padding(.bottom, 8)
            .opacity(hovered ? 1 : 0.94)
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(ThemeColor.kBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(ThemeColor.kBorder, lineWidth: 0.75)
        )
        .opacity(isDragging ? 0.55 : 1)
        .onHover { isOver in
            hovered = isOver
            onHoverChange(isOver)
        }
        .help(L10n.text("拖拽预览图可直接分享到其他应用或 AI 对话"))
    }
}

private struct PreviewCardActionButton: View {
    let symbol: String
    let tooltip: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(mingCute: symbol, size: 16.5)
                .foregroundStyle(ThemeColor.kText)
                .frame(width: 27, height: 28)
                .background(
                    Capsule()
                        .fill(hovered ? AnyShapeStyle(ThemeColor.kInteractionHover) : AnyShapeStyle(Color.clear))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.pressless)
        .actionArrowCursor()
        .onHover { hovered = $0 }
        .screenshotTooltip(tooltip)
    }
}

private struct PreviewCardCircleButton: View {
    let symbol: String
    let tooltip: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(mingCute: symbol, size: 12)
                .foregroundStyle(ThemeColor.kText)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(hovered ? AnyShapeStyle(ThemeColor.kInteractionHover) : AnyShapeStyle(Color.clear))
                )
                .nativeGlassBackground(
                    in: Circle(),
                    interactive: true,
                    followsLiquidGlassSetting: true,
                    matchesActiveAppearance: true
                )
                .contentShape(Circle())
        }
        .buttonStyle(.pressless)
        .actionArrowCursor()
        .onHover { hovered = $0 }
        .screenshotTooltip(tooltip)
    }
}

// MARK: - Native NSDraggingSource Surface for Cross-App File Dragging

private struct DraggableScreenshotSurface: NSViewRepresentable {
    let item: ScreenshotPreviewItem
    let onDragBegin: () -> Void
    let onDragEnd: (Bool) -> Void

    func makeNSView(context: Context) -> DraggableScreenshotNSView {
        DraggableScreenshotNSView(item: item)
    }

    func updateNSView(_ nsView: DraggableScreenshotNSView, context: Context) {
        nsView.update(item: item)
        nsView.onDragBegin = onDragBegin
        nsView.onDragEnd = onDragEnd
    }
}

class DraggableScreenshotNSView: NSView, NSDraggingSource {
    private var item: ScreenshotPreviewItem
    private let store: ScreenshotOutputStore
    private var preparation: Task<Void, Never>?
    private var stagedURL: URL?
    private var mouseDownLocation: CGPoint?
    var onDragBegin: () -> Void = {}
    var onDragEnd: (Bool) -> Void = { _ in }

    init(item: ScreenshotPreviewItem, store: ScreenshotOutputStore = .shared) {
        self.item = item
        self.store = store
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isOpaque: Bool { false }

    func update(item: ScreenshotPreviewItem) {
        guard item.id != self.item.id else { return }
        cancelPreparation()
        self.item = item
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let image = item.thumbnail
        let imgSize = image.size
        guard imgSize.width > 0, imgSize.height > 0 else { return }
        let scale = max(bounds.width / imgSize.width, bounds.height / imgSize.height)
        let drawSize = CGSize(width: imgSize.width * scale, height: imgSize.height * scale)
        let drawRect = CGRect(
            x: (bounds.width - drawSize.width) / 2,
            y: (bounds.height - drawSize.height) / 2,
            width: drawSize.width,
            height: drawSize.height
        )
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = convert(event.locationInWindow, from: nil)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownLocation = nil
        cancelPreparation()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { cancelPreparation() }
    }

    private func cancelPreparation() {
        guard let preparation else { return }
        preparation.cancel()
        self.preparation = nil
        onDragEnd(false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownLocation else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }
        mouseDownLocation = nil

        // Pause auto-dismiss before awaiting the encoder. A click or short
        // movement never stages a file, and saved screenshots use their own URL.
        onDragBegin()
        if let url = item.fileURL {
            startDragging(url, event: event)
            return
        }
        preparation = Task { [weak self, store, item] in
            do {
                let url = try await store.stage(item.cgImage, label: item.label, format: item.format,
                                                dpi: Double(item.scaleFactor) * 72)
                guard let self, !Task.isCancelled, self.window != nil else {
                    await store.remove(url)
                    return
                }
                self.preparation = nil
                self.stagedURL = url
                self.startDragging(url, event: event)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.preparation = nil
                self.onDragEnd(false)
                WindowRoomHUD.shared.show(L10n.text("保存截图失败"), kind: .error)
            }
        }
    }

    private func startDragging(_ url: URL, event: NSEvent) {
        let draggingItem = NSDraggingItem(pasteboardWriter: url as NSURL)
        draggingItem.setDraggingFrame(bounds, contents: item.thumbnail)
        startSession(with: draggingItem, event: event)
    }

    func startSession(with draggingItem: NSDraggingItem, event: NSEvent) {
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        finishDrag(succeeded: !operation.isEmpty)
    }

    func finishDrag(succeeded: Bool) {
        if let url = stagedURL {
            stagedURL = nil
            Task { [store] in await store.finishDrag(url, succeeded: succeeded) }
        }
        onDragEnd(succeeded)
    }
}

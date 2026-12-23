import AppKit
import CoreText
import MarkdownUI
import SwiftUI
import ToolService
import Theme

extension NSAttributedString.Key {
    static let chatSources = NSAttributedString.Key("AskySourceGroup")
}

/// Draws the source badge directly in the text view's graphics context so text and pill edges
/// stay aligned to physical pixels across 1x and Retina displays instead of resampling an NSImage.
private final class ChatSourceBadgeAttachmentCell: NSTextAttachmentCell {
    private let line: CTLine
    private let foreground: NSColor
    private let background: NSColor
    private let badgeSize: NSSize
    private let baseline: CGFloat

    init(line: CTLine, foreground: NSColor, background: NSColor, size: NSSize, baseline: CGFloat) {
        self.line = line
        self.foreground = foreground
        self.background = background
        self.badgeSize = size
        self.baseline = baseline
        super.init(textCell: "")
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func cellSize() -> NSSize { badgeSize }

    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -baseline) }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        drawBadge(in: cellFrame, selectionInk: nil)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex charIndex: Int,
                       layoutManager: NSLayoutManager) {
        // Cached attachments can appear in multiple views with different selections.
        let view = controlView as? ChatSelectableTextView
        let ink = view?.selectedRange().contains(charIndex) == true
            ? view?.selectedTextAttributes[.foregroundColor] as? NSColor : nil
        drawBadge(in: cellFrame, selectionInk: ink)
    }

    private func drawBadge(in cellFrame: NSRect, selectionInk: NSColor?) {
        guard let graphics = NSGraphicsContext.current else { return }
        let context = graphics.cgContext
        let deviceUnit = context.convertToDeviceSpace(CGSize(width: 1, height: 1))
        let scaleY = max(1, abs(deviceUnit.height))
        let deviceOrigin = context.convertToDeviceSpace(cellFrame.origin)
        let alignedOrigin = context.convertToUserSpace(CGPoint(x: round(deviceOrigin.x), y: round(deviceOrigin.y)))
        let alignedFrame = NSRect(origin: alignedOrigin, size: badgeSize)
        let alignedBaseline = round(baseline * scaleY) / scaleY

        context.saveGState()
        (selectionInk?.withAlphaComponent(background.alphaComponent) ?? background).setFill()
        NSBezierPath(roundedRect: alignedFrame, xRadius: 12, yRadius: 12).fill()
        (selectionInk ?? foreground).setFill()
        if graphics.isFlipped {
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = CGPoint(x: alignedFrame.minX + 10, y: alignedFrame.maxY - alignedBaseline)
        } else {
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: alignedFrame.minX + 10, y: alignedFrame.minY + alignedBaseline)
        }
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

/// Clicking a single-source badge opens its URL directly; clicking a multi-source badge toggles its source list card.
/// Non-citation links stay directly clickable in prose.
final class ChatSourceTextView: ChatSelectableTextView, NSTextViewDelegate {
    private(set) var preview: ChatSourcePopover?
    var openLinkHandler: (URL) -> Bool = { ToolService.openLauncherURL($0) }
    var hasSourceBadges = false {
        didSet {
            guard hasSourceBadges != oldValue else { return }
            if !hasSourceBadges { preview?.close(); preview = nil }
        }
    }

    private static let numberedCitationRegex = try! NSRegularExpression(
        pattern: #"^(?:来源|引用|参考|出处|source|citation|ref|reference)\s*[:：#-]?\s*\d+$"#
    )
    private static let labeledCitationRegex = try! NSRegularExpression(
        pattern: #"^(?:来源|图片来源|图源|引用|参考|出处|source|photo source|image source|citation|ref|reference)\s*[:：]\s*.+$"#
    )

    static func isCitation(_ label: String) -> Bool {
        let trimmed = label.trimmingCharacters(in: CharacterSet(charactersIn: "[]【】()（） "))
        guard !trimmed.isEmpty else { return false }
        if Int(trimmed) != nil { return true }
        let lower = trimmed.lowercased()
        if ["来源", "图片来源", "图源", "引用", "参考", "出处",
            "source", "photo source", "image source", "citation", "ref", "reference", "credit"].contains(lower) {
            return true
        }
        let nsRange = NSRange(lower.startIndex..<lower.endIndex, in: lower)
        if numberedCitationRegex.firstMatch(in: lower, range: nsRange) != nil {
            return true
        }
        return labeledCitationRegex.firstMatch(in: lower, range: nsRange) != nil
    }

    static func isTrailingCitationCandidate(label: String, url: URL) -> Bool {
        guard ChatImageService.supports(url) else { return false }
        if isCitation(label) { return true }
        let trimmed = label.trimmingCharacters(in: CharacterSet(charactersIn: "[]【】()（） "))
        guard !trimmed.isEmpty, trimmed.count <= 32 else { return false }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") {
            return false
        }
        if lower == url.absoluteString.lowercased() { return false }
        let directPrefixes = [
            "打开", "访问", "查看", "前往", "下载", "进入", "点击", "官网", "主页",
            "open ", "visit ", "view ", "download ", "go to "
        ]
        if directPrefixes.contains(where: { lower.hasPrefix($0) }) { return false }
        if let last = trimmed.last, "。！？!?".contains(last) { return false }
        return true
    }

    static func endsWithSentenceTerminator(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let closers: Set<Character> = Set("」』”’\"'）)】]》")
        var idx = trimmed.endIndex
        while idx > trimmed.startIndex {
            let prev = trimmed.index(before: idx)
            if closers.contains(trimmed[prev]) {
                idx = prev
            } else {
                break
            }
        }
        guard idx > trimmed.startIndex else { return false }
        let terminatorIdx = trimmed.index(before: idx)
        let terminator = trimmed[terminatorIdx]
        guard "。！？!?.".contains(terminator) else { return false }
        let before = trimmed[..<terminatorIdx].trimmingCharacters(in: .whitespacesAndNewlines)
        return !before.isEmpty
    }

    static func trimTrailingCitationOpeners(_ text: String) -> String {
        var end = text.endIndex
        let openers: Set<Character> = Set(" \t（([【")
        while end > text.startIndex {
            let prev = text.index(before: end)
            if openers.contains(text[prev]) {
                end = prev
            } else {
                break
            }
        }
        return String(text[..<end])
    }

    private static let trailingCitationPrefixRegex = try! NSRegularExpression(
        pattern: #"(?:^|[\s。！？!?.（(\[【;；])((?:来源|图片来源|图源|引用|参考|出处|sources?|photo\s+source|image\s+source|citation|ref|reference|credit)\s*[:：]\s*)$"#,
        options: [.caseInsensitive]
    )

    private static let trailingMarkdownCitationPrefixRegex = try! NSRegularExpression(
        pattern: #"(?:^|[\s。！？!?.（(\[【;；])((?:\*\*|__|\*|_)?(?:来源|图片来源|图源|引用|参考|出处|sources?|photo\s+source|image\s+source|citation|ref|reference|credit)(?:\*\*|__|\*|_)?\s*[:：](?:\*\*|__|\*|_)?\s*)$"#,
        options: [.caseInsensitive]
    )

    static func trailingCitationPrefixLength(in text: String, markdown: Bool = false) -> Int? {
        let ns = text as NSString
        let regex = markdown ? trailingMarkdownCitationPrefixRegex : trailingCitationPrefixRegex
        guard ns.length > 0,
              let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let range = match.range(at: 1)
        return range.location != NSNotFound && range.length > 0 ? range.length : nil
    }

    static func citationLayout(in content: AttributedString) -> (skippedRuns: [Bool], runTexts: [String]) {
        ChatCitationStripper.layout(for: ChatCitationStripper.runs(in: content))
    }

    static func citationRunFlags(in content: AttributedString) -> [Bool] {
        citationLayout(in: content).skippedRuns
    }

    static func isDirectOpenableLink(_ url: URL) -> Bool {
        ChatImageService.supports(url) || url.scheme?.lowercased() == "mailto"
    }

    static func sources(in content: AttributedString) -> [URL] {
        let runs = Array(content.runs)
        let flags = citationRunFlags(in: content)
        return sources(runs: runs, skippedRuns: flags)
    }

    static func sources(runs: [AttributedString.Runs.Run], skippedRuns: [Bool]) -> [URL] {
        var result: [URL] = []
        for (index, run) in runs.enumerated() where index < skippedRuns.count && skippedRuns[index] {
            guard let url = run.link, !result.contains(url) else { continue }
            result.append(url)
        }
        return result
    }

    static func domain(_ url: URL) -> String {
        url.host?.replacingOccurrences(of: "www.", with: "") ?? url.absoluteString
    }

    static func badgeLabel(name: String, count: Int) -> String {
        name + (count > 1 ? " +\(count - 1)" : "")
    }

    static func badgeAttachment(name: String, count: Int, foreground: NSColor, background: NSColor) -> NSTextAttachment {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13),
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]
        var name = name
        var shortened = false
        while (name as NSString).size(withAttributes: attributes).width > 155, name.count > 1 {
            name.removeLast()
            shortened = true
        }
        if shortened { name += "…" }
        let label = badgeLabel(name: name, count: count)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: attributes))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        // Share the drawn label's baseline with its inline attachment, including fallback fonts.
        let baseline = (24 - ascent - descent) / 2 + descent
        let attachment = NSTextAttachment()
        attachment.attachmentCell = ChatSourceBadgeAttachmentCell(
            line: line,
            foreground: foreground.withAlphaComponent(0.75),
            background: background,
            size: NSSize(width: ceil(width) + 20, height: 24),
            baseline: baseline
        )
        return attachment
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let sources = textStorage?.attribute(.chatSources, at: charIndex, effectiveRange: nil) as? [URL],
           !sources.isEmpty {
            if sources.count == 1, let single = sources.first {
                ChatSourcePopover.active?.close()
                preview = nil
                openSourceURL(single)
            } else {
                toggleSources(sources, at: charIndex)
            }
            return true
        }
        let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
        if let url, Self.isDirectOpenableLink(url) {
            _ = openLinkHandler(url)
        }
        return true
    }

    func textView(_ textView: NSTextView, willDisplayToolTip tooltip: String, forCharacterAt characterIndex: Int) -> String? {
        guard let storage = textStorage, characterIndex < storage.length else { return tooltip }
        if storage.attribute(.chatSources, at: characterIndex, effectiveRange: nil) != nil { return nil }
        return tooltip
    }

    func openSourceURL(_ url: URL) {
        guard Self.isDirectOpenableLink(url) else { return }
        _ = openLinkHandler(url)
    }

    func clearPreview(_ popover: ChatSourcePopover) {
        if preview === popover { preview = nil }
    }

    private func toggleSources(_ sources: [URL], at index: Int) {
        if let preview, preview.isShown, preview.matches(index: index, sources: sources) {
            preview.close()
            self.preview = nil
            return
        }
        guard sourceAnchor(at: index) != nil else { return }
        preview?.close()
        let popover = ChatSourcePopover(textView: self, index: index, sources: sources)
        self.preview = popover
        popover.show()
    }

    /// Convert the actual attachment glyph, never the paragraph's wrapping link range.
    func sourceAnchor(at index: Int) -> NSRect? {
        guard let window, let manager = layoutManager, let container = textContainer,
              let storage = textStorage, index < storage.length,
              storage.attribute(.attachment, at: index, effectiveRange: nil) != nil else { return nil }
        let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        var rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        guard visibleRect.intersects(rect) else { return nil }
        return window.convertToScreen(convert(rect, to: nil))
    }

    func source(at location: NSPoint) -> (index: Int, sources: [URL])? {
        guard let manager = layoutManager, let container = textContainer, let storage = textStorage else { return nil }
        var point = convert(location, from: nil)
        point.x -= textContainerOrigin.x
        point.y -= textContainerOrigin.y
        let glyph = manager.glyphIndex(for: point, in: container)
        guard glyph < manager.numberOfGlyphs,
              manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(point) else { return nil }
        let index = manager.characterIndexForGlyph(at: glyph)
        guard index < storage.length,
              storage.attribute(.attachment, at: index, effectiveRange: nil) != nil,
              let sources = storage.attribute(.chatSources, at: index, effectiveRange: nil) as? [URL],
              !sources.isEmpty else { return nil }
        return (index, sources)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { preview?.close(); preview = nil }
    }
}

/// A window-sized glass card stays attached to the source even in a scrolled transcript.
@MainActor
final class ChatSourcePopover {
    private(set) static weak var active: ChatSourcePopover?
    let panel = SurfacePanel()
    private weak var textView: ChatSourceTextView?
    private let index: Int
    private let sources: [URL]
    private var metadata: [URL: ChatLinkService.Preview] = [:]
    private var host: FirstMouseHostingView<AnyView>?
    private var metadataTask: Task<Void, Never>?
    nonisolated(unsafe) private var localMonitor: Any?
    nonisolated(unsafe) private var globalMonitor: Any?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    private var initialScrollOrigin: NSPoint?
    private(set) var isScrollable = false
    var isShown: Bool { panel.isVisible }
    var contentView: NSView? { panel.contentView }
    var parentWindow: NSWindow? { textView?.window }
    var enclosingScrollView: NSScrollView? { textView?.enclosingScrollView }

    init(textView: ChatSourceTextView, index: Int, sources: [URL]) {
        self.textView = textView
        self.index = index
        self.sources = sources
    }

    deinit {
        removeMonitorsAndObservers()
    }

    func matches(index: Int, sources: [URL]) -> Bool {
        self.index == index && self.sources == sources
    }

    /// Prefer below the icon within the conversation; flip above before crossing its bottom edge.
    static func frame(size: NSSize, anchor: NSRect, screen: NSRect, viewport: NSRect) -> NSRect {
        let limits = screen.insetBy(dx: 8, dy: 8)
        let bottom = max(limits.minY, viewport.minY + 8)
        var y = anchor.minY - 8 - size.height
        if y < bottom { y = anchor.maxY + 8 }
        y = min(max(y, limits.minY), limits.maxY - size.height)
        let x = min(max(anchor.midX - size.width / 2, limits.minX), limits.maxX - size.width)
        return NSRect(x: round(x), y: round(y), width: size.width, height: size.height)
    }

    static func isActiveScroll(_ event: NSEvent) -> Bool {
        let hasDelta = event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 || event.deltaX != 0 || event.deltaY != 0
        if !event.momentumPhase.isEmpty { return true }
        if !event.phase.isEmpty {
            return !(event.phase == .mayBegin && !hasDelta)
        }
        return hasDelta
    }

    func show() {
        guard let parent = textView?.window else { return }
        Self.active?.close()
        Self.active = self
        for url in sources {
            if let cached = ChatLinkService.shared.cachedPreview(for: url) {
                metadata[url] = cached
            }
        }
        panel.appearance = parent.effectiveAppearance
        update()
        parent.addChildWindow(panel, ordered: .above)
        panel.matchesActiveAppearance = parent.isKeyWindow
        panel.orderFront(nil)
        let pendingSources = sources.filter { !ChatLinkService.shared.hasCompletedLookup(for: $0) }
        if !pendingSources.isEmpty {
            metadataTask = Task { @MainActor [weak self, pendingSources] in
                await withTaskGroup(of: (URL, ChatLinkService.Preview?).self) { group in
                    var pending = pendingSources.makeIterator()
                    func enqueue(_ url: URL) {
                        let apply: @MainActor @Sendable (ChatLinkService.Preview) -> Void = { [weak self] partial in
                            guard let self, self.isShown else { return }
                            self.applyPreview(partial, for: url)
                        }
                        group.addTask {
                            let preview = try? await ChatLinkService.shared.preview(for: url) { partial in
                                Task { @MainActor in apply(partial) }
                            }
                            return (url, preview)
                        }
                    }
                    for _ in 0..<min(6, pendingSources.count) {
                        if let url = pending.next() { enqueue(url) }
                    }
                    for await (url, metadata) in group {
                        guard !Task.isCancelled else { group.cancelAll(); return }
                        if let metadata { self?.applyPreview(metadata, for: url) }
                        if let next = pending.next() { enqueue(next) }
                    }
                }
            }
        }
        installDismissalMonitors(for: parent)
    }

    /// Returns `true` when the event is consumed by the popover (e.g. Escape or forwarded scroll).
    @discardableResult
    func handleLocalEvent(_ event: NSEvent) -> Bool {
        guard isShown else { return false }
        switch event.type {
        case .keyDown:
            if event.keyCode == 53 {
                close()
                return true
            }
            return false
        case .scrollWheel:
            if event.window === panel {
                if isScrollable { return false }
                guard Self.isActiveScroll(event) else { return false }
                let scroll = enclosingScrollView
                close()
                if let scroll {
                    scroll.scrollWheel(with: event)
                    return true
                }
                return false
            }
            if event.window === parentWindow, Self.isActiveScroll(event) {
                close()
            }
            return false
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if event.window === panel { return false }
            if event.type == .leftMouseDown,
               event.window === parentWindow,
               textView?.source(at: event.locationInWindow)?.index == index {
                // Forward clicks on the same badge so `clickedOnLink` toggles this card closed cleanly.
                return false
            }
            close()
            return false
        default:
            return false
        }
    }

    private func installDismissalMonitors(for parent: NSWindow) {
        removeMonitorsAndObservers()
        let localMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: localMask) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard !ScreenshotSelectionOverlaySession.isOverlayVisible else { return false }
                return self?.handleLocalEvent(event) ?? false
            }
            return consumed ? nil : event
        }
        let globalMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: globalMask) { [weak self] _ in
            MainActor.assumeIsolated {
                guard !ScreenshotSelectionOverlaySession.isOverlayVisible else { return }
                self?.close()
            }
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSWindow.didResignKeyNotification, object: parent, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard !ScreenshotSelectionOverlaySession.isOverlayVisible else { return }
                self?.close()
            }
        })
        observers.append(center.addObserver(
            forName: NSWindow.willCloseNotification, object: parent, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        })
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            observers.append(center.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isShown else { return }
                    if self.reposition() == nil { self.close() }
                }
            })
        }
        if let clip = textView?.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            initialScrollOrigin = clip.bounds.origin
            observers.append(center.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
            ) { [weak self, weak clip] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isShown, let clip, let initial = self.initialScrollOrigin else { return }
                    if abs(clip.bounds.origin.x - initial.x) > 0.5 || abs(clip.bounds.origin.y - initial.y) > 0.5 {
                        self.close()
                    }
                }
            })
        }
    }

    private nonisolated func removeMonitorsAndObservers() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if !observers.isEmpty {
            let center = NotificationCenter.default
            for observer in observers { center.removeObserver(observer) }
            observers.removeAll()
        }
    }

    private func applyPreview(_ preview: ChatLinkService.Preview, for url: URL) {
        var changed = false
        if metadata[url] != preview {
            metadata[url] = preview
            changed = true
        }
        // Propagate newly resolved origin favicons to sibling URLs on the same host immediately.
        for source in sources where source != url {
            if let cached = ChatLinkService.shared.cachedPreview(for: source), metadata[source] != cached {
                metadata[source] = cached
                changed = true
            }
        }
        if changed { update() }
    }

    private func update() {
        let rows = ChatSourcePreview(sources: sources, metadata: metadata) { [weak self] url in
            guard let self else { return }
            let owner = self.textView
            self.close()
            owner?.openSourceURL(url)
        }
        let measured = SurfacePanel.fittingSize(of: rows, maxWidth: ChatSourcePreview.width)
        let available = textView?.window?.screen?.visibleFrame.height ?? 700
        let maxHeight = min(460, available - 32)
        let size = NSSize(width: ChatSourcePreview.width, height: min(measured.height, maxHeight))
        isScrollable = measured.height > maxHeight + 1
        let view = AskyScrollView { rows }.frame(width: size.width, height: size.height)
            .windowSurfaceBackground(in: RoundedRectangle(cornerRadius: ChatSourcePreview.cornerRadius))
        if let host {
            // Preserve ScrollView identity and its offset as individual source metadata arrives.
            host.rootView = AnyView(view)
            panel.setContentSize(size)
            host.frame = NSRect(origin: .zero, size: size)
        } else {
            let host = FirstMouseHostingView(rootView: AnyView(view))
            host.sizingOptions = []
            host.frame = NSRect(origin: .zero, size: size)
            panel.setContentSize(size)
            panel.contentView = WindowSurface.glassContentView(host, cornerRadius: ChatSourcePreview.cornerRadius)
            if !WindowSurface.usesNativeGlass, let surface = panel.contentView {
                WindowSurface.updateCorners(of: surface, radius: ChatSourcePreview.cornerRadius, circular: false)
            }
            self.host = host
        }
        panel.invalidateShadow()
        _ = reposition()
    }

    @discardableResult private func reposition() -> NSRect? {
        guard let textView, let parent = textView.window, parent.isVisible,
              let anchor = textView.sourceAnchor(at: index), let screen = parent.screen else { return nil }
        let viewport: NSRect
        if let clip = textView.enclosingScrollView?.contentView {
            viewport = parent.convertToScreen(clip.convert(clip.bounds, to: nil))
        } else { viewport = parent.convertToScreen(parent.contentLayoutRect) }
        let frame = Self.frame(size: panel.frame.size, anchor: anchor, screen: screen.visibleFrame, viewport: viewport)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        return anchor
    }

    func close() {
        if Self.active === self { Self.active = nil }
        metadataTask?.cancel()
        metadataTask = nil
        removeMonitorsAndObservers()
        initialScrollOrigin = nil
        panel.remove()
        host = nil
        textView?.clearPreview(self)
    }
}
struct ChatSourcePreview: View {
    static let width: CGFloat = 300
    static let cornerRadius: CGFloat = 18
    static let outerPadding: CGFloat = 6
    static let rowCornerRadius: CGFloat = cornerRadius - outerPadding
    static let titleFontSize: CGFloat = 14
    static let metaFontSize: CGFloat = 12
    static let faviconSize: CGFloat = 13
    let sources: [URL]
    var metadata: [URL: ChatLinkService.Preview] = [:]
    var onOpen: ((URL) -> Void)? = nil

    private static let dayParser: DateFormatter = {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        return parser
    }()

    private static func date(_ source: String?) -> String? {
        guard let source else { return nil }
        let day = String(source.prefix(10))
        guard let date = dayParser.date(from: day) else { return nil }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(sources.enumerated()), id: \.element) { index, url in
                if index > 0 {
                    Rectangle().fill(ThemeColor.kBorder).frame(height: 1)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                }
                Button {
                    if let onOpen {
                        onOpen(url)
                    } else {
                        _ = ToolService.openLauncherURL(url)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            ChatSourceFavicon(data: metadata[url]?.favicon)
                            Text(metadata[url]?.siteName ?? ChatSourceTextView.domain(url))
                                .font(.system(size: Self.metaFontSize))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Text(metadata[url]?.title ?? url.absoluteString)
                            .font(.system(size: Self.titleFontSize)).foregroundStyle(ThemeColor.kText)
                            .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        if let date = Self.date(metadata[url]?.publishedAt) {
                            Text(date).font(.system(size: Self.metaFontSize)).foregroundStyle(ThemeColor.kTextSubtle)
                        }
                    }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                }.buttonStyle(GlassRowButtonStyle(cornerRadius: Self.rowCornerRadius))
            }
        }.padding(Self.outerPadding)
            .frame(width: Self.width, alignment: .leading)
    }
}

private struct ChatSourceFavicon: View {
    let data: Data?

    var body: some View {
        Group {
            if let data, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            } else {
                Image(mingCute: "globe", size: 12)
                    .foregroundStyle(ThemeColor.kTextSubtle)
            }
        }
        .frame(width: ChatSourcePreview.faviconSize, height: ChatSourcePreview.faviconSize)
    }
}

/// Both the selectable transcript and static exports use the same citation decisions.
/// A raw Markdown link retains its spelling for export. Native runs retain their indices
/// so source badges and text attributes still refer to the original attributed string.
@MainActor
enum ChatCitationStripper {
    enum InlineToken {
        case plain(String)
        case protected(String)
        case link(raw: String, label: String, url: URL)
        case citation

        var isPlain: Bool {
            if case .plain = self { return true }
            return false
        }

        var text: String {
            switch self {
            case .plain(let value), .protected(let value), .link(_, let value, _): value
            case .citation: ""
            }
        }
    }

    static func runs(in content: AttributedString) -> [InlineToken] {
        content.runs.map { run in
            let text = String(content[run.range].characters)
            if run.imageURL != nil { return .protected(text) }
            if let url = run.link { return .link(raw: text, label: text, url: url) }
            return .plain(text)
        }
    }

    static let trailingWrapperSet = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "、,，;；/()（）[]【】"))

    static func layout(for runs: [InlineToken], markdown: Bool = false) -> (skippedRuns: [Bool], runTexts: [String]) {
        var runTexts = runs.map(\.text)
        var flags = runs.map { run -> Bool in
            guard case .link(_, let label, let url) = run, ChatImageService.supports(url) else { return false }
            return ChatSourceTextView.isCitation(label)
        }

        // Also treat trailing web links at the end of a paragraph as source citations when either:
        // 1. They follow an explicit citation label prefix (e.g. "来源：[笔记原文](url)", "Source: [Post](url)"), or
        // 2. They are standalone named web links after sentence-ending punctuation (e.g. "……离职。[虎嗅](url)").
        var trailingLinkIndices: [Int] = []
        var allTrailingAreNamedCandidates = true
        var idx = runs.count - 1
        while idx >= 0 {
            let run = runs[idx]
            let text = runTexts[idx]
            if case .protected = run { break }
            if case .link(_, _, let url) = run {
                guard ChatImageService.supports(url) else { break }
                if !flags[idx], !ChatSourceTextView.isTrailingCitationCandidate(label: text, url: url) {
                    allTrailingAreNamedCandidates = false
                }
                trailingLinkIndices.append(idx)
                idx -= 1
                continue
            }
            if text.trimmingCharacters(in: trailingWrapperSet).isEmpty {
                idx -= 1
                continue
            }
            break
        }
        if !trailingLinkIndices.isEmpty, idx >= 0, runs[idx].isPlain {
            // Join contiguous plain-text runs immediately before the trailing links so styled
            // prefixes like "**来源**：" are recognized as a single label.
            var plainStart = idx
            while plainStart > 0, runs[plainStart - 1].isPlain {
                plainStart -= 1
            }
            let contiguousPlain = runTexts[plainStart...idx].joined()
            if let prefixUTF16Length = ChatSourceTextView.trailingCitationPrefixLength(in: contiguousPlain, markdown: markdown) {
                for candidate in trailingLinkIndices {
                    flags[candidate] = true
                }
                var remaining = prefixUTF16Length
                var trimIdx = idx
                while remaining > 0, trimIdx >= plainStart {
                    let ns = runTexts[trimIdx] as NSString
                    if ns.length <= remaining {
                        remaining -= ns.length
                        runTexts[trimIdx] = ""
                        flags[trimIdx] = true
                    } else {
                        runTexts[trimIdx] = ns.substring(to: ns.length - remaining)
                        remaining = 0
                    }
                    trimIdx -= 1
                }
            } else if allTrailingAreNamedCandidates {
                let earlier = (0..<idx).map { markdown && flags[$0] ? "" : runTexts[$0] }.joined()
                let preceding = earlier + ChatSourceTextView.trimTrailingCitationOpeners(runTexts[idx])
                if ChatSourceTextView.endsWithSentenceTerminator(preceding) {
                    for candidate in trailingLinkIndices {
                        flags[candidate] = true
                    }
                }
            }
        }
        return (flags, runTexts)
    }

    private static let citationSeparators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "、,，;；/"))
    private static let brackets = [("（", "）"), ("(", ")"), ("【", "】"), ("[", "]")]
    private static let markdownWrappers = brackets + [("**", "**"), ("__", "__"), ("*", "*"), ("_", "_")]

    static func removeWrappers(_ runs: [InlineToken], texts: inout [String], skipped: inout [Bool],
                               markdown: Bool = false) {
        let wrapperPairs: [(open: String, close: String)] = markdown ? markdownWrappers : brackets
        var cleanedWrappers = true
        while cleanedWrappers {
            cleanedWrappers = false
            for idx in runs.indices where !skipped[idx] && runs[idx].isPlain {
                guard idx > 0, idx + 1 < runs.count,
                      skipped[idx - 1], skipped[idx + 1],
                      texts[idx].trimmingCharacters(in: citationSeparators).isEmpty else { continue }
                skipped[idx] = true
                cleanedWrappers = true
            }
            var idx = 0
            while idx < runs.count {
                guard skipped[idx] else { idx += 1; continue }
                var end = idx
                while end + 1 < runs.count, skipped[end + 1] { end += 1 }
                if idx > 0, end + 1 < runs.count,
                   runs[idx - 1].isPlain,
                   runs[end + 1].isPlain {
                    let beforeTrimmed = trimTrailingHorizontalSpace(texts[idx - 1])
                    let afterTrimmed = trimLeadingHorizontalSpace(texts[end + 1])
                    for pair in wrapperPairs where beforeTrimmed.hasSuffix(pair.open) && afterTrimmed.hasPrefix(pair.close) {
                        texts[idx - 1] = String(beforeTrimmed.dropLast(pair.open.count))
                        texts[end + 1] = String(afterTrimmed.dropFirst(pair.close.count))
                        if texts[idx - 1].isEmpty { skipped[idx - 1] = true }
                        if texts[end + 1].isEmpty { skipped[end + 1] = true }
                        cleanedWrappers = true
                        break
                    }
                }
                idx = end + 1
            }
        }
    }

    private static let trailingPunctuation: Set<Character> = Set("。，、；：！？.,;:!?）)】]}》」』”’|")

    /// Removes non-clickable source/citation links from share-card Markdown while preserving
    /// normal descriptive links, images, inline code, fenced code blocks, and surrounding punctuation.
    static func stripCitations(from markdown: String) -> String {
        let canonical = ChatMarkdownView.parsedMarkdown(markdown).renderMarkdown()
        let lines = canonical.components(separatedBy: "\n")
        var output: [String] = []
        var fence = ChatMarkdownFenceTracker(includesBlockquotes: true)
        var droppedAnyLine = false

        for line in lines {
            if fence.consumes(line) {
                output.append(line)
                continue
            }

            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "<!-- end list -->" || (!trimmed.isEmpty && ChatImageGalleryContent.source(in: trimmed) != nil) {
                droppedAnyLine = true
                continue
            }

            let (cleaned, removedAny) = stripInlineCitations(from: line)
            if removedAny && isEmptyAfterCitationRemoval(cleaned) {
                droppedAnyLine = true
                continue
            }
            output.append(cleaned)
        }

        guard droppedAnyLine else {
            return output.joined(separator: "\n")
        }

        // Collapse duplicate blank lines introduced by dropping standalone source lines.
        var collapsed: [String] = []
        var collapseFence = ChatMarkdownFenceTracker(includesBlockquotes: true)
        for line in output {
            if collapseFence.consumes(line) {
                collapsed.append(line)
                continue
            }
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if collapsed.isEmpty || collapsed.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                    continue
                }
                collapsed.append("")
            } else {
                collapsed.append(line)
            }
        }
        while collapsed.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            collapsed.removeLast()
        }
        return collapsed.joined(separator: "\n")
    }

    private static func isEmptyAfterCitationRemoval(_ line: String) -> Bool {
        let stripped = line.trimmingCharacters(in: .whitespaces)
        if stripped.isEmpty { return true }
        return stripped.allSatisfy { $0 == ">" || $0 == " " || $0 == "\t" }
    }

    private static func stripInlineCitations(from line: String) -> (String, Bool) {
        let runs = tokenizeLine(line)
        var layout = layout(for: runs, markdown: true)
        guard layout.skippedRuns.contains(true) else { return (line, false) }
        removeWrappers(runs, texts: &layout.runTexts, skipped: &layout.skippedRuns, markdown: true)

        // Collapse each removed range to a single marker before fixing whitespace.
        var tokens: [InlineToken] = []
        for i in runs.indices {
            if layout.skippedRuns[i] {
                if i == 0 || !layout.skippedRuns[i - 1] { tokens.append(.citation) }
            } else if runs[i].isPlain {
                tokens.append(.plain(layout.runTexts[i]))
            } else {
                tokens.append(runs[i])
            }
        }

        // Rejoin tokens while cleaning boundary whitespace around each removed citation.
        var result = ""
        var i = 0
        while i < tokens.count {
            switch tokens[i] {
            case .plain(let text), .protected(let text):
                result.append(text)
                i += 1
            case .link(let raw, _, _):
                result.append(raw)
                i += 1
            case .citation:
                var nextPlainIndex: Int?
                if i + 1 < tokens.count, case .plain = tokens[i + 1] {
                    nextPlainIndex = i + 1
                }
                let nextChar = nextNonEmptyCharacter(in: tokens, startingAt: i + 1)
                let isAtLineEnd = nextChar == nil
                let isAtLineStart = result.trimmingCharacters(in: .whitespaces).isEmpty

                if isAtLineEnd {
                    result = trimTrailingHorizontalSpace(result)
                    if let nextIdx = nextPlainIndex {
                        tokens[nextIdx] = .plain("")
                    }
                } else if let nextChar, trailingPunctuation.contains(nextChar) {
                    result = trimTrailingHorizontalSpace(result)
                } else if isAtLineStart {
                    if let nextIdx = nextPlainIndex, case .plain(let nextText) = tokens[nextIdx] {
                        tokens[nextIdx] = .plain(trimLeadingHorizontalSpace(nextText))
                    }
                } else if endsWithHorizontalSpace(result),
                          let nextIdx = nextPlainIndex,
                          case .plain(let nextText) = tokens[nextIdx],
                          startsWithHorizontalSpace(nextText) {
                    tokens[nextIdx] = .plain(trimLeadingHorizontalSpace(nextText))
                }
                i += 1
            }
        }

        return (result, true)
    }

    private static func nextNonEmptyCharacter(in tokens: [InlineToken], startingAt start: Int) -> Character? {
        for idx in start..<tokens.count {
            switch tokens[idx] {
            case .plain(let text), .protected(let text):
                if let first = text.first { return first }
            case .link(let raw, _, _):
                if let first = raw.first { return first }
            case .citation:
                continue
            }
        }
        return nil
    }

    private static func endsWithHorizontalSpace(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return last == " " || last == "\t"
    }

    private static func startsWithHorizontalSpace(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        return first == " " || first == "\t"
    }

    static func trimTrailingHorizontalSpace(_ text: String) -> String {
        var end = text.endIndex
        while end > text.startIndex {
            let prev = text.index(before: end)
            if text[prev] == " " || text[prev] == "\t" {
                end = prev
            } else {
                break
            }
        }
        return String(text[..<end])
    }

    private static func trimLeadingHorizontalSpace(_ text: String) -> String {
        var start = text.startIndex
        while start < text.endIndex, text[start] == " " || text[start] == "\t" {
            start = text.index(after: start)
        }
        return String(text[start...])
    }

    static func tokenizeLine(_ line: String, streaming: Bool = false) -> [InlineToken] {
        var tokens: [InlineToken] = []
        var plainBuffer = ""
        var idx = line.startIndex

        func flushPlain() {
            guard !plainBuffer.isEmpty else { return }
            tokens.append(.plain(plainBuffer))
            plainBuffer.removeAll(keepingCapacity: true)
        }

        while idx < line.endIndex {
            let ch = line[idx]

            // Backslash escape: keep escaped characters verbatim.
            if ch == "\\" {
                let next = line.index(after: idx)
                if next < line.endIndex {
                    let after = line.index(after: next)
                    flushPlain()
                    tokens.append(.protected(String(line[idx..<after])))
                    idx = after
                    continue
                }
            }

            // Inline code span: preserve verbatim.
            if ch == "`" {
                var endTicks = idx
                while endTicks < line.endIndex, line[endTicks] == "`" {
                    endTicks = line.index(after: endTicks)
                }
                let tickCount = line.distance(from: idx, to: endTicks)
                if let closingEnd = findClosingBackticks(in: line, from: endTicks, count: tickCount) {
                    flushPlain()
                    tokens.append(.protected(String(line[idx..<closingEnd])))
                    idx = closingEnd
                    continue
                }
                if streaming { break }
                plainBuffer.append(contentsOf: line[idx..<endTicks])
                idx = endTicks
                continue
            }

            // Image syntax `![alt](dest)`: never treat as a citation link.
            if ch == "!" {
                let next = line.index(after: idx)
                if next < line.endIndex, line[next] == "[" {
                    if let parsed = parseInlineLink(in: line, from: next) {
                        flushPlain()
                        tokens.append(.protected(String(line[idx..<parsed.end])))
                        idx = parsed.end
                        continue
                    }
                    if streaming && couldContinueLink(in: line, from: next) { break }
                    plainBuffer.append("![")
                    idx = line.index(after: next)
                    continue
                }
            }

            // Inline Markdown link `[label](destination)`.
            if ch == "[", let parsed = parseInlineLink(in: line, from: idx) {
                flushPlain()
                let raw = String(line[idx..<parsed.end])
                if let plainLabel = plainLinkLabel(parsed.label),
                   let url = URL(string: parsed.destination.trimmingCharacters(in: .whitespacesAndNewlines)),
                   ChatImageService.supports(url) {
                    tokens.append(.link(raw: raw, label: plainLabel, url: url))
                } else {
                    tokens.append(.protected(raw))
                }
                idx = parsed.end
                continue
            }

            if streaming {
                if ch == "[", couldContinueLink(in: line, from: idx) { break }
                if ch == "!", line.index(after: idx) == line.endIndex { break }
            }
            plainBuffer.append(ch)
            idx = line.index(after: idx)
        }

        flushPlain()
        return tokens
    }

    private static func findClosingBackticks(in line: String, from start: String.Index, count: Int) -> String.Index? {
        var idx = start
        while idx < line.endIndex {
            if line[idx] == "`" {
                var end = idx
                while end < line.endIndex, line[end] == "`" {
                    end = line.index(after: end)
                }
                if line.distance(from: idx, to: end) == count {
                    return end
                }
                idx = end
            } else {
                idx = line.index(after: idx)
            }
        }
        return nil
    }

    private static func labelEnd(in line: String, from start: String.Index) -> String.Index? {
        var idx = line.index(after: start)
        var bracketDepth = 1
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == "\\" {
                let next = line.index(after: idx)
                idx = next < line.endIndex ? line.index(after: next) : next
                continue
            }
            if ch == "[" {
                bracketDepth += 1
            } else if ch == "]" {
                bracketDepth -= 1
                if bracketDepth == 0 { return idx }
            }
            idx = line.index(after: idx)
        }

        return nil
    }

    // A closing bracket alone is ambiguous until the following character arrives.
    private static func couldContinueLink(in line: String, from start: String.Index) -> Bool {
        guard let end = labelEnd(in: line, from: start) else { return true }
        let next = line.index(after: end)
        return next == line.endIndex || line[next] == "("
    }

    private static func parseInlineLink(in line: String, from start: String.Index)
        -> (label: String, destination: String, end: String.Index)? {
        guard let labelEnd = labelEnd(in: line, from: start) else { return nil }
        let openParen = line.index(after: labelEnd)
        guard openParen < line.endIndex, line[openParen] == "(" else { return nil }

        var j = line.index(after: openParen)
        while j < line.endIndex, line[j] == " " || line[j] == "\t" {
            j = line.index(after: j)
        }

        let destination: String
        if j < line.endIndex, line[j] == "<" {
            let destStart = line.index(after: j)
            var scan = destStart
            var foundClose = false
            while scan < line.endIndex {
                if line[scan] == "\\" {
                    let next = line.index(after: scan)
                    scan = next < line.endIndex ? line.index(after: next) : next
                    continue
                }
                if line[scan] == ">" {
                    foundClose = true
                    break
                }
                scan = line.index(after: scan)
            }
            guard foundClose else { return nil }
            destination = String(line[destStart..<scan])
            j = line.index(after: scan)
        } else {
            let destStart = j
            var parenDepth = 0
            while j < line.endIndex {
                let ch = line[j]
                if ch == "\\" {
                    let next = line.index(after: j)
                    j = next < line.endIndex ? line.index(after: next) : next
                    continue
                }
                if ch == "(" {
                    parenDepth += 1
                } else if ch == ")" {
                    if parenDepth == 0 { break }
                    parenDepth -= 1
                } else if ch == " " || ch == "\t" {
                    break
                }
                j = line.index(after: j)
            }
            destination = String(line[destStart..<j])
        }

        while j < line.endIndex, line[j] == " " || line[j] == "\t" {
            j = line.index(after: j)
        }

        if j < line.endIndex, line[j] == "\"" || line[j] == "'" || line[j] == "(" {
            let closing: Character = line[j] == "(" ? ")" : line[j]
            j = line.index(after: j)
            var closedTitle = false
            while j < line.endIndex {
                if line[j] == "\\" {
                    let next = line.index(after: j)
                    j = next < line.endIndex ? line.index(after: next) : next
                    continue
                }
                if line[j] == closing {
                    closedTitle = true
                    j = line.index(after: j)
                    break
                }
                j = line.index(after: j)
            }
            guard closedTitle else { return nil }
            while j < line.endIndex, line[j] == " " || line[j] == "\t" {
                j = line.index(after: j)
            }
        }

        guard j < line.endIndex, line[j] == ")" else { return nil }
        let label = String(line[line.index(after: start)..<labelEnd])
        return (label, destination, line.index(after: j))
    }

    private static func plainLinkLabel(_ label: String) -> String? {
        let parsed = ChatInlineText.parsed(label)
        guard !parsed.runs.contains(where: { $0.imageURL != nil }) else { return nil }
        return String(parsed.characters)
    }
}

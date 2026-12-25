import AppKit
import Contracts
import Observation
import SwiftUI
import MarkdownUI
import Theme
import ToolService


private struct ChatTableRowCountKey: EnvironmentKey {
    static let defaultValue = 1
}

private struct ChatTableColumnCountKey: EnvironmentKey {
    static let defaultValue = 1
}

extension EnvironmentValues {
    var chatTableRowCount: Int {
        get { self[ChatTableRowCountKey.self] }
        set { self[ChatTableRowCountKey.self] = newValue }
    }

    var chatTableColumnCount: Int {
        get { self[ChatTableColumnCountKey.self] }
        set { self[ChatTableColumnCountKey.self] = newValue }
    }
}


struct ChatTableScrollFade: Equatable, Sendable {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0

    static func resolve(visibleMinX: CGFloat, visibleMaxX: CGFloat,
                        contentMinX: CGFloat, contentMaxX: CGFloat) -> Self {
        Self(
            leading: strength(for: max(0, visibleMinX - contentMinX)),
            trailing: strength(for: max(0, contentMaxX - visibleMaxX))
        )
    }

    private static func strength(for overflow: CGFloat) -> CGFloat {
        guard overflow > 0.5 else { return 0 }
        return min(1, (overflow - 0.5) / 8)
    }
}

struct ChatTableScrollAxisLock: Equatable, Sendable {
    enum Axis: Equatable, Sendable { case undecided, horizontal, vertical }
    enum Decision: Equatable, Sendable { case passThrough, lockHorizontal }

    private(set) var liveAxis: Axis = .undecided
    private(set) var momentumAxis: Axis = .undecided
    private var accumX: CGFloat = 0
    private var accumY: CGFloat = 0

    var isTrackingHorizontal: Bool { liveAxis == .horizontal || momentumAxis == .horizontal }

    mutating func reset() {
        liveAxis = .undecided
        momentumAxis = .undecided
        accumX = 0
        accumY = 0
    }

    mutating func evaluate(dx: CGFloat, dy: CGFloat, phase: NSEvent.Phase, momentumPhase: NSEvent.Phase) -> Decision {
        if !momentumPhase.isEmpty {
            let decision: Decision
            switch momentumAxis {
            case .horizontal: decision = .lockHorizontal
            case .vertical: decision = .passThrough
            case .undecided: decision = abs(dx) > 0 && abs(dx) >= abs(dy) ? .lockHorizontal : .passThrough
            }
            if momentumPhase.contains(.ended) || momentumPhase.contains(.cancelled) {
                momentumAxis = .undecided
            }
            return decision
        }

        if phase.isEmpty {
            reset()
            return abs(dx) > 0 && abs(dx) >= abs(dy) ? .lockHorizontal : .passThrough
        }

        if phase.contains(.mayBegin) {
            reset()
            return .passThrough
        }

        if phase.contains(.began) {
            reset()
            accumX = abs(dx)
            accumY = abs(dy)
            if max(accumX, accumY) >= 2 {
                liveAxis = accumX >= accumY ? .horizontal : .vertical
            }
            return liveAxis == .horizontal || (liveAxis == .undecided && abs(dx) > 0 && abs(dx) >= abs(dy))
                ? .lockHorizontal : .passThrough
        }

        if phase.contains(.ended) || phase.contains(.cancelled) {
            let lockedHorizontal = liveAxis == .horizontal
            momentumAxis = liveAxis
            liveAxis = .undecided
            accumX = 0
            accumY = 0
            return lockedHorizontal ? .lockHorizontal : .passThrough
        }

        if liveAxis == .undecided {
            accumX += abs(dx)
            accumY += abs(dy)
            if max(accumX, accumY) >= 2 {
                liveAxis = accumX >= accumY ? .horizontal : .vertical
            }
        }
        if liveAxis == .horizontal { return .lockHorizontal }
        if liveAxis == .undecided && abs(dx) > 0 && abs(dx) >= abs(dy) { return .lockHorizontal }
        return .passThrough
    }
}

@MainActor @Observable
private final class ChatTableScrollFadeState {
    var fade = ChatTableScrollFade()

    func update(_ updated: ChatTableScrollFade) {
        if abs(fade.leading - updated.leading) > 0.005
            || abs(fade.trailing - updated.trailing) > 0.005 {
            fade = updated
        }
    }
}

private struct ChatTableScrollFadeMask: View {
    let state: ChatTableScrollFadeState
    // Size-only tracking: a GeometryReader in scroll content re-evaluates on every scroll frame.
    @State private var width: CGFloat = 1

    var body: some View {
        let width = max(1, width)
        let fadeFraction = min(36, width * 0.2) / width
        let fade = state.fade
        LinearGradient(stops: [
            .init(color: .black.opacity(1 - fade.leading), location: 0),
            .init(color: .black.opacity(1 - fade.leading * 0.45), location: fadeFraction * 0.45),
            .init(color: .black, location: fadeFraction),
            .init(color: .black, location: 1 - fadeFraction),
            .init(color: .black.opacity(1 - fade.trailing * 0.45), location: 1 - fadeFraction * 0.45),
            .init(color: .black.opacity(1 - fade.trailing), location: 1)
        ], startPoint: .leading, endPoint: .trailing)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if abs(self.width - $0) > 0.5 { self.width = $0 } }
    }
}

/// Parsed GFM table model enabling lossless TSV copy (Numbers / Excel) and sticky-header expansion.
struct ChatMarkdownTableData: Equatable {
    let headers: [String]
    let alignments: [HorizontalAlignment]
    let rows: [[String]]

    var tsvString: String {
        let allRows = [headers] + rows
        return allRows.map { row in
            row.map(Self.sanitizeTSVCell).joined(separator: "\t")
        }.joined(separator: "\n")
    }

    static func parse(_ markdown: String) -> ChatMarkdownTableData? {
        let rawLines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.contains("|") }
        guard rawLines.count >= 2 else { return nil }

        let headerCells = splitPipeRow(rawLines[0]).map(plainCellText)
        guard !headerCells.isEmpty else { return nil }

        let separatorCells = splitPipeRow(rawLines[1])
        let isSeparator = !separatorCells.isEmpty && separatorCells.allSatisfy { cell in
            let stripped = cell.trimmingCharacters(in: .whitespaces)
            return !stripped.isEmpty && stripped.allSatisfy { $0 == "-" || $0 == ":" }
        }
        let alignments: [HorizontalAlignment] = (0..<headerCells.count).map { idx in
            guard isSeparator, idx < separatorCells.count else { return .leading }
            let token = separatorCells[idx].trimmingCharacters(in: .whitespaces)
            if token.hasPrefix(":") && token.hasSuffix(":") { return .center }
            if token.hasSuffix(":") { return .trailing }
            return .leading
        }

        let bodyStart = isSeparator ? 2 : 1
        let colCount = headerCells.count
        var rows: [[String]] = []
        for line in rawLines.dropFirst(bodyStart) {
            var cells = splitPipeRow(line).map(plainCellText)
            if cells.count < colCount {
                cells.append(contentsOf: Array(repeating: "", count: colCount - cells.count))
            } else if cells.count > colCount {
                cells = Array(cells.prefix(colCount))
            }
            rows.append(cells)
        }
        return ChatMarkdownTableData(headers: headerCells, alignments: alignments, rows: rows)
    }

    private static func splitPipeRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") && !trimmed.hasSuffix("\\|") { trimmed.removeLast() }

        var cells: [String] = []
        var current = ""
        var inCode = false
        let chars = Array(trimmed)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\\" && i + 1 < chars.count && chars[i + 1] == "|" {
                current.append("|")
                i += 2
                continue
            }
            if ch == "`" {
                inCode.toggle()
                current.append(ch)
                i += 1
                continue
            }
            if ch == "|" && !inCode {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                i += 1
                continue
            }
            current.append(ch)
            i += 1
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func plainCellText(_ raw: String) -> String {
        let normalized = raw
            .replacingOccurrences(of: "<br/>", with: " ", options: .caseInsensitive)
            .replacingOccurrences(of: "<br />", with: " ", options: .caseInsensitive)
            .replacingOccurrences(of: "<br>", with: " ", options: .caseInsensitive)
        if let parsed = try? AttributedString(
            markdown: normalized,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return String(parsed.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return normalized.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func sanitizeTSVCell(_ cell: String) -> String {
        cell
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}

/// Lightweight table wrapper reusing `ChatCodeBlock`'s existing header typography and `.pressless`
/// action styling (zero custom card borders or invented colors) to offer Expand & Copy TSV.
struct ChatMarkdownTableBlock<Content: View>: View {
    let tableData: ChatMarkdownTableData?
    var nonInteractive = false
    @ViewBuilder let content: () -> Content

    @State private var copiedTSV = false
    @State private var copyHovered = false
    @State private var expandHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !nonInteractive, let tableData {
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Image(mingCute: "rectangle.split.3x1", size: 12)
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                        Text("\(tableData.headers.count) × \(tableData.rows.count)")
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 4) {
                        Button {
                            copiedTSV = MessageClipboard.copy(tableData.tsvString)
                        } label: {
                            HStack(spacing: 4) {
                                Image(mingCute: copiedTSV ? "checkmark" : "copy", size: 12)
                                Text(copiedTSV ? L10n.text("已复制") : CaptureMermaidCopy.copyTSV)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(copyHovered || copiedTSV ? ThemeColor.kText : ThemeColor.kTextSubtle)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background {
                                if copyHovered {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(ThemeColor.kInteractionHover)
                                }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.pressless)
                        .onHover { copyHovered = $0 }
                        .help(CaptureMermaidCopy.copyTSV)

                        Button {
                            let label = tableData.headers.prefix(2).filter { !$0.isEmpty }.joined(separator: " · ")
                            ContentPreviewWindow.shared.showTable(
                                headers: tableData.headers,
                                alignments: tableData.alignments,
                                rows: tableData.rows,
                                tsv: tableData.tsvString,
                                label: label.isEmpty ? CaptureMermaidCopy.tablePreviewTitle : label
                            )
                        } label: {
                            HStack(spacing: 4) {
                                Image(mingCute: "arrow.up.left.and.arrow.down.right", size: 12)
                                Text(CaptureMermaidCopy.expandTable)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(expandHovered ? ThemeColor.kText : ThemeColor.kTextSubtle)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background {
                                if expandHovered {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(ThemeColor.kInteractionHover)
                                }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.pressless)
                        .onHover { expandHovered = $0 }
                        .help(CaptureMermaidCopy.expandTable)
                    }
                }
                .task(id: copiedTSV) {
                    guard copiedTSV else { return }
                    try? await Task.sleep(for: .milliseconds(800))
                    copiedTSV = false
                }
            }

            ChatMarkdownTable(nonInteractive: nonInteractive, content: content)
        }
    }
}

struct ChatMarkdownTable<Content: View>: View {
    var nonInteractive = false
    @ViewBuilder let content: () -> Content
    @State private var fadeState = ChatTableScrollFadeState()
    @State private var contentFrame: CGRect = .zero
    @State private var indicatorTarget = ScrollIndicatorTarget()

    var body: some View {
        if nonInteractive {
            ViewThatFits(in: .horizontal) {
                content()
                    .fixedSize(horizontal: true, vertical: true)
                content()
                    .fixedSize(horizontal: true, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
                    .mask(
                        HStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 32)
                        }
                    )
            }
        } else {
            ViewThatFits(in: .horizontal) {
                content()
                    .fixedSize(horizontal: true, vertical: true)
                ScrollView(.horizontal) {
                    content()
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: {
                            if abs(contentFrame.minX - $0.minX) > 0.5 || abs(contentFrame.width - $0.width) > 0.5
                                || abs(contentFrame.height - $0.height) > 0.5 { contentFrame = $0 }
                        }
                        .background {
                            ChatTableScrollObserver { updated in
                                fadeState.update(updated)
                            }
                        }
                        .background(ScrollIndicatorProbe(target: indicatorTarget))
                }
                .scrollIndicators(.never)
                .mask {
                    ChatTableScrollFadeMask(state: fadeState)
                }
                .overlay {
                    GeometryReader { viewport in
                        let size = viewport.size
                        let total = contentFrame.width
                        if ScrollIndicatorStyle.isScrollable(viewport: size.width, total: total) {
                            FadingScrollIndicator(offset: -contentFrame.minX, viewport: size.width,
                                                  total: total, axis: .horizontal, target: indicatorTarget)
                                .frame(width: size.width, height: size.height)
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
        }
    }
}

@MainActor
private final class ChatTableScrollMonitor {
    static let shared = ChatTableScrollMonitor()
    private struct Entry { weak var observer: ChatTableScrollObserver.ObserverView? }
    private var entries: [Entry] = []
    private weak var activeObserver: ChatTableScrollObserver.ObserverView?
    nonisolated(unsafe) private var monitor: Any?

    func register(_ observer: ChatTableScrollObserver.ObserverView) {
        entries.removeAll { $0.observer == nil || $0.observer === observer }
        entries.append(Entry(observer: observer))
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                let consumed = MainActor.assumeIsolated {
                    self?.handle(event) ?? false
                }
                return consumed ? nil : event
            }
        }
    }

    func unregister(_ observer: ChatTableScrollObserver.ObserverView) {
        entries.removeAll { $0.observer == nil || $0.observer === observer }
        if activeObserver === observer { activeObserver = nil }
        if entries.isEmpty, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        entries.removeAll { $0.observer == nil }
        if entries.isEmpty {
            activeObserver = nil
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            return false
        }
        guard let window = event.window else { return false }
        if let activeObserver, activeObserver.window === window, activeObserver.isTrackingHorizontal {
            let consumed = activeObserver.consumeScrollEvent(event)
            if !activeObserver.isTrackingHorizontal { self.activeObserver = nil }
            if consumed { return true }
        }
        let location = event.locationInWindow
        let hasCandidateInBounds = entries.contains { entry in
            guard let observer = entry.observer, observer.window === window,
                  let scroll = observer.enclosingScrollView else { return false }
            return scroll.convert(scroll.bounds, to: nil).contains(location)
        }
        guard hasCandidateInBounds,
              let hitView = window.contentView?.hitTest(location) else {
            return false
        }
        for entry in entries {
            guard let observer = entry.observer, observer.window === window,
                  let scroll = observer.enclosingScrollView,
                  hitView.isDescendant(of: scroll) else { continue }
            let consumed = observer.consumeScrollEvent(event, hitView: hitView)
            activeObserver = observer.isTrackingHorizontal ? observer : nil
            return consumed
        }
        return false
    }
}

/// Observes the enclosing horizontal ScrollView so edge fades track overflow and horizontal gestures stay vertically steady.
struct ChatTableScrollObserver: NSViewRepresentable {
    var onChange: (ChatTableScrollFade) -> Void

    func makeNSView(context: Context) -> ObserverView { ObserverView() }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.onChange = onChange
        if view.needsInitialAttach { view.scheduleUpdate() }
    }

    final class ObserverView: NSView {
        var onChange: ((ChatTableScrollFade) -> Void)?
        private weak var observedScroll: NSScrollView?
        private weak var observedDocument: NSView?
        private var updateScheduled = false
        private var axisLock = ChatTableScrollAxisLock()
        private var passingThroughVertical = false

        var needsInitialAttach: Bool { observedScroll == nil }
        var isTrackingHorizontal: Bool { axisLock.isTrackingHorizontal }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stopScrollMonitor() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { ChatTableScrollMonitor.shared.register(self) }
            else { stopScrollMonitor() }
            scheduleUpdate()
        }

        override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); scheduleUpdate() }
        override func layout() { super.layout(); scheduleUpdate() }

        private func stopScrollMonitor() {
            ChatTableScrollMonitor.shared.unregister(self)
            NotificationCenter.default.removeObserver(self)
            observedScroll = nil
            observedDocument = nil
            axisLock.reset()
            passingThroughVertical = false
        }

        /// Strips unintentional vertical wobble during locked horizontal table scrolling so the outer transcript stays still.
        func consumeScrollEvent(_ event: NSEvent, hitView overrideHitView: NSView? = nil) -> Bool {
            guard let scroll = enclosingScrollView,
                  let document = scroll.documentView else {
                axisLock.reset()
                passingThroughVertical = false
                return false
            }
            if overrideHitView == nil {
                guard let window, event.window === window else { return false }
            }
            let startsNewGesture = event.phase.contains(.mayBegin)
                || event.phase.contains(.began)
                || (event.phase.isEmpty && event.momentumPhase.isEmpty)
            if startsNewGesture || (!axisLock.isTrackingHorizontal && !passingThroughVertical) {
                let target = overrideHitView ?? window?.contentView?.hitTest(event.locationInWindow)
                guard let target, target.isDescendant(of: scroll) else {
                    if startsNewGesture {
                        axisLock.reset()
                        passingThroughVertical = false
                    }
                    return false
                }
            }
            if document.bounds.width <= scroll.documentVisibleRect.width + 0.5 {
                axisLock.reset()
                guard let outer = scroll.enclosingScrollView,
                      abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) || abs(event.deltaY) > abs(event.deltaX) else {
                    return false
                }
                outer.scrollWheel(with: event)
                return true
            }
            let decision = axisLock.evaluate(
                dx: event.scrollingDeltaX,
                dy: event.scrollingDeltaY,
                phase: event.phase,
                momentumPhase: event.momentumPhase
            )
            if decision == .passThrough {
                if let outer = scroll.enclosingScrollView,
                   (event.scrollingDeltaY != 0 || event.deltaY != 0 || passingThroughVertical) {
                    if event.phase.contains(.ended) || event.phase.contains(.cancelled) || event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                        passingThroughVertical = false
                    } else if event.scrollingDeltaY != 0 || event.deltaY != 0 {
                        passingThroughVertical = true
                    }
                    outer.scrollWheel(with: event)
                    return true
                }
                return false
            }
            passingThroughVertical = false
            guard event.scrollingDeltaY != 0 || event.deltaY != 0 else { return false }
            guard let horizontalOnly = Self.horizontalOnlyEvent(from: event) else { return false }
            scroll.scrollWheel(with: horizontalOnly)
            return true
        }

        static func horizontalOnlyEvent(from event: NSEvent) -> NSEvent? {
            guard let cgCopy = event.cgEvent?.copy() else { return nil }
            cgCopy.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
            cgCopy.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: 0)
            cgCopy.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
            return NSEvent(cgEvent: cgCopy)
        }

        func scheduleUpdate() {
            guard !updateScheduled else { return }
            updateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.updateScheduled = false
                self.updateFade()
            }
        }

        @objc private func scrollChanged(_ notification: Notification) { scheduleUpdate() }

        private func updateFade() {
            guard window != nil, let scroll = enclosingScrollView, let document = scroll.documentView else { return }
            if observedScroll !== scroll || observedDocument !== document {
                NotificationCenter.default.removeObserver(self)
                observedScroll = scroll
                observedDocument = document
                scroll.contentView.postsBoundsChangedNotifications = true
                scroll.contentView.postsFrameChangedNotifications = true
                document.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(scrollChanged(_:)),
                    name: NSView.boundsDidChangeNotification, object: scroll.contentView)
                NotificationCenter.default.addObserver(self, selector: #selector(scrollChanged(_:)),
                    name: NSView.frameDidChangeNotification, object: scroll.contentView)
                NotificationCenter.default.addObserver(self, selector: #selector(scrollChanged(_:)),
                    name: NSView.frameDidChangeNotification, object: document)
            }
            let visible = scroll.documentVisibleRect
            let content = document.bounds
            onChange?(ChatTableScrollFade.resolve(
                visibleMinX: visible.minX,
                visibleMaxX: visible.maxX,
                contentMinX: content.minX,
                contentMaxX: content.maxX
            ))
        }
    }
}

struct ChatTableCell: View {
    let configuration: TableCellConfiguration
    var compactQuote = false
    @Environment(\.chatTableRowCount) private var rowCount
    @Environment(\.chatTableColumnCount) private var columnCount
    @Environment(\.colorScheme) private var colorScheme

    private var isHeader: Bool { configuration.row == 0 }
    private var isLastRow: Bool { configuration.row >= rowCount - 1 }
    private var isLastColumn: Bool { configuration.column >= columnCount - 1 }

    private var dividerColor: Color {
        if isHeader {
            return colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.14)
        }
        return colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.07)
    }

    var body: some View {
        ChatInlineText(
            markdown: configuration.content.renderMarkdown(),
            weight: isHeader ? .medium : .regular,
            fontSize: compactQuote ? 12.5 : 14,
            nonInteractive: compactQuote
        )
            .markdownTextStyle {
                if isHeader { FontWeight(.medium) }
                BackgroundColor(nil)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, isLastColumn ? 0 : (compactQuote ? 14 : 24))
            .padding(.top, isHeader ? (compactQuote ? 1 : 2) : (compactQuote ? 5 : 10))
            .padding(.bottom, isLastRow && !isHeader ? (compactQuote ? 1 : 2) : (compactQuote ? 5 : 10))
            .overlay(alignment: .bottom) {
                if !isLastRow {
                    Rectangle().fill(dividerColor).frame(height: 1)
                }
            }
    }
}

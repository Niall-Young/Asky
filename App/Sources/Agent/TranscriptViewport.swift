import AppKit
import SwiftUI
import Contracts
import LocalStore
import Theme
import ToolService

private struct TranscriptViewportKey: EnvironmentKey {
    static let defaultValue: TranscriptViewport? = nil
}

extension EnvironmentValues {
    var transcriptViewport: TranscriptViewport? {
        get { self[TranscriptViewportKey.self] }
        set { self[TranscriptViewportKey.self] = newValue }
    }
}

@MainActor
final class TranscriptViewport {
    let revealHighlight = ReplyRevealHighlightState()
    let userMessageExpansion = UserMessageExpansion()
    enum AutoLoadDirection {
        case older
        case newer
    }

    private enum AnchorMode {
        case preservePosition
        case revealReply
    }

    private struct WeakAnchor {
        let id: NSUserInterfaceItemIdentifier
        /// For `.preservePosition`: last observed document Y (delta compensation preserves live scrolling).
        /// For `.revealReply`: desired top inset relative to the clip view.
        var referenceY: CGFloat
        weak var view: NSView?
    }

    private struct WeakView {
        weak var view: NSView?
    }

    private var markerRegistry: [NSUserInterfaceItemIdentifier: WeakView] = [:]

    func registerMarker(_ view: NSView, id: NSUserInterfaceItemIdentifier) {
        markerRegistry[id] = WeakView(view: view)
    }

    func unregisterMarker(_ view: NSView, id: NSUserInterfaceItemIdentifier) {
        if markerRegistry[id]?.view === view {
            markerRegistry.removeValue(forKey: id)
        }
    }

    func marker(for id: NSUserInterfaceItemIdentifier, in document: NSView) -> NSView? {
        if let view = markerRegistry[id]?.view, view.identifier == id, view.isDescendant(of: document) {
            return view
        }
        return nil
    }

    weak var scroll: NSScrollView?
    var readerMoved = true
    var followsLatestContent = false
    var isLiveScrolling = false

    var replyID: String?

    private var anchorMode: AnchorMode = .preservePosition
    private var readingAnchors: [WeakAnchor] = []
    private var anchorTask: Task<Void, Never>?
    private var animatingReply = false
    private var returningToBottom = false
    private var replyAnimationGeneration = 0
    private var returnToBottomGeneration = 0
    private var initialized = false
    private var isAligning = false
    private(set) var isRestoringPosition = false
    private(set) var isStagingPrepend = false
    private var preUpdateDocumentHeight: CGFloat?
    private var scrollGeneration = 0
    private var lastAutoLoadScrollGeneration = -1
    private var lastAutoLoadAt: TimeInterval = 0

    var isAnimatingReply: Bool { animatingReply }
    var isReturningToBottom: Bool { returningToBottom }
    var isRevealingReply: Bool { anchorMode == .revealReply && (!readingAnchors.isEmpty || animatingReply) }
    var isProgrammaticallyScrolling: Bool { animatingReply || returningToBottom || isRevealingReply }

    func cancelActiveAnimations() {
        replyAnimationGeneration &+= 1
        returnToBottomGeneration &+= 1
        animatingReply = false
        returningToBottom = false
    }

    func resumeFollowingAtBottom() {
        readerMoved = false
        followsLatestContent = true
        replyID = nil
    }
    var isScrollable: Bool {
        guard let scroll, let document = scroll.documentView else { return false }
        return document.bounds.height - scroll.contentView.bounds.height > 1
    }

    var shouldSyncPreserveOnBoundsChange: Bool {
        !animatingReply && anchorMode == .preservePosition && !readingAnchors.isEmpty
    }

    var canCheckAutoLoad: Bool {
        readerMoved && !followsLatestContent && !animatingReply && !returningToBottom && !isStagingPrepend
    }

    func noteScrollActivity() {
        scrollGeneration &+= 1
    }

    func beginAutoLoadIfAllowed(direction: AutoLoadDirection) -> Bool {
        guard canCheckAutoLoad else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastAutoLoadAt >= 0.25 else { return false }
        // Require a scroll movement since the previous auto-load so tiny pages cannot loop endlessly.
        if lastAutoLoadScrollGeneration == scrollGeneration {
            return false
        }
        lastAutoLoadAt = now
        lastAutoLoadScrollGeneration = scrollGeneration
        return true
    }

    func resetAutoLoadLatch() {
        lastAutoLoadScrollGeneration = -1
        lastAutoLoadAt = 0
    }

    func isNearAutoLoadEdge(_ direction: AutoLoadDirection, tolerance: CGFloat) -> Bool {
        guard let scroll, let document = scroll.documentView else { return false }
        let clipBounds = scroll.contentView.bounds
        let maxY = max(0, document.bounds.height - clipBounds.height)
        guard maxY > 1 else { return false }
        let currentY = clipBounds.minY
        switch direction {
        case .older:
            return currentY <= tolerance
        case .newer:
            return maxY - currentY <= tolerance
        }
    }

    func setStagingPrepend(_ active: Bool) {
        isStagingPrepend = active
        if !active {
            lastAutoLoadAt = ProcessInfo.processInfo.systemUptime
            if followsLatestContent && !readerMoved {
                readingAnchors = []
            }
        }
    }

    func prepareInitialAlignmentIfNeeded(replyID: String?) {
        guard !initialized else { return }
        initialized = true
        readerMoved = false
        followsLatestContent = true
        self.replyID = replyID
    }

    private func captureVisibleAnchors(in scroll: NSScrollView, document: NSView) -> [WeakAnchor] {
        func registered(prefixes: [String]) -> [NSView] {
            var stale: [NSUserInterfaceItemIdentifier] = []
            var matches: [NSView] = []
            for (id, entry) in markerRegistry {
                guard let view = entry.view else { stale.append(id); continue }
                guard view.isDescendant(of: document) else { continue }
                let raw = id.rawValue
                if prefixes.contains(where: { raw.hasPrefix($0) }) {
                    matches.append(view)
                }
            }
            for id in stale { markerRegistry.removeValue(forKey: id) }
            return matches
        }
        func collect(_ view: NSView, prefixes: [String]) -> [NSView] {
            if let raw = view.identifier?.rawValue, prefixes.contains(where: { raw.hasPrefix($0) }) {
                return [view]
            }
            return view.subviews.flatMap { collect($0, prefixes: prefixes) }
        }
        // An unmeasured group has no item marker yet. Include its outer
        // marker so a jump into estimated history anchors to the visible turn
        // instead of a previously rendered item several screens away.
        var markers = registered(prefixes: ["transcript-reply-", "transcript-item-", "transcript-group-"])
        if markers.isEmpty {
            markers = collect(document, prefixes: ["transcript-reply-", "transcript-item-"])
        }
        if markers.isEmpty {
            markers = collect(document, prefixes: ["transcript-group-"])
        }
        let clipBounds = scroll.contentView.bounds
        let baselineY = scroll.contentView.constrainBoundsRect(clipBounds).minY
        let visibleTop = baselineY + AgentLayout.headerHeight + 12
        let visibleBottom = baselineY + clipBounds.height
        let sorted: [(id: NSUserInterfaceItemIdentifier, view: NSView, rect: NSRect)] = markers.compactMap { view in
            guard let id = view.identifier else { return nil }
            let rect = scroll.contentView.convert(view.bounds, from: view)
            guard rect.height > 0.5 else { return nil }
            return (id, view, rect)
        }.sorted { lhs, rhs in
            if abs(lhs.rect.minY - rhs.rect.minY) > 0.5 { return lhs.rect.minY < rhs.rect.minY }
            return lhs.rect.maxY < rhs.rect.maxY
        }
        // Preserve item-level precision inside multi-bubble turns. Group markers
        // are only a fallback when the visible item has yet to materialize.
        let items = sorted.filter { !$0.id.rawValue.hasPrefix("transcript-group-") }
        let visible = items.contains { $0.rect.maxY > visibleTop && $0.rect.minY < visibleBottom } ? items : sorted
        let fullyStarted = visible.filter { $0.rect.minY >= visibleTop - 4 && $0.rect.minY < visibleBottom }
        var candidates = !fullyStarted.isEmpty
            ? fullyStarted
            : visible.filter { $0.rect.maxY > visibleTop && $0.rect.minY < visibleBottom }
        if candidates.isEmpty {
            candidates = sorted.filter { $0.rect.intersects(clipBounds) }
        }
        if candidates.isEmpty, let first = sorted.first {
            candidates = [first]
        }
        return candidates.prefix(4).map { WeakAnchor(id: $0.id, referenceY: $0.rect.minY, view: $0.view) }
    }

    private func hasActiveVisiblePreserveAnchor(in scroll: NSScrollView, document: NSView) -> Bool {
        guard anchorMode == .preservePosition,
              !readingAnchors.isEmpty,
              let (_, marker) = resolveAnchorView(in: document) else {
            return false
        }
        let rect = scroll.contentView.convert(marker.bounds, from: marker)
        guard rect.height > 0.5 else { return false }
        let clipBounds = scroll.contentView.bounds
        let baselineY = scroll.contentView.constrainBoundsRect(clipBounds).minY
        let visibleTop = baselineY + AgentLayout.headerHeight + 12
        let visibleBottom = baselineY + clipBounds.height
        return rect.maxY > visibleTop && rect.minY < visibleBottom
    }

    func preserveReadingPosition(_ update: () -> Void) {
        guard let scroll, let document = scroll.documentView else { update(); return }
        followsLatestContent = false
        readerMoved = true
        cancelReadingAnchor()
        anchorMode = .preservePosition
        preUpdateDocumentHeight = document.bounds.height
        readingAnchors = captureVisibleAnchors(in: scroll, document: document)
        update()
        anchorTask = Task { @MainActor [weak self] in
            var lastHeight = self?.scroll?.documentView?.bounds.height ?? 0
            var heightChanged = false
            var settledPasses = 0
            for _ in 0..<80 {
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                if self.readingAnchors.isEmpty { return }
                if self.isStagingPrepend {
                    settledPasses = 0
                    continue
                }
                self.restoreReadingPosition(layoutIfNeeded: true)
                let currentHeight = self.scroll?.documentView?.bounds.height ?? lastHeight
                if let pre = self.preUpdateDocumentHeight, abs(currentHeight - pre) > 0.5 {
                    heightChanged = true
                }
                if abs(currentHeight - lastHeight) <= 0.5 {
                    settledPasses += 1
                    if settledPasses >= (heightChanged ? 5 : 10) { break }
                } else {
                    settledPasses = 0
                }
                lastHeight = currentHeight
            }
            if let self, !self.isStagingPrepend {
                self.readingAnchors = []
                self.preUpdateDocumentHeight = nil
            }
        }
    }

    /// Re-captures current visible item coordinates before a staged batch inserts more content above.
    func prepareForStagedBatch() {
        guard let scroll, let document = scroll.documentView else { return }
        anchorMode = .preservePosition
        readingAnchors = captureVisibleAnchors(in: scroll, document: document)
    }

    /// Classifies where a message currently sits relative to the visible scroll viewport in O(1).
    func placementRelativeToViewport(messageID: String?) -> TranscriptCardPlacement {
        guard let messageID, let scroll, let document = scroll.documentView else { return .visible }
        let key = NSUserInterfaceItemIdentifier("transcript-reply-" + messageID)
        guard let view = marker(for: key, in: document) else { return .visible }
        let rect = scroll.contentView.convert(view.bounds, from: view)
        guard rect.height > 0.5 else { return .visible }
        let clipBounds = scroll.contentView.bounds
        let baselineY = scroll.contentView.constrainBoundsRect(clipBounds).minY
        let visibleTop = baselineY + AgentLayout.headerHeight + 12
        let visibleBottom = baselineY + clipBounds.height
        if rect.maxY <= visibleTop + 8 { return .above }
        if rect.minY >= visibleBottom { return .below }
        return .visible
    }

    /// Preserves the reader's current visible bubble across an asynchronous layout change
    /// (such as a link card finishing its fetch or a collapsed offscreen group re-expanding)
    /// without detaching bottom-following or interrupting active programmatic/prepend anchors.
    func preserveReadingPositionForAsyncLayoutChange(_ update: () -> Void) {
        let activelyFollowingBottom = followsLatestContent && !readerMoved && (isNearBottom || replyID != nil)
        guard !activelyFollowingBottom, !isProgrammaticallyScrolling, !isStagingPrepend,
              let scroll, let document = scroll.documentView else {
            update()
            return
        }
        if anchorMode == .preservePosition, !readingAnchors.isEmpty {
            restoreReadingPosition(layoutIfNeeded: true)
        }
        anchorTask?.cancel()
        anchorTask = nil
        anchorMode = .preservePosition
        if preUpdateDocumentHeight == nil {
            preUpdateDocumentHeight = document.bounds.height
        }
        if !hasActiveVisiblePreserveAnchor(in: scroll, document: document) {
            readingAnchors = captureVisibleAnchors(in: scroll, document: document)
        }
        update()
        guard !readingAnchors.isEmpty else {
            preUpdateDocumentHeight = nil
            return
        }
        restoreReadingPosition(layoutIfNeeded: false)
        anchorTask = Task { @MainActor [weak self] in
            var lastHeight = self?.scroll?.documentView?.bounds.height ?? 0
            var heightChanged = false
            var settledPasses = 0
            for _ in 0..<24 {
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                if self.readingAnchors.isEmpty || self.isStagingPrepend { return }
                self.restoreReadingPosition(layoutIfNeeded: true)
                let currentHeight = self.scroll?.documentView?.bounds.height ?? lastHeight
                if let pre = self.preUpdateDocumentHeight, abs(currentHeight - pre) > 0.5 {
                    heightChanged = true
                }
                if abs(currentHeight - lastHeight) <= 0.5 {
                    settledPasses += 1
                    if settledPasses >= (heightChanged ? 4 : 10) { break }
                } else {
                    settledPasses = 0
                }
                lastHeight = currentHeight
            }
            if let self, !self.isStagingPrepend, self.anchorMode == .preservePosition {
                self.readingAnchors = []
                self.preUpdateDocumentHeight = nil
            }
        }
    }

    func revealReply(_ targetID: String, fallbackMessageID: String? = nil, reduceMotion: Bool) {
        cancelReadingAnchor()
        revealHighlight.clear()
        followsLatestContent = false
        readerMoved = true
        isLiveScrolling = false
        anchorMode = .revealReply
        // The marker is on the bubble or card, so subtract the bubble inset as well.
        let primaryAnchor = WeakAnchor(
            id: NSUserInterfaceItemIdentifier("transcript-reply-" + targetID),
            referenceY: AgentLayout.headerHeight + 12 + AgentLayout.messageVerticalInset,
            view: nil
        )
        if let fallbackMessageID, fallbackMessageID != targetID {
            readingAnchors = [
                primaryAnchor,
                WeakAnchor(
                    id: NSUserInterfaceItemIdentifier("transcript-reply-" + fallbackMessageID),
                    referenceY: AgentLayout.headerHeight + 12 + AgentLayout.messageVerticalInset,
                    view: nil
                )
            ]
        } else {
            readingAnchors = [primaryAnchor]
        }
        animatingReply = !reduceMotion
        anchorTask = Task { @MainActor [weak self] in
            // Let a newly loaded history page settle before measuring the destination.
            do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            if !reduceMotion {
                await self.animateScroll { self.revealOrigin(layoutIfNeeded: true)?.y }
            }
            guard !Task.isCancelled else { return }
            self.animatingReply = false
            self.restoreReadingPosition(layoutIfNeeded: true)
            let highlightID: String
            if let document = self.scroll?.documentView,
               let (index, _) = self.resolveAnchorView(in: document),
               index < self.readingAnchors.count {
                let raw = self.readingAnchors[index].id.rawValue
                highlightID = raw.hasPrefix("transcript-reply-")
                    ? String(raw.dropFirst("transcript-reply-".count))
                    : targetID
            } else {
                highlightID = targetID
            }
            self.revealHighlight.trigger(messageID: highlightID)
            for _ in 0..<30 {
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                self.restoreReadingPosition(layoutIfNeeded: true)
            }
            self.readingAnchors = []
        }
    }

    func cancelReadingAnchor() {
        anchorTask?.cancel()
        anchorTask = nil
        readingAnchors = []
        animatingReply = false
        preUpdateDocumentHeight = nil
    }

    /// Cancels reveal animations immediately; delta-based preserve anchors coexist with live scrolling.
    func handleScrollPhaseChange(isTrackingOnly: Bool) {
        if anchorMode == .revealReply {
            cancelReadingAnchor()
        }
    }

    func handleUserLiveScrollBegan() {
        isLiveScrolling = true
        noteScrollActivity()
        if anchorMode == .revealReply {
            cancelReadingAnchor()
        }
    }

    func handleUserLiveScrollEnded() {
        isLiveScrolling = false
    }

    func restoreReadingPosition(layoutIfNeeded: Bool = true) {
        guard !animatingReply, !isRestoringPosition, !readingAnchors.isEmpty, let scroll, let document = scroll.documentView else { return }
        isRestoringPosition = true
        defer { isRestoringPosition = false }
        if layoutIfNeeded { document.layoutSubtreeIfNeeded() }

        switch anchorMode {
        case .revealReply:
            guard let origin = revealOrigin(layoutIfNeeded: false) else { return }
            if abs(scroll.contentView.bounds.minY - origin.y) > 0.5 {
                scroll.contentView.scroll(to: origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        case .preservePosition:
            guard let (index, marker) = resolveAnchorView(in: document) else { return }
            let newDocumentY = scroll.contentView.convert(marker.bounds, from: marker).minY
            let deltaY = newDocumentY - readingAnchors[index].referenceY
            guard abs(deltaY) > 0.5 else { return }
            for i in readingAnchors.indices {
                if i == index {
                    readingAnchors[i].referenceY = newDocumentY
                } else if let other = readingAnchors[i].view,
                          other.identifier == readingAnchors[i].id,
                          other.isDescendant(of: document) {
                    readingAnchors[i].referenceY = scroll.contentView.convert(other.bounds, from: other).minY
                } else {
                    readingAnchors[i].referenceY += deltaY
                }
            }
            var bounds = scroll.contentView.bounds
            // Absorb top rubber-band overscroll on upward prepends while preserving any live user delta.
            let baseY = deltaY > 0 ? max(0, bounds.minY) : bounds.minY
            bounds.origin.y = baseY + deltaY
            let origin = scroll.contentView.constrainBoundsRect(bounds).origin
            if abs(scroll.contentView.bounds.minY - origin.y) > 0.5 {
                scroll.contentView.scroll(to: origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
    }

    private func resolveAnchorView(in document: NSView) -> (Int, NSView)? {
        for (index, anchor) in readingAnchors.enumerated() {
            if let marker = anchor.view, marker.identifier == anchor.id, marker.isDescendant(of: document) {
                return (index, marker)
            }
            if let registered = marker(for: anchor.id, in: document) {
                readingAnchors[index].view = registered
                return (index, registered)
            }
        }
        let targetIDs = Set(readingAnchors.map(\.id))
        var found: [NSUserInterfaceItemIdentifier: NSView] = [:]
        func collect(_ view: NSView) {
            if let id = view.identifier, targetIDs.contains(id) {
                found[id] = view
                if found.count == targetIDs.count { return }
            }
            for child in view.subviews {
                collect(child)
                if found.count == targetIDs.count { return }
            }
        }
        collect(document)
        guard let index = readingAnchors.firstIndex(where: { found[$0.id] != nil }),
              let marker = found[readingAnchors[index].id] else { return nil }
        readingAnchors[index].view = marker
        return (index, marker)
    }

    private func revealOrigin(layoutIfNeeded: Bool) -> NSPoint? {
        guard !readingAnchors.isEmpty, let scroll, let document = scroll.documentView else { return nil }
        if layoutIfNeeded { document.layoutSubtreeIfNeeded() }
        guard let (index, marker) = resolveAnchorView(in: document) else { return nil }
        var bounds = scroll.contentView.bounds
        bounds.origin.y = scroll.contentView.convert(marker.bounds, from: marker).minY - readingAnchors[index].referenceY
        return scroll.contentView.constrainBoundsRect(bounds).origin
    }

    private func latestAlignmentTargetY(layoutIfNeeded: Bool) -> CGFloat? {
        guard let scroll, let document = scroll.documentView else { return nil }
        if layoutIfNeeded { document.layoutSubtreeIfNeeded() }
        guard let bottomY else { return nil }
        var bounds = scroll.contentView.bounds
        bounds.origin.y = bottomY
        if let replyID {
            let replyKey = NSUserInterfaceItemIdentifier("transcript-reply-" + replyID)
            func findReply(_ view: NSView) -> NSView? {
                if view.identifier == replyKey { return view }
                return view.subviews.compactMap(findReply).first
            }
            // Wait for the completed bubble to replace the typing indicator before moving.
            guard let reply = marker(for: replyKey, in: document) ?? findReply(document) else { return nil }
            let rect = scroll.contentView.convert(reply.bounds, from: reply)
            guard rect.height > 0.5 else { return nil }
            let topInset = AgentLayout.headerHeight + 12 + AgentLayout.messageVerticalInset
            let replyStart = document.isFlipped
                ? rect.minY - topInset
                : rect.maxY + topInset - bounds.height
            // Follow ordinary messages to the bottom, but never scroll past an unread reply's start.
            bounds.origin.y = document.isFlipped ? min(bottomY, replyStart) : max(bottomY, replyStart)
        }
        return scroll.contentView.constrainBoundsRect(bounds).origin.y
    }

    func alignLatestContent(layoutIfNeeded: Bool = true) -> Bool {
        guard !isAligning else { return true }
        guard let scroll else { return false }
        isAligning = true
        defer { isAligning = false }
        guard let targetY = latestAlignmentTargetY(layoutIfNeeded: layoutIfNeeded) else { return false }
        let origin = NSPoint(x: scroll.contentView.bounds.minX, y: targetY)
        if abs(scroll.contentView.bounds.minY - origin.y) > 0.5 {
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        return true
    }

    func smoothAlignLatestContent(replyID: String?, reduceMotion: Bool) -> Task<Void, Never> {
        if reduceMotion {
            return alignTranscriptContent(viewport: self, replyID: replyID)
        }
        cancelReadingAnchor()
        self.replyID = replyID
        followsLatestContent = true
        replyAnimationGeneration &+= 1
        let generation = replyAnimationGeneration
        animatingReply = true
        return Task { @MainActor in
            defer {
                if self.replyAnimationGeneration == generation {
                    self.animatingReply = false
                }
            }
            // Wait for the newly inserted bubble and reply marker to lay out before gliding.
            var resolvedTargetY: CGFloat?
            for _ in 0..<30 {
                guard !Task.isCancelled, !self.readerMoved else { return }
                if let y = self.latestAlignmentTargetY(layoutIfNeeded: true) {
                    resolvedTargetY = y
                    break
                }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
            guard !Task.isCancelled, !self.readerMoved, let scroll = self.scroll, let resolvedTargetY else { return }
            if abs(scroll.contentView.bounds.minY - resolvedTargetY) > 1 {
                await self.animateScroll {
                    self.latestAlignmentTargetY(layoutIfNeeded: false)
                }
            }
            // Settle any trailing native Markdown measurement and spring entrance passes cleanly.
            var lastDocHeight: CGFloat = -1
            var lastClipY: CGFloat = -1
            var settledPasses = 0
            for _ in 0..<24 {
                guard !Task.isCancelled, !self.readerMoved else { return }
                let aligned = self.shouldSyncPreserveOnBoundsChange ? false : self.alignLatestContent()
                if aligned, !self.isStagingPrepend,
                   let doc = scroll.documentView {
                    let h = doc.bounds.height
                    let y = scroll.contentView.bounds.minY
                    if abs(h - lastDocHeight) <= 0.5 && abs(y - lastClipY) <= 0.5 {
                        settledPasses += 1
                        if settledPasses >= 5 { return }
                    } else {
                        settledPasses = 0
                    }
                    lastDocHeight = h
                    lastClipY = y
                } else {
                    settledPasses = 0
                }
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
            }
        }
    }

    private var bottomY: CGFloat? {
        guard let scroll, let document = scroll.documentView else { return nil }
        let bounds = scroll.contentView.convert(document.bounds, from: document)
        return document.isFlipped
            ? max(bounds.minY, bounds.maxY - scroll.contentView.bounds.height)
            : bounds.minY
    }

    var isAtBottom: Bool {
        guard let scroll, let bottomY else { return false }
        return abs(scroll.contentView.bounds.minY - bottomY) <= 1
    }

    var isNearBottom: Bool {
        guard let scroll, let document = scroll.documentView, let bottomY else { return false }
        let currentY = scroll.contentView.bounds.minY
        return document.isFlipped ? (bottomY - currentY <= 4) : (currentY - bottomY <= 4)
    }

    func returnToBottom(reduceMotion: Bool, resumeFollowing: Bool = false) -> Task<Void, Never> {
        cancelReadingAnchor()
        readerMoved = true
        isLiveScrolling = false
        followsLatestContent = false
        returnToBottomGeneration &+= 1
        let generation = returnToBottomGeneration
        returningToBottom = true
        return Task { @MainActor in
            defer {
                if self.returnToBottomGeneration == generation {
                    self.returningToBottom = false
                }
            }
            guard !Task.isCancelled, let scroll else { return }
            scroll.layoutSubtreeIfNeeded()
            scroll.documentView?.layoutSubtreeIfNeeded()
            if !reduceMotion {
                await animateScroll { self.bottomY }
            }
            // A newly loaded page can finish measuring its rich text after the animation.
            var settledPasses = 0
            for _ in 0..<12 {
                guard !Task.isCancelled, let bottomY else { return }
                if !isAtBottom {
                    scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: bottomY))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                settledPasses = isAtBottom ? settledPasses + 1 : 0
                if settledPasses >= 3 { break }
            }
            if resumeFollowing, !Task.isCancelled, self.returnToBottomGeneration == generation, isNearBottom {
                resumeFollowingAtBottom()
            }
        }
    }

    private func animateScroll(to destinationY: () -> CGFloat?) async {
        guard let scroll else { return }
        let start = scroll.contentView.bounds.origin
        let startedAt = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled, let targetY = destinationY() {
            let progress = min(1, (ProcessInfo.processInfo.systemUptime - startedAt) / 0.22)
            let eased = 1 - pow(1 - progress, 3)
            let origin = NSPoint(x: start.x, y: start.y + (targetY - start.y) * eased)
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
            if progress >= 1 { return }
            do { try await Task.sleep(for: .milliseconds(8)) } catch { return }
        }
    }
}

private struct TranscriptGroupCollapseObserver: View {
    @Environment(\.transcriptScrollActivity) private var scrollActivity
    let hasPendingWork: @MainActor () -> Bool
    let onCollapse: () -> Void

    var body: some View {
        Color.clear
            .task(id: scrollActivity?.isScrolling == true) {
                guard scrollActivity?.isScrolling != true else { return }
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                if hasPendingWork() {
                    // Wait briefly for in-flight link cards to finish so the frozen spacer height
                    // includes the card instead of expanding later when scrolled back near the viewport.
                    for _ in 0..<12 {
                        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                        guard scrollActivity?.isScrolling != true else { return }
                        if !hasPendingWork() { break }
                    }
                }
                if scrollActivity?.isScrolling != true {
                    onCollapse()
                }
            }
    }
}

private struct TranscriptGroupPlacement: Equatable, Sendable {
    /// 0 loads content, 1 keeps nearby groups mounted, 2 allows idle eviction.
    var zone: Int
    var width: CGFloat
}

/// Keeps the transcript one SwiftUI tree (so insertions, typing-bubble morphs and height
/// changes animate) while groups far outside the viewport collapse to a spacer of their
/// last measured height. Their native text views, tracking areas and geometry effects
/// then stop participating in every scroll frame. Group position markers stay outside.
struct TranscriptGroupWindow<Content: View>: View {
    let pinned: Bool
    let estimatedHeight: CGFloat?
    let selection: ChatSelectionGroup
    let links: () -> [URL]
    @ViewBuilder let content: () -> Content
    @Environment(\.transcriptViewport) private var viewport
    @State private var placement = TranscriptGroupPlacement(zone: 0, width: 0)
    @State private var near = false
    @State private var measured: CGSize?
    /// Native Markdown settles its height asynchronously; never freeze a provisional height.
    @State private var settled = false

    private var hasPendingLinkCards: Bool {
        links().contains { !ChatLinkCard.isLayoutSettled(for: $0) }
    }

    var body: some View {
        Group {
            if !pinned, !near, measured == nil, let estimatedHeight {
                Color.clear.frame(maxWidth: .infinity).frame(height: estimatedHeight)
            } else if !pinned, !near, settled, let measured, abs(measured.width - placement.width) <= 0.5 {
                Color.clear.frame(maxWidth: .infinity).frame(height: measured.height)
            } else {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { measured = $0; settled = false }
                    .task(id: measured) {
                        do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                        while hasPendingLinkCards {
                            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                        }
                        settled = true
                    }
            }
        }
        .onGeometryChange(for: TranscriptGroupPlacement.self) { proxy in
            let frame = proxy.frame(in: .local)
            guard let viewport = proxy.bounds(of: .scrollView) else {
                return TranscriptGroupPlacement(zone: 0, width: frame.width)
            }
            // Prepare the approaching edge and retain a larger region for reverse scrolling.
            let prefetchMargin = min(120, viewport.height * 0.15)
            let keepMargin = max(2400, viewport.height * 4)
            let zone = frame.intersects(viewport.insetBy(dx: 0, dy: -prefetchMargin)) ? 0
                : frame.intersects(viewport.insetBy(dx: 0, dy: -keepMargin)) ? 1 : 2
            return TranscriptGroupPlacement(zone: zone, width: frame.width)
        } action: { value in
            placement = value
            if value.zone == 0, !near {
                if let viewport, !pinned, !viewport.shouldSyncPreserveOnBoundsChange {
                    viewport.preserveReadingPositionForAsyncLayoutChange { near = true }
                } else {
                    near = true
                }
            }
        }
        // Only observe scroll activity for groups that are actually far away and still expanded,
        // so starting/stopping a scroll never invalidates visible or already-collapsed groups.
        .background {
            if !pinned, near, placement.zone == 2 {
                TranscriptGroupCollapseObserver(
                    hasPendingWork: { hasPendingLinkCards },
                    onCollapse: {
                        if placement.zone == 2, selection.selectedText.isEmpty { near = false }
                    }
                )
            }
        }
    }
}

final class TranscriptMarkerNSView: NSView {
    weak var viewport: TranscriptViewport?
    private var registeredID: NSUserInterfaceItemIdentifier?

    func configure(id: NSUserInterfaceItemIdentifier, viewport: TranscriptViewport?) {
        if let old = registeredID, old != id || self.viewport !== viewport {
            self.viewport?.unregisterMarker(self, id: old)
            registeredID = nil
        }
        identifier = id
        self.viewport = viewport
        if window != nil {
            viewport?.registerMarker(self, id: id)
            registeredID = id
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, let id = identifier {
            viewport?.registerMarker(self, id: id)
            registeredID = id
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, let old = registeredID {
            viewport?.unregisterMarker(self, id: old)
            registeredID = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }
}

struct TranscriptPositionMarker: NSViewRepresentable {
    let prefix: String
    let id: String
    @Environment(\.transcriptViewport) private var viewport
    func makeNSView(context: Context) -> TranscriptMarkerNSView {
        let view = TranscriptMarkerNSView()
        view.configure(id: NSUserInterfaceItemIdentifier(prefix + id), viewport: viewport)
        return view
    }
    func updateNSView(_ view: TranscriptMarkerNSView, context: Context) {
        view.configure(id: NSUserInterfaceItemIdentifier(prefix + id), viewport: viewport)
    }
}

@MainActor
func alignTranscriptContent(viewport: TranscriptViewport, replyID: String?) -> Task<Void, Never> {
    viewport.cancelReadingAnchor()
    viewport.replyID = replyID
    viewport.followsLatestContent = true
    _ = viewport.alignLatestContent()
    return Task { @MainActor in
        // Let native Markdown and any staged initial batches settle before choosing bottom or reply start.
        var lastDocHeight: CGFloat = -1
        var lastClipY: CGFloat = -1
        var settledPasses = 0
        for _ in 0..<30 {
            guard !Task.isCancelled, !viewport.readerMoved else { return }
            let aligned = viewport.shouldSyncPreserveOnBoundsChange ? false : viewport.alignLatestContent()
            if aligned, !viewport.isStagingPrepend,
               let scroll = viewport.scroll, let doc = scroll.documentView {
                let h = doc.bounds.height
                let y = scroll.contentView.bounds.minY
                if abs(h - lastDocHeight) <= 0.5 && abs(y - lastClipY) <= 0.5 {
                    settledPasses += 1
                    if settledPasses >= 4 { return }
                } else {
                    settledPasses = 0
                }
                lastDocHeight = h
                lastClipY = y
            } else {
                settledPasses = 0
            }
            do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
        }
    }
}

/// Scroll position changes on every wheel tick; keep it out of the transcript view's state so
/// only the return-to-bottom button re-renders, not the scroll content.
@MainActor @Observable
final class TranscriptBottomState {
    var isAtBottom = true
    func update(_ value: Bool) { if isAtBottom != value { isAtBottom = value } }
}

struct TranscriptReturnToBottomOverlay: View {
    let bottomState: TranscriptBottomState
    let composerCompact: ComposerCompactState
    let hasNewer: Bool
    let bottomInset: CGFloat
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visualBottomInset: CGFloat {
        composerCompact.isCompact ? AgentLayout.compactComposerOuterHeight : bottomInset
    }

    var body: some View {
        if !bottomState.isAtBottom || hasNewer {
            Button(action: action) {
                Image(mingCute: "arrow.up", size: 20)
                    .rotationEffect(.degrees(180))
                    .frame(width: DSAISizing.returnToBottom, height: DSAISizing.returnToBottom)
            }
            .buttonStyle(TranscriptReturnButtonStyle(colorScheme: colorScheme))
            .accessibilityLabel(NSLocalizedString("回到底部", comment: ""))
            .help(NSLocalizedString("回到底部", comment: ""))
            .padding(.bottom, visualBottomInset + 8)
            .animation(
                ComposerMorphMotion.animation(isCompact: composerCompact.isCompact, reduceMotion: reduceMotion),
                value: composerCompact.isCompact
            )
            .animation(
                ComposerMorphMotion.heightAnimation(reduceMotion: reduceMotion),
                value: bottomInset
            )
        }
    }
}

/// AppKit bounds notifications cover wheel events and programmatic scrolling on all supported systems.
struct TranscriptPosition: NSViewRepresentable {
    let viewport: TranscriptViewport
    let scrollActivity: TranscriptScrollActivity
    let initialReplyID: String?
    var detectsScrollWheel = false
    var onChange: (Bool) -> Void
    var onUserScroll: () -> Void
    var onUserScrollEnded: () -> Void = {}
    var onNearTop: () -> Void
    var onNearBottom: () -> Void
    func makeNSView(context: Context) -> ObserverView { ObserverView() }
    func updateNSView(_ view: ObserverView, context: Context) {
        view.onChange = onChange
        view.onUserScroll = onUserScroll
        view.onUserScrollEnded = onUserScrollEnded
        view.onNearTop = onNearTop
        view.onNearBottom = onNearBottom
        view.viewport = viewport
        view.scrollActivity = scrollActivity
        view.initialReplyID = initialReplyID
        view.detectsScrollWheel = detectsScrollWheel
        view.attachAndSync(layoutIfNeeded: false)
        view.scheduleUpdate()
    }

    final class ObserverView: NSView {
        private static let autoLoadThreshold: CGFloat = 72
        var onChange: ((Bool) -> Void)?
        var onUserScroll: (() -> Void)?
        var onUserScrollEnded: (() -> Void)?
        var onNearTop: (() -> Void)?
        var onNearBottom: (() -> Void)?
        var viewport: TranscriptViewport?
        var scrollActivity: TranscriptScrollActivity?
        var initialReplyID: String?
        var detectsScrollWheel = false
        private weak var observedScroll: NSScrollView?
        nonisolated(unsafe) private var wheelMonitor: Any?
        private var updateScheduled = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                removeWheelMonitor()
            }
            attachAndSync(layoutIfNeeded: false)
            scheduleUpdate()
        }
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            attachAndSync(layoutIfNeeded: false)
            scheduleUpdate()
        }
        override func layout() {
            super.layout()
            attachAndSync(layoutIfNeeded: false)
            viewport?.restoreReadingPosition(layoutIfNeeded: false)
        }

        /// Coalesces the per-frame bounds notifications of a scroll into one update per run loop turn.
        func scheduleUpdate() {
            guard !updateScheduled else { return }
            updateScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.updateScheduled = false
                self?.updatePosition()
            }
        }

        @objc private func boundsChanged(_ notification: Notification) {
            syncAlignmentIfFollowing(layoutIfNeeded: false)
            if viewport?.shouldSyncPreserveOnBoundsChange == true {
                viewport?.restoreReadingPosition(layoutIfNeeded: false)
                if let viewport, !viewport.isRestoringPosition, viewport.readerMoved {
                    viewport.noteScrollActivity()
                }
            } else if let viewport, viewport.readerMoved {
                viewport.noteScrollActivity()
                if !viewport.isAnimatingReply, !viewport.isReturningToBottom, viewport.isScrollable, !viewport.isAtBottom {
                    onUserScroll?()
                }
            }
            scheduleUpdate()
        }
        @objc private func documentFrameChanged(_ notification: Notification) {
            syncAlignmentIfFollowing(layoutIfNeeded: false)
            viewport?.restoreReadingPosition(layoutIfNeeded: false)
            scheduleUpdate()
        }
        @objc private func userScrolled(_ notification: Notification) {
            scrollActivity?.beginScrolling()
            viewport?.handleUserLiveScrollBegan()
            onUserScroll?()
        }
        @objc private func userScrollEnded(_ notification: Notification) {
            scrollActivity?.endScrolling()
            viewport?.handleUserLiveScrollEnded()
            onUserScrollEnded?()
        }

        func attachAndSync(layoutIfNeeded: Bool) {
            guard let scroll = enclosingScrollView, let document = scroll.documentView else { return }
            viewport?.scroll = scroll
            viewport?.prepareInitialAlignmentIfNeeded(replyID: initialReplyID)
            if observedScroll !== scroll {
                NotificationCenter.default.removeObserver(self)
                observedScroll = scroll
                NotificationCenter.default.addObserver(self, selector: #selector(userScrolled(_:)),
                    name: NSScrollView.willStartLiveScrollNotification, object: scroll)
                NotificationCenter.default.addObserver(self, selector: #selector(userScrollEnded(_:)),
                    name: NSScrollView.didEndLiveScrollNotification, object: scroll)
                scroll.contentView.postsBoundsChangedNotifications = true
                document.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged(_:)),
                    name: NSView.boundsDidChangeNotification, object: scroll.contentView)
                NotificationCenter.default.addObserver(self, selector: #selector(documentFrameChanged(_:)),
                    name: NSView.frameDidChangeNotification, object: document)
            }
            updateWheelMonitor(for: scroll)
            syncAlignmentIfFollowing(layoutIfNeeded: layoutIfNeeded)
        }

        private func updateWheelMonitor(for scroll: NSScrollView) {
            guard detectsScrollWheel, window != nil else {
                removeWheelMonitor()
                return
            }
            guard wheelMonitor == nil else { return }
            // macOS 14 lacks .onScrollPhaseChange and discrete mouse wheels do not post
            // willStartLiveScrollNotification; detect wheel events over this scroll view
            // so upward wheel ticks detach bottom-following instead of snapping back.
            wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let scroll = self.observedScroll, let win = scroll.window,
                      event.window === win else { return event }
                let point = scroll.convert(event.locationInWindow, from: nil)
                if scroll.bounds.contains(point),
                   abs(event.scrollingDeltaY) > 0.01 || abs(event.deltaY) > 0.01 {
                    self.viewport?.handleUserLiveScrollBegan()
                    self.onUserScroll?()
                }
                return event
            }
        }

        private func removeWheelMonitor() {
            if let wheelMonitor {
                NSEvent.removeMonitor(wheelMonitor)
                self.wheelMonitor = nil
            }
        }

        private func syncAlignmentIfFollowing(layoutIfNeeded: Bool) {
            if let viewport, viewport.followsLatestContent, !viewport.readerMoved, !viewport.shouldSyncPreserveOnBoundsChange, !viewport.isAnimatingReply {
                _ = viewport.alignLatestContent(layoutIfNeeded: layoutIfNeeded)
            }
        }

        private func updatePosition() {
            attachAndSync(layoutIfNeeded: true)
            viewport?.restoreReadingPosition(layoutIfNeeded: true)
            onChange?(viewport?.isAtBottom ?? false)
            guard let viewport, viewport.canCheckAutoLoad,
                  let scroll = observedScroll, let document = scroll.documentView else { return }
            let clipBounds = scroll.contentView.bounds
            let maxY = max(0, document.bounds.height - clipBounds.height)
            guard maxY > 1 else { return }
            let currentY = clipBounds.minY
            if currentY <= Self.autoLoadThreshold {
                onNearTop?()
            } else if maxY - currentY <= Self.autoLoadThreshold {
                onNearBottom?()
            }
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
            if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        }
    }
}

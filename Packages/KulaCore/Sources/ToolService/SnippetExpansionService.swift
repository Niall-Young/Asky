import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Contracts

/// Shared snippet render, transient paste, cursor positioning, and clipboard restore actions.
@MainActor
public enum SnippetPasteAction {
    public static func render(_ snippet: Snippet, allSnippets: [Snippet], formats: [String: String]) -> SnippetRenderResult {
        let clipboardText = ClipboardAccess.currentPlainText()
        return SnippetRenderer.render(
            snippet,
            allSnippets: allSnippets,
            context: SnippetRenderContext(clipboardText: { clipboardText }, formats: formats)
        )
    }

    @discardableResult
    public static func copyOnly(_ snippet: Snippet, allSnippets: [Snippet], formats: [String: String]) -> String {
        let rendered = render(snippet, allSnippets: allSnippets, formats: formats)
        _ = copy(rendered)
        return rendered.text
    }

    @discardableResult
    public static func copy(_ rendered: SnippetRenderResult, to pasteboard: NSPasteboard = .general) -> Bool {
        let payload = ClipboardAccess.richTextPayload(for: rendered)
        return ClipboardAccess.copyText(rendered.text, rtf: payload?.rtf, html: payload?.html, to: pasteboard)
    }

    @discardableResult
    public static func copyTransient(_ rendered: SnippetRenderResult, to pasteboard: NSPasteboard = .general) -> Bool {
        let payload = ClipboardAccess.richTextPayload(for: rendered)
        return ClipboardAccess.copyTransient(rendered.text, rtf: payload?.rtf, html: payload?.html, to: pasteboard)
    }

    /// Pastes a rendered snippet into `target` without polluting Asky's clipboard history,
    /// repositions `{cursor}`, and restores the previous pasteboard snapshot afterward.
    public static func paste(
        _ snippet: Snippet,
        allSnippets: [Snippet],
        formats: [String: String],
        into target: ClipboardPasteTarget
    ) async -> ClipboardPasteTarget.Result {
        await paste(render(snippet, allSnippets: allSnippets, formats: formats), into: target)
    }

    public static func paste(_ rendered: SnippetRenderResult, into target: ClipboardPasteTarget) async -> ClipboardPasteTarget.Result {
        let snapshot = ClipboardAccess.capturePasteboardSnapshot()
        guard copyTransient(rendered) else {
            return .unavailable
        }
        let transientChangeCount = NSPasteboard.general.changeCount
        let outcome = await target.pasteText(
            expectedChangeCount: transientChangeCount,
            cursorStepsFromEnd: rendered.cursorStepsFromEnd,
            trailingUTF16Count: rendered.trailingUTF16Count
        )
        if outcome == .posted {
            try? await Task.sleep(for: .milliseconds(220))
        }
        if NSPasteboard.general.changeCount == transientChangeCount {
            _ = ClipboardAccess.restorePasteboardSnapshot(snapshot)
        }
        return outcome
    }
}

/// Opt-in global keyword auto-expander.
/// Privacy redlines:
/// - Default OFF; never installs a CGEventTap unless explicitly enabled, unpaused, Accessibility-granted, and at least one keyword exists.
/// - Bounded in-memory-only suffix buffer (never logged or persisted).
/// - Skips password managers, secure event input, AXSecureTextField, and active CJK IME composing.
@MainActor
public final class SnippetExpansionService {
    public private(set) var isTapInstalled = false
    /// Optional hook to skip expansion inside sensitive own windows (e.g. Asky Settings).
    public var shouldSkipFrontmostContext: (() -> Bool)?

    public var makeContext: ((Snippet, [Snippet]) -> SnippetRenderContext)?
    public var requestArguments: ((String, [SnippetArgument], @escaping ([String: String]) -> Void) -> Void)?
    private var generation = 0

    private var isEnabled = false
    private var isPaused = false
    private var isExpanding = false
    private var formats: [String: String] = [:]
    private var snippets: [Snippet] = []
    private var candidates: [SnippetKeywordCandidate] = []
    private var prefixes = Set<String>()
    private var exclusionPolicy = SnippetExclusionPolicy()
    private var buffer = CandidateBuffer()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var workspaceObserver: NSObjectProtocol?
    private var expansionTask: Task<Void, Never>?

    public init() {}

    isolated deinit { stop() }

    public func configure(enabled: Bool, snippets: [Snippet], excludedBundleIDs: [String], formats: [String: String] = [:]) {
        generation &+= 1
        self.formats = formats
        self.isEnabled = enabled
        self.snippets = snippets
        self.candidates = snippets.compactMap { snippet in
            guard snippet.enabled, snippet.hasKeyword else { return nil }
            return SnippetKeywordCandidate(id: snippet.id, keyword: snippet.normalizedKeyword)
        }
        prefixes.removeAll(keepingCapacity: true)
        for candidate in candidates where candidate.keyword.count <= SnippetKeywordBuffer.maxAllowedLength {
            var prefix = ""
            for character in candidate.keyword {
                prefix.append(character)
                prefixes.insert(prefix)
            }
        }
        exclusionPolicy = SnippetExclusionPolicy(
            excludedBundleIDs: SnippetExclusionPolicy.defaultExcludedBundleIDs.union(excludedBundleIDs)
        )
        buffer.clear()
        reconcileTap()
    }

    public func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        generation &+= 1
        isPaused = paused
        if paused {
            buffer.clear()
        }
        reconcileTap()
    }

    public func stop() {
        isEnabled = false
        teardownTap()
    }

    public func refreshPermissionState() {
        reconcileTap()
    }

    private func reconcileTap() {
        let shouldInstall = isEnabled && !isPaused && !candidates.isEmpty && AXIsProcessTrusted()
        guard shouldInstall else {
            teardownTap()
            return
        }
        guard eventTap == nil else { return }

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<SnippetExpansionService>.fromOpaque(userInfo).takeUnretainedValue()
            MainActor.assumeIsolated {
                service.handleTapEvent(type: type, event: event)
            }
            return Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            isTapInstalled = false
            return
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
        isTapInstalled = true

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.generation &+= 1
                self?.buffer.clear()
            }
        }
    }

    private func teardownTap() {
        generation &+= 1
        expansionTask?.cancel()
        expansionTask = nil
        buffer.clear()
        if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let observer = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            workspaceObserver = nil
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        isTapInstalled = false
    }

    static func shouldReenableTap(after type: CGEventType) -> Bool {
        type == .tapDisabledByTimeout
    }

    private func handleTapEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            generation &+= 1
            if Self.shouldReenableTap(after: type), isEnabled && !isPaused, let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            buffer.clear()
            return
        }

        // Ignore synthetic keystrokes posted by Asky itself.
        if event.getIntegerValueField(.eventSourceUserData) == ClipboardPasteTarget.syntheticEventUserData {
            return
        }
        generation &+= 1
        guard !isExpanding else { return }
        if shouldSkipFrontmostContext?() == true {
            buffer.clear()
            return
        }

        if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown {
            buffer.clear()
            return
        }
        guard type == .keyDown else { return }

        let commandModifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
        if !event.flags.intersection(commandModifiers).isEmpty {
            buffer.clear()
            return
        }

        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        if Self.bufferClearingKeyCodes.contains(keyCode) {
            buffer.clear()
            return
        }

        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              !exclusionPolicy.isExcluded(bundleID: frontmost.bundleIdentifier,
                                          isSecureInputEnabled: IsSecureEventInputEnabled()) else {
            buffer.clear()
            return
        }
        if keyCode == kVK_Delete {
            buffer.handleBackspace()
            return
        }
        guard let unicode = Self.unicodeString(from: event), !unicode.isEmpty,
              !unicode.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            buffer.clear()
            return
        }

        let pid = frontmost.processIdentifier
        let revision = generation
        guard buffer.stage(unicode, revision: revision, prefixes: prefixes, candidates: candidates) else { return }
        Task { @MainActor [weak self] in
            guard self?.buffer.isPending(revision) == true else { return }
            let focus = await Self.inspectFocusedElement(pid: pid)
            guard let self, self.buffer.isPending(revision) else { return }
            guard self.contextAllowsInput(pid) else {
                self.buffer.clear()
                return
            }
            if let (match, target) = self.buffer.resolve(revision: revision, focus: focus, current: self.generation) {
                self.scheduleExpansion(match, pid: pid, axState: target)
            }
        }
    }

    // AX replies can arrive out of order, including after a focus change. Stage only bounded
    // keyword suffixes and require every prefix to pass before releasing the latest match.
    struct CandidateBuffer {
        private var suffix = SnippetKeywordBuffer()
        private var pending = Set<Int>()
        private var match: (revision: Int, value: SnippetKeywordMatch, target: FocusedElementState?)?

        mutating func clear() { self = Self() }
        mutating func handleBackspace() {
            match = nil
            suffix.handleBackspace()
        }

        func isPending(_ revision: Int) -> Bool { pending.contains(revision) }

        mutating func stage(_ input: String, revision: Int, prefixes: Set<String>, candidates: [SnippetKeywordCandidate]) -> Bool {
            if pending.count >= SnippetKeywordBuffer.maxAllowedLength { clear() }
            match = nil
            var needsFocus = false
            let candidate = suffix.handleCandidate(input, prefixes: prefixes, candidates: candidates) {
                needsFocus = true
                return true
            }
            guard needsFocus else { return false }
            pending.insert(revision)
            if let candidate { match = (revision, candidate, nil) }
            return true
        }

        mutating func resolve(revision: Int, focus: FocusedElementState, current: Int) -> (SnippetKeywordMatch, FocusedElementState)? {
            guard pending.remove(revision) != nil else { return nil }
            guard focus.allowsInput else {
                clear()
                return nil
            }
            if match?.revision == revision { match?.target = focus }
            guard pending.isEmpty, let match, let target = match.target else { return nil }
            self.match = nil
            guard match.revision == current else { return nil }
            return (match.value, target)
        }
    }

    private func scheduleExpansion(_ match: SnippetKeywordMatch, pid: pid_t, axState: FocusedElementState) {
        guard let snippet = snippets.first(where: { $0.id == match.snippetID && $0.enabled }) else { return }
        let revision = generation
        let snapshot = snippets
        expansionTask?.cancel()
        expansionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(15))
            guard let self, await self.canExpand(pid, revision: revision, element: axState.element, localResponder: axState.localResponder) else { return }
            let context: SnippetRenderContext
            if let makeContext = self.makeContext {
                context = makeContext(snippet, snapshot)
            } else {
                let clip = ClipboardAccess.currentPlainText()
                context = SnippetRenderContext(clipboardText: { clip }, formats: self.formats)
            }
            let draft = SnippetRenderer.render(snippet, allSnippets: snapshot, context: context)
            if draft.missingArguments.isEmpty {
                await self.performExpansion(draft, count: match.backspaceCount, pid: pid, revision: revision, element: axState.element, localResponder: axState.localResponder)
                return
            }
            self.requestArguments?(snippet.name, draft.missingArguments) { [weak self] values in
                var filled = context
                filled.arguments = values
                let result = SnippetRenderer.render(snippet, allSnippets: snapshot, context: filled)
                self?.expansionTask = Task { @MainActor [weak self] in
                    await self?.performExpansion(result, count: match.backspaceCount, pid: pid, revision: revision, element: axState.element, localResponder: axState.localResponder)
                }
            }
        }
    }

    private func contextAllowsInput(_ pid: pid_t) -> Bool {
        guard !Task.isCancelled, isEnabled, !isPaused, AXIsProcessTrusted(),
              shouldSkipFrontmostContext?() != true,
              let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == pid else { return false }
        return !exclusionPolicy.isExcluded(bundleID: app.bundleIdentifier, isSecureInputEnabled: IsSecureEventInputEnabled())
    }

    private func canExpand(_ pid: pid_t, revision: Int, element: AXUIElement?, localResponder: NSResponder?) async -> Bool {
        guard generation == revision, contextAllowsInput(pid) else { return false }
        let focus = await Self.inspectFocusedElement(pid: pid)
        guard generation == revision, contextAllowsInput(pid), focus.allowsInput else { return false }
        if pid == ProcessInfo.processInfo.processIdentifier {
            return localResponder != nil && focus.localResponder === localResponder
        }
        guard let element, let current = focus.element else { return false }
        return CFEqual(current, element)
    }

    private func performExpansion(_ rendered: SnippetRenderResult, count: Int, pid: pid_t, revision: Int, element: AXUIElement?, localResponder: NSResponder?) async {
        guard await canExpand(pid, revision: revision, element: element, localResponder: localResponder), rendered.missingArguments.isEmpty else { return }
        isExpanding = true
        defer { isExpanding = false; buffer.clear() }
        let snapshot = ClipboardAccess.capturePasteboardSnapshot()
        guard SnippetPasteAction.copyTransient(rendered) else { return }
        let change = NSPasteboard.general.changeCount
        defer {
            if NSPasteboard.general.changeCount == change {
                _ = ClipboardAccess.restorePasteboardSnapshot(snapshot)
            }
        }
        Self.postBackspaceSteps(count)
        try? await Task.sleep(for: .milliseconds(20))
        guard await canExpand(pid, revision: revision, element: element, localResponder: localResponder), NSPasteboard.general.changeCount == change else { return }
        Self.postCommandV()
        if let steps = rendered.cursorStepsFromEnd, steps > 0 {
            try? await Task.sleep(for: .milliseconds(45))
            guard await canExpand(pid, revision: revision, element: element, localResponder: localResponder) else { return }
            ClipboardPasteTarget.postLeftArrowSteps(steps)
        }
        try? await Task.sleep(for: .milliseconds(220))
    }

    private static let bufferClearingKeyCodes: Set<Int> = [
        kVK_Escape,
        kVK_Return,
        kVK_ANSI_KeypadEnter,
        kVK_Tab,
        kVK_LeftArrow,
        kVK_RightArrow,
        kVK_UpArrow,
        kVK_DownArrow,
        kVK_Home,
        kVK_End,
        kVK_PageUp,
        kVK_PageDown,
        kVK_ForwardDelete
    ]

    private static func unicodeString(from event: CGEvent) -> String? {
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: buffer.count, actualStringLength: &length, unicodeString: &buffer)
        guard length > 0 else { return nil }
        return String(utf16CodeUnits: buffer, count: length)
    }

    struct FocusedElementState {
        let role: String?
        let subrole: String?
        let hasMarkedText: Bool
        var element: AXUIElement?
        weak var localResponder: NSResponder?

        var allowsInput: Bool {
            // Missing AX focus/role (including IPC timeout) cannot establish a safe target.
            guard localResponder != nil || role != nil else { return false }
            return !hasMarkedText && role != "AXSecureTextField" && subrole != "AXSecureTextField"
        }
    }

    private static func inspectFocusedElement(pid: pid_t) async -> FocusedElementState {
        if pid == ProcessInfo.processInfo.processIdentifier {
            // Querying AX on our own PID from the main runloop deadlocks against self-serviced AX IPC.
            // Inspect the key window's AppKit first responder directly instead.
            guard let responder = NSApp.keyWindow?.firstResponder else {
                return FocusedElementState(role: nil, subrole: nil, hasMarkedText: false)
            }
            let isSecure = (responder is NSSecureTextField)
                || ((responder as? NSTextView)?.delegate is NSSecureTextField)
            let markedText = (responder as? any NSTextInputClient)?.hasMarkedText() == true
            return FocusedElementState(
                role: (responder is NSTextView) ? (kAXTextAreaRole as String) : nil,
                subrole: isSecure ? (kAXSecureTextFieldSubrole as String) : nil,
                hasMarkedText: markedText,
                localResponder: responder
            )
        }
        return await inspectExternalFocus(pid: pid)
    }

    // Transfer the fresh AX object back to the main actor only after all IPC has finished.
    @concurrent private static func inspectExternalFocus(pid: pid_t) async -> sending FocusedElementState {
        guard AXIsProcessTrusted() else {
            return FocusedElementState(role: nil, subrole: nil, hasMarkedText: false)
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return FocusedElementState(role: nil, subrole: nil, hasMarkedText: false)
        }
        let element = focusedRef as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.08)

        let attrNames: [CFString] = [
            kAXRoleAttribute as CFString,
            kAXSubroleAttribute as CFString,
            "AXMarkedTextRange" as CFString,
        ]
        var valuesRef: CFArray?
        var role: String?
        var subrole: String?
        var markedText = false
        if AXUIElementCopyMultipleAttributeValues(element, attrNames as CFArray, [], &valuesRef) == .success,
           let values = valuesRef as? [Any], values.count == attrNames.count {
            role = values[0] as? String
            subrole = values[1] as? String
            let markedRef = values[2] as CFTypeRef
            if CFGetTypeID(markedRef) == AXValueGetTypeID() {
                var range = CFRange()
                if AXValueGetValue(markedRef as! AXValue, .cfRange, &range), range.length > 0 {
                    markedText = true
                }
            }
        }
        return FocusedElementState(
            role: role,
            subrole: subrole,
            hasMarkedText: markedText,
            element: element
        )
    }

    private static func postBackspaceSteps(_ count: Int) {
        let clamped = min(max(count, 0), SnippetKeywordBuffer.maxAllowedLength)
        guard clamped > 0, let source = CGEventSource(stateID: .combinedSessionState) else { return }
        for _ in 0..<clamped {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Delete), keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Delete), keyDown: false) else { break }
            down.flags = []
            up.flags = []
            down.setIntegerValueField(.eventSourceUserData, value: ClipboardPasteTarget.syntheticEventUserData)
            up.setIntegerValueField(.eventSourceUserData, value: ClipboardPasteTarget.syntheticEventUserData)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    private static func postCommandV() {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else { return }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.setIntegerValueField(.eventSourceUserData, value: ClipboardPasteTarget.syntheticEventUserData)
        up.setIntegerValueField(.eventSourceUserData, value: ClipboardPasteTarget.syntheticEventUserData)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}

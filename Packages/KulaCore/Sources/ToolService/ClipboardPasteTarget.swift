import Carbon.HIToolbox
import AppKit
import ApplicationServices
import os

/// A paste belongs to the native editor or external application focused before history opened.
@MainActor
public struct ClipboardPasteTarget {
    public enum Result: Equatable, Sendable {
        case posted, noInputFocus, accessibilityRequired, unavailable
    }

    public enum FocusState: Equatable, Sendable {
        case input, nonInput, unknown
    }

    private let application: NSRunningApplication?
    private weak var localEditor: NSTextView? = nil
    private weak var localWindow: NSWindow? = nil
    private var isLocal: Bool = false
    public let focusState: FocusState
    public let capturedPointerLocation: NSPoint?

    package init(application: NSRunningApplication?, focusState: FocusState, capturedPointerLocation: NSPoint? = nil) {
        self.application = application
        self.focusState = focusState
        self.capturedPointerLocation = capturedPointerLocation
    }

    public static var unavailable: Self { Self(application: nil, focusState: .nonInput) }
    /// Missing accessibility information is not proof that the app has no input focus.
    /// Keep paste enabled when Accessibility is not yet trusted so `prepare()` can copy,
    /// request permission, and surface the fallback toast instead of silently degrading Return.
    public var canPaste: Bool {
        if isLocal { return localInputIsAvailable }
        return focusState != .nonInput && application?.isTerminated == false
    }

    /// The recipient captured before the launcher took keyboard focus.
    public var destination: (name: String, icon: NSImage?)? {
        guard canPaste, let app = isLocal ? NSRunningApplication.current : application,
              let name = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        return (name, app.icon)
    }

    public var destinationName: String? {
        destination?.name
    }

    private var localInputIsAvailable: Bool {
        guard let localEditor, let localWindow else { return false }
        return localWindow.isVisible && localEditor.window === localWindow && localEditor.isEditable
    }

    public static func capture() -> Self {
        let pointer = NSEvent.mouseLocation
        // Our nonactivating panels can own keyboard focus while another app is frontmost.
        // Capture the actual native editor before the history panel takes its place.
        if let window = NSApp.keyWindow, window.isVisible {
            guard let editor = window.firstResponder as? NSTextView,
                  editor.isEditable, editor.window === window else { return .unavailable }
            var target = Self(application: nil, focusState: .input, capturedPointerLocation: pointer)
            target.localEditor = editor
            target.localWindow = window
            target.isLocal = true
            return target
        }
        let frontmost = NSWorkspace.shared.frontmostApplication
        let target = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : frontmost
        return Self(application: target, focusState: target.map { focusedInput(in: $0) } ?? .nonInput,
                    capturedPointerLocation: pointer)
    }

    /// Read only on an explicit snippet action. Do not issue Cmd-C or touch the pasteboard.
    public func selectedText() -> String {
        if isLocal {
            guard localInputIsAvailable, let localEditor, !(localEditor.delegate is NSSecureTextField) else { return "" }
            let range = localEditor.selectedRange()
            guard range.location != NSNotFound, NSMaxRange(range) <= localEditor.string.utf16.count else { return "" }
            return (localEditor.string as NSString).substring(with: range)
        }
        return focusedElement().flatMap { Self.attribute($0, kAXSelectedTextAttribute) as? String } ?? ""
    }

    /// A delayed edit is valid only while the same control still owns the same selection.
    @MainActor
    public struct Selection {
        public let text: String
        public let screenBounds: NSRect?
        /// Chat editors that clear their selection as soon as another window takes keyboard focus.
        public let keepFocused: NSRunningApplication?
        private let write: ((String) async -> Bool)?
        public var canReplace: Bool { write != nil }

        fileprivate init(text: String, screenBounds: NSRect?, keepFocused: NSRunningApplication? = nil,
                         write: ((String) async -> Bool)? = nil) {
            self.keepFocused = keepFocused
            self.screenBounds = screenBounds
            self.text = text
            self.write = write
        }

        public func replace(with result: String) async -> Bool {
            guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            return await write?(result) == true
        }

        static func matches(_ text: String, range: NSRange?, current: String, currentRange: NSRange?) -> Bool {
            guard let range, range.length > 0, range == currentRange else { return false }
            return text.utf8.elementsEqual(current.utf8)
        }
    }

    public enum SelectionError: Error { case accessibilityRequired, unavailable, weChatSelectionUnavailable }

    private static let selectionLog = Logger(subsystem: "app.asky", category: "QuickActionSelection")

    public func captureSelection() async throws -> Selection {
        if isLocal {
            guard let editor = localEditor, localInputIsAvailable else { throw SelectionError.unavailable }
            let range = editor.selectedRange()
            let text = selectedText()
            guard !text.isEmpty else { throw SelectionError.unavailable }
            let visibleFrame = editor.window.map { $0.convertToScreen(editor.convert(editor.visibleRect, to: nil)) }
            let first = editor.firstRect(forCharacterRange: range, actualRange: nil)
            let precise = Self.normalizedAppKitRect(first, screens: Self.screenFrames, windowBounds: visibleFrame)
            let bounds = Self.resolvedAnchorBounds(
                preciseSelection: precise,
                caretBounds: nil,
                elementFrame: visibleFrame,
                elementRole: kAXTextAreaRole,
                windowFrame: editor.window?.frame,
                pointer: capturedPointerLocation
            )
            return Selection(text: text, screenBounds: bounds) { [weak editor] result in
                guard let editor, self.localInputIsAvailable, let window = self.localWindow else { return false }
                if !window.isKeyWindow {
                    window.makeKeyAndOrderFront(nil)
                }
                guard window.isKeyWindow,
                      window.firstResponder === editor || window.makeFirstResponder(editor),
                      window.firstResponder === editor,
                      Selection.matches(text, range: range, current: self.selectedText(), currentRange: editor.selectedRange())
                else { return false }
                editor.insertText(result, replacementRange: range)
                return true
            }
        }
        guard AXIsProcessTrusted() else { throw SelectionError.accessibilityRequired }
        guard let application, application.isActive, !IsSecureEventInputEnabled() else {
            Self.selectionLog.notice("Selection blocked: missing or inactive target, or secure input")
            throw SelectionError.unavailable
        }
        // Chromium creates the accessibility tree lazily. Ask only on an
        // explicit Quick Action, never during ordinary launcher activation.
        let app = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.12)
        let manualBefore = (Self.attribute(app, "AXManualAccessibility") as? Bool) == true
        _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        // orderOut returns before the window server hands keyboard focus back.
        // A nonactivating panel can still own it even when isActive is true.
        let originalWindow = Self.focusedOrMainWindow(of: app)
        try await Self.waitForSelectionFocus {
            guard application.isActive, !application.isTerminated, !IsSecureEventInputEnabled(),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier else { return false }
            guard let originalWindow else { return true }
            guard let window = Self.focusedOrMainWindow(of: app) else { return false }
            return CFEqual(window, originalWindow)
        }
        // Electron and Chromium build their renderer accessibility tree asynchronously on first query.
        var element = focusedElement()
        if element == nil {
            let retries = manualBefore ? 3 : 7
            for _ in 0..<retries {
                try await Task.sleep(for: .milliseconds(35))
                guard application.isActive, !application.isTerminated, !IsSecureEventInputEnabled() else {
                    throw SelectionError.unavailable
                }
                if let resolved = focusedElement() {
                    element = resolved
                    break
                }
            }
        }
        let range = element.flatMap(Self.selectionRange)
        let directText = element.flatMap { Self.selectionText(in: $0, range: range) }
        let web = element.map { Self.webSelection(in: $0) }
        let windowElement = Self.focusedOrMainWindow(of: app)
        let windowFrame = windowElement.flatMap(Self.elementScreenFrame)
        var resolvedBounds = Self.selectionBounds(element: element, range: range, web: web, windowBounds: windowFrame)
        let editor = SelectionCopyTarget(application: application, focus: element, range: range, webArea: web?.webArea)
        let source: SelectionCopyTarget.Source
        let text: String
        if let directText {
            text = directText
            source = .direct
        } else if let selected = web?.text {
            text = selected
            source = .web
        } else if let copied = await editor?.read(inWebArea: web?.inWebArea == true) {
            text = copied
            source = .clipboard
            // Chromium/Electron may finish populating AX selection geometry while clipboard copy runs.
            if resolvedBounds.precise == nil {
                let refreshedElement = focusedElement() ?? element
                let refreshedRange = refreshedElement.flatMap(Self.selectionRange) ?? range
                let refreshedWeb = refreshedElement.map { Self.webSelection(in: $0) } ?? web
                let refreshedWindow = Self.focusedOrMainWindow(of: app).flatMap(Self.elementScreenFrame) ?? windowFrame
                let refreshed = Self.selectionBounds(element: refreshedElement, range: refreshedRange,
                                                     web: refreshedWeb, windowBounds: refreshedWindow)
                if refreshed.precise != nil {
                    resolvedBounds = refreshed
                } else if resolvedBounds.caret == nil, refreshed.caret != nil {
                    resolvedBounds = refreshed
                }
            }
        } else {
            let role = element.flatMap { Self.attribute($0, kAXRoleAttribute) as? String } ?? "none"
            Self.selectionLog.notice("No selection: role=\(role, privacy: .public) window=\(editor != nil) web=\(web?.inWebArea == true)")
            if application.bundleIdentifier == "com.tencent.xinWeChat" { throw SelectionError.weChatSelectionUnavailable }
            throw SelectionError.unavailable
        }

        if resolvedBounds.precise == nil, web?.webArea == nil,
           let searchRoot = element ?? windowElement,
           let descendantBounds = Self.descendantWebSelectionBounds(in: searchRoot, fallbackWindow: windowElement,
                                                                    expectedText: text, windowBounds: windowFrame) {
            resolvedBounds.precise = descendantBounds
        }
        if resolvedBounds.precise == nil, resolvedBounds.caret == nil,
           let visualBounds = await SelectionVisualLocator.locate(
               text: text,
               in: application,
               preferredWindowFrame: windowFrame,
               pointer: capturedPointerLocation
           ) {
            resolvedBounds.precise = visualBounds
        }

        let role = element.flatMap { Self.attribute($0, kAXRoleAttribute) as? String }
        let anchorElement = focusedElement() ?? element
        let anchorRole = anchorElement.flatMap { Self.attribute($0, kAXRoleAttribute) as? String } ?? role
        let elementFrame = anchorElement.flatMap(Self.elementScreenFrame)
        let bounds = Self.resolvedAnchorBounds(
            preciseSelection: resolvedBounds.precise,
            caretBounds: resolvedBounds.caret,
            elementFrame: elementFrame,
            elementRole: anchorRole,
            windowFrame: windowFrame,
            pointer: capturedPointerLocation
        )
        let selectedTextSettable = element.map { Self.isAttributeSettable($0, kAXSelectedTextAttribute) } ?? false
        let valueSettable = element.map { Self.isAttributeSettable($0, kAXValueAttribute) } ?? false
        let enabled = element.flatMap { Self.attribute($0, kAXEnabledAttribute) as? Bool }
        let hasEditableAncestor = element.map(Self.hasEditableAncestor) ?? false
        let menuEditState = SelectionCopyTarget.editMenuState(in: app)
        let replaceable = Self.canReplaceSelection(
            role: role,
            enabled: enabled,
            selectedTextSettable: selectedTextSettable,
            valueSettable: valueSettable,
            hasEditableAncestor: hasEditableAncestor,
            inWebArea: web?.inWebArea == true,
            menuEditState: menuEditState,
            bundleID: application.bundleIdentifier
        )
        guard replaceable else {
            return Selection(text: text, screenBounds: bounds, keepFocused: application)
        }
        return Selection(text: text, screenBounds: bounds, keepFocused: application) { result in
            do {
                try await Self.waitForSelectionFocus { application.isActive && !application.isTerminated }
            } catch { return false }
            if source == .direct, selectedTextSettable, let element, let range, range.length > 0,
               let current = self.focusedElement(), CFEqual(element, current),
               let currentRange = Self.selectionRange(current),
               let value = Self.selectionText(in: current, range: currentRange),
               Selection.matches(text, range: range, current: value, currentRange: currentRange) {
                let beforeValue = Self.attribute(current, kAXValueAttribute) as? String
                if AXUIElementSetAttributeValue(current, kAXSelectedTextAttribute as CFString, result as CFString) == .success,
                   Self.didApplyDirectReplacement(original: text, replacement: result, previousRange: range,
                                                  previousValue: beforeValue, in: current) {
                    return true
                }
            }
            guard let editor else { return false }
            return await editor.replace(text, with: result, source: source) {
                guard let current = self.focusedElement() else { return nil }
                switch source {
                case .direct:
                    guard let element, CFEqual(element, current), let range, range.length > 0,
                          let currentRange = Self.selectionRange(current), currentRange == range else { return nil }
                    return Self.selectionText(in: current, range: currentRange)
                case .web:
                    return Self.webSelection(in: current).text
                case .clipboard:
                    return nil
                }
            }
        }
    }

    static func waitForSelectionFocus(valid: () -> Bool,
                                      panelHasFocus: () -> Bool = { NSApp.keyWindow?.isVisible == true }) async throws {
        // Let the editor process the focus event and refresh its selection/menu.
        for _ in 0..<5 {
            try await Task.sleep(for: .milliseconds(60))
            guard valid() else { throw SelectionError.unavailable }
            if !panelHasFocus() { return }
        }
        selectionLog.notice("Selection blocked: Asky still owns keyboard focus")
        throw SelectionError.unavailable
    }

    nonisolated static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementSetMessagingTimeout(element, 0.12)
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func focusedElement() -> AXUIElement? {
        guard let application, AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return nil }
        let app = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.12)
        guard let value = Self.attribute(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.12)
        guard Self.attribute(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else { return nil }
        return element
    }

    private static func parameter(_ name: String, in element: AXUIElement, range: NSRange) -> CFTypeRef? {
        var span = CFRange(location: range.location, length: range.length)
        guard let argument = AXValueCreate(.cfRange, &span) else { return nil }
        return parameter(name, in: element, argument: argument)
    }

    private static func parameter(_ name: String, in element: AXUIElement, argument: CFTypeRef) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, name as CFString, argument, &value) == .success
        else { return nil }
        return value
    }

    static func focusedOrMainWindow(of app: AXUIElement) -> AXUIElement? {
        for key in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let value = attribute(app, key), CFGetTypeID(value) == AXUIElementGetTypeID() {
                let window = value as! AXUIElement
                AXUIElementSetMessagingTimeout(window, 0.12)
                return window
            }
        }
        return nil
    }

    nonisolated static func isAttributeSettable(_ element: AXUIElement, _ name: String) -> Bool {
        var editable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &editable) == .success && editable.boolValue
    }

    nonisolated static func hasEditableAncestor(_ element: AXUIElement) -> Bool {
        for key in ["AXEditableAncestor", "AXHighestEditableAncestor"] {
            if let ancestor = attribute(element, key), CFGetTypeID(ancestor) == AXUIElementGetTypeID() {
                return true
            }
        }
        return false
    }

    /// Chromium's `AXPlatformNodeCocoa` inherits `NSAccessibilityElement`'s default no-op
    /// `setAccessibilitySelectedText:` and returns `.success` without mutating the control.
    /// Confirm that the element's value or selection actually changed before trusting direct AX write.
    static func didApplyDirectReplacement(
        original: String,
        replacement: String,
        previousRange: NSRange,
        previousValue: String?,
        readValue: () -> String?,
        readRange: () -> NSRange?,
        readSelected: (NSRange?) -> String?
    ) -> Bool {
        if original.utf8.elementsEqual(replacement.utf8) { return true }
        let afterValue = readValue()
        if let previousValue, let afterValue {
            return !previousValue.utf8.elementsEqual(afterValue.utf8)
        }
        let afterRange = readRange()
        if afterRange != previousRange { return true }
        if let afterSelected = readSelected(afterRange) {
            return !original.utf8.elementsEqual(afterSelected.utf8)
        }
        return false
    }

    private static func didApplyDirectReplacement(
        original: String,
        replacement: String,
        previousRange: NSRange,
        previousValue: String?,
        in element: AXUIElement
    ) -> Bool {
        didApplyDirectReplacement(
            original: original,
            replacement: replacement,
            previousRange: previousRange,
            previousValue: previousValue,
            readValue: { attribute(element, kAXValueAttribute) as? String },
            readRange: { selectionRange(element) },
            readSelected: { selectionText(in: element, range: $0) }
        )
    }

    static func canReplaceSelection(
        role: String?,
        enabled: Bool?,
        selectedTextSettable: Bool,
        valueSettable: Bool = false,
        hasEditableAncestor: Bool = false,
        inWebArea: Bool = false,
        menuEditState: SelectionCopyTarget.EditMenuState = .missing,
        bundleID: String? = nil
    ) -> Bool {
        if enabled == false { return false }
        if selectedTextSettable || valueSettable || hasEditableAncestor { return true }
        if menuEditState == .enabled || SelectionCopyTarget.supportsMenuReplacement(bundleID) { return true }
        if let role, [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"].contains(role) {
            return inWebArea || menuEditState != .disabled
        }
        return false
    }

    struct WebSelection {
        let text: String?
        let inWebArea: Bool
        var webArea: AXUIElement? = nil
        var markerOwner: (node: AXUIElement, markers: CFTypeRef)? = nil
        var markerCandidates: [(node: AXUIElement, markers: CFTypeRef)] = []
    }

    // WebKit and Chromium may put the marker on the focused node or its
    // enclosing web area, which can sit dozens of AXGroup levels above a deep DOM editor.
    static func webSelection(in element: AXUIElement,
                             read: @MainActor (AXUIElement, String) -> CFTypeRef? = attribute,
                             resolve: @MainActor (String, AXUIElement, CFTypeRef) -> CFTypeRef? = parameter(_:in:argument:)) -> WebSelection {
        var node = element
        var resolvedText: String?
        var resolvedMarkers: (node: AXUIElement, markers: CFTypeRef)?
        var markerCandidates: [(node: AXUIElement, markers: CFTypeRef)] = []
        for depth in 0..<64 {
            let role = read(node, kAXRoleAttribute) as? String
            if depth == 0 || role == "AXWebArea" {
                if let markers = read(node, kAXSelectedTextMarkerRangeAttribute),
                   CFGetTypeID(markers) == AXTextMarkerRangeGetTypeID() {
                    markerCandidates.append((node, markers))
                    if resolvedMarkers == nil {
                        resolvedMarkers = (node, markers)
                    }
                    if resolvedText == nil,
                       let text = resolve(kAXStringForTextMarkerRangeParameterizedAttribute, node, markers) as? String,
                       usableSelection(text) {
                        resolvedText = text
                        resolvedMarkers = (node, markers)
                    }
                }
                if depth > 0, resolvedText == nil,
                   let text = read(node, kAXSelectedTextAttribute) as? String,
                   usableSelection(text) {
                    resolvedText = text
                }
            }
            if role == "AXWebArea" {
                return WebSelection(text: resolvedText, inWebArea: true, webArea: node,
                                    markerOwner: resolvedMarkers, markerCandidates: markerCandidates)
            }
            guard role != kAXWindowRole,
                  let parent = read(node, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            let next = parent as! AXUIElement
            if CFEqual(next, node) { break }
            node = next
            AXUIElementSetMessagingTimeout(node, 0.12)
        }
        return WebSelection(text: resolvedText, inWebArea: resolvedText != nil, webArea: nil,
                            markerOwner: resolvedMarkers, markerCandidates: markerCandidates)
    }

    static func enclosingWebArea(of element: AXUIElement) -> AXUIElement? {
        var node = element
        for _ in 0..<64 {
            let role = attribute(node, kAXRoleAttribute) as? String
            if role == "AXWebArea" { return node }
            guard role != kAXWindowRole,
                  let parent = attribute(node, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            let next = parent as! AXUIElement
            if CFEqual(next, node) { break }
            node = next
            AXUIElementSetMessagingTimeout(node, 0.12)
        }
        return nil
    }

    private static func usableSelection(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static var primaryScreenTop: CGFloat? {
        NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.maxY
            ?? NSScreen.screens.first?.frame.maxY
    }

    private static var screenFrames: [CGRect] {
        NSScreen.screens.map(\.frame)
    }

    private static func selectionBounds(
        element: AXUIElement?,
        range: NSRange?,
        web: WebSelection?,
        windowBounds: NSRect?
    ) -> (precise: NSRect?, caret: NSRect?) {
        var precise: NSRect?
        var caret: NSRect?
        if let element {
            let ranges = selectionRanges(element, primary: range)
            for candidate in ranges where candidate.length > 0 {
                if let rect = bounds(of: candidate, in: element, windowBounds: windowBounds) {
                    precise = rect
                    break
                }
            }
            if precise == nil, let zero = ranges.first(where: { $0.length == 0 }) {
                caret = caretBounds(at: zero, in: element, windowBounds: windowBounds)
            }
        }
        if precise == nil, let web {
            var pairs = web.markerCandidates
            if let owner = web.markerOwner,
               !pairs.contains(where: { CFEqual($0.node, owner.node) && CFEqual($0.markers, owner.markers) }) {
                pairs.insert(owner, at: 0)
            }
            if let webArea = web.webArea {
                for pair in pairs where !CFEqual(pair.node, webArea) {
                    pairs.append((webArea, pair.markers))
                }
            }
            for pair in pairs {
                if let rect = markerBounds(of: pair.markers, in: pair.node, windowBounds: windowBounds) {
                    precise = rect
                    break
                }
            }
        }
        if precise == nil, let element {
            precise = ancestorTextSelectionBounds(of: element, windowBounds: windowBounds)
        }
        return (precise, caret)
    }

    private static func ancestorTextSelectionBounds(of element: AXUIElement, windowBounds: NSRect?) -> NSRect? {
        var node = element
        for _ in 0..<12 {
            guard let parent = attribute(node, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            let next = parent as! AXUIElement
            if CFEqual(next, node) { break }
            node = next
            AXUIElementSetMessagingTimeout(node, 0.12)
            let role = attribute(node, kAXRoleAttribute) as? String
            if role == kAXWindowRole { break }
            if role == kAXTextAreaRole || role == kAXTextFieldRole || role == "AXWebArea" {
                for candidate in selectionRanges(node) where candidate.length > 0 {
                    if let rect = bounds(of: candidate, in: node, windowBounds: windowBounds) {
                        return rect
                    }
                }
            }
            if role == "AXWebArea" { break }
        }
        return nil
    }

    // When focus stays on an outer AXScrollArea/AXGroup or is nil while reading web text,
    // search downward within strict node/time bounds for the active AXWebArea holding the selection.
    private static func descendantWebSelectionBounds(
        in root: AXUIElement,
        fallbackWindow: AXUIElement?,
        expectedText: String,
        windowBounds: NSRect?
    ) -> NSRect? {
        let trimmedExpected = expectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let deadline = ContinuousClock.now + .milliseconds(45)
        var roots: [AXUIElement] = [root]
        if let fallbackWindow, !CFEqual(fallbackWindow, root) {
            roots.append(fallbackWindow)
        }
        var firstFallback: NSRect?
        for start in roots {
            var queue: [(AXUIElement, Int)] = [(start, 0)]
            var visited = 0
            while !queue.isEmpty, visited < 80, ContinuousClock.now < deadline {
                let (node, depth) = queue.removeFirst()
                visited += 1
                AXUIElementSetMessagingTimeout(node, 0.12)
                let role = attribute(node, kAXRoleAttribute) as? String
                if role == "AXWebArea" {
                    let markers = attribute(node, kAXSelectedTextMarkerRangeAttribute)
                    let validMarkers = markers.flatMap { CFGetTypeID($0) == AXTextMarkerRangeGetTypeID() ? $0 : nil }
                    let markerText = validMarkers.flatMap {
                        parameter(kAXStringForTextMarkerRangeParameterizedAttribute, in: node, argument: $0) as? String
                    }
                    let selectedText = markerText ?? (attribute(node, kAXSelectedTextAttribute) as? String)
                    let rect = validMarkers.flatMap { markerBounds(of: $0, in: node, windowBounds: windowBounds) }
                        ?? selectionRanges(node).first(where: { $0.length > 0 })
                            .flatMap { bounds(of: $0, in: node, windowBounds: windowBounds) }
                    if let rect {
                        let trimmedActual = selectedText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if !trimmedActual.isEmpty, trimmedActual == trimmedExpected {
                            return rect
                        }
                        if firstFallback == nil, !trimmedActual.isEmpty || validMarkers != nil {
                            firstFallback = rect
                        }
                    }
                    continue
                }
                if depth < 8, let children = attribute(node, kAXChildrenAttribute) as? [AXUIElement] {
                    queue.append(contentsOf: children.prefix(24).map { ($0, depth + 1) })
                }
            }
            if let firstFallback { return firstFallback }
        }
        return firstFallback
    }

    private static func selectionRanges(_ element: AXUIElement, primary: NSRange? = nil) -> [NSRange] {
        var results: [NSRange] = []
        if let range = primary ?? selectionRange(element) {
            results.append(range)
        }
        if let values = attribute(element, kAXSelectedTextRangesAttribute) as? [AnyObject] {
            for item in values {
                guard CFGetTypeID(item) == AXValueGetTypeID() else { continue }
                var cfRange = CFRange()
                guard AXValueGetValue(item as! AXValue, .cfRange, &cfRange),
                      cfRange.location >= 0, cfRange.length >= 0 else { continue }
                let nsRange = NSRange(location: cfRange.location, length: cfRange.length)
                if !results.contains(nsRange) { results.append(nsRange) }
            }
        }
        return results
    }

    static func rangeBounds(for range: NSRange, query: (NSRange) -> NSRect?) -> NSRect? {
        if range.length > 0 {
            if let full = query(range) { return full }
            if range.length > 1,
               let trimmed = query(NSRange(location: range.location, length: range.length - 1)) {
                return trimmed
            }
            let first = query(NSRange(location: range.location, length: 1))
            let last = range.length > 1
                ? query(NSRange(location: range.location + range.length - 1, length: 1))
                : nil
            if let first, let last { return first.union(last) }
            return first ?? last
        }
        if let exact = query(range) { return exact }
        if let next = query(NSRange(location: range.location, length: 1)) { return next }
        if range.location > 0, let prev = query(NSRange(location: range.location - 1, length: 1)) {
            return prev
        }
        return nil
    }

    private static func bounds(of range: NSRange?, in element: AXUIElement, windowBounds: NSRect? = nil) -> NSRect? {
        guard let range, range.length > 0 else { return nil }
        return rangeBounds(for: range) { probe in
            guard let value = parameter(kAXBoundsForRangeParameterizedAttribute, in: element, range: probe) else {
                return nil
            }
            return screenRect(from: value, windowBounds: windowBounds)
        }
    }

    private static func caretBounds(at range: NSRange, in element: AXUIElement, windowBounds: NSRect? = nil) -> NSRect? {
        rangeBounds(for: NSRange(location: range.location, length: 0)) { probe in
            guard let value = parameter(kAXBoundsForRangeParameterizedAttribute, in: element, range: probe) else {
                return nil
            }
            return screenRect(from: value, windowBounds: windowBounds)
        }
    }

    private static func markerBounds(of markers: CFTypeRef, in element: AXUIElement, windowBounds: NSRect? = nil) -> NSRect? {
        if let value = parameter("AXBoundsForTextMarkerRange", in: element, argument: markers),
           let rect = screenRect(from: value, windowBounds: windowBounds) {
            return rect
        }
        guard CFGetTypeID(markers) == AXTextMarkerRangeGetTypeID() else { return nil }
        let markerRange = markers as! AXTextMarkerRange
        let start = AXTextMarkerRangeCopyStartMarker(markerRange)
        let end = AXTextMarkerRangeCopyEndMarker(markerRange)
        let startRange = AXTextMarkerRangeCreate(nil, start, start)
        let endRange = AXTextMarkerRangeCreate(nil, end, end)
        let startRect = parameter("AXBoundsForTextMarkerRange", in: element, argument: startRange)
            .flatMap { screenRect(from: $0, windowBounds: windowBounds) }
        let endRect = parameter("AXBoundsForTextMarkerRange", in: element, argument: endRange)
            .flatMap { screenRect(from: $0, windowBounds: windowBounds) }
        if let startRect, let endRect { return startRect.union(endRect) }
        return startRect ?? endRect
    }

    private static func elementScreenFrame(_ element: AXUIElement) -> NSRect? {
        if let frameValue = attribute(element, "AXFrame"),
           let rect = screenRect(from: frameValue) {
            return rect
        }
        guard let position = attribute(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions),
              let top = primaryScreenTop else { return nil }
        return normalizedScreenRect(fromCG: CGRect(origin: origin, size: dimensions),
                                    primaryScreenTop: top, screens: screenFrames)
    }

    private static func screenRect(from value: CFTypeRef, windowBounds: NSRect? = nil) -> NSRect? {
        var rect = CGRect.zero
        guard CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cgRect, &rect),
              let top = primaryScreenTop else { return nil }
        return normalizedScreenRect(fromCG: rect, primaryScreenTop: top, screens: screenFrames,
                                    windowBounds: windowBounds)
    }

    static func normalizedScreenRect(
        fromCG cgRect: CGRect,
        primaryScreenTop: CGFloat,
        screens: [CGRect],
        windowBounds: NSRect? = nil
    ) -> NSRect? {
        guard cgRect.origin.x.isFinite, cgRect.origin.y.isFinite,
              cgRect.size.width.isFinite, cgRect.size.height.isFinite,
              cgRect.width >= 0, cgRect.height >= 0,
              (cgRect.width > 0 || cgRect.height > 0) else { return nil }
        if cgRect.origin == .zero, cgRect.width <= 1, cgRect.height <= 1 { return nil }
        let appKit = NSRect(x: cgRect.origin.x, y: primaryScreenTop - cgRect.maxY,
                            width: cgRect.width, height: cgRect.height)
        return normalizedAppKitRect(appKit, screens: screens, windowBounds: windowBounds)
    }

    static func normalizedAppKitRect(
        _ rect: NSRect,
        screens: [CGRect],
        windowBounds: NSRect? = nil
    ) -> NSRect? {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite,
              rect.width >= 0, rect.height >= 0,
              (rect.width > 0 || rect.height > 0) else { return nil }
        var normalized = NSRect(x: rect.minX, y: rect.minY,
                                width: max(rect.width, 1), height: max(rect.height, 1))
        if let windowBounds, !windowBounds.isEmpty {
            guard windowBounds.insetBy(dx: -4, dy: -4).intersects(normalized) else { return nil }
            let clipped = normalized.intersection(windowBounds)
            if !clipped.isNull {
                normalized = NSRect(x: clipped.minX, y: clipped.minY,
                                    width: max(clipped.width, 1), height: max(clipped.height, 1))
            }
        }
        guard screens.contains(where: { $0.intersects(normalized) }) else { return nil }
        return normalized
    }

    private static let compactElementRoles: Set<String> = [
        kAXTextFieldRole, kAXComboBoxRole, "AXSearchField", kAXStaticTextRole, kAXCellRole,
    ]

    static func resolvedAnchorBounds(
        preciseSelection: NSRect?,
        caretBounds: NSRect?,
        elementFrame: NSRect?,
        elementRole: String?,
        windowFrame: NSRect?,
        pointer: NSPoint?
    ) -> NSRect? {
        if let preciseSelection { return preciseSelection }
        if let caretBounds { return caretBounds }

        let clippedElement: NSRect? = {
            guard let elementFrame, !elementFrame.isEmpty else { return nil }
            guard let windowFrame, !windowFrame.isEmpty else { return elementFrame }
            let overlap = elementFrame.intersection(windowFrame)
            return (!overlap.isNull && !overlap.isEmpty) ? overlap : nil
        }()

        if let element = clippedElement {
            let isCompactRole = elementRole.map(compactElementRoles.contains) ?? false
            let isSmallComparedToWindow = windowFrame.map { element.height < $0.height * 0.65 } ?? true
            let isCompact = isCompactRole || element.height <= 140 || (element.height <= 240 && isSmallComparedToWindow)
            if isCompact {
                return element
            }
        }

        if let container = clippedElement ?? windowFrame, !container.isEmpty {
            if let pointer, container.insetBy(dx: -8, dy: -8).contains(pointer) {
                return NSRect(origin: pointer, size: .zero)
            }
            return NSRect(x: container.midX, y: container.minY + container.height * 0.62, width: 0, height: 0)
        }
        return nil
    }

    static func selectionText(in element: AXUIElement, range: NSRange?) -> String? {
        if let text = attribute(element, kAXSelectedTextAttribute) as? String, usableSelection(text) { return text }
        guard let range, range.length > 0, range.location != NSNotFound else { return nil }
        let plain = parameter(kAXStringForRangeParameterizedAttribute, in: element, range: range) as? String
        if let plain, plain.utf16.count == range.length, usableSelection(plain) { return plain }
        let rich = parameter(kAXAttributedStringForRangeParameterizedAttribute, in: element, range: range) as? NSAttributedString
        if let rich, rich.length == range.length, usableSelection(rich.string) { return rich.string }
        guard let value = attribute(element, kAXValueAttribute) as? String else { return nil }
        return selectedSubstring(in: value, range: range).flatMap { usableSelection($0) ? $0 : nil }
    }

    static func selectedSubstring(in value: String, range: NSRange) -> String? {
        guard range.location >= 0, range.length > 0, range.location <= value.utf16.count,
              range.length <= value.utf16.count - range.location,
              let indices = Range(range, in: value) else { return nil }
        let text = String(value[indices])
        return text.utf16.count == range.length ? text : nil
    }

    /// Check before dismissing the panel so a copy-only fallback can leave it open.
    public func prepare() -> Result {
        if isLocal { return localInputIsAvailable ? .posted : .unavailable }
        guard let application, !application.isTerminated else { return .unavailable }
        guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else {
            return .accessibilityRequired
        }
        return focusState != .nonInput ? .posted : .noInputFocus
    }

    /// Marker attached to synthetic keyboard events posted by Asky so the snippet event tap ignores them.
    public nonisolated static let syntheticEventUserData: Int64 = 0x41534B59

    /// `.posted` means the shortcut was delivered, not that the receiving app accepted its content.
    public func paste(expectedChangeCount: Int) async -> Result {
        await paste(expectedChangeCount: expectedChangeCount, validateFocus: nil)
    }

    /// Pastes and optionally moves the caret left to satisfy a `{cursor}` snippet placeholder.
    public func pasteText(
        expectedChangeCount: Int,
        cursorStepsFromEnd: Int? = nil,
        trailingUTF16Count: Int? = nil
    ) async -> Result {
        let outcome = await paste(expectedChangeCount: expectedChangeCount)
        guard outcome == .posted else { return outcome }
        if isLocal {
            if let localEditor, let trailingUTF16Count, trailingUTF16Count > 0 {
                let current = localEditor.selectedRange()
                let targetLocation = max(0, current.location - trailingUTF16Count)
                localEditor.setSelectedRange(NSRange(location: targetLocation, length: 0))
            }
            return .posted
        }
        if let steps = cursorStepsFromEnd, steps > 0 {
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled,
                  let application, !application.isTerminated,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier else {
                return .posted
            }
            Self.postLeftArrowSteps(steps)
        }
        return .posted
    }

    public static func postLeftArrowSteps(_ steps: Int) {
        let clamped = min(max(steps, 0), 512)
        guard clamped > 0, let source = CGEventSource(stateID: .combinedSessionState) else { return }
        for _ in 0..<clamped {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 123, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 123, keyDown: false) else { break }
            down.flags = []
            up.flags = []
            down.setIntegerValueField(.eventSourceUserData, value: syntheticEventUserData)
            up.setIntegerValueField(.eventSourceUserData, value: syntheticEventUserData)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    func paste(expectedChangeCount: Int, validateFocus: (@MainActor () async -> Bool)?) async -> Result {
        if isLocal {
            guard !Task.isCancelled, localInputIsAvailable,
                  let localWindow, let localEditor,
                  NSPasteboard.general.changeCount == expectedChangeCount else { return .unavailable }
            localWindow.makeKeyAndOrderFront(nil)
            guard localWindow.makeFirstResponder(localEditor),
                  localWindow.firstResponder === localEditor, validateFocus == nil else { return .noInputFocus }
            // Dispatch through the editor so composer attachment handling and bindings still run.
            localEditor.paste(nil)
            return .posted
        }
        guard let application, !application.isTerminated else { return .unavailable }
        guard AXIsProcessTrusted() else { return .accessibilityRequired }
        guard focusState != .nonInput else { return .noInputFocus }
        application.activate()
        try? await Task.sleep(for: .milliseconds(80))
        for _ in 0..<10 {
            guard !Task.isCancelled, !application.isTerminated,
                  NSPasteboard.general.changeCount == expectedChangeCount else { return .unavailable }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier {
                if let validateFocus {
                    guard await validateFocus(), !Task.isCancelled else { return .noInputFocus }
                } else if Self.focusedInput(in: application) == .nonInput { return .noInputFocus }
                guard let source = CGEventSource(stateID: .privateState),
                      let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else { return .unavailable }
                // Match a physical shortcut after restoring focus. PID delivery bypasses parts of
                // normal key routing in custom/Chromium clients, so it is not used for this path.
                down.flags = .maskCommand
                up.flags = .maskCommand
                down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
                up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier,
                      NSPasteboard.general.changeCount == expectedChangeCount else { return .unavailable }
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
                return .posted
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return .unavailable
    }

    nonisolated private static let nonInputRoles: Set<String> = [
        kAXButtonRole,
        kAXRadioButtonRole,
        kAXCheckBoxRole,
        kAXPopUpButtonRole,
        kAXMenuButtonRole,
        kAXSliderRole,
        kAXIncrementorRole,
        kAXColorWellRole,
        kAXDisclosureTriangleRole,
        kAXTabGroupRole,
        kAXToolbarRole,
        kAXMenuBarRole,
        kAXMenuBarItemRole,
        kAXMenuRole,
        kAXMenuItemRole,
        kAXStaticTextRole,
        kAXImageRole,
        kAXProgressIndicatorRole,
        kAXBusyIndicatorRole,
        kAXValueIndicatorRole,
        kAXRelevanceIndicatorRole,
        kAXLevelIndicatorRole,
    ]

    /// WeChat exposes text-bearing elements as AXButton with a readable selection range,
    /// but marks selected text/value as non-settable. Container, web, canvas, terminal, and
    /// Finder views also accept Cmd-V without exposing a text selection range; only explicit
    /// non-input controls without a selection range can prove there is no paste target.
    nonisolated static func classify(role: String?, enabled: Bool?, selectedTextSettable: Bool,
                         hasSelectionRange: Bool, hasEditableAncestor: Bool = false) -> FocusState {
        if enabled == false { return .nonInput }
        if selectedTextSettable || hasEditableAncestor { return .input }
        guard let role else { return .unknown }
        if [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"].contains(role) { return .input }
        if hasSelectionRange { return .unknown }
        return nonInputRoles.contains(role) ? .nonInput : .unknown
    }

    nonisolated static func focusedInput(in application: NSRunningApplication) -> FocusState {
        guard AXIsProcessTrusted() else { return .unknown }
        let app = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.12)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .unknown }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.12)
        var enabled: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabled)
        var role: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        let canReplace = isAttributeSettable(element, kAXSelectedTextAttribute)
            || isAttributeSettable(element, kAXValueAttribute)
        return classify(role: role as? String, enabled: enabled as? Bool,
                        selectedTextSettable: canReplace, hasSelectionRange: selectionRange(element) != nil,
                        hasEditableAncestor: hasEditableAncestor(element))
    }

    nonisolated static func selectionRange(_ element: AXUIElement) -> NSRange? {
        var selection: CFTypeRef?
        var range = CFRange()
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selection) == .success,
              let selection, CFGetTypeID(selection) == AXValueGetTypeID(),
              AXValueGetValue(selection as! AXValue, .cfRange, &range),
              range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }
}

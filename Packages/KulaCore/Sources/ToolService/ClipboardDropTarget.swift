import AppKit
import ApplicationServices

/// Converts a rejected drop over an identifiable editor into a normal paste.
/// Never clicks the target: a synthetic click could press Send or another unrelated control.
/// The handle is immutable. All AX messages run on the dedicated queue.
public struct ClipboardDropTarget: @unchecked Sendable {
    static let queue = DispatchQueue(label: "app.asky.clipboard-drop", qos: .userInitiated)
    private static let feishu = "com.bytedance.macos.feishu"

    static func run<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: body()) }
        }
    }

    private let application: NSRunningApplication
    private let element: AXUIElement
    private let point: CGPoint

    struct NativeText: Sendable, Equatable {
        let pid: pid_t
        let text: String

        func allowsFallback(after drop: Self?, sameEditor: Bool) -> Bool {
            sameEditor && self == drop
        }
    }

    private let nativeText: NativeText?
    public var canVerifyNativeTextDrop: Bool { nativeText != nil }

    public func hasUnchangedText(since previous: Self) -> Bool {
        previous.nativeText?.allowsFallback(after: nativeText, sameEditor: CFEqual(element, previous.element)) == true
    }

    @MainActor public static func capture(at screenPoint: CGPoint) async -> Self? {
        guard let screen = NSScreen.screens.first else { return nil }
        let point = CGPoint(x: screenPoint.x, y: screen.frame.maxY - screenPoint.y)
        return await run { capture(point, nativeTextOnly: false) }
    }

    static func captureNativeTextDrop(at point: CGPoint) -> Self? {
        guard let target = capture(point, nativeTextOnly: true), target.canVerifyNativeTextDrop else { return nil }
        return target
    }

    static func candidate(at point: CGPoint, nativeTextOnly: Bool, listing: [[String: Any]]?,
                          bundle: (pid_t) -> String?) -> pid_t? {
        guard let listing,
              let pid = AXWindowHelper.topmostWindowOwnerPID(at: point, listing: listing),
              pid > 0, pid != getpid() else { return nil }
        let identifier = bundle(pid)
        guard identifier != Bundle.main.bundleIdentifier,
              !nativeTextOnly || identifier == feishu else { return nil }
        return pid
    }

    private static func capture(_ point: CGPoint, nativeTextOnly: Bool) -> Self? {
        // AppKit's drag image floats above the actual destination and ignores mouse events.
        let dragLayer = Int(CGWindowLevelForKey(.draggingWindow))
        let listing = AXWindowHelper.onScreenWindowListing()?.filter {
            ($0[kCGWindowLayer as String] as? Int) != dragLayer
        }
        guard let pid = candidate(at: point, nativeTextOnly: nativeTextOnly, listing: listing,
                                  bundle: { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }),
              let application = NSRunningApplication(processIdentifier: pid), !application.isTerminated,
              AXIsProcessTrusted() else { return nil }
        // Scope hit testing to the proven external PID. A window changing z-order
        // between the CG listing and the AX call must never re-enter our own views.
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        var hit: AXUIElement?
        var owner: pid_t = 0
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
              let hit, AXUIElementGetPid(hit, &owner) == .success, owner == pid,
              let input = inputAncestor(of: hit) ?? customInput(near: hit, point: point),
              contains(input, point: point) else { return nil }
        var nativeText: NativeText?
        if application.bundleIdentifier == feishu, (value(input, kAXRoleAttribute) as? String) == kAXTextAreaRole,
           let text = value(input, kAXValueAttribute) as? String {
            nativeText = NativeText(pid: pid, text: text)
        }
        return Self(application: application, element: input, point: point, nativeText: nativeText)
    }

    @MainActor
    public func paste(expectedChangeCount: Int) async -> ClipboardPasteTarget.Result {
        guard AXIsProcessTrusted() else { return .accessibilityRequired }
        guard !application.isTerminated, await Self.run({ Self.contains(element, point: point) }),
              !Task.isCancelled, ClipboardAccess.changeCount == expectedChangeCount else { return .unavailable }
        application.activate()
        for _ in 0..<12 {
            guard !Task.isCancelled, ClipboardAccess.changeCount == expectedChangeCount else { return .unavailable }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier else { return .unavailable }
        // Request editor focus semantically; never dispatch a mouse click at an untrusted drop point.
        await Self.run { _ = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) }
        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled, let focus = await Self.run({ () -> ClipboardPasteTarget.FocusState? in
            guard focusedInputContainsPoint() else { return nil }
            placeCaretIfSupported()
            return ClipboardPasteTarget.focusedInput(in: application)
        }), !Task.isCancelled, NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier,
              NSApp.keyWindow?.isVisible != true else { return .noInputFocus }
        let target = ClipboardPasteTarget(application: application, focusState: focus)
        return await target.paste(expectedChangeCount: expectedChangeCount) {
            await Self.run {
                ClipboardPasteTarget.focusedInput(in: application) != .nonInput && focusedInputContainsPoint()
                    && (nativeText == nil || (Self.value(element, kAXValueAttribute) as? String) == nativeText?.text)
            }
        }
    }

    private func focusedInputContainsPoint() -> Bool {
        guard !application.isTerminated else { return false }
        let app = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.12)
        guard let focused = Self.value(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID(),
              let input = Self.inputAncestor(of: focused as! AXUIElement) else { return false }
        return Self.contains(input, point: point)
    }

    private func placeCaretIfSupported() {
        var position = point
        guard let parameter = AXValueCreate(.cgPoint, &position) else { return }
        var value: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(element, kAXRangeForPositionParameterizedAttribute as CFString,
                                                      parameter, &value) == .success,
           let value, CFGetTypeID(value) == AXValueGetTypeID() {
            var range = CFRange()
            if AXValueGetValue(value as! AXValue, .cfRange, &range), range.location != kCFNotFound {
                range.length = 0
                if let selection = AXValueCreate(.cfRange, &range),
                   AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, selection) == .success { return }
            }
        }
        // Chromium/WebKit editors can expose text markers instead of integer selection ranges.
        var marker: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, "AXTextMarkerForPosition" as CFString,
                                                         parameter, &marker) == .success, let marker else { return }
        var selection: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(element, "AXTextMarkerRangeForUnorderedTextMarkers" as CFString,
                                                      [marker, marker] as CFArray, &selection) == .success, let selection {
            _ = AXUIElementSetAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, selection)
        }
    }

    private static func inputAncestor(of start: AXUIElement) -> AXUIElement? {
        var current = start
        var editableFallback: AXUIElement?
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(150))
        for _ in 0..<10 {
            guard ContinuousClock.now < deadline else { return editableFallback }
            AXUIElementSetMessagingTimeout(current, 0.12)
            if (value(current, kAXEnabledAttribute) as? Bool) == false { return editableFallback }
            let role = value(current, kAXRoleAttribute) as? String
            // Chromium's content group may advertise selectedText before its enclosing
            // textarea. Normalize both hit testing and focused-element lookup to the editor.
            if role.map({ [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains($0) }) == true {
                return current
            }
            var editable = DarwinBoolean(false)
            if editableFallback == nil,
               AXUIElementIsAttributeSettable(current, kAXSelectedTextAttribute as CFString, &editable) == .success,
               editable.boolValue { editableFallback = current }
            guard let parent = value(current, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return editableFallback }
            current = parent as! AXUIElement
        }
        return editableFallback
    }

    private static func contains(_ element: AXUIElement, point: CGPoint) -> Bool {
        guard let own = frame(element) else { return false }
        if let region = terminalRegion(of: element, own: own) { return region.contains(point) }
        if (value(element, kAXRoleAttribute) as? String) == kAXTextAreaRole {
            var pid: pid_t = 0
            if AXUIElementGetPid(element, &pid) == .success,
               NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.bytedance.macos.feishu" {
                return feishuEditorBounds(input: own, ancestors: parentFrames(of: element)).contains(point)
            }
        }
        return own.contains(point)
    }

    /// Native terminal renderers use a tiny helper text field at the caret. Its enclosing
    /// terminal pane is the drop surface; expanding arbitrary small text fields is unsafe.
    private static func terminalRegion(of element: AXUIElement, own: CGRect) -> CGRect? {
        guard (value(element, kAXDescriptionAttribute) as? String) == "Terminal input" else { return nil }
        return terminalBounds(input: own, ancestors: parentFrames(of: element))
    }

    private static func parentFrames(of element: AXUIElement) -> [CGRect] {
        var parents: [CGRect] = []
        var current = element
        for _ in 0..<3 {
            guard let parent = value(current, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            current = parent as! AXUIElement
            if let rect = frame(current) { parents.append(rect) }
        }
        return parents
    }

    /// The empty composer exposes only a 22 pt text line. Include its nearby vertical padding,
    /// keeping the text wrapper's width so Send and the adjacent controls remain excluded.
    static func feishuEditorBounds(input: CGRect, ancestors: [CGRect]) -> CGRect {
        guard input.height <= 48,
              let wrapper = ancestors.first(where: {
                  $0.contains(input) && $0.width <= input.width + 32 && $0.height <= input.height + 32
              }) else { return input }
        let container = ancestors.first {
            $0.contains(wrapper) && $0.height > wrapper.height && $0.height <= input.height + 48
        } ?? wrapper
        let top = max(container.minY, input.minY - 16)
        let bottom = min(container.maxY, input.maxY + 16)
        return CGRect(x: wrapper.minX, y: top, width: wrapper.width, height: max(0, bottom - top))
    }

    static func terminalBounds(input: CGRect, ancestors: [CGRect]) -> CGRect {
        guard input.width < 24, input.height <= 32 else { return input }
        return ancestors.first { $0.width >= 80 && $0.height >= 40 && $0.contains(input) } ?? input
    }

    private static func customInput(near hit: AXUIElement, point: CGPoint) -> AXUIElement? {
        var pid: pid_t = 0
        AXUIElementGetPid(hit, &pid)
        let feishu = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.bytedance.macos.feishu"
        func matches(_ node: AXUIElement) -> Bool {
            let recognized = (value(node, kAXDescriptionAttribute) as? String) == "Terminal input"
                || (feishu && (value(node, kAXRoleAttribute) as? String) == kAXTextAreaRole)
            return recognized && (value(node, kAXEnabledAttribute) as? Bool) != false && contains(node, point: point)
        }
        if AXUIElementGetPid(hit, &pid) == .success {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.12)
            if let focused = value(app, kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() {
                let input = focused as! AXUIElement
                AXUIElementSetMessagingTimeout(input, 0.12)
                if matches(input) { return input }
            }
        }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(150))
        var root = hit
        for _ in 0..<3 {
            var queue: [(AXUIElement, Int)] = [(root, 0)]
            var visited = 0
            while !queue.isEmpty, visited < 160, ContinuousClock.now < deadline {
                let (node, depth) = queue.removeFirst()
                visited += 1
                AXUIElementSetMessagingTimeout(node, 0.12)
                if matches(node) { return node }
                if depth < 5, let children = value(node, kAXChildrenAttribute) as? [AXUIElement] {
                    queue += children.map { ($0, depth + 1) }
                }
            }
            guard ContinuousClock.now < deadline else { return nil }
            guard let parent = value(root, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            root = parent as! AXUIElement
        }
        return nil
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = value(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = value(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
        return CGRect(origin: origin, size: dimensions)
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementSetMessagingTimeout(element, 0.12)
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }
}

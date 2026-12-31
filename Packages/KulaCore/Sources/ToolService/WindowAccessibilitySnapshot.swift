import AppKit
import ApplicationServices
import Foundation
import os

/// Bounded, read-only Accessibility semantic snapshot of an external application's primary window.
///
/// All system Accessibility (`AXUIElement`) IPC calls are strictly encapsulated inside `ToolService`
/// (E1), executed off Swift's cooperative pool on a dedicated GCD queue (E27/E30), never activate or
/// raise the target application, and enforce hard node-count (1500), messaging-timeout (0.15s),
/// wall-clock watchdog (1.5s), and Markdown outline length (4000 chars) limits.
public struct WindowAccessibilitySnapshot: Sendable, Equatable, Codable {
    public static let defaultMessagingTimeout: Float = 0.15
    public static let defaultMaxVisitedNodes: Int = 1500
    public static let defaultHardTimeoutSeconds: TimeInterval = 1.5
    public static let defaultMaxOutlineCharacters: Int = 4000
    public static let defaultMaxSelectedTextCharacters: Int = 2000

    public struct Limits: Sendable, Equatable {
        public let messagingTimeout: Float
        public let maxVisitedNodes: Int
        public let hardTimeoutSeconds: TimeInterval
        public let maxOutlineCharacters: Int
        public let maxSelectedTextCharacters: Int
        public let maxDepth: Int
        public let maxChildrenPerContainer: Int

        public init(
            messagingTimeout: Float = WindowAccessibilitySnapshot.defaultMessagingTimeout,
            maxVisitedNodes: Int = WindowAccessibilitySnapshot.defaultMaxVisitedNodes,
            hardTimeoutSeconds: TimeInterval = WindowAccessibilitySnapshot.defaultHardTimeoutSeconds,
            maxOutlineCharacters: Int = WindowAccessibilitySnapshot.defaultMaxOutlineCharacters,
            maxSelectedTextCharacters: Int = WindowAccessibilitySnapshot.defaultMaxSelectedTextCharacters,
            maxDepth: Int = 24,
            maxChildrenPerContainer: Int = 80
        ) {
            self.messagingTimeout = max(0.02, messagingTimeout)
            self.maxVisitedNodes = max(1, maxVisitedNodes)
            self.hardTimeoutSeconds = max(0.05, hardTimeoutSeconds)
            self.maxOutlineCharacters = max(64, maxOutlineCharacters)
            self.maxSelectedTextCharacters = max(64, maxSelectedTextCharacters)
            self.maxDepth = max(1, maxDepth)
            self.maxChildrenPerContainer = max(1, maxChildrenPerContainer)
        }

        public static let standard = Limits()
    }

    public let pid: Int32
    public let bundleIdentifier: String?
    public let localizedName: String
    public let windowTitle: String
    public let selectedText: String?
    public let semanticOutlineMarkdown: String
    public let visitedNodeCount: Int
    public let isTruncated: Bool
    public let capturedAt: Date

    public init(
        pid: Int32,
        bundleIdentifier: String?,
        localizedName: String,
        windowTitle: String,
        selectedText: String?,
        semanticOutlineMarkdown: String,
        visitedNodeCount: Int,
        isTruncated: Bool,
        capturedAt: Date = Date()
    ) {
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.localizedName = localizedName
        self.windowTitle = windowTitle
        self.selectedText = selectedText
        self.semanticOutlineMarkdown = semanticOutlineMarkdown
        self.visitedNodeCount = visitedNodeCount
        self.isTruncated = isTruncated
        self.capturedAt = capturedAt
    }

    /// Captures a bounded semantic snapshot of `pid`'s primary window without activating it.
    /// Returns `nil` when Accessibility access is unavailable, no window can be read, or the hard
    /// watchdog timeout fires before a usable snapshot completes.
    public static func capture(
        pid: pid_t,
        bundleIdentifier: String? = nil,
        localizedName: String? = nil,
        limits: Limits = .standard
    ) async -> WindowAccessibilitySnapshot? {
        // Never read this process's own accessibility tree from the background snapshot queue:
        // HIServices answers same-process requests in-process on the calling thread and can
        // re-enter `@MainActor` SwiftUI, tripping the Swift Concurrency isolation assertion.
        guard pid > 0, pid != getpid() else { return nil }
        let appInfo = resolveApplicationMetadata(
            pid: pid,
            bundleIdentifier: bundleIdentifier,
            localizedName: localizedName
        )
        return await capture(
            pid: pid,
            bundleIdentifier: appInfo.bundleIdentifier,
            localizedName: appInfo.localizedName,
            limits: limits,
            reader: SystemAXTreeReader(pid: pid, messagingTimeout: limits.messagingTimeout)
        )
    }

    // MARK: - Internal Testable Tree Abstraction

    struct RawNode: Sendable {
        let role: String
        let subrole: String?
        let title: String?
        let descriptionText: String?
        let value: String?
        let selectedText: String?
        let childIDs: [Int]
    }

    protocol TreeReader: Sendable {
        func readRoot() -> (windowTitle: String, focusedSelectedText: String?, rootID: Int)?
        func readNode(id: Int, maxChildren: Int) -> RawNode?
    }

    private static let workerQueue = DispatchQueue(
        label: "app.kulahere.Asky.window-ax-snapshot",
        qos: .userInitiated,
        attributes: .concurrent
    )

    static func capture(
        pid: pid_t,
        bundleIdentifier: String?,
        localizedName: String,
        limits: Limits = .standard,
        reader: any TreeReader
    ) async -> WindowAccessibilitySnapshot? {
        let cancelFlag = OSAllocatedUnfairLock(initialState: false)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let gate = OSAllocatedUnfairLock<CheckedContinuation<WindowAccessibilitySnapshot?, Never>?>(
                    initialState: continuation
                )
                let finish: @Sendable (WindowAccessibilitySnapshot?) -> Void = { result in
                    let pending = gate.withLock { state -> CheckedContinuation<WindowAccessibilitySnapshot?, Never>? in
                        let current = state
                        state = nil
                        return current
                    }
                    pending?.resume(returning: result)
                }

                let watchdog = Task {
                    do { try await Task.sleep(for: .seconds(limits.hardTimeoutSeconds)) }
                    catch { return }
                    cancelFlag.withLock { $0 = true }
                    finish(nil)
                }

                workerQueue.async {
                    let deadline = ContinuousClock.now + .milliseconds(Int((limits.hardTimeoutSeconds * 1000).rounded()))
                    let result = collectSync(
                        pid: pid,
                        bundleIdentifier: bundleIdentifier,
                        localizedName: localizedName,
                        limits: limits,
                        reader: reader,
                        deadline: deadline,
                        isCancelled: { cancelFlag.withLock { $0 } }
                    )
                    watchdog.cancel()
                    finish(result)
                }
            }
        } onCancel: {
            cancelFlag.withLock { $0 = true }
        }
    }

    private static func resolveApplicationMetadata(
        pid: pid_t,
        bundleIdentifier: String?,
        localizedName: String?
    ) -> (bundleIdentifier: String?, localizedName: String) {
        if let bundleIdentifier, let localizedName, !localizedName.isEmpty {
            return (bundleIdentifier, localizedName)
        }
        let running = NSRunningApplication(processIdentifier: pid)
        let resolvedBundle = bundleIdentifier ?? running?.bundleIdentifier
        let resolvedName = (localizedName?.isEmpty == false ? localizedName : nil)
            ?? running?.localizedName
            ?? "PID \(pid)"
        return (resolvedBundle, resolvedName)
    }

    private static let transparentContainerRoles: Set<String> = [
        "AXGroup",
        "AXSplitGroup",
        "AXScrollArea",
        "AXLayoutArea",
        "AXLayoutItem",
        "AXGenericElement",
        "AXUnknown",
        "AXWindow",
        "AXSheet",
        "AXDrawer",
    ]

    private static let secureRoles: Set<String> = [
        "AXSecureTextField",
    ]

    private static func collectSync(
        pid: pid_t,
        bundleIdentifier: String?,
        localizedName: String,
        limits: Limits,
        reader: any TreeReader,
        deadline: ContinuousClock.Instant,
        isCancelled: () -> Bool
    ) -> WindowAccessibilitySnapshot? {
        guard !isCancelled(), ContinuousClock.now < deadline else { return nil }
        guard let root = reader.readRoot() else { return nil }

        var selectedText = normalizeSelectedText(root.focusedSelectedText, limit: limits.maxSelectedTextCharacters)
        var outlineLines: [String] = []
        var outlineCharCount = 0
        var lastEmittedLine: String?
        var visitedNodeCount = 0
        var isTruncated = false
        var visitedIDs: Set<Int> = []
        visitedIDs.reserveCapacity(min(limits.maxVisitedNodes, 256))

        // Explicit DFS stack: (nodeID, treeDepth, semanticIndentLevel)
        var stack: [(id: Int, depth: Int, indent: Int)] = [(root.rootID, 0, 0)]
        stack.reserveCapacity(128)

        while let frame = stack.popLast() {
            if isCancelled() || ContinuousClock.now >= deadline {
                isTruncated = true
                break
            }
            if visitedNodeCount >= limits.maxVisitedNodes {
                isTruncated = true
                break
            }
            guard visitedIDs.insert(frame.id).inserted else { continue }
            visitedNodeCount += 1

            guard let node = reader.readNode(id: frame.id, maxChildren: limits.maxChildrenPerContainer) else {
                continue
            }

            if selectedText == nil,
               let candidateSelected = normalizeSelectedText(node.selectedText, limit: limits.maxSelectedTextCharacters) {
                selectedText = candidateSelected
            }

            let emitted = formatOutlineLine(node: node, indent: frame.indent)
            let nextIndent: Int
            if let line = emitted {
                nextIndent = min(frame.indent + 1, 6)
                if line != lastEmittedLine {
                    let additionCost = line.count + (outlineLines.isEmpty ? 0 : 1)
                    if outlineCharCount + additionCost <= limits.maxOutlineCharacters {
                        outlineLines.append(line)
                        outlineCharCount += additionCost
                        lastEmittedLine = line
                    } else {
                        let remaining = limits.maxOutlineCharacters - outlineCharCount - (outlineLines.isEmpty ? 0 : 1)
                        if remaining >= 12 {
                            let clipped = String(line.prefix(max(0, remaining - 1))) + "…"
                            outlineLines.append(clipped)
                            outlineCharCount += clipped.count + (outlineLines.count > 1 ? 1 : 0)
                        }
                        isTruncated = true
                        // Keep scanning only if we still haven't found selectedText and still have budget,
                        // otherwise halt once the outline budget is full.
                        if selectedText != nil {
                            break
                        }
                    }
                }
            } else {
                nextIndent = frame.indent
            }

            if frame.depth < limits.maxDepth, !node.childIDs.isEmpty {
                for childID in node.childIDs.reversed() {
                    if !visitedIDs.contains(childID) {
                        stack.append((childID, frame.depth + 1, nextIndent))
                    }
                }
            }
        }

        let outline = outlineLines.joined(separator: "\n")
        let boundedOutline = outline.count > limits.maxOutlineCharacters
            ? String(outline.prefix(limits.maxOutlineCharacters))
            : outline

        return WindowAccessibilitySnapshot(
            pid: pid,
            bundleIdentifier: bundleIdentifier,
            localizedName: localizedName,
            windowTitle: collapseWhitespace(root.windowTitle, maxLength: 240),
            selectedText: selectedText,
            semanticOutlineMarkdown: boundedOutline,
            visitedNodeCount: visitedNodeCount,
            isTruncated: isTruncated
        )
    }

    private static func formatOutlineLine(node: RawNode, indent: Int) -> String? {
        let isSecure = secureRoles.contains(node.role) || (node.subrole.map { secureRoles.contains($0) } ?? false)
        let roleLabel = normalizedRoleName(node.role)
        let rawTitle = firstNonEmpty(node.title, node.descriptionText)
        let cleanTitle = rawTitle.map { collapseWhitespace($0, maxLength: 160) }
        let cleanValue: String?
        if isSecure {
            cleanValue = "[redacted]"
        } else if let rawValue = node.value {
            let collapsed = collapseWhitespace(rawValue, maxLength: 180)
            if collapsed.isEmpty || collapsed == cleanTitle {
                cleanValue = nil
            } else {
                cleanValue = collapsed
            }
        } else {
            cleanValue = nil
        }

        let hasContent = (cleanTitle?.isEmpty == false) || (cleanValue?.isEmpty == false)
        if transparentContainerRoles.contains(node.role) && !hasContent {
            return nil
        }
        guard !roleLabel.isEmpty || hasContent else { return nil }

        var parts: [String] = []
        if !roleLabel.isEmpty {
            parts.append(roleLabel)
        }
        if let cleanTitle, !cleanTitle.isEmpty {
            parts.append(cleanTitle)
        }
        if let cleanValue, !cleanValue.isEmpty {
            parts.append(cleanValue)
        }
        guard !parts.isEmpty else { return nil }

        let prefix = String(repeating: "  ", count: min(max(0, indent), 6)) + "- "
        return prefix + parts.joined(separator: " · ")
    }

    private static func normalizedRoleName(_ role: String) -> String {
        let trimmed = role.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("AX"), trimmed.count > 2 {
            return String(trimmed.dropFirst(2))
        }
        return trimmed
    }

    private static func firstNonEmpty(_ candidates: String?...) -> String? {
        for candidate in candidates {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private static func normalizeSelectedText(_ raw: String?, limit: Int) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count <= limit { return trimmed }
        return String(trimmed.prefix(limit))
    }

    private static func collapseWhitespace(_ raw: String, maxLength: Int) -> String {
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if collapsed.count <= maxLength {
            return collapsed
        }
        return String(collapsed.prefix(max(0, maxLength - 1))) + "…"
    }
}

// MARK: - Live System AXUIElement Reader (strictly confined to ToolService per E1)

private final class SystemAXTreeReader: WindowAccessibilitySnapshot.TreeReader, @unchecked Sendable {
    private let pid: pid_t
    private let messagingTimeout: Float
    private let lock = NSLock()
    private var elementsByID: [Int: AXUIElement] = [:]
    private var nextID: Int = 1

    private static let queriedAttributes: [String] = [
        kAXRoleAttribute,
        kAXSubroleAttribute,
        kAXTitleAttribute,
        kAXDescriptionAttribute,
        kAXValueAttribute,
        kAXSelectedTextAttribute,
        kAXVisibleChildrenAttribute,
        kAXChildrenAttribute,
    ]

    init(pid: pid_t, messagingTimeout: Float) {
        self.pid = pid
        self.messagingTimeout = messagingTimeout
    }

    func readRoot() -> (windowTitle: String, focusedSelectedText: String?, rootID: Int)? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, messagingTimeout)

        let focusedSelected = readFocusedSelectedText(of: appElement)
        guard let primaryWindow = resolvePrimaryWindow(of: appElement) else {
            return nil
        }
        AXUIElementSetMessagingTimeout(primaryWindow, messagingTimeout)

        let windowTitle = readStringAttribute(primaryWindow, kAXTitleAttribute) ?? ""
        let rootID = register(primaryWindow)
        return (windowTitle: windowTitle, focusedSelectedText: focusedSelected, rootID: rootID)
    }

    func readNode(id: Int, maxChildren: Int) -> WindowAccessibilitySnapshot.RawNode? {
        guard let element = element(for: id) else { return nil }
        AXUIElementSetMessagingTimeout(element, messagingTimeout)

        var valuesRef: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(
            element,
            Self.queriedAttributes as CFArray,
            [],
            &valuesRef
        )

        let role: String
        let subrole: String?
        let title: String?
        let descriptionText: String?
        let value: String?
        let selectedText: String?
        let childElements: [AXUIElement]

        if status == .success, let array = valuesRef as? [Any], array.count == Self.queriedAttributes.count {
            role = extractString(array[0]) ?? ""
            subrole = extractString(array[1])
            title = extractString(array[2])
            descriptionText = extractString(array[3])
            value = extractScalarString(array[4])
            selectedText = extractString(array[5])
            let visibleChildren = extractElements(array[6])
            let allChildren = visibleChildren.isEmpty ? extractElements(array[7]) : visibleChildren
            childElements = Array(allChildren.prefix(maxChildren))
        } else {
            role = readStringAttribute(element, kAXRoleAttribute) ?? ""
            subrole = readStringAttribute(element, kAXSubroleAttribute)
            title = readStringAttribute(element, kAXTitleAttribute)
            descriptionText = readStringAttribute(element, kAXDescriptionAttribute)
            value = readScalarStringAttribute(element, kAXValueAttribute)
            selectedText = readStringAttribute(element, kAXSelectedTextAttribute)
            let visibleChildren = readChildrenAttribute(element, kAXVisibleChildrenAttribute)
            let allChildren = visibleChildren.isEmpty ? readChildrenAttribute(element, kAXChildrenAttribute) : visibleChildren
            childElements = Array(allChildren.prefix(maxChildren))
        }

        let childIDs = childElements.map(register(_:))
        return WindowAccessibilitySnapshot.RawNode(
            role: role,
            subrole: subrole,
            title: title,
            descriptionText: descriptionText,
            value: value,
            selectedText: selectedText,
            childIDs: childIDs
        )
    }

    private func register(_ element: AXUIElement) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let id = nextID
        nextID += 1
        elementsByID[id] = element
        return id
    }

    private func element(for id: Int) -> AXUIElement? {
        lock.lock()
        defer { lock.unlock() }
        return elementsByID[id]
    }

    private func resolvePrimaryWindow(of app: AXUIElement) -> AXUIElement? {
        for attr in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            if let window = readElementAttribute(app, attr), !isMinimized(window) {
                return window
            }
        }
        let windows = readChildrenAttribute(app, kAXWindowsAttribute)
        guard !windows.isEmpty else { return nil }
        for window in windows {
            AXUIElementSetMessagingTimeout(window, messagingTimeout)
            if !isMinimized(window),
               readStringAttribute(window, kAXSubroleAttribute) == (kAXStandardWindowSubrole as String) {
                return window
            }
        }
        for window in windows {
            AXUIElementSetMessagingTimeout(window, messagingTimeout)
            if !isMinimized(window) {
                return window
            }
        }
        return windows.first
    }

    private func readFocusedSelectedText(of app: AXUIElement) -> String? {
        guard let focused = readElementAttribute(app, kAXFocusedUIElementAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(focused, messagingTimeout)
        return readStringAttribute(focused, kAXSelectedTextAttribute)
    }

    private func isMinimized(_ window: AXUIElement) -> Bool {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &ref) == .success,
              let flag = ref as? NSNumber else {
            return false
        }
        return flag.boolValue
    }

    private func readElementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &ref) == .success,
              let ref,
              CFGetTypeID(ref) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(ref, to: AXUIElement.self)
    }

    private func readStringAttribute(_ element: AXUIElement, _ name: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &ref) == .success,
              let ref else {
            return nil
        }
        return extractString(ref)
    }

    private func readScalarStringAttribute(_ element: AXUIElement, _ name: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &ref) == .success,
              let ref else {
            return nil
        }
        return extractScalarString(ref)
    }

    private func readChildrenAttribute(_ element: AXUIElement, _ name: String) -> [AXUIElement] {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &ref) == .success,
              let ref else {
            return []
        }
        return extractElements(ref)
    }

    private func isAXErrorValue(_ candidate: Any) -> Bool {
        let obj = candidate as AnyObject
        guard CFGetTypeID(obj) == AXValueGetTypeID() else { return false }
        let axVal = unsafeDowncast(obj, to: AXValue.self)
        return AXValueGetType(axVal) == .axError
    }

    private func extractString(_ candidate: Any) -> String? {
        guard !isAXErrorValue(candidate) else { return nil }
        return candidate as? String
    }

    private func extractScalarString(_ candidate: Any) -> String? {
        guard !isAXErrorValue(candidate) else { return nil }
        if let str = candidate as? String { return str }
        if let num = candidate as? NSNumber {
            // Skip opaque pointer-like booleans on non-toggle elements unless concise.
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        }
        return nil
    }

    private func extractElements(_ candidate: Any) -> [AXUIElement] {
        guard !isAXErrorValue(candidate), let raw = candidate as? [Any] else { return [] }
        var result: [AXUIElement] = []
        result.reserveCapacity(raw.count)
        for item in raw {
            let obj = item as AnyObject
            if CFGetTypeID(obj) == AXUIElementGetTypeID() {
                result.append(unsafeDowncast(obj, to: AXUIElement.self))
            }
        }
        return result
    }
}

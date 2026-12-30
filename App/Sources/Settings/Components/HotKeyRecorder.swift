import AppKit
import Carbon.HIToolbox
import SwiftUI
import Theme
import ToolService

enum HotKeyApplyResult: Equatable {
    case accepted
    case rejected(String)
}

/// Shared shortcut row used uniformly across Global Hotkeys and Local Shortcuts.
struct SettingsShortcutRow: View {
    let title: String
    var subtitle: String? = nil
    let label: String
    var status: String = ""
    var allowsPlainKey: Bool = false
    var allowsDoubleTapModifier: Bool = false
    let onClear: () -> Void
    var showsClearMenuItem = false
    var onRecordingChange: ((Bool) -> Void)? = nil
    let apply: (UInt32, UInt32, String) -> HotKeyApplyResult
    let reset: () -> HotKeyApplyResult

    @Environment(\.isShortcutsSettingsPage) private var shortcutsPage
    @Environment(SettingsToastModel.self) private var settingsToast: SettingsToastModel?

    var body: some View {
        SettingsCommandRow(title: title, actions: shortcutsPage ? [
            .action(L10n.text("恢复默认快捷键"), icon: "arrow.counterclockwise") {
                switch reset() {
                case .accepted:
                    settingsToast?.showSuccess(NSLocalizedString("已恢复默认", comment: ""))
                case .rejected(let message):
                    let fallback = NSLocalizedString("组合键已被占用，请换一个", comment: "")
                    settingsToast?.showError(message.isEmpty ? fallback : message)
                }
            }
        ] + (showsClearMenuItem ? [.action(L10n.text("清除快捷键", table: .windowManagement),
                                           icon: "delete-3", disabled: label.isEmpty, onClear)] : []) : []) {
            SettingsRowLabel(title: title, subtitle: subtitle)
        } controls: {
            HotKeyRecorder(
                label: label,
                allowsPlainKey: allowsPlainKey,
                allowsDoubleTapModifier: allowsDoubleTapModifier,
                onClear: onClear,
                onRecordingChange: onRecordingChange,
                apply: apply
            )
            .help(status.isEmpty || status == L10n.text("已注册") ? L10n.text("快捷键") : status)
            .environment(\.shortcutLayout, shortcutsPage ? .column : .trailing)
        }
    }
}

struct HotKeyRecorder: View {
    let label: String
    let allowsPlainKey: Bool
    var allowsDoubleTapModifier: Bool = false
    var onClear: (() -> Void)? = nil
    var onRecordingChange: ((Bool) -> Void)? = nil
    let apply: (UInt32, UInt32, String) -> HotKeyApplyResult

    @Environment(\.shortcutLayout) private var layout
    @State private var recording = false
    @State private var rejected = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let tokens = HotKeyRecorderField.keyCaps(for: label)
        HStack(spacing: KeycapBadge.Size.compact.spacing) {
            if tokens.isEmpty {
                SettingsCommandPrompt.text(L10n.text("录制快捷键"))
                    .singleLineInputOpticalCenter()
            } else {
                ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                    KeycapBadge(key: token, size: .compact)
                }
            }
        }
        .fixedSize()
        .padding(.horizontal, SettingsMetrics.hotkeyHorizontalPadding)
        .frame(minWidth: SettingsMetrics.controlHeight, minHeight: SettingsMetrics.controlHeight,
               alignment: layout == .trailing ? .trailing : .leading)
        .accessibilityHidden(true)
        .overlay {
            HotKeyRecorderControl(label: label, allowsPlainKey: allowsPlainKey,
                                  allowsDoubleTapModifier: allowsDoubleTapModifier,
                                  onClear: onClear,
                                  onRecordingChange: onRecordingChange,
                                  onVisualStateChange: { isRecording, isRejected in
                                      recording = isRecording
                                      rejected = isRejected
                                  },
                                  apply: apply)
        }
        .settingsInputChrome(scheme: scheme, focused: recording, error: recording && rejected)
        .environment(\.settingsInputStyle, .inline)
        .frame(minWidth: layout == .column ? SettingsMetrics.hotkeyColumnMinWidth : nil, alignment: .leading)
        // Align the last keycap to the card inset without shrinking the recording target.
        .padding(.trailing, layout == .trailing ? -SettingsMetrics.hotkeyHorizontalPadding : 0)
    }
}

struct HotKeyRecorderControl: NSViewRepresentable {
    @Environment(SettingsToastModel.self) private var toast: SettingsToastModel?
    let label: String
    let allowsPlainKey: Bool
    let allowsDoubleTapModifier: Bool
    let onClear: (() -> Void)?
    let onRecordingChange: ((Bool) -> Void)?
    let onVisualStateChange: ((Bool, Bool) -> Void)?
    let apply: (UInt32, UInt32, String) -> HotKeyApplyResult

    var destination: DSHotkeyRecorderPopover.Destination?
    var onHover: ((Bool) -> Void)?
    var onMount: ((HotKeyRecorderField) -> Void)? = nil

    func makeNSView(context: Context) -> HotKeyRecorderField {
        let field = HotKeyRecorderField(label: label, allowsPlainKey: allowsPlainKey,
                            allowsDoubleTapModifier: allowsDoubleTapModifier,
                            onClear: onClear,
                            onRecordingChange: onRecordingChange,
                            onVisualStateChange: onVisualStateChange,
                            apply: apply)
        onMount?(field)
        return field
    }

    static func dismantleNSView(_ view: HotKeyRecorderField, coordinator: ()) {
        guard view.destination != nil else { return }
        view.onVisualStateChange = nil
        view.onHover = nil
        view.cancelRecording()
    }

    func updateNSView(_ view: HotKeyRecorderField, context: Context) {
        view.destination = destination
        view.onHover = onHover
        view.toast = toast
        view.label = label
        view.apply = apply
        view.allowsPlainKey = allowsPlainKey
        view.allowsDoubleTapModifier = allowsDoubleTapModifier
        view.onClear = onClear
        view.onRecordingChange = onRecordingChange
        view.onVisualStateChange = onVisualStateChange
        let spoken = label.isEmpty ? view.placeholder : label
        view.setAccessibilityLabel(String(format: NSLocalizedString("快捷键 %@，点击录制", comment: ""), spoken))
    }
}

@MainActor @Observable
final class HotKeyRecorderPopoverState {
    var canClear = false
    var liveModifiers: [String] = []
    var pendingDoubleTapModifier: DoubleTapModifier?
    var isSecondPress = false
    var rejectedTokens: [String] = []
    var errorMessage: String?
    var allowsPlainKey = false
    var allowsDoubleTapModifier = false
}

struct HotKeyRecorderPopoverView: View {
    static let size = NSSize(width: 260, height: 138)
    static let keyRowHeight: CGFloat = 40
    static let messageHeight: CGFloat = 40

    var state: HotKeyRecorderPopoverState
    let onCancel: () -> Void
    let onClear: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var isError: Bool { state.errorMessage != nil }

    private var displayedTokens: [String] {
        if isError, !state.rejectedTokens.isEmpty { return state.rejectedTokens }
        if state.allowsDoubleTapModifier, state.isSecondPress, let pending = state.pendingDoubleTapModifier {
            return [pending.symbol, pending.symbol]
        }
        if !state.liveModifiers.isEmpty { return state.liveModifiers }
        if state.allowsDoubleTapModifier, let pending = state.pendingDoubleTapModifier {
            return [pending.symbol]
        }
        return []
    }

    private var promptText: String {
        if let error = state.errorMessage { return error }
        if state.allowsDoubleTapModifier {
            if state.isSecondPress, let pending = state.pendingDoubleTapModifier {
                return String(format: NSLocalizedString("再按一次 %@", comment: ""), pending.symbol)
            }
            if state.liveModifiers.count == 1, let symbol = state.liveModifiers.first {
                return String(format: NSLocalizedString("按下主按键，或双击 %@", comment: ""), symbol)
            }
            if !state.liveModifiers.isEmpty {
                return NSLocalizedString("请按下主按键", comment: "")
            }
            if let pending = state.pendingDoubleTapModifier {
                return String(format: NSLocalizedString("再按一次 %@", comment: ""), pending.symbol)
            }
            return NSLocalizedString("按下组合键，或双击修饰键", comment: "")
        }
        if !state.liveModifiers.isEmpty {
            return NSLocalizedString("请按下主按键", comment: "")
        }
        return state.allowsPlainKey
            ? NSLocalizedString("按下快捷键", comment: "")
            : NSLocalizedString("按下快捷键组合", comment: "")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                let shape = RoundedRectangle(cornerRadius: KeycapBadge.Size.standard.radius, style: .continuous)
                Button(action: onCancel) {
                    KeycapBadge(key: "Esc", size: .standard)
                        .contentShape(shape)
                }
                .buttonStyle(.pressScale)
                .focusable(false)
                .accessibilityIdentifier("hotkey-cancel")
                Spacer(minLength: 32)
                if state.canClear {
                    Button(action: onClear) {
                        KeycapBadge(token: .text(L10n.text("清除")), size: .standard, leadingIcon: "delete.left")
                            .contentShape(shape)
                            .glassHoverFeedback(in: shape)
                    }
                    .buttonStyle(.pressScale)
                    .focusable(false)
                    .accessibilityLabel(L10n.text("清除快捷键", table: .windowManagement))
                    .accessibilityIdentifier("hotkey-clear")
                }
            }
            .padding(.top, 10)
            .padding(.horizontal, 12)

            Spacer(minLength: 4)

            HStack(spacing: 7) {
                if displayedTokens.isEmpty {
                    ForEach(["⌃", "⌥", "⇧", "⌘"], id: \.self) { symbol in
                        KeycapBadge(key: symbol, size: .recording)
                            .opacity(0.6)
                    }
                } else {
                    ForEach(Array(displayedTokens.enumerated()), id: \.offset) { _, token in
                        KeycapBadge(key: token, size: .recording, rejected: isError)
                    }
                }
            }
            .frame(height: Self.keyRowHeight)
            .padding(.horizontal, 14)

            Text(promptText)
                .font(Font(SettingsMetrics.commandFieldFont))
                .foregroundStyle(isError ? ThemeColor.kTextNegative.color(for: scheme) : ThemeColor.kTextSubtle.color(for: scheme))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .frame(height: Self.messageHeight, alignment: .center)
                .padding(.horizontal, 14)
                .padding(.top, 4)
                .padding(.bottom, 10)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }
}

/// The transparent AppKit control handles input. Its popover previews the live shortcut.
final class HotKeyRecorderField: NSView {
    var label: String {
        didSet { if recording { updateClearAvailability() } }
    }
    var apply: (UInt32, UInt32, String) -> HotKeyApplyResult
    var allowsPlainKey: Bool
    var allowsDoubleTapModifier: Bool
    var placeholder: String { L10n.text("录制快捷键") }
    var onClear: (() -> Void)? {
        didSet { if recording { updateClearAvailability() } }
    }
    var onRecordingChange: ((Bool) -> Void)?
    var onVisualStateChange: ((Bool, Bool) -> Void)?
    weak var toast: SettingsToastModel?
    private(set) var recording = false
    private(set) var rejectedMessage: String?
    private(set) var presentingPopover = false
    var destination: DSHotkeyRecorderPopover.Destination?
    private(set) var anchoredPopover: DSHotkeyRecorderPopover?
    var onHover: ((Bool) -> Void)?
    private var hoverArea: NSTrackingArea?
    private var armedForRecording = false
    private var doubleTapDetector = ModifierDoubleTapDetector(maxHoldDuration: 0.45, maxInterval: 0.50)
    private var pendingTapResetWorkItem: DispatchWorkItem?
    private var popoverState = HotKeyRecorderPopoverState()
    private(set) var popover: NSPopover?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        (window as? SettingsEditingWindow)?.routesRecorderClicks == true || super.acceptsFirstMouse(for: event)
    }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    init(label: String, allowsPlainKey: Bool, allowsDoubleTapModifier: Bool = false,
         onClear: (() -> Void)? = nil,
         onRecordingChange: ((Bool) -> Void)? = nil,
         onVisualStateChange: ((Bool, Bool) -> Void)? = nil,
         apply: @escaping (UInt32, UInt32, String) -> HotKeyApplyResult) {
        self.label = label
        self.allowsPlainKey = allowsPlainKey
        self.allowsDoubleTapModifier = allowsDoubleTapModifier
        self.onClear = onClear
        self.onRecordingChange = onRecordingChange
        self.onVisualStateChange = onVisualStateChange
        self.apply = apply
        super.init(frame: .zero)
        toolTip = placeholder
        setAccessibilityRole(.button)
        let spoken = label.isEmpty ? placeholder : label
        setAccessibilityLabel(String(format: NSLocalizedString("快捷键 %@，点击录制", comment: ""), spoken))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, recording {
            endRecording()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        guard onHover != nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    func cancelRecording() {
        guard recording else { return }
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
        if recording { endRecording() }
    }

    func clearIfNeeded(at windowPoint: CGPoint) -> Bool {
        guard destination?.hitsClear(at: convert(windowPoint, from: nil), in: bounds) == true,
              !label.isEmpty, let onClear else { return false }
        cancelRecording()
        onClear()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        if clearIfNeeded(at: event.locationInWindow) { return }
        toggleRecording()
    }

    override func accessibilityPerformPress() -> Bool {
        guard window != nil else { return false }
        toggleRecording()
        return true
    }

    private func toggleRecording() {
        if recording {
            window?.makeFirstResponder(nil)
        } else {
            armedForRecording = true
            defer { armedForRecording = false }
            guard window?.makeFirstResponder(self) == true, recording else { return }
            // Present only after AppKit has finished the first-responder transition.
            showPopover()
        }
    }

    override func becomeFirstResponder() -> Bool {
        if recording { return super.becomeFirstResponder() }
        guard armedForRecording else { return false }
        let accepted = super.becomeFirstResponder()
        guard accepted else { return false }
        recording = true
        updateClearAvailability()
        rejectedMessage = nil
        clearDoubleTapState()
        popoverState.allowsPlainKey = allowsPlainKey
        popoverState.allowsDoubleTapModifier = allowsDoubleTapModifier
        popoverState.liveModifiers = Self.modifierSymbols(for: NSEvent.modifierFlags)
        popoverState.rejectedTokens = []
        popoverState.errorMessage = nil
        NotificationCenter.default.addObserver(self, selector: #selector(applicationWillHide),
                                               name: NSApplication.willHideNotification, object: NSApp)
        onRecordingChange?(true)
        onVisualStateChange?(true, false)
        return true
    }

    override func resignFirstResponder() -> Bool {
        if presentingPopover {
            return super.resignFirstResponder()
        }
        endRecording()
        return super.resignFirstResponder()
    }

    // AppKit may retain the window's first responder across a hide. Never leave
    // global shortcuts unregistered while the recorder is inaccessible.
    @objc private func applicationWillHide() {
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
        if recording { endRecording() }
    }

    private func endRecording() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.willHideNotification, object: NSApp)
        let wasRecording = recording
        recording = false
        rejectedMessage = nil
        clearDoubleTapState()
        popoverState.liveModifiers = []
        popoverState.rejectedTokens = []
        popoverState.errorMessage = nil
        closePopover()
        if wasRecording {
            onRecordingChange?(false)
        }
        onVisualStateChange?(false, false)
    }

    private func clearDoubleTapState() {
        pendingTapResetWorkItem?.cancel()
        pendingTapResetWorkItem = nil
        doubleTapDetector.cancel()
        popoverState.pendingDoubleTapModifier = nil
        popoverState.isSecondPress = false
    }

    private func schedulePendingTapExpiry() {
        pendingTapResetWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.recording else { return }
                self.doubleTapDetector.cancel()
                self.popoverState.pendingDoubleTapModifier = nil
                self.popoverState.isSecondPress = false
            }
        }
        pendingTapResetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + doubleTapDetector.maxInterval, execute: item)
    }

    private func updateClearAvailability() {
        popoverState.canClear = onClear != nil && !label.isEmpty
    }

    private func clearShortcut() {
        guard recording, let onClear else { return }
        if !label.isEmpty {
            onClear()
            label = ""
        }
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
        if recording { endRecording() }
    }

    private func showPopover() {
        guard let window else { return }
        closePopover()
        if let destination {
            let panel = DSHotkeyRecorderPopover(anchor: self, window: window,
                                                destination: destination, state: popoverState)
            anchoredPopover = panel
            panel.present(in: window)
            return
        }
        let pop = NSPopover()
        pop.behavior = .applicationDefined
        pop.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        pop.contentSize = HotKeyRecorderPopoverView.size
        let controller = NSHostingController(rootView: HotKeyRecorderPopoverView(state: popoverState, onCancel: { [weak self] in
            self?.window?.makeFirstResponder(nil)
        }, onClear: { [weak self] in self?.clearShortcut() }))
        controller.preferredContentSize = HotKeyRecorderPopoverView.size
        pop.contentViewController = controller
        popover = pop
        guard window.isVisible else { return }
        presentingPopover = true
        defer { presentingPopover = false }
        pop.show(relativeTo: bounds, of: self, preferredEdge: .minY)
        if !window.isKeyWindow {
            window.makeKey()
        }
        if window.firstResponder !== self {
            window.makeFirstResponder(self)
        }
    }

    private func closePopover() {
        // AppKit may reenter responder teardown while detaching a child window.
        let panel = anchoredPopover
        anchoredPopover = nil
        panel?.dismiss()
        popover?.close()
        popover = nil
    }

    override func flagsChanged(with event: NSEvent) {
        guard recording else { super.flagsChanged(with: event); return }
        let nextFlags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        if !nextFlags.isEmpty {
            rejectedMessage = nil
            popoverState.rejectedTokens = []
            popoverState.errorMessage = nil
            onVisualStateChange?(recording, false)
        }

        if allowsDoubleTapModifier {
            pendingTapResetWorkItem?.cancel()
            pendingTapResetWorkItem = nil
            let timestamp = event.timestamp > 0 ? event.timestamp : ProcessInfo.processInfo.systemUptime
            if let triggered = doubleTapDetector.handleFlagsChanged(
                flags: event.modifierFlags,
                keyCode: event.keyCode,
                timestamp: timestamp
            ) {
                popoverState.liveModifiers = []
                popoverState.pendingDoubleTapModifier = nil
                popoverState.isSecondPress = false
                switch apply(DoubleTapModifier.sentinelKeyCode, triggered.carbonModifier, triggered.label) {
                case .accepted:
                    label = triggered.label
                    window?.makeFirstResponder(nil)
                case .rejected(let message):
                    let fallback = NSLocalizedString("组合键已被占用，请换一个", comment: "")
                    showRejection(tokens: [triggered.symbol, triggered.symbol], message: message.isEmpty ? fallback : message)
                }
                return
            }
            popoverState.pendingDoubleTapModifier = doubleTapDetector.pendingModifier
            popoverState.isSecondPress = doubleTapDetector.isInSecondPress
            if case .firstUp = doubleTapDetector.phase {
                schedulePendingTapExpiry()
            }
        }

        popoverState.liveModifiers = Self.modifierSymbols(for: nextFlags)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { return }
        clearDoubleTapState()
        if event.keyCode == 53 {
            window?.makeFirstResponder(nil)
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if onClear != nil,
           (event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete)),
           flags.intersection([.command, .option, .control, .shift]).isEmpty {
            clearShortcut()
            return
        }
        let keyTitle = Self.keyName(event)
        let attemptedTokens = Self.modifierSymbols(for: flags) + [keyTitle]
        guard allowsPlainKey || !flags.intersection([.command, .option, .control]).isEmpty else {
            showRejection(tokens: attemptedTokens, message: NSLocalizedString("需要包含 ⌘、⌥ 或 ⌃", comment: ""))
            return
        }
        var modifiers: UInt32 = 0
        var built = ""
        for (flag, carbon, symbol) in [(NSEvent.ModifierFlags.control, controlKey, "⌃"),
                                       (.option, optionKey, "⌥"),
                                       (.shift, shiftKey, "⇧"),
                                       (.command, cmdKey, "⌘")] {
            if flags.contains(flag) { modifiers |= UInt32(carbon); built += symbol }
        }
        built += (built.isEmpty ? "" : " ") + keyTitle
        switch apply(event.keyCode == 76 ? 36 : UInt32(event.keyCode), modifiers, built) {
        case .accepted:
            label = built
            if let anchoredPopover {
                // Leave the final chord in the fading panel, independent of the next recording.
                self.anchoredPopover = nil
                popoverState = HotKeyRecorderPopoverState()
                anchoredPopover.dismiss(accepted: built)
            }
            window?.makeFirstResponder(nil)
        case .rejected(let message):
            let fallback = NSLocalizedString("组合键已被占用，请换一个", comment: "")
            showRejection(tokens: attemptedTokens, message: message.isEmpty ? fallback : message)
        }
    }

    private func showRejection(tokens: [String], message: String) {
        rejectedMessage = message
        popoverState.rejectedTokens = tokens
        popoverState.errorMessage = message
        onVisualStateChange?(recording, true)
        if anchoredPopover == nil { toast?.showError(message) }
    }

    private static func modifierSymbols(for flags: NSEvent.ModifierFlags) -> [String] {
        var result: [String] = []
        if flags.contains(.control) { result.append("⌃") }
        if flags.contains(.option) { result.append("⌥") }
        if flags.contains(.shift) { result.append("⇧") }
        if flags.contains(.command) { result.append("⌘") }
        return result
    }

    static func keyCaps(for label: String) -> [String] {
        let (flags, key) = parse(label)
        return modifierSymbols(for: flags) + (key.isEmpty ? [] : [key])
    }

    static func parse(_ label: String) -> (flags: NSEvent.ModifierFlags, key: String) {
        if let doubleTap = DoubleTapModifier(label: label) {
            return (doubleTap.eventFlag, "×2")
        }
        var flags: NSEvent.ModifierFlags = []
        if label.contains("⌃") { flags.insert(.control) }
        if label.contains("⌥") { flags.insert(.option) }
        if label.contains("⇧") { flags.insert(.shift) }
        if label.contains("⌘") { flags.insert(.command) }
        let stripped = label
            .replacingOccurrences(of: "⌃", with: "")
            .replacingOccurrences(of: "⌥", with: "")
            .replacingOccurrences(of: "⇧", with: "")
            .replacingOccurrences(of: "⌘", with: "")
            .trimmingCharacters(in: .whitespaces)
        return (flags, stripped)
    }

    static func keyName(_ event: NSEvent) -> String {
        let special: [Int: String] = [kVK_Space: "Space", kVK_Return: "Return", kVK_ANSI_KeypadEnter: "Return", kVK_Tab: "Tab", kVK_Delete: "Delete",
                                      kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
                                      kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
                                      kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"]
        if let name = special[Int(event.keyCode)] { return name }
        let chars = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers ?? ""
        return chars.isEmpty ? "Key \(event.keyCode)" : chars.uppercased()
    }
}

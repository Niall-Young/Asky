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
    static var actionWidth: CGFloat {
        [L10n.text("清除"), L10n.text("恢复默认")].map {
            ceil(($0 as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14)]).width) + 24
        }.max() ?? 0
    }

    let title: String
    var subtitle: String? = nil
    let label: String
    var status: String = ""
    var allowsPlainKey: Bool = false
    var allowsDoubleTapModifier: Bool = false
    var onRecordingChange: ((Bool) -> Void)? = nil
    let apply: (UInt32, UInt32, String) -> HotKeyApplyResult
    let reset: () -> HotKeyApplyResult

    @Environment(SettingsToastModel.self) private var settingsToast: SettingsToastModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: SettingsMetrics.rowSpacing) {
                SettingsRowLabel(title: title, subtitle: subtitle)
                Spacer(minLength: 12)
                HotKeyRecorder(
                    label: label,
                    allowsPlainKey: allowsPlainKey,
                    allowsDoubleTapModifier: allowsDoubleTapModifier,
                    onRecordingChange: onRecordingChange,
                    apply: apply
                )
                .frame(width: SettingsMetrics.hotkeyRecorderWidth, height: SettingsMetrics.controlHeight)
                SettingsButton(L10n.text("恢复默认"), minimumWidth: Self.actionWidth) {
                    switch reset() {
                    case .accepted:
                        settingsToast?.showSuccess(NSLocalizedString("已恢复默认", comment: ""))
                    case .rejected(let message):
                        let fallback = NSLocalizedString("组合键已被占用，请换一个", comment: "")
                        settingsToast?.showError(message.isEmpty ? fallback : message)
                    }
                }
            }
            if !status.isEmpty, status != NSLocalizedString("已注册", comment: "") {
                Text(status)
                    .font(.system(size: SettingsMetrics.errorTextSize))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
            }
        }
    }
}

struct HotKeyRecorder: View {
    let label: String
    let allowsPlainKey: Bool
    var allowsDoubleTapModifier: Bool = false
    var inline = false
    var placeholder: String? = nil
    var onClear: (() -> Void)? = nil
    var onRecordingChange: ((Bool) -> Void)? = nil
    let apply: (UInt32, UInt32, String) -> HotKeyApplyResult

    @State private var recording = false
    @State private var rejected = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HotKeyRecorderControl(label: label, allowsPlainKey: allowsPlainKey,
                              allowsDoubleTapModifier: allowsDoubleTapModifier,
                              inline: inline, placeholder: placeholder,
                              onClear: onClear,
                              onRecordingChange: onRecordingChange,
                              onVisualStateChange: { isRecording, isRejected in
                                  recording = isRecording
                                  rejected = isRejected
                              },
                              apply: apply)
            .frame(width: inline ? SettingsMetrics.commandShortcutWidth : SettingsMetrics.hotkeyRecorderWidth,
                   height: SettingsMetrics.controlHeight)
            .settingsInputChrome(scheme: scheme, focused: recording, error: recording && rejected,
                                 cornerRadius: 10)
    }
}

private struct HotKeyRecorderControl: NSViewRepresentable {
    let label: String
    let allowsPlainKey: Bool
    let allowsDoubleTapModifier: Bool
    let inline: Bool
    let placeholder: String?
    let onClear: (() -> Void)?
    let onRecordingChange: ((Bool) -> Void)?
    let onVisualStateChange: ((Bool, Bool) -> Void)?
    let apply: (UInt32, UInt32, String) -> HotKeyApplyResult

    func makeNSView(context: Context) -> HotKeyRecorderField {
        HotKeyRecorderField(label: label, allowsPlainKey: allowsPlainKey,
                            allowsDoubleTapModifier: allowsDoubleTapModifier,
                            placeholder: placeholder,
                            onClear: onClear,
                            onRecordingChange: onRecordingChange,
                            onVisualStateChange: onVisualStateChange,
                            apply: apply)
    }

    func updateNSView(_ view: HotKeyRecorderField, context: Context) {
        view.label = label
        view.apply = apply
        view.allowsPlainKey = allowsPlainKey
        view.allowsDoubleTapModifier = allowsDoubleTapModifier
        view.inline = inline
        view.placeholder = placeholder
        view.onClear = onClear
        view.onRecordingChange = onRecordingChange
        view.onVisualStateChange = onVisualStateChange
        let spoken = label.isEmpty ? (placeholder ?? NSLocalizedString("未设置", comment: "")) : label
        view.setAccessibilityLabel(String(format: NSLocalizedString("快捷键 %@，点击录制", comment: ""), spoken))
        view.needsDisplay = true
    }
}

@MainActor @Observable
final class HotKeyRecorderPopoverState {
    var liveModifiers: [String] = []
    var pendingDoubleTapModifier: DoubleTapModifier?
    var isSecondPress = false
    var rejectedTokens: [String] = []
    var errorMessage: String?
    var allowsPlainKey = false
    var allowsDoubleTapModifier = false
}

private struct HotKeyRecorderPopoverView: View {
    static let size = NSSize(width: 260, height: 138)
    static let keyRowHeight: CGFloat = 40
    static let messageHeight: CGFloat = 40

    var state: HotKeyRecorderPopoverState
    let onCancel: () -> Void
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
        let isDark = scheme == .dark
        let keyFill = isError
            ? ThemeColor.kTextNegative.color(for: scheme).opacity(isDark ? 0.22 : 0.12)
            : (isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.06))
        let keyStroke = isError
            ? ThemeColor.kTextNegative.color(for: scheme).opacity(isDark ? 0.55 : 0.38)
            : (isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08))
        let keyText = isError
            ? ThemeColor.kTextNegative.color(for: scheme)
            : ThemeColor.kText.color(for: scheme)

        VStack(spacing: 0) {
            HStack {
                Text("esc")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtle.color(for: scheme))
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .onTapGesture(perform: onCancel)
                Spacer()
            }
            .padding(.top, 10)
            .padding(.horizontal, 12)

            Spacer(minLength: 4)

            HStack(spacing: 7) {
                if displayedTokens.isEmpty {
                    ForEach(["⌃", "⌥", "⇧", "⌘"], id: \.self) { symbol in
                        Text(symbol)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(ThemeColor.kTextSubtlest.color(for: scheme))
                            .frame(minWidth: 32, minHeight: 32)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.04))
                            )
                    }
                } else {
                    ForEach(Array(displayedTokens.enumerated()), id: \.offset) { _, token in
                        Text(token)
                            .font(.system(size: token.count > 1 ? 13.5 : 16, weight: .medium))
                            .foregroundStyle(keyText)
                            .padding(.horizontal, token.count > 1 ? 10 : 0)
                            .frame(minWidth: 34, minHeight: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(keyFill)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(keyStroke, lineWidth: isError ? 1 : 0.5)
                            )
                    }
                }
            }
            .frame(height: Self.keyRowHeight)
            .padding(.horizontal, 14)

            Text(promptText)
                .font(.system(size: 13.5, weight: isError ? .medium : .regular))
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

/// Fixed-slot modifier recorder (`⌃ ⌥ ⇧ ⌘  Key`): live modifier highlight, popover feedback, auto-exits on input or outside click.
final class HotKeyRecorderField: NSView {
    var label: String
    var apply: (UInt32, UInt32, String) -> HotKeyApplyResult
    var allowsPlainKey: Bool
    var allowsDoubleTapModifier: Bool
    var inline = false
    var placeholder: String?
    var onClear: (() -> Void)?
    var onRecordingChange: ((Bool) -> Void)?
    var onVisualStateChange: ((Bool, Bool) -> Void)?
    private(set) var recording = false
    private(set) var rejectedMessage: String?
    private var liveFlags: NSEvent.ModifierFlags = []
    private var rejected = false
    private var presentingPopover = false
    private var armedForRecording = false
    private var doubleTapDetector = ModifierDoubleTapDetector(maxHoldDuration: 0.45, maxInterval: 0.50)
    private var pendingTapResetWorkItem: DispatchWorkItem?
    private let popoverState = HotKeyRecorderPopoverState()
    private var popover: NSPopover?

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        NSSize(width: inline ? SettingsMetrics.commandShortcutWidth : SettingsMetrics.hotkeyRecorderWidth,
               height: SettingsMetrics.controlHeight)
    }

    init(label: String, allowsPlainKey: Bool, allowsDoubleTapModifier: Bool = false,
         placeholder: String? = nil,
         onClear: (() -> Void)? = nil,
         onRecordingChange: ((Bool) -> Void)? = nil,
         onVisualStateChange: ((Bool, Bool) -> Void)? = nil,
         apply: @escaping (UInt32, UInt32, String) -> HotKeyApplyResult) {
        self.label = label
        self.allowsPlainKey = allowsPlainKey
        self.allowsDoubleTapModifier = allowsDoubleTapModifier
        self.placeholder = placeholder
        self.onClear = onClear
        self.onRecordingChange = onRecordingChange
        self.onVisualStateChange = onVisualStateChange
        self.apply = apply
        super.init(frame: .zero)
        toolTip = NSLocalizedString("录制快捷键", comment: "")
        setAccessibilityRole(.button)
        let spoken = label.isEmpty ? (placeholder ?? NSLocalizedString("未设置", comment: "")) : label
        setAccessibilityLabel(String(format: NSLocalizedString("快捷键 %@，点击录制", comment: ""), spoken))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, recording {
            endRecording()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if recording {
            window?.makeFirstResponder(nil)
        } else {
            armedForRecording = true
            defer { armedForRecording = false }
            window?.makeFirstResponder(self)
        }
    }

    override func becomeFirstResponder() -> Bool {
        if recording {
            guard super.becomeFirstResponder() else { return false }
            needsDisplay = true
            return true
        }
        guard armedForRecording else { return false }
        let accepted = super.becomeFirstResponder()
        guard accepted else { return false }
        recording = true
        rejected = false
        rejectedMessage = nil
        clearDoubleTapState()
        liveFlags = NSEvent.modifierFlags.intersection([.control, .option, .shift, .command])
        popoverState.allowsPlainKey = allowsPlainKey
        popoverState.allowsDoubleTapModifier = allowsDoubleTapModifier
        popoverState.liveModifiers = Self.modifierSymbols(for: liveFlags)
        popoverState.rejectedTokens = []
        popoverState.errorMessage = nil
        onRecordingChange?(true)
        onVisualStateChange?(true, false)
        showPopover()
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        if presentingPopover {
            return super.resignFirstResponder()
        }
        endRecording()
        return super.resignFirstResponder()
    }

    private func endRecording() {
        let wasRecording = recording
        recording = false
        liveFlags = []
        rejected = false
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
        needsDisplay = true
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
                self.needsDisplay = true
            }
        }
        pendingTapResetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + doubleTapDetector.maxInterval, execute: item)
    }

    private func showPopover() {
        guard let window else { return }
        closePopover()
        let pop = NSPopover()
        pop.behavior = .applicationDefined
        pop.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        pop.contentSize = HotKeyRecorderPopoverView.size
        let controller = NSHostingController(rootView: HotKeyRecorderPopoverView(state: popoverState) { [weak self] in
            self?.window?.makeFirstResponder(nil)
        })
        controller.preferredContentSize = HotKeyRecorderPopoverView.size
        pop.contentViewController = controller
        presentingPopover = true
        defer { presentingPopover = false }
        pop.show(relativeTo: bounds, of: self, preferredEdge: .minY)
        popover = pop
        if !window.isKeyWindow {
            window.makeKey()
        }
        if window.firstResponder !== self {
            window.makeFirstResponder(self)
        }
    }

    private func closePopover() {
        popover?.close()
        popover = nil
    }

    override func flagsChanged(with event: NSEvent) {
        guard recording else { super.flagsChanged(with: event); return }
        let nextFlags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        liveFlags = nextFlags
        if !nextFlags.isEmpty {
            rejected = false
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
        needsDisplay = true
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
        if let onClear,
           (event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete)),
           flags.intersection([.command, .option, .control, .shift]).isEmpty {
            onClear()
            label = ""
            window?.makeFirstResponder(nil)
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
            window?.makeFirstResponder(nil)
        case .rejected(let message):
            let fallback = NSLocalizedString("组合键已被占用，请换一个", comment: "")
            showRejection(tokens: attemptedTokens, message: message.isEmpty ? fallback : message)
        }
    }

    private func showRejection(tokens: [String], message: String) {
        rejected = true
        rejectedMessage = message
        popoverState.rejectedTokens = tokens
        popoverState.errorMessage = message
        onVisualStateChange?(recording, true)
        needsDisplay = true
        NSSound.beep()
    }

    private static func modifierSymbols(for flags: NSEvent.ModifierFlags) -> [String] {
        var result: [String] = []
        if flags.contains(.control) { result.append("⌃") }
        if flags.contains(.option) { result.append("⌥") }
        if flags.contains(.shift) { result.append("⇧") }
        if flags.contains(.command) { result.append("⌘") }
        return result
    }

    override func draw(_ dirtyRect: NSRect) {
        let ink = ThemeColor.kText.nsColor(for: effectiveAppearance, opaque: true)
        if inline {
            let value = recording ? Self.modifierSymbols(for: liveFlags).joined() : label
            let text = value.isEmpty ? (placeholder ?? "") : value
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: SettingsMetrics.rowTitleSize),
                .foregroundColor: value.isEmpty ? ThemeColor.kTextSubtlest.nsColor(for: effectiveAppearance) : ink,
            ]
            let height = (text as NSString).size(withAttributes: attrs).height
            (text as NSString).draw(at: NSPoint(x: bounds.minX + 8, y: bounds.midY - height / 2), withAttributes: attrs)
            return
        }
        let parsed = Self.parse(label)
        let activeFlags: NSEvent.ModifierFlags = recording ? liveFlags : parsed.flags
        let keyText: String = recording ? "" : parsed.key

        let accent = ink
        let muted = ThemeColor.kTextDisabled.nsColor(for: effectiveAppearance)
        let font = NSFont.systemFont(ofSize: 13.5, weight: .medium)

        if !recording, label.isEmpty, let placeholder, !placeholder.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: ThemeColor.kTextSubtlest.nsColor(for: effectiveAppearance),
            ]
            let size = (placeholder as NSString).size(withAttributes: attrs)
            let drawPoint = NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2)
            (placeholder as NSString).draw(at: drawPoint, withAttributes: attrs)
            return
        }

        var x = bounds.minX + 14
        let slots: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        for (flag, symbol) in slots {
            let color = activeFlags.contains(flag) ? accent : muted
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let size = (symbol as NSString).size(withAttributes: attrs)
            let slotWidth: CGFloat = 16
            let drawPoint = NSPoint(x: x + (slotWidth - size.width) / 2, y: bounds.midY - size.height / 2)
            (symbol as NSString).draw(at: drawPoint, withAttributes: attrs)
            x += slotWidth + 1
        }

        if !keyText.isEmpty {
            x += 6
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: accent]
            let size = (keyText as NSString).size(withAttributes: attrs)
            let drawPoint = NSPoint(x: x, y: bounds.midY - size.height / 2)
            (keyText as NSString).draw(at: drawPoint, withAttributes: attrs)
        }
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

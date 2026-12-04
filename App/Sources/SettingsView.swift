import SwiftUI
import Carbon.HIToolbox
import Contracts
import LocalStore
import DirectActions
import AgentHost
import Memory
import MCPGateway
import Adapters
import Theme
import ToolService

struct SettingsView: View {
    @Bindable var app: AppModel
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Group {
            switch SettingsPage.resolve(app.settingsTab) {
            case .model: SettingsForm {
                ModelSettingsView(app: app)
            }
            case .mcp: MCPSettings(app: app)
            case .data: AgentSettingsView(app: app)
            case .hotkey: HotKeySettings(app: app)
            case .aliases: AliasSettings(app: app)
            case .keywords: CommandSettings(app: app)
            case .terminal: TerminalSettings(app: app)
            case .general: GeneralSettings(app: app)
            case .search: SearchNavigationSettings(app: app)
            case .clipboard: ClipboardSettings(app: app)
            case .sources: SourceSettings(app: app)
            case .permissions: PermissionSettings(app: app)
            case .plugins: PluginSettings(app: app)
            case .about: AboutSettings(app: app)
            case .author: AuthorSettings()
            }
        }
        .toggleStyle(.switch)
        .tint(SettingsPalette.switchTint(scheme))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct HotKeySettings: View {
    @Bindable var app: AppModel
    var body: some View {
        SettingsForm {
            Section {
                shortcutRow("唤起启动器", label: app.preferences.hotKeyLabel, status: app.hotKeyStatus,
                            allowsDoubleTapModifier: true,
                            apply: setLauncher) { setLauncher(UInt32(kVK_Space), UInt32(optionKey), "⌥ Space") }
                shortcutRow("搜索窗口", label: app.preferences.windowSearchHotKeyLabel, status: app.windowSearchHotKeyStatus,
                            allowsDoubleTapModifier: true,
                            apply: setWindowSearch) {
                    let d = SettingsPreferences.defaultWindowSearchHotKey
                    return setWindowSearch(d.code, d.modifiers, d.label)
                }
                shortcutRow("打开剪贴板历史", label: app.preferences.clipboardHotKeyLabel, status: app.clipboardHotKeyStatus,
                            allowsDoubleTapModifier: true,
                            apply: setClipboard) {
                    let d = SettingsPreferences.defaultClipboardHotKey
                    return setClipboard(d.code, d.modifiers, d.label)
                }
                shortcutRow("打开 AI 对话", label: app.preferences.agentHotKeyLabel, status: app.agentHotKeyStatus,
                            allowsDoubleTapModifier: true,
                            apply: setAgent) {
                    let d = SettingsPreferences.defaultAgentHotKey
                    return setAgent(d.code, d.modifiers, d.label)
                }
            } header: {
                Text(NSLocalizedString("全局快捷键", comment: ""))
            }
            Section {
                localRows([.settings])
            } header: {
                Text(NSLocalizedString("通用", comment: ""))
            }
            Section {
                localRows([.reveal, .copyPath, .copyFile, .copyName, .fileInfo, .launcherPreview])
            } header: {
                Text(NSLocalizedString("文件与应用", comment: ""))
            }
            Section {
                localRows([.askAI, .launcherMore, .windowPreviousDisplay, .windowNextDisplay])
            } header: {
                Text(NSLocalizedString("启动器", comment: ""))
            }
            Section {
                localRows([.clipboardCopy, .clipboardPasteKeepingOpen, .delete, .clipboardPreview, .clipboardMore])
            } header: {
                Text(NSLocalizedString("剪贴板历史", comment: ""))
            }
            Section {
                localRows([.closeChat])
            } header: {
                Text(NSLocalizedString("AI 对话", comment: ""))
            }
        }.formStyle(.grouped)
    }

    private func localRows(_ actions: [LocalShortcutAction]) -> some View {
        ForEach(actions) { action in
            shortcutRow(action.title, label: app.preferences.shortcut(action).label,
                        allowsPlainKey: true, apply: { code, modifiers, label in
                let shortcut = LauncherActionShortcut(code: code, modifiers: modifiers, label: label)
                if let conflict = app.preferences.conflictingShortcutTitle(for: action, shortcut: shortcut) {
                    return .rejected(String(format: NSLocalizedString("与「%@」冲突", comment: ""), conflict))
                }
                return app.preferences.setShortcut(action, shortcut)
                    ? .accepted
                    : .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
            }, reset: {
                app.preferences.setShortcut(action, action.defaultShortcut) ? .accepted : .rejected("")
            })
        }
    }

    private func shortcutRow(_ title: String, label: String, status: String = "",
                             allowsPlainKey: Bool = false, allowsDoubleTapModifier: Bool = false,
                             apply: @escaping (UInt32, UInt32, String) -> HotKeyApplyResult,
                             reset: @escaping () -> HotKeyApplyResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(NSLocalizedString(title, comment: ""))
                Spacer()
                HotKeyRecorder(label: label, allowsPlainKey: allowsPlainKey,
                               allowsDoubleTapModifier: allowsDoubleTapModifier,
                               onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                               apply: apply).frame(width: 180, height: 33)
                SettingsButton(NSLocalizedString("恢复默认", comment: "")) { _ = reset() }
            }
            if !status.isEmpty, status != NSLocalizedString("已注册", comment: "") {
                Text(status).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }

    private enum GlobalSlot { case launcher, windowSearch, clipboard, agent }

    private func globalConflictMessage(for slot: GlobalSlot, code: UInt32, modifiers: UInt32) -> String? {
        let p = app.preferences
        let others: [(GlobalSlot, UInt32, UInt32, String)] = [
            (.launcher, p.hotKeyCode, p.hotKeyModifiers, "唤起启动器"),
            (.windowSearch, p.windowSearchHotKeyCode, p.windowSearchHotKeyModifiers, "搜索窗口"),
            (.clipboard, p.clipboardHotKeyCode, p.clipboardHotKeyModifiers, "打开剪贴板历史"),
            (.agent, p.agentHotKeyCode, p.agentHotKeyModifiers, "打开 AI 对话"),
        ]
        if let match = others.first(where: { $0.0 != slot && $0.1 == code && $0.2 == modifiers }) {
            return String(format: NSLocalizedString("与「%@」冲突", comment: ""), NSLocalizedString(match.3, comment: ""))
        }
        if let local = LocalShortcutAction.allCases.first(where: {
            let shortcut = p.shortcut($0)
            return shortcut.code == code && shortcut.modifiers == modifiers
        }) {
            return String(format: NSLocalizedString("与「%@」冲突", comment: ""), NSLocalizedString(local.title, comment: ""))
        }
        return nil
    }

    @discardableResult private func setAgent(_ code: UInt32, _ modifiers: UInt32, _ label: String) -> HotKeyApplyResult {
        if let conflict = globalConflictMessage(for: .agent, code: code, modifiers: modifiers) { return .rejected(conflict) }
        guard app.onAgentHotKeyChange?(code, modifiers) == true else {
            return .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
        }
        app.preferences.agentHotKeyCode = code
        app.preferences.agentHotKeyModifiers = modifiers
        app.preferences.agentHotKeyLabel = label
        return .accepted
    }

    @discardableResult private func setLauncher(_ code: UInt32, _ modifiers: UInt32, _ label: String) -> HotKeyApplyResult {
        if let conflict = globalConflictMessage(for: .launcher, code: code, modifiers: modifiers) { return .rejected(conflict) }
        guard app.onHotKeyChange?(code, modifiers) == true else {
            return .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
        }
        app.preferences.hotKeyCode = code
        app.preferences.hotKeyModifiers = modifiers
        app.preferences.hotKeyLabel = label
        return .accepted
    }

    @discardableResult private func setWindowSearch(_ code: UInt32, _ modifiers: UInt32, _ label: String) -> HotKeyApplyResult {
        if let conflict = globalConflictMessage(for: .windowSearch, code: code, modifiers: modifiers) { return .rejected(conflict) }
        guard app.onWindowSearchHotKeyChange?(code, modifiers) == true else {
            return .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
        }
        app.preferences.windowSearchHotKeyCode = code
        app.preferences.windowSearchHotKeyModifiers = modifiers
        app.preferences.windowSearchHotKeyLabel = label
        return .accepted
    }

    @discardableResult private func setClipboard(_ code: UInt32, _ modifiers: UInt32, _ label: String) -> HotKeyApplyResult {
        if let conflict = globalConflictMessage(for: .clipboard, code: code, modifiers: modifiers) { return .rejected(conflict) }
        guard app.onClipboardHotKeyChange?(code, modifiers) == true else {
            return .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
        }
        app.preferences.clipboardHotKeyCode = code
        app.preferences.clipboardHotKeyModifiers = modifiers
        app.preferences.clipboardHotKeyLabel = label
        return .accepted
    }
}

enum HotKeyApplyResult: Equatable {
    case accepted
    case rejected(String)
}

struct HotKeyRecorder: View {
    let label: String
    let allowsPlainKey: Bool
    var allowsDoubleTapModifier: Bool = false
    var onRecordingChange: ((Bool) -> Void)? = nil
    let apply: (UInt32, UInt32, String) -> HotKeyApplyResult

    var body: some View {
        HotKeyRecorderControl(label: label, allowsPlainKey: allowsPlainKey,
                              allowsDoubleTapModifier: allowsDoubleTapModifier,
                              onRecordingChange: onRecordingChange, apply: apply)
    }
}

private struct HotKeyRecorderControl: NSViewRepresentable {
    let label: String
    let allowsPlainKey: Bool
    let allowsDoubleTapModifier: Bool
    let onRecordingChange: ((Bool) -> Void)?
    let apply: (UInt32, UInt32, String) -> HotKeyApplyResult

    func makeNSView(context: Context) -> HotKeyRecorderField {
        HotKeyRecorderField(label: label, allowsPlainKey: allowsPlainKey,
                            allowsDoubleTapModifier: allowsDoubleTapModifier,
                            onRecordingChange: onRecordingChange, apply: apply)
    }

    func updateNSView(_ view: HotKeyRecorderField, context: Context) {
        view.label = label
        view.apply = apply
        view.allowsPlainKey = allowsPlainKey
        view.allowsDoubleTapModifier = allowsDoubleTapModifier
        view.onRecordingChange = onRecordingChange
        view.setAccessibilityLabel(String(format: NSLocalizedString("快捷键 %@，点击录制", comment: ""), label))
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
    static let size = NSSize(width: 260, height: 132)
    static let keyRowHeight: CGFloat = 40
    static let messageHeight: CGFloat = 34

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
                .font(.system(size: 12.5, weight: isError ? .medium : .regular))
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
    var onRecordingChange: ((Bool) -> Void)?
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
    override var intrinsicContentSize: NSSize { NSSize(width: 172, height: 33) }

    init(label: String, allowsPlainKey: Bool, allowsDoubleTapModifier: Bool = false,
         onRecordingChange: ((Bool) -> Void)? = nil,
         apply: @escaping (UInt32, UInt32, String) -> HotKeyApplyResult) {
        self.label = label
        self.allowsPlainKey = allowsPlainKey
        self.allowsDoubleTapModifier = allowsDoubleTapModifier
        self.onRecordingChange = onRecordingChange
        self.apply = apply
        super.init(frame: .zero)
        toolTip = NSLocalizedString("录制快捷键", comment: "")
        setAccessibilityRole(.button)
        setAccessibilityLabel(String(format: NSLocalizedString("快捷键 %@，点击录制", comment: ""), label))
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
        // Keep the rejection message visible when releasing keys after a rejected combo;
        // clear it as soon as the user starts pressing a new modifier.
        if !nextFlags.isEmpty {
            rejected = false
            rejectedMessage = nil
            popoverState.rejectedTokens = []
            popoverState.errorMessage = nil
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
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let inset: CGFloat = 2.5
        let pillRect = bounds.insetBy(dx: inset, dy: inset)
        let cornerRadius: CGFloat = 8

        let ink = isDark
            ? NSColor(srgbRed: 0.95, green: 0.95, blue: 0.97, alpha: 1)
            : NSColor(srgbRed: 0.09, green: 0.095, blue: 0.11, alpha: 1)

        let warningColor = NSColor(ThemeColor.kTextNegative.color(for: isDark ? .dark : .light))

        // Outer soft focus ring when recording
        if recording {
            let haloRect = pillRect.insetBy(dx: -1.5, dy: -1.5)
            let haloColor = (rejected ? warningColor : ink).withAlphaComponent(isDark ? 0.12 : 0.08)
            haloColor.setStroke()
            let haloPath = NSBezierPath(roundedRect: haloRect, xRadius: cornerRadius + 1.5, yRadius: cornerRadius + 1.5)
            haloPath.lineWidth = 2
            haloPath.stroke()
        }

        // Pill fill
        let fill = isDark
            ? NSColor.white.withAlphaComponent(recording ? 0.11 : 0.07)
            : NSColor.white.withAlphaComponent(recording ? 1.0 : 0.94)
        fill.setFill()
        let path = NSBezierPath(roundedRect: pillRect, xRadius: cornerRadius, yRadius: cornerRadius)
        path.fill()

        // Pill border
        let borderColor: NSColor = recording
            ? (rejected ? warningColor : ink.withAlphaComponent(isDark ? 0.34 : 0.28))
            : (isDark ? NSColor.white.withAlphaComponent(0.15) : NSColor.black.withAlphaComponent(0.13))
        borderColor.setStroke()
        path.lineWidth = 1
        path.stroke()

        // Parse active modifiers & key from stored label (or live flags while recording)
        let parsed = Self.parse(label)
        let activeFlags: NSEvent.ModifierFlags = recording ? liveFlags : parsed.flags
        let keyText: String = recording ? "" : parsed.key

        let accent = ink
        let muted = isDark
            ? NSColor.white.withAlphaComponent(0.26)
            : NSColor.black.withAlphaComponent(0.26)
        let font = NSFont.systemFont(ofSize: 13.5, weight: .medium)

        var x = pillRect.minX + 10
        let slots: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        for (flag, symbol) in slots {
            let color = activeFlags.contains(flag) ? accent : muted
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let size = (symbol as NSString).size(withAttributes: attrs)
            let slotWidth: CGFloat = 16
            let drawPoint = NSPoint(x: x + (slotWidth - size.width) / 2, y: pillRect.midY - size.height / 2)
            (symbol as NSString).draw(at: drawPoint, withAttributes: attrs)
            x += slotWidth + 1
        }

        if !keyText.isEmpty {
            x += 6
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: accent]
            let size = (keyText as NSString).size(withAttributes: attrs)
            let drawPoint = NSPoint(x: x, y: pillRect.midY - size.height / 2)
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

    // charactersIgnoringModifiers is mangled by ⌥ (e.g. ⌥V → √), so use the layout-independent key name where possible.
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

// MARK: General

private struct GeneralSettings: View {
    @Bindable var app: AppModel
    @State private var loginStatus = ToolService.launchAtLoginStatus
    @State private var loginError: String?

    var body: some View {
        SettingsForm {
            Section(NSLocalizedString("启动", comment: "")) {
                Toggle(NSLocalizedString("显示菜单栏图标", comment: ""), isOn: $app.preferences.showMenuBarIcon)
                Toggle(NSLocalizedString("在 Dock 栏显示", comment: ""), isOn: $app.preferences.showDockIcon)
                Toggle(NSLocalizedString("登录时启动", comment: ""), isOn: Binding(
                    get: { loginStatus == .enabled },
                    set: { on in
                        do { try ToolService.setLaunchAtLogin(on); loginError = nil }
                        catch { loginError = error.localizedDescription }
                        loginStatus = ToolService.launchAtLoginStatus
                    }
                ))
                if loginStatus == .requiresApproval {
                    Text(NSLocalizedString("请在系统设置中允许 Asky 登录时启动。", comment: ""))
                        .foregroundStyle(.secondary)
                    SettingsButton(NSLocalizedString("打开登录项设置…", comment: "")) {
                        ToolService.openLoginItemSettings()
                    }
                } else if loginStatus == .notFound || loginStatus == .unknown {
                    Text(NSLocalizedString("无法确认登录项状态，请在系统设置中检查。", comment: ""))
                        .foregroundStyle(ThemeColor.kWarning)
                    SettingsButton(NSLocalizedString("打开登录项设置…", comment: "")) {
                        ToolService.openLoginItemSettings()
                    }
                }
                if let loginError { Text(loginError).foregroundStyle(ThemeColor.kTextNegative) }
            }
            Section(NSLocalizedString("外观", comment: "")) {
                LabeledContent(NSLocalizedString("应用主题", comment: "")) {
                    SettingsChoice(selection: $app.preferences.appearance, options: [
                        ("system", NSLocalizedString("跟随系统", comment: "")),
                        ("light", NSLocalizedString("浅色", comment: "")),
                        ("dark", NSLocalizedString("深色", comment: ""))
                    ]).fixedSize()
                }
                if SurfaceCompatibility.supportsLiquidGlass {
                    LabeledContent {
                        Toggle("", isOn: $app.preferences.liquidGlass).labelsHidden()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(NSLocalizedString("液态玻璃", comment: ""))
                            Text(NSLocalizedString("关闭后使用背景模糊与描边", comment: ""))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                LauncherWindowModeSetting(selection: $app.preferences.launcherWindowMode)
                LabeledContent {
                    SettingsChoice(selection: $app.preferences.language, options: [
                        (ApplicationLanguage.system, NSLocalizedString("跟随系统", comment: "")),
                        (ApplicationLanguage.simplifiedChinese, "简体中文"),
                        (ApplicationLanguage.traditionalChinese, "繁體中文"),
                        (ApplicationLanguage.english, "English"),
                        (ApplicationLanguage.japanese, "日本語"),
                        (ApplicationLanguage.korean, "한국어"),
                        (ApplicationLanguage.spanish, "Español"),
                        (ApplicationLanguage.french, "Français"),
                        (ApplicationLanguage.portuguese, "Português")
                    ]).fixedSize()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(NSLocalizedString("应用语言", comment: ""))
                        Text(NSLocalizedString("语言更改将在下次启动应用时生效。跟随系统会使用 macOS 的首选语言", comment: ""))
                            .foregroundStyle(.secondary)
                    }
                }
                if app.preferences.language != app.launchLanguage {
                    Text(NSLocalizedString("已保存，下次启动生效。", comment: ""))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { refreshLoginStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLoginStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refreshLoginStatus()
        }
    }

    private func refreshLoginStatus() {
        let current = ToolService.launchAtLoginStatus
        if current != loginStatus { loginError = nil }
        loginStatus = current
    }
}

private struct LauncherWindowModeSetting: View {
    @Binding var selection: LauncherWindowMode

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text(NSLocalizedString("窗口模式", comment: ""))
                Text(NSLocalizedString("选取启动器的打开方式", comment: ""))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 16)
            HStack(spacing: 14) {
                LauncherWindowModeCard(mode: .compact, selected: selection == .compact) {
                    selection = .compact
                }
                LauncherWindowModeCard(mode: .expanded, selected: selection == .expanded) {
                    selection = .expanded
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct LauncherWindowModeCard: View {
    let mode: LauncherWindowMode
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var title: String {
        switch mode {
        case .compact: NSLocalizedString("简洁", comment: "")
        case .expanded: NSLocalizedString("展开", comment: "")
        }
    }

    private var borderColor: Color {
        if selected {
            return scheme == .dark
                ? Color.white.opacity(contrast == .increased ? 0.96 : 0.84)
                : SettingsPalette.monochromeTint(scheme).opacity(contrast == .increased ? 1 : 0.85)
        }
        if hovered {
            return SettingsPalette.focusBorder(scheme, contrast: contrast)
        }
        return ThemeColor.kBorder.color(for: scheme)
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(assetName)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 138, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .inset(by: scheme == .light && (selected || hovered) ? -3 : 0)
                            .strokeBorder(borderColor, lineWidth: selected ? (contrast == .increased ? 2 : 1.5) : 1)
                    }
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : 0.08), radius: selected ? 6 : 3, y: 2)
                Text(title)
                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? ThemeColor.kText.color(for: scheme) : ThemeColor.kTextSubtle.color(for: scheme))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("launcher-window-mode-\(mode.rawValue)")
    }

    private var assetName: String {
        switch mode {
        case .compact: scheme == .dark ? "LauncherModeCompactDark" : "LauncherModeCompactLight"
        case .expanded: scheme == .dark ? "LauncherModeExpandedDark" : "LauncherModeExpandedLight"
        }
    }
}

private enum SearchSettingsRoute: Equatable {
    case includedFolders
    case excludedDirectories
}

private struct SearchNavigationSettings: View {
    @Bindable var app: AppModel
    @State private var route: SearchSettingsRoute?

    var body: some View {
        SettingsSubpageContainer(route: $route) {
            rootView
        } detail: { activeRoute in
            switch activeRoute {
            case .includedFolders:
                SettingsEditableListSubpage(
                    parentTitle: NSLocalizedString("搜索与导航", comment: ""),
                    title: NSLocalizedString("包含的文件夹", comment: ""),
                    emptyText: NSLocalizedString("尚未添加搜索目录", comment: ""),
                    addTitle: NSLocalizedString("添加文件夹", comment: ""),
                    footerText: NSLocalizedString("启动器会在这些目录中建立文件索引并支持快速检索", comment: ""),
                    systemImage: "folder",
                    items: $app.settings.fileScopes,
                    onBack: { route = nil }
                ) {
                    await ToolService.chooseLauncherSearchFolder()?.path
                }
            case .excludedDirectories:
                SettingsEditableListSubpage(
                    parentTitle: NSLocalizedString("搜索与导航", comment: ""),
                    title: NSLocalizedString("排除的目录名", comment: ""),
                    emptyText: NSLocalizedString("暂无排除项", comment: ""),
                    addTitle: NSLocalizedString("添加排除目录", comment: ""),
                    footerText: NSLocalizedString("匹配这些名称的目录将被跳过，不会出现在启动器搜索结果中", comment: ""),
                    systemImage: "folder.badge.minus",
                    items: $app.settings.excludedDirectories,
                    onBack: { route = nil }
                ) {
                    await ToolService.chooseSettingsExclusion(.directory)
                }
            }
        }
        .onChange(of: app.settingsTab) { _, _ in route = nil }
    }

    private var rootView: some View {
        SettingsForm {
            Section {
                SettingsNavigationRow(
                    NSLocalizedString("包含的文件夹", comment: ""),
                    value: String(format: NSLocalizedString("%d 个文件夹", comment: ""), app.settings.fileScopes.count)
                ) {
                    route = .includedFolders
                } leading: {
                    Image(systemName: "folder")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .frame(width: 24, height: 24)
                }
                SettingsNavigationRow(
                    NSLocalizedString("排除的目录名", comment: ""),
                    value: String(format: NSLocalizedString("%d 项", comment: ""), app.settings.excludedDirectories.count)
                ) {
                    route = .excludedDirectories
                } leading: {
                    Image(systemName: "folder.badge.minus")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .frame(width: 24, height: 24)
                }
            } header: {
                Text(NSLocalizedString("搜索范围", comment: ""))
            } footer: {
                Text(NSLocalizedString("管理启动器索引的本地文件夹以及需要忽略的目录名", comment: ""))
            }
            Section(NSLocalizedString("文件夹导航", comment: "")) {
                LabeledContent(NSLocalizedString("输入框为空时按退格键", comment: "")) {
                    SettingsChoice(selection: $app.preferences.folderBackspaceBehavior, options: [
                        (FolderBackspaceBehavior.parent, NSLocalizedString("返回上一层", comment: "")),
                        (FolderBackspaceBehavior.exitNavigation, NSLocalizedString("退出文件夹导航", comment: ""))
                    ]).fixedSize()
                }
            }
            Section(NSLocalizedString("换算默认值", comment: "")) {
                LabeledContent(NSLocalizedString("默认目标时区", comment: "")) {
                    SettingsChoice(selection: $app.preferences.defaultTimeZoneIdentifier,
                                   options: Self.timeZoneOptions,
                                   searchable: true,
                                   searchPlaceholder: NSLocalizedString("搜索时区…", comment: ""),
                                   searchKeywords: Self.timeZoneSearchKeywords).fixedSize()
                }
                LabeledContent(NSLocalizedString("默认目标货币", comment: "")) {
                    SettingsChoice(selection: $app.preferences.defaultCurrencyCode,
                                   options: Self.currencyOptions,
                                   searchable: true,
                                   searchPlaceholder: NSLocalizedString("搜索货币…", comment: ""),
                                   searchKeywords: Self.currencySearchKeywords).fixedSize()
                }
            }
            Section(NSLocalizedString("计算与换算", comment: "")) {
                LabeledContent {
                    Toggle("", isOn: $app.preferences.useNumberGroupingSeparator).labelsHidden()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(NSLocalizedString("数字千分位分隔", comment: ""))
                        Text(NSLocalizedString("为计算与换算结果添加英文千分位逗号（如 1,234,567.89）", comment: ""))
                            .font(.system(size: 12.5))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    }
                }
            }
        }
    }

    private static var timeZoneOptions: [(String, String)] {
        let now = Date()
        return TimeZonePresentation.presets.map { preset in
            let offset = TimeZoneSpec(identifier: preset.identifier).resolveTimeZone()
                .map { TimeZonePresentation.offsetText(for: $0, at: now) } ?? ""
            let label = offset.isEmpty || preset.localizedName == offset
                ? preset.localizedName
                : "\(preset.localizedName) · \(offset)"
            return (preset.identifier, label)
        }
    }

    private static let timeZoneSearchKeywords: [String: String] = Dictionary(
        uniqueKeysWithValues: TimeZonePresentation.presets.map { preset in
            let readableID = preset.identifier.replacingOccurrences(of: "_", with: " ")
            let extra = preset.identifier == "Asia/Shanghai" ? "Beijing China CST" : ""
            let keywords = [preset.identifier, readableID, preset.nameKey, extra]
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            return (preset.identifier, keywords)
        }
    )

    @MainActor private static var currencyOptionsCache: (localeID: String, options: [(String, String)])?

    @MainActor private static var currencyOptions: [(String, String)] {
        let localeID = Locale.current.identifier
        if let cache = currencyOptionsCache, cache.localeID == localeID {
            return cache.options
        }
        let built = CurrencyPresentation.allCodes.map { code in
            let flag = CurrencyPresentation.flag(for: code).map { "\($0) " } ?? ""
            let name = CurrencyPresentation.name(for: code)
            let label = name == code ? "\(flag)\(code)" : "\(flag)\(name) · \(code)"
            return (code, label)
        }
        currencyOptionsCache = (localeID, built)
        return built
    }

    private static let currencySearchKeywords: [String: String] = {
        let enLocale = Locale(identifier: "en")
        return Dictionary(uniqueKeysWithValues: CurrencyPresentation.allCodes.map { code in
            let englishName = enLocale.localizedString(forCurrencyCode: code) ?? ""
            return (code, englishName)
        })
    }()
}

private enum ClipboardSettingsRoute: Equatable {
    case excludedApps
}

private struct ClipboardSettings: View {
    @Bindable var app: AppModel
    @State private var route: ClipboardSettingsRoute?

    var body: some View {
        SettingsSubpageContainer(route: $route) {
            rootView
        } detail: { activeRoute in
            switch activeRoute {
            case .excludedApps:
                SettingsEditableListSubpage(
                    parentTitle: NSLocalizedString("剪贴板", comment: ""),
                    title: NSLocalizedString("排除的应用 Bundle ID", comment: ""),
                    emptyText: NSLocalizedString("暂无排除项", comment: ""),
                    addTitle: NSLocalizedString("添加应用", comment: ""),
                    footerText: NSLocalizedString("从这些应用复制的内容不会被记录到剪贴板历史", comment: ""),
                    systemImage: "app.badge.checkmark",
                    items: $app.settings.clipboardExcludedApps,
                    onBack: { route = nil }
                ) {
                    await ToolService.chooseSettingsExclusion(.application)
                }
            }
        }
        .onChange(of: app.settingsTab) { _, _ in route = nil }
    }

    private var rootView: some View {
        SettingsForm {
            Section(NSLocalizedString("剪贴板", comment: "")) {
                Toggle(NSLocalizedString("记录剪贴板历史", comment: ""), isOn: $app.settings.clipboardEnabled)
                LabeledContent(NSLocalizedString("历史保留时间", comment: "")) {
                    SettingsChoice(selection: $app.settings.clipboardRetention, options: [
                        (ClipboardRetention.eightHours, NSLocalizedString("8 小时", comment: "")),
                        (ClipboardRetention.oneDay, NSLocalizedString("1 天", comment: "")),
                        (ClipboardRetention.threeDays, NSLocalizedString("3 天", comment: "")),
                        (ClipboardRetention.sevenDays, NSLocalizedString("7 天", comment: "")),
                        (ClipboardRetention.thirtyDays, NSLocalizedString("30 天", comment: ""))
                    ]).fixedSize()
                }
            }

            Section {
                SettingsNavigationRow(
                    NSLocalizedString("排除的应用 Bundle ID", comment: ""),
                    value: String(format: NSLocalizedString("%d 项", comment: ""), app.settings.clipboardExcludedApps.count)
                ) {
                    route = .excludedApps
                } leading: {
                    Image(systemName: "hand.raised")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .frame(width: 24, height: 24)
                }
            } header: {
                Text(NSLocalizedString("隐私保护", comment: ""))
            } footer: {
                Text(NSLocalizedString("指定不记录剪贴板内容的应用，例如密码管理器", comment: ""))
            }

            Section {
                SettingsActionRow(
                    title: NSLocalizedString("清空未固定的剪贴板历史", comment: ""),
                    tone: .destructive
                ) {
                    let store = app.clipboardStore
                    let ids = store.recent(limit: 100_000).filter { !$0.pinned }.map(\.id)
                    ClipboardMonitor.removeFiles((try? store.delete(ids: ids)) ?? [])
                }
            } footer: {
                Text(NSLocalizedString("已固定的剪贴板条目会继续保留", comment: ""))
            }
        }
    }
}

// MARK: Sources

private enum SourceSettingsRoute: Equatable {
    case notes
    case messages
    case reminders
}

private struct SourceSettings: View {
    @Bindable var app: AppModel
    @State private var route: SourceSettingsRoute?
    @State private var availableFolders: [NotesFolder] = []
    @State private var loadingFolders = false
    @State private var foldersLoaded = false
    @State private var folderError: String?

    private var displayedFolders: [NotesFolder] {
        availableFolders + app.settings.notesFolders.filter { !availableFolders.contains($0) }
    }

    private func connectNotes() async {
        guard !loadingFolders else { return }
        loadingFolders = true
        folderError = nil
        defer { loadingFolders = false }
        app.settings.enabledSources.insert(.notes)
        let result = await app.tools.submit(ActionRequest(tool: "notes_list_folders", arguments: .object([:]),
                                                         origin: .launcher, intent: .explicitRequest))
        guard result.status == .completed, let output = result.output else {
            folderError = result.error?.message ?? NSLocalizedString("无法读取备忘录文件夹，请重试", comment: "")
            return
        }
        do {
            availableFolders = try JSONDecoder().decode([NotesFolder].self, from: output.canonicalData())
            foldersLoaded = true
            // Refresh identifiers for existing selections without expanding their access scope.
            app.settings.notesFolders = app.settings.notesFolders.map { saved in
                availableFolders.first(where: { $0.matchesLocation(saved) }) ?? saved
            }
        } catch {
            folderError = NSLocalizedString("无法读取备忘录文件夹，请重试", comment: "")
        }
    }

    private static let directToggleSources: [(DataSourceID, String)] = [
        (.calendar, NSLocalizedString("日历", comment: "")),
        (.reminders, NSLocalizedString("提醒事项", comment: "")),
        (.contacts, NSLocalizedString("通讯录", comment: "")),
        (.chrome, NSLocalizedString("Chrome 标签与书签", comment: "")),
        (.shortcuts, NSLocalizedString("快捷指令", comment: "")),
        (.memory, NSLocalizedString("个人记忆", comment: "")),
        (.maps, NSLocalizedString("路线时间（MapKit）", comment: "")),
    ]

    private var notesStatusText: String {
        guard app.settings.enabledSources.contains(.notes) else {
            return NSLocalizedString("已关闭", comment: "")
        }
        if app.settings.notesFolders.isEmpty {
            return NSLocalizedString("未选文件夹", comment: "")
        }
        return String(format: NSLocalizedString("已选 %d 个文件夹", comment: ""), app.settings.notesFolders.count)
    }

    private var messagesStatusText: String {
        guard app.settings.enabledSources.contains(.messages) else {
            return NSLocalizedString("已关闭", comment: "")
        }
        if app.settings.advisorReadsMessages == true {
            return String(format: NSLocalizedString("读取最近 %d 天", comment: ""), app.settings.messagesLookback)
        }
        return NSLocalizedString("仅草稿交接", comment: "")
    }

    private var proactiveStatusText: String {
        if app.settings.proactiveReminders && app.settings.backgroundAI {
            return NSLocalizedString("含后台 AI 判断", comment: "")
        }
        return app.settings.proactiveReminders
            ? NSLocalizedString("已开启", comment: "")
            : NSLocalizedString("已关闭", comment: "")
    }

    var body: some View {
        SettingsSubpageContainer(route: $route) {
            rootView
        } detail: { activeRoute in
            switch activeRoute {
            case .notes:
                notesSubpage
            case .messages:
                messagesSubpage
            case .reminders:
                proactiveRemindersSubpage
            }
        }
        .onChange(of: app.settingsTab) { _, _ in route = nil }
    }

    private var rootView: some View {
        SettingsForm {
            Section {
                SettingsNavigationRow(
                    NSLocalizedString("备忘录", comment: ""),
                    value: notesStatusText
                ) {
                    route = .notes
                } leading: {
                    sourceIcon(.notes)
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                }

                SettingsNavigationRow(
                    NSLocalizedString("信息（查询与草稿交接）", comment: ""),
                    value: messagesStatusText
                ) {
                    route = .messages
                } leading: {
                    sourceIcon(.messages)
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                }

                ForEach(Self.directToggleSources, id: \.0) { id, label in
                    Toggle(isOn: Binding(
                        get: { app.settings.enabledSources.contains(id) },
                        set: { on in if on { app.settings.enabledSources.insert(id) } else { app.settings.enabledSources.remove(id) } })) {
                        HStack(spacing: 10) {
                            sourceIcon(id)
                                .frame(width: 24, height: 24)
                                .accessibilityHidden(true)
                            Text(label)
                        }
                    }
                }
            } header: {
                Text(NSLocalizedString("AI 与工具可使用的来源", comment: ""))
            } footer: {
                Text(NSLocalizedString("开启 MapKit 后，地点搜索与路线查询会向地图服务发送必要地点；无需 API Key，不会自动获取当前位置", comment: ""))
            }

            Section {
                Toggle(NSLocalizedString("允许 AI 搜索公开网页", comment: ""), isOn: Binding(
                    get: { app.settings.webSearchEnabled != false },
                    set: { app.settings.webSearchEnabled = $0 }))
                SettingsNavigationRow(
                    NSLocalizedString("情境提醒", comment: ""),
                    value: proactiveStatusText
                ) {
                    route = .reminders
                } leading: {
                    Image(systemName: "bell.badge")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .frame(width: 24, height: 24)
                }
            } header: {
                Text(NSLocalizedString("联网与主动能力", comment: ""))
            }
        }
    }

    private var notesSubpage: some View {
        VStack(spacing: 0) {
            SettingsSubpageHeader(
                parentTitle: NSLocalizedString("数据来源", comment: ""),
                title: NSLocalizedString("备忘录", comment: ""),
                onBack: { route = nil }
            ) {
                if loadingFolders {
                    ProgressView().controlSize(.small)
                }
                SettingsLinkButton(title: NSLocalizedString(foldersLoaded ? "刷新" : "连接", comment: "")) {
                    Task { await connectNotes() }
                }
                .disabled(loadingFolders)
            }

            SettingsForm {
                Section {
                    Toggle(NSLocalizedString("允许访问备忘录", comment: ""), isOn: Binding(
                        get: { app.settings.enabledSources.contains(.notes) },
                        set: { on in
                            if on { app.settings.enabledSources.insert(.notes) }
                            else { app.settings.enabledSources.remove(.notes) }
                        }
                    ))
                } footer: {
                    Text(NSLocalizedString("仅允许 AI 读取下方已勾选的备忘录文件夹", comment: ""))
                }

                Section {
                    if displayedFolders.isEmpty {
                        Text(NSLocalizedString(foldersLoaded ? "未找到文件夹，请先在 Apple 备忘录中添加账户或创建文件夹，再刷新" : "连接备忘录后，选择允许 AI 访问的文件夹", comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    }
                    let accounts = Array(Set(displayedFolders.map(\.account))).sorted()
                    ForEach(accounts, id: \.self) { account in
                        ForEach(displayedFolders.filter { $0.account == account }, id: \.self) { folder in
                            Toggle(isOn: Binding(
                                get: { app.settings.notesFolders.contains(folder) },
                                set: { selected in
                                    app.settings.notesFolders.removeAll { $0 == folder }
                                    if selected { app.settings.notesFolders.append(folder) }
                                })) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Label { Text(folder.folder) } icon: { Image(mingCute: "folder") }
                                        if foldersLoaded && !availableFolders.contains(folder) {
                                            Text(NSLocalizedString("未找到，请取消选择或刷新", comment: ""))
                                                .font(.system(size: 12))
                                                .foregroundStyle(ThemeColor.kTextSubtle)
                                        }
                                    }
                                    if !account.isEmpty {
                                        Text(account).font(.system(size: 12)).foregroundStyle(ThemeColor.kTextSubtle)
                                    }
                                }
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        }
                    }
                    if let folderError {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(folderError).foregroundStyle(ThemeColor.kTextNegative)
                            SettingsLinkButton(title: NSLocalizedString("打开自动化权限设置…", comment: "")) {
                                do { try SystemPermissions.openSettings(.automation) }
                                catch { self.folderError = error.localizedDescription }
                            }
                        }
                    }
                } header: {
                    Text(NSLocalizedString("授权的备忘录文件夹", comment: ""))
                }
            }
        }
    }

    private var messagesSubpage: some View {
        VStack(spacing: 0) {
            SettingsSubpageHeader(
                parentTitle: NSLocalizedString("数据来源", comment: ""),
                title: NSLocalizedString("信息（查询与草稿交接）", comment: ""),
                onBack: { route = nil }
            )

            SettingsForm {
                Section {
                    Toggle(NSLocalizedString("启用信息数据来源", comment: ""), isOn: Binding(
                        get: { app.settings.enabledSources.contains(.messages) },
                        set: { on in
                            if on { app.settings.enabledSources.insert(.messages) }
                            else { app.settings.enabledSources.remove(.messages) }
                        }
                    ))
                } footer: {
                    Text(NSLocalizedString("开启后可协助准备短信草稿并在需要时检索相关消息", comment: ""))
                }

                Section {
                    Toggle(NSLocalizedString("让 AI 读取短信与 iMessage", comment: ""), isOn: Binding(
                        get: { app.settings.advisorReadsMessages ?? false },
                        set: { app.settings.advisorReadsMessages = $0 }))
                    if app.settings.advisorReadsMessages == true {
                        LabeledContent(NSLocalizedString("读取时间范围", comment: "")) {
                            SettingsChoice(selection: Binding(
                                get: { app.settings.messagesLookback },
                                set: { app.settings.messagesLookbackDays = $0 }),
                                options: AppSettings.messagesLookbackChoices.map {
                                    ($0, String(format: NSLocalizedString("最近 %d 天", comment: ""), $0))
                                })
                        }
                    }
                } header: {
                    Text(NSLocalizedString("短信读取", comment: ""))
                } footer: {
                    Text(NSLocalizedString("需要完全磁盘访问权限才能读取本地短信数据库", comment: ""))
                }
            }
        }
    }

    private var proactiveRemindersSubpage: some View {
        VStack(spacing: 0) {
            SettingsSubpageHeader(
                parentTitle: NSLocalizedString("数据来源", comment: ""),
                title: NSLocalizedString("情境提醒", comment: ""),
                onBack: { route = nil }
            )

            SettingsForm {
                Section {
                    Toggle(NSLocalizedString("主动提醒（冲突、出行准备、重要日期）", comment: ""), isOn: $app.settings.proactiveReminders)
                    Toggle(NSLocalizedString("后台 AI 判断（默认关闭）", comment: ""), isOn: $app.settings.backgroundAI)
                } footer: {
                    Text(NSLocalizedString("开启后，Asky 会结合日程与提醒事项在合适时机发出轻量提示", comment: ""))
                }
            }
        }
    }

    @ViewBuilder private func sourceIcon(_ source: DataSourceID) -> some View {
        DataSourceIcon(source: source)
            // The bundled logo has no native Icon Services drop shadow.
            .shadow(color: .black.opacity(source == .memory ? 0.22 : 0), radius: 1, x: 0, y: 1)
            .overlay {
                if source == .chrome || source == .memory {
                    // Preserve the native plate and shadow. Enlarge only the central
                    // mark, whose white inset is much larger than the filled app tiles.
                    DataSourceIcon(source: source)
                        .frame(width: 24, height: 24)
                        .scaleEffect(source == .chrome ? 1.14 : 1.4)
                        .frame(width: 18, height: 18)
                        .clipShape(Circle())
                }
            }
    }
}

// MARK: Model

private struct ModelSettingsView: View {
    let app: AppModel
    @State private var draft = ModelConfigurationDraft(provider: "custom", baseURL: nil, model: nil)
    @State private var key = ""
    @State private var message: String?
    @State private var capabilities: ModelCapabilities?
    @State private var checking = false
    @State private var saving = false
    @State private var checked = false
    @State private var checkFailed = false

    var body: some View {
        Section(NSLocalizedString("供应商与模型", comment: "")) {
            LabeledContent(NSLocalizedString("供应商", comment: "")) {
                SettingsChoice(selection: Binding(get: { draft.provider }, set: { value in
                    draft.select(value)
                    key = ""
                    message = nil
                    checked = false
                }), options: ModelProviderPreset.all.map { ($0.id, NSLocalizedString($0.name, comment: "")) } + [
                    ("custom", NSLocalizedString("完全自定义（OpenAI 兼容）", comment: ""))
                ])
            }
            // Lifecycle lives on a row: modifiers on this multi-section body would repeat per section.
            .task(id: checked) {
                guard checked else { return }
                do { try await Task.sleep(for: .milliseconds(1500)); checked = false }
                catch { }
            }
            .onAppear {
                draft = ModelConfigurationDraft(provider: app.preferences.provider,
                    baseURL: app.modelConfiguration?.baseURL.absoluteString, model: app.modelConfiguration?.modelName)
            }
            if let preset = ModelProviderPreset.find(draft.provider) {
                LabeledContent(NSLocalizedString("模型", comment: "")) {
                    SettingsChoice(selection: $draft.model, options: preset.models.map { ($0, $0) })
                }
                LabeledContent(NSLocalizedString("API 地址", comment: "")) {
                    Text(preset.baseURL).font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary).textSelection(.enabled)
                }
            } else {
                SettingsTextField(NSLocalizedString("API 地址", comment: ""), text: $draft.baseURL, prompt: Text("https://api.example.com/v1"))
                SettingsTextField(NSLocalizedString("模型名", comment: ""), text: $draft.model)
                Text(NSLocalizedString("填写 OpenAI 兼容的基础地址，不要包含 /chat/completions；模型名需与服务商提供的名称一致", comment: ""))
                    .foregroundStyle(.secondary)
            }
            SettingsSecureField(NSLocalizedString("API Key", comment: ""), text: $key,
                                prompt: Text(NSLocalizedString(canReuseKey ? "已保存，留空不变" : "输入 API Key", comment: "")))
            HStack {
                Text(statusText).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                SettingsButton(actionTitle, isLoading: saving || checking, isComplete: checked,
                               loadingTitle: NSLocalizedString(saving ? "保存中…" : "检查中…", comment: "")) {
                    Task { await saveAndCheck() }
                }
                .disabled(saving || checking || checked)
                .accessibilityLabel(checked ? NSLocalizedString("检查完成", comment: "") : actionTitle)
            }
            if let message { Text(message).foregroundStyle(ThemeColor.kTextNegative) }
        }
        .disabled(saving || checking)
        if matchesSavedConfiguration, let c = capabilities ?? app.modelConfiguration?.capabilities {
            Section(NSLocalizedString("模型能力", comment: "")) {
                LabeledContent(NSLocalizedString("文本", comment: ""), value: capabilityLabel(c.text))
                LabeledContent(NSLocalizedString("工具调用", comment: ""), value: capabilityLabel(c.tools))
                LabeledContent(NSLocalizedString("图像输入", comment: ""), value: capabilityLabel(c.image))
            }
        }
    }

    private var canReuseKey: Bool {
        draft.canReuseCredential(savedBaseURL: app.modelConfiguration?.baseURL.absoluteString)
    }

    private var matchesSavedConfiguration: Bool {
        guard let configuration = app.modelConfiguration else { return false }
        return canReuseKey && draft.model == configuration.modelName && key.isEmpty
    }

    private var actionTitle: String {
        NSLocalizedString(matchesSavedConfiguration ? "重新检查" : "保存并检查", comment: "")
    }

    private var statusText: String {
        if app.modelConfiguration == nil { return NSLocalizedString("尚未配置模型", comment: "") }
        return NSLocalizedString(matchesSavedConfiguration ? "当前配置已生效" : "有未保存的更改", comment: "")
    }

    private func saveAndCheck() async {
        if !matchesSavedConfiguration {
            guard await save() else { return }
        }
        await check()
    }

    private func capabilityLabel(_ value: CapabilityStatus) -> String {
        switch value {
        case .available: NSLocalizedString("可用", comment: "")
        case .unavailable: NSLocalizedString("不可用", comment: "")
        case .unknown: checkFailed ? NSLocalizedString("检查失败", comment: "") : NSLocalizedString("未检查", comment: "")
        }
    }

    @discardableResult
    private func save() async -> Bool {
        message = nil
        key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        saving = true
        defer { saving = false }
        guard let url = URL(string: draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host)),
              !draft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message = NSLocalizedString("请填写有效的 https 地址与模型名。", comment: "")
            return false
        }
        do {
            if let agent = app.agent, await agent.state == .busy {
                message = NSLocalizedString("请等待当前 AI 任务结束后保存模型设置。", comment: ""); return false
            }
            let account = app.modelConfiguration?.credentialRef ?? ModelSettings.keyAccount
            guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (canReuseKey && app.keychain.contains(account: account)) else {
                message = NSLocalizedString("请填写此服务商的 API Key；切换 API 地址后不能沿用原来的 Key。", comment: "")
                return false
            }
            if !key.isEmpty {
                key = key.trimmingCharacters(in: .whitespacesAndNewlines)
                try app.keychain.set(key, account: account)
                await app.credentialSession.remember(key, account: account)
            }
            app.preferences.provider = draft.provider
            app.modelConfiguration = ModelConfiguration(baseURL: url, modelName: draft.model.trimmingCharacters(in: .whitespacesAndNewlines), credentialRef: account)
            key = ""
            await app.agent?.shutdown()
            capabilities = nil
            checkFailed = false
            return true
        } catch {
            message = String(format: NSLocalizedString("钥匙串写入失败：%@", comment: ""), String(describing: error))
            return false
        }
    }

    private func check() async {
        guard var cfg = app.modelConfiguration else { return }
        message = nil
        checking = true
        defer { checking = false }
        do {
            guard let key = try await app.readModelCredential(account: cfg.credentialRef) else {
                message = NSLocalizedString("请先保存 API Key。", comment: ""); return
            }
            let report = await ModelCapabilityCheck.run(baseURL: cfg.baseURL, model: cfg.modelName, apiKey: key)
            cfg.capabilities = report.capabilities
            app.modelConfiguration = cfg
            capabilities = report.capabilities
            checkFailed = !report.failures.isEmpty
            message = report.failures.isEmpty ? nil : report.failures.joined(separator: "\n")
            checked = true
        } catch { message = error.localizedDescription }
    }

}

// MARK: External MCP

private struct MCPSettings: View {
    @Bindable var app: AppModel
    @State private var instances: [MCPInstance] = []
    @State private var selectedInstanceID: String?
    @State private var newName = ""
    @State private var issued: (name: String, credential: String)?
    @State private var error: String?

    /// Never exposed externally regardless of instance settings.
    static let exposable: [DataSourceID] = [.calendar, .reminders, .notes, .contacts, .chrome, .shortcuts, .messages]

    var body: some View {
        SettingsSubpageContainer(route: $selectedInstanceID) {
            rootView
        } detail: { instanceID in
            if let index = instances.firstIndex(where: { $0.id == instanceID }) {
                instanceDetailView(instance: $instances[index])
            } else {
                rootView
            }
        }
        .onAppear(perform: reload)
        .onChange(of: app.settingsTab) { _, _ in selectedInstanceID = nil }
    }

    private var rootView: some View {
        SettingsForm {
            Section(NSLocalizedString("外部 MCP", comment: "")) {
                LabeledContent(NSLocalizedString("本地连接", comment: ""),
                               value: app.isMCPListening
                                   ? NSLocalizedString("监听中", comment: "")
                                   : NSLocalizedString("未监听（无已启用实例）", comment: ""))
                if let e = app.mcpServerError { Text(e).foregroundStyle(ThemeColor.kTextNegative) }
            }
            if let issued {
                Section(String(format: NSLocalizedString("新实例“%@”的配置（凭据只显示这一次）", comment: ""), issued.name)) {
                    Text(Self.configSnippet(credential: issued.credential))
                        .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    HStack(spacing: 12) {
                        SettingsButton(NSLocalizedString("复制配置", comment: "")) {
                            ClipboardAccess.copyConcealed(Self.configSnippet(credential: issued.credential))
                        }
                        SettingsButton(NSLocalizedString("我已保存", comment: "")) { self.issued = nil }
                        Spacer()
                    }
                }
            }
            Section {
                if instances.isEmpty {
                    Text(NSLocalizedString("尚未创建 MCP 实例", comment: ""))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                } else {
                    ForEach(instances) { inst in
                        SettingsNavigationRow(
                            inst.name,
                            subtitle: String(format: NSLocalizedString("已选 %d 个来源", comment: ""), inst.sources.count),
                            value: instanceStatusText(inst)
                        ) {
                            selectedInstanceID = inst.id
                        } leading: {
                            Image(systemName: "link")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .frame(width: 24, height: 24)
                        }
                    }
                }
            } header: {
                Text(NSLocalizedString("MCP 实例", comment: ""))
            } footer: {
                Text(NSLocalizedString("点击实例可配置启停状态、只读模式与开放的数据来源", comment: ""))
            }

            Section(NSLocalizedString("创建新实例", comment: "")) {
                HStack(alignment: .settingsInput) {
                    SettingsTextField(NSLocalizedString("实例名称（如 Claude Desktop）", comment: ""), text: $newName)
                    SettingsButton(NSLocalizedString("创建", comment: "")) {
                        do {
                            let (inst, cred) = try app.gateway.register(name: newName.isEmpty ? NSLocalizedString("MCP 客户端", comment: "") : newName)
                            issued = (inst.name, cred)
                            newName = ""
                            reload()
                        } catch { self.error = "\(error)" }
                    }
                }
                if let error { Text(error).foregroundStyle(ThemeColor.kTextNegative) }
            }
        }
    }

    private func instanceDetailView(instance: Binding<MCPInstance>) -> some View {
        VStack(spacing: 0) {
            SettingsSubpageHeader(
                parentTitle: "MCP",
                title: instance.wrappedValue.name,
                onBack: { selectedInstanceID = nil }
            )

            SettingsForm {
                Section(NSLocalizedString("连接设置", comment: "")) {
                    Toggle(NSLocalizedString("启用", comment: ""), isOn: instance.enabled)
                        .onChange(of: instance.wrappedValue.enabled) { save(instance.wrappedValue) }
                    Toggle(NSLocalizedString("只读", comment: ""), isOn: instance.readOnly)
                        .onChange(of: instance.wrappedValue.readOnly) { save(instance.wrappedValue) }
                }

                Section {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), alignment: .leading)],
                              alignment: .leading, spacing: 12) {
                        ForEach(Self.exposable, id: \.self) { s in
                            SettingsCheckbox(title: s.rawValue, isOn: Binding(
                                get: { instance.wrappedValue.sources.contains(s) },
                                set: { on in
                                    if on { instance.wrappedValue.sources.append(s) }
                                    else { instance.wrappedValue.sources.removeAll { $0 == s } }
                                    save(instance.wrappedValue)
                                }))
                            .fixedSize()
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } header: {
                    Text(NSLocalizedString("允许访问的数据来源", comment: ""))
                }

                Section {
                    SettingsActionRow(
                        title: NSLocalizedString("撤销 MCP 授权", comment: ""),
                        tone: .destructive
                    ) {
                        try? MCPInstanceStore(app.store).delete(instance.wrappedValue.id)
                        selectedInstanceID = nil
                        reload()
                    }
                } footer: {
                    Text(NSLocalizedString("撤销后该外部客户端将立即失去对 Asky 的访问权限", comment: ""))
                }
            }
        }
    }

    private func instanceStatusText(_ inst: MCPInstance) -> String {
        guard inst.enabled else { return NSLocalizedString("已停用", comment: "") }
        return inst.readOnly
            ? NSLocalizedString("只读", comment: "")
            : NSLocalizedString("读取和互动", comment: "")
    }

    private func save(_ inst: MCPInstance) {
        try? MCPInstanceStore(app.store).update(inst)
        app.refreshMCPServer()
    }

    private func reload() {
        instances = MCPInstanceStore(app.store).all()
        app.refreshMCPServer()
    }

    static func configSnippet(credential: String) -> String {
        """
        {
          "mcpServers": {
            "asky": {
              "command": "\(AppModel.bridgeExecutablePath)",
              "env": { "ASKY_MCP_CREDENTIAL": "\(credential)" }
            }
          }
        }
        """
    }
}

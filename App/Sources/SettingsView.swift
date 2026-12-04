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
            case .mcp: SettingsForm {
                MCPSettings(app: app)
            }
            case .data: SettingsForm {
                ConversationHistorySettings(app: app)
                MemorySettings(app: app)
                AgentPromptSettings(app: app)
            }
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

private struct SearchNavigationSettings: View {
    @Bindable var app: AppModel

    var body: some View {
        SettingsForm {
            Section(NSLocalizedString("文件搜索范围", comment: "")) {
                SettingsEditableList(title: NSLocalizedString("包含的文件夹", comment: ""),
                                     emptyText: NSLocalizedString("尚未添加搜索目录", comment: ""),
                                     systemImage: "folder",
                                     items: $app.settings.fileScopes) {
                    await ToolService.chooseLauncherSearchFolder()?.path
                }
                SettingsExclusionList(title: NSLocalizedString("排除的目录名", comment: ""),
                                      selection: .directory,
                                      items: $app.settings.excludedDirectories)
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
                            .foregroundStyle(.secondary)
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

private struct ClipboardSettings: View {
    @Bindable var app: AppModel

    var body: some View {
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
                SettingsExclusionList(title: NSLocalizedString("排除的应用 Bundle ID", comment: ""),
                                      selection: .application,
                                      items: $app.settings.clipboardExcludedApps)
                SettingsButton(NSLocalizedString("清空未固定的剪贴板历史", comment: ""), role: .destructive) {
                    let store = app.clipboardStore
                    let ids = store.recent(limit: 100_000).filter { !$0.pinned }.map(\.id)
                    ClipboardMonitor.removeFiles((try? store.delete(ids: ids)) ?? [])
                }
            }
        }
    }
}

// MARK: Sources

private struct SourceSettings: View {
    @Bindable var app: AppModel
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
            folderError = result.error?.message ?? NSLocalizedString("无法读取备忘录文件夹，请重试。", comment: "")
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
            folderError = NSLocalizedString("无法读取备忘录文件夹，请重试。", comment: "")
        }
    }

    static let labels: [(DataSourceID, String)] = [
        (.calendar, NSLocalizedString("日历", comment: "")), (.reminders, NSLocalizedString("提醒事项", comment: "")), (.notes, NSLocalizedString("备忘录", comment: "")), (.contacts, NSLocalizedString("通讯录", comment: "")), (.chrome, NSLocalizedString("Chrome 标签与书签", comment: "")),
        (.shortcuts, NSLocalizedString("快捷指令", comment: "")), (.messages, NSLocalizedString("信息（查询与草稿交接）", comment: "")), (.memory, NSLocalizedString("个人记忆", comment: "")), (.maps, NSLocalizedString("路线时间（MapKit）", comment: "")),
    ]

    var body: some View {
        SettingsForm {
            Section {
                ForEach(Self.labels, id: \.0) { id, label in
                    Toggle(isOn: Binding(
                        get: { app.settings.enabledSources.contains(id) },
                        set: { on in if on { app.settings.enabledSources.insert(id) } else { app.settings.enabledSources.remove(id) } })) {
                        HStack(spacing: 8) {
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
                    .font(.system(size: 12))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
            }
            Section(NSLocalizedString("联网搜索", comment: "")) {
                Toggle(NSLocalizedString("允许 AI 搜索公开网页", comment: ""), isOn: Binding(
                    get: { app.settings.webSearchEnabled != false },
                    set: { app.settings.webSearchEnabled = $0 }))
            }
            Section(NSLocalizedString("授权的备忘录文件夹", comment: "")) {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsListHeader(title: NSLocalizedString("允许访问的文件夹", comment: "")) {
                        if loadingFolders { ProgressView().controlSize(.small) }
                        SettingsButton(NSLocalizedString(foldersLoaded ? "刷新" : "连接", comment: ""),
                                       systemImage: foldersLoaded ? "arrow.clockwise" : "link") {
                            Task { await connectNotes() }
                        }
                        .accessibilityLabel(NSLocalizedString(foldersLoaded ? "刷新文件夹" : "连接备忘录", comment: ""))
                        .disabled(loadingFolders)
                    }
                    SettingsInsetBox {
                        if displayedFolders.isEmpty {
                            Text(NSLocalizedString(foldersLoaded ? "未找到文件夹，请先在 Apple 备忘录中添加账户或创建文件夹，再刷新。" : "连接备忘录后，选择允许 AI 访问的文件夹", comment: ""))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(Array(Set(displayedFolders.map(\.account))).sorted(), id: \.self) { account in
                            Text(account).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                                .padding(.top, 4)
                            ForEach(displayedFolders.filter { $0.account == account }, id: \.self) { folder in
                                Toggle(isOn: Binding(
                                    get: { app.settings.notesFolders.contains(folder) },
                                    set: { selected in
                                        app.settings.notesFolders.removeAll { $0 == folder }
                                        if selected { app.settings.notesFolders.append(folder) }
                                    })) {
                                    HStack {
                                        Label { Text(folder.folder) } icon: { Image(mingCute: "folder") }
                                        if foldersLoaded && !availableFolders.contains(folder) {
                                            Text(NSLocalizedString("未找到，请取消选择或刷新", comment: "")).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .toggleStyle(.switch)
                                .controlSize(.small)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
                if let folderError {
                    Text(folderError).foregroundStyle(ThemeColor.kTextNegative)
                    SettingsButton(NSLocalizedString("打开自动化权限设置…", comment: "")) {
                        do { try SystemPermissions.openSettings(.automation) }
                        catch { self.folderError = error.localizedDescription }
                    }
                }
            }

            Section(NSLocalizedString("情境提醒", comment: "")) {
                Toggle(NSLocalizedString("主动提醒（冲突、出行准备、重要日期）", comment: ""), isOn: $app.settings.proactiveReminders)
                Toggle(NSLocalizedString("后台 AI 判断（默认关闭）", comment: ""), isOn: $app.settings.backgroundAI)
            }
            Section(NSLocalizedString("短信读取", comment: "")) {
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

private struct ConversationHistorySettings: View {
    @Bindable var app: AppModel

    var body: some View {
        Section(NSLocalizedString("对话历史", comment: "")) {
            LabeledContent(NSLocalizedString("保留时间", comment: "")) {
                HStack(spacing: 12) {
                    SettingsChoice(selection: $app.settings.conversationRetention, options: [
                        (.sevenDays, NSLocalizedString("7 天", comment: "")),
                        (.thirtyDays, NSLocalizedString("30 天", comment: "")),
                        (.ninetyDays, NSLocalizedString("90 天", comment: "")),
                        (.forever, NSLocalizedString("永久", comment: ""))
                    ]).fixedSize()
                    SettingsButton(NSLocalizedString("清空对话历史", comment: ""), role: .destructive) {
                        Task { await app.clearConversationHistory() }
                    }.disabled(app.isCleaningConversationHistory || !app.activeConversationIDs.isEmpty)
                }
            }
            if let error = app.conversationCleanupError {
                Text(error).foregroundStyle(ThemeColor.kTextNegative)
            }
        }
    }
}

// MARK: Memory

private struct MemorySettings: View {
    @Bindable var app: AppModel

    var body: some View {
        Section(NSLocalizedString("记忆", comment: "")) {
            Toggle(NSLocalizedString("开启记忆", comment: ""), isOn: Binding(
                get: { !app.settings.memoryExtractionPaused },
                set: { app.settings.memoryExtractionPaused = !$0 }
            ))
            Button {
                try? app.memory.ensureSoulExists(style: app.settings.agentPromptStyle.rawValue,
                                                 customInstructions: app.settings.agentCustomInstructions)
                ToolService.revealInFinder(app.memory.soulURL)
            } label: {
                LabeledContent {
                    Image(mingCute: "arrow.up.forward.app").foregroundStyle(.secondary)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(NSLocalizedString("灵魂设定（SOUL.md）", comment: ""))
                        Text(NSLocalizedString("定义 Asky 的性格与长期原则，后台记忆整理不会改写", comment: ""))
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                try? app.memory.ensureExists()
                ToolService.revealInFinder(app.memory.indexURL)
            } label: {
                LabeledContent {
                    Image(mingCute: "arrow.up.forward.app").foregroundStyle(.secondary)
                } label: {
                    Text(NSLocalizedString("记忆文件", comment: ""))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: Agent Prompt

private struct AgentPromptSettings: View {
    @Bindable var app: AppModel
    @State private var draft = ""
    @State private var loadedDraft = false
    @State private var editorFocused = false
    @State private var saved = false
    @State private var copiedLegacy = false
    @Environment(\.colorScheme) private var scheme

    private var savedInstructions: String {
        app.settings.agentPromptConfiguration.normalizedCustomInstructions ?? ""
    }

    private var normalizedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasUnsavedChanges: Bool {
        loadedDraft && normalizedDraft != savedInstructions
    }

    private var canClear: Bool {
        !draft.isEmpty || app.settings.hasCustomAgentInstructions
    }

    private var styleDescription: String {
        switch app.settings.agentPromptStyle {
        case .friendly:
            NSLocalizedString("自然轻松，像靠谱的朋友一样直接聊天", comment: "")
        case .rigorous:
            NSLocalizedString("客观克制、条理清晰，注重事实与逻辑", comment: "")
        }
    }

    private var statusText: String {
        if hasUnsavedChanges { return NSLocalizedString("有未保存的更改", comment: "") }
        if app.settings.hasCustomAgentInstructions { return NSLocalizedString("已保存自定义提示词", comment: "") }
        return NSLocalizedString("可选，留空仅使用所选风格", comment: "")
    }

    var body: some View {
        Section(NSLocalizedString("个性化", comment: "")) {
            LabeledContent {
                SettingsChoice(selection: $app.settings.agentPromptStyle, options: [
                    (.friendly, NSLocalizedString("亲和", comment: "")),
                    (.rigorous, NSLocalizedString("严谨", comment: ""))
                ]).fixedSize()
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("回复风格", comment: ""))
                    Text(styleDescription)
                        .foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("自定义提示词", comment: ""))
                    Text(NSLocalizedString("补充称呼、回答偏好或背景信息，叠加在所选风格之上", comment: ""))
                        .foregroundStyle(.secondary)
                }
                SettingsMultilineTextEditor(
                    text: $draft,
                    isFocused: $editorFocused,
                    placeholder: NSLocalizedString("例如：叫我 Alex；技术问题优先给 Swift 示例；回答尽量简短", comment: ""),
                    accessibilityLabel: NSLocalizedString("自定义提示词", comment: ""),
                    accessibilityIdentifier: "agentCustomInstructionsEditor",
                    minHeight: 96
                )
                .fixedSize(horizontal: false, vertical: true)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .settingsInputChrome(scheme: scheme, focused: editorFocused, cornerRadius: 10)
                HStack(spacing: 12) {
                    Text(statusText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if canClear {
                        SettingsButton(NSLocalizedString("清空", comment: "")) {
                            clear()
                        }
                    }
                    if hasUnsavedChanges {
                        SettingsButton(NSLocalizedString("取消", comment: "")) {
                            draft = savedInstructions
                            saved = false
                        }
                    }
                    SettingsButton(NSLocalizedString("保存", comment: ""), isComplete: saved) {
                        save()
                    }
                    .disabled(!hasUnsavedChanges || saved)
                    .accessibilityLabel(saved ? NSLocalizedString("已保存", comment: "") : NSLocalizedString("保存", comment: ""))
                }
            }
            .onAppear {
                if !loadedDraft {
                    draft = savedInstructions
                    loadedDraft = true
                }
            }
            .onChange(of: app.settings.agentCustomInstructions) { _, _ in
                if !editorFocused {
                    draft = savedInstructions
                    loadedDraft = true
                }
            }
            .onChange(of: draft) { _, _ in
                if saved && hasUnsavedChanges { saved = false }
            }
            .task(id: saved) {
                guard saved else { return }
                do { try await Task.sleep(for: .milliseconds(1500)); saved = false }
                catch { }
            }
            if let legacyPrompt = app.settings.preservedLegacySystemPrompt {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(NSLocalizedString("旧版系统提示词", comment: ""))
                        Text(NSLocalizedString("已保留升级前保存的文本，不会自动生效。可按需复制部分内容到上方自定义提示词。", comment: ""))
                            .foregroundStyle(.secondary)
                    }
                    ScrollView {
                        Text(legacyPrompt)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .accessibilityIdentifier("legacyAgentSystemPromptText")
                    }
                    .frame(minHeight: 44, maxHeight: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .settingsInputChrome(scheme: scheme, focused: false, cornerRadius: 10)
                    HStack(spacing: 12) {
                        Text(NSLocalizedString("修改其他设置不会丢失此文本", comment: ""))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Spacer()
                        SettingsButton(NSLocalizedString("移除旧文本", comment: "")) {
                            app.settings.agentSystemPrompt = nil
                            copiedLegacy = false
                        }
                        SettingsButton(NSLocalizedString("复制旧文本", comment: ""), isComplete: copiedLegacy) {
                            if ClipboardAccess.copyText(legacyPrompt) {
                                copiedLegacy = true
                            }
                        }
                        .accessibilityLabel(copiedLegacy ? NSLocalizedString("已复制", comment: "") : NSLocalizedString("复制旧文本", comment: ""))
                    }
                }
                .task(id: copiedLegacy) {
                    guard copiedLegacy else { return }
                    do { try await Task.sleep(for: .milliseconds(1500)); copiedLegacy = false }
                    catch { }
                }
            }
        }
    }

    private func save() {
        guard hasUnsavedChanges else { return }
        let normalized = normalizedDraft
        app.settings.agentCustomInstructions = normalized.isEmpty ? nil : normalized
        draft = normalized
        saved = true
    }

    private func clear() {
        draft = ""
        loadedDraft = true
        app.settings.agentCustomInstructions = nil
        saved = false
    }
}

// MARK: External MCP

private struct MCPSettings: View {
    @Bindable var app: AppModel
    @State private var instances: [MCPInstance] = []
    @State private var newName = ""
    @State private var issued: (name: String, credential: String)?
    @State private var error: String?

    /// Never exposed externally regardless of instance settings.
    static let exposable: [DataSourceID] = [.calendar, .reminders, .notes, .contacts, .chrome, .shortcuts, .messages]

    var body: some View {
        Section(NSLocalizedString("外部 MCP", comment: "")) {
            LabeledContent(NSLocalizedString("本地连接", comment: ""), value: app.isMCPListening ? NSLocalizedString("监听中", comment: "") : NSLocalizedString("未监听（无已启用实例）", comment: ""))
                .onAppear(perform: reload)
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
        Section(NSLocalizedString("MCP 实例", comment: "")) {
            ForEach($instances) { $inst in
                VStack(alignment: .leading) {
                    HStack {
                        Text(inst.name).textStyle(.button)
                        Spacer()
                        SettingsButton(NSLocalizedString("撤销 MCP 授权", comment: ""), role: .destructive) {
                            try? MCPInstanceStore(app.store).delete(inst.id)
                            reload()
                        }
                    }
                    Toggle(NSLocalizedString("启用", comment: ""), isOn: $inst.enabled).onChange(of: inst.enabled) { save(inst) }
                    Toggle(NSLocalizedString("只读", comment: ""), isOn: $inst.readOnly).onChange(of: inst.readOnly) { save(inst) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), alignment: .leading)],
                              alignment: .leading, spacing: 12) {
                        ForEach(Self.exposable, id: \.self) { s in
                            SettingsCheckbox(title: s.rawValue, isOn: Binding(
                                get: { inst.sources.contains(s) },
                                set: { on in
                                    if on { inst.sources.append(s) } else { inst.sources.removeAll { $0 == s } }
                                    save(inst)
                                }))
                            .fixedSize()
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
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

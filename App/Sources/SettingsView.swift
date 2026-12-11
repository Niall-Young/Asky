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
    @Environment(SettingsSubpageChrome.self) private var chrome: SettingsSubpageChrome?
    var body: some View {
        let page = SettingsPage.resolve(app.settingsTab)
        Group {
            switch page {
            case .data:
                AgentSettingsView(app: app)
            case .search:
                SearchNavigationSettings(app: app)
            case .clipboard:
                ClipboardSettings(app: app)
            case .sources:
                SourceSettings(app: app)
            default:
                SettingsPageScaffold {
                    SettingsPageHeader(title: page.title)
                } content: {
                    switch page {
                    case .model: SettingsForm { ModelSettingsView(app: app) }
                    case .mcp: MCPSettings(app: app)
                    case .windows: WindowManagementSettings(app: app)
                    case .hotkey: HotKeySettings(app: app)
                    case .aliases: AliasSettings(app: app)
                    case .keywords: CommandSettings(app: app)
                    case .terminal: TerminalSettings(app: app)
                    case .general: GeneralSettings(app: app)
                    case .permissions: PermissionSettings(app: app)
                    case .plugins: PluginSettings(app: app)
                    case .about: AboutSettings(app: app)
                    case .author: AuthorSettings()
                    case .data, .search, .clipboard, .sources: EmptyView()
                    }
                }
            }
        }
        .toggleStyle(.settingsSwitch)
        .tint(SettingsPalette.switchTint(scheme))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            if let chrome, chrome.onClose != nil {
                SettingsWindowCloseButton {
                    chrome.closeWindow()
                }
                .padding(.top, 10)
                .padding(.trailing, 12)
            }
        }
        .environment(app.settingsToast)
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
                let target = action.defaultShortcut
                if let conflict = app.preferences.conflictingShortcutTitle(for: action, shortcut: target) {
                    return .rejected(String(format: NSLocalizedString("与「%@」冲突", comment: ""), conflict))
                }
                return app.preferences.setShortcut(action, target)
                    ? .accepted
                    : .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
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
                SettingsButton(NSLocalizedString("恢复默认", comment: "")) {
                    switch reset() {
                    case .accepted:
                        app.settingsToast.showSuccess(NSLocalizedString("已恢复默认", comment: ""))
                    case .rejected(let message):
                        let fallback = NSLocalizedString("组合键已被占用，请换一个", comment: "")
                        app.settingsToast.showError(message.isEmpty ? fallback : message)
                    }
                }
            }
            if !status.isEmpty, status != NSLocalizedString("已注册", comment: "") {
                Text(status).font(.system(size: 14)).foregroundStyle(ThemeColor.kTextSubtlest)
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
        if p.windowManagementEnabled {
            for command in WindowTilingCommandID.allCases {
                if let bound = p.windowHotKey(for: command), bound.code == code && bound.modifiers == modifiers {
                    let name = NSLocalizedString(WindowTilingCatalog.command(command).titleKey, comment: "")
                    return String(format: NSLocalizedString("与「%@」冲突", comment: ""), name)
                }
            }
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
                              placeholder: placeholder,
                              onClear: onClear,
                              onRecordingChange: onRecordingChange,
                              onVisualStateChange: { isRecording, isRejected in
                                  recording = isRecording
                                  rejected = isRejected
                              },
                              apply: apply)
            .frame(width: 172, height: 32)
            .settingsInputChrome(scheme: scheme, focused: recording, error: recording && rejected,
                                 cornerRadius: 10)
    }
}

private struct HotKeyRecorderControl: NSViewRepresentable {
    let label: String
    let allowsPlainKey: Bool
    let allowsDoubleTapModifier: Bool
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
                .font(.system(size: 14, weight: isError ? .medium : .regular))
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
    override var intrinsicContentSize: NSSize { NSSize(width: 172, height: 32) }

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
        // Keep the rejection message visible when releasing keys after a rejected combo;
        // clear it as soon as the user starts pressing a new modifier.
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
        // Plain Delete/Backspace clears an optional shortcut binding while leaving modified Delete (e.g. ⌃⌥ Delete) recordable.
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

        // Parse active modifiers & key from stored label (or live flags while recording)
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

@MainActor
private enum LaunchAtLoginStatusCache {
    static var latest: LaunchAtLoginStatus?
}

private struct GeneralSettings: View {
    @Bindable var app: AppModel
    @State private var loginStatus: LaunchAtLoginStatus = LaunchAtLoginStatusCache.latest ?? .enabled
    @State private var loginRefreshTask: Task<Void, Never>?

    var body: some View {
        SettingsForm {
            Section(NSLocalizedString("启动", comment: "")) {
                Toggle(NSLocalizedString("显示菜单栏图标", comment: ""), isOn: $app.preferences.showMenuBarIcon)
                Toggle(NSLocalizedString("在 Dock 栏显示", comment: ""), isOn: $app.preferences.showDockIcon)
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: Binding(
                        get: { loginStatus == .enabled },
                        set: { on in
                            do { try ToolService.setLaunchAtLogin(on) }
                            catch { app.settingsToast.showError(error.localizedDescription) }
                            loginStatus = ToolService.launchAtLoginStatus
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(NSLocalizedString("登录时启动", comment: ""))
                            if let loginStatusSubtitle {
                                Text(loginStatusSubtitle.text)
                                    .foregroundStyle(loginStatusSubtitle.color)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    if showsLoginItemSettingsButton {
                        SettingsButton(NSLocalizedString("打开登录项设置…", comment: "")) {
                            ToolService.openLoginItemSettings()
                        }
                    }
                }
            }
            Section(NSLocalizedString("外观", comment: "")) {
                LabeledContent(NSLocalizedString("应用主题", comment: "")) {
                    SettingsChoice(selection: $app.preferences.appearance, options: [
                        ("system", NSLocalizedString("跟随系统", comment: "")),
                        ("light", NSLocalizedString("浅色", comment: "")),
                        ("dark", NSLocalizedString("深色", comment: ""))
                    ]).fixedSize()
                }
                LabeledContent(NSLocalizedString("品牌色", comment: "")) {
                    BrandColorPicker(selection: $app.brandColor)
                }
                if SurfaceCompatibility.supportsLiquidGlass {
                    Toggle(NSLocalizedString("液态玻璃", comment: ""), isOn: $app.preferences.liquidGlass)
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
                    VStack(alignment: .leading, spacing: 3) {
                        Text(NSLocalizedString("应用语言", comment: ""))
                        if app.preferences.language != app.launchLanguage {
                            Text(NSLocalizedString("已保存，下次启动生效。", comment: ""))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .onAppear { refreshLoginStatus() }
        .onDisappear { loginRefreshTask?.cancel(); loginRefreshTask = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLoginStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refreshLoginStatus()
        }
    }

    private var loginStatusSubtitle: (text: String, color: ThemeColor)? {
        switch loginStatus {
        case .requiresApproval:
            return (NSLocalizedString("请在系统设置中允许 Asky 登录时启动。", comment: ""), .kTextSubtlest)
        case .notFound, .unknown:
            return (NSLocalizedString("无法确认登录项状态，请在系统设置中检查。", comment: ""), .kWarning)
        case .enabled, .notRegistered:
            return nil
        }
    }

    private var showsLoginItemSettingsButton: Bool {
        loginStatus == .requiresApproval || loginStatus == .notFound || loginStatus == .unknown
    }

    private func refreshLoginStatus() {
        loginRefreshTask?.cancel()
        loginRefreshTask = Task { @MainActor in
            let current = await Task.detached(priority: .userInitiated) {
                ToolService.queryLaunchAtLoginStatus()
            }.value
            guard !Task.isCancelled else { return }
            LaunchAtLoginStatusCache.latest = current
            loginStatus = current
        }
    }
}

private struct LauncherWindowModeSetting: View {
    @Binding var selection: LauncherWindowMode

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            Text(NSLocalizedString("窗口模式", comment: ""))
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
            return SettingsPalette.brandTint(scheme).opacity(contrast == .increased ? 1 : 0.85)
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
                    .font(.system(size: 14, weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? ThemeColor.kText.color(for: scheme) : ThemeColor.kTextSubtle.color(for: scheme))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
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
                    title: NSLocalizedString("包含的文件夹", comment: ""),
                    emptyText: NSLocalizedString("尚未添加搜索目录", comment: ""),
                    systemImage: "folder",
                    items: $app.settings.fileScopes,
                    onBack: { route = nil }
                ) {
                    await ToolService.chooseLauncherSearchFolder()?.path
                }
            case .excludedDirectories:
                SettingsEditableListSubpage(
                    title: NSLocalizedString("排除的目录名", comment: ""),
                    emptyText: NSLocalizedString("暂无排除项", comment: ""),
                    systemImage: nil,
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
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsPage.search.title)
        } content: {
            SettingsForm {
            Section {
                SettingsNavigationRow(
                    NSLocalizedString("包含的文件夹", comment: ""),
                    value: String(format: NSLocalizedString("%d 个文件夹", comment: ""), app.settings.fileScopes.count)
                ) {
                    route = .includedFolders
                }
                SettingsNavigationRow(
                    NSLocalizedString("排除的目录名", comment: ""),
                    value: String(format: NSLocalizedString("%d 项", comment: ""), app.settings.excludedDirectories.count)
                ) {
                    route = .excludedDirectories
                }
            } header: {
                Text(NSLocalizedString("搜索范围", comment: ""))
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
                Toggle(NSLocalizedString("数字千分位分隔", comment: ""), isOn: $app.preferences.useNumberGroupingSeparator)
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
    @FocusState private var focusedCommand: String?

    var body: some View {
        SettingsSubpageContainer(route: $route) {
            rootView
        } detail: { activeRoute in
            switch activeRoute {
            case .excludedApps:
                SettingsEditableListSubpage(
                    title: NSLocalizedString("排除的应用 Bundle ID", comment: ""),
                    emptyText: NSLocalizedString("暂无排除项", comment: ""),
                    systemImage: nil,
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
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsPage.clipboard.title)
        } content: {
            SettingsForm {
            Section(NSLocalizedString("剪贴板", comment: "")) {
                Toggle(NSLocalizedString("记录剪贴板历史", comment: ""), isOn: $app.settings.clipboardEnabled)
                LabeledContent(NSLocalizedString("历史保留时间", comment: "")) {
                    HStack(spacing: 12) {
                        SettingsChoice(selection: $app.settings.clipboardRetention, options: [
                            (ClipboardRetention.eightHours, NSLocalizedString("8 小时", comment: "")),
                            (ClipboardRetention.oneDay, NSLocalizedString("1 天", comment: "")),
                            (ClipboardRetention.threeDays, NSLocalizedString("3 天", comment: "")),
                            (ClipboardRetention.sevenDays, NSLocalizedString("7 天", comment: "")),
                            (ClipboardRetention.thirtyDays, NSLocalizedString("30 天", comment: ""))
                        ]).fixedSize()
                        SettingsButton(NSLocalizedString("清空历史", comment: ""), role: .destructive) {
                            do {
                                let files = try app.clipboardStore.clearAll()
                                ClipboardMonitor.removeFiles(files)
                                app.settingsToast.showSuccess(NSLocalizedString("已清空剪贴板历史", comment: ""))
                            } catch {
                                app.settingsToast.showError(NSLocalizedString("无法清空剪贴板历史", tableName: "Clipboard", comment: ""))
                            }
                        }
                    }
                }
            }

            Section {
                ForEach(AppModel.clipboardSearchCommands, id: \.id) { item in
                    LabeledContent {
                        ClipboardCommandKeywordEditor(app: app, id: item.id, focus: $focusedCommand)
                    } label: {
                        HStack(spacing: 10) {
                            Toggle(NSLocalizedString(item.title, tableName: "Clipboard", comment: ""), isOn: Binding(
                                get: { app.isClipboardCommandEnabled(item.id) },
                                set: { enabled in
                                    if enabled { app.preferences.disabledClipboardCommands.remove(item.id) }
                                    else { app.preferences.disabledClipboardCommands.insert(item.id) }
                                }
                            ))
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                            .accessibilityIdentifier("clipboard-command-enabled-" + item.id)
                            LauncherFunctionIcon(kind: .clipboardCommand(item.id))
                                .accessibilityHidden(true)
                            Text(NSLocalizedString(item.title, tableName: "Clipboard", comment: ""))
                        }
                    }
                }
            } header: {
                Text(NSLocalizedString("搜索指令", comment: ""))
            }

            Section {
                SettingsNavigationRow(
                    NSLocalizedString("排除的应用 Bundle ID", comment: ""),
                    value: String(format: NSLocalizedString("%d 项", comment: ""), app.settings.clipboardExcludedApps.count)
                ) {
                    route = .excludedApps
                }
            } header: {
                Text(NSLocalizedString("隐私保护", comment: ""))
            }
            }
        }
    }
}

private struct ClipboardCommandKeywordEditor: View {
    @Bindable var app: AppModel
    let id: String
    @State private var draft = ""
    @State private var error: String?
    @Environment(\.colorScheme) private var scheme
    var focus: FocusState<String?>.Binding
    private var focused: Bool { focus.wrappedValue == id }

    private var defaultValue: String {
        AppModel.clipboardSearchCommands.first { $0.id == id }?.defaultKeyword ?? id
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                TextField(NSLocalizedString("触发指令", comment: ""), text: $draft)
                    .labelsHidden()
                    .accessibilityLabel(NSLocalizedString("触发指令", comment: ""))
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, design: .monospaced))
                    .focused(focus, equals: id)
                    .settingsInputSurface(scheme: scheme, focused: focused)
                    .frame(width: 90)
                    .accessibilityIdentifier("clipboard-command-keyword-" + id)
                    .onSubmit(save)
                SettingsButton(NSLocalizedString("恢复默认", comment: "")) { reset() }
            }
            if let error { Text(error).font(.system(size: 14)).foregroundStyle(ThemeColor.kTextNegative) }
        }
        .onAppear { draft = app.clipboardCommandKeyword(id) }
        .onChange(of: focused) { _, isFocused in if !isFocused { save() } }
        .onChange(of: draft) { _, _ in error = nil }
    }

    private func save() {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let problem = app.clipboardCommandKeywordProblem(value, id: id) { error = problem; return }
        if value == defaultValue { app.preferences.clipboardCommandKeywords.removeValue(forKey: id) }
        else { app.preferences.clipboardCommandKeywords[id] = value }
        draft = value
        error = nil
    }

    private func reset() {
        if let problem = app.clipboardCommandKeywordProblem(defaultValue, id: id) {
            error = problem
            return
        }
        let changed = app.preferences.clipboardCommandKeywords[id] != nil || draft != defaultValue
        app.preferences.clipboardCommandKeywords.removeValue(forKey: id)
        draft = defaultValue
        error = nil
        if changed {
            app.settingsToast.showSuccess(NSLocalizedString("已恢复默认", comment: ""))
        }
    }
}

// MARK: Sources

private enum SourceSettingsRoute: Equatable {
    case notesFolders
}

private struct SourceSettings: View {
    @Bindable var app: AppModel
    @State private var route: SourceSettingsRoute?
    @State private var availableFolders: [NotesFolder] = []
    @State private var loadingFolders = false
    @State private var foldersLoaded = false
    @State private var folderError: String?

    private var isNotesConnected: Bool {
        foldersLoaded || !app.settings.notesFolders.isEmpty
    }

    private var displayedFolders: [NotesFolder] {
        availableFolders + app.settings.notesFolders.filter { !availableFolders.contains($0) }
    }

    private func connectNotes(enableSource: Bool = true, userInitiated: Bool = false) async {
        guard !loadingFolders else { return }
        let wasConnected = isNotesConnected
        loadingFolders = true
        folderError = nil
        defer { loadingFolders = false }
        if enableSource {
            app.settings.enabledSources.insert(.notes)
        }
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
            if userInitiated {
                app.settingsToast.showSuccess(NSLocalizedString(wasConnected ? "已刷新" : "已连接", comment: ""))
            }
        } catch {
            folderError = NSLocalizedString("无法读取备忘录文件夹，请重试", comment: "")
        }
    }

    static let labels: [(DataSourceID, String)] = [
        (.calendar, NSLocalizedString("日历", comment: "")), (.reminders, NSLocalizedString("提醒事项", comment: "")), (.notes, NSLocalizedString("备忘录", comment: "")), (.contacts, NSLocalizedString("通讯录", comment: "")), (.chrome, NSLocalizedString("Chrome 标签与书签", comment: "")),
        (.shortcuts, NSLocalizedString("快捷指令", comment: "")), (.messages, NSLocalizedString("信息（查询与草稿交接）", comment: "")), (.memory, NSLocalizedString("个人记忆", comment: "")), (.maps, NSLocalizedString("路线时间（MapKit）", comment: "")),
    ]

    private var notesFoldersSummary: String {
        if app.settings.notesFolders.isEmpty {
            return NSLocalizedString("未选文件夹", comment: "")
        }
        return String(format: NSLocalizedString("已选 %d 个文件夹", comment: ""), app.settings.notesFolders.count)
    }

    var body: some View {
        SettingsSubpageContainer(route: $route) {
            rootView
        } detail: { activeRoute in
            switch activeRoute {
            case .notesFolders:
                notesFoldersSubpage
            }
        }
        .onChange(of: app.settingsTab) { _, _ in route = nil }
    }

    private var rootView: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsPage.sources.title)
        } content: {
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
            }
            Section(NSLocalizedString("联网搜索", comment: "")) {
                Toggle(NSLocalizedString("允许 AI 搜索公开网页", comment: ""), isOn: Binding(
                    get: { app.settings.webSearchEnabled != false },
                    set: { app.settings.webSearchEnabled = $0 }))
            }
            Section(NSLocalizedString("备忘录", comment: "")) {
                SettingsNavigationRow(
                    NSLocalizedString("授权的备忘录文件夹", comment: ""),
                    value: notesFoldersSummary
                ) {
                    route = .notesFolders
                }
            }
            Section(NSLocalizedString("情境提醒", comment: "")) {
                Toggle(NSLocalizedString("主动提醒", comment: ""), isOn: $app.settings.proactiveReminders)
                Toggle(NSLocalizedString("后台 AI 判断", comment: ""), isOn: $app.settings.backgroundAI)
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
    }

    private var notesFoldersSubpage: some View {
        SettingsPageScaffold {
            SettingsSubpageHeader(
                title: NSLocalizedString("授权的备忘录文件夹", comment: ""),
                onBack: { route = nil }
            )
        } content: {
            SettingsForm {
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
                                            Text(NSLocalizedString("未找到，请取消选择或刷新", comment: "")).foregroundStyle(ThemeColor.kTextSubtlest)
                                        }
                                    }
                                    if !account.isEmpty {
                                        Text(account).font(.system(size: 14)).foregroundStyle(ThemeColor.kTextSubtlest)
                                    }
                                }
                            }
                            .toggleStyle(.settingsSwitch)
                            .controlSize(.small)
                        }
                    }
                    if let folderError {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(folderError).foregroundStyle(ThemeColor.kTextNegative)
                            SettingsButton(NSLocalizedString("打开自动化权限设置…", comment: "")) {
                                do { try SystemPermissions.openSettings(.automation) }
                                catch { app.settingsToast.showError(error.localizedDescription) }
                            }
                        }
                    }
                } header: {
                    SettingsListHeader(title: NSLocalizedString("授权的备忘录文件夹", comment: "")) {
                        if loadingFolders { ProgressView().controlSize(.small) }
                        SettingsButton(NSLocalizedString(isNotesConnected ? "刷新" : "连接", comment: ""),
                                       systemImage: isNotesConnected ? "arrow.clockwise" : "link") {
                            Task { await connectNotes(userInitiated: true) }
                        }
                        .accessibilityLabel(NSLocalizedString(isNotesConnected ? "刷新文件夹" : "连接备忘录", comment: ""))
                        .disabled(loadingFolders)
                    }
                }
            }
        }
        .task {
            if !foldersLoaded && !app.settings.notesFolders.isEmpty && app.settings.enabledSources.contains(.notes) {
                await connectNotes(enableSource: false)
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

private struct ModelProfileEditorTarget: Identifiable {
    let id = UUID()
    let profileID: String?
}

private struct ModelSettingsView: View {
    let app: AppModel
    @State private var editor: ModelProfileEditorTarget?
    @State private var pendingDelete: ModelProfile?
    @State private var checkingActive = false
    @State private var checkedActive = false
    @State private var activeCheckFailed = false

    private var catalog: ModelProfileCatalog {
        app.modelProfileCatalog
    }

    var body: some View {
        Section(NSLocalizedString("已配置模型", comment: "")) {
            if catalog.profiles.isEmpty {
                Text(NSLocalizedString("尚未配置模型", comment: ""))
                    .foregroundStyle(ThemeColor.kTextSubtle)
            } else {
                ForEach(catalog.profiles) { profile in
                    ModelProfileRow(
                        profile: profile,
                        isSelected: profile.id == catalog.activeID,
                        onSelect: { Task { await selectProfile(profile) } },
                        onEdit: {
                            editor = ModelProfileEditorTarget(profileID: profile.id)
                        },
                        onDelete: {
                            pendingDelete = profile
                        }
                    )
                }
            }
            HStack(spacing: 12) {
                Spacer(minLength: 12)
                SettingsButton(NSLocalizedString("添加模型", comment: ""), systemImage: "plus") {
                    editor = ModelProfileEditorTarget(profileID: nil)
                }
            }
            // Lifecycle and overlays live on a single row so multi-section layout never duplicates them.
            .task(id: checkedActive) {
                guard checkedActive else { return }
                do { try await Task.sleep(for: .milliseconds(1500)); checkedActive = false }
                catch { }
            }
            .onChange(of: catalog.activeID) { _, _ in
                activeCheckFailed = false
                checkedActive = false
            }
            .settingsDialog(isPresented: editor != nil) {
                if let target = editor {
                    ModelProfileEditorDialog(
                        app: app,
                        initialProfileID: target.profileID,
                        onSaved: { saved in
                            editor = nil
                            app.settingsToast.showSuccess(NSLocalizedString("已保存", comment: ""))
                            Task { await probeCapabilities(for: saved) }
                        },
                        close: { editor = nil }
                    )
                    .id(target.id)
                }
            }
            .appDialog(
                NSLocalizedString("删除此模型配置？", comment: ""),
                isPresented: Binding(
                    get: { pendingDelete != nil },
                    set: { if !$0 { pendingDelete = nil } }
                ),
                message: pendingDelete.map {
                    String(
                        format: NSLocalizedString("将移除「%@」（%@）及其保存在钥匙串中的 API Key", comment: ""),
                        $0.configuration.modelName,
                        $0.providerDisplayName
                    )
                } ?? "",
                buttons: [
                    NSLocalizedString("删除", comment: ""),
                    NSLocalizedString("取消", comment: ""),
                ],
                destructive: true
            ) { response in
                let target = pendingDelete
                pendingDelete = nil
                if response == 0, let target {
                    Task { await deleteProfile(target) }
                }
            }
        }

        if let active = catalog.activeProfile {
            let capabilities = active.configuration.capabilities
            Section(NSLocalizedString("模型能力", comment: "")) {
                LabeledContent(NSLocalizedString("文本", comment: ""), value: modelCapabilityLabel(capabilities.text, checkFailed: activeCheckFailed))
                LabeledContent(NSLocalizedString("工具调用", comment: ""), value: modelCapabilityLabel(capabilities.tools, checkFailed: activeCheckFailed))
                LabeledContent(NSLocalizedString("图像输入", comment: ""), value: modelCapabilityLabel(capabilities.image, checkFailed: activeCheckFailed))
                HStack {
                    Text(active.configuration.modelName)
                        .font(.system(size: 14))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .lineLimit(1)
                    Spacer()
                    SettingsButton(
                        NSLocalizedString("重新检查", comment: ""),
                        isLoading: checkingActive,
                        isComplete: checkedActive,
                        loadingTitle: NSLocalizedString("检查中…", comment: "")
                    ) {
                        Task { await recheckActive(active, announceSuccess: true) }
                    }
                    .disabled(checkingActive || checkedActive)
                    .accessibilityLabel(checkedActive ? NSLocalizedString("检查完成", comment: "") : NSLocalizedString("重新检查", comment: ""))
                }
            }
        }
    }

    private func selectProfile(_ profile: ModelProfile) async {
        guard catalog.activeID != profile.id else { return }
        if let agent = app.agent, await agent.state == .busy {
            app.settingsToast.showError(NSLocalizedString("请等待当前 AI 任务结束后切换模型", comment: ""))
            return
        }
        app.selectModelProfile(id: profile.id)
        await app.agent?.shutdown()
    }

    private func deleteProfile(_ profile: ModelProfile) async {
        if catalog.activeID == profile.id, let agent = app.agent, await agent.state == .busy {
            app.settingsToast.showError(NSLocalizedString("请等待当前 AI 任务结束后删除当前模型", comment: ""))
            return
        }
        let result = app.deleteModelProfile(id: profile.id)
        if let ref = result.removedCredentialRef {
            await app.credentialSession.forget(account: ref)
        }
        if result.wasActive {
            await app.agent?.shutdown()
        }
        app.settingsToast.showSuccess(NSLocalizedString("已删除", comment: ""))
    }

    private func probeCapabilities(for profile: ModelProfile) async {
        let isActive = app.modelProfileCatalog.activeID == profile.id
        if isActive {
            await recheckActive(profile, announceSuccess: false)
            return
        }
        do {
            guard let key = try await app.readModelCredential(account: profile.configuration.credentialRef) else { return }
            let report = await ModelCapabilityCheck.run(
                baseURL: profile.configuration.baseURL,
                model: profile.configuration.modelName,
                apiKey: key
            )
            guard var current = app.modelProfileCatalog.profiles.first(where: { $0.id == profile.id }) else { return }
            current.configuration.capabilities = report.capabilities
            app.upsertModelProfile(current, activateIfNone: false)
        } catch { }
    }

    private func recheckActive(_ profile: ModelProfile, announceSuccess: Bool) async {
        checkingActive = true
        defer { checkingActive = false }
        do {
            guard let key = try await app.readModelCredential(account: profile.configuration.credentialRef) else {
                app.settingsToast.showError(NSLocalizedString("请先保存 API Key", comment: ""))
                return
            }
            let report = await ModelCapabilityCheck.run(
                baseURL: profile.configuration.baseURL,
                model: profile.configuration.modelName,
                apiKey: key
            )
            guard var updated = app.modelProfileCatalog.profiles.first(where: { $0.id == profile.id }) else { return }
            updated.configuration.capabilities = report.capabilities
            app.upsertModelProfile(updated, activateIfNone: false)
            if app.modelProfileCatalog.activeID == profile.id {
                activeCheckFailed = !report.failures.isEmpty
                checkedActive = true
                if report.failures.isEmpty {
                    if announceSuccess {
                        app.settingsToast.showSuccess(NSLocalizedString("检查完成", comment: ""))
                    }
                } else {
                    app.settingsToast.showError(Self.summarizeCapabilityFailures(report.failures))
                }
            }
        } catch {
            if app.modelProfileCatalog.activeID == profile.id {
                app.settingsToast.showError(error.localizedDescription)
            }
        }
    }

    private static func summarizeCapabilityFailures(_ failures: [String]) -> String {
        // When every capability probe fails with the same transport/auth error, show it once instead of tripling it.
        let stripped = failures.map { failure -> String in
            guard let range = failure.range(of: "：") else { return failure }
            return String(failure[range.upperBound...])
        }
        if let first = stripped.first, stripped.count > 1, stripped.allSatisfy({ $0 == first }) {
            return first
        }
        return failures.joined(separator: "\n")
    }
}

private struct ModelProfileRow: View {
    let profile: ModelProfile
    let isSelected: Bool
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var rowHovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    radioIndicator
                    VStack(alignment: .leading, spacing: 3) {
                        Text(profile.configuration.modelName)
                            .font(.system(size: 14, weight: isSelected ? .medium : .regular))
                            .foregroundStyle(ThemeColor.kText)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(profile.providerDisplayName)
                                .font(.system(size: 12.5))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .lineLimit(1)
                            Text("·")
                                .font(.system(size: 12.5))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                            Text(profile.configuration.baseURL.absoluteString)
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 12)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)
            .onHover { rowHovered = $0 }
            .accessibilityLabel("\(profile.configuration.modelName), \(profile.providerDisplayName)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            HStack(spacing: 4) {
                SettingsIconButton(systemImage: "pencil", action: onEdit)
                    .help(NSLocalizedString("编辑", comment: ""))
                    .accessibilityLabel(NSLocalizedString("编辑", comment: ""))
                SettingsIconButton(systemImage: "trash", action: onDelete)
                    .help(NSLocalizedString("删除", comment: ""))
                    .accessibilityLabel(NSLocalizedString("删除", comment: ""))
                    .accessibilityIdentifier("model-profile-delete-\(profile.id)")
            }
        }
    }

    private var radioIndicator: some View {
        ZStack {
            if isSelected {
                Circle()
                    .fill(SettingsPalette.brandTint(scheme))
                    .frame(width: 18, height: 18)
                Circle()
                    .fill(SettingsPalette.brandForeground(scheme))
                    .frame(width: 7, height: 7)
            } else {
                Circle()
                    .strokeBorder(
                        rowHovered ? ThemeColor.kTextSubtle.color(for: scheme) : ThemeColor.kBorder.color(for: scheme),
                        lineWidth: 1.5
                    )
                    .frame(width: 18, height: 18)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct ModelProfileEditorDialog: View {
    let app: AppModel
    let initialProfileID: String?
    let onSaved: (ModelProfile) -> Void
    let close: () -> Void

    @State private var draft = ModelConfigurationDraft(provider: "custom", baseURL: nil, model: nil)
    @State private var key = ""
    @State private var message: String?
    @State private var saving = false
    @State private var loaded = false
    @Environment(\.colorScheme) private var scheme

    private var savedProfile: ModelProfile? {
        guard let initialProfileID else { return nil }
        return app.modelProfileCatalog.profiles.first { $0.id == initialProfileID }
    }

    private var isNew: Bool { savedProfile == nil }

    var body: some View {
        SettingsDialogScaffold(
            title: NSLocalizedString(isNew ? "添加模型" : "编辑模型", comment: ""),
            width: 520,
            primaryTitle: NSLocalizedString(saving ? "保存中…" : "保存", comment: ""),
            primaryDisabled: saving,
            primaryAction: { Task { await save() } },
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: { if !saving { close() } }
        ) {
            VStack(alignment: .leading, spacing: 8) {
                VStack(spacing: 0) {
                    cardRow {
                        LabeledContent(NSLocalizedString("供应商", comment: "")) {
                            SettingsChoice(selection: Binding(get: { draft.provider }, set: { value in
                                draft.select(value)
                                key = ""
                                message = nil
                            }), options: ModelProviderPreset.all.map { ($0.id, NSLocalizedString($0.name, comment: "")) } + [
                                ("custom", NSLocalizedString("完全自定义", comment: ""))
                            ])
                        }
                    }
                    cardSeparator
                    if let preset = ModelProviderPreset.find(draft.provider) {
                        cardRow {
                            LabeledContent(NSLocalizedString("模型", comment: "")) {
                                SettingsChoice(selection: $draft.model, options: preset.models.map { ($0, $0) })
                            }
                        }
                        cardSeparator
                        cardRow {
                            LabeledContent(NSLocalizedString("API 地址", comment: "")) {
                                Text(preset.baseURL)
                                    .font(.system(size: 14, design: .monospaced))
                                    .foregroundStyle(ThemeColor.kTextSubtle)
                                    .textSelection(.enabled)
                            }
                        }
                    } else {
                        cardRow {
                            SettingsTextField(NSLocalizedString("API 地址", comment: ""), text: $draft.baseURL, prompt: Text("https://api.example.com/v1"))
                        }
                        cardSeparator
                        cardRow {
                            SettingsTextField(NSLocalizedString("模型名", comment: ""), text: $draft.model)
                        }
                    }
                    if let resolvedEffort = effectiveReasoningEffort {
                        cardSeparator
                        cardRow {
                            LabeledContent(NSLocalizedString("思考强度", comment: "")) {
                                SettingsChoice(
                                    selection: Binding(
                                        get: { resolvedEffort },
                                        set: { draft.reasoningEffortRaw = $0.rawValue }
                                    ),
                                    options: reasoningControl.supportedEfforts.map { ($0, $0.localizedTitle) }
                                )
                            }
                        }
                    }
                    cardSeparator
                    cardRow {
                        SettingsSecureField(
                            NSLocalizedString("API Key", comment: ""),
                            text: $key,
                            prompt: Text(NSLocalizedString(canReuseKey ? "已保存，留空不变" : "输入 API Key", comment: ""))
                        )
                    }
                }
                .settingsCardSurface(cornerRadius: 12, style: .continuous)
                .disabled(saving)

                if let message {
                    Text(message)
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeColor.kTextNegative)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .labeledContentStyle(SettingsLabelStyle())
        .onAppear {
            guard !loaded else { return }
            loaded = true
            loadDraftFromSavedProfile()
        }
    }

    private var cardSeparator: some View {
        Rectangle().fill(SettingsPalette.separator(scheme)).frame(height: 1).padding(.horizontal, 16)
    }

    private func cardRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
    }

    private var reasoningControl: ModelHTTPConnection.ReasoningControl {
        ModelHTTPConnection.reasoningControl(baseURL: draft.baseURL, model: draft.model)
    }

    private var effectiveReasoningEffort: ReasoningEffort? {
        reasoningControl.resolvedEffort(draft.reasoningEffortRaw.flatMap(ReasoningEffort.init(rawValue:)))
    }

    private func loadDraftFromSavedProfile() {
        if let saved = savedProfile {
            draft = ModelConfigurationDraft(
                provider: saved.provider,
                baseURL: saved.configuration.baseURL.absoluteString,
                model: saved.configuration.modelName,
                reasoningEffortRaw: saved.configuration.reasoningEffort?.rawValue
            )
        } else {
            draft = ModelConfigurationDraft(provider: "custom", baseURL: nil, model: nil)
        }
    }

    private var canReuseKey: Bool {
        guard let saved = savedProfile else { return false }
        return draft.canReuseCredential(savedBaseURL: saved.configuration.baseURL.absoluteString)
            && app.keychain.contains(account: saved.configuration.credentialRef)
    }

    private func save() async {
        message = nil
        key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        saving = true
        defer { saving = false }
        guard let url = URL(string: draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host)),
              !draft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message = NSLocalizedString("请填写有效的 https 地址与模型名。", comment: "")
            return
        }
        do {
            let targetID = savedProfile?.id ?? UUID().uuidString
            let willAffectActive = app.modelProfileCatalog.activeID == targetID || app.modelProfileCatalog.activeID == nil
            if willAffectActive, let agent = app.agent, await agent.state == .busy {
                message = NSLocalizedString("请等待当前 AI 任务结束后保存模型设置。", comment: "")
                return
            }
            let account = savedProfile?.configuration.credentialRef ?? ModelSettings.keyAccount(forProfileID: targetID)
            guard !key.isEmpty || canReuseKey else {
                message = NSLocalizedString("请填写此服务商的 API Key；切换 API 地址后不能沿用原来的 Key。", comment: "")
                return
            }
            if !key.isEmpty {
                try app.keychain.set(key, account: account)
                await app.credentialSession.remember(key, account: account)
            }
            let profile = ModelProfile(
                id: targetID,
                provider: draft.provider,
                configuration: ModelConfiguration(
                    baseURL: url,
                    modelName: draft.model.trimmingCharacters(in: .whitespacesAndNewlines),
                    credentialRef: account,
                    capabilities: savedProfile?.configuration.capabilities ?? .init(),
                    reasoningEffort: effectiveReasoningEffort
                )
            )
            app.upsertModelProfile(profile, activateIfNone: true)
            if app.modelProfileCatalog.activeID == targetID {
                await app.agent?.shutdown()
            }
            onSaved(profile)
        } catch {
            message = String(format: NSLocalizedString("钥匙串写入失败：%@", comment: ""), String(describing: error))
        }
    }
}

private func modelCapabilityLabel(_ value: CapabilityStatus, checkFailed: Bool) -> String {
    switch value {
    case .available: NSLocalizedString("可用", comment: "")
    case .unavailable: NSLocalizedString("不可用", comment: "")
    case .unknown: checkFailed ? NSLocalizedString("检查失败", comment: "") : NSLocalizedString("未检查", comment: "")
    }
}

// MARK: External MCP

private struct MCPSettings: View {
    @Bindable var app: AppModel
    @State private var instances: [MCPInstance] = []
    @State private var newName = ""
    @State private var issued: (name: String, credential: String)?

    /// Never exposed externally regardless of instance settings.
    static let exposable: [DataSourceID] = [.calendar, .reminders, .notes, .contacts, .chrome, .shortcuts, .messages]

    var body: some View {
        SettingsForm {
            Section(NSLocalizedString("外部 MCP", comment: "")) {
                LabeledContent(NSLocalizedString("本地连接", comment: ""), value: app.isMCPListening ? NSLocalizedString("监听中", comment: "") : NSLocalizedString("未监听", comment: ""))
                    .onAppear(perform: reload)
                if let e = app.mcpServerError { Text(e).foregroundStyle(ThemeColor.kTextNegative) }
            }
            if let issued {
                Section(String(format: NSLocalizedString("新实例“%@”的配置（凭据只显示这一次）", comment: ""), issued.name)) {
                    Text(Self.configSnippet(credential: issued.credential))
                        .font(.system(size: 14, design: .monospaced)).textSelection(.enabled)
                    HStack(spacing: 12) {
                        SettingsButton(NSLocalizedString("复制配置", comment: "")) {
                            ClipboardAccess.copyConcealed(Self.configSnippet(credential: issued.credential))
                            app.settingsToast.showSuccess(NSLocalizedString("已复制", comment: ""))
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
                                do {
                                    try MCPInstanceStore(app.store).delete(inst.id)
                                    reload()
                                    app.settingsToast.showSuccess(NSLocalizedString("已撤销 MCP 授权", comment: ""))
                                } catch {
                                    app.settingsToast.showError(error.localizedDescription)
                                }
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
                    SettingsTextField(NSLocalizedString("实例名称", comment: ""), text: $newName,
                                      prompt: Text(String(format: NSLocalizedString("留空则命名为“%@”", comment: ""), NSLocalizedString("MCP 客户端", comment: ""))))
                    SettingsButton(NSLocalizedString("创建", comment: "")) {
                        do {
                            let (inst, cred) = try app.gateway.register(name: newName.isEmpty ? NSLocalizedString("MCP 客户端", comment: "") : newName)
                            issued = (inst.name, cred)
                            newName = ""
                            reload()
                            app.settingsToast.showSuccess(NSLocalizedString("已创建 MCP 实例", comment: ""))
                        } catch {
                            app.settingsToast.showError(error.localizedDescription)
                        }
                    }
                }
            }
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

import AppKit
import Carbon.HIToolbox
import SwiftUI
import ToolService

/// Stored by stable action ID; missing IDs retain their defaults on older installations.
enum LocalShortcutAction: String, CaseIterable, Identifiable {
    case windowPreviousDisplay, windowNextDisplay, reveal, copyPath, copyFile, copyName, fileInfo, execute, askAI, launcherPreview, launcherMore, launcherUp, launcherDown, enterFolder, back, launcherEscape, settings, paste, clipboardCopy, clipboardPasteKeepingOpen, delete, clipboardPreview, clipboardMore, clipboardUp, clipboardDown, clipboardEscape, send, newline, closeChat, agentEscape
    case increaseReasoningEffort, decreaseReasoningEffort
    case quickInsert, quickCopy, quickRetry, quickCompare, quickEscape
    case previewSource, previewCopy, previewSave, previewOpen, previewExpand, previewMore
    case previewZoomIn, previewZoomOut, previewZoomReset
    case copyCommandLink, typeFilter
    static let previewActions: [Self] = [
        .previewExpand, .previewMore, .previewSave, .previewOpen, .previewCopy, .previewSource,
        .previewZoomIn, .previewZoomOut, .previewZoomReset
    ]
    var id: String { rawValue }
    var isConfigurable: Bool {
        switch self {
        case .execute, .launcherUp, .launcherDown, .enterFolder, .back, .launcherEscape,
             .paste, .clipboardUp, .clipboardDown, .clipboardEscape,
             .send, .newline, .agentEscape, .quickEscape: false
        default: true
        }
    }
    var title: String {
        switch self {
        case .windowPreviousDisplay: "切换到上一块屏幕"
        case .windowNextDisplay: "切换到下一块屏幕"
        case .reveal: "在访达中显示"
        case .copyPath: "复制文件路径"
        case .copyFile: "复制文件"
        case .copyName: "复制文件名"
        case .copyCommandLink: "复制深层链接"
        case .typeFilter: "筛选类型"
        case .fileInfo: "展示文件信息"
        case .launcherPreview, .clipboardPreview: "快速预览"
        case .execute: "执行选中结果"
        case .askAI: "询问 AI"
        case .launcherMore: "更多"
        case .launcherUp: "选择上一项"
        case .launcherDown: "选择下一项"
        case .enterFolder: "进入选中文件夹"
        case .back: "返回上级或退出导航"
        case .launcherEscape: "关闭菜单、退出导航或隐藏窗口"
        case .settings: "打开设置"
        case .paste: "粘贴到光标位置"
        case .clipboardCopy: "复制到剪贴板"
        case .clipboardPasteKeepingOpen: "粘贴并保持窗口开启"
        case .delete: "删除记录"
        case .clipboardMore: "更多（列表布局）"
        case .clipboardUp: "选择上一项"
        case .clipboardDown: "选择下一项"
        case .clipboardEscape: "关闭菜单或剪贴板"
        case .send: "发送消息"
        case .newline: "输入换行"
        case .increaseReasoningEffort: "提升思考强度"
        case .decreaseReasoningEffort: "降低思考强度"
        case .closeChat: "关闭对话窗口"
        case .agentEscape: "关闭对话窗口"
        case .quickInsert: L10n.text("置入", table: .quickActions)
        case .quickCopy: "复制"
        case .quickRetry: "重试"
        case .quickCompare: L10n.text("对比改动", table: .quickActions)
        case .quickEscape: "关闭"
        case .previewSource: "切换源码视图"
        case .previewCopy: "复制内容"
        case .previewSave: "另存为"
        case .previewOpen: "用默认应用打开"
        case .previewExpand: L10n.text("全屏", table: .windowManagement)
        case .previewMore: "更多"
        case .previewZoomIn: "放大"
        case .previewZoomOut: "缩小"
        case .previewZoomReset: "重置缩放"
        }
    }
    var scope: String {
        switch self {
        case .windowPreviousDisplay, .windowNextDisplay: "launcher"
        case .reveal, .typeFilter: "launcher"
        case .copyPath: "launcher"
        case .copyFile: "launcher"
        case .copyName: "launcher"
        case .copyCommandLink: "launcher"
        case .fileInfo: "launcher"
        case .launcherPreview: "launcher"
        case .execute: "launcher"
        case .askAI: "launcher"
        case .launcherMore: "launcher"
        case .launcherUp: "launcher"
        case .launcherDown: "launcher"
        case .enterFolder: "launcher"
        case .back: "launcher"
        case .launcherEscape: "launcher"
        case .settings: "all"
        case .paste: "clipboard"
        case .clipboardCopy: "clipboard"
        case .clipboardPasteKeepingOpen: "clipboard"
        case .delete: "clipboard"
        case .clipboardPreview: "clipboard"
        case .clipboardMore: "clipboard"
        case .clipboardUp: "clipboard"
        case .clipboardDown: "clipboard"
        case .clipboardEscape: "clipboard"
        case .send: "agent"
        case .newline: "agent"
        case .increaseReasoningEffort, .decreaseReasoningEffort: "agent"
        case .closeChat: "agent"
        case .agentEscape: "agent"
        case .quickInsert, .quickCopy, .quickRetry, .quickCompare, .quickEscape: "quickActions"
        case .previewSource, .previewCopy, .previewSave, .previewOpen, .previewExpand, .previewMore,
             .previewZoomIn, .previewZoomOut, .previewZoomReset: "preview"
        }
    }
    var defaultShortcut: LauncherActionShortcut {
        switch self {
        case .windowPreviousDisplay: .init(code: 123, modifiers: 512, label: "⇧ ←")
        case .windowNextDisplay: .init(code: 124, modifiers: 512, label: "⇧ →")
        case .typeFilter: .init(code: 35, modifiers: 256, label: "⌘ P")
        case .reveal: .revealInFinder
        case .copyPath: .init(code: 8, modifiers: 2304, label: "⌥⌘ C")
        case .copyFile, .quickCopy: .init(code: 8, modifiers: 256, label: "⌘ C")
        case .copyName: .init(code: 47, modifiers: 768, label: "⌘⇧ .")
        case .copyCommandLink: .init(code: 8, modifiers: 768, label: "⇧⌘ C")
        case .fileInfo: .init(code: 34, modifiers: 256, label: "⌘ I")
        case .launcherPreview, .clipboardPreview: .init(code: 16, modifiers: 256, label: "⌘ Y")
        case .execute, .quickInsert: .init(code: 36, modifiers: 0, label: "↵")
        case .askAI: .init(code: 36, modifiers: 768, label: "⇧⌘ ↵")
        case .launcherMore, .previewMore: .init(code: 40, modifiers: 256, label: "⌘ K")
        case .launcherUp: .init(code: 126, modifiers: 0, label: "↑")
        case .launcherDown: .init(code: 125, modifiers: 0, label: "↓")
        case .enterFolder: .init(code: 48, modifiers: 0, label: "Tab")
        case .back: .init(code: 51, modifiers: 0, label: "⌫")
        case .launcherEscape: .init(code: 53, modifiers: 0, label: "Esc")
        case .settings: .init(code: 43, modifiers: 256, label: "⌘ ,")
        case .paste: .init(code: 36, modifiers: 0, label: "↵")
        case .clipboardCopy: .init(code: 36, modifiers: 256, label: "⌘ ↵")
        case .clipboardPasteKeepingOpen: .init(code: 36, modifiers: 2048, label: "⌥ ↵")
        case .delete: .init(code: 51, modifiers: 256, label: "⌘ ⌫")
        case .clipboardMore: .init(code: 40, modifiers: 256, label: "⌘ K")
        case .clipboardUp: .init(code: 126, modifiers: 0, label: "↑")
        case .clipboardDown: .init(code: 125, modifiers: 0, label: "↓")
        case .clipboardEscape: .init(code: 53, modifiers: 0, label: "Esc")
        case .send: .init(code: 36, modifiers: 0, label: "↵")
        case .newline: .init(code: 36, modifiers: 512, label: "⇧ ↵")
        case .increaseReasoningEffort: .init(code: 126, modifiers: UInt32(controlKey | shiftKey), label: "⌃⇧ ↑")
        case .decreaseReasoningEffort: .init(code: 125, modifiers: UInt32(controlKey | shiftKey), label: "⌃⇧ ↓")
        case .closeChat: .init(code: 13, modifiers: 256, label: "⌘ W")
        case .quickRetry: .init(code: 15, modifiers: 256, label: "⌘ R")
        case .quickCompare: .init(code: 2, modifiers: 256, label: "⌘ D")
        case .previewSource: .init(code: 32, modifiers: 2304, label: "⌥⌘ U")
        case .previewCopy: .init(code: 8, modifiers: 768, label: "⇧⌘ C")
        case .previewSave: .init(code: 1, modifiers: 256, label: "⌘ S")
        case .previewOpen: .init(code: 31, modifiers: 256, label: "⌘ O")
        case .previewZoomIn: .init(code: 24, modifiers: 256, label: "⌘ +")
        case .previewZoomOut: .init(code: 27, modifiers: 256, label: "⌘ -")
        case .previewZoomReset: .init(code: 29, modifiers: 256, label: "⌘ 0")
        case .previewExpand: .init(code: 3, modifiers: 4352, label: "⌃⌘ F")
        case .agentEscape, .quickEscape: .init(code: 53, modifiers: 0, label: "Esc")
        }
    }
    // Preview accepts the shifted key only while this zoom action uses its default binding.
    func shiftedZoomShortcut(for binding: LauncherActionShortcut) -> LauncherActionShortcut? {
        guard self == .previewZoomIn || self == .previewZoomOut || self == .previewZoomReset,
              binding.hasSameKeys(as: defaultShortcut) else { return nil }
        return .init(code: binding.code, modifiers: binding.modifiers | UInt32(shiftKey), label: "⇧" + binding.label)
    }

    var scopes: Set<String> {
        switch self {
        case .reveal, .typeFilter: ["launcher", "clipboard"]
        default: [scope]
        }
    }
    func overlaps(_ other: Self) -> Bool {
        // The shortcut that opened a quick preview remains active to dismiss it.
        if scope == "preview" && [.launcherPreview, .clipboardPreview].contains(other) { return true }
        if other.scope == "preview" && [.launcherPreview, .clipboardPreview].contains(self) { return true }
        return scopes.contains("all") || other.scopes.contains("all") || !scopes.isDisjoint(with: other.scopes)
    }
}

extension SettingsPreferences {
    func shortcut(_ action: LocalShortcutAction) -> LauncherActionShortcut {
        guard action.isConfigurable else { return action.defaultShortcut }
        if action == .reveal { return revealInFinderHotKey }
        if action == .copyPath { return copyPathHotKey }
        return localShortcuts[action.rawValue] ?? action.defaultShortcut
    }

    func localShortcutConflict(for candidate: LauncherActionShortcut, editing action: LocalShortcutAction? = nil) -> String? {
        if action == .increaseReasoningEffort || action == .decreaseReasoningEffort,
           [125, 126].contains(candidate.code),
           [0, UInt32(shiftKey), UInt32(optionKey), UInt32(cmdKey)].contains(candidate.modifiers) {
            return NSLocalizedString("AI 对话", comment: "")
        }
        if action?.scope == "quickActions", QuickActionKeyboard.isNavigationKey(candidate) {
            return L10n.text("快速操作", table: .quickActions)
        }
        if action?.scope == "preview",
           (candidate.modifiers == 0 && [36, 53, 76, 123, 124, 125, 126].contains(candidate.code)
            || candidate.modifiers == UInt32(cmdKey) && candidate.code == UInt32(kVK_ANSI_C)) {
            return NSLocalizedString("快速预览", comment: "")
        }
        for other in LocalShortcutAction.allCases {
            if let action, action == other || !action.overlaps(other) { continue }
            let binding = shortcut(other)
            if binding.hasSameKeys(as: candidate) || other.shiftedZoomShortcut(for: binding)?.hasSameKeys(as: candidate) == true {
                return NSLocalizedString(other.title, comment: "")
            }
        }
        return nil
    }

    func conflictingShortcutTitle(for action: LocalShortcutAction, shortcut: LauncherActionShortcut) -> String? {
        ShortcutCoordinator.conflictingTitle(in: self, for: .local(action), code: shortcut.code, modifiers: shortcut.modifiers)
    }

    mutating func setShortcut(_ action: LocalShortcutAction, _ shortcut: LauncherActionShortcut) -> Bool {
        guard action.isConfigurable,
              shortcut == .unassignedGlobal || conflictingShortcutTitle(for: action, shortcut: shortcut) == nil else { return false }
        if action == .reveal { revealInFinderHotKey = shortcut }
        else if action == .copyPath { copyPathHotKey = shortcut }
        else { localShortcuts[action.rawValue] = shortcut }
        return true
    }
}

extension LauncherActionShortcut {
    var doubleTapModifier: DoubleTapModifier? {
        DoubleTapModifier(keyCode: code, modifiers: modifiers)
    }

    var isDoubleTapModifier: Bool { doubleTapModifier != nil }

    /// Only Control-Space collides with macOS's system input-source switcher and needs a session event tap.
    var requiresSystemPreviewCapture: Bool {
        code == UInt32(kVK_Space) && modifiers == UInt32(controlKey)
    }

    func hasSameKeys(as other: Self) -> Bool { code == other.code && modifiers == other.modifiers }

    var eventModifiers: SwiftUI.EventModifiers {
        var flags: SwiftUI.EventModifiers = []
        for (carbon, flag) in [(256, SwiftUI.EventModifiers.command), (512, .shift), (2048, .option), (4096, .control)] {
            if modifiers & UInt32(carbon) != 0 { flags.insert(flag) }
        }
        return flags
    }

    var keyboardShortcut: KeyboardShortcut? {
        guard self != .unassignedGlobal else { return nil }
        return KeyboardShortcut(keyEquivalent, modifiers: eventModifiers)
    }

    var keyEquivalent: KeyEquivalent {
        let special: [UInt32: KeyEquivalent] = [36: .return, 48: .tab, 49: .space, 51: .delete,
            53: .escape, 123: .leftArrow, 124: .rightArrow, 125: .downArrow, 126: .upArrow]
        if let value = special[code] { return value }
        let functionCodes: [UInt32] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        if let index = functionCodes.firstIndex(of: code), let scalar = UnicodeScalar(0xF704 + index) {
            return KeyEquivalent(Character(scalar))
        }
        return KeyEquivalent(label.last.map { Character(String($0).lowercased()) } ?? " ")
    }

    var menuKeyEquivalent: String {
        guard !isDoubleTapModifier else { return "" }
        let special: [UInt32: String] = [
            UInt32(kVK_Return): "\r",
            UInt32(kVK_ANSI_KeypadEnter): "\r",
            UInt32(kVK_Tab): "\t",
            UInt32(kVK_Space): " ",
            UInt32(kVK_Delete): "\u{08}",
            UInt32(kVK_ForwardDelete): String(UnicodeScalar(NSDeleteFunctionKey)!),
            UInt32(kVK_Escape): "\u{1b}",
            UInt32(kVK_LeftArrow): String(UnicodeScalar(NSLeftArrowFunctionKey)!),
            UInt32(kVK_RightArrow): String(UnicodeScalar(NSRightArrowFunctionKey)!),
            UInt32(kVK_DownArrow): String(UnicodeScalar(NSDownArrowFunctionKey)!),
            UInt32(kVK_UpArrow): String(UnicodeScalar(NSUpArrowFunctionKey)!),
        ]
        if let value = special[code] { return value }
        let functionCodes: [UInt32] = [
            UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4),
            UInt32(kVK_F5), UInt32(kVK_F6), UInt32(kVK_F7), UInt32(kVK_F8),
            UInt32(kVK_F9), UInt32(kVK_F10), UInt32(kVK_F11), UInt32(kVK_F12),
        ]
        if let index = functionCodes.firstIndex(of: code),
           let scalar = UnicodeScalar(NSF1FunctionKey + index) {
            return String(scalar)
        }
        let stripped = label
            .replacingOccurrences(of: "⌃", with: "")
            .replacingOccurrences(of: "⌥", with: "")
            .replacingOccurrences(of: "⇧", with: "")
            .replacingOccurrences(of: "⌘", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard stripped.count == 1 else { return "" }
        return stripped.lowercased()
    }
}

import Contracts
import Foundation

/// Built-in native macOS system actions and toggles migrated from GhostCook into Asky's launcher.
public enum SystemActionID: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    // Appearance & Desktop
    case darkMode = "dark-mode"
    case hideDesktopIcons = "hide-desktop-icons"
    case showHiddenFiles = "show-hidden-files"
    case hideDock = "hide-dock"
    case hideDesktopWidgets = "hide-desktop-widgets"
    case stageManager = "stage-manager"
    case nightShift = "night-shift"
    case trueTone = "true-tone"

    // Power & Display
    case lockScreen = "lock-screen"
    case displaySleep = "display-sleep"
    case screenSaver = "screen-saver"
    case keepAwake = "keep-awake"
    case lowPowerMode = "low-power-mode"
    case highPowerMode = "high-power-mode"
    case cleanScreen = "clean-screen"
    case cleanKeyboard = "clean-keyboard"

    // Audio & Peripherals
    case muteMicrophone = "mute-microphone"
    case bluetoothHeadphones = "bluetooth-headphones"
    case ejectDisks = "eject-disks"
    case musicPlayback = "music-playback"
    case spotifyPlayback = "spotify-playback"

    // Cleanup & Session
    case focusMode = "focus-mode"
    case emptyTrash = "empty-trash"
    case clearDownloads = "clear-downloads"
    case cleanXcodeCache = "clean-xcode-cache"
    case quitOtherApps = "quit-other-apps"

    public var id: String { rawValue }
}

public enum SystemActionGroup: String, CaseIterable, Identifiable, Hashable, Sendable {
    case appearance
    case powerAndDisplay
    case audioAndDevices
    case sessionAndCleanup

    public var id: String { rawValue }

    /// Chinese base localization key in `Localizable.strings`.
    public var titleKey: String {
        switch self {
        case .appearance: "外观与桌面"
        case .powerAndDisplay: "电源与屏幕"
        case .audioAndDevices: "音频与外设"
        case .sessionAndCleanup: "清理与会话"
        }
    }
}

public enum SystemActionKind: String, Hashable, Sendable {
    case toggle
    case action
}

public struct SystemAction: Identifiable, Hashable, Sendable {
    public let id: SystemActionID
    /// Chinese base title key in `Localizable.strings` / `Core.strings`.
    public let titleKey: String
    /// English title so English queries always match regardless of UI language.
    public let englishTitle: String
    /// Chinese base description key in `Localizable.strings`.
    public let detailKey: String
    /// Extra default keywords (Chinese aliases, English tokens, common shorthands).
    public let defaultSearchAliases: [String]
    public let sfSymbol: String
    public let group: SystemActionGroup
    public let kind: SystemActionKind
    public let needsConfirmation: Bool
    public let confirmTitleKey: String?
    public let confirmMessageKey: String?
    public let confirmActionKey: String?
    public let isDestructiveConfirmation: Bool
    /// Hide the launcher before executing actions that lock/sleep display or drive external UI.
    public let hidesLauncherBeforeExecution: Bool
    /// Requires spawning a subprocess or AppleScript to probe live state; only probed on demand.
    public let isSlowProbe: Bool

    public var isToggle: Bool { kind == .toggle }

    public init(
        id: SystemActionID,
        titleKey: String,
        englishTitle: String,
        detailKey: String,
        defaultSearchAliases: [String] = [],
        sfSymbol: String,
        group: SystemActionGroup,
        kind: SystemActionKind,
        needsConfirmation: Bool = false,
        confirmTitleKey: String? = nil,
        confirmMessageKey: String? = nil,
        confirmActionKey: String? = nil,
        isDestructiveConfirmation: Bool = false,
        hidesLauncherBeforeExecution: Bool = false,
        isSlowProbe: Bool = false
    ) {
        self.id = id
        self.titleKey = titleKey
        self.englishTitle = englishTitle
        self.detailKey = detailKey
        self.defaultSearchAliases = defaultSearchAliases
        self.sfSymbol = sfSymbol
        self.group = group
        self.kind = kind
        self.needsConfirmation = needsConfirmation
        self.confirmTitleKey = confirmTitleKey
        self.confirmMessageKey = confirmMessageKey
        self.confirmActionKey = confirmActionKey
        self.isDestructiveConfirmation = isDestructiveConfirmation
        self.hidesLauncherBeforeExecution = hidesLauncherBeforeExecution
        self.isSlowProbe = isSlowProbe
    }
}

/// Live state snapshot for a system action or toggle, read lazily on demand.
public struct SystemActionState: Equatable, Sendable {
    public var enabled: Bool
    public var available: Bool
    public var known: Bool
    /// Optional supplemental context (for example, paired Bluetooth audio device name).
    public var detail: String?

    public init(enabled: Bool = false, available: Bool = true, known: Bool = true, detail: String? = nil) {
        self.enabled = enabled
        self.available = available
        self.known = known
        self.detail = detail
    }
}

/// Result returned after executing a system action or toggling a system state.
public struct SystemActionExecutionResult: Equatable, Sendable {
    public let state: SystemActionState
    public let feedbackMessage: String

    public init(state: SystemActionState, feedbackMessage: String) {
        self.state = state
        self.feedbackMessage = feedbackMessage
    }
}

public enum SystemActionCatalog {
    public static let all: [SystemAction] = [
        // Appearance & Desktop
        SystemAction(
            id: .darkMode,
            titleKey: "深色模式",
            englishTitle: "Dark Mode",
            detailKey: "切换 macOS 深色与浅色外观",
            defaultSearchAliases: ["dark", "theme", "appearance", "暗黑模式", "夜间模式", "浅色模式"],
            sfSymbol: "moon.stars",
            group: .appearance,
            kind: .toggle
        ),
        SystemAction(
            id: .hideDesktopIcons,
            titleKey: "隐藏桌面图标",
            englishTitle: "Hide Desktop Icons",
            detailKey: "在访达中隐藏或显示桌面图标",
            defaultSearchAliases: ["desktop", "icons", "桌面图标", "隐藏桌面"],
            sfSymbol: "square.grid.3x3",
            group: .appearance,
            kind: .toggle
        ),
        SystemAction(
            id: .showHiddenFiles,
            titleKey: "显示隐藏文件",
            englishTitle: "Show Hidden Files",
            detailKey: "在访达中显示或隐藏以点开头的文件",
            defaultSearchAliases: ["hidden", "dotfiles", "隐藏文件"],
            sfSymbol: "folder",
            group: .appearance,
            kind: .toggle
        ),
        SystemAction(
            id: .hideDock,
            titleKey: "隐藏 Dock",
            englishTitle: "Hide Dock",
            detailKey: "切换程序坞自动隐藏",
            defaultSearchAliases: ["dock", "autohide", "程序坞", "隐藏程序坞"],
            sfSymbol: "dock.rectangle",
            group: .appearance,
            kind: .toggle
        ),
        SystemAction(
            id: .hideDesktopWidgets,
            titleKey: "隐藏桌面小组件",
            englishTitle: "Hide Desktop Widgets",
            detailKey: "在普通桌面和台前调度中隐藏小组件",
            defaultSearchAliases: ["widgets", "小组件", "桌面小组件"],
            sfSymbol: "rectangle.3.group",
            group: .appearance,
            kind: .toggle
        ),
        SystemAction(
            id: .stageManager,
            titleKey: "台前调度",
            englishTitle: "Stage Manager",
            detailKey: "开启或关闭台前调度窗口整理",
            defaultSearchAliases: ["stage", "stage manager"],
            sfSymbol: "squares.leading.rectangle",
            group: .appearance,
            kind: .toggle
        ),
        SystemAction(
            id: .nightShift,
            titleKey: "夜览",
            englishTitle: "Night Shift",
            detailKey: "调暖显示屏色温以减少蓝光",
            defaultSearchAliases: ["night", "nightshift", "护眼", "暖色"],
            sfSymbol: "moon.haze",
            group: .appearance,
            kind: .toggle
        ),
        SystemAction(
            id: .trueTone,
            titleKey: "原彩显示",
            englishTitle: "True Tone",
            detailKey: "根据环境光自动调整显示屏色彩",
            defaultSearchAliases: ["truetone", "true tone", "原彩"],
            sfSymbol: "sun.max",
            group: .appearance,
            kind: .toggle
        ),

        // Power & Display
        SystemAction(
            id: .lockScreen,
            titleKey: "锁定屏幕",
            englishTitle: "Lock Screen",
            detailKey: "立即锁定屏幕，需要密码继续",
            defaultSearchAliases: ["锁屏", "sp", "lock", "suoping"],
            sfSymbol: "lock",
            group: .powerAndDisplay,
            kind: .action,
            hidesLauncherBeforeExecution: true
        ),
        SystemAction(
            id: .displaySleep,
            titleKey: "显示器休眠",
            englishTitle: "Display Sleep",
            detailKey: "立即关闭显示屏",
            defaultSearchAliases: ["sleep", "息屏", "黑屏", "关屏", "休眠"],
            sfSymbol: "display",
            group: .powerAndDisplay,
            kind: .action,
            hidesLauncherBeforeExecution: true
        ),
        SystemAction(
            id: .screenSaver,
            titleKey: "屏幕保护程序",
            englishTitle: "Screen Saver",
            detailKey: "启动系统屏幕保护程序",
            defaultSearchAliases: ["screensaver", "saver", "屏保"],
            sfSymbol: "sparkles.tv",
            group: .powerAndDisplay,
            kind: .action,
            hidesLauncherBeforeExecution: true
        ),
        SystemAction(
            id: .keepAwake,
            titleKey: "保持唤醒",
            englishTitle: "Keep Awake",
            detailKey: "阻止显示器与系统自动休眠",
            defaultSearchAliases: ["awake", "caffeine", "防休眠", "不休眠", "唤醒"],
            sfSymbol: "cup.and.saucer",
            group: .powerAndDisplay,
            kind: .toggle
        ),
        SystemAction(
            id: .lowPowerMode,
            titleKey: "低电量模式",
            englishTitle: "Low Power Mode",
            detailKey: "降低 Mac 能耗以延长续航",
            defaultSearchAliases: ["lowpower", "low power", "省电", "省电模式"],
            sfSymbol: "bolt",
            group: .powerAndDisplay,
            kind: .toggle,
            hidesLauncherBeforeExecution: true
        ),
        SystemAction(
            id: .highPowerMode,
            titleKey: "高能耗模式",
            englishTitle: "High Power Mode",
            detailKey: "在支持的 Mac 上提升持续性能",
            defaultSearchAliases: ["highpower", "high power", "高性能", "高性能模式"],
            sfSymbol: "gauge.with.dots.needle.67percent",
            group: .powerAndDisplay,
            kind: .toggle,
            hidesLauncherBeforeExecution: true,
            isSlowProbe: true
        ),
        SystemAction(
            id: .cleanScreen,
            titleKey: "屏幕清洁",
            englishTitle: "Clean Screen",
            detailKey: "全屏黑屏便于擦拭，长按 Esc 退出",
            defaultSearchAliases: ["cleanscreen", "擦屏", "黑屏清洁"],
            sfSymbol: "eye",
            group: .powerAndDisplay,
            kind: .toggle,
            hidesLauncherBeforeExecution: true
        ),
        SystemAction(
            id: .cleanKeyboard,
            titleKey: "键盘清洁",
            englishTitle: "Keyboard Cleaning",
            detailKey: "临时忽略键盘按键，点击屏幕提示即可解锁",
            defaultSearchAliases: ["keyboard", "lockkeyboard", "锁键盘", "清理键盘"],
            sfSymbol: "keyboard",
            group: .powerAndDisplay,
            kind: .toggle
        ),

        // Audio & Peripherals
        SystemAction(
            id: .muteMicrophone,
            titleKey: "麦克风静音",
            englishTitle: "Mute Microphone",
            detailKey: "静音麦克风并在取消静音时恢复输入音量",
            defaultSearchAliases: ["mic", "mute", "microphone", "静音麦克风", "静音", "闭麦"],
            sfSymbol: "mic.slash",
            group: .audioAndDevices,
            kind: .toggle
        ),
        SystemAction(
            id: .bluetoothHeadphones,
            titleKey: "蓝牙耳机",
            englishTitle: "Bluetooth Headphones",
            detailKey: "连接或断开已配对的蓝牙音频设备",
            defaultSearchAliases: ["airpods", "bluetooth", "headphones", "bt", "耳机", "蓝牙"],
            sfSymbol: "headphones",
            group: .audioAndDevices,
            kind: .toggle
        ),
        SystemAction(
            id: .ejectDisks,
            titleKey: "推出外置磁盘",
            englishTitle: "Eject External Disks",
            detailKey: "安全推出所有可移除的外置磁盘",
            defaultSearchAliases: ["eject", "disk", "usb", "推出磁盘", "弹出磁盘", "推出U盘"],
            sfSymbol: "eject",
            group: .audioAndDevices,
            kind: .action,
            needsConfirmation: true,
            confirmTitleKey: "推出所有外置磁盘？",
            confirmMessageKey: "将安全推出当前挂载的所有可移除外置磁盘，未保存的文件可能会受影响",
            confirmActionKey: "推出磁盘",
            isDestructiveConfirmation: true
        ),
        SystemAction(
            id: .musicPlayback,
            titleKey: "音乐播放",
            englishTitle: "Music Playback",
            detailKey: "播放或暂停 Apple Music",
            defaultSearchAliases: ["music", "apple music", "音乐", "播放音乐"],
            sfSymbol: "music.note",
            group: .audioAndDevices,
            kind: .toggle,
            isSlowProbe: true
        ),
        SystemAction(
            id: .spotifyPlayback,
            titleKey: "Spotify 播放",
            englishTitle: "Spotify Playback",
            detailKey: "播放或暂停 Spotify",
            defaultSearchAliases: ["spotify"],
            sfSymbol: "waveform",
            group: .audioAndDevices,
            kind: .toggle,
            isSlowProbe: true
        ),

        // Cleanup & Session
        SystemAction(
            id: .focusMode,
            titleKey: "专注模式",
            englishTitle: "Focus Mode",
            detailKey: "开启或关闭勿扰专注模式",
            defaultSearchAliases: ["dnd", "focus", "勿扰", "勿扰模式"],
            sfSymbol: "moon.fill",
            group: .sessionAndCleanup,
            kind: .toggle,
            hidesLauncherBeforeExecution: true
        ),
        SystemAction(
            id: .emptyTrash,
            titleKey: "清空废纸篓",
            englishTitle: "Empty Trash",
            detailKey: "永久删除废纸篓中的全部项目",
            defaultSearchAliases: ["trash", "empty", "废纸篓", "垃圾桶", "清空垃圾桶"],
            sfSymbol: "trash",
            group: .sessionAndCleanup,
            kind: .action,
            needsConfirmation: true,
            confirmTitleKey: "清空废纸篓？",
            confirmMessageKey: "此操作将永久删除废纸篓中的全部文件，且无法撤销",
            confirmActionKey: "清空废纸篓",
            isDestructiveConfirmation: true
        ),
        SystemAction(
            id: .clearDownloads,
            titleKey: "清理下载文件夹",
            englishTitle: "Clear Downloads",
            detailKey: "将下载文件夹中的全部内容移入废纸篓",
            defaultSearchAliases: ["downloads", "清理下载", "下载文件夹"],
            sfSymbol: "folder.badge.minus",
            group: .sessionAndCleanup,
            kind: .action,
            needsConfirmation: true,
            confirmTitleKey: "清理下载文件夹？",
            confirmMessageKey: "将把下载文件夹中的所有内容移入废纸篓",
            confirmActionKey: "移入废纸篓",
            isDestructiveConfirmation: true
        ),
        SystemAction(
            id: .cleanXcodeCache,
            titleKey: "清理 Xcode 缓存",
            englishTitle: "Clean Xcode Cache",
            detailKey: "将 Xcode DerivedData 目录移入废纸篓",
            defaultSearchAliases: ["xcode", "deriveddata", "xcode缓存"],
            sfSymbol: "paintbrush",
            group: .sessionAndCleanup,
            kind: .action,
            needsConfirmation: true,
            confirmTitleKey: "清理 Xcode 缓存？",
            confirmMessageKey: "将把 ~/Library/Developer/Xcode/DerivedData 中的内容移入废纸篓",
            confirmActionKey: "清理缓存",
            isDestructiveConfirmation: true
        ),
        SystemAction(
            id: .quitOtherApps,
            titleKey: "关闭其他应用",
            englishTitle: "Quit Other Apps",
            detailKey: "退出其他普通应用，保留当前应用、Asky 与访达",
            defaultSearchAliases: ["quit", "close apps", "退出其他应用", "关闭应用"],
            sfSymbol: "rectangle.stack.badge.minus",
            group: .sessionAndCleanup,
            kind: .action,
            needsConfirmation: true,
            confirmTitleKey: "关闭其他应用？",
            confirmMessageKey: "将退出除当前应用、Asky 与访达外的其他已打开应用",
            confirmActionKey: "关闭其他应用",
            isDestructiveConfirmation: true
        ),
    ]

    private static let byID: [SystemActionID: SystemAction] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.id, $0) }
    )

    public static func action(for id: SystemActionID) -> SystemAction {
        byID[id]!
    }

    public static func action(rawValue: String) -> SystemAction? {
        guard let id = SystemActionID(rawValue: rawValue) else { return nil }
        return byID[id]
    }

    public static func grouped() -> [(group: SystemActionGroup, actions: [SystemAction])] {
        SystemActionGroup.allCases.compactMap { group in
            let items = all.filter { $0.group == group }
            return items.isEmpty ? nil : (group, items)
        }
    }
}

public struct SystemActionMatch: Equatable, Sendable {
    public let action: SystemAction
    public let score: Double
    public let isExactAlias: Bool

    public init(action: SystemAction, score: Double, isExactAlias: Bool) {
        self.action = action
        self.score = score
        self.isExactAlias = isExactAlias
    }
}

/// Pre-tokenized matcher for system actions across Chinese, localized titles, English, Pinyin, and custom aliases.
public struct SystemActionMatcher: Sendable {
    private struct PreparedItem: Sendable {
        let action: SystemAction
        let localizedTitle: String
        let rawPinyin: PinyinCandidate?
        let localizedPinyin: PinyinCandidate?
        let aliasPinyins: [PinyinCandidate]
    }

    private static let discoveryTokens: Set<String> = [
        "系统动作", "系统开关", "系统控制", "xtdz", "xtkg", "system", "sys"
    ]

    private let items: [PreparedItem]

    public init(localize: (String) -> String = { $0 }) {
        self.items = SystemActionCatalog.all.map { action in
            let localized = localize(action.titleKey)
            return PreparedItem(
                action: action,
                localizedTitle: localized,
                rawPinyin: PinyinCandidate(action.titleKey),
                localizedPinyin: localized == action.titleKey ? nil : PinyinCandidate(localized),
                aliasPinyins: action.defaultSearchAliases.compactMap { PinyinCandidate($0) }
            )
        }
    }

    public func match(
        query: String,
        disabledIDs: Set<SystemActionID> = [],
        customAliases: [SystemActionID: String] = [:]
    ) -> [SystemActionMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let lowered = trimmed.lowercased()
        let pinyinQuery = PinyinMatcher.normalizeQuery(trimmed)
        let isDiscovery = Self.discoveryTokens.contains(lowered)

        var exactMatches: [SystemActionMatch] = []
        var fuzzyMatches: [SystemActionMatch] = []

        for item in items {
            let action = item.action
            guard !disabledIDs.contains(action.id) else { continue }
            let customAlias = customAliases[action.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if !customAlias.isEmpty && customAlias.caseInsensitiveCompare(trimmed) == .orderedSame {
                exactMatches.append(SystemActionMatch(action: action, score: 115, isExactAlias: true))
                continue
            }

            if action.titleKey.caseInsensitiveCompare(trimmed) == .orderedSame
                || item.localizedTitle.caseInsensitiveCompare(trimmed) == .orderedSame
                || action.englishTitle.caseInsensitiveCompare(trimmed) == .orderedSame {
                exactMatches.append(SystemActionMatch(action: action, score: 108, isExactAlias: true))
                continue
            }

            let exactDefaultAlias = action.defaultSearchAliases.contains {
                $0.caseInsensitiveCompare(trimmed) == .orderedSame
            }
            if exactDefaultAlias {
                exactMatches.append(SystemActionMatch(action: action, score: 102, isExactAlias: true))
                continue
            }

            if !customAlias.isEmpty && customAlias.localizedStandardContains(trimmed) {
                fuzzyMatches.append(SystemActionMatch(action: action, score: 92, isExactAlias: false))
                continue
            }

            if action.titleKey.localizedStandardContains(trimmed)
                || item.localizedTitle.localizedStandardContains(trimmed)
                || action.englishTitle.localizedStandardContains(trimmed)
                || action.defaultSearchAliases.contains(where: { $0.localizedStandardContains(trimmed) }) {
                fuzzyMatches.append(SystemActionMatch(action: action, score: 86, isExactAlias: false))
                continue
            }

            if let pinyinQuery {
                let pinyinMatched = (item.rawPinyin.map { PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: $0) } ?? false)
                    || (item.localizedPinyin.map { PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: $0) } ?? false)
                    || item.aliasPinyins.contains { PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: $0) }
                if pinyinMatched {
                    fuzzyMatches.append(SystemActionMatch(action: action, score: 82, isExactAlias: false))
                    continue
                }
            }

            if isDiscovery {
                fuzzyMatches.append(SystemActionMatch(action: action, score: 72, isExactAlias: false))
            }
        }

        exactMatches.sort { $0.score > $1.score }
        fuzzyMatches.sort { $0.score > $1.score }
        return exactMatches + fuzzyMatches
    }
}

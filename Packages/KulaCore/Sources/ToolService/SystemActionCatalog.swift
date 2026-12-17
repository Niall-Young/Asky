import Contracts
import Foundation

/// Built-in native macOS system actions and toggles migrated from GhostCook into Asky's launcher.
public enum SystemActionID: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    // Appearance & Desktop
    case darkMode = "dark-mode"
    case showDesktop = "show-desktop"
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
    case sleep = "sleep"
    case screenSaver = "screen-saver"
    case keepAwake = "keep-awake"
    case lowPowerMode = "low-power-mode"
    case highPowerMode = "high-power-mode"
    case cleanScreen = "clean-screen"
    case cleanKeyboard = "clean-keyboard"
    case restart = "restart"
    case shutDown = "shut-down"
    case logOut = "log-out"

    // Audio & Peripherals
    case toggleMute = "toggle-mute"
    case volumeUp = "volume-up"
    case volumeDown = "volume-down"
    case setVolume = "set-volume"
    case setVolume0 = "set-volume-0"
    case setVolume25 = "set-volume-25"
    case setVolume50 = "set-volume-50"
    case setVolume75 = "set-volume-75"
    case setVolume100 = "set-volume-100"
    case muteMicrophone = "mute-microphone"
    case toggleBluetooth = "toggle-bluetooth"
    case bluetoothHeadphones = "bluetooth-headphones"
    case ejectDisks = "eject-disks"
    case playPause = "play-pause"
    case nextTrack = "next-track"
    case previousTrack = "previous-track"
    case musicPlayback = "music-playback"
    case spotifyPlayback = "spotify-playback"

    // Cleanup & Session
    case focusMode = "focus-mode"
    case dismissNotifications = "dismiss-notifications"
    case hideOtherApps = "hide-other-apps"
    case unhideAllApps = "unhide-all-apps"
    case restartFrontmostApp = "restart-frontmost-app"
    case quitOtherApps = "quit-other-apps"
    case quitAllApps = "quit-all-apps"
    case openTrash = "open-trash"
    case emptyTrash = "empty-trash"
    case clearDownloads = "clear-downloads"
    case cleanXcodeCache = "clean-xcode-cache"

    public var id: String { rawValue }
}

public enum SystemActionEjectScope: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case allRemovable = "all-removable"
    case diskImagesOnly = "disk-images-only"

    public var id: String { rawValue }
}

public struct SystemActionExecutionOptions: Equatable, Sendable {
    public var volumePercent: Int?
    public var volumeStep: Int
    public var excludedBundleIdentifiers: Set<String>
    public var ejectScope: SystemActionEjectScope

    public init(
        volumePercent: Int? = nil,
        volumeStep: Int = 10,
        excludedBundleIdentifiers: Set<String> = [],
        ejectScope: SystemActionEjectScope = .allRemovable
    ) {
        self.volumePercent = volumePercent
        self.volumeStep = min(max(volumeStep, 1), 50)
        self.excludedBundleIdentifiers = excludedBundleIdentifiers
        self.ejectScope = ejectScope
    }
}

public enum MediaTransportCommand: String, Equatable, Sendable {
    case playPause
    case nextTrack
    case previousTrack
}

public struct NowPlayingSnapshot: Equatable, Sendable {
    public let title: String
    public let artist: String?
    public let album: String?
    public let appName: String
    public let bundleIdentifier: String?
    public let isPlaying: Bool

    public init(
        title: String,
        artist: String? = nil,
        album: String? = nil,
        appName: String,
        bundleIdentifier: String? = nil,
        isPlaying: Bool
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.isPlaying = isPlaying
    }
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
    public internal(set) var defaultSearchAliases: [String]
    public let sfSymbol: String
    public let group: SystemActionGroup
    public let kind: SystemActionKind
    public let needsConfirmation: Bool
    public let confirmTitleKey: String?
    public let confirmMessageKey: String?
    public let confirmActionKey: String?
    public let isDestructiveConfirmation: Bool
    /// Allows overriding confirmation on/off per command in System Actions settings.
    public let supportsConfirmationToggle: Bool
    /// Accepts an inline or prompted 0...100 volume percentage argument.
    public let acceptsVolumeArgument: Bool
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
        supportsConfirmationToggle: Bool? = nil,
        acceptsVolumeArgument: Bool = false,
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
        self.supportsConfirmationToggle = supportsConfirmationToggle ?? needsConfirmation
        self.acceptsVolumeArgument = acceptsVolumeArgument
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
    /// Original 26 action IDs shipped in v1.0.0 of `asky-system-actions`.
    /// When an installed v1.0.0 rules bundle includes this full baseline, newly introduced built-in actions
    /// automatically remain available using their catalog `defaultSearchAliases`.
    public static let v1BaselineIDs: Set<String> = [
        "dark-mode", "hide-desktop-icons", "show-hidden-files", "hide-dock",
        "hide-desktop-widgets", "stage-manager", "night-shift", "true-tone",
        "lock-screen", "display-sleep", "screen-saver", "keep-awake",
        "low-power-mode", "high-power-mode", "clean-screen", "clean-keyboard",
        "mute-microphone", "bluetooth-headphones", "eject-disks", "music-playback",
        "spotify-playback", "focus-mode", "empty-trash", "clear-downloads",
        "clean-xcode-cache", "quit-other-apps"
    ]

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
            id: .showDesktop,
            titleKey: "显示桌面",
            englishTitle: "Show Desktop",
            detailKey: "推开所有窗口以显示桌面，再次执行恢复",
            defaultSearchAliases: ["desktop", "reveal desktop", "桌面", "查看桌面", "回到桌面", "xszm"],
            sfSymbol: "macwindow",
            group: .appearance,
            kind: .action,
            hidesLauncherBeforeExecution: true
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
            defaultSearchAliases: ["息屏", "黑屏", "关屏"],
            sfSymbol: "display",
            group: .powerAndDisplay,
            kind: .action,
            hidesLauncherBeforeExecution: true
        ),
        SystemAction(
            id: .sleep,
            titleKey: "系统休眠",
            englishTitle: "Sleep",
            detailKey: "立即让 Mac 整机进入休眠",
            defaultSearchAliases: ["sleep", "sleep mac", "睡眠", "休眠", "待机", "整机休眠", "xtxm"],
            sfSymbol: "moon.fill",
            group: .powerAndDisplay,
            kind: .action,
            confirmTitleKey: "让 Mac 进入休眠？",
            confirmMessageKey: "Mac 将立即进入休眠状态",
            confirmActionKey: "休眠",
            supportsConfirmationToggle: true,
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
        SystemAction(
            id: .restart,
            titleKey: "重新启动",
            englishTitle: "Restart",
            detailKey: "关闭所有应用并重新启动 Mac",
            defaultSearchAliases: ["restart", "reboot", "重启", "重启电脑", "重新启动电脑", "cq"],
            sfSymbol: "arrow.clockwise",
            group: .powerAndDisplay,
            kind: .action,
            needsConfirmation: true,
            confirmTitleKey: "重新启动 Mac？",
            confirmMessageKey: "系统将关闭所有已打开的应用并重新启动",
            confirmActionKey: "重新启动",
            isDestructiveConfirmation: true,
            hidesLauncherBeforeExecution: true
        ),
        SystemAction(
            id: .shutDown,
            titleKey: "关机",
            englishTitle: "Shut Down",
            detailKey: "关闭所有应用并关闭 Mac 电源",
            defaultSearchAliases: ["shutdown", "shut down", "power off", "关机", "关闭电脑", "gj"],
            sfSymbol: "power",
            group: .powerAndDisplay,
            kind: .action,
            needsConfirmation: true,
            confirmTitleKey: "关闭 Mac？",
            confirmMessageKey: "系统将关闭所有已打开的应用并关机",
            confirmActionKey: "关机",
            isDestructiveConfirmation: true,
            hidesLauncherBeforeExecution: true
        ),
        SystemAction(
            id: .logOut,
            titleKey: "注销",
            englishTitle: "Log Out",
            detailKey: "退出当前 macOS 用户账户会话",
            defaultSearchAliases: ["logout", "log out", "sign out", "注销用户", "退出登录", "zx"],
            sfSymbol: "arrow.right.to.line",
            group: .powerAndDisplay,
            kind: .action,
            needsConfirmation: true,
            confirmTitleKey: "注销当前用户？",
            confirmMessageKey: "将退出所有已打开的应用并回到登录界面",
            confirmActionKey: "注销",
            isDestructiveConfirmation: true,
            hidesLauncherBeforeExecution: true
        ),

        // Audio & Peripherals
        SystemAction(
            id: .toggleMute,
            titleKey: "扬声器静音",
            englishTitle: "Toggle Mute",
            detailKey: "静音或取消静音系统输出音频",
            defaultSearchAliases: ["mute", "unmute", "toggle mute", "静音", "静音开关", "取消静音", "声音开关", "jy"],
            sfSymbol: "forbid",
            group: .audioAndDevices,
            kind: .toggle
        ),
        SystemAction(
            id: .volumeUp,
            titleKey: "增大音量",
            englishTitle: "Turn Volume Up",
            detailKey: "按设定步长调高系统输出音量",
            defaultSearchAliases: ["volume up", "turn volume up", "louder", "调高音量", "音量加", "加音量", "zdyl"],
            sfSymbol: "arrow.up",
            group: .audioAndDevices,
            kind: .action
        ),
        SystemAction(
            id: .volumeDown,
            titleKey: "减小音量",
            englishTitle: "Turn Volume Down",
            detailKey: "按设定步长调低系统输出音量",
            defaultSearchAliases: ["volume down", "turn volume down", "quieter", "调低音量", "音量减", "减音量", "jxyl"],
            sfSymbol: "arrow.down",
            group: .audioAndDevices,
            kind: .action
        ),
        SystemAction(
            id: .setVolume,
            titleKey: "设置音量",
            englishTitle: "Set Volume",
            detailKey: "将系统输出音量设为 0～100% 的指定数值",
            defaultSearchAliases: ["set volume", "volume", "vol", "音量", "指定音量", "调整音量", "szyl"],
            sfSymbol: "waveform",
            group: .audioAndDevices,
            kind: .action,
            acceptsVolumeArgument: true
        ),
        SystemAction(
            id: .setVolume0,
            titleKey: "音量设为 0%",
            englishTitle: "Set Volume to 0%",
            detailKey: "将系统输出音量设为 0%",
            defaultSearchAliases: ["volume 0", "vol 0", "0%", "音量0", "零音量"],
            sfSymbol: "minus.rectangle",
            group: .audioAndDevices,
            kind: .action
        ),
        SystemAction(
            id: .setVolume25,
            titleKey: "音量设为 25%",
            englishTitle: "Set Volume to 25%",
            detailKey: "将系统输出音量设为 25%",
            defaultSearchAliases: ["volume 25", "vol 25", "25%", "音量25"],
            sfSymbol: "waveform",
            group: .audioAndDevices,
            kind: .action
        ),
        SystemAction(
            id: .setVolume50,
            titleKey: "音量设为 50%",
            englishTitle: "Set Volume to 50%",
            detailKey: "将系统输出音量设为 50%",
            defaultSearchAliases: ["volume 50", "vol 50", "50%", "音量50", "一半音量"],
            sfSymbol: "waveform",
            group: .audioAndDevices,
            kind: .action
        ),
        SystemAction(
            id: .setVolume75,
            titleKey: "音量设为 75%",
            englishTitle: "Set Volume to 75%",
            detailKey: "将系统输出音量设为 75%",
            defaultSearchAliases: ["volume 75", "vol 75", "75%", "音量75"],
            sfSymbol: "waveform",
            group: .audioAndDevices,
            kind: .action
        ),
        SystemAction(
            id: .setVolume100,
            titleKey: "音量设为 100%",
            englishTitle: "Set Volume to 100%",
            detailKey: "将系统输出音量设为 100%",
            defaultSearchAliases: ["volume 100", "vol 100", "100%", "音量100", "最大音量", "满音量"],
            sfSymbol: "waveform",
            group: .audioAndDevices,
            kind: .action
        ),
        SystemAction(
            id: .muteMicrophone,
            titleKey: "麦克风静音",
            englishTitle: "Mute Microphone",
            detailKey: "静音麦克风并在取消静音时恢复输入音量",
            defaultSearchAliases: ["mic", "microphone", "静音麦克风", "闭麦"],
            sfSymbol: "mic.slash",
            group: .audioAndDevices,
            kind: .toggle
        ),
        SystemAction(
            id: .toggleBluetooth,
            titleKey: "蓝牙开关",
            englishTitle: "Toggle Bluetooth",
            detailKey: "开启或关闭系统蓝牙总开关",
            defaultSearchAliases: ["toggle bluetooth", "bluetooth power", "bt power", "开关蓝牙", "蓝牙总开关", "lykg"],
            sfSymbol: "bolt",
            group: .audioAndDevices,
            kind: .toggle
        ),
        SystemAction(
            id: .bluetoothHeadphones,
            titleKey: "蓝牙耳机",
            englishTitle: "Bluetooth Headphones",
            detailKey: "连接或断开已配对的蓝牙音频设备",
            defaultSearchAliases: ["airpods", "headphones", "耳机", "连接耳机"],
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
            id: .playPause,
            titleKey: "播放与暂停",
            englishTitle: "Play / Pause",
            detailKey: "播放或暂停当前媒体会话",
            defaultSearchAliases: ["play", "pause", "play pause", "toggle play", "播放", "暂停", "播放暂停", "媒体播放", "bfzt"],
            sfSymbol: "music.note",
            group: .audioAndDevices,
            kind: .action
        ),
        SystemAction(
            id: .nextTrack,
            titleKey: "下一首",
            englishTitle: "Next Track",
            detailKey: "切换到当前媒体会话的下一首",
            defaultSearchAliases: ["next", "next track", "next song", "skip", "下一曲", "切歌", "xys"],
            sfSymbol: "arrow.right.to.line",
            group: .audioAndDevices,
            kind: .action
        ),
        SystemAction(
            id: .previousTrack,
            titleKey: "上一首",
            englishTitle: "Previous Track",
            detailKey: "切换到当前媒体会话的上一首",
            defaultSearchAliases: ["previous", "prev", "previous track", "previous song", "上一曲", "sys"],
            sfSymbol: "arrow.left.to.line",
            group: .audioAndDevices,
            kind: .action
        ),
        SystemAction(
            id: .musicPlayback,
            titleKey: "音乐播放",
            englishTitle: "Music Playback",
            detailKey: "播放或暂停 Apple Music",
            defaultSearchAliases: ["music", "apple music", "播放音乐"],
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
            id: .dismissNotifications,
            titleKey: "清除通知",
            englishTitle: "Dismiss Notifications",
            detailKey: "清除屏幕上正在显示的通知横幅",
            defaultSearchAliases: ["dismiss notifications", "clear notifications", "notifications", "关闭通知", "清空通知", "通知", "qctz"],
            sfSymbol: "xmark.circle.fill",
            group: .sessionAndCleanup,
            kind: .action
        ),
        SystemAction(
            id: .hideOtherApps,
            titleKey: "隐藏其他应用",
            englishTitle: "Hide All Apps Except Frontmost",
            detailKey: "隐藏除当前前台应用外的所有应用窗口",
            defaultSearchAliases: ["hide other apps", "hide all apps", "hide others", "隐藏应用", "只留当前应用", "ycqtyy"],
            sfSymbol: "eye.slash",
            group: .sessionAndCleanup,
            kind: .action,
            hidesLauncherBeforeExecution: true
        ),
        SystemAction(
            id: .unhideAllApps,
            titleKey: "恢复隐藏的应用",
            englishTitle: "Unhide All Hidden Apps",
            detailKey: "显示所有处于隐藏状态的应用窗口",
            defaultSearchAliases: ["unhide", "unhide all", "show hidden apps", "显示所有应用", "取消隐藏应用", "hfycdyy"],
            sfSymbol: "eye",
            group: .sessionAndCleanup,
            kind: .action
        ),
        SystemAction(
            id: .restartFrontmostApp,
            titleKey: "重启当前应用",
            englishTitle: "Restart Frontmost App",
            detailKey: "退出并重新打开当前前台应用",
            defaultSearchAliases: ["restart app", "restart frontmost app", "relaunch app", "重启应用", "重新打开当前应用", "cqdpyy"],
            sfSymbol: "arrow.clockwise",
            group: .sessionAndCleanup,
            kind: .action,
            confirmTitleKey: "重启当前应用？",
            confirmMessageKey: "将退出并重新打开当前前台应用，未保存的更改可能会丢失",
            confirmActionKey: "重启应用",
            isDestructiveConfirmation: true,
            supportsConfirmationToggle: true,
            hidesLauncherBeforeExecution: true
        ),
        SystemAction(
            id: .quitOtherApps,
            titleKey: "关闭其他应用",
            englishTitle: "Quit Other Apps",
            detailKey: "退出其他普通应用，保留当前应用、Asky、访达及排除名单",
            defaultSearchAliases: ["quit other", "close other apps", "退出其他应用"],
            sfSymbol: "rectangle.stack.badge.minus",
            group: .sessionAndCleanup,
            kind: .action,
            needsConfirmation: true,
            confirmTitleKey: "关闭其他应用？",
            confirmMessageKey: "将退出除当前应用、Asky、访达及排除名单外的其他已打开应用",
            confirmActionKey: "关闭其他应用",
            isDestructiveConfirmation: true
        ),
        SystemAction(
            id: .quitAllApps,
            titleKey: "退出所有应用",
            englishTitle: "Quit All Apps",
            detailKey: "退出所有已打开的普通应用，保留 Asky、访达及排除名单",
            defaultSearchAliases: ["quit all", "quit all apps", "close all apps", "关闭所有应用", "全部退出", "tcsyyy"],
            sfSymbol: "rectangle.stack.badge.minus",
            group: .sessionAndCleanup,
            kind: .action,
            needsConfirmation: true,
            confirmTitleKey: "退出所有应用？",
            confirmMessageKey: "将退出除 Asky、访达及排除名单外的所有已打开应用",
            confirmActionKey: "退出所有应用",
            isDestructiveConfirmation: true
        ),
        SystemAction(
            id: .openTrash,
            titleKey: "打开废纸篓",
            englishTitle: "Open Trash",
            detailKey: "在访达中打开废纸篓文件夹",
            defaultSearchAliases: ["open trash", "show trash", "查看废纸篓", "打开垃圾桶", "废纸篓", "dkfzl"],
            sfSymbol: "folder.open",
            group: .sessionAndCleanup,
            kind: .action,
            hidesLauncherBeforeExecution: true
        ),
        SystemAction(
            id: .emptyTrash,
            titleKey: "清空废纸篓",
            englishTitle: "Empty Trash",
            detailKey: "永久删除废纸篓中的全部项目",
            defaultSearchAliases: ["trash", "empty", "清空垃圾桶"],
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

    public static func grouped(_ actions: [SystemAction] = all) -> [(group: SystemActionGroup, actions: [SystemAction])] {
        SystemActionGroup.allCases.compactMap { group in
            let items = actions.filter { $0.group == group }
            return items.isEmpty ? nil : (group, items)
        }
    }
}

public struct SystemActionMatch: Equatable, Sendable {
    public let action: SystemAction
    public let score: Double
    public let isExactAlias: Bool
    public let volumeArgument: Int?

    public init(action: SystemAction, score: Double, isExactAlias: Bool, volumeArgument: Int? = nil) {
        self.action = action
        self.score = score
        self.isExactAlias = isExactAlias
        self.volumeArgument = volumeArgument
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

    private let discoveryTokens: Set<String>
    private let items: [PreparedItem]

    public init(actions: [SystemAction] = SystemActionCatalog.all, discovery: Set<String> = [],
                localize: (String) -> String = { $0 }) {
        discoveryTokens = discovery
        self.items = actions.map { action in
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

    /// Parses queries like `设置音量 40`, `set volume 65%`, or `vol 30` into `(headQuery, 0...100)`.
    public static func splitTrailingVolumeArgument(_ query: String) -> (head: String, volume: Int)? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let splitIndex = trimmed.lastIndex(where: \.isWhitespace) else { return nil }
        let head = trimmed[..<splitIndex].trimmingCharacters(in: .whitespacesAndNewlines)
        var tail = trimmed[trimmed.index(after: splitIndex)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !head.isEmpty, !tail.isEmpty else { return nil }
        if tail.hasSuffix("%") {
            tail.removeLast()
        }
        guard let value = Int(tail), (0...100).contains(value) else { return nil }
        return (head, value)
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
        let isDiscovery = discoveryTokens.contains(lowered)
        let parsedVolume = Self.splitTrailingVolumeArgument(trimmed)

        var exactMatches: [SystemActionMatch] = []
        var fuzzyMatches: [SystemActionMatch] = []

        for item in items {
            let action = item.action
            guard !disabledIDs.contains(action.id) else { continue }
            let customAlias = customAliases[action.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if action.acceptsVolumeArgument, let parsedVolume {
                let head = parsedVolume.head
                if !customAlias.isEmpty && customAlias.caseInsensitiveCompare(head) == .orderedSame {
                    exactMatches.append(SystemActionMatch(
                        action: action,
                        score: 116,
                        isExactAlias: true,
                        volumeArgument: parsedVolume.volume
                    ))
                    continue
                }
                let matchesHead = action.titleKey.caseInsensitiveCompare(head) == .orderedSame
                    || item.localizedTitle.caseInsensitiveCompare(head) == .orderedSame
                    || action.englishTitle.caseInsensitiveCompare(head) == .orderedSame
                    || action.defaultSearchAliases.contains { $0.caseInsensitiveCompare(head) == .orderedSame }
                if matchesHead {
                    exactMatches.append(SystemActionMatch(
                        action: action,
                        score: 110,
                        isExactAlias: true,
                        volumeArgument: parsedVolume.volume
                    ))
                    continue
                }
            }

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

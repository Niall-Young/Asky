import AppKit
import Contracts
import Foundation

/// Built-in macOS System Settings panes addressable via `x-apple.systempreferences:`.
public enum SystemSettingID: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    // Connectivity
    case wifi = "wifi"
    case bluetooth = "bluetooth"
    case network = "network"
    case vpn = "vpn"
    case battery = "battery"

    // General & System
    case general = "general"
    case about = "about"
    case softwareUpdate = "software-update"
    case storage = "storage"
    case airdropHandoff = "airdrop-handoff"
    case loginItems = "login-items"
    case appleCareWarranty = "applecare-warranty"
    case languageRegion = "language-region"
    case dateTime = "date-time"
    case sharing = "sharing"
    case timeMachine = "time-machine"
    case transferReset = "transfer-reset"
    case startupDisk = "startup-disk"
    case securityImprovements = "security-improvements"
    case deviceManagement = "device-management"

    // Appearance & Desktop
    case appearance = "appearance"
    case accessibility = "accessibility"
    case controlCenter = "control-center"
    case desktopDock = "desktop-dock"
    case displays = "displays"
    case screenSaver = "screen-saver-pane"
    case siri = "siri"
    case spotlight = "spotlight"
    case wallpaper = "wallpaper"

    // Notifications & Focus
    case notifications = "notifications"
    case sound = "sound"
    case focus = "focus"
    case screenTime = "screen-time"

    // Accounts & Privacy
    case appleAccount = "apple-account"
    case icloud = "icloud"
    case family = "family"
    case internetAccounts = "internet-accounts"
    case walletApplePay = "wallet-apple-pay"
    case gameCenter = "game-center"
    case lockScreen = "lock-screen-pane"
    case privacySecurity = "privacy-security"
    case privacyAccessibility = "privacy-accessibility"
    case privacyScreenRecording = "privacy-screen-recording"
    case privacyFullDiskAccess = "privacy-full-disk-access"
    case privacyAutomation = "privacy-automation"
    case touchIDPassword = "touch-id-password"
    case usersGroups = "users-groups"

    // Input & Peripherals
    case keyboard = "keyboard"
    case trackpad = "trackpad"
    case mouse = "mouse"
    case headphones = "headphones"
    case printersScanners = "printers-scanners"
    case gameControllers = "game-controllers"
    case cdsDVDs = "cds-dvds"

    public var id: String { rawValue }
}

public enum SystemSettingGroup: String, CaseIterable, Identifiable, Hashable, Sendable {
    case connectivity
    case generalAndSystem
    case appearanceAndDesktop
    case notificationsAndFocus
    case accountsAndPrivacy
    case inputAndPeripherals

    public var id: String { rawValue }

    /// Chinese base localization key in `SystemSettings.strings`.
    public var titleKey: String {
        switch self {
        case .connectivity: "网络与电源"
        case .generalAndSystem: "通用与系统"
        case .appearanceAndDesktop: "外观与桌面"
        case .notificationsAndFocus: "通知与专注"
        case .accountsAndPrivacy: "账户与隐私"
        case .inputAndPeripherals: "键盘与外设"
        }
    }
}

public struct SystemSettingPane: Identifiable, Hashable, Sendable {
    public let id: SystemSettingID
    /// Chinese base title key in `SystemSettings.strings`.
    public let titleKey: String
    /// English title so English queries always match regardless of UI language.
    public let englishTitle: String
    /// Extra default search tokens (Chinese synonyms, English terms, common shorthands).
    public let defaultSearchAliases: [String]
    /// Bundled MingCute key registered in `scripts/mingcute-icons.json` and `MingCute.swift`.
    public let iconSymbol: String
    public let group: SystemSettingGroup
    /// Ordered `x-apple.systempreferences:` candidate URLs for opening the pane.
    public let preferenceURLStrings: [String]

    public var preferenceURLs: [URL] {
        preferenceURLStrings.compactMap { raw in
            guard let url = URL(string: raw),
                  url.scheme?.lowercased() == "x-apple.systempreferences" else { return nil }
            return url
        }
    }

    public init(
        id: SystemSettingID,
        titleKey: String,
        englishTitle: String,
        defaultSearchAliases: [String] = [],
        iconSymbol: String,
        group: SystemSettingGroup,
        preferenceURLStrings: [String]
    ) {
        self.id = id
        self.titleKey = titleKey
        self.englishTitle = englishTitle
        self.defaultSearchAliases = defaultSearchAliases
        self.iconSymbol = iconSymbol
        self.group = group
        self.preferenceURLStrings = preferenceURLStrings
    }
}

public enum SystemSettingCatalog {
    public static let discoveryTokens: Set<String> = [
        "系统设置", "偏好设置", "系统偏好设置",
        "system settings", "system preferences", "prefpane", "preferences"
    ]

    public static let all: [SystemSettingPane] = [
        // Connectivity
        SystemSettingPane(
            id: .wifi,
            titleKey: "Wi-Fi",
            englishTitle: "Wi-Fi",
            defaultSearchAliases: ["无线局域网", "无线网络", "wlan", "wifi", "hotspot", "热点"],
            iconSymbol: "globe",
            group: .connectivity,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.wifi-settings-extension"]
        ),
        SystemSettingPane(
            id: .bluetooth,
            titleKey: "蓝牙",
            englishTitle: "Bluetooth",
            defaultSearchAliases: ["bluetooth", "bt", "配对"],
            iconSymbol: "headphones",
            group: .connectivity,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.BluetoothSettings"]
        ),
        SystemSettingPane(
            id: .network,
            titleKey: "网络",
            englishTitle: "Network",
            defaultSearchAliases: ["以太网", "代理", "防火墙", "dns", "ethernet", "proxy", "firewall", "ip"],
            iconSymbol: "globe",
            group: .connectivity,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Network-Settings.extension"]
        ),
        SystemSettingPane(
            id: .vpn,
            titleKey: "VPN",
            englishTitle: "VPN",
            defaultSearchAliases: ["网络扩展", "代理配置", "vpn", "wireguard", "ipsec"],
            iconSymbol: "lock",
            group: .connectivity,
            preferenceURLStrings: [
                "x-apple.systempreferences:com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension",
                "x-apple.systempreferences:com.apple.Network-Settings.extension"
            ]
        ),
        SystemSettingPane(
            id: .battery,
            titleKey: "电池",
            englishTitle: "Battery",
            defaultSearchAliases: ["电源", "节能", "低电量", "充电", "power", "energy saver", "charging"],
            iconSymbol: "bolt",
            group: .connectivity,
            preferenceURLStrings: [
                "x-apple.systempreferences:com.apple.Battery-Settings.extension",
                "x-apple.systempreferences:com.apple.preference.battery"
            ]
        ),

        // General & System
        SystemSettingPane(
            id: .general,
            titleKey: "通用",
            englishTitle: "General",
            defaultSearchAliases: ["常规", "系统通用", "general"],
            iconSymbol: "gearshape",
            group: .generalAndSystem,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.systempreferences.GeneralSettings"]
        ),
        SystemSettingPane(
            id: .about,
            titleKey: "关于本机",
            englishTitle: "About",
            defaultSearchAliases: ["系统信息", "序列号", "芯片", "内存", "机型", "about this mac", "system info", "serial"],
            iconSymbol: "info.circle",
            group: .generalAndSystem,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.SystemProfiler.AboutExtension"]
        ),
        SystemSettingPane(
            id: .softwareUpdate,
            titleKey: "软件更新",
            englishTitle: "Software Update",
            defaultSearchAliases: ["系统更新", "升级", "macos 更新", "update", "upgrade", "os update"],
            iconSymbol: "arrow.clockwise",
            group: .generalAndSystem,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Software-Update-Settings.extension"]
        ),
        SystemSettingPane(
            id: .storage,
            titleKey: "储存空间",
            englishTitle: "Storage",
            defaultSearchAliases: ["存储空间", "硬盘", "磁盘空间", "容量", "storage", "disk space"],
            iconSymbol: "package",
            group: .generalAndSystem,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.settings.Storage"]
        ),
        SystemSettingPane(
            id: .airdropHandoff,
            titleKey: "隔空投送与连续互通",
            englishTitle: "AirDrop & Continuity",
            defaultSearchAliases: ["隔空投送", "接力", "随航", "隔空播放", "airdrop", "handoff", "continuity", "airplay"],
            iconSymbol: "arrow.left.arrow.right",
            group: .generalAndSystem,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.AirDrop-Handoff-Settings.extension"]
        ),
        SystemSettingPane(
            id: .loginItems,
            titleKey: "登录项与扩展",
            englishTitle: "Login Items & Extensions",
            defaultSearchAliases: ["登录项", "开机启动", "开机自启", "后台项目", "扩展", "login items", "startup items", "extensions"],
            iconSymbol: "checklist",
            group: .generalAndSystem,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.LoginItems-Settings.extension"]
        ),
        SystemSettingPane(
            id: .appleCareWarranty,
            titleKey: "AppleCare 与保修",
            englishTitle: "AppleCare & Warranty",
            defaultSearchAliases: ["保修", "服务保障", "applecare", "warranty", "coverage"],
            iconSymbol: "star",
            group: .generalAndSystem,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Coverage-Settings.extension"]
        ),
        SystemSettingPane(
            id: .languageRegion,
            titleKey: "语言与地区",
            englishTitle: "Language & Region",
            defaultSearchAliases: ["语言", "地区", "区域", "实况文本", "language", "region", "locale"],
            iconSymbol: "globe",
            group: .generalAndSystem,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Localization-Settings.extension"]
        ),
        SystemSettingPane(
            id: .dateTime,
            titleKey: "日期与时间",
            englishTitle: "Date & Time",
            defaultSearchAliases: ["时间", "时区", "时钟", "date", "time", "timezone", "clock"],
            iconSymbol: "calendar",
            group: .generalAndSystem,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Date-Time-Settings.extension"]
        ),
        SystemSettingPane(
            id: .sharing,
            titleKey: "共享",
            englishTitle: "Sharing",
            defaultSearchAliases: ["文件共享", "屏幕共享", "远程登录", "主机名", "ssh", "vnc", "file sharing", "screen sharing"],
            iconSymbol: "share_forward",
            group: .generalAndSystem,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Sharing-Settings.extension"]
        ),
        SystemSettingPane(
            id: .timeMachine,
            titleKey: "时间机器",
            englishTitle: "Time Machine",
            defaultSearchAliases: ["系统备份", "恢复备份", "time machine", "backup"],
            iconSymbol: "arrow.clockwise",
            group: .generalAndSystem,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Time-Machine-Settings.extension"]
        ),
        SystemSettingPane(
            id: .transferReset,
            titleKey: "传输或还原",
            englishTitle: "Transfer or Reset",
            defaultSearchAliases: ["迁移助理", "抹掉所有内容和设置", "重置", "出厂设置", "migration", "erase", "reset"],
            iconSymbol: "arrow.uturn.backward",
            group: .generalAndSystem,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Transfer-Reset-Settings.extension"]
        ),
        SystemSettingPane(
            id: .startupDisk,
            titleKey: "启动磁盘",
            englishTitle: "Startup Disk",
            defaultSearchAliases: ["引导磁盘", "启动宗卷", "startup disk", "boot disk"],
            iconSymbol: "package",
            group: .generalAndSystem,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Startup-Disk-Settings.extension"]
        ),
        SystemSettingPane(
            id: .securityImprovements,
            titleKey: "后台安全改进",
            englishTitle: "Background Security Improvements",
            defaultSearchAliases: ["快速安全响应", "安全补丁", "rapid security response", "security improvements"],
            iconSymbol: "lock",
            group: .generalAndSystem,
            preferenceURLStrings: [
                "x-apple.systempreferences:com.apple.SecurityImprovements-Settings.extension",
                "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"
            ]
        ),
        SystemSettingPane(
            id: .deviceManagement,
            titleKey: "设备管理",
            englishTitle: "Device Management",
            defaultSearchAliases: ["描述文件", "配置描述文件", "mdm", "profiles", "configuration profiles"],
            iconSymbol: "gearshape",
            group: .generalAndSystem,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Profiles-Settings.extension"]
        ),

        // Appearance & Desktop
        SystemSettingPane(
            id: .appearance,
            titleKey: "外观",
            englishTitle: "Appearance",
            defaultSearchAliases: ["深色模式", "浅色模式", "强调色", "滚动条", "dark mode", "light mode", "accent color", "theme"],
            iconSymbol: "paintbrush",
            group: .appearanceAndDesktop,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Appearance-Settings.extension"]
        ),
        SystemSettingPane(
            id: .accessibility,
            titleKey: "辅助功能",
            englishTitle: "Accessibility",
            defaultSearchAliases: ["旁白", "缩放", "显示与文字大小", "指针控制", "voiceover", "zoom", "a11y"],
            iconSymbol: "person.crop.circle",
            group: .appearanceAndDesktop,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Accessibility-Settings.extension"]
        ),
        SystemSettingPane(
            id: .controlCenter,
            titleKey: "菜单栏",
            englishTitle: "Menu Bar",
            defaultSearchAliases: ["控制中心", "状态栏", "顶部菜单栏", "control center", "menu bar", "status bar"],
            iconSymbol: "line.2.horizontal",
            group: .appearanceAndDesktop,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.ControlCenter-Settings.extension"]
        ),
        SystemSettingPane(
            id: .desktopDock,
            titleKey: "桌面与程序坞",
            englishTitle: "Desktop & Dock",
            defaultSearchAliases: ["程序坞", "台前调度", "小组件", "触发角", "调度中心", "dock", "stage manager", "mission control", "hot corners", "widgets"],
            iconSymbol: "dock.rectangle",
            group: .appearanceAndDesktop,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Desktop-Settings.extension"]
        ),
        SystemSettingPane(
            id: .displays,
            titleKey: "显示器",
            englishTitle: "Displays",
            defaultSearchAliases: ["屏幕", "分辨率", "刷新率", "夜览", "原彩显示", "排列", "display", "resolution", "night shift", "true tone", "monitor"],
            iconSymbol: "display",
            group: .appearanceAndDesktop,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Displays-Settings.extension"]
        ),
        SystemSettingPane(
            id: .screenSaver,
            titleKey: "屏幕保护程序",
            englishTitle: "Screen Saver",
            defaultSearchAliases: ["屏保", "screensaver", "screen saver"],
            iconSymbol: "sparkles.tv",
            group: .appearanceAndDesktop,
            preferenceURLStrings: [
                "x-apple.systempreferences:com.apple.ScreenSaver-Settings.extension",
                "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension"
            ]
        ),
        SystemSettingPane(
            id: .siri,
            titleKey: "Apple 智能与 Siri",
            englishTitle: "Apple Intelligence & Siri",
            defaultSearchAliases: ["siri", "语音助手", "智能", "apple intelligence"],
            iconSymbol: "waveform",
            group: .appearanceAndDesktop,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Siri-Settings.extension"]
        ),
        SystemSettingPane(
            id: .spotlight,
            titleKey: "聚焦",
            englishTitle: "Spotlight",
            defaultSearchAliases: ["聚焦搜索", "系统索引", "spotlight", "search index"],
            iconSymbol: "magnifyingglass",
            group: .appearanceAndDesktop,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Spotlight-Settings.extension"]
        ),
        SystemSettingPane(
            id: .wallpaper,
            titleKey: "墙纸",
            englishTitle: "Wallpaper",
            defaultSearchAliases: ["壁纸", "桌面背景", "wallpaper", "background"],
            iconSymbol: "photo",
            group: .appearanceAndDesktop,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Wallpaper-Settings.extension"]
        ),

        // Notifications & Focus
        SystemSettingPane(
            id: .notifications,
            titleKey: "通知",
            englishTitle: "Notifications",
            defaultSearchAliases: ["提醒横幅", "通知中心", "角标", "notifications", "alerts", "banners"],
            iconSymbol: "message",
            group: .notificationsAndFocus,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Notifications-Settings.extension"]
        ),
        SystemSettingPane(
            id: .sound,
            titleKey: "声音",
            englishTitle: "Sound",
            defaultSearchAliases: ["音频", "音量", "扬声器", "麦克风", "输入输出", "sound", "audio", "volume", "microphone", "speaker"],
            iconSymbol: "headphones",
            group: .notificationsAndFocus,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Sound-Settings.extension"]
        ),
        SystemSettingPane(
            id: .focus,
            titleKey: "专注模式",
            englishTitle: "Focus",
            defaultSearchAliases: ["勿扰模式", "免打扰", "工作专注", "睡眠专注", "focus", "do not disturb", "dnd"],
            iconSymbol: "moon.fill",
            group: .notificationsAndFocus,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Focus-Settings.extension"]
        ),
        SystemSettingPane(
            id: .screenTime,
            titleKey: "屏幕使用时间",
            englishTitle: "Screen Time",
            defaultSearchAliases: ["应用限额", "停用时间", "内容与隐私限制", "screen time", "app limits", "downtime"],
            iconSymbol: "gauge.with.dots.needle.67percent",
            group: .notificationsAndFocus,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Screen-Time-Settings.extension"]
        ),

        // Accounts & Privacy
        SystemSettingPane(
            id: .appleAccount,
            titleKey: "Apple 账户",
            englishTitle: "Apple Account",
            defaultSearchAliases: ["apple id", "账号", "登录与安全性", "媒体与购买项目"],
            iconSymbol: "person.crop.circle",
            group: .accountsAndPrivacy,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings"]
        ),
        SystemSettingPane(
            id: .icloud,
            titleKey: "iCloud",
            englishTitle: "iCloud",
            defaultSearchAliases: ["云盘", "icloud drive", "同步"],
            iconSymbol: "globe",
            group: .accountsAndPrivacy,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings:icloud"]
        ),
        SystemSettingPane(
            id: .family,
            titleKey: "家人共享",
            englishTitle: "Family",
            defaultSearchAliases: ["家庭共享", "家人", "family sharing"],
            iconSymbol: "person.crop.circle",
            group: .accountsAndPrivacy,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Family-Settings.extension"]
        ),
        SystemSettingPane(
            id: .internetAccounts,
            titleKey: "互联网账户",
            englishTitle: "Internet Accounts",
            defaultSearchAliases: ["邮箱账户", "日历账户", "google 账户", "exchange", "mail accounts", "internet accounts"],
            iconSymbol: "at",
            group: .accountsAndPrivacy,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension"]
        ),
        SystemSettingPane(
            id: .walletApplePay,
            titleKey: "钱包与 Apple Pay",
            englishTitle: "Wallet & Apple Pay",
            defaultSearchAliases: ["钱包", "银行卡", "支付", "wallet", "apple pay"],
            iconSymbol: "star",
            group: .accountsAndPrivacy,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.WalletSettingsExtension"]
        ),
        SystemSettingPane(
            id: .gameCenter,
            titleKey: "Game Center",
            englishTitle: "Game Center",
            defaultSearchAliases: ["游戏中心", "game center"],
            iconSymbol: "star",
            group: .accountsAndPrivacy,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Game-Center-Settings.extension"]
        ),
        SystemSettingPane(
            id: .lockScreen,
            titleKey: "锁定屏幕",
            englishTitle: "Lock Screen",
            defaultSearchAliases: ["锁屏", "密码要求", "关闭显示器时间", "lock screen"],
            iconSymbol: "lock",
            group: .accountsAndPrivacy,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension"]
        ),
        SystemSettingPane(
            id: .privacySecurity,
            titleKey: "隐私与安全性",
            englishTitle: "Privacy & Security",
            defaultSearchAliases: ["安全性与隐私", "文件保险箱", "定位服务", "权限管理", "privacy", "security", "filevault", "gatekeeper"],
            iconSymbol: "lock",
            group: .accountsAndPrivacy,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"]
        ),
        SystemSettingPane(
            id: .privacyAccessibility,
            titleKey: "隐私 › 辅助功能权限",
            englishTitle: "Privacy › Accessibility",
            defaultSearchAliases: ["辅助功能授权", "控制电脑权限", "accessibility permission", "tcc accessibility"],
            iconSymbol: "lock",
            group: .accountsAndPrivacy,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]
        ),
        SystemSettingPane(
            id: .privacyScreenRecording,
            titleKey: "隐私 › 屏幕与系统音频录制",
            englishTitle: "Privacy › Screen & System Audio Recording",
            defaultSearchAliases: ["屏幕录制权限", "录屏授权", "截屏权限", "screen recording permission"],
            iconSymbol: "lock",
            group: .accountsAndPrivacy,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"]
        ),
        SystemSettingPane(
            id: .privacyFullDiskAccess,
            titleKey: "隐私 › 完全磁盘访问权限",
            englishTitle: "Privacy › Full Disk Access",
            defaultSearchAliases: ["全盘访问", "磁盘权限", "full disk access", "fda"],
            iconSymbol: "lock",
            group: .accountsAndPrivacy,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"]
        ),
        SystemSettingPane(
            id: .privacyAutomation,
            titleKey: "隐私 › 自动化",
            englishTitle: "Privacy › Automation",
            defaultSearchAliases: ["applescript 权限", "自动化权限", "automation permission"],
            iconSymbol: "lock",
            group: .accountsAndPrivacy,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"]
        ),
        SystemSettingPane(
            id: .touchIDPassword,
            titleKey: "触控 ID 与密码",
            englishTitle: "Touch ID & Password",
            defaultSearchAliases: ["触控id与密码", "指纹", "登录密码", "apple watch 解锁", "touch id", "fingerprint", "password"],
            iconSymbol: "lock",
            group: .accountsAndPrivacy,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Touch-ID-Settings.extension"]
        ),
        SystemSettingPane(
            id: .usersGroups,
            titleKey: "用户与群组",
            englishTitle: "Users & Groups",
            defaultSearchAliases: ["账户管理", "管理员", "客人用户", "自动登录", "users", "groups", "accounts"],
            iconSymbol: "person.crop.circle",
            group: .accountsAndPrivacy,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Users-Groups-Settings.extension"]
        ),

        // Input & Peripherals
        SystemSettingPane(
            id: .keyboard,
            titleKey: "键盘",
            englishTitle: "Keyboard",
            defaultSearchAliases: ["输入法", "键盘快捷键", "听写", "文本替换", "修饰键", "keyboard", "input sources", "shortcuts", "dictation"],
            iconSymbol: "keyboard",
            group: .inputAndPeripherals,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Keyboard-Settings.extension"]
        ),
        SystemSettingPane(
            id: .trackpad,
            titleKey: "触控板",
            englishTitle: "Trackpad",
            defaultSearchAliases: ["触摸板", "轻点来点按", "手势", "自然滚动", "trackpad", "gestures"],
            iconSymbol: "hand.draw",
            group: .inputAndPeripherals,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Trackpad-Settings.extension"]
        ),
        SystemSettingPane(
            id: .mouse,
            titleKey: "鼠标",
            englishTitle: "Mouse",
            defaultSearchAliases: ["滚轮", "跟踪速度", "妙控鼠标", "mouse", "magic mouse"],
            iconSymbol: "cursor_3",
            group: .inputAndPeripherals,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Mouse-Settings.extension"]
        ),
        SystemSettingPane(
            id: .headphones,
            titleKey: "耳机",
            englishTitle: "Headphones",
            defaultSearchAliases: ["airpods", "蓝牙耳机", "空间音频", "降噪", "headphones"],
            iconSymbol: "headphones",
            group: .inputAndPeripherals,
            preferenceURLStrings: [
                "x-apple.systempreferences:com.apple.HeadphoneSettings",
                "x-apple.systempreferences:com.apple.BluetoothSettings"
            ]
        ),
        SystemSettingPane(
            id: .printersScanners,
            titleKey: "打印机与扫描仪",
            englishTitle: "Printers & Scanners",
            defaultSearchAliases: ["打印机", "扫描仪", "打印队列", "printer", "scanner", "print"],
            iconSymbol: "doc.text",
            group: .inputAndPeripherals,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Print-Scan-Settings.extension"]
        ),
        SystemSettingPane(
            id: .gameControllers,
            titleKey: "游戏手柄",
            englishTitle: "Game Controllers",
            defaultSearchAliases: ["手柄", "控制器", "xbox", "playstation", "gamepad", "controller"],
            iconSymbol: "star",
            group: .inputAndPeripherals,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.Game-Controller-Settings.extension"]
        ),
        SystemSettingPane(
            id: .cdsDVDs,
            titleKey: "CD 与 DVD",
            englishTitle: "CDs & DVDs",
            defaultSearchAliases: ["光盘", "光驱", "cd", "dvd", "optical drive"],
            iconSymbol: "package",
            group: .inputAndPeripherals,
            preferenceURLStrings: ["x-apple.systempreferences:com.apple.CD-DVD-Settings.extension"]
        ),
    ]

    private static let byID: [SystemSettingID: SystemSettingPane] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.id, $0) }
    )

    public static func pane(for id: SystemSettingID) -> SystemSettingPane {
        byID[id]!
    }

    public static func pane(rawValue: String) -> SystemSettingPane? {
        guard let id = SystemSettingID(rawValue: rawValue) else { return nil }
        return byID[id]
    }

    public static func grouped(_ panes: [SystemSettingPane] = all) -> [(group: SystemSettingGroup, panes: [SystemSettingPane])] {
        SystemSettingGroup.allCases.compactMap { group in
            let items = panes.filter { $0.group == group }
            return items.isEmpty ? nil : (group, items)
        }
    }
}

public struct SystemSettingMatch: Equatable, Sendable {
    public let pane: SystemSettingPane
    public let score: Double
    public let isExactAlias: Bool

    public init(pane: SystemSettingPane, score: Double, isExactAlias: Bool) {
        self.pane = pane
        self.score = score
        self.isExactAlias = isExactAlias
    }
}

/// Pre-tokenized matcher for macOS System Settings panes across Chinese, localized titles, English, Pinyin, and custom aliases.
public struct SystemSettingMatcher: Sendable {
    private struct PreparedItem: Sendable {
        let pane: SystemSettingPane
        let localizedTitle: String
        let rawPinyin: PinyinCandidate?
        let localizedPinyin: PinyinCandidate?
        let aliasPinyins: [PinyinCandidate]
    }

    private let discoveryTokens: Set<String>
    private let items: [PreparedItem]

    public init(
        panes: [SystemSettingPane] = SystemSettingCatalog.all,
        discovery: Set<String> = SystemSettingCatalog.discoveryTokens,
        localize: (String) -> String = { $0 }
    ) {
        discoveryTokens = Set(discovery.map { $0.lowercased() })
        items = panes.map { pane in
            let localized = localize(pane.titleKey)
            return PreparedItem(
                pane: pane,
                localizedTitle: localized,
                rawPinyin: PinyinCandidate(pane.titleKey),
                localizedPinyin: localized == pane.titleKey ? nil : PinyinCandidate(localized),
                aliasPinyins: pane.defaultSearchAliases.compactMap { PinyinCandidate($0) }
            )
        }
    }

    public func match(
        query: String,
        disabledIDs: Set<SystemSettingID> = [],
        customAliases: [SystemSettingID: String] = [:]
    ) -> [SystemSettingMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let lowered = trimmed.lowercased()
        let pinyinQuery = PinyinMatcher.normalizeQuery(trimmed)
        let isDiscovery = discoveryTokens.contains(lowered)

        var exactMatches: [SystemSettingMatch] = []
        var fuzzyMatches: [SystemSettingMatch] = []

        for item in items {
            let pane = item.pane
            guard !disabledIDs.contains(pane.id) else { continue }
            let customAlias = customAliases[pane.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if !customAlias.isEmpty && customAlias.caseInsensitiveCompare(trimmed) == .orderedSame {
                exactMatches.append(SystemSettingMatch(pane: pane, score: 115, isExactAlias: true))
                continue
            }

            if pane.titleKey.caseInsensitiveCompare(trimmed) == .orderedSame
                || item.localizedTitle.caseInsensitiveCompare(trimmed) == .orderedSame
                || pane.englishTitle.caseInsensitiveCompare(trimmed) == .orderedSame {
                exactMatches.append(SystemSettingMatch(pane: pane, score: 108, isExactAlias: true))
                continue
            }

            if pane.defaultSearchAliases.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                exactMatches.append(SystemSettingMatch(pane: pane, score: 102, isExactAlias: true))
                continue
            }

            if !customAlias.isEmpty && customAlias.localizedStandardContains(trimmed) {
                fuzzyMatches.append(SystemSettingMatch(pane: pane, score: 92, isExactAlias: false))
                continue
            }

            if pane.titleKey.localizedStandardContains(trimmed)
                || item.localizedTitle.localizedStandardContains(trimmed)
                || pane.englishTitle.localizedStandardContains(trimmed)
                || pane.defaultSearchAliases.contains(where: { $0.localizedStandardContains(trimmed) }) {
                fuzzyMatches.append(SystemSettingMatch(pane: pane, score: 86, isExactAlias: false))
                continue
            }

            if let pinyinQuery {
                let pinyinMatched = (item.rawPinyin.map { PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: $0) } ?? false)
                    || (item.localizedPinyin.map { PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: $0) } ?? false)
                    || item.aliasPinyins.contains { PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: $0) }
                if pinyinMatched {
                    fuzzyMatches.append(SystemSettingMatch(pane: pane, score: 82, isExactAlias: false))
                    continue
                }
            }

            if isDiscovery {
                fuzzyMatches.append(SystemSettingMatch(pane: pane, score: 72, isExactAlias: false))
            }
        }

        exactMatches.sort { $0.score > $1.score }
        fuzzyMatches.sort { $0.score > $1.score }
        return exactMatches + fuzzyMatches
    }
}

extension ToolService {
    @MainActor
    @discardableResult
    public static func openSystemSetting(
        _ id: SystemSettingID,
        openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) -> Bool {
        let pane = SystemSettingCatalog.pane(for: id)
        for url in pane.preferenceURLs where openURL(url) {
            return true
        }
        return false
    }
}

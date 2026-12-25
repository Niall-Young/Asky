import CloudSync
import Foundation
import SwiftUI
import Theme

enum iCloudSyncDisplayState: Equatable {
    case disabled
    case entitlementUnavailable
    case permissionDenied(String)
    case accountUnavailable(String)
    case idle(lastSyncedAt: Date?, pendingCount: Int)
    case syncing
    case error(String)
}

struct iCloudSyncViewState: Equatable {
    var isEnabled: Bool
    var syncNotepad: Bool
    var syncSnippets: Bool
    var syncMemory: Bool
    var syncSettings: Bool
    var displayState: iCloudSyncDisplayState
    var backendKind: CloudSyncBackendKind
    var canEnable: Bool
}

struct iCloudSyncViewActions {
    var setEnabled: (Bool) -> Void
    var setSyncNotepad: (Bool) -> Void
    var setSyncSnippets: (Bool) -> Void
    var setSyncMemory: (Bool) -> Void
    var setSyncSettings: (Bool) -> Void
    var syncNow: () -> Void
    var openSystemPermissionSettings: () -> Void
    var openSystemICloudSettings: () -> Void
    var recheckAvailability: () -> Void
    var revealSyncFolderInFinder: () -> Void
}

struct iCloudSyncSettingsPage: View {
    @Bindable var app: AppModel

    var body: some View {
        SettingsPageScaffold(tab: .iCloudSync) {
            SettingsForm {
                iCloudSyncSettingsView(
                    state: app.cloudSync.viewState,
                    actions: app.cloudSync.viewActions,
                    router: app.settingsRouter
                )
            }
        }
        .task {
            await app.cloudSync.refreshAvailability()
        }
    }
}

struct iCloudSyncSettingsView: View {
    let state: iCloudSyncViewState
    let actions: iCloudSyncViewActions
    let router: SettingsRouter

    private static let lastSyncedFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    var body: some View {
        Section(L10n.text("iCloud 同步")) {
            Toggle(isOn: enabledBinding) {
                SettingsRowLabel(
                    title: L10n.text("开启 iCloud 同步"),
                    subtitle: masterSubtitle,
                    subtitleColor: masterSubtitleColor
                )
            }
            .toggleStyle(.settingsSwitch)
            .disabled(!state.canEnable)
            .accessibilityIdentifier("icloud-sync-enabled")
            .settingsHighlightTarget("icloud-sync", router: router)

            if case .permissionDenied = state.displayState {
                HStack(spacing: 12) {
                    SettingsRowLabel(
                        title: L10n.text("需要文件夹访问权限"),
                        subtitle: L10n.text("请在系统设置 › 隐私与安全性 › 文件与文件夹中允许 Asky 访问 iCloud 云盘"),
                        subtitleColor: .kWarning
                    )
                    Spacer(minLength: 12)
                    SettingsButton(
                        L10n.text("重新检测"),
                        systemImage: "arrow.clockwise",
                        action: actions.recheckAvailability
                    )
                    .accessibilityIdentifier("icloud-sync-recheck-permission")
                    SettingsButton(
                        L10n.text("打开系统权限设置"),
                        systemImage: "lock.open",
                        isProminent: true,
                        action: actions.openSystemPermissionSettings
                    )
                    .accessibilityIdentifier("icloud-sync-open-permission-settings")
                }
            }

            if case .accountUnavailable = state.displayState {
                HStack(spacing: 12) {
                    SettingsRowLabel(
                        title: L10n.text("未检测到 iCloud 云盘"),
                        subtitle: L10n.text("请在系统设置中登录 Apple 账户并开启 iCloud 云盘后再试"),
                        subtitleColor: .kWarning
                    )
                    Spacer(minLength: 12)
                    SettingsButton(
                        L10n.text("重新检测"),
                        systemImage: "arrow.clockwise",
                        action: actions.recheckAvailability
                    )
                    .accessibilityIdentifier("icloud-sync-recheck-account")
                    SettingsButton(
                        L10n.text("前往系统 iCloud 设置"),
                        systemImage: "icloud",
                        isProminent: true,
                        action: actions.openSystemICloudSettings
                    )
                    .accessibilityIdentifier("icloud-sync-open-icloud-settings")
                }
            }

            if state.canEnable && state.isEnabled {
                HStack(spacing: 12) {
                    SettingsRowLabel(
                        title: L10n.text("同步状态"),
                        subtitle: syncStatusSubtitle,
                        subtitleColor: syncStatusSubtitleColor
                    )
                    Spacer(minLength: 12)
                    if state.backendKind == .iCloudDrive {
                        SettingsButton(
                            L10n.text("在访达中查看同步数据"),
                            systemImage: "folder",
                            action: actions.revealSyncFolderInFinder
                        )
                        .accessibilityIdentifier("icloud-sync-reveal-finder")
                    }
                    SettingsButton(
                        L10n.text("立即同步"),
                        systemImage: "arrow.clockwise",
                        isLoading: isSyncing,
                        loadingTitle: L10n.text("正在同步"),
                        action: actions.syncNow
                    )
                    .disabled(!canTriggerManualSync)
                    .accessibilityIdentifier("icloud-sync-now")
                }

                Toggle(isOn: notepadBinding) {
                    SettingsRowLabel(
                        title: L10n.text("记事本与配图"),
                        subtitle: L10n.text("同步笔记正文与本地配图，并发编辑自动保留冲突副本")
                    )
                }
                .toggleStyle(.settingsSwitch)
                .accessibilityIdentifier("icloud-sync-notepad")

                Toggle(isOn: snippetsBinding) {
                    SettingsRowLabel(
                        title: L10n.text("文本片段"),
                        subtitle: L10n.text("同步片段内容、触发词与启用状态")
                    )
                }
                .toggleStyle(.settingsSwitch)
                .accessibilityIdentifier("icloud-sync-snippets")

                Toggle(isOn: memoryBinding) {
                    SettingsRowLabel(
                        title: L10n.text("AI 长期记忆与人设"),
                        subtitle: L10n.text("同步 SOUL.md、MEMORY.md 与主题文件，覆盖前自动本地备份")
                    )
                }
                .toggleStyle(.settingsSwitch)
                .accessibilityIdentifier("icloud-sync-memory")

                Toggle(isOn: settingsBinding) {
                    SettingsRowLabel(
                        title: L10n.text("通用设置与自定义模型供应商"),
                        subtitle: L10n.text("仅同步跨设备通用偏好与模型端点，不含本机路径与 API 密钥")
                    )
                }
                .toggleStyle(.settingsSwitch)
                .accessibilityIdentifier("icloud-sync-settings")
            }

            SettingsRowLabel(
                title: L10n.text("隐私与本机安全"),
                subtitle: L10n.text("API 密钥与 MCP 凭据仅保存在本机钥匙串，终端目录、索引文件夹、窗口位置、系统权限与剪贴板历史绝不上传 iCloud")
            )
            .accessibilityIdentifier("icloud-sync-privacy-note")
        }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { state.canEnable && state.isEnabled },
            set: { actions.setEnabled($0) }
        )
    }

    private var notepadBinding: Binding<Bool> {
        Binding(
            get: { state.syncNotepad },
            set: { actions.setSyncNotepad($0) }
        )
    }

    private var snippetsBinding: Binding<Bool> {
        Binding(
            get: { state.syncSnippets },
            set: { actions.setSyncSnippets($0) }
        )
    }

    private var memoryBinding: Binding<Bool> {
        Binding(
            get: { state.syncMemory },
            set: { actions.setSyncMemory($0) }
        )
    }

    private var settingsBinding: Binding<Bool> {
        Binding(
            get: { state.syncSettings },
            set: { actions.setSyncSettings($0) }
        )
    }

    private var isSyncing: Bool {
        if case .syncing = state.displayState { return true }
        return false
    }

    private var isUnavailable: Bool {
        switch state.displayState {
        case .accountUnavailable, .permissionDenied, .entitlementUnavailable:
            return true
        case .disabled, .idle, .syncing, .error:
            return false
        }
    }

    private var canTriggerManualSync: Bool {
        state.canEnable && state.isEnabled && !isSyncing && !isUnavailable
    }

    private var masterSubtitle: String {
        switch state.displayState {
        case .entitlementUnavailable:
            return L10n.text("当前构建未启用 iCloud 权限，无法开启云同步")
        case .permissionDenied:
            return L10n.text("需要授予 iCloud 云盘文件夹访问权限才能同步")
        case .accountUnavailable(let reason):
            return reason.isEmpty
                ? L10n.text("请先在系统设置中登录 Apple 账户并开启 iCloud 云盘")
                : reason
        case .disabled, .idle, .syncing, .error:
            return L10n.text("通过 iCloud 在多台 Mac 之间自动同步所选数据")
        }
    }

    private var masterSubtitleColor: ThemeColor {
        switch state.displayState {
        case .accountUnavailable, .permissionDenied:
            return .kWarning
        case .disabled, .entitlementUnavailable, .idle, .syncing, .error:
            return .kTextSubtlest
        }
    }

    private var syncStatusSubtitle: String {
        switch state.displayState {
        case .syncing:
            return L10n.text("正在与 iCloud 同步")
        case .idle(let lastSyncedAt, let pendingCount):
            if let lastSyncedAt {
                let isJustNow = abs(Date().timeIntervalSince(lastSyncedAt)) < 60
                if state.backendKind == .iCloudDrive {
                    if pendingCount > 0 {
                        let formatted = Self.lastSyncedFormatter.string(from: lastSyncedAt)
                        return L10n.format("已通过 iCloud 云盘启用同步 · 上次同步：%@ · %d 项待上传", formatted, pendingCount)
                    }
                    if isJustNow {
                        return L10n.text("已通过 iCloud 云盘启用同步 · 刚刚同步")
                    }
                    let formatted = Self.lastSyncedFormatter.string(from: lastSyncedAt)
                    return L10n.format("已通过 iCloud 云盘启用同步 · 上次同步：%@", formatted)
                }
                let formatted = Self.lastSyncedFormatter.string(from: lastSyncedAt)
                if pendingCount > 0 {
                    return L10n.format("上次同步：%@ · %d 项待上传", formatted, pendingCount)
                }
                return L10n.format("上次同步：%@", formatted)
            }
            if pendingCount > 0 {
                return L10n.format("%d 项变更等待同步", pendingCount)
            }
            return state.backendKind == .iCloudDrive
                ? L10n.text("已通过 iCloud 云盘启用同步 · 等待首次同步")
                : L10n.text("尚未同步")
        case .permissionDenied:
            return L10n.text("需要授予 iCloud 云盘文件夹访问权限才能同步")
        case .accountUnavailable(let reason):
            return reason.isEmpty
                ? L10n.text("请先在系统设置中登录 Apple 账户并开启 iCloud 云盘")
                : reason
        case .error(let message):
            return message.isEmpty
                ? L10n.text("同步遇到问题，请稍后重试")
                : L10n.format("同步暂停：%@", message)
        case .entitlementUnavailable:
            return L10n.text("当前构建未启用 iCloud 权限，无法开启云同步")
        case .disabled:
            return L10n.text("尚未同步")
        }
    }

    private var syncStatusSubtitleColor: ThemeColor {
        switch state.displayState {
        case .error:
            return .kTextNegative
        case .accountUnavailable, .permissionDenied:
            return .kWarning
        case .disabled, .entitlementUnavailable, .idle, .syncing:
            return .kTextSubtlest
        }
    }
}

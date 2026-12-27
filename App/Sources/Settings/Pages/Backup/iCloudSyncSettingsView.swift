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
            Toggle(L10n.text("启用 iCloud 同步"), isOn: enabledBinding)
                .toggleStyle(.settingsSwitch)
                .disabled(!state.canEnable)
                .accessibilityIdentifier("icloud-sync-enabled")
                .settingsHighlightTarget("icloud-sync", router: router)

            if case .idle(let lastSync?, let pending) = state.displayState {
                HStack(spacing: 12) {
                    syncMetric(L10n.text("上次同步"), value: Self.lastSyncedFormatter.string(from: lastSync))
                    if state.canEnable && state.isEnabled { syncActions }
                }
                if pending > 0 {
                    syncMetric(L10n.text("待上传"), value: L10n.format("%d 项", pending))
                }
            } else if let statusText {
                HStack(spacing: 12) {
                    Text(statusText)
                        .font(.system(size: 14))
                        .foregroundStyle(statusColor)
                    Spacer(minLength: 0)
                    if state.canEnable && state.isEnabled && !isUnavailable {
                        syncActions
                    }
                }
            }

            if case .permissionDenied = state.displayState {
                HStack(spacing: 10) {
                    Text(L10n.text("文件夹访问权限"))
                        .font(.system(size: 14))
                        .foregroundStyle(ThemeColor.kText)
                    Spacer(minLength: 12)
                    SettingsButton(
                        L10n.text("重新检测"),
                        systemImage: "arrow.clockwise",
                        action: actions.recheckAvailability
                    )
                    .accessibilityIdentifier("icloud-sync-recheck-permission")
                    SettingsButton(
                        L10n.text("打开权限设置"),
                        systemImage: "lock",
                        isProminent: true,
                        action: actions.openSystemPermissionSettings
                    )
                    .accessibilityIdentifier("icloud-sync-open-permission-settings")
                }
            }

            if case .accountUnavailable = state.displayState {
                HStack(spacing: 10) {
                    Text(L10n.text("iCloud 云盘"))
                        .font(.system(size: 14))
                        .foregroundStyle(ThemeColor.kText)
                    Spacer(minLength: 12)
                    SettingsButton(
                        L10n.text("重新检测"),
                        systemImage: "arrow.clockwise",
                        action: actions.recheckAvailability
                    )
                    .accessibilityIdentifier("icloud-sync-recheck-account")
                    SettingsButton(
                        L10n.text("打开 iCloud 设置"),
                        systemImage: "gearshape",
                        isProminent: true,
                        action: actions.openSystemICloudSettings
                    )
                    .accessibilityIdentifier("icloud-sync-open-icloud-settings")
                }
            }
        }

        if state.canEnable && state.isEnabled {
            Section(L10n.text("同步内容")) {
                syncToggle(L10n.text("记事本"), tab: .notepad, isOn: notepadBinding)
                    .accessibilityIdentifier("icloud-sync-notepad")

                syncToggle(L10n.text("文本片段"), tab: .snippets, isOn: snippetsBinding)
                    .accessibilityIdentifier("icloud-sync-snippets")

                syncToggle(L10n.text("AI 记忆"), tab: .agent, isOn: memoryBinding)
                    .accessibilityIdentifier("icloud-sync-memory")

                syncToggle(L10n.text("通用设置"), tab: .general, isOn: settingsBinding)
                    .accessibilityIdentifier("icloud-sync-settings")
            }
        }
    }

    private func syncToggle(_ title: String, tab: SettingsTab, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: SettingsMetrics.listIconSpacing) {
                SettingsSidebarIcon(tab: tab, size: SettingsMetrics.listIconSize)
                    .offset(y: 0.5)
                Text(title)
            }
        }
        .toggleStyle(.settingsSwitch)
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

    private var syncActions: some View {
        let syncTitle = isSyncing ? L10n.text("正在同步") : L10n.text("立即同步")
        return Group {
            if state.backendKind == .iCloudDrive {
                SettingsRowActions(
                    items: [
                        .action(L10n.text("打开目录"), icon: "folder", actions.revealSyncFolderInFinder),
                        .action(syncTitle, icon: "arrow.clockwise", disabled: isSyncing, actions.syncNow)
                    ],
                    rowTitle: L10n.text("iCloud 同步"),
                    alwaysUseMenu: true
                )
            } else {
                SettingsIconButton(systemImage: "arrow.clockwise", isLoading: isSyncing, action: actions.syncNow)
                    .help(syncTitle)
                    .accessibilityLabel(syncTitle)
                    .accessibilityIdentifier("icloud-sync-now")
            }
        }
        .settingsTrailingIcon()
    }

    private func syncMetric(_ label: String, value: String) -> some View {
        HStack(spacing: 12) {
            Text(label).foregroundStyle(ThemeColor.kTextSubtle)
            Spacer(minLength: 0)
            Text(value).foregroundStyle(ThemeColor.kText).multilineTextAlignment(.trailing)
        }
        .font(.system(size: 14))
        .accessibilityElement(children: .combine)
    }

    private var statusText: String? {
        switch state.displayState {
        case .entitlementUnavailable:
            return L10n.text("当前版本暂不支持 iCloud 同步")
        case .permissionDenied:
            return L10n.text("需要 iCloud 云盘访问权限")
        case .accountUnavailable:
            return L10n.text("请先在系统设置中开启 iCloud 云盘")
        case .disabled:
            return state.canEnable && state.isEnabled ? L10n.text("等待首次同步") : nil
        case .syncing:
            return L10n.text("正在同步")
        case .idle(_, let pendingCount):
            if pendingCount > 0 {
                return L10n.format("%d 项变更等待同步", pendingCount)
            }
            return L10n.text("等待首次同步")
        case .error:
            return L10n.text("同步失败，请稍后重试")
        }
    }

    private var statusColor: ThemeColor {
        switch state.displayState {
        case .error:
            return .kTextNegative
        case .accountUnavailable, .permissionDenied:
            return .kWarning
        case .disabled, .entitlementUnavailable, .idle, .syncing:
            return .kText
        }
    }
}

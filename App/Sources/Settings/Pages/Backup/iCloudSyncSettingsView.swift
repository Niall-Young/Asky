import CloudSync
import Foundation
import SwiftUI
import Theme

enum iCloudSyncDisplayState: Equatable {
    case disabled
    case entitlementUnavailable
    case permissionDenied(String)
    case accountUnavailable(String)
    case idle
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
    var lastSyncedAt: Date?
    var pendingCount: Int
    var recheckingAvailability = false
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
        SettingsSection(L10n.text("iCloud 同步")) {
            HStack(spacing: SettingsMetrics.rowSpacing) {
                Text(L10n.text("启用 iCloud 同步"))
                Spacer(minLength: 0)
                if !state.canEnable {
                    if recoveryActions.count == 1 || state.recheckingAvailability {
                        SettingsRefreshButton(title: L10n.text("重新检测"), isLoading: state.recheckingAvailability,
                                              action: actions.recheckAvailability)
                    } else {
                        SettingsRowActions(items: recoveryActions, rowTitle: L10n.text("iCloud 同步"))
                    }
                }
                Toggle(L10n.text("启用 iCloud 同步"), isOn: enabledBinding)
                    .labelsHidden()
                    .toggleStyle(.settingsSwitch(showsLabel: false))
                    .accessibilityIdentifier("icloud-sync-enabled")
            }
            .settingsHighlightTarget("icloud-sync", router: router)

            if state.isEnabled {
                HStack(spacing: SettingsMetrics.rowSpacing) {
                    Text(L10n.text("上次同步"))
                    Spacer(minLength: 0)
                    if state.pendingCount > 0 {
                        Text(L10n.format("%d 项变更等待同步", state.pendingCount))
                    }
                    if isSyncing {
                        SettingsStatusBadge(title: L10n.text("正在同步"))
                    } else {
                        Text(lastSync)
                    }
                    // The sync actions belong to the last-synced row, never beside the enable switch.
                    if state.canEnable {
                        syncActions.settingsTrailingIcon()
                    }
                }
                .font(.system(size: 14))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .lineLimit(1)
            }
        }

        if state.isEnabled {
            SettingsSection(L10n.text("同步内容")) {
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
        Binding(get: { state.isEnabled }, set: { actions.setEnabled($0) })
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

    private var lastSync: String {
        state.lastSyncedAt.map(Self.lastSyncedFormatter.string(from:)) ?? "—"
    }

    private var recoveryActions: [SettingsMoreMenuItem] {
        var items: [SettingsMoreMenuItem] = [
            .action(L10n.text("重新检测"), icon: "arrow.clockwise", actions.recheckAvailability)
        ]
        switch state.displayState {
        case .permissionDenied:
            items.append(.action(L10n.text("打开权限设置"), icon: "lock", actions.openSystemPermissionSettings))
        case .accountUnavailable:
            items.append(.action(L10n.text("打开 iCloud 设置"), icon: "gearshape", actions.openSystemICloudSettings))
        default: break
        }
        return items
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
                SettingsRefreshButton(title: syncTitle, isLoading: isSyncing, action: actions.syncNow)
                    .accessibilityIdentifier("icloud-sync-now")
            }
        }
    }
}

extension iCloudSyncDisplayState {
    @discardableResult
    @MainActor func reportFailure(to toast: SettingsToastModel, actions: iCloudSyncViewActions) -> Bool {
        switch self {
        case .permissionDenied:
            toast.show(L10n.text("需要 iCloud 云盘访问权限"), kind: .warning,
                       actionTitle: L10n.text("打开权限设置"), action: actions.openSystemPermissionSettings)
        case .accountUnavailable:
            toast.show(L10n.text("请先在系统设置中开启 iCloud 云盘"), kind: .warning,
                       actionTitle: L10n.text("打开 iCloud 设置"), action: actions.openSystemICloudSettings)
        case .entitlementUnavailable:
            toast.showError(L10n.text("当前版本暂不支持 iCloud 同步"))
        case .error:
            toast.showError(L10n.text("同步失败，请稍后重试"))
        case .disabled, .idle, .syncing:
            return false
        }
        return true
    }
}

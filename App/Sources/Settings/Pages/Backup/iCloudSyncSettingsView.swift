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
        ScrollViewReader { proxy in
            DSSettingsPageTemplate(tab: .iCloudSync) {
                iCloudSyncSettingsView(
                    state: app.cloudSync.viewState,
                    actions: app.cloudSync.viewActions,
                    router: app.settingsRouter
                )
            }
            .environment(\.settingsScrollProxy, proxy)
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

    var body: some View {
        let enable = L10n.text("启用 iCloud 同步")
        DSFormCardBlock {
            DSCell(title: enable) {
                DSSwitch(title: enable, isOn: enabledBinding)
                    .accessibilityIdentifier("icloud-sync-enabled")
            }
            .settingsHighlightTarget("icloud-sync", router: router)
        }

        if state.isEnabled || !state.canEnable {
            DSFormCardBlock(heading: L10n.text("同步操作")) {
                operationsRow
            }
        }

        if state.isEnabled {
            syncContent
        }
    }

    var operationsRow: some View {
        HStack(spacing: DSSpacing.sm) {
            if state.canEnable {
                DSLabel(L10n.text("上次同步")).dsTextStyle(.cellTitle).fixedSize()
                DSLastActivityTime(date: state.lastSyncedAt).dsGeometrySample("syncTime")
                Spacer(minLength: DSSpacing.none)
                if case .error = state.displayState { connectionStatus }
                syncActions
            } else {
                DSLabel(L10n.text("状态")).dsTextStyle(.cellTitle)
                Spacer(minLength: DSSpacing.none)
                connectionStatus
                if recoveryActions.count == 1 {
                    DSButton(title: L10n.text("重新检测"), style: .iconOnly, icon: "arrow.clockwise",
                             loading: state.recheckingAvailability, action: actions.recheckAvailability)
                } else {
                    SettingsRowActions(items: recoveryActions, rowTitle: L10n.text("iCloud 同步"))
                        .dsActivityOverlay(state.recheckingAvailability).disabled(state.recheckingAvailability)
                }
            }
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
        .frame(height: DSSizing.cellSingleHeight).dsRowBoundary()
    }

    private var syncContent: some View {
            DSFormCardBlock(heading: L10n.text("同步内容")) {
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

    private func syncToggle(_ title: String, tab: SettingsTab, isOn: Binding<Bool>) -> some View {
        HStack(spacing: DSSpacing.sm) {
            SettingsIconLabel(spacing: DSSpacing.sm) {
                SettingsSidebarIcon(tab: tab, size: DSSizing.cellIconSize)
                DSLabel(title).dsTextStyle(.cellTitle).settingsRowTitle()
            }
            Spacer(minLength: DSSpacing.none)
            DSSwitch(title: title, isOn: isOn)
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
        .frame(height: DSSizing.cellSingleHeight)
        .dsRowBoundary()
    }

    @ViewBuilder private var connectionStatus: some View {
        switch state.displayState {
        case .syncing:
            DSActivitySlot(busy: true)
        case .error:
            DSTag(title: L10n.text("失败"), tone: .danger).help(L10n.text("同步失败，请稍后重试"))
        case .permissionDenied:
            DSTag(title: L10n.text("未授权"), tone: .warning).help(L10n.text("需要 iCloud 云盘访问权限"))
        case .accountUnavailable:
            DSTag(title: L10n.text("未连接"), tone: .warning).help(L10n.text("请先在系统设置中开启 iCloud 云盘"))
        case .entitlementUnavailable:
            DSTag(title: L10n.text("不可用"), tone: .warning).help(L10n.text("当前版本暂不支持 iCloud 同步"))
        case .disabled, .idle:
            EmptyView()
        }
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
        HStack(spacing: DSSpacing.sm) {
            if state.backendKind == .iCloudDrive {
                DSButton(title: L10n.text("打开目录"), action: actions.revealSyncFolderInFinder)
            }
            DSButton(title: L10n.text("立即同步"), loading: isSyncing, busyTitle: L10n.text("正在同步"),
                     action: actions.syncNow)
                .dsGeometrySample("syncNow").accessibilityIdentifier("icloud-sync-now")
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

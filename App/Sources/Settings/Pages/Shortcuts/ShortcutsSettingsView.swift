import SwiftUI
import Theme
import ToolService

enum ShortcutScope: Int, CaseIterable {
    case global, local

    var title: String {
        switch self {
        case .global: L10n.text("全局快捷键")
        case .local: L10n.text("应用内快捷键")
        }
    }
}

struct ShortcutsSettingsView: View {
    @Bindable var app: AppModel

    private var coordinator: ShortcutCoordinator { app.shortcutCoordinator }

    private var boundWindowShortcutCount: Int {
        app.preferences.windowCommandHotKeys.count
    }

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.shortcuts.title)
        } content: {
            @Bindable var router = app.settingsRouter
            SettingsForm(slideIndex: router.shortcutScope.rawValue) {
                SettingsSegmentedControl(
                    selection: $router.shortcutScope,
                    options: ShortcutScope.allCases.map { ($0, $0.title) },
                    identifier: "shortcut-scope",
                    accessibilityLabel: SettingsTab.shortcuts.title
                )
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
            } content: {
                if router.shortcutScope == .global {
                    globalSection
                } else {
                    Section(NSLocalizedString("通用", comment: "")) {
                        localRows([.settings])
                    }

                    Section(NSLocalizedString("文件与应用", comment: "")) {
                        localRows([.reveal, .copyPath, .copyFile, .copyName, .fileInfo, .launcherPreview])
                    }

                    Section(NSLocalizedString("启动器", comment: "")) {
                        localRows([.askAI, .launcherMore, .copyCommandLink, .windowPreviousDisplay, .windowNextDisplay])
                    }

                    Section(NSLocalizedString("剪贴板历史", comment: "")) {
                        localRows([.clipboardCopy, .clipboardPasteKeepingOpen, .delete, .clipboardPreview, .clipboardMore])
                    }

                    Section(NSLocalizedString("快速预览", comment: "")) {
                        localRows(LocalShortcutAction.previewActions)
                    }

                    Section(L10n.text("快速操作", table: .quickActions)) {
                        localRows([.quickInsert, .quickCopy, .quickRetry, .quickCompare])
                    }

                    Section(NSLocalizedString("AI 对话", comment: "")) {
                        localRows([.closeChat])
                    }
                }
            }
        }
    }

    private var globalSection: some View {
        Section {
            ForEach(GlobalHotKeySlot.allCases) { slot in
                GlobalShortcutRow(app: app, slot: slot)
                    .settingsHighlightTarget("hotkey-global-\(slot.rawValue)", router: app.settingsRouter)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: SettingsMetrics.rowSpacing) {
                    Text(NSLocalizedString("搜索应用菜单", comment: ""))
                    Spacer(minLength: 12)
                    HotKeyRecorder(
                        label: app.preferences.menuSearchHotKey?.label ?? "",
                        allowsPlainKey: false,
                        allowsDoubleTapModifier: true,
                        placeholder: NSLocalizedString("未设置", comment: ""),
                        onClear: { coordinator.clearMenuSearchHotKey() },
                        onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                        apply: { code, modifiers, label in
                            coordinator.applyMenuSearchHotKey(code: code, modifiers: modifiers, label: label)
                        }
                    )
                    .frame(width: SettingsMetrics.hotkeyRecorderWidth, height: SettingsMetrics.controlHeight)
                    SettingsButton(L10n.text("清除"), minimumWidth: SettingsShortcutRow.actionWidth) {
                        coordinator.clearMenuSearchHotKey()
                    }
                    .disabled(app.preferences.menuSearchHotKey == nil)
                }
                if !app.menuSearchHotKeyStatus.isEmpty,
                   app.menuSearchHotKeyStatus != NSLocalizedString("已注册", comment: "") {
                    Text(app.menuSearchHotKeyStatus)
                        .font(.system(size: SettingsMetrics.errorTextSize))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                }
            }
            .commandLinkMenu(app, .command, "menuItems")
            .settingsHighlightTarget("hotkey-global-menuSearch", router: app.settingsRouter)

            if app.systemPlugins.installed(.windows) {
                SettingsNavigationRow(
                    NSLocalizedString("分屏指令与快捷键", comment: ""),
                    value: app.systemPlugins.active(.windows)
                        ? String(format: NSLocalizedString("已设 %d 项", comment: ""), boundWindowShortcutCount)
                        : NSLocalizedString("已停用", comment: "")
                ) {
                    app.settingsRouter.extensionPath.append(.windowTilingCommands)
                }
            }
        }
    }

    private func localRows(_ actions: [LocalShortcutAction]) -> some View {
        ForEach(actions) { action in
            SettingsShortcutRow(
                title: NSLocalizedString(action.title, comment: ""),
                label: app.preferences.shortcut(action).label,
                allowsPlainKey: true,
                onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                apply: { code, modifiers, label in
                    coordinator.applyLocal(action, code: code, modifiers: modifiers, label: label)
                },
                reset: {
                    coordinator.resetLocal(action)
                }
            )
            .settingsHighlightTarget("hotkey-local-\(action.rawValue)", router: app.settingsRouter)
        }
    }
}

struct GlobalShortcutRow: View {
    @Bindable var app: AppModel
    let slot: GlobalHotKeySlot

    var body: some View {
        let coordinator = app.shortcutCoordinator
        SettingsShortcutRow(
            title: slot.localizedTitle,
            label: slot.shortcut(in: app.preferences).label,
            status: coordinator.status(for: slot),
            allowsDoubleTapModifier: true,
            onRecordingChange: { app.onHotKeyRecordingChange?($0) },
            apply: { code, modifiers, label in
                coordinator.applyGlobal(slot, code: code, modifiers: modifiers, label: label)
            },
            reset: {
                coordinator.resetGlobal(slot)
            }
        )
        .commandLinkMenu(app, url: URL(string: "asky://" + linkHost))
    }

    private var linkHost: String {
        switch slot {
        case .launcher: "search"
        case .windowSearch: "windows"
        case .clipboard: "clipboard"
        case .agent: "chat"
        }
    }
}

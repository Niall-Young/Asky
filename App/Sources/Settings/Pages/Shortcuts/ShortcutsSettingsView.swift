import SwiftUI
import Theme
import ToolService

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
            ScrollViewReader { proxy in
                SettingsForm {
                    Section(NSLocalizedString("全局快捷键", comment: "")) {
                        ForEach(GlobalHotKeySlot.allCases) { slot in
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
                            .settingsHighlightTarget("hotkey-global-\(slot.rawValue)", router: app.settingsRouter)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: SettingsMetrics.rowSpacing) {
                                SettingsRowLabel(
                                    title: NSLocalizedString("AI 快捷动作", comment: ""),
                                    subtitle: NSLocalizedString("对当前选中文本执行翻译、润色、纠错、总结或自定义提示词", comment: "")
                                )
                                Spacer(minLength: 12)
                                HotKeyRecorder(
                                    label: app.preferences.quickActionsHotKey?.label ?? "",
                                    allowsPlainKey: false,
                                    allowsDoubleTapModifier: true,
                                    placeholder: NSLocalizedString("未设置", comment: ""),
                                    onClear: { coordinator.clearQuickActionsHotKey() },
                                    onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                                    apply: { code, modifiers, label in
                                        coordinator.applyQuickActionsHotKey(code: code, modifiers: modifiers, label: label)
                                    }
                                )
                                .frame(width: SettingsMetrics.hotkeyRecorderWidth, height: SettingsMetrics.controlHeight)
                                SettingsButton(NSLocalizedString("清除", comment: "")) {
                                    coordinator.clearQuickActionsHotKey()
                                }
                                .disabled(app.preferences.quickActionsHotKey == nil)
                            }
                            if !app.quickActionsHotKeyStatus.isEmpty,
                               app.quickActionsHotKeyStatus != NSLocalizedString("已注册", comment: "") {
                                Text(app.quickActionsHotKeyStatus)
                                    .font(.system(size: SettingsMetrics.errorTextSize))
                                    .foregroundStyle(ThemeColor.kTextSubtlest)
                            }
                        }
                        .settingsHighlightTarget("hotkey-global-quickActions", router: app.settingsRouter)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: SettingsMetrics.rowSpacing) {
                                SettingsRowLabel(
                                    title: NSLocalizedString("搜索应用菜单", comment: ""),
                                    subtitle: NSLocalizedString("检索并触发当前前台应用的顶部菜单栏命令", comment: "")
                                )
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
                                SettingsButton(NSLocalizedString("清除", comment: "")) {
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
                        .settingsHighlightTarget("hotkey-global-menuSearch", router: app.settingsRouter)

                        SettingsNavigationRow(
                            NSLocalizedString("分屏指令与快捷键", comment: ""),
                            subtitle: NSLocalizedString("管理窗口分屏全局快捷键与快捷键预设", comment: ""),
                            value: app.preferences.windowManagementEnabled
                                ? String(format: NSLocalizedString("已设 %d 项", comment: ""), boundWindowShortcutCount)
                                : NSLocalizedString("已停用", comment: "")
                        ) {
                            app.settingsRouter.navigate(to: .extensionPath([.module(.windows), .windowTilingCommands]))
                        }
                    }

                    Section(NSLocalizedString("通用", comment: "")) {
                        localRows([.settings])
                    }

                    Section(NSLocalizedString("文件与应用", comment: "")) {
                        localRows([.reveal, .copyPath, .copyFile, .copyName, .fileInfo, .launcherPreview])
                    }

                    Section(NSLocalizedString("启动器", comment: "")) {
                        localRows([.askAI, .launcherMore, .windowPreviousDisplay, .windowNextDisplay])
                    }

                    Section(NSLocalizedString("剪贴板历史", comment: "")) {
                        localRows([.clipboardCopy, .clipboardPasteKeepingOpen, .delete, .clipboardPreview, .clipboardMore])
                    }

                    Section(NSLocalizedString("AI 对话", comment: "")) {
                        localRows([.closeChat])
                    }
                }
                .onChange(of: app.settingsRouter.highlightNonce) { _, _ in
                    if let target = app.settingsRouter.highlightTargetID {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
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

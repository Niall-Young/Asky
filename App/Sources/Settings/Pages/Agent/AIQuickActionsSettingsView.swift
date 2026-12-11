import AppKit
import SwiftUI
import Theme
import ToolService

/// Settings subpage managing AI Quick Actions global hotkey, fallback behavior, built-in toggles,
/// and full CRUD for custom quick actions.
struct AIQuickActionsSettingsSubpage: View {
    @Bindable var app: AppModel
    let onBack: () -> Void

    @State private var accessibilityState: PermissionState?
    @State private var editingAction: AIQuickAction?
    @State private var isAddingAction = false
    @Environment(\.colorScheme) private var scheme

    private var coordinator: ShortcutCoordinator { app.shortcutCoordinator }

    var body: some View {
        SettingsPageScaffold {
            SettingsSubpageHeader(title: NSLocalizedString("AI 快捷动作", comment: ""), onBack: onBack)
        } content: {
            SettingsForm {
                Section(NSLocalizedString("触发与选区读取", comment: "")) {
                    HStack(spacing: SettingsMetrics.rowSpacing) {
                        SettingsRowLabel(
                            title: NSLocalizedString("全局快捷键", comment: ""),
                            subtitle: NSLocalizedString("在任意应用中选中文字后唤起 AI 快捷动作面板（默认关闭）", comment: "")
                        )
                        Spacer(minLength: 12)
                        HotKeyRecorder(
                            label: app.preferences.aiQuickActionsHotKey?.label ?? "",
                            allowsPlainKey: false,
                            allowsDoubleTapModifier: true,
                            placeholder: NSLocalizedString("未设置", comment: ""),
                            onClear: {
                                coordinator.clearAIQuickActionsHotKey()
                                app.settingsToast.showSuccess(NSLocalizedString("已清除快捷键", comment: ""))
                            },
                            onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                            apply: { code, modifiers, label in
                                coordinator.applyAIQuickActionsHotKey(code: code, modifiers: modifiers, label: label)
                            }
                        )
                        if app.preferences.aiQuickActionsHotKey != nil {
                            SettingsButton(NSLocalizedString("清除", comment: "")) {
                                coordinator.clearAIQuickActionsHotKey()
                                app.settingsToast.showSuccess(NSLocalizedString("已清除快捷键", comment: ""))
                            }
                        }
                    }

                    if !app.quickActionsHotKeyStatus.isEmpty,
                       app.quickActionsHotKeyStatus != NSLocalizedString("已注册", comment: "") {
                        Text(app.quickActionsHotKeyStatus)
                            .font(.system(size: SettingsMetrics.errorTextSize))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                    }

                    Toggle(isOn: $app.preferences.aiQuickActionsAllowClipboardFallback) {
                        SettingsRowLabel(
                            title: NSLocalizedString("允许临时复制回退读取选区", comment: ""),
                            subtitle: NSLocalizedString("辅助功能无法读取选中文字时，自动临时复制选区并在读取后立即恢复剪贴板，不写入剪贴板历史", comment: "")
                        )
                    }

                    if let state = accessibilityState, state != .authorized {
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            SettingsRowLabel(
                                title: NSLocalizedString("需要辅助功能权限", comment: ""),
                                subtitle: NSLocalizedString("授予后可自动读取其他应用的选中文本并在可编辑区域原位回填", comment: "")
                            )
                            Spacer(minLength: 12)
                            SettingsButton(NSLocalizedString("去授权", comment: "")) {
                                PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
                            }
                        }
                    }
                }

                Section(NSLocalizedString("内置快捷动作", comment: "")) {
                    ForEach(AIQuickActionCatalog.builtIn) { action in
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            Image(mingCute: AIQuickActionCatalog.sanitizedIcon(action.icon), size: 16)
                                .foregroundStyle(ThemeColor.kIconSubtle)
                                .frame(width: 24, height: 24)
                            SettingsRowLabel(
                                title: action.title,
                                subtitle: action.subtitle
                            )
                            Spacer(minLength: 12)
                            Toggle(action.title, isOn: Binding(
                                get: { !app.preferences.aiQuickActionsDisabledBuiltInIDs.contains(action.id) },
                                set: { enabled in
                                    if enabled {
                                        app.preferences.aiQuickActionsDisabledBuiltInIDs.remove(action.id)
                                    } else {
                                        app.preferences.aiQuickActionsDisabledBuiltInIDs.insert(action.id)
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.settingsSwitch(showsLabel: false))
                            .controlSize(.small)
                            .fixedSize()
                        }
                    }
                }

                Section {
                    HStack(spacing: SettingsMetrics.rowSpacing) {
                        SettingsRowLabel(
                            title: NSLocalizedString("自定义动作列表", comment: ""),
                            subtitle: NSLocalizedString("创建专属提示词模板，可在快捷动作面板中按关键词或拼音搜索触发", comment: "")
                        )
                        Spacer(minLength: 12)
                        SettingsButton(NSLocalizedString("新建动作", comment: "")) {
                            isAddingAction = true
                        }
                    }

                    if app.preferences.aiQuickActionsCustomActions.isEmpty {
                        Text(NSLocalizedString("暂无自定义快捷动作，点击右上角「新建动作」即可添加", comment: ""))
                            .font(.system(size: SettingsMetrics.rowSubtitleSize))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(app.preferences.aiQuickActionsCustomActions) { action in
                            customActionRow(action)
                        }
                    }
                } header: {
                    Text(NSLocalizedString("自定义快捷动作", comment: ""))
                }
            }
        }
        .task {
            accessibilityState = await SystemPermissions.state(.accessibility)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                accessibilityState = await SystemPermissions.state(.accessibility)
            }
        }
        .settingsDialog(isPresented: isAddingAction || editingAction != nil) {
            AIQuickActionEditorDialog(
                existing: editingAction,
                onSave: { saved in
                    upsertCustomAction(saved)
                    isAddingAction = false
                    editingAction = nil
                },
                onClose: {
                    isAddingAction = false
                    editingAction = nil
                }
            )
        }
    }

    private func customActionRow(_ action: AIQuickAction) -> some View {
        HStack(spacing: SettingsMetrics.rowSpacing) {
            Image(mingCute: AIQuickActionCatalog.sanitizedIcon(action.icon), size: 16)
                .foregroundStyle(SettingsPalette.brandTint(scheme))
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(action.title)
                        .font(.system(size: SettingsMetrics.rowTitleSize))
                        .foregroundStyle(ThemeColor.kText)
                        .lineLimit(1)
                    if !action.keywords.isEmpty {
                        Text(AIQuickActionCatalog.formatKeywords(action.keywords))
                            .font(.system(size: 11.5))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .lineLimit(1)
                    }
                }
                Text(action.subtitle.isEmpty ? action.promptTemplate : action.subtitle)
                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            SettingsButton(NSLocalizedString("编辑", comment: "")) {
                editingAction = action
            }
            SettingsButton(NSLocalizedString("删除", comment: ""), role: .destructive) {
                deleteCustomAction(action.id)
            }
        }
    }

    private func upsertCustomAction(_ action: AIQuickAction) {
        var list = app.preferences.aiQuickActionsCustomActions
        if let index = list.firstIndex(where: { $0.id == action.id }) {
            list[index] = action
            app.preferences.aiQuickActionsCustomActions = list
            app.settingsToast.showSuccess(NSLocalizedString("已更新自定义动作", comment: ""))
        } else {
            list.append(action)
            app.preferences.aiQuickActionsCustomActions = list
            app.settingsToast.showSuccess(NSLocalizedString("已添加自定义动作", comment: ""))
        }
    }

    private func deleteCustomAction(_ id: String) {
        app.preferences.aiQuickActionsCustomActions.removeAll { $0.id == id }
        app.settingsToast.showSuccess(NSLocalizedString("已删除自定义动作", comment: ""))
    }
}

private struct AIQuickActionEditorDialog: View {
    let existing: AIQuickAction?
    let onSave: (AIQuickAction) -> Void
    let onClose: () -> Void

    @State private var title: String
    @State private var subtitle: String
    @State private var keywordsText: String
    @State private var icon: String
    @State private var promptTemplate: String
    @State private var validationError: String?
    @Environment(\.colorScheme) private var scheme

    init(existing: AIQuickAction?, onSave: @escaping (AIQuickAction) -> Void, onClose: @escaping () -> Void) {
        self.existing = existing
        self.onSave = onSave
        self.onClose = onClose
        _title = State(initialValue: existing?.title ?? "")
        _subtitle = State(initialValue: existing?.subtitle ?? "")
        _keywordsText = State(initialValue: existing.map { AIQuickActionCatalog.formatKeywords($0.keywords) } ?? "")
        _icon = State(initialValue: AIQuickActionCatalog.sanitizedIcon(existing?.icon ?? AIQuickActionCatalog.defaultIcon))
        _promptTemplate = State(initialValue: existing?.promptTemplate ?? "请根据以下内容进行处理：\n\n{{text}}")
    }

    var body: some View {
        SettingsDialogScaffold(
            title: existing == nil
                ? NSLocalizedString("新建 AI 快捷动作", comment: "")
                : NSLocalizedString("编辑 AI 快捷动作", comment: ""),
            width: 480,
            primaryTitle: NSLocalizedString("保存", comment: ""),
            primaryDisabled: AIQuickActionCatalog.validateCustomAction(title: title, promptTemplate: promptTemplate) != nil,
            primaryAction: submit,
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: onClose
        ) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("动作名称", comment: ""))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                    TextField(NSLocalizedString("例如：整理周报、提炼待办", comment: ""), text: $title)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("简短说明（可选）", comment: ""))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                    TextField(NSLocalizedString("显示在面板标题下方", comment: ""), text: $subtitle)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("搜索关键词（可选，逗号或空格分隔）", comment: ""))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                    TextField(NSLocalizedString("例如：weekly, zb, 周报", comment: ""), text: $keywordsText)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(NSLocalizedString("图标", comment: ""))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                    HStack(spacing: 8) {
                        ForEach(AIQuickActionCatalog.supportedIcons, id: \.symbol) { entry in
                            let selected = icon == entry.symbol
                            Button {
                                icon = entry.symbol
                            } label: {
                                Image(mingCute: entry.symbol, size: 15)
                                    .foregroundStyle(selected ? SettingsPalette.brandForeground(scheme) : ThemeColor.kIconSubtle.color(for: scheme))
                                    .frame(width: 30, height: 30)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(selected ? SettingsPalette.brandTint(scheme) : ThemeColor.kBackgroundNeutral.color(for: scheme))
                                    )
                            }
                            .buttonStyle(.pressless)
                            .help(entry.title)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(NSLocalizedString("提示词模板", comment: ""))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                        Spacer()
                        Text(NSLocalizedString("支持 {{text}} 占位符（留空则自动附加原文）", comment: ""))
                            .font(.system(size: 11))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                    }
                    TextEditor(text: $promptTemplate)
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeColor.kText)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .frame(height: 108)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(ThemeColor.kBackgroundNeutral)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(ThemeColor.kBorder, lineWidth: 0.75)
                        )
                }

                if let validationError {
                    Text(validationError)
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeColor.kTextNegative)
                }
            }
        }
    }

    private func submit() {
        if let error = AIQuickActionCatalog.validateCustomAction(title: title, promptTemplate: promptTemplate) {
            validationError = error
            return
        }
        let saved = AIQuickAction(
            id: existing?.id ?? UUID().uuidString,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            subtitle: subtitle.trimmingCharacters(in: .whitespacesAndNewlines),
            promptTemplate: promptTemplate.trimmingCharacters(in: .whitespacesAndNewlines),
            icon: icon,
            keywords: AIQuickActionCatalog.parseKeywords(keywordsText),
            isBuiltIn: false,
            isEnabled: true
        )
        onSave(saved)
    }
}

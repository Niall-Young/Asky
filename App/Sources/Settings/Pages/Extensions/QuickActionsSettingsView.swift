import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

/// Extension subpage for AI Quick Actions: global hotkey, fallback authorization, built-in toggles, and custom action CRUD.
struct QuickActionsSettingsView: View {
    @Bindable var app: AppModel
    let onBack: () -> Void

    @State private var accessibilityState: PermissionState?
    @State private var editorPresented = false
    @State private var editingAction: QuickActionDefinition?
    @Environment(\.colorScheme) private var scheme
    @Environment(SettingsToastModel.self) private var settingsToast: SettingsToastModel?

    private var enabled: Bool { app.preferences.quickActionsEnabled }
    private var coordinator: ShortcutCoordinator { app.shortcutCoordinator }

    var body: some View {
        SettingsPageScaffold {
            SettingsSubpageHeader(title: SettingsExtensionID.quickActions.title, onBack: onBack)
        } content: {
            SettingsForm {
                Section {
                    Toggle(isOn: $app.preferences.quickActionsEnabled) {
                        SettingsRowLabel(
                            title: NSLocalizedString("启用 AI 快捷动作", comment: ""),
                            subtitle: NSLocalizedString("选中任意应用中的文字后通过快捷键或启动器唤起面板，执行翻译、润色、总结或自定义提示词", comment: "")
                        )
                    }
                    .accessibilityIdentifier("quick-actions-enabled")

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            SettingsRowLabel(
                                title: NSLocalizedString("全局快捷键", comment: ""),
                                subtitle: NSLocalizedString("默认不占用快捷键，可按需录制组合键或双击修饰键", comment: "")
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
                    .disabled(!enabled)
                    .opacity(enabled ? 1 : 0.5)

                    Toggle(isOn: $app.preferences.quickActionsAllowClipboardFallback) {
                        SettingsRowLabel(
                            title: NSLocalizedString("允许临时复制回退读取选区", comment: ""),
                            subtitle: NSLocalizedString("辅助功能读不到选区时自动临时复制并立即恢复原剪贴板，不会污染剪贴板历史", comment: "")
                        )
                    }
                    .disabled(!enabled)
                    .opacity(enabled ? 1 : 0.5)

                    if enabled, let state = accessibilityState, state != .authorized {
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            SettingsRowLabel(
                                title: NSLocalizedString("读取选区与原位替换需要辅助功能权限", comment: ""),
                                subtitle: NSLocalizedString("未授权时仍可手动输入文字并复制结果", comment: "")
                            )
                            Spacer(minLength: 12)
                            SettingsButton(NSLocalizedString("去授权", comment: "")) {
                                PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
                            }
                        }
                    }

                    if enabled, !app.isModelConfigured {
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            SettingsRowLabel(
                                title: NSLocalizedString("尚未配置模型 API Key", comment: ""),
                                subtitle: NSLocalizedString("请先在模型配置中添加并启用可用模型", comment: "")
                            )
                            Spacer(minLength: 12)
                            SettingsButton(NSLocalizedString("前往模型配置", comment: "")) {
                                app.openSettings(.model)
                            }
                        }
                    }
                }

                Section(NSLocalizedString("内置快捷动作", comment: "")) {
                    ForEach(QuickActionCatalog.builtIn) { action in
                        HStack(spacing: 10) {
                            Toggle(NSLocalizedString(action.title, comment: ""), isOn: Binding(
                                get: { app.preferences.isBuiltInQuickActionEnabled(action.id) },
                                set: { isOn in
                                    if isOn {
                                        app.preferences.disabledBuiltInQuickActions.remove(action.id)
                                    } else {
                                        app.preferences.disabledBuiltInQuickActions.insert(action.id)
                                    }
                                }
                            ))
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                            .disabled(!enabled)

                            LauncherFunctionIcon(kind: .quickAction(action.sfSymbol))
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                                Text(NSLocalizedString(action.title, comment: ""))
                                    .lineLimit(1)
                                Text(action.keywords.prefix(4).joined(separator: " · "))
                                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                    .foregroundStyle(ThemeColor.kTextSubtle)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 12)
                        }
                    }
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)

                Section {
                    if app.preferences.customQuickActions.isEmpty {
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            SettingsRowLabel(
                                title: NSLocalizedString("暂无自定义快捷动作", comment: ""),
                                subtitle: NSLocalizedString("创建常用提示词模板，支持通过关键词和拼音快速检索", comment: "")
                            )
                            Spacer(minLength: 12)
                            SettingsButton(NSLocalizedString("新建动作", comment: ""), isProminent: true) {
                                editingAction = nil
                                editorPresented = true
                            }
                            .accessibilityIdentifier("quick-actions-add-button")
                        }
                    } else {
                        ForEach(app.preferences.customQuickActions) { action in
                            HStack(spacing: 10) {
                                LauncherFunctionIcon(kind: .quickAction(action.sfSymbol))
                                    .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                                    Text(action.title)
                                        .lineLimit(1)
                                    Text(customActionSubtitle(action))
                                        .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                        .foregroundStyle(ThemeColor.kTextSubtle)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 12)

                                SettingsButton(NSLocalizedString("编辑", comment: "")) {
                                    editingAction = action
                                    editorPresented = true
                                }
                                SettingsButton(NSLocalizedString("删除", comment: ""), role: .destructive) {
                                    deleteCustomAction(id: action.id)
                                }
                            }
                        }

                        HStack {
                            Spacer(minLength: 0)
                            SettingsButton(NSLocalizedString("新建动作", comment: "")) {
                                editingAction = nil
                                editorPresented = true
                            }
                            .accessibilityIdentifier("quick-actions-add-button")
                        }
                    }
                } header: {
                    Text(NSLocalizedString("自定义快捷动作", comment: ""))
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)
            }
        }
        .settingsDialog(isPresented: editorPresented) {
            QuickActionEditorDialog(
                initial: editingAction,
                onSave: { saved in
                    upsertCustomAction(saved)
                    editorPresented = false
                    settingsToast?.showSuccess(NSLocalizedString("已保存快捷动作", comment: ""))
                },
                close: { editorPresented = false }
            )
        }
        .task {
            await refreshAccessibility()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshAccessibility() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { await refreshAccessibility() }
        }
    }

    private func customActionSubtitle(_ action: QuickActionDefinition) -> String {
        if !action.keywords.isEmpty {
            return action.keywords.joined(separator: " · ")
        }
        return action.promptTemplate
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func upsertCustomAction(_ action: QuickActionDefinition) {
        if let index = app.preferences.customQuickActions.firstIndex(where: { $0.id == action.id }) {
            app.preferences.customQuickActions[index] = action
        } else {
            app.preferences.customQuickActions.append(action)
        }
    }

    private func deleteCustomAction(id: String) {
        app.preferences.customQuickActions.removeAll { $0.id == id }
        settingsToast?.showSuccess(NSLocalizedString("已删除快捷动作", comment: ""))
    }

    private func refreshAccessibility() async {
        accessibilityState = await SystemPermissions.state(.accessibility)
    }
}

private struct QuickActionEditorDialog: View {
    let initial: QuickActionDefinition?
    let onSave: (QuickActionDefinition) -> Void
    let close: () -> Void

    @State private var title: String
    @State private var keywordsText: String
    @State private var sfSymbol: String
    @State private var promptTemplate: String
    @State private var errorMessage: String?
    @Environment(\.colorScheme) private var scheme

    init(initial: QuickActionDefinition?, onSave: @escaping (QuickActionDefinition) -> Void, close: @escaping () -> Void) {
        self.initial = initial
        self.onSave = onSave
        self.close = close
        _title = State(initialValue: initial?.title ?? "")
        _keywordsText = State(initialValue: initial?.keywords.joined(separator: ", ") ?? "")
        _sfSymbol = State(initialValue: initial?.sfSymbol ?? "sparkles")
        _promptTemplate = State(initialValue: initial?.promptTemplate ?? "")
    }

    private var isValid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !promptTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        SettingsDialogScaffold(
            title: NSLocalizedString(initial == nil ? "新建快捷动作" : "编辑快捷动作", comment: ""),
            width: SettingsMetrics.dialogWidthStandard,
            primaryTitle: NSLocalizedString("保存", comment: ""),
            primaryDisabled: !isValid,
            primaryAction: commit,
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: close
        ) {
            VStack(alignment: .leading, spacing: 10) {
                SettingsDialogCard {
                    SettingsDialogCardRow {
                        SettingsTextField(
                            NSLocalizedString("标题", comment: ""),
                            text: $title,
                            prompt: Text(NSLocalizedString("例如：转为正式邮件", comment: ""))
                        )
                    }
                    SettingsDialogCardDivider()
                    SettingsDialogCardRow {
                        SettingsTextField(
                            NSLocalizedString("关键词", comment: ""),
                            text: $keywordsText,
                            prompt: Text(NSLocalizedString("可选，逗号或空格分隔，如 email, 邮件", comment: ""))
                        )
                    }
                    SettingsDialogCardDivider()
                    SettingsDialogCardRow {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(NSLocalizedString("图标", comment: ""))
                                .font(.system(size: 13))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 6), count: 6), alignment: .leading, spacing: 6) {
                                ForEach(QuickActionIconCatalog.curatedSymbols, id: \.self) { symbol in
                                    Button {
                                        sfSymbol = symbol
                                    } label: {
                                        Image(systemName: symbol)
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundStyle(sfSymbol == symbol ? SettingsPalette.brandForeground(scheme) : ThemeColor.kIcon.color(for: scheme))
                                            .frame(width: 30, height: 30)
                                            .background(
                                                sfSymbol == symbol
                                                    ? SettingsPalette.brandTint(scheme)
                                                    : SolidWindowPalette.settingsButtonBackground(scheme),
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            )
                                    }
                                    .buttonStyle(.pressless)
                                    .accessibilityLabel(symbol)
                                }
                            }
                        }
                    }
                    SettingsDialogCardDivider()
                    SettingsDialogCardRow {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(NSLocalizedString("提示词模板", comment: ""))
                                    .font(.system(size: 13))
                                    .foregroundStyle(ThemeColor.kTextSubtle)
                                Spacer(minLength: 8)
                                Text("{{selection}}")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(ThemeColor.kTextSubtlest)
                            }
                            TextEditor(text: $promptTemplate)
                                .font(.system(size: 13))
                                .foregroundStyle(ThemeColor.kText)
                                .scrollContentBackground(.hidden)
                                .padding(8)
                                .frame(minHeight: 96, maxHeight: 140)
                                .background(
                                    SolidWindowPalette.settingsInputBackground(scheme),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(SettingsPalette.separator(scheme), lineWidth: 1)
                                )
                            Text(NSLocalizedString("可使用 {{selection}} 指定选中文本位置，未填写时将自动附加在末尾", comment: ""))
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                        }
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: SettingsMetrics.errorTextSize))
                        .foregroundStyle(ThemeColor.kTextNegative)
                }
            }
        }
        .labeledContentStyle(SettingsLabelStyle())
    }

    private func commit() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPrompt = promptTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !trimmedPrompt.isEmpty else {
            errorMessage = NSLocalizedString("请填写标题与提示词模板", comment: "")
            return
        }
        let keywords = QuickActionCatalog.parseKeywords(keywordsText)
        let action = QuickActionDefinition(
            id: initial?.id ?? UUID().uuidString,
            title: trimmedTitle,
            promptTemplate: trimmedPrompt,
            sfSymbol: sfSymbol,
            keywords: keywords,
            isBuiltIn: false
        )
        onSave(action)
    }
}

struct QuickActionsExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.quickActions
    let titleKey = "AI 快捷动作"
    let subtitleKey = "选中文本快速翻译、润色、纠错、总结与自定义提示词"
    let iconAsset = "Settings-quickActions"

    func hubSummary(app: AppModel, installedPluginCount: Int) -> String {
        guard app.preferences.quickActionsEnabled else { return L10n.text("已停用") }
        return L10n.format("已启用 %d 项", app.preferences.resolvedQuickActions.count)
    }

    func hubToggleBinding(app: AppModel) -> Binding<Bool>? {
        Binding(
            get: { app.preferences.quickActionsEnabled },
            set: { app.preferences.quickActionsEnabled = $0 }
        )
    }

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        let crumb = moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb)
        return app.preferences.resolvedQuickActions.map { action in
            SettingsSearchItem(
                id: "quick-action-\(action.id)",
                title: action.isBuiltIn ? L10n.text(action.title) : action.title,
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: [action.title] + action.keywords + ["AI", "快捷动作", "quick action"],
                destination: .extensionModule(.quickActions)
            )
        }
    }

    func makeRootView(app: AppModel, onBack: @escaping () -> Void) -> AnyView {
        AnyView(QuickActionsSettingsView(app: app, onBack: onBack))
    }
}

import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

// MARK: - Personalization Section (Preserves Prompt Style & Custom Instructions)

struct AgentAvatarSettingsRow: View {
    @Bindable var app: AppModel
    @State var picker: AgentAvatarPicker.Context?

    var body: some View {
        LabeledContent(NSLocalizedString("Asky 的伙伴", comment: "")) {
            HStack(spacing: 12) {
                Button { picker = .quickPick } label: {
                    AgentAvatarPortrait(avatar: app.agentAvatar, size: 32)
                        .contentShape(Circle())
                        .glassHoverFeedback(in: Circle())
                }
                .buttonStyle(.pressScale)
                .accessibilityLabel(NSLocalizedString("选择伙伴", comment: ""))
                .accessibilityValue(app.agentAvatar.title)
                .accessibilityIdentifier("settings-agent-avatar-select")
                .help(NSLocalizedString("选择伙伴", comment: ""))
                SettingsButton(NSLocalizedString("配置", comment: "")) { picker = .configure }
                    .accessibilityIdentifier("settings-agent-avatar-configure")
            }
        }
        .settingsHighlightTarget("agent-avatar", router: app.settingsRouter)
        .settingsDialog(isPresented: picker != nil) {
            if let picker {
                AgentAvatarPicker(selection: $app.agentAvatar, library: app.avatarLibrary, context: picker,
                                  close: { self.picker = nil })
                    .actionArrowCursor()
            }
        }
    }
}

struct AgentPersonalizationSection: View {
    @Bindable var app: AppModel
    @State private var draft = ""
    @State private var loadedDraft = false
    @State private var editorFocused = false
    @Environment(\.colorScheme) private var scheme

    private var savedInstructions: String {
        app.settings.agentPromptConfiguration.normalizedCustomInstructions ?? ""
    }

    private var normalizedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasUnsavedChanges: Bool {
        loadedDraft && normalizedDraft != savedInstructions
    }

    private var canClear: Bool {
        !draft.isEmpty || app.settings.hasCustomAgentInstructions
    }

    var body: some View {
        SettingsSection(NSLocalizedString("个性化", comment: "")) {
            AgentAvatarSettingsRow(app: app)
            LabeledContent(NSLocalizedString("回复风格", comment: "")) {
                SettingsChoice(selection: $app.settings.agentPromptStyle, options: [
                    (.friendly, NSLocalizedString("亲和", comment: "")),
                    (.rigorous, NSLocalizedString("严谨", comment: ""))
                ]).fixedSize()
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(NSLocalizedString("自定义提示词", comment: ""))
                SettingsMultilineTextEditor(
                    text: $draft,
                    isFocused: $editorFocused,
                    placeholder: NSLocalizedString("例如：叫我 Alex；技术问题优先给 Swift 示例；回答尽量简短", comment: ""),
                    accessibilityLabel: NSLocalizedString("自定义提示词", comment: ""),
                    accessibilityIdentifier: "agentCustomInstructionsEditor",
                    minHeight: 96
                )
                .fixedSize(horizontal: false, vertical: true)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .settingsInputChrome(scheme: scheme, focused: editorFocused, cornerRadius: 12)
                HStack(spacing: 12) {
                    if hasUnsavedChanges {
                        Text(NSLocalizedString("有未保存的更改", comment: ""))
                            .font(.system(size: 14))
                            .foregroundStyle(SettingsTextStyle.helper)
                    }
                    Spacer()
                    if canClear {
                        SettingsButton(NSLocalizedString("清空", comment: "")) {
                            clear()
                        }
                    }
                    if hasUnsavedChanges {
                        SettingsButton(NSLocalizedString("取消", comment: "")) {
                            draft = savedInstructions
                        }
                    }
                    SettingsButton(NSLocalizedString("保存", comment: "")) {
                        save()
                    }
                    .disabled(!hasUnsavedChanges)
                }
            }
            .settingsHighlightTarget("agent-instructions", router: app.settingsRouter)
            .onAppear {
                if !loadedDraft {
                    draft = savedInstructions
                    loadedDraft = true
                }
            }
            .onChange(of: app.settings.agentCustomInstructions) { _, _ in
                if !editorFocused {
                    draft = savedInstructions
                    loadedDraft = true
                }
            }
            if let legacyPrompt = app.settings.preservedLegacySystemPrompt {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(NSLocalizedString("旧版系统提示词", comment: ""))
                        Text(NSLocalizedString("不会自动生效，可复制后移除", comment: ""))
                            .font(.system(size: 14))
                            .foregroundStyle(SettingsTextStyle.helper)
                    }
                    SettingsScrollView {
                        Text(legacyPrompt)
                            .font(.system(size: 14))
                            .foregroundStyle(ThemeColor.kText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .accessibilityIdentifier("legacyAgentSystemPromptText")
                    }
                    .frame(minHeight: 44, maxHeight: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .settingsInputChrome(scheme: scheme, focused: false, cornerRadius: 12, hoverEnabled: false)
                    HStack(spacing: 12) {
                        Spacer()
                        SettingsButton(NSLocalizedString("移除旧文本", comment: "")) {
                            app.settings.agentSystemPrompt = nil
                            app.settingsToast.showSuccess(NSLocalizedString("已移除", comment: ""))
                        }
                        SettingsButton(NSLocalizedString("复制旧文本", comment: "")) {
                            if ClipboardAccess.copyText(legacyPrompt) {
                                app.settingsToast.showSuccess(NSLocalizedString("已复制", comment: ""))
                            }
                        }
                    }
                }
            }
        }
    }

    private func save() {
        guard hasUnsavedChanges else { return }
        let normalized = normalizedDraft
        app.settings.agentCustomInstructions = normalized.isEmpty ? nil : normalized
        draft = normalized
        app.settingsToast.showSuccess(NSLocalizedString("已保存", comment: ""))
    }

    private func clear() {
        draft = ""
        loadedDraft = true
        app.settings.agentCustomInstructions = nil
        app.settingsToast.showSuccess(NSLocalizedString("已清空", comment: ""))
    }
}

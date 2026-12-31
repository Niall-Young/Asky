import AppKit
import Contracts
import SwiftUI
import ToolService

// MARK: - Personalization Section (Preserves Prompt Style & Custom Instructions)

struct AgentAvatarSettingsRow: View {
    @Bindable var app: AppModel
    @State var picker: AgentAvatarPicker.Context?

    var body: some View {
        DSCell(title: NSLocalizedString("Asky 的伙伴", comment: "")) {
            HStack(spacing: DSSpacing.md) {
                Button { picker = .quickPick } label: {
                    AgentAvatarPortrait(avatar: app.agentAvatar, size: DSSizing.headerButton)
                        .contentShape(DSRadius.shape(DSRadius.xxl))
                        .glassHoverFeedback(in: DSRadius.shape(DSRadius.xxl))
                }
                .buttonStyle(.pressScale)
                .accessibilityLabel(NSLocalizedString("选择伙伴", comment: ""))
                .accessibilityValue(app.agentAvatar.title)
                .accessibilityIdentifier("settings-agent-avatar-select")
                .help(NSLocalizedString("选择伙伴", comment: ""))
                DSButton(title: NSLocalizedString("配置", comment: "")) { picker = .configure }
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
    @State private var editorHovered = false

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
        DSFormCardBlock(heading: NSLocalizedString("个性化", comment: "")) {
            AgentAvatarSettingsRow(app: app)
            DSCell(title: NSLocalizedString("回复风格", comment: "")) {
                DSSelect(selection: $app.settings.agentPromptStyle, options: [
                    (.friendly, NSLocalizedString("亲和", comment: "")),
                    (.rigorous, NSLocalizedString("严谨", comment: ""))
                ]).fixedSize()
            }
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                DSLabel(NSLocalizedString("自定义提示词", comment: "")).dsTextStyle(.body)
                SettingsMultilineTextEditor(
                    text: $draft,
                    isFocused: $editorFocused,
                    placeholder: NSLocalizedString("例如：叫我 Alex；技术问题优先给 Swift 示例；回答尽量简短", comment: ""),
                    accessibilityLabel: NSLocalizedString("自定义提示词", comment: ""),
                    accessibilityIdentifier: "agentCustomInstructionsEditor",
                    usesDesignSystemBody: true, minHeight: DSSizing.multiline, verticalInset: DSSpacing.sm
                )
                .fixedSize(horizontal: false, vertical: true)
                .clipShape(DSRadius.shape(DSRadius.md))
                .fieldChrome(focused: editorFocused, hovered: editorHovered)
                .onHover { editorHovered = $0 }
                HStack(spacing: DSSpacing.md) {
                    if hasUnsavedChanges {
                        DSLabel(NSLocalizedString("有未保存的更改", comment: "")).dsTextStyle(.caption, color: DSColor.Text.secondary)
                    }
                    Spacer()
                    if canClear {
                        DSButton(title: NSLocalizedString("清空", comment: "")) {
                            clear()
                        }
                    }
                    if hasUnsavedChanges {
                        DSButton(title: NSLocalizedString("取消", comment: "")) {
                            draft = savedInstructions
                        }
                    }
                    DSButton(title: NSLocalizedString("保存", comment: "")) {
                        save()
                    }
                    .disabled(!hasUnsavedChanges)
                }
            }
            .padding(.horizontal, DSSpacing.cardRowHorizontalPadding).padding(.vertical, DSSpacing.md).dsRowBoundary()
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
                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                    VStack(alignment: .leading, spacing: DSSpacing.xs) {
                        DSLabel(NSLocalizedString("旧版系统提示词", comment: "")).dsTextStyle(.body)
                        DSLabel(NSLocalizedString("不会自动生效，可复制后移除", comment: "")).dsTextStyle(.caption, color: DSColor.Text.secondary)
                    }
                    SettingsScrollView {
                        DSLabel(legacyPrompt).dsTextStyle(.body)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .accessibilityIdentifier("legacyAgentSystemPromptText")
                    }
                    .frame(minHeight: 44, maxHeight: 120)
                    .clipShape(DSRadius.shape(DSRadius.md))
                    .fieldChrome(focused: false, hovered: false)
                    HStack(spacing: DSSpacing.md) {
                        Spacer()
                        DSButton(title: NSLocalizedString("移除旧文本", comment: "")) {
                            app.settings.agentSystemPrompt = nil
                            app.settingsToast.showSuccess(NSLocalizedString("已移除", comment: ""))
                        }
                        DSButton(title: NSLocalizedString("复制旧文本", comment: "")) {
                            if ClipboardAccess.copyText(legacyPrompt) {
                                app.settingsToast.showSuccess(NSLocalizedString("已复制", comment: ""))
                            }
                        }
                    }
                }
                .padding(.horizontal, DSSpacing.cardRowHorizontalPadding).padding(.vertical, DSSpacing.md).dsRowBoundary()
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

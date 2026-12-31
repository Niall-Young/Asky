import Adapters
import AgentHost
import Contracts
import SwiftUI
import ToolService

struct ModelProfileEditorDialog: View {
    #if DEBUG
    // Pre-fill an isolated, offline regression. Save still follows the real button action.
    @MainActor static var offlineFixture: (model: String, key: String)?
    #endif
    let app: AppModel
    let initialProfileID: String?
    let onSaved: (ModelProfile) -> Void
    let close: () -> Void

    @State private var draft = ModelConfigurationDraft(provider: "custom", baseURL: nil, model: nil)
    @State private var key = ""
    @State private var saving = false
    @State private var loaded = false

    private var savedProfile: ModelProfile? {
        guard let initialProfileID else { return nil }
        return app.modelProfileCatalog.profiles.first { $0.id == initialProfileID }
    }

    private var isNew: Bool { savedProfile == nil }

    var body: some View {
        DSSettingsDialogTemplate(
            title: NSLocalizedString(isNew ? "添加 API 供应商" : "编辑 API 供应商", comment: ""),
            width: SettingsMetrics.dialogWidthStandard,
            primaryTitle: L10n.text("保存"),
            primaryDisabled: saving || draft.model.isEmpty, primaryLoading: saving,
            primaryAction: { Task { await save() } },
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: { if !saving { close() } }
        ) {
            DSSectionCard {
                DSCell(title: L10n.text("供应商")) {
                    DSSelect(selection: Binding(get: { draft.provider }, set: { value in
                        draft.select(value)
                        key = ""
                    }), options: ModelProviderPreset.all.map { ($0.id, NSLocalizedString($0.name, comment: "")) } + [
                        ("custom", L10n.text("完全自定义"))
                    ])
                }
                let preset = ModelProviderPreset.find(draft.provider)
                modelRow(preset: preset)
                if let preset {
                    DSCell(title: L10n.text("API 地址")) {
                        DSLabel(preset.baseURL).dsTextStyle(.monoCode, color: DSColor.Text.secondary)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(preset.baseURL)
                    }
                } else {
                    ProviderAddressCell(title: L10n.text("API 地址"), text: Binding(
                        get: { draft.baseURL }, set: { draft.changeAddress($0) }
                    ), placeholder: "https://api.example.com/v1")
                }
                DSCell(title: L10n.text("思考强度")) {
                    if let resolvedEffort = effectiveReasoningEffort {
                        DSSelect(selection: Binding(
                            get: { resolvedEffort }, set: { draft.reasoningEffortRaw = $0.rawValue }
                        ), options: reasoningControl.supportedEfforts.map { ($0, $0.localizedTitle) })
                    } else {
                        DSLabel("—").dsTextStyle(.control, color: DSColor.Text.tertiary)
                    }
                }
                ProviderCredentialCell(title: L10n.text("API Key"), text: $key,
                                       placeholder: L10n.text(canReuseKey ? "已保存，留空不变" : "输入 API Key"))
            }
            .disabled(saving)
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            loadDraftFromSavedProfile()
            #if DEBUG
            if app.keychain.isIsolated, let fixture = Self.offlineFixture {
                draft.changeAddress("https://example.invalid/v1")
                draft.setModels([fixture.model])
                key = fixture.key
            }
            #endif
        }
    }

    private func modelRow(preset: ModelProviderPreset?) -> some View {
        let title = preset == nil ? L10n.text("模型名") : L10n.text("模型")
        return DSCell(title: title) {
            ModelPicker(title: title,
                        names: Binding(get: { draft.modelTags }, set: { draft.setModels($0) }),
                        preset: preset, load: fetchModels)
                .id(draft.baseURL)
        }
    }

    private func fetchModels() async throws -> [String] {
        let address = draft.baseURL
        var token = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty, let saved = savedProfile,
           draft.canReuseCredential(savedBaseURL: saved.configuration.baseURL.absoluteString) {
            token = try await app.readModelCredential(account: saved.configuration.credentialRef) ?? ""
        }
        try Task.checkCancellation()
        return try await ModelDiscovery.fetch(address: address, apiKey: token)
    }

    private var reasoningControl: ModelHTTPConnection.ReasoningControl {
        ModelHTTPConnection.reasoningControl(baseURL: draft.baseURL, model: draft.model)
    }

    private var effectiveReasoningEffort: ReasoningEffort? {
        reasoningControl.resolvedEffort(draft.reasoningEffortRaw.flatMap(ReasoningEffort.init(rawValue:)))
    }

    private func loadDraftFromSavedProfile() {
        if let saved = savedProfile {
            draft = ModelConfigurationDraft(
                provider: saved.provider,
                baseURL: saved.configuration.baseURL.absoluteString,
                model: saved.configuration.modelName,
                reasoningEffortRaw: saved.configuration.reasoningEffort?.rawValue,
                selectedModels: saved.selectedModels
            )
        } else {
            draft = ModelConfigurationDraft(provider: "custom", baseURL: nil, model: nil)
        }
    }

    private var canReuseKey: Bool {
        guard let saved = savedProfile else { return false }
        return draft.canReuseCredential(savedBaseURL: saved.configuration.baseURL.absoluteString)
            && app.keychain.contains(account: saved.configuration.credentialRef)
    }

    private func save() async {
        key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !saving else { return }
        saving = true
        defer { saving = false }
        let name = draft.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host, !host.isEmpty, (try? ModelHTTPConnection.endpoint(url.absoluteString)) != nil,
              !name.isEmpty else {
            app.settingsToast.showError(NSLocalizedString("请填写有效的 https 地址与模型名。", comment: ""))
            return
        }
        do {
            let targetID = savedProfile?.id ?? UUID().uuidString
            let willAffectActive = app.modelProfileCatalog.activeID == targetID || app.modelProfileCatalog.activeID == nil
            if willAffectActive, let agent = app.agent, await agent.state == .busy {
                app.settingsToast.showError(NSLocalizedString("请等待当前 AI 任务结束后保存模型设置。", comment: ""))
                return
            }
            let account = savedProfile?.configuration.credentialRef ?? ModelSettings.keyAccount(forProfileID: targetID)
            guard !key.isEmpty || canReuseKey else {
                app.settingsToast.showError(NSLocalizedString("请填写此服务商的 API Key；切换 API 地址后不能沿用原来的 Key。", comment: ""))
                return
            }
            if !key.isEmpty {
                try app.keychain.set(key, account: account)
                await app.credentialSession.remember(key, account: account)
            }
            let previous = savedProfile?.configuration
            let sameModel = previous?.baseURL == url && previous?.modelName == name && key.isEmpty
            let profile = ModelProfile(
                id: targetID,
                provider: draft.provider,
                configuration: ModelConfiguration(
                    baseURL: url,
                    modelName: name,
                    credentialRef: account,
                    capabilities: sameModel ? previous?.capabilities ?? .init() : .init(),
                    reasoningEffort: effectiveReasoningEffort
                ),
                selectedModels: draft.selectedModels
            )
            app.upsertModelProfile(profile, activateIfNone: true)
            if app.modelProfileCatalog.activeID == targetID {
                await app.agent?.shutdown()
            }
            onSaved(profile)
        } catch {
            app.settingsToast.showError(String(format: NSLocalizedString("钥匙串写入失败：%@", comment: ""), String(describing: error)))
        }
    }
}

/// Keep both host and route visible before editing. The native field still owns the full URL.
struct ProviderAddressCell: View {
    let title: String
    @Binding var text: String
    let placeholder: String
    @FocusState private var focused: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        DSCell(title: title) {
            let display = text.isEmpty ? placeholder : text
            TextField("", text: $text).accessibilityLabel(title)
                .labelsHidden().textFieldStyle(.plain).focusEffectDisabled().focused($focused)
                .font(Font(DSTypography.Token.control.font))
                .foregroundStyle(focused ? DSColor.Text.primary : DSColor.Border.none)
                .offset(y: DSTypography.editorOffset)
                .overlay(alignment: .leading) {
                    if !focused {
                        DSLabel(display).dsTextStyle(.control, color: text.isEmpty ? DSColor.Text.placeholder : DSColor.Text.primary)
                            .lineLimit(1).truncationMode(.middle).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, DSSpacing.sm)
                .frame(width: SettingsMetrics.standardInputWidth, height: DSSizing.formInputHeight)
                .fieldChrome(focused: focused, hovered: hovered && enabled).onHover { hovered = $0 }
        }
    }
}

struct ProviderCredentialCell: View {
    let title: String
    @Binding var text: String
    let placeholder: String
    @FocusState private var focused: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        DSCell(title: title) {
            SecureField(title, text: $text, prompt: Text(placeholder).foregroundColor(DSColor.Text.placeholder))
                .labelsHidden().textFieldStyle(.plain).focusEffectDisabled().focused($focused)
                .font(Font(DSTypography.Token.control.font)).foregroundStyle(DSColor.Text.primary)
                .offset(y: DSTypography.editorOffset).padding(.horizontal, DSSpacing.sm)
                .frame(width: SettingsMetrics.standardInputWidth, height: DSSizing.formInputHeight)
                .fieldChrome(focused: focused, hovered: hovered && enabled).onHover { hovered = $0 }
        }
    }
}

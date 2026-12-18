import Adapters
import AgentHost
import Contracts
import SwiftUI
import Theme
import ToolService

struct ModelProfileEditorDialog: View {
    let app: AppModel
    let initialProfileID: String?
    let onSaved: (ModelProfile) -> Void
    let close: () -> Void

    @State private var draft = ModelConfigurationDraft(provider: "custom", baseURL: nil, model: nil)
    @State private var key = ""
    @State private var message: String?
    @State private var saving = false
    @State private var loaded = false
    @State private var fetching = false
    @State private var selection: ModelSelection?
    @Environment(\.colorScheme) private var scheme
    @FocusState private var modelFocused: Bool

    private var savedProfile: ModelProfile? {
        guard let initialProfileID else { return nil }
        return app.modelProfileCatalog.profiles.first { $0.id == initialProfileID }
    }

    private var isNew: Bool { savedProfile == nil }

    var body: some View {
        Group {
            if let selection {
                ModelSelectionDialog(selection: selection, apply: { names in
                    draft.setModels(names)
                    self.selection = nil
                }, close: { self.selection = nil })
            } else {
                editor
            }
        }
        .task(id: fetching) {
            if fetching { await fetchModels() }
        }
    }

    private var editor: some View {
        SettingsDialogScaffold(
            title: NSLocalizedString(isNew ? "添加 API 供应商" : "编辑 API 供应商", comment: ""),
            width: SettingsMetrics.dialogWidthStandard,
            primaryTitle: NSLocalizedString(saving ? "保存中…" : "保存", comment: ""),
            primaryDisabled: saving || fetching,
            primaryAction: { Task { await save() } },
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: { if !saving { close() } }
        ) {
            VStack(alignment: .leading, spacing: 8) {
                SettingsDialogCard {
                    SettingsCardRow {
                        LabeledContent(NSLocalizedString("供应商", comment: "")) {
                            SettingsChoice(selection: Binding(get: { draft.provider }, set: { value in
                                draft.select(value)
                                key = ""
                                message = nil
                            }), options: ModelProviderPreset.all.map { ($0.id, NSLocalizedString($0.name, comment: "")) } + [
                                ("custom", NSLocalizedString("完全自定义", comment: ""))
                            ])
                        }
                    }
                    SettingsCardDivider()
                    if let preset = ModelProviderPreset.find(draft.provider) {
                        SettingsCardRow {
                            LabeledContent(NSLocalizedString("模型", comment: "")) {
                                HStack(spacing: 4) {
                                    let names = draft.selectedModels ?? preset.models
                                    SettingsChoice(selection: $draft.model, options: names.map { ($0, $0) },
                                                   searchable: names.count > 8)
                                    modelActions
                                }
                            }
                        }
                        SettingsCardDivider()
                        SettingsCardRow {
                            LabeledContent(NSLocalizedString("API 地址", comment: "")) {
                                Text(preset.baseURL)
                                    .font(.system(size: 13.5, design: .monospaced))
                                    .foregroundStyle(ThemeColor.kTextSubtle)
                                    .textSelection(.enabled)
                            }
                        }
                    } else {
                        SettingsCardRow {
                            SettingsTextField(NSLocalizedString("API 地址", comment: ""), text: Binding(
                                get: { draft.baseURL }, set: { draft.changeAddress($0) }
                            ), prompt: Text("https://api.example.com/v1"))
                        }
                        SettingsCardDivider()
                        SettingsCardRow {
                            LabeledContent(L10n.text("模型名")) {
                                HStack(spacing: 4) {
                                    TextField(L10n.text("模型名"), text: Binding(
                                        get: { draft.model }, set: { draft.editModel($0) }
                                    ))
                                    .labelsHidden()
                                    .textFieldStyle(.plain)
                                    .focused($modelFocused)
                                    .padding(.leading, 9)
                                    modelActions
                                }
                                .settingsInputSurface(scheme: scheme, focused: modelFocused, horizontalPadding: 3)
                                .frame(width: 260)
                            }
                        }
                    }
                    if let resolvedEffort = effectiveReasoningEffort {
                        SettingsCardDivider()
                        SettingsCardRow {
                            LabeledContent(NSLocalizedString("思考强度", comment: "")) {
                                SettingsChoice(
                                    selection: Binding(
                                        get: { resolvedEffort },
                                        set: { draft.reasoningEffortRaw = $0.rawValue }
                                    ),
                                    options: reasoningControl.supportedEfforts.map { ($0, $0.localizedTitle) }
                                )
                            }
                        }
                    }
                    SettingsCardDivider()
                    SettingsCardRow {
                        SettingsSecureField(
                            NSLocalizedString("API Key", comment: ""),
                            text: $key,
                            prompt: Text(NSLocalizedString(canReuseKey ? "已保存，留空不变" : "输入 API Key", comment: ""))
                        )
                    }
                }
                .disabled(saving || fetching)

                if let message {
                    Text(message)
                        .font(.system(size: SettingsMetrics.errorTextSize))
                        .foregroundStyle(ThemeColor.kTextNegative)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .labeledContentStyle(SettingsLabelStyle())
        .onAppear {
            guard !loaded else { return }
            loaded = true
            loadDraftFromSavedProfile()
        }
    }

    @ViewBuilder
    private var modelActions: some View {
        if let models = draft.modelsToSave, models.count > 1 {
            Button {
                selection = ModelSelection(available: [], selected: models)
            } label: {
                Text("+\(models.count - 1)").font(.callout).padding(4)
            }
            .buttonStyle(SettingsChoiceTriggerButtonStyle())
            .help(L10n.format("选择模型（已选 %d 个）", models.count))
        }
        SettingsIconButton(systemImage: "arrow.clockwise", isLoading: fetching) {
            message = nil
            fetching = true
        }
        .help(L10n.text("拉取模型"))
        .accessibilityLabel(L10n.text("拉取模型"))
    }

    private func fetchModels() async {
        defer { fetching = false }
        do {
            var token = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if token.isEmpty, let saved = savedProfile,
               draft.canReuseCredential(savedBaseURL: saved.configuration.baseURL.absoluteString) {
                token = try await app.readModelCredential(account: saved.configuration.credentialRef) ?? ""
            }
            try Task.checkCancellation()
            let models = try await ModelDiscovery.fetch(address: draft.baseURL, apiKey: token)
            try Task.checkCancellation()
            let preserve = savedProfile.map {
                draft.canReuseCredential(savedBaseURL: $0.configuration.baseURL.absoluteString)
            } ?? false
            let selected = draft.modelsToSave ?? (preserve || models.contains(draft.model) ? [draft.model] : [])
            selection = ModelSelection(available: models, selected: selected)
        } catch {
            if !Task.isCancelled {
                message = (error as? ModelDiscovery.Failure)?.errorDescription ?? L10n.text("拉取模型失败")
            }
        }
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
        message = nil
        key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        saving = true
        defer { saving = false }
        let name = draft.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host, !host.isEmpty, (try? ModelHTTPConnection.endpoint(url.absoluteString)) != nil,
              !name.isEmpty else {
            message = NSLocalizedString("请填写有效的 https 地址与模型名。", comment: "")
            return
        }
        do {
            let targetID = savedProfile?.id ?? UUID().uuidString
            let willAffectActive = app.modelProfileCatalog.activeID == targetID || app.modelProfileCatalog.activeID == nil
            if willAffectActive, let agent = app.agent, await agent.state == .busy {
                message = NSLocalizedString("请等待当前 AI 任务结束后保存模型设置。", comment: "")
                return
            }
            let account = savedProfile?.configuration.credentialRef ?? ModelSettings.keyAccount(forProfileID: targetID)
            guard !key.isEmpty || canReuseKey else {
                message = NSLocalizedString("请填写此服务商的 API Key；切换 API 地址后不能沿用原来的 Key。", comment: "")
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
                selectedModels: draft.modelsToSave
            )
            app.upsertModelProfile(profile, activateIfNone: true)
            if app.modelProfileCatalog.activeID == targetID {
                await app.agent?.shutdown()
            }
            onSaved(profile)
        } catch {
            message = String(format: NSLocalizedString("钥匙串写入失败：%@", comment: ""), String(describing: error))
        }
    }
}

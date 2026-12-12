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

    private var savedProfile: ModelProfile? {
        guard let initialProfileID else { return nil }
        return app.modelProfileCatalog.profiles.first { $0.id == initialProfileID }
    }

    private var isNew: Bool { savedProfile == nil }

    var body: some View {
        SettingsDialogScaffold(
            title: NSLocalizedString(isNew ? "添加 API 供应商" : "编辑 API 供应商", comment: ""),
            width: SettingsMetrics.dialogWidthStandard,
            primaryTitle: NSLocalizedString(saving ? "保存中…" : "保存", comment: ""),
            primaryDisabled: saving,
            primaryAction: { Task { await save() } },
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: { if !saving { close() } }
        ) {
            VStack(alignment: .leading, spacing: 8) {
                SettingsDialogCard {
                    SettingsDialogCardRow {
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
                    SettingsDialogCardDivider()
                    if let preset = ModelProviderPreset.find(draft.provider) {
                        SettingsDialogCardRow {
                            LabeledContent(NSLocalizedString("模型", comment: "")) {
                                SettingsChoice(selection: $draft.model, options: preset.models.map { ($0, $0) })
                            }
                        }
                        SettingsDialogCardDivider()
                        SettingsDialogCardRow {
                            LabeledContent(NSLocalizedString("API 地址", comment: "")) {
                                Text(preset.baseURL)
                                    .font(.system(size: 13.5, design: .monospaced))
                                    .foregroundStyle(ThemeColor.kTextSubtle)
                                    .textSelection(.enabled)
                            }
                        }
                    } else {
                        SettingsDialogCardRow {
                            SettingsTextField(NSLocalizedString("API 地址", comment: ""), text: $draft.baseURL, prompt: Text("https://api.example.com/v1"))
                        }
                        SettingsDialogCardDivider()
                        SettingsDialogCardRow {
                            SettingsTextField(NSLocalizedString("模型名", comment: ""), text: $draft.model)
                        }
                    }
                    if let resolvedEffort = effectiveReasoningEffort {
                        SettingsDialogCardDivider()
                        SettingsDialogCardRow {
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
                    SettingsDialogCardDivider()
                    SettingsDialogCardRow {
                        SettingsSecureField(
                            NSLocalizedString("API Key", comment: ""),
                            text: $key,
                            prompt: Text(NSLocalizedString(canReuseKey ? "已保存，留空不变" : "输入 API Key", comment: ""))
                        )
                    }
                }
                .disabled(saving)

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
                reasoningEffortRaw: saved.configuration.reasoningEffort?.rawValue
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
        guard let url = URL(string: draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host)),
              !draft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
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
            let profile = ModelProfile(
                id: targetID,
                provider: draft.provider,
                configuration: ModelConfiguration(
                    baseURL: url,
                    modelName: draft.model.trimmingCharacters(in: .whitespacesAndNewlines),
                    credentialRef: account,
                    capabilities: savedProfile?.configuration.capabilities ?? .init(),
                    reasoningEffort: effectiveReasoningEffort
                )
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

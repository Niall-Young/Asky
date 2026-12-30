import AgentHost
import Contracts
import SwiftUI
import Theme

private struct ModelProfileEditorTarget: Identifiable {
    let id = UUID()
    let profileID: String?
}

struct ModelSettingsView: View {
    @Bindable var app: AppModel
    @State private var editor: ModelProfileEditorTarget?
    @State private var pendingDelete: ModelProfile?
    @State private var checks: [String: UUID] = [:]

    private var catalog: ModelProfileCatalog {
        app.modelProfileCatalog
    }

    var body: some View {
        let catalog = app.modelProfileCatalog
        SettingsPageScaffold(tab: .model) {
            SettingsForm {
                SettingsSection(NSLocalizedString("本机 AI", comment: "")) {
                    ForEach(LocalAIProvider.allCases, id: \.self) { provider in
                        LocalAIProviderRow(app: app, provider: provider, result: $app.localCatalogs[provider])
                    }
                }
                .settingsHighlightTarget("model-local", router: app.settingsRouter)
                SettingsSection(NSLocalizedString("已配置供应商", comment: "")) {
                    SettingsListAddRow(identifier: "model-profile-add") {
                        editor = ModelProfileEditorTarget(profileID: nil)
                    }
                    .settingsHighlightTarget("model-config", router: app.settingsRouter)
                    .settingsDialog(isPresented: editor != nil) {
                        if let target = editor {
                            ModelProfileEditorDialog(
                                app: app,
                                initialProfileID: target.profileID,
                                onSaved: { saved in
                                    editor = nil
                                    app.settingsToast.showSuccess(NSLocalizedString("已保存", comment: ""))
                                    #if DEBUG
                                    if app.keychain.isIsolated, ModelProfileEditorDialog.offlineFixture != nil { return }
                                    #endif
                                    Task { await probeCapabilities(for: saved) }
                                },
                                close: { editor = nil }
                            )
                            .id(target.id)
                        }
                    }
                    .appDialog(
                        NSLocalizedString("删除此供应商配置？", comment: ""),
                        isPresented: Binding(
                            get: { pendingDelete != nil },
                            set: { if !$0 { pendingDelete = nil } }
                        ),
                        message: pendingDelete.map {
                            $0.configuration.localProvider != nil
                            ? $0.providerDisplayName + "\n" + $0.modelDisplayName
                            : String(
                                format: NSLocalizedString("将移除「%@」（%@）及其保存在钥匙串中的 API Key", comment: ""),
                                $0.configuration.modelName,
                                $0.providerDisplayName
                            )
                        } ?? "",
                        buttons: [
                            NSLocalizedString("删除", comment: ""),
                            NSLocalizedString("取消", comment: ""),
                        ]
                    ) { response in
                        let target = pendingDelete
                        pendingDelete = nil
                        if response == 0, let target {
                            Task { await deleteProfile(target) }
                        }
                    }
                    if catalog.profiles.isEmpty {
                        Text(NSLocalizedString("尚未配置供应商", comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    } else {
                        ForEach(catalog.profiles) { profile in
                            ModelProfileRow(
                                profile: profile,
                                checking: checks[profile.id] != nil,
                                onCheck: { Task { await probeCapabilities(for: profile, manual: true) } },
                                onEdit: { editor = ModelProfileEditorTarget(profileID: profile.id) },
                                onDelete: { pendingDelete = profile }
                            )
                        }
                    }
                }
            }
        }
    }

    private func deleteProfile(_ profile: ModelProfile) async {
        if catalog.activeID == profile.id, let agent = app.agent, await agent.state == .busy {
            app.settingsToast.showError(NSLocalizedString("请等待当前 AI 任务结束后删除当前模型", comment: ""))
            return
        }
        let result = app.deleteModelProfile(id: profile.id)
        if let ref = result.removedCredentialRef {
            await app.credentialSession.forget(account: ref)
        }
        if result.wasActive {
            await app.agent?.shutdown()
        }
        app.settingsToast.showSuccess(NSLocalizedString("已删除", comment: ""))
    }

    private func probeCapabilities(for profile: ModelProfile, manual: Bool = false) async {
        let token = UUID()
        func currentProfile() -> ModelProfile? {
            guard checks[profile.id] == token else { return nil }
            return catalog.profiles.first { $0.matchesModel(of: profile) }
        }
        guard catalog.profiles.contains(where: { $0.matchesModel(of: profile) }) else { return }
        guard !manual || checks[profile.id] == nil else { return }
        checks[profile.id] = token
        let name = profile.modelDisplayName
        let loading = manual ? app.settingsToast.showLoading(name + "\n" + L10n.text("检查中…")) : nil
        defer {
            if let loading { app.settingsToast.dismiss(id: loading) }
            if checks[profile.id] == token { checks[profile.id] = nil }
        }
        func showError(_ message: String) {
            if manual {
                app.settingsToast.showError(name + "\n" + message)
            } else if catalog.activeID == profile.id {
                app.settingsToast.showError(message)
            }
        }
        do {
            var updated: ModelProfile
            let failures: [String]
            if let provider = profile.configuration.localProvider {
                let result = try await LocalAICatalog.connect(provider)
                guard let current = currentProfile() else { return }
                app.localCatalogs[provider] = result
                guard let model = result.models.first(where: { $0.id == profile.configuration.modelName })
                else { throw LocalAIError.unavailable }
                updated = .local(provider, model: model, existing: current)
                failures = []
            } else {
                let account = profile.configuration.credentialRef
                let key: String?
                if manual {
                    key = try await app.readModelCredential(account: account)
                } else {
                    let store = app.keychain
                    key = try await Task.detached { try store.read(account: account, allowInteraction: false) }.value
                }
                guard currentProfile() != nil else { return }
                guard let key else {
                    showError(L10n.text("请先保存 API Key"))
                    return
                }
                let report = await ModelCapabilityCheck.run(
                    baseURL: profile.configuration.baseURL,
                    model: profile.configuration.modelName,
                    apiKey: key
                )
                guard let current = currentProfile() else { return }
                updated = current
                updated.configuration.capabilities = report.capabilities
                failures = report.failures
            }
            app.upsertModelProfile(updated, activateIfNone: false)
            if !failures.isEmpty {
                showError(Self.summarizeCapabilityFailures(failures))
            } else if manual {
                let result = Self.capabilityToast(for: name, capabilities: updated.configuration.capabilities)
                app.settingsToast.show(result.message, kind: result.kind)
            }
        } catch {
            if currentProfile() != nil { showError(error.localizedDescription) }
        }
    }

    static func capabilityToast(for name: String, capabilities: ModelCapabilities) -> StatusToast {
        let checks = [
            (L10n.text("文本"), capabilities.text),
            (L10n.text("工具调用"), capabilities.tools),
            (L10n.text("图像输入"), capabilities.image),
        ]
        let unsupported = checks.compactMap { $0.1 == .unavailable ? $0.0 : nil }
        let unchecked = checks.compactMap { $0.1 == .unknown ? $0.0 : nil }
        if unsupported.isEmpty && unchecked.isEmpty {
            return StatusToast(message: L10n.format("%@ 的三项能力均可用", name), kind: .success)
        }
        var message = name
        if !unsupported.isEmpty {
            message = L10n.format("%@ 不支持%@", name, ListFormatter.localizedString(byJoining: unsupported))
        }
        if !unchecked.isEmpty {
            message += "\n" + L10n.format("%@：%@", L10n.text("未检查"), ListFormatter.localizedString(byJoining: unchecked))
        }
        return StatusToast(message: message, kind: .warning)
    }

    private static func summarizeCapabilityFailures(_ failures: [String]) -> String {
        let stripped = failures.map { failure -> String in
            guard let range = failure.range(of: "：") else { return failure }
            return String(failure[range.upperBound...])
        }
        if let first = stripped.first, stripped.count > 1, stripped.allSatisfy({ $0 == first }) {
            return first
        }
        return failures.joined(separator: "\n")
    }
}

struct ModelProfileRow: View {
    let profile: ModelProfile
    let checking: Bool
    let onCheck: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var actions: [SettingsMoreMenuItem] {
        var items: [SettingsMoreMenuItem] = []
        if profile.configuration.localProvider == nil {
            items.append(.action(NSLocalizedString("编辑", comment: ""), icon: "edit-3", onEdit))
        }
        items.append(.action(L10n.text("检查模型能力"), icon: "arrow.clockwise", disabled: checking, onCheck))
        items.append(.divider)
        items.append(.action(NSLocalizedString("删除", comment: ""), icon: "trash", onDelete))
        return items
    }

    var body: some View {
        HStack(spacing: SettingsMetrics.listIconSpacing) {
            ModelProviderIcon(image: profile.providerIcon, size: SettingsMetrics.listIconSize)
                .foregroundStyle(ThemeColor.kIconSubtle)
            Text(profile.providerTitle).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            SettingsRowActions(items: actions, rowTitle: profile.providerTitle, alwaysUseMenu: true)
                .settingsTrailingIcon()
        }
        .frame(minHeight: SettingsMetrics.controlHeight)
    }
}

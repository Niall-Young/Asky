import AgentHost
import Contracts
import SwiftUI
import Theme

private struct ModelProfileEditorTarget: Identifiable {
    let id = UUID()
    let profileID: String?
}

struct ModelSettingsView: View {
    let app: AppModel
    @State private var editor: ModelProfileEditorTarget?
    @State private var pendingDelete: ModelProfile?
    @State private var localCatalogs: [LocalAIProvider: LocalAICatalog] = [:]
    @State private var checks: [String: UUID] = [:]

    private var catalog: ModelProfileCatalog {
        app.modelProfileCatalog
    }

    var body: some View {
        let catalog = app.modelProfileCatalog
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.model.title)
        } content: {
            SettingsForm {
                Section(NSLocalizedString("本机 AI", comment: "")) {
                    ForEach(LocalAIProvider.allCases, id: \.self) { provider in
                        LocalAIProviderRow(app: app, provider: provider, result: $localCatalogs[provider])
                    }
                }
                Section(NSLocalizedString("已配置供应商", comment: "")) {
                    if catalog.profiles.isEmpty {
                        Text(NSLocalizedString("尚未配置供应商", comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    } else {
                        ForEach(catalog.profiles) { profile in
                            ModelProfileRow(
                                profile: profile,
                                isSelected: profile.id == catalog.activeID,
                                names: catalog.modelNames(for: profile, localModels: localModels(for: profile)),
                                onSelect: { name in Task { await selectProfile(profile, modelName: name) } },
                                checking: checks[profile.id] != nil,
                                onCheck: { Task { await probeCapabilities(for: profile, manual: true) } },
                                onEdit: { editor = ModelProfileEditorTarget(profileID: profile.id) },
                                onDelete: { pendingDelete = profile }
                            )
                        }
                    }
                    HStack(spacing: 12) {
                        Spacer(minLength: 12)
                        SettingsButton(NSLocalizedString("添加 API 供应商", comment: ""), systemImage: "plus") {
                            editor = ModelProfileEditorTarget(profileID: nil)
                        }
                    }
                    .settingsDialog(isPresented: editor != nil) {
                        if let target = editor {
                            ModelProfileEditorDialog(
                                app: app,
                                initialProfileID: target.profileID,
                                onSaved: { saved in
                                    editor = nil
                                    app.settingsToast.showSuccess(NSLocalizedString("已保存", comment: ""))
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
                            ? $0.providerDisplayName + " · " + $0.configuration.modelName
                            : String(
                                format: NSLocalizedString("将移除「%@」（%@）及其保存在钥匙串中的 API Key", comment: ""),
                                $0.configuration.modelName,
                                $0.providerDisplayName
                            )
                        } ?? "",
                        buttons: [
                            NSLocalizedString("删除", comment: ""),
                            NSLocalizedString("取消", comment: ""),
                        ],
                        destructive: true
                    ) { response in
                        let target = pendingDelete
                        pendingDelete = nil
                        if response == 0, let target {
                            Task { await deleteProfile(target) }
                        }
                    }
                }
            }
        }
    }

    private func localModels(for profile: ModelProfile) -> [LocalAIModel] {
        guard let provider = profile.configuration.localProvider else { return [] }
        return localCatalogs[provider]?.models ?? []
    }

    private func selectProfile(_ profile: ModelProfile, modelName: String) async {
        let changingModel = profile.configuration.modelName != modelName
        guard changingModel || catalog.activeID != profile.id else { return }
        if let agent = app.agent, await agent.state == .busy {
            app.settingsToast.showError(NSLocalizedString("请等待当前 AI 任务结束后切换模型", comment: ""))
            return
        }
        var next = catalog
        guard let selected = next.switchModel(in: profile, to: modelName, localModels: localModels(for: profile)) else {
            app.settingsToast.showError(NSLocalizedString("部分模型不可用，请重新选择", comment: ""))
            return
        }
        if changingModel { checks[profile.id] = nil }
        app.modelProfileCatalog = next
        await app.agent?.shutdown()
        if changingModel, selected.configuration.localProvider == nil {
            await probeCapabilities(for: selected)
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
        let name = profile.configuration.modelName
        let loading = manual ? app.settingsToast.showLoading(name + " · " + L10n.text("检查中…")) : nil
        defer {
            if let loading { app.settingsToast.dismiss(id: loading) }
            if checks[profile.id] == token { checks[profile.id] = nil }
        }
        func showError(_ message: String) {
            if manual {
                app.settingsToast.showError(name + " · " + message)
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
                localCatalogs[provider] = result
                guard let model = result.models.first(where: { $0.id == profile.configuration.modelName })
                else { throw LocalAIError.unavailable }
                updated = .local(provider, model: model, existing: current)
                failures = []
            } else {
                let key = try await app.readModelCredential(account: profile.configuration.credentialRef)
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
            message += " · " + L10n.text("未检查") + " " + ListFormatter.localizedString(byJoining: unchecked)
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
    let isSelected: Bool
    let names: [String]
    let onSelect: (String) -> Void
    let checking: Bool
    let onCheck: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    @State private var customName: String?
    @FocusState private var nameFocused: Bool

    private var name: String { profile.configuration.modelName }
    private var providerTitle: String {
        if profile.configuration.localProvider == nil, profile.resolvedProviderID == "custom",
           let host = profile.configuration.baseURL.host { return host }
        return profile.providerDisplayName
    }
    private var trimmedName: String { (customName ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    private var actions: [SettingsMoreMenuItem] {
        var items: [SettingsMoreMenuItem] = []
        if profile.configuration.localProvider == nil {
            items.append(.action(NSLocalizedString("编辑", comment: ""), icon: "edit-3", onEdit))
        }
        items.append(.action(L10n.text("检查模型能力"), icon: "arrow.clockwise", disabled: checking, onCheck))
        items.append(.action(NSLocalizedString("删除", comment: ""), icon: "trash", destructive: true, onDelete))
        return items
    }

    var body: some View {
        let label = "\(providerTitle) · \(name)"
        HStack(spacing: 4) {
            Button { onSelect(name) } label: {
                HStack(spacing: SettingsMetrics.rowSpacing) {
                    radioIndicator
                    ModelProviderIcon(image: profile.providerIcon)
                }
                .frame(height: SettingsMetrics.controlHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)
            .help(providerTitle)
            .accessibilityLabel(label)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            modelControl
                .help(label)
                .onChange(of: name) { _, _ in customName = nil }

            Spacer(minLength: 0)
                .frame(height: SettingsMetrics.controlHeight)
                .contentShape(Rectangle())
                .onTapGesture { onSelect(name) }
                .accessibilityHidden(true)

            SettingsRowActions(items: actions, rowTitle: label, alwaysUseMenu: true)
                .settingsTrailingIcon()
        }
    }

    @ViewBuilder
    private var modelControl: some View {
        if names.count > 1 {
            SettingsChoice(
                selection: Binding(get: { name }, set: { onSelect($0) }),
                options: names.map { ($0, $0) },
                searchable: names.count > 8
            )
            .accessibilityLabel(NSLocalizedString("模型", comment: ""))
        } else if profile.configuration.localProvider != nil {
            Button { onSelect(name) } label: {
                Text(name).lineLimit(1).padding(.horizontal, 8)
                    .frame(height: SettingsMetrics.controlHeight)
            }
            .buttonStyle(.pressless)
        } else if let binding = Binding($customName) {
            HStack(spacing: 4) {
                TextField(NSLocalizedString("模型名", comment: ""), text: binding)
                    .textFieldStyle(.plain)
                    .focused($nameFocused)
                    .settingsInputSurface(scheme: scheme, focused: nameFocused)
                    .onAppear { nameFocused = true }
                    .onSubmit { commitName() }
                    .onExitCommand { customName = nil }
                SettingsIconButton(systemImage: "checkmark", action: commitName)
                    .disabled(trimmedName.isEmpty)
                    .accessibilityLabel(NSLocalizedString("保存", comment: ""))
                SettingsIconButton(systemImage: "xmark") { customName = nil }
                    .accessibilityLabel(NSLocalizedString("取消", comment: ""))
            }
        } else {
            Button { customName = name } label: {
                Text(name)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(height: SettingsMetrics.controlHeight)
            }
            .buttonStyle(SettingsChoiceTriggerButtonStyle())
            .accessibilityLabel(NSLocalizedString("模型名", comment: ""))
            .accessibilityValue(name)
        }
    }

    private func commitName() {
        guard !trimmedName.isEmpty else { return }
        onSelect(trimmedName)
        customName = nil
    }

    private var radioIndicator: some View {
        Circle()
            .strokeBorder(SolidWindowPalette.inputBorder(scheme, contrast: contrast), lineWidth: 1)
            .frame(width: 16, height: 16)
            .overlay {
                if isSelected {
                    Circle().fill(ThemeColor.kText).frame(width: 8, height: 8)
                }
            }
            .accessibilityHidden(true)
    }
}

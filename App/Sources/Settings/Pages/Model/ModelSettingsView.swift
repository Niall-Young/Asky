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
    @State private var checkedActive = false
    @State private var activeCheckFailed = false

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
                    .task(id: checkedActive) {
                        guard checkedActive else { return }
                        do { try await Task.sleep(for: .milliseconds(1500)); checkedActive = false }
                        catch { }
                    }
                    .onChange(of: [catalog.activeID, catalog.activeProfile?.configuration.modelName]) { _, _ in
                        activeCheckFailed = false
                        checkedActive = false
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

                if let active = catalog.activeProfile {
                    let checkingActive = checks[active.id] != nil
                    let capabilities = active.configuration.capabilities
                    Section(NSLocalizedString("模型能力", comment: "")) {
                        LabeledContent(NSLocalizedString("文本", comment: ""), value: modelCapabilityLabel(capabilities.text, checkFailed: activeCheckFailed))
                        LabeledContent(NSLocalizedString("工具调用", comment: ""), value: modelCapabilityLabel(capabilities.tools, checkFailed: activeCheckFailed))
                        LabeledContent(NSLocalizedString("图像输入", comment: ""), value: modelCapabilityLabel(capabilities.image, checkFailed: activeCheckFailed))
                        HStack {
                            Text(active.configuration.modelName)
                                .font(.system(size: SettingsMetrics.rowTitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .lineLimit(1)
                            Spacer()
                            SettingsButton(
                                NSLocalizedString("重新检查", comment: ""),
                                isLoading: checkingActive,
                                isComplete: checkedActive,
                                loadingTitle: NSLocalizedString("检查中…", comment: "")
                            ) {
                                Task { await probeCapabilities(for: active, announceSuccess: true) }
                            }
                            .disabled(checkingActive || checkedActive)
                            .accessibilityLabel(NSLocalizedString(checkingActive ? "检查中…" : checkedActive ? "检查完成" : "重新检查", comment: ""))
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

    private func probeCapabilities(for profile: ModelProfile, announceSuccess: Bool = false) async {
        let token = UUID()
        func currentProfile() -> ModelProfile? {
            guard checks[profile.id] == token else { return nil }
            return catalog.profiles.first { $0.matchesModel(of: profile) }
        }
        guard catalog.profiles.contains(where: { $0.matchesModel(of: profile) }) else { return }
        if catalog.activeID == profile.id { checkedActive = false }
        checks[profile.id] = token
        defer { if checks[profile.id] == token { checks[profile.id] = nil } }
        do {
            let failures: [String]
            if let provider = profile.configuration.localProvider {
                let result = try await LocalAICatalog.connect(provider)
                guard let current = currentProfile() else { return }
                localCatalogs[provider] = result
                guard let model = result.models.first(where: { $0.id == profile.configuration.modelName })
                else { throw LocalAIError.unavailable }
                app.upsertModelProfile(.local(provider, model: model, existing: current), activateIfNone: false)
                failures = []
            } else {
                let key = try await app.readModelCredential(account: profile.configuration.credentialRef)
                guard currentProfile() != nil else { return }
                guard let key else {
                    if catalog.activeID == profile.id {
                        app.settingsToast.showError(NSLocalizedString("请先保存 API Key", comment: ""))
                    }
                    return
                }
                let report = await ModelCapabilityCheck.run(
                    baseURL: profile.configuration.baseURL,
                    model: profile.configuration.modelName,
                    apiKey: key
                )
                guard var updated = currentProfile() else { return }
                updated.configuration.capabilities = report.capabilities
                app.upsertModelProfile(updated, activateIfNone: false)
                failures = report.failures
            }
            guard catalog.activeID == profile.id else { return }
            activeCheckFailed = !failures.isEmpty
            checkedActive = failures.isEmpty
            if !failures.isEmpty {
                app.settingsToast.showError(Self.summarizeCapabilityFailures(failures))
            } else if announceSuccess {
                app.settingsToast.showSuccess(NSLocalizedString("检查完成", comment: ""))
            }
        } catch {
            if currentProfile() != nil, catalog.activeID == profile.id {
                app.settingsToast.showError(error.localizedDescription)
            }
        }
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

private struct ModelProfileRow: View {
    let profile: ModelProfile
    let isSelected: Bool
    let names: [String]
    let onSelect: (String) -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var rowHovered = false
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

    var body: some View {
        HStack(spacing: SettingsMetrics.rowSpacing) {
            Button { onSelect(name) } label: {
                HStack(spacing: SettingsMetrics.rowSpacing) {
                    radioIndicator
                    Text(providerTitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .frame(height: SettingsMetrics.controlHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)
            .onHover { rowHovered = $0 }
            .accessibilityLabel("\(providerTitle), \(name)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            modelControl
                .help(name)
                .onChange(of: name) { _, _ in customName = nil }

            HStack(spacing: 4) {
                if profile.configuration.localProvider == nil {
                    SettingsIconButton(systemImage: "pencil", action: onEdit)
                        .help(NSLocalizedString("编辑", comment: ""))
                        .accessibilityLabel(NSLocalizedString("编辑", comment: ""))
                }
                SettingsIconButton(systemImage: "trash", action: onDelete)
                    .help(NSLocalizedString("删除", comment: ""))
                    .accessibilityLabel(NSLocalizedString("删除", comment: ""))
                    .accessibilityIdentifier("model-profile-delete-\(profile.id)")
            }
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
        ZStack {
            if isSelected {
                Circle()
                    .fill(SettingsPalette.brandTint(scheme))
                    .frame(width: 18, height: 18)
                Circle()
                    .fill(SettingsPalette.brandForeground(scheme))
                    .frame(width: 7, height: 7)
            } else {
                Circle()
                    .strokeBorder(
                        rowHovered ? ThemeColor.kTextSubtle.color(for: scheme) : ThemeColor.kBorder.color(for: scheme),
                        lineWidth: 1.5
                    )
                    .frame(width: 18, height: 18)
            }
        }
        .accessibilityHidden(true)
    }
}

private func modelCapabilityLabel(_ value: CapabilityStatus, checkFailed: Bool) -> String {
    switch value {
    case .available: NSLocalizedString("可用", comment: "")
    case .unavailable: NSLocalizedString("不可用", comment: "")
    case .unknown: checkFailed ? NSLocalizedString("检查失败", comment: "") : NSLocalizedString("未检查", comment: "")
    }
}

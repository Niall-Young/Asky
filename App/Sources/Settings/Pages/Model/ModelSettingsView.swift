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
    @State private var checkingActive = false
    @State private var checkedActive = false
    @State private var activeCheckFailed = false

    private var catalog: ModelProfileCatalog {
        app.modelProfileCatalog
    }

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.model.title)
        } content: {
            SettingsForm {
                Section(NSLocalizedString("本机 AI", comment: "")) {
                    ForEach(LocalAIProvider.allCases, id: \.self) { provider in
                        LocalAIProviderRow(app: app, provider: provider)
                    }
                }
                Section(NSLocalizedString("已配置模型", comment: "")) {
                    if catalog.profiles.isEmpty {
                        Text(NSLocalizedString("尚未配置模型", comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    } else {
                        ForEach(catalog.profiles) { profile in
                            ModelProfileRow(
                                profile: profile,
                                isSelected: profile.id == catalog.activeID,
                                onSelect: { Task { await selectProfile(profile) } },
                                onEdit: { editor = ModelProfileEditorTarget(profileID: profile.id) },
                                onDelete: { pendingDelete = profile }
                            )
                        }
                    }
                    HStack(spacing: 12) {
                        Spacer(minLength: 12)
                        SettingsButton(NSLocalizedString("添加模型", comment: ""), systemImage: "plus") {
                            editor = ModelProfileEditorTarget(profileID: nil)
                        }
                    }
                    .task(id: checkedActive) {
                        guard checkedActive else { return }
                        do { try await Task.sleep(for: .milliseconds(1500)); checkedActive = false }
                        catch { }
                    }
                    .onChange(of: catalog.activeID) { _, _ in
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
                        NSLocalizedString("删除此模型配置？", comment: ""),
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
                                Task { await recheckActive(active, announceSuccess: true) }
                            }
                            .disabled(checkingActive || checkedActive)
                            .accessibilityLabel(checkedActive ? NSLocalizedString("检查完成", comment: "") : NSLocalizedString("重新检查", comment: ""))
                        }
                    }
                }
            }
        }
    }

    private func selectProfile(_ profile: ModelProfile) async {
        guard catalog.activeID != profile.id else { return }
        if let agent = app.agent, await agent.state == .busy {
            app.settingsToast.showError(NSLocalizedString("请等待当前 AI 任务结束后切换模型", comment: ""))
            return
        }
        app.selectModelProfile(id: profile.id)
        await app.agent?.shutdown()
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

    private func probeCapabilities(for profile: ModelProfile) async {
        let isActive = app.modelProfileCatalog.activeID == profile.id
        if isActive {
            await recheckActive(profile, announceSuccess: false)
            return
        }
        do {
            guard let key = try await app.readModelCredential(account: profile.configuration.credentialRef) else { return }
            let report = await ModelCapabilityCheck.run(
                baseURL: profile.configuration.baseURL,
                model: profile.configuration.modelName,
                apiKey: key
            )
            guard var current = app.modelProfileCatalog.profiles.first(where: { $0.id == profile.id }) else { return }
            current.configuration.capabilities = report.capabilities
            app.upsertModelProfile(current, activateIfNone: false)
        } catch { }
    }

    private func recheckActive(_ profile: ModelProfile, announceSuccess: Bool) async {
        checkingActive = true
        defer { checkingActive = false }
        do {
            if let provider = profile.configuration.localProvider {
                let result = try await LocalAICatalog.connect(provider)
                guard let model = result.models.first(where: { $0.id == profile.configuration.modelName }),
                      let current = app.modelProfileCatalog.profiles.first(where: { $0.id == profile.id })
                else { throw LocalAIError.unavailable }
                app.upsertModelProfile(.local(provider, model: model, existing: current), activateIfNone: false)
                if app.modelProfileCatalog.activeID == profile.id {
                    checkedActive = true
                    activeCheckFailed = false
                    app.settingsToast.showSuccess(NSLocalizedString("检查完成", comment: ""))
                }
                return
            }
            guard let key = try await app.readModelCredential(account: profile.configuration.credentialRef) else {
                app.settingsToast.showError(NSLocalizedString("请先保存 API Key", comment: ""))
                return
            }
            let report = await ModelCapabilityCheck.run(
                baseURL: profile.configuration.baseURL,
                model: profile.configuration.modelName,
                apiKey: key
            )
            guard var updated = app.modelProfileCatalog.profiles.first(where: { $0.id == profile.id }) else { return }
            updated.configuration.capabilities = report.capabilities
            app.upsertModelProfile(updated, activateIfNone: false)
            if app.modelProfileCatalog.activeID == profile.id {
                activeCheckFailed = !report.failures.isEmpty
                checkedActive = true
                if report.failures.isEmpty {
                    if announceSuccess {
                        app.settingsToast.showSuccess(NSLocalizedString("检查完成", comment: ""))
                    }
                } else {
                    app.settingsToast.showError(Self.summarizeCapabilityFailures(report.failures))
                }
            }
        } catch {
            if app.modelProfileCatalog.activeID == profile.id {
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
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var rowHovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: SettingsMetrics.rowSpacing) {
            Button(action: onSelect) {
                HStack(spacing: SettingsMetrics.rowSpacing) {
                    radioIndicator
                    VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                        Text(profile.configuration.modelName)
                            .font(.system(size: SettingsMetrics.rowTitleSize, weight: isSelected ? .medium : .regular))
                            .foregroundStyle(ThemeColor.kText)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(profile.providerDisplayName)
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .lineLimit(1)
                            if profile.configuration.localProvider == nil {
                                Text("·")
                                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                    .foregroundStyle(ThemeColor.kTextSubtlest)
                                Text(profile.configuration.baseURL.absoluteString)
                                    .font(.system(size: SettingsMetrics.rowSubtitleSize, design: .monospaced))
                                    .foregroundStyle(ThemeColor.kTextSubtlest)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                    Spacer(minLength: 12)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)
            .onHover { rowHovered = $0 }
            .accessibilityLabel("\(profile.configuration.modelName), \(profile.providerDisplayName)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])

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

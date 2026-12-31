import SwiftUI
import ToolService

struct VoiceInputSettingsView: View {
    @Bindable var app: AppModel
    @State private var draft = VoiceProviderDraft()
    @State private var operation: Task<Void, Never>?
    @State private var testing = false
    @State private var hasKey = false

    private var settings: VoiceModelSettings { app.preferences.voiceModel }
    private var provider: VoiceProvider { settings.provider }
    private var profiles: [ModelProfile] { app.voiceProfiles }

    var body: some View {
        DSSettingsPageTemplate(tab: .voiceInput) {
            DSFormCardBlock {
                FeatureSwitchRow(title: L10n.text("启用语音输入"), isOn: $app.preferences.voiceInputEnabled)
                GlobalShortcutRow(app: app, slot: .voiceInput, title: L10n.text("全局快捷键"))
                    .environment(\.isShortcutsSettingsPage, true)
                    .disabled(!app.preferences.voiceInputEnabled)
                    .allowsHitTesting(app.preferences.voiceInputEnabled)
                    .opacity(app.preferences.voiceInputEnabled ? 1 : DSColor.Interaction.disabledOpacity)
                FeaturePermissionCell(permission: .microphone, toast: app.settingsToast)
                if settings.source == .system {
                    FeaturePermissionCell(permission: .speechRecognition, toast: app.settingsToast)
                }
            }
            DSFormCardBlock(heading: L10n.text("语音识别模型")) {
                DSCell(title: L10n.text("来源")) {
                    DSSelect(selection: Binding(get: { settings.source }, set: changeSource),
                                   options: VoiceModelSource.allCases.map { ($0, $0.title) })
                }
                switch settings.source {
                case .system: EmptyView()
                case .existing: existingRows
                case .dedicated: dedicatedRows
                }
            }
            DSFormCardBlock {
                DSCell(title: L10n.text("语音光效")) {
                    DSSelect(selection: $app.preferences.voiceGlowStyle,
                             options: VoiceGlowStyle.allCases.map { ($0, $0.title) })
                }
            }
            VoiceGlowPreview(style: app.preferences.voiceGlowStyle)
        }
        .onAppear { loadDraft() }
        .onChange(of: settings.source) { _, _ in loadDraft() }
        .onChange(of: settings.provider) { _, _ in loadDraft() }
        .onChange(of: settings.connection) { _, _ in loadDraft() }
        .onDisappear { operation?.cancel(); operation = nil; draft.key = "" }
    }

    private func changeSource(_ source: VoiceModelSource) {
        var next = settings
        next.source = source
        if source == .existing {
            let available = profiles
            if let selected = available.first(where: { $0.id == next.profileID }) {
                next.select(selected)
            } else if next.profileID == nil, let first = available.first(where: { $0.voiceProvider != nil }) {
                next.select(first)
            }
        }
        app.preferences.voiceModel = next
    }

    @ViewBuilder private var existingRows: some View {
        let available = profiles
        if available.isEmpty {
            DSCell(title: L10n.text("尚未配置供应商")) {
                DSButton(title: L10n.text("模型配置")) { app.settingsRouter.navigate(to: .tab(.model)) }
            }
        } else {
            let selected = available.first { $0.id == settings.profileID }
            let options = available.map { profile in
                let duplicate = available.filter { $0.providerTitle == profile.providerTitle }.count > 1
                return (profile.id, duplicate ? profile.menuDetails : profile.providerTitle)
            }
            DSCell(title: L10n.text("供应商")) {
                DSSelect(selection: Binding(get: { selected?.id ?? "" }, set: { id in
                    guard let profile = available.first(where: { $0.id == id }) else { return }
                    app.preferences.voiceModel.select(profile)
                }), options: selected == nil ? [("", L10n.text("选择供应商"))] + options : options)
            }
            if let selected {
                if let provider = selected.voiceProvider {
                    VoiceModelField(provider: provider, model: $app.preferences.voiceModel.existingModel)
                    actions
                } else {
                    DSCell(title: L10n.text("模型")) {
                        DSTag(title: L10n.text("不可用"))
                    }
                }
            }
        }
    }

    @ViewBuilder private var dedicatedRows: some View {
        DSCell(title: L10n.text("供应商")) {
            DSSelect(selection: $app.preferences.voiceModel.provider,
                           options: VoiceProvider.allCases.map { ($0, $0.title) })
        }
        VoiceModelField(provider: provider, model: $draft.model)
        if provider == .volcengine {
            VoiceTextCell(title: "App ID", text: $draft.appID)
            VoiceTextCell(title: "Resource ID", text: $draft.resourceID)
        }
        if provider == .custom || provider == .volcengine {
            ProviderAddressCell(title: L10n.text("API 地址"), text: $draft.endpoint,
                              placeholder: provider == .custom ? "https://example.com/v1/audio/transcriptions" : provider.endpoint)
        }
        ProviderCredentialCell(title: provider == .volcengine ? "Access Token" : L10n.text("API Key"), text: $draft.key,
                            placeholder: hasKey && draft.matchesSaved(settings) ? L10n.text("已保存，留空不变") : "")
            .task(id: settings) {
                hasKey = false
                guard let profile = settings.connection else { return }
                let found = await VoiceCredentials.contains(provider, profile: profile, root: app.store.root)
                if !Task.isCancelled { hasKey = found }
            }
        actions
    }

    private var actions: some View {
        HStack(spacing: DSSpacing.sm) {
            Spacer()
            DSButton(title: L10n.text("测试连接"), loading: operation != nil && testing) { run(test: true) }
            if settings.source == .dedicated {
                DSButton(title: L10n.text("保存"), loading: operation != nil && !testing) { run(test: false) }
            }
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding).frame(height: DSSizing.cellSingleHeight).dsRowBoundary()
        .dsInteractionLocked(operation != nil)
    }

    private func loadDraft() {
        operation?.cancel()
        operation = nil
        draft = VoiceProviderDraft(settings: settings)
    }

    private func run(test: Bool) {
        guard operation == nil else { return }
        let original = settings
        let fields = draft
        testing = test
        operation = Task { @MainActor in
            defer { if !Task.isCancelled { operation = nil } }
            do {
                var next = original
                if next.source == .dedicated {
                    next.connections[next.provider.rawValue] = try fields.profile(for: next.provider)
                }
                if test {
                    let client = try await app.transcriptionClient(next, draftKey: fields.key)
                    try await client.checkConnection()
                } else if let profile = next.connection {
                    _ = try await VoiceCredentials(root: app.store.root).key(for: next.provider, profile: profile, saving: fields.key)
                }
                guard !Task.isCancelled, original == settings, draft == fields else { return }
                if !test {
                    draft.key = ""
                    hasKey = true
                    app.preferences.voiceModel = next
                }
                app.settingsToast.showSuccess(test ? L10n.text("已连接") : L10n.text("已保存"))
            } catch {
                guard !Task.isCancelled, original == settings, draft == fields else { return }
                app.settingsToast.showError((error as? TranscriptionError)?.voiceMessage ?? L10n.text("连接失败"))
            }
        }
    }
}

private struct VoiceModelField: View {
    let provider: VoiceProvider
    @Binding var model: String

    var body: some View {
        if provider == .custom {
            VoiceTextCell(title: L10n.text("模型"), text: $model)
        } else {
            DSCell(title: L10n.text("模型")) {
                DSSelect(selection: Binding(get: { provider.resolvedModel(model) }, set: { model = $0 }),
                               options: provider.modelPresets.map { ($0, $0) })
            }
        }
    }
}

private struct VoiceTextCell: View {
    let title: String
    @Binding var text: String

    var body: some View {
        DSCell(title: title) {
            DSInput(text: $text, placeholder: "")
                .frame(width: SettingsMetrics.standardInputWidth)
                .accessibilityLabel(title)
        }
    }
}

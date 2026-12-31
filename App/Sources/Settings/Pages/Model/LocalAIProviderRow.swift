import AgentHost
import Contracts
import SwiftUI

struct LocalAIProviderRow: View {
    #if DEBUG
    static var installedFixture: Set<LocalAIProvider>?
    #endif

    private enum Action { case connect, refresh }

    let app: AppModel
    let provider: LocalAIProvider
    @Binding var result: LocalAICatalog?
    var onboarding = false
    @State private var installed = false
    @State private var busy = false
    @State private var refresh = 0
    @State private var pendingAction: Action?

    private var saved: [ModelProfile] {
        app.modelProfileCatalog.profiles.filter { $0.configuration.localProvider == provider }
    }

    private var error: String? {
        guard let result else { return nil }
        let ids = Set(result.models.map(\.id))
        return saved.contains { !ids.contains($0.configuration.modelName) }
            ? NSLocalizedString("部分模型不可用，请重新选择", comment: "") : nil
    }

    private func perform(_ action: Action) {
        guard !busy, pendingAction == nil else { return }
        pendingAction = action
        refresh += 1
    }

    var body: some View {
        row.task(id: refresh) {
            #if DEBUG
            if app.keychain.isIsolated, let fixture = Self.installedFixture {
                installed = fixture.contains(provider)
                return
            }
            if app.keychain.isIsolated, ModelProfileEditorDialog.offlineFixture != nil { return }
            #endif
            let action = pendingAction
            pendingAction = nil
            busy = true
            defer { busy = false }
            let provider = self.provider
            let available = await Task.detached(priority: .utility) { LocalAICatalog.installed(provider) }.value
            guard !Task.isCancelled else { return }
            if action == nil && saved.isEmpty { installed = available }
            let connecting = action == .connect && saved.isEmpty
            do {
                let catalog = available && (!saved.isEmpty || connecting)
                    ? try await LocalAICatalog.connect(provider) : nil
                try Task.checkCancellation()
                installed = available
                result = catalog
                if connecting, saved.isEmpty, let first = catalog?.models.first {
                    app.upsertModelProfile(.local(provider, model: first))
                    app.settingsToast.showSuccess(NSLocalizedString("已保存", comment: ""))
                } else if action != nil {
                    if !available {
                        app.settingsToast.show(NSLocalizedString("未安装", comment: ""))
                    } else if let error {
                        app.settingsToast.showError(error)
                    } else {
                        app.settingsToast.showSuccess(NSLocalizedString("已刷新", comment: ""))
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                installed = available
                result = nil
                let message = (error as? LocalAIError ?? .unavailable).localizedDescription
                if action != nil { app.settingsToast.showError(message) }
            }
        }
    }

    @ViewBuilder private var row: some View {
        if onboarding {
            onboardingContent
        } else {
            settingsRow(installed: installed)
        }
    }

    func settingsRow(installed: Bool, detecting: Bool? = nil) -> some View {
        let checking = detecting ?? (busy || pendingAction != nil)
        return HStack(spacing: DSSizing.cellIconSpacing) {
            ModelProviderIcon(image: provider.providerIcon, size: DSSizing.cellIconSize)
                .foregroundStyle(DSColor.Icon.secondary)
            DSLabel(provider.title).dsTextStyle(.cellTitle).lineLimit(1)
            if let result, !saved.isEmpty, error == nil {
                let title = L10n.text("已连接")
                let status = [title, result.plan].compactMap { $0 }.joined(separator: "\n")
                DSTag(title: title, tone: .success).fixedSize().accessibilityLabel(status).help(status)
            }
            Spacer(minLength: DSSpacing.none)
            if !installed || saved.isEmpty {
                HStack(spacing: DSSpacing.sm) {
                    DSActivitySlot(busy: checking)
                    if !installed { DSTag(title: L10n.text("未安装")).dsGeometrySample("providerTag") }
                    DSButton(title: installed ? L10n.text("连接") : L10n.text("刷新"), style: .secondary,
                             alternateTitle: installed ? L10n.text("刷新") : L10n.text("连接"), locked: checking) {
                        perform(installed ? .connect : .refresh)
                    }
                    .fixedSize()
                    .dsGeometrySample(installed ? "providerConnect" : "providerRefresh")
                }
            } else {
                refreshButton
            }
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding).frame(height: DSSizing.cellSingleHeight).dsRowBoundary()
    }

    private var refreshButton: some View {
        DSButton(title: L10n.text("刷新"), style: .iconOnly, icon: "arrow.clockwise", loading: busy) {
            perform(.refresh)
        }
        .dsGeometrySample("providerRefresh")
        .accessibilityLabel(L10n.text(busy ? "检查中…" : "刷新"))
    }

    @ViewBuilder private var onboardingContent: some View {
        HStack(spacing: 9) {
            Image(nsImage: provider.providerIcon)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 26, height: 26)
                .foregroundStyle(DSColor.Text.primary)
                .onboardingIcon()
                .accessibilityHidden(true)
            Text(provider.title)
                .font(Font(DSTypography.Token.body.font))
                .lineLimit(1)
                .minimumScaleFactor(12 / DSTypography.Token.body.fontSize)
                .accessibilityIdentifier("onboarding-provider-\(provider.rawValue)")
                .frame(maxWidth: .infinity, alignment: .leading)
            if installed && saved.isEmpty {
                SettingsButton(L10n.text("连接"), isLoading: busy, font: Font(DSTypography.Token.button.font)) {
                    perform(.connect)
                }
                .environment(\.settingsControlSurface, .card)
                .accessibilityIdentifier("onboarding-action-\(provider.rawValue)")
            } else {
                HStack(spacing: 4) {
                    if !installed {
                        DSTag(title: L10n.text("未安装"))
                            .accessibilityIdentifier("onboarding-status-" + provider.rawValue)
                    } else if let result, error == nil {
                        SettingsStatusBadge(title: L10n.text("已连接"), tone: .positive, font: Font(DSTypography.Token.button.font))
                            .help(result.plan ?? L10n.text("已连接"))
                    }
                    refreshButton
                        .accessibilityIdentifier("onboarding-action-\(provider.rawValue)")
                }
            }
        }
    }
}

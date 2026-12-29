import AgentHost
import Contracts
import SwiftUI
import Theme

struct LocalAIProviderRow: View {
    private enum Action { case connect, refresh }

    let app: AppModel
    let provider: LocalAIProvider
    @Binding var result: LocalAICatalog?
    #if DEBUG
    var onboarding = false
    @Environment(\.colorScheme) private var scheme
    #endif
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
        pendingAction = action
        refresh += 1
    }

    var body: some View {
        row.task(id: refresh) {
            #if DEBUG
            if app.keychain.isIsolated, ModelProfileEditorDialog.offlineFixture != nil { return }
            #endif
            let action = pendingAction
            pendingAction = nil
            let feedback = action == nil ? nil : SettingsRefreshFeedback()
            busy = true
            defer { busy = false }
            let available = LocalAICatalog.installed(provider)
            if action == nil { installed = available }
            let connecting = action == .connect && saved.isEmpty
            do {
                let catalog = available && (!saved.isEmpty || connecting)
                    ? try await LocalAICatalog.connect(provider) : nil
                await feedback?.waitIfNeeded()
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
                await feedback?.waitIfNeeded()
                guard !Task.isCancelled else { return }
                installed = available
                result = nil
                let message = (error as? LocalAIError ?? .unavailable).localizedDescription
                if action != nil { app.settingsToast.showError(message) }
            }
        }
    }

    @ViewBuilder private var row: some View {
        #if DEBUG
        if onboarding {
            onboardingContent
        } else {
            settingsRow
        }
        #else
        settingsRow
        #endif
    }

    private var settingsRow: some View {
        HStack(spacing: SettingsMetrics.listIconSpacing) {
            SettingsIconLabel {
                ModelProviderIcon(image: provider.providerIcon, size: SettingsMetrics.listIconSize)
                    .foregroundStyle(ThemeColor.kIconSubtle)
                HStack(spacing: SettingsMetrics.rowSpacing) {
                    Text(provider.title).settingsRowTitle()
                    if let result, !saved.isEmpty, error == nil {
                        let title = NSLocalizedString("已连接", comment: "")
                        let status = [title, result.plan].compactMap { $0 }.joined(separator: "\n")
                        SettingsStatusBadge(title: title, tone: .positive)
                            .accessibilityLabel(status)
                            .help(status)
                    }
                }
            }
            Spacer()
            if !installed {
                Text(NSLocalizedString("未安装", comment: "")).foregroundStyle(ThemeColor.kTextSubtle)
            } else if saved.isEmpty {
                SettingsButton(NSLocalizedString("连接", comment: ""), isLoading: busy,
                               loadingTitle: NSLocalizedString("检查中…", comment: "")) {
                    perform(.connect)
                }
            }
            if !installed || !saved.isEmpty {
                refreshButton.settingsTrailingIcon()
            }
        }
    }

    private var refreshButton: some View {
        SettingsIconButton(systemImage: "arrow.clockwise", isLoading: busy) {
            perform(.refresh)
        }
        .accessibilityLabel(NSLocalizedString(busy ? "检查中…" : "刷新", comment: ""))
    }

    #if DEBUG
    @ViewBuilder private var onboardingContent: some View {
        HStack(spacing: 9) {
            Image(nsImage: provider.providerIcon)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 26, height: 26)
                .foregroundStyle(scheme == .dark ? Color.white : .black.opacity(0.87))
                .onboardingIcon()
                .accessibilityHidden(true)
            Text(provider.title)
                .font(.system(size: 14, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .accessibilityIdentifier("onboarding-provider-\(provider.rawValue)")
                .frame(maxWidth: .infinity, alignment: .leading)
            if installed && saved.isEmpty {
                OnboardingCapsule(.connect, busy: busy) { perform(.connect) }
            } else {
                HStack(spacing: 4) {
                    if !installed {
                        OnboardingCapsule(.unavailable)
                    } else if let result, error == nil {
                        OnboardingCapsule(.connected)
                            .help(result.plan ?? L10n.text("已连接"))
                    }
                    // Only the light icon token has a tint. Keep the native spinner observer unflattened.
                    let refresh = refreshButton.help(L10n.text("刷新"))
                    if scheme == .light && !busy {
                        refresh.grayscale(1).drawingGroup()
                    } else {
                        refresh
                    }
                }
            }
        }
    }
    #endif
}

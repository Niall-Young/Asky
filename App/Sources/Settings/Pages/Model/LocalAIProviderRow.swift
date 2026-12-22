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
    @State private var connectionError: String?
    @State private var refresh = 0
    @State private var pendingAction: Action?

    private var saved: [ModelProfile] {
        app.modelProfileCatalog.profiles.filter { $0.configuration.localProvider == provider }
    }

    private var error: String? {
        guard let result else { return connectionError }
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
            let action = pendingAction
            pendingAction = nil
            let feedback = action == nil ? nil : SettingsRefreshFeedback()
            busy = true
            defer { busy = false }
            connectionError = nil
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
                connectionError = message
                if action != nil { app.settingsToast.showError(message) }
            }
        }
    }

    @ViewBuilder private var row: some View {
        #if DEBUG
        if onboarding {
            VStack(alignment: .leading, spacing: 6) { onboardingContent }
        } else {
            settingsRow
        }
        #else
        settingsRow
        #endif
    }

    private var settingsRow: some View {
        HStack(spacing: SettingsMetrics.listIconSpacing) {
            ModelProviderIcon(image: provider.providerIcon, size: SettingsMetrics.listIconSize)
                .foregroundStyle(ThemeColor.kIconSubtle)
            VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                HStack(spacing: SettingsMetrics.rowSpacing) {
                    Text(provider.title)
                    if let result, !saved.isEmpty, error == nil {
                        let title = NSLocalizedString("已连接", comment: "")
                        let status = [title, result.plan].compactMap { $0 }.joined(separator: " · ")
                        SettingsStatusBadge(title: title, tone: .positive)
                            .accessibilityLabel(status)
                            .help(status)
                    }
                }
                if let error {
                    Text(error).foregroundStyle(ThemeColor.kTextNegative).font(.callout)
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
            ModelProviderIcon(image: provider.providerIcon, size: 26)
                .foregroundStyle(provider == .claude ? BrandColor.orange.color(for: scheme) : ThemeColor.kText.color(for: scheme))
                .onboardingIcon(accent: provider == .claude ? .orange : nil)
            Text(provider.title)
                .font(.system(size: 14, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
            if installed && saved.isEmpty {
                OnboardingAction(title: L10n.text("连接"), busy: busy) { perform(.connect) }
                    .fixedSize()
            } else {
                HStack(spacing: 4) {
                    if !installed {
                        onboardingStatus(connected: false)
                    } else if let result, error == nil {
                        onboardingStatus(connected: true)
                            .help(result.plan ?? L10n.text("已连接"))
                    }
                    refreshButton.help(L10n.text("刷新"))
                }
            }
        }
        if let error {
            Text(error).foregroundStyle(ThemeColor.kTextNegative).font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func onboardingStatus(connected: Bool) -> some View {
        Text(connected ? L10n.text("已连接") : L10n.text("未安装"))
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(connected ? ThemeColor.kTextPositive : ThemeColor.kTextSubtle)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(connected ? ThemeColor.kBackgroundPositiveSubtle : .kBackgroundNeutral, in: Capsule())
            .fixedSize()
    }
    #endif
}

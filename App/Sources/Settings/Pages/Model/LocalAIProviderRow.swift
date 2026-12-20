import AgentHost
import Contracts
import SwiftUI
import Theme

struct LocalAIProviderRow: View {
    private enum Action { case connect, refresh }

    let app: AppModel
    let provider: LocalAIProvider
    @Binding var result: LocalAICatalog?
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

    var body: some View {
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
                    pendingAction = .connect
                    refresh += 1
                }
            }
            if !installed || !saved.isEmpty {
                SettingsIconButton(systemImage: "arrow.clockwise", isLoading: busy) {
                    pendingAction = .refresh
                    refresh += 1
                }
                .settingsTrailingIcon()
                .accessibilityLabel(NSLocalizedString(busy ? "检查中…" : "刷新", comment: ""))
            }
        }
        .task(id: refresh) {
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
}

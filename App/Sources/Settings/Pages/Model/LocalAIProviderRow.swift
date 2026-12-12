import AgentHost
import Contracts
import SwiftUI
import Theme

struct LocalAIProviderRow: View {
    let app: AppModel
    let provider: LocalAIProvider
    @Binding var result: LocalAICatalog?
    @State private var installed = false
    @State private var busy = false
    @State private var connectionError: String?
    @State private var refresh = 0
    @State private var connectRequested = false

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
        HStack(spacing: SettingsMetrics.rowSpacing) {
            VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                HStack(spacing: 8) {
                    Text(provider.title)
                    if let result, !saved.isEmpty, error == nil {
                        let status = [NSLocalizedString("已连接", comment: ""), result.plan]
                            .compactMap { $0 }.joined(separator: " · ")
                        Circle()
                            .fill(ThemeColor.kTextPositive)
                            .frame(width: 7, height: 7)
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
                    connectRequested = true
                    refresh += 1
                }.disabled(busy)
            }
            if !installed || !saved.isEmpty {
                SettingsIconButton(systemImage: "arrow.clockwise") { refresh += 1 }
                    .disabled(busy)
                    .accessibilityLabel(NSLocalizedString("刷新", comment: ""))
            }
        }
        .task(id: refresh) {
            installed = LocalAICatalog.installed(provider)
            let connecting = connectRequested && saved.isEmpty
            connectRequested = false
            connectionError = nil
            guard installed, !saved.isEmpty || connecting else {
                result = nil
                return
            }
            busy = true
            defer { busy = false }
            do {
                let catalog = try await LocalAICatalog.connect(provider)
                try Task.checkCancellation()
                result = catalog
                if connecting, saved.isEmpty, let first = catalog.models.first {
                    app.upsertModelProfile(.local(provider, model: first))
                    app.settingsToast.showSuccess(NSLocalizedString("已保存", comment: ""))
                }
            } catch {
                guard !Task.isCancelled else { return }
                result = nil
                connectionError = (error as? LocalAIError ?? .unavailable).localizedDescription
            }
        }
    }
}

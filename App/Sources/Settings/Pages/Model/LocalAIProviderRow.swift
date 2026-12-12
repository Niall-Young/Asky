import AgentHost
import Contracts
import SwiftUI
import Theme

struct LocalAIProviderRow: View {
    let app: AppModel
    let provider: LocalAIProvider
    @State private var installed = false
    @State private var result: LocalAICatalog?
    @State private var busy = false
    @State private var error: String?
    @State private var refresh = 0
    @State private var addOnConnect = false

    private var saved: [ModelProfile] {
        app.modelProfileCatalog.profiles.filter { $0.configuration.localProvider == provider }
    }

    var body: some View {
        HStack(spacing: SettingsMetrics.rowSpacing) {
            VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                Text(provider.title)
                if let error {
                    Text(error).foregroundStyle(ThemeColor.kTextNegative).font(.callout)
                } else if let result, !saved.isEmpty {
                    Text([NSLocalizedString("已连接", comment: ""), result.plan].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(ThemeColor.kTextSubtle).font(.callout)
                }
            }
            Spacer()
            if !installed {
                Text(NSLocalizedString("未安装", comment: "")).foregroundStyle(ThemeColor.kTextSubtle)
            } else if let result, !saved.isEmpty {
                let remaining = result.models.filter { model in !saved.contains { $0.configuration.modelName == model.id } }
                if !remaining.isEmpty {
                    SettingsChoice<String>(actionTitle: NSLocalizedString("添加模型", comment: ""),
                                   options: remaining.map { ($0.id, $0.id) },
                                   searchPlaceholder: NSLocalizedString("搜索…", comment: ""), searchKeywords: [:],
                                   onSelect: { id in
                        if let model = remaining.first(where: { $0.id == id }) { add(model) }
                    }, onDismiss: {})
                    .disabled(busy)
                }
            } else {
                SettingsButton(NSLocalizedString("连接", comment: ""), isLoading: busy,
                               loadingTitle: NSLocalizedString("检查中…", comment: "")) {
                    addOnConnect = true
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
            let connecting = addOnConnect && saved.isEmpty
            addOnConnect = false
            guard installed, !saved.isEmpty || connecting else { return }
            busy = true
            error = nil
            defer { busy = false }
            do {
                let catalog = try await LocalAICatalog.connect(provider)
                try Task.checkCancellation()
                result = catalog
                if connecting, let first = catalog.models.first {
                    add(first)
                } else if !saved.isEmpty {
                    let ids = Set(catalog.models.map(\.id))
                    if saved.contains(where: { !ids.contains($0.configuration.modelName) }) {
                        error = NSLocalizedString("部分模型不可用，请重新选择", comment: "")
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                result = nil
                self.error = (error as? LocalAIError ?? .unavailable).localizedDescription
            }
        }
    }

    private func add(_ model: LocalAIModel) {
        guard !saved.contains(where: { $0.configuration.modelName == model.id }) else { return }
        app.upsertModelProfile(.local(provider, model: model))
        app.settingsToast.showSuccess(NSLocalizedString("已保存", comment: ""))
    }
}

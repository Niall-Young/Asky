import Contracts
import SwiftUI

struct OnboardingAIView: View {
    @Bindable var app: AppModel
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            OnboardingTitle(title: L10n.text("连接 AI 能力", table: .onboarding),
                            detail: L10n.text("你可以使用自己的 AI 订阅，可以连接 API 使用，当然，无需连接 AI，也能使用本地搜索和剪贴板", table: .onboarding))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 2), spacing: 12) {
                ForEach(LocalAIProvider.allCases, id: \.self) { provider in
                    LocalAIProviderRow(app: app, provider: provider,
                                       result: $app.localCatalogs[provider], onboarding: true)
                }
                OnboardingProviderCard(provider: nil, state: .add, busy: false) { editing = true }
            }
        }
        .settingsDialog(isPresented: editing) {
            ModelProfileEditorDialog(app: app, initialProfileID: nil, onSaved: { _ in
                editing = false
                app.settingsToast.showSuccess(L10n.text("已保存"))
            }, close: { editing = false })
        }
    }
}

struct OnboardingProviderCard: View {
    enum State: Equatable {
        case refresh, connect, connected, add

        static func resolve(installed: Bool, saved: Bool, verified: Bool) -> Self {
            guard installed else { return .refresh }
            guard saved else { return .connect }
            return verified ? .connected : .refresh
        }

        var title: String {
            switch self {
            case .refresh: L10n.text("刷新")
            case .connect: L10n.text("连接")
            case .connected: L10n.text("连通", table: .onboarding)
            case .add: L10n.text("添加")
            }
        }
    }

    let provider: LocalAIProvider?
    let state: State
    let busy: Bool
    var plan: String?
    let action: () -> Void

    var body: some View {
        let connected = state == .connected
        let title = provider?.title ?? L10n.text("自定义服务商", table: .onboarding)
        let label = [title, state.title, plan].compactMap { $0 }.joined(separator: ", ")
        let shape = DSRadius.shape(DSRadius.md)
        HStack(spacing: 0) {
            Group {
                if let provider {
                    Image(nsImage: provider.providerIcon).renderingMode(.template)
                        .resizable().scaledToFit().frame(width: 20, height: 20)
                } else {
                    Image(mingCute: "plus", size: 20)
                }
            }
            .frame(width: 28, height: 28)
            .background(DSColor.Surface.bannerAction, in: shape)
            .overlay { shape.strokeBorder(DSColor.Border.keycap, lineWidth: 0.75) }
            .accessibilityHidden(true)
            OnboardingProviderName(title: title)
                .padding(.leading, 12)
                .padding(.trailing, 6)
            OnboardingStatusAction(title: state.title, positive: connected, busy: busy, action: action)
                .layoutPriority(1)
                .accessibilityLabel(connected ? label + ", " + L10n.text("刷新") : label)
                .accessibilityIdentifier(provider.map { "onboarding-action-" + $0.rawValue } ?? "onboarding-add-provider")
        }
        .padding(.horizontal, 16)
        .frame(height: 58)
        .onboardingCard()
        .help(label)
    }
}

/// Keep the original localized name in the view and accessibility tree.
/// The last candidate clips only the ink that would run into the action.
private struct OnboardingProviderName: View {
    let title: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            DSLabel(title).dsTextStyle(.dialogTitle).fixedSize()
            DSLabel(title).dsTextStyle(.body).fixedSize()
            Color.clear
                .frame(height: DSTypography.Token.dialogTitle.lineHeight)
                .overlay(alignment: .leading) {
                    DSLabel(title).dsTextStyle(.body).fixedSize()
                }
                .mask {
                    LinearGradient(stops: [
                        .init(color: .white, location: 0.68),
                        .init(color: .clear, location: 1)
                    ], startPoint: .leading, endPoint: .trailing)
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }
}

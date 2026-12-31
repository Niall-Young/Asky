import SwiftUI
import ToolService

enum OnboardingLink: String, CaseIterable {
    case documentation, repository, author

    @MainActor var url: URL {
        switch self {
        case .documentation: URL(string: "https://asky.work/docs")!
        case .repository: ToolService.appRepositoryURL
        case .author: AboutSettingsView.authorURL
        }
    }

    var artwork: String {
        switch self {
        case .documentation: "OnboardingDocumentation"
        case .repository: "OnboardingRepository"
        case .author: "OnboardingAuthor"
        }
    }

    var title: String {
        switch self {
        case .documentation: L10n.text("官方使用文档", table: .onboarding)
        case .repository: L10n.text("Github 仓库", table: .onboarding)
        case .author: L10n.text("Niall Young（也就是我）", table: .onboarding)
        }
    }
}

struct OnboardingReady: View {
    let toast: SettingsToastModel
    @State private var hovered: OnboardingLink?

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            OnboardingTitle(title: L10n.text("一切就绪，开始你的探索之旅", table: .onboarding),
                            detail: L10n.text("现在开启你的 Asky 高效桌面协作之旅，Asky 伴你左右，但我仍希望你能知道这些，如果你愿意的话", table: .onboarding))
            VStack(spacing: 0) {
                ForEach(OnboardingLink.allCases, id: \.self) { link in
                    if link != .documentation { Divider() }
                    Button {
                        if !ToolService.openLauncherURL(link.url) {
                            toast.showError(NSLocalizedString("无法打开链接，请检查默认浏览器或邮件应用。", comment: ""))
                        }
                    } label: {
                        HStack(alignment: .center, spacing: 12) {
                            Image(link.artwork).renderingMode(.original)
                                .resizable().scaledToFit().frame(width: 28, height: 28)
                                .dsGeometrySample("onboarding-icon-" + link.rawValue)
                                .accessibilityHidden(true)
                            DSLabel(link.title).dsTextStyle(.dialogTitle)
                                .dsGeometrySample("onboarding-label-" + link.rawValue)
                            Spacer()
                            Image(mingCute: "arrow.up.right", size: 20)
                                .foregroundStyle(hovered == link ? DSColor.Icon.primary : DSColor.Icon.tertiary)
                        }
                        .frame(height: 75)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressless)
                    .onHover { hovered = $0 ? link : nil }
                    .accessibilityLabel(link.title)
                    .accessibilityAddTraits(.isLink)
                    .accessibilityIdentifier("onboarding-link-" + link.rawValue)
                }
            }
        }
    }
}

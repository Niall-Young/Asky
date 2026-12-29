#if DEBUG
import SwiftUI

struct OnboardingMark: View {
    static let size: CGFloat = 156
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Image("AskyLauncherMark")
            .resizable()
            .frame(width: Self.size, height: Self.size)
            .foregroundStyle(SolidWindowPalette.onboardingMark(scheme))
            .shadow(color: .black.opacity(0.025), radius: 1, y: 1)
            .shadow(color: .black.opacity(scheme == .dark ? 0.07 : 0.025), radius: 8, y: 2)
            .accessibilityHidden(true)
    }
}

struct OnboardingWelcome: View {
    // Keep the landing point independent of the localized subtitle's line count.
    static let markCenterY: CGFloat = 180

    var body: some View {
        VStack(spacing: 16) {
            OnboardingMark()
            OnboardingTitle(title: L10n.text("欢迎使用 Asky", table: .onboarding),
                            detail: L10n.text("用一个快捷键搜索文件、查看剪贴板或与 AI 对话", table: .onboarding), hero: true)
        }
        .padding(.top, Self.markCenterY - OnboardingView.headerHeight - OnboardingMark.size / 2)
        .frame(maxWidth: 630, maxHeight: .infinity, alignment: .top)
    }
}
#endif

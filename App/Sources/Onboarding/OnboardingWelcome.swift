import SwiftUI

struct OnboardingMark: View {
    static let size: CGFloat = 72
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Image("AskyLauncherMark")
            .resizable()
            .frame(width: Self.size, height: Self.size)
            .foregroundStyle(SolidWindowPalette.onboardingMark(scheme))
            .accessibilityHidden(true)
    }
}

struct OnboardingWelcome<Actions: View>: View {
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OnboardingMark().padding(.leading, OnboardingLayout.welcomeInset).padding(.bottom, 24)
            OnboardingTitle(title: L10n.text("欢迎使用 Asky", table: .onboarding),
                            detail: L10n.text("任何操作，只需要快捷键，全部收录在启动台中", table: .onboarding))
            actions().padding(.leading, OnboardingLayout.welcomeInset).padding(.top, 48)
        }
    }
}

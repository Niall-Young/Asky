import SwiftUI
import Theme

struct OnboardingWelcome: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        let settled = appeared || reduceMotion
        VStack(spacing: 0) {
            Image("AskyLauncherMark")
                .resizable()
                .frame(width: 156, height: 156)
                .foregroundStyle(SolidWindowPalette.onboardingMark(scheme))
                .shadow(color: .black.opacity(0.2), radius: 1, y: 2)
                .shadow(color: .black.opacity(scheme == .dark ? 0.46 : 0.17), radius: 12, y: 9)
                .scaleEffect(settled ? 1 : 0.86)
                .frame(height: 188)
                .accessibilityHidden(true)
            OnboardingTitle(title: L10n.text("欢迎使用 Asky"),
                            detail: L10n.text("用一个快捷键搜索文件、查看剪贴板或与 AI 对话"), hero: true)
                .offset(y: settled ? 0 : 10)
            HStack(spacing: 6) {
                Image("Settings-permissions").resizable().frame(width: 15, height: 15)
                    .accessibilityHidden(true)
                Text(L10n.text("搜索和剪贴板可离线使用，数据仅保存在本机"))
            }
            .font(.system(size: 12))
            .foregroundStyle(ThemeColor.kTextSubtle)
            .padding(.top, 24)
        }
        .frame(maxWidth: 630)
        .multilineTextAlignment(.center)
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.48)) { appeared = true }
        }
    }
}

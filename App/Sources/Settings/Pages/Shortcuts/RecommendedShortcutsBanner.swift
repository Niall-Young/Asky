import SwiftUI

struct RecommendedShortcutsBanner: View {
    let app: AppModel
    let onApplied: () -> Void
    @State private var pending: RecommendedShortcuts?

    var body: some View {
        let inset = DSSpacing.sm
        let thumbnail = DSRadius.shape(DSRadius.concentric(outer: DSRadius.xl, inset: inset))
        DSFormCardBlock {
            HStack(spacing: DSSpacing.md) {
                Image("ShortcutsPresetBanner")
                    .resizable().interpolation(.high)
                    .frame(width: 84, height: 50)
                    .clipShape(thumbnail)
                    .overlay { thumbnail.strokeBorder(DSColor.Border.default, lineWidth: DSBorderWidth.hairline) }
                    .dsGeometrySample("shortcut-banner-thumbnail")
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DSSpacing.cellTextGap) {
                    DSLabel(L10n.text("一键应用推荐快捷键")).dsTextStyle(.bannerTitle)
                    DSLabel(L10n.text("为五项常用功能设置快捷键，省去逐条录制"))
                        .dsTextStyle(.caption, color: DSColor.Text.secondary)
                }
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                .dsGeometrySample("shortcut-banner-copy")
                .padding(.trailing, DSSpacing.xl - DSSpacing.md)
                DSButton(title: L10n.text("一键应用"), style: .banner) { apply() }
                    .fixedSize().disabled(pending != nil)
                    .dsActionProbe("apply-recommended-shortcuts") { apply() }
                    .accessibilityIdentifier("apply-recommended-shortcuts")
            }
            .padding(inset)
            .padding(.trailing, DSSpacing.sm)
        }
        .appDialog(L10n.text("应用推荐快捷键？"), isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), message: L10n.text("将更新搜索窗口、剪贴板历史、AI 对话、语音输入和记事本的快捷键，其他快捷键保持不变"),
            buttons: [L10n.text("应用快捷键方案"), L10n.text("取消")]) { response in
                if response == 0, let pending { apply(confirming: pending) }
            }
    }

    private func apply(confirming plan: RecommendedShortcuts? = nil) {
        #if DEBUG
        if app.settingsRouter.shortcutBannerPreview != .off {
            guard app.settingsRouter.shortcutBannerPreview == .active else { return }
            app.settingsRouter.shortcutBannerPreview = .completed
            app.settingsToast.showSuccess(L10n.text("已应用推荐快捷键"))
            return
        }
        #endif
        switch app.shortcutCoordinator.applyRecommendedShortcuts(confirming: plan) {
        case .confirm(let changes): pending = changes
        case .applied:
            app.settingsToast.showSuccess(L10n.text("已应用推荐快捷键"))
            onApplied()
        case .rejected(let message): app.settingsToast.showError(message)
        }
    }
}

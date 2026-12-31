import SwiftUI
import Theme
import ToolService

struct AboutSettingsView: View {
    static let authorURL = URL(string: "https://github.com/Niall-Young")!
    @Bindable var app: AppModel

    var body: some View {
        ScrollViewReader { proxy in
            SettingsPageScaffold(tab: .about, title: "Asky") {
                SettingsPageScrollView { content }
            }
            .environment(\.settingsScrollProxy, proxy)
        }
        .environment(\.openURL, OpenURLAction { url in
            let opened = ToolService.openLauncherURL(url)
            if !opened {
                app.settingsToast.showError(NSLocalizedString("无法打开链接，请检查默认浏览器或邮件应用。", comment: ""))
            }
            return opened ? .handled : .discarded
        })
    }

    @ViewBuilder private var content: some View {
        DSFormCardBlock {
            AboutUpdateRow(updater: app.updater, toast: app.settingsToast)
                .settingsHighlightTarget("about-updates", router: app.settingsRouter)
            let title = L10n.text("自动更新")
            DSCell(title: title) {
                DSSwitch(title: title, isOn: $app.preferences.automaticUpdates)
            }
            StarRepositoryRow()
        }
        DSFormCardBlock(heading: L10n.text("关于作者")) {
            DSCell(title: L10n.text("作者"), icon: "person.crop.circle") {
                DSLabel("Niall Young").dsTextStyle(.body, color: DSColor.Text.secondary)
                    .textSelection(.enabled)
            }
            .settingsHighlightTarget("about-author", router: app.settingsRouter)
            AuthorLinkRow(title: L10n.text("邮箱"), value: "niallyoung2002@gmail.com",
                          destination: LauncherAppMenuCatalog.contactAuthorURL) {
                SettingsListGlyph(symbol: "at")
            }
            AuthorLinkRow(title: "GitHub", value: "@Niall-Young",
                          destination: Self.authorURL) {
                SettingsListGlyph(asset: "GitHubMark")
            }
            AuthorLinkRow(title: "X", value: "@NiallxYoung", destination: LauncherAppMenuCatalog.xProfileURL) {
                SettingsListGlyph(symbol: "social-x")
            }
        }
    }

    private struct AuthorLinkRow<Leading: View>: View {
        let title: String
        let value: String
        let destination: URL
        @ViewBuilder var leading: () -> Leading
        @State private var hovered = false
        @Environment(\.openURL) private var openURL

        var body: some View {
            Button { openURL(destination) } label: {
                HStack(spacing: DSSizing.cellIconSpacing) {
                    leading()
                    DSLabel(title).dsTextStyle(.cellTitle)
                    Spacer(minLength: DSSpacing.sm)
                    SettingsLinkLabel(title: value, hovered: hovered)
                }
                .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
                .frame(height: DSSizing.cellSingleHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressless).dsControlFocus(inset: DSSpacing.xxs)
            .onHover { hovered = $0 }
            .dsRowBoundary()
            .help(destination.scheme == "mailto" ? value : destination.absoluteString)
            .accessibilityAddTraits(.isLink)
        }
    }
}

import SwiftUI
import Theme
import ToolService

struct AboutSettingsView: View {
    @Bindable var app: AppModel

    var body: some View {
        SettingsPageScaffold(tab: .about, title: "Asky") {
            SettingsForm {
                Section {
                    AboutUpdateRow(updater: app.updater, toast: app.settingsToast)
                        .settingsHighlightTarget("about-updates", router: app.settingsRouter)
                    Toggle(NSLocalizedString("自动更新", comment: ""), isOn: $app.preferences.automaticUpdates)
                    StarRepositoryRow()
                }
                SettingsSection(L10n.text("关于作者")) {
                    HStack {
                        SettingsListLabel(symbol: "person.crop.circle", title: L10n.text("作者"))
                        Spacer()
                        Text(verbatim: "Niall Young")
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .textSelection(.enabled)
                    }
                    .settingsHighlightTarget("about-author", router: app.settingsRouter)
                    AuthorLinkRow(title: L10n.text("邮箱"), value: "niallyoung2002@gmail.com",
                                  destination: LauncherAppMenuCatalog.contactAuthorURL) {
                        SettingsListGlyph(symbol: "at")
                    }
                    AuthorLinkRow(title: "GitHub", value: "@Niall-Young",
                                  destination: URL(string: "https://github.com/Niall-Young")!) {
                        SettingsListGlyph(asset: "GitHubMark")
                    }
                    AuthorLinkRow(title: "X", value: "@NiallxYoung", destination: LauncherAppMenuCatalog.xProfileURL) {
                        SettingsListGlyph(symbol: "social-x")
                    }
                }
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            let opened = ToolService.openLauncherURL(url)
            if !opened {
                app.settingsToast.showError(NSLocalizedString("无法打开链接，请检查默认浏览器或邮件应用。", comment: ""))
            }
            return opened ? .handled : .discarded
        })
    }

    private struct AuthorLinkRow<Leading: View>: View {
        let title: String
        let value: String
        let destination: URL
        @ViewBuilder var leading: () -> Leading
        @Environment(\.openURL) private var openURL

        var body: some View {
            SettingsNavigationRow(title, value: value, isExternalLink: true,
                                  action: { openURL(destination) }, leading: leading)
                .help(destination.scheme == "mailto" ? value : destination.absoluteString)
                .accessibilityAddTraits(.isLink)
        }
    }
}

import SwiftUI
import Theme
import ToolService

struct AuthorSettings: View {
    @Environment(SettingsToastModel.self) private var settingsToast: SettingsToastModel?

    var body: some View {
        SettingsForm {
            Section(NSLocalizedString("关于作者", comment: "")) {
                LabeledContent(NSLocalizedString("作者", comment: "")) {
                    Text(verbatim: "Niall Young").textSelection(.enabled)
                }
            }
            Section(NSLocalizedString("联系与反馈", comment: "")) {
                LabeledContent(NSLocalizedString("邮箱", comment: "")) {
                    Link("niallyoung2002@gmail.com", destination: URL(string: "mailto:niallyoung2002@gmail.com")!)
                        .foregroundStyle(ThemeColor.kText)
                        .underline()
                }
                LabeledContent("GitHub") {
                    Link("github.com/Niall-Young", destination: URL(string: "https://github.com/Niall-Young")!)
                        .buttonStyle(.link)
                        .foregroundStyle(ThemeColor.kText)
                        .underline()
                }
                LabeledContent("X") {
                    Link("x.com/NiallxYoung", destination: URL(string: "https://x.com/NiallxYoung")!)
                        .buttonStyle(.link)
                        .foregroundStyle(ThemeColor.kText)
                        .underline()
                }
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            let opened = ToolService.openLauncherURL(url)
            if !opened {
                settingsToast?.showError(NSLocalizedString("无法打开链接，请检查默认浏览器或邮件应用。", comment: ""))
            }
            return opened ? .handled : .discarded
        })
    }
}

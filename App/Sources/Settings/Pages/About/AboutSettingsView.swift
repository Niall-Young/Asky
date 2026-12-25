import SwiftUI
import Theme
import ToolService

struct AboutSettingsView: View {
    @Bindable var app: AppModel
    @State private var confirmingInstall = false

    private var updater: AppUpdater { app.updater }

    var body: some View {
        SettingsPageScaffold(tab: .about, title: "Asky") {
            SettingsForm {
                Section {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                            Text(NSLocalizedString("软件更新", comment: ""))
                            updateDetail
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        actionButton
                    }
                    Toggle(NSLocalizedString("自动更新", comment: ""), isOn: $app.preferences.automaticUpdates)
                    StarRepositoryRow(minimumWidth: actionWidth)
                } footer: {
                    authorRow
                        .settingsHighlightTarget("about-author", router: app.settingsRouter)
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
        .appDialog(NSLocalizedString("立即重启以完成更新？", comment: ""), isPresented: $confirmingInstall,
                   message: NSLocalizedString("Asky 将退出，用新版本替换当前版本，然后重新打开", comment: ""),
                   buttons: [NSLocalizedString("重启并更新", comment: ""), NSLocalizedString("取消", comment: "")]) { response in
            if response == 0 { updater.restartToInstall() }
        }
    }

    private var authorRow: some View {
        HStack(spacing: 16) {
            Text(verbatim: "Niall Young")
                .textSelection(.enabled)
                .accessibilityLabel(NSLocalizedString("作者", comment: ""))
                .accessibilityValue("Niall Young")
            Divider().frame(height: 12)
            Link(NSLocalizedString("邮箱", comment: ""), destination: URL(string: "mailto:niallyoung2002@gmail.com")!)
                .help("niallyoung2002@gmail.com")
                .accessibilityHint("niallyoung2002@gmail.com")
            Link("GitHub", destination: URL(string: "https://github.com/Niall-Young")!)
                .help("github.com/Niall-Young")
            Link("X", destination: URL(string: "https://x.com/NiallxYoung")!)
                .help("x.com/NiallxYoung")
        }
        .buttonStyle(.pressless)
        .font(.system(size: 13))
        .foregroundStyle(ThemeColor.kTextSubtle)
        .frame(maxWidth: .infinity, minHeight: SettingsMetrics.controlHeight)
        .padding(.top, 8)
    }

    private var currentVersionText: String {
        String(format: NSLocalizedString("当前版本 %@", comment: ""), ToolService.currentAppVersion)
    }

    @ViewBuilder private var updateDetail: some View {
        switch updater.status {
        case .idle:
            Text(currentVersionText).textSelection(.enabled)
        case .checking, .upToDate:
            HStack(spacing: 5) {
                Text(currentVersionText).textSelection(.enabled)
                Text(verbatim: "·")
                if updater.status == .checking {
                    progress(NSLocalizedString("检查中…", comment: ""))
                } else {
                    Text(NSLocalizedString("已是最新版本", comment: ""))
                }
            }
        case .available(let release):
            releaseDetail(release, format: NSLocalizedString("发现新版本 %@", comment: ""))
        case .downloading(let release, let step):
            HStack(spacing: 10) {
                progress(step)
                releaseNotes(release)
            }
        case .ready(let staged):
            releaseDetail(staged.release, format: NSLocalizedString("新版本 %@ 已就绪", comment: ""))
        case .installing:
            progress(NSLocalizedString("正在安装…", comment: ""))
        case .failed(let message):
            Text(message).foregroundStyle(ThemeColor.kTextNegative)
        }
    }

    private func progress(_ message: String) -> some View {
        HStack(spacing: 6) {
            SettingsActivityIndicator(size: 12)
            Text(message).monospacedDigit()
        }
    }

    private func releaseDetail(_ release: AppRelease, format: String) -> some View {
        HStack(spacing: 10) {
            Text(String(format: format, release.version))
            releaseNotes(release)
        }
    }

    private func releaseNotes(_ release: AppRelease) -> some View {
        Link(NSLocalizedString("查看发布说明", comment: ""), destination: release.pageURL)
            .buttonStyle(.pressless)
            .underline()
    }

    // Reserve the same space when a localized action changes to Cancel.
    private var actionWidth: CGFloat {
        let titles = [
            NSLocalizedString("检查更新", comment: ""), NSLocalizedString("下载更新", comment: ""),
            NSLocalizedString("立即重启", comment: ""), NSLocalizedString("取消", comment: ""),
            NSLocalizedString("取消下载", comment: "")
        ]
        let font = NSFont.systemFont(ofSize: SettingsMetrics.rowTitleSize)
        return titles.reduce(CGFloat(104)) { width, title in
            let size = (title as NSString).size(withAttributes: [.font: font])
            return max(width, ceil(size.width) + 2 * SettingsMetrics.inputHorizontalPadding)
        }
    }

    @ViewBuilder private var actionButton: some View {
        switch updater.status {
        case .available(let release):
            SettingsButton(NSLocalizedString("下载更新", comment: ""), isProminent: true, minimumWidth: actionWidth) { updater.startDownload(release) }
        case .ready:
            SettingsButton(NSLocalizedString("立即重启", comment: ""), isProminent: true, minimumWidth: actionWidth) { confirmingInstall = true }
        case .checking:
            SettingsButton(NSLocalizedString("取消", comment: ""), minimumWidth: actionWidth) { updater.cancel() }
        case .downloading:
            SettingsButton(NSLocalizedString("取消下载", comment: ""), minimumWidth: actionWidth) { updater.cancel() }
        case .installing:
            SettingsButton(NSLocalizedString("检查更新", comment: ""), minimumWidth: actionWidth) {}.disabled(true)
        default:
            SettingsButton(NSLocalizedString("检查更新", comment: ""), minimumWidth: actionWidth) {
                updater.startCheck(stage: app.preferences.automaticUpdates && AppUpdater.isSupported)
            }
        }
    }
}

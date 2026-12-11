import SwiftUI
import Theme
import ToolService

struct AboutSettingsView: View {
    @Bindable var app: AppModel
    @State private var confirmingInstall = false

    private var updater: AppUpdater { app.updater }

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.about.title)
        } content: {
            ScrollViewReader { proxy in
                SettingsForm {
                    Section {
                        VStack(spacing: 12) {
                            Image("AskyLogo").resizable().scaledToFit().frame(width: 52, height: 52)
                                .accessibilityHidden(true)
                            VStack(spacing: 4) {
                                Text(verbatim: "Asky").font(.title2.weight(.semibold))
                                Text(NSLocalizedString("搜索、剪贴板与 AI，一个快捷键呼出", comment: ""))
                                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                    .foregroundStyle(ThemeColor.kTextSubtlest)
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }

                    Section(NSLocalizedString("软件更新", comment: "")) {
                        HStack(alignment: .center, spacing: 16) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(currentVersionText)
                                    .textSelection(.enabled)
                                statusText
                            }
                            Spacer(minLength: 16)
                            actionArea
                        }
                        Toggle(NSLocalizedString("自动更新", comment: ""), isOn: $app.preferences.automaticUpdates)
                    }

                    Section(NSLocalizedString("开源项目", comment: "")) {
                        StarRepositoryRow()
                    }

                    Section(NSLocalizedString("关于作者", comment: "")) {
                        LabeledContent(NSLocalizedString("作者", comment: "")) {
                            Text(verbatim: "Niall Young").textSelection(.enabled)
                        }
                        .settingsHighlightTarget("about-author", router: app.settingsRouter)

                        LabeledContent(NSLocalizedString("邮箱", comment: "")) {
                            Link("niallyoung2002@gmail.com", destination: URL(string: "mailto:niallyoung2002@gmail.com")!)
                                .foregroundStyle(ThemeColor.kText)
                                .underline()
                        }
                        LabeledContent("GitHub") {
                            Link("github.com/Niall-Young", destination: URL(string: "https://github.com/Niall-Young")!)
                                .foregroundStyle(ThemeColor.kText)
                                .underline()
                        }
                        LabeledContent("X") {
                            Link("x.com/NiallxYoung", destination: URL(string: "https://x.com/NiallxYoung")!)
                                .foregroundStyle(ThemeColor.kText)
                                .underline()
                        }
                    }
                }
                .onChange(of: app.settingsRouter.highlightNonce) { _, _ in
                    if let target = app.settingsRouter.highlightTargetID {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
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
        .appDialog(NSLocalizedString("立即重启以完成更新？", comment: ""), isPresented: $confirmingInstall,
                   message: NSLocalizedString("Asky 将退出，用新版本替换当前版本，然后重新打开", comment: ""),
                   buttons: [NSLocalizedString("重启并更新", comment: ""), NSLocalizedString("取消", comment: "")]) { response in
            if response == 0 { updater.restartToInstall() }
        }
    }

    private var currentVersionText: String {
        String(format: NSLocalizedString("当前版本 %@", comment: ""), ToolService.currentAppVersion)
    }

    @ViewBuilder private var statusText: some View {
        switch updater.status {
        case .idle:
            Text(NSLocalizedString("尚未检查更新", comment: ""))
                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                .foregroundStyle(ThemeColor.kTextSubtlest)
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(NSLocalizedString("检查中…", comment: ""))
            }
            .font(.system(size: SettingsMetrics.rowSubtitleSize))
            .foregroundStyle(ThemeColor.kTextSubtlest)
        case .upToDate:
            Text(NSLocalizedString("已是最新版本", comment: ""))
                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                .foregroundStyle(ThemeColor.kTextSubtlest)
        case .available(let release):
            Text(String(format: NSLocalizedString("发现新版本 %@", comment: ""), release.version))
                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .fixedSize(horizontal: false, vertical: true)
        case .downloading(_, let step):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(step)
            }
            .font(.system(size: SettingsMetrics.rowSubtitleSize))
            .foregroundStyle(ThemeColor.kTextSubtlest)
        case .ready(let staged):
            Text(String(format: NSLocalizedString("新版本 %@ 已就绪，将在你不使用 Asky 时自动完成更新", comment: ""),
                        staged.release.version))
                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .fixedSize(horizontal: false, vertical: true)
        case .installing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(NSLocalizedString("正在安装…", comment: ""))
            }
            .font(.system(size: SettingsMetrics.rowSubtitleSize))
            .foregroundStyle(ThemeColor.kTextSubtlest)
        case .failed(let message):
            Text(message)
                .font(.system(size: SettingsMetrics.errorTextSize))
                .foregroundStyle(ThemeColor.kTextNegative)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var pendingRelease: AppRelease? {
        switch updater.status {
        case .available(let release), .downloading(let release, _): release
        case .ready(let staged): staged.release
        default: nil
        }
    }

    @ViewBuilder private var actionArea: some View {
        HStack(spacing: 8) {
            if let release = pendingRelease {
                SettingsButton(NSLocalizedString("查看发布说明", comment: "")) {
                    _ = ToolService.openLauncherURL(release.pageURL)
                }
            }
            actionButton
        }
    }

    @ViewBuilder private var actionButton: some View {
        switch updater.status {
        case .available(let release):
            SettingsButton(NSLocalizedString("下载更新", comment: ""), isProminent: true) { updater.startDownload(release) }
        case .ready:
            SettingsButton(NSLocalizedString("立即重启", comment: ""), isProminent: true) { confirmingInstall = true }
        case .checking:
            SettingsButton(NSLocalizedString("取消", comment: "")) { updater.cancel() }
        case .downloading:
            SettingsButton(NSLocalizedString("取消下载", comment: "")) { updater.cancel() }
        case .installing:
            SettingsButton(NSLocalizedString("检查更新", comment: "")) {}.disabled(true)
        default:
            SettingsButton(NSLocalizedString("检查更新", comment: "")) {
                updater.startCheck(stage: app.preferences.automaticUpdates && AppUpdater.isSupported)
            }
        }
    }
}

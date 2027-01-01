import SwiftUI
import ToolService

private enum QuickBUActions {
    static var learnMore: DSButton.WidthReference {
        .init(title: L10n.text("了解更多"), style: .banner)
    }
    static var install: DSButton.WidthReference {
        .init(title: L10n.text("安装"), busyTitle: L10n.text("正在安装…"))
    }
}

struct QuickBUBanner: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        DSSectionCard(radius: DSRadius.xxl) {
            HStack(spacing: DSSpacing.md) {
                let shape = DSRadius.shape(DSRadius.concentric(outer: DSRadius.xxl, inset: DSSpacing.sm))
                Image("QuickBUBanner").resizable().frame(width: 88, height: 55)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(DSColor.Border.subtle, lineWidth: DSBorderWidth.hairline))
                    .dsGeometrySample("quickbu-image")
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DSSpacing.cellTextGap) {
                    DSLabel(L10n.text("用 QuickBU 让 Asky 操控浏览器")).dsTextStyle(.bannerTitle)
                    DSLabel(L10n.text("在真实 Chrome 中静默填表、读网页与执行流程"))
                        .dsTextStyle(.cellSubtitle, color: DSColor.Text.secondary)
                        .allowsTightening(true)
                        .minimumScaleFactor(11 / DSTypography.Token.cellSubtitle.fontSize)
                        .dsGeometrySample("quickbu-subtitle")
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                let learn = QuickBUActions.learnMore
                DSButton(title: learn.title, style: learn.style, raisedBanner: true,
                         matchWidth: QuickBUActions.install, action: learnMore)
                    .fixedSize().dsActionProbe("quickbu-learn", action: learnMore)
                    .padding(.leading, DSSpacing.md)
            }
            .padding(DSSpacing.sm).padding(.trailing, DSSpacing.sm)
        }
        .dsGeometrySample("quickbu-banner")
    }

    private func learnMore() { openURL(URL(string: "https://quickbu.pages.dev/")!) }
}

struct QuickBUCell: View {
    @State private var windowActive = false
    let setup: QuickBUSetup
    let toast: SettingsToastModel
    @Binding var enabled: Bool
    let reloadSkills: () async -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        let title = L10n.text("QuickBU 浏览器操控")
        let shouldPoll = windowActive && setup.enabled && !setup.installing
        DSSectionCard {
            DSCell(title: title, artwork: {
                Image("QuickBULogo").resizable().scaledToFit().dsRowIcon()
                    .dsGeometrySample("quickbu-logo")
            }) {
                DSAsyncActivity(busy: setup.installing) { visible in
                    if setup.installed && !visible && !setup.installing {
                        if setup.enabled && setup.connected == false {
                            Button(action: openStore) {
                                DSTag(title: L10n.text("插件故障"), tone: .danger)
                            }
                            .buttonStyle(.pressless)
                            .help(L10n.text("检查 Chrome 扩展是否已安装并开启，点击打开商店"))
                            .dsActionProbe("quickbu-fault", action: openStore)
                        }
                        DSSwitch(title: title, isOn: $enabled)
                    } else {
                        let button = QuickBUActions.install
                        DSButton(title: button.title, style: button.style, loading: setup.installing,
                                 busyTitle: button.busyTitle, matchWidth: QuickBUActions.learnMore, activityVisible: visible,
                                 locked: visible || setup.cliInstalled == nil, action: install)
                            .dsActionProbe("quickbu-install", action: install)
                    }
                }
            }
        }
        .dsGeometrySample("quickbu-cell")
        .background {
            WindowActivityObserver(isActive: Binding(get: { windowActive }, set: { active in
                windowActive = active
                if !active { setup.invalidateHealthRequest() }
            }))
        }
        .task(id: shouldPoll) {
            await setup.pollHealth(active: shouldPoll)
        }
    }

    private func openStore() {
        openURL(URL(string: "https://chromewebstore.google.com/detail/fantuan-browser-bridge/keidiclohiilohaeagacnfgcaagkdigp")!)
    }

    private func install() {
        guard !setup.installing, !setup.installed else { return }
        openStore()
        Task {
            do { try await setup.install() }
            catch QuickBUError.nodeRequired {
                toast.showError(L10n.text("请先安装 Node.js 20 或更高版本，再重试"))
            } catch QuickBUError.skill {
                toast.showError(L10n.text("无法启用 QuickBU，请检查文件夹权限后重试"))
            } catch {
                toast.showError(L10n.text("QuickBU 安装失败，请检查网络后重试"))
            }
            await reloadSkills()
        }
    }
}

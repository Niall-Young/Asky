import AppKit
import SwiftUI
import ToolService

struct QuickBUBanner: View {
    let setup: QuickBUSetup
    let reloadSkills: () async -> Void
    @State private var presented = false

    var body: some View {
        DSSectionCard {
            HStack(spacing: DSSpacing.md) {
                let shape = DSRadius.shape(DSRadius.md)
                Image("QuickBUBanner").resizable().frame(width: 84, height: 50)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(DSColor.Border.divider, lineWidth: DSBorderWidth.hairline))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DSSpacing.cellTextGap) {
                    DSLabel(L10n.text("用 QuickBU 让 Asky 操控你的浏览器")).dsTextStyle(.bannerTitle)
                    DSLabel(L10n.text("在真实 Chrome 中静默完成填表、读网页与多步流程，不抢焦点、自带登录态"))
                        .dsTextStyle(.cellSubtitle, color: DSColor.Text.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                controls.fixedSize()
            }
            .padding(.horizontal, DSSpacing.cardRowHorizontalPadding).padding(.vertical, DSSpacing.sm)
        }
        .dsGeometrySample("quickbu-banner")
        .settingsDialog(isPresented: presented) {
            QuickBUDialog(setup: setup, reloadSkills: reloadSkills) { presented = false }
        }
        .task { await setup.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await setup.refresh() }
        }
    }

    private var controls: some View {
        ZStack(alignment: .trailing) {
            HStack(spacing: DSSpacing.sm) {
                DSTag(title: L10n.text("已就绪"), tone: .success)
                SettingsLinkButton(title: L10n.text("管理"), external: false, action: present)
            }
            .opacity(setup.ready ? 1 : 0).disabled(!setup.ready).accessibilityHidden(!setup.ready)
            HStack(spacing: DSSpacing.sm) {
                DSActivitySlot(busy: setup.checking && !presented)
                DSButton(title: L10n.text("去配置"), action: present)
            }
            .opacity(setup.ready ? 0 : 1).disabled(setup.ready).accessibilityHidden(setup.ready)
        }
        .dsActionProbe("quickbu-open", action: present)
    }

    private func present() { presented = true }
}

struct QuickBUDialog: View {
    let setup: QuickBUSetup
    let reloadSkills: () async -> Void
    let close: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var copied = false
    @State private var refreshing = false

    private var website: SettingsDialogLink {
        SettingsDialogLink(title: L10n.text("访问 QuickBU 官网"), identifier: "quickbu-website", style: .external) {
            openURL(URL(string: "https://quickbu.pages.dev/")!)
        }
    }

    var body: some View {
        DSSettingsDialogTemplate(
            title: L10n.text("QuickBU 浏览器操控（Browser Use）"), width: 560,
            primaryTitle: L10n.text("完成"), primaryAction: close, close: close, leadingLink: website,
            secondaryAction: DSDialogAction(title: L10n.text("刷新状态"), identifier: "quickbu-refresh",
                                            disabled: setup.operation != nil || refreshing, perform: refresh),
            uniformInset: DSSpacing.lg
        ) {
            step(1, L10n.text("安装 QuickBU Chrome 扩展"), L10n.text("沿用 Chrome 登录状态，在独立标签页组中静默操作"),
                 done: setup.status.connected) {
                DSActivitySlot(busy: refreshing)
                if setup.status.connected {
                    DSTag(title: L10n.text("已连接"), tone: .success)
                } else {
                    DSButton(title: L10n.text("打开商店")) {
                        openURL(URL(string: "https://chromewebstore.google.com/detail/fantuan-browser-bridge/keidiclohiilohaeagacnfgcaagkdigp")!)
                    }
                }
            }
            step(2, L10n.text("安装 QuickBU CLI"), cliDetail, done: setup.status.version != nil,
                 failed: setup.error == .installation || setup.error == .nodeRequired) {
                DSAsyncActivity(busy: setup.operation == .install) { visible in
                    if let version = setup.status.version, !visible {
                        DSTag(title: L10n.format("已安装 %@", version), tone: .success)
                    } else {
                        HStack(spacing: DSSpacing.accessoryGap) {
                            SettingsLinkButton(title: copied ? L10n.text("已复制") : L10n.text("复制命令"),
                                               external: false, action: copyCommand)
                                .task(id: copied) {
                                    guard copied else { return }
                                    do { try await Task.sleep(for: .seconds(2)); copied = false } catch {}
                                }
                            DSButton(title: L10n.text("一键安装"), loading: setup.operation == .install,
                                     busyTitle: L10n.text("正在安装…"), activityVisible: visible,
                                     locked: visible || !setup.checked, action: install)
                                .dsActionProbe("quickbu-install", action: install)
                        }
                    }
                }
            }
            step(3, L10n.text("启用 QuickBU AI 技能"), skillDetail, done: setup.skillEnabled,
                 failed: setup.error == .skill) {
                DSAsyncActivity(busy: setup.operation == .enable) { visible in
                    if setup.skillEnabled && !visible {
                        DSTag(title: L10n.text("已启用"), tone: .success)
                    } else {
                        DSButton(title: L10n.text("一键启用"), loading: setup.operation == .enable,
                                 activityVisible: visible, locked: visible, action: enable)
                            .disabled(setup.status.version == nil)
                            .dsActionProbe("quickbu-enable", action: enable)
                    }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                await update()
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
        }
    }

    private func step(_ number: Int, _ title: String, _ detail: String, done: Bool, failed: Bool = false,
                      @ViewBuilder accessory: @escaping () -> some View) -> some View {
        DSSectionCard {
            DSCellLayout(multiline: true) {
                if done {
                    Image(mingCute: "checkmark", size: DSSizing.cellIconSize)
                        .foregroundStyle(DSColor.Icon.success).accessibilityHidden(true)
                } else {
                    DSLabel(String(number)).dsTextStyle(.tag, color: DSColor.Text.secondary)
                        .frame(width: DSSizing.cellIconSize, height: DSSizing.cellIconSize)
                }
            } label: {
                DSLabel(title).dsTextStyle(.cellTitle)
                DSLabel(detail).dsTextStyle(.cellSubtitle, color: failed ? DSColor.Text.danger : DSColor.Text.tertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true).help(detail)
            } accessory: {
                accessory().fixedSize().frame(height: DSSizing.buttonHeight)
            }
            // Keep two lines available when a localized action becomes a shorter status tag.
            .frame(minHeight: DSTypography.Token.cellTitle.lineHeight
                + 2 * DSTypography.Token.cellSubtitle.lineHeight + 2 * DSSpacing.sm)
        }
    }

    private var cliDetail: String {
        switch setup.error {
        case .nodeRequired: L10n.text("请先安装 Node.js 20 或更高版本，再重试")
        case .installation: L10n.text("安装失败，请检查网络或复制命令到终端重试")
        default: L10n.text("让 Asky 通过本机连接 Chrome 扩展")
        }
    }

    private var skillDetail: String {
        if setup.error == .skill { return L10n.text("启用失败，请检查技能目录权限后重试") }
        if setup.status.version == nil && !setup.skillEnabled { return L10n.text("请先完成第 2 步") }
        return L10n.text("让 Asky 在对话中使用 QuickBU")
    }

    private func update() async {
        guard setup.operation == nil else { return }
        await setup.refresh()
        if !Task.isCancelled { await reloadSkills() }
    }

    private func refresh() {
        Task {
            refreshing = true
            await update()
            refreshing = false
        }
    }

    private func install() { run(.install) }
    private func enable() { run(.enable) }
    private func run(_ action: QuickBUSetup.Operation) {
        Task {
            await setup.perform(action)
            await reloadSkills()
        }
    }

    private func copyCommand() {
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(QuickBUCLI.installCommand, forType: .string)
    }
}

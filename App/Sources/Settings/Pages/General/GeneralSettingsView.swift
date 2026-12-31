import AppKit
import SwiftUI
import Theme
import ToolService

/// Both windows and the menu control the same system item. Keep the latest
/// intent visible while a previous ServiceManagement call finishes.
@MainActor @Observable
final class LaunchAtLoginModel {
    static let shared = LaunchAtLoginModel()
    private(set) var status: LaunchAtLoginStatus = .enabled
    private(set) var pending: Bool?
    var isEnabled: Bool { pending ?? (status == .enabled) }
    private var refreshTask: Task<Void, Never>?
    private var completion: ((LaunchAtLoginStatus, String?) -> Void)?
    private let openSettings: () -> Void
    private let query: @Sendable () -> LaunchAtLoginStatus
    private let write: @Sendable (Bool) throws -> LaunchAtLoginStatus

    init(query: @escaping @Sendable () -> LaunchAtLoginStatus = ToolService.queryLaunchAtLoginStatus,
         write: @escaping @Sendable (Bool) throws -> LaunchAtLoginStatus = ToolService.setLaunchAtLogin,
         openSettings: @escaping () -> Void = { ToolService.openLoginItemSettings() }) {
        self.openSettings = openSettings
        self.query = query
        self.write = write
    }

    func refresh() {
        // Launch, activation and Settings can overlap during a single system query.
        guard pending == nil, refreshTask == nil else { return }
        refreshTask = Task { [query] in
            let current = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async { continuation.resume(returning: query()) }
            }
            guard !Task.isCancelled else { return }
            refreshTask = nil
            status = current
        }
    }

    func setEnabled(_ enabled: Bool, completion: @escaping (LaunchAtLoginStatus, String?) -> Void) {
        refreshTask?.cancel()
        refreshTask = nil
        let writing = pending != nil
        pending = enabled
        self.completion = completion
        guard !writing else { return }
        Task { [write, query] in
            while let requested = pending {
                let (actual, message) = await Task.detached(priority: .userInitiated) {
                    do { return (try write(requested), nil as String?) }
                    catch { return (query(), error.localizedDescription) }
                }.value
                guard pending == requested else { continue }
                status = actual
                pending = nil
                let notify = self.completion
                self.completion = nil
                notify?(actual, message)
                return
            }
        }
    }
}

struct GeneralSettingsView: View {
    @Bindable var app: AppModel
    var body: some View {
        ScrollViewReader { proxy in
            DSSettingsPageTemplate(tab: .general) {
                DSFormCardBlock(heading: NSLocalizedString("启动", comment: "")) {
                    LaunchAtLoginRow(app: app, inCard: true)
                        .settingsHighlightTarget("general-launch", router: app.settingsRouter)
                    preference(L10n.text("显示菜单栏图标"), $app.preferences.showMenuBarIcon)
                        .settingsHighlightTarget("general-menu-bar", router: app.settingsRouter)
                    preference(L10n.text("在 Dock 栏显示"), $app.preferences.showDockIcon)
                        .settingsHighlightTarget("general-dock", router: app.settingsRouter)
                    GlobalShortcutRow(app: app, slot: .launcher)
                    LauncherInputSourceSetting(selection: $app.preferences.launcherInputSourceID)
                        .settingsHighlightTarget("general-launcher-input-source", router: app.settingsRouter)
                    LauncherPopToRootSetting(selection: $app.preferences.launcherPopToRootBehavior)
                        .settingsHighlightTarget("general-pop-to-root", router: app.settingsRouter)
                }

                DSFormCardBlock(heading: NSLocalizedString("外观", comment: "")) {
                    DSCell(title: NSLocalizedString("应用主题", comment: "")) {
                        DSSelect(selection: $app.preferences.appearance, options: [
                            ("system", NSLocalizedString("跟随系统", comment: "")),
                            ("light", NSLocalizedString("浅色", comment: "")),
                            ("dark", NSLocalizedString("深色", comment: ""))
                        ]).fixedSize()
                    }
                    .settingsHighlightTarget("general-appearance", router: app.settingsRouter)

                    DSCell(title: NSLocalizedString("品牌色", comment: "")) {
                        BrandColorPicker(selection: $app.brandColor)
                    }
                    .settingsHighlightTarget("general-brand", router: app.settingsRouter)
                    if SurfaceCompatibility.supportsLiquidGlass {
                        preference(L10n.text("液态玻璃"), $app.preferences.liquidGlass)
                    }
                    LauncherWindowModeSetting(selection: $app.preferences.launcherWindowMode)
                        .settingsHighlightTarget("general-window-mode", router: app.settingsRouter)
                    DSCell(title: NSLocalizedString("应用语言", comment: "")) {
                        DSSelect(selection: Binding(
                            get: { app.preferences.language },
                            set: { language in
                                app.preferences.language = language
                                if language != app.launchLanguage {
                                    app.settingsToast.showSuccess(NSLocalizedString("已保存，下次启动生效。", comment: ""))
                                }
                            }
                        ), options: [
                            (ApplicationLanguage.system, NSLocalizedString("跟随系统", comment: "")),
                            (ApplicationLanguage.simplifiedChinese, "简体中文"),
                            (ApplicationLanguage.traditionalChinese, "繁體中文"),
                            (ApplicationLanguage.english, "English"),
                            (ApplicationLanguage.japanese, "日本語"),
                            (ApplicationLanguage.korean, "한국어"),
                            (ApplicationLanguage.spanish, "Español"),
                            (ApplicationLanguage.french, "Français"),
                            (ApplicationLanguage.portuguese, "Português")
                        ]).fixedSize()
                    }
                    .settingsHighlightTarget("general-language", router: app.settingsRouter)
                }

                if !app.commandLinkGrants.labels.isEmpty {
                    DSFormCardBlock(heading: L10n.text("已允许的深层链接"), inset: DSSpacing.cardRowHorizontalPadding) {
                        ForEach(app.commandLinkGrants.labels.keys.sorted(), id: \.self) { key in
                            let title = app.commandLinkGrants.labels[key] ?? ""
                            DSCompactListRow(title: title, remove: { app.commandLinkGrants.revoke(key) })
                                .help(title)
                                .accessibilityAction(named: Text(L10n.text("撤销授权"))) {
                                    app.commandLinkGrants.revoke(key)
                                }
                        }
                    }
                }
            }
            .environment(\.settingsScrollProxy, proxy)
        }
    }

    private func preference(_ title: String, _ value: Binding<Bool>) -> some View {
        DSCell(title: title) { DSSwitch(title: title, isOn: value) }
    }
}

struct LaunchAtLoginRow: View {
    let app: AppModel
    var inCard = false
    private var login: LaunchAtLoginModel { app.settingsLoginItem }

    var body: some View {
        // Track the pending value and the system readback in this view's observation scope.
        let enabled = login.isEnabled
        let title = L10n.text("登录时启动")
        let binding = Binding(get: { enabled }, set: { login.setFromSettings($0, toast: app.settingsToast) })
        Group {
            if inCard {
                DSCell(title: title) {
                    DSActivitySlot(busy: login.pending != nil)
                    DSSwitch(title: title, isOn: binding).dsInteractionLocked(login.pending != nil)
                        .accessibilityIdentifier("settings-launch-at-login")
                }
            } else {
                // Onboarding supplies its own card and insets.
                Toggle(title, isOn: binding).toggleStyle(.settingsSwitch)
                    .accessibilityIdentifier("settings-launch-at-login")
            }
        }
        .onAppear { login.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            login.refresh()
        }
    }
}

extension LaunchAtLoginModel {
    func setFromSettings(_ enabled: Bool, toast: SettingsToastModel) {
        setEnabled(enabled) { [openSettings] status, _ in
            guard enabled, status != .enabled else { return }
            let approval = status == .requiresApproval
            let message = approval
                ? NSLocalizedString("请在系统设置中允许 Asky 登录时启动。", comment: "")
                : NSLocalizedString("无法确认登录项状态，请在系统设置中检查。", comment: "")
            toast.show(message, kind: approval ? .warning : .error,
                       actionTitle: NSLocalizedString("打开登录项设置", comment: ""), action: openSettings)
        }
    }
}

private struct LauncherInputSourceSetting: View {
    @Binding var selection: String?
    @State private var sources: [(String, String)] = []

    private var options: [(String?, String)] {
        var result: [(String?, String)] = [(nil, NSLocalizedString("不切换", comment: ""))]
        if let selection, !sources.contains(where: { $0.0 == selection }) {
            result.append((selection, NSLocalizedString("不可用", comment: "")))
        }
        result += sources.map { ($0.0, $0.1) }
        return result
    }

    var body: some View {
        DSCell(title: NSLocalizedString("启动器输入法", comment: "")) {
            DSSelect(selection: $selection, options: options).fixedSize()
        }
        .onAppear { sources = KeyboardInputSources.choices() }
        .onReceive(
            DistributedNotificationCenter.default()
                .publisher(for: KeyboardInputSources.enabledDidChange)
                .receive(on: DispatchQueue.main)
        ) { _ in
            sources = KeyboardInputSources.choices()
        }
    }
}

private struct LauncherPopToRootSetting: View {
    @Binding var selection: LauncherPopToRootBehavior

    private var options: [(LauncherPopToRootBehavior, String)] {
        [
            (.immediately, NSLocalizedString("立即", comment: "")),
            (.oneMinute, NSLocalizedString("1 分钟后", comment: "")),
            (.fiveMinutes, NSLocalizedString("5 分钟后", comment: "")),
            (.tenMinutes, NSLocalizedString("10 分钟后", comment: "")),
            (.never, NSLocalizedString("永不", comment: "")),
        ]
    }

    var body: some View {
        DSCell(title: NSLocalizedString("自动返回首页", comment: "")) {
            DSSelect(selection: $selection, options: options).fixedSize()
        }
    }
}

private struct LauncherWindowModeSetting: View {
    @Binding var selection: LauncherWindowMode

    var body: some View {
        HStack(alignment: .top, spacing: DSSpacing.xxl) {
            DSLabel(L10n.text("窗口模式")).dsTextStyle(.cellTitle)
            Spacer(minLength: DSSpacing.lg)
            HStack(spacing: DSSpacing.lg) {
                LauncherWindowModeCard(mode: .compact, selected: selection == .compact) {
                    selection = .compact
                }
                LauncherWindowModeCard(mode: .expanded, selected: selection == .expanded) {
                    selection = .expanded
                }
            }
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
        .padding(.vertical, DSSpacing.md)
        .dsRowBoundary()
    }
}

private struct LauncherWindowModeCard: View {
    let mode: LauncherWindowMode
    let selected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var title: String {
        switch mode {
        case .compact: NSLocalizedString("简洁", comment: "")
        case .expanded: NSLocalizedString("展开", comment: "")
        }
    }

    var body: some View {
        SettingsIllustrationCard(assetName: assetName, title: title, selected: selected, action: action)
            .accessibilityIdentifier("launcher-window-mode-\(mode.rawValue)")
    }

    private var assetName: String {
        switch mode {
        case .compact: scheme == .dark ? "LauncherModeCompactDark" : "LauncherModeCompactLight"
        case .expanded: scheme == .dark ? "LauncherModeExpandedDark" : "LauncherModeExpandedLight"
        }
    }
}

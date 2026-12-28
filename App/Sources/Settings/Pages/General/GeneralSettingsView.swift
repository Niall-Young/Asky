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
        SettingsPageScaffold {
            SettingsTitlebarDragArea()
        } content: {
            SettingsForm {
                Section(NSLocalizedString("启动", comment: "")) {
                    GlobalShortcutRow(app: app, slot: .launcher)
                    LauncherInputSourceSetting(selection: $app.preferences.launcherInputSourceID)
                        .settingsHighlightTarget("general-launcher-input-source", router: app.settingsRouter)
                    LauncherPopToRootSetting(selection: $app.preferences.launcherPopToRootBehavior)
                        .settingsHighlightTarget("general-pop-to-root", router: app.settingsRouter)
                    Toggle(NSLocalizedString("显示菜单栏图标", comment: ""), isOn: $app.preferences.showMenuBarIcon)
                    .settingsHighlightTarget("general-menu-bar", router: app.settingsRouter)
                    Toggle(NSLocalizedString("在 Dock 栏显示", comment: ""), isOn: $app.preferences.showDockIcon)
                    .settingsHighlightTarget("general-dock", router: app.settingsRouter)
                    LaunchAtLoginRow(app: app)
                        .settingsHighlightTarget("general-launch", router: app.settingsRouter)
                }

                Section(NSLocalizedString("外观", comment: "")) {
                    LabeledContent(NSLocalizedString("应用主题", comment: "")) {
                        SettingsChoice(selection: $app.preferences.appearance, options: [
                            ("system", NSLocalizedString("跟随系统", comment: "")),
                            ("light", NSLocalizedString("浅色", comment: "")),
                            ("dark", NSLocalizedString("深色", comment: ""))
                        ]).fixedSize()
                    }
                    .settingsHighlightTarget("general-appearance", router: app.settingsRouter)

                    LabeledContent(NSLocalizedString("品牌色", comment: "")) {
                        BrandColorPicker(selection: $app.brandColor)
                    }
                    .settingsHighlightTarget("general-brand", router: app.settingsRouter)
                    if SurfaceCompatibility.supportsLiquidGlass {
                        Toggle(NSLocalizedString("液态玻璃", comment: ""), isOn: $app.preferences.liquidGlass)
                    }
                    LauncherWindowModeSetting(selection: $app.preferences.launcherWindowMode)
                        .settingsHighlightTarget("general-window-mode", router: app.settingsRouter)
                    LabeledContent(NSLocalizedString("应用语言", comment: "")) {
                        SettingsChoice(selection: Binding(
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
                    Section(L10n.text("已允许的深层链接")) {
                        ForEach(app.commandLinkGrants.labels.keys.sorted(), id: \.self) { key in
                            LabeledContent {
                                SettingsButton(L10n.text("撤销授权")) { app.commandLinkGrants.revoke(key) }
                            } label: {
                                Text(app.commandLinkGrants.labels[key] ?? "").fileNameLineLimit(2)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct LaunchAtLoginRow: View {
    let app: AppModel
    private var login: LaunchAtLoginModel { app.settingsLoginItem }

    var body: some View {
        // Track the pending value and the system readback in this view's observation scope.
        let enabled = login.isEnabled
        Toggle(NSLocalizedString("登录时启动", comment: ""), isOn: Binding(
            get: { enabled },
            set: { login.setFromSettings($0, toast: app.settingsToast) }
        ))
        .toggleStyle(.settingsSwitch)
        // A failed write can finish before the native switch completes its animation.
        // Reconcile its thumb with the last settled system value.
        .id(enabled)
        .accessibilityIdentifier("settings-launch-at-login")
        .onAppear { login.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            login.refresh()
        }
    }
}

extension LaunchAtLoginModel {
    func setFromSettings(_ enabled: Bool, toast: SettingsToastModel) {
        setEnabled(enabled) { [openSettings] status, error in
            switch status {
            case .requiresApproval, .notFound, .unknown:
                let approval = status == .requiresApproval
                let message = approval
                    ? NSLocalizedString("请在系统设置中允许 Asky 登录时启动。", comment: "")
                    : NSLocalizedString("无法确认登录项状态，请在系统设置中检查。", comment: "")
                toast.show(message, kind: approval ? .warning : .error,
                           actionTitle: NSLocalizedString("打开登录项设置…", comment: ""), action: openSettings)
            case .enabled, .notRegistered:
                if let error { toast.showError(error) }
            }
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
        LabeledContent(NSLocalizedString("启动器输入法", comment: "")) {
            SettingsChoice(selection: $selection, options: options).fixedSize()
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
        LabeledContent(NSLocalizedString("自动返回首页", comment: "")) {
            SettingsChoice(selection: $selection, options: options).fixedSize()
        }
    }
}

private struct LauncherWindowModeSetting: View {
    @Binding var selection: LauncherWindowMode

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            Text(NSLocalizedString("窗口模式", comment: ""))
            Spacer(minLength: 16)
            HStack(spacing: 14) {
                LauncherWindowModeCard(mode: .compact, selected: selection == .compact) {
                    selection = .compact
                }
                LauncherWindowModeCard(mode: .expanded, selected: selection == .expanded) {
                    selection = .expanded
                }
            }
        }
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

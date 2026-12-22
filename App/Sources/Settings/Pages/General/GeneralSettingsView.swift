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
    private var refreshTask: Task<Void, Never>?
    private var completion: ((LaunchAtLoginStatus, String?) -> Void)?
    private let query: @Sendable () -> LaunchAtLoginStatus
    private let write: @Sendable (Bool) throws -> LaunchAtLoginStatus

    init(query: @escaping @Sendable () -> LaunchAtLoginStatus = ToolService.queryLaunchAtLoginStatus,
         write: @escaping @Sendable (Bool) throws -> LaunchAtLoginStatus = ToolService.setLaunchAtLogin) {
        self.query = query
        self.write = write
    }

    func refresh() {
        guard pending == nil else { return }
        refreshTask?.cancel()
        refreshTask = Task { [query] in
            let current = await Task.detached(priority: .userInitiated, operation: query).value
            guard !Task.isCancelled else { return }
            status = current
        }
    }

    func setEnabled(_ enabled: Bool, completion: @escaping (LaunchAtLoginStatus, String?) -> Void) {
        refreshTask?.cancel()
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
                    LabeledContent {
                        SettingsChoice(selection: $app.preferences.language, options: [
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
                    } label: {
                        SettingsRowLabel(
                            title: NSLocalizedString("应用语言", comment: ""),
                            subtitle: app.preferences.language != app.launchLanguage
                                ? NSLocalizedString("已保存，下次启动生效。", comment: "")
                                : nil
                        )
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
    private let login = LaunchAtLoginModel.shared
    private var loginStatus: LaunchAtLoginStatus { login.status }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { login.pending ?? (loginStatus == .enabled) },
                set: { on in
                    login.setEnabled(on) { _, error in
                        if let error { app.settingsToast.showError(error) }
                    }
                }
            )) {
                SettingsRowLabel(
                    title: NSLocalizedString("登录时启动", comment: ""),
                    subtitle: loginStatusSubtitle?.text,
                    subtitleColor: loginStatusSubtitle?.color ?? .kTextSubtlest
                )
            }
            if showsLoginItemSettingsButton {
                SettingsButton(NSLocalizedString("打开登录项设置…", comment: "")) {
                    ToolService.openLoginItemSettings()
                }
            }
        }
        .toggleStyle(.settingsSwitch)
        .onAppear { login.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            login.refresh()
        }
    }

    private var loginStatusSubtitle: (text: String, color: ThemeColor)? {
        switch loginStatus {
        case .requiresApproval:
            return (NSLocalizedString("请在系统设置中允许 Asky 登录时启动。", comment: ""), .kTextSubtlest)
        case .notFound, .unknown:
            return (NSLocalizedString("无法确认登录项状态，请在系统设置中检查。", comment: ""), .kWarning)
        case .enabled, .notRegistered:
            return nil
        }
    }

    private var showsLoginItemSettingsButton: Bool {
        loginStatus == .requiresApproval || loginStatus == .notFound || loginStatus == .unknown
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
        .onReceive(DistributedNotificationCenter.default().publisher(for: KeyboardInputSources.enabledDidChange)) { _ in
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
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var title: String {
        switch mode {
        case .compact: NSLocalizedString("简洁", comment: "")
        case .expanded: NSLocalizedString("展开", comment: "")
        }
    }

    private var borderColor: Color {
        if selected {
            return SolidWindowPalette.actionFill(scheme).opacity(contrast == .increased ? 1 : 0.85)
        }
        if hovered {
            return SettingsPalette.focusBorder(scheme, contrast: contrast)
        }
        return ThemeColor.kBorder.color(for: scheme)
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(assetName)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 138, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .inset(by: scheme == .light && (selected || hovered) ? -3 : 0)
                            .strokeBorder(borderColor, lineWidth: selected ? (contrast == .increased ? 2 : 1.5) : 1)
                    }
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : 0.08), radius: selected ? 6 : 3, y: 2)
                Text(title)
                    .font(.system(size: SettingsMetrics.rowTitleSize, weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? ThemeColor.kText.color(for: scheme) : ThemeColor.kTextSubtle.color(for: scheme))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("launcher-window-mode-\(mode.rawValue)")
    }

    private var assetName: String {
        switch mode {
        case .compact: scheme == .dark ? "LauncherModeCompactDark" : "LauncherModeCompactLight"
        case .expanded: scheme == .dark ? "LauncherModeExpandedDark" : "LauncherModeExpandedLight"
        }
    }
}

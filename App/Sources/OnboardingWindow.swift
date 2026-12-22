import AppKit
import Combine
import Contracts
import SwiftUI
import Theme
import ToolService

@MainActor @Observable
final class OnboardingFlow {
    enum Step: Int, CaseIterable { case welcome, shortcut, permissions, ai, ready }
    enum Action { case back, next, skip, launcherHotKey }
    enum Outcome { case stay, dismiss, openLauncher }

    private(set) var step: Step = .welcome

    func handle(_ action: Action) -> Outcome {
        switch action {
        case .back:
            step = Step(rawValue: step.rawValue - 1) ?? .welcome
        case .skip where step == .welcome:
            return .dismiss
        case .launcherHotKey:
            return step == .ready ? .openLauncher : .stay
        case .next, .skip:
            guard let next = Step(rawValue: step.rawValue + 1) else { return .openLauncher }
            step = next
        }
        return .stay
    }
}

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let app: AppModel
    private let dock: DockVisibilityController
    private let openLauncher: () -> Void
    private var window: SettingsEditingWindow?
    private var flow = OnboardingFlow()

    init(app: AppModel, dock: DockVisibilityController, openLauncher: @escaping () -> Void) {
        self.app = app
        self.dock = dock
        self.openLauncher = openLauncher
    }

    var isOpen: Bool { window != nil }

    func show(presentation: WindowPresentation) {
        if let window {
            presentation.show(window, level: .floating)
            return
        }
        flow = OnboardingFlow()
        let frame = NSRect(x: 0, y: 0, width: 720, height: 520)
        let window = SettingsEditingWindow(contentRect: frame,
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = L10n.text("欢迎使用 Asky")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        SettingsWindow.hideStandardWindowButtons(on: window)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.collectionBehavior = [.moveToActiveSpace, .primary]
        window.delegate = self
        window.onReturn = { [weak self] in self?.navigate(.next) }
        let view = OnboardingView(app: app, flow: flow, navigate: { [weak self] in self?.navigate($0) },
                                  close: { [weak self] in self?.close() })
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.frame = frame
        window.contentView = WindowSurface.glassContentView(host, cornerRadius: OnboardingView.radius)
        WindowSurface.register(window)
        window.setContentSize(frame.size)
        window.center()
        self.window = window
        dock.onboardingOpen = true
        presentation.show(window, level: .floating)
    }

    func close() { window?.close() }

    // Keep System Settings and other apps unobstructed while the user grants access.
    func windowDidResignKey(_ notification: Notification) { window?.level = .normal }
    func windowDidBecomeKey(_ notification: Notification) { window?.level = .floating }

    func windowWillClose(_ notification: Notification) {
        window?.makeFirstResponder(nil)
        window = nil
        if !app.preferences.hasCompletedOnboarding { app.preferences.hasCompletedOnboarding = true }
        dock.onboardingOpen = false
    }

    func handleLauncherHotKey() -> Bool {
        guard isOpen, flow.handle(.launcherHotKey) == .openLauncher else { return false }
        finish()
        return true
    }

    private func navigate(_ action: OnboardingFlow.Action) {
        guard isOpen else { return }
        switch flow.handle(action) {
        case .stay: break
        case .dismiss: close()
        case .openLauncher: finish()
        }
    }

    private func finish() {
        close()
        openLauncher()
    }
}

private struct OnboardingView: View {
    static let radius: CGFloat = 24
    let app: AppModel
    let flow: OnboardingFlow
    let navigate: (OnboardingFlow.Action) -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Group {
                switch flow.step {
                case .welcome: welcome
                case .shortcut: shortcut
                case .permissions: permissions
                case .ai: OnboardingAIView(app: app)
                case .ready: ready
                }
            }
            .frame(maxWidth: 554, maxHeight: .infinity)
            .overlay(alignment: .bottom) { SettingsToastOverlay(model: app.settingsToast) }
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .font(.system(size: 14))
        .foregroundStyle(ThemeColor.kText)
        .environment(app.settingsToast)
        .windowSurfaceBackground(in: RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
    }

    private var header: some View {
        ZStack {
            WindowDragArea()
            HStack(spacing: 7) {
                ForEach(OnboardingFlow.Step.allCases, id: \.self) { step in
                    Capsule()
                        .fill(ThemeColor.kText)
                        .opacity(step == flow.step ? 0.75 : 0.18)
                        .frame(width: step == flow.step ? 18 : 6, height: 6)
                }
            }
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(flow.step.rawValue + 1) / \(OnboardingFlow.Step.allCases.count)")
        }
        .overlay(alignment: .trailing) { SettingsWindowCloseButton(action: close).padding(.trailing, 14) }
        .frame(height: 60)
    }

    private var footer: some View {
        HStack(spacing: 16) {
            if flow.step == .welcome {
                BackupImportButton(app: app, title: L10n.text("从备份导入"))
            } else {
                SettingsButton(L10n.text("上一步")) { navigate(.back) }
            }
            Spacer()
            if flow.step != .ready {
                Button(skipTitle) { navigate(.skip) }
                    .buttonStyle(.pressless)
                    .foregroundStyle(ThemeColor.kTextSubtle)
            }
            Button { navigate(.next) } label: {
                HStack(spacing: 10) {
                    Text(primaryTitle).fontWeight(.medium)
                    Image(mingCute: "return", size: 14).accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .frame(minWidth: 112, minHeight: 38)
            }
            .buttonStyle(SolidActionButtonStyle(prominent: true, radius: 11))
        }
        .padding(.horizontal, 26)
        .frame(height: 82)
    }

    private var primaryTitle: String {
        switch flow.step {
        case .welcome: L10n.text("开始设置")
        case .ready: L10n.text("打开 Asky")
        default: L10n.text("继续")
        }
    }

    private var skipTitle: String {
        switch flow.step {
        case .welcome: L10n.text("跳过引导")
        case .permissions: L10n.text("稍后设置")
        case .ai: L10n.text("稍后再说")
        default: L10n.text("跳过")
        }
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().scaledToFit()
                .frame(width: 124, height: 124)
                .background {
                    RadialGradient(colors: [BrandTheme.shared.color.tint.opacity(0.30), .clear],
                                   center: .center, startRadius: 12, endRadius: 156)
                        .frame(width: 320, height: 320)
                        .allowsHitTesting(false)
                }
                .accessibilityHidden(true)
                .padding(.bottom, 6)
            Text(L10n.text("欢迎使用 Asky")).font(.system(size: 32, weight: .semibold))
            Text(L10n.text("搜索、剪贴板与 AI，一个快捷键呼出"))
                .font(.system(size: 17)).foregroundStyle(ThemeColor.kTextSubtle)
            Text(L10n.text("本地搜索与剪贴板完全在本地运行，离线可用，数据不上传服务器"))
                .font(.system(size: 13)).foregroundStyle(ThemeColor.kTextSubtlest)
                .padding(.top, 16)
        }
        .multilineTextAlignment(.center)
    }

    private var shortcut: some View {
        let coordinator = app.shortcutCoordinator
        let status = coordinator.status(for: .launcher)
        return VStack(spacing: 22) {
            OnboardingTitle(text: L10n.text("设置呼出快捷键"))
            HotKeyRecorder(label: app.preferences.launcherHotKey.label, allowsPlainKey: false,
                           allowsDoubleTapModifier: true, onRecordingChange: app.onHotKeyRecordingChange,
                           apply: { code, modifiers, label in
                               coordinator.applyGlobal(.launcher, code: code, modifiers: modifiers, label: label)
                           }, prominent: true)
                .onboardingCard()
            if !status.isEmpty, status != L10n.text("已注册") {
                Text(status).foregroundStyle(ThemeColor.kTextNegative)
            }
            Text(L10n.text("保留 ⌥Space，或点击上方录制新快捷键。要使用 ⌘Space，请先在系统设置中停用 Spotlight 快捷键"))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            LaunchAtLoginRow(app: app)
                .padding(16)
                .onboardingCard()
        }
    }

    private var permissions: some View {
        VStack(spacing: 16) {
            OnboardingTitle(text: L10n.text("授予核心权限")).padding(.bottom, 10)
            permission(.accessibility, detail: L10n.text("剪贴板自动粘贴、窗口分屏与窗口搜索、文本片段展开、快速操作自动替换"))
            permission(.fullDiskAccess, detail: L10n.text("索引桌面、文稿与下载目录中的本地文件"))
        }
    }

    private func permission(_ permission: SystemPermission, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if permission == .fullDiskAccess {
                    OnboardingDiskAccessRow(toast: app.settingsToast)
                } else {
                    FeaturePermissionRow(permission: permission, toast: app.settingsToast)
                }
            }
            .font(.system(size: 15, weight: .medium))
            .frame(minHeight: 32)
            Text(detail)
                .foregroundStyle(ThemeColor.kTextSubtle)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .onboardingCard()
    }

    private var ready: some View {
        let prefs = app.preferences
        return VStack(spacing: 22) {
            OnboardingTitle(text: L10n.text("准备就绪"))
            if !prefs.launcherHotKey.label.isEmpty, app.hotKeyStatus == L10n.text("已注册") {
                HStack(spacing: 10) {
                    Text(L10n.text("现在试试快捷键"))
                    LauncherActionKeyCap(value: prefs.launcherHotKey.label)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(prefs.launcherHotKey.label)
            }
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    reference(L10n.text("快速搜索"), prefs.launcherHotKey)
                    reference(L10n.text("剪贴板历史"), prefs.clipboardHotKey, keyword: app.commandKeyword("clipboard"))
                }
                GridRow {
                    reference(L10n.text("AI 对话"), prefs.agentHotKey)
                    reference(L10n.text("记事本"), prefs.notepadHotKey)
                }
            }
            HStack(spacing: 8) {
                LauncherActionKeyCap(value: "⌘ K")
                Text(L10n.text("更多操作"))
                LauncherActionKeyCap(value: "⌘ ,").padding(.leading, 12)
                Text(L10n.text("打开设置"))
            }
            .font(.system(size: 13))
            .foregroundStyle(ThemeColor.kTextSubtle)
        }
    }

    private func reference(_ title: String, _ shortcut: LauncherActionShortcut?, keyword: String = "") -> some View {
        let label = shortcut?.label ?? ""
        return HStack(spacing: 6) {
            Text(title)
            Spacer(minLength: 0)
            if !keyword.isEmpty {
                Text(keyword)
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(ThemeColor.kTextSubtle)
            }
            if label.isEmpty && keyword.isEmpty {
                Text(L10n.text("未设置")).foregroundStyle(ThemeColor.kTextSubtlest)
            } else if !label.isEmpty {
                LauncherActionKeyCap(value: label)
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 58)
        .onboardingCard()
        .accessibilityElement(children: .combine)
        .accessibilityValue([keyword, label].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

/// The drag-assistance window polls while waiting for a grant. Open the pane directly
/// for Full Disk Access so checking chat.db is limited to appearance and return.
private struct OnboardingDiskAccessRow: View {
    let toast: SettingsToastModel
    @State private var model = PermissionSettingsModel()

    var body: some View {
        let state = model.states[.fullDiskAccess]
        HStack {
            PermissionSettingsLabel(title: SystemPermission.fullDiskAccess.title, state: state,
                                    trailingBadge: state == .authorized)
            if state == nil {
                Spacer()
                SettingsActivityIndicator()
            } else if state != .authorized {
                Spacer()
                SettingsButton(L10n.text("去授权")) {
                    do { try SystemPermissions.openSettings(.fullDiskAccess) }
                    catch { toast.showError(error.localizedDescription) }
                }
            }
        }
        .task { await model.refresh([.fullDiskAccess]) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refresh([.fullDiskAccess]) }
        }
    }
}

private struct OnboardingAIView: View {
    @Bindable var app: AppModel
    @State private var editing = false

    var body: some View {
        VStack(spacing: 14) {
            OnboardingTitle(text: L10n.text("连接 AI（可选）"))
            Text(L10n.text("无需配置 AI，也能使用本地搜索与剪贴板"))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .multilineTextAlignment(.center)
            AskyScrollView {
                VStack(spacing: 0) {
                    ForEach(LocalAIProvider.allCases, id: \.self) { provider in
                        if provider != LocalAIProvider.allCases.first { Divider() }
                        LocalAIProviderRow(app: app, provider: provider, result: $app.localCatalogs[provider])
                            .frame(minHeight: 46)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }
            .frame(height: 204)
            .onboardingCard()
            SettingsButton(L10n.text("添加 API 供应商")) { editing = true }
        }
        .settingsDialog(isPresented: editing) {
            ModelProfileEditorDialog(app: app, initialProfileID: nil, onSaved: { _ in
                editing = false
                app.settingsToast.showSuccess(L10n.text("已保存"))
            }, close: { editing = false })
        }
    }
}

private struct OnboardingTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 26, weight: .semibold))
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
    }
}

private extension View {
    func onboardingCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return background(shape.fill(ThemeColor.kBackgroundNeutral))
            .overlay(shape.strokeBorder(ThemeColor.kBorder, lineWidth: 1).allowsHitTesting(false))
    }
}

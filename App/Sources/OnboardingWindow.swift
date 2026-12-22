import AppKit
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
    var contentOpacity = 1.0
    let recordsCompletion: Bool

    init(preview: Bool = false) {
        recordsCompletion = !preview
    }

    func shouldAnimateEntrance(completed: Bool, reduceMotion: Bool) -> Bool {
        step == .welcome && !reduceMotion && (!completed || !recordsCompletion)
    }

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
    private let launcher: LauncherController
    private var window: SettingsEditingWindow?
    private var flow = OnboardingFlow()
    private let entrance = OnboardingEntrance()

    init(app: AppModel, dock: DockVisibilityController, launcher: LauncherController) {
        self.app = app
        self.dock = dock
        self.launcher = launcher
    }

    var isOpen: Bool { window != nil }

    func show(presentation: WindowPresentation, preview: Bool = false) {
        if let window {
            entrance.finish()
            presentation.show(window, level: .floating)
            return
        }
        // Compile in parallel with window setup so the first frame can use Metal.
        _ = OnboardingMetal.shared
        flow = OnboardingFlow(preview: preview)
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
        // The custom header occupies the full-size window's transparent title bar.
        host.safeAreaRegions = []
        host.frame = frame
        window.contentView = WindowSurface.solidContentView(host, cornerRadius: OnboardingView.radius)
        WindowSurface.register(window)
        window.setContentSize(frame.size)
        window.center()
        // NSWindow.center() biases the window upward. The opening starts at the display midpoint.
        if let screen = window.screen, screen.visibleFrame.height >= window.frame.height {
            let centered = NSRect(x: screen.frame.midX - window.frame.width / 2,
                                  y: screen.frame.midY - window.frame.height / 2,
                                  width: window.frame.width, height: window.frame.height)
            window.setFrame(window.constrainFrameRect(centered, to: screen), display: false)
        }
        self.window = window
        dock.onboardingOpen = true
        presentation.show(window, level: .floating) { [weak self] window, alpha in
            if let self, self.window === window, self.flow.shouldAnimateEntrance(
                completed: self.app.preferences.hasCompletedOnboarding,
                reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ) {
                self.entrance.start(window: window, flow: self.flow)
            }
            window.alphaValue = alpha
        }
    }

    func close() { window?.close() }

    // Keep System Settings and other apps unobstructed while the user grants access.
    func windowDidResignKey(_ notification: Notification) {
        entrance.finish()
        window?.level = .normal
    }
    func windowDidBecomeKey(_ notification: Notification) { window?.level = .floating }

    func windowWillClose(_ notification: Notification) {
        entrance.finish()
        window?.makeFirstResponder(nil)
        window = nil
        if flow.recordsCompletion && !app.preferences.hasCompletedOnboarding {
            app.preferences.hasCompletedOnboarding = true
        }
        dock.onboardingOpen = false
    }

    func handleLauncherHotKey() -> Bool {
        guard isOpen, flow.handle(.launcherHotKey) == .openLauncher else { return false }
        finish()
        return true
    }

    private func navigate(_ action: OnboardingFlow.Action) {
        guard isOpen else { return }
        entrance.finish()
        switch flow.handle(action) {
        case .stay: break
        case .dismiss: close()
        case .openLauncher: finish()
        }
    }

    private func finish() {
        dock.handOffToLauncher(closeOnboarding: close, showLauncher: launcher.showSearch(onDismiss:))
    }
}

struct OnboardingView: View {
    nonisolated static let radius: CGFloat = 24
    static let headerHeight: CGFloat = 48
    let app: AppModel
    let flow: OnboardingFlow
    let navigate: (OnboardingFlow.Action) -> Void
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var pageAnimation: Animation? {
        reduceMotion ? nil : .timingCurve(0.22, 0.72, 0.24, 1, duration: 0.28)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            OnboardingPages(position: CGFloat(flow.step.rawValue), content: stepContent)
                .animation(pageAnimation, value: flow.step)
                .clipped()
                .overlay(alignment: .bottom) { SettingsToastOverlay(model: app.settingsToast) }
            footer
        }
        .opacity(flow.contentOpacity)
        .allowsHitTesting(flow.contentOpacity == 1)
        .font(.system(size: 13))
        .foregroundStyle(ThemeColor.kText)
        .environment(app.settingsToast)
        .background {
            OnboardingBackdrop(position: Double(flow.step.rawValue))
                .animation(pageAnimation, value: flow.step)
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .solidWindowBackground(in: RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
    }

    @ViewBuilder private func stepContent(_ step: OnboardingFlow.Step) -> some View {
        switch step {
        case .welcome: OnboardingWelcome()
        case .shortcut: shortcut
        case .permissions:
            VStack(spacing: 36) {
                OnboardingTitle(title: L10n.text("设置系统权限"), detail: L10n.text("按需授权，也可以稍后在设置中开启"))
                VStack(spacing: 0) {
                    OnboardingPermissionRow(permission: .accessibility,
                        detail: L10n.text("自动粘贴、窗口分屏与搜索、片段展开和快速替换"), toast: app.settingsToast)
                    Divider().padding(.leading, 58)
                    OnboardingPermissionRow(permission: .fullDiskAccess,
                        detail: L10n.text("索引桌面、文稿和下载文件夹，方便本地搜索"), toast: app.settingsToast)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
                .onboardingCard()
            }
        case .ai: OnboardingAIView(app: app)
        case .ready: ready
        }
    }

    private var header: some View {
        let diameter: CGFloat = 5
        let spacing: CGFloat = 7
        return ZStack {
            WindowDragArea()
            HStack(spacing: spacing) {
                ForEach(OnboardingFlow.Step.allCases, id: \.self) { _ in
                    Circle().fill(ThemeColor.kText.opacity(0.22))
                        .frame(width: diameter, height: diameter)
                }
            }
            .overlay(alignment: .leading) {
                Circle().fill(ThemeColor.kText.opacity(0.9))
                    .frame(width: diameter, height: diameter)
                    .offset(x: CGFloat(flow.step.rawValue) * (diameter + spacing))
                    .animation(pageAnimation, value: flow.step)
            }
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(flow.step.rawValue + 1) / \(OnboardingFlow.Step.allCases.count)")
        }
        .overlay(alignment: .trailing) {
            Button(action: close) {
                Image(mingCute: "xmark", size: 14)
                    .foregroundStyle(ThemeColor.kIconSubtle)
                    .frame(width: 24, height: 24)
                    .background(ThemeColor.kBackgroundNeutral, in: Circle())
            }
            .buttonStyle(.pressless)
            .accessibilityLabel(L10n.text("关闭"))
            .help(L10n.text("关闭"))
            .padding(.trailing, 12)
        }
        .frame(height: Self.headerHeight)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if flow.step == .welcome {
                BackupImportButton(app: app, title: L10n.text("从备份导入"), onboarding: true)
            } else {
                Button { navigate(.back) } label: {
                    Image(mingCute: "arrow.left", size: 19)
                        .frame(width: 40, height: 40)
                        .background(ThemeColor.kBackgroundNeutral, in: Circle())
                        .overlay {
                            Circle().strokeBorder(SolidWindowPalette.onboardingRim(scheme, contrast: contrast), lineWidth: 1)
                        }
                }
                .buttonStyle(GlassCircleButtonStyle())
                .accessibilityLabel(L10n.text("上一步"))
                .help(L10n.text("上一步"))
            }
            Spacer()
            if flow.step != .ready {
                Button { navigate(.skip) } label: {
                    Text(skipTitle).padding(.horizontal, 8).frame(height: 38).contentShape(Rectangle())
                }
                .foregroundStyle(ThemeColor.kTextSubtle)
            }
            Button { navigate(.next) } label: {
                Text(primaryTitle)
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 18)
                    .frame(minWidth: 114, minHeight: 40)
            }
            .buttonStyle(OnboardingButtonStyle(prominent: true))
        }
        .font(.system(size: 13, weight: .medium))
        .buttonStyle(.pressless)
        .padding(.horizontal, 28)
        .frame(height: 90)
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

    private var shortcut: some View {
        let coordinator = app.shortcutCoordinator
        let status = coordinator.status(for: .launcher)
        return VStack(spacing: 0) {
            OnboardingTitle(title: L10n.text("设置呼出快捷键"), detail: L10n.text("保留默认组合，或点击按键录制新快捷键"))
            VStack(spacing: 20) {
                HotKeyRecorder(label: app.preferences.launcherHotKey.label, allowsPlainKey: false,
                               allowsDoubleTapModifier: true, onRecordingChange: app.onHotKeyRecordingChange,
                               apply: { code, modifiers, label in
                                   coordinator.applyGlobal(.launcher, code: code, modifiers: modifiers, label: label)
                               }, prominent: true)
                VStack(spacing: 4) {
                    if !status.isEmpty, status != L10n.text("已注册") {
                        Text(status).foregroundStyle(ThemeColor.kTextNegative)
                    }
                    Text(L10n.text("如要使用 ⌘ Space，请先在系统设置中停用 Spotlight 快捷键"))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
                .font(.system(size: 12))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: 182)
            LaunchAtLoginRow(app: app)
                .font(.system(size: 14, weight: .medium))
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .frame(minHeight: 54)
                .onboardingCard(radius: 17)
        }
    }

    private var ready: some View {
        let prefs = app.preferences
        let shortcut = prefs.launcherHotKey.label
        return VStack(spacing: 34) {
            OnboardingTitle(title: L10n.text("准备就绪"),
                            detail: !shortcut.isEmpty && app.hotKeyStatus == L10n.text("已注册")
                                ? L10n.format("现在按下 %@，试试快速搜索", shortcut) : nil)
            OnboardingLauncherPreview(app: app)
        }
    }
}

/// Interpolate one continuous page index so reversing mid-slide retraces the same path.
/// Only the pages that intersect the window need live controls and permission observers.
private struct OnboardingPages<Content: View>: View, Animatable {
    nonisolated var position: CGFloat
    let content: (OnboardingFlow.Step) -> Content

    nonisolated var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        GeometryReader { proxy in
            ForEach(OnboardingFlow.Step.allCases, id: \.self) { step in
                let distance = CGFloat(step.rawValue) - position
                if abs(distance) < 1 {
                    content(step)
                        .frame(width: step == .welcome || step == .ready ? proxy.size.width : 528)
                        .padding(.top, step == .welcome ? 0 : 24)
                        .frame(width: proxy.size.width, height: proxy.size.height,
                               alignment: step == .welcome ? .center : .top)
                        .clipped()
                        .offset(x: distance * proxy.size.width)
                        .allowsHitTesting(distance == 0)
                        .accessibilityHidden(distance != 0)
                        .transition(.identity)
                }
            }
        }
    }
}

private struct OnboardingPermissionRow: View {
    let permission: SystemPermission
    let detail: String
    let toast: SettingsToastModel
    @State private var model = PermissionSettingsModel()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 14) {
            Image(permission == .accessibility ? "OnboardingAccessibility" : "OnboardingFullDiskAccess")
                .renderingMode(.original)
                .resizable()
                .frame(width: 44, height: 44)
                .shadow(color: .black.opacity(0.16), radius: 2, y: 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(permission.title).font(.system(size: 15, weight: .semibold))
                Text(detail).font(.system(size: 13))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if let state = model.states[permission] {
                if state == .authorized {
                    SettingsStatusBadge(title: L10n.text("已授权"), tone: .positive)
                } else {
                    OnboardingAction(title: L10n.text("去授权")) {
                        if permission == .accessibility {
                            PermissionAuthorizationWindow.shared.show(permission, colorScheme: scheme)
                        } else {
                            // Avoid the drag-assistance window's polling of full disk access.
                            do { try SystemPermissions.openSettings(permission) }
                            catch { toast.showError(error.localizedDescription) }
                        }
                    }
                }
            } else {
                SettingsActivityIndicator()
            }
        }
        .frame(minHeight: 94)
        .onPermissionRefresh(poll: permission != .fullDiskAccess) {
            await model.refresh([permission])
        }
    }
}

private struct OnboardingAIView: View {
    @Bindable var app: AppModel
    @State private var editing = false

    var body: some View {
        VStack(spacing: 18) {
            OnboardingTitle(title: L10n.text("连接 AI"), detail: L10n.text("无需连接 AI，也能使用本地搜索和剪贴板"))
            AskyScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 2), spacing: 12) {
                    ForEach(LocalAIProvider.allCases, id: \.self) { provider in
                        LocalAIProviderRow(app: app, provider: provider,
                                           result: $app.localCatalogs[provider], onboarding: true)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(minHeight: 82)
                            .onboardingCard()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
            }
            .frame(width: 656, height: 204)
            Button { editing = true } label: {
                HStack(spacing: 6) {
                    Image(mingCute: "plus", size: 15)
                    Text(L10n.text("添加 API 供应商"))
                }
                .padding(.horizontal, 14)
                .frame(height: 34)
            }
            .buttonStyle(OnboardingButtonStyle())
        }
        .settingsDialog(isPresented: editing) {
            ModelProfileEditorDialog(app: app, initialProfileID: nil, onSaved: { _ in
                editing = false
                app.settingsToast.showSuccess(L10n.text("已保存"))
            }, close: { editing = false })
        }
    }
}

struct OnboardingTitle: View {
    let title: String
    let detail: String?
    var hero = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: hero ? 24 : 16) {
            Text(title)
                .font(.system(size: hero ? 40 : 30, weight: .bold))
                .tracking(hero ? -1 : -0.5)
                .foregroundStyle(SolidWindowPalette.onboardingTitle(scheme, contrast: contrast))
                .lineLimit(1).minimumScaleFactor(0.72)
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail)
                    .font(.system(size: hero ? 16 : 14))
                    .foregroundStyle(SolidWindowPalette.onboardingDetail(scheme, contrast: contrast))
                    .frame(minHeight: 21)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct OnboardingButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let light = prominent == (scheme == .dark)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return configuration.label
            .foregroundStyle(light ? Color.black : .white)
            .background {
                shape.fill(SolidWindowPalette.onboardingButton(light: light, prominent: prominent))
                    .overlay(shape.strokeBorder(.white.opacity(light ? 0.9 : 0.16), lineWidth: 1).padding(1))
                    .overlay(shape.strokeBorder(.black.opacity(light ? 0.14 : 0.55), lineWidth: 0.8))
                    .shadow(color: .black.opacity(0.14), radius: 1, y: 1)
                    .shadow(color: .black.opacity(prominent ? 0.18 : 0.07), radius: prominent ? 6 : 3, y: 3)
            }
            .contentShape(shape)
            .brightness(hovered ? (light ? -0.04 : 0.06) : 0)
            .onHover { hovered = $0 }
    }
}

struct OnboardingAction: View {
    let title: String
    var busy = false
    let action: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .medium))
                .foregroundStyle(ThemeColor.kText)
                .opacity(busy ? 0 : 1)
                .overlay { if busy { SettingsActivityIndicator() } }
                .padding(.horizontal, 12)
                .frame(minWidth: 58, minHeight: 28)
                .background(ThemeColor.kInteractionHover.opacity(hovered && !busy ? 1 : 0), in: shape)
                .background(ThemeColor.kBackgroundNeutralHover, in: shape)
                .overlay(shape.strokeBorder(contrast == .increased ? ThemeColor.kTextSubtle : .kBorderIntense, lineWidth: 1))
                .contentShape(shape)
        }
        .buttonStyle(.pressless)
        .onHover { hovered = $0 }
        .disabled(busy)
    }
}

private struct OnboardingCard: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let dark = scheme == .dark
        let opaque = reduceTransparency || contrast == .increased
        content.background {
            shape.fill(SolidWindowPalette.onboardingPanel(scheme, opaque: opaque))
                .shadow(color: .black.opacity(dark ? 0.15 : 0.07), radius: 12, y: 7)
                .shadow(color: .black.opacity(0.10), radius: 1, y: 1)
        }
        .overlay {
            shape.strokeBorder(SolidWindowPalette.onboardingRim(scheme, contrast: contrast), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

extension View {
    func onboardingCard(radius: CGFloat = 21) -> some View {
        modifier(OnboardingCard(radius: radius))
    }

    func onboardingIcon(accent: BrandColor? = nil) -> some View {
        let tint = accent?.tint ?? Color.primary
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return frame(width: 42, height: 42)
            .background {
                shape.fill(LinearGradient(colors: [tint.opacity(0.15), tint.opacity(0.04)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(shape.strokeBorder(tint.opacity(0.12), lineWidth: 0.8))
            }
    }
}

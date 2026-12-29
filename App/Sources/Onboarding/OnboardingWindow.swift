#if DEBUG
import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

@MainActor @Observable
final class OnboardingFlow {
    enum Step: Int, CaseIterable { case welcome, shortcut, permissions, ai, ready }
    enum Action { case back, next, launcherHotKey }
    enum Outcome { case stay, openLauncher }

    private(set) var step: Step = .welcome
    var contentOpacity = 1.0

    func handle(_ action: Action) -> Outcome {
        switch action {
        case .back:
            step = Step(rawValue: step.rawValue - 1) ?? .welcome
        case .launcherHotKey:
            return step == .ready ? .openLauncher : .stay
        case .next:
            guard let next = Step(rawValue: step.rawValue + 1) else { return .openLauncher }
            step = next
        }
        return .stay
    }
}

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let app: AppModel
    private let launcher: LauncherController
    private var window: SettingsEditingWindow?
    private(set) var flow = OnboardingFlow()
    var onPermissionRequest: ((SystemPermission) -> PermissionState)?
    var onFinish: ((NSWindow) -> Void)?
    private var toastPresenter: SettingsToastPresenter?
    private let entrance = OnboardingEntrance()

    init(app: AppModel, launcher: LauncherController) {
        self.app = app
        self.launcher = launcher
    }

    var isOpen: Bool { window != nil }

    func show(presentation: WindowPresentation) {
        if let window {
            entrance.finish()
            presentation.show(window, level: .floating)
            return
        }
        let window = makeWindow()
        presentation.show(window, level: .floating) { [weak self] window, alpha in
            if let self, self.window === window, self.flow.step == .welcome,
               !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                self.entrance.start(window: window, flow: self.flow)
            }
            window.alphaValue = alpha
        }
    }

    func makeWindow() -> NSWindow {
        if let window { return window }
        // Compile in parallel with window setup so the first frame can use Metal.
        _ = OnboardingMetal.shared
        flow = OnboardingFlow()
        let frame = NSRect(x: 0, y: 0, width: 720, height: 520)
        let window = SettingsEditingWindow(contentRect: frame,
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = L10n.text("欢迎使用 Asky", table: .onboarding)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(type)?.isHidden = true
        }
        window.backgroundColor = .clear
        window.isOpaque = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.collectionBehavior = [.moveToActiveSpace, .primary]
        window.delegate = self
        window.routesRecorderClicks = true
        window.onReturn = { [weak self] in self?.navigate(.next) }
        let view = OnboardingView(app: app, flow: flow, navigate: { [weak self] in self?.navigate($0) },
                                  close: { [weak self] in self?.close() }, onPermissionRequest: onPermissionRequest)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        // The custom header occupies the full-size window's transparent title bar.
        host.safeAreaRegions = []
        host.frame = frame
        let container = WindowSurface.solidContentView(host, cornerRadius: OnboardingView.radius)
        window.contentView = container
        toastPresenter = SettingsToastPresenter(model: app.settingsToast, in: container, compact: true)
        WindowSurface.register(window)
        window.setContentSize(frame.size)
        window.center()
        if let screen = window.screen, screen.visibleFrame.height >= window.frame.height {
            let target = Self.initialFrame(size: window.frame.size, visible: screen.visibleFrame)
            window.setFrame(window.constrainFrameRect(target, to: screen), display: false)
        }
        self.window = window
        return window
    }

    static func initialFrame(size: CGSize, visible: CGRect) -> CGRect {
        let lift = min(64, (visible.height - size.height) * 0.08)
        return CGRect(x: (visible.midX - size.width / 2).rounded(),
                      y: (visible.midY - size.height / 2 + lift).rounded(),
                      width: size.width, height: size.height)
    }

    func close() {
        window?.close()
    }

    // Keep System Settings and other apps unobstructed while the user grants access.
    func windowDidResignKey(_ notification: Notification) {
        // NSPopover can briefly take key status while it attaches to the floating window.
        if let recorder = window?.firstResponder as? HotKeyRecorderField, recorder.presentingPopover { return }
        entrance.finish()
        if window?.firstResponder is HotKeyRecorderField { window?.makeFirstResponder(nil) }
        window?.level = .normal
    }
    func windowDidBecomeKey(_ notification: Notification) { window?.level = .floating }

    func windowWillClose(_ notification: Notification) {
        entrance.finish()
        window?.makeFirstResponder(nil)
        toastPresenter = nil
        window = nil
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
        case .openLauncher: finish()
        }
    }

    private func finish() {
        guard let window else { return }
        entrance.finish()
        window.makeFirstResponder(nil)
        window.delegate = nil
        toastPresenter = nil
        self.window = nil
        if let onFinish { onFinish(window) }
        else { launcher.showSearchFromOnboarding(window) }
    }
}

struct OnboardingView: View {
    nonisolated static let radius: CGFloat = 24
    static let headerHeight: CGFloat = 48
    static let importListMaxHeight: CGFloat = 120
    let app: AppModel
    let flow: OnboardingFlow
    @State private var reviewingBackup = false
    let navigate: (OnboardingFlow.Action) -> Void
    let close: () -> Void
    var onPermissionRequest: ((SystemPermission) -> PermissionState)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var pageAnimation: Animation? {
        reduceMotion ? nil : .timingCurve(0.22, 0.72, 0.24, 1, duration: 0.28)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            OnboardingPages(step: flow.step, content: stepContent)
                .animation(pageAnimation, value: flow.step)
                .clipped()
            footer
        }
        // Keep the live background but clear the mark and footer from behind the modal.
        .opacity(reviewingBackup ? 0 : flow.contentOpacity)
        .allowsHitTesting(flow.contentOpacity == 1)
        .font(.system(size: 13))
        .foregroundStyle(scheme == .dark ? Color.white.opacity(0.9) : .black.opacity(0.86))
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
                OnboardingTitle(title: L10n.text("设置系统权限", table: .onboarding), detail: L10n.text("按需授权，也可以稍后在设置中开启", table: .onboarding))
                VStack(spacing: 0) {
                    OnboardingPermissionRow(permission: .accessibility,
                        detail: L10n.text("自动粘贴、窗口分屏与搜索、片段展开和快速替换", table: .onboarding), toast: app.settingsToast, onRequest: onPermissionRequest)
                    Divider().padding(.leading, OnboardingPermissionRow.textInset)
                    OnboardingPermissionRow(permission: .fullDiskAccess,
                        detail: L10n.text("索引桌面、文稿和下载文件夹，方便本地搜索", table: .onboarding), toast: app.settingsToast, onRequest: onPermissionRequest)
                }
                .padding(.horizontal, 20)
                .onboardingCard()
            }
        case .ai: OnboardingAIView(app: app)
        case .ready: ready
        }
    }

    private var header: some View {
        let ink = scheme == .dark ? Color.white : .black
        let diameter: CGFloat = 5
        let spacing: CGFloat = 7
        return ZStack {
            WindowDragArea()
            HStack(spacing: spacing) {
                ForEach(OnboardingFlow.Step.allCases, id: \.self) { _ in
                    Circle().fill(ink.opacity(0.22))
                        .frame(width: diameter, height: diameter)
                }
            }
            .overlay(alignment: .leading) {
                Circle().fill(ink.opacity(0.9))
                    .frame(width: diameter, height: diameter)
                    .offset(x: CGFloat(flow.step.rawValue) * (diameter + spacing))
                    .animation(pageAnimation, value: flow.step)
            }
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(flow.step.rawValue + 1) / \(OnboardingFlow.Step.allCases.count)")
        }
        .overlay(alignment: .trailing) {
            navigationButton("xmark", title: L10n.text("关闭"), action: close)
                .accessibilityIdentifier("onboarding-close")
                .padding(.trailing, 12)
        }
        .frame(height: Self.headerHeight)
    }

    private func navigationButton(_ icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(mingCute: icon, size: 16)
                .frame(width: 32, height: 32)
        }
        .buttonStyle(GlassCircleButtonStyle())
        .accessibilityLabel(title)
        .help(title)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if flow.step == .welcome {
                BackupImportButton(app: app, listMaxHeight: Self.importListMaxHeight, reviewing: $reviewingBackup) { beginImport in
                    Button(action: beginImport) {
                        HStack(spacing: 6) {
                            Image(mingCute: "arrow.down.to.line", size: 16).accessibilityHidden(true)
                            Text(L10n.text("从备份导入", table: .onboarding))
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 38)
                    }
                    .buttonStyle(OnboardingButtonStyle())
                    .accessibilityIdentifier("onboarding-import")
                }
            } else {
                Button { navigate(.back) } label: {
                    Image(mingCute: "chevron.left", size: 16)
                        .frame(width: 38, height: 38)
                        .background { OnboardingGlass(shape: Circle()) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressScale)
                .accessibilityLabel(L10n.text("上一步", table: .onboarding))
                .help(L10n.text("上一步", table: .onboarding))
                .accessibilityIdentifier("onboarding-back")
            }
            Spacer()
            Button { navigate(.next) } label: {
                Text(primaryTitle)
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 18)
                    .frame(minWidth: 114, minHeight: 40)
            }
            .buttonStyle(OnboardingButtonStyle(prominent: true))
            .accessibilityIdentifier("onboarding-next")
        }
        .font(.system(size: 13, weight: .medium))
        .buttonStyle(.pressless)
        .padding(.horizontal, 28)
        .frame(height: 90)
    }

    private var primaryTitle: String {
        switch flow.step {
        case .welcome: L10n.text("开始设置", table: .onboarding)
        case .ready: L10n.text("打开 Asky", table: .onboarding)
        default: L10n.text("继续")
        }
    }

    private var shortcut: some View {
        let status = app.shortcutCoordinator.status(for: .launcher)
        return VStack(spacing: 0) {
            OnboardingTitle(title: L10n.text("设置呼出快捷键", table: .onboarding), detail: L10n.text("保留默认组合，或点击按键录制新快捷键", table: .onboarding))
            VStack(spacing: 20) {
                OnboardingShortcutRecorder(app: app)
                VStack(spacing: 4) {
                    if !status.isEmpty, status != L10n.text("已注册") {
                        Text(status).foregroundStyle(ThemeColor.kTextNegative)
                    }
                    Text(L10n.text("如要使用 ⌘ Space，请先在系统设置中停用 Spotlight 快捷键", table: .onboarding))
                        .foregroundStyle(SolidWindowPalette.onboardingDetail(scheme, contrast: contrast))
                }
                .font(.system(size: 12))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: 182)
            LaunchAtLoginRow(app: app)
                .grayscale(1)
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
            OnboardingTitle(title: L10n.text("准备就绪", table: .onboarding),
                            detail: !shortcut.isEmpty && app.hotKeyStatus == L10n.text("已注册")
                                ? L10n.format("现在按下 %@，试试快速搜索", table: .onboarding, shortcut) : nil)
            OnboardingLauncherPreview(app: app)
        }
    }
}

/// Interpolate one continuous page index so reversing mid-slide retraces the same path.
/// Only the pages that intersect the window need live controls and permission observers.
private struct OnboardingPages<Content: View>: View, Animatable {
    nonisolated var position: CGFloat
    let destination: OnboardingFlow.Step
    let content: (OnboardingFlow.Step) -> Content

    init(step: OnboardingFlow.Step, content: @escaping (OnboardingFlow.Step) -> Content) {
        destination = step
        position = CGFloat(step.rawValue)
        self.content = content
    }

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
                        // The incoming controls are interactive as soon as they reach the pointer.
                        .allowsHitTesting(step == destination)
                        .accessibilityHidden(step != destination)
                        .transition(.identity)
                }
            }
        }
    }
}

private struct OnboardingPermissionRow: View {
    private static let iconSize: CGFloat = 26
    private static let iconSpacing: CGFloat = 12
    static let textInset = iconSize + iconSpacing

    let permission: SystemPermission
    let detail: String
    let toast: SettingsToastModel
    let onRequest: ((SystemPermission) -> PermissionState)?
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var model = PermissionSettingsModel()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 0) {
            SettingsIconLabel(spacing: Self.iconSpacing) {
                LauncherSystemArtwork.permission(permission)
                    .environment(\.launcherCommandIconScale, Self.iconSize / LauncherIconTile.size)
                    .padding(4)
                    .grayscale(1)
                    .drawingGroup()
                    .frame(width: Self.iconSize, height: Self.iconSize)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(permission.title).font(.system(size: 15, weight: .semibold))
                        .settingsRowTitle()
                    Text(detail).font(.system(size: 13))
                        .foregroundStyle(SolidWindowPalette.onboardingDetail(scheme, contrast: contrast))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 16)
            if let state = model.states[permission] {
                if state == .authorized {
                    OnboardingCapsule(.granted)
                        .accessibilityIdentifier(permission == .accessibility ? "onboarding-granted" : "onboarding-full-disk-granted")
                } else {
                    OnboardingCapsule(.grant) {
                        if let onRequest { model.states[permission] = onRequest(permission); return }
                        if permission == .accessibility {
                            PermissionAuthorizationWindow.shared.show(permission, colorScheme: scheme)
                        } else {
                            // Avoid the drag-assistance window's polling of full disk access.
                            do { try SystemPermissions.openSettings(permission) }
                            catch { toast.showError(error.localizedDescription) }
                        }
                    }
                    .accessibilityIdentifier(permission == .accessibility ? "onboarding-accessibility" : "onboarding-full-disk")
                }
            } else {
                SettingsActivityIndicator()
            }
        }
        .padding(.vertical, 16)
        .onPermissionRefresh(poll: permission != .fullDiskAccess) {
            if onRequest != nil { model.states[permission] = .denied }
            else { await model.refresh([permission]) }
        }
    }
}

private struct OnboardingAIView: View {
    @Bindable var app: AppModel
    @State private var editing = false

    var body: some View {
        VStack(spacing: 18) {
            OnboardingTitle(title: L10n.text("连接 AI", table: .onboarding), detail: L10n.text("无需连接 AI，也能使用本地搜索和剪贴板", table: .onboarding))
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
            .accessibilityIdentifier("onboarding-add-provider")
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
                .accessibilityIdentifier("onboarding-title")
            if let detail {
                Text(detail)
                    .font(.system(size: hero ? 16 : 14))
                    .foregroundStyle(SolidWindowPalette.onboardingDetail(scheme, contrast: contrast))
                    .frame(minHeight: 21)
                    .accessibilityIdentifier("onboarding-detail")
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct OnboardingButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let light = prominent == (scheme == .dark)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return configuration.label
            .foregroundStyle(light ? Color.black : .white)
            .background {
                if prominent {
                    shape.fill(SolidWindowPalette.onboardingButton(light: light))
                        .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                        .overlay(shape.strokeBorder(.white.opacity(0.22), lineWidth: 1))
                } else {
                    OnboardingGlass(shape: shape)
                }
            }
            .contentShape(shape)
            .brightness(hovered ? (light ? -0.04 : 0.06) : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
            .onHover { hovered = $0 }
            .buttonPressScale(configuration.isPressed)
    }
}

struct OnboardingCapsule: View {
    enum Label {
        case grant, granted, connect, connected, unavailable

        var title: String {
            switch self {
            case .grant: L10n.text("去授权")
            case .granted: L10n.text("已授权")
            case .connect: L10n.text("连接")
            case .connected: L10n.text("已连接")
            case .unavailable: L10n.text("未安装")
            }
        }

        var group: [Label] {
            switch self {
            case .grant, .granted: [.grant, .granted]
            case .connect, .connected, .unavailable: [.connect, .connected, .unavailable]
            }
        }
    }

    let label: Label
    let busy: Bool
    let action: (() -> Void)?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    init(_ label: Label, busy: Bool = false, action: (() -> Void)? = nil) {
        self.label = label
        self.busy = busy
        self.action = action
    }

    var body: some View {
        if let action {
            Button(action: action) { capsule }
                .buttonStyle(.pressScale)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
                .onHover { hovered = $0 }
                .disabled(busy)
        } else {
            capsule.accessibilityElement(children: .combine)
        }
    }

    private var capsule: some View {
        let dark = scheme == .dark
        let interactive = action != nil
        let hover = hovered && !busy
        let ink = dark ? Color.white : .black
        let fill = interactive ? (dark ? Color.white.opacity(hover ? 0.18 : 0.12) : .white)
                               : ink.opacity(dark ? 0.06 : 0.04)
        let border = interactive ? (dark ? 0.16 : (hover ? 0.17 : 0.11)) : (dark ? 0.10 : 0.07)
        let shape = Capsule(style: .circular)
        // Let SwiftUI measure every localized state in the same font before showing the active one.
        return ZStack {
            ForEach(label.group, id: \.self) { state in
                Text(state.title).hidden()
            }
            Text(label.title)
                .foregroundStyle(interactive ? (dark ? Color.white : ThemeColor.kText.color(for: scheme))
                                             : ink.opacity(0.72))
                .grayscale(1)
                .drawingGroup()
                .opacity(busy ? 0 : 1)
                .overlay { if busy { SettingsActivityIndicator() } }
        }
        .font(.system(size: 13, weight: .medium))
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(minWidth: 72)
        .frame(height: 28)
        .fixedSize()
        .background {
            shape.fill(fill)
                .overlay(shape.strokeBorder(ink.opacity(contrast == .increased ? 0.5 : border),
                                            lineWidth: interactive ? 0.75 : 0.5))
                .drawingGroup()
                .shadow(color: .black.opacity(interactive && !dark ? 0.04 : 0), radius: 2, y: 1)
        }
        .contentShape(shape)
    }
}

private struct OnboardingGlass<Shape: InsettableShape>: View {
    let shape: Shape
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let opaque = reduceTransparency || contrast == .increased
        let shadow = SolidWindowPalette.onboardingShadow(scheme)
        shape.fill(SolidWindowPalette.onboardingPanel(scheme))
            .background {
                if !opaque, SurfaceCompatibility.useLegacyMaterial {
                    shape.fill(.ultraThinMaterial).opacity(scheme == .dark ? 0.44 : 0.38)
                } else {
                    Color.clear.nativeGlassBackground(in: shape, clear: true, followsLiquidGlassSetting: true)
                }
            }
            .overlay {
                if !opaque {
                    shape.strokeBorder(SolidWindowPalette.onboardingRim(scheme), lineWidth: 0.75)
                }
            }
            .shadow(color: shadow, radius: 10, y: 4)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    func onboardingCard(radius: CGFloat = 21) -> some View {
        background {
            OnboardingGlass(shape: RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }

    func onboardingIcon() -> some View {
        let tint = Color.primary
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        // Keep the provider mark inset inside its onboarding tile.
        return scaleEffect(0.75)
            .frame(width: 28, height: 28)
            .background {
                shape.fill(LinearGradient(colors: [tint.opacity(0.15), tint.opacity(0.04)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(shape.strokeBorder(tint.opacity(0.12), lineWidth: 0.8))
            }
    }
}
#endif

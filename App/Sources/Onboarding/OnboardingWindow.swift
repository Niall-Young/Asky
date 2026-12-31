import AppKit
import SwiftUI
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
    private let firstLaunch: OnboardingLaunch?
    private var window: OnboardingWindow?
    private(set) var flow = OnboardingFlow()
    var onPermissionRequest: ((SystemPermission) -> PermissionState)?
    var onFinish: ((NSWindow) -> Void)?
    private var toastPresenter: SettingsToastPresenter?
    private let entrance = OnboardingEntrance()

    init(app: AppModel, launcher: LauncherController, firstLaunch: OnboardingLaunch? = nil) {
        self.app = app
        self.launcher = launcher
        self.firstLaunch = firstLaunch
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
        flow = OnboardingFlow()
        let frame = NSRect(origin: .zero, size: OnboardingLayout.size)
        let window = OnboardingWindow(contentRect: frame,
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
        window.goBack = { [weak self] in
            guard let self else { return }
            if self.flow.step == .welcome { self.close() } else { self.navigate(.back) }
        }
        window.onReturn = { [weak self] in self?.navigate(.next) }
        let view = OnboardingView(app: app, flow: flow, navigate: { [weak self] in self?.navigate($0) },
                                  close: { [weak self] in self?.close() }, completesOnImport: firstLaunch != nil,
                                  onPermissionRequest: onPermissionRequest)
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
        if let screen = window.screen {
            let target = Self.initialFrame(size: window.frame.size, visible: screen.visibleFrame)
            window.setFrame(window.constrainFrameRect(target, to: screen), display: false)
        }
        self.window = window
        return window
    }

    static func initialFrame(size: CGSize, visible: CGRect) -> CGRect {
        let size = CGSize(width: min(size.width, visible.width), height: min(size.height, visible.height))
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
        firstLaunch?.complete()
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
        firstLaunch?.complete()
        entrance.finish()
        window.makeFirstResponder(nil)
        window.delegate = nil
        toastPresenter = nil
        self.window = nil
        if let onFinish { onFinish(window) }
        else { launcher.showSearchFromOnboarding(window) }
    }
}

/// Keep Esc inside the recorder and modal forms until they have finished editing.
private final class OnboardingWindow: SettingsEditingWindow {
    var goBack: (() -> Void)?

    // The read-only AgentView includes the real composer. Never let its editor
    // claim keyboard navigation from the tour or a configuration dialog.
    @discardableResult override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if responder is ComposerTextView { return false }
        return super.makeFirstResponder(responder)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           !(firstResponder is HotKeyRecorderField), !(firstResponder is NSTextView),
           attachedSheet == nil, NSApp.modalWindow == nil, !AppDialogPresenter.shared.isPresenting(in: self),
           contentView?.subviews.contains(where: { $0 is SettingsDialogOverlay }) == false {
            if !event.isARepeat { goBack?() }
            return
        }
        super.sendEvent(event)
    }
}

enum OnboardingLayout {
    static let size = CGSize(width: 1200, height: 680)
    static let leading: CGFloat = 64
    static let column: CGFloat = 480
    static let footerHeight: CGFloat = 76

    static func top(in height: CGFloat) -> CGFloat {
        max(48, 160 - max(0, size.height - height))
    }
}

struct OnboardingView: View {
    nonisolated static let radius = DSRadius.window
    static let importListMaxHeight: CGFloat = 120
    let app: AppModel
    let flow: OnboardingFlow
    @State private var reviewingBackup = false
    let navigate: (OnboardingFlow.Action) -> Void
    let close: () -> Void
    var completesOnImport = false
    var onPermissionRequest: ((SystemPermission) -> PermissionState)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pageAnimation: Animation? {
        reduceMotion ? nil : .timingCurve(0.22, 0.72, 0.24, 1, duration: 0.24)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                OnboardingHeroStageView(app: app, step: flow.step)
                    .padding(.bottom, flow.step == .welcome ? 0 : OnboardingLayout.footerHeight + 4)
                    .animation(pageAnimation, value: flow.step)
                page
                    .frame(width: flow.step == .welcome ? 400 : OnboardingLayout.column, alignment: .leading)
                    .padding(.leading, OnboardingLayout.leading)
                    .padding(.top, OnboardingLayout.top(in: geo.size.height))
                    .id(flow.step)
                    .transition(.opacity)
                    .animation(pageAnimation, value: flow.step)
                header
                if flow.step != .welcome {
                    footer.frame(maxHeight: .infinity, alignment: .bottom)
                        .transition(.opacity)
                }
            }
        }
        .opacity(reviewingBackup ? 0 : flow.contentOpacity)
        .allowsHitTesting(flow.contentOpacity == 1)
        .environment(app.settingsToast)
        .foregroundStyle(DSColor.Text.primary)
        .background { OnboardingBackdrop() }
        .clipShape(DSRadius.shape(Self.radius))
        .solidWindowBackground(in: DSRadius.shape(Self.radius))
    }

    @ViewBuilder private var page: some View {
        switch flow.step {
        case .welcome:
            OnboardingWelcome {
                HStack(spacing: 12) {
                    next
                    BackupImportButton(app: app, listMaxHeight: Self.importListMaxHeight,
                                       reviewing: $reviewingBackup, onImported: completesOnImport ? close : nil) { beginImport in
                        OnboardingAction(title: L10n.text("导入配置", table: .onboarding), action: beginImport)
                            .accessibilityIdentifier("onboarding-import")
                    }
                }
            }
        case .shortcut: shortcut
        case .permissions: OnboardingPermissions(toast: app.settingsToast, onRequest: onPermissionRequest)
        case .ai: OnboardingAIView(app: app)
        case .ready: OnboardingReady(toast: app.settingsToast)
        }
    }

    private var header: some View {
        WindowDragArea()
            .frame(height: 46)
            .overlay(alignment: .leading) {
                OnboardingWindowButtons(close: close)
                    .fixedSize()
                    .padding(.leading, 20)
            }
            .padding(.trailing, 24)
    }

    private var footer: some View {
        HStack {
            Button { navigate(.back) } label: {
                Image(mingCute: "chevron.left", size: 16)
                    .frame(width: 40, height: 40)
                    .background { OnboardingGlass(shape: Circle()) }
                    .contentShape(Circle())
            }
            .buttonStyle(.pressScale)
            .accessibilityLabel(L10n.text("上一步", table: .onboarding))
            .help(L10n.text("上一步", table: .onboarding))
            .accessibilityIdentifier("onboarding-back")
            Spacer()
            next
        }
        .padding(.horizontal, 20)
        .frame(height: OnboardingLayout.footerHeight)
        .overlay {
            HStack(spacing: 7) {
                ForEach(OnboardingFlow.Step.allCases, id: \.self) { _ in
                    Circle().fill(DSColor.Text.primary.opacity(0.23)).frame(width: 5, height: 5)
                }
            }
            .overlay(alignment: .leading) {
                Circle().fill(DSColor.Text.primary).frame(width: 5, height: 5)
                    .offset(x: CGFloat(flow.step.rawValue) * 12)
                    .animation(pageAnimation, value: flow.step)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(flow.step.rawValue + 1) / \(OnboardingFlow.Step.allCases.count)")
        }
    }

    private var next: some View {
        OnboardingAction(title: primaryTitle, prominent: flow.step == .welcome, showsReturn: true) {
            navigate(.next)
        }
        .accessibilityIdentifier("onboarding-next")
    }

    private var primaryTitle: String {
        switch flow.step {
        case .welcome: L10n.text("开始配置", table: .onboarding)
        case .ready: L10n.text("开启 Asky", table: .onboarding)
        default: L10n.text("下一步", table: .onboarding)
        }
    }

    private var shortcut: some View {
        let status = app.shortcutCoordinator.status(for: .launcher)
        return VStack(alignment: .leading, spacing: 24) {
            OnboardingTitle(title: L10n.text("设置呼出快捷键", table: .onboarding),
                            detail: L10n.text("请设置你喜欢的启动台触发快捷键，让这一切悄然开始。如果你愿意的话，还可以设置 Asky 在登录后自动启动，无需每次手动启动", table: .onboarding))
            OnboardingShortcutRecorder(app: app)
                .help(L10n.text("如要使用 ⌘ Space，请先在系统设置中停用 Spotlight 快捷键", table: .onboarding))
            if !status.isEmpty, status != L10n.text("已注册") {
                DSFeedback(message: status)
            }
            LaunchAtLoginRow(app: app)
                .font(.system(size: 16, weight: .medium))
                .padding(.horizontal, 21)
                .frame(height: 66)
                .onboardingCard()
                .padding(.top, status.isEmpty || status == L10n.text("已注册") ? 24 : 0)
        }
    }
}

struct OnboardingGlass<Shape: InsettableShape>: View {
    let shape: Shape
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Color.clear
            .nativeGlassBackground(in: shape, clear: false, scope: .control, fallbackBorderWidth: 0.75)
            .shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.12), radius: 3, y: 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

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
    let recordsCompletion: Bool

    init(preview: Bool = false) {
        recordsCompletion = !preview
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
    private let openLauncher: () -> Void
    private var window: SettingsEditingWindow?
    private var flow = OnboardingFlow()

    init(app: AppModel, dock: DockVisibilityController, openLauncher: @escaping () -> Void) {
        self.app = app
        self.dock = dock
        self.openLauncher = openLauncher
    }

    var isOpen: Bool { window != nil }

    func show(presentation: WindowPresentation, preview: Bool = false) {
        if let window {
            presentation.show(window, level: .floating)
            return
        }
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

struct OnboardingView: View {
    static let radius: CGFloat = 24
    let app: AppModel
    let flow: OnboardingFlow
    let navigate: (OnboardingFlow.Action) -> Void
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        .font(.system(size: 13))
        .foregroundStyle(ThemeColor.kText)
        .environment(app.settingsToast)
        .solidWindowBackground(in: RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
    }

    @ViewBuilder private func stepContent(_ step: OnboardingFlow.Step) -> some View {
        switch step {
        case .welcome: welcome
        case .shortcut: shortcut
        case .permissions:
            VStack(spacing: 42) {
                OnboardingTitle(title: L10n.text("设置系统权限"), detail: L10n.text("按需授权，也可以稍后在设置中开启"))
                VStack(spacing: 0) {
                    OnboardingPermissionRow(permission: .accessibility,
                        detail: L10n.text("自动粘贴、窗口分屏与搜索、片段展开和快速替换"), toast: app.settingsToast)
                    Divider().padding(.leading, 48)
                    OnboardingPermissionRow(permission: .fullDiskAccess,
                        detail: L10n.text("索引桌面、文稿和下载文件夹，方便本地搜索"), toast: app.settingsToast)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 4)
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
        .frame(height: 48)
    }

    private var footer: some View {
        HStack(spacing: 21) {
            if flow.step == .welcome {
                BackupImportButton(app: app, title: L10n.text("从备份导入"), textOnly: true)
            } else {
                Button(L10n.text("上一步")) { navigate(.back) }
            }
            Spacer()
            if flow.step != .ready {
                Button(skipTitle) { navigate(.skip) }
            }
            Button { navigate(.next) } label: {
                Text(primaryTitle).fontWeight(.medium)
                    .padding(.horizontal, 16)
                    .frame(minWidth: 96, minHeight: 36)
            }
            .buttonStyle(SolidActionButtonStyle(prominent: true, radius: 10))
            .shadow(color: .black.opacity(0.09), radius: 3, y: 2)
        }
        .buttonStyle(.pressless)
        .foregroundStyle(ThemeColor.kTextSubtle)
        .padding(.horizontal, 32)
        .frame(height: 94)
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
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().scaledToFit()
                .frame(width: 100, height: 100)
                .background { OnboardingOrbits() }
                .padding(.top, 28)
                .frame(height: 195)
                .accessibilityHidden(true)
            Text(L10n.text("欢迎使用 Asky"))
                .font(.system(size: 23, weight: .medium))
                .frame(minHeight: 34)
                .accessibilityAddTraits(.isHeader)
            Text(L10n.text("用一个快捷键搜索文件、查看剪贴板或与 AI 对话"))
                .font(.system(size: 14))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .frame(minHeight: 22)
                .padding(.top, 8)
            HStack(spacing: 5) {
                Image("Settings-permissions").resizable().frame(width: 14, height: 14)
                    .accessibilityHidden(true)
                Text(L10n.text("搜索和剪贴板可离线使用，数据仅保存在本机"))
            }
            .font(.system(size: 12))
            .foregroundStyle(ThemeColor.kTextSubtle)
            .frame(minHeight: 20)
            .padding(.top, 29)
        }
        .frame(maxWidth: 610)
        .multilineTextAlignment(.center)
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
                    .background {
                        EllipticalGradient(colors: [BrandColor.blue.tint.opacity(0.12), .clear])
                            .frame(width: 442, height: 142)
                            .allowsHitTesting(false)
                    }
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
            .frame(maxHeight: 189)
            LaunchAtLoginRow(app: app)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .frame(minHeight: 54)
                .onboardingCard(radius: 12)
        }
    }

    private var ready: some View {
        let prefs = app.preferences
        let shortcut = prefs.launcherHotKey.label
        return VStack(spacing: 32) {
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
                        .frame(width: step == .welcome ? nil : 470)
                        .padding(.top, step == .welcome ? 0 : 38)
                        .frame(width: proxy.size.width, height: proxy.size.height,
                               alignment: step == .welcome ? .center : .top)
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
            SettingsListGlyph(symbol: permission == .accessibility ? "person.crop.circle" : "folder")
                .frame(width: 34, height: 34)
                .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(permission.title).font(.system(size: 14, weight: .medium))
                Text(detail).font(.system(size: 12))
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
        .frame(minHeight: 86)
        .onPermissionRefresh(poll: permission != .fullDiskAccess) {
            await model.refresh([permission])
        }
    }
}

private struct OnboardingAIView: View {
    @Bindable var app: AppModel
    @State private var editing = false

    var body: some View {
        VStack(spacing: 14) {
            OnboardingTitle(title: L10n.text("连接 AI"), detail: L10n.text("无需连接 AI，也能使用本地搜索和剪贴板"))
            AskyScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 2), spacing: 12) {
                    ForEach(LocalAIProvider.allCases, id: \.self) { provider in
                        LocalAIProviderRow(app: app, provider: provider,
                                           result: $app.localCatalogs[provider], onboarding: true)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(minHeight: 82)
                            .onboardingCard(radius: 14)
                    }
                }
                .padding(8)
            }
            .frame(width: 528, height: 192)
            Button { editing = true } label: {
                HStack(spacing: 6) {
                    Image(mingCute: "plus", size: 15)
                    Text(L10n.text("添加 API 供应商"))
                }
                .padding(.horizontal, 14)
                .frame(height: 34)
            }
            .buttonStyle(SolidActionButtonStyle(prominent: false, radius: 10))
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
    let title: String
    let detail: String?

    var body: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.system(size: 20, weight: .medium))
                .frame(minHeight: 30)
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail)
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .frame(minHeight: 21)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct OnboardingAction: View {
    let title: String
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .medium))
                .opacity(busy ? 0 : 1)
                .overlay { if busy { SettingsActivityIndicator() } }
                .padding(.horizontal, 10)
                .frame(minWidth: 62, minHeight: 28)
                .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.pressless)
        .disabled(busy)
    }
}

private struct OnboardingCard: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background {
            shape.fill(SolidWindowPalette.settingsDialogBackground(scheme))
                .shadow(color: .black.opacity(0.04),
                        radius: 6, y: 3)
        }
        .overlay(shape.strokeBorder(ThemeColor.kBorderIntense, lineWidth: 1).allowsHitTesting(false))
    }
}

private extension View {
    func onboardingCard(radius: CGFloat = 16) -> some View {
        modifier(OnboardingCard(radius: radius))
    }
}

private struct OnboardingOrbits: View {
    private let blue = BrandColor.blue.tint
    private let violet = BrandColor.purple.tint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            artwork(at: reduceMotion ? 0 : timeline.date.timeIntervalSince(start))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func artwork(at time: Double) -> some View {
        ZStack {
            EllipticalGradient(colors: [blue.opacity(0.16), .clear])
                .frame(width: 640, height: 234)
            EllipticalGradient(colors: [violet.opacity(0.26), .clear])
                .frame(width: 358, height: 156 + 24 * sin(time * 0.9))
                .rotationEffect(.degrees(12 * sin(time * 0.54)))
                .offset(x: 115 * cos(time * 0.69), y: 24 * sin(time * 0.93))
            EllipticalGradient(colors: [blue.opacity(0.28), .clear])
                .frame(width: 326, height: 128 + 28 * cos(time * 0.8))
                .rotationEffect(.degrees(-14 * cos(time * 0.62)))
                .offset(x: -138 * cos(time * 0.57), y: -22 * sin(time * 1.08))

            orbit(482, 116, tilt: -12 + 3 * sin(time * 0.53), opacity: 0.48,
                  phase: time * 0.42, dots: [(146, 7), (325, 4.5)])
            orbit(408, 106, tilt: 9 + 4 * sin(time * 0.64), opacity: 0.42,
                  phase: -time * 0.55, dots: [(202, 4.5), (28, 7)])
            orbit(582, 136, tilt: -5 + 3 * sin(time * 0.45), opacity: 0.32,
                  phase: time * 0.31, dots: [(10, 4), (242, 3.5)])
        }
    }

    private func orbit(_ width: CGFloat, _ height: CGFloat, tilt: Double,
                       opacity: Double, phase: Double, dots: [(Double, CGFloat)]) -> some View {
        Ellipse()
            .stroke(LinearGradient(colors: [blue.opacity(0.08), blue.opacity(0.58), violet.opacity(0.16),
                                             blue.opacity(0.62), blue.opacity(0.06)],
                                   startPoint: .leading, endPoint: .trailing), lineWidth: 0.8)
            .opacity(opacity)
            .frame(width: width, height: height)
            .overlay {
                ForEach(dots.indices, id: \.self) { i in
                    let radians = dots[i].0 * .pi / 180 + phase
                    let diameter = dots[i].1 * (1 + 0.2 * sin(radians))
                    Circle().fill(LinearGradient(colors: [.white, blue.opacity(0.65)],
                                                 startPoint: .top, endPoint: .bottom))
                        .frame(width: diameter, height: diameter)
                        .shadow(color: blue.opacity(0.65), radius: 4)
                        .offset(x: cos(radians) * width / 2, y: sin(radians) * height / 2)
                }
            }
            .rotationEffect(.degrees(tilt))
    }
}

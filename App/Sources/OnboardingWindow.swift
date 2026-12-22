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

    var body: some View {
        VStack(spacing: 0) {
            header
            Group {
                if flow.step == .welcome {
                    welcome
                } else {
                    stepContent
                        .frame(width: 470)
                        .padding(.top, 26)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .bottom) { SettingsToastOverlay(model: app.settingsToast) }
            footer
        }
        .font(.system(size: 13))
        .foregroundStyle(ThemeColor.kText)
        .environment(app.settingsToast)
        .solidWindowBackground(in: RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
    }

    @ViewBuilder private var stepContent: some View {
        switch flow.step {
        case .welcome: EmptyView()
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
        ZStack {
            WindowDragArea()
            HStack(spacing: 7) {
                ForEach(OnboardingFlow.Step.allCases, id: \.self) { step in
                    Circle().fill(ThemeColor.kText)
                        .opacity(step == flow.step ? 0.9 : 0.22)
                        .frame(width: 5, height: 5)
                }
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
            .padding(.trailing, 20)
        }
        .frame(height: 60)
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
        return VStack(spacing: 25) {
            OnboardingTitle(title: L10n.text("准备就绪"),
                            detail: !shortcut.isEmpty && app.hotKeyStatus == L10n.text("已注册")
                                ? L10n.format("现在按下 %@，试试快速搜索", shortcut) : nil)
            VStack(spacing: 0) {
                VStack(spacing: 2) {
                    reference(.applications, L10n.text("快速搜索"), prefs.launcherHotKey)
                        .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 8))
                    reference(.clipboard, L10n.text("剪贴板历史"), prefs.clipboardHotKey, keyword: app.commandKeyword("clipboard"))
                    reference(.ai, L10n.text("AI 对话"), prefs.agentHotKey)
                    reference(.notepad, L10n.text("记事本"), prefs.notepadHotKey)
                }
                .padding(8)
                Divider()
                HStack(spacing: 7) {
                    Image("AskyLauncherMark").resizable().frame(width: 18, height: 18)
                        .foregroundStyle(ThemeColor.kIconSubtle).accessibilityHidden(true)
                    Spacer()
                    Text(L10n.text("更多操作"))
                    OnboardingKeyCap(value: "⌘ K").padding(.trailing, 11)
                    Text(L10n.text("打开设置"))
                    OnboardingKeyCap(value: "⌘ ,")
                }
                .font(.system(size: 12))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .padding(.horizontal, 18)
                .frame(minHeight: 44)
            }
            .onboardingCard(elevated: true)
        }
    }

    private func reference(_ icon: LauncherFunctionIcon.Kind, _ title: String,
                           _ shortcut: LauncherActionShortcut?, keyword: String = "") -> some View {
        let label = shortcut?.label ?? ""
        return HStack(spacing: 9) {
            LauncherFunctionIcon(kind: icon).accessibilityHidden(true)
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
                OnboardingKeyCap(value: label)
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 37)
        .accessibilityElement(children: .combine)
        .accessibilityValue([keyword, label].filter { !$0.isEmpty }.joined(separator: ", "))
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
        VStack(spacing: 25) {
            OnboardingTitle(title: L10n.text("连接 AI"), detail: L10n.text("无需连接 AI，也能使用本地搜索和剪贴板"))
            VStack(spacing: 0) {
                AskyScrollView {
                    VStack(spacing: 0) {
                        ForEach(LocalAIProvider.allCases, id: \.self) { provider in
                            if provider != LocalAIProvider.allCases.first { Divider().padding(.leading, 31) }
                            LocalAIProviderRow(app: app, provider: provider,
                                               result: $app.localCatalogs[provider], onboarding: true)
                                .frame(minHeight: 44)
                        }
                    }
                }
                .frame(height: 179)
                Divider()
                Button { editing = true } label: {
                    HStack(spacing: 11) {
                        SettingsListGlyph(symbol: "plus").frame(width: 20)
                        Text(L10n.text("添加 API 供应商"))
                    }
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .frame(maxWidth: .infinity, minHeight: 43, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 3)
            .onboardingCard()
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

private struct OnboardingKeyCap: View {
    let value: String

    var body: some View {
        Text(value)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(ThemeColor.kTextSubtle)
            .padding(.horizontal, 6)
            .frame(minHeight: 21)
            .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(ThemeColor.kBorder) }
            .fixedSize()
    }
}

private struct OnboardingCard: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let radius: CGFloat
    let elevated: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background {
            shape.fill(SolidWindowPalette.settingsDialogBackground(scheme))
                .shadow(color: .black.opacity(elevated ? 0.08 : 0.04),
                        radius: elevated ? 12 : 6, y: elevated ? 8 : 3)
        }
        .overlay(shape.strokeBorder(ThemeColor.kBorderIntense, lineWidth: 1).allowsHitTesting(false))
    }
}

private extension View {
    func onboardingCard(radius: CGFloat = 16, elevated: Bool = false) -> some View {
        modifier(OnboardingCard(radius: radius, elevated: elevated))
    }
}

/// The dots rotate with their own ellipse, keeping their centers on the path.
private struct OnboardingOrbits: View {
    private let blue = BrandColor.blue.tint
    private let violet = BrandColor.purple.tint

    var body: some View {
        ZStack {
            EllipticalGradient(colors: [blue.opacity(0.18), .clear])
                .frame(width: 640, height: 240)
            EllipticalGradient(colors: [violet.opacity(0.12), .clear])
                .frame(width: 288, height: 158).offset(x: 59, y: 6)
            orbit(482, 116, tilt: -12, opacity: 0.42, dots: [(146, 7), (325, 4.5)])
            orbit(408, 106, tilt: 9, opacity: 0.36, dots: [(202, 4.5), (28, 7)])
            orbit(582, 136, tilt: -5, opacity: 0.24, dots: [(10, 4), (242, 3.5)])
        }
        .allowsHitTesting(false)
    }

    private func orbit(_ width: CGFloat, _ height: CGFloat, tilt: Double,
                       opacity: Double, dots: [(Double, CGFloat)]) -> some View {
        Ellipse()
            .stroke(LinearGradient(colors: [blue.opacity(0.08), blue.opacity(0.58), violet.opacity(0.16),
                                             blue.opacity(0.62), blue.opacity(0.06)],
                                   startPoint: .leading, endPoint: .trailing), lineWidth: 0.8)
            .opacity(opacity)
            .frame(width: width, height: height)
            .overlay {
                ForEach(dots.indices, id: \.self) { i in
                    let radians = dots[i].0 * .pi / 180
                    let diameter = dots[i].1
                    Circle().fill(LinearGradient(colors: [.white, blue.opacity(0.65)],
                                                 startPoint: .top, endPoint: .bottom))
                        .frame(width: diameter, height: diameter)
                        .shadow(color: blue.opacity(0.2), radius: 2, y: 1)
                        .offset(x: cos(radians) * width / 2, y: sin(radians) * height / 2)
                }
            }
            .rotationEffect(.degrees(tilt))
    }
}

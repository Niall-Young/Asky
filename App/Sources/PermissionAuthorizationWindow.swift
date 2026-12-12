import AppKit
import SwiftUI
import Observation
import Theme
import ToolService

@MainActor @Observable
private final class PermissionAuthorizationModel {
    let permission: SystemPermission
    var docked = false
    var preparing = true
    var regrant = false
    var cardAbsent = false
    var dropped = false
    var needsRelaunch = false
    var message: String?

    init(permission: SystemPermission) { self.permission = permission }
}

@MainActor
struct PermissionAuthorizationSettingsHandle {
    let windowFrame: () -> CGRect?
    let dismiss: () -> Void
}

/// A standalone, nonmodal panel follows the top edge of System Settings without activating Asky.
@MainActor
final class PermissionAuthorizationWindow: NSObject, NSWindowDelegate {
    static let shared = PermissionAuthorizationWindow()
    private var panel: NSPanel?
    private weak var hostingView: NSView?
    private var model: PermissionAuthorizationModel?
    private var settingsSession: PermissionAuthorizationSettingsHandle?
    private var observation: Task<Void, Never>?
    private var generation = UUID()
    private let readState: (SystemPermission) async -> PermissionState
    private let openPermissionSettings: (SystemPermission) throws -> PermissionAuthorizationSettingsHandle
    private let resetAuthorization: (SystemPermission) async -> Void

    var window: NSPanel? { panel }

    init(readState: @escaping (SystemPermission) async -> PermissionState = { await SystemPermissions.state($0) },
         openSettings: @escaping (SystemPermission) throws -> PermissionAuthorizationSettingsHandle = {
             let session = try SystemPermissions.openAuthorizationSettings($0)
             return PermissionAuthorizationSettingsHandle(windowFrame: { session.windowFrame }, dismiss: { session.dismiss() })
         },
         resetAuthorization: @escaping (SystemPermission) async -> Void = { await SystemPermissions.resetAuthorization($0) }) {
        self.readState = readState
        self.openPermissionSettings = openSettings
        self.resetAuthorization = resetAuthorization
        super.init()
    }

    func show(_ permission: SystemPermission, colorScheme: ColorScheme) {
        guard permission.supportsAppDrag else { return }
        cancel()
        let generation = UUID()
        self.generation = generation
        let model = PermissionAuthorizationModel(permission: permission)
        self.model = model
        let view = PermissionAuthorizationView(model: model, close: { [weak self] in self?.cancel() },
            reopenSettings: { [weak self] in self?.openSettings(for: model) },
            relaunch: {
                do { try SystemPermissions.relaunchApp() }
                catch { model.message = error.localizedDescription }
            },
            dropEnded: { [weak self] accepted in self?.dropEnded(accepted, model: model, generation: generation) })
            .environment(\.colorScheme, colorScheme)
        let host = NSHostingView(rootView: view)
        let panel = AuthorizationPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
        panel.title = "\(permission.title) — Asky"
        panel.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        hostingView = host
        panel.contentView = WindowSurface.glassContentView(host, cornerRadius: 24)
        if !WindowSurface.usesNativeGlass, let surface = panel.contentView {
            WindowSurface.updateCorners(of: surface, radius: 24, circular: false)
        }
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        panel.setContentSize(host.fittingSize)
        self.panel = panel
        // Avoid flashing the panel on the wrong display while Settings launches.
        // Still show progress and allow cancellation if preparation or launch is slow.
        Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self, self.generation == generation else { return }
            self.showUnattachedPanel()
        }

        observation = Task { [weak self] in
            guard let self else { return }
            let initial = await self.readState(permission)
            guard self.generation == generation, !Task.isCancelled else { return }
            model.regrant = initial == .authorized
            // A switched-on entry that does not apply belongs to another build's signature and makes
            // System Settings reject the drop. Remove it so dragging the card adds and enables this build.
            if initial != .authorized {
                await self.resetAuthorization(permission)
                guard self.generation == generation, !Task.isCancelled else { return }
                model.needsRelaunch = permission.requiresRelaunchAfterGrant
            }
            model.preparing = false
            var progress = PermissionAuthorizationProgress(initialState: initial)
            self.openSettings(for: model)
            while self.generation == generation, !Task.isCancelled {
                let state = await self.readState(permission)
                guard self.generation == generation, !Task.isCancelled else { return }
                self.resizeToContent()
                if progress.observe(state) {
                    self.settingsSession?.dismiss()
                    // The switch is on, but capture keeps failing until Asky restarts.
                    if permission.requiresRelaunchAfterGrant {
                        model.needsRelaunch = true
                        model.cardAbsent = true
                        self.undock()
                        self.showUnattachedPanel()
                    } else {
                        self.cancel()
                    }
                    return
                }
                // Follow late launches, moves and pane resizes without increasing permission reads.
                for _ in 0..<5 {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    guard self.generation == generation, !Task.isCancelled else { return }
                    self.followSettings()
                }
            }
        }
    }

    /// An accepted drop that does not produce a working grant brings the card back for a retry.
    /// Screen recording cannot be confirmed before relaunch, so its card stays hidden.
    private func dropEnded(_ accepted: Bool, model: PermissionAuthorizationModel, generation: UUID) {
        model.cardAbsent = accepted
        guard accepted, !model.permission.requiresRelaunchAfterGrant else { return }
        model.dropped = true
        Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, self.generation == generation else { return }
            // The drop did not produce a working grant: bring the card back so it can be retried.
            if await self.readState(model.permission) != .authorized {
                guard self.generation == generation else { return }
                model.cardAbsent = false
                self.resizeToContent()
            }
        }
    }

    private func openSettings(for model: PermissionAuthorizationModel) {
        do {
            settingsSession = try openPermissionSettings(model.permission)
            model.message = nil
            resizeToContent()
            followSettings()
        } catch {
            model.message = error.localizedDescription
            showUnattachedPanel()
        }
    }

    func cancel() {
        generation = UUID()
        observation?.cancel()
        observation = nil
        settingsSession = nil
        let oldPanel = panel
        panel = nil
        hostingView = nil
        model = nil
        oldPanel?.delegate = nil
        oldPanel?.close()
    }

    func windowWillClose(_ notification: Notification) { cancel() }

    private func resizeToContent() {
        guard model?.docked != true, let panel, let content = hostingView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        if size.width > 0, size.height > 0, size != panel.frame.size {
            panel.setContentSize(size)
            if !WindowSurface.usesNativeGlass { panel.invalidateShadow() }
        }
    }

    private func showUnattachedPanel() {
        guard let panel, !panel.isVisible, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        panel.setFrameTopLeftPoint(NSPoint(x: visible.midX - panel.frame.width / 2, y: visible.maxY - 8))
        panel.makeKeyAndOrderFront(nil)
    }

    private func undock() {
        guard let panel, let model, model.docked else { return }
        model.docked = false
        panel.isMovableByWindowBackground = true
        resizeToContent()
    }

    private func followSettings() {
        guard let panel, let model else { return }
        guard model.message == nil, let frame = settingsSession?.windowFrame(),
              let screen = NSScreen.screens.filter({ $0.frame.intersects(frame) }).max(by: {
                  let a = $0.frame.intersection(frame)
                  let b = $1.frame.intersection(frame)
                  return a.width * a.height < b.width * b.height
              }) else {
            undock()
            return
        }
        let animate = !model.docked && panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        model.docked = true
        panel.isMovableByWindowBackground = false
        let target = Self.dockedFrame(settings: frame, visible: screen.visibleFrame)
        if panel.frame != target { panel.setFrame(target, display: true, animate: animate) }
        if !panel.isVisible { panel.makeKeyAndOrderFront(nil) }
    }

    private static func dockedFrame(settings: CGRect, visible: CGRect) -> CGRect {
        // Before Accessibility is granted Quartz exposes only the outer frame.
        // The standard 740 pt Settings window has a 232 pt sidebar and a 508 pt detail pane.
        let width = min(max(settings.width - 232, 420), 600, visible.width)
        let height: CGFloat = 96
        let x = min(max(settings.maxX - width, visible.minX), visible.maxX - width)
        let top = min(max(settings.maxY - 4, visible.minY + height), visible.maxY)
        return CGRect(x: x, y: top - height, width: width, height: height)
    }
}

private final class AuthorizationPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { close() }
}

private struct PermissionAuthorizationView: View {
    let model: PermissionAuthorizationModel
    let close: () -> Void
    let reopenSettings: () -> Void
    let relaunch: () -> Void
    let dropEnded: (Bool) -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    private var canDrag: Bool { SystemPermissions.canDragApp(at: SystemPermissions.appURL) }

    var body: some View {
        Group {
            if model.docked {
                HStack(spacing: 12) {
                    card.frame(width: PermissionAppCard.dockedSize.width, height: PermissionAppCard.dockedSize.height)
                    VStack(alignment: .leading, spacing: 5) {
                        if !model.needsRelaunch { title }
                        instructions
                        if model.needsRelaunch { relaunchButton.controlSize(.small) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    closeButton.frame(maxHeight: .infinity, alignment: .top)
                }
                .padding(12)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top) {
                        title
                        Spacer()
                        closeButton
                    }
                    card.frame(height: 80)
                    instructions
                    if let message = model.message {
                        Text(message).font(.system(size: 13)).foregroundStyle(ThemeColor.kTextNegative)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if model.message != nil || model.needsRelaunch {
                        HStack(spacing: AppDialogLayout.buttonRowSpacing) {
                            if model.message != nil {
                                Button(NSLocalizedString("打开系统设置", comment: ""), action: reopenSettings)
                                    .compatibleGlassButtonStyle()
                            }
                            if model.needsRelaunch { relaunchButton }
                        }
                    }
                }
                .padding(20)
                .frame(width: 360)
            }
        }
        .foregroundStyle(ThemeColor.kText)
        .windowSurfaceBackground(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var title: some View {
        Text(NSLocalizedString(model.permission.title, comment: ""))
            .font(.system(size: 16, weight: model.docked ? .medium : .regular))
    }

    private var closeButton: some View {
        Button(action: close) {
            Image(mingCute: "xmark", size: 12)
                .frame(width: 28, height: 28).contentShape(.circle)
        }
        .buttonStyle(.pressless).foregroundStyle(ThemeColor.kTextSubtle)
        .accessibilityLabel(NSLocalizedString("关闭", comment: ""))
    }

    private var relaunchButton: some View {
        Button(NSLocalizedString("重新启动 Asky", comment: ""), action: relaunch)
            .compatibleGlassButtonStyle(prominent: true)
    }

    @ViewBuilder private var card: some View {
        if canDrag {
            PermissionAppDragCard(onStarted: { model.cardAbsent = true }, onEnded: dropEnded, compact: model.docked)
                .opacity(model.preparing || model.cardAbsent ? 0 : 1)
                .allowsHitTesting(!model.preparing && !model.cardAbsent)
        } else {
            PermissionAppCard(colorScheme: colorScheme, reduceTransparency: reduceTransparency, compact: model.docked)
                .opacity(0.5)
        }
    }

    private var instructions: some View {
        Text(NSLocalizedString(model.preparing
            ? "正在准备授权…"
            : !canDrag
            ? "请先将 Asky.app 移到“应用程序”文件夹并重新打开，再拖拽授权。"
            : model.needsRelaunch
            ? "将卡片拖入系统设置，然后重新启动 Asky 使屏幕录制生效。"
            : model.dropped && !model.cardAbsent
            ? "仍未生效，请再拖一次。"
            : model.regrant
            ? "先删除旧条目，再拖入卡片并开启。"
            : "将卡片拖入系统设置，开启 Asky 开关。", comment: ""))
            .font(.system(size: model.docked ? 13 : 14)).foregroundStyle(ThemeColor.kTextSubtle)
            .minimumScaleFactor(model.docked ? 0.85 : 1)
            .fixedSize(horizontal: false, vertical: !model.docked)
    }
}

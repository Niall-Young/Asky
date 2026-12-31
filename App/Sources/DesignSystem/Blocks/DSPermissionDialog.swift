import SwiftUI
import ToolService

struct DSPermissionDialog: View {
    enum Domain {
        case system(SystemPermission)
        case bluetooth

        var title: String {
            switch self {
            case .system(let permission): permission.title
            case .bluetooth: L10n.text("蓝牙", table: .systemSettings)
            }
        }

        @MainActor var artwork: LauncherArtworkRequest {
            switch self {
            case .system(.accessibility): .systemSetting(.accessibility)
            case .system(let permission): LauncherSystemArtwork.permission(permission).request
            case .bluetooth: .systemSetting(.bluetooth)
            }
        }
    }

    enum Step {
        case request, settings, permissionsPage, restricted, restart, failure
        var action: String {
            switch self {
            case .request: L10n.text("去授权")
            case .settings: L10n.text("打开系统设置")
            case .permissionsPage: L10n.text("前往系统权限")
            case .restricted, .failure: L10n.text("好")
            case .restart: L10n.text("重新启动 Asky")
            }
        }

        var status: String {
            switch self {
            case .request: L10n.text(PermissionState.notDetermined.rawValue)
            case .settings, .permissionsPage: L10n.text("未授权")
            case .restricted: L10n.text(PermissionState.restricted.rawValue)
            case .restart: L10n.text("已授权")
            case .failure: ""
            }
        }

        var offersLater: Bool { self != .restricted && self != .failure }
    }

    let domain: Domain
    let reason: String
    let step: Step
    var surface: DSDialogSurface = .glass
    var bodyLimit = AppDialogLayout.maxBodyHeight
    let proceed: () -> Void
    let close: () -> Void

    var body: some View {
        DSAlertDialog(title: domain.title, subtitle: step.status, message: reason, artwork: domain.artwork,
                      width: DSSizing.permissionWidth, surface: surface, bodyLimit: bodyLimit,
                      cancel: step.offersLater ? DSDialogAction(title: L10n.text("稍后"),
                          identifier: "app-dialog-button-1", perform: close) : nil,
                      primary: DSDialogAction(title: step.action, identifier: "app-dialog-button-0",
                          shortcut: step == .restart ? .none : .enter, isDestructive: step == .restart, perform: proceed),
                      close: close) {
            EmptyView()
        }
    }

    /// Retain the NSAlert response contract for injected presenters and startup fallback.
    static func alert(_ domain: Domain, reason: String, step: Step) -> NSAlert {
        let alert = AppContentAlert()
        alert.messageText = domain.title
        alert.informativeText = [reason, step.status].filter { !$0.isEmpty }.joined(separator: "\n")
        if step == .restart {
            alert.addDeliberateButton(step.action, risk: .destructive)
        } else {
            alert.addButton(withTitle: step.action)
        }
        if step.offersLater { alert.addButton(withTitle: L10n.text("稍后")).keyEquivalent = "\u{1b}" }
        alert.width = DSSizing.permissionWidth
        alert.render = { buttons, surface, limit in
            AnyView(DSPermissionDialog(domain: domain, reason: reason, step: step, surface: surface,
                                       bodyLimit: limit, proceed: buttons[0].action, close: buttons.last!.action))
        }
        return alert
    }
}

extension DSPermissionDialog {
    struct Compact: View {
        let model: PermissionAuthorizationModel
        let canDrag: Bool
        var simulateDrop = false
        @State private var dragging = false
        let close: () -> Void
        let reopenSettings: () -> Void
        let relaunch: () -> Void
        let dropEnded: (Bool) -> Void

        var body: some View {
            let dismiss = DSDialogAction(title: L10n.text("关闭"), identifier: "permission-close", perform: close)
            let restart = DSDialogAction(title: L10n.text("重新启动 Asky"), identifier: "permission-relaunch",
                                         isDestructive: true, perform: relaunch)
            let retry = DSDialogAction(title: L10n.text("打开系统设置"), identifier: "permission-reopen",
                                       perform: reopenSettings)
            let action = model.message != nil ? retry : model.needsRelaunch ? restart : nil
            DSAlertDialog(title: model.permission.title, message: model.message ?? instruction,
                          isError: model.message != nil, artwork: Domain.system(model.permission).artwork,
                          width: DSSizing.permissionWidth,
                          surface: .window, cancel: action == nil ? nil : dismiss, primary: action ?? dismiss,
                          close: close) {
                // Keep the drag source mounted until AppKit reports completion or cancellation.
                if canDrag && !model.preparing && model.message == nil && (dragging || !model.cardAbsent) {
                    PermissionAppDragCard(onStarted: { dragging = true; model.cardAbsent = true },
                                          onEnded: { accepted in dragging = false; dropEnded(accepted) },
                                          instruction: instruction, simulateDrop: simulateDrop)
                        .frame(maxWidth: .infinity).frame(height: PermissionCardLayout.cardHeight)
                        .padding(.top, DSSpacing.md)
                        .opacity(model.cardAbsent ? 0 : 1)
                        .allowsHitTesting(!model.cardAbsent)
                        .accessibilityHidden(model.cardAbsent)
                }
            }
        }

        private var instruction: String {
            if model.preparing { return L10n.text("正在准备授权…") }
            if !canDrag { return L10n.text("请先将 Asky.app 移到“应用程序”文件夹并重新打开，再拖拽授权。") }
            if model.cardAbsent && model.dropped {
                return model.needsRelaunch ? L10n.text("开启 Asky 后，重新启动应用。") : L10n.text("在列表中开启 Asky。")
            }
            if model.dropped { return L10n.text("仍未生效，请再拖一次。") }
            if model.regrant { return L10n.text("先移除旧的 Asky，再拖入列表并开启。") }
            if model.needsRelaunch { return L10n.text("拖入列表并开启，然后重启 Asky。") }
            return L10n.text("拖入权限列表并开启。")
        }
    }
}

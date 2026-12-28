import AppKit
import ToolService

@MainActor
enum AccessibilityAlertPresenter {
    private static var lastPrompt: ContinuousClock.Instant?
    private static var isPresenting = false

    static func present(for app: AppModel, message: String = L10n.text("窗口操作需要辅助功能权限，请在系统设置中允许 Asky")) async {
        guard !isPresenting, WindowPresentation.prepareForPresentation() else { return }
        let now = ContinuousClock.now
        if let lastPrompt, lastPrompt.duration(to: now) < .seconds(3) { return }
        lastPrompt = now
        isPresenting = true
        defer { isPresenting = false }

        let alert = AppDialog.make()
        alert.messageText = message
        alert.addButton(withTitle: L10n.text("前往系统权限"))
        alert.addButton(withTitle: L10n.text("好")).keyEquivalent = "\u{1b}"
        NSApp.activate()
        if await AppDialog.present(alert) == .alertFirstButtonReturn {
            app.openSettings(.permissions)
        }
    }
}

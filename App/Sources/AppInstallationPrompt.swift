import AppKit
import SwiftUI
import ToolService

@MainActor
enum AppInstallationPrompt {
    /// Runs before models, hotkeys and permission flows are initialized.
    static func handleLaunchIfNeeded() -> Bool {
        guard ToolService.appInstallationRequired else { return false }
        // Launch Services can route a relaunch (e.g. after an update) to another registered copy;
        // when the installed app is not older, hand over to it without asking. Once only, to avoid loops.
        if let installed = ToolService.existingInstalledApp, ToolService.installedAppIsCurrent(installed),
           !CommandLine.arguments.contains(ToolService.redirectedLaunchArgument),
           (try? ToolService.reopenInstalledAppAfterExit(at: installed)) != nil {
            NSApp.terminate(nil)
            return true
        }
        NSApp.activate(ignoringOtherApps: true)
        let alert = AppDialog.make()
        alert.messageText = NSLocalizedString("安装 Asky", comment: "")
        if let installed = ToolService.existingInstalledApp {
            alert.informativeText = NSLocalizedString("应用程序中已有 Asky，请打开已安装的版本。", comment: "")
            alert.addButton(withTitle: NSLocalizedString("打开已安装的版本", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("退出", comment: ""))
            if AppDialogPresenter.shared.runStartupAlert(alert) == .alertFirstButtonReturn {
                do { try ToolService.reopenInstalledAppAfterExit(at: installed) }
                catch { showError(error) }
            }
            NSApp.terminate(nil)
        } else {
            alert.informativeText = NSLocalizedString("Asky 需要先安装到“应用程序”，才能正常授权和更新。安装后会自动重新打开。", comment: "")
            alert.addButton(withTitle: NSLocalizedString("安装并重新打开", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("退出", comment: ""))
            guard AppDialogPresenter.shared.runStartupAlert(alert) == .alertFirstButtonReturn else {
                NSApp.terminate(nil)
                return true
            }
            let card = DSAlertDialog(title: L10n.text("安装 Asky"), message: L10n.text("正在安装…"),
                                     surface: .window, close: {}) {
                DSLoadingIndicator(ink: DSColor.Text.secondary)
                    .frame(width: DSSizing.glyph, height: DSSizing.glyph).padding(.top, DSSpacing.md)
            }
            let progress = AppDialogPresenter.shared.standalonePanel(
                card: AnyView(card), width: DSSizing.alertWidth, relativeTo: nil)
            progress.makeKeyAndOrderFront(nil)
            Task {
                do {
                    let installed = try await ToolService.installAppInApplications()
                    try ToolService.reopenInstalledAppAfterExit(at: installed)
                } catch { showError(error) }
                progress.close()
                NSApp.terminate(nil)
            }
        }
        return true
    }

    private static func showError(_ error: Error) {
        let alert = AppContentAlert.detailed(
            message: NSLocalizedString("请在 Finder 中将 Asky.app 拖入“应用程序”，然后从那里重新打开。", comment: ""),
            details: [error.localizedDescription])
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("无法安装 Asky", comment: "")
        alert.addButton(withTitle: NSLocalizedString("打开应用程序文件夹", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("退出", comment: ""))
        if AppDialogPresenter.shared.runStartupAlert(alert) == .alertFirstButtonReturn { ToolService.revealAppInstallationFolder() }
    }
}

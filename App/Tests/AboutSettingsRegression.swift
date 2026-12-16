import AppKit
import SwiftUI
import ToolService

@main @MainActor
enum AboutSettingsRegression {
    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                verifyAppearanceResolution()

                let root = FileManager.default.temporaryDirectory.appending(path: "Asky-about-\(UUID())")
                defer { try? FileManager.default.removeItem(at: root) }
                let model = try AppModel(root: root)
                model.settingsTab = SettingsPage.about.rawValue
                AppAppearance.apply(model.preferences.appearance)
                let window = SettingsWindow.make(app: model)
                let presentation = WindowPresentation()
                presentation.show(window)
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                try await Task.sleep(for: .milliseconds(450))

                let expectedSystemDark = AppAppearance.systemPrefersDark()
                let windowIsDark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                precondition(windowIsDark == expectedSystemDark,
                             "System appearance mismatch: windowIsDark=\(windowIsDark) expectedSystemDark=\(expectedSystemDark)")

                @MainActor func allPushButtons(in view: NSView) -> [NSButton] {
                    var result: [NSButton] = []
                    if let button = view as? NSButton, button.title != "" {
                        result.append(button)
                    }
                    for child in view.subviews { result += allPushButtons(in: child) }
                    return result
                }

                @MainActor func capture(_ name: String) throws {
                    let path = "build/settings-about-\(name).png"
                    let capture = Process()
                    capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
                    capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), path]
                    try capture.run()
                    capture.waitUntilExit()
                    precondition(capture.terminationStatus == 0, "screencapture failed for \(path)")
                }

                for (name, appearance) in [("light", "light"), ("dark", "dark")] {
                    model.preferences.appearance = appearance
                    window.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
                    try await Task.sleep(for: .milliseconds(450))

                    let content = window.contentView!
                    let buttons = allPushButtons(in: content)
                    let titles = buttons.map(\.title)
                    precondition(!titles.contains("GitHub"),
                                 "Duplicate 'GitHub' button must be removed from About page (buttons: \(titles))")

                    let checkTitle = NSLocalizedString("检查更新", comment: "")
                    let viewRepoTitle = NSLocalizedString("查看仓库", comment: "")
                    let starRepoTitle = NSLocalizedString("去点 Star", comment: "")

                    let checkButtons = buttons.filter { $0.title == checkTitle }
                    let repoButtons = buttons.filter { $0.title == viewRepoTitle || $0.title == starRepoTitle }
                    precondition(checkButtons.count == 1, "Expected 1 update button, got \(checkButtons.count) (\(titles))")
                    precondition(checkButtons[0].isEnabled, "Idle check-for-updates button must be enabled")
                    precondition(repoButtons.count == 1, "Expected 1 repository button, got \(repoButtons.count) (\(titles))")
                    precondition(repoButtons[0].image != nil, "Single repository button must show GitHubMark icon")

                    let checkFrame = checkButtons[0].convert(checkButtons[0].bounds, to: content)
                    let repoFrame = repoButtons[0].convert(repoButtons[0].bounds, to: content)
                    let checkAboveRepo = content.isFlipped ? checkFrame.midY < repoFrame.midY : checkFrame.midY > repoFrame.midY
                    precondition(checkAboveRepo,
                                 "Software Update (\(checkFrame.midY)) must sit above Open Source (\(repoFrame.midY))")

                    try capture(name)
                }

                // Exercise an active download and confirm the UI offers an enabled cancel action
                // instead of a permanently disabled "Check for Updates" button, then recovers cleanly.
                let sampleRelease = AppRelease(
                    version: "9.9.9",
                    name: "Asky 9.9.9",
                    pageURL: URL(string: "https://github.com/Niall-Young/Asky/releases/tag/v9.9.9")!,
                    archiveURL: URL(string: "https://github.com/Niall-Young/Asky/releases/download/v9.9.9/Asky-9.9.9-macos-arm64.zip")!,
                    checksumURL: URL(string: "https://github.com/Niall-Young/Asky/releases/download/v9.9.9/Asky-9.9.9-macos-arm64.zip.sha256")!
                )
                let cancelledFlag = LockedFlag()
                let mockUpdater = AppUpdater(
                    checkOperation: { sampleRelease },
                    stageOperation: { _, progress in
                        await progress("\(NSLocalizedString("正在下载…", comment: "")) 42%")
                        do {
                            try await Task.sleep(for: .seconds(30))
                        } catch {
                            cancelledFlag.set()
                            throw CancellationError()
                        }
                        throw CancellationError()
                    }
                )
                model.replaceUpdaterForTesting(mockUpdater)
                model.preferences.appearance = "light"
                window.appearance = NSAppearance(named: .aqua)
                mockUpdater.startCheck(stage: true)
                try await Task.sleep(for: .milliseconds(350))

                let content = window.contentView!
                let split = window.contentViewController?.children.first as? NSSplitViewController
                let detail = split?.splitViewItems.last?.viewController.view
                precondition(!window.isOpaque && !content.isOpaque && window.backgroundColor.alphaComponent == 0)
                precondition(detail?.isOpaque == true && detail?.layer?.isOpaque == true && detail?.layer?.backgroundColor?.alpha == 1,
                             "The update progress indicator needs an opaque detail backing")
                precondition(content.subviews.count == 1,
                             "Idle Settings window must not stack extra full-window backdrop or toast overlays (subviews: \(content.subviews.count))")
                let downloadingButtons = allPushButtons(in: content)
                let cancelTitle = NSLocalizedString("取消下载", comment: "")
                let downloadTitle = NSLocalizedString("下载更新", comment: "")
                let checkTitle = NSLocalizedString("检查更新", comment: "")
                let cancelButtons = downloadingButtons.filter { $0.title == cancelTitle }
                precondition(cancelButtons.count == 1 && cancelButtons[0].isEnabled,
                             "Downloading state must expose an enabled Cancel Download button (buttons: \(downloadingButtons.map(\.title)))")
                precondition(!downloadingButtons.contains(where: { $0.title == checkTitle && !$0.isEnabled }),
                             "Downloading state must not show a disabled Check for Updates button")
                try capture("downloading-light")

                mockUpdater.cancel()
                try await Task.sleep(for: .milliseconds(300))
                precondition(cancelledFlag.value, "Cancelling a download must cancel the underlying stage task")
                precondition(mockUpdater.status == .available(sampleRelease),
                             "Cancelling a download must return to .available, got \(mockUpdater.status)")
                let recoveredButtons = allPushButtons(in: content)
                let downloadButtons = recoveredButtons.filter { $0.title == downloadTitle }
                precondition(downloadButtons.count == 1 && downloadButtons[0].isEnabled,
                             "After cancellation, Download Update button must be enabled (buttons: \(recoveredButtons.map(\.title)))")

                window.close()
                print("About page hierarchy, update cancellation and system appearance regression passed")
                exit(0)
            } catch {
                fputs("AboutSettingsRegression failed: \(error)\n", stderr)
                exit(1)
            }
        }
        application.run()
    }

    private static func verifyAppearanceResolution() {
        precondition(
            AppAppearance.resolvedAppAppearance(for: "system", nativeSystemIsDark: false, globalSystemIsDark: false) == nil,
            "Matching light system appearance should keep native nil inheritance"
        )
        precondition(
            AppAppearance.resolvedAppAppearance(for: "system", nativeSystemIsDark: true, globalSystemIsDark: true) == nil,
            "Matching dark system appearance should keep native nil inheritance"
        )
        precondition(
            AppAppearance.resolvedAppAppearance(for: "system", nativeSystemIsDark: true, globalSystemIsDark: false)?.name == .aqua,
            "Light system preference must override a dark native mismatch back to .aqua"
        )
        precondition(
            AppAppearance.resolvedAppAppearance(for: "system", nativeSystemIsDark: false, globalSystemIsDark: true)?.name == .darkAqua,
            "Dark system preference must override a light native mismatch back to .darkAqua"
        )
        precondition(
            AppAppearance.resolvedAppAppearance(for: "light", nativeSystemIsDark: true, globalSystemIsDark: true)?.name == .aqua,
            "Explicit light preference must resolve to .aqua"
        )
        precondition(
            AppAppearance.resolvedAppAppearance(for: "dark", nativeSystemIsDark: false, globalSystemIsDark: false)?.name == .darkAqua,
            "Explicit dark preference must resolve to .darkAqua"
        )
        precondition(AppAppearance.windowAppearance(for: "system") == nil,
                     "System preference must leave window.appearance nil to inherit NSApp.appearance")
        precondition(AppAppearance.windowAppearance(for: "light")?.name == .aqua,
                     "Light preference must map window.appearance to .aqua")
        precondition(AppAppearance.windowAppearance(for: "dark")?.name == .darkAqua,
                     "Dark preference must map window.appearance to .darkAqua")
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var value: Bool {
        lock.lock(); defer { lock.unlock() }
        return flag
    }

    func set() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}

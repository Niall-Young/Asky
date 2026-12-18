import Contracts
import AppKit
import DirectActions

extension NSOpenPanel {
    @MainActor
    func presentSheetOrModal() async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            if let window = NSApp.keyWindow {
                beginSheetModal(for: window) { continuation.resume(returning: $0) }
            } else {
                begin { continuation.resume(returning: $0) }
            }
        }
    }
}

extension ToolService {
    @MainActor
    public static func chooseLauncherSearchFolder() async -> URL? {
        let panel = NSOpenPanel()
        panel.title = CoreLocalization.text("添加文件搜索范围")
        panel.message = CoreLocalization.text("选择要加入文件搜索范围的文件夹。")
        panel.prompt = CoreLocalization.text("添加")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.resolvesAliases = true
        return await panel.presentSheetOrModal() == .OK ? panel.url?.standardizedFileURL : nil
    }

    @MainActor
    public static func chooseChromeBookmarkFolder(_ browser: SearchBrowser = .chrome) async -> Data? {
        let panel = NSOpenPanel()
        panel.title = CoreLocalization.text("授权 Chrome 书签")
        panel.message = CoreLocalization.text("选择 Chrome 文件夹以允许读取书签。Asky 只读取书签文件，不读取浏览历史。")
        panel.prompt = CoreLocalization.text("授权")
        if browser != .chrome {
            panel.title = browser.name + " · " + NSLocalizedString("书签", comment: "")
            panel.message = browser.bookmarkRoot.path
        }
        panel.directoryURL = browser.bookmarkRoot
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        NSApp.activate()
        let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        guard response == .OK, let folder = panel.url else { return nil }
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try ChromeBookmarkService.read(root: folder, browser: browser)
            }.value
            return try folder.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                           includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            let alert = AppDialog.make()
            alert.messageText = CoreLocalization.text("无法读取所选文件夹中的 Chrome 书签")
            alert.informativeText = CoreLocalization.text("请选择 Chrome 文件夹或它的 Default／Profile 个人资料文件夹，再重新授权。")
            if browser != .chrome {
                alert.messageText = browser.name + " · " + NSLocalizedString("未授权", comment: "")
                alert.informativeText = browser.bookmarkRoot.path
            }
            alert.addButton(withTitle: CoreLocalization.text("好"))
            await AppDialog.present(alert)
            return nil
        }
    }

    public static func listLauncherShortcuts() async -> [String] {
        await ShortcutsService.list()
    }

    public static func refreshLauncherShortcuts() async throws -> [String] {
        try await ShortcutsService.fetchList()
    }

    public static func runLauncherShortcut(name: String) -> AsyncStream<ShortcutRunState> {
        ShortcutsService.run(name: name)
    }

    @MainActor
    public static func openLauncherApplication(_ url: URL) async throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "app" else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        // The synchronous open(URL) API can wait on Launch Services while the
        // target app starts. Its async counterpart keeps the launcher responsive.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.allowsRunningApplicationSubstitution = false
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    @MainActor
    public static func openLauncherTarget(_ targetURL: URL, withApplicationAt applicationURL: URL) async throws {
        guard applicationURL.isFileURL, applicationURL.pathExtension.lowercased() == "app" else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let configuration = NSWorkspace.OpenConfiguration()
        _ = try await NSWorkspace.shared.open([targetURL], withApplicationAt: applicationURL, configuration: configuration)
    }
}

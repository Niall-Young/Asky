import Contracts
import AppKit
import UniformTypeIdentifiers

public enum SettingsExclusionSelection: Sendable {
    case directory
    case application
}

extension ToolService {
    /// Selection only records the existing exclusion key; it grants no search or clipboard access.
    @MainActor
    public static func chooseSettingsExclusion(_ selection: SettingsExclusionSelection) async -> String? {
        let panel = NSOpenPanel()
        panel.title = CoreLocalization.text(selection == .directory ? "排除的目录名" : "排除的应用 Bundle ID")
        panel.prompt = CoreLocalization.text("确定")
        panel.canChooseFiles = selection == .application
        panel.canChooseDirectories = selection == .directory
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.resolvesAliases = true
        panel.treatsFilePackagesAsDirectories = false
        if selection == .application {
            panel.allowedContentTypes = [.applicationBundle]
            panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        }
        NSApp.activate()
        guard await panel.presentSheetOrModal() == .OK, let url = panel.url else { return nil }
        switch selection {
        case .directory:
            return url.lastPathComponent
        case .application:
            guard let identifier = Bundle(url: url)?.bundleIdentifier, !identifier.isEmpty else {
                let alert = AppDialog.make()
                alert.messageText = CoreLocalization.text("所选应用没有 Bundle ID，无法添加排除项。")
                alert.addButton(withTitle: CoreLocalization.text("好"))
                await AppDialog.present(alert)
                return nil
            }
            return identifier
        }
    }
}

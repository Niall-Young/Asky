import AppKit
import UniformTypeIdentifiers

/// Privacy artwork without a corresponding searchable Settings pane.
public enum PrivacyGraphic: String, Sendable {
    case microphone = "com.apple.graphic-icon.microphone"
    case waveform = "com.apple.graphic-icon.waveform"
}

/// Called by LauncherArtworkWorker. Match the pane's deep link to an installed
/// extension, since extension filenames can change independently of their IDs.
enum SystemSettingArtwork {
    private static let extensionPaths: [String: String] = {
        let directory = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions", isDirectory: true)
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var paths: [String: String] = [:]
        for url in urls where url.pathExtension == "appex" {
            if let id = Bundle(url: url)?.bundleIdentifier {
                paths[id] = url.path
            }
        }
        return paths
    }()

    static func icon(for id: SystemSettingID, pixels: Int = ToolService.launcherArtworkPixels) -> NSImage? {
        // Some sidebar items have a registered icon distinct from the containing
        // extension. Treat these identifiers as optional on every macOS release.
        let identifier: String
        switch id {
        case .battery: identifier = "com.apple.graphic-icon.battery"
        case .icloud: identifier = "com.apple.application-icon.icloud"
        case .privacyAccessibility: identifier = "com.apple.settings.PrivacySecurity.extension.privacy-accessibility"
        case .privacyScreenRecording: identifier = "com.apple.graphic-icon.screen-recording"
        case .privacyFullDiskAccess: identifier = "com.apple.settings.PrivacySecurity.extension.privacy-allfiles"
        case .privacyAutomation: identifier = "com.apple.graphic-icon.automation"
        case .headphones:
            // The actual sidebar artwork depends on the connected device.
            return nil
        default:
            // A secondary URL can open a different pane (e.g. VPN -> Network).
            guard let bundleID = SystemSettingCatalog.pane(for: id).preferenceURLs.first?.path,
                  let path = extensionPaths[bundleID] else { return nil }
            return ToolService.rasterizedIconIfPossible(NSWorkspace.shared.icon(forFile: path),
                                                        pixelSize: pixels)
        }
        return registeredIcon(identifier, pixels: pixels)
    }

    static func registeredIcon(_ identifier: String, pixels: Int = ToolService.launcherArtworkPixels) -> NSImage? {
        guard let type = UTType(identifier), type.isDeclared else { return nil }
        return ToolService.rasterizedIconIfPossible(NSWorkspace.shared.icon(for: type),
                                                    pixelSize: pixels)
    }
}

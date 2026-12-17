import Contracts
import SwiftUI
import ToolService

/// Exercises the real catalog and SwiftUI view without opening a panel or registering hot keys.
@main
@MainActor
enum LauncherCommandArtworkRegression {
    typealias Kind = LauncherFunctionIcon.Kind

    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var kinds = AppModel.searchCommands.map { Kind.searchCommand($0.0) }
        kinds += QuickAction.Preset.allCases.map { Kind.quickAction($0) }
        kinds += [.quickAction(nil), .plugin, .quit, .timeZone, .windowRoom(), .windowRoomCapture]
        kinds += SystemActionCatalog.all.map(Kind.systemAction)
        kinds += WindowTilingCatalog.all.map(Kind.windowTiling)
        for scope in ClipboardAccess.SearchScope.allCases {
            switch scope {
            case .all:
                precondition(scope.typeArtwork?.assetName == "Launcher-clipboard")
            case .text, .image, .file, .video:
                guard let kind = scope.typeArtwork, kind.assetName == "Launcher-clipboard-\(scope.rawValue)" else {
                    fatalError("Incorrect clipboard artwork for \(scope)")
                }
                kinds.append(kind)
            case .link, .email:
                precondition(scope.typeArtwork == nil)
            }
        }
        precondition(LauncherFileType.allCases.allSatisfy { $0.typeArtwork == nil })

        var names = Set<String>()
        for kind in kinds {
            guard let name = kind.assetName, let image = NSImage(named: name) else {
                fatalError("Missing launcher artwork for \(kind.assetName ?? kind.symbol)")
            }
            precondition(!image.isTemplate && image.size == NSSize(width: 20, height: 20), name)
            precondition(MingCute.hasSymbol(kind.symbol), "Missing fallback for \(name)")
            names.insert(name)
        }
        // Only the two display-move commands reuse window tiling artwork.
        precondition(names.count == kinds.count - 2)
        precondition(Kind.searchCommand("windowPreviousDisplay").assetName == "Launcher-previous-display")
        precondition(Kind.searchCommand("windowNextDisplay").assetName == "Launcher-next-display")
        precondition(Kind.searchCommand("clipboard").assetName == "Launcher-clipboard")
        precondition(Kind.searchCommand("snippets").assetName == "Launcher-snippets")
        precondition(Kind.searchCommand("snippet-create").assetName == "Launcher-snippet-create")
        precondition(Kind.searchCommand("snippet-manage").assetName == "Launcher-snippet-manage")
        for panel in PanelCommand.calculations {
            precondition(Kind.searchCommand(panel.id).assetName == "Launcher-\(panel.id)")
        }
        let custom = Kind.windowRoom("square.grid.2x2")
        precondition(custom.assetName == nil && custom.symbol == "square.grid.2x2")
        kinds.append(custom)

        let sources: [(DataSourceID, Kind)] = [
            (.snippets, .snippets), (.quicklinks, .quickLinks), (.windowManagement, .windowManagement),
            (.systemActions, .systemActions), (.askySettings, .calculator), (.clipboard, .clipboard)
        ]
        for scheme in [ColorScheme.light, .dark] {
            for scale in [1, 2] {
                for (source, kind) in sources {
                    let settings = DataAndMCPSettingsView.sourceIcon(source).frame(width: 24, height: 24)
                    let expected = LauncherFunctionIcon(kind: kind)
                    precondition(
                        pixels(settings, scheme, scale) == pixels(expected, scheme, scale),
                        "Incorrect settings artwork for \(source)"
                    )
                }
                for capability in ChromeCapability.allCases {
                    for size in [16, 20] {
                        let logo = CapabilityLogo(tag: capability.option.makeTag(), size: CGFloat(size))
                            .environment(\.colorScheme, scheme)
                            .environment(\.displayScale, CGFloat(scale))
                        let renderer = ImageRenderer(content: logo)
                        renderer.scale = CGFloat(scale)
                        let pixels = NSBitmapImageRep(cgImage: renderer.cgImage!)
                        let width = size * scale
                        precondition(pixels.pixelsWide == width && pixels.pixelsHigh == width)
                        let visible = (0..<width).filter {
                            pixels.colorAt(x: $0, y: width / 2)!.alphaComponent > 0.5
                        }
                        precondition(visible.count >= width - 2, "Undersized Chrome capability icon")
                        if capability == .bookmarks {
                            let edge = pixels.colorAt(x: 2 * scale, y: width / 2)!.usingColorSpace(.sRGB)!
                            precondition(edge.redComponent > edge.blueComponent, "Expected red bookmark artwork")
                        }
                    }
                }
                for kind in kinds {
                    let view = LauncherFunctionIcon(kind: kind)
                        .foregroundStyle(scheme == .light ? Color.black : Color.white)
                        .environment(\.colorScheme, scheme)
                        .environment(\.displayScale, CGFloat(scale))
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = CGFloat(scale)
                    guard let image = renderer.cgImage, image.width == 24 * scale, image.height == 24 * scale else {
                        fatalError("Incorrect launcher icon layout for \(kind.symbol)")
                    }
                    let pixels = NSBitmapImageRep(cgImage: image)
                    let mid = 12 * scale
                    precondition(pixels.colorAt(x: 0, y: mid)?.alphaComponent == 0, "Missing row inset")
                    precondition(pixels.colorAt(x: mid, y: mid)?.alphaComponent == 1, "Empty tile")
                }
            }
        }
        print("Verified \(names.count) command icons, \(sources.count) data sources and custom window artwork at 1x and 2x in both appearances")
    }

    private static func pixels(_ view: some View, _ scheme: ColorScheme, _ scale: Int) -> Data {
        let renderer = ImageRenderer(content: view
            .environment(\.colorScheme, scheme)
            .environment(\.displayScale, CGFloat(scale)))
        renderer.scale = CGFloat(scale)
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            fatalError("Unable to render command artwork")
        }
        return data
    }
}

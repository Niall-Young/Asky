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
        kinds += AppModel.clipboardSearchCommands.map { Kind.clipboardCommand($0.id) }
        kinds += QuickAction.Preset.allCases.map { Kind.quickAction($0) }
        kinds += [.quickAction(nil), .snippetCreate, .plugin, .quit, .calculator, .conversion,
                  .currency, .timeZone, .windowRoom(), .windowRoomCapture]
        kinds += SystemActionCatalog.all.map(Kind.systemAction)
        kinds += WindowTilingCatalog.all.map(Kind.windowTiling)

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
        precondition(ClipboardAccess.SearchScope.all.iconKind.assetName == "Launcher-clipboard")
        precondition(ClipboardAccess.SearchScope.text.iconKind.assetName == "Launcher-clipboard-text")
        precondition(Kind.clipboardCommand("file").assetName == "Launcher-clipboard-file")
        precondition(Kind.searchCommand("calculatorHistory").assetName == "Launcher-calculatorHistory")
        let custom = Kind.windowRoom("square.grid.2x2")
        precondition(custom.assetName == nil && custom.symbol == "square.grid.2x2")
        kinds.append(custom)

        for scheme in [ColorScheme.light, .dark] {
            for scale in [1, 2] {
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
        print("Verified \(names.count) command icons and custom window artwork at 1x and 2x in both appearances")
    }
}

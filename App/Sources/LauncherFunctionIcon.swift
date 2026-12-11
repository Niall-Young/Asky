import SwiftUI
import ToolService

/// The only background colors allowed for built-in tool tiles.
enum ToolIconPalette {
    static let red = Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 1)
    static let orange = Color(.sRGB, red: 1, green: 154 / 255, blue: 2 / 255, opacity: 1)
    static let cyan = Color(.sRGB, red: 0, green: 145 / 255, blue: 1, opacity: 1)
    static let blue = Color(.sRGB, red: 45 / 255, green: 104 / 255, blue: 1, opacity: 1)
    static let green = Color(.sRGB, red: 40 / 255, green: 167 / 255, blue: 69 / 255, opacity: 1)
    static let teal = Color(.sRGB, red: 0, green: 158 / 255, blue: 154 / 255, opacity: 1)
    static let pink = Color(.sRGB, red: 227 / 255, green: 79 / 255, blue: 140 / 255, opacity: 1)
    static let indigo = Color(.sRGB, red: 88 / 255, green: 86 / 255, blue: 214 / 255, opacity: 1)
    static let purple = Color(.sRGB, red: 125 / 255, green: 64 / 255, blue: 1, opacity: 1)
}

/// Built-in tools share a white MingCute glyph and a solid, circular-cornered tile.
struct LauncherFunctionIcon: View {
    enum Kind {
        case plugin, colorPicker, windowPreviousDisplay, windowNextDisplay, windowTiling(String), systemAction(String, SystemActionGroup), quickAction(String), clipboardImage, clipboardVideo, clipboardText, clipboardSource, snippets, bookmark, link, quickLinks, quit, conversion, tabs, windows, menuItems, ai, calculator, files, applications, shortcuts

        static func clipboardCommand(_ id: String) -> Self {
            switch id {
            case "text": .clipboardText
            case "image": .clipboardImage
            case "file": .files
            case "video": .clipboardVideo
            case "source": .clipboardSource
            default: .clipboardText
            }
        }

        static func searchCommand(_ id: String) -> Self {
            switch id {
            case "colorPicker": .colorPicker
            case "windowPreviousDisplay": .windowPreviousDisplay
            case "windowNextDisplay": .windowNextDisplay
            case "calculatorHistory": .calculator
            case "windows": .windows
            case "menuItems": .menuItems
            case "tabs": .tabs
            case "bookmark": .bookmark
            case "link": .link
            case "quickLinks": .quickLinks
            case "snippets": .snippets
            case "files": .files
            case "applications": .applications
            case "shortcuts": .shortcuts
            case "quickActions": .quickAction("sparkles")
            default: .ai
            }
        }

        var symbol: String {
            switch self {
            case .plugin: "tool"
            case .colorPicker: "eyedropper"
            case .windowPreviousDisplay: "arrow.left.to.line"
            case .windowNextDisplay: "arrow.right.to.line"
            case .windowTiling(let sfSymbol): sfSymbol
            case .systemAction(let sfSymbol, _): sfSymbol
            case .quickAction(let sfSymbol): sfSymbol
            case .clipboardImage: "photo"
            case .clipboardVideo: "video"
            case .clipboardText: "text.document"
            case .clipboardSource: "app.badge"
            case .snippets: "note.text"
            case .bookmark: "bookmark"
            case .link: "link"
            case .quit: "power"
            case .conversion: "arrow.left.arrow.right"
            case .tabs, .windows: "layout_4_line"
            case .menuItems: "line.2.horizontal"
            case .ai: "sparkles"
            case .calculator: "equal.square"
            case .files: "folder"
            case .applications: "app.badge"
            case .quickLinks: "cursor_3"
            case .shortcuts: "command"
            }
        }

        var background: Color {
            switch self {
            case .plugin: ToolIconPalette.blue
            case .colorPicker: ToolIconPalette.pink
            case .windowPreviousDisplay, .windowNextDisplay, .windowTiling: ToolIconPalette.indigo
            case .systemAction(_, let group):
                switch group {
                case .appearance: ToolIconPalette.purple
                case .powerAndDisplay: ToolIconPalette.orange
                case .audioAndDevices: ToolIconPalette.blue
                case .sessionAndCleanup: ToolIconPalette.teal
                }
            case .clipboardImage: ToolIconPalette.blue
            case .clipboardVideo: ToolIconPalette.purple
            case .clipboardText: ToolIconPalette.cyan
            case .clipboardSource: ToolIconPalette.green
            case .snippets: ToolIconPalette.teal
            case .bookmark: ToolIconPalette.orange
            case .quit: ToolIconPalette.red
            case .conversion, .calculator: ToolIconPalette.cyan
            case .link: ToolIconPalette.teal
            case .quickLinks: ToolIconPalette.green
            case .applications: ToolIconPalette.blue
            case .tabs: ToolIconPalette.purple
            case .windows: ToolIconPalette.indigo
            case .menuItems: ToolIconPalette.blue
            case .shortcuts: ToolIconPalette.pink
            case .files: ToolIconPalette.orange
            case .ai, .quickAction: ToolIconPalette.purple
            }
        }
    }

    let kind: Kind

    var body: some View {
        ZStack {
            LauncherIconClip(radius: LauncherIconTile.toolCornerRadius)
                .fill(kind.background)
            if case .windowTiling(let sfSymbol) = kind {
                Image(systemName: sfSymbol)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
            } else if case .systemAction(let sfSymbol, _) = kind {
                Image(systemName: sfSymbol)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
            } else if case .quickAction(let sfSymbol) = kind {
                Image(systemName: sfSymbol)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
            } else {
                Image(mingCute: kind.symbol, size: 16)
                    .resizable().scaledToFit()
                    .frame(width: 16, height: 16)
                    .foregroundStyle(.white)
            }
        }
        .frame(width: LauncherIconTile.size, height: LauncherIconTile.size)
        .fixedSize()
        .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
    }
}

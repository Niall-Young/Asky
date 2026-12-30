import SwiftUI
import ToolService

/// Shared palette for settings and fallback tool tiles.
enum ToolIconPalette {
    static let red = Color(.sRGB, red: 226 / 255, green: 72 / 255, blue: 72 / 255, opacity: 1)
    static let orange = Color(.sRGB, red: 203 / 255, green: 147 / 255, blue: 66 / 255, opacity: 1)
    static let cyan = Color(.sRGB, red: 67 / 255, green: 149 / 255, blue: 211 / 255, opacity: 1)
    static let blue = Color(.sRGB, red: 84 / 255, green: 114 / 255, blue: 191 / 255, opacity: 1)
    static let green = Color(.sRGB, red: 77 / 255, green: 160 / 255, blue: 96 / 255, opacity: 1)
    static let teal = Color(.sRGB, red: 50 / 255, green: 156 / 255, blue: 153 / 255, opacity: 1)
    static let pink = Color(.sRGB, red: 193 / 255, green: 107 / 255, blue: 142 / 255, opacity: 1)
    static let indigo = Color(.sRGB, red: 97 / 255, green: 96 / 255, blue: 162 / 255, opacity: 1)
    static let purple = Color(.sRGB, red: 122 / 255, green: 91 / 255, blue: 186 / 255, opacity: 1)
}

extension PluginIconColor {
    var tileColor: Color {
        switch self {
        case .blue: ToolIconPalette.blue
        case .orange: ToolIconPalette.orange
        case .cyan: ToolIconPalette.cyan
        case .green: ToolIconPalette.green
        case .teal: ToolIconPalette.teal
        case .pink: ToolIconPalette.pink
        case .indigo: ToolIconPalette.indigo
        case .purple: ToolIconPalette.purple
        case .red: ToolIconPalette.red
        }
    }
}

/// Includes every symbol supported by earlier Quicklinks, independent of Window Room changes.
enum QuicklinkIconCatalog {
    static let symbols = [
        "link", "globe", "magnifyingglass", "bookmark", "star", "bolt",
        "folder", "doc.text", "book", "calendar", "map", "pin",
        "terminal", "chevron.left.forwardslash.chevron.right", "square.grid.2x2", "rectangle.3.group", "macwindow.on.rectangle", "tray.full",
        "bubble.left.and.bubble.right", "video", "music.note", "photo", "paintbrush", "sparkles",
    ]

    static func resolve(_ symbol: String?) -> String {
        guard let symbol, symbols.contains(symbol) else { return "link" }
        return symbol
    }
}

extension EnvironmentValues {
    @Entry var launcherCommandIconScale: CGFloat = 1
}

/// The artwork includes its own tile. User-selected room symbols and commands
/// without artwork keep the original MingCute treatment.
struct LauncherFunctionIcon: View {
    struct Kind {
        let assetName: String?
        let logo: NSImage?
        let symbol: String
        let background: Color
        let gradientEnd: Color?
        /// Keep settings page artwork inside the command tile’s corner radius.
        let clipsAssetToTile: Bool
        let needsDarkSurfaceRim: Bool

        private init(_ key: String?, _ symbol: String, _ background: Color, gradientEnd: Color? = nil, logo: NSImage? = nil) {
            self.gradientEnd = gradientEnd
            self.logo = logo
            self.assetName = key.map { "Launcher-" + $0 }
            self.symbol = symbol
            self.background = background
            self.clipsAssetToTile = false
            self.needsDarkSurfaceRim = false
        }

        private init(assetName: String, symbol: String, background: Color,
                     clipsAssetToTile: Bool, needsDarkSurfaceRim: Bool) {
            self.gradientEnd = nil
            self.logo = nil
            self.assetName = assetName
            self.symbol = symbol
            self.background = background
            self.clipsAssetToTile = clipsAssetToTile
            self.needsDarkSurfaceRim = needsDarkSurfaceRim
        }

        static let applications = Kind("applications", "app.badge", ToolIconPalette.blue)
        static let files = Kind("files", "folder", ToolIconPalette.orange)
        static let windows = Kind("windows", "layout_4_line", ToolIconPalette.indigo)
        static let menuItems = Kind("menuItems", "line.2.horizontal", ToolIconPalette.blue)
        static let tabs = Kind("tabs", "layout_4_line", ToolIconPalette.purple)
        static let browserHistory = Kind("browserHistory", "arrow.counterclockwise", ToolIconPalette.blue)
        static let bookmark = Kind("bookmark", "bookmark", ToolIconPalette.orange)
        static let link = Kind("link", "link", ToolIconPalette.teal)
        static let scriptHistory = Kind("script-history", "arrow.counterclockwise", ToolIconPalette.red)
        static let scriptSearch = Kind("script-search", "brackets-angle", ToolIconPalette.red)
        static let scriptCreate = Kind("script-create", "chevron.left.forwardslash.chevron.right", ToolIconPalette.red)
        static let quicklinkCreate = Kind("quicklink-create", "link", ToolIconPalette.purple)
        static let quickLinks = Kind("quickLinks", "link", ToolIconPalette.purple)
        static let shortcuts = Kind("shortcuts", "command", ToolIconPalette.pink)
        static let ai = Kind("ai", "sparkles", ToolIconPalette.purple)
        static let aiChat = Kind("newChat", "sparkles", ToolIconPalette.purple)
        static let calendar = Kind("calendar", "calendar", ToolIconPalette.pink)
        static let calendarCreate = Kind("calendar-create", "calendar", ToolIconPalette.pink)
        static let calendarSearch = Kind("calendar-search", "calendar", ToolIconPalette.pink)
        static let snippets = Kind("snippets", "text.document", ToolIconPalette.teal)
        static let snippetAsk = Kind("snippet-ask", "text.document", ToolIconPalette.teal)
        static let snippetManage = Kind("snippet-manage", "text.document", ToolIconPalette.teal)
        static let contacts = Kind("contacts", "person.crop.circle", ToolIconPalette.blue)
        static let contactsCreate = Kind("contacts-create", "person.crop.circle", ToolIconPalette.blue)
        static let contactsManage = Kind("contacts-manage", "person.crop.circle", ToolIconPalette.blue)
        static let snippetCreate = Kind("snippet-create", "text.document", ToolIconPalette.teal)
        static let notepad = Kind("notepad", "text.document", ToolIconPalette.red)
        static let notepadCreate = Kind("notepad-create", "text.document", ToolIconPalette.red)
        static let notepadSearch = Kind("notepad-search", "text.document", ToolIconPalette.red)
        static let windowManagement = Kind("windowManagement", "layout_4_line", ToolIconPalette.indigo)
        static let systemActions = Kind("systemActions", "tool", ToolIconPalette.orange)
        static let systemSettings = Kind("systemSettings", "gearshape", ToolIconPalette.blue)
        static let plugin = Kind("plugin", "tool", ToolIconPalette.blue)
        static let plugins = Kind("plugins", "puzzlepiece.extension", ToolIconPalette.purple)
        static let quit = Kind("quit-asky", "power", ToolIconPalette.red)
        static let colorPicker = Kind("colorPicker", "eyedropper", ToolIconPalette.pink)
        static let colorHistory = Kind("colorHistory", "eyedropper", ToolIconPalette.pink)
        static let screenshotArea = Kind("screenshotArea", "photo", ToolIconPalette.blue)
        static let screenshotFullScreen = Kind("screenshotFullScreen", "display", ToolIconPalette.blue)
        static let screenshotScroll = Kind("screenshotScroll", "arrow.up.and.down", ToolIconPalette.indigo)
        static let screenshotOCR = Kind("screenshotOCR", "scan-text", ToolIconPalette.teal)
        static let screenshotPin = Kind("screenshotPin", "pin", ToolIconPalette.orange)
        static let screenshotAskAI = Kind("screenshotAskAI", "sparkles", ToolIconPalette.pink)
        static let calculator = Kind("calculator", "equal.square", ToolIconPalette.cyan)
        static let calculatorHistory = Kind("calculatorHistory", "equal.square", ToolIconPalette.cyan)
        static let conversion = Kind("conversion", "arrow.left.arrow.right", ToolIconPalette.cyan)
        static let currency = Kind("currency", "arrow.left.arrow.right", ToolIconPalette.cyan)
        static let timeZone = Kind("timeZone", "arrow.left.arrow.right", ToolIconPalette.cyan)
        static let clipboard = Kind("clipboard", "doc.on.clipboard", ToolIconPalette.cyan)
        static let windowRoomCapture = Kind("window-room-capture", WindowRoom.defaultIconSymbol, ToolIconPalette.indigo)
        static let nowPlaying = Kind("now-playing", "music.note", ToolIconPalette.blue)
        static let settingsPageFallback = Kind(nil, "gearshape", ToolIconPalette.blue)

        static func permissionFallback(_ symbol: String, asset: String? = nil) -> Self {
            guard let asset else { return Kind(nil, symbol, ToolIconPalette.teal) }
            return Kind(assetName: asset, symbol: symbol, background: ToolIconPalette.teal,
                        clipsAssetToTile: false, needsDarkSurfaceRim: false)
        }

        /// Settings page commands reuse the module header artwork shown in Settings.
        static func settingsPage(_ identifier: String) -> Self {
            guard let tab = SettingsTab(rawValue: identifier) else { return .settingsPageFallback }
            return Kind(assetName: tab.headerIconAsset, symbol: "gearshape",
                        background: ToolIconPalette.blue, clipsAssetToTile: true,
                        needsDarkSurfaceRim: tab.iconNeedsDarkSurfaceRim)
        }

        static func pluginCommand(_ command: PluginCommand?, logo: NSImage?) -> Self {
            if let icon = command?.icon {
                return Kind(nil, icon.symbol, (command?.iconColor ?? .blue).tileColor)
            }
            guard let logo else { return .plugin }
            return Kind(nil, "tool", ToolIconPalette.blue, logo: logo)
        }

        static func quickAction(_ preset: QuickAction.Preset?) -> Self {
            let symbol = switch preset {
            case .grammar: "checklist"
            case .rewrite: "pencil"
            case .translate: "globe"
            case .summarize: "text.document"
            case nil: "sparkles"
            }
            return Kind("quick-action-" + (preset?.rawValue ?? "custom"), symbol, ToolIconPalette.purple)
        }

        static func searchCommand(_ id: String) -> Self {
            switch id {
            case "ai": .ai
            case "newChat": .aiChat
            case "clipboard": .clipboard
            case "colorPicker": .colorPicker
            case "colorHistory": .colorHistory
            case "screenshotArea": .screenshotArea
            case "screenshotFullScreen": .screenshotFullScreen
            case "screenshotScroll": .screenshotScroll
            case "screenshotOCR": .screenshotOCR
            case "screenshotPin": .screenshotPin
            case "screenshotAskAI": .screenshotAskAI
            case "windowPreviousDisplay": .windowTiling(WindowTilingCatalog.command(.previousDisplay))
            case "windowNextDisplay": .windowTiling(WindowTilingCatalog.command(.nextDisplay))
            case "calculator": .calculator
            case "conversion": .conversion
            case "currency": .currency
            case "calculatorHistory": .calculatorHistory
            case "windows": .windows
            case "contacts": .contacts
            case "contacts-create": .contactsCreate
            case "contacts-manage": .contactsManage
            case "menuItems": .menuItems
            case "tabs": .tabs
            case "bookmark": .bookmark
            case "browserHistory": .browserHistory
            case "link": .link
            case "quickLinks": .quickLinks
            case "quicklink-create": .quicklinkCreate
            case "script-history": .scriptHistory
            case "script-search": .scriptSearch
            case "script-create": .scriptCreate
            case "calendar": .calendar
            case "calendar-create": .calendarCreate
            case "calendar-search": .calendarSearch
            case "snippets": .snippets
            case "snippet-create": .snippetCreate
            case "snippet-manage": .snippetManage
            case "notepad": .notepad
            case "notepad-create": .notepadCreate
            case "notepad-search": .notepadSearch
            case "windowManagement": .windowManagement
            case "systemActions": .systemActions
            case "systemSettings": .systemSettings
            case "plugins": .plugins
            case "files": .files
            case "applications": .applications
            case "shortcuts": .shortcuts
            default: .plugin
            }
        }

        static func quicklinkIcon(_ symbol: String?) -> Self {
            // Match the purple gradient in Launcher-quickLinks without its search badge.
            Kind(nil, QuicklinkIconCatalog.resolve(symbol),
                 Color(.sRGB, red: 153 / 255, green: 116 / 255, blue: 251 / 255, opacity: 1),
                 gradientEnd: Color(.sRGB, red: 69 / 255, green: 46 / 255, blue: 125 / 255, opacity: 1))
        }

        static func windowRoom(_ symbol: String = WindowRoom.defaultIconSymbol) -> Self {
            let glyph = MingCute.resolvedSymbol(symbol, fallback: WindowRoom.defaultIconSymbol)
            return Kind(glyph == WindowRoom.defaultIconSymbol ? "window-room" : nil, glyph, ToolIconPalette.indigo)
        }

        static func windowTiling(_ command: WindowTilingCommand) -> Self {
            let glyph = command.sfSymbol == "arrow.down.to.line"
                ? "arrow_to_down"
                : MingCute.resolvedSymbol(command.sfSymbol, fallback: WindowRoom.defaultIconSymbol)
            return Kind(command.id.rawValue, glyph, ToolIconPalette.indigo)
        }

        static func systemAction(_ action: SystemAction) -> Self {
            let color = switch action.group {
            case .appearance: ToolIconPalette.purple
            case .powerAndDisplay: ToolIconPalette.orange
            case .audioAndDevices: ToolIconPalette.blue
            case .sessionAndCleanup: ToolIconPalette.teal
            }
            return Kind(action.id.rawValue, MingCute.resolvedSymbol(action.sfSymbol, fallback: "tool"), color)
        }

        static func systemSetting(_ pane: SystemSettingPane) -> Self {
            let color = switch pane.group {
            case .connectivity: ToolIconPalette.blue
            case .generalAndSystem: ToolIconPalette.indigo
            case .appearanceAndDesktop: ToolIconPalette.purple
            case .notificationsAndFocus: ToolIconPalette.orange
            case .accountsAndPrivacy: ToolIconPalette.teal
            case .inputAndPeripherals: ToolIconPalette.cyan
            }
            return Kind(nil, MingCute.resolvedSymbol(pane.iconSymbol, fallback: "gearshape"), color)
        }
    }

    let kind: Kind
    @Environment(\.launcherCommandIconScale) private var commandScale
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if let image = kind.logo ?? kind.assetName.flatMap({ NSImage(named: $0) }) {
                if kind.clipsAssetToTile {
                    Image(nsImage: image).renderingMode(.original).resizable().scaledToFit()
                        .frame(width: LauncherIconTile.size, height: LauncherIconTile.size)
                        .clipShape(RoundedRectangle(cornerRadius: LauncherIconTile.toolCornerRadius,
                                                    style: .circular))
                        .overlay {
                            if kind.needsDarkSurfaceRim, scheme == .dark {
                                RoundedRectangle(cornerRadius: LauncherIconTile.toolCornerRadius,
                                                 style: .circular)
                                    .strokeBorder(.white.opacity(0.22),
                                                  lineWidth: min(1, 0.65 * LauncherIconTile.size / 16))
                            }
                        }
                } else {
                    Image(nsImage: image).renderingMode(.original).resizable().scaledToFit()
                }
            } else {
                ZStack {
                    let tile = LauncherIconClip(radius: LauncherIconTile.toolCornerRadius)
                    if let end = kind.gradientEnd {
                        // Launcher-quickLinks has a diagonal gradient extending beyond its 48 pt canvas.
                        tile.fill(LinearGradient(colors: [kind.background, end],
                                                 startPoint: UnitPoint(x: 0.311083, y: -0.098229),
                                                 endPoint: UnitPoint(x: 0.688917, y: 1.098229)))
                    } else {
                        tile.fill(kind.background)
                    }
                    Image(mingCute: kind.symbol, size: 16)
                        .resizable().scaledToFit()
                        .frame(width: 16, height: 16)
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: LauncherIconTile.size, height: LauncherIconTile.size)
        .scaleEffect(commandScale)
        .fixedSize()
        .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
    }
}

/// Action icons compare command artwork by identity so a re-render never swaps logos.
extension LauncherFunctionIcon.Kind: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.assetName == rhs.assetName && lhs.symbol == rhs.symbol
            && lhs.background == rhs.background && lhs.gradientEnd == rhs.gradientEnd && lhs.logo === rhs.logo
            && lhs.clipsAssetToTile == rhs.clipsAssetToTile
            && lhs.needsDarkSurfaceRim == rhs.needsDarkSurfaceRim
    }
}

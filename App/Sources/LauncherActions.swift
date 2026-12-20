import AppKit
import SwiftUI
import Contracts
import Theme
import ToolService
import UniformTypeIdentifiers

/// Leading footer actions can show command artwork. More menus use operation
/// glyphs unless the action targets a specific application.
enum LauncherActionIcon: Equatable {
    /// The operation's monochrome MingCute symbol.
    case glyph(String)
    /// Bundled Asky command artwork, shared with the result row for the same command.
    case command(LauncherFunctionIcon.Kind)
    /// Asky's own logo, for operations Asky performs on its own behalf.
    case asky
    /// A bundled named asset.
    case asset(String)
    /// An already resolved image.
    case appImage(NSImage)
    /// The logo of the application that performs the action.
    case application(bundleID: String)
    case applicationBundle(path: String)
    case defaultAppForFile(path: String)
    case defaultAppForURL(URL)

    /// The artwork for the image-backed cases. Total by construction: AppKit always
    /// answers with a real icon, even when the specific application is unavailable.
    @MainActor
    func resolvedImage() -> NSImage {
        switch self {
        case .glyph, .command, .asky:
            preconditionFailure("\(self) is not image-backed")
        case .asset(let name):
            guard let image = NSImage(named: name) else {
                preconditionFailure("Missing action asset: \(name)")
            }
            return image
        case .appImage(let image):
            return LauncherActionAppIconCache.rasterized(image)
        case .application(let bundleID):
            return LauncherActionAppIconCache.icon(forBundleIdentifier: bundleID)
        case .applicationBundle(let path):
            return LauncherActionAppIconCache.icon(forApplicationPath: path)
        case .defaultAppForFile(let path):
            return LauncherActionAppIconCache.defaultAppIcon(forFilePath: path)
        case .defaultAppForURL(let url):
            return LauncherActionAppIconCache.defaultAppIcon(for: url)
        }
    }
}

@MainActor
enum LauncherActionAppIconCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 96
        return cache
    }()

    private static let images = NSMapTable<NSImage, NSImage>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory
    )
    private static let bounds = NSMapTable<NSImage, NSValue>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory
    )

    static func purge() {
        cache.removeAllObjects()
        images.removeAllObjects()
        bounds.removeAllObjects()
    }

    /// Both caches hold immutable RGBA thumbnails from ToolService. Measure each only once.
    static func visibleBounds(of image: NSImage) -> CGRect {
        if let cached = bounds.object(forKey: image) { return cached.rectValue }
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard let rep = image.representations.first as? NSBitmapImageRep,
              rep.pixelsWide == ToolService.launcherArtworkPixels, rep.pixelsHigh == rep.pixelsWide,
              rep.bitsPerPixel == 32, rep.bitsPerSample == 8, rep.hasAlpha, !rep.isPlanar,
              !rep.bitmapFormat.contains(.alphaFirst), let data = rep.bitmapData else { return full }

        let side = rep.pixelsWide
        var left = side, top = side, right = 0, bottom = 0
        for y in 0..<side {
            let row = data.advanced(by: y * rep.bytesPerRow)
            for x in 0..<side where row[x * 4 + 3] >= 128 {
                left = min(left, x)
                right = max(right, x + 1)
                top = min(top, y)
                bottom = max(bottom, y + 1)
            }
        }
        let unit = 1 / CGFloat(side)
        let rect = right > left
            ? CGRect(x: CGFloat(left) * unit, y: CGFloat(top) * unit,
                     width: CGFloat(right - left) * unit, height: CGFloat(bottom - top) * unit)
            : full
        bounds.setObject(NSValue(rect: rect), forKey: image)
        return rect
    }

    private static func rasterize(_ image: NSImage) -> NSImage {
        ToolService.rasterizedIcon(image, pixelSize: ToolService.launcherArtworkPixels)
    }

    static func rasterized(_ image: NSImage) -> NSImage {
        if let cached = images.object(forKey: image) { return cached }
        let bitmap = rasterize(image)
        images.setObject(bitmap, forKey: image)
        return bitmap
    }

    /// AppKit answers with a real icon even for a path that no longer exists, so this never fails.
    static func icon(forApplicationPath path: String) -> NSImage {
        let key = "path:\(path)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let bitmap = rasterize(NSWorkspace.shared.icon(forFile: path))
        cache.setObject(bitmap, forKey: key)
        return bitmap
    }

    static func icon(forBundleIdentifier bundleID: String) -> NSImage {
        let key = "bundle:\(bundleID)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let resolvedPath = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path
            ?? (bundleID == "com.apple.finder" ? "/System/Library/CoreServices/Finder.app" : nil)
        let bitmap = resolvedPath.map { rasterize(NSWorkspace.shared.icon(forFile: $0)) }
            ?? rasterize(NSWorkspace.shared.icon(for: .applicationBundle))
        cache.setObject(bitmap, forKey: key)
        return bitmap
    }

    /// The handler application's logo, or the file's own artwork when nothing handles it.
    static func defaultAppIcon(forFilePath filePath: String) -> NSImage {
        let cacheKey = "default:file:\(filePath)" as NSString
        if let cached = cache.object(forKey: cacheKey) { return cached }
        let url = URL(fileURLWithPath: filePath)
        let bitmap = NSWorkspace.shared.urlForApplication(toOpen: url)
            .map { rasterize(NSWorkspace.shared.icon(forFile: $0.path)) }
            ?? rasterize(NSWorkspace.shared.icon(forFile: filePath))
        cache.setObject(bitmap, forKey: cacheKey)
        return bitmap
    }

    static func defaultAppIcon(for url: URL) -> NSImage {
        let scheme = (url.scheme ?? "").lowercased()
        let cacheKey = (!scheme.isEmpty ? "url:\(scheme)" : "url:\(url.absoluteString)") as NSString
        if let cached = cache.object(forKey: cacheKey) { return cached }
        let bitmap = NSWorkspace.shared.urlForApplication(toOpen: url)
            .map { rasterize(NSWorkspace.shared.icon(forFile: $0.path)) }
            ?? rasterize(NSWorkspace.shared.icon(for: .applicationBundle))
        cache.setObject(bitmap, forKey: cacheKey)
        return bitmap
    }
}

struct LauncherActionIconView: View {
    let icon: LauncherActionIcon
    var size: CGFloat = 16
    var normalizeAppMargins = false

    var body: some View {
        content
            .environment(\.launcherCommandIconScale, size / LauncherIconTile.size)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var content: some View {
        switch icon {
        case .glyph(let symbol):
            Image(mingCute: symbol, size: size)
        case .command(let kind):
            LauncherFunctionIcon(kind: kind)
        case .asky:
            logo(Image("AskyLogo"))
        case .asset:
            logo(Image(nsImage: icon.resolvedImage()))
        case .appImage, .application, .applicationBundle, .defaultAppForFile, .defaultAppForURL:
            if normalizeAppMargins {
                LauncherApplicationIcon(image: icon.resolvedImage())
            } else {
                logo(Image(nsImage: icon.resolvedImage()))
            }
        }
    }

    private func logo(_ image: Image) -> some View {
        image
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
    }
}

enum LauncherActionGroup: Hashable, Sendable {
    case primary
    case finder
    case copy
    case configure
    case process
    case destructive
}

struct LauncherAction {
    enum Kind {
        case copyCommandLink(URL), askAIScoped
        case tileWindow(WindowTilingCommandID), moveWindowDisplay(Int), minimizeWindow, hideWindowApplication, quitWindowApplication, closeWindow
        case continueCalculation, deleteCalculation, deleteColor
        case editCommand(String), disableCommand(String)
        case createContact, openAddressBook, editContact(String), deleteContact(String)
        case snippet(SnippetOperation)
        case calendar(CalendarOperation)
        case pluginUI(UUID, Int)
        case createQuicklink, pluginItem(String, create: Bool)
        case openQuicklink(UUID), copyQuicklinkTarget(UUID), revealQuicklinkInFinder(UUID), editQuicklink(UUID)
        case result(ResultAction)
        case previewFile, copyPath, copyFile, copyFileName, showFileInfo, enterFolder
        case showPackageContents, copyBundleID(String)
        case configureAppAlias(String), configureAppHotKey(String)
        case hideApplication(String), quitApplication(String), forceQuitApplication(String), restartApplication(String), hideApplicationFromSearch(String)
        case fillAnswer(String), copyCalculation(String)
    }
    static func isNegativeKind(_ kind: Kind) -> Bool {
        if case .calendar(.delete) = kind { return true }
        if case .snippet(.delete) = kind { return true }
        if case .disableCommand = kind { return true }
        if case .deleteContact = kind { return true }
        if case .deleteColor = kind { return true }
        if case .deleteCalculation = kind { return true }
        if case .closeWindow = kind { return true }
        if case .quitWindowApplication = kind { return true }
        if case .hideApplicationFromSearch = kind { return true }
        return false
    }
    var isNegative: Bool { Self.isNegativeKind(kind) }
    let title: String
    let titleArgument: String?
    let icon: String
    let actionIcon: LauncherActionIcon
    let shortcut: String?
    let kind: Kind
    let localizationTable: AppStringsTable
    let group: LauncherActionGroup
    let searchKeywords: [String]

    init(
        title: String,
        titleArgument: String? = nil,
        icon: String,
        actionIcon: LauncherActionIcon? = nil,
        shortcut: String?,
        kind: Kind,
        table: AppStringsTable = .launcher,
        group: LauncherActionGroup? = nil,
        searchKeywords: [String] = []
    ) {
        self.title = title
        self.titleArgument = titleArgument
        self.icon = icon
        self.actionIcon = actionIcon ?? .glyph(icon)
        self.shortcut = shortcut
        self.kind = kind
        self.localizationTable = table
        self.searchKeywords = searchKeywords
        self.group = group ?? (Self.isNegativeKind(kind) ? .destructive : .primary)
    }

    var localizedTitle: String {
        let format = L10n.text(title, table: localizationTable, comment: "Launcher action")
        return titleArgument.map { String(format: format, $0) } ?? format
    }

    init(
        action: ResultAction,
        source: SearchSource,
        targetIdentifier: String? = nil,
        browser: SearchBrowser? = nil,
        terminalBundleID: String? = nil,
        shortcut: String? = nil,
        group: LauncherActionGroup? = nil
    ) {
        let presentation: (String, String, LauncherActionIcon?) = switch action {
        case .open:
            switch source {
            case .app:
                ("打开应用", "arrow.up.right",
                 targetIdentifier.flatMap { $0.isEmpty ? nil : .applicationBundle(path: $0) })
            case .clipboard:
                ("复制", "copy", nil)
            case .file:
                ("打开", "arrow.up.right",
                 targetIdentifier.flatMap { $0.isEmpty ? nil : .defaultAppForFile(path: $0) })
            default:
                ("打开", "arrow.up.right", nil)
            }
        case .revealInFinder:
            ("在访达中显示", "folder", .application(bundleID: "com.apple.finder"))
        case .switchTo:
            ("切换标签页", "globe",
             source == .chromeTab ? .application(bundleID: (browser ?? .chrome).bundleID) : .command(.tabs))
        case .copy:
            ("复制结果", "copy", nil)
        case .openURL(let url):
            ("打开链接", "link", browser.map { .application(bundleID: $0.bundleID) }
                ?? .defaultAppForURL(url))
        case .runTerminal:
            ("运行命令", "terminal",
             terminalBundleID.map { .application(bundleID: $0) })
        case .runShortcut:
            ("运行快捷指令", "square.stack.3d.up",
             .application(bundleID: "com.apple.shortcuts"))
        case .askAI:
            ("询问 AI", "sparkles", .command(.ai))
        }
        self.init(
            title: presentation.0,
            icon: presentation.1,
            actionIcon: presentation.2,
            shortcut: shortcut,
            kind: .result(action),
            group: group
        )
    }
}

/// Floats over the scrolling results. The list owns the matching edge dissolve.
struct LauncherActionBar: View {
    @Bindable var model: LauncherModel

    var body: some View {
        HStack {
            if let primary = model.primaryLauncherAction {
                actionButton(primary, style: .leading(primary.actionIcon))
            }
            if let finder = model.finderLauncherAction { actionButton(finder, style: .leading(finder.actionIcon)) }
            Spacer(minLength: 12)
            switch model.secondaryActionPresentation {
            case .none:
                EmptyView()
            case .direct(let action):
                actionButton(action, style: .textOnly)
                    .fixedSize()
                    .accessibilityIdentifier("launcher-secondary-button")
            case .menu:
                LauncherActionLabel(title: "更多", shortcut: model.actionPreferences.shortcut(.launcherMore).label)
                    .fixedSize()
                    .hidden()
                    .accessibilityHidden(true)
                    .anchorPreference(key: LauncherMoreAnchorKey.self, value: .bounds) { $0 }
            }
        }
        .padding([.horizontal, .bottom], GlassWindowLayout.edgeInset)
        .frame(height: LauncherLayout.actionBarHeight, alignment: .bottom)
    }

    private func actionButton(_ action: LauncherAction, style: LauncherActionLabel.Style) -> some View {
        Button { model.performLauncherAction(action) } label: {
            LauncherActionLabel(title: action.title, shortcut: action.shortcut,
                                tableName: action.localizationTable.rawValue, isNegative: action.isNegative,
                                titleArgument: action.titleArgument, style: style)
        }
        .buttonStyle(LauncherActionButtonStyle())
    }
}

struct LauncherActionLabel: View {
    let title: String
    let shortcut: String?
    var tableName = "Launcher"
    var isNegative = false
    var titleArgument: String?
    enum Style {
        case textOnly
        case leading(LauncherActionIcon)
    }
    var style: Style = .textOnly

    private var leadingInset: CGFloat {
        switch style {
        case .textOnly: 12
        case .leading: 10
        }
    }

    var localizedTitle: String {
        let format = NSLocalizedString(title, tableName: tableName, comment: "Launcher action")
        return titleArgument.map { String(format: format, $0) } ?? format
    }

    var body: some View {
        HStack(spacing: 7) {
            if case .leading(let actionIcon) = style {
                LauncherActionIconView(icon: actionIcon, normalizeAppMargins: true)
            }
            Text(localizedTitle).lineLimit(1)
            if let shortcut { LauncherActionKeyCap(value: shortcut) }
        }
        .font(LauncherTypography.actionBarTitle)
        .foregroundStyle(isNegative ? ThemeColor.kTextNegative : ThemeColor.kText)
        .padding(.leading, leadingInset)
        .padding(.trailing, shortcut == nil ? 12 : 7)
        .frame(height: 32)
        .contentShape(Capsule())
    }
}

struct LauncherActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .nativeGlassBackground(in: Capsule())
            .contentShape(.interaction, Capsule())
            .glassHoverFeedback(in: Capsule())
    }
}

enum LauncherShortcutToken: Equatable, Sendable {
    case icon(String)
    case text(String)
}

struct LauncherActionKeyCap: View {
    static let tagHeight: CGFloat = 20
    static let tagMinWidth: CGFloat = 20
    static let tagCornerRadius: CGFloat = 6
    static let tagSpacing: CGFloat = 4
    static let iconSize: CGFloat = 11

    let value: String

    nonisolated static func tokens(for value: String) -> [LauncherShortcutToken] {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var result: [LauncherShortcutToken] = []
        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            let char = trimmed[index]
            if char.isWhitespace {
                index = trimmed.index(after: index)
                continue
            }
            if let symbol = modifierSymbol(for: char) {
                result.append(.icon(symbol))
                index = trimmed.index(after: index)
                continue
            }
            break
        }

        let remainder = trimmed[index...].trimmingCharacters(in: .whitespacesAndNewlines)
        if !remainder.isEmpty {
            if let symbol = keySymbol(for: remainder) {
                result.append(.icon(symbol))
            } else {
                result.append(.text(remainder))
            }
        }
        return result
    }

    nonisolated private static func modifierSymbol(for character: Character) -> String? {
        switch character {
        case "⌘": "command"
        case "⇧": "shift"
        case "⌥": "option"
        case "⌃": "control"
        case "🌐": "globe"
        default: nil
        }
    }

    nonisolated private static func keySymbol(for key: String) -> String? {
        switch key.lowercased() {
        case "↵", "↩", "⏎", "return", "enter": "return"
        case "⌫", "delete", "backspace": "delete.left"
        case "←": "arrow.left"
        case "→": "arrow.right"
        case "↑": "arrow.up"
        case "↓": "arrow.down"
        case "⌘": "command"
        case "⇧": "shift"
        case "⌥": "option"
        case "⌃": "control"
        case "🌐": "globe"
        default: nil
        }
    }

    var body: some View {
        let items = Self.tokens(for: value)
        HStack(spacing: Self.tagSpacing) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, token in
                LauncherKeyCapTag(token: token)
            }
        }
        .accessibilityHidden(true)
    }
}

struct LauncherKeyCapTag: View {
    let token: LauncherShortcutToken

    init(token: LauncherShortcutToken) {
        self.token = token
    }

    init(text: String) {
        self.token = .text(text)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LauncherActionKeyCap.tagCornerRadius, style: .continuous)
        Group {
            switch token {
            case .icon(let symbol):
                Image(mingCute: symbol, size: LauncherActionKeyCap.iconSize)
                    .padding(.horizontal, 4)
            case .text(let label):
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, label.count == 1 ? 4 : 6)
            }
        }
        .foregroundStyle(ThemeColor.kTextSubtle)
        .frame(minWidth: LauncherActionKeyCap.tagMinWidth, minHeight: LauncherActionKeyCap.tagHeight)
        .frame(height: LauncherActionKeyCap.tagHeight)
        .overlay(shape.strokeBorder(ThemeColor.kBorderPrimary, lineWidth: 1))
    }
}

/// Filled background pill used for command keywords and aliases in Launcher rows (distinct from bordered shortcut keycaps).
struct LauncherCommandTag: View {
    static let height: CGFloat = 22
    static let minWidth: CGFloat = 22
    static let cornerRadius: CGFloat = 6

    let text: String
    var emphasized = false

    var body: some View {
        Text(verbatim: text)
            .font(LauncherTypography.rowTag)
            .foregroundStyle(ThemeColor.kTextSubtle)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, text.count == 1 ? 6 : 7)
            .frame(minWidth: Self.minWidth, minHeight: Self.height)
            .frame(height: Self.height)
            .background(
                emphasized ? ThemeColor.kBackgroundTagSelected : ThemeColor.kBackgroundTag,
                in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
            )
    }
}

struct MoreActionRowLabel: View {
    let icon: LauncherActionIcon
    let title: String
    let shortcut: String?
    var minimumGap: CGFloat = 8

    var body: some View {
        HStack(spacing: 8) {
            LauncherActionIconView(icon: icon, size: 18)
            Text(title).lineLimit(1)
            Spacer(minLength: minimumGap)
            if let shortcut { LauncherActionKeyCap(value: shortcut).fixedSize() }
        }
        .font(LauncherTypography.menuRowTitle)
        .padding(.horizontal, 10)
        .frame(height: 36)
        .contentShape(Rectangle())
    }
}

/// Grouped actions list with bottom-pinned search footer.
struct LauncherActionsMenu: View {
    @Bindable var model: LauncherModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoverGate = PointerHoverGate()

    static func icon(for action: LauncherAction) -> LauncherActionIcon {
        switch action.actionIcon {
        case .appImage, .application, .applicationBundle, .defaultAppForFile, .defaultAppForURL:
            action.actionIcon
        case .glyph, .command, .asky, .asset:
            .glyph(action.icon == "plus" ? "add-circle-dash" : action.icon)
        }
    }

    var body: some View {
        let actions = model.filteredSecondaryActions
        VStack(spacing: 0) {
            if actions.isEmpty {
                MoreActionsEmptyRow()
                    .accessibilityIdentifier("launcher-actions-empty")
            } else {
                ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                    if index > 0 {
                        if actions[index - 1].group != action.group {
                            SettingsChoiceMenuDivider()
                                .padding(.horizontal, 6)
                                .padding(.vertical, 6)
                        } else {
                            Color.clear.frame(height: 4)
                        }
                    }
                    Button { model.performLauncherAction(action) } label: {
                        MoreActionRowLabel(icon: Self.icon(for: action), title: action.localizedTitle,
                                           shortcut: action.shortcut, minimumGap: 0)
                            .truncationMode(action.titleArgument == nil ? .tail : .middle)
                            .foregroundStyle(action.isNegative ? ThemeColor.kTextNegative : ThemeColor.kText)
                    }
                    .buttonStyle(.pressless)
                    .focusable(false)
                    .background(model.actionSelection == index ? ThemeColor.kInteractionHover.color(for: colorScheme) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 10))
                    .onHover { if $0, hoverGate.allowsHover() { model.actionSelection = index } }
                    .accessibilityAddTraits(model.actionSelection == index ? .isSelected : [])
                    .id(MoreActionsRowID(index))
                    .accessibilityIdentifier("launcher-action-\(index)")
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(idealWidth: LauncherLayout.searchableActionsMenuWidth, maxWidth: .infinity)
        .foregroundStyle(ThemeColor.kText)
        .accessibilityIdentifier("launcher-actions-menu")
        // Rows appearing or moving under a resting pointer are not pointer movement.
        .onChange(of: model.isActionsMenuPresented) { _, _ in hoverGate.reset() }
        .onChange(of: model.actionSearchQuery) { _, _ in hoverGate.reset() }
    }
}

struct ActionMenuSearch {
    let tokens: [String]

    init(_ query: String) {
        tokens = query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    func matches(_ candidates: String...) -> Bool { matches(candidates) }

    func matches(_ candidates: [String]) -> Bool {
        tokens.allSatisfy { token in
            candidates.contains { $0.localizedCaseInsensitiveContains(token) || PinyinMatcher.matches(token, in: $0) }
        }
    }
}

@MainActor
enum MoreActionsLayout {
    static func width(available: CGFloat) -> CGFloat {
        min(LauncherLayout.searchableActionsMenuWidth, max(0, available))
    }

    /// An empty result set gets a taller row than a real one, so the menu keeps its
    /// breathing room instead of collapsing into a flat strip above the search footer.
    static let emptyRowHeight: CGFloat = 72

    static func flatListHeight(count: Int) -> CGFloat {
        guard count > 0 else { return emptyRowHeight + 14 }
        return CGFloat(count * 36 + (count - 1) * 4 + 14)
    }

    static func height(listHeight: CGFloat, available: CGFloat = .infinity) -> CGFloat {
        min(available, LauncherLayout.searchableActionsMenuMaxHeight,
            listHeight + LauncherActionsSearchFooter.totalHeight)
    }
}

struct MoreActionsEmptyRow: View {
    var body: some View {
        Text(L10n.text("没有匹配的操作", table: .launcher))
            .font(.system(size: 13))
            .foregroundStyle(ThemeColor.kTextSubtle)
            .frame(maxWidth: .infinity)
            .frame(height: MoreActionsLayout.emptyRowHeight)
    }
}

// A distinct ID keeps ScrollViewReader from targeting a group's divider instead of its button.
struct MoreActionsRowID: Hashable {
    let value: Int
    init(_ value: Int) { self.value = value }
}

struct SearchableActionsMenu<Rows: View>: View {
    @Binding var query: String
    let isPresented: Bool
    let height: CGFloat
    let listHeight: CGFloat
    /// Bumped only by keyboard navigation, so a row the pointer highlights never scrolls the list.
    let scrollRevision: Int
    /// Highlighted row read when the request arrives, so the list never scrolls to a stale row.
    let highlightedRow: () -> Int?
    let lastID: Int?
    let identifier: String
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        let viewport = max(0, height - LauncherActionsSearchFooter.totalHeight)
        VStack(spacing: 0) {
            Group {
                if listHeight <= viewport {
                    rows()
                } else {
                    ScrollViewReader { proxy in
                        SearchResultsScrollView(bottomFade: 14) { rows() }
                            .focusable(false)
                            .onChange(of: scrollRevision) { _, _ in
                                guard let selected = highlightedRow() else { return }
                                let atEdge = selected == 0 || selected == lastID
                                proxy.scrollTo(MoreActionsRowID(selected), anchor: atEdge ? .center : nil)
                            }
                    }
                    .id(query)
                }
            }
            .frame(height: viewport)
            LauncherActionsSearchFooter(query: $query, isPresented: isPresented, identifier: identifier)
        }
        .frame(height: height)
    }
}

struct LauncherActionsSearchFooter: View {
    @Binding var query: String
    let isPresented: Bool
    let identifier: String
    @FocusState private var searchFocused: Bool

    static let dividerHorizontalInset: CGFloat = 14
    static let totalHeight: CGFloat = SettingsChoiceLayout.dividerHeight + SettingsSearchField.menuHeight

    var body: some View {
        VStack(spacing: 0) {
            SettingsChoiceMenuDivider()
                .padding(.horizontal, Self.dividerHorizontalInset)
            SettingsSearchField(query: $query, focus: $searchFocused,
                                placeholder: L10n.text("搜索操作…", table: .launcher),
                                identifier: identifier + "-search", surface: .menu(horizontalInset: 18))
        }
        .onAppear {
            DispatchQueue.main.async {
                if isPresented { searchFocused = true }
            }
        }
        .onChange(of: isPresented) { _, presented in
            if presented {
                DispatchQueue.main.async {
                    if isPresented { searchFocused = true }
                }
            }
        }
    }
}

/// The footer contributes only its anchor; the shell draws the transforming surface
/// above all result rows, without clipping it to the footer's 32-point height.
struct LauncherMoreAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct MorphingActionsContainer<MenuContent: View>: View {
    let isPresented: Bool
    var menuWidth: CGFloat = LauncherLayout.searchableActionsMenuWidth
    let menuHeight: CGFloat
    let shortcutLabel: String
    let accessibilityIdentifier: String
    let toggle: () -> Void
    @ViewBuilder let menu: () -> MenuContent
    @State private var buttonSize: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var useNativeLiquidGlass: Bool {
        if #available(macOS 26, *) {
            return !SurfaceCompatibility.useLegacyMaterial && !reduceTransparency && contrast != .increased
        }
        return false
    }

    private var morphAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return isPresented ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation
    }

    var body: some View {
        let menuShape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let surfaceShape = RoundedRectangle(
            cornerRadius: isPresented ? 18 : max(14, buttonSize.height / 2),
            style: .continuous
        )
        Group {
            if #available(macOS 26, *), useNativeLiquidGlass {
                GlassEffectContainer {
                    ZStack(alignment: .bottomTrailing) {
                        if isPresented {
                            menu()
                                .transition(.opacity)
                        } else {
                            nativeButton
                                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                                    if size.width > 0, size.height > 0 {
                                        buttonSize = size
                                    }
                                }
                                .transition(.opacity)
                        }
                    }
                    .frame(
                        width: isPresented ? menuWidth : (buttonSize.width > 0 ? buttonSize.width : nil),
                        height: isPresented ? menuHeight : (buttonSize.height > 0 ? buttonSize.height : nil),
                        alignment: .bottomTrailing
                    )
                    .clipShape(surfaceShape)
                    .background {
                        surfaceShape
                            .fill(.clear)
                            .glassEffect(.regular, in: surfaceShape)
                            .glassHoverFeedback(in: surfaceShape, illumination: !isPresented)
                    }
                    .glassEffect(.identity)
                }
            } else {
                ZStack(alignment: .bottomTrailing) {
                    if isPresented {
                        menu()
                            .nativeGlassBackground(in: menuShape)
                            .legacyFloatingShadow()
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .opacity.combined(with: .scale(scale: 0.92, anchor: .bottomTrailing))
                            )
                    } else {
                        legacyButton
                            .transition(.identity)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .animation(morphAnimation, value: isPresented)
    }

    private var nativeButton: some View {
        Button(action: toggle) {
            LauncherActionLabel(title: "更多", shortcut: shortcutLabel)
        }
        .buttonStyle(.pressless)
        .contentShape(.interaction, Capsule())
        .fixedSize()
        .focusable(false)
        .accessibilityIdentifier(accessibilityIdentifier)
        .accessibilityValue("Off")
    }

    private var legacyButton: some View {
        Button(action: toggle) {
            LauncherActionLabel(title: "更多", shortcut: shortcutLabel)
        }
        .buttonStyle(LauncherActionButtonStyle())
        .fixedSize()
        .focusable(false)
        .accessibilityIdentifier(accessibilityIdentifier)
        .accessibilityValue("Off")
    }
}

struct LauncherMorphingActions: View {
    @Bindable var model: LauncherModel
    let menuHeight: CGFloat

    static func listHeight(for actions: [LauncherAction]) -> CGFloat {
        let verticalPadding: CGFloat = 14 // top 8 + bottom 6
        guard !actions.isEmpty else { return verticalPadding + MoreActionsLayout.emptyRowHeight }
        var total = verticalPadding + CGFloat(actions.count) * 36
        for idx in 1..<actions.count {
            total += actions[idx - 1].group != actions[idx].group
                ? (12 + SettingsChoiceLayout.dividerHeight)
                : 4
        }
        return total
    }

    static func menuHeight(for actions: [LauncherAction], availableHeight: CGFloat) -> CGFloat {
        MoreActionsLayout.height(listHeight: listHeight(for: actions), available: availableHeight)
    }

    var body: some View {
        let actions = model.filteredSecondaryActions
        MorphingActionsContainer(
            isPresented: model.isActionsMenuPresented,
            menuHeight: menuHeight,
            shortcutLabel: model.actionPreferences.shortcut(.launcherMore).label,
            accessibilityIdentifier: "launcher-more-button",
            toggle: { model.toggleActionsMenu() }
        ) {
            SearchableActionsMenu(
                query: $model.actionSearchQuery, isPresented: model.isActionsMenuPresented,
                height: menuHeight, listHeight: Self.listHeight(for: actions),
                scrollRevision: model.actionScrollRevision, highlightedRow: { model.actionSelection },
                lastID: actions.indices.last, identifier: "launcher-actions"
            ) {
                LauncherActionsMenu(model: model)
            }
            .frame(width: LauncherLayout.searchableActionsMenuWidth)
        }
    }
}

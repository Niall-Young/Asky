import AppKit
import SwiftUI
import Contracts
import LocalStore
import Theme
import ToolService
import UniformTypeIdentifiers

/// Action icons for menus and rows. More menus use operation glyphs unless the
/// action targets a specific application.
enum LauncherActionIcon: Equatable {
    /// The operation's monochrome MingCute symbol.
    case glyph(String)
    case capability(MessageCapabilityTag)
    /// Bundled Asky command artwork, shared with the result row for the same command.
    case command(LauncherFunctionIcon.Kind)
    /// Asky's own logo, for operations Asky performs on its own behalf.
    case asky
    /// A bundled named asset.
    case asset(String)
    /// Draw padded app artwork larger without changing the icon's layout frame.
    case appImage(NSImage, drawingSize: CGFloat? = nil)
    /// The logo of the application that performs the action.
    case application(bundleID: String)
    case applicationBundle(path: String)
    case defaultAppForFile(path: String)
    case defaultAppForURL(URL)

    var artworkRequest: LauncherArtworkRequest? {
        switch self {
        case .application(let bundleID): .application(bundleID: bundleID)
        case .applicationBundle(let path): .file(path: path)
        case .defaultAppForFile(let path): .defaultAppForFile(path: path)
        case .defaultAppForURL(let url): .defaultAppForURL(url)
        default: nil
        }
    }
}

@MainActor
enum LauncherActionAppIconCache {
    private static let images = NSMapTable<NSImage, NSImage>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory
    )
    private static let bounds = NSMapTable<NSImage, NSValue>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory
    )

    static func purge() {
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
}

struct LauncherActionIconView: View {
    let icon: LauncherActionIcon
    var size: CGFloat = 16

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
        case .capability(let tag):
            CapabilityLogo(tag: tag, size: size)
        case .command(let kind):
            LauncherFunctionIcon(kind: kind)
        case .asky:
            logo(Image("AskyLogo"))
        case .asset(let name):
            logo(Image(name))
        case .appImage(let image, let drawingSize):
            logo(Image(nsImage: LauncherActionAppIconCache.rasterized(image)), drawingSize: drawingSize)
        case .application, .applicationBundle, .defaultAppForFile, .defaultAppForURL:
            if let request = icon.artworkRequest {
                LauncherSystemArtwork(request: request, fallback: .applications, isApplicationRow: false)
            }
        }
    }

    private func logo(_ image: Image, drawingSize: CGFloat? = nil) -> some View {
        let side = drawingSize ?? size
        return image
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: side, height: side)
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

struct LauncherAction: Identifiable {
    var id: Kind { kind }

    enum Kind: Hashable {
        case copyCommandLink(URL), askAIScoped
        case tileWindow(WindowTilingCommandID), moveWindowDisplay(Int), minimizeWindow, hideWindowApplication, quitWindowApplication, closeWindow
        case continueCalculation, deleteCalculation, deleteColor
        case editCommand(String), disableCommand(String)
        case createContact, openAddressBook, editContact(String), deleteContact(String)
        case snippet(SnippetOperation)
        case script(ScriptOperation)
        case scriptRun(ScriptRunOperation)
        case notepad(NotepadSearchOperation)
        case calendar(CalendarOperation)
        case pluginUI(UUID, Int)
        case createQuicklink, pluginItem(String, create: Bool)
        case openQuicklink(UUID), copyQuicklinkTarget(UUID), revealQuicklinkInFinder(UUID), editQuicklink(UUID)
        case result(ResultAction)
        case previewFile, copyPath, copyFile, copyFileName, showFileInfo, enterFolder
        case showPackageContents, copyBundleID(String)
        case configureAppAlias(String), configureAppHotKey(String)
        case hideApplication(String), quitApplication(String), forceQuitApplication(String), restartApplication(String), hideApplicationFromSearch(String)
        case togglePinInLauncher(LauncherUsageItemKind, String, String), resetLauncherRanking(LauncherUsageItemKind, String)
        case fillAnswer(String), copyCalculation(String)
    }
    static func isNegativeKind(_ kind: Kind) -> Bool {
        if case .calendar(.delete) = kind { return true }
        if case .snippet(.delete) = kind { return true }
        if case .notepad(.delete) = kind { return true }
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
        HStack(spacing: 8) {
            LauncherAppMenuTriggerPlaceholder()
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                if let primary = model.primaryLauncherAction {
                    actionButton(primary)
                }
                switch model.secondaryActionPresentation {
                case .none:
                    EmptyView()
                case .direct(let action):
                    actionButton(action)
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
        }
        .padding([.horizontal, .bottom], GlassWindowLayout.edgeInset)
        .frame(height: LauncherLayout.actionBarHeight, alignment: .bottom)
    }

    private func actionButton(_ action: LauncherAction) -> some View {
        Button { model.performLauncherAction(action) } label: {
            LauncherActionLabel(title: action.title, shortcut: action.shortcut,
                                tableName: action.localizationTable.rawValue,
                                titleArgument: action.titleArgument)
        }
        .buttonStyle(LauncherActionButtonStyle())
    }
}

struct LauncherActionLabel: View {
    let title: String
    let shortcut: String?
    var tableName = "Launcher"
    var titleArgument: String?
    var isPrimary = false

    var localizedTitle: String {
        let format = NSLocalizedString(title, tableName: tableName, comment: "Launcher action")
        return titleArgument.map { String(format: format, $0) } ?? format
    }

    var body: some View {
        HStack(spacing: 7) {
            Text(localizedTitle).lineLimit(1)
            if let shortcut {
                LauncherActionKeyCap(value: shortcut, style: isPrimary ? .primaryAction : .action)
            }
        }
        .font(LauncherTypography.actionBarTitle)
        .foregroundStyle(ThemeColor.kText)
        .padding(.leading, 14)
        .padding(.trailing, shortcut == nil ? 14 : 8)
        .frame(height: 36)
        .contentShape(Capsule())
    }
}

struct LauncherActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .interactiveGlassSurface(in: Capsule())
            .buttonPressScale(configuration.isPressed)
    }
}

enum LauncherShortcutToken: Equatable, Sendable {
    case icon(String)
    case text(String)
}

struct LauncherActionKeyCap: View {
    nonisolated static let tagHeight = KeycapBadge.Size.standard.height
    nonisolated static let tagMinWidth = tagHeight
    nonisolated static let tagCornerRadius = KeycapBadge.Size.standard.radius
    nonisolated static let tagSpacing = KeycapBadge.Size.standard.spacing
    nonisolated static let iconSize = KeycapBadge.Size.standard.iconSize

    let value: String
    var size: KeycapBadge.Size = .standard
    var style: KeycapBadge.Style = .standard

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
        HStack(spacing: size.spacing) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, token in
                KeycapBadge(token: token, size: size, style: style)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Filled background pill used for command keywords and aliases in Launcher rows (distinct from bordered shortcut keycaps).
struct LauncherCommandTag: View {
    static let height: CGFloat = 18
    static let cornerRadius: CGFloat = 6

    let text: String
    var emphasized = false

    var body: some View {
        Text(verbatim: text)
            .font(LauncherTypography.rowTag)
            .foregroundStyle(ThemeColor.kTextSubtle)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .frame(minWidth: Self.height)
            .frame(height: Self.height)
            .background(
                emphasized ? ThemeColor.kBackgroundTagSelected : ThemeColor.kBackgroundTag,
                in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
            )
    }
}

/// Action lists share their insets and row rendering. Searchable lists have a
/// separate footer and own their pointer tracking while scrolling.
struct ActionMenuRows<Content: View>: View {
    var spacing = SettingsChoiceLayout.rowSpacing
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing, content: content)
            .padding(SettingsChoiceLayout.menuPadding)
            .coordinateSpace(name: "action-menu")
            .actionArrowCursor()
    }
}

#if DEBUG
/// Offscreen tests measure the actual laid-out slots independently of glyph ink bounds.
@MainActor
enum ActionMenuMeasurement {
    static var record: ((String, CGRect) -> Void)?
}
#endif

private extension View {
    @ViewBuilder func measureActionMenu(_ part: String) -> some View {
        #if DEBUG
        if let record = ActionMenuMeasurement.record {
            onGeometryChange(for: CGRect.self) { $0.frame(in: .named("action-menu")) } action: {
                record(part, $0)
            }
        } else {
            self
        }
        #else
        self
        #endif
    }
}

struct MoreActionRowLabel: View {
    let icon: LauncherActionIcon?
    let title: String
    let shortcut: String?
    var minimumGap: CGFloat = 8
    var metrics = AgentMenuLayout.rows
    var value: String?
    var trailingIcon: String?
    var reserveIcon = false

    var body: some View {
        HStack(spacing: 0) {
            if icon != nil || reserveIcon {
                ZStack {
                    if let icon {
                        let artwork = LauncherActionIconView(icon: icon, size: SettingsChoiceLayout.iconSize)
                        if case .glyph = icon {
                            // Apply ink once, after resampling the template's alpha mask.
                            Rectangle().fill(ThemeColor.kText).mask { artwork.foregroundStyle(.white) }
                        } else {
                            artwork
                        }
                    }
                }
                .frame(width: SettingsChoiceLayout.iconSize, height: SettingsChoiceLayout.iconSize)
                .measureActionMenu("icon-" + title)
                .padding(.trailing, metrics.iconSpacing)
            }
            Text(title).lineLimit(1)
                .measureActionMenu("text-" + title)
            Spacer(minLength: minimumGap)
            if let value {
                Text(value)
                    .font(metrics.font.monospacedDigit())
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .padding(.trailing, SettingsChoiceLayout.iconSpacing)
            }
            if let trailingIcon {
                Image(mingCute: trailingIcon, size: SettingsChoiceLayout.checkmarkSize)
                    .foregroundStyle(ThemeColor.kIconSubtle)
            } else if let shortcut, !shortcut.isEmpty {
                LauncherActionKeyCap(value: shortcut, size: .compact).fixedSize()
            }
        }
        .font(metrics.font)
        .foregroundStyle(ThemeColor.kText)
        .padding(.horizontal, SettingsChoiceLayout.rowHorizontalPadding)
        .frame(height: metrics.height)
        .measureActionMenu("row-" + title)
        .contentShape(Rectangle())
    }
}

struct ActionMenuButton: View {
    let title: String
    let icon: LauncherActionIcon?
    var disabled = false
    var highlighted = false
    var tracksHover = true
    var metrics = AgentMenuLayout.rows
    var shortcut: String?
    var value: String?
    var trailingIcon: String?
    var reserveIcon = false
    var minimumGap: CGFloat?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            MoreActionRowLabel(icon: icon, title: title, shortcut: shortcut,
                               minimumGap: minimumGap ?? (shortcut == nil ? 0 : 12), metrics: metrics,
                               value: value, trailingIcon: trailingIcon, reserveIcon: reserveIcon)
        }
        .buttonStyle(SettingsChoiceRowButtonStyle(keyboardHighlighted: highlighted, tracksHover: tracksHover))
        .focusable(false)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .accessibilityLabel(title)
        .accessibilityValue(value ?? "")
    }
}

/// Grouped actions list with bottom-pinned search footer.
struct LauncherActionsMenu: View {
    @Bindable var model: LauncherModel

    static func icon(for action: LauncherAction) -> LauncherActionIcon {
        switch action.actionIcon {
        case .appImage, .application, .applicationBundle, .defaultAppForFile, .defaultAppForURL:
            action.actionIcon
        case .glyph, .capability, .command, .asky, .asset:
            .glyph(action.icon == "plus" ? "add-circle-dash" : action.icon)
        }
    }

    // Distinct contact fields can have the same copy payload.
    struct Row: Identifiable {
        struct ID: Hashable {
            let kind: LauncherAction.Kind
            let occurrence: Int
        }
        let id: ID
        let index: Int
        let action: LauncherAction
    }

    static func rows(_ actions: [LauncherAction]) -> [Row] {
        var occurrences: [LauncherAction.Kind: Int] = [:]
        return actions.enumerated().map { index, action in
            let occurrence = occurrences[action.id, default: 0]
            occurrences[action.id] = occurrence + 1
            return Row(id: .init(kind: action.id, occurrence: occurrence), index: index, action: action)
        }
    }

    var menuActions: [LauncherAction]?

    var body: some View {
        let actions = model.isActionsMenuPresented ? (menuActions ?? model.filteredSecondaryActions) : []
        ActionMenuRows(spacing: 0) {
            if actions.isEmpty {
                MoreActionsEmptyRow()
                    .accessibilityIdentifier("launcher-actions-empty")
            } else {
                ForEach(Self.rows(actions)) { row in
                    let index = row.index
                    let action = row.action
                    if index > 0 {
                        if actions[index - 1].group != action.group {
                            SettingsChoiceMenuDivider()
                                .padding(.horizontal, 6)
                                .padding(.vertical, 6)
                        } else {
                            Color.clear.frame(height: 4)
                        }
                    }
                    ActionMenuButton(title: action.localizedTitle, icon: Self.icon(for: action),
                                     highlighted: model.actionSelection == index, tracksHover: false,
                                     shortcut: action.shortcut, minimumGap: 0) {
                        model.performLauncherAction(action)
                    }
                    .truncationMode(action.titleArgument == nil ? .tail : .middle)
                    .background(MoreActionPointer(index: index, selection: $model.actionSelection))
                    .accessibilityAddTraits(model.actionSelection == index ? .isSelected : [])
                    .menuScrollTarget(MoreActionsRowID(index))
                    .accessibilityIdentifier("launcher-action-\(index)")
                }
            }
        }
        .frame(idealWidth: LauncherLayout.searchableActionsMenuWidth, maxWidth: .infinity)
        .foregroundStyle(ThemeColor.kText)
        .accessibilityIdentifier("launcher-actions-menu")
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
        guard count > 0 else { return emptyRowHeight + SettingsChoiceLayout.menuPadding * 2 }
        return CGFloat(count * 36 + (count - 1) * 4) + SettingsChoiceLayout.menuPadding * 2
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
    let navigation: MoreActionsNavigation
    let lastID: Int?
    let identifier: String
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        let viewport = max(0, height - LauncherActionsSearchFooter.totalHeight)
        VStack(spacing: 0) {
            MoreActionsList(viewport: viewport, listHeight: listHeight, navigation: navigation,
                            lastID: lastID, query: query, rows: rows)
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
    @State private var isTriggerPressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var useNativeLiquidGlass: Bool {
        SurfaceCompatibility.usesNativeGlassControl(
            reduceTransparency: reduceTransparency,
            contrast: contrast
        )
    }

    private var morphAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return isPresented ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation
    }

    var body: some View {
        let menuShape = RoundedRectangle(cornerRadius: SettingsChoiceLayout.menuCornerRadius, style: .continuous)
        let surfaceShape = RoundedRectangle(
            cornerRadius: isPresented ? SettingsChoiceLayout.menuCornerRadius : max(14, buttonSize.height / 2),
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
                    .glassEffect(isPresented ? .regular : .regular.interactive(), in: surfaceShape)
                    .contentShape(.interaction, surfaceShape)
                    .glassHoverFeedback(in: surfaceShape, illumination: !isPresented, legacyOnly: true)
                    .buttonPressScale(isTriggerPressed && !isPresented)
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
        .onChange(of: isPresented) { _, presented in
            if presented { isTriggerPressed = false }
        }
        .onDisappear { isTriggerPressed = false }
    }

    private var nativeButton: some View {
        Button(action: toggle) {
            LauncherActionLabel(title: "更多", shortcut: shortcutLabel)
        }
        .buttonStyle(PressTrackingButtonStyle(isPressed: $isTriggerPressed))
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
        let verticalPadding = SettingsChoiceLayout.menuPadding * 2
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

    var menuActions: [LauncherAction]?

    var body: some View {
        let actions = model.isActionsMenuPresented ? (menuActions ?? model.filteredSecondaryActions) : []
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
                navigation: model.actionNavigation,
                lastID: actions.indices.last, identifier: "launcher-actions"
            ) {
                LauncherActionsMenu(model: model, menuActions: actions)
            }
            .frame(width: LauncherLayout.searchableActionsMenuWidth)
        }
    }
}

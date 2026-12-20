import AppKit
import Contracts
import DirectActions
import SwiftUI
import Theme
import ToolService

/// Explicit multi-city comparisons retain a selectable row for each requested city.
struct TimeZoneResultRow: View {
    let model: LauncherModel
    let result: SearchResult
    let selected: Bool

    private struct Content {
        var title: String
        var detail: String?
        var badge: String?
        var value: String
    }

    private var content: Content {
        let id = result.target.identifier
        if let endpoint = model.timeZoneConversions.first(where: { $0.target.identifier == id })?.target {
            return Content(title: endpoint.name,
                           detail: endpoint.offsetText == endpoint.name ? nil : endpoint.offsetText,
                           badge: TimeZonePresentation.dayOffsetText(endpoint.dayOffset),
                           value: endpoint.formattedTime)
        }
        return Content(title: result.title, value: "")
    }

    var body: some View {
        let content = content
        HStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(content.title)
                    .font(LauncherTypography.rowTitle)
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
                if let detail = content.detail {
                    Text(detail)
                        .font(LauncherTypography.rowSubtitle)
                        .monospacedDigit()
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .lineLimit(1)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 12)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let badge = content.badge {
                    Text(badge)
                        .font(LauncherTypography.rowAccessory)
                        .monospacedDigit()
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .lineLimit(1)
                }
                Text(content.value)
                    .font(LauncherTypography.rowTitleMedium)
                    .monospacedDigit()
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
            }
            .layoutPriority(2)
        }
        .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
        .frame(height: LauncherLayout.rowHeight)
        .background(selected ? AnyShapeStyle(ThemeColor.kBackgroundSelected) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
        .contentShape(RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
    }
}

private extension View {
    /// Normalized app icons and command tiles share a size. Brand artwork keeps its own insets.
    func resultRowIcon(isLogo: Bool = true) -> some View {
        let logoSize = LauncherIconTile.logoCanvas
        return frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
            .environment(\.launcherCommandIconScale, isLogo ? LauncherIconTile.resultSize / logoSize : 1)
            .scaleEffect(isLogo ? logoSize / LauncherIconTile.size : 1)
    }
}

struct MenuItemResultRow: View {
    let applicationPath: String?
    let title: String
    let menuPath: String
    let showsPath: Bool
    let shortcutBadge: String?
    let selected: Bool

    var body: some View {
        HStack(spacing: LauncherLayout.iconSpacing) {
            Group {
                if let applicationPath {
                    LauncherSystemArtwork(request: .file(path: applicationPath), fallback: .menuItems, isApplicationRow: true)
                } else {
                    LauncherFunctionIcon(kind: .menuItems)
                }
            }
            .resultRowIcon()
            .accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(LauncherTypography.rowTitle)
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                if showsPath, !menuPath.isEmpty {
                    Text(menuPath)
                        .font(LauncherTypography.rowSubtitle)
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(minWidth: 84, alignment: .leading)
                        .help(menuPath)
                }
            }
            Spacer(minLength: 0)
            if let shortcutBadge, !shortcutBadge.isEmpty {
                LauncherActionKeyCap(value: shortcutBadge)
                    .fixedSize()
            }
        }
        .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
        .frame(height: LauncherLayout.rowHeight)
        .background(selected ? AnyShapeStyle(ThemeColor.kBackgroundSelected) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
        .contentShape(RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
    }
}

extension SearchResult {
    // Exact alias matches store the trigger in the title and the app name in the subtitle.
    private var isAppAlias: Bool { target.kind == "launcher-alias" && primaryAction == .open }
    fileprivate var launcherRowSource: SearchSource { isAppAlias ? .app : source }

    var launcherRowAccessibilityLabel: String {
        guard contact?.isMyCard == true else { return launcherRowTitle }
        return launcherRowTitle + ", " + L10n.text("我的名片", table: .launcher)
    }

    var launcherRowTitle: String {
        if isAppAlias && !subtitle.isEmpty { return subtitle }
        // Browser providers use the full URL as the title for untitled pages.
        if source == .browserHistory || source == .bookmark || source == .chromeTab,
           title.isEmpty || title == subtitle,
           let host = URL(string: subtitle)?.host, !host.isEmpty {
            return host
        }
        return title
    }
}

struct ContactAvatar: View {
    let title: String
    let thumbnail: Data?
    var size = LauncherLayout.rowIconSize

    var body: some View {
        Group {
            if let thumbnail, let image = NSImage(data: thumbnail) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Circle().fill(ThemeColor.kBackgroundNeutral)
                    .overlay {
                        let initial = title.first { $0.isLetter || $0.isNumber } ?? title.first ?? "?"
                        Text(String(initial).uppercased())
                            .font(.system(size: size / 2, weight: .medium))
                            .foregroundStyle(ThemeColor.kText)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

struct ResultRow: View {
    let result: SearchResult
    let selected: Bool
    let keyword: String?
    var commandTag: String? = nil
    var pluginIcon: LauncherFunctionIcon.Kind? = nil
    var shortcutBadge: String? = nil
    var terminalApplication = LauncherTerminalApplication.system
    var applicationIconPath: String?
    var quicklink: Quicklink? = nil
    var windowRoomIconSymbol: String? = nil
    enum Category { case standard, browser, command }
    var category = Category.standard
    var historyGrant: Data?
    var alias: String?
    var sample: ScreenColor?
    var compact = false
    var hovered = false
    @State private var loaded: Loaded?
    @State private var loadedFavicon: NSImage?

    private var isQuicklinkResult: Bool {
        quicklink != nil || LauncherModel.isQuicklinkKind(result.target.kind)
    }

    private var isMenuPermissionResult: Bool {
        result.target.kind == "application-menu-permission"
    }

    private var isAIExtensionResult: Bool {
        result.target.kind == AICapabilitiesLauncherDomain.targetKind
    }

    private var aiExtensionBundleID: String? {
        guard isAIExtensionResult else { return nil }
        switch result.target.identifier {
        case "source:calendar": return "com.apple.iCal"
        case "source:reminders": return "com.apple.reminders"
        case "source:notes": return "com.apple.Notes"
        case "source:contacts": return "com.apple.AddressBook"
        case "source:maps": return "com.apple.Maps"
        case "source:messages": return "com.apple.MobileSMS"
        default: return nil
        }
    }

    private struct Loaded {
        let request: LauncherArtworkRequest
        let presentation: LauncherRowPresentation
    }

    private var artworkRequest: LauncherArtworkRequest? {
        if category == .browser { return nil }
        if isAIExtensionResult {
            return aiExtensionBundleID.map { .application(bundleID: $0) }
        }
        if result.target.kind.hasPrefix("plugin-") || result.target.kind == "search-command" || result.target.kind == "window-command" || result.target.kind == "window-room" || result.target.kind == "window-room-capture" || result.target.kind == "snippet" || result.target.kind == "quick-action" || result.target.kind == "system-action" || result.target.kind == SystemSettingsLauncherDomain.resultKind || result.target.kind == SettingsPageCommands.resultKind || result.target.kind == "application-menu-permission" || QuitAskyCommand.isResult(result) { return nil }
        if isQuicklinkResult { return nil }
        if result.target.kind == "application-window", let applicationIconPath, !applicationIconPath.isEmpty {
            return .file(path: applicationIconPath)
        }
        switch result.launcherRowSource {
        case .app: return .file(path: result.target.identifier)
        case .file: return result.target.kind == LauncherModel.fileSearchKind ? nil : .file(path: result.target.identifier, includeType: true)
        case .shortcut: return .application(bundleID: "com.apple.shortcuts")
        case .terminal: return .application(bundleID: terminalApplication.rawValue)
        case .bookmark, .keyword:
            if result.source == .keyword, let keyword, CommandIcon.Brand(rawValue: keyword) != nil { return nil }
            if result.target.kind == "launcher-alias", case .runShortcut = result.primaryAction {
                return .application(bundleID: "com.apple.shortcuts")
            }
            if result.target.kind == "bookmark-search" { return nil }
            if case .openURL(let url) = result.primaryAction { return .browser(url) }
            return nil
        default: return nil
        }
    }

    /// Site icon source for browser rows that have no bundled brand artwork.
    /// Tabs that may come from a private window (Safari, Dia) never load remote or cached favicons.
    static func siteIconURL(for result: SearchResult, category: Category) -> URL? {
        guard category == .browser, !result.mayBePrivateTab,
              let url = URL(string: result.subtitle),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil,
              CommandIcon.siteKeyword(for: url) == nil else { return nil }
        return url
    }

    private var siteIconURL: URL? {
        Self.siteIconURL(for: result, category: category)
    }

    private var presentation: LauncherRowPresentation? {
        guard let request = artworkRequest else { return nil }
        if let loaded, loaded.request == request { return loaded.presentation }
        return ToolService.cachedLauncherPresentation(for: request)
    }

    var body: some View {
        HStack(spacing: LauncherLayout.iconSpacing) {
            icon.resultRowIcon(isLogo: sample == nil && result.contact == nil && result.source != .currency
                && (result.source != .file || result.target.kind == LauncherModel.fileSearchKind))
            if category == .browser {
                browserTitle
            } else if compact {
                Text(primaryTitle)
                    .font(LauncherTypography.rowTitle)
                    .minimumScaleFactor(sample == nil ? 1 : 0.8)
                    .lineLimit(1)
                    .truncationMode((result.source == .file || result.target.kind == "window-room") ? .middle : .tail)
                    .foregroundStyle(ThemeColor.kText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if result.contact?.isMyCard == true {
                    let badge = typeLabelPresentation
                    Text(badge.text)
                        .font(badge.isAccented ? LauncherTypography.rowAccessoryMedium : LauncherTypography.rowAccessory)
                        .foregroundStyle(badge.color)
                        .lineLimit(1)
                        .fixedSize()
                }
            } else {
                let badge = typeLabelPresentation
                let subtitle = resolvedInlineSubtitle(typeText: badge.text)
                let titleTag = resolvedTitleTag
                HStack(alignment: .center, spacing: 8) {
                    let label = Text(primaryTitle)
                        .font(LauncherTypography.rowTitle)
                        .lineLimit(1)
                        .truncationMode((result.source == .file || result.target.kind == "window-room") ? .middle : .tail)
                        .foregroundStyle(ThemeColor.kText)
                        .layoutPriority(2)
                    if isQuicklinkResult {
                        label.help(result.subtitle)
                    } else {
                        label
                    }
                    if let subtitle {
                        Text(subtitle)
                            .font(LauncherTypography.rowSubtitle)
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(subtitle)
                            .layoutPriority(0)
                    }
                    if category != .command, let titleTag, !titleTag.isEmpty {
                        LauncherCommandTag(text: titleTag, emphasized: selected || hovered)
                            .fixedSize()
                            .layoutPriority(1)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 12)
                HStack(spacing: 8) {
                    if let shortcutBadge, !shortcutBadge.isEmpty {
                        LauncherActionKeyCap(value: shortcutBadge)
                            .fixedSize()
                    }
                    if category == .command {
                        if let trailingTag = resolvedTrailingAliasTag, !trailingTag.isEmpty {
                            LauncherCommandTag(text: trailingTag, emphasized: selected || hovered)
                                .fixedSize()
                        }
                    } else {
                        CappedWidthLayout(maxWidth: 160) {
                            Text(badge.text)
                                .font(badge.isAccented ? LauncherTypography.rowAccessoryMedium : LauncherTypography.rowAccessory)
                                .foregroundStyle(badge.color)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                }
                .layoutPriority(2)
            }
        }
        .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
        .frame(height: LauncherLayout.rowHeight)
        .background(hovered ? AnyShapeStyle(ThemeColor.kInteractionHover) :
                        selected ? AnyShapeStyle(ThemeColor.kBackgroundSelected) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
        .contentShape(RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
        .task(id: artworkRequest) {
            guard let request = artworkRequest else { loaded = nil; return }
            let value = await ToolService.loadLauncherPresentation(for: request)
            guard !Task.isCancelled, let value else { return }
            loaded = Loaded(request: request, presentation: value)
        }
        .task(id: siteIconURL) {
            loadedFavicon = nil
            guard let url = siteIconURL else { return }
            if result.source == .browserHistory {
                // History never enters the shared URL cache or network favicon fallback.
                guard let browser = SearchBrowser.source(for: result), browser != .safari, let historyGrant else { return }
                let icons = await ChromiumFaviconService.loadIcons(for: [url], browser: browser,
                    root: browser.bookmarkRoot, accessBookmark: historyGrant, cacheResults: false)
                guard !Task.isCancelled else { return }
                loadedFavicon = icons[url.absoluteString].flatMap(NSImage.init(data:))
                return
            }
            if let cached = ChatLinkService.shared.cachedFavicon(for: url) {
                loadedFavicon = NSImage(data: cached)
                return
            }
            let data = await ChatLinkService.shared.favicon(for: url)
            guard !Task.isCancelled else { return }
            loadedFavicon = data.flatMap(NSImage.init(data:))
        }
    }

    @ViewBuilder private var browserTitle: some View {
        HStack(spacing: 8) {
            Text(result.launcherRowTitle)
                .font(LauncherTypography.rowTitle)
                .foregroundStyle(ThemeColor.kText)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(result.subtitle)
            if let browser = SearchBrowser.source(for: result) {
                LauncherActionIconView(icon: .application(bundleID: browser.bundleID), size: 16)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(browser.name)
                    .help(browser.name)
            }
        }
    }

    // Bundled brands first, then the site's own favicon (cached or fetched), then the source icon.
    // Tabs that may come from a private window (Safari, Dia) always use the generic tab icon.
    @ViewBuilder private var browserIcon: some View {
        if result.mayBePrivateTab {
            LauncherFunctionIcon(kind: .tabs)
        } else {
            let url = URL(string: result.subtitle)
            let cached = result.source == .browserHistory ? nil : url.flatMap { ChatLinkService.shared.cachedFavicon(for: $0) }.flatMap(NSImage.init(data:))
            if let url, let key = CommandIcon.siteKeyword(for: url) {
                CommandIcon(keyword: key)
            } else if let image = loadedFavicon ?? cached {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 20, height: 20)
            } else {
                LauncherFunctionIcon(kind: result.source == .browserHistory ? .browserHistory : (result.source == .bookmark ? .bookmark : .tabs))
            }
        }
    }

    private var primaryTitle: String {
        isQuicklinkResult || isMenuPermissionResult || isAIExtensionResult || keyword == nil || result.target.kind == "snippet"
            ? result.launcherRowTitle
            : result.title.components(separatedBy: "：").first ?? result.title
    }

    private struct TypeLabelPresentation {
        let text: String
        let color: ThemeColor
        let isAccented: Bool
    }

    private var resolvedTitleTag: String? {
        guard result.target.kind != "quicklink-expanded" else { return nil }
        let candidate = commandTag ?? (result.launcherRowSource == .app ? alias : keyword)
        guard let candidate, !candidate.isEmpty else { return nil }
        return candidate
    }

    private var resolvedTrailingAliasTag: String? {
        let candidate = alias ?? commandTag
        guard let candidate, !candidate.isEmpty else { return nil }
        return candidate
    }

    private var isCreationCommand: Bool {
        if result.target.kind == "window-room-capture" { return true }
        guard result.target.kind == "search-command" else { return false }
        return [
            AppModel.quicklinkCreate.0,
            SnippetCommand.create.rawValue,
            ContactsCommand.create.rawValue,
            NotepadCommand.create.rawValue,
            CalendarCommand.create.rawValue,
        ].contains(result.target.identifier)
    }

    private var isSystemActionLongHint: Bool {
        guard result.target.kind == "system-action" else { return false }
        return result.subtitle == L10n.text("输入 0～100%，如 设置音量 50", table: .systemActions)
    }

    private func resolvedInlineSubtitle(typeText: String) -> String? {
        let candidate = rawInlineSubtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let candidate, !candidate.isEmpty else { return nil }
        if candidate.caseInsensitiveCompare(primaryTitle) == .orderedSame { return nil }
        if candidate.caseInsensitiveCompare(typeText) == .orderedSame { return nil }
        return candidate
    }

    private var rawInlineSubtitle: String? {
        if isQuicklinkResult {
            return quicklink?.targetKind == .localPath ? result.subtitle : nil
        }
        if isMenuPermissionResult || isAIExtensionResult || result.source == .contact {
            return result.subtitle
        }
        switch result.target.kind {
        case "application-window", "snippet", "window-room", "window-room-capture",
             "window-command", "plugin-command", "plugin-page":
            return result.subtitle
        case "system-action":
            if isSystemActionLongHint { return result.subtitle }
            let defaultType = L10n.text("系统动作", table: .launcher, comment: "Result type")
            return !result.subtitle.isEmpty && result.subtitle != defaultType ? defaultType : nil
        case "search-command":
            return Self.searchCommandGroupSubtitle(for: result.target.identifier)
        case LauncherModel.fileSearchKind, "tab-search",
             LauncherModel.bookmarkSearchKind, LauncherModel.browserHistorySearchKind:
            return result.subtitle
        case "url" where result.source == .keyword,
             "keyword-match" where result.source == .keyword:
            return Self.cleanHost(from: result.target.identifier)
        default:
            break
        }
        switch result.launcherRowSource {
        case .file where result.target.kind == "file":
            return Self.abbreviatedParentPath(for: result.target.identifier)
        case .app where result.target.kind == "app" || result.target.kind == "launcher-alias":
            return Self.nonStandardAppParentPath(for: result.target.identifier)
        case .link:
            return Self.cleanHost(from: result.subtitle.isEmpty ? result.target.identifier : result.subtitle)
        default:
            return nil
        }
    }

    private static func cleanHost(from rawURL: String) -> String? {
        guard let host = URL(string: rawURL)?.host, !host.isEmpty else { return nil }
        if host.lowercased().hasPrefix("www."), host.count > 4 {
            return String(host.dropFirst(4))
        }
        return host
    }

    private static func abbreviatedParentPath(for path: String) -> String? {
        guard !path.isEmpty else { return nil }
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
        guard !parent.isEmpty, parent != "/" else { return nil }
        return (parent as NSString).abbreviatingWithTildeInPath
    }

    private static func nonStandardAppParentPath(for path: String) -> String? {
        guard !path.isEmpty else { return nil }
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
        if parent == "/Applications" || parent == "/System/Applications" { return nil }
        return (parent as NSString).abbreviatingWithTildeInPath
    }

    private static func searchCommandGroupSubtitle(for commandID: String) -> String? {
        if SnippetCommand(rawValue: commandID) != nil {
            return L10n.text("文本片段", table: .launcher)
        }
        if ContactsCommand(rawValue: commandID) != nil {
            return L10n.text("联系人", table: .launcher)
        }
        if CalendarCommand(rawValue: commandID) != nil {
            return L10n.text("日历")
        }
        if NotepadCommand(rawValue: commandID) != nil {
            return L10n.text("记事本")
        }
        if AppModel.quicklinkCommandIDs.contains(commandID) {
            return L10n.text("快速链接", table: .launcher)
        }
        switch commandID {
        case "clipboard": return L10n.text("剪贴板", table: .launcher)
        case "colorPicker", "colorHistory": return L10n.text("取色")
        case "windows", "windowManagement", "windowPreviousDisplay", "windowNextDisplay":
            return L10n.text("窗口", table: .launcher)
        case "tabs": return L10n.text("标签页", table: .launcher)
        case "bookmark": return L10n.text("书签", table: .launcher)
        case "browserHistory": return L10n.text("浏览器历史记录", table: .launcher)
        case "link": return L10n.text("链接", table: .launcher)
        case "calculator", "conversion", "currency", "calculatorHistory":
            return L10n.text("计算与换算")
        case "files": return L10n.text("文件文档")
        case "applications": return L10n.text("APP 应用")
        case "shortcuts": return L10n.text("快捷指令", table: .launcher)
        case "plugins": return L10n.text("插件", table: .plugins)
        case "menuItems": return L10n.text("应用菜单", table: .launcher)
        case "systemActions": return L10n.text("系统动作", table: .launcher)
        case "systemSettings": return L10n.text("系统设置", table: .systemSettings)
        case "newChat", "ai": return "AI"
        default: return nil
        }
    }

    private var typeLabelPresentation: TypeLabelPresentation {
        if QuitAskyCommand.isResult(result) {
            return TypeLabelPresentation(text: L10n.text("命令", table: .launcher, comment: "Result type"),
                                         color: .kTextNegative, isAccented: true)
        }
        if isAIExtensionResult {
            return TypeLabelPresentation(text: L10n.text("AI 扩展", table: .launcher, comment: "Result type"),
                                         color: .kTextAccentPurple, isAccented: true)
        }
        if isQuicklinkResult {
            return TypeLabelPresentation(text: L10n.text("快速链接", table: .launcher, comment: "Result type"),
                                         color: .kTextLink, isAccented: true)
        }
        if result.target.kind == "plugin-result", !result.subtitle.isEmpty {
            return TypeLabelPresentation(text: result.subtitle, color: .kTextAccentTeal, isAccented: true)
        }
        if result.target.kind.hasPrefix("plugin-") {
            return TypeLabelPresentation(text: L10n.text("插件", table: .plugins),
                                         color: .kTextAccentTeal, isAccented: true)
        }
        if result.target.kind == "window-command" {
            return TypeLabelPresentation(text: L10n.text("窗口分屏", table: .launcher, comment: "Result type"),
                                         color: .kTextSubtle, isAccented: false)
        }
        if result.target.kind == "search-command" {
            if result.target.identifier == "newChat" || result.target.identifier == "ai" {
                return TypeLabelPresentation(text: "AI", color: .kTextAccentPurple, isAccented: true)
            }
            let text = L10n.text("命令", table: .launcher, comment: "Result type")
            if isCreationCommand {
                return TypeLabelPresentation(text: text, color: .kTextPositive, isAccented: true)
            }
            return TypeLabelPresentation(text: text, color: .kTextSubtle, isAccented: false)
        }
        if result.target.kind == "snippet" {
            return TypeLabelPresentation(text: L10n.text("文本片段", table: .launcher, comment: "Result type"),
                                         color: .kTextSubtle, isAccented: false)
        }
        if result.target.kind == "window-room" {
            return TypeLabelPresentation(text: L10n.text("窗口场景"),
                                         color: .kTextAccentTeal, isAccented: true)
        }
        if result.target.kind == "window-room-capture" {
            return TypeLabelPresentation(text: L10n.text("窗口场景"),
                                         color: .kTextPositive, isAccented: true)
        }
        if result.target.kind == "quick-action" {
            return TypeLabelPresentation(text: result.subtitle.isEmpty ? L10n.text("快速操作", table: .quickActions) : result.subtitle,
                                         color: .kTextAccentPurple, isAccented: true)
        }
        if result.target.kind == SettingsPageCommands.resultKind {
            return TypeLabelPresentation(text: SettingsPageCommands.groupTitle,
                                         color: .kTextSubtle, isAccented: false)
        }
        if result.target.kind == "system-action" {
            let text = (result.subtitle.isEmpty || isSystemActionLongHint)
                ? L10n.text("系统动作", table: .launcher, comment: "Result type")
                : result.subtitle
            return systemActionPresentation(for: text)
        }
        if result.target.kind == SystemSettingsLauncherDomain.resultKind {
            let text = result.subtitle.isEmpty
                ? L10n.text("系统设置", table: .systemSettings)
                : result.subtitle
            return TypeLabelPresentation(text: text, color: .kTextSubtle, isAccented: false)
        }
        if result.target.kind == "application-menu-permission" {
            return TypeLabelPresentation(text: L10n.text("系统权限", table: .launcher, comment: "Result type"),
                                         color: .kWarning, isAccented: true)
        }
        if result.target.kind == "application-window" {
            return TypeLabelPresentation(text: L10n.text("窗口", table: .launcher, comment: "Result type"),
                                         color: .kTextSubtle, isAccented: false)
        }
        if result.target.kind == "terminal-command" {
            return TypeLabelPresentation(text: L10n.text("终端命令", table: .launcher, comment: "Result type"),
                                         color: .kWarning, isAccented: true)
        }
        switch result.launcherRowSource {
        case .app:
            return TypeLabelPresentation(text: "App", color: .kTextSubtle, isAccented: false)
        case .file:
            let text = presentation?.fileType ?? L10n.text("文件", table: .launcher, comment: "Result type")
            return TypeLabelPresentation(text: text, color: .kTextSubtle, isAccented: false)
        case .link:
            return TypeLabelPresentation(text: L10n.text("链接", table: .launcher, comment: "Result type"),
                                         color: .kTextLink, isAccented: true)
        case .browserHistory:
            return TypeLabelPresentation(text: L10n.text("浏览器历史记录", table: .launcher, comment: "Result type"),
                                         color: .kTextLink, isAccented: true)
        case .bookmark:
            return TypeLabelPresentation(text: L10n.text("书签", table: .launcher, comment: "Result type"),
                                         color: .kTextLink, isAccented: true)
        case .contact:
            if result.contact?.isMyCard == true {
                return TypeLabelPresentation(text: L10n.text("我的名片", table: .launcher),
                                             color: .kTextPositive, isAccented: true)
            }
            if result.contact == nil {
                return TypeLabelPresentation(text: L10n.text("系统权限", table: .launcher, comment: "Result type"),
                                             color: .kWarning, isAccented: true)
            }
            return TypeLabelPresentation(text: L10n.text("联系人", table: .launcher, comment: "Result type"),
                                         color: .kTextSubtle, isAccented: false)
        case .chromeTab:
            return TypeLabelPresentation(text: L10n.text("标签页", table: .launcher, comment: "Result type"),
                                         color: .kTextLink, isAccented: true)
        case .clipboard:
            return TypeLabelPresentation(text: L10n.text("剪贴板", table: .launcher, comment: "Result type"),
                                         color: .kTextSubtle, isAccented: false)
        case .keyword:
            return TypeLabelPresentation(text: L10n.text("命令", table: .launcher, comment: "Result type"),
                                         color: .kTextSubtle, isAccented: false)
        case .calculator:
            return TypeLabelPresentation(text: L10n.text("计算", table: .launcher, comment: "Result type"),
                                         color: .kTextSubtle, isAccented: false)
        case .conversion:
            return TypeLabelPresentation(text: L10n.text("单位换算", table: .launcher, comment: "Result type"),
                                         color: .kTextSubtle, isAccented: false)
        case .currency:
            return TypeLabelPresentation(text: L10n.text("汇率", table: .launcher, comment: "Result type"),
                                         color: .kTextSubtle, isAccented: false)
        case .timeZone:
            return TypeLabelPresentation(text: L10n.text("时区", table: .launcher, comment: "Result type"),
                                         color: .kTextSubtle, isAccented: false)
        case .terminal:
            return TypeLabelPresentation(text: L10n.text("终端命令", table: .launcher, comment: "Result type"),
                                         color: .kWarning, isAccented: true)
        case .shortcut:
            return TypeLabelPresentation(text: L10n.text("快捷指令", table: .launcher, comment: "Result type"),
                                         color: .kTextSubtle, isAccented: false)
        case .askAI:
            return TypeLabelPresentation(text: "AI", color: .kTextAccentPurple, isAccented: true)
        }
    }

    private func systemActionPresentation(for text: String) -> TypeLabelPresentation {
        let enabledWord = L10n.text("已开启", table: .launcher, comment: "System action state")
        let connectedWord = L10n.text("已连接", table: .launcher, comment: "System action state")
        let playingWord = L10n.text("正在播放", table: .systemActions)
        let unavailableWord = L10n.text("不可用", table: .launcher, comment: "System action state")
        if text == enabledWord || text == playingWord || text.hasSuffix("· \(connectedWord)") || text == connectedWord {
            return TypeLabelPresentation(text: text, color: .kTextPositive, isAccented: true)
        }
        if text == unavailableWord {
            return TypeLabelPresentation(text: text, color: .kWarning, isAccented: true)
        }
        if text.contains("%") {
            return TypeLabelPresentation(text: text, color: .kTextLink, isAccented: true)
        }
        return TypeLabelPresentation(text: text, color: .kTextSubtle, isAccented: false)
    }

    @ViewBuilder private var icon: some View {
        if category == .browser {
            browserIcon
        } else if isAIExtensionResult {
            aiExtensionIcon
        } else if let sample {
            ColorRowSwatch(color: sample.previewColor)
        } else if result.target.kind == "calculator-history" {
            LauncherFunctionIcon(kind: .calculatorHistory)
        } else if result.target.kind == "quick-action" {
            LauncherFunctionIcon(kind: .quickAction(QuickAction.Preset(rawValue: result.target.identifier)))
        } else if result.target.kind.hasPrefix("plugin-") {
            LauncherFunctionIcon(kind: pluginIcon ?? .plugin)
        } else if result.target.kind == "window-command",
                  let cmd = WindowTilingCatalog.command(rawValue: result.target.identifier) {
            LauncherFunctionIcon(kind: .windowTiling(cmd))
        } else if result.target.kind == "snippet" {
            LauncherFunctionIcon(kind: .snippets)
        } else if result.target.kind == "window-room-capture" {
            LauncherFunctionIcon(kind: .windowRoomCapture)
        } else if result.target.kind == "window-room" {
            LauncherFunctionIcon(kind: .windowRoom(windowRoomIconSymbol ?? WindowRoom.defaultIconSymbol))
        } else if result.target.kind == "system-action",
                  let action = SystemActionCatalog.action(rawValue: result.target.identifier) {
            LauncherFunctionIcon(kind: .systemAction(action))
        } else if result.target.kind == SystemSettingsLauncherDomain.resultKind,
                  let pane = SystemSettingCatalog.pane(rawValue: result.target.identifier) {
            LauncherSystemArtwork.systemSetting(pane)
        } else if result.target.kind == SettingsPageCommands.resultKind {
            LauncherFunctionIcon(kind: .settingsPage(result.target.identifier))
        } else if result.target.kind == "search-command" {
            LauncherFunctionIcon(kind: .searchCommand(result.target.identifier))
        } else if result.target.kind == LauncherModel.fileSearchKind {
            LauncherFunctionIcon(kind: .files)
        } else if result.target.kind == "application-menu-permission" {
            LauncherFunctionIcon(kind: .menuItems)
        } else if result.target.kind == "application-window", let applicationIconPath, !applicationIconPath.isEmpty {
            systemIcon(fallback: .windows)
        } else if QuitAskyCommand.isResult(result) {
            LauncherFunctionIcon(kind: .quit)
        } else {
            sourceIcon
        }
    }

    @ViewBuilder private var sourceIcon: some View {
        switch result.launcherRowSource {
        case .app, .file:
            systemIcon(fallback: result.source == .file ? .files : .applications,
                       isApplication: result.launcherRowSource == .app)
        case .shortcut:
            systemIcon(fallback: .shortcuts)
        case .contact:
            if let contact = result.contact {
                ContactAvatar(title: result.title, thumbnail: contact.thumbnailImageData)
            } else {
                LauncherFunctionIcon(kind: .searchCommand("contacts"))
            }
        case .chromeTab:
            LauncherFunctionIcon(kind: .tabs)
        case .terminal:
            systemIcon(fallback: .applications)
        case .currency:
            if let flag = CurrencyPresentation.flag(for: result.target.identifier) {
                Text(flag).font(.system(size: LauncherLayout.rowIconSize))
                    .accessibilityLabel(CurrencyPresentation.name(for: result.target.identifier))
            } else {
                LauncherFunctionIcon(kind: .currency)
            }
        case .timeZone:
            LauncherFunctionIcon(kind: .timeZone)
        case .link:
            LauncherFunctionIcon(kind: .link)
        case .calculator:
            LauncherFunctionIcon(kind: .calculator)
        case .conversion:
            LauncherFunctionIcon(kind: .conversion)
        case .askAI:
            LauncherFunctionIcon(kind: .ai)
        case .bookmark, .keyword:
            if isQuicklinkResult {
                if let quicklink {
                    QuicklinkArtwork(item: quicklink)
                } else {
                    LauncherFunctionIcon(kind: .quickLinks)
                }
            } else if result.source == .keyword, let keyword, CommandIcon.Brand(rawValue: keyword) != nil {
                CommandIcon(keyword: keyword)
            } else if result.target.kind == "launcher-alias", case .runShortcut = result.primaryAction {
                systemIcon(fallback: .shortcuts)
            } else if result.target.kind == "bookmark-search" {
                LauncherFunctionIcon(kind: .bookmark)
            } else if case .openURL = result.primaryAction {
                systemIcon(fallback: result.source == .bookmark ? .bookmark : .link)
            } else {
                LauncherFunctionIcon(kind: result.source == .bookmark ? .bookmark : .link)
            }
        case .browserHistory:
            LauncherFunctionIcon(kind: .browserHistory)
        case .clipboard:
            LauncherFunctionIcon(kind: .clipboard)
        }
    }

    @ViewBuilder private var aiExtensionIcon: some View {
        if aiExtensionBundleID != nil {
            systemIcon(fallback: .ai)
        } else {
            switch result.target.identifier {
            case "source:snippets":
                LauncherFunctionIcon(kind: .snippetAsk)
            case "source:chrome":
                LauncherFunctionIcon(kind: .bookmark)
            case "source:clipboard":
                LauncherFunctionIcon(kind: .clipboard)
            case "source:quicklinks":
                LauncherFunctionIcon(kind: .ai)
            case "source:windowManagement":
                LauncherFunctionIcon(kind: .windowManagement)
            case "source:systemActions":
                LauncherFunctionIcon(kind: .systemActions)
            case "source:askySettings":
                LauncherFunctionIcon(kind: .calculator)
            case "source:shortcuts":
                LauncherFunctionIcon(kind: .shortcuts)
            default:
                if result.target.identifier.hasPrefix("plugin:") {
                    LauncherFunctionIcon(kind: pluginIcon ?? .plugin)
                } else {
                    LauncherFunctionIcon(kind: .ai)
                }
            }
        }
    }

    @ViewBuilder private func systemIcon(fallback: LauncherFunctionIcon.Kind, isApplication: Bool = true) -> some View {
        if let icon = presentation?.icon {
            if isApplication {
                LauncherApplicationIcon(image: icon)
            } else {
                Image(nsImage: icon).resizable().scaledToFit()
            }
        } else {
            LauncherFunctionIcon(kind: fallback)
        }
    }
}

/// Caps a single child's width to `maxWidth` without expanding shorter content to fill `maxWidth`.
private struct CappedWidthLayout: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let cappedWidth = proposal.width.map { min($0, maxWidth) } ?? maxWidth
        return subview.sizeThatFits(ProposedViewSize(width: cappedWidth, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let cappedWidth = min(bounds.width, maxWidth)
        subview.place(
            at: CGPoint(x: bounds.maxX, y: bounds.midY),
            anchor: .trailing,
            proposal: ProposedViewSize(width: cappedWidth, height: bounds.height)
        )
    }
}

struct SnippetPreviewCard: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.text("片段预览", table: .launcher, comment: "Snippet preview header"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ThemeColor.kTextSubtlest)
            AskyScrollView {
                Text(text.isEmpty ? " " : text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(ThemeColor.kText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 84)
        .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, LauncherLayout.listHorizontalPadding)
        .padding(.bottom, 6)
    }
}

struct TerminalOutputView: View {
    let session: TerminalSession
    let stop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("> \(session.command)").font(.system(.body, design: .monospaced)).lineLimit(1)
                Spacer()
                if let code = session.exitCode {
                    Text(L10n.format("退出码 %@", String(code))).textStyle(.secondary)
                        .foregroundStyle(code == 0 ? ThemeColor.kTextPositive : ThemeColor.kTextNegative)
                } else {
                    Button(L10n.text("停止"), action: stop)
                }
            }
            .frame(height: 26)
            .contentShape(Rectangle())
            .zIndex(1)
            LauncherScrollView(headerHeight: 32, continuousText: true) {
                Text(session.output.isEmpty ? " " : session.output)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 260)
            if let spilled = session.spilled {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([spilled])
                } label: {
                    Text(L10n.format("完整输出已保存：%@", spilled.lastPathComponent))
                        .fileNameLineLimit(1)
                }
                .buttonStyle(.link)
            }
        }
        .padding(12)
    }
}

struct QuicklinkArtwork: View {
    let item: Quicklink

    var body: some View {
        LauncherFunctionIcon(kind: .quicklinkIcon(item.iconSymbol))
    }
}

/// Scope artwork follows the same cache-only draw / background-load path as result rows.
struct LauncherSystemArtwork: View {
    let request: LauncherArtworkRequest
    let fallback: LauncherFunctionIcon.Kind
    var isApplicationRow = false
    @Environment(\.launcherCommandIconScale) private var commandScale
    @State private var loadedRequest: LauncherArtworkRequest?
    @State private var image: NSImage?

    static func systemSetting(_ pane: SystemSettingPane) -> Self {
        Self(request: .systemSetting(pane.id), fallback: .systemSetting(pane))
    }

    var body: some View {
        let warm = ToolService.cachedLauncherPresentation(for: request)?.icon
        let icon = warm ?? (loadedRequest == request ? image : nil)
        Group {
            if let icon, case .systemSetting = request {
                // macOS artwork already includes the inset around the colored tile.
                Image(nsImage: icon).renderingMode(.original).resizable().scaledToFit()
                    .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
                    .scaleEffect(commandScale)
            } else if let icon, isApplicationRow {
                LauncherApplicationIcon(image: icon)
            } else if let icon {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                LauncherFunctionIcon(kind: fallback)
            }
        }
        .task(id: request) {
            let value = await ToolService.loadLauncherPresentation(for: request)
            guard !Task.isCancelled else { return }
            image = value?.icon
            loadedRequest = request
        }
    }
}

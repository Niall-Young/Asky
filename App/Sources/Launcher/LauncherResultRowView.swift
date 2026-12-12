import AppKit
import Contracts
import DirectActions
import SwiftUI
import Theme
import ToolService

/// Currency and timezone conversions use the same row geometry and selection as search results,
/// with the converted value right-aligned in place of the type label.
struct ConversionResultRow: View {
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
        if result.source == .currency {
            for entry in model.currencyConversions {
                guard case .converted(let value, _, _, _, let query) = entry, query.to == id else { continue }
                return Content(title: CurrencyPresentation.name(for: id), detail: id,
                               value: LauncherModel.currencyAmountText(value, groupingSeparator: model.useNumberGroupingSeparator))
            }
        } else if let endpoint = model.timeZoneConversions.first(where: { $0.target.identifier == id })?.target {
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
            // Time zones read as plain text rows; only currencies carry a flag.
            if result.source == .currency {
                icon.frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(content.title)
                    .font(.system(size: 14))
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
                if let detail = content.detail {
                    Text(detail)
                        .font(.system(size: 12))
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
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .lineLimit(1)
                }
                Text(content.value)
                    .font(.system(size: 14, weight: .medium))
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

    @ViewBuilder private var icon: some View {
        if let flag = CurrencyPresentation.flag(for: result.target.identifier) {
            Text(flag).font(.system(size: 20)).accessibilityHidden(true)
        } else {
            LauncherFunctionIcon(kind: .conversion)
        }
    }
}

struct MenuSectionHeader: View {
    let title: String
    let applicationPath: String?

    private var symbol: String {
        switch title.components(separatedBy: " › ").first?.lowercased() {
        case "编辑", "編輯", "edit": "pencil"
        case "文件", "檔案", "file": "folder"
        case "显示", "顯示方式", "视图", "view": "eye"
        case "窗口", "視窗", "window": "macwindow"
        case "书签", "書籤", "bookmarks": "bookmark"
        case "帮助", "輔助說明", "help": "info.circle"
        default: "line.2.horizontal"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let applicationPath, !applicationPath.isEmpty {
                    LauncherSystemArtwork(request: .file(path: applicationPath), fallback: .menuItems)
                } else {
                    Image(mingCute: symbol, size: 16)
                }
            }
            .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
            .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
                .help(title)
            Rectangle().fill(ThemeColor.kBorder).frame(height: 1)
        }
        .foregroundStyle(ThemeColor.kTextSubtle)
        .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
        .frame(height: LauncherLayout.sectionHeaderHeight)
        .accessibilityAddTraits(.isHeader)
    }
}

struct MenuItemResultRow: View {
    let title: String
    let menuPath: String
    let showsPath: Bool
    let shortcutBadge: String?
    let selected: Bool

    // Prefer standard macOS bindings so localized commands share the same glyph.
    static func symbol(title: String, path: String, shortcut: String?) -> String {
        switch shortcut {
        case "⌘,": return "gearshape"
        case "⌘Q": return "power"
        case "⌘Z": return "arrow.uturn.backward"
        case "⇧⌘Z": return "arrow.uturn.forward"
        case "⌘X": return "scissors"
        case "⌘C": return "doc.on.doc"
        case "⌘V", "⌥⇧⌘V": return "doc.on.clipboard"
        case "⌘F": return "magnifyingglass"
        case "⌘N": return "plus"
        case "⌘O": return "folder"
        case "⌘W": return "xmark"
        case "⌃⌘F": return "arrow.up.left.and.arrow.down.right"
        default: break
        }

        let name = title.lowercased()
        if name.hasPrefix("关于") || name.hasPrefix("關於") || name.hasPrefix("about ") { return "info.circle" }
        if path.hasSuffix("移动与调整大小") || path.hasSuffix("Move & Resize") || path.hasSuffix("移動與調整大小") {
            let position: WindowTilingCommandID? = switch name {
            case "左侧", "左側", "left": .leftHalf
            case "右侧", "右側", "right": .rightHalf
            case "顶部", "頂部", "top": .topHalf
            case "底部", "bottom": .bottomHalf
            case "左上", "top left": .topLeftQuarter
            case "右上", "top right": .topRightQuarter
            case "左下", "bottom left": .bottomLeftQuarter
            case "右下", "bottom right": .bottomRightQuarter
            default: nil
            }
            if let position { return WindowTilingCatalog.command(position).sfSymbol }
        }
        return "command"
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(mingCute: Self.symbol(title: title, path: menuPath, shortcut: shortcutBadge), size: 18)
                .foregroundStyle(ThemeColor.kTextSubtle)
                .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
                .accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.system(size: 14))
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                if showsPath, !menuPath.isEmpty {
                    Text(menuPath)
                        .font(.system(size: 12))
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

struct ResultRow: View {
    let result: SearchResult
    let selected: Bool
    let keyword: String?
    var shortcutBadge: String? = nil
    var terminalApplication = LauncherTerminalApplication.system
    var applicationIconPath: String?
    var quicklink: Quicklink? = nil
    var windowRoomIconSymbol: String? = nil
    @State private var loaded: Loaded?

    private var isQuicklinkResult: Bool {
        quicklink != nil || LauncherModel.isQuicklinkKind(result.target.kind)
    }

    private var isMenuPermissionResult: Bool {
        result.target.kind == "application-menu-permission"
    }

    private struct Loaded {
        let request: LauncherArtworkRequest
        let presentation: LauncherRowPresentation
    }

    private var artworkRequest: LauncherArtworkRequest? {
        if result.target.kind.hasPrefix("plugin-") || result.target.kind == "search-command" || result.target.kind == "window-command" || result.target.kind == "window-room" || result.target.kind == "window-room-capture" || ["snippet", "snippet-create"].contains(result.target.kind) || result.target.kind == "quick-action" || result.target.kind == "system-action" || result.target.kind == "application-menu-permission" || QuitAskyCommand.isResult(result) { return nil }
        if let quicklink {
            if let appPath = quicklink.normalizedApplicationPath {
                return .file(path: appPath)
            }
            if quicklink.targetKind == .localPath, let resolved = try? quicklink.resolve().get() {
                return .file(path: resolved.displayTarget)
            }
            if quicklink.targetKind == .deeplink, let resolved = try? quicklink.resolve().get() {
                return .browser(resolved.url)
            }
            return nil
        }
        if result.target.kind == "application-window", let applicationIconPath, !applicationIconPath.isEmpty {
            return .file(path: applicationIconPath)
        }
        switch result.source {
        case .app: return .file(path: result.target.identifier)
        case .file: return .file(path: result.target.identifier, includeType: true)
        case .shortcut: return .application(bundleID: "com.apple.shortcuts")
        case .terminal: return .application(bundleID: terminalApplication.rawValue)
        case .bookmark, .keyword:
            if result.source == .keyword, let keyword, CommandIcon.Brand(rawValue: keyword) != nil { return nil }
            if result.target.kind == "launcher-alias", result.primaryAction == .open {
                return .file(path: result.target.identifier)
            }
            if result.target.kind == "launcher-alias", case .runShortcut = result.primaryAction {
                return .application(bundleID: "com.apple.shortcuts")
            }
            if result.target.kind == "bookmark-search" { return nil }
            if case .openURL(let url) = result.primaryAction { return .browser(url) }
            return nil
        default: return nil
        }
    }

    private var presentation: LauncherRowPresentation? {
        guard let request = artworkRequest else { return nil }
        if let loaded, loaded.request == request { return loaded.presentation }
        return ToolService.cachedLauncherPresentation(for: request)
    }

    var body: some View {
        HStack(spacing: 12) {
            icon.frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
            HStack(alignment: keyword == nil ? .firstTextBaseline : .center, spacing: 8) {
                Text(isQuicklinkResult || isMenuPermissionResult || keyword == nil || ["snippet", "snippet-create"].contains(result.target.kind) ? result.title : result.title.components(separatedBy: "：").first ?? result.title)
                    .font(.system(size: 14)).lineLimit(1)
                    .truncationMode((result.source == .file || result.target.kind == "window-room") ? .middle : .tail)
                    .foregroundStyle(ThemeColor.kText)
                    .layoutPriority(1)
                if let keyword, result.target.kind != "quicklink-expanded" {
                    LauncherKeyCapTag(text: keyword)
                        .fixedSize()
                }
                if (isQuicklinkResult || isMenuPermissionResult), !result.subtitle.isEmpty {
                    Text(result.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(result.subtitle)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                if let shortcutBadge, !shortcutBadge.isEmpty {
                    LauncherActionKeyCap(value: shortcutBadge)
                        .fixedSize()
                }
                CappedWidthLayout(maxWidth: 160) {
                    Text(typeLabel)
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .layoutPriority(2)
        }
        .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
        .frame(height: LauncherLayout.rowHeight)
        .background(selected ? AnyShapeStyle(ThemeColor.kBackgroundSelected) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
        .contentShape(RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
        .task(id: artworkRequest) {
            guard let request = artworkRequest else { loaded = nil; return }
            let value = await ToolService.loadLauncherPresentation(for: request)
            guard !Task.isCancelled, let value else { return }
            loaded = Loaded(request: request, presentation: value)
        }
    }

    private var typeLabel: String {
        if isQuicklinkResult { return L10n.text("快速链接", table: .launcher, comment: "Result type") }
        if result.target.kind == "plugin-result", !result.subtitle.isEmpty { return result.subtitle }
        if result.target.kind.hasPrefix("plugin-") { return L10n.text("插件", table: .plugins) }
        if result.target.kind == "window-command" {
            return L10n.text("窗口分屏", table: .launcher, comment: "Result type")
        }
        if ["snippet", "snippet-create"].contains(result.target.kind) {
            return L10n.text("文本片段", table: .launcher, comment: "Result type")
        }
        if result.target.kind == "window-room" {
            return result.subtitle.isEmpty
                ? L10n.text("窗口场景")
                : result.subtitle
        }
        if result.target.kind == "window-room-capture" {
            return L10n.text("窗口场景")
        }
        if result.target.kind == "quick-action" { return result.subtitle }
        if result.target.kind == "system-action" {
            return result.subtitle.isEmpty
                ? L10n.text("系统动作", table: .launcher, comment: "Result type")
                : result.subtitle
        }
        if result.target.kind == "application-menu-permission" {
            return L10n.text("系统权限", table: .launcher, comment: "Result type")
        }
        if result.target.kind == "application-window" {
            return L10n.text("窗口", table: .launcher, comment: "Result type")
        }
        let key: String
        switch result.source {
        case .app: key = "应用"
        case .file:
            return presentation?.fileType
                ?? L10n.text("文件", table: .launcher, comment: "Result type")
        case .link: key = "链接"
        case .bookmark: key = "书签"
        case .chromeTab: key = "标签页"
        case .clipboard: key = "剪贴板"
        case .keyword: key = "命令"
        case .calculator: key = "计算"
        case .conversion: key = "单位换算"
        case .currency: key = "汇率"
        case .timeZone: key = "时区"
        case .terminal: key = "终端命令"
        case .shortcut: key = "快捷指令"
        case .askAI: return "AI"
        }
        return L10n.text(key, table: .launcher, comment: "Result type")
    }

    @ViewBuilder private var icon: some View {
        if result.target.kind == "quick-action" {
            LauncherFunctionIcon(kind: .quickAction(QuickAction.Preset(rawValue: result.target.identifier)))
        } else if result.target.kind.hasPrefix("plugin-") {
            LauncherFunctionIcon(kind: .plugin)
        } else if result.target.kind == "window-command",
                  let cmd = WindowTilingCatalog.command(rawValue: result.target.identifier) {
            LauncherFunctionIcon(kind: .windowTiling(cmd.sfSymbol))
        } else if ["snippet", "snippet-create"].contains(result.target.kind) {
            LauncherFunctionIcon(kind: .snippets)
        } else if result.target.kind == "window-room" || result.target.kind == "window-room-capture" {
            LauncherFunctionIcon(kind: .windowTiling(windowRoomIconSymbol ?? WindowRoom.defaultIconSymbol))
        } else if result.target.kind == "system-action",
                  let action = SystemActionCatalog.action(rawValue: result.target.identifier) {
            LauncherFunctionIcon(kind: .systemAction(action.sfSymbol, action.group))
        } else if result.target.kind == "search-command" {
            LauncherFunctionIcon(kind: .searchCommand(result.target.identifier))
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
        switch result.source {
        case .app, .file:
            systemIcon(fallback: result.source == .file ? .files : .applications)
        case .shortcut:
            systemIcon(fallback: .shortcuts)
        case .chromeTab:
            LauncherFunctionIcon(kind: .tabs)
        case .terminal:
            CommandIcon(terminalIcon: presentation?.icon)
        case .currency:
            if let flag = CurrencyPresentation.flag(for: result.target.identifier) {
                Text(flag).font(.system(size: LauncherLayout.rowIconSize))
                    .accessibilityLabel(CurrencyPresentation.name(for: result.target.identifier))
            } else {
                LauncherFunctionIcon(kind: .conversion)
            }
        case .timeZone:
            LauncherFunctionIcon(kind: .conversion)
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
                if artworkRequest != nil {
                    systemIcon(fallback: quicklink?.targetKind == .localPath ? .files : .quickLinks)
                } else {
                    LauncherFunctionIcon(kind: quicklink?.targetKind == .localPath ? .files : .quickLinks)
                }
            } else if result.source == .keyword, let keyword, CommandIcon.Brand(rawValue: keyword) != nil {
                CommandIcon(keyword: keyword)
            } else if result.target.kind == "launcher-alias", result.primaryAction == .open {
                systemIcon(fallback: .applications)
            } else if result.target.kind == "launcher-alias", case .runShortcut = result.primaryAction {
                systemIcon(fallback: .shortcuts)
            } else if result.target.kind == "window-command",
                      let cmd = WindowTilingCatalog.command(rawValue: result.target.identifier) {
                LauncherFunctionIcon(kind: .windowTiling(cmd.sfSymbol))
            } else if ["snippet", "snippet-create"].contains(result.target.kind) {
                LauncherFunctionIcon(kind: .snippets)
            } else if result.target.kind == "window-room" || result.target.kind == "window-room-capture" {
                LauncherFunctionIcon(kind: .windowTiling(windowRoomIconSymbol ?? WindowRoom.defaultIconSymbol))
            } else if result.target.kind == "system-action",
                      let action = SystemActionCatalog.action(rawValue: result.target.identifier) {
                LauncherFunctionIcon(kind: .systemAction(action.sfSymbol, action.group))
            } else if result.target.kind == "search-command" {
                LauncherFunctionIcon(kind: .searchCommand(result.target.identifier))
            } else if result.target.kind == "bookmark-search" {
                LauncherFunctionIcon(kind: .bookmark)
            } else if case .openURL = result.primaryAction {
                systemIcon(fallback: result.source == .bookmark ? .bookmark : .link)
            } else {
                LauncherFunctionIcon(kind: result.source == .bookmark ? .bookmark : .link)
            }
        default:
            LauncherFunctionIcon(kind: .clipboardText)
        }
    }

    @ViewBuilder private func systemIcon(fallback: LauncherFunctionIcon.Kind) -> some View {
        if let icon = presentation?.icon {
            Image(nsImage: icon).resizable().scaledToFit()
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
            ScrollView {
                Text(text.isEmpty ? " " : text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(ThemeColor.kText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 84)
        .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, LauncherLayout.listHorizontalPadding + 4)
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
            ScrollView {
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

/// Scope artwork follows the same cache-only draw / background-load path as result rows.
struct LauncherSystemArtwork: View {
    let request: LauncherArtworkRequest
    let fallback: LauncherFunctionIcon.Kind
    @State private var loadedRequest: LauncherArtworkRequest?
    @State private var image: NSImage?

    var body: some View {
        let warm = ToolService.cachedLauncherPresentation(for: request)?.icon
        let icon = warm ?? (loadedRequest == request ? image : nil)
        Group {
            if let icon {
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

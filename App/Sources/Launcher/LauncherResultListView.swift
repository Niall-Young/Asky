import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

// Keep hover state below the list's section building and per-row metadata lookups.
protocol HoverableLauncherRow: View {
    var hovered: Bool { get set }
}

extension ResultRow: HoverableLauncherRow {}
extension AnswerPairView: HoverableLauncherRow {}
extension TimeZoneResultRow: HoverableLauncherRow {}
extension MenuItemResultRow: HoverableLauncherRow {}

extension HoverableLauncherRow {
    func trackingHover(enabled: Bool) -> some View {
        LauncherRowHover(row: self, enabled: enabled)
    }
}

private struct LauncherRowHover<Row: HoverableLauncherRow>: View {
    let row: Row
    let enabled: Bool
    @State private var inside = false

    var body: some View {
        var content = row
        content.hovered = enabled && inside
        return content.contentShape(Rectangle())
            .onHover { inside = enabled && $0 }
            .onChange(of: enabled) { _, enabled in if !enabled { inside = false } }
    }
}

struct LauncherResultListView: View {
    @Bindable var model: LauncherModel
    let maxHeight: CGFloat
    @State private var pointerSelection: Int?
    @Environment(\.launcherSelectionMotion) private var selectionMotion
    private var hoverEnabled: Bool {
        !model.isActionsMenuPresented && !model.isAppMenuPresented &&
            !model.typeMenu.isPresented && !model.tagMenu.isPresented
    }

    private var visibleResults: [SearchResult] {
        model.results
    }

    private enum Row: Identifiable {
        case header(id: String, title: String)
        case result(index: Int, value: SearchResult)

        var id: String {
            switch self {
            case .header(let id, _): id
            case .result(_, let value): value.id
            }
        }
    }

    /// Flatten sections so even an unrealized row has a scroll target in the lazy stack.
    private var rows: [Row] {
        let visible = Array(model.results.enumerated())
        if let first = visible.first, model.hasAnswerCard || first.element.source == .askAI {
            var rows: [Row] = [.result(index: first.offset, value: first.element)]
            if visible.count > 1 {
                rows.append(.header(id: "answer-commands", title: L10n.text("搜索指令")))
                rows += visible.dropFirst().map { .result(index: $0.offset, value: $0.element) }
            }
            return rows
        }
        if model.isMenuSearchBrowsing {
            var flattened: [Row] = []
            var previous: SearchResult?
            // Only merge adjacent paths. A submenu can interrupt its parent menu.
            for (index, result) in visible {
                if let title = Self.menuHeader(for: result, after: previous) {
                    flattened.append(.header(id: "menu-section:\(result.id)", title: title))
                }
                flattened.append(.result(index: index, value: result))
                previous = result
            }
            return flattened
        }
        guard let sections = model.groupedResultSections else {
            return visible.map { .result(index: $0.offset, value: $0.element) }
        }
        return sections.groups.flatMap { group -> [Row] in
            let header = Row.header(id: "section:\(group.title)", title: group.title)
            return (sections.showsHeaders ? [header] : []) + group.indices.map {
                .result(index: $0, value: visible[$0].element)
            }
        }
    }

    private var snippetPreviewHeight: CGFloat {
        model.selectedSnippetPreview == nil ? 0 : 96
    }
    private var footerHeight: CGFloat {
        LauncherLayout.actionBarHeight + snippetPreviewHeight
    }
    private var bottomPadding: CGFloat { LauncherLayout.listBottomPadding + footerHeight }

    var body: some View {
        Group {
            if model.usesSplitResultLayout, !visibleResults.isEmpty {
                splitBody
            } else {
                singleColumnBody
            }
        }
    }

    private var splitBody: some View {
        let showsRecent = model.filter == .files && model.folderScope == nil
            && model.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let header = showsRecent ? L10n.text("最近项目", table: .launcher)
            : (model.filter == .quickLinks ? L10n.text("快速链接") : nil)
        let results = visibleResults
        let startsWithInitial = results.first?.contact?.browseSection != nil
        return DSLauncherListDetail(footerHeight: footerHeight) {
            ScrollViewReader { proxy in
                LauncherScrollView(footerHeight: footerHeight, origin: "launcher-results-origin") {
                    DSLauncherCommandList {
                        if let header { DSLauncherSectionHeader(title: header) }
                        ForEach(Array(results.enumerated()), id: \.element.id) { i, r in
                            if model.filter == .windowManagement,
                               let title = windowSection(r, after: i > 0 ? results[i - 1] : nil) {
                                DSLauncherSectionHeader(title: title, isFirst: i == 0)
                            }
                            if let initial = r.contact?.browseSection,
                               i == 0 || results[i - 1].contact?.browseSection != initial {
                                DSLauncherSectionHeader(title: initial, isFirst: i == 0 && header == nil)
                            }
                            ResultRow(
                                result: r,
                                selected: i == model.selection,
                                keyword: model.keyword(for: r),
                                commandTag: model.commandTag(for: r),
                                pluginIcon: model.pluginResultIcon(r),
                                shortcutBadge: model.windowCommandShortcutLabel(for: r),
                                terminalApplication: model.terminalApplication,
                                applicationIconPath: model.windowApplicationPath(for: r),
                                quicklink: model.quicklink(for: r),
                                windowRoomIconSymbol: model.windowRoomIconSymbol(for: r),
                                sample: model.colorEntry(for: r)?.color,
                                compact: true
                            ).trackingHover(enabled: hoverEnabled)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if model.selection != i {
                                    pointerSelection = i
                                    model.selection = i
                                }
                            }
                            .simultaneousGesture(
                                TapGesture(count: 2).onEnded {
                                    if model.selection != i {
                                        pointerSelection = i
                                        model.selection = i
                                    }
                                    model.submit(.executeSelection)
                                }
                            )
                            .overlay { rowActions(for: r, at: i) }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(r.launcherRowAccessibilityLabel)
                            .accessibilityAddTraits(i == model.selection ? [.isSelected, .isButton] : [.isButton])
                            .accessibilityAction {
                                model.selection = i
                                model.submit(.executeSelection)
                            }
                            .id(r.id)
                        }
                    }
                    .padding(.horizontal, LauncherLayout.listHorizontalPadding)
                    .padding(.top, header == nil && !startsWithInitial ? LauncherLayout.listTopPadding : 0)
                    .padding(.bottom, bottomPadding)
                }
                .onChange(of: model.query) { _, _ in
                    pointerSelection = nil
                    proxy.scrollTo("launcher-results-origin", anchor: .top)
                }
                .onChange(of: model.inputText) { _, _ in
                    pointerSelection = nil
                    proxy.scrollTo("launcher-results-origin", anchor: .top)
                }
                .onChange(of: model.selection) { _, s in
                    // Clicking a visible row selects it in place so a double-click target never shifts.
                    let fromPointer = pointerSelection == s
                    pointerSelection = nil
                    if fromPointer || selectionMotion != nil { return }
                    guard model.results.indices.contains(s) else { return }
                    if s == 0 { proxy.scrollTo("launcher-results-origin", anchor: .top) }
                    else { proxy.scrollTo(model.results[s].id, anchor: .center) }
                }
            }
        } detail: {
            if let selected = model.selectedSplitResult {
                LauncherResultDetailView(model: model, result: selected)
                    // Keep the display mounted so its placement can interpolate between commands.
                    .id(selectionMotion != nil && model.filter == .windowManagement ? "tiling" : selected.id)
                    .padding(.bottom, footerHeight)
            }
        }
        .overlay(alignment: .bottom) {
            LauncherActionBar(model: model)
        }
        .frame(height: max(0, maxHeight))
    }

    private func windowSection(_ result: SearchResult, after previous: SearchResult?) -> String? {
        guard model.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if let command = WindowTilingCatalog.command(rawValue: result.target.identifier) {
            if let previous, WindowTilingCatalog.command(rawValue: previous.target.identifier)?.group == command.group { return nil }
            return L10n.text(command.group.titleKey, table: .windowManagement)
        }
        return previous == nil ? L10n.text("多窗口场景") : nil
    }

    private func rowActions(for result: SearchResult, at index: Int) -> some View {
        LauncherSecondaryClick {
            guard !model.hasStaleResults, model.results.indices.contains(index),
                  model.results[index].id == result.id else { return }
            if model.selection != index {
                pointerSelection = index
                model.selection = index
            }
            model.openActionsMenu(fromRow: true)
        }
    }

    private var rowCategory: ResultRow.Category {
        if model.isBookmarkScope || model.isTabScope || model.isBrowserHistoryScope { return .browser }
        if model.filter == .shortcuts { return .command }
        return .standard
    }

    @ViewBuilder
    private var singleColumnBody: some View {
        let rows = self.rows
        let lastRowID = rows.last?.id
        let isRootEmptyQuery = !model.hasScope && model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let showsPendingHeader = isRootEmptyQuery && !model.app.confirmations.queue.isEmpty
        let firstHeaderID = showsPendingHeader || model.visibleNowPlaying != nil ? nil : rows.first?.id
        let startsWithHeader: Bool = if case .header = rows.first { true } else { false }
        let topPadding: CGFloat = (showsPendingHeader || startsWithHeader) ? 0 : LauncherLayout.listTopPadding
        ScrollViewReader { proxy in
            LauncherScrollView(footerHeight: footerHeight,
                               fadeEnd: model.isMenuSearch || model.hasAnswerCard ? 0.8 : ScrollEdgeFade.footerClearFraction,
                               origin: "launcher-results-origin") {
                DSLauncherCommandList {
                    if isRootEmptyQuery {
                        LauncherPendingConfirmationsSection(model: model)
                    }
                    if let nowPlaying = model.visibleNowPlaying {
                        NowPlayingLauncherCard(model: model, snapshot: nowPlaying)
                            .padding(.top, topPadding == 0 ? LauncherLayout.listTopPadding : 0)
                            .padding(.bottom, 6)
                    }
                    ForEach(rows) { row in
                        switch row {
                        case .header(_, let title):
                            DSLauncherSectionHeader(title: title, isFirst: row.id == firstHeaderID)
                        case .result(let i, let r):
                            Group {
                                if i == 0, model.hasAnswerCard {
                                    AnswerPairView(model: model, selected: i == model.selection).trackingHover(enabled: hoverEnabled)
                                } else if r.source == .timeZone {
                                    TimeZoneResultRow(model: model, result: r, selected: i == model.selection).trackingHover(enabled: hoverEnabled)
                                } else if r.target.kind == "application-menu-item" {
                                    MenuItemResultRow(
                                        applicationPath: model.menuSearchApplicationPath,
                                        title: r.title,
                                        menuPath: r.subtitle,
                                        showsPath: !model.isMenuSearchBrowsing,
                                        shortcutBadge: model.menuItemShortcutLabel(for: r),
                                        selected: i == model.selection
                                    ).trackingHover(enabled: hoverEnabled)
                                } else {
                                    ResultRow(result: r, selected: i == model.selection, keyword: model.keyword(for: r),
                                              commandTag: model.commandTag(for: r),
                                              pluginIcon: model.pluginResultIcon(r),
                                              shortcutBadge: model.windowCommandShortcutLabel(for: r),
                                              terminalApplication: model.terminalApplication,
                                              applicationIconPath: model.windowApplicationPath(for: r),
                                              quicklink: model.quicklink(for: r),
                                              windowRoomIconSymbol: model.windowRoomIconSymbol(for: r),
                                              category: rowCategory,
                                              historyGrant: model.historyGrant(for: r),
                                              alias: model.configuredAlias(for: r)).trackingHover(enabled: hoverEnabled)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if model.selection != i {
                                    pointerSelection = i
                                    model.selection = i
                                }
                            }
                            .simultaneousGesture(
                                TapGesture(count: 2).onEnded {
                                    if model.selection != i {
                                        pointerSelection = i
                                        model.selection = i
                                    }
                                    model.submit(.executeSelection)
                                }
                            )
                            .overlay { rowActions(for: r, at: i) }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(i == 0 && model.hasAnswerCard ? model.answerCardLabel : r.launcherRowAccessibilityLabel)
                            .accessibilityAddTraits(i == model.selection ? [.isSelected, .isButton] : [.isButton])
                            .accessibilityAction {
                                model.selection = i
                                model.submit(.executeSelection)
                            }
                            .padding(.bottom, r.id == lastRowID ? bottomPadding : 0)
                            .id(r.id)
                        }
                    }
                }
                .padding(.top, topPadding)
                .padding(.horizontal, LauncherLayout.listHorizontalPadding)
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 0) {
                    if let preview = model.selectedSnippetPreview {
                        SnippetPreviewCard(text: preview)
                    }
                    LauncherActionBar(model: model)
                }
            }
            .frame(height: max(0, maxHeight))
            .onChange(of: model.query) { _, _ in
                pointerSelection = nil
                proxy.scrollTo("launcher-results-origin", anchor: .top)
            }
            .onChange(of: model.selection) { _, s in
                // Clicking a visible row selects it in place so a double-click target never shifts.
                let fromPointer = pointerSelection == s
                pointerSelection = nil
                if fromPointer || selectionMotion != nil { return }
                guard model.results.indices.contains(s) else { return }
                if s == 0 { proxy.scrollTo("launcher-results-origin", anchor: .top) }
                else { proxy.scrollTo(model.results[s].id, anchor: .center) }
            }
        }
    }

    static func menuHeader(for result: SearchResult, after previous: SearchResult?) -> String? {
        guard result.target.kind == "application-menu-item", !result.subtitle.isEmpty,
              result.subtitle != previous?.subtitle else { return nil }
        return result.subtitle
    }
}

/// Preserve the first occurrence of each section and the rank within it.
/// Indices still address the original results for selection, scrolling and execution.
@MainActor
struct LauncherResultSections {
    private(set) var groups: [(title: String, indices: [Int])] = []
    let showsHeaders: Bool

    init(_ results: [SearchResult], sectionOverrides: [String: String] = [:]) {
        var positions: [String: Int] = [:]
        var nonAISections = Set<String>()
        for (index, result) in results.enumerated() {
            let title = sectionOverrides[result.id] ?? Self.section(for: result, at: index, in: results)
            if result.source != .askAI { nonAISections.insert(title) }
            if let position = positions[title] {
                groups[position].indices.append(index)
            } else {
                positions[title] = groups.count
                groups.append((title, [index]))
            }
        }
        showsHeaders = nonAISections.count > 1
    }

    static func section(for result: SearchResult, at index: Int, in allResults: [SearchResult]) -> String {
        if result.target.kind == AICapabilitiesLauncherDomain.targetKind {
            if let anchorIdx = AICapabilitiesLauncherDomain.anchorIndex(for: result.target.identifier, in: allResults),
               anchorIdx < index {
                return baseSection(for: allResults[anchorIdx])
            }
            return L10n.text("AI 扩展", table: .launcher)
        }
        return baseSection(for: result)
    }

    private static func baseSection(for result: SearchResult) -> String {
        if result.target.kind.hasPrefix("plugin-") { return L10n.text("插件", table: .plugins) }
        if QuitAskyCommand.isResult(result) { return title(.app) }
        if result.target.kind == "search-command", BuiltInSearchFeature.owner(of: result.target.identifier) == .colorPicker { return L10n.text("取色") }
        if result.target.kind == "search-command", BuiltInSearchFeature.owner(of: result.target.identifier) == .screenshot { return L10n.text("截图") }
        if result.target.kind == "window-command" {
            return L10n.text("窗口分屏")
        }
        if result.target.kind == "search-command", ContactsCommand(rawValue: result.target.identifier) != nil {
            return L10n.text("联系人", table: .launcher)
        }
        if result.target.kind == "snippet" ||
            (result.target.kind == "search-command" && SnippetCommand(rawValue: result.target.identifier) != nil) {
            return L10n.text("文本片段")
        }
        if result.target.kind == "system-action" {
            return L10n.text("系统动作", table: .launcher, comment: "Result type")
        }
        if result.target.kind == SystemSettingsLauncherDomain.resultKind {
            return L10n.text("系统设置", table: .systemSettings)
        }
        if result.target.kind == SettingsPageCommands.resultKind {
            return SettingsPageCommands.groupTitle
        }
        if result.target.kind == "window-room" || result.target.kind == "window-room-capture" {
            return L10n.text("窗口场景")
        }
        if result.target.kind == "search-command", ["windowPreviousDisplay", "windowNextDisplay"].contains(result.target.identifier) {
            return L10n.text("窗口")
        }
        if result.target.kind == "application-menu-item" || result.target.kind == "application-menu-permission" {
            return L10n.text("应用菜单", table: .launcher)
        }
        if ["search-command", "tab-search", LauncherModel.bookmarkSearchKind, LauncherModel.browserHistorySearchKind, LauncherModel.fileSearchKind].contains(result.target.kind) {
            return L10n.text("搜索指令")
        }
        if ["keyword-match", "quicklink-keyword-match", "launcher-alias"].contains(result.target.kind) { return L10n.text("别名匹配") }
        if ["quicklink", "quicklink-expanded"].contains(result.target.kind) { return L10n.text("快速链接") }
        switch result.source {
        case .app, .link, .bookmark: return title(.app)
        default: return title(result.source)
        }
    }

    private static func title(_ source: SearchSource) -> String {
        switch source {
        case .app: L10n.text("APP 应用")
        case .file: L10n.text("文件文档")
        case .link: L10n.text("链接")
        case .bookmark: L10n.text("书签")
        case .browserHistory: L10n.text("浏览器历史记录", table: .launcher)
        case .chromeTab: L10n.text("标签页", table: .launcher)
        case .contact: L10n.text("联系人", table: .launcher)
        case .shortcut: L10n.text("快捷指令")
        case .keyword: L10n.text("默认搜索")
        case .askAI: "AI"
        case .calculator, .conversion, .currency, .timeZone: L10n.text("计算与换算")
        case .terminal: L10n.text("终端命令")
        case .clipboard: L10n.text("剪贴板")
        }
    }
}

private struct NowPlayingLauncherCard: View {
    @Bindable var model: LauncherModel
    let snapshot: NowPlayingSnapshot
    @State private var hoveredButton: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var stateLabel: String {
        snapshot.isPlaying
            ? L10n.text("正在播放", table: .systemActions)
            : L10n.text("已暂停", table: .systemActions)
    }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.activateNowPlayingApp()
            } label: {
                HStack(spacing: 10) {
                    if let bundleID = snapshot.bundleIdentifier {
                        LauncherSystemArtwork(request: .application(bundleID: bundleID), fallback: .nowPlaying)
                            .frame(width: 28, height: 28)
                    } else {
                        LauncherFunctionIcon(kind: .nowPlaying)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(snapshot.title)
                            .font(LauncherTypography.rowTitleMedium)
                            .foregroundStyle(ThemeColor.kText)
                            .lineLimit(1)
                        HStack(spacing: 8) {
                            if let artist = snapshot.artist, !artist.isEmpty {
                                Text(artist).foregroundStyle(ThemeColor.kTextSubtle)
                            }
                            Text(snapshot.appName)
                            Spacer(minLength: 0)
                            Text(stateLabel).foregroundStyle(ThemeColor.kText).fixedSize()
                        }
                        .font(LauncherTypography.rowSubtitle)
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)

            HStack(spacing: 4) {
                transportButton(
                    id: "prev",
                    symbol: "arrow.left.to.line",
                    help: L10n.text("上一首", table: .systemActions)
                ) {
                    model.performNowPlayingTransport(.previousTrack)
                }
                transportButton(
                    id: "toggle",
                    symbol: snapshot.isPlaying ? "stop.fill" : "music.note",
                    help: L10n.text("播放与暂停", table: .systemActions)
                ) {
                    model.performNowPlayingTransport(.playPause)
                }
                transportButton(
                    id: "next",
                    symbol: "arrow.right.to.line",
                    help: L10n.text("下一首", table: .systemActions)
                ) {
                    model.performNowPlayingTransport(.nextTrack)
                }
            }
        }
        .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(ThemeColor.kBackgroundNeutral)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(ThemeColor.kBorder.opacity(0.6), lineWidth: 0.5)
        )
        .accessibilityIdentifier("launcher-now-playing-card")
    }

    private func transportButton(
        id: String,
        symbol: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(mingCute: symbol, size: 14)
                .resizable()
                .scaledToFit()
                .frame(width: 14, height: 14)
                .foregroundStyle(ThemeColor.kText)
                .frame(width: 28, height: 28)
                .background(
                    hoveredButton == id ? AnyShapeStyle(ThemeColor.kInteractionHover) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.pressScale)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hoveredButton == id)
        .onHover { inside in
            if inside { hoveredButton = id }
            else if hoveredButton == id { hoveredButton = nil }
        }
        .help(help)
    }
}

import AppKit
import Contracts
import DirectActions
import Router
import Search
import SwiftUI
import Theme
import ToolService

/// Shortcut names with a 60s TTL and pre-normalized fuzzy candidates (the `shortcuts` CLI is slow to spawn).
final class ShortcutsProvider: SearchProvider, @unchecked Sendable {
    let source = SearchSource.shortcut
    private let lock = NSLock()
    private var entries: [(name: String, prepared: FuzzyMatch.PreparedCandidate)]?
    private var loadedAt: ContinuousClock.Instant?
    private var hiddenNames: Set<String> = []
    private var generation: UInt64 = 0
    private let loadNames: @Sendable () async -> [String]

    init(loadNames: @escaping @Sendable () async -> [String] = { await ToolService.listLauncherShortcuts() }) {
        self.loadNames = loadNames
    }

    func setHiddenNames(_ names: Set<String>) {
        lock.withLock { hiddenNames = names }
    }

    @discardableResult
    func replaceNames(_ names: [String], ifCurrent revision: UInt64? = nil) -> [(name: String, prepared: FuzzyMatch.PreparedCandidate)] {
        var seen = Set<String>()
        let prepared = names.filter { seen.insert($0).inserted }.map { ($0, FuzzyMatch.PreparedCandidate($0)) }
        return lock.withLock {
            if let revision, generation != revision || Task.isCancelled { return entries ?? [] }
            generation &+= 1
            entries = prepared
            loadedAt = .now
            return prepared
        }
    }

    private static let ttl: Duration = .seconds(60)

    func invalidate() {
        lock.withLock {
            generation &+= 1
            entries = nil
            loadedAt = nil
        }
    }

    /// Pure in-memory search when shortcuts are already cached and within TTL; never spawns `shortcuts`.
    func searchCached(_ query: String, limit: Int) -> [SearchResult]? {
        let normalizedQuery = FuzzyMatch.normalize(query)
        guard limit > 0 else { return [] }
        let cached = lock.withLock { () -> [(name: String, prepared: FuzzyMatch.PreparedCandidate)]? in
            guard let entries, let loadedAt, loadedAt.duration(to: .now) < Self.ttl else { return nil }
            return entries
        }
        guard let cached else { return nil }
        return rank(cached, query: query, normalizedQuery: normalizedQuery, limit: limit)
    }

    func search(_ query: String, limit: Int) async -> [SearchResult] {
        let normalizedQuery = FuzzyMatch.normalize(query)
        guard limit > 0 else { return [] }
        let (revision, cached) = lock.withLock {
            (generation, loadedAt.map { $0.duration(to: .now) < Self.ttl } == true ? entries : nil)
        }
        var all = cached
        if all == nil {
            let names = await loadNames()
            // A cancelled CLI call returns an empty list. Never cache it over newer results.
            guard !Task.isCancelled else { return [] }
            all = replaceNames(names, ifCurrent: revision)
        }
        return rank(all ?? [], query: query, normalizedQuery: normalizedQuery, limit: limit)
    }

    private func rank(_ entries: [(name: String, prepared: FuzzyMatch.PreparedCandidate)],
                      query: String, normalizedQuery: String, limit: Int) -> [SearchResult] {
        let pinyinQuery = PinyinMatcher.normalizeQuery(query)
        let hidden = lock.withLock { hiddenNames }
        return entries.compactMap { entry -> SearchResult? in
            guard !hidden.contains(entry.name) else { return nil }
            guard let s = normalizedQuery.isEmpty ? 1.0 : FuzzyMatch.score(normalizedQuery: normalizedQuery, pinyinQuery: pinyinQuery, in: entry.prepared) else { return nil }
            return SearchResult(source: .shortcut, target: TargetRef(kind: "shortcut", identifier: entry.name), title: entry.name,
                                subtitle: L10n.text("快捷指令"), actions: [.runShortcut(name: entry.name)], score: s * 0.9)
        }.sorted { $0.score > $1.score }.prefix(limit).map { $0 }
    }
}

enum LauncherFilter: String, CaseIterable, Identifiable {
    case all, applications, files, contacts, quickLinks, shortcuts, calculator, conversion, currency, calculatorHistory, colorHistory, windows, windowManagement, snippets, systemActions, systemSettings, plugins, menuItems
    case scriptSearch = "script-search"
    case scriptHistory = "script-history"
    case notepadSearch = "notepad-search"
    static let commands: [(String, String, String)] = [
        ("windows", "搜索窗口", "sw"),
        ("windowManagement", "窗口分屏与场景", "wm"),
        ("menuItems", "搜索应用菜单", "menu"),
        SnippetCommand.search.entry,
        ("script-search", "搜索快捷脚本", "scr"),
        ("script-history", "脚本运行历史", "scrh"),
        NotepadCommand.search.entry,
        ("systemActions", "系统动作", "sa"),
        ("systemSettings", "系统设置", "ss"),
        ("plugins", "搜索插件", ""),
        ("calculator", "计算", "math"),
        ("conversion", "单位换算", "unit"),
        ("currency", "汇率", "fx"),
        ("colorHistory", "搜索取色历史", "coh"),
        ("calculatorHistory", "计算与换算历史", "calc"),
        ("files", "搜索文件", "file"),
        ContactsCommand.search.entry,
        ("applications", "搜索应用", "app"),
        ("quickLinks", "搜索快速链接", "ql"),
        ("shortcuts", "搜索快捷指令", "sc")
    ]
    init?(commandID: String) {
        guard commandID != "all", let value = Self(rawValue: commandID) else { return nil }
        self = value
    }
    var id: String { rawValue }
    /// All sources stay compact; choosing a category requests a larger searchable list.
    static let categoryLimit = 200
    var providerLimit: Int { self == .all ? 8 : Self.categoryLimit }
    var displayLimit: Int { self == .all ? 40 : Self.categoryLimit }
    var title: String {
        switch self {
        case .windows: "窗口"
        case .windowManagement: "窗口分屏与场景"
        case .menuItems: "应用菜单"
        case .snippets: "文本片段"
        case .scriptSearch: "搜索快捷脚本"
        case .scriptHistory: "脚本运行历史"
        case .notepadSearch: "搜索笔记"
        case .systemActions: "系统动作"
        case .systemSettings: "系统设置"
        case .plugins: "插件"
        case .calculator: "计算"
        case .conversion: "单位换算"
        case .currency: "汇率"
        case .colorHistory: "取色历史"
        case .calculatorHistory: "计算与换算历史"
        case .all: "全部"
        case .contacts: "联系人"
        case .applications: "应用"
        case .files: "文件"
        case .quickLinks: "快速链接"
        case .shortcuts: "快捷指令"
        }
    }
    func includes(_ source: SearchSource) -> Bool {
        switch self {
        case .windows: source == .app
        case .windowManagement: source == .keyword
        case .menuItems: source == .keyword
        case .snippets, .scriptSearch, .scriptHistory, .colorHistory, .notepadSearch: source == .keyword
        case .systemActions: source == .keyword
        case .systemSettings: source == .keyword
        case .plugins: source == .keyword
        case .calculator, .calculatorHistory: source == .calculator
        case .conversion: source == .conversion
        case .currency: source == .currency
        case .all: true
        case .contacts: source == .contact
        case .applications: source == .app
        case .files: source == .file
        case .quickLinks: source == .keyword
        case .shortcuts: source == .shortcut
        }
    }
}

struct TerminalSession: Identifiable {
    let id = UUID()
    let command: String
    var output = ""
    var exitCode: Int32?
    var spilled: URL?
}

/// Selection backgrounds and floating controls sit closer to the edge than text and icons.
enum GlassWindowLayout {
    static let edgeInset: CGFloat = 8
    static let contentInset: CGFloat = 16
}

enum LauncherLayout {
    // Keep empty and populated fields aligned to the populated search layout.
    static let topInsetFraction: CGFloat = 0.13
    static let bottomClearance: CGFloat = 24
    static let inputHeight = DSLauncherSizing.search
    static let inputFontSize = DSLauncherType.search.size
    static let secondaryHeaderHeight: CGFloat = 52
    static let toolbarWidth = WindowMetrics.launcherWidth
    static let iconSpacing = DSLauncherSizing.iconGap
    static let searchIconSize = DSLauncherSizing.icon
    static let shellCornerRadius = DSRadius.launcherWindow
    // Compact, single-line results with balanced hierarchy for title, inline metadata and command tags.
    static let answerCardHeight = DSLauncherSizing.answer
    static let rowHeight = DSLauncherSizing.row
    static let rowIconSize = DSLauncherSizing.icon
    static let expandedHeight = DSLauncherSizing.expanded

    static func expandedHeight(forVisibleHeight height: CGFloat) -> CGFloat {
        let available = floor(height * (1 - topInsetFraction) - bottomClearance)
        return min(expandedHeight, max(inputHeight, available))
    }

    static let sectionHeaderHeight = DSLauncherSizing.section
    static let rowSpacing = DSLauncherSizing.rowSpacing
    static let listHorizontalPadding = DSLauncherSizing.rowHighlightOuterInset
    static let actionBarHeight = DSLauncherSizing.footer
    static let searchableActionsMenuWidth: CGFloat = 350
    static let searchableActionsMenuMaxHeight: CGFloat = 280
    static let listTopPadding = GlassWindowLayout.edgeInset
    static let listBottomPadding = GlassWindowLayout.edgeInset
    static let rowHorizontalPadding = DSLauncherSizing.rowInnerHorizontalPadding
    static let rowCornerRadius = DSRadius.launcherRow
}

/// Shared typography scale across Launcher results, command tags, section headers and action chrome.
enum LauncherTypography {
    static let rowTitleSize = DSLauncherType.title.size
    static let rowSubtitleSize = DSLauncherType.subtitle.size
    static let rowTagSize = rowSubtitleSize
    static let rowAccessorySize = rowSubtitleSize
    static let sectionHeaderSize = DSLauncherType.section.size
    static let actionBarSize: CGFloat = 13

    static let rowTitle = Font.system(size: rowTitleSize)
    static let rowTitleMedium = Font.system(size: rowTitleSize, weight: .medium)
    static let rowSubtitle = Font.system(size: rowSubtitleSize)
    static let rowTag = Font.system(size: rowTagSize, weight: .medium)
    static let rowAccessory = Font.system(size: rowAccessorySize)
    static let sectionHeader = Font.system(size: sectionHeaderSize, weight: .medium)
    static let actionBarTitle = Font.system(size: actionBarSize, weight: .medium)
}

/// Transient surfaces outside the single launcher shell.
struct LauncherChrome: Equatable {
    var toast: StatusToast?
}

/// Only the shell/header survive hiding. A new session mounts fresh result content.
@MainActor @Observable
final class LauncherPresentationState {
    var isPresented = false
    var sessionID = UUID()
    var maxShellHeight = LauncherLayout.expandedHeight
    var isClipboard = false
    var hasExpanded = false
    var statusHeight: CGFloat = 0
}

/// Feature-domain plugin contract for `LauncherModel`.
/// New launcher domains implement this protocol in their own `LauncherModel+<Domain>.swift` file
/// and register once in `LauncherModel.domainHandlers`.
@MainActor
protocol LauncherDomainHandler {
    /// Contributes direct results during root search (`filter == .all`).
    func rootSearchResults(for trimmedQuery: String, pinyinQuery: [UInt8]?, in model: LauncherModel) -> [SearchResult]

    /// Handles executing a `SearchResult` belonging to this domain. Returns `true` if handled.
    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool

    /// Returns the primary action bar item for a `SearchResult` belonging to this domain.
    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction?

    /// Returns the secondary actions menu items for a `SearchResult` belonging to this domain.
    func secondaryActions(for result: SearchResult, in model: LauncherModel) -> [LauncherAction]?

    /// Performs a domain-specific `LauncherAction`. Returns `true` if handled.
    func performLauncherAction(_ action: LauncherAction, for result: SearchResult?, in model: LauncherModel) -> Bool
}

extension LauncherDomainHandler {
    func rootSearchResults(for trimmedQuery: String, pinyinQuery: [UInt8]?, in model: LauncherModel) -> [SearchResult] {
        []
    }

    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool {
        false
    }

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        nil
    }

    func secondaryActions(for result: SearchResult, in model: LauncherModel) -> [LauncherAction]? {
        nil
    }

    func performLauncherAction(_ action: LauncherAction, for result: SearchResult?, in model: LauncherModel) -> Bool {
        false
    }
}

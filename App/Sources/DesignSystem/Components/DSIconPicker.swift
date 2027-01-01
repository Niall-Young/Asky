import AppKit
import SwiftUI

/// Readable names for every icon an Asky picker can offer. Rows show `name`; search also
/// matches the Chinese aliases and English synonyms collected in `keywords`.
enum DSIconCatalog {
    struct Entry {
        let symbol: String
        let name: String
        let keywords: String
    }

    /// Covers every symbol the Quicklink and Window Room pickers offer. Keep the order of a
    /// picker's own catalog: callers pass `symbols` and this table only supplies the labels.
    static let entries: [Entry] = [
        Entry(symbol: "link", name: "Link", keywords: "链接 网址 url"),
        Entry(symbol: "globe", name: "Globe", keywords: "地球 浏览器 网页 web browser"),
        Entry(symbol: "magnifyingglass", name: "Search", keywords: "搜索 放大镜 查找 find"),
        Entry(symbol: "bookmark", name: "Bookmark", keywords: "书签 收藏"),
        Entry(symbol: "star", name: "Star", keywords: "星标 星星 收藏 favorite"),
        Entry(symbol: "bolt", name: "Bolt", keywords: "闪电 快捷 快速 flash zap"),
        Entry(symbol: "folder", name: "Folder", keywords: "文件夹 目录 directory"),
        Entry(symbol: "doc.text", name: "Document", keywords: "文档 文本 文件 document text file"),
        Entry(symbol: "book", name: "Book", keywords: "书籍 阅读 read"),
        Entry(symbol: "calendar", name: "Calendar", keywords: "日历 日期 date"),
        Entry(symbol: "map", name: "Map", keywords: "地图 位置 location"),
        Entry(symbol: "pin", name: "Pin", keywords: "图钉 固定 置顶"),
        Entry(symbol: "terminal", name: "Terminal", keywords: "终端 命令行 shell console"),
        Entry(symbol: "chevron.left.forwardslash.chevron.right", name: "Code",
              keywords: "代码 开发 编程 developer"),
        Entry(symbol: "square.grid.2x2", name: "Grid", keywords: "网格 宫格 磁贴"),
        Entry(symbol: "rectangle.3.group", name: "Layout", keywords: "布局 分屏 排列"),
        Entry(symbol: "macwindow.on.rectangle", name: "Window", keywords: "窗口 还原 恢复 restore"),
        Entry(symbol: "tray.full", name: "Inbox", keywords: "收件箱 托盘 tray"),
        Entry(symbol: "bubble.left.and.bubble.right", name: "Chat", keywords: "聊天 对话 消息 message"),
        Entry(symbol: "video", name: "Video", keywords: "视频 影片 movie"),
        Entry(symbol: "music.note", name: "Music", keywords: "音乐 音符 song"),
        Entry(symbol: "photo", name: "Photo", keywords: "图片 照片 image picture"),
        Entry(symbol: "paintbrush", name: "Paint", keywords: "画笔 绘画 颜色 brush"),
        Entry(symbol: "sparkles", name: "Sparkles", keywords: "星光 智能 魔法 magic ai"),
    ]

    private static let bySymbol: [String: Entry] = Dictionary(
        entries.map { ($0.symbol, $0) }, uniquingKeysWith: { first, _ in first }
    )

    static func entry(for symbol: String) -> Entry? { bySymbol[symbol] }

    static func name(for symbol: String) -> String {
        entry(for: symbol)?.name ?? fallbackName(symbol)
    }

    static func keywords(for symbol: String) -> String {
        entry(for: symbol)?.keywords ?? symbol
    }

    /// An unregistered symbol still gets a readable row instead of a raw SF Symbol key.
    private static func fallbackName(_ symbol: String) -> String {
        let words = symbol
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return symbol }
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// The menu row renders the glyph at the shared option icon size, tinted by the row.
    static func image(for symbol: String) -> NSImage? {
        guard MingCute.hasSymbol(symbol) else { return nil }
        return MingCute.image(symbol, size: SettingsChoiceLayout.iconSize)
    }
}

enum DSIconPickerStyle {
    /// Settings form field: the shared input chrome, including the keyboard focus ring.
    case field
    /// Frameless trigger for hosts that already own an accessory frame.
    case plain
}

/// Compact icon trigger plus an anchored, searchable list of named icons.
///
/// The trigger keeps the shared `Select` contract: it stays in place while the menu is open,
/// flips its chevron, and joins the form's Tab / Shift+Tab focus ring. The menu pins a search
/// field on top, filters by icon name, Chinese alias and keyword, and navigates with
/// `↑` / `↓` / `↩` / `Esc` through the shared choice menu.
struct DSIconPicker: View {
    let title: String
    let symbols: [String]
    @Binding var selection: String
    var style: DSIconPickerStyle = .field
    var variant: DSFieldVariant = .settings
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    private var options: [(String, String)] {
        symbols.map { ($0, DSIconCatalog.name(for: $0)) }
    }

    private var images: [String: NSImage] {
        Dictionary(uniqueKeysWithValues: symbols.compactMap { symbol in
            DSIconCatalog.image(for: symbol).map { (symbol, $0) }
        })
    }

    private var keywords: [String: String] {
        Dictionary(uniqueKeysWithValues: symbols.map { ($0, DSIconCatalog.keywords(for: $0)) })
    }

    /// A saved symbol outside the catalog still resolves to a drawable glyph.
    private var resolved: String {
        if MingCute.hasSymbol(selection) { return selection }
        return symbols.first(where: MingCute.hasSymbol) ?? "rectangle"
    }

    var body: some View {
        SettingsChoice(selection: $selection, options: options, images: images,
                       searchable: true, searchPlaceholder: L10n.text("搜索…"),
                       searchKeywords: keywords, triggerSize: .compact,
                       presentation: .anchoredSelect, customTrigger: { expanded, focused in
            AnyView(trigger(expanded: expanded, focused: focused))
        })
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
        .help(title)
    }

    @ViewBuilder private func trigger(expanded: Bool, focused: Bool) -> some View {
        let label = HStack(spacing: DSSpacing.xs) {
            Image(mingCute: resolved, size: DSSizing.glyph)
            SelectChevron(expanded: expanded, size: DSSizing.glyph, slot: DSSizing.compactIcon)
                .foregroundStyle(DSColor.Icon.secondary)
        }
        .foregroundStyle(DSColor.Text.primary)

        switch style {
        case .field:
            label
                .frame(width: DSSizing.formInputHeight, height: DSSizing.formInputHeight)
                .fieldChrome(variant, focused: focused, hovered: hovered && enabled)
                .contentShape(DSRadius.shape(DSRadius.md))
        case .plain:
            label
                .frame(height: DSSizing.inlineInputHeight)
                .contentShape(Rectangle())
        }
    }
}

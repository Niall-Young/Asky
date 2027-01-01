import AppKit
import SwiftUI
import ToolService

enum DSIconCatalog {
    struct Entry {
        let symbol: String
        let glyph: String
        let key: String
        let keywords: String
    }

    /// Covers every symbol the Quicklink and Window Room pickers offer. Keep the order of a
    /// picker's own catalog: callers pass `symbols` and this table only supplies the labels.
    static let entries: [Entry] = [
        Entry(symbol: "link", glyph: "picker-link", key: "iconPicker.link", keywords: "Link 链接 网址 url"),
        Entry(symbol: "globe", glyph: "picker-globe", key: "iconPicker.globe", keywords: "Globe 地球 浏览器 网页 web browser"),
        Entry(symbol: "magnifyingglass", glyph: "picker-search", key: "iconPicker.search", keywords: "Search 搜索 放大镜 查找 find"),
        Entry(symbol: "bookmark", glyph: "picker-bookmark", key: "iconPicker.bookmark", keywords: "Bookmark 书签 收藏"),
        Entry(symbol: "star", glyph: "picker-star", key: "iconPicker.star", keywords: "Star 星标 星星 收藏 favorite"),
        Entry(symbol: "bolt", glyph: "picker-bolt", key: "iconPicker.bolt", keywords: "Bolt 闪电 快捷 快速 flash zap"),
        Entry(symbol: "folder", glyph: "picker-folder", key: "iconPicker.folder", keywords: "Folder 文件夹 目录 directory"),
        Entry(symbol: "doc.text", glyph: "picker-document", key: "iconPicker.document", keywords: "Document 文档 文本 文件 text file"),
        Entry(symbol: "book", glyph: "picker-book", key: "iconPicker.book", keywords: "Book 书籍 阅读 read"),
        Entry(symbol: "calendar", glyph: "picker-calendar", key: "iconPicker.calendar", keywords: "Calendar 日历 日期 date"),
        Entry(symbol: "map", glyph: "picker-map", key: "iconPicker.map", keywords: "Map 地图 位置 location"),
        Entry(symbol: "pin", glyph: "picker-pin", key: "iconPicker.pin", keywords: "Pin 图钉 固定 置顶"),
        Entry(symbol: "terminal", glyph: "picker-terminal", key: "iconPicker.terminal", keywords: "Terminal 终端 命令行 shell console"),
        Entry(symbol: "chevron.left.forwardslash.chevron.right", glyph: "picker-code", key: "iconPicker.code", keywords: "Code 代码 开发 编程 developer"),
        Entry(symbol: "square.grid.2x2", glyph: "picker-grid", key: "iconPicker.grid", keywords: "Grid 网格 宫格 磁贴"),
        Entry(symbol: "rectangle.3.group", glyph: "picker-layout", key: "iconPicker.layout", keywords: "Layout 布局 分屏 排列"),
        Entry(symbol: "macwindow.on.rectangle", glyph: "picker-window", key: "iconPicker.window", keywords: "Window 窗口 多窗 还原 恢复 restore windows"),
        Entry(symbol: "tray.full", glyph: "picker-inbox", key: "iconPicker.inbox", keywords: "Inbox 收件箱 托盘 tray"),
        Entry(symbol: "bubble.left.and.bubble.right", glyph: "picker-chat", key: "iconPicker.chat", keywords: "Chat 聊天 对话 消息 message"),
        Entry(symbol: "video", glyph: "picker-video", key: "iconPicker.video", keywords: "Video 视频 影片 movie"),
        Entry(symbol: "music.note", glyph: "picker-music", key: "iconPicker.music", keywords: "Music 音乐 音符 song"),
        Entry(symbol: "photo", glyph: "picker-photo", key: "iconPicker.photo", keywords: "Photo 图片 照片 image picture"),
        Entry(symbol: "paintbrush", glyph: "picker-paint", key: "iconPicker.paint", keywords: "Paint 画笔 绘画 设计 颜色 brush design"),
        Entry(symbol: "sparkles", glyph: "picker-sparkles", key: "iconPicker.sparkles", keywords: "Sparkles 星光 智能 魔法 magic ai assistant"),
        Entry(symbol: "picker-note", glyph: "picker-note", key: "iconPicker.note", keywords: "Note 笔记 便签 memo write"),
        Entry(symbol: "picker-mail", glyph: "picker-mail", key: "iconPicker.mail", keywords: "Mail 邮件 邮箱 email envelope"),
        Entry(symbol: "picker-cloud", glyph: "picker-cloud", key: "iconPicker.cloud", keywords: "Cloud 云盘 云存储 drive storage"),
        Entry(symbol: "picker-workspace", glyph: "picker-workspace", key: "iconPicker.workspace", keywords: "Workspace 工作台 办公 briefcase work desktop"),
        Entry(symbol: "picker-split", glyph: "picker-split", key: "iconPicker.split", keywords: "Split view 分屏 并排 split screen panes"),
        Entry(symbol: "picker-idea", glyph: "picker-idea", key: "iconPicker.idea", keywords: "Idea 灵感 灯泡 inspiration bulb"),
    ]

    private static let bySymbol: [String: Entry] = Dictionary(
        entries.map { ($0.symbol, $0) }, uniquingKeysWith: { first, _ in first }
    )

    static func entry(for symbol: String) -> Entry? { bySymbol[symbol] }

    // The app updates AppleLanguages before the main bundle changes on relaunch.
    static func bundle(for language: ApplicationLanguage) -> Bundle {
        guard language != .system, let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return .main }
        return bundle
    }

    static func name(for symbol: String) -> String {
        name(for: symbol, bundle: .main)
    }

    static func name(for symbol: String, bundle: Bundle) -> String {
        L10n.text(entry(for: symbol)?.key ?? "图标", bundle: bundle)
    }

    static func keywords(for symbol: String) -> String {
        entry(for: symbol)?.keywords ?? symbol
    }

    // Persist the original IDs. Only user-selected icons use these optical variants.
    static func glyph(for symbol: String) -> String {
        entry(for: symbol)?.glyph ?? symbol
    }

    /// The menu row renders the glyph at the shared option icon size, tinted by the row.
    static func image(for symbol: String) -> NSImage? {
        let symbol = glyph(for: symbol)
        guard MingCute.hasSymbol(symbol) else { return nil }
        return MingCute.image(symbol, size: SettingsChoiceLayout.iconSize)
    }
}

/// Both editors keep their native text focus bindings inside one field surface.
struct DSIconField<Editor: View>: View {
    @Environment(\.settingsInputHeight) private var fieldHeight
    let variant: DSFieldVariant
    let focused: Bool
    let picker: DSIconPicker
    @ViewBuilder let editor: Editor
    @Environment(\.displayScale) private var scale
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    var body: some View {
        HStack(spacing: DSSpacing.none) {
            editor.padding(.horizontal, DSSpacing.sm).clipped()
            DSColor.Border.subtle.frame(width: 1 / scale).padding(.vertical, DSSpacing.accessoryGap)
            picker
        }
        .frame(height: fieldHeight).dsGeometrySample("field")
        .clipShape(DSRadius.shape(DSRadius.md))
        .fieldChrome(variant, focused: focused, hovered: hovered && enabled)
        .onHover { hovered = $0 }
    }
}

struct DSIconPicker: View {
    @Environment(\.settingsInputHeight) private var fieldHeight
    let symbols: [String]
    @Binding var selection: String
    var language: ApplicationLanguage = .system
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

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
        let bundle = DSIconCatalog.bundle(for: language)
        let title = L10n.text("图标", bundle: bundle)
        let options = symbols.map { ($0, DSIconCatalog.name(for: $0, bundle: bundle)) }
        SettingsChoice(selection: $selection, options: options, images: images,
                       searchable: true, searchPlaceholder: L10n.text("搜索…", bundle: bundle),
                       searchKeywords: keywords, triggerSize: .compact, menuRows: AgentMenuLayout.rows,
                       presentation: .anchoredSelect, allowsNoSelection: true, customTrigger: { expanded, focused in
            AnyView(trigger(expanded: expanded, focused: focused))
        }, localizationBundle: bundle, isFieldAccessory: true)
        .id(language)
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
        .help(title)
    }

    private func trigger(expanded: Bool, focused: Bool) -> some View {
        let shape = DSRadius.shape(DSRadius.sm)
        return HStack(spacing: DSSpacing.xs) {
            Image(mingCute: DSIconCatalog.glyph(for: resolved), size: DSSizing.compactIcon)
            SelectChevron(expanded: expanded, size: DSSizing.glyph, slot: DSSizing.compactIcon)
                .foregroundStyle(DSColor.Icon.secondary)
        }
        .foregroundStyle(DSColor.Text.primary)
        .frame(width: DSSizing.iconPickerWidth, height: fieldHeight - DSSpacing.xs)
        .background((hovered || expanded) && enabled ? DSColor.Interaction.hover : DSColor.Border.none, in: shape)
        .overlay {
            if focused { shape.strokeBorder(DSColor.Border.focus, lineWidth: DSBorderWidth.focus) }
        }
        .padding(.horizontal, DSSpacing.xxs)
        .contentShape(Rectangle())
    }
}

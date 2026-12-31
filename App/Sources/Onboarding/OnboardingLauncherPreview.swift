import Contracts
import SwiftUI
import Theme
import ToolService

struct OnboardingLauncherPreview: View {
    enum Mode { case home, search, tiling, files, clipboard }
    let app: AppModel
    let mode: Mode
    var selection = 0
    var query = ""
    @Environment(\.colorScheme) private var scheme

    private var text: String {
        switch mode {
        case .home: ""
        case .search: query
        case .clipboard: L10n.text("剪贴板历史")
        case .tiling: L10n.text("窗口管理")
        case .files: L10n.text("评审", table: .onboarding)
        }
    }

    // A single shell stays mounted at its expanded height as results change.
    var body: some View {
        DSLauncherShell(height: DSLauncherSizing.expanded) {
            VStack(spacing: 0) {
                DSLauncherCommandBar {
                    if mode == .files || mode == .clipboard { Image(mingCute: "chevron.left", size: 16) }
                    else { DSLauncherMark() }
                } input: {
                    LauncherSearchField(text: .constant(text), fontSize: LauncherLayout.inputFontSize,
                        textColor: NSColor(ThemeColor.kText.color(for: scheme)),
                        placeholder: L10n.text("搜索或输入你的任务"),
                        placeholderColor: NSColor(ThemeColor.kTextSubtlest.color(for: scheme)),
                        backspaceOnEmpty: { false }, move: { _ in }, submit: { _ in },
                        automaticallyFocus: false, onCreate: { $0.isEditable = false; $0.isSelectable = false })
                } trailing: {
                    if mode == .search && !app.preferences.launcherHotKey.label.isEmpty {
                        DSKeycaps(shortcut: app.preferences.launcherHotKey.label)
                    }
                }
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: DSLauncherSizing.rowSpacing) {
                        DSLauncherSectionHeader(title: heading)
                        VStack(spacing: 0) { rows }
                            .id(mode)
                            .transition(.opacity.combined(with: .offset(y: 4)))
                            .background(alignment: .top) {
                                DSLauncherSelectionBackground(selected: true)
                                    .frame(height: DSLauncherSizing.row)
                                    .offset(y: CGFloat(selection) * DSLauncherSizing.row)
                            }
                    }
                    .frame(width: mode == .clipboard ? 192 : nil)
                    if mode == .clipboard {
                        clipboardPreview
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, DSLauncherSizing.rowHighlightOuterInset)
                .frame(maxHeight: .infinity, alignment: .top)
                .clipped()
                footer
            }
        }
        .onboardingPreviewWindow()
    }

    // An isolated clipboard palette uses the product's swatches, preview and color
    // conversions without reading the user's pasteboard or starting its observer.
    private static let palette = [
        ScreenColor(red: 108, green: 99, blue: 255), ScreenColor(red: 75, green: 153, blue: 255),
        ScreenColor(red: 36, green: 192, blue: 160), ScreenColor(red: 255, green: 171, blue: 91),
        ScreenColor(red: 255, green: 112, blue: 129), ScreenColor(red: 195, green: 105, blue: 211),
        ScreenColor(red: 55, green: 62, blue: 84), ScreenColor(red: 220, green: 225, blue: 238)
    ]

    private var clipboardPreview: some View {
        let sample = Self.palette[selection]
        return VStack(alignment: .leading, spacing: 12) {
            ColorPreviewCard(color: sample.previewColor, text: sample.formatted(.hex))
                .frame(height: 168)
            ForEach([ScreenColorFormat.rgb, .hsl], id: \.self) { format in
                DSLabel(sample.formatted(format)).launcherText(.subtitle)
                    .foregroundStyle(DSColor.Text.secondary)
            }
        }
        .frame(width: 220)
        .padding(.top, 24)
    }

    private var heading: String {
        switch mode {
        case .clipboard: L10n.text("颜色", table: .clipboard)
        case .home: L10n.text("常用推荐", table: .launcher)
        case .search: L10n.text("搜索指令")
        case .tiling: L10n.text("窗口管理")
        case .files: L10n.text("搜索文件")
        }
    }

    @ViewBuilder private var rows: some View {
        let preferences = app.preferences
        switch mode {
        case .home:
            command("clipboard", L10n.text("剪贴板历史"), preferences.clipboardHotKey)
            command("ai", L10n.text("AI 对话"), preferences.agentHotKey)
            command("notepad", L10n.text("记事本"), preferences.notepadHotKey)
            command("windows", L10n.text("搜索窗口"), preferences.windowSearchHotKey)
            command("files", L10n.text("搜索文件"), preferences.searchCommandHotKeys?["files"])
            command("calculator", L10n.text("计算"), preferences.searchCommandHotKeys?["calculator"])
            command("systemSettings", L10n.text("系统设置"), preferences.systemSettingsHotKey)
            command("applications", L10n.text("搜索应用"), preferences.searchCommandHotKeys?["applications"])
            command("bookmark", L10n.text("搜索书签"), preferences.searchCommandHotKeys?["bookmark"])
            command("contacts", L10n.text("搜索联系人"), preferences.searchCommandHotKeys?["contacts"])
        case .search:
            command("files", L10n.text("搜索文件"), preferences.searchCommandHotKeys?["files"])
            command("windows", L10n.text("搜索窗口"), preferences.windowSearchHotKey)
            command("applications", L10n.text("搜索应用"), preferences.searchCommandHotKeys?["applications"])
            command("bookmark", L10n.text("搜索书签"), preferences.searchCommandHotKeys?["bookmark"])
            command("shortcuts", L10n.text("搜索快捷指令"), preferences.searchCommandHotKeys?["shortcuts"])
            command("contacts", L10n.text("搜索联系人"), preferences.searchCommandHotKeys?["contacts"])
            command("browserHistory", L10n.text("搜索浏览器历史记录"), preferences.searchCommandHotKeys?["browserHistory"])
            command("menuItems", L10n.text("搜索应用菜单"), preferences.searchCommandHotKeys?["menuItems"])
            command("quickLinks", L10n.text("搜索快速链接"), preferences.searchCommandHotKeys?["quickLinks"])
            command("plugins", L10n.text("搜索插件"), preferences.searchCommandHotKeys?["plugins"])
        case .clipboard:
            ForEach(Self.palette, id: \.self) { sample in
                DSLauncherCommandRow(selected: false) {
                    HStack(spacing: DSLauncherSizing.iconGap) {
                        ColorRowSwatch(color: sample.previewColor)
                        DSLabel(sample.formatted(.hex)).launcherText(.title)
                        Spacer()
                    }
                }
            }
        case .tiling:
            ForEach(WindowTilingCommandID.allCases.prefix(8)) { id in
                let tile = WindowTilingCatalog.command(id)
                DSLauncherCommandRow(selected: false) {
                    HStack(spacing: DSLauncherSizing.iconGap) {
                        LauncherFunctionIcon(kind: .windowTiling(tile))
                        DSLabel(L10n.text(tile.titleKey, table: .windowManagement)).launcherText(.title)
                        Spacer()
                        if let shortcut = preferences.windowCommandHotKeys[id.rawValue] {
                            DSKeycaps(shortcut: shortcut.label)
                        }
                    }
                }
            }
        case .files:
            file(L10n.text("产品评审记录.md", table: .onboarding), folder: L10n.text("文稿", table: .onboarding))
            file(L10n.text("设计评审.pdf", table: .onboarding), folder: L10n.text("桌面", table: .onboarding))
        }
    }

    private func command(_ id: String, _ title: String, _ shortcut: LauncherActionShortcut?) -> some View {
        let result = SearchResult(source: .keyword, target: TargetRef(kind: "search-command", identifier: id),
                                  title: title, actions: [.open], score: 50)
        return ResultRow(result: result, selected: false, keyword: nil, commandTag: app.commandKeyword(id),
                         shortcutBadge: shortcut?.label, category: .command)
    }

    private func file(_ name: String, folder: String) -> some View {
        DSLauncherCommandRow(selected: false) {
            HStack(spacing: DSLauncherSizing.iconGap) {
                Image(mingCute: "doc.text", size: 18).frame(width: DSLauncherSizing.icon)
                DSLabel(name).launcherText(.title).lineLimit(1).truncationMode(.middle)
                Spacer()
                DSLabel(folder).launcherText(.subtitle).foregroundStyle(DSColor.Text.tertiary)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(mingCute: "line.2.horizontal", size: 20)
                .frame(width: DSLauncherSizing.action, height: DSLauncherSizing.action)
                .nativeGlassBackground(in: Circle())
            Spacer()
            LauncherActionLabel(title: "打开", shortcut: app.preferences.shortcut(.execute).label)
                .nativeGlassBackground(in: DSRadius.pill)
            LauncherActionLabel(title: "更多", shortcut: app.preferences.shortcut(.launcherMore).label)
                .nativeGlassBackground(in: DSRadius.pill)
        }
        .padding([.horizontal, .bottom], GlassWindowLayout.edgeInset)
        .frame(height: DSLauncherSizing.footer, alignment: .bottom)
    }
}

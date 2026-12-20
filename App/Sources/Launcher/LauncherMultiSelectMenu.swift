import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

enum LauncherFilterRow: Hashable {
    case allTags, allBrowsers
    case tag(String)
    case browser(SearchBrowser)

    var title: String {
        switch self {
        case .allTags: L10n.text("全部标签", table: .snippets)
        case .allBrowsers: L10n.text("全部浏览器", table: .launcher)
        case .tag(let tag): tag
        case .browser(let browser): browser.name
        }
    }

    var identifier: String {
        switch self {
        case .allTags: "snippet-tag-option-all"
        case .tag(let tag): "snippet-tag-option-" + tag
        case .allBrowsers: "history-browser-option-all"
        case .browser(let browser): "history-browser-option-" + browser.rawValue
        }
    }
}

extension LauncherModel {
    var showsMultiSelectFilter: Bool { showsSnippetTagFilter || isBrowserHistoryScope }

    var multiSelectLabel: String {
        isBrowserHistoryScope ? L10n.text("筛选浏览器", table: .launcher) : L10n.text("筛选标签", table: .snippets)
    }

    var multiSelectTitle: String {
        guard isBrowserHistoryScope else { return snippetTagFilterTitle }
        switch selectedHistoryBrowsers.count {
        case 0: return LauncherFilterRow.allBrowsers.title
        case 1: return selectedHistoryBrowsers.first?.name ?? ""
        default: return L10n.format("已选 %d 个浏览器", table: .launcher, comment: "History browser filter", selectedHistoryBrowsers.count)
        }
    }

    func toggleMultiSelectMenu() {
        guard showsMultiSelectFilter else { return }
        if multiSelectMenu.isPresented { multiSelectMenu.close(); return }
        closeActionsMenu()
        if isBrowserHistoryScope {
            let browsers = SearchBrowser.allCases.filter(availableHistoryBrowsers.contains)
            multiSelectMenu.open([.allBrowsers] + browsers.map(LauncherFilterRow.browser))
        } else {
            multiSelectMenu.open([.allTags] + snippetTags.map(LauncherFilterRow.tag))
        }
    }

    func isFilterRowSelected(_ row: LauncherFilterRow) -> Bool {
        switch row {
        case .allTags: selectedSnippetTags.isEmpty
        case .tag(let tag): selectedSnippetTags.contains(tag)
        case .allBrowsers: selectedHistoryBrowsers.isEmpty
        case .browser(let browser): selectedHistoryBrowsers.contains(browser)
        }
    }

    func selectFilterRow(_ row: LauncherFilterRow) {
        switch row {
        case .allTags: clearSnippetTags()
        case .tag(let tag): toggleSnippetTag(tag)
        case .allBrowsers:
            guard isBrowserHistoryScope, !selectedHistoryBrowsers.isEmpty else { return }
            selectedHistoryBrowsers.removeAll()
            update()
        case .browser(let browser):
            guard isBrowserHistoryScope, availableHistoryBrowsers.contains(browser) else { return }
            selectedHistoryBrowsers.formSymmetricDifference([browser])
            update()
        }
    }
}

/// Toggling a row keeps the menu open so multiple values can be selected.
@MainActor @Observable
final class LauncherMultiSelectMenu {
    @ObservationIgnored weak var mainField: NSTextField?
    private var rows: [LauncherFilterRow] = []
    private var isOpen = false
    var isPresented: Bool { isOpen }
    var query = "" {
        didSet {
            highlighted = matches.first
            scrollRevision &+= 1
        }
    }
    var highlighted: LauncherFilterRow?
    /// Bumped when the highlight moves without the pointer, so a hovered row never scrolls the list.
    var scrollRevision = 0

    var matches: [LauncherFilterRow] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return rows }
        return rows.filter {
            $0.title.localizedStandardContains(term) || PinyinMatcher.matches(term, in: $0.title)
        }
    }

    func open(_ options: [LauncherFilterRow]) {
        rows = options
        isOpen = true
        query = ""
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        rows = []
        query = ""
        highlighted = nil
        if let mainField, let window = mainField.window {
            window.makeFirstResponder(mainField)
            if let editor = mainField.currentEditor() as? NSTextView {
                editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            }
        }
    }

    func move(_ delta: Int) {
        let rows = matches
        guard !rows.isEmpty else { return }
        let index = highlighted.flatMap(rows.firstIndex(of:)) ?? 0
        highlighted = rows[(index + delta + rows.count) % rows.count]
        scrollRevision &+= 1
    }

    /// Other keys go to the menu field editor, never to an action on the rows underneath.
    func handleKey(_ event: NSEvent, select: (LauncherFilterRow) -> Void) -> Bool {
        switch event.keyCode {
        case 53: close()
        case 125: move(1)
        case 126: move(-1)
        case 36, 76:
            if !event.isARepeat, let highlighted, matches.contains(highlighted) { select(highlighted) }
        default: return false
        }
        return true
    }
}

struct LauncherMultiSelectAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// Stable per-tag hue. One brand color is picked from the tag name, so the same tag keeps
/// its color in the filter menu, the detail panel and the editor instead of reshuffling.
enum SnippetTagTint {
    static func brand(for tag: String) -> BrandColor {
        var hash: UInt32 = 2166136261
        for byte in tag.utf8 { hash = (hash ^ UInt32(byte)) &* 16777619 }
        let hues = BrandColor.allCases
        return hues[Int(hash % UInt32(hues.count))]
    }

    static func color(for tag: String, scheme: ColorScheme) -> Color {
        brand(for: tag).softened(for: scheme)
    }
}

/// Colored ring that identifies a tag without repeating its name.
struct LauncherTagDot: View {
    let tag: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Circle()
            .strokeBorder(SnippetTagTint.color(for: tag, scheme: scheme), lineWidth: 2.5)
            .frame(width: 14, height: 14)
            .accessibilityHidden(true)
    }
}

/// Tag pill used wherever a snippet tag is shown as a value.
struct LauncherTagChip: View {
    let text: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let hue = SnippetTagTint.brand(for: text).color(for: scheme)
        Text(verbatim: text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(hue)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(hue.opacity(0.14), in: Capsule())
    }
}

struct LauncherFilterCheckBox: View {
    let isOn: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .strokeBorder(SolidWindowPalette.inputBorder(scheme, contrast: contrast), lineWidth: 1)
            .frame(width: 16, height: 16)
            .overlay {
                if isOn {
                    Image(mingCute: "checkmark", size: 12).foregroundStyle(ThemeColor.kText)
                }
            }
            .accessibilityHidden(true)
    }
}

private struct HistoryBrowserLogo: View {
    let browser: SearchBrowser

    var body: some View {
        Image("Browser-" + browser.rawValue)
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
    }
}

struct LauncherMultiSelectButton: View {
    let model: LauncherModel
    private var isPresented: Bool { model.multiSelectMenu.isPresented }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let title = model.multiSelectTitle
        Button(action: model.toggleMultiSelectMenu) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    if model.isBrowserHistoryScope && !model.selectedHistoryBrowsers.isEmpty {
                        HStack(spacing: -3) {
                            ForEach(SearchBrowser.allCases.filter(model.selectedHistoryBrowsers.contains), id: \.self) {
                                HistoryBrowserLogo(browser: $0)
                            }
                        }
                    } else if model.isBrowserHistoryScope {
                        LauncherActionIconView(icon: .asky, size: 18)
                    } else {
                        Image(mingCute: "tag", size: 16).accessibilityHidden(true)
                    }
                    Text(title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 180, alignment: .leading)
                }
                .font(.system(size: 14, weight: .medium))
                Image(mingCute: "chevron.down", size: 14)
                    .rotationEffect(.degrees(isPresented ? 180 : 0))
            }
            .foregroundStyle(ThemeColor.kTextSubtle)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .fixedSize()
        .buttonStyle(.pressless)
        .glassHoverFeedback(in: RoundedRectangle(cornerRadius: 12), illumination: !isPresented)
        .anchorPreference(key: LauncherMultiSelectAnchorKey.self, value: .bounds) { $0 }
        .opacity(isPresented ? 0 : 1)
        .animation(reduceMotion ? nil : (isPresented ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation),
                   value: isPresented)
        .allowsHitTesting(!isPresented)
        .accessibilityIdentifier(model.isBrowserHistoryScope ? "launcher-history-browser-filter" : "launcher-snippet-tag-filter")
        .accessibilityLabel(title)
        .help(model.multiSelectLabel + "  " + model.actionPreferences.shortcut(.typeFilter).label)
    }
}

struct LauncherMultiSelectMenuOverlay: View {
    let anchor: Anchor<CGRect>
    let model: LauncherModel
    private var menu: LauncherMultiSelectMenu { model.multiSelectMenu }
    @State private var hoverGate = PointerHoverGate()

    var body: some View {
        GeometryReader { geometry in
            let rect = geometry[anchor]
            let rows = menu.matches
            let divided = rows.count > 1 && (rows.first == .allTags || rows.first == .allBrowsers)
            let dividerHeight = divided ? SettingsChoiceLayout.dividerHeight + 16 : 0
            let height = CGFloat(max(1, rows.count)) * 36 + dividerHeight + 2 * SettingsChoiceLayout.dividerInset
            let headerHeight = SettingsChoiceLayout.searchHeaderTotalHeight
            let listHeight = min(height, max(36, geometry.size.height - rect.minY - headerHeight - SettingsChoiceLayout.edgeMargin))
            let size = CGSize(width: max(188, rect.width), height: listHeight + headerHeight)
            if menu.isPresented {
                Color.clear.contentShape(Rectangle()).onTapGesture { menu.close() }
            }
            // Keep the surface mounted at the button bounds so keyboard and mouse share the same morph.
            SettingsChoiceSurface(isExpanded: menu.isPresented, triggerSize: rect.size, menuSize: size,
                                  alignment: .topTrailing, showsCollapsedSurface: false) {
                EmptyView()
            } menu: {
                menuContent(rows: rows, divided: divided, listHeight: listHeight)
                    .frame(width: size.width, height: size.height, alignment: .top)
            }
            .position(x: rect.maxX - size.width / 2, y: rect.minY + size.height / 2)
            .allowsHitTesting(menu.isPresented)
        }
    }

    private func menuContent(rows: [LauncherFilterRow], divided: Bool, listHeight: CGFloat) -> some View {
        @Bindable var menu = model.multiSelectMenu
        return VStack(spacing: 0) {
            SettingsChoiceSearchHeader(query: $menu.query, placeholder: L10n.text("搜索…"),
                                       accessibilityLabel: model.multiSelectLabel) {
                menu.isPresented
            }
            ScrollViewReader { proxy in
                SearchResultsScrollView {
                    VStack(spacing: 0) {
                        if rows.isEmpty {
                            Text(model.isBrowserHistoryScope ? L10n.text("没有匹配的浏览器", table: .launcher)
                                                             : L10n.text("没有匹配的标签", table: .snippets))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .frame(height: 36)
                        }
                        ForEach(rows, id: \.self) { row in
                            self.row(row).id(row)
                            if divided && row == rows.first {
                                SettingsChoiceMenuDivider().padding(.vertical, 8)
                            }
                        }
                    }
                    .padding(SettingsChoiceLayout.dividerInset)
                }
                .frame(height: listHeight)
                .onChange(of: menu.scrollRevision, initial: true) { _, _ in
                    guard let row = menu.highlighted else { return }
                    let matches = menu.matches
                    let atEdge = row == matches.first || row == matches.last
                    proxy.scrollTo(row, anchor: atEdge ? .center : nil)
                }
            }
            // Rows appearing or moving under a resting pointer are not pointer movement.
            .onChange(of: menu.isPresented) { _, _ in hoverGate.reset() }
            .onChange(of: menu.query) { _, _ in hoverGate.reset() }
        }
    }

    private func row(_ row: LauncherFilterRow) -> some View {
        let isOn = model.isFilterRowSelected(row)
        return Button { model.selectFilterRow(row) } label: {
            HStack(spacing: 8) {
                LauncherFilterCheckBox(isOn: isOn)
                switch row {
                case .tag(let tag): LauncherTagDot(tag: tag)
                case .browser(let browser): HistoryBrowserLogo(browser: browser)
                case .allTags: Image(mingCute: "tag", size: 16).accessibilityHidden(true)
                case .allBrowsers: LauncherActionIconView(icon: .asky, size: 18)
                }
                Text(row.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(ThemeColor.kText)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 36)
            .background(menu.highlighted == row ? AnyShapeStyle(ThemeColor.kBackgroundSelected) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .onHover { if $0, hoverGate.allowsHover() { menu.highlighted = row } }
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier(row.identifier)
    }
}

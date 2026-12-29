import AppKit
import Contracts
import DirectActions
import SwiftUI
import Theme
import ToolService

extension LauncherModel {
    var availableTags: [String] {
        switch filter {
        case .snippets: snippetTags
        case .quickLinks: Quicklink.tags(in: app.quicklinks.quicklinks)
        default: []
        }
    }

    var showsTagFilter: Bool { filter == .snippets || filter == .quickLinks }

    var tagFilterTitle: String {
        switch selectedTags.count {
        case 0: return L10n.text("全部标签", table: .snippets)
        case 1: return selectedTags.first ?? ""
        default: return L10n.format("已选 %d 个标签", table: .snippets, comment: "Tag filter button", selectedTags.count)
        }
    }

    func toggleTagMenu() {
        guard showsTagFilter else { return }
        if tagMenu.isPresented { tagMenu.close(); return }
        closeActionsMenu()
        tagMenu.open(availableTags)
    }

    func toggleTag(_ tag: String) {
        guard showsTagFilter else { return }
        if selectedTags.contains(tag) { selectedTags.remove(tag) }
        else { selectedTags.insert(tag) }
        update()
    }

    func clearTags() {
        guard !selectedTags.isEmpty else { return }
        selectedTags.removeAll()
        update()
    }
}

/// Multi-select filters keep stable option IDs separate from the displayed labels.
enum LauncherTagRow: Hashable {
    case all
    case tag(String)

    var tag: String? {
        if case .tag(let tag) = self { return tag }
        return nil
    }
}

/// Multi-select tag filter menu. Toggling a row keeps the menu open so tags can stack.
@MainActor @Observable
final class LauncherTagMenu {
    @ObservationIgnored weak var mainField: NSTextField?
    private var tags: [String] = []
    private var labels: [String: String] = [:]
    private(set) var images: [String: NSImage] = [:]
    let allTitle: String
    let filterTitle: String
    let emptyTitle: String

    init(allTitle: String = L10n.text("全部标签", table: .snippets),
         filterTitle: String = L10n.text("筛选标签", table: .snippets),
         emptyTitle: String = L10n.text("没有匹配的标签", table: .snippets)) {
        self.allTitle = allTitle
        self.filterTitle = filterTitle
        self.emptyTitle = emptyTitle
    }

    func title(for row: LauncherTagRow) -> String {
        guard let tag = row.tag else { return allTitle }
        return labels[tag] ?? tag
    }

    private var isOpen = false
    var isPresented: Bool { isOpen }
    var hasTags: Bool { !tags.isEmpty }
    var query = "" {
        didSet {
            highlighted = matches.first
            scrollRevision &+= 1
        }
    }
    var highlighted: LauncherTagRow?
    /// Bumped when the highlight moves without the pointer, so a hovered row never scrolls the list.
    var scrollRevision = 0

    var matches: [LauncherTagRow] {
        let rows: [LauncherTagRow] = [.all] + tags.map(LauncherTagRow.tag)
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return rows }
        return rows.filter {
            let title = self.title(for: $0)
            return title.localizedStandardContains(term) || PinyinMatcher.matches(term, in: title)
        }
    }

    func open(_ options: [String], labels: [String: String] = [:], images: [String: NSImage] = [:]) {
        self.labels = labels
        self.images = images
        tags = options
        isOpen = true
        query = ""
        highlighted = .all
        scrollRevision &+= 1
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        tags = []
        labels = [:]
        images = [:]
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
        guard let next = MenuSelectionNavigation.clampedElement(in: rows, current: highlighted, delta: delta),
              next != highlighted else { return }
        highlighted = next
        scrollRevision &+= 1
    }

    func activate(_ row: LauncherTagRow?, toggle: (String) -> Void, clear: () -> Void) {
        guard let row, matches.contains(row) else { return }
        switch row {
        case .all: clear()
        case .tag(let tag): toggle(tag)
        }
    }

    /// Other keys go to the menu field editor, never to an action on the rows underneath.
    func handleKey(_ event: NSEvent, toggle: (String) -> Void, clear: () -> Void) -> Bool {
        switch event.keyCode {
        case 53: close()
        case 125: move(1)
        case 126: move(-1)
        case 36, 76:
            if !event.isARepeat { activate(highlighted, toggle: toggle, clear: clear) }
        default: return false
        }
        return true
    }
}

struct LauncherTagAnchorKey: PreferenceKey {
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
    var tint: Color?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Circle()
            .strokeBorder(tint ?? SnippetTagTint.color(for: tag, scheme: scheme), lineWidth: 2.5)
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

struct LauncherTagCheckBox: View {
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

struct LauncherTagButton: View {
    let title: String
    let isPresented: Bool
    let shortcut: String
    let toggle: () -> Void
    var filterTitle = L10n.text("筛选标签", table: .snippets)
    var identifier = "launcher-snippet-tag-filter"
    var symbol = "tag"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(mingCute: symbol, size: 16).accessibilityHidden(true)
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
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .glassHoverFeedback(in: RoundedRectangle(cornerRadius: 12), illumination: !isPresented)
        }
        .fixedSize()
        .buttonStyle(.pressScale)
        .anchorPreference(key: LauncherTagAnchorKey.self, value: .bounds) { $0 }
        .modifier(MenuMorphOpacity(.trigger, expanded: isPresented))
        .animation(reduceMotion ? nil : (isPresented ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation),
                   value: isPresented)
        .allowsHitTesting(!isPresented)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(title)
        .help(filterTitle + "  " + shortcut)
    }
}

struct LauncherTagMenuOverlay: View {
    let anchor: Anchor<CGRect>
    @Bindable var menu: LauncherTagMenu
    let selection: Set<String>
    let toggle: (String) -> Void
    let clear: () -> Void
    var optionIdentifier = "snippet-tag-option"
    var symbol = "tag"
    @State private var hoverGate = PointerHoverGate()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let rect = geometry[anchor]
            let rows = menu.matches
            let divided = rows.count > 1 && rows.first == .all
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
                                  alignment: .topTrailing) {
                menuContent(rows: rows, divided: divided, listHeight: listHeight)
                    .frame(width: size.width, height: size.height, alignment: .top)
            }
            .animation(reduceMotion ? nil : (menu.isPresented ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation),
                       value: menu.isPresented)
            .position(x: rect.maxX - size.width / 2, y: rect.minY + size.height / 2)
            .allowsHitTesting(menu.isPresented)
        }
    }

    private func menuContent(rows: [LauncherTagRow], divided: Bool, listHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            SettingsChoiceSearchHeader(query: $menu.query, placeholder: L10n.text("搜索…"),
                                       accessibilityLabel: menu.filterTitle) {
                menu.isPresented
            }
            ScrollViewReader { proxy in
                SearchResultsScrollView {
                    VStack(spacing: 0) {
                        if rows.isEmpty {
                            Text(menu.emptyTitle)
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .frame(height: 36)
                        }
                        ForEach(rows, id: \.self) { row in
                            self.row(row).id(row)
                            if divided && row == .all {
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

    private func row(_ row: LauncherTagRow) -> some View {
        let isOn = row.tag.map { selection.contains($0) } ?? selection.isEmpty
        return Button { menu.activate(row, toggle: toggle, clear: clear) } label: {
            HStack(spacing: 8) {
                LauncherTagCheckBox(isOn: isOn)
                if let tag = row.tag {
                    if let image = menu.images[tag] {
                        Image(nsImage: image).accessibilityHidden(true)
                    } else {
                        LauncherTagDot(tag: menu.title(for: row))
                    }
                } else {
                    Image(mingCute: symbol, size: 16).accessibilityHidden(true)
                }
                Text(menu.title(for: row))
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
        .accessibilityIdentifier("\(optionIdentifier)-\(row.tag ?? "all")")
    }
}

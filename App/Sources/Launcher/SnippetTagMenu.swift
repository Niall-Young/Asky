import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

/// One row in the snippet tag filter: the reset row plus every distinct category.
enum LauncherTagRow: Hashable {
    case all
    case tag(String)

    var title: String {
        switch self {
        case .all: L10n.text("全部标签", table: .snippets)
        case .tag(let tag): tag
        }
    }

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
    private var isOpen = false
    var isPresented: Bool { isOpen }
    var hasTags: Bool { !tags.isEmpty }
    var query = "" {
        didSet { highlighted = matches.first }
    }
    var highlighted: LauncherTagRow?

    var matches: [LauncherTagRow] {
        let rows: [LauncherTagRow] = [.all] + tags.map(LauncherTagRow.tag)
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return rows }
        return rows.filter {
            $0.title.localizedStandardContains(term) || PinyinMatcher.matches(term, in: $0.title)
        }
    }

    func open(_ options: [String]) {
        tags = options
        isOpen = true
        query = ""
        highlighted = .all
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        tags = []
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

/// Tag outline drawn inline so the filter needs no extra bundled asset.
struct LauncherTagGlyph: View {
    var body: some View {
        LauncherTagShape()
            .stroke(ThemeColor.kIcon, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
    }
}

private struct LauncherTagShape: Shape {
    func path(in rect: CGRect) -> Path {
        let width = rect.width
        let height = rect.height
        let shoulder = rect.minX + width * 0.42
        let right = rect.maxX - width * 0.08
        let top = rect.minY + height * 0.14
        let bottom = rect.maxY - height * 0.14
        let radius = (bottom - top) * 0.28
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + width * 0.08, y: rect.midY))
        path.addLine(to: CGPoint(x: shoulder, y: top))
        path.addLine(to: CGPoint(x: right - radius, y: top))
        path.addQuadCurve(to: CGPoint(x: right, y: top + radius), control: CGPoint(x: right, y: top))
        path.addLine(to: CGPoint(x: right, y: bottom - radius))
        path.addQuadCurve(to: CGPoint(x: right - radius, y: bottom), control: CGPoint(x: right, y: bottom))
        path.addLine(to: CGPoint(x: shoulder, y: bottom))
        path.closeSubpath()
        let hole = height * 0.09
        path.addEllipse(in: CGRect(x: shoulder + width * 0.10, y: rect.midY - hole, width: hole * 2, height: hole * 2))
        return path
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    LauncherTagGlyph()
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
        .anchorPreference(key: LauncherTagAnchorKey.self, value: .bounds) { $0 }
        .opacity(isPresented ? 0 : 1)
        .animation(reduceMotion ? nil : (isPresented ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation),
                   value: isPresented)
        .allowsHitTesting(!isPresented)
        .accessibilityIdentifier("launcher-snippet-tag-filter")
        .accessibilityLabel(title)
        .help(L10n.text("筛选标签", table: .snippets) + "  " + shortcut)
    }
}

struct LauncherTagMenuOverlay: View {
    let anchor: Anchor<CGRect>
    @Bindable var menu: LauncherTagMenu
    let selection: Set<String>
    let toggle: (String) -> Void
    let clear: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let rect = geometry[anchor]
            let rows = menu.matches
            let showsEmptyHint = !menu.hasTags && rows.first == .all
            let divided = (rows.count > 1 || showsEmptyHint) && rows.first == .all
            let dividerHeight = divided ? SettingsChoiceLayout.dividerHeight + 16 : 0
            let height = CGFloat(max(1, rows.count) + (showsEmptyHint ? 1 : 0)) * 36
                + dividerHeight + 2 * SettingsChoiceLayout.dividerInset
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
                menuContent(rows: rows, divided: divided, showsEmptyHint: showsEmptyHint, listHeight: listHeight)
                    .frame(width: size.width, height: size.height, alignment: .top)
            }
            .position(x: rect.maxX - size.width / 2, y: rect.minY + size.height / 2)
            .allowsHitTesting(menu.isPresented)
        }
    }

    private func menuContent(rows: [LauncherTagRow], divided: Bool, showsEmptyHint: Bool, listHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            SettingsChoiceSearchHeader(query: $menu.query, placeholder: L10n.text("搜索…"),
                                       accessibilityLabel: L10n.text("筛选标签", table: .snippets)) {
                menu.isPresented
            }
            ScrollViewReader { proxy in
                SearchResultsScrollView {
                    VStack(spacing: 0) {
                        if rows.isEmpty {
                            Text(L10n.text("没有匹配的标签", table: .snippets))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .frame(height: 36)
                        }
                        ForEach(rows, id: \.self) { row in
                            self.row(row).id(row)
                            if divided && row == .all {
                                SettingsChoiceMenuDivider().padding(.vertical, 8)
                                if showsEmptyHint {
                                    Text(L10n.text("暂无标签", table: .snippets))
                                        .foregroundStyle(ThemeColor.kTextSubtle)
                                        .frame(height: 36)
                                }
                            }
                        }
                    }
                    .padding(SettingsChoiceLayout.dividerInset)
                }
                .frame(height: listHeight)
                .onChange(of: menu.highlighted, initial: true) { _, row in
                    guard let row else { return }
                    let atEdge = row == rows.first || row == rows.last
                    proxy.scrollTo(row, anchor: atEdge ? .center : nil)
                }
            }
        }
    }

    private func row(_ row: LauncherTagRow) -> some View {
        let isOn = row.tag.map { selection.contains($0) } ?? selection.isEmpty
        return Button { menu.activate(row, toggle: toggle, clear: clear) } label: {
            HStack(spacing: 8) {
                LauncherTagCheckBox(isOn: isOn)
                LauncherTagGlyph()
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
        .onHover { if $0 { menu.highlighted = row } }
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("snippet-tag-option-\(row.tag ?? "all")")
    }
}

import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

/// Presentation shared by clipboard scopes and file types. The selected values stay domain-specific.
enum LauncherTypeLabel: String {
    case all = "全部类型", text = "仅文本", image = "仅图片", file = "仅文件", link = "仅链接"
    case email = "仅邮箱地址", video = "仅视频", folder = "仅文件夹"
    case audio = "仅音频", pdf = "仅 PDF"

    var title: String { L10n.text(rawValue, table: .launcher) }

    @ViewBuilder var icon: some View {
        switch self {
        case .all:
            VStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { _ in
                    HStack(spacing: 2) {
                        Circle().frame(width: 2, height: 2)
                        Capsule().frame(width: 10, height: 1.5)
                    }
                }
            }
        case .text: Text(verbatim: "T").font(.system(size: 16, weight: .semibold, design: .serif))
        case .email: Text(verbatim: "@").font(.system(size: 16, weight: .semibold))
        case .image: Image(mingCute: "photo")
        case .file: Image(mingCute: "doc")
        case .link: Image(mingCute: "link")
        case .video: Image(mingCute: "video")
        case .folder: Image(mingCute: "folder")
        case .audio: Image(mingCute: "music.note")
        case .pdf: Image(mingCute: "doc.text")
        }
    }

    @MainActor var label: some View {
        HStack(spacing: 8) {
            icon.frame(width: 16, height: 16).accessibilityHidden(true)
            Text(title).lineLimit(1)
        }
        .font(DSLauncherType.option.font)
    }
}

protocol LauncherTypeOption: Hashable {
    var typeLabel: LauncherTypeLabel { get }
}

extension ClipboardAccess.SearchScope: LauncherTypeOption {
    var typeLabel: LauncherTypeLabel {
        switch self {
        case .all: .all
        case .text: .text
        case .image: .image
        case .file: .file
        case .link: .link
        case .email: .email
        case .video: .video
        }
    }
}

extension LauncherFileType: LauncherTypeOption {
    var typeLabel: LauncherTypeLabel {
        switch self {
        case .all: .all
        case .file: .file
        case .folder: .folder
        case .image: .image
        case .video: .video
        case .audio: .audio
        case .pdf: .pdf
        }
    }
}

@MainActor @Observable
final class LauncherTypeMenu<Option: LauncherTypeOption> {
    @ObservationIgnored weak var mainField: NSTextField?
    private var options: [Option] = []
    var isPresented: Bool { !options.isEmpty }
    var query = "" {
        didSet {
            highlighted = matches.first
            scrollRevision &+= 1
        }
    }
    var highlighted: Option?
    /// Bumped when the highlight moves without the pointer, so a hovered row never scrolls the list.
    var scrollRevision = 0
    var matches: [Option] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return options }
        return options.filter {
            $0.typeLabel.title.localizedStandardContains(term) || PinyinMatcher.matches(term, in: $0.typeLabel.title)
        }
    }

    func open(_ choices: [Option], selected: Option) {
        options = choices
        query = ""
        highlighted = choices.contains(selected) ? selected : choices.first
        scrollRevision &+= 1
    }

    func close() {
        guard isPresented else { return }
        options = []
        query = ""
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

    func choose(_ option: Option?, apply: (Option) -> Void) {
        guard let option, matches.contains(option) else { return }
        close()
        apply(option)
    }

    /// Other keys go to the menu field editor, never to an action on the results underneath.
    func handleKey(_ event: NSEvent, apply: (Option) -> Void) -> Bool {
        switch event.keyCode {
        case 53: close()
        case 125: move(1)
        case 126: move(-1)
        case 36, 76:
            if !event.isARepeat { choose(highlighted, apply: apply) }
        default: return false
        }
        return true
    }
}

struct LauncherTypeAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct LauncherTypeButton: View {
    let type: LauncherTypeLabel
    let isPresented: Bool
    let shortcut: String
    let toggle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 10) {
                type.label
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
        .anchorPreference(key: LauncherTypeAnchorKey.self, value: .bounds) { $0 }
        .modifier(MenuMorphOpacity(.trigger, expanded: isPresented))
        .animation(reduceMotion ? nil : (isPresented ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation),
                   value: isPresented)
        .allowsHitTesting(!isPresented)
        .accessibilityIdentifier("launcher-type-filter")
        .accessibilityLabel(type.title)
        .help(L10n.text("筛选类型") + "  " + shortcut)
    }
}

struct LauncherFilterMenuSurface<Content: View>: View {
    let anchor: Anchor<CGRect>
    let rowCount: Int
    let divided: Bool
    let isPresented: Bool
    let close: () -> Void
    @ViewBuilder let content: (CGFloat) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let rect = geometry[anchor]
            let dividerHeight = divided ? SettingsChoiceLayout.dividerHeight + 16 : 0
            let height = CGFloat(max(1, rowCount)) * DSLauncherSizing.option + dividerHeight + 2 * SettingsChoiceLayout.dividerInset
            let headerHeight = SettingsChoiceLayout.searchHeaderTotalHeight
            let listHeight = min(height, max(DSLauncherSizing.option, geometry.size.height - rect.minY - headerHeight - SettingsChoiceLayout.edgeMargin))
            let size = CGSize(width: max(188, rect.width), height: listHeight + headerHeight)
            if isPresented {
                Color.clear.contentShape(Rectangle()).onTapGesture { close() }
            }
            // Keep the surface mounted at the button bounds so keyboard and mouse share the same morph.
            SettingsChoiceSurface(isExpanded: isPresented, triggerSize: rect.size, menuSize: size,
                                  alignment: .topTrailing) {
                content(listHeight)
                    .frame(width: size.width, height: size.height, alignment: .top)
            }
            .animation(reduceMotion ? nil : (isPresented ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation),
                       value: isPresented)
            .position(x: rect.maxX - size.width / 2, y: rect.minY + size.height / 2)
            .allowsHitTesting(isPresented)
        }
    }
}

struct LauncherTypeMenuOverlay<Option: LauncherTypeOption>: View {
    let anchor: Anchor<CGRect>
    @Bindable var menu: LauncherTypeMenu<Option>
    let selected: Option
    let apply: (Option) -> Void

    var body: some View {
        let rows = menu.matches
        let divided = rows.count > 1 && rows.first?.typeLabel == .all
        LauncherFilterMenuSurface(anchor: anchor, rowCount: rows.count, divided: divided,
                                  isPresented: menu.isPresented, close: menu.close) { listHeight in
            menuContent(rows: rows, divided: divided, listHeight: listHeight)
        }
    }

    private func menuContent(rows: [Option], divided: Bool, listHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            SettingsChoiceSearchHeader(query: $menu.query, placeholder: L10n.text("搜索…"),
                                       accessibilityLabel: L10n.text("筛选类型")) {
                menu.isPresented
            }
            MenuScrollReader { proxy in
                SearchResultsScrollView {
                    VStack(spacing: 0) {
                        if rows.isEmpty {
                            Text(L10n.text("没有匹配的类型", table: .launcher))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .frame(height: DSLauncherSizing.option)
                        }
                        ForEach(Array(rows.enumerated()), id: \.element) { index, option in
                            row(option)
                                .onMenuPointerMove(index: index) {
                                    if menu.highlighted != option { menu.highlighted = option }
                                }
                                .menuScrollTarget(option)
                            if divided && option.typeLabel == .all {
                                SettingsChoiceMenuDivider().padding(.vertical, 8)
                            }
                        }
                    }
                    .padding(SettingsChoiceLayout.dividerInset)
                }
                .frame(height: listHeight)
                .onChange(of: menu.scrollRevision, initial: true) { _, _ in
                    guard let option = menu.highlighted else { return }
                    let matches = menu.matches
                    proxy.scrollTo(option, first: matches.first, last: matches.last)
                }
            }
        }
    }

    private func row(_ option: Option) -> some View {
        Button { menu.choose(option, apply: apply) } label: {
            option.typeLabel.label
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: DSLauncherSizing.option)
                .background(menu.highlighted == option ? AnyShapeStyle(ThemeColor.kBackgroundSelected) : AnyShapeStyle(.clear),
                            in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .accessibilityAddTraits(option == selected ? .isSelected : [])
    }
}

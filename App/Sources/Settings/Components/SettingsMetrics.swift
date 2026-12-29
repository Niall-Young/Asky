import AppKit
import SwiftUI
import Theme

/// Single source of truth for Settings window dimensions, typography, spacing, and control sizing.
/// Preserves Asky's existing control visuals while making layout and interactions uniform across every page.
enum SettingsMetrics {
    // MARK: Window & Split Panes
    static let windowWidth: CGFloat = 800
    static let windowInitialSize = NSSize(width: windowWidth, height: 720)
    static let windowMinimumSize = NSSize(width: windowWidth, height: 580)
    static let sidebarWidth: CGFloat = 232
    static let sidebarListInset: CGFloat = 10
    static let sidebarRowInset: CGFloat = 10
    static let sidebarContentInset = sidebarListInset + sidebarRowInset
    static let sidebarSearchInset: CGFloat = 12
    static let detailMinimumWidth = windowWidth - sidebarWidth - 1 // Thin split divider

    // MARK: Page & Card Layout
    static let headerHeight: CGFloat = 56
    static let headerEdgeInset: CGFloat = 18
    static let contentHorizontalPadding: CGFloat = 24
    static let contentTopSpacing: CGFloat = 16
    static let contentBottomSpacing: CGFloat = 24
    static let sectionSpacing: CGFloat = 20
    static let sectionHeaderSpacing: CGFloat = 8
    static let cardCornerRadius: CGFloat = 12
    static let rowHorizontalPadding: CGFloat = 16
    static let rowVerticalPadding: CGFloat = 11
    static let rowMinHeight: CGFloat = 34
    static let singleLineRowHeight = rowMinHeight + 2 * rowVerticalPadding
    static let rowSpacing: CGFloat = 12
    static let listIconSize: CGFloat = 16
    static let listIconSpacing: CGFloat = 8
    static let listTextInset = listIconSize + listIconSpacing
    static let rowActionSize: CGFloat = 28
    static let rowActionGlyphSize: CGFloat = 16
    static let subtitleSpacing: CGFloat = 3

    // MARK: Controls
    static let controlHeight: CGFloat = 32
    static let inputHorizontalPadding: CGFloat = 12
    static let standardInputWidth: CGFloat = 260
    static let aliasInputWidth: CGFloat = 84
    static var commandFieldFont: NSFont { .systemFont(ofSize: 13, weight: .regular) }
    static let hotkeyHorizontalPadding: CGFloat = 5
    // Only rows with a following checkbox or action need a shared leading edge.
    static var hotkeyColumnMinWidth: CGFloat {
        let prompt = L10n.text("录制快捷键") as NSString
        return max(114, ceil(prompt.size(withAttributes: [.font: commandFieldFont]).width) + 2 * hotkeyHorizontalPadding)
    }
    static let searchFieldWidth: CGFloat = 220
    static let dialogWidthCompact: CGFloat = 480
    static let dialogWidthStandard: CGFloat = 520

    // MARK: Typography
    static let pageTitleSize: CGFloat = 16
    static let sectionHeaderSize: CGFloat = 13.5
    static let rowTitleSize: CGFloat = 14
    static let rowSubtitleSize: CGFloat = 12.5
    static let badgeTextSize: CGFloat = 12
}

// MARK: - Unified Row & Label Primitives

private extension VerticalAlignment {
    enum SettingsTitle: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
            dimensions[VerticalAlignment.center]
        }
    }

    static let settingsTitle = VerticalAlignment(SettingsTitle.self)
}

/// Only the leading artwork follows the title. Trailing controls stay centered in the outer row.
struct SettingsIconLabel<Content: View>: View {
    var spacing: CGFloat = SettingsMetrics.listIconSpacing
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: .settingsTitle, spacing: spacing, content: content)
    }
}

extension View {
    /// Mark the title itself so its guide propagates through badges and subtitle stacks.
    func settingsRowTitle() -> some View {
        alignmentGuide(.settingsTitle) { text in
            // Subtract the distance spanned by subsequent lines, including any line spacing.
            (text.height - (text[.lastTextBaseline] - text[.firstTextBaseline])) / 2
        }
    }
}

enum SettingsShortcutLayout {
    case standalone, trailing, column
}

extension EnvironmentValues {
    @Entry var isShortcutsSettingsPage = false
    @Entry var shortcutLayout: SettingsShortcutLayout = .standalone
}

struct SettingsRecordActions {
    let edit: () -> Void
    let delete: () -> Void

    var items: [SettingsMoreMenuItem] {
        [
            .action(L10n.text("编辑"), icon: "edit-3", edit),
            .divider,
            .action(L10n.text("删除"), icon: "trash", delete)
        ]
    }
}

#if DEBUG
extension EnvironmentValues {
    @Entry var previewRecordActions = false
}
#endif

/// Reserve the action slot while hidden so hovering never shifts the input columns.
struct SettingsCommandRow<Label: View, Controls: View, Checkbox: View>: View {
    let title: String
    let actions: [SettingsMoreMenuItem]
    let record: SettingsRecordActions?
    let editing: Bool
    let label: Label
    let controls: Controls
    let checkbox: Checkbox
    @State private var hovered = false
    @FocusState private var actionFocused: Bool
    @Environment(\.isShortcutsSettingsPage) private var shortcutsPage

    init(title: String, actions: [SettingsMoreMenuItem] = [], record: SettingsRecordActions? = nil,
         editing: Bool = false,
         @ViewBuilder label: () -> Label, @ViewBuilder controls: () -> Controls,
         @ViewBuilder checkbox: () -> Checkbox = { EmptyView() }) {
        self.title = title
        self.actions = record?.items ?? actions
        self.record = record
        self.editing = editing
        self.label = label()
        self.controls = controls()
        self.checkbox = checkbox()
    }

    #if DEBUG
    @Environment(\.previewRecordActions) private var previewRecordActions
    #endif

    private var showActions: Bool {
        #if DEBUG
        if record != nil && previewRecordActions { return true }
        #endif
        return hovered || editing || actionFocused
    }

    private var rowActions: some View {
        SettingsRowActions(items: actions, rowTitle: title)
            .focused($actionFocused)
            .opacity(showActions ? 1 : 0)
    }

    var body: some View {
        let hasActions = actions.contains(where: \.isAvailableAction)
        let trailingActions = shortcutsPage || record != nil
        let useColumn = trailingActions ? hasActions : Checkbox.self != EmptyView.self
        HStack(spacing: 8) {
            SettingsIconLabel {
                label
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !trailingActions && hasActions { rowActions }
            controls
                .environment(\.shortcutLayout, useColumn ? .column : .trailing)
            if trailingActions {
                if hasActions { rowActions.settingsTrailingIcon() }
            } else {
                checkbox
            }
        }
        .environment(\.settingsInputStyle, .solid)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .simultaneousGesture(TapGesture(count: 2).onEnded { record?.edit() },
                             including: record == nil ? .subviews : .all)
    }
}

/// Monochrome symbols occupy the same slot as full-color command artwork.
struct SettingsListGlyph: View {
    private let image: Image

    init(symbol: String) {
        image = Image(mingCute: symbol, size: SettingsMetrics.listIconSize)
    }

    init(asset: String) {
        image = Image(asset).renderingMode(.template).resizable()
    }

    var body: some View {
        image
            .frame(width: SettingsMetrics.listIconSize, height: SettingsMetrics.listIconSize)
            .foregroundStyle(ThemeColor.kIconSubtle)
            .accessibilityHidden(true)
    }
}

struct SettingsListLabel: View {
    let symbol: String
    let title: String

    var body: some View {
        SettingsIconLabel {
            SettingsListGlyph(symbol: symbol)
            Text(title).settingsRowTitle()
        }
    }
}

/// Directory records share a larger artwork slot than ordinary list actions.
struct SettingsFolderLabel: View {
    let title: String
    var deleted = false
    static let size: CGFloat = 28
    static let spacing: CGFloat = 10

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SettingsIconLabel(spacing: Self.spacing) {
            let tile = RoundedRectangle(cornerRadius: 8, style: .continuous)
            let ink = ThemeColor.kIcon.color(for: scheme)
            ZStack {
                tile.fill(ink.opacity(scheme == .dark ? 0.075 : 0.045))
                tile.strokeBorder(ink.opacity(0.09), lineWidth: 0.5)
                if deleted {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(ThemeColor.kIconSubtle.color(for: scheme).gradient)
                } else {
                    folder
                }
            }
            .frame(width: Self.size, height: Self.size)
            .accessibilityHidden(true)
            Text(title)
                .fileNameLineLimit(1)
                .settingsRowTitle()
        }
    }

    /// A recessed tab and paper edge behind the curved front cover.
    private var folder: some View {
        let tint = ToolIconPalette.cyan
        return ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(tint)
                .frame(width: 8, height: 6)
                .frame(width: 16, height: 13, alignment: .topLeading)
            RoundedRectangle(cornerRadius: 2)
                .fill(tint)
                .frame(width: 16, height: 11)
            RoundedRectangle(cornerRadius: 1)
                .fill(.white.opacity(0.9))
                .frame(width: 14, height: 10)
            RoundedRectangle(cornerRadius: 2)
                .fill(tint.gradient)
                .frame(width: 16, height: 9)
                .overlay {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(.linearGradient(colors: [.white.opacity(0.36), .clear], startPoint: .top, endPoint: .bottom))
                }
        }
    }
}

/// Standard title + optional wrapped subtitle used consistently across toggles, pickers, and navigation rows.
struct SettingsRowLabel: View {
    let title: String
    var subtitle: String? = nil
    var subtitleColor: ThemeColor = .kTextSubtlest

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
            Text(title)
                .font(.system(size: SettingsMetrics.rowTitleSize))
                .foregroundStyle(ThemeColor.kText)
                .settingsRowTitle()
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                    .foregroundStyle(subtitleColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Use a full-height status at the row edge and compact tags beside titles or in fields.
struct SettingsStatusBadge: View {
    enum Tone {
        case neutral, positive, warning, negative
    }

    enum Placement {
        case trailing, inline

        var height: CGFloat { self == .trailing ? 26 : 20 }
        @MainActor var radius: CGFloat {
            self == .trailing ? SolidActionButtonStyle.cornerRadius : LauncherCommandTag.cornerRadius
        }
        var inset: CGFloat { self == .trailing ? 10 : 6 }
    }

    let title: String
    var tone: Tone = .neutral
    var placement: Placement = .trailing
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: placement.radius, style: .continuous)
        let increased = contrast == .increased
        Text(title)
            .font(.system(size: SettingsMetrics.badgeTextSize, weight: .medium))
            .foregroundStyle(foreground)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, placement.inset)
            .frame(height: placement.height)
            .background(background, in: shape)
            .overlay {
                shape.strokeBorder(foreground.opacity(increased ? 0.55 : 0.18), lineWidth: increased ? 1 : 0.5)
                    .allowsHitTesting(false)
            }
            .fixedSize(horizontal: placement == .trailing, vertical: true)
    }

    private var foreground: Color {
        switch tone {
        case .neutral: ThemeColor.kTextSubtle.color(for: scheme)
        case .positive: ThemeColor.kTextPositive.color(for: scheme)
        case .warning: ThemeColor.kWarning.color(for: scheme)
        case .negative: ThemeColor.kTextNegative.color(for: scheme)
        }
    }

    private var background: Color {
        switch tone {
        case .neutral: ThemeColor.kBackgroundTag.color(for: scheme)
        case .positive: ThemeColor.kBackgroundPositiveSubtle.color(for: scheme)
        case .warning: ThemeColor.kBackgroundWarningSubtle.color(for: scheme)
        case .negative: ThemeColor.kTextNegative.color(for: scheme).opacity(0.1)
        }
    }
}

/// Source and tool metadata share the neutral command tag, including its font and fill.
struct SettingsTag: View {
    let title: String

    var body: some View {
        LauncherCommandTag(text: title)
    }
}

// MARK: - Settings cards

/// Shared card container for centered Settings modal dialogs (Model, Alias, Plugin config).
struct SettingsDialogCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            content()
        }
        .alignHorizontalFormLabels(inset: SettingsMetrics.rowHorizontalPadding)
        .settingsCardSurface()
        .clipShape(RoundedRectangle(cornerRadius: SettingsMetrics.cardCornerRadius, style: .continuous))
    }
}

/// The same content bounds apply to form sections, dialog fields and scrollable rows.
struct SettingsCardRow<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        content().settingsCardRow()
    }
}

extension View {
    /// Scale the artwork and its layout slot together so the label starts just after the tile.
    func settingsListIcon() -> some View {
        frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
            .scaleEffect(SettingsMetrics.listIconSize / LauncherIconTile.size)
            .frame(width: SettingsMetrics.listIconSize, height: SettingsMetrics.listIconSize)
            .accessibilityHidden(true)
    }

    /// All card rows use the same insets. Allow wrapped titles and detail lines to grow.
    func settingsCardRow(horizontalPadding: CGFloat = SettingsMetrics.rowHorizontalPadding) -> some View {
        frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowMinHeight, alignment: .leading)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
    }
}

struct SettingsCardDivider: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Rectangle()
            .fill(SettingsPalette.separator(scheme))
            .frame(height: 1 / displayScale)
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
    }
}

extension View {
    /// Align the trailing glyph with the card inset while keeping its full hover and hit area.
    func settingsTrailingIcon(hasLeadingLabel: Bool = false) -> some View {
        padding(hasLeadingLabel ? .trailing : .horizontal,
                -(SettingsMetrics.rowActionSize - SettingsMetrics.rowActionGlyphSize) / 2)
    }
}

// MARK: - Settings Tooltips

struct SettingsTooltipKey: PreferenceKey {
    struct Hint {
        let bubble: TooltipBubble
        let target: Anchor<CGRect>
    }

    static let defaultValue: Hint? = nil
    static func reduce(value: inout Hint?, nextValue: () -> Hint?) {
        value = nextValue() ?? value
    }
}

extension View {
    func settingsTooltip(_ text: String?) -> some View {
        settingsTooltipBubble(text.map { TooltipBubble(text: $0) })
    }

    func settingsTooltipBubble(_ bubble: TooltipBubble?) -> some View {
        anchorPreference(key: SettingsTooltipKey.self, value: .bounds) { bounds in
            bubble.map { .init(bubble: $0, target: bounds) }
        }
    }

    /// Draw above the scroll view so card edges don't clip the bubble.
    func settingsTooltipOverlay() -> some View {
        overlayPreferenceValue(SettingsTooltipKey.self) { tip in
            if let tip {
                GeometryReader { geometry in
                    let target = geometry[tip.target]
                    if target.midY >= SettingsPageLayout.headerHeight, target.midY <= geometry.size.height {
                        SettingsTooltip(bubble: tip.bubble, target: target, size: geometry.size)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

struct SettingsTooltip: View {
    let bubble: TooltipBubble
    let target: CGRect
    let size: CGSize

    // Measure the localized bubble before selecting a side. Leave room for its shadow.
    nonisolated static func origin(for hint: CGSize, target: CGRect, size: CGSize, breakdown: Bool) -> CGPoint {
        let edge: CGFloat = breakdown ? 12 : 0
        let gap: CGFloat = breakdown ? 8 : 3
        let left = max(edge, min(target.midX - hint.width / 2, size.width - hint.width - edge))
        let above = target.minY - gap - hint.height
        let top = SettingsPageLayout.headerHeight + edge
        let bottom = size.height - hint.height - edge
        let y = above >= top ? above : min(target.maxY + gap, bottom)
        return CGPoint(x: left, y: max(top, y))
    }

    var body: some View {
        let breakdown = bubble.isBreakdown
        Color.clear.frame(maxWidth: 320).overlay(alignment: .topLeading) {
            bubble
                .lineSpacing(bubble.text.contains("\n") ? 4 : 0)
                .alignmentGuide(.leading) { [target, size] hint in
                    -Self.origin(for: CGSize(width: hint.width, height: hint.height),
                                 target: target, size: size, breakdown: breakdown).x
                }
                .alignmentGuide(.top) { [target, size] hint in
                    -Self.origin(for: CGSize(width: hint.width, height: hint.height),
                                 target: target, size: size, breakdown: breakdown).y
                }
        }
    }
}

// MARK: - Unified Inline Keyword / Alias Editor

enum SettingsCommandPrompt {
    static func text(_ label: String) -> Text {
        Text(verbatim: label)
            .font(Font(SettingsMetrics.commandFieldFont))
            .foregroundStyle(ThemeColor.kTextSubtle)
    }
}

/// Shared inline alias editor used uniformly across Search Commands, Built-in Commands,
/// and Window Command Aliases.
struct SettingsAliasField<FocusID: Hashable>: View {
    let placeholder: String
    let accessibilityLabel: String
    let identifier: String?
    let initialValue: String
    let width: CGFloat
    var resetRequest: Int? = nil
    var focus: FocusState<FocusID?>.Binding
    let focusValue: FocusID
    let onCommit: (String) -> Result<String, CommandValidationError>
    var onReset: (() -> Result<(value: String, changed: Bool), CommandValidationError>)? = nil

    @State private var draft = ""
    @Environment(\.colorScheme) private var scheme
    @Environment(SettingsToastModel.self) private var settingsToast: SettingsToastModel?

    private var focused: Bool { focus.wrappedValue == focusValue }

    var body: some View {
        field
            .onChange(of: resetRequest) { _, _ in performReset() }
            .onChange(of: initialValue, initial: true) { _, value in
                draft = value
            }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commit() }
            }
    }

    @ViewBuilder
    private var field: some View {
        let padding: CGFloat = 6
        let font = SettingsMetrics.commandFieldFont
        let overflow = focused && (draft as NSString).size(withAttributes: [.font: font]).width > width - 2 * padding
        // Keep the native placeholder for accessibility. Render its ink through the same
        // SwiftUI Text as the recorder, bypassing AppKit's independent placeholder tint.
        let base = TextField(placeholder, text: $draft, prompt: Text(verbatim: placeholder).foregroundColor(.clear))
            .labelsHidden()
            .accessibilityLabel(accessibilityLabel)
            .textFieldStyle(.plain)
            .font(Font(font))
            .lineLimit(1)
            .truncationMode(.tail)
            .focused(focus, equals: focusValue)
            .overlay(alignment: .leading) {
                if draft.isEmpty {
                    SettingsCommandPrompt.text(placeholder)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .settingsInputSurface(scheme: scheme, focused: focused, horizontalPadding: padding)
            .environment(\.settingsInputStyle, .inline)
            .frame(width: width)
            .settingsTooltip(overflow ? draft : nil)
            // Keep a 3pt gap to the recorder inside the row's standard 8pt spacing.
            .padding(.trailing, -5)
            .onSubmit(commit)
        if let identifier {
            base.accessibilityIdentifier(identifier)
        } else {
            base
        }
    }

    private func commit() {
        guard draft != initialValue else { return }
        switch onCommit(draft) {
        case .success(let normalized):
            draft = normalized
        case .failure(let err):
            draft = initialValue
            settingsToast?.showError(err.message)
        }
    }

    private func performReset() {
        guard let onReset else { return }
        switch onReset() {
        case .success(let outcome):
            let changed = outcome.changed || draft != outcome.value
            draft = outcome.value
            if changed {
                settingsToast?.showSuccess(NSLocalizedString("已恢复默认", comment: ""))
            }
        case .failure(let err):
            draft = initialValue
            settingsToast?.showError(err.message)
        }
    }
}

// MARK: - Unified Row Highlight (Global Search Jump Target)

@available(macOS 15, *)
extension ContainerValues {
    @Entry var settingsHighlightID: String? = nil
}

extension View {
    func settingsHighlightTarget(_ id: String, router: SettingsRouter, showsHighlight: Bool = true) -> some View {
        modifier(SettingsHighlightTargetModifier(id: id, router: router, showsHighlight: showsHighlight))
            .settingsHighlightID(id)
    }

    @ViewBuilder func settingsHighlightID(_ id: String) -> some View {
        if #available(macOS 15, *) {
            containerValue(\.settingsHighlightID, id)
        } else {
            self
        }
    }
}

extension EnvironmentValues {
    @Entry var settingsScrollProxy: ScrollViewProxy? = nil
}

private struct SettingsHighlightTargetModifier: ViewModifier {
    @Environment(\.settingsScrollProxy) private var proxy
    let id: String
    let router: SettingsRouter
    let showsHighlight: Bool
    @Environment(\.colorScheme) private var scheme

    @Environment(\.settingsPreparation) private var preparation

    private var isActiveTarget: Bool {
        preparation == .visible && router.highlightTargetID == id
    }

    func body(content: Content) -> some View {
        let highlighted = showsHighlight && isActiveTarget
        return content
            .id(id)
            .background {
                if highlighted {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(SolidWindowPalette.actionFill(scheme).opacity(scheme == .dark ? 0.16 : 0.10))
                        .padding(.horizontal, -8)
                        .padding(.vertical, -4)
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.25), value: highlighted)
            .task(id: isActiveTarget ? router.highlightNonce : nil) {
                guard isActiveTarget else { return }
                await Task.yield()
                guard !Task.isCancelled, isActiveTarget else { return }
                proxy?.scrollTo(id, anchor: .center)
                #if DEBUG
                router.didMountHighlight?(id, router.highlightNonce)
                #endif
            }
    }
}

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
    static let detailMinimumWidth = windowWidth - sidebarWidth - 1 // Thin split divider

    // MARK: Page & Card Layout
    static let headerHeight: CGFloat = 52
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
    static let rowActionGlyphSize: CGFloat = 15
    static let subtitleSpacing: CGFloat = 3

    // MARK: Controls
    static let controlHeight: CGFloat = 32
    static let inputHorizontalPadding: CGFloat = 12
    static let standardInputWidth: CGFloat = 260
    static let aliasInputWidth: CGFloat = 84
    static let hotkeyHorizontalPadding: CGFloat = 5
    // Only rows with a following checkbox or action need a shared leading edge.
    static var hotkeyColumnMinWidth: CGFloat {
        let prompt = L10n.text("录制快捷键") as NSString
        return max(114, ceil(prompt.size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width) + 2 * hotkeyHorizontalPadding)
    }
    static let searchFieldWidth: CGFloat = 220
    static let dialogWidthCompact: CGFloat = 480
    static let dialogWidthStandard: CGFloat = 520

    // MARK: Typography
    static let pageTitleSize: CGFloat = 16
    static let sectionHeaderSize: CGFloat = 13.5
    static let rowTitleSize: CGFloat = 14
    static let rowSubtitleSize: CGFloat = 12.5
    static let errorTextSize: CGFloat = 12.5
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
    let error: String?
    let label: Label
    let controls: Controls
    let checkbox: Checkbox
    @State private var hovered = false
    @FocusState private var actionFocused: Bool
    @Environment(\.isShortcutsSettingsPage) private var shortcutsPage

    init(title: String, actions: [SettingsMoreMenuItem] = [], record: SettingsRecordActions? = nil,
         editing: Bool = false, error: String? = nil,
         @ViewBuilder label: () -> Label, @ViewBuilder controls: () -> Controls,
         @ViewBuilder checkbox: () -> Checkbox = { EmptyView() }) {
        self.title = title
        self.actions = record?.items ?? actions
        self.record = record
        self.editing = editing
        self.error = error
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
        VStack(alignment: .leading, spacing: 4) {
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
            if let error {
                Text(error)
                    .font(.system(size: SettingsMetrics.errorTextSize))
                    .foregroundStyle(ThemeColor.kTextNegative)
                    .fixedSize(horizontal: false, vertical: true)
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

/// Shared inline status pill used across Permissions, Extensions, Plugins, and Shortcuts.
struct SettingsStatusBadge: View {
    enum Tone {
        case neutral
        case positive
        case warning
        case negative
    }

    let title: String
    var tone: Tone = .neutral
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Text(title)
            .font(.system(size: SettingsMetrics.badgeTextSize, weight: .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(minHeight: 24)
            .background(background, in: Capsule())
            .overlay {
                if tone == .neutral {
                    Capsule()
                        .strokeBorder(SolidWindowPalette.settingsButtonBorder(scheme, contrast: contrast), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .fixedSize()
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
        case .neutral: SolidWindowPalette.settingsButtonBackground(scheme)
        case .positive: ThemeColor.kBackgroundPositiveSubtle.color(for: scheme)
        case .warning: ThemeColor.kBackgroundWarningSubtle.color(for: scheme)
        case .negative: ThemeColor.kTextNegative.color(for: scheme).opacity(0.1)
        }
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
    func settingsTrailingIcon() -> some View {
        padding(.trailing, -(SettingsMetrics.rowActionSize - SettingsMetrics.rowActionGlyphSize) / 2)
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

private struct SettingsTooltip: View {
    let bubble: TooltipBubble
    let target: CGRect
    let size: CGSize

    var body: some View {
        Color.clear.frame(maxWidth: 320).overlay(alignment: .topLeading) {
            bubble
                .lineSpacing(bubble.text.contains("\n") ? 4 : 0)
                .alignmentGuide(.leading) { hint in
                    -max(0, min(target.midX - hint.width / 2, size.width - hint.width))
                }
                .alignmentGuide(.top) { hint in
                    let above = target.minY - hint.height - 3
                    return above >= SettingsPageLayout.headerHeight ? -above : -(target.maxY + 3)
                }
        }
    }
}

// MARK: - Unified Inline Keyword / Alias Editor

/// Shared monospaced alias editor used uniformly across Search Commands, Built-in Commands,
/// and Window Command Aliases.
struct SettingsAliasField<FocusID: Hashable>: View {
    let placeholder: String
    let accessibilityLabel: String
    let identifier: String?
    let initialValue: String
    let width: CGFloat
    var onErrorChange: ((String?) -> Void)? = nil
    var resetRequest: Int? = nil
    var focus: FocusState<FocusID?>.Binding
    let focusValue: FocusID
    let onCommit: (String) -> Result<String, CommandValidationError>
    var onReset: (() -> Result<(value: String, changed: Bool), CommandValidationError>)? = nil

    @State private var draft = ""
    @State private var error: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(SettingsToastModel.self) private var settingsToast: SettingsToastModel?

    private var focused: Bool { focus.wrappedValue == focusValue }

    var body: some View {
        field
            .onChange(of: error) { _, value in
                if let onErrorChange { onErrorChange(value) }
                else if let value { settingsToast?.showError(value) }
            }
            .onChange(of: resetRequest) { _, _ in performReset() }
            .onChange(of: initialValue, initial: true) { _, value in
                draft = value
                error = nil
            }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commit() }
            }
            .onChange(of: draft) { _, _ in error = nil }
    }

    @ViewBuilder
    private var field: some View {
        let padding: CGFloat = 6
        let font = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular)
        let overflow = focused && (draft as NSString).size(withAttributes: [.font: font]).width > width - 2 * padding
        let base = TextField(placeholder, text: $draft)
            .labelsHidden()
            .accessibilityLabel(accessibilityLabel)
            .textFieldStyle(.plain)
            .font(Font(font))
            .lineLimit(1)
            .truncationMode(.tail)
            .focused(focus, equals: focusValue)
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
            error = nil
        case .failure(let err):
            error = err.message
        }
    }

    private func performReset() {
        guard let onReset else { return }
        switch onReset() {
        case .success(let outcome):
            let changed = outcome.changed || draft != outcome.value
            draft = outcome.value
            error = nil
            if changed {
                settingsToast?.showSuccess(NSLocalizedString("已恢复默认", comment: ""))
            }
        case .failure(let err):
            error = err.message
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

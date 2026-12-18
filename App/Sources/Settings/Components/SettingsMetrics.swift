import AppKit
import SwiftUI
import Theme

/// Single source of truth for Settings window dimensions, typography, spacing, and control sizing.
/// Preserves Asky's existing control visuals while making layout and interactions uniform across every page.
enum SettingsMetrics {
    // MARK: Window & Split Panes
    static let windowWidth: CGFloat = 800
    static let windowInitialSize = NSSize(width: windowWidth, height: 760)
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
    static let rowSpacing: CGFloat = 12
    static let listIconSize: CGFloat = 16
    static let listIconSpacing: CGFloat = 8
    static let listTextInset = listIconSize + listIconSpacing
    static let rowActionSize: CGFloat = 28
    static let rowActionGlyphSize: CGFloat = 15
    static let subtitleSpacing: CGFloat = 3

    // MARK: Controls
    static let controlHeight: CGFloat = 32
    static let standardInputWidth: CGFloat = 260
    static let keywordInputWidth: CGFloat = 84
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
    static let badgeTextSize: CGFloat = 14
}

// MARK: - Unified Row & Label Primitives

enum SettingsShortcutLayout {
    case standalone, trailing, column
}

extension EnvironmentValues {
    @Entry var isShortcutsSettingsPage = false
    @Entry var shortcutLayout: SettingsShortcutLayout = .standalone
}

/// Reserve the action slot while hidden so hovering never shifts the input columns.
/// Only single-line callers opt into compact spacing. Rows with a preview use the full card insets.
struct SettingsCommandRow<Label: View, Controls: View, Checkbox: View>: View {
    let title: String
    let actions: [SettingsMoreMenuItem]
    let editing: Bool
    let error: String?
    let label: Label
    let controls: Controls
    let checkbox: Checkbox
    @State private var hovered = false
    @FocusState private var actionFocused: Bool
    @Environment(\.isShortcutsSettingsPage) private var shortcutsPage

    init(title: String, actions: [SettingsMoreMenuItem] = [], editing: Bool = false, error: String? = nil,
         @ViewBuilder label: () -> Label, @ViewBuilder controls: () -> Controls,
         @ViewBuilder checkbox: () -> Checkbox = { EmptyView() }) {
        self.title = title
        self.actions = actions
        self.editing = editing
        self.error = error
        self.label = label()
        self.controls = controls()
        self.checkbox = checkbox()
    }

    private var rowActions: some View {
        SettingsRowActions(items: actions, rowTitle: title)
            .focused($actionFocused)
            .opacity(hovered || editing || actionFocused ? 1 : 0)
    }

    var body: some View {
        let hasActions = actions.contains(where: \.isAvailableAction)
        let useColumn = shortcutsPage ? hasActions : Checkbox.self != EmptyView.self
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                HStack(spacing: SettingsMetrics.listIconSpacing) {
                    label
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !shortcutsPage && hasActions { rowActions }
                controls
                    .environment(\.shortcutLayout, useColumn ? .column : .trailing)
                if shortcutsPage {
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
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                    .foregroundStyle(subtitleColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Measure the localized prompt with space for the magnifier and input insets.
/// The same field keeps focus when resizing moves the actions to a second line.
struct SettingsToolbarBar<Trailing: View>: View {
    @Binding var query: String
    let focus: FocusState<Bool>.Binding
    let placeholder: String
    var placeholderTable: AppStringsTable = .localizable
    let searchIdentifier: String
    var trailingWhenStacked = false
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        let prompt = L10n.text(placeholder, table: placeholderTable)
        let textWidth = (prompt as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: SettingsMetrics.rowTitleSize)
        ]).width
        SettingsToolbarLayout(fieldWidth: max(SettingsMetrics.searchFieldWidth, ceil(textWidth) + 60),
                              trailingWhenStacked: trailingWhenStacked) {
            SettingsSearchField(
                query: $query,
                focus: focus,
                placeholder: prompt,
                identifier: searchIdentifier,
                surface: .settings
            )
            trailing()
        }
    }
}

struct SettingsToolbarLayout: Layout {
    let fieldWidth: CGFloat
    var trailingWhenStacked = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let actions = subviews.dropFirst().first?.sizeThatFits(.unspecified) ?? .zero
        let width = proposal.width ?? fieldWidth + 16 + actions.width
        let stacked = actions.width > 0 && fieldWidth + 16 + actions.width > width
        return CGSize(width: width, height: stacked
            ? SettingsMetrics.controlHeight + 12 + actions.height
            : max(SettingsMetrics.controlHeight, actions.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let actions = subviews.dropFirst().first
        let size = actions?.sizeThatFits(.unspecified) ?? .zero
        let stacked = size.width > 0 && fieldWidth + 16 + size.width > bounds.width
        let width = stacked ? bounds.width : min(fieldWidth, bounds.width)
        subviews.first?.place(at: bounds.origin, proposal: .init(width: width, height: SettingsMetrics.controlHeight))
        let actionX = stacked && !trailingWhenStacked ? bounds.minX : max(bounds.minX, bounds.maxX - size.width)
        actions?.place(at: CGPoint(x: actionX, y: bounds.maxY - size.height),
                       proposal: .init(width: min(size.width, bounds.width), height: size.height))
    }
}

/// Shared inline status pill used across Permissions, Extensions, Plugins, and Shortcuts.
struct SettingsStatusBadge: View {
    enum Tone {
        case neutral
        case positive
        case warning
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
        }
    }

    private var background: Color {
        switch tone {
        case .neutral: SolidWindowPalette.settingsButtonBackground(scheme)
        case .positive: ThemeColor.kBackgroundPositiveSubtle.color(for: scheme)
        case .warning: ThemeColor.kBackgroundWarningSubtle.color(for: scheme)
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

    func settingsCardRow(compact: Bool = false) -> some View {
        frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowMinHeight, alignment: .leading)
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .padding(.vertical, compact ? 6 : SettingsMetrics.rowVerticalPadding)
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

// MARK: - Unified Inline Keyword / Alias Editor

struct SettingsKeywordTip: PreferenceKey {
    struct Hint {
        let text: String
        let field: Anchor<CGRect>
    }

    static let defaultValue: Hint? = nil
    static func reduce(value: inout Hint?, nextValue: () -> Hint?) {
        value = nextValue() ?? value
    }
}

extension View {
    /// Draw above the scroll view so the first row's hint isn't clipped by its card.
    func settingsKeywordTooltip() -> some View {
        overlayPreferenceValue(SettingsKeywordTip.self) { tip in
            if let tip {
                GeometryReader { geometry in
                    let field = geometry[tip.field]
                    if field.midY >= SettingsPageLayout.headerHeight, field.midY <= geometry.size.height {
                        SettingsKeywordTooltip(text: tip.text, field: field, size: geometry.size)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

private struct SettingsKeywordTooltip: View {
    let text: String
    let field: CGRect
    let size: CGSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Color.clear.frame(maxWidth: 320).overlay(alignment: .topLeading) {
            Text(verbatim: text)
                .font(.system(size: 12))
                .foregroundStyle(ThemeColor.kText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(SolidWindowPalette.settingsDialogBackground(scheme), in: shape)
                .overlay(shape.strokeBorder(SolidWindowPalette.settingsDialogBorder(scheme, contrast: contrast)))
                .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                .alignmentGuide(.leading) { hint in
                    -max(0, min(field.midX - hint.width / 2, size.width - hint.width))
                }
                .alignmentGuide(.top) { hint in
                    let above = field.minY - hint.height - 3
                    return above >= SettingsPageLayout.headerHeight ? -above : -(field.maxY + 3)
                }
        }
    }
}

/// Shared monospaced trigger-keyword editor used uniformly across Search Commands, Built-in Commands,
/// and Window Command Aliases.
struct SettingsKeywordField<FocusID: Hashable>: View {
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
            .anchorPreference(key: SettingsKeywordTip.self, value: .bounds) { bounds in
                overflow ? .init(text: draft, field: bounds) : nil
            }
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
    func settingsHighlightTarget(_ id: String, router: SettingsRouter) -> some View {
        modifier(SettingsHighlightTargetModifier(id: id, router: router))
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
    @Environment(\.colorScheme) private var scheme

    private var isActiveTarget: Bool {
        router.highlightTargetID == id
    }

    func body(content: Content) -> some View {
        content
            .id(id)
            .background {
                if isActiveTarget {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(SolidWindowPalette.actionFill(scheme).opacity(scheme == .dark ? 0.16 : 0.10))
                        .padding(.horizontal, -8)
                        .padding(.vertical, -4)
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.25), value: isActiveTarget)
            .task(id: isActiveTarget ? router.highlightNonce : nil) {
                guard isActiveTarget else { return }
                await Task.yield()
                guard !Task.isCancelled, isActiveTarget else { return }
                proxy?.scrollTo(id, anchor: .center)
            }
    }
}

import AppKit
import SwiftUI
import Theme

/// Single source of truth for Settings window dimensions, typography, spacing, and control sizing.
/// Preserves Asky's existing control visuals while making layout and interactions uniform across every page.
enum SettingsMetrics {
    // MARK: Window & Split Panes
    static let windowInitialSize = NSSize(width: 940, height: 720)
    static let windowMinimumSize = NSSize(width: 840, height: 580)
    static let sidebarWidth: CGFloat = 232
    static let detailMinimumWidth: CGFloat = 580

    // MARK: Page & Card Layout
    static let headerHeight: CGFloat = 52
    static let contentHorizontalPadding: CGFloat = 24
    static let contentTopSpacing: CGFloat = 16
    static let contentBottomSpacing: CGFloat = 24
    static let sectionSpacing: CGFloat = 18
    static let sectionHeaderSpacing: CGFloat = 10
    static let cardCornerRadius: CGFloat = 12
    static let rowHorizontalPadding: CGFloat = 16
    static let rowVerticalPadding: CGFloat = 11
    static let rowMinHeight: CGFloat = 40
    static let rowSpacing: CGFloat = 12
    static let subtitleSpacing: CGFloat = 3

    // MARK: Controls
    static let controlHeight: CGFloat = 32
    static let standardInputWidth: CGFloat = 260
    static let keywordInputWidth: CGFloat = 88
    static let hotkeyRecorderWidth: CGFloat = 172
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

/// Unified toolbar row for searchable / segmented pages: Search field ALWAYS on the left,
/// segmented filter or actions ALWAYS on the right.
struct SettingsToolbarBar<Trailing: View>: View {
    @Binding var query: String
    let focus: FocusState<Bool>.Binding
    let placeholder: String
    var placeholderTable: AppStringsTable = .localizable
    let searchIdentifier: String
    var searchWidth: CGFloat? = SettingsMetrics.searchFieldWidth
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 16) {
            SettingsSearchField(
                query: $query,
                focus: focus,
                placeholder: placeholder,
                placeholderTable: placeholderTable,
                identifier: searchIdentifier,
                width: searchWidth
            )
            Spacer(minLength: 16)
            trailing()
        }
    }
}

extension SettingsToolbarBar where Trailing == EmptyView {
    init(
        query: Binding<String>,
        focus: FocusState<Bool>.Binding,
        placeholder: String,
        placeholderTable: AppStringsTable = .localizable,
        searchIdentifier: String,
        searchWidth: CGFloat? = nil
    ) {
        self._query = query
        self.focus = focus
        self.placeholder = placeholder
        self.placeholderTable = placeholderTable
        self.searchIdentifier = searchIdentifier
        self.searchWidth = searchWidth
        self.trailing = { EmptyView() }
    }
}

/// Shared inline status pill used across Permissions, Extensions, Plugins, and Shortcuts.
struct SettingsStatusBadge: View {
    enum Tone {
        case neutral
        case brand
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
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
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
        case .brand: SettingsPalette.brandTint(scheme)
        case .positive: ThemeColor.kTextPositive.color(for: scheme)
        case .warning: ThemeColor.kWarning.color(for: scheme)
        }
    }

    private var background: Color {
        switch tone {
        case .neutral: SolidWindowPalette.settingsButtonBackground(scheme)
        case .brand: SettingsPalette.brandTint(scheme).opacity(scheme == .dark ? 0.2 : 0.12)
        case .positive: ThemeColor.kBackgroundPositiveSubtle.color(for: scheme)
        case .warning: ThemeColor.kBackgroundWarningSubtle.color(for: scheme)
        }
    }
}

// MARK: - Unified Modal Dialog Form Card

/// Shared card container for centered Settings modal dialogs (Model, Alias, Plugin config).
struct SettingsDialogCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            content()
        }
        .settingsCardSurface(cornerRadius: SettingsMetrics.cardCornerRadius, style: .continuous)
    }
}

struct SettingsDialogCardRow<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
    }
}

struct SettingsDialogCardDivider: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Rectangle()
            .fill(SettingsPalette.separator(scheme))
            .frame(height: 1)
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
    }
}

// MARK: - Unified Inline Keyword / Alias Editor

/// Shared monospaced trigger-keyword editor used uniformly across Search Commands, Built-in Commands,
/// Clipboard Commands, and Window Command Aliases.
struct SettingsKeywordField<FocusID: Hashable>: View {
    let placeholder: String
    let accessibilityLabel: String
    let identifier: String?
    let initialValue: String
    let width: CGFloat
    var showsReset: Bool = true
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
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 8) {
                field
                if showsReset, onReset != nil {
                    SettingsButton(NSLocalizedString("恢复默认", comment: "")) {
                        performReset()
                    }
                }
            }
            if let error {
                Text(error)
                    .font(.system(size: SettingsMetrics.errorTextSize))
                    .foregroundStyle(ThemeColor.kTextNegative)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { draft = initialValue }
        .onChange(of: initialValue) { _, newValue in
            if !focused { draft = newValue }
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { commit() }
        }
        .onChange(of: draft) { _, _ in error = nil }
    }

    @ViewBuilder
    private var field: some View {
        let base = TextField(placeholder, text: $draft)
            .labelsHidden()
            .accessibilityLabel(accessibilityLabel)
            .textFieldStyle(.plain)
            .font(.system(size: 13.5, design: .monospaced))
            .focused(focus, equals: focusValue)
            .settingsInputSurface(scheme: scheme, focused: focused)
            .frame(width: width)
            .onSubmit(commit)
        if let identifier {
            base.accessibilityIdentifier(identifier)
        } else {
            base
        }
    }

    private func commit() {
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

extension View {
    func settingsHighlightTarget(_ id: String, router: SettingsRouter) -> some View {
        modifier(SettingsHighlightTargetModifier(id: id, router: router))
    }
}

private struct SettingsHighlightTargetModifier: ViewModifier {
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
                        .fill(SettingsPalette.brandTint(scheme).opacity(scheme == .dark ? 0.16 : 0.10))
                        .padding(.horizontal, -8)
                        .padding(.vertical, -4)
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.25), value: isActiveTarget)
    }
}

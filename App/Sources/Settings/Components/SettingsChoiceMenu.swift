import AppKit
import Contracts
import Observation
import SwiftUI
import Theme

enum SettingsChoiceLayout {
    static let triggerHeight: CGFloat = 32
    static let triggerCornerRadius: CGFloat = 8
    static let menuCornerRadius: CGFloat = 14
    static let menuPadding: CGFloat = 6
    static let rowSpacing: CGFloat = 2
    static let rowHeight: CGFloat = 32
    static let rowCornerRadius: CGFloat = 8
    static let rowHorizontalPadding: CGFloat = 10
    static let iconSize: CGFloat = 16
    static let iconSpacing: CGFloat = 8
    static let checkmarkSize: CGFloat = 12
    static let minMenuWidth: CGFloat = 136
    static let searchableMinMenuWidth: CGFloat = 220
    static let maxMenuWidth: CGFloat = 340
    static let maxMenuHeight: CGFloat = 320
    static let searchBarHeight: CGFloat = 30
    static let searchHeaderBottomPadding: CGFloat = 4
    static let dividerHeight: CGFloat = 0.5
    static let dividerInset: CGFloat = 8
    static let edgeMargin: CGFloat = 12
    static let openAnimationDuration: TimeInterval = 0.28
    static let closeAnimationDuration: TimeInterval = 0.22
    static let openFrameDelay: TimeInterval = 0.016
    static let closeTeardownDelay: TimeInterval = closeAnimationDuration + 0.04

    static var searchHeaderTotalHeight: CGFloat {
        menuPadding + searchBarHeight + searchHeaderBottomPadding + dividerHeight
    }

    static var openAnimation: Animation {
        .spring(response: openAnimationDuration, dampingFraction: 0.84)
    }

    static var closeAnimation: Animation {
        .spring(response: closeAnimationDuration, dampingFraction: 0.88)
    }
}

/// Placement and drawing must use the same dimensions, including for menus hosted outside Settings.
struct MenuRowMetrics: Equatable {
    let minimumWidth: CGFloat
    let height: CGFloat
    let fontSize: CGFloat
    let iconSlotWidth: CGFloat
    let iconSpacing: CGFloat

    var font: Font { .system(size: fontSize, weight: .medium) }
    var measurementFont: NSFont { .systemFont(ofSize: fontSize, weight: .medium) }

    static let settings = MenuRowMetrics(
        minimumWidth: 0, height: SettingsChoiceLayout.rowHeight, fontSize: 13,
        iconSlotWidth: SettingsChoiceLayout.iconSize, iconSpacing: SettingsChoiceLayout.iconSpacing
    )
}

struct SettingsChoiceOption: Identifiable {
    let id: Int
    let title: String
    let image: NSImage?
    let searchKeywords: String
    private let searchableText: String

    init(id: Int, title: String, image: NSImage? = nil, searchKeywords: String = "") {
        self.id = id
        self.title = title
        self.image = image
        self.searchKeywords = searchKeywords
        self.searchableText = searchKeywords.isEmpty ? title : "\(title) \(searchKeywords)"
    }

    func matches(tokens: [String]) -> Bool {
        tokens.allSatisfy { searchableText.localizedCaseInsensitiveContains($0) || PinyinMatcher.matches($0, in: searchableText) }
    }
}

struct SettingsChoiceMenuPlacement: Equatable {
    let menuRect: CGRect
    let alignment: Alignment
    let expandsUpward: Bool
    let isScrollable: Bool
    let collapsedTriggerWidth: CGFloat

    static func compute(
        triggerRect: CGRect,
        containerSize: CGSize,
        topInset: CGFloat,
        options: [SettingsChoiceOption],
        selectedIndex: Int,
        originalTriggerWidth: CGFloat,
        originalSelectedIndex: Int,
        searchable: Bool = false,
        menuRows: MenuRowMetrics = .settings
    ) -> SettingsChoiceMenuPlacement {
        let margin = SettingsChoiceLayout.edgeMargin
        let hasAnyImage = options.contains { $0.image != nil }
        let rowFont = menuRows.measurementFont
        let widestTitle = options.map { option in
            ceil((option.title as NSString).size(withAttributes: [.font: rowFont]).width)
        }.max() ?? 0

        let iconColumn: CGFloat = hasAnyImage ? (menuRows.iconSlotWidth + menuRows.iconSpacing) : 0
        let idealWidth = SettingsChoiceLayout.menuPadding * 2
            + SettingsChoiceLayout.rowHorizontalPadding * 2
            + iconColumn
            + widestTitle
            + 16
            + SettingsChoiceLayout.checkmarkSize
            + 8

        let effectiveMinWidth = max(menuRows.minimumWidth, SettingsChoiceLayout.minMenuWidth,
                                    searchable ? SettingsChoiceLayout.searchableMinMenuWidth : 0)
        let maxAllowedWidth = max(effectiveMinWidth, min(SettingsChoiceLayout.maxMenuWidth, containerSize.width - margin * 2))
        let menuWidth = min(maxAllowedWidth, max(triggerRect.width, max(effectiveMinWidth, idealWidth)))

        let count = max(1, options.count)
        let rowsHeight = CGFloat(count) * menuRows.height
            + CGFloat(max(0, count - 1)) * SettingsChoiceLayout.rowSpacing
        let naturalHeight = searchable
            ? SettingsChoiceLayout.searchHeaderTotalHeight + 4 + rowsHeight + SettingsChoiceLayout.menuPadding
            : rowsHeight + SettingsChoiceLayout.menuPadding * 2

        let geometry = SettingsMenuGeometry.resolve(
            triggerRect: triggerRect,
            containerSize: containerSize,
            topInset: topInset,
            menuWidth: menuWidth,
            naturalHeight: naturalHeight
        )
        let collapsedWidth = collapsedTriggerWidth(
            options: options,
            selectedIndex: selectedIndex,
            originalSelectedIndex: originalSelectedIndex,
            originalTriggerWidth: originalTriggerWidth,
            triggerRectWidth: triggerRect.width,
            menuWidth: menuWidth
        )

        return SettingsChoiceMenuPlacement(
            menuRect: geometry.menuRect,
            alignment: geometry.alignment,
            expandsUpward: geometry.expandsUpward,
            isScrollable: geometry.isScrollable,
            collapsedTriggerWidth: collapsedWidth
        )
    }

    static func collapsedTriggerWidth(
        options: [SettingsChoiceOption],
        selectedIndex: Int,
        originalSelectedIndex: Int,
        originalTriggerWidth: CGFloat,
        triggerRectWidth: CGFloat,
        menuWidth: CGFloat
    ) -> CGFloat {
        if selectedIndex == originalSelectedIndex || !options.indices.contains(selectedIndex) {
            return triggerRectWidth
        }
        let naturalOriginal = naturalTriggerWidth(for: options.indices.contains(originalSelectedIndex) ? options[originalSelectedIndex] : nil)
        let naturalSelected = naturalTriggerWidth(for: options[selectedIndex])
        if originalTriggerWidth < naturalOriginal - 1 {
            return originalTriggerWidth
        }
        return min(menuWidth, naturalSelected)
    }

    func withCollapsedTriggerWidth(_ width: CGFloat) -> SettingsChoiceMenuPlacement {
        SettingsChoiceMenuPlacement(
            menuRect: menuRect,
            alignment: alignment,
            expandsUpward: expandsUpward,
            isScrollable: isScrollable,
            collapsedTriggerWidth: width
        )
    }

    private static func naturalTriggerWidth(for option: SettingsChoiceOption?) -> CGFloat {
        guard let option else { return 64 }
        let titleWidth = ceil((option.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14)]).width)
        let iconWidth: CGFloat = option.image != nil ? (SettingsChoiceLayout.iconSize + 4) : 0
        // leading 8 + icon + title + spacing 4 + chevron 16 + trailing 5
        return 8 + iconWidth + titleWidth + 4 + 16 + 5
    }
}

struct SettingsChoiceTriggerLabel: View {
    let title: String
    let image: NSImage?
    let enabled: Bool

    var body: some View {
        HStack(spacing: 4) {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: SettingsChoiceLayout.iconSize, height: SettingsChoiceLayout.iconSize)
            }
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(enabled ? ThemeColor.kText : ThemeColor.kTextSubtlest)
                .lineLimit(1)
                .truncationMode(.tail)
            Image(mingCute: "chevron.down", size: 14)
                .foregroundStyle(enabled ? ThemeColor.kIconSubtle : ThemeColor.kTextSubtlest)
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
        }
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .frame(height: SettingsChoiceLayout.triggerHeight)
        .contentShape(RoundedRectangle(cornerRadius: SettingsChoiceLayout.triggerCornerRadius, style: .continuous))
    }
}

struct SettingsChoiceTriggerButtonStyle: ButtonStyle {
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: SettingsChoiceLayout.triggerCornerRadius, style: .continuous)
        let showHover = hovered && enabled

        configuration.label
            .background {
                shape
                    .fill(ThemeColor.kInteractionHover)
                    .opacity(showHover ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .overlay {
                if contrast == .increased && showHover {
                    shape
                        .strokeBorder(SolidWindowPalette.inputBorder(scheme, contrast: contrast), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(.interaction, shape)
            .opacity(enabled ? 1 : 0.55)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: showHover)
            .onHover { hovered = $0 }
    }
}

struct SettingsChoiceRowButtonStyle: ButtonStyle {
    let keyboardHighlighted: Bool
    var cornerRadius: CGFloat = SettingsChoiceLayout.rowCornerRadius
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let highlighted = enabled && (hovered || keyboardHighlighted)
        let shape = RoundedRectangle(cornerRadius: cornerRadius)

        configuration.label
            .frame(maxWidth: .infinity)
            .contentShape(.rect(cornerRadius: cornerRadius))
            .overlay {
                if highlighted {
                    shape.fill(InteractionHighlight.hoverFill(for: scheme))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
            .onHover { hovered = $0 }
    }
}

/// Captures a `SettingsChoice` trigger's AppKit view for exact window-space positioning
/// and provides a typed inspection hook for native Settings regression tests.
@MainActor
final class SettingsChoiceAnchorView: NSView {
    var itemTitles: [String] = []
    var selectedIndex: Int = -1
    var isMenuOpen: Bool = false
    var openAction: (() -> Void)?
    var selectAction: ((Int) -> Void)?
    var closeAction: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func openMenu() {
        openAction?()
    }

    func selectItem(at index: Int) {
        selectAction?(index)
    }

    func closeMenu() {
        closeAction?()
    }

    func resolveWindowPlacement() -> (window: NSWindow, contentView: NSView, rect: CGRect, topInset: CGFloat)? {
        resolveSettingsMenuWindowPlacement()
    }
}

@MainActor
final class SettingsChoiceAnchorBox {
    weak var view: SettingsChoiceAnchorView?
}

struct SettingsChoiceAnchorReader: NSViewRepresentable {
    let box: SettingsChoiceAnchorBox
    let titles: [String]
    let selectedIndex: Int
    let isMenuOpen: Bool
    let onOpen: () -> Void
    let onSelect: (Int) -> Void
    let onClose: () -> Void

    func makeNSView(context: Context) -> SettingsChoiceAnchorView {
        let view = SettingsChoiceAnchorView()
        update(view)
        return view
    }

    func updateNSView(_ view: SettingsChoiceAnchorView, context: Context) {
        update(view)
    }

    private func update(_ view: SettingsChoiceAnchorView) {
        box.view = view
        view.itemTitles = titles
        view.selectedIndex = selectedIndex
        view.isMenuOpen = isMenuOpen
        view.openAction = onOpen
        view.selectAction = onSelect
        view.closeAction = onClose
    }
}

@MainActor @Observable
final class SettingsChoiceOverlayModel {
    let id: UUID
    let options: [SettingsChoiceOption]
    let triggerRect: CGRect
    let containerSize: CGSize
    let topInset: CGFloat
    let menuRows: MenuRowMetrics
    let hasAnyImage: Bool
    let searchable: Bool
    let searchPlaceholder: String
    let originalSelectedIndex: Int
    let actionTitle: String?
    var selectedIndex: Int {
        didSet {
            if selectedIndex != cachedSelectedIndexForWidth {
                cachedSelectedIndexForWidth = selectedIndex
                cachedCollapsedTriggerWidth = SettingsChoiceMenuPlacement.collapsedTriggerWidth(
                    options: options,
                    selectedIndex: selectedIndex,
                    originalSelectedIndex: originalSelectedIndex,
                    originalTriggerWidth: triggerRect.width,
                    triggerRectWidth: triggerRect.width,
                    menuWidth: basePlacement.menuRect.width
                )
            }
        }
    }
    var highlightedIndex: Int
    var keyboardNavigationActive: Bool = false
    var isExpanded: Bool = false
    var isClosing: Bool = false
    var searchQuery: String = "" {
        didSet {
            if searchQuery != oldValue {
                refreshFilteredOptions()
            }
        }
    }
    private(set) var filteredOptions: [SettingsChoiceOption]
    private(set) var filteredListRevision: Int = 0
    @ObservationIgnored private var lastSearchTokens: [String] = []
    @ObservationIgnored var lastHoveredID: Int?
    @ObservationIgnored private let basePlacement: SettingsChoiceMenuPlacement
    @ObservationIgnored private var cachedSelectedIndexForWidth: Int
    @ObservationIgnored private var cachedCollapsedTriggerWidth: CGFloat
    let onSelect: (Int) -> Void
    let onRequestClose: () -> Void

    init(
        id: UUID = UUID(),
        options: [SettingsChoiceOption],
        selectedIndex: Int,
        actionTitle: String? = nil,
        triggerRect: CGRect,
        containerSize: CGSize,
        topInset: CGFloat,
        searchable: Bool = false,
        menuRows: MenuRowMetrics = .settings,
        searchPlaceholder: String = NSLocalizedString("搜索…", comment: ""),
        onSelect: @escaping (Int) -> Void,
        onRequestClose: @escaping () -> Void
    ) {
        self.id = id
        self.options = options
        self.filteredOptions = options
        self.searchable = searchable
        self.searchPlaceholder = searchPlaceholder
        self.actionTitle = actionTitle
        self.originalSelectedIndex = selectedIndex
        self.selectedIndex = selectedIndex
        self.highlightedIndex = options.indices.contains(selectedIndex) ? selectedIndex : (options.first?.id ?? 0)
        self.triggerRect = triggerRect
        self.containerSize = containerSize
        self.topInset = topInset
        self.menuRows = menuRows
        self.hasAnyImage = options.contains { $0.image != nil }
        let computed = SettingsChoiceMenuPlacement.compute(
            triggerRect: triggerRect,
            containerSize: containerSize,
            topInset: topInset,
            options: options,
            selectedIndex: selectedIndex,
            originalTriggerWidth: triggerRect.width,
            originalSelectedIndex: selectedIndex,
            searchable: searchable,
            menuRows: menuRows
        )
        self.basePlacement = computed
        self.cachedSelectedIndexForWidth = selectedIndex
        self.cachedCollapsedTriggerWidth = computed.collapsedTriggerWidth
        self.onSelect = onSelect
        self.onRequestClose = onRequestClose
    }

    var placement: SettingsChoiceMenuPlacement {
        if cachedCollapsedTriggerWidth == basePlacement.collapsedTriggerWidth {
            return basePlacement
        }
        return basePlacement.withCollapsedTriggerWidth(cachedCollapsedTriggerWidth)
    }

    var currentOption: SettingsChoiceOption? {
        options.indices.contains(selectedIndex) ? options[selectedIndex] : options.first
    }

    var activeSelectionID: Int? {
        if filteredOptions.contains(where: { $0.id == highlightedIndex }) {
            return highlightedIndex
        }
        return filteredOptions.first?.id
    }

    func moveHighlight(delta: Int) {
        guard !filteredOptions.isEmpty else { return }
        let anchorID: Int
        if keyboardNavigationActive {
            anchorID = highlightedIndex
        } else if let hovered = lastHoveredID, filteredOptions.contains(where: { $0.id == hovered }) {
            anchorID = hovered
        } else if filteredOptions.contains(where: { $0.id == selectedIndex }) {
            anchorID = selectedIndex
        } else {
            anchorID = highlightedIndex
        }

        let nextPosition: Int
        if let currentPos = filteredOptions.firstIndex(where: { $0.id == anchorID }) {
            nextPosition = (currentPos + delta + filteredOptions.count) % filteredOptions.count
        } else {
            nextPosition = delta >= 0 ? 0 : filteredOptions.count - 1
        }
        keyboardNavigationActive = true
        highlightedIndex = filteredOptions[nextPosition].id
    }

    private func refreshFilteredOptions() {
        let tokens = searchQuery
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        if tokens.isEmpty {
            filteredOptions = options
            if options.indices.contains(selectedIndex) {
                highlightedIndex = selectedIndex
            } else if let first = options.first {
                highlightedIndex = first.id
            }
        } else {
            filteredOptions = options.filter { $0.matches(tokens: tokens) }
            if !filteredOptions.contains(where: { $0.id == highlightedIndex }),
               let first = filteredOptions.first {
                highlightedIndex = first.id
            }
        }
        if tokens != lastSearchTokens {
            lastSearchTokens = tokens
            filteredListRevision &+= 1
        }
    }
}

private struct SettingsChoiceRowView: View {
    let option: SettingsChoiceOption
    let menuRows: MenuRowMetrics
    let hasAnyImage: Bool
    let isSelected: Bool
    let isKeyboardHighlighted: Bool
    let onSelect: (Int) -> Void
    let onHover: (Int) -> Void

    var body: some View {
        Button {
            onSelect(option.id)
        } label: {
            HStack(spacing: 0) {
                if hasAnyImage {
                    Group {
                        if let image = option.image {
                            Image(nsImage: image)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                        } else {
                            Color.clear
                        }
                    }
                    .frame(width: SettingsChoiceLayout.iconSize, height: SettingsChoiceLayout.iconSize)
                    .frame(width: menuRows.iconSlotWidth)
                    .padding(.trailing, menuRows.iconSpacing)
                }
                Text(option.title)
                    .font(menuRows.font)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                Spacer(minLength: 16)
                Image(mingCute: "checkmark", size: SettingsChoiceLayout.checkmarkSize)
                    .frame(width: SettingsChoiceLayout.checkmarkSize, height: SettingsChoiceLayout.checkmarkSize)
                    .opacity(isSelected ? 1 : 0)
                    .accessibilityHidden(!isSelected)
            }
            .foregroundStyle(ThemeColor.kText)
            .padding(.horizontal, SettingsChoiceLayout.rowHorizontalPadding)
            .frame(height: menuRows.height)
        }
        .buttonStyle(SettingsChoiceRowButtonStyle(keyboardHighlighted: isKeyboardHighlighted))
        .onHover { hovering in
            if hovering {
                onHover(option.id)
            }
        }
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("settings-choice-option-\(option.id)")
    }
}

/// A single Select surface resizes from its trigger while the two labels crossfade.
struct SettingsChoiceSurface<Trigger: View, Menu: View>: View {
    let isExpanded: Bool
    let triggerSize: CGSize
    let menuSize: CGSize
    let alignment: Alignment
    var showsCollapsedSurface = true
    @ViewBuilder let trigger: () -> Trigger
    @ViewBuilder let menu: () -> Menu
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var useNativeLiquidGlass: Bool {
        if #available(macOS 26, *) {
            return !SurfaceCompatibility.useLegacyMaterial && !reduceTransparency && contrast != .increased
        }
        return false
    }

    private var morphAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return isExpanded ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation
    }

    var body: some View {
        let size = isExpanded ? menuSize : triggerSize
        let shape = RoundedRectangle(cornerRadius: SettingsChoiceLayout.menuCornerRadius, style: .continuous)
        Group {
            if #available(macOS 26, *), useNativeLiquidGlass {
                GlassEffectContainer {
                    shape
                        .fill(.clear)
                        .frame(width: size.width, height: size.height)
                        .glassEffect(.regular, in: shape)
                        .overlay(alignment: alignment) { content(size: size).clipShape(shape) }
                        .glassEffect(.identity)
                }
            } else {
                content(size: size)
                    .clipShape(shape)
                    .nativeGlassBackground(in: shape)
                    .legacyFloatingShadow()
            }
        }
        .opacity(isExpanded || showsCollapsedSurface ? 1 : 0)
        .animation(morphAnimation, value: isExpanded)
        .frame(width: menuSize.width, height: menuSize.height, alignment: alignment)
    }

    private func content(size: CGSize) -> some View {
        ZStack(alignment: alignment) {
            if isExpanded {
                menu().transition(.opacity)
            } else {
                trigger().transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height, alignment: alignment)
    }
}

private struct SettingsChoiceOverlayView: View {
    @Bindable var model: SettingsChoiceOverlayModel
    let triggerLabel: AnyView?

    var body: some View {
        let placement = model.placement
        ZStack(alignment: .topLeading) {
            Color.clear
            SettingsChoiceSurface(
                isExpanded: model.isExpanded,
                triggerSize: CGSize(width: placement.collapsedTriggerWidth, height: model.triggerRect.height),
                menuSize: placement.menuRect.size,
                alignment: placement.alignment
            ) {
                collapsedTrigger(width: placement.collapsedTriggerWidth)
            } menu: {
                SettingsChoiceMenuContent(model: model)
            }
            .position(x: placement.menuRect.midX, y: placement.menuRect.midY)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .allowsHitTesting(!model.isClosing)
    }

    private func collapsedTrigger(width: CGFloat) -> some View {
        Group {
            if let triggerLabel {
                triggerLabel
            } else {
                SettingsChoiceTriggerLabel(
                    title: model.actionTitle ?? model.currentOption?.title ?? "",
                    image: model.currentOption?.image,
                    enabled: true
                )
            }
        }
        .frame(width: width, height: model.triggerRect.height)
    }
}

struct SettingsChoiceSearchHeader: View {
    @Binding var query: String
    let placeholder: String
    var accessibilityLabel: String? = nil
    let canFocus: () -> Bool
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            SettingsChoiceMenuDivider()
                .padding(.horizontal, SettingsChoiceLayout.dividerInset)
        }
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(mingCute: "magnifyingglass", size: 13)
                .foregroundStyle(ThemeColor.kIconSubtle)
                .accessibilityHidden(true)
            TextField(placeholder, text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(ThemeColor.kText)
                .focused($searchFocused)
                .accessibilityLabel(accessibilityLabel ?? placeholder)
                .accessibilityIdentifier("settings-choice-search")
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(mingCute: "xmark.circle.fill", size: 13)
                        .foregroundStyle(ThemeColor.kIconSubtle)
                }
                .buttonStyle(.pressless)
                .accessibilityLabel(NSLocalizedString("清除搜索", comment: ""))
                .accessibilityIdentifier("settings-choice-search-clear")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: SettingsChoiceLayout.searchBarHeight)
        .background(
            RoundedRectangle(cornerRadius: SettingsChoiceLayout.rowCornerRadius)
                .fill(ThemeColor.kBackgroundNeutral)
        )
        .padding(.horizontal, SettingsChoiceLayout.menuPadding)
        .padding(.top, SettingsChoiceLayout.menuPadding)
        .padding(.bottom, SettingsChoiceLayout.searchHeaderBottomPadding)
        .onAppear {
            DispatchQueue.main.async {
                if canFocus() { searchFocused = true }
            }
        }
    }
}

struct SettingsChoiceMenuDivider: View {
    var body: some View {
        Rectangle()
            .fill(ThemeColor.kBorder)
            .frame(height: SettingsChoiceLayout.dividerHeight)
            .accessibilityHidden(true)
    }
}

/// Menu body shared by standalone choices and the composer's existing glass surface.
struct SettingsChoiceMenuContent: View {
    @Bindable var model: SettingsChoiceOverlayModel

    var body: some View {
        let placement = model.placement
        if model.searchable {
            VStack(spacing: 0) {
                SettingsChoiceSearchHeader(query: $model.searchQuery, placeholder: model.searchPlaceholder) {
                    model.isExpanded && !model.isClosing
                }
                searchableListContent
            }
            .frame(width: placement.menuRect.width, height: placement.menuRect.height, alignment: .top)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings-choice-menu")
        } else if placement.isScrollable {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: SettingsChoiceLayout.rowSpacing) {
                        optionRows(model.options)
                    }
                    .padding(SettingsChoiceLayout.menuPadding)
                }
                .scrollIndicators(.hidden)
                .actionArrowCursor()
                .frame(width: placement.menuRect.width, height: placement.menuRect.height)
                .onAppear {
                    if model.options.indices.contains(model.selectedIndex) {
                        proxy.scrollTo(model.selectedIndex, anchor: .center)
                    }
                }
                .onChange(of: model.highlightedIndex) { _, next in
                    if model.keyboardNavigationActive {
                        proxy.scrollTo(next, anchor: .center)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings-choice-menu")
        } else {
            VStack(alignment: .leading, spacing: SettingsChoiceLayout.rowSpacing) {
                optionRows(model.options)
            }
            .padding(SettingsChoiceLayout.menuPadding)
            .actionArrowCursor()
            .frame(width: placement.menuRect.width, height: placement.menuRect.height)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings-choice-menu")
        }
    }

    @ViewBuilder
    private var searchableListContent: some View {
        if model.filteredOptions.isEmpty {
            Text(NSLocalizedString("无匹配结果", comment: ""))
                .font(.system(size: 13))
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .actionArrowCursor()
                .accessibilityIdentifier("settings-choice-empty")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    Group {
                        if model.filteredOptions.count <= 40 {
                            VStack(alignment: .leading, spacing: SettingsChoiceLayout.rowSpacing) {
                                optionRows(model.filteredOptions)
                            }
                        } else {
                            LazyVStack(alignment: .leading, spacing: SettingsChoiceLayout.rowSpacing) {
                                optionRows(model.filteredOptions)
                            }
                        }
                    }
                    .padding(.horizontal, SettingsChoiceLayout.menuPadding)
                    .padding(.top, 4)
                    .padding(.bottom, SettingsChoiceLayout.menuPadding)
                }
                .scrollIndicators(.hidden)
                .actionArrowCursor()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onAppear {
                    if model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       model.options.indices.contains(model.selectedIndex) {
                        proxy.scrollTo(model.selectedIndex, anchor: .center)
                    }
                }
                .onChange(of: model.highlightedIndex) { _, next in
                    if model.keyboardNavigationActive {
                        proxy.scrollTo(next, anchor: .center)
                    }
                }
            }
            .id(model.filteredListRevision)
        }
    }

    @ViewBuilder
    private func optionRows(_ items: [SettingsChoiceOption]) -> some View {
        ForEach(items) { option in
            SettingsChoiceRowView(
                option: option,
                menuRows: model.menuRows,
                hasAnyImage: model.hasAnyImage,
                isSelected: option.id == model.selectedIndex,
                isKeyboardHighlighted: model.keyboardNavigationActive && option.id == model.highlightedIndex,
                onSelect: model.onSelect,
                onHover: { id in
                    model.lastHoveredID = id
                    if model.keyboardNavigationActive {
                        model.keyboardNavigationActive = false
                    }
                }
            )
            .id(option.id)
        }
    }
}

/// Topmost window overlay hosting a single morphing `SettingsChoice` menu.
@MainActor
final class SettingsChoiceOverlay: NSView {
    let model: SettingsChoiceOverlayModel
    private let hostingView: NSHostingView<SettingsChoiceOverlayView>

    init(model: SettingsChoiceOverlayModel, triggerLabel: AnyView?) {
        self.model = model
        self.hostingView = NSHostingView(rootView: SettingsChoiceOverlayView(model: model, triggerLabel: triggerLabel))
        super.init(frame: .zero)
        setAccessibilityIdentifier("settings-choice-overlay")
        hostingView.safeAreaRegions = []
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func containsWindowPoint(_ pointInWindow: NSPoint) -> Bool {
        containsSettingsMenuWindowPoint(pointInWindow, menuRect: model.placement.menuRect)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !model.isClosing, containsSettingsMenuSuperviewPoint(point, menuRect: model.placement.menuRect) else { return nil }
        return super.hitTest(point)
    }
}

struct SettingsMenuGeometry {
    let menuRect: CGRect
    let alignment: Alignment
    let expandsUpward: Bool
    let isScrollable: Bool

    static func resolve(
        triggerRect: CGRect,
        containerSize: CGSize,
        topInset: CGFloat,
        menuWidth: CGFloat,
        naturalHeight: CGFloat
    ) -> SettingsMenuGeometry {
        let margin = SettingsChoiceLayout.edgeMargin
        let topLimit = max(margin, topInset + 8)
        let spaceBelow = max(triggerRect.height, containerSize.height - margin - triggerRect.minY)
        let spaceAbove = max(triggerRect.height, triggerRect.maxY - topLimit)

        let expandsUpward: Bool
        let availableHeight: CGFloat
        if naturalHeight <= spaceBelow || spaceBelow >= spaceAbove {
            expandsUpward = false
            availableHeight = spaceBelow
        } else {
            expandsUpward = true
            availableHeight = spaceAbove
        }

        let maxHeight = min(availableHeight, SettingsChoiceLayout.maxMenuHeight)
        let menuHeight = max(triggerRect.height, min(naturalHeight, maxHeight))
        let isScrollable = naturalHeight > menuHeight + 0.5

        let horizontal: HorizontalAlignment
        let minX: CGFloat
        if triggerRect.maxX - menuWidth >= margin {
            horizontal = .trailing
            minX = triggerRect.maxX - menuWidth
        } else if triggerRect.minX + menuWidth <= containerSize.width - margin {
            horizontal = .leading
            minX = triggerRect.minX
        } else {
            horizontal = .trailing
            minX = max(margin, min(containerSize.width - margin - menuWidth, triggerRect.maxX - menuWidth))
        }

        let vertical: VerticalAlignment = expandsUpward ? .bottom : .top
        let rawMinY = expandsUpward ? (triggerRect.maxY - menuHeight) : triggerRect.minY
        let minY = max(topLimit, min(containerSize.height - margin - menuHeight, rawMinY))

        return SettingsMenuGeometry(
            menuRect: CGRect(x: round(minX), y: round(minY), width: ceil(menuWidth), height: ceil(menuHeight)),
            alignment: Alignment(horizontal: horizontal, vertical: vertical),
            expandsUpward: expandsUpward,
            isScrollable: isScrollable
        )
    }
}

extension NSView {
    @MainActor
    func resolveSettingsMenuWindowPlacement() -> (window: NSWindow, contentView: NSView, rect: CGRect, topInset: CGFloat)? {
        guard let window, let contentView = window.contentView else { return nil }
        let inWindow = convert(bounds, to: nil)
        let inContent = contentView.convert(inWindow, from: nil)
        let swiftUIRect = contentView.isFlipped
            ? inContent
            : CGRect(x: inContent.minX, y: contentView.bounds.height - inContent.maxY, width: inContent.width, height: inContent.height)
        let layoutTopInset = max(0, contentView.bounds.height - window.contentLayoutRect.maxY)
        return (window, contentView, swiftUIRect, max(layoutTopInset, contentView.safeAreaInsets.top))
    }

    @MainActor
    func containsSettingsMenuWindowPoint(_ pointInWindow: NSPoint, menuRect: CGRect) -> Bool {
        let local = convert(pointInWindow, from: nil)
        let swiftUIPoint = isFlipped ? local : CGPoint(x: local.x, y: bounds.height - local.y)
        return menuRect.contains(swiftUIPoint)
    }

    @MainActor
    func containsSettingsMenuSuperviewPoint(_ point: NSPoint, menuRect: CGRect) -> Bool {
        let local = convert(point, from: superview)
        let swiftUIPoint = isFlipped ? local : CGPoint(x: local.x, y: bounds.height - local.y)
        return menuRect.contains(swiftUIPoint)
    }
}

@MainActor
final class SettingsMenuSessionController<Overlay: NSView> {
    final class Session {
        let id: UUID
        weak var window: NSWindow?
        let overlay: Overlay
        let isClosing: () -> Bool
        let setClosing: (Bool) -> Void
        let setExpanded: (Bool) -> Void
        let containsWindowPoint: (NSPoint) -> Bool
        let isScrollable: () -> Bool
        let shouldIgnoreKeyDown: () -> Bool
        let onMoveHighlight: (Int) -> Void
        let onConfirm: (Bool) -> Bool
        let onDismissed: () -> Void
        var monitor: Any?
        var observers: [NSObjectProtocol] = []

        init(
            id: UUID,
            window: NSWindow,
            overlay: Overlay,
            isClosing: @escaping () -> Bool,
            setClosing: @escaping (Bool) -> Void,
            setExpanded: @escaping (Bool) -> Void,
            containsWindowPoint: @escaping (NSPoint) -> Bool,
            isScrollable: @escaping () -> Bool,
            shouldIgnoreKeyDown: @escaping () -> Bool,
            onMoveHighlight: @escaping (Int) -> Void,
            onConfirm: @escaping (Bool) -> Bool,
            onDismissed: @escaping () -> Void
        ) {
            self.id = id
            self.window = window
            self.overlay = overlay
            self.isClosing = isClosing
            self.setClosing = setClosing
            self.setExpanded = setExpanded
            self.containsWindowPoint = containsWindowPoint
            self.isScrollable = isScrollable
            self.shouldIgnoreKeyDown = shouldIgnoreKeyDown
            self.onMoveHighlight = onMoveHighlight
            self.onConfirm = onConfirm
            self.onDismissed = onDismissed
        }
    }

    private(set) var activeSession: Session?

    var activeOverlay: Overlay? { activeSession?.overlay }

    func isActive(sessionID: UUID) -> Bool { activeSession?.id == sessionID }

    func mount(session: Session, in contentView: NSView, onOpenChanged: @escaping (Bool) -> Void) {
        let overlay = session.overlay
        overlay.frame = contentView.bounds
        overlay.autoresizingMask = [.width, .height]
        contentView.addSubview(overlay, positioned: .above, relativeTo: nil)
        contentView.layoutSubtreeIfNeeded()
        overlay.displayIfNeeded()
        CATransaction.flush()

        activeSession = session
        onOpenChanged(true)
        installMonitors(for: session)

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            session.setExpanded(true)
        } else {
            let sessionID = session.id
            DispatchQueue.main.asyncAfter(deadline: .now() + SettingsChoiceLayout.openFrameDelay) { [weak self] in
                guard let self, self.activeSession?.id == sessionID, !session.isClosing() else { return }
                withAnimation(SettingsChoiceLayout.openAnimation) {
                    session.setExpanded(true)
                }
            }
        }
    }

    func dismiss(sessionID: UUID? = nil, animated: Bool) {
        guard let session = activeSession else { return }
        if let sessionID, session.id != sessionID { return }
        if session.isClosing() {
            if !animated { teardownImmediately() }
            return
        }

        removeMonitors(for: session)
        let shouldAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !shouldAnimate {
            teardownImmediately()
            return
        }

        session.setClosing(true)
        withAnimation(SettingsChoiceLayout.closeAnimation) {
            session.setExpanded(false)
        }
        let closingID = session.id
        DispatchQueue.main.asyncAfter(deadline: .now() + SettingsChoiceLayout.closeTeardownDelay) { [weak self] in
            guard let self, self.activeSession?.id == closingID else { return }
            self.teardownImmediately()
        }
    }

    func teardownImmediately() {
        guard let session = activeSession else { return }
        activeSession = nil
        removeMonitors(for: session)
        session.overlay.removeFromSuperview()
        session.onDismissed()
    }

    private func installMonitors(for session: Session) {
        let sessionID = session.id
        let center = NotificationCenter.default
        if let window = session.window {
            let names: [Notification.Name] = [
                NSWindow.didResignKeyNotification,
                NSWindow.willCloseNotification,
                NSWindow.didResizeNotification,
            ]
            session.observers = names.map { name in
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.dismiss(sessionID: sessionID, animated: false) }
                }
            }
        }

        session.monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]
        ) { [weak self] event in
            let consumed: Bool = MainActor.assumeIsolated {
                guard let self, let current = self.activeSession, current.id == sessionID,
                      !current.isClosing() else { return false }
                let sameWindow = event.window != nil && event.window === current.window

                switch event.type {
                case .leftMouseDown, .rightMouseDown:
                    if sameWindow && current.containsWindowPoint(event.locationInWindow) { return false }
                    self.dismiss(sessionID: sessionID, animated: true)
                    return sameWindow

                case .scrollWheel:
                    if sameWindow && current.containsWindowPoint(event.locationInWindow) {
                        return !current.isScrollable()
                    }
                    self.dismiss(sessionID: sessionID, animated: true)
                    return false

                case .keyDown:
                    guard sameWindow || event.window == nil else { return false }
                    if current.shouldIgnoreKeyDown() { return false }
                    switch event.keyCode {
                    case 53, 48: // Escape, Tab
                        self.dismiss(sessionID: sessionID, animated: true)
                        return true
                    case 126: // Up arrow
                        current.onMoveHighlight(-1)
                        return true
                    case 125: // Down arrow
                        current.onMoveHighlight(1)
                        return true
                    case 36, 76: // Return, Keypad Enter
                        return current.onConfirm(false)
                    case 49: // Space
                        return current.onConfirm(true)
                    default:
                        return false
                    }

                default:
                    return false
                }
            }
            return consumed ? nil : event
        }
    }

    private func removeMonitors(for session: Session) {
        if let monitor = session.monitor {
            NSEvent.removeMonitor(monitor)
            session.monitor = nil
        }
        let center = NotificationCenter.default
        for observer in session.observers {
            center.removeObserver(observer)
        }
        session.observers = []
    }
}

@MainActor
final class SettingsChoicePresenter {
    static let shared = SettingsChoicePresenter()

    private let sessions = SettingsMenuSessionController<SettingsChoiceOverlay>()

    func isActive(sessionID: UUID) -> Bool { sessions.isActive(sessionID: sessionID) }

    var activeOverlay: SettingsChoiceOverlay? { sessions.activeOverlay }

    @discardableResult
    func present(
        from anchor: SettingsChoiceAnchorView,
        options: [SettingsChoiceOption],
        selectedIndex: Int,
        actionTitle: String? = nil,
        triggerLabel: AnyView? = nil,
        searchable: Bool = false,
        menuRows: MenuRowMetrics = .settings,
        searchPlaceholder: String = NSLocalizedString("搜索…", comment: ""),
        onSelect: @escaping (Int) -> Void,
        onOpenChanged: @escaping (Bool) -> Void
    ) -> UUID? {
        guard !options.isEmpty,
              let resolved = anchor.resolveWindowPlacement() else { return nil }

        sessions.teardownImmediately()
        SettingsMoreMenuPresenter.shared.dismiss(animated: false)

        let sessionID = UUID()
        let model = SettingsChoiceOverlayModel(
            id: sessionID,
            options: options,
            selectedIndex: selectedIndex,
            actionTitle: actionTitle,
            triggerRect: resolved.rect,
            containerSize: resolved.contentView.bounds.size,
            topInset: resolved.topInset,
            searchable: searchable,
            menuRows: menuRows,
            searchPlaceholder: searchPlaceholder,
            onSelect: { [weak self] index in
                self?.choose(index: index, sessionID: sessionID, apply: onSelect)
            },
            onRequestClose: { [weak self] in
                self?.dismiss(sessionID: sessionID, animated: true)
            }
        )

        let overlay = SettingsChoiceOverlay(model: model, triggerLabel: triggerLabel)
        let window = resolved.window
        let session = SettingsMenuSessionController<SettingsChoiceOverlay>.Session(
            id: sessionID,
            window: window,
            overlay: overlay,
            isClosing: { model.isClosing },
            setClosing: { model.isClosing = $0 },
            setExpanded: { model.isExpanded = $0 },
            containsWindowPoint: { overlay.containsWindowPoint($0) },
            isScrollable: { model.placement.isScrollable },
            shouldIgnoreKeyDown: { [weak window] in
                model.searchable && (window?.firstResponder as? NSTextView)?.hasMarkedText() == true
            },
            onMoveHighlight: { model.moveHighlight(delta: $0) },
            onConfirm: { [weak self] isSpace in
                if isSpace && model.searchable { return false }
                if let targetID = model.activeSelectionID {
                    self?.choose(index: targetID, sessionID: sessionID, apply: onSelect)
                } else {
                    self?.dismiss(sessionID: sessionID, animated: true)
                }
                return true
            },
            onDismissed: { onOpenChanged(false) }
        )
        sessions.mount(session: session, in: resolved.contentView, onOpenChanged: onOpenChanged)
        return sessionID
    }

    func dismiss(sessionID: UUID? = nil, animated: Bool) {
        sessions.dismiss(sessionID: sessionID, animated: animated)
    }

    private func choose(index: Int, sessionID: UUID, apply: (Int) -> Void) {
        guard let overlay = activeOverlay, sessions.isActive(sessionID: sessionID),
              !overlay.model.isClosing, overlay.model.options.indices.contains(index) else { return }
        if overlay.model.actionTitle == nil { overlay.model.selectedIndex = index }
        overlay.model.highlightedIndex = index
        apply(index)
        dismiss(sessionID: sessionID, animated: true)
    }
}

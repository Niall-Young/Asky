import AppKit
import Contracts
import Observation
import SwiftUI
import Theme

enum SettingsChoiceTriggerSize: Equatable, Sendable {
    case regular
    case compact

    var height: CGFloat {
        switch self {
        case .regular: SettingsChoiceLayout.triggerHeight
        case .compact: 24
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .regular: SettingsChoiceLayout.triggerCornerRadius
        case .compact: 6
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .regular: 14
        case .compact: 12
        }
    }

    var fontWeight: Font.Weight {
        switch self {
        case .regular: .regular
        case .compact: .medium
        }
    }

    var nsFont: NSFont {
        switch self {
        case .regular: .systemFont(ofSize: 14)
        case .compact: .systemFont(ofSize: 12, weight: .medium)
        }
    }

    var chevronSize: CGFloat {
        switch self {
        case .regular: 14
        case .compact: 11
        }
    }

    var chevronSlot: CGFloat {
        switch self {
        case .regular: 16
        case .compact: 12
        }
    }

    var spacing: CGFloat {
        switch self {
        case .regular: 4
        case .compact: 3
        }
    }

    var leadingPadding: CGFloat {
        switch self {
        case .regular: 8
        case .compact: 7
        }
    }

    var trailingPadding: CGFloat {
        switch self {
        case .regular: 5
        case .compact: 5
        }
    }
}

extension EnvironmentValues {
    @Entry var choiceMenuRows: MenuRowMetrics = .settings
}

/// Selection fields stay in place. Insertion and toolbar actions use the morphing surface.
struct SettingsChoice<Value: Hashable>: View {
    private enum Destination {
        case selection(Binding<Value>)
        case action(title: String, perform: (Value) -> Void, onDismiss: () -> Void)
    }
    private let destination: Destination
    private let presentation: ChoicePresentation
    private let fullWidth: Bool
    private var isFieldAccessory = false
    private var localizationBundle = Bundle.main
    private var allowsNoSelection = false
    @Environment(\.formPickerOverlay) private var formPicker
    private var triggerLabel: AnyView?
    private var customTrigger: ((Bool, Bool) -> AnyView)?
    @Environment(\.dsGlassOverride) private var glassOverride
    private var triggerSize: SettingsChoiceTriggerSize = .regular
    private var preferUpward = false
    private var onOpenChanged: ((Bool) -> Void)?
    let options: [(Value, String)]
    var images: [Value: NSImage] = [:]
    var searchable: Bool = false
    private var menuRows: MenuRowMetrics?
    @Environment(\.choiceMenuRows) private var defaultMenuRows
    var searchPlaceholder: String = NSLocalizedString("搜索…", comment: "")
    var searchKeywords: [Value: String] = [:]
    @State private var anchorBox: SettingsChoiceAnchorBox
    @State private var activeSessionID: UUID?
    @State private var isPresenting = false
    @State private var isExpanded = false
    @State private var keyboardFocused = false
    private var onFocus: (() -> Void)?
    private var focusRequested = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.settingsInputStyle) private var inputStyle
    @Environment(\.isEnabled) private var enabled

    init(selection: Binding<Value>, options: [(Value, String)], images: [Value: NSImage] = [:],
         searchable: Bool = false, searchPlaceholder: String = NSLocalizedString("搜索…", comment: ""),
         searchKeywords: [Value: String] = [:], triggerLabel: AnyView? = nil,
         triggerSize: SettingsChoiceTriggerSize = .regular,
         menuRows: MenuRowMetrics? = nil, presentation: ChoicePresentation = .anchoredSelect,
         fullWidth: Bool = false, allowsNoSelection: Bool = false, customTrigger: ((Bool, Bool) -> AnyView)? = nil,
         onOpenChanged: ((Bool) -> Void)? = nil, localizationBundle: Bundle = .main,
         isFieldAccessory: Bool = false) {
        self.isFieldAccessory = isFieldAccessory
        self.localizationBundle = localizationBundle
        self.allowsNoSelection = allowsNoSelection
        self.customTrigger = customTrigger
        destination = .selection(selection)
        self.presentation = presentation
        self.fullWidth = fullWidth
        self.triggerLabel = triggerLabel
        self.triggerSize = triggerSize
        self.menuRows = menuRows
        self.onOpenChanged = onOpenChanged
        self.options = options
        self.images = images
        self.searchable = searchable
        self.searchPlaceholder = searchPlaceholder
        self.searchKeywords = searchKeywords
        _anchorBox = State(initialValue: SettingsChoiceAnchorBox())
    }

    // Insertion actions return to a fixed title and never mark an option as selected.
    init(actionTitle: String, options: [(Value, String)], searchPlaceholder: String,
         searchKeywords: [Value: String], triggerLabel: AnyView? = nil,
         anchorBox: SettingsChoiceAnchorBox? = nil,
         preferUpward: Bool = false, onSelect: @escaping (Value) -> Void, onDismiss: @escaping () -> Void) {
        presentation = .morph
        fullWidth = false
        destination = .action(title: actionTitle, perform: onSelect, onDismiss: onDismiss)
        self.triggerLabel = triggerLabel
        self.preferUpward = preferUpward
        self.options = options
        self.searchable = true
        self.searchPlaceholder = searchPlaceholder
        self.searchKeywords = searchKeywords
        _anchorBox = State(initialValue: anchorBox ?? SettingsChoiceAnchorBox())
    }

    private var actionTitle: String? {
        guard case let .action(title, _, _) = destination else { return nil }
        return title
    }

    private var selectedIndex: Int {
        guard case let .selection(selection) = destination else { return -1 }
        return options.firstIndex(where: { $0.0 == selection.wrappedValue }) ?? (allowsNoSelection || fullWidth || options.isEmpty ? -1 : 0)
    }

    private var selectedOption: (Value, String)? {
        options.indices.contains(selectedIndex) ? options[selectedIndex] : nil
    }

    private var selectedTitle: String {
        actionTitle ?? selectedOption?.1 ?? ""
    }

    private var selectedImage: NSImage? {
        selectedOption.flatMap { images[$0.0] }
    }

    var body: some View {
        Button(action: openMenu) {
            if let customTrigger {
                customTrigger(isExpanded, keyboardFocused)
            } else if fullWidth {
                LauncherSelectLabel(title: selectedTitle, image: selectedImage,
                                    focused: keyboardFocused, expanded: isExpanded)
            } else if let triggerLabel {
                triggerLabel
            } else {
                SettingsChoiceTriggerLabel(title: selectedTitle, image: selectedImage, enabled: enabled,
                                           size: triggerSize, expanded: isExpanded)
            }
        }
        .buttonStyle(SettingsChoiceTriggerButtonStyle(cornerRadius: triggerSize.cornerRadius,
                                                      expanded: presentation == .anchoredSelect && isExpanded,
                                                      input: fullWidth || customTrigger != nil,
                                                      scalesInput: isFieldAccessory))
        .overlay {
            if keyboardFocused && !fullWidth && customTrigger == nil {
                let border = inputStyle == .translucent
                    ? TranslucentInputPalette.border(scheme, focused: true, contrast: contrast)
                    : SettingsPalette.focusBorder(scheme, contrast: contrast)
                RoundedRectangle(cornerRadius: triggerSize.cornerRadius, style: .continuous)
                    .strokeBorder(border, lineWidth: 1).allowsHitTesting(false)
            }
        }
        .modifier(ChoiceTriggerPresentation(presentation: presentation, expanded: isExpanded))
        .background(
            SettingsChoiceAnchorReader(
                box: anchorBox,
                titles: options.map(\.1),
                selectedIndex: selectedIndex,
                isMenuOpen: isPresenting,
                onOpen: openMenu,
                onSelect: selectOption(at:),
                onClose: closeMenu,
                canFocus: enabled && actionTitle == nil && !options.isEmpty,
                focusChanged: { value in
                    keyboardFocused = value
                    if value { onFocus?() }
                }
            )
            .allowsHitTesting(false)
        )
        .accessibilityValue(selectedTitle)
        .accessibilityIdentifier("settings-choice-trigger")
        .task(id: focusRequested) {
            // Plugin pages can request their first field before AppKit has
            // attached the representable to the host window.
            guard focusRequested else { return }
            await Task.yield()
            guard !Task.isCancelled, let anchor = anchorBox.view,
                  !anchor.isMenuOpen, anchor.window?.firstResponder !== anchor else { return }
            anchor.focusFromKeyboard()
        }
        .onDisappear {
            if let activeSessionID {
                SettingsChoicePresenter.shared.dismiss(sessionID: activeSessionID, animated: false)
            }
            activeSessionID = nil
            isPresenting = false
        }
    }

    func onChoiceFocus(when requested: Bool = false, _ action: @escaping () -> Void) -> Self {
        var choice = self
        choice.focusRequested = requested
        choice.onFocus = action
        return choice
    }

    private func openMenu() {
        guard enabled, !options.isEmpty, let anchor = anchorBox.view else { return }
        if presentation == .anchoredSelect, let activeSessionID,
           let current = SettingsChoicePresenter.shared.activeOverlay?.model,
           current.id == activeSessionID, !current.isClosing {
            closeMenu()
            return
        }
        let items = options.enumerated().map { index, option in
            SettingsChoiceOption(
                id: index,
                title: option.1,
                image: images[option.0],
                searchKeywords: searchKeywords[option.0] ?? ""
            )
        }
        activeSessionID = SettingsChoicePresenter.shared.present(
            from: anchor,
            previewScheme: fullWidth || customTrigger != nil ? scheme : nil, glassOverride: glassOverride,
            presentation: presentation,
            form: fullWidth ? formPicker?.shell.view : nil,
            fullWidth: fullWidth,
            options: items,
            selectedIndex: selectedIndex,
            actionTitle: actionTitle,
            onExpansionChanged: { isExpanded = $0 },
            triggerSize: triggerSize,
            searchable: searchable,
            menuRows: menuRows ?? defaultMenuRows,
            preferUpward: preferUpward,
            searchPlaceholder: searchPlaceholder,
            localizationBundle: localizationBundle,
            isFieldAccessory: isFieldAccessory,
            onSelect: { index in
                selectOption(at: index)
            },
            onOpenChanged: { open in
                isPresenting = open
                onOpenChanged?(open)
                if !open {
                    activeSessionID = nil
                    if case let .action(_, _, onDismiss) = destination { onDismiss() }
                }
            }
        )
    }

    private func selectOption(at index: Int) {
        guard options.indices.contains(index) else { return }
        let value = options[index].0
        switch destination {
        case let .selection(selection): selection.wrappedValue = value
        case let .action(_, perform, _): perform(value)
        }
    }

    private func closeMenu() {
        if let activeSessionID {
            SettingsChoicePresenter.shared.dismiss(sessionID: activeSessionID, animated: true)
        }
    }
}

struct ChoiceTriggerPresentation: ViewModifier {
    let presentation: ChoicePresentation
    let expanded: Bool

    func body(content: Content) -> some View {
        switch presentation {
        case .anchoredSelect: content
        case .morph:
            content.modifier(MenuMorphOpacity(.trigger, expanded: expanded))
                .allowsHitTesting(!expanded)
        }
    }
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

    static func contentHeight(optionCount: Int, searchable: Bool, menuRows: MenuRowMetrics) -> CGFloat {
        let count = max(1, optionCount)
        let rowsHeight = CGFloat(count) * menuRows.height
            + CGFloat(max(0, count - 1)) * SettingsChoiceLayout.rowSpacing
        return searchable
            ? SettingsChoiceLayout.searchHeaderTotalHeight + 4 + rowsHeight + SettingsChoiceLayout.menuPadding
            : rowsHeight + SettingsChoiceLayout.menuPadding * 2
    }

    static func compute(
        triggerRect: CGRect,
        containerSize: CGSize,
        topInset: CGFloat,
        options: [SettingsChoiceOption],
        selectedIndex: Int,
        originalTriggerWidth: CGFloat,
        originalSelectedIndex: Int,
        presentation: ChoicePresentation = .anchoredSelect,
        bounds: SelectBounds? = nil,
        fullWidth: Bool = false,
        searchable: Bool = false,
        menuRows: MenuRowMetrics = .settings,
        triggerSize: SettingsChoiceTriggerSize = .regular,
        preferUpward: Bool = false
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

        let effectiveMinWidth = max(menuRows.minimumWidth, SettingsChoiceLayout.compactMinMenuWidth,
                                    searchable ? SettingsChoiceLayout.searchableMinMenuWidth : 0)
        let maxAllowedWidth = max(effectiveMinWidth, min(SettingsChoiceLayout.maxMenuWidth, containerSize.width - margin * 2))
        let menuWidth = min(maxAllowedWidth, max(triggerRect.width, max(effectiveMinWidth, idealWidth)))

        let naturalHeight = contentHeight(optionCount: options.count, searchable: searchable, menuRows: menuRows)

        if presentation == .anchoredSelect {
            let geometry = SettingsMenuGeometry.resolveSelect(
                trigger: triggerRect, bounds: bounds ?? SelectBounds(size: containerSize, topInset: topInset),
                width: fullWidth ? triggerRect.width : menuWidth, height: naturalHeight
            )
            return Self(menuRect: geometry.menuRect, alignment: geometry.alignment,
                        expandsUpward: geometry.expandsUpward, isScrollable: geometry.isScrollable,
                        collapsedTriggerWidth: triggerRect.width)
        }
        let geometry = SettingsMenuGeometry.resolve(
            triggerRect: triggerRect,
            containerSize: containerSize,
            topInset: topInset,
            menuWidth: menuWidth,
            naturalHeight: naturalHeight,
            preferUpward: preferUpward
        )
        let collapsedWidth = collapsedTriggerWidth(
            options: options,
            selectedIndex: selectedIndex,
            originalSelectedIndex: originalSelectedIndex,
            originalTriggerWidth: originalTriggerWidth,
            triggerRectWidth: triggerRect.width,
            menuWidth: menuWidth,
            triggerSize: triggerSize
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
        menuWidth: CGFloat,
        triggerSize: SettingsChoiceTriggerSize = .regular
    ) -> CGFloat {
        if selectedIndex == originalSelectedIndex || !options.indices.contains(selectedIndex) {
            return triggerRectWidth
        }
        let naturalOriginal = naturalTriggerWidth(
            for: options.indices.contains(originalSelectedIndex) ? options[originalSelectedIndex] : nil,
            size: triggerSize
        )
        let naturalSelected = naturalTriggerWidth(for: options[selectedIndex], size: triggerSize)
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

    private static func naturalTriggerWidth(for option: SettingsChoiceOption?, size: SettingsChoiceTriggerSize) -> CGFloat {
        guard let option else { return 64 }
        let titleWidth = ceil((option.title as NSString).size(withAttributes: [.font: size.nsFont]).width)
        let iconWidth: CGFloat = option.image != nil ? (SettingsChoiceLayout.iconSize + 4) : 0
        return size.leadingPadding + iconWidth + titleWidth + size.spacing + size.chevronSlot + size.trailingPadding
    }
}

struct SettingsChoiceTriggerLabel: View {
    let title: String
    let image: NSImage?
    let enabled: Bool
    var size: SettingsChoiceTriggerSize = .regular
    var expanded = false

    private var titleColor: ThemeColor {
        guard enabled else { return .kTextSubtlest }
        return size == .compact ? .kTextSubtle : .kText
    }

    private var chevronColor: ThemeColor {
        guard enabled else { return .kTextSubtlest }
        return size == .compact ? ThemeColor("iconSubtlest") : .kIconSubtle
    }

    var body: some View {
        HStack(spacing: size.spacing) {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: SettingsChoiceLayout.iconSize, height: SettingsChoiceLayout.iconSize)
            }
            Text(title)
                .font(.system(size: size.fontSize, weight: size.fontWeight))
                .foregroundStyle(titleColor)
                .lineLimit(1)
                .truncationMode(.tail)
            SelectChevron(expanded: expanded, size: size.chevronSize, slot: size.chevronSlot)
                .foregroundStyle(chevronColor)
        }
        .padding(.leading, size.leadingPadding)
        .padding(.trailing, size.trailingPadding)
        .frame(height: size.height)
        .contentShape(RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous))
    }
}

struct SettingsChoiceTriggerButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = SettingsChoiceLayout.triggerCornerRadius
    var expanded = false
    var input = false
    var scalesInput = false
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        if input && scalesInput {
            configuration.label.opacity(enabled ? 1 : 0.55)
                .buttonPressScale(configuration.isPressed)
        } else if input {
            configuration.label.opacity(enabled ? 1 : 0.55)
        } else {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            let showHover = (hovered || expanded) && enabled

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
                .buttonPressScale(configuration.isPressed)
        }
    }
}

struct SettingsChoiceRowButtonStyle: ButtonStyle {
    let keyboardHighlighted: Bool
    var cornerRadius: CGFloat = SettingsChoiceLayout.rowCornerRadius
    var tracksHover = true
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let highlighted = enabled && ((tracksHover && hovered) || keyboardHighlighted)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        configuration.label
            .frame(maxWidth: .infinity)
            .contentShape(.rect(cornerRadius: cornerRadius))
            .background {
                if highlighted {
                    shape.fill(InteractionHighlight.hoverFill(for: scheme))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
            .onHover { if tracksHover { hovered = $0 } }
    }
}

/// Captures a `SettingsChoice` trigger's AppKit view for exact window-space positioning
/// and provides a typed inspection hook for native Settings regression tests.
@MainActor
final class SettingsChoiceAnchorView: NSView {
    var glassOverride: Bool?
    var itemTitles: [String] = []
    var selectedIndex: Int = -1
    var isMenuOpen: Bool = false
    var openAction: (() -> Void)?
    var selectAction: ((Int) -> Void)?
    var closeAction: (() -> Void)?
    var canFocus = false
    var focusChanged: (Bool) -> Void = { _ in }
    override var acceptsFirstResponder: Bool { canFocus }

    private(set) var showsKeyboardFocusRing = false {
        didSet {
            if oldValue != showsKeyboardFocusRing { focusChanged(showsKeyboardFocusRing) }
        }
    }

    // Only keyboard traversal, shortcuts and keyboard dismissal request visible focus.
    // AppKit may also assign a responder while rebuilding a hosting view.
    @discardableResult
    func focusFromKeyboard() -> Bool {
        guard canFocus, let window, window.makeFirstResponder(self), window.firstResponder === self else { return false }
        showsKeyboardFocusRing = true
        return true
    }

    func finishMenu(restoringKeyboardFocus: Bool) {
        if restoringKeyboardFocus {
            focusFromKeyboard()
        } else if let window, window.firstResponder === self {
            window.makeFirstResponder(nil)
        }
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        if let window, window.keyViewSelectionDirection != .directSelection { showsKeyboardFocusRing = true }
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        showsKeyboardFocusRing = false
        return true
    }

    override func keyDown(with event: NSEvent) {
        if let window, FormKeyLoop.handle(event, in: window) { return }
        super.keyDown(with: event)
    }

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
    @Environment(\.dsGlassOverride) private var glassOverride
    let box: SettingsChoiceAnchorBox
    let titles: [String]
    let selectedIndex: Int
    let isMenuOpen: Bool
    let onOpen: () -> Void
    let onSelect: (Int) -> Void
    let onClose: () -> Void
    var canFocus = false
    var focusChanged: (Bool) -> Void = { _ in }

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
        view.glassOverride = glassOverride
        view.itemTitles = titles
        view.selectedIndex = selectedIndex
        view.isMenuOpen = isMenuOpen
        view.openAction = onOpen
        view.selectAction = onSelect
        view.closeAction = onClose
        view.canFocus = canFocus
        view.focusChanged = focusChanged
    }
}

@MainActor @Observable
final class SettingsChoiceOverlayModel {
    var floating = false
    var previewScheme: ColorScheme?
    var glassOverride: Bool?
    let presentation: ChoicePresentation
    let id: UUID
    let options: [SettingsChoiceOption]
    let triggerRect: CGRect
    let containerSize: CGSize
    let topInset: CGFloat
    let menuRows: MenuRowMetrics
    let hasAnyImage: Bool
    let searchable: Bool
    let searchPlaceholder: String
    var localizationBundle = Bundle.main
    var isFieldAccessory = false
    let originalSelectedIndex: Int
    let actionTitle: String?
    var selectedIndex: Int {
        didSet {
            if presentation == .morph && selectedIndex != cachedSelectedIndexForWidth {
                cachedSelectedIndexForWidth = selectedIndex
                cachedCollapsedTriggerWidth = SettingsChoiceMenuPlacement.collapsedTriggerWidth(
                    options: options,
                    selectedIndex: selectedIndex,
                    originalSelectedIndex: originalSelectedIndex,
                    originalTriggerWidth: triggerRect.width,
                    triggerRectWidth: triggerRect.width,
                    menuWidth: basePlacement.menuRect.width,
                    triggerSize: triggerSize
                )
            }
        }
    }
    let triggerSize: SettingsChoiceTriggerSize
    var highlightedIndex: Int
    var keyboardNavigationActive: Bool = false
    private(set) var scrollRevision = 0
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
    var lastHoveredID: Int?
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
        presentation: ChoicePresentation = .anchoredSelect,
        bounds: SelectBounds? = nil,
        fullWidth: Bool = false,
        searchable: Bool = false,
        menuRows: MenuRowMetrics = .settings,
        triggerSize: SettingsChoiceTriggerSize = .regular,
        preferUpward: Bool = false,
        searchPlaceholder: String = NSLocalizedString("搜索…", comment: ""),
        onSelect: @escaping (Int) -> Void,
        onRequestClose: @escaping () -> Void
    ) {
        self.id = id
        self.presentation = presentation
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
        self.triggerSize = triggerSize
        self.hasAnyImage = options.contains { $0.image != nil }
        let computed = SettingsChoiceMenuPlacement.compute(
            triggerRect: triggerRect,
            containerSize: containerSize,
            topInset: topInset,
            options: options,
            selectedIndex: selectedIndex,
            originalTriggerWidth: triggerRect.width,
            originalSelectedIndex: selectedIndex,
            presentation: presentation, bounds: bounds, fullWidth: fullWidth,
            searchable: searchable,
            menuRows: menuRows,
            triggerSize: triggerSize,
            preferUpward: preferUpward
        )
        self.basePlacement = computed
        self.cachedSelectedIndexForWidth = selectedIndex
        self.cachedCollapsedTriggerWidth = computed.collapsedTriggerWidth
        self.onSelect = onSelect
        self.onRequestClose = onRequestClose
    }

    var placement: SettingsChoiceMenuPlacement {
        if isFieldAccessory && searchable && filteredOptions.count < options.count {
            let height = SettingsChoiceMenuPlacement.contentHeight(
                optionCount: filteredOptions.count, searchable: true, menuRows: menuRows)
            var rect = basePlacement.menuRect
            if height < rect.height {
                if basePlacement.expandsUpward { rect.origin.y += rect.height - height }
                rect.size.height = height
                return SettingsChoiceMenuPlacement(menuRect: rect, alignment: basePlacement.alignment,
                    expandsUpward: basePlacement.expandsUpward, isScrollable: false,
                    collapsedTriggerWidth: cachedCollapsedTriggerWidth)
            }
        }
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

        let currentPos = filteredOptions.firstIndex(where: { $0.id == anchorID })
        guard let nextPosition = MenuSelectionNavigation.clampedIndex(
            current: currentPos, count: filteredOptions.count, delta: delta
        ), nextPosition != currentPos || !keyboardNavigationActive else { return }
        keyboardNavigationActive = true
        highlightedIndex = filteredOptions[nextPosition].id
        scrollRevision &+= 1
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
            lastHoveredID = nil
            lastSearchTokens = tokens
            filteredListRevision &+= 1
        }
    }
}

struct SettingsChoiceRowView: View {
    let option: SettingsChoiceOption
    let menuRows: MenuRowMetrics
    let hasAnyImage: Bool
    let isSelected: Bool
    let isKeyboardHighlighted: Bool
    let onSelect: (Int) -> Void
    let onHover: (Int) -> Void
    var truncation: Text.TruncationMode = .tail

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
                    .truncationMode(truncation)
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
        .buttonStyle(SettingsChoiceRowButtonStyle(keyboardHighlighted: isKeyboardHighlighted, tracksHover: false))
        .onMenuPointerMove(index: option.id) { onHover(option.id) }
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("settings-choice-option-\(option.id)")
    }
}

private struct SettingsChoiceOverlayView: View {
    @Bindable var model: SettingsChoiceOverlayModel

    var body: some View {
        let placement = model.placement
        ZStack(alignment: .topLeading) {
            Color.clear
            Group {
                if model.presentation == .anchoredSelect {
                    AnchoredSelectSurface(id: model.id, expanded: model.isExpanded,
                                          trigger: model.triggerRect, rect: placement.menuRect) {
                        SettingsChoiceMenuContent(model: model)
                    }
                } else {
                    SettingsChoiceSurface(
                        isExpanded: model.isExpanded,
                        triggerSize: CGSize(width: placement.collapsedTriggerWidth, height: model.triggerRect.height),
                        menuSize: placement.menuRect.size,
                        alignment: placement.alignment
                    ) {
                        SettingsChoiceMenuContent(model: model)
                    }
                }
            }
            .environment(\.dsGlassOverride, model.glassOverride)
            .transformEnvironment(\.colorScheme) { if let scheme = model.previewScheme { $0 = scheme } }
            .position(x: model.floating ? placement.menuRect.width / 2 : placement.menuRect.midX,
                      y: model.floating ? placement.menuRect.height / 2 : placement.menuRect.midY)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .allowsHitTesting(!model.isClosing)
    }
}

struct SettingsChoiceSearchHeader: View {
    @Binding var query: String
    let placeholder: String
    var accessibilityLabel: String? = nil
    var identifier = "settings-choice-search"
    var localizationBundle = Bundle.main
    let canFocus: () -> Bool
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            SettingsSearchField(query: $query, focus: $searchFocused, placeholder: placeholder,
                                identifier: identifier, accessibilityLabel: accessibilityLabel,
                                surface: .menu(horizontalInset: 16), localizationBundle: localizationBundle)
            SettingsChoiceMenuDivider()
                .padding(.horizontal, SettingsChoiceLayout.dividerInset)
        }
        .task(id: canFocus()) {
            // AppKit may already have returned focus to the trigger on dismissal.
            // Clearing FocusState here would also clear that new first responder.
            guard canFocus() else { return }
            await Task.yield()
            if !Task.isCancelled && canFocus() { searchFocused = true }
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
                SettingsChoiceSearchHeader(query: $model.searchQuery, placeholder: model.searchPlaceholder,
                                           localizationBundle: model.localizationBundle) {
                    model.isExpanded && !model.isClosing
                }
                searchableListContent
            }
            .frame(width: placement.menuRect.width, height: placement.menuRect.height, alignment: .top)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings-choice-menu")
        } else if placement.isScrollable {
            MenuScrollReader { proxy in
                SearchResultsScrollView {
                    LazyVStack(alignment: .leading, spacing: SettingsChoiceLayout.rowSpacing) {
                        optionRows(model.options)
                    }
                    .padding(SettingsChoiceLayout.menuPadding)
                }
                .frame(width: placement.menuRect.width, height: placement.menuRect.height)
                .onChange(of: model.scrollRevision, initial: true) { _, _ in revealHighlight(proxy) }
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
            Text(L10n.text("无匹配结果", bundle: model.localizationBundle))
                .font(.system(size: 13))
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .actionArrowCursor()
                .accessibilityIdentifier("settings-choice-empty")
        } else {
            MenuScrollReader { proxy in
                SearchResultsScrollView {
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: model.scrollRevision, initial: true) { _, _ in revealHighlight(proxy) }
            }
            .id(model.filteredListRevision)
        }
    }

    private func revealHighlight(_ proxy: MenuScrollProxy) {
        guard let id = model.activeSelectionID else { return }
        proxy.scrollTo(id, first: model.filteredOptions.first?.id, last: model.filteredOptions.last?.id)
    }

    @ViewBuilder
    private func optionRows(_ items: [SettingsChoiceOption]) -> some View {
        ForEach(items) { option in
            SettingsChoiceRowView(
                option: option,
                menuRows: model.menuRows,
                hasAnyImage: model.hasAnyImage,
                isSelected: option.id == model.selectedIndex,
                isKeyboardHighlighted: option.id == (model.keyboardNavigationActive ? model.highlightedIndex : model.lastHoveredID),
                onSelect: model.onSelect,
                onHover: { id in
                    if model.lastHoveredID != id { model.lastHoveredID = id }
                    if model.keyboardNavigationActive {
                        model.keyboardNavigationActive = false
                    }
                }
            )
            .menuScrollTarget(option.id)
        }
    }
}

/// Topmost window overlay hosting one choice menu.
@MainActor
final class SettingsChoiceOverlay: NSView {
    let model: SettingsChoiceOverlayModel
    private let hostingView: NSHostingView<SettingsChoiceOverlayView>

    init(model: SettingsChoiceOverlayModel) {
        self.model = model
        self.hostingView = FirstMouseHostingView(rootView: SettingsChoiceOverlayView(model: model))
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

    private var hitRect: CGRect { model.floating ? bounds : model.placement.menuRect }

    func containsWindowPoint(_ pointInWindow: NSPoint) -> Bool {
        !model.isClosing && containsSettingsMenuWindowPoint(pointInWindow, menuRect: hitRect)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !model.isClosing, containsSettingsMenuSuperviewPoint(point, menuRect: hitRect) else { return nil }
        return super.hitTest(point)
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
        previewScheme: ColorScheme? = nil, glassOverride: Bool? = nil,
        presentation: ChoicePresentation = .anchoredSelect,
        form: NSView? = nil,
        fullWidth: Bool = false,
        options: [SettingsChoiceOption],
        selectedIndex: Int,
        actionTitle: String? = nil,
        onExpansionChanged: @escaping (Bool) -> Void,
        triggerSize: SettingsChoiceTriggerSize = .regular,
        searchable: Bool = false,
        menuRows: MenuRowMetrics = .settings,
        preferUpward: Bool = false,
        searchPlaceholder: String = NSLocalizedString("搜索…", comment: ""),
        localizationBundle: Bundle = .main,
        isFieldAccessory: Bool = false,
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
            presentation: presentation,
            bounds: presentation == .anchoredSelect
                ? SelectBounds(content: resolved.contentView, trigger: resolved.rect, topInset: resolved.topInset, form: form)
                : nil,
            fullWidth: fullWidth,
            searchable: searchable,
            menuRows: menuRows,
            triggerSize: triggerSize,
            preferUpward: preferUpward,
            searchPlaceholder: searchPlaceholder,
            onSelect: { [weak self] index in
                self?.choose(index: index, sessionID: sessionID, apply: onSelect)
            },
            onRequestClose: { [weak self] in
                self?.dismiss(sessionID: sessionID, animated: true)
            }
        )

        if presentation == .anchoredSelect {
            let minimum = SettingsChoiceMenuPlacement.contentHeight(optionCount: 1, searchable: searchable, menuRows: menuRows)
            guard model.placement.menuRect.height >= minimum else { return nil }
        }
        model.localizationBundle = localizationBundle
        model.isFieldAccessory = isFieldAccessory
        model.floating = form != nil && presentation == .anchoredSelect
        model.previewScheme = previewScheme
        model.glassOverride = glassOverride
        let overlay = SettingsChoiceOverlay(model: model)
        // The overlay is a sibling of the trigger. A split preview can override the window appearance.
        if fullWidth {
            let dark = previewScheme.map { $0 == .dark }
                ?? (anchor.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
            overlay.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        }
        let window = resolved.window
        let session = SettingsMenuSessionController<SettingsChoiceOverlay>.Session(
            id: sessionID,
            window: window,
            overlay: overlay,
            motion: presentation == .anchoredSelect ? .anchoredSelect : .standard,
            isClosing: { model.isClosing },
            setClosing: { model.isClosing = $0 },
            setExpanded: { model.isExpanded = $0; onExpansionChanged($0) },
            containsWindowPoint: { overlay.containsWindowPoint($0) },
            isScrollable: { model.placement.isScrollable },
            shouldIgnoreKeyDown: { [weak window] in
                model.searchable && (window?.firstResponder as? NSTextView)?.hasMarkedText() == true
            },
            onMoveHighlight: { model.moveHighlight(delta: $0) },
            onConfirm: { [weak self] isSpace in
                if isSpace && (model.actionTitle != nil || model.isFieldAccessory) { return false }
                if let targetID = model.activeSelectionID {
                    self?.choose(index: targetID, sessionID: sessionID, keyboard: true, apply: onSelect)
                } else {
                    self?.sessions.dismiss(sessionID: sessionID, animated: true, restoringKeyboardFocus: true)
                }
                return true
            },
            onDismissed: { onOpenChanged(false) }
        )
        if anchor.acceptsFirstResponder { session.returnFocus = anchor }
        if model.floating {
            let panel = FormPopoverPanel(anchor: anchor, scheme: previewScheme) { [weak self] in
                self?.dismiss(sessionID: sessionID, animated: false)
            }
            panel.resize(to: model.placement.menuRect.size)
            let container = NSView(frame: CGRect(origin: .zero, size: panel.frame.size))
            container.wantsLayer = true
            panel.contentView = container
            session.panel = panel
            if searchable { anchor.finishMenu(restoringKeyboardFocus: false) }
            sessions.mount(session: session, in: container, onOpenChanged: onOpenChanged)
            panel.attach()
        } else {
            sessions.mount(session: session, in: resolved.contentView.choiceOverlayContainer, onOpenChanged: onOpenChanged)
        }
        return sessionID
    }

    func dismiss(sessionID: UUID? = nil, animated: Bool) {
        sessions.dismiss(sessionID: sessionID, animated: animated)
    }

    private func choose(index: Int, sessionID: UUID, keyboard: Bool = false, apply: (Int) -> Void) {
        guard let overlay = activeOverlay, sessions.isActive(sessionID: sessionID),
              !overlay.model.isClosing, overlay.model.options.indices.contains(index) else { return }
        if overlay.model.actionTitle == nil { overlay.model.selectedIndex = index }
        overlay.model.highlightedIndex = index
        apply(index)
        sessions.dismiss(sessionID: sessionID, animated: true, restoringKeyboardFocus: keyboard)
    }
}

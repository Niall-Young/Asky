import AppKit
import SwiftUI
import Theme

enum SettingsPalette {
    static func separator(_ scheme: ColorScheme) -> Color {
        SolidWindowPalette.separator(scheme)
    }
    /// Brand accent for Settings switches and radio buttons.
    @MainActor
    static func brandTint(_ scheme: ColorScheme) -> Color {
        BrandTheme.shared.color.color(for: scheme)
    }
    /// Label and glyph color drawn on a filled brand surface.
    @MainActor
    static func brandForeground(_ scheme: ColorScheme) -> Color {
        BrandTheme.shared.color.foreground(for: scheme)
    }
    @MainActor
    static func switchTint(_ scheme: ColorScheme) -> Color {
        brandTint(scheme)
    }
    static func focusBorder(_ scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        SolidWindowPalette.focusBorder(scheme, contrast: contrast)
    }
}

private struct SettingsScrollBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

extension View {
    func settingsScrollContent() -> some View {
        anchorPreference(key: SettingsScrollBounds.self, value: .bounds) { $0 }
    }

    func settingsScrollIndicator(topInset: CGFloat = 0) -> some View {
        scrollIndicators(.never)
            .overlayPreferenceValue(SettingsScrollBounds.self) { anchor in
                GeometryReader { geometry in
                    if let anchor {
                        let frame = geometry[anchor]
                        let height = geometry.size.height - topInset
                        if height > 0, frame.height > geometry.size.height + 0.5 {
                            FadingScrollIndicator(offset: -frame.minY, viewport: height, total: frame.height - topInset)
                                .offset(y: topInset)
                        }
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            // An embedded list must not supply the outer page's scroll bounds.
            .transformPreference(SettingsScrollBounds.self) { $0 = nil }
    }
}

struct SettingsScrollView<Content: View>: View {
    var topInset: CGFloat = 0
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            content().settingsScrollContent()
        }
        .settingsScrollIndicator(topInset: topInset)
    }
}

/// Shared page margins for section lists and standalone document editors.
struct SettingsPageScrollView<Content: View>: View {
    @Environment(\.settingsScrollTopInset) private var topInset
    var topPadding: CGFloat? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        // Segmented lists with explicit padding already start below the pinned controls.
        SettingsScrollView(topInset: topPadding == nil ? topInset : 0) {
            VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SettingsMetrics.contentHorizontalPadding)
            .padding(.top, topPadding ?? (topInset + SettingsMetrics.contentTopSpacing))
            .padding(.bottom, SettingsMetrics.contentBottomSpacing)
        }
    }
}

@available(macOS 15, *)
private extension ContainerValues {
    @Entry var compactCommand = false
}

extension View {
    @ViewBuilder func compactCommandRow() -> some View {
        if #available(macOS 15, *) {
            containerValue(\.compactCommand, true)
        } else {
            self
        }
    }
}

/// Shared template for every settings page: optional hero header, section headings and quiet inset cards.
struct SettingsForm<Hero: View, Leading: View, Interlude: View, Content: View>: View {
    @ViewBuilder var hero: Hero
    /// Section cards rendered above `interlude`.
    @ViewBuilder var leading: Leading
    /// Bare row rendered between the leading and trailing section cards, without a card surface.
    @ViewBuilder var interlude: Interlude
    @ViewBuilder var content: Content
    private let hasHero: Bool
    private let hasLeading: Bool
    private let hasInterlude: Bool
    private let slideIndex: Int?
    private let slidesContent: Bool
    private var commandRouter: SettingsRouter?
    private var lazyRows = false
    /// Set by `SettingsPageScaffold` so content starts below a header it scrolls beneath.
    @Environment(\.settingsScrollTopInset) private var topInset

    init(@ViewBuilder hero: () -> Hero, @ViewBuilder leading: () -> Leading,
         @ViewBuilder interlude: () -> Interlude, @ViewBuilder content: () -> Content) {
        self.hero = hero()
        self.leading = leading()
        self.interlude = interlude()
        self.content = content()
        self.hasHero = true
        self.hasLeading = true
        self.hasInterlude = true
        self.slideIndex = nil
        self.slidesContent = false
    }

    init(slideIndex: Int?, @ViewBuilder hero: () -> Hero, @ViewBuilder leading: () -> Leading,
         @ViewBuilder interlude: () -> Interlude, @ViewBuilder content: () -> Content) {
        self.hero = hero()
        self.leading = leading()
        self.interlude = interlude()
        self.content = content()
        self.hasHero = true
        self.hasLeading = true
        self.hasInterlude = true
        self.slideIndex = slideIndex
        self.slidesContent = true
    }

    /// Long catalogs load by row. Grouped commands keep each card together for focus and sizing.
    func lazyCommandSections(router: SettingsRouter, lazyRows: Bool = false) -> Self {
        var form = self
        form.commandRouter = router
        form.lazyRows = lazyRows
        return form
    }

    var body: some View {
        ScrollViewReader { proxy in
            form.environment(\.settingsScrollProxy, proxy)
        }
    }

    private var form: some View {
        Group {
            if #available(macOS 15, *), !SurfaceCompatibility.useMacOS14Compatibility {
                sectionCards
            } else {
                Form {
                    if topInset > 0 {
                        Color.clear
                            .frame(height: topInset)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                    if hasHero {
                        hero
                    }
                    if hasLeading {
                        leading
                    }
                    if hasInterlude {
                        interlude
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    }
                    content
                }
                .formStyle(.grouped)
                .scrollIndicators(.never)
                .scrollContentBackground(.hidden)
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(ThemeColor.kText)
        .labeledContentStyle(SettingsLabelStyle())
        .textFieldStyle(.roundedBorder)
        .controlSize(.regular)
    }

    @available(macOS 15, *)
    @ViewBuilder private var sectionCards: some View {
        if slidesContent {
            // Keep filters and search accessible at every scroll position. Each segment
            // owns its scroll view so a shorter list never inherits a previous offset.
            VStack(spacing: 0) {
                hero
                    .padding(.horizontal, SettingsMetrics.contentHorizontalPadding)
                    .padding(.top, topInset + SettingsMetrics.contentTopSpacing)
                    .padding(.bottom, 8)
                SettingsSegmentedSlideDeck(index: slideIndex) {
                    SettingsPageScrollView(topPadding: 8) {
                        sectionsStack
                    }
                }
                .clipped()
            }
        } else {
            SettingsPageScrollView {
                if hasHero { hero }
                sectionsStack
            }
        }
    }

    @available(macOS 15, *)
    private var sectionsStack: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
            if hasLeading {
                sectionCards(leading)
            }
            if hasInterlude {
                interlude
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            sectionCards(content, router: commandRouter)
        }
    }

    @available(macOS 15, *)
    private func sectionCards<Sections: View>(_ sections: Sections, router: SettingsRouter? = nil) -> some View {
        SettingsSectionStack(content: sections, router: router, lazyRows: lazyRows) { section in
            VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
                if !section.header.isEmpty {
                    section.header
                        .font(.system(size: SettingsMetrics.sectionHeaderSize, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                let rows = ForEach(subviews: section.content) { row in
                    VStack(spacing: 0) {
                        if row.id != section.content.first?.id {
                            SettingsCardDivider()
                        }
                        row.settingsCardRow(compact: row.containerValues.compactCommand)
                    }
                }
                Group {
                    if lazyRows {
                        LazyVStack(spacing: 0) { rows }
                    } else {
                        VStack(spacing: 0) { rows }
                    }
                }
                .settingsCardSurface()
                .clipShape(RoundedRectangle(cornerRadius: SettingsMetrics.cardCornerRadius, style: .continuous))
                if !section.footer.isEmpty {
                    section.footer
                        .font(.system(size: SettingsMetrics.rowSubtitleSize))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                }
            }
        }
    }
}

@available(macOS 15, *)
private struct SettingsSectionStack<Content: View, Card: View>: View {
    let content: Content
    let router: SettingsRouter?
    let lazyRows: Bool
    @ViewBuilder var card: (SectionConfiguration) -> Card
    @Environment(\.settingsScrollProxy) private var proxy
    @State private var ready = false

    var body: some View {
        if let router {
            let highlightNonce = router.highlightNonce
            let showCommands = ready || router.highlightTargetID != nil
            Group(sections: content) { sections in
                Group {
                    if lazyRows {
                        VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
                            if showCommands { ForEach(sections, content: card) }
                        }
                    } else {
                        LazyVStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
                            if showCommands { ForEach(sections, content: card) }
                        }
                    }
                }
                .task(id: highlightNonce) {
                    // Let the sidebar, page header and search field update before mounting editors.
                    // A search jump needs the list immediately, even on the first layout.
                    if !ready {
                        if !showCommands { await Task.yield() }
                        guard !Task.isCancelled else { return }
                        ready = true
                    }
                    guard let target = router.highlightTargetID else { return }
                    await Task.yield()
                    guard !Task.isCancelled, router.highlightTargetID == target else { return }
                    // An offscreen row cannot run its own scroll task until its lazy parent mounts it.
                    for section in sections {
                        if let row = section.content.first(where: { $0.containerValues.settingsHighlightID == target }) {
                            if lazyRows { proxy?.scrollTo(row.id, anchor: .center) }
                            else { proxy?.scrollTo(section.id, anchor: .center) }
                            break
                        }
                    }
                }
            }
        } else {
            ForEach(sections: content, content: card)
        }
    }
}

extension SettingsForm where Leading == EmptyView, Interlude == EmptyView {
    init(@ViewBuilder hero: () -> Hero, @ViewBuilder content: () -> Content) {
        self.init(hero: hero, leading: { EmptyView() }, interlude: { EmptyView() }, content: content)
    }

    init(slideIndex: Int?, @ViewBuilder hero: () -> Hero, @ViewBuilder content: () -> Content) {
        self.init(slideIndex: slideIndex, hero: hero, leading: { EmptyView() }, interlude: { EmptyView() },
                  content: content)
    }
}

extension SettingsForm where Hero == EmptyView {
    init(@ViewBuilder leading: () -> Leading, @ViewBuilder interlude: () -> Interlude,
         @ViewBuilder content: () -> Content) {
        self.init(hero: { EmptyView() }, leading: leading, interlude: interlude, content: content)
    }
}

extension SettingsForm where Hero == EmptyView, Leading == EmptyView, Interlude == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(hero: { EmptyView() }, leading: { EmptyView() }, interlude: { EmptyView() }, content: content)
    }
}

/// Shared timing for the segmented thumb and its directional content slide.
private enum SettingsSegmentedMotion {
    static let duration: Double = 0.18
}

/// Mutable direction box read by `SettingsSegmentSlideEffect` on every animation frame so
/// both the incoming and outgoing panes always follow the latest segment direction.
private final class SettingsSegmentSlideState: @unchecked Sendable {
    var lastIndex: Int?
    var forward = true
}

private struct SettingsSegmentSlideEffect: GeometryEffect {
    var progress: CGFloat
    let isInsertion: Bool
    let state: SettingsSegmentSlideState

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let sign: CGFloat = (state.forward == isInsertion) ? 1 : -1
        return ProjectionTransform(CGAffineTransform(translationX: sign * progress * size.width, y: 0))
    }
}

private struct SettingsSegmentedSlideDeck<Content: View>: View {
    let index: Int?
    @ViewBuilder var content: () -> Content
    @State private var slideState = SettingsSegmentSlideState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let animation = resolveAnimation()
        ZStack(alignment: .top) {
            content()
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .id(index)
                .transition(slideTransition)
        }
        .animation(animation, value: index)
    }

    private func resolveAnimation() -> Animation? {
        let previous = slideState.lastIndex
        defer { slideState.lastIndex = index }
        guard !reduceMotion, let previous, let current = index else { return nil }
        if previous != current {
            slideState.forward = current > previous
        }
        return .easeOut(duration: SettingsSegmentedMotion.duration)
    }

    private var slideTransition: AnyTransition {
        if reduceMotion { return .identity }
        return .asymmetric(
            insertion: .modifier(
                active: SettingsSegmentSlideEffect(progress: 1, isInsertion: true, state: slideState),
                identity: SettingsSegmentSlideEffect(progress: 0, isInsertion: true, state: slideState)
            ),
            removal: .modifier(
                active: SettingsSegmentSlideEffect(progress: 1, isInsertion: false, state: slideState),
                identity: SettingsSegmentSlideEffect(progress: 0, isInsertion: false, state: slideState)
            )
        )
    }
}

struct SettingsLabelStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 24) {
            configuration.label
            Spacer(minLength: 24)
            configuration.content
        }
    }
}

extension VerticalAlignment {
    /// Centers trailing controls on a labeled input's field rather than on the label + field stack.
    private enum SettingsInput: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] }
    }
    static let settingsInput = VerticalAlignment(SettingsInput.self)
}

/// Single-line fields scroll to keep the caret visible when text overflows.
private let SettingsInputWidth: CGFloat = 260

struct SettingsTextField: View {
    let title: String
    @Binding var text: String
    var prompt: Text? = nil
    init(_ title: String, text: Binding<String>, prompt: Text? = nil) {
        self.title = title; _text = text; self.prompt = prompt
    }
    var body: some View {
        HStack(spacing: 24) {
            Text(title)
            Spacer(minLength: 24)
            SettingsInputField(title, text: $text, prompt: prompt)
                .frame(width: SettingsInputWidth)
        }
    }
}

/// The actual Settings input, reusable without its labeled-row layout or fixed column width.
struct SettingsInputField: View {
    let title: String
    @Binding var text: String
    var prompt: Text?
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool

    init(_ title: String, text: Binding<String>, prompt: Text? = nil) {
        self.title = title; _text = text; self.prompt = prompt
    }
    var body: some View {
        TextField(title, text: $text,
                  prompt: prompt ?? Text(title).foregroundStyle(ThemeColor.kTextSubtlest)).labelsHidden()
            .textFieldStyle(.plain).focused($focused)
            .settingsInputSurface(scheme: scheme, focused: focused)
            .accessibilityLabel(title)
    }
}

struct SettingsSecureField: View {
    let title: String
    @Binding var text: String
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    var prompt: Text? = nil
    init(_ title: String, text: Binding<String>, prompt: Text? = nil) {
        self.title = title; _text = text; self.prompt = prompt
    }
    var body: some View {
        HStack(spacing: 24) {
            Text(title)
            Spacer(minLength: 24)
            SecureField(title, text: $text, prompt: prompt).labelsHidden()
                .textFieldStyle(.plain).focused($focused)
                .settingsInputSurface(scheme: scheme, focused: focused)
                .frame(width: SettingsInputWidth)
        }
    }
}

extension View {
    func settingsInputSurface(scheme: ColorScheme, focused: Bool, horizontalPadding: CGFloat = 12) -> some View {
        modifier(SettingsInputSurface(scheme: scheme, focused: focused, horizontalPadding: horizontalPadding))
    }

    /// Solid or translucent field fill with a focus ring, shared by fields of any height.
    func settingsInputChrome(scheme: ColorScheme, focused: Bool, error: Bool = false,
                             cornerRadius: CGFloat = 10, borderWidth: CGFloat = 1) -> some View {
        modifier(SettingsInputChrome(scheme: scheme, focused: focused, error: error,
                                     cornerRadius: cornerRadius, borderWidth: borderWidth))
    }
}

private struct SettingsInputSurface: ViewModifier {
    let scheme: ColorScheme
    let focused: Bool
    let horizontalPadding: CGFloat
    @Environment(\.settingsInputHeight) private var height
    @Environment(\.settingsInputCornerRadius) private var cornerRadius
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast

    private var borderWidth: CGFloat {
        // Capsule Settings fields use a 1px hairline border so their 28pt bright interior
        // matches NSSegmentedControl (.large) while their 29pt outer edge matches NSButton (.glass, .large).
        let isCapsule = cornerRadius >= height / 2 - 0.5
        guard isCapsule, contrast != .increased else { return 1 }
        return max(0.5, 1 / displayScale)
    }

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .settingsInputChrome(scheme: scheme, focused: focused, cornerRadius: cornerRadius,
                                 borderWidth: borderWidth)
            .alignmentGuide(.settingsInput) { $0[VerticalAlignment.center] }
    }
}

enum SettingsInputStyle {
    case glass
    case solid
    case borderlessSolid
}

private struct SettingsInputStyleKey: EnvironmentKey {
    static let defaultValue: SettingsInputStyle = .solid
}

private struct SettingsInputFillKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

private struct SettingsInputHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 32
}

private struct SettingsInputCornerRadiusKey: EnvironmentKey {
    static let defaultValue: CGFloat = 10
}

extension EnvironmentValues {
    var settingsInputStyle: SettingsInputStyle {
        get { self[SettingsInputStyleKey.self] }
        set { self[SettingsInputStyleKey.self] = newValue }
    }
    var settingsInputFill: Color? {
        get { self[SettingsInputFillKey.self] }
        set { self[SettingsInputFillKey.self] = newValue }
    }
    var settingsInputHeight: CGFloat {
        get { self[SettingsInputHeightKey.self] }
        set { self[SettingsInputHeightKey.self] = newValue }
    }
    var settingsInputCornerRadius: CGFloat {
        get { self[SettingsInputCornerRadiusKey.self] }
        set { self[SettingsInputCornerRadiusKey.self] = newValue }
    }
}

private struct SettingsInputChrome: ViewModifier {
    let scheme: ColorScheme
    let focused: Bool
    let error: Bool
    let cornerRadius: CGFloat
    let borderWidth: CGFloat
    @Environment(\.settingsInputStyle) private var style
    @Environment(\.settingsInputFill) private var fill
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let activeBorder = error
            ? ThemeColor.kTextNegative.color(for: scheme)
            : SettingsPalette.focusBorder(scheme, contrast: contrast)
        switch style {
        case .glass:
            content
                .nativeGlassBackground(in: shape)
                .overlay {
                    if focused || error {
                        shape.strokeBorder(activeBorder, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
        case .solid:
            let border = SolidWindowPalette.inputBorder(scheme, contrast: contrast)
            content.background(fill ?? SolidWindowPalette.settingsInputBackground(scheme), in: shape)
                .overlay {
                    shape.strokeBorder(focused || error ? activeBorder : border,
                                       lineWidth: focused || error ? 1 : borderWidth)
                        .allowsHitTesting(false)
                }
        case .borderlessSolid:
            content.background(fill ?? SolidWindowPalette.settingsInputBackground(scheme), in: shape)
                .overlay {
                    shape.strokeBorder(activeBorder, lineWidth: 1)
                        .opacity(focused || error ? 1 : 0)
                        .allowsHitTesting(false)
                }
        }
    }
}

/// Shared card surface for settings sections and dialogs on top of solid or glass backdrops.
private struct SettingsCardSurface: ViewModifier {
    var cornerRadius: CGFloat
    var style: RoundedCornerStyle
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: style)
        content
            .background(SolidWindowPalette.cardBackground(scheme), in: shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(SolidWindowPalette.cardBorder(scheme, contrast: contrast), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    func settingsCardSurface(cornerRadius: CGFloat = SettingsMetrics.cardCornerRadius, style: RoundedCornerStyle = .continuous) -> some View {
        modifier(SettingsCardSurface(cornerRadius: cornerRadius, style: style))
    }
}

/// Settings switch with a brand-tinted on-track and an appearance-aware off-track.
struct SettingsSwitchToggleStyle: ToggleStyle {
    var showsLabel: Bool = true
    var usesBrandTint = true

    func makeBody(configuration: Configuration) -> some View {
        SettingsSwitchRow(configuration: configuration, showsLabel: showsLabel, usesBrandTint: usesBrandTint)
    }
}

extension ToggleStyle where Self == SettingsSwitchToggleStyle {
    static var settingsSwitch: SettingsSwitchToggleStyle {
        SettingsSwitchToggleStyle()
    }

    static func settingsSwitch(showsLabel: Bool) -> SettingsSwitchToggleStyle {
        SettingsSwitchToggleStyle(showsLabel: showsLabel)
    }
}

private struct SettingsSwitchRow: View {
    let configuration: ToggleStyleConfiguration
    let showsLabel: Bool
    let usesBrandTint: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        if showsLabel {
            HStack(spacing: 24) {
                configuration.label
                Spacer(minLength: 24)
                switchButton
            }
        } else {
            switchButton
        }
    }

    private var switchButton: some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            SettingsSwitchTrack(isOn: configuration.isOn, hovered: hovered && enabled, usesBrandTint: usesBrandTint)
        }
        .buttonStyle(.pressless)
        .opacity(enabled ? 1 : 0.45)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(.isButton)
    }
}

private struct SettingsSwitchTrack: View {
    let isOn: Bool
    let hovered: Bool
    let usesBrandTint: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var trackWidth: CGFloat { controlSize == .small ? 34 : 40 }
    private var trackHeight: CGFloat { controlSize == .small ? 20 : 24 }
    private let inset: CGFloat = 3
    private var knobSize: CGFloat { trackHeight - inset * 2 }
    private var knobTravel: CGFloat { trackWidth - trackHeight }
    private var toggleAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82)
    }
    private var hoverAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.12)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(isOn
                      ? (usesBrandTint ? SettingsPalette.switchTint(scheme) : SolidWindowPalette.actionFill(scheme))
                      : SolidWindowPalette.switchOffTrack(scheme, hovered: hovered))
                .overlay {
                    if contrast == .increased && !isOn {
                        Capsule()
                            .strokeBorder(SolidWindowPalette.inputBorder(scheme, contrast: contrast), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
                .animation(hoverAnimation, value: hovered)
                .animation(toggleAnimation, value: isOn)

            Circle()
                .fill(isOn && !usesBrandTint ? SolidWindowPalette.actionForeground(scheme) : Color.white)
                .frame(width: knobSize, height: knobSize)
                .padding(inset)
                .offset(x: isOn ? knobTravel : 0)
                .animation(toggleAnimation, value: isOn)
        }
        .frame(width: trackWidth, height: trackHeight)
        // Keep the original hit area and align the visible track with the row's trailing edge.
        .frame(width: controlSize == .small ? 40 : 48, height: controlSize == .small ? 24 : 28, alignment: .trailing)
        .contentShape(Capsule())
    }
}

/// Give very fast manual refreshes time to register without delaying the request itself.
struct SettingsRefreshFeedback {
    private let earliestFinish = ContinuousClock.now + .milliseconds(450)

    func waitIfNeeded() async {
        try? await Task.sleep(until: earliestFinish, clock: .continuous)
    }
}

/// Only mounted while work is in progress. Refresh keeps its own glyph.
struct SettingsActivityIndicator: View {
    private let refreshImage: Image?
    private let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now

    init(refresh: Bool = false, size: CGFloat = 14) {
        self.size = size
        refreshImage = refresh ? Image(mingCute: "arrow.clockwise", size: size) : nil
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { context in
            frame(elapsed: context.date.timeIntervalSince(start), reduceMotion: reduceMotion)
        }
        .accessibilityHidden(true)
    }

    func frame(elapsed: TimeInterval, reduceMotion: Bool) -> some View {
        Group {
            if let refreshImage, !reduceMotion {
                refreshImage.foregroundStyle(ThemeColor.kIcon)
            } else {
                Circle()
                    .inset(by: 1)
                    .trim(from: 0, to: 0.74)
                    .stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            }
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(reduceMotion ? 0 : 360 * elapsed / 0.8))
    }
}

/// Borderless row action that mirrors `SettingsMoreMenu`'s glyph, hit target and hover fill.
struct SettingsIconButton: View {
    let systemImage: String
    var isLoading = false
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Group {
                if isLoading {
                    SettingsActivityIndicator(refresh: systemImage == "arrow.clockwise", size: SettingsMetrics.rowActionGlyphSize)
                } else {
                    Image(mingCute: systemImage, size: SettingsMetrics.rowActionGlyphSize)
                }
            }
            .frame(width: SettingsMetrics.rowActionSize, height: SettingsMetrics.rowActionSize)
            .contentShape(Rectangle())
            .foregroundStyle(ThemeColor.kIconSubtle)
        }
        .disabled(isLoading)
        .buttonStyle(.pressless)
        .fixedSize()
        .frame(width: SettingsMetrics.rowActionSize, height: SettingsMetrics.rowActionSize)
        .contentShape(Capsule())
        .settingsRowHoverFill(hovered && enabled && !isLoading)
        .onHover { hovered = $0 }
    }
}

extension View {
    func settingsRowHoverFill(_ visible: Bool) -> some View {
        background {
            Capsule()
                .fill(ThemeColor.kInteractionHover)
                .opacity(visible ? 1 : 0)
                .allowsHitTesting(false)
        }
    }
}

/// Solid rounded-square button matching the Settings redesign (white in light mode, elevated neutral in dark mode).
struct SettingsButton: View {
    let title: String
    let action: () -> Void
    let role: ButtonRole?
    var systemImage: String?
    var assetImage: String?
    // nil means this button never loads and needs no extra space.
    var isLoading: Bool?
    var loadingTitle: String?
    var isProminent: Bool
    var minimumWidth: CGFloat?

    init(_ title: String, role: ButtonRole? = nil, systemImage: String? = nil, assetImage: String? = nil,
         isLoading: Bool? = nil, loadingTitle: String? = nil,
         isProminent: Bool = false, minimumWidth: CGFloat? = nil, action: @escaping () -> Void) {
        self.title = title; self.role = role; self.systemImage = systemImage; self.assetImage = assetImage; self.action = action
        self.isLoading = isLoading; self.loadingTitle = loadingTitle
        self.isProminent = isProminent
        self.minimumWidth = minimumWidth
    }

    var body: some View {
        let loading = isLoading == true
        let iconOnly = title.isEmpty

        Button(role: role, action: action) {
            ZStack {
                // Measure both titles without running a hidden animation or moving adjacent controls.
                if isLoading != nil && !iconOnly {
                    HStack(spacing: 6) {
                        Color.clear.frame(width: 14, height: 14)
                        Text(loadingTitle ?? title)
                    }
                    .hidden()
                }
                if loading {
                    label.hidden()
                    HStack(spacing: 6) {
                        SettingsActivityIndicator(refresh: systemImage == "arrow.clockwise", size: iconOnly ? 13 : 14)
                        if !iconOnly { Text(loadingTitle ?? title) }
                    }
                } else {
                    label
                }
            }
            .font(.system(size: 14))
            .lineLimit(1)
            .padding(.horizontal, iconOnly ? 0 : 12)
            .frame(minWidth: iconOnly ? 32 : minimumWidth)
            .frame(height: 32)
        }
        .buttonStyle(SolidActionButtonStyle(prominent: isProminent))
        .disabled(loading)
        .fixedSize()
    }

    private var label: some View {
        HStack(spacing: 6) {
            if let assetImage {
                Image(assetImage)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 14, height: 14)
            } else if let systemImage {
                Image(mingCute: systemImage, size: title.isEmpty ? 13 : 14)
            }
            if !title.isEmpty { Text(title) }
        }
    }
}

/// Shared trailing picker control for selecting a file, folder, or application in Settings rows:
/// optional leading icon + truncated value text, a `SettingsButton` to choose/change, and an
/// optional `SettingsMoreMenu` for secondary actions such as revealing in Finder or resetting.
struct SettingsFilePicker<Leading: View>: View {
    let value: String?
    var helpText: String? = nil
    var valueColor: ThemeColor = .kText
    let emptyButtonTitle: String
    let changeButtonTitle: String
    var buttonIdentifier: String? = nil
    /// Rows that expose every operation through `moreMenuItems` can hide the trailing choose button.
    var showsChooseButton: Bool = true
    var moreMenuItems: [SettingsMoreMenuItem] = []
    let onChoose: () -> Void
    @ViewBuilder var leading: () -> Leading

    private var hasValue: Bool {
        if let value { return !value.isEmpty }
        return false
    }

    var body: some View {
        HStack(spacing: 8) {
            if let value, !value.isEmpty {
                leading()
                Text(value)
                    .foregroundStyle(valueColor)
                    .fileNameLineLimit(1)
                    .layoutPriority(-1)
                    .help(helpText ?? value)
            }
            if showsChooseButton {
                if let buttonIdentifier {
                    SettingsButton(hasValue ? changeButtonTitle : emptyButtonTitle, action: onChoose)
                        .accessibilityIdentifier(buttonIdentifier)
                } else {
                    SettingsButton(hasValue ? changeButtonTitle : emptyButtonTitle, action: onChoose)
                }
            }
            if let soleAction = moreMenuItems.soleAction {
                SettingsRowActionButton(item: soleAction)
                    .settingsTrailingIcon()
            } else if !moreMenuItems.isEmpty {
                SettingsMoreMenu(items: moreMenuItems)
                    .settingsTrailingIcon()
                    .help(NSLocalizedString("更多操作", comment: ""))
                    .accessibilityLabel(NSLocalizedString("更多操作", comment: ""))
            }
        }
        .layoutPriority(-1)
    }
}

extension SettingsFilePicker where Leading == EmptyView {
    init(
        value: String?,
        helpText: String? = nil,
        valueColor: ThemeColor = .kText,
        emptyButtonTitle: String,
        changeButtonTitle: String = NSLocalizedString("更换…", comment: ""),
        buttonIdentifier: String? = nil,
        showsChooseButton: Bool = true,
        moreMenuItems: [SettingsMoreMenuItem] = [],
        onChoose: @escaping () -> Void
    ) {
        self.init(
            value: value,
            helpText: helpText,
            valueColor: valueColor,
            emptyButtonTitle: emptyButtonTitle,
            changeButtonTitle: changeButtonTitle,
            buttonIdentifier: buttonIdentifier,
            showsChooseButton: showsChooseButton,
            moreMenuItems: moreMenuItems,
            onChoose: onChoose
        ) {
            EmptyView()
        }
    }
}

struct SettingsCheckboxStyle: ToggleStyle {
    var showsLabel = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 4) {
                if showsLabel { configuration.label }
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(SolidWindowPalette.inputBorder(scheme, contrast: contrast), lineWidth: 1)
                    .frame(width: 16, height: 16)
                    .overlay {
                        if configuration.isOn {
                            Image(mingCute: "checkmark", size: 12).foregroundStyle(ThemeColor.kText)
                        }
                    }
                    .frame(width: SettingsMetrics.rowActionSize, height: SettingsMetrics.controlHeight)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .opacity(enabled ? 1 : 0.45)
        .padding(.trailing, -6)
        .accessibilityRepresentation { Toggle(configuration).toggleStyle(.checkbox) }
    }
}

struct SettingsCheckbox: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title)
                .font(.system(size: SettingsMetrics.rowTitleSize))
                .foregroundStyle(ThemeColor.kText)
        }
        .toggleStyle(SettingsCheckboxStyle(showsLabel: true))
        .background(ChatFormControlMarker(id: "settings-checkbox-" + title))
    }
}

/// Solid rounded-rect segmented tabs matching the 32pt Settings solid controls, shared by commands and plugins.
struct SettingsSegmentedControl<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]
    var identifier: String = ""
    var accessibilityLabel: String = ""

    var body: some View {
        SettingsSolidSegmentedRepresentable(
            selection: $selection,
            options: options,
            identifier: identifier,
            accessibilityLabel: accessibilityLabel
        )
        .frame(height: 32)
    }
}

private struct SettingsSolidSegmentedRepresentable<Value: Hashable>: NSViewRepresentable {
    @Binding var selection: Value
    let options: [(Value, String)]
    var identifier: String = ""
    var accessibilityLabel: String = ""
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeNSView(context: Context) -> SettingsSolidSegmentedControlView {
        let view = SettingsSolidSegmentedControlView()
        view.onSelect = { index in
            guard options.indices.contains(index) else { return }
            selection = options[index].0
        }
        return view
    }

    func updateNSView(_ view: SettingsSolidSegmentedControlView, context: Context) {
        view.onSelect = { index in
            guard options.indices.contains(index) else { return }
            selection = options[index].0
        }
        view.update(
            titles: options.map(\.1),
            selectedIndex: options.firstIndex { $0.0 == selection } ?? -1,
            scheme: scheme,
            contrast: contrast,
            enabled: enabled,
            reduceMotion: reduceMotion,
            identifier: identifier,
            accessibilityLabel: accessibilityLabel
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SettingsSolidSegmentedControlView, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}

final class SettingsSolidSegmentedControlView: NSView {
    private enum Metrics {
        static let height: CGFloat = 32
        static let outerCornerRadius: CGFloat = 8
        static let thumbCornerRadius: CGFloat = 5.5
        static let inset: CGFloat = 3
        static let segmentGap: CGFloat = 2
    }

    var onSelect: ((Int) -> Void)?
    private(set) var selectedIndex: Int = -1
    var segmentCount: Int { buttons.count }

    private var titles: [String] = []
    private var scheme: ColorScheme = .light
    private var contrast: ColorSchemeContrast = .standard
    private var enabled: Bool = true
    private var reduceMotion: Bool = false
    private var identifierPrefix: String = ""
    private var hoveredIndex: Int?

    private let thumbView = NSView()
    private var buttons: [NSButton] = []
    private var segmentWidths: [CGFloat] = []
    private var animatingThumbTarget: NSRect?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.cornerCurve = .continuous
        thumbView.wantsLayer = true
        thumbView.layer?.masksToBounds = false
        thumbView.layer?.cornerCurve = .continuous
        addSubview(thumbView)
    }
    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        let contentWidth = segmentWidths.reduce(0, +)
            + CGFloat(max(0, segmentWidths.count - 1)) * Metrics.segmentGap
        return NSSize(width: contentWidth + Metrics.inset * 2, height: Metrics.height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredIndex != nil {
            hoveredIndex = nil
            applySegmentTypography()
        }
    }

    private func updateHover(at point: NSPoint) {
        let next = enabled ? buttons.firstIndex(where: { $0.frame.contains(point) }) : nil
        guard next != hoveredIndex else { return }
        hoveredIndex = next
        applySegmentTypography()
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = Metrics.outerCornerRadius
        var x = Metrics.inset
        for (index, button) in buttons.enumerated() {
            let width = segmentWidths.indices.contains(index) ? segmentWidths[index] : 0
            button.frame = NSRect(
                x: x,
                y: Metrics.inset,
                width: width,
                height: max(0, bounds.height - Metrics.inset * 2)
            )
            x += width + Metrics.segmentGap
        }
        updateThumbFrame(animated: false)
    }

    func selectSegment(_ index: Int) {
        guard buttons.indices.contains(index) else { return }
        if index != selectedIndex {
            selectedIndex = index
            onSelect?(index)
        }
        applyVisualState(animated: !reduceMotion)
    }

    func update(
        titles: [String],
        selectedIndex: Int,
        scheme: ColorScheme,
        contrast: ColorSchemeContrast,
        enabled: Bool,
        reduceMotion: Bool,
        identifier: String,
        accessibilityLabel: String
    ) {
        let selectionChanged = self.selectedIndex != selectedIndex && self.selectedIndex >= 0
        self.scheme = scheme
        self.contrast = contrast
        self.enabled = enabled
        self.reduceMotion = reduceMotion
        self.identifierPrefix = identifier
        self.selectedIndex = selectedIndex
        if !enabled { hoveredIndex = nil }
        setAccessibilityIdentifier(identifier)
        setAccessibilityLabel(accessibilityLabel)
        if self.titles != titles {
            self.titles = titles
            rebuildButtons()
        } else {
            updateIdentifiers()
        }
        applyVisualState(animated: selectionChanged && !reduceMotion)
    }

    private static func segmentWidth(_ title: String) -> CGFloat {
        let regular = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .regular)]).size().width
        let medium = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium)]).size().width
        return ceil(max(regular, medium)) + 24
    }

    private func rebuildButtons() {
        buttons.forEach { $0.removeFromSuperview() }
        segmentWidths = titles.map(Self.segmentWidth)
        buttons = titles.enumerated().map { index, title in
            let button = NSButton(title: title, target: self, action: #selector(press(_:)))
            button.isBordered = false
            button.setButtonType(.momentaryChange)
            (button.cell as? NSButtonCell)?.highlightsBy = []
            button.focusRingType = .none
            button.tag = index
            button.setAccessibilityRole(.radioButton)
            button.setAccessibilityLabel(title)
            addSubview(button)
            return button
        }
        updateIdentifiers()
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private func updateIdentifiers() {
        for (index, button) in buttons.enumerated() {
            button.setAccessibilityIdentifier(identifierPrefix.isEmpty ? nil : "\(identifierPrefix)-\(index)")
        }
    }

    @objc private func press(_ sender: NSButton) {
        selectSegment(sender.tag)
    }

    private func applyVisualState(animated: Bool) {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let thumbBorderWidth: CGFloat = contrast == .increased ? 1 : max(0.5, 1 / scale)
        layer?.backgroundColor = NSColor(SolidWindowPalette.segmentedTrackBackground(scheme)).cgColor
        layer?.borderColor = NSColor(SolidWindowPalette.segmentedTrackBorder(scheme, contrast: contrast)).cgColor
        layer?.borderWidth = 1

        thumbView.layer?.backgroundColor = NSColor(SolidWindowPalette.segmentedThumbBackground(scheme)).cgColor
        thumbView.layer?.borderColor = NSColor(SolidWindowPalette.segmentedThumbBorder(scheme, contrast: contrast)).cgColor
        thumbView.layer?.borderWidth = thumbBorderWidth
        if scheme == .light {
            thumbView.layer?.shadowColor = NSColor.black.cgColor
            thumbView.layer?.shadowOpacity = 0.06
            thumbView.layer?.shadowRadius = 1.5
            thumbView.layer?.shadowOffset = CGSize(width: 0, height: -0.5)
        } else {
            thumbView.layer?.shadowOpacity = 0
        }

        applySegmentTypography()
        updateThumbFrame(animated: animated)
    }

    private func applySegmentTypography() {
        for (index, button) in buttons.enumerated() {
            let selected = index == selectedIndex
            let hovered = index == hoveredIndex
            button.isEnabled = enabled
            button.state = selected ? .on : .off
            button.setAccessibilitySelected(selected)
            let textColor: Color = if !enabled {
                ThemeColor.kTextSubtlest.color(for: scheme)
            } else if selected || hovered {
                ThemeColor.kText.color(for: scheme)
            } else {
                ThemeColor.kTextSubtle.color(for: scheme)
            }
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            button.attributedTitle = NSAttributedString(string: titles[index], attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: selected ? .medium : .regular),
                .foregroundColor: NSColor(textColor),
                .paragraphStyle: style,
            ])
        }
    }

    private func updateThumbFrame(animated: Bool) {
        guard buttons.indices.contains(selectedIndex) else {
            thumbView.isHidden = true
            animatingThumbTarget = nil
            return
        }
        thumbView.isHidden = false
        let targetFrame = buttons[selectedIndex].frame
        thumbView.layer?.cornerRadius = Metrics.thumbCornerRadius
        if animated && thumbView.frame.width > 0 && thumbView.frame != targetFrame {
            animatingThumbTarget = targetFrame
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = SettingsSegmentedMotion.duration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                thumbView.animator().frame = targetFrame
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.animatingThumbTarget == targetFrame else { return }
                    self.animatingThumbTarget = nil
                }
            })
        } else if animatingThumbTarget != targetFrame {
            animatingThumbTarget = nil
            thumbView.frame = targetFrame
        }
    }
}

/// Liquid Glass select button that morphs in place into an AI-chat-styled floating menu.
struct SettingsChoice<Value: Hashable>: View {
    private enum Destination {
        case selection(Binding<Value>)
        case action(title: String, perform: (Value) -> Void, onDismiss: () -> Void)
    }
    private let destination: Destination
    private var triggerLabel: AnyView?
    private var onOpenChanged: ((Bool) -> Void)?
    let options: [(Value, String)]
    var images: [Value: NSImage] = [:]
    var searchable: Bool = false
    private var menuRows: MenuRowMetrics = .settings
    var searchPlaceholder: String = NSLocalizedString("搜索…", comment: "")
    var searchKeywords: [Value: String] = [:]
    @State private var anchorBox = SettingsChoiceAnchorBox()
    @State private var activeSessionID: UUID?
    @State private var isPresenting = false
    @Environment(\.isEnabled) private var enabled

    init(selection: Binding<Value>, options: [(Value, String)], images: [Value: NSImage] = [:],
         searchable: Bool = false, searchPlaceholder: String = NSLocalizedString("搜索…", comment: ""),
         searchKeywords: [Value: String] = [:], triggerLabel: AnyView? = nil,
         menuRows: MenuRowMetrics = .settings, onOpenChanged: ((Bool) -> Void)? = nil) {
        destination = .selection(selection)
        self.triggerLabel = triggerLabel
        self.menuRows = menuRows
        self.onOpenChanged = onOpenChanged
        self.options = options
        self.images = images
        self.searchable = searchable
        self.searchPlaceholder = searchPlaceholder
        self.searchKeywords = searchKeywords
    }

    // Insertion actions return to a fixed title and never mark an option as selected.
    init(actionTitle: String, options: [(Value, String)], searchPlaceholder: String,
         searchKeywords: [Value: String], onSelect: @escaping (Value) -> Void, onDismiss: @escaping () -> Void) {
        destination = .action(title: actionTitle, perform: onSelect, onDismiss: onDismiss)
        self.options = options
        self.searchable = true
        self.searchPlaceholder = searchPlaceholder
        self.searchKeywords = searchKeywords
    }

    private var actionTitle: String? {
        guard case let .action(title, _, _) = destination else { return nil }
        return title
    }

    private var selectedIndex: Int {
        guard case let .selection(selection) = destination else { return -1 }
        return options.firstIndex(where: { $0.0 == selection.wrappedValue }) ?? (options.isEmpty ? -1 : 0)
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
            if let triggerLabel {
                triggerLabel
            } else {
                SettingsChoiceTriggerLabel(title: selectedTitle, image: selectedImage, enabled: enabled)
            }
        }
        .buttonStyle(SettingsChoiceTriggerButtonStyle())
        .opacity(isPresenting ? 0 : 1)
        .allowsHitTesting(!isPresenting)
        .background(
            SettingsChoiceAnchorReader(
                box: anchorBox,
                titles: options.map(\.1),
                selectedIndex: selectedIndex,
                isMenuOpen: isPresenting,
                onOpen: openMenu,
                onSelect: selectOption(at:),
                onClose: closeMenu
            )
            .allowsHitTesting(false)
        )
        .accessibilityValue(selectedTitle)
        .accessibilityIdentifier("settings-choice-trigger")
        .onDisappear {
            if let activeSessionID {
                SettingsChoicePresenter.shared.dismiss(sessionID: activeSessionID, animated: false)
            }
            activeSessionID = nil
            isPresenting = false
        }
    }

    private func openMenu() {
        guard enabled, !options.isEmpty, let anchor = anchorBox.view else { return }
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
            options: items,
            selectedIndex: selectedIndex,
            actionTitle: actionTitle,
            triggerLabel: triggerLabel,
            searchable: searchable,
            menuRows: menuRows,
            searchPlaceholder: searchPlaceholder,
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

private final class SettingsPromptTextView: NSTextView {
    var focusChanged: (Bool) -> Void = { _ in }
    var placeholder: String = "" { didSet { if oldValue != placeholder { needsDisplay = true } } }
    var placeholderColor: NSColor = .placeholderTextColor { didSet { if oldValue != placeholderColor { needsDisplay = true } } }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { focusChanged(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { focusChanged(false) }
        return accepted
    }

    override func cursorUpdate(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        super.mouseMoved(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
        let padding = textContainer?.lineFragmentPadding ?? 0
        let origin = textContainerOrigin
        let insetWidth = (textContainer?.containerSize.width ?? bounds.width) - padding * 2
        let rect = NSRect(x: origin.x + padding,
                          y: origin.y,
                          width: max(0, insetWidth),
                          height: max(0, bounds.height - origin.y * 2))
        let paragraph = (defaultParagraphStyle?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 14),
            .foregroundColor: placeholderColor,
            .paragraphStyle: paragraph
        ]
        (placeholder as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
    }
}

/// Hosts the expanding prompt editor without scrolling itself; wheel events go to the Settings page.
final class SettingsPassthroughScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }
}

/// Multi-line plain-text editor sharing the Settings translucent input surface.
struct SettingsMultilineTextEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var placeholder: String = ""
    var accessibilityLabel: String
    var accessibilityIdentifier: String = ""
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var enabled

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// Shortest editor height; taller content expands the editor instead of scrolling inside it.
    var minHeight: CGFloat = 120
    var textInsets = NSSize(width: 12, height: 10)

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = SettingsPassthroughScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true

        let editor = SettingsPromptTextView()
        let canEdit = enabled
        editor.isRichText = false
        editor.isEditable = canEdit
        editor.isSelectable = true
        editor.allowsUndo = true
        editor.importsGraphics = false
        editor.drawsBackground = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticDataDetectionEnabled = false
        // TextKit adds line fragment padding inside the container inset.
        let linePadding: CGFloat = 4
        editor.textContainerInset = NSSize(width: textInsets.width - linePadding, height: textInsets.height)
        editor.textContainer?.lineFragmentPadding = linePadding
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.delegate = context.coordinator
        editor.focusChanged = { [weak coordinator = context.coordinator] focused in
            DispatchQueue.main.async { coordinator?.parent.isFocused = focused }
        }
        editor.setAccessibilityLabel(accessibilityLabel)
        if !accessibilityIdentifier.isEmpty {
            editor.setAccessibilityIdentifier(accessibilityIdentifier)
        }

        scroll.documentView = editor
        context.coordinator.editor = editor
        context.coordinator.lastColorScheme = colorScheme
        context.coordinator.lastEditable = canEdit
        context.coordinator.lastPlaceholder = placeholder
        applyStyling(to: editor, replacingText: true, refreshStorageAttributes: true, updateTypography: true)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? SettingsPromptTextView else { return }
        context.coordinator.parent = self
        let canEdit = enabled
        let wasEditable = context.coordinator.lastEditable
        if !canEdit, editor.hasMarkedText() {
            editor.unmarkText()
        }
        editor.isEditable = canEdit
        editor.isSelectable = true
        context.coordinator.lastEditable = canEdit
        if wasEditable != canEdit {
            if canEdit {
                DispatchQueue.main.async { [weak editor] in
                    guard let editor, editor.isEditable, let window = editor.window else { return }
                    if window.firstResponder !== editor {
                        window.makeFirstResponder(editor)
                    }
                }
            } else if editor.window?.firstResponder === editor {
                editor.window?.makeFirstResponder(nil)
            }
        }
        editor.setAccessibilityLabel(accessibilityLabel)
        if !accessibilityIdentifier.isEmpty {
            editor.setAccessibilityIdentifier(accessibilityIdentifier)
        }
        let width = scroll.contentSize.width
        let height = scroll.contentSize.height
        if height > 0 {
            editor.minSize = NSSize(width: 0, height: height)
        }
        if width > 0, abs(editor.frame.width - width) > 0.5 {
            editor.setFrameSize(NSSize(width: width, height: max(height, editor.frame.height)))
        }
        let shouldReplace = editor.string != text && !editor.hasMarkedText()
        let schemeChanged = context.coordinator.lastColorScheme != colorScheme
        let placeholderChanged = context.coordinator.lastPlaceholder != placeholder
        if schemeChanged { context.coordinator.lastColorScheme = colorScheme }
        if placeholderChanged { context.coordinator.lastPlaceholder = placeholder }
        if shouldReplace || schemeChanged || placeholderChanged {
            applyStyling(
                to: editor,
                replacingText: shouldReplace,
                refreshStorageAttributes: shouldReplace || (schemeChanged && !editor.hasMarkedText()),
                updateTypography: shouldReplace || schemeChanged
            )
        }
    }

    /// Sizes the editor to its full text height so the surrounding Settings page owns scrolling.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let editor = scroll.documentView as? SettingsPromptTextView,
              let container = editor.textContainer,
              let layout = editor.layoutManager else { return nil }
        let width = proposal.width ?? scroll.frame.width
        guard width.isFinite, width > 0 else { return nil }
        if editor.string != text, !editor.hasMarkedText() {
            applyStyling(to: editor, replacingText: true, refreshStorageAttributes: true, updateTypography: true)
        }
        let inset = editor.textContainerInset
        container.containerSize = NSSize(width: max(width - inset.width * 2, 1),
                                         height: CGFloat.greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let contentHeight = ceil(layout.usedRect(for: container).height + inset.height * 2)
        return CGSize(width: width, height: max(minHeight, contentHeight))
    }

    private func applyStyling(
        to editor: SettingsPromptTextView,
        replacingText: Bool,
        refreshStorageAttributes: Bool,
        updateTypography: Bool
    ) {
        let font = NSFont.systemFont(ofSize: 14)
        let color = NSColor(ThemeColor.kText.color(for: colorScheme))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 6
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
        if updateTypography {
            editor.font = font
            editor.textColor = color
            editor.insertionPointColor = color
            editor.defaultParagraphStyle = paragraph
            editor.typingAttributes = attributes
            editor.placeholderColor = NSColor(ThemeColor.kTextSubtlest.color(for: colorScheme))
        }
        if editor.placeholder != placeholder {
            editor.placeholder = placeholder
            editor.setAccessibilityPlaceholderValue(placeholder.isEmpty ? nil : placeholder)
        }

        if replacingText {
            editor.string = text
        }
        if refreshStorageAttributes, let storage = editor.textStorage, storage.length > 0 {
            let fullRange = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.addAttributes(attributes, range: fullRange)
            storage.endEditing()
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SettingsMultilineTextEditor
        weak var editor: NSTextView?
        var lastColorScheme: ColorScheme?
        var lastEditable: Bool?
        var lastPlaceholder: String?
        init(_ parent: SettingsMultilineTextEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let editor else { return }
            parent.text = editor.string
            // Once SwiftUI has grown the editor, keep the caret visible in the outer Settings scroll.
            DispatchQueue.main.async { [weak editor] in
                guard let editor else { return }
                editor.scrollRangeToVisible(editor.selectedRange())
            }
        }
    }
}

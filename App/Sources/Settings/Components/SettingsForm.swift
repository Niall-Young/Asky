import AppKit
import SwiftUI
import Theme

enum SettingsPalette {
    static func separator(_ scheme: ColorScheme) -> Color {
        SolidWindowPalette.separator(scheme)
    }
    /// Brand accent for Settings switches and the sidebar glow.
    @MainActor
    static func brandTint(_ scheme: ColorScheme) -> Color {
        BrandTheme.shared.color.color(for: scheme)
    }
    static func focusBorder(_ scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        SolidWindowPalette.focusBorder(scheme, contrast: contrast)
    }
}

/// Apply the same typography to extracted cards, legacy grouped forms and standalone lists.
struct SettingsSectionTitle: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: SettingsMetrics.sectionHeaderSize, weight: .medium))
            .foregroundStyle(SettingsTextStyle.sectionHeader)
    }
}

/// Keep headings legible when a feature dims its dependent rows.
struct SettingsSection<Content: View>: View {
    let title: String
    let rowsEnabled: Bool
    let content: Content

    init(_ title: String, rowsEnabled: Bool = true, @ViewBuilder content: () -> Content) {
        self.title = title
        self.rowsEnabled = rowsEnabled
        self.content = content()
    }

    var body: some View {
        Section {
            content
                .transformEnvironment(\.settingsRowsDimmed) { if !rowsEnabled { $0 = true } }
                .disabled(!rowsEnabled)
                .opacity(rowsEnabled ? 1 : 0.5)
        } header: {
            SettingsSectionTitle(title)
        }
    }
}

private struct SettingsScrollBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

extension View {
    // Only main window panes have a pinned header. Embedded previews and dialogs
    // use the same wrapper with zero inset and retain both scroll edges.
    func settingsScrollContent(fade: Binding<ScrollEdgeFade>, header: CGFloat) -> some View {
        anchorPreference(key: SettingsScrollBounds.self, value: .bounds) { $0 }
            .onGeometryChange(for: ScrollEdgeFade.self) { geometry in
                ScrollEdgeFade(frame: geometry.frame(in: .scrollView),
                               viewport: geometry.bounds(of: .scrollView)?.height ?? 0,
                               header: header, fadesBottom: header == 0)
            } action: { fade.wrappedValue = $0 }
    }

    func settingsScrollIndicator(topInset: CGFloat = 0,
                                 target: ScrollIndicatorTarget) -> some View {
        scrollIndicators(.never)
            .overlayPreferenceValue(SettingsScrollBounds.self) { anchor in
                GeometryReader { geometry in
                    if let anchor {
                        let frame = geometry[anchor]
                        let height = geometry.size.height - topInset
                        if height > 0, frame.height > geometry.size.height + 0.5 {
                            FadingScrollIndicator(offset: -frame.minY, viewport: height,
                                                  total: frame.height - topInset,
                                                  axis: .vertical, target: target)
                                .frame(width: geometry.size.width, height: height)
                                .offset(y: topInset)
                        }
                    }
                }
                .accessibilityHidden(true)
            }
            // An embedded list must not supply the outer page's scroll bounds.
            .transformPreference(SettingsScrollBounds.self) { $0 = nil }
    }
}

struct SettingsScrollView<Content: View>: View {
    #if DEBUG
    @Environment(SettingsPageScrollState.self) private var scroll: SettingsPageScrollState?
    #endif
    var topInset: CGFloat = 0
    @ViewBuilder var content: () -> Content
    @State private var fade = ScrollEdgeFade()
    @State private var indicatorTarget = ScrollIndicatorTarget()

    var body: some View {
        ScrollView {
            content()
                .settingsScrollContent(fade: $fade, header: topInset)
                .background(ScrollIndicatorProbe(target: indicatorTarget))
        }
        .scrollEdgeFade(fade)
        .settingsScrollIndicator(topInset: topInset, target: indicatorTarget)
        #if DEBUG
        .onChange(of: fade.top, initial: true) { _, height in
            if topInset > 0 { scroll?.fadeHeight = height }
        }
        #endif
    }
}

/// Shared page margins for section lists and standalone document editors.
struct SettingsPageScrollView<Content: View>: View {
    @Environment(\.settingsScrollTopInset) private var topInset
    @Environment(\.settingsModuleHeader) private var moduleHeader
    var horizontalPadding = SettingsMetrics.contentHorizontalPadding
    @ViewBuilder var content: () -> Content

    var body: some View {
        SettingsScrollView(topInset: topInset) {
            VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
                moduleHeader
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, horizontalPadding)
            .padding(.top, topInset + SettingsMetrics.contentTopSpacing)
            .padding(.bottom, SettingsMetrics.contentBottomSpacing)
        }
    }
}

/// The grouped Form on macOS 14 owns its NSScrollView. Attach once from
/// the header spacer, so recycled rows do not need to track their own offsets.
private struct LegacyFormScrollProbe: NSViewRepresentable {
    @Environment(\.settingsScrollTopInset) private var header
    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.header = header
        return probe
    }
    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        var header: CGFloat = 0
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { enclosingScrollView?.installAskyFadingViewport(header: header, fadesBottom: header == 0) }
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
    private var commandRouter: SettingsRouter?
    private var lazyRows = false
    /// Set by `SettingsPageScaffold` so content starts below a header it scrolls beneath.
    @Environment(\.settingsScrollTopInset) private var topInset
    @Environment(\.settingsModuleHeader) private var moduleHeader

    init(slideIndex: Int? = nil, @ViewBuilder hero: () -> Hero, @ViewBuilder leading: () -> Leading,
         @ViewBuilder interlude: () -> Interlude, @ViewBuilder content: () -> Content) {
        self.hero = hero()
        self.leading = leading()
        self.interlude = interlude()
        self.content = content()
        self.hasHero = true
        self.hasLeading = true
        self.hasInterlude = true
        self.slideIndex = slideIndex
    }

    /// Long catalogs load by row. Grouped commands keep each card together for focus and sizing.
    func lazyCommandSections(router: SettingsRouter?, lazyRows: Bool = false) -> Self {
        var form = self
        form.commandRouter = router
        form.lazyRows = lazyRows
        return form
    }

    var body: some View {
        #if ASKY_UI_STRESS
        let _ = UIBodyCounts.forms += 1
        #endif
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
                    Color.clear
                        .frame(height: topInset)
                        .background(LegacyFormScrollProbe())
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    if let moduleHeader {
                        moduleHeader
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                    }
                    if hasHero {
                        hero
                    }
                    if hasLeading {
                        leading
                            .transformEnvironment(\.settingsControlSurface) { if $0 != nil { $0 = .card } }
                    }
                    if hasInterlude {
                        interlude
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    }
                    content
                        .transformEnvironment(\.settingsControlSurface) { if $0 != nil { $0 = .card } }
                }
                .formStyle(.grouped)
                .environment(\.defaultMinListRowHeight, SettingsMetrics.singleLineRowHeight)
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
        SettingsPageScrollView {
            if hasHero { hero }
            if let slideIndex {
                // Only the sections slide. The scope control scrolls with them under the top fade.
                SettingsSegmentedSlideDeck(index: slideIndex) {
                    sectionsStack
                }
                .clipped()
            } else {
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
                        .padding(.leading, SettingsMetrics.rowHorizontalPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                let firstRowID = section.content.first?.id
                let rows = ForEach(subviews: section.content) { row in
                    VStack(spacing: 0) {
                        if row.id != firstRowID {
                            SettingsCardDivider()
                        }
                        row.settingsCardRow()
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
                        .foregroundStyle(SettingsTextStyle.helper)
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

    private struct HighlightRequest: Equatable {
        let nonce: UInt64
        let rowCount: Int
    }

    var body: some View {
        if let router {
            let highlightNonce = router.highlightNonce
            let showCommands = ready || router.highlightTargetID != nil
            Group(sections: content) { sections in
                // Cached search results can arrive after a jump clears the filter.
                // Retry the offscreen scroll when the matching rows become available.
                let rowCount = lazyRows && router.highlightTargetID != nil
                    ? sections.reduce(0) { $0 + $1.content.count } : 0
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
                .task(id: HighlightRequest(nonce: highlightNonce, rowCount: rowCount)) {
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
    init(slideIndex: Int? = nil, @ViewBuilder hero: () -> Hero, @ViewBuilder content: () -> Content) {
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
enum SettingsSegmentedMotion {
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

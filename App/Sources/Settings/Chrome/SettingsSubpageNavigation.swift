import AppKit
import SwiftUI
import Theme

/// Keep the About row's original artwork and trim only its transparent side bearings.
struct SettingsLinkLabel: View {
    let title: String
    let hovered: Bool
    var external = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func color(arrow: Bool) -> Color {
        guard enabled else { return ThemeColor.kTextSubtlest.color(for: scheme) }
        if hovered { return ThemeColor.kText.color(for: scheme) }
        return scheme == .dark ? .white.opacity(arrow ? 0.42 : 0.50) : .black.opacity(arrow ? 0.38 : 0.46)
    }

    var body: some View {
        HStack(spacing: 5.5) {
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(color(arrow: false))
                .lineLimit(1)
            if external && enabled {
                Image(mingCute: "arrow.up.right", size: 14)
                    .frame(width: 10)
                    .padding(.trailing, 0.5)
                    .foregroundStyle(color(arrow: true))
                    .accessibilityHidden(true)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    }
}

struct SettingsLinkButton: View {
    let title: String
    var external = true
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            SettingsLinkLabel(title: title, hovered: hovered, external: external)
                .frame(height: SettingsMetrics.controlHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(external ? .isLink : [])
    }
}

// MARK: - Drill-Down Navigation Row

/// Drill-down row with optional leading icon, trailing value, and chevron indicator.
struct SettingsNavigationRow<Leading: View>: View {
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    var statusTone: SettingsStatusBadge.Tone? = nil
    let isExternalLink: Bool
    var action: () -> Void
    @ViewBuilder var leading: () -> Leading

    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @State private var linkHovered = false

    init(
        _ title: String,
        subtitle: String? = nil,
        value: String? = nil,
        statusTone: SettingsStatusBadge.Tone? = nil,
        isExternalLink: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder leading: @escaping () -> Leading
    ) {
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.statusTone = statusTone
        self.isExternalLink = isExternalLink
        self.action = action
        self.leading = leading
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SettingsIconLabel {
                    leading()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.system(size: 14))
                            .foregroundStyle(enabled ? ThemeColor.kText.color(for: scheme) : ThemeColor.kTextSubtlest.color(for: scheme))
                            .settingsRowTitle()
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(SettingsTextStyle.helper)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Spacer(minLength: 12)
                if isExternalLink, let value {
                    SettingsLinkLabel(title: value, hovered: linkHovered)
                } else {
                    HStack(spacing: 12) {
                        if let value, !value.isEmpty {
                            if let statusTone {
                                SettingsStatusBadge(title: value, tone: statusTone)
                            } else {
                                Text(value)
                                    .font(.system(size: 14))
                                    .foregroundStyle(enabled ? ThemeColor.kTextSubtle : ThemeColor.kTextSubtlest)
                                    .lineLimit(1)
                            }
                        }
                        if enabled {
                            Image(mingCute: "chevron.right", size: SettingsMetrics.rowActionGlyphSize)
                                .frame(width: SettingsMetrics.rowActionGlyphSize, height: SettingsMetrics.rowActionGlyphSize)
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            .frame(minHeight: 29)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .onHover { inside in
            guard isExternalLink else { return }
            linkHovered = inside
        }
    }
}

extension SettingsNavigationRow where Leading == EmptyView {
    init(
        _ title: String,
        subtitle: String? = nil,
        value: String? = nil,
        statusTone: SettingsStatusBadge.Tone? = nil,
        action: @escaping () -> Void
    ) {
        self.init(title, subtitle: subtitle, value: value, statusTone: statusTone, action: action) {
            EmptyView()
        }
    }
}

// MARK: - In-Page Header & Multi-Level Sub-Page Transition

/// Trailing action button displayed on the right side of a Settings page header.
struct SettingsSubpageTrailingAction {
    let title: String
    var isDisabled: Bool = false
    let action: () -> Void
}

private struct SettingsSubpageDepthKey: EnvironmentKey {
    static let defaultValue: Int = .max
}

extension EnvironmentValues {
    var settingsSubpageDepth: Int {
        get { self[SettingsSubpageDepthKey.self] }
        set { self[SettingsSubpageDepthKey.self] = newValue }
    }
}

/// Signals sub-pages to pop back to root when the user re-clicks a sidebar tab,
/// and updates the window title to match the current page.
@Observable
@MainActor
final class SettingsSubpageChrome {
    private(set) var resetCount = 0
    private var titleStack: [(id: UUID, depth: Int, title: String)] = []
    var onTitleChange: ((String?) -> Void)?

    func pushTitle(id: UUID, title: String, depth: Int = .max) {
        if let index = titleStack.firstIndex(where: { $0.id == id }) {
            titleStack[index] = (id: id, depth: depth, title: title)
        } else {
            titleStack.append((id: id, depth: depth, title: title))
        }
        titleStack.sort { $0.depth < $1.depth }
        onTitleChange?(titleStack.last?.title)
    }

    func updateTitle(id: UUID, title: String, depth: Int = .max) {
        pushTitle(id: id, title: title, depth: depth)
    }

    func popTitle(id: UUID) {
        titleStack.removeAll { $0.id == id }
        onTitleChange?(titleStack.last?.title)
    }

    func popToRoot() {
        resetCount += 1
        titleStack.removeAll()
        onTitleChange?(nil)
    }
}

/// Transparent background drag area so empty header space drags the Settings window.
struct SettingsTitlebarDragArea: View {
    var body: some View { WindowSnapDragArea(placement: .settings) }
}

/// Shared metrics for Settings pages whose content scrolls beneath a pinned header.
enum SettingsPageLayout {
    static let headerHeight = SettingsMetrics.headerHeight
    static let topFadeHeight: CGFloat = 40

    static func smoothstep(_ fraction: CGFloat) -> CGFloat {
        let t = min(max(fraction, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Use the title's leading edge, independent of subtitle wrapping or the height of the form.
    static func titleProgress(top: CGFloat) -> CGFloat {
        smoothstep(1 - (top - headerHeight) / topFadeHeight)
    }
}

/// One instance per page. The two title views share the same scroll progress.
@Observable @MainActor
final class SettingsPageScrollState {
    #if DEBUG
    static var didMount: ((SettingsTab?, SettingsPageScrollState) -> Void)?
    var fadeHeight: CGFloat = 0
    @ObservationIgnored var compactTitleFrame: CGRect = .zero
    #endif
    var titleProgress: CGFloat

    init(titleProgress: CGFloat = 0) {
        self.titleProgress = titleProgress
    }
}

private struct SettingsScrollTopInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    @Entry var settingsModuleHeader: SettingsModuleHeader? = nil

    /// Top padding a `SettingsForm` keeps so its first row starts below the pinned page header
    /// while still scrolling beneath it.
    var settingsScrollTopInset: CGFloat {
        get { self[SettingsScrollTopInsetKey.self] }
        set { self[SettingsScrollTopInsetKey.self] = newValue }
    }
}

/// The module identity scrolls with the first section, leaving the title bar free for window controls.
struct SettingsModuleHeader: View {
    static let iconSize: CGFloat = 56
    let tab: SettingsTab
    let title: String
    let subtitle: String
    @Environment(SettingsPageScrollState.self) private var scroll: SettingsPageScrollState?

    var body: some View {
        VStack(spacing: 12) {
            if tab == .about {
                Image("AskyLogo").renderingMode(.original).resizable().scaledToFit()
                    .frame(width: Self.iconSize, height: Self.iconSize)
                    .accessibilityHidden(true)
            } else {
                SettingsSidebarIcon(tab: tab, size: Self.iconSize)
            }
            VStack(spacing: DSSpacing.xxs) {
                DSLabel(title).dsTextStyle(.heroTitle, alignment: .center)
                    .foregroundStyle(ThemeColor.kText)
                    .accessibilityAddTraits(.isHeader)
                    .onGeometryChange(for: CGFloat.self) {
                        SettingsPageLayout.titleProgress(top: $0.frame(in: .scrollView).minY)
                    } action: { progress in
                        // Geometry callbacks can repeat within one frame, and the same view reads
                        // `titleProgress` for its opacity. Only store a genuinely new value.
                        guard let scroll, scroll.titleProgress != progress else { return }
                        scroll.titleProgress = progress
                    }
                DSLabel(subtitle).dsTextStyle(.body, color: DSColor.Text.secondary, alignment: .center)
            }
            .opacity(1 - (scroll?.titleProgress ?? 0))
            .accessibilityHidden((scroll?.titleProgress ?? 0) >= 0.5)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .padding(.bottom, DSSpacing.md)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-module-\(tab.rawValue)")
    }
}

struct SettingsPageIconAction {
    let image: Image
    let title: String
    let identifier: String
    var isLoading = false
    var isDisabled = false
    var menu: SettingsListMenu?
    var followsSearch = false
    var selected = false
    let action: () -> Void
}

/// Hosts a Settings page whose header floats above its content: scrolling content travels beneath
/// the header and fades out, instead of being clipped below a divider line.
struct SettingsPageScaffold<Header: View, Content: View>: View {
    @Environment(\.settingsDocumentation) private var inheritedDocumentation
    private let documentation: SettingsDocumentation?
    private let moduleHeader: SettingsModuleHeader?
    private let compactTitle: String?
    private let search: SettingsPageSearch?
    private let iconAction: SettingsPageIconAction?
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content
    @State private var scroll: SettingsPageScrollState
    #if DEBUG
    @Environment(\.settingsPreparation) private var preparation
    #endif

    init(tab: SettingsTab, title: String? = nil, subtitle: String? = nil,
         search: SettingsPageSearch? = nil, share: (() -> Void)? = nil, iconAction: SettingsPageIconAction? = nil,
         @ViewBuilder content: () -> Content) where Header == SettingsTitlebarDragArea {
        self.documentation = tab.documentation
        self.search = search
        self.iconAction = iconAction ?? share.map {
            SettingsPageIconAction(image: Image("ChatShare"), title: L10n.text("分享使用情况"),
                                   identifier: "settings-usage-share", action: $0)
        }
        let title = title ?? tab.title
        let hasHero = tab != .general && tab != .shortcuts
        self.compactTitle = title
        self.moduleHeader = hasHero ? SettingsModuleHeader(tab: tab, title: title, subtitle: subtitle ?? tab.moduleDescription) : nil
        _scroll = State(initialValue: SettingsPageScrollState(titleProgress: hasHero ? 0 : 1))
        self.header = SettingsTitlebarDragArea()
        self.content = content()
    }

    init(documentation: SettingsDocumentation? = nil, search: SettingsPageSearch? = nil, iconAction: SettingsPageIconAction? = nil,
         @ViewBuilder header: () -> Header,
         @ViewBuilder content: () -> Content) {
        self.documentation = documentation
        self.search = search
        self.iconAction = iconAction
        self.moduleHeader = nil
        self.compactTitle = nil
        _scroll = State(initialValue: SettingsPageScrollState())
        self.header = header()
        self.content = content()
    }

    var body: some View {
        content
            .environment(\.settingsModuleHeader, moduleHeader)
            .environment(\.settingsScrollTopInset, SettingsPageLayout.headerHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(scroll)
            #if DEBUG
            .onChange(of: preparation, initial: true) { _, stage in
                guard stage == .visible else { return }
                SettingsPageScrollState.didMount?(moduleHeader?.tab, scroll)
            }
            #endif
            .overlay(alignment: .top) {
                HStack(spacing: 0) {
                    headerSlot
                    HStack(spacing: DSSpacing.sm) {
                        if let iconAction, !iconAction.followsSearch { headerAction(iconAction) }
                        if let search { search }
                        if let iconAction, iconAction.followsSearch { headerAction(iconAction) }
                        if let article = compactTitle == nil ? (documentation ?? inheritedDocumentation) : documentation {
                            headerAction(article.button())
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        iconAction?.menu?.headerWidth = width
                    }
                    SettingsTitlebarDragArea().frame(width: SettingsMetrics.headerEdgeInset)
                }
                .frame(height: SettingsPageLayout.headerHeight)
            }
    }

    private func headerAction(_ item: SettingsPageIconAction) -> some View {
        let morphing = item.menu?.presentation == .morph && item.menu?.expanded == true
        return Group {
            if let menu = item.menu {
                headerButton(item)
                    .modifier(ChoiceTriggerPresentation(presentation: menu.presentation, expanded: menu.expanded))
                    .settingsListAnchor(menu, open: item.action)
            } else {
                headerButton(item)
            }
        }
        .dsActionProbe(item.identifier, action: item.action)
        .disabled(item.isDisabled || item.isLoading || morphing)
        .help(item.title)
        .accessibilityLabel(item.title)
        .accessibilityIdentifier(item.identifier)
        .accessibilityHidden(morphing)
    }

    private func headerButton(_ item: SettingsPageIconAction) -> some View {
        Button(action: item.action) {
            DSAsyncActivity(busy: item.isLoading) { visible in
                item.image.resizable().scaledToFit()
                    .frame(width: SettingsMetrics.rowActionGlyphSize, height: SettingsMetrics.rowActionGlyphSize)
                    .foregroundStyle(item.selected ? DSColor.Icon.primary : DSColor.Icon.secondary)
                    .opacity(visible ? 0 : 1)
                    .overlay {
                        if visible { SettingsActivityIndicator(refresh: true, size: SettingsMetrics.rowActionGlyphSize) }
                    }
                    .dsActivityFade(visible)
            }
            .settingsHeaderCircle()
        }
        .buttonStyle(.pressScale)
    }

    @ViewBuilder private var headerSlot: some View {
        if let compactTitle {
            ZStack(alignment: .leading) {
                header.frame(maxWidth: .infinity)
                SettingsCompactModuleTitle(
                    title: compactTitle,
                    scroll: scroll
                )
            }
        } else {
            header.frame(maxWidth: .infinity)
        }
    }
}

/// The same scroll sample fades both titles. A separate time-based animation would lag on reversal.
private struct SettingsCompactModuleTitle: View {
    let title: String
    let scroll: SettingsPageScrollState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        #if ASKY_UI_STRESS
        let _ = UIBodyCounts.titles += 1
        #endif
        let progress = scroll.titleProgress
        DSLabel(title).dsTextStyle(.dialogTitle, color: DSColor.Text.tertiary)
            .lineLimit(1)
            #if DEBUG
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { scroll.compactTitleFrame = $0 }
            #endif
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, SettingsMetrics.contentHorizontalPadding)
            .padding(.trailing, SettingsMetrics.headerEdgeInset)
            .opacity(progress)
            .offset(y: reduceMotion ? 0 : 3 * (1 - progress))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("settings-compact-module-title")
            .accessibilityHidden(progress < 0.5)
            .allowsHitTesting(false)
    }
}

extension View {
    func settingsHeaderCircle() -> some View {
        frame(width: SettingsMetrics.controlHeight, height: SettingsMetrics.controlHeight)
            .nativeGlassBackground(in: Circle(), interactive: true, clear: false, fallbackBorderWidth: 0.75)
            .contentShape(Circle())
            .glassHoverFeedback(in: Circle(), legacyOnly: true)
    }
}

/// Drill-down titles and navigation actions stay pinned as the subpage slides in.
struct SettingsSubpageHeader: View {
    let title: String
    let refreshKey: AnyHashable
    let onBack: () -> Void
    let trailingAction: SettingsSubpageTrailingAction?

    @State private var titleEntryID = UUID()
    @Environment(SettingsSubpageChrome.self) private var chrome: SettingsSubpageChrome?
    @Environment(\.settingsSubpageDepth) private var subpageDepth

    init(
        title: String,
        refreshKey: AnyHashable = 0,
        onBack: @escaping () -> Void,
        trailingAction: SettingsSubpageTrailingAction? = nil
    ) {
        self.title = title
        self.refreshKey = refreshKey
        self.onBack = onBack
        self.trailingAction = trailingAction
    }

    var body: some View {
        ZStack {
            SettingsTitlebarDragArea()

            HStack(spacing: 10) {
                Button(action: onBack) {
                    Image(mingCute: "chevron.left", size: 18)
                        .foregroundStyle(ThemeColor.kText)
                        .settingsHeaderCircle()
                }
                .buttonStyle(.pressScale)
                .help(NSLocalizedString("返回", comment: ""))
                .accessibilityLabel(NSLocalizedString("返回", comment: ""))
                .accessibilityIdentifier("settings-subpage-back")

                DSLabel(title).dsTextStyle(.dialogTitle, color: DSColor.Text.tertiary)
                    .lineLimit(1)
                    .accessibilityIdentifier("settings-subpage-title")

                Spacer(minLength: 12)

                if let trailingAction {
                    SettingsButton(trailingAction.title, action: trailingAction.action)
                        .disabled(trailingAction.isDisabled)
                }
            }
            .padding(.leading, SettingsMetrics.contentHorizontalPadding)
        }
        .onAppear { chrome?.pushTitle(id: titleEntryID, title: title, depth: subpageDepth) }
        .onChange(of: title) { _, newTitle in chrome?.updateTitle(id: titleEntryID, title: newTitle, depth: subpageDepth) }
        .onDisappear { chrome?.popTitle(id: titleEntryID) }
    }
}

/// Container that hosts a root Settings page and an arbitrary-depth stack of sub-pages.
/// Every push slides the incoming page in from the right while pushing the current page out to the left;
/// every pop slides the outgoing page out to the right while sliding the previous page back in from the left.
struct SettingsSubpageStack<Route: Hashable, Root: View, Detail: View>: View {
    @Binding var path: [Route]
    @ViewBuilder var root: () -> Root
    @ViewBuilder var detail: (Route) -> Detail

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(SettingsSubpageChrome.self) private var chrome: SettingsSubpageChrome?

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack {
                let rootIsTop = path.isEmpty
                root()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .offset(x: rootIsTop ? 0 : (reduceMotion ? 0 : -width))
                    .opacity(rootIsTop ? 1 : 0)
                    .allowsHitTesting(rootIsTop)
                    .accessibilityHidden(!rootIsTop)
                    .zIndex(0)

                ForEach(Array(path.enumerated()), id: \.element) { index, route in
                    let isTop = index == path.count - 1
                    detail(route)
                        .environment(\.settingsSubpageDepth, index)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .offset(x: isTop ? 0 : (reduceMotion ? 0 : -width))
                        .opacity(isTop ? 1 : 0)
                        .allowsHitTesting(isTop)
                        .accessibilityHidden(!isTop)
                        .zIndex(Double(index + 1))
                        .transition(reduceMotion ? .identity : .asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .trailing).combined(with: .opacity)
                        ))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: path)
        }
        .onChange(of: chrome?.resetCount ?? 0) { _, _ in
            if !path.isEmpty {
                path.removeAll()
            }
        }
    }
}

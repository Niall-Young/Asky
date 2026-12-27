import AppKit
import SwiftUI
import Theme

// MARK: - Drill-Down Navigation Row

/// Drill-down row with optional leading icon, trailing value, and chevron indicator.
struct SettingsNavigationRow<Leading: View>: View {
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    let isExternalLink: Bool
    var action: () -> Void
    @ViewBuilder var leading: () -> Leading

    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    init(
        _ title: String,
        subtitle: String? = nil,
        value: String? = nil,
        isExternalLink: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder leading: @escaping () -> Leading
    ) {
        self.title = title
        self.subtitle = subtitle
        self.value = value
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
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Spacer(minLength: 12)
                if let value, !value.isEmpty {
                    Text(value)
                        .font(.system(size: 14))
                        .foregroundStyle(enabled ? ThemeColor.kTextSubtle.color(for: scheme) : ThemeColor.kTextSubtlest.color(for: scheme))
                        .lineLimit(1)
                }
                if enabled {
                    (isExternalLink ? Image(mingCute: "arrow.up.right", size: 14) : Image(systemName: "chevron.right"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        // Center the narrow chevron on the same axis as trailing row actions.
                        .padding(.trailing, 4)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 29)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
    }
}

extension SettingsNavigationRow where Leading == EmptyView {
    init(
        _ title: String,
        subtitle: String? = nil,
        value: String? = nil,
        action: @escaping () -> Void
    ) {
        self.init(title, subtitle: subtitle, value: value, action: action) {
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
    var onClose: (() -> Void)?

    func closeWindow() {
        onClose?()
    }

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

/// Circular close button pinned to the top-right of the Settings header.
struct SettingsWindowCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(mingCute: "xmark", size: 16)
                .foregroundStyle(ThemeColor.kIconSubtle)
                .frame(width: 32, height: 32)
        }
        .buttonStyle(GlassCircleButtonStyle())
        .help(NSLocalizedString("关闭", comment: ""))
        .accessibilityLabel(NSLocalizedString("关闭", comment: ""))
        .accessibilityIdentifier("settings-window-close")
    }
}

/// Shared metrics for Settings pages whose content scrolls beneath a pinned header.
enum SettingsPageLayout {
    static let headerHeight: CGFloat = 52
    /// Height of the band below the header where scrolling content dissolves into the canvas.
    static let topFadeHeight: CGFloat = 14
}

/// Tracks the module title inside the scrolling header so the pinned title bar can take over once it is covered.
private struct SettingsModuleTitleBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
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

/// Solid-then-fading backdrop behind the pinned page header: content scrolling up dissolves into
/// the Settings canvas instead of stopping at a divider line, matching the AI window's top edge.
struct SettingsTopEdgeFade: View {
    var fadeHeight: CGFloat
    @Environment(\.colorScheme) private var scheme

    init(fadeHeight: CGFloat = SettingsPageLayout.topFadeHeight) {
        self.fadeHeight = fadeHeight
    }

    private static let fadeCurve: [(progress: CGFloat, opacity: CGFloat)] = [
        (0.00, 1.00),
        (0.18, 0.90),
        (0.38, 0.68),
        (0.58, 0.40),
        (0.76, 0.16),
        (0.90, 0.04),
        (1.00, 0.00),
    ]

    var body: some View {
        let base = SolidWindowPalette.settingsWindowBackground(scheme)
        let total = SettingsPageLayout.headerHeight + max(fadeHeight, 0)
        let solidRatio = SettingsPageLayout.headerHeight / total
        let fadeRatio = 1 - solidRatio
        let stops: [Gradient.Stop] = [.init(color: base, location: 0)] + Self.fadeCurve.map {
            .init(color: base.opacity($0.opacity), location: solidRatio + $0.progress * fadeRatio)
        }
        LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            .frame(height: total)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The module identity scrolls with the first section, leaving the title bar free for window controls.
struct SettingsModuleHeader: View {
    static let iconSize: CGFloat = 56
    let tab: SettingsTab
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 12) {
            if tab == .about {
                Image("AskyLogo")
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    .frame(width: Self.iconSize, height: Self.iconSize)
                    .shadow(color: .black.opacity(0.12), radius: 5, y: 3)
                    .accessibilityHidden(true)
            } else {
                SettingsSidebarIcon(tab: tab, size: Self.iconSize)
                    // The full-size exports include the white canvas outside the tile.
                    .clipShape(RoundedRectangle(cornerRadius: Self.iconSize / 4, style: .circular))
            }
            VStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .accessibilityAddTraits(.isHeader)
                    .anchorPreference(key: SettingsModuleTitleBounds.self, value: .bounds) { $0 }
                Text(subtitle)
                    .font(.system(size: SettingsMetrics.rowTitleSize))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .padding(.bottom, 20)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-module-\(tab.rawValue)")
    }
}

struct SettingsPageIconAction {
    let image: Image
    let title: String
    let identifier: String
    var showsTitle = false
    var isLoading = false
    var isDisabled = false
    let action: () -> Void
}

/// Hosts a Settings page whose header floats above its content: scrolling content travels beneath
/// the header and fades out, instead of being clipped below a divider line.
struct SettingsPageScaffold<Header: View, Content: View>: View {
    private let moduleHeader: SettingsModuleHeader?
    private let search: SettingsPageSearch?
    private let iconAction: SettingsPageIconAction?
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content
    @State private var moduleTitleCovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(tab: SettingsTab, title: String? = nil, subtitle: String? = nil,
         search: SettingsPageSearch? = nil, share: (() -> Void)? = nil, iconAction: SettingsPageIconAction? = nil,
         @ViewBuilder content: () -> Content) where Header == SettingsTitlebarDragArea {
        self.search = search
        self.iconAction = iconAction ?? share.map {
            SettingsPageIconAction(image: Image("ChatShare"), title: L10n.text("分享使用情况"),
                                   identifier: "settings-usage-share", action: $0)
        }
        self.moduleHeader = SettingsModuleHeader(tab: tab, title: title ?? tab.title, subtitle: subtitle ?? tab.moduleDescription)
        self.header = SettingsTitlebarDragArea()
        self.content = content()
    }

    init(search: SettingsPageSearch? = nil, iconAction: SettingsPageIconAction? = nil,
         @ViewBuilder header: () -> Header,
         @ViewBuilder content: () -> Content) {
        self.search = search
        self.iconAction = iconAction
        self.moduleHeader = nil
        self.header = header()
        self.content = content()
    }

    var body: some View {
        content
            .environment(\.settingsModuleHeader, moduleHeader)
            .environment(\.settingsScrollTopInset, SettingsPageLayout.headerHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlayPreferenceValue(SettingsModuleTitleBounds.self) { anchor in
                GeometryReader { geometry in
                    let covered = isModuleTitleCovered(anchor, in: geometry)
                    Color.clear
                        .onChange(of: covered, initial: true) { _, isCovered in
                            moduleTitleCovered = isCovered
                        }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .overlay(alignment: .top) {
                SettingsTopEdgeFade()
            }
            .overlay(alignment: .top) {
                HStack(spacing: 0) {
                    headerSlot
                    if let search {
                        search
                    } else if let iconAction {
                        headerButton(iconAction)
                            .disabled(iconAction.isDisabled || iconAction.isLoading)
                            .help(iconAction.title)
                            .accessibilityLabel(iconAction.title)
                            .accessibilityIdentifier(iconAction.identifier)
                    }
                    if search != nil || iconAction != nil {
                        // The window owns the close button, 12 pt from the trailing edge.
                        SettingsTitlebarDragArea().frame(width: 8 + SettingsMetrics.controlHeight + 12)
                    } else if moduleHeader == nil {
                        SettingsTitlebarDragArea().frame(width: 56)
                    }
                }
                .frame(height: SettingsPageLayout.headerHeight)
            }
    }

    @ViewBuilder private func headerButton(_ item: SettingsPageIconAction) -> some View {
        let image = item.image.resizable().scaledToFit().frame(width: 16, height: 16)
        if item.showsTitle {
            Button(action: item.action) {
                HStack(spacing: 6) {
                    if item.isLoading {
                        SettingsActivityIndicator(refresh: true, size: 16)
                    } else {
                        image
                    }
                    Text(item.title).font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(ThemeColor.kText)
                .padding(.horizontal, 12)
                .frame(height: SettingsMetrics.controlHeight)
                .fixedSize()
            }
            .buttonStyle(InteractiveGlassButtonStyle(shape: Capsule(), followsLiquidGlassSetting: true))
        } else {
            Button(action: item.action) {
                image.foregroundStyle(ThemeColor.kIconSubtle)
                    .frame(width: SettingsMetrics.controlHeight, height: SettingsMetrics.controlHeight)
            }
            .buttonStyle(GlassCircleButtonStyle())
        }
    }

    @ViewBuilder private var headerSlot: some View {
        if let moduleHeader {
            ZStack(alignment: .leading) {
                header.frame(maxWidth: .infinity)
                SettingsCompactModuleTitle(
                    title: moduleHeader.title,
                    visible: moduleTitleCovered,
                    trailingPadding: search == nil && iconAction == nil ? 56 : 12,
                    reduceMotion: reduceMotion
                )
            }
        } else {
            header.frame(maxWidth: .infinity)
        }
    }

    private func isModuleTitleCovered(_ anchor: Anchor<CGRect>?, in geometry: GeometryProxy) -> Bool {
        guard moduleHeader != nil, let anchor else { return false }
        // The title is gone once it dissolves into the top fade band beneath the pinned bar.
        return geometry[anchor].maxY <= SettingsPageLayout.headerHeight + SettingsPageLayout.topFadeHeight
    }
}

/// Pinned title that takes over when the scrolling module header passes beneath the top bar.
/// It rises from below the bar's bottom edge so the header text appears to scroll up into place.
private struct SettingsCompactModuleTitle: View {
    let title: String
    let visible: Bool
    let trailingPadding: CGFloat
    let reduceMotion: Bool

    var body: some View {
        ZStack {
            if visible {
                Text(title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, SettingsMetrics.contentHorizontalPadding)
                    .padding(.trailing, trailingPadding)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("settings-compact-module-title")
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: SettingsPageLayout.headerHeight)
        .clipped()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: visible)
        .allowsHitTesting(false)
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
                    Image(nsImage: MingCute.image("chevron.left", size: 12))
                        .foregroundStyle(ThemeColor.kText)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(GlassCircleButtonStyle())
                .help(NSLocalizedString("返回", comment: ""))
                .accessibilityLabel(NSLocalizedString("返回", comment: ""))

                Text(title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)

                Spacer(minLength: 12)

                if let trailingAction {
                    SettingsButton(trailingAction.title, action: trailingAction.action)
                        .disabled(trailingAction.isDisabled)
                }
            }
            .padding(.leading, 16)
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

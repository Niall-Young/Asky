import AppKit
import SwiftUI
import Theme

// MARK: - Drill-Down Navigation Row

/// Drill-down row with optional leading icon, trailing value, and chevron indicator.
struct SettingsNavigationRow<Leading: View>: View {
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    var showChevron: Bool = true
    var action: () -> Void
    @ViewBuilder var leading: () -> Leading

    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    init(
        _ title: String,
        subtitle: String? = nil,
        value: String? = nil,
        showChevron: Bool = true,
        action: @escaping () -> Void,
        @ViewBuilder leading: @escaping () -> Leading
    ) {
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.showChevron = showChevron
        self.action = action
        self.leading = leading
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                leading()
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 14))
                        .foregroundStyle(enabled ? ThemeColor.kText.color(for: scheme) : ThemeColor.kTextSubtlest.color(for: scheme))
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 14))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 12)
                if let value, !value.isEmpty {
                    Text(value)
                        .font(.system(size: 14))
                        .foregroundStyle(enabled ? ThemeColor.kTextSubtle.color(for: scheme) : ThemeColor.kTextSubtlest.color(for: scheme))
                        .lineLimit(1)
                }
                if showChevron && enabled {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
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
        showChevron: Bool = true,
        action: @escaping () -> Void
    ) {
        self.init(title, subtitle: subtitle, value: value, showChevron: showChevron, action: action) {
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

/// Signals sub-pages to pop back to root when the user re-clicks a sidebar tab,
/// and updates the window title to match the current page.
@Observable
@MainActor
final class SettingsSubpageChrome {
    private(set) var resetCount = 0
    private var titleStack: [(id: UUID, title: String)] = []
    var onTitleChange: ((String?) -> Void)?
    var onClose: (() -> Void)?

    func closeWindow() {
        onClose?()
    }

    func setTitle(_ title: String?) {
        onTitleChange?(title)
    }

    func pushTitle(id: UUID, title: String) {
        if let index = titleStack.firstIndex(where: { $0.id == id }) {
            titleStack[index].title = title
        } else {
            titleStack.append((id: id, title: title))
        }
        onTitleChange?(titleStack.last?.title)
    }

    func updateTitle(id: UUID, title: String) {
        if let index = titleStack.firstIndex(where: { $0.id == id }) {
            titleStack[index].title = title
        } else {
            titleStack.append((id: id, title: title))
        }
        onTitleChange?(titleStack.last?.title)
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
struct SettingsTitlebarDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragNSView { DragNSView() }
    func updateNSView(_ nsView: DragNSView, context: Context) {}

    final class DragNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

private struct SettingsCircleHeaderButtonStyle: ButtonStyle {
    let size: CGFloat
    let hovered: Bool
    let scheme: ColorScheme

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color = {
            if scheme == .dark {
                return Color.white.opacity(hovered ? 0.16 : 0.10)
            } else {
                return Color.black.opacity(hovered ? 0.11 : 0.06)
            }
        }()
        configuration.label
            .frame(width: size, height: size)
            .background(Circle().fill(fill))
            .contentShape(Circle())
    }
}

/// Circular close button pinned to the top-right of the Settings header.
struct SettingsWindowCloseButton: View {
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Image(mingCute: "xmark", size: 16)
                .foregroundStyle(ThemeColor.kIconSubtle)
        }
        .buttonStyle(SettingsCircleHeaderButtonStyle(size: 32, hovered: hovered, scheme: scheme))
        .onHover { hovered = $0 }
        .help(NSLocalizedString("关闭", comment: ""))
        .accessibilityLabel(NSLocalizedString("关闭", comment: ""))
        .accessibilityIdentifier("settings-window-close")
    }
}

/// Shared metrics for Settings pages whose content scrolls beneath a pinned header.
enum SettingsPageLayout {
    static let headerHeight: CGFloat = 52
    /// Height of the band below the header where scrolling content dissolves into the canvas.
    static let topFadeHeight: CGFloat = 28
}

private struct SettingsScrollTopInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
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

/// Hosts a Settings page whose header floats above its content: scrolling content travels beneath
/// the header and fades out, instead of being clipped below a divider line.
struct SettingsPageScaffold<Header: View, Content: View>: View {
    /// `.scrollsUnderHeader` lets the page's scroll views pass beneath the header;
    /// `.fixedBelowHeader` keeps the page's own non-scrolling toolbar directly under it.
    enum Behavior {
        case scrollsUnderHeader
        case fixedBelowHeader
    }

    var behavior: Behavior
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content

    init(behavior: Behavior = .scrollsUnderHeader,
         @ViewBuilder header: () -> Header,
         @ViewBuilder content: () -> Content) {
        self.behavior = behavior
        self.header = header()
        self.content = content()
    }

    var body: some View {
        let scrollsUnder = behavior == .scrollsUnderHeader
        content
            .environment(\.settingsScrollTopInset,
                         scrollsUnder ? SettingsPageLayout.headerHeight : 0)
            .padding(.top, scrollsUnder ? 0 : SettingsPageLayout.headerHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                SettingsTopEdgeFade(fadeHeight: scrollsUnder ? SettingsPageLayout.topFadeHeight : 0)
            }
            .overlay(alignment: .top) { header }
    }
}

/// Unified 52pt page header rendered inside each Settings page so the circular back button
/// and title slide together seamlessly with the page content.
struct SettingsPageHeader: View {
    let title: String
    var onBack: (() -> Void)? = nil
    var trailingAction: SettingsSubpageTrailingAction? = nil

    @State private var backHovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            SettingsTitlebarDragArea()

            HStack(spacing: 10) {
                if let onBack {
                    Button(action: onBack) {
                        Image(nsImage: MingCute.image("chevron.left", size: 12))
                            .foregroundStyle(ThemeColor.kText)
                    }
                    .buttonStyle(SettingsCircleHeaderButtonStyle(size: 26, hovered: backHovered, scheme: scheme))
                    .onHover { backHovered = $0 }
                    .help(NSLocalizedString("返回", comment: ""))
                    .accessibilityLabel(NSLocalizedString("返回", comment: ""))
                }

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
            .padding(.leading, onBack == nil ? 20 : 14)
            .padding(.trailing, 54)
        }
        .frame(height: SettingsPageLayout.headerHeight)
    }
}

/// Header for a drilled-in sub-page: renders `SettingsPageHeader` directly inside the sliding
/// sub-page so the back button and title move together with the page.
struct SettingsSubpageHeader: View {
    let title: String
    let refreshKey: AnyHashable
    let onBack: () -> Void
    let trailingAction: SettingsSubpageTrailingAction?

    @State private var titleEntryID = UUID()
    @Environment(SettingsSubpageChrome.self) private var chrome: SettingsSubpageChrome?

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
        SettingsPageHeader(title: title, onBack: onBack, trailingAction: trailingAction)
            .onAppear { chrome?.pushTitle(id: titleEntryID, title: title) }
            .onChange(of: title) { _, newTitle in chrome?.updateTitle(id: titleEntryID, title: newTitle) }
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

/// Container that hosts a root Settings page and smoothly slides into a sub-page
/// (moving the header, back button, and content together as one cohesive unit).
struct SettingsSubpageContainer<Route: Equatable, Root: View, Detail: View>: View {
    @Binding var route: Route?
    @ViewBuilder var root: () -> Root
    @ViewBuilder var detail: (Route) -> Detail

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(SettingsSubpageChrome.self) private var chrome: SettingsSubpageChrome?

    var body: some View {
        ZStack {
            if let activeRoute = route {
                detail(activeRoute)
                    .transition(reduceMotion ? .identity : .asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .trailing).combined(with: .opacity)
                    ))
            } else {
                root()
                    .transition(reduceMotion ? .identity : .asymmetric(
                        insertion: .move(edge: .leading).combined(with: .opacity),
                        removal: .move(edge: .leading).combined(with: .opacity)
                    ))
            }
        }
        .clipped()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: route)
        .onChange(of: chrome?.resetCount ?? 0) { _, _ in
            if route != nil {
                route = nil
            }
        }
    }
}

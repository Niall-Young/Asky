import AppKit
import SwiftUI
import Theme

struct SettingsSearchField: View {
    enum Surface {
        case settings
        case page
        case menu(horizontalInset: CGFloat)

        var clearIconOpacity: Double {
            switch self {
            case .settings, .page: 0.5
            case .menu: 1
            }
        }
    }

    nonisolated static let menuHeight: CGFloat = 44
    private static let clearButtonSize: CGFloat = 22
    @Binding var query: String
    let focus: FocusState<Bool>.Binding
    let placeholder: String
    let identifier: String
    var accessibilityLabel: String? = nil
    let surface: Surface

    private var glassTrailingInset: CGFloat {
        // Center the clear button on the capsule's trailing semicircle.
        query.isEmpty ? 12 : (SettingsMetrics.controlHeight - Self.clearButtonSize) / 2
    }

    var body: some View {
        Group {
            switch surface {
            case .settings:
                field(clearIconSize: 16)
                    .padding(.leading, 12)
                    .padding(.trailing, glassTrailingInset)
                    .frame(height: SettingsMetrics.controlHeight)
                    .nativeGlassBackground(in: Capsule())
            case .page:
                // The expanding surface owns the glass and the moving magnifier.
                field(clearIconSize: 16, showsMagnifier: false)
                    .padding(.leading, 36)
                    .padding(.trailing, glassTrailingInset)
                    .frame(height: SettingsMetrics.controlHeight)
            case .menu(let inset):
                field(clearIconSize: 14)
                    .padding(.horizontal, inset)
                    .frame(height: Self.menuHeight)
            }
        }
        .background {
            Color.clear.contentShape(Rectangle()).onTapGesture { focus.wrappedValue = true }
        }
    }

    static var magnifier: some View {
        Image(mingCute: "magnifyingglass", size: 16)
            .foregroundStyle(ThemeColor.kIconSubtle)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    private func field(clearIconSize: CGFloat, showsMagnifier: Bool = true) -> some View {
        HStack(spacing: 8) {
            if showsMagnifier { Self.magnifier }
            TextField(placeholder, text: $query)
                .textFieldStyle(.plain)
                .foregroundStyle(ThemeColor.kText)
                .background {
                    if case .menu = surface { ActionArrowCursor(cursor: .iBeam) }
                    else if case .page = surface { ActionArrowCursor(cursor: .iBeam) }
                }
                .focused(focus)
                .accessibilityLabel(accessibilityLabel ?? placeholder)
                .accessibilityIdentifier(identifier)
            if !query.isEmpty {
                Button {
                    query = ""
                    focus.wrappedValue = true
                } label: {
                    Image(mingCute: "xmark.circle.fill", size: clearIconSize)
                        .foregroundStyle(ThemeColor.kIconSubtle.opacity(surface.clearIconOpacity))
                        .frame(width: Self.clearButtonSize, height: Self.clearButtonSize)
                        .contentShape(Circle())
                        .glassHoverFeedback(in: Circle())
                }
                .buttonStyle(.pressScale)
                .accessibilityLabel(L10n.text("清除搜索"))
                .accessibilityIdentifier(identifier + "-clear")
            }
        }
        .font(.system(size: SettingsMetrics.rowTitleSize))
        .frame(maxWidth: .infinity)
    }
}

/// The page owns its filter. An active filter stays visible while editing a result.
struct SettingsPageSearch: View {
    #if DEBUG
    // Offscreen hosting views don't expose SwiftUI buttons in their accessibility tree.
    static var onSearchButton: ((String, CGRect, @escaping () -> Void) -> Void)?
    #endif

    @Binding var query: String
    let prompt: String
    let identifier: String
    @State private var expanded = false
    @State private var isTriggerPressed = false
    @State private var owner = AppDialogWeakViewBox()
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var useNativeLiquidGlass: Bool {
        SurfaceCompatibility.usesNativeGlassControl(
            reduceTransparency: reduceTransparency,
            contrast: contrast
        )
    }

    private var fieldWidth: CGFloat {
        let width = (prompt as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: SettingsMetrics.rowTitleSize)
        ]).width
        return max(SettingsMetrics.searchFieldWidth, ceil(width) + 60)
    }

    private func expand() { setExpanded(true) }

    private func setExpanded(_ value: Bool) {
        guard expanded != value else { return }
        if value { isTriggerPressed = false }
        let animation: Animation? = reduceMotion ? nil : .snappy(duration: 0.25)
        withAnimation(animation) { expanded = value }
    }

    private func collapse() {
        query = ""
        focused = false
        setExpanded(false)
    }

    private var hasFilter: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let size = SettingsMetrics.controlHeight
        let surfaceShape = Capsule()
        Group {
            if #available(macOS 26, *), useNativeLiquidGlass {
                GlassEffectContainer {
                    surfaceContent(size: size)
                        .frame(width: expanded ? fieldWidth : size, height: size, alignment: .leading)
                        .clipShape(surfaceShape)
                        .glassEffect(expanded ? .regular : .regular.interactive(), in: surfaceShape)
                        .contentShape(.interaction, surfaceShape)
                        .glassHoverFeedback(in: surfaceShape, illumination: !expanded, legacyOnly: true)
                        .buttonPressScale(isTriggerPressed && !expanded)
                }
            } else {
                surfaceContent(size: size)
                    .frame(width: expanded ? fieldWidth : size, height: size, alignment: .leading)
                    .clipShape(surfaceShape)
                    .nativeGlassBackground(in: surfaceShape)
                    .contentShape(.interaction, surfaceShape)
                    .glassHoverFeedback(in: surfaceShape, illumination: !expanded, legacyOnly: true)
                    .buttonPressScale(isTriggerPressed && !expanded)
            }
        }
        // A quick reopen can reuse the fading field without another onAppear.
        .task(id: expanded) {
            guard expanded else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            focused = true
        }
        .onChange(of: !focused && !hasFilter) { _, idle in
            // A Settings dialog covers the page and returns focus to this field when it closes.
            let dialogPresented = owner.view?.window?.contentView?.subviews.contains {
                $0 is SettingsDialogOverlay
            } == true
            if idle && expanded && !dialogPresented { collapse() }
        }
        .onDisappear { isTriggerPressed = false }
    }

    // Keep the same glass surface alive in both states. The trailing edge stays
    // beside Close while the leading edge carries the magnifier into the field.
    private func surfaceContent(size: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            if expanded {
                SettingsSearchField(query: $query, focus: $focused, placeholder: prompt,
                                    identifier: identifier, surface: .page)
                    .frame(width: fieldWidth)
                    .background(AppDialogViewReader(box: owner).allowsHitTesting(false))
                    .onExitCommand(perform: collapse)
                    // AppKit keeps the editor as first responder when its window resigns key.
                    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
                        guard !ScreenshotSelectionOverlaySession.isOverlayVisible else { return }
                        if let window = owner.view?.window, event.object as? NSWindow === window, !hasFilter {
                            collapse()
                        }
                    }
                    .transition(.opacity)
            } else {
                trigger.frame(width: size, height: size)
            }
            SettingsSearchField.magnifier.padding(.leading, expanded ? 12 : 8)
        }
    }

    private var trigger: some View {
        Button(action: expand) {
            Color.clear.contentShape(Circle())
        }
        .buttonStyle(PressTrackingButtonStyle(isPressed: $isTriggerPressed))
        .help(prompt)
        .accessibilityLabel(prompt)
        .accessibilityIdentifier(identifier + "-open")
        #if DEBUG
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            Self.onSearchButton?(identifier, frame, expand)
        }
        #endif
    }
}

private struct SearchScrollMetrics: Equatable, Sendable {
    var frame = CGRect.zero
    var fades = EdgeInsets()
}

/// Fade and softly blur only the scrolled content. Search, dividers and the underlying material stay clear.
struct SearchResultsScrollView<Content: View>: View {
    var topFade: CGFloat = 20
    var bottomFade: CGFloat = 0
    var boundsVerticalScroll = false
    @ViewBuilder var content: () -> Content

    @State private var metrics = SearchScrollMetrics()
    private var fades: EdgeInsets { metrics.fades }
    @State private var indicatorTarget = ScrollIndicatorTarget()

    private var blurSpec: ScrollEdgeBlurSpec {
        let topProgress = topFade > 0 ? min(1, fades.top / topFade) : 0
        let bottomProgress = bottomFade > 0 ? min(1, fades.bottom / bottomFade) : 0
        return ScrollEdgeBlurSpec(
            topSolidEnd: 0,
            topFadeEnd: fades.top,
            topMaxRadius: 1.6 * topProgress,
            bottomFadeHeight: fades.bottom,
            bottomSolidHeight: 0,
            bottomMaxRadius: 1.6 * bottomProgress
        )
    }

    var body: some View {
        let topLimit = topFade
        let bottomLimit = bottomFade
        ScrollView {
            content()
                .onGeometryChange(for: SearchScrollMetrics.self) { content in
                    let frame = content.frame(in: .scrollView)
                    guard let viewport = content.bounds(of: .scrollView) else { return SearchScrollMetrics(frame: frame) }
                    return SearchScrollMetrics(frame: frame, fades: EdgeInsets(
                        top: min(topLimit, max(0, viewport.minY)), leading: 0,
                        bottom: min(bottomLimit, max(0, content.size.height - viewport.maxY)), trailing: 0
                    ))
                } action: { metrics = $0 }
                .background(ScrollIndicatorProbe(target: indicatorTarget, boundsVerticalScroll: boundsVerticalScroll))
        }
        .scrollIndicators(.never)
        .mask {
            VStack(spacing: 0) {
                LinearGradient(stops: ScrollEdgeFadeCurve.edgeFadeStops(fadeIn: true),
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: fades.top)
                Color.black
                LinearGradient(stops: ScrollEdgeFadeCurve.edgeFadeStops(fadeIn: false),
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: fades.bottom)
            }
        }
        .overlay {
            ScrollEdgeBlurOverlay(spec: blurSpec)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay {
            GeometryReader { viewport in
                let size = viewport.size
                let total = metrics.frame.height
                if ScrollIndicatorStyle.isScrollable(viewport: size.height, total: total) {
                    FadingScrollIndicator(offset: -metrics.frame.minY, viewport: size.height,
                                          total: total, axis: .vertical, target: indicatorTarget)
                        .frame(width: size.width, height: size.height)
                }
            }
            .accessibilityHidden(true)
        }
        // Cover the entire viewport, including empty space above underlying text fields.
        .actionArrowCursor()
    }
}

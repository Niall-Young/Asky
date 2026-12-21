import AppKit
import SwiftUI
import Theme
import ToolService

/// Preference anchor contributed by the bottom-left circular menu trigger so the
/// shell can render the morphing glass menu above results and forms without clipping.
struct LauncherAppMenuAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// Reserves the bottom-left 36 × 36 circular trigger slot inside any action bar.
struct LauncherAppMenuTriggerPlaceholder: View {
    static let size: CGFloat = 36

    var body: some View {
        Color.clear
            .frame(width: Self.size, height: Self.size)
            .accessibilityHidden(true)
            .anchorPreference(key: LauncherAppMenuAnchorKey.self, value: .bounds) { $0 }
    }
}

/// Actions invoked by the shared bottom-left app menu across Launcher, Clipboard,
/// forms, and Quick Preview windows.
struct LauncherAppMenuActions {
    let settingsShortcut: String
    let openSettings: @MainActor () -> Void
    let openAbout: @MainActor () -> Void
    let openURL: @MainActor (URL) -> Void
    let quit: @MainActor () -> Void

    @MainActor
    static func standard(app: AppModel, beforeOpen: @escaping @MainActor () -> Void = {}) -> Self {
        Self(
            settingsShortcut: app.preferences.shortcut(.settings).label,
            openSettings: {
                beforeOpen()
                app.openSettings()
            },
            openAbout: {
                beforeOpen()
                app.openSettings(.tab(.about))
            },
            openURL: { url in
                beforeOpen()
                _ = ToolService.openLauncherURL(url)
            },
            quit: {
                NSApp.terminate(nil)
            }
        )
    }
}

private enum LauncherAppMenuIcon {
    case mingCute(String)
    case templateAsset(String)
}

private struct LauncherAppMenuItem: Identifiable {
    let id: String
    let title: String
    let icon: LauncherAppMenuIcon
    var shortcut: String? = nil
    var destructive = false
    let action: @MainActor () -> Void
}

private enum LauncherAppMenuSection {
    case items(header: String?, [LauncherAppMenuItem])
}

/// Circular bottom-left menu button (same `line.2.horizontal` icon as the AI chat header)
/// that morphs smoothly upward into a glass app menu.
struct LauncherAppMenuOverlay: View {
    let anchor: Anchor<CGRect>
    @Binding var isPresented: Bool
    let actions: LauncherAppMenuActions
    var onWillOpen: () -> Void = {}
    var onMenuFrameChange: (CGRect) -> Void = { _ in }

    var body: some View {
        GeometryReader { geometry in
            let rect = geometry[anchor]
            let availableHeight = max(LauncherAppMenuTriggerPlaceholder.size, rect.maxY - 12)
            LauncherMorphingAppMenu(
                isPresented: $isPresented,
                actions: actions,
                availableHeight: availableHeight,
                onWillOpen: onWillOpen
            ) { surfaceWidth, surfaceHeight in
                let hitRect = CGRect(
                    x: rect.minX,
                    y: geometry.size.height - rect.maxY,
                    width: surfaceWidth,
                    height: surfaceHeight
                )
                onMenuFrameChange(hitRect)
            }
            .position(
                x: rect.minX + (isPresented ? LauncherMorphingAppMenu.menuWidth : rect.width) / 2,
                y: rect.maxY - (isPresented ? LauncherMorphingAppMenu.resolvedHeight(availableHeight: availableHeight) : rect.height) / 2
            )
        }
    }
}

private struct LauncherMorphingAppMenu: View {
    @Binding var isPresented: Bool
    let actions: LauncherAppMenuActions
    let availableHeight: CGFloat
    let onWillOpen: () -> Void
    let onSurfaceSizeChange: (CGFloat, CGFloat) -> Void

    @State private var focusedIndex: Int?
    @State private var menuAnchor = AppMenuAnchor()
    @State private var hoverGate = PointerHoverGate()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    static let triggerSize: CGFloat = LauncherAppMenuTriggerPlaceholder.size
    static let menuWidth: CGFloat = 248
    static let menuPadding: CGFloat = 6
    static let headerHeight: CGFloat = 26
    static let rowHeight: CGFloat = 34
    static let rowSpacing: CGFloat = 2
    static let dividerBlockHeight: CGFloat = 11
    static let cornerRadius: CGFloat = 18

    private static let feedbackURL = ToolService.appRepositoryURL.appendingPathComponent("issues")
    private static let changelogURL = ToolService.appRepositoryURL.appendingPathComponent("releases")
    private static let repositoryURL = ToolService.appRepositoryURL
    private static let xProfileURL = URL(string: "https://x.com/NiallxYoung")!
    private static let contactAuthorURL = URL(string: "mailto:niallyoung2002@gmail.com")!

    private var sections: [LauncherAppMenuSection] {
        [
            .items(header: "Asky v\(ToolService.currentAppVersion)", [
                LauncherAppMenuItem(
                    id: "feedback",
                    title: NSLocalizedString("反馈问题", comment: ""),
                    icon: .mingCute("bubble.left")
                ) { actions.openURL(Self.feedbackURL) },
                LauncherAppMenuItem(
                    id: "changelog",
                    title: NSLocalizedString("更新日志", comment: ""),
                    icon: .mingCute("doc.text")
                ) { actions.openURL(Self.changelogURL) },
                LauncherAppMenuItem(
                    id: "about",
                    title: NSLocalizedString("关于 Asky", comment: ""),
                    icon: .mingCute("info.circle")
                ) { actions.openAbout() },
                LauncherAppMenuItem(
                    id: "settings",
                    title: NSLocalizedString("设置", comment: ""),
                    icon: .mingCute("gearshape"),
                    shortcut: actions.settingsShortcut
                ) { actions.openSettings() },
            ]),
            .items(header: NSLocalizedString("社区", comment: ""), [
                LauncherAppMenuItem(
                    id: "github",
                    title: NSLocalizedString("前往 GitHub 仓库", comment: ""),
                    icon: .templateAsset("GitHubMark")
                ) { actions.openURL(Self.repositoryURL) },
                LauncherAppMenuItem(
                    id: "x",
                    title: NSLocalizedString("关注 X", comment: ""),
                    icon: .mingCute("globe")
                ) { actions.openURL(Self.xProfileURL) },
                LauncherAppMenuItem(
                    id: "contact",
                    title: NSLocalizedString("联系作者", comment: ""),
                    icon: .mingCute("at")
                ) { actions.openURL(Self.contactAuthorURL) },
            ]),
            .items(header: nil, [
                LauncherAppMenuItem(
                    id: "quit",
                    title: NSLocalizedString("退出 Asky", comment: ""),
                    icon: .mingCute("power"),
                    destructive: true
                ) { actions.quit() },
            ]),
        ]
    }

    private var flatItems: [LauncherAppMenuItem] {
        sections.flatMap { section in
            switch section {
            case .items(_, let items): items
            }
        }
    }

    static var idealMenuHeight: CGFloat {
        // 2 headers (version + community), 8 rows (4 + 3 + 1), 2 dividers, 5 inter-row gaps
        menuPadding * 2
            + headerHeight * 2
            + rowHeight * 8
            + rowSpacing * 5
            + dividerBlockHeight * 2
    }

    static func resolvedHeight(availableHeight: CGFloat) -> CGFloat {
        min(idealMenuHeight, max(triggerSize, availableHeight))
    }

    private var menuHeight: CGFloat {
        Self.resolvedHeight(availableHeight: availableHeight)
    }

    private var menuPivot: UnitPoint {
        UnitPoint(
            x: (Self.triggerSize / 2) / Self.menuWidth,
            y: 1 - (Self.triggerSize / 2) / max(menuHeight, Self.triggerSize)
        )
    }

    private var useNativeLiquidGlass: Bool {
        if #available(macOS 26, *) {
            return SurfaceCompatibility.supportsLiquidGlass && !reduceTransparency && contrast != .increased
        }
        return false
    }

    private func morphAnimation(isShowing: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return isShowing ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation
    }

    private var menuTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .scale(scale: 0.72, anchor: menuPivot).combined(with: .opacity),
            removal: .scale(scale: 0.76, anchor: menuPivot).combined(with: .opacity)
        )
    }

    var body: some View {
        let menuShape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        let triggerShape = Circle()
        let targetWidth = isPresented ? Self.menuWidth : Self.triggerSize
        let targetHeight = isPresented ? menuHeight : Self.triggerSize
        let surfaceShape = RoundedRectangle(
            cornerRadius: isPresented ? Self.cornerRadius : Self.triggerSize / 2,
            style: .continuous
        )
        Group {
            if #available(macOS 26, *), useNativeLiquidGlass {
                GlassEffectContainer {
                    surfaceShape
                        .fill(.clear)
                        .frame(width: targetWidth, height: targetHeight)
                        .glassEffect(.regular, in: surfaceShape)
                        .glassHoverFeedback(in: surfaceShape, illumination: !isPresented)
                        .overlay(alignment: .bottomLeading) {
                            ZStack(alignment: .bottomLeading) {
                                if isPresented {
                                    menuContent
                                        .actionArrowCursor()
                                        .transition(.opacity)
                                } else {
                                    trigger
                                        .transition(.opacity)
                                }
                            }
                            .frame(width: targetWidth, height: targetHeight, alignment: .bottomLeading)
                            .clipShape(surfaceShape)
                        }
                        .glassEffect(.identity)
                }
            } else {
                ZStack(alignment: .bottomLeading) {
                    trigger
                        .nativeGlassBackground(in: triggerShape)
                        .glassHoverFeedback(in: triggerShape, illumination: !isPresented)
                        .opacity(isPresented ? 0 : 1)
                        .allowsHitTesting(!isPresented)
                        .accessibilityHidden(isPresented)

                    ZStack(alignment: .bottomLeading) {
                        if isPresented {
                            menuContent
                                .actionArrowCursor()
                                .nativeGlassBackground(in: menuShape)
                                .legacyFloatingShadow(radius: 18, y: 8)
                                .transition(menuTransition)
                        }
                    }
                    .allowsHitTesting(isPresented)
                    .zIndex(1)
                }
            }
        }
        .animation(morphAnimation(isShowing: isPresented), value: isPresented)
        .frame(width: targetWidth, height: targetHeight, alignment: .bottomLeading)
        .onChange(of: isPresented, initial: true) { _, presented in
            if presented {
                focusedIndex = nil
                hoverGate.reset()
            }
            onSurfaceSizeChange(Self.menuWidth, menuHeight)
        }
        .onChange(of: menuHeight) { _, height in
            onSurfaceSizeChange(Self.menuWidth, height)
        }
        .background {
            ChatLocalEventMonitor(
                enabled: isPresented,
                surface: .popover,
                contentView: { menuAnchor.view },
                dismiss: { setPresented(false) },
                onKeyDown: handleKeyDown
            )
            .allowsHitTesting(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
            if let owner = menuAnchor.view?.window, event.object as? NSWindow === owner {
                setPresented(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
            if let owner = menuAnchor.view?.window, event.object as? NSWindow === owner {
                setPresented(false)
            }
        }
        .onDisappear { isPresented = false }
    }

    private func setPresented(_ value: Bool) {
        guard isPresented != value else { return }
        if value {
            onWillOpen()
        }
        withAnimation(morphAnimation(isShowing: value)) {
            isPresented = value
        }
    }

    private var trigger: some View {
        Button {
            focusedIndex = nil
            setPresented(true)
        } label: {
            Image(mingCute: "line.2.horizontal", size: 20)
                .foregroundStyle(ThemeColor.kIcon.color(for: scheme))
                .frame(width: Self.triggerSize, height: Self.triggerSize)
                .contentShape(Circle())
        }
        .buttonStyle(.pressless)
        .focusable(false)
        .help(NSLocalizedString("菜单", comment: ""))
        .accessibilityLabel(NSLocalizedString("菜单", comment: ""))
        .accessibilityIdentifier("launcher-app-menu-button")
    }

    @ViewBuilder
    private var menuContent: some View {
        let rows = menuBody
        Group {
            if Self.idealMenuHeight <= menuHeight {
                rows
            } else {
                SearchResultsScrollView(bottomFade: 10) { rows }
                    .focusable(false)
            }
        }
        .frame(width: Self.menuWidth, height: menuHeight, alignment: .top)
        .background(AppMenuReader(anchor: menuAnchor).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launcher-app-menu-list")
    }

    private var indexedSections: [(offset: Int, header: String?, items: [(index: Int, item: LauncherAppMenuItem)])] {
        var nextIndex = 0
        return sections.enumerated().map { sectionOffset, section in
            switch section {
            case .items(let header, let items):
                let indexed = items.map { item -> (index: Int, item: LauncherAppMenuItem) in
                    defer { nextIndex += 1 }
                    return (nextIndex, item)
                }
                return (sectionOffset, header, indexed)
            }
        }
    }

    private var menuBody: some View {
        let layoutSections = indexedSections
        return VStack(spacing: 0) {
            ForEach(layoutSections, id: \.offset) { section in
                if section.offset > 0 {
                    SettingsChoiceMenuDivider()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
                if let header = section.header {
                    Text(header)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtlest.color(for: scheme))
                        .frame(maxWidth: .infinity, minHeight: Self.headerHeight, maxHeight: Self.headerHeight, alignment: .leading)
                        .padding(.horizontal, 10)
                }
                VStack(spacing: Self.rowSpacing) {
                    ForEach(section.items, id: \.item.id) { entry in
                        LauncherAppMenuRow(
                            item: entry.item,
                            highlighted: focusedIndex == entry.index,
                            onHover: { inside in
                                if inside, hoverGate.allowsHover() {
                                    focusedIndex = entry.index
                                } else if !inside, focusedIndex == entry.index {
                                    focusedIndex = nil
                                }
                            },
                            action: { activate(entry.item) }
                        )
                    }
                }
            }
        }
        .padding(Self.menuPadding)
        .frame(width: Self.menuWidth, alignment: .top)
    }

    private func activate(_ item: LauncherAppMenuItem) {
        setPresented(false)
        DispatchQueue.main.async {
            item.action()
        }
    }

    private func moveFocus(by step: Int) {
        let count = flatItems.count
        guard count > 0 else { return }
        guard let current = focusedIndex else {
            focusedIndex = step > 0 ? 0 : count - 1
            return
        }
        focusedIndex = (current + step + count) % count
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard isPresented else { return false }
        guard let view = menuAnchor.view, event.window === view.window else {
            setPresented(false)
            return false
        }
        if event.modifierFlags.contains(.command) {
            setPresented(false)
            return false
        }
        switch event.keyCode {
        case 53:
            setPresented(false)
            return true
        case 125:
            moveFocus(by: 1)
            return true
        case 126:
            moveFocus(by: -1)
            return true
        case 48:
            moveFocus(by: event.modifierFlags.contains(.shift) ? -1 : 1)
            return true
        case 36, 76, 49:
            let items = flatItems
            if let index = focusedIndex, items.indices.contains(index) {
                activate(items[index])
            }
            return true
        default:
            return true
        }
    }
}

private struct LauncherAppMenuRow: View {
    let item: LauncherAppMenuItem
    let highlighted: Bool
    let onHover: (Bool) -> Void
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var foreground: Color {
        item.destructive
            ? ThemeColor.kTextNegative.color(for: scheme)
            : ThemeColor.kText.color(for: scheme)
    }

    private var highlightFill: Color {
        guard highlighted else { return .clear }
        return item.destructive
            ? ThemeColor.kTextNegative.color(for: scheme).opacity(scheme == .dark ? 0.18 : 0.10)
            : ThemeColor.kInteractionHover.color(for: scheme)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                iconView
                    .frame(width: 18, height: 18)
                Text(item.title)
                    .font(LauncherTypography.menuRowTitle)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let shortcut = item.shortcut, !shortcut.isEmpty {
                    LauncherActionKeyCap(value: shortcut)
                        .fixedSize()
                }
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: LauncherMorphingAppMenu.rowHeight, maxHeight: LauncherMorphingAppMenu.rowHeight)
            .background(highlightFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.pressless)
        .focusable(false)
        .onHover(perform: onHover)
        .accessibilityIdentifier("launcher-app-menu-\(item.id)")
    }

    @ViewBuilder
    private var iconView: some View {
        switch item.icon {
        case .mingCute(let name):
            Image(mingCute: name, size: 16)
        case .templateAsset(let asset):
            Image(asset)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 15, height: 15)
        }
    }
}

@MainActor
private final class AppMenuAnchor {
    weak var view: NSView?
}

private struct AppMenuReader: NSViewRepresentable {
    let anchor: AppMenuAnchor
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }
}

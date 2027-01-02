import AppKit
import CoreText
import SwiftUI
import Theme
import ToolService

/// Preference anchor contributed by the circular menu trigger so the
/// shell can render the morphing glass menu above results and forms without clipping.
struct LauncherAppMenuAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// Reserves the 36 × 36 circular trigger slot inside any action bar.
struct LauncherAppMenuTriggerPlaceholder: View {
    static let size = DSLauncherSizing.action

    var body: some View {
        Color.clear
            .frame(width: Self.size, height: Self.size)
            .accessibilityHidden(true)
            .anchorPreference(key: LauncherAppMenuAnchorKey.self, value: .bounds) { $0 }
    }
}

/// Host callbacks for the common application commands.
struct LauncherAppMenuActions {
    let settingsShortcut: String
    let openSettings: @MainActor () -> Void
    let openAbout: @MainActor () -> Void
    let openURL: @MainActor (URL) -> Void
    let quit: @MainActor () -> Void

    /// Standalone previews have no app or external side effects.
    @MainActor static var preview: Self {
        Self(settingsShortcut: SettingsPreferences().shortcut(.settings).label,
             openSettings: {}, openAbout: {}, openURL: { _ in }, quit: {})
    }

    @MainActor
    static func standard(app: AppModel, beforeQuit: @escaping @MainActor () -> Void = {},
                         beforeOpen: @escaping @MainActor () -> Void = {}) -> Self {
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
                beforeQuit()
                NSApp.terminate(nil)
            }
        )
    }
}

enum LauncherAppMenuGroup: Hashable {
    case window, editing
    case app
    case community
    case quit
}

struct LauncherAppMenuItem: Identifiable {
    let id: String
    let title: String
    let icon: LauncherActionIcon
    let group: LauncherAppMenuGroup
    var shortcut: String? = nil
    var disabled = false
    var searchKeywords: [String] = []
    let action: @MainActor () -> Void
}

@MainActor
enum LauncherAppMenuCatalog {
    static let latestReleaseURL = ToolService.appRepositoryURL.appendingPathComponent("releases/latest")
    static let feedbackURL = ToolService.appRepositoryURL.appendingPathComponent("issues")
    static let changelogURL = ToolService.appRepositoryURL.appendingPathComponent("releases")
    static let repositoryURL = ToolService.appRepositoryURL
    static let xProfileURL = URL(string: "https://x.com/NiallxYoung")!
    static let contactAuthorURL = URL(string: "mailto:niallyoung2002@gmail.com")!

    static func items(actions: LauncherAppMenuActions) -> [LauncherAppMenuItem] {
        let installedVersion = ToolService.currentAppVersion
        let communityKeyword = NSLocalizedString("社区", comment: "")
        return [
            LauncherAppMenuItem(
                id: "latest-release",
                title: NSLocalizedString("了解最新版本", comment: ""),
                icon: .glyph("tag"),
                group: .app,
                searchKeywords: ["release", "latest", "version", installedVersion, "v\(installedVersion)", "asky", "版本"]
            ) { actions.openURL(Self.latestReleaseURL) },
            LauncherAppMenuItem(
                id: "feedback",
                title: NSLocalizedString("反馈问题", comment: ""),
                icon: .glyph("bubble.left"),
                group: .app,
                searchKeywords: ["feedback", "issue", "bug", "report"]
            ) { actions.openURL(Self.feedbackURL) },
            LauncherAppMenuItem(
                id: "changelog",
                title: NSLocalizedString("更新日志", comment: ""),
                icon: .glyph("doc.text"),
                group: .app,
                searchKeywords: ["changelog", "releases", "release notes", "更新"]
            ) { actions.openURL(Self.changelogURL) },
            LauncherAppMenuItem(
                id: "about",
                title: NSLocalizedString("关于 Asky", comment: ""),
                icon: .glyph("info.circle"),
                group: .app,
                searchKeywords: ["about", "asky", "version", installedVersion]
            ) { actions.openAbout() },
            LauncherAppMenuItem(
                id: "settings",
                title: NSLocalizedString("设置", comment: ""),
                icon: .glyph("gearshape"),
                group: .app,
                shortcut: actions.settingsShortcut,
                searchKeywords: ["settings", "preferences", "偏好"]
            ) { actions.openSettings() },
            LauncherAppMenuItem(
                id: "github",
                title: NSLocalizedString("前往 GitHub 仓库", comment: ""),
                icon: .asset("GitHubMark"),
                group: .community,
                searchKeywords: ["github", "repo", "repository", "open source", "community", communityKeyword]
            ) { actions.openURL(Self.repositoryURL) },
            LauncherAppMenuItem(
                id: "x",
                title: NSLocalizedString("关注 X", comment: ""),
                icon: .glyph("social-x"),
                group: .community,
                searchKeywords: ["x", "twitter", "follow", "community", communityKeyword]
            ) { actions.openURL(Self.xProfileURL) },
            LauncherAppMenuItem(
                id: "contact",
                title: NSLocalizedString("联系作者", comment: ""),
                icon: .glyph("at"),
                group: .community,
                searchKeywords: ["contact", "author", "email", "mail", "community", communityKeyword]
            ) { actions.openURL(Self.contactAuthorURL) },
            LauncherAppMenuItem(
                id: "quit",
                title: NSLocalizedString("退出 Asky", comment: ""),
                icon: .glyph("power"),
                group: .quit,
                searchKeywords: ["quit", "exit", "asky"]
            ) { actions.quit() },
        ]
    }

    static func filteredItems(query: String, actions: LauncherAppMenuActions,
                              windowItems: [LauncherAppMenuItem] = []) -> [LauncherAppMenuItem] {
        filteredItems(query: query, in: windowItems + items(actions: actions))
    }

    static func filteredItems(query: String, in all: [LauncherAppMenuItem]) -> [LauncherAppMenuItem] {
        let search = ActionMenuSearch(query)
        guard !search.tokens.isEmpty else { return all }
        return all.filter { item in
            var candidates = [item.title] + item.searchKeywords
            if let shortcut = item.shortcut {
                candidates.append(shortcut.replacingOccurrences(of: " ", with: ""))
            }
            return search.matches(candidates)
        }
    }

    static func listHeight(for items: [LauncherAppMenuItem]) -> CGFloat {
        let verticalPadding = SettingsChoiceLayout.menuPadding * 2
        guard !items.isEmpty else { return verticalPadding + MoreActionsLayout.emptyRowHeight }
        var total = verticalPadding + CGFloat(items.count) * 36
        for idx in 1..<items.count {
            total += items[idx - 1].group != items[idx].group
                ? (12 + SettingsChoiceLayout.dividerHeight)
                : 4
        }
        return total
    }

    static func menuHeight(for items: [LauncherAppMenuItem], availableHeight: CGFloat) -> CGFloat {
        MoreActionsLayout.height(listHeight: listHeight(for: items), available: availableHeight)
    }
}

/// Only the two-line application menu uses this compact width. Contextual actions keep their own layout.
@MainActor
enum AppMenuWidth {
    static let compact: CGFloat = 256
    static let shortcutGap: CGFloat = 16

    static func naturalWidth(of item: LauncherAppMenuItem) -> CGFloat {
        let rows = AgentMenuLayout.rows
        let title = NSAttributedString(string: item.title, attributes: [.font: rows.measurementFont])
        let line = CTLineCreateWithAttributedString(title)
        let text = ceil(CTLineGetTypographicBounds(line, nil, nil, nil))
        let content = 2 * (SettingsChoiceLayout.menuPadding + SettingsChoiceLayout.rowHorizontalPadding)
            + rows.iconSlotWidth + rows.iconSpacing + text
        guard let shortcut = item.shortcut, !shortcut.isEmpty else { return content }
        let keys = LauncherActionKeyCap.tokens(for: shortcut)
        let size = KeycapBadge.Size.compact
        let badges = keys.reduce(CGFloat.zero) { $0 + size.width(of: $1) }
        return content + shortcutGap + badges + CGFloat(max(0, keys.count - 1)) * size.spacing
    }

    static func preferred(for unfiltered: [LauncherAppMenuItem]) -> CGFloat {
        unfiltered.reduce(compact) { max($0, naturalWidth(of: $1)) }
    }
}

enum AppMenuPlacement {
    case bottomLeading, topLeading

    var alignment: Alignment { self == .topLeading ? .topLeading : .bottomLeading }

    @MainActor func frame(anchor: CGRect, in size: CGSize, listHeight: CGFloat, preferredWidth: CGFloat) -> CGRect {
        let availableHeight = self == .topLeading ? size.height - anchor.minY : anchor.maxY
        let width = max(anchor.width, min(preferredWidth, size.width - 2 * anchor.minX))
        let height = MoreActionsLayout.height(listHeight: listHeight, available: max(anchor.height, availableHeight - 12))
        return CGRect(x: anchor.minX, y: self == .topLeading ? anchor.minY : anchor.maxY - height,
                      width: width, height: height)
    }
}

struct AppMenuHeader {
    let identifier: String
    let iconMeasurement: String
    let items: [LauncherAppMenuItem]
    var tooltip = NSLocalizedString("菜单", comment: "")
    var onCancel: @MainActor (NSWindow) -> Void = { _ in }
    var handlesShortcut: @MainActor (NSEvent) -> Bool = { _ in false }
}

/// All hosts share one list, focus handler and glass surface.
struct LauncherAppMenuOverlay: View {
    let anchor: Anchor<CGRect>
    @Binding var isPresented: Bool
    let actions: LauncherAppMenuActions
    var onWillOpen: () -> Void = {}
    var onMenuFrameChange: (CGRect) -> Void = { _ in }

    var header: AppMenuHeader?
    @State var focus = LauncherAppMenuFocus()

    var body: some View {
        let all = (header?.items ?? []) + LauncherAppMenuCatalog.items(actions: actions)
        // Measure before filtering, outside the geometry and search updates. Skip layout work for closed menus.
        let preferredWidth = isPresented ? AppMenuWidth.preferred(for: all) : AppMenuWidth.compact
        GeometryReader { geometry in
            let rect = geometry[anchor]
            let placement: AppMenuPlacement = header == nil ? .bottomLeading : .topLeading
            let filteredItems = LauncherAppMenuCatalog.filteredItems(query: focus.query, in: all)
            let listHeight = LauncherAppMenuCatalog.listHeight(for: filteredItems)
            let menu = placement.frame(anchor: rect, in: geometry.size, listHeight: listHeight, preferredWidth: preferredWidth)
            let hitRect = CGRect(x: menu.minX, y: geometry.size.height - menu.maxY, width: menu.width, height: menu.height)
            let surface = isPresented ? menu : rect
            LauncherMorphingAppMenu(
                isPresented: $isPresented,
                items: filteredItems,
                menuWidth: menu.width,
                menuHeight: menu.height,
                listHeight: listHeight,
                onWillOpen: onWillOpen,
                header: header,
                focus: focus
            )
            .frame(width: surface.width, height: surface.height, alignment: placement.alignment)
            .position(x: surface.midX, y: surface.midY)
            .onChange(of: hitRect, initial: true) { _, frame in
                onMenuFrameChange(frame)
            }
        }
    }
}

@MainActor @Observable
final class LauncherAppMenuFocus {
    enum KeyAction: Equatable { case cancel, move, activate, command, edit }

    static func keyAction(_ event: NSEvent, composing: Bool) -> KeyAction {
        guard !composing else { return .edit }
        if event.modifierFlags.contains(.command) { return .command }
        switch event.keyCode {
        case 53: return .cancel
        case 125, 126, 48: return .move
        case 36, 76: return .activate
        default: return .edit
        }
    }

    var query = ""
    var selectedIndex = 0
    var actionNavigation = MoreActionsNavigation()

    func moveFocus(_ event: NSEvent, items: [LauncherAppMenuItem]) {
        let enabled = items.indices.filter { !items[$0].disabled }
        let backwards = event.keyCode == 126 || (event.keyCode == 48 && event.modifierFlags.contains(.shift))
        let step = backwards ? -1 : 1
        if let next = MenuSelectionNavigation.clampedElement(in: enabled, current: selectedIndex, delta: step),
           next != selectedIndex {
            selectedIndex = next
            actionNavigation.revealFromKeyboard(next)
        }
    }
}

struct LauncherMorphingAppMenu: View {
    @Binding var isPresented: Bool
    let items: [LauncherAppMenuItem]
    let menuWidth: CGFloat
    let menuHeight: CGFloat
    let listHeight: CGFloat
    let onWillOpen: () -> Void

    var header: AppMenuHeader?
    private var placement: AppMenuPlacement { header == nil ? .bottomLeading : .topLeading }
    private var identifier: String { header?.identifier ?? "launcher-app-menu" }
    private var firstEnabled: Int { items.firstIndex { !$0.disabled } ?? -1 }

    @Bindable var focus: LauncherAppMenuFocus
    @State private var menuAnchor = AppMenuAnchor()
    @State private var isTriggerPressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    static let triggerSize: CGFloat = LauncherAppMenuTriggerPlaceholder.size
    static let cornerRadius = SettingsChoiceLayout.menuCornerRadius

    private var menuPivot: UnitPoint {
        let offset = (Self.triggerSize / 2) / max(menuHeight, Self.triggerSize)
        return UnitPoint(
            x: (Self.triggerSize / 2) / max(menuWidth, Self.triggerSize),
            y: placement == .topLeading ? offset : 1 - offset
        )
    }

    @Environment(\.dsGlassOverride) private var glassOverride
    private var useNativeLiquidGlass: Bool {
        SurfaceCompatibility.usesNativeGlassControl(
            glassOverride: glassOverride,
            reduceTransparency: reduceTransparency,
            contrast: contrast
        )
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
        let targetWidth = isPresented ? menuWidth : Self.triggerSize
        let targetHeight = isPresented ? menuHeight : Self.triggerSize
        let surfaceShape = RoundedRectangle(
            cornerRadius: isPresented ? Self.cornerRadius : Self.triggerSize / 2,
            style: .continuous
        )
        Group {
            if #available(macOS 26, *), useNativeLiquidGlass {
                GlassEffectContainer {
                    ZStack(alignment: placement.alignment) {
                        if isPresented {
                            menuContent
                                .actionArrowCursor()
                                .transition(.opacity)
                        } else {
                            trigger
                                .transition(.opacity)
                        }
                    }
                    .frame(width: targetWidth, height: targetHeight, alignment: placement.alignment)
                    .clipShape(surfaceShape)
                    .glassEffect(isPresented ? .regular : .regular.interactive(), in: surfaceShape)
                    .contentShape(.interaction, surfaceShape)
                    .glassHoverFeedback(in: surfaceShape, illumination: !isPresented, legacyOnly: true)
                    .buttonPressScale(isTriggerPressed && !isPresented)
                }
            } else {
                ZStack(alignment: placement.alignment) {
                    trigger
                        .interactiveGlassSurface(in: triggerShape, illumination: !isPresented)
                        .buttonPressScale(isTriggerPressed && !isPresented)
                        .opacity(isPresented ? 0 : 1)
                        .allowsHitTesting(!isPresented)
                        .accessibilityHidden(isPresented)

                    Group {
                        if placement == .topLeading {
                            // Resize the surface, keeping the field editor at 1:1 while AppKit aligns its caret.
                            ZStack(alignment: placement.alignment) {
                                if isPresented {
                                    menuContent.actionArrowCursor().transition(.opacity)
                                }
                            }
                            .frame(width: targetWidth, height: targetHeight, alignment: placement.alignment)
                            .clipShape(surfaceShape)
                            .launcherMenuBackdrop(in: surfaceShape, radius: 18, y: 8)
                            .opacity(isPresented ? 1 : 0)
                        } else {
                            ZStack(alignment: placement.alignment) {
                                if isPresented {
                                    menuContent
                                        .actionArrowCursor()
                                        .launcherMenuBackdrop(in: menuShape, radius: 18, y: 8)
                                        .transition(menuTransition)
                                }
                            }
                        }
                    }
                    .allowsHitTesting(isPresented)
                    .zIndex(1)
                }
            }
        }
        .animation(morphAnimation(isShowing: isPresented), value: isPresented)
        .frame(width: targetWidth, height: targetHeight, alignment: placement.alignment)
        .onChange(of: isPresented, initial: true) { _, presented in
            if !presented { focus.query = "" }
            focus.selectedIndex = firstEnabled
            if presented {
                isTriggerPressed = false
            }
        }
        .onChange(of: focus.query) { _, _ in
            focus.selectedIndex = firstEnabled
        }
        .onChange(of: items.map(\.disabled)) { _, _ in
            if !items.indices.contains(focus.selectedIndex) || items[focus.selectedIndex].disabled {
                focus.selectedIndex = firstEnabled
            }
        }
        .background {
            ChatLocalEventMonitor(
                enabled: isPresented,
                surface: .popover,
                contentView: { menuAnchor.view },
                dismiss: cancel,
                onKeyDown: handleKeyDown
            )
            .allowsHitTesting(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
            guard !ScreenshotSelectionOverlaySession.isOverlayVisible else { return }
            if let owner = menuAnchor.view?.window, event.object as? NSWindow === owner {
                setPresented(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
            if let owner = menuAnchor.view?.window, event.object as? NSWindow === owner {
                setPresented(false)
            }
        }
        .onDisappear {
            isPresented = false
            isTriggerPressed = false
        }
    }

    private func setPresented(_ value: Bool) {
        guard isPresented != value else { return }
        if value {
            isTriggerPressed = false
            onWillOpen()
        }
        withAnimation(morphAnimation(isShowing: value)) {
            isPresented = value
        }
    }

    private func cancel() {
        let window = menuAnchor.view?.window
        setPresented(false)
        if let window, window.isKeyWindow, window.attachedSheet == nil { header?.onCancel(window) }
    }

    private var trigger: some View {
        Button {
            focus.selectedIndex = firstEnabled
            setPresented(true)
        } label: {
            if let header {
                WindowHeaderMenuIcon(symbol: "line.2.horizontal", measurement: header.iconMeasurement)
                    .measureWindowChrome(header.identifier)
            } else {
                Image(mingCute: "line.2.horizontal", size: 20)
                    .foregroundStyle(ThemeColor.kIcon.color(for: scheme))
                    .frame(width: Self.triggerSize, height: Self.triggerSize)
                    .contentShape(Circle())
            }
        }
        .buttonStyle(PressTrackingButtonStyle(isPressed: $isTriggerPressed))
        .focusable(false)
        .help(header?.tooltip ?? NSLocalizedString("菜单", comment: ""))
        .accessibilityLabel(header?.tooltip ?? NSLocalizedString("菜单", comment: ""))
        .accessibilityIdentifier(header?.identifier ?? "launcher-app-menu-button")
    }

    private var menuContent: some View {
        SearchableActionsMenu(
            query: $focus.query,
            isPresented: isPresented,
            height: menuHeight,
            listHeight: listHeight,
            navigation: focus.actionNavigation,
            lastID: items.indices.last,
            identifier: identifier
        ) {
            menuRows
        }
        .frame(width: menuWidth, height: menuHeight, alignment: .top)
        .background(AppMenuReader(anchor: menuAnchor).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier + "-list")
    }

    private var menuRows: some View {
        ActionMenuRows(spacing: 0) {
            if items.isEmpty {
                MoreActionsEmptyRow()
                    .accessibilityIdentifier(identifier + "-empty")
            } else {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        if items[index - 1].group != item.group {
                            SettingsChoiceMenuDivider()
                                .padding(.horizontal, 6)
                                .padding(.vertical, 6)
                        } else {
                            Color.clear.frame(height: 4)
                        }
                    }
                    ActionMenuButton(title: item.title, icon: item.icon, disabled: item.disabled,
                                     highlighted: focus.selectedIndex == index, tracksHover: false,
                                     shortcut: item.shortcut,
                                     minimumGap: item.shortcut?.isEmpty == false ? AppMenuWidth.shortcutGap : 0) {
                        activate(item)
                    }
                    .background {
                        MoreActionPointer(index: index) {
                            if !item.disabled && focus.selectedIndex != index { focus.selectedIndex = index }
                        }
                    }
                    .accessibilityAddTraits(focus.selectedIndex == index ? .isSelected : [])
                    .menuScrollTarget(MoreActionsRowID(index))
                    .accessibilityIdentifier(identifier + "-" + item.id)
                }
            }
        }
        .frame(width: menuWidth, alignment: .top)
        .foregroundStyle(ThemeColor.kText)
    }

    private func activate(_ item: LauncherAppMenuItem) {
        guard !item.disabled else { return }
        setPresented(false)
        DispatchQueue.main.async {
            item.action()
        }
    }

    private func isSearchEditingShortcut(_ event: NSEvent) -> Bool {
        let key = event.charactersIgnoringModifiers?.lowercased()
        if let key, ["a", "c", "v", "x", "z"].contains(key) { return true }
        return [51, 117, 123, 124].contains(event.keyCode)
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard isPresented else { return false }
        guard let view = menuAnchor.view, event.window === view.window else {
            setPresented(false)
            return false
        }
        let composing = (view.window?.firstResponder as? NSTextView)?.hasMarkedText() == true
        switch LauncherAppMenuFocus.keyAction(event, composing: composing) {
        case .edit:
            return false
        case .command:
            if header?.handlesShortcut(event) == true || isSearchEditingShortcut(event) { return false }
            setPresented(false)
            return false
        case .cancel:
            cancel()
        case .move:
            focus.moveFocus(event, items: items)
        case .activate:
            if items.indices.contains(focus.selectedIndex) { activate(items[focus.selectedIndex]) }
        }
        return true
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

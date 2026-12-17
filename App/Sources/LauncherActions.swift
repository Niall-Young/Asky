import SwiftUI
import Contracts
import Theme
import ToolService

struct LauncherAction {
    enum Kind { case copyCommandLink(URL), askAIScoped, tileWindow(WindowTilingCommandID), moveWindowDisplay(Int), minimizeWindow, hideWindowApplication, quitWindowApplication, closeWindow, continueCalculation, deleteCalculation, editCommand(String), disableCommand(String), snippet(SnippetOperation), openQuicklink(UUID), copyQuicklinkTarget(UUID), revealQuicklinkInFinder(UUID), editQuicklink(UUID), result(ResultAction), previewFile, copyPath, copyFile, copyFileName, showFileInfo, enterFolder, fillAnswer(String), copyCalculation(String) }
    var isNegative: Bool {
        if case .snippet(.delete) = kind { return true }
        if case .disableCommand = kind { return true }
        if case .deleteCalculation = kind { return true }
        if case .closeWindow = kind { return true }
        if case .quitWindowApplication = kind { return true }
        return false
    }
    let title: String
    let icon: String
    let shortcut: String?
    let kind: Kind
    let localizationTable: AppStringsTable

    init(title: String, icon: String, shortcut: String?, kind: Kind, table: AppStringsTable = .launcher) {
        self.title = title
        self.icon = icon
        self.shortcut = shortcut
        self.kind = kind
        self.localizationTable = table
    }

    var localizedTitle: String {
        L10n.text(title, table: localizationTable, comment: "Launcher action")
    }

    init(action: ResultAction, source: SearchSource, shortcut: String? = nil) {
        let presentation: (String, String) = switch action {
        case .open: (source == .app ? "打开应用" : source == .clipboard ? "复制" : "打开", "arrow.up.right")
        case .revealInFinder: ("在访达中显示", "folder")
        case .switchTo: ("切换标签页", "globe")
        case .copy: ("复制结果", "doc.on.clipboard")
        case .openURL: ("打开链接", "link")
        case .runTerminal: ("运行命令", "terminal")
        case .runShortcut: ("运行快捷指令", "square.stack.3d.up")
        case .askAI: ("询问 AI", "sparkles")
        }
        self.init(title: presentation.0, icon: presentation.1, shortcut: shortcut, kind: .result(action))
    }
}

/// Floats over the scrolling results. The list owns the matching edge dissolve.
struct LauncherActionBar: View {
    @Bindable var model: LauncherModel

    var body: some View {
        HStack {
            if let primary = model.primaryLauncherAction { actionButton(primary) }
            if let finder = model.finderLauncherAction { actionButton(finder) }
            Spacer(minLength: 12)
            switch model.secondaryActionPresentation {
            case .none:
                EmptyView()
            case .direct(let action):
                actionButton(action)
                    .fixedSize()
                    .accessibilityIdentifier("launcher-secondary-button")
            case .menu:
                LauncherActionLabel(title: "更多", shortcut: model.actionPreferences.shortcut(.launcherMore).label)
                    .fixedSize()
                    .hidden()
                    .accessibilityHidden(true)
                    .anchorPreference(key: LauncherMoreAnchorKey.self, value: .bounds) { $0 }
            }
        }
        .padding([.horizontal, .bottom], GlassWindowLayout.edgeInset)
        .frame(height: LauncherLayout.actionBarHeight, alignment: .bottom)
    }

    private func actionButton(_ action: LauncherAction) -> some View {
        Button { model.performLauncherAction(action) } label: {
            LauncherActionLabel(title: action.title, shortcut: action.shortcut,
                                tableName: action.localizationTable.rawValue, isNegative: action.isNegative)
        }
        .buttonStyle(LauncherActionButtonStyle())
    }
}

struct LauncherActionLabel: View {
    let title: String
    let shortcut: String?
    var tableName = "Launcher"
    var isNegative = false
    var titleArgument: String?
    var icon: NSImage?

    var localizedTitle: String {
        let format = NSLocalizedString(title, tableName: tableName, comment: "Launcher action")
        return titleArgument.map { String(format: format, $0) } ?? format
    }

    var body: some View {
        HStack(spacing: 8) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
            }
            Text(localizedTitle).lineLimit(1)
            if let shortcut { LauncherActionKeyCap(value: shortcut) }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(isNegative ? ThemeColor.kTextNegative : ThemeColor.kText)
        .padding(.leading, 12)
        .padding(.trailing, shortcut == nil ? 12 : 7)
        .frame(height: 32)
        .contentShape(Capsule())
    }
}

struct LauncherActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .nativeGlassBackground(in: Capsule())
            .contentShape(.interaction, Capsule())
            .glassHoverFeedback(in: Capsule())
    }
}

enum LauncherShortcutToken: Equatable, Sendable {
    case icon(String)
    case text(String)
}

struct LauncherActionKeyCap: View {
    static let tagHeight: CGFloat = 20
    static let tagMinWidth: CGFloat = 20
    static let tagCornerRadius: CGFloat = 6
    static let tagSpacing: CGFloat = 4
    static let iconSize: CGFloat = 11

    let value: String

    nonisolated static func tokens(for value: String) -> [LauncherShortcutToken] {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var result: [LauncherShortcutToken] = []
        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            let char = trimmed[index]
            if char.isWhitespace {
                index = trimmed.index(after: index)
                continue
            }
            if let symbol = modifierSymbol(for: char) {
                result.append(.icon(symbol))
                index = trimmed.index(after: index)
                continue
            }
            break
        }

        let remainder = trimmed[index...].trimmingCharacters(in: .whitespacesAndNewlines)
        if !remainder.isEmpty {
            if let symbol = keySymbol(for: remainder) {
                result.append(.icon(symbol))
            } else {
                result.append(.text(remainder))
            }
        }
        return result
    }

    nonisolated private static func modifierSymbol(for character: Character) -> String? {
        switch character {
        case "⌘": "command"
        case "⇧": "shift"
        case "⌥": "option"
        case "⌃": "control"
        case "🌐": "globe"
        default: nil
        }
    }

    nonisolated private static func keySymbol(for key: String) -> String? {
        switch key.lowercased() {
        case "↵", "↩", "⏎", "return", "enter": "return"
        case "⌫", "delete", "backspace": "delete.left"
        case "←": "arrow.left"
        case "→": "arrow.right"
        case "↑": "arrow.up"
        case "↓": "arrow.down"
        case "⌘": "command"
        case "⇧": "shift"
        case "⌥": "option"
        case "⌃": "control"
        case "🌐": "globe"
        default: nil
        }
    }

    var body: some View {
        let items = Self.tokens(for: value)
        HStack(spacing: Self.tagSpacing) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, token in
                LauncherKeyCapTag(token: token)
            }
        }
        .accessibilityHidden(true)
    }
}

struct LauncherKeyCapTag: View {
    let token: LauncherShortcutToken

    init(token: LauncherShortcutToken) {
        self.token = token
    }

    init(text: String) {
        self.token = .text(text)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LauncherActionKeyCap.tagCornerRadius, style: .continuous)
        Group {
            switch token {
            case .icon(let symbol):
                Image(mingCute: symbol, size: LauncherActionKeyCap.iconSize)
                    .padding(.horizontal, 4)
            case .text(let label):
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, label.count == 1 ? 4 : 6)
            }
        }
        .foregroundStyle(ThemeColor.kTextSubtle)
        .frame(minWidth: LauncherActionKeyCap.tagMinWidth, minHeight: LauncherActionKeyCap.tagHeight)
        .frame(height: LauncherActionKeyCap.tagHeight)
        .overlay(shape.strokeBorder(ThemeColor.kBorderPrimary, lineWidth: 1))
    }
}

/// Menu content shares the launcher window and leaves the native editor focused.
struct LauncherActionsMenu: View {
    @Bindable var model: LauncherModel
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        VStack(spacing: 4) {
            ForEach(Array(model.secondaryActions.enumerated()), id: \.offset) { index, action in
                Button { model.performLauncherAction(action) } label: {
                    HStack(spacing: 10) {
                        Text(action.localizedTitle)
                        Spacer(minLength: 8)
                        if let shortcut = action.shortcut { LauncherActionKeyCap(value: shortcut) }
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(action.isNegative ? ThemeColor.kTextNegative : ThemeColor.kText)
                    .padding(.horizontal, 10)
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .focusable(false)
                .background(model.actionSelection == index ? ThemeColor.kInteractionHover.color(for: colorScheme) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 10))
                .onHover { if $0 { model.actionSelection = index } }
                .accessibilityAddTraits(model.actionSelection == index ? .isSelected : [])
                .id(index)
                .accessibilityIdentifier("launcher-action-\(index)")
            }
        }
        .padding(8)
        .frame(width: LauncherLayout.actionsMenuWidth)
        .foregroundStyle(ThemeColor.kText)
        .accessibilityIdentifier("launcher-actions-menu")
    }
}

/// The footer contributes only its anchor; the shell draws the transforming surface
/// above all result rows, without clipping it to the footer's 32-point height.
struct LauncherMoreAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct MorphingActionsContainer<MenuContent: View>: View {
    let isPresented: Bool
    let menuHeight: CGFloat
    let shortcutLabel: String
    let accessibilityIdentifier: String
    let toggle: () -> Void
    @ViewBuilder let menu: () -> MenuContent
    @State private var buttonSize: CGSize = .zero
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
        return isPresented ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation
    }

    var body: some View {
        let menuShape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let menuWidth = LauncherLayout.actionsMenuWidth
        let surfaceShape = RoundedRectangle(
            cornerRadius: isPresented ? 18 : max(14, buttonSize.height / 2),
            style: .continuous
        )
        Group {
            if #available(macOS 26, *), useNativeLiquidGlass {
                GlassEffectContainer {
                    ZStack(alignment: .bottomTrailing) {
                        if isPresented {
                            menu()
                                .transition(.opacity)
                        } else {
                            nativeButton
                                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                                    if size.width > 0, size.height > 0 {
                                        buttonSize = size
                                    }
                                }
                                .transition(.opacity)
                        }
                    }
                    .frame(
                        width: isPresented ? menuWidth : (buttonSize.width > 0 ? buttonSize.width : nil),
                        height: isPresented ? menuHeight : (buttonSize.height > 0 ? buttonSize.height : nil),
                        alignment: .bottomTrailing
                    )
                    .clipShape(surfaceShape)
                    .background {
                        surfaceShape
                            .fill(.clear)
                            .glassEffect(.regular, in: surfaceShape)
                            .glassHoverFeedback(in: surfaceShape, illumination: !isPresented)
                    }
                    .glassEffect(.identity)
                }
            } else {
                ZStack(alignment: .bottomTrailing) {
                    if isPresented {
                        menu()
                            .nativeGlassBackground(in: menuShape)
                            .legacyFloatingShadow()
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .opacity.combined(with: .scale(scale: 0.92, anchor: .bottomTrailing))
                            )
                    } else {
                        legacyButton
                            .transition(.identity)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .animation(morphAnimation, value: isPresented)
    }

    private var nativeButton: some View {
        Button(action: toggle) {
            LauncherActionLabel(title: "更多", shortcut: shortcutLabel)
        }
        .buttonStyle(.pressless)
        .contentShape(.interaction, Capsule())
        .fixedSize()
        .focusable(false)
        .accessibilityIdentifier(accessibilityIdentifier)
        .accessibilityValue("Off")
    }

    private var legacyButton: some View {
        Button(action: toggle) {
            LauncherActionLabel(title: "更多", shortcut: shortcutLabel)
        }
        .buttonStyle(LauncherActionButtonStyle())
        .fixedSize()
        .focusable(false)
        .accessibilityIdentifier(accessibilityIdentifier)
        .accessibilityValue("Off")
    }
}

struct LauncherMorphingActions: View {
    @Bindable var model: LauncherModel
    let availableHeight: CGFloat

    nonisolated static func menuHeight(actionCount: Int) -> CGFloat {
        CGFloat(actionCount * 36 + max(0, actionCount - 1) * 4 + 16)
    }

    var body: some View {
        let menuHeight = min(availableHeight, Self.menuHeight(actionCount: model.secondaryActions.count))
        MorphingActionsContainer(
            isPresented: model.isActionsMenuPresented,
            menuHeight: menuHeight,
            shortcutLabel: model.actionPreferences.shortcut(.launcherMore).label,
            accessibilityIdentifier: "launcher-more-button",
            toggle: { model.toggleActionsMenu() }
        ) {
            let height = Self.menuHeight(actionCount: model.secondaryActions.count)
            if height <= availableHeight {
                LauncherActionsMenu(model: model)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LauncherActionsMenu(model: model)
                    }
                    .scrollIndicators(.hidden)
                    .focusable(false)
                    .onChange(of: model.actionSelection) { _, selection in
                        proxy.scrollTo(selection, anchor: .center)
                    }
                }
                .frame(width: LauncherLayout.actionsMenuWidth, height: availableHeight)
            }
        }
    }
}

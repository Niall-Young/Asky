import Contracts
import SwiftUI
import Theme

extension LauncherModel {
    /// Only a finished search can be empty. Errors and action feedback keep their own status.
    var emptySearchTitle: String? {
        guard results.isEmpty, !isSearching, !hasStaleResults, status == nil else { return nil }
        if folderScope != nil { return L10n.text("文件夹中没有匹配项目") }
        if pluginScope?.command.mode == .search { return L10n.text("没有匹配结果", table: .plugins) }
        let hasQuery = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        switch filter {
        case .calculator, .conversion, .currency:
            return hasQuery ? nil : L10n.text("暂无记录", table: .launcher)
        case .colorHistory:
            return hasQuery ? L10n.text("无匹配结果") : L10n.text("暂无取色记录")
        case .calculatorHistory:
            return hasQuery ? L10n.text("无匹配结果") : L10n.text("暂无计算与换算记录", table: .launcher)
        case .windows:
            return L10n.text("没有匹配的窗口")
        case .contacts:
            return hasQuery ? L10n.text("无匹配结果") : L10n.text("暂无联系人", table: .launcher)
        case .menuItems:
            return L10n.text(menuSnapshot?.entries.isEmpty == true ? "该应用没有可用的菜单项" : "没有匹配的菜单项", table: .launcher)
        case .all:
            if isBrowserHistoryScope {
                guard canSearchBrowserHistory else { return L10n.text("未授权") }
                return hasQuery ? L10n.text("无匹配结果") : L10n.text("暂无浏览器历史记录", table: .launcher)
            }
            guard isTabScope || isBookmarkScope else { return nil }
            if !hasQuery { return L10n.text(isTabScope ? "暂无打开的标签页" : "暂无书签", table: .launcher) }
        case .snippets, .scriptSearch, .scriptHistory:
            return nil // The split browser owns its empty state.
        case .notepadSearch:
            return nil // NotepadSearchBrowser owns its split view and creation action.
        case .windowManagement:
            return hasQuery ? L10n.text("无匹配结果") : L10n.text("暂无可用的分屏或场景指令")
        case .systemActions:
            return hasQuery ? L10n.text("未找到匹配的系统动作", table: .systemActions) : L10n.text("暂无启用的系统动作")
        case .systemSettings:
            return hasQuery ? L10n.text("未找到匹配的系统设置项", table: .systemSettings) : L10n.text("暂无启用的系统设置项", table: .systemSettings)
        case .plugins:
            return hasQuery ? L10n.text("未找到匹配的插件", table: .plugins) : L10n.text("暂无已启用的插件", table: .plugins)
        case .files:
            if !hasQuery && fileType == .all { return L10n.text("暂无最近项目", table: .launcher) }
        case .applications:
            if !hasQuery { return L10n.text("暂无可用应用", table: .launcher) }
        case .shortcuts:
            if !hasQuery { return L10n.text("暂无快捷指令", table: .commands) }
        case .quickLinks:
            if !hasQuery { return L10n.text("暂无快速链接", table: .launcher) }
        }
        return L10n.text("无匹配结果")
    }
}

struct SearchEmptyState: View {
    enum Browser: String, CaseIterable {
        case scripts = "brackets-angle"
        case scriptHistory = "arrow.counterclockwise"
        case snippets = "news"
        case quicklinks = "link"
        case notes = "note.text"
        case clipboard = "doc.on.clipboard"
    }

    let title: String
    var browser: Browser?
    var create: LauncherAction?

    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(spacing: 12) {
                if let browser {
                    Image(mingCute: browser.rawValue, size: 38)
                        .foregroundStyle(ThemeColor.kIconSubtle)
                        .accessibilityHidden(true)
                } else {
                    LauncherIllustration(symbol: .search)
                }
                message
            }
            message
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, browser == nil ? 0 : LauncherLayout.actionBarHeight)
        .allowsHitTesting(false)
    }

    private var message: some View {
        VStack(spacing: 10) {
            Text(title).font(.system(size: 14)).foregroundStyle(ThemeColor.kTextSubtle)
            if let create, let shortcut = create.shortcut {
                HStack(spacing: 5) {
                    Text(create.localizedTitle).font(.system(size: 12))
                    LauncherActionKeyCap(value: shortcut, size: .compact)
                }
                .foregroundStyle(ThemeColor.kTextSubtlest)
            }
        }
    }
}

/// A miniature launcher with the menu bar mark and a context-specific foreground symbol.
struct LauncherIllustration: View {
    enum Symbol { case search, plugin }
    let symbol: Symbol
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ink = ThemeColor.kBackgroundPrimary.color(for: scheme)
        let glass = ThemeColor.kTextInverted.color(for: scheme)
        ZStack {
            Ellipse()
                .fill(EllipticalGradient(colors: [.black.opacity(0.14), .clear], endRadiusFraction: 0.5))
                .frame(width: 88, height: 10)
                .offset(y: 35)

            let shell = RoundedRectangle(cornerRadius: 23, style: .circular)
            shell.fill(LinearGradient(colors: [glass.opacity(0.8), ink.opacity(0.16)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(shell.strokeBorder(ink.opacity(0.17), lineWidth: 1))
                .overlay(shell.inset(by: 1).strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom)
                ))
                .frame(width: 88, height: 46)
                .overlay {
                    Image("StatusIcon").resizable()
                        .foregroundStyle(ThemeColor.kIconSubtle)
                        .frame(width: 32, height: 32)
                        .offset(x: -9)
                }
                .rotationEffect(.degrees(-9))
                .offset(x: -5, y: -3)

            Group {
                Capsule().frame(width: 10, height: 2.5)
                    .rotationEffect(.degrees(36)).offset(x: -51, y: -24)
                Capsule().frame(width: 8, height: 2.5)
                    .rotationEffect(.degrees(67)).offset(x: -41, y: -32)
            }
            .foregroundStyle(ThemeColor.kIconDisabled)

            switch symbol {
            case .search:
                Image(mingCute: "magnifyingglass", size: 52)
                    .foregroundStyle(ThemeColor.kIconSubtle)
                    .background {
                        // The lens in the 24 pt MingCute glyph is centered at (10.5, 10.5).
                        Circle().fill(glass.opacity(0.85))
                            .overlay(Circle().fill(ink.opacity(0.06)))
                            .overlay {
                                Circle().inset(by: 5).trim(from: 0.55, to: 0.68)
                                    .stroke(.white.opacity(0.85), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            }
                            .frame(width: 32.5, height: 32.5)
                            .offset(x: -3.25, y: -3.25)
                    }
                    .rotationEffect(.degrees(8))
                    .offset(x: 34, y: 13)
            case .plugin:
                puzzlePiece
                    .fill(glass)
                    .overlay(puzzlePiece.fill(ink.opacity(0.06)))
                    .overlay(puzzlePiece.stroke(ThemeColor.kIconSubtle, style: StrokeStyle(lineWidth: 3.5, lineJoin: .round)))
                    .frame(width: 42, height: 42)
                    .rotationEffect(.degrees(12))
                    .offset(x: 34, y: 11)
            }
        }
        .frame(width: 120, height: 84)
        .accessibilityHidden(true)
    }

    private var puzzlePiece: Path {
        func tab(_ x: CGFloat, _ y: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: x, y: y, width: 12, height: 12))
        }
        return Path(roundedRect: CGRect(x: 1, y: 10, width: 31, height: 31), cornerRadius: 4)
            .union(tab(10.5, 1))
            .union(tab(29, 19.5))
            .subtracting(tab(-3, 19.5))
            .subtracting(tab(10.5, 33))
    }
}

/// Lightweight pending-confirmation section shown above the Launcher's pinned area.
/// Renders nothing (zero footprint) when `app.confirmations.queue` is empty.
struct LauncherPendingConfirmationsSection: View {
    @Bindable var model: LauncherModel

    var body: some View {
        let pending = model.app.confirmations.queue
        if !pending.isEmpty {
            VStack(spacing: 0) {
                Text(NSLocalizedString("待处理", comment: ""))
                    .font(LauncherTypography.sectionHeader)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
                    .padding(.top, 6)
                    .padding(.bottom, 4)
                    .frame(height: LauncherLayout.sectionHeaderHeight, alignment: .bottom)

                ForEach(pending) { entry in
                    LauncherPendingConfirmationRow(request: entry.request) {
                        model.onHide()
                        DispatchQueue.main.async {
                            model.app.openPendingConfirmation(entry.request)
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("launcher-pending-confirmations")
        }
    }
}

private struct LauncherPendingConfirmationRow: View {
    let request: ConfirmationRequest
    let action: () -> Void
    @State private var hovered = false

    private var titleText: String {
        if let title = request.title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return title
        }
        return NSLocalizedString("等待确认", comment: "")
    }

    private var subtitleText: String {
        let target = request.target.trimmingCharacters(in: .whitespacesAndNewlines)
        if !target.isEmpty {
            return target
        }
        return ConfirmationCenter.message(for: request, remaining: 0)
    }

    private var originLabel: String {
        switch request.origin {
        case .agent: "Asky AI"
        case .mcp: "Asky MCP"
        case .launcher: "Asky"
        }
    }

    private var iconKind: LauncherFunctionIcon.Kind {
        switch request.origin {
        case .agent, .launcher: .aiChat
        case .mcp: .searchCommand("plugins")
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius)
        Button(action: action) {
            HStack(spacing: LauncherLayout.iconSpacing) {
                LauncherFunctionIcon(kind: iconKind)
                    .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
                    .accessibilityHidden(true)

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(titleText)
                        .font(LauncherTypography.rowTitle)
                        .foregroundStyle(ThemeColor.kText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    if !subtitleText.isEmpty {
                        Text(subtitleText)
                            .font(LauncherTypography.rowSubtitle)
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 12)
                LauncherCommandTag(text: originLabel)
            }
            .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
            .frame(height: LauncherLayout.rowHeight)
            .background(hovered ? AnyShapeStyle(ThemeColor.kBackgroundHover) : AnyShapeStyle(.clear), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.pressless)
        .focusable(false)
        .onHover { hovered = $0 }
        .accessibilityLabel("\(titleText) \(subtitleText)")
        .accessibilityIdentifier("launcher-pending-row-" + request.id)
    }
}

import AppKit
import Contracts
import DirectActions
import Router
import SwiftUI
import Theme
import ToolService

struct LauncherBackButton: View {
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Image(mingCute: "chevron.left", size: LauncherLayout.searchIconSize)
                .foregroundStyle(ThemeColor.kIconSubtle.color(for: colorScheme))
                .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .accessibilityIdentifier("launcher-back")
        .accessibilityLabel(L10n.text("返回"))
    }
}

/// Root Launcher shell view. Panel/window lifecycle lives in `LauncherPanelController.swift`;
/// conversion cards, result list, and row views live in `App/Sources/Launcher/`.
struct LauncherView: View {
    @Bindable var model: LauncherModel
    @Bindable var presentation: LauncherPresentationState
    var clipboard: ClipboardController? = nil
    var onHeightChange: (UUID, CGFloat) -> Void = { _, _ in }
    var onChromeChange: (UUID, LauncherChrome) -> Void = { _, _ in }
    var onSearchFieldCreated: (NSTextField) -> Void = { _ in }
    var onClipboardSearchFieldCreated: (NSTextField) -> Void = { _ in }
    private var maxShellHeight: CGFloat { presentation.maxShellHeight }
    @Environment(\.colorScheme) private var colorScheme

    private var shellShape: RoundedRectangle {
        // Preserve the same circular corners before and after results expand.
        RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius, style: .circular)
    }

    private var inputHeight: CGFloat { LauncherLayout.inputHeight }
    private var staysExpanded: Bool { model.activeForm != nil || model.launcherWindowMode == .expanded || model.isWindowSearch || model.isMenuSearch }
    private var isEmptyRoot: Bool {
        !model.hasScope && model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && model.terminal == nil
    }
    private var hasContent: Bool {
        !model.results.isEmpty || model.hasScope || model.status != nil || model.terminal != nil
            || model.calculation != nil || model.unitConversion != nil || model.currencyConversion != nil
            || model.timeZoneConversion != nil
    }
    private var chrome: LauncherChrome {
        LauncherChrome(toast: presentation.isClipboard ? clipboard?.status : model.toast)
    }

    private var activeShellHeight: CGFloat {
        let expanded = model.activeForm != nil || presentation.isClipboard || presentation.hasExpanded
        return expanded ? maxShellHeight : inputHeight
    }

    var body: some View {
        let sessionID = presentation.sessionID
        return withActions(searchShell)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                onHeightChange(sessionID, height)
            }
            .onChange(of: chrome, initial: true) { _, chrome in onChromeChange(sessionID, chrome) }
            .onChange(of: presentation.sessionID) { _, _ in
                presentation.hasExpanded = presentation.isPresented && (staysExpanded || (hasContent && !isEmptyRoot))
            }
            .onChange(of: hasContent, initial: true) { _, hasContent in
                if presentation.isPresented && (staysExpanded || (hasContent && !isEmptyRoot)) { presentation.hasExpanded = true }
            }
            .onChange(of: isEmptyRoot, initial: true) { _, empty in
                if empty { presentation.hasExpanded = presentation.isPresented && staysExpanded }
            }
            .onChange(of: staysExpanded) { _, expanded in
                guard presentation.isPresented else { return }
                if expanded {
                    presentation.hasExpanded = true
                    if model.activeForm == nil { model.refreshForWindowModeChange() }
                } else if isEmptyRoot {
                    presentation.hasExpanded = false
                    if model.activeForm == nil { model.refreshForWindowModeChange() }
                }
            }
    }

    func withActions<Content: View>(_ content: Content) -> some View {
        let sessionID = presentation.sessionID
        return content
            .overlayPreferenceValue(LauncherMoreAnchorKey.self) { anchor in
                GeometryReader { geometry in
                    if presentation.isPresented, !presentation.isClipboard, let anchor {
                        let rect = geometry[anchor]
                        let availableHeight = max(32, rect.maxY - 12)
                        let width = LauncherLayout.searchableActionsMenuWidth
                        let actions = model.isActionsMenuPresented ? model.filteredSecondaryActions : []
                        let height = LauncherMorphingActions.menuHeight(for: actions, availableHeight: availableHeight)
                        let hitRect = CGRect(x: rect.maxX - width, y: geometry.size.height - rect.maxY,
                                             width: width, height: height)
                        let surfaceWidth = model.isActionsMenuPresented ? width : rect.width
                        let surfaceHeight = model.isActionsMenuPresented ? height : rect.height
                        LauncherMorphingActions(model: model, menuHeight: height, menuActions: actions)
                            .frame(width: surfaceWidth, height: surfaceHeight, alignment: .bottomTrailing)
                            .position(x: rect.maxX - surfaceWidth / 2, y: rect.maxY - surfaceHeight / 2)
                            .onChange(of: hitRect, initial: true) { _, frame in
                                guard presentation.isPresented, presentation.sessionID == sessionID else { return }
                                model.actionsMenuFrame = frame
                            }
                    }
                }
            }
            .overlayPreferenceValue(LauncherAppMenuAnchorKey.self) { anchor in
                if presentation.isPresented, !presentation.isClipboard, let anchor {
                    LauncherAppMenuOverlay(
                        anchor: anchor,
                        isPresented: $model.isAppMenuPresented,
                        actions: .standard(app: model.app, beforeOpen: { model.onHide() }),
                        onWillOpen: {
                            model.closeActionsMenu()
                            model.typeMenu.close()
                            model.tagMenu.close()
                            model.calendarBrowser?.filter.close()
                        },
                        onMenuFrameChange: { frame in
                            guard presentation.isPresented, presentation.sessionID == sessionID else { return }
                            model.appMenuFrame = frame
                        }
                    )
                }
            }
    }

    private var searchShell: some View {
        Group {
            if let form = model.activeForm {
                switch form {
                case .calendar(let form): LauncherCalendarView(model: model, form: form).id(ObjectIdentifier(form))
                case .contact(let form): ContactEditor(model: model, form: form).id(ObjectIdentifier(form))
                case .snippet(let form): SnippetFormView(model: model, form: form).id(ObjectIdentifier(form))
                case .quickAction(let form): QuickActionEditor(model: model, form: form).id(ObjectIdentifier(form))
                case .script(let form): ScriptFormView(model: model, form: form).id(ObjectIdentifier(form))
                case .quicklink(let form): QuicklinkEditor(model: model, form: form).id(ObjectIdentifier(form))
                case .capture(let form): WindowRoomCaptureView(model: model, form: form).id(ObjectIdentifier(form))
                case .pluginItem(let form): PluginItemEditor(model: model, form: form).id(ObjectIdentifier(form))
                }
            } else if let session = model.pluginUI, let page = session.page, page.type == "form" {
                PluginFormView(model: model, session: session, page: page)
                    .id(page.depth)
            } else if presentation.isClipboard, let clipboard {
                ClipboardShellContentView(
                    controller: clipboard,
                    automaticallyFocus: false,
                    onSearchFieldCreated: onClipboardSearchFieldCreated
                )
            } else {
                searchContent
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: activeShellHeight, alignment: .top)
        .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
        .contentShape(shellShape)
        .clipShape(shellShape)
        .windowSurfaceBackground(in: shellShape)
        .contentShape(shellShape)
        .onChange(of: model.status) { _, status in
            if status == nil { presentation.statusHeight = 0 }
        }
        .onChange(of: model.app.calculatorHistoryRevision) { _, _ in
            if model.filter == .calculatorHistory || model.results.contains(where: { $0.target.kind == "calculator-history" }) {
                model.update()
            }
        }
        .onChange(of: model.app.preferences.screenColorFormat) { _, _ in
            if model.filter == .colorHistory { model.update() }
        }
        .onChange(of: model.app.colorHistory.entries.isEmpty) { _, empty in
            if empty && model.filter == .colorHistory { model.update() }
        }
        .onChange(of: model.defaultCurrencyCode) { _, _ in model.refreshConversionDefaults() }
        .onChange(of: model.defaultTimeZoneIdentifier) { _, _ in model.refreshConversionDefaults() }
        .onChange(of: model.useNumberGroupingSeparator) { _, _ in model.refreshNumberFormatting() }
    }

    private var searchContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: LauncherLayout.iconSpacing) {
                if model.showsBackButton {
                    LauncherBackButton(action: model.navigateBack)
                } else if model.showsScopeIcon {
                    commandIcon
                        .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
                        .allowsHitTesting(false)
                        .accessibilityLabel(scopeAccessibilityLabel)
                } else {
                    searchIcon
                }
                LauncherSearchField(
                    text: Binding(get: { model.inputText }, set: { model.inputText = $0 }),
                    fontSize: LauncherLayout.inputFontSize,
                    textColor: NSColor(ThemeColor.kText.color(for: colorScheme)),
                    placeholder: searchFieldPlaceholder,
                    placeholderColor: NSColor(ThemeColor.kTextSubtlest.color(for: colorScheme)),
                    placeholderLineBreakMode: model.folderScope != nil ? .byTruncatingMiddle : .byTruncatingTail,
                    completion: model.calculationCompletion,
                    backspaceOnEmpty: model.backspaceOnEmptyInput,
                    move: model.move,
                    submit: { model.submit($0 ? .submitToAI : .executeSelection) },
                    enterFolder: model.enterSelectedFolder,
                    shortcuts: model.actionPreferences, shortcutScope: "launcher",
                    automaticallyFocus: false, onCreate: { field in
                        model.typeMenu.mainField = field
                        model.tagMenu.mainField = field
                        onSearchFieldCreated(field)
                    }
                )
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                if model.scriptActivity.isSlow { ProgressView().controlSize(.small) }
                if model.showsFileTypeFilter {
                    LauncherTypeButton(type: model.fileType.typeLabel, isPresented: model.typeMenu.isPresented,
                        shortcut: model.actionPreferences.shortcut(.typeFilter).label, toggle: model.toggleTypeMenu)
                }
                if model.showsTagFilter {
                    LauncherTagButton(title: model.tagFilterTitle, isPresented: model.tagMenu.isPresented,
                        shortcut: model.actionPreferences.shortcut(.typeFilter).label, toggle: model.toggleTagMenu)
                }
            }
            .padding(.horizontal, GlassWindowLayout.contentInset)
            .frame(height: inputHeight)
            .background(WindowSnapDragArea(placement: .launcher))
            .contentShape(Rectangle())
            .zIndex(1)

            if presentation.isPresented {
                sessionContent(sessionID: presentation.sessionID)
                    .id(presentation.sessionID)
            }
        }
        .overlayPreferenceValue(LauncherTypeAnchorKey.self) { anchor in
            if let anchor {
                LauncherTypeMenuOverlay(anchor: anchor, menu: model.typeMenu, selected: model.fileType,
                                        apply: model.selectFileType)
            }
        }
        .overlayPreferenceValue(LauncherTagAnchorKey.self) { anchor in
            if let anchor {
                LauncherTagMenuOverlay(anchor: anchor, menu: model.tagMenu, selection: model.selectedTags,
                                       toggle: model.toggleTag, clear: model.clearTags)
            }
        }
    }

    private var scopeAccessibilityLabel: String {
        if let title = model.scriptScope?.title { return title }
        if let name = model.quicklinkScope?.name { return name }
        if let title = model.pluginScope?.command.title { return title }
        if model.filter == .colorHistory { return L10n.text("取色历史") }
        if model.filter == .notepadSearch { return L10n.text("搜索笔记") }
        if model.filter == .scriptSearch { return L10n.text("搜索快捷脚本") }
        if model.filter != .all { return L10n.text(model.filter.title, table: .launcher, comment: "Launcher filter") }
        if model.isTerminalScope { return L10n.text("终端命令") }
        if model.isTabScope { return L10n.text("搜索开启的标签页") }
        if model.isBrowserHistoryScope { return L10n.text("搜索浏览器历史记录") }
        if model.isBookmarkScope { return L10n.text("搜索书签") }
        if model.isAIScope { return L10n.text("询问 AI") }
        if model.isLinkScope { return L10n.text("打开链接") }
        if let command = model.commandInput?.command { return L10n.text(command.name, comment: "Built-in website command") }
        return L10n.text("别名指令")
    }

    private var searchFieldPlaceholder: String {
        if let placeholder = model.scriptScope?.argumentPlaceholder { return placeholder }
        if let placeholder = model.pluginUI?.page?.placeholder { return placeholder }
        if model.filter == .quickLinks { return L10n.text("搜索快速链接") }
        if model.filter == .snippets { return L10n.text("搜索片段名称、别名或内容", table: .snippets) }
        if model.filter == .notepadSearch { return L10n.text("搜索笔记…", table: .notepad) }
        if model.filter == .systemActions { return L10n.text("搜索系统动作或别名", table: .systemActions) }
        if model.filter == .systemSettings { return L10n.text("搜索系统设置项或别名", table: .systemSettings) }
        if model.filter == .plugins { return L10n.text("搜索插件或命令") }
        if model.filter == .windowManagement { return L10n.text("搜索分屏指令或窗口场景") }
        if let quicklink = model.quicklinkScope {
            return L10n.format("输入 %@ 的参数", comment: "Quicklink scope placeholder", quicklink.name)
        }
        if model.isMenuSearch {
            return L10n.text("搜索菜单命令", table: .launcher, comment: "Menu search empty input placeholder")
        }
        if model.isWindowSearch { return L10n.text("搜索窗口") }
        if let folder = model.folderScope {
            return L10n.format("在 %@ 中搜索", table: .launcher, comment: "Folder scope placeholder", folder.lastPathComponent)
        }
        if let category = LauncherFilter.commands.first(where: { $0.0 == model.filter.rawValue }) {
            return L10n.text(category.1)
        }
        if model.hasScope { return scopeAccessibilityLabel }
        return L10n.text("搜索或输入你的任务", comment: "Launcher empty input placeholder")
    }

    /// Unmounted while hidden, including scroll state, menus and terminal display.
    private func sessionContent(sessionID: UUID) -> some View {
        VStack(spacing: 0) {
            if let t = model.terminal {
                TerminalOutputView(session: t, stop: model.stopTerminal)
            } else if let session = model.pluginUI, let page = session.page {
                PluginContentView(model: model, session: session, page: page)
            } else if model.filter == .scriptHistory {
                ScriptRunHistoryBrowser(model: model)
            } else if model.filter == .scriptSearch && model.scriptScope == nil {
                ScriptCommandBrowser(model: model)
            } else if model.filter == .snippets {
                SnippetBrowser(model: model)
            } else if model.filter == .notepadSearch {
                NotepadSearchBrowser(model: model)
            } else if let title = model.emptySearchTitle {
                SearchEmptyState(title: title, browser: model.filter == .quickLinks ? .quicklinks : nil,
                                 create: model.emptyCreationAction)
                    .overlay(alignment: .bottom) {
                        LauncherActionBar(model: model)
                    }
            } else if model.isSearching, model.results.isEmpty, model.showsBackButton,
                      model.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if presentation.hasExpanded || !model.results.isEmpty {
                LauncherResultListView(model: model, maxHeight: maxShellHeight - inputHeight - presentation.statusHeight)
            }
            if let s = model.status {
                Text(s).font(.system(size: 14)).foregroundStyle(ThemeColor.kTextSubtle)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, GlassWindowLayout.contentInset)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                        guard presentation.isPresented, presentation.sessionID == sessionID else { return }
                        presentation.statusHeight = height
                    }
            }
        }
    }

    private var searchIcon: some View {
        Image("AskyLauncherMark")
            .resizable()
            .frame(width: LauncherLayout.searchIconSize, height: LauncherLayout.searchIconSize)
            .foregroundStyle(ThemeColor.kIconSubtle.color(for: colorScheme))
            .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var commandIcon: some View {
        if model.scriptScope != nil {
            LauncherListGlyph(symbol: ScriptLauncherDomain.listGlyph)
        } else if let quicklink = model.quicklinkScope {
            QuicklinkArtwork(item: quicklink)
        } else if let entry = model.pluginScope {
            LauncherFunctionIcon(kind: model.pluginIcon(entry))
        } else if model.filter != .all {
            LauncherFunctionIcon(kind: .searchCommand(model.filter.rawValue))
        } else if model.isTerminalScope {
            LauncherSystemArtwork(request: .application(bundleID: model.terminalApplication.rawValue), fallback: .applications)
        } else if model.isTabScope {
            LauncherFunctionIcon(kind: .tabs)
        } else if model.isBookmarkScope {
            LauncherFunctionIcon(kind: .bookmark)
        } else if model.isAIScope {
            LauncherFunctionIcon(kind: .ai)
        } else if model.isLinkScope {
            LauncherFunctionIcon(kind: .link)
        } else if let command = model.commandInput?.command {
            CommandIcon(keyword: KeywordCommand.builtIn.first { $0.urlTemplate == command.urlTemplate }?.keyword ?? command.keyword)
        } else {
            LauncherFunctionIcon(kind: .link)
        }
    }
}

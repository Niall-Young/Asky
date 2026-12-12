import AppKit
import Contracts
import DirectActions
import Router
import SwiftUI
import Theme
import ToolService

/// Root Launcher shell view. Panel/window lifecycle lives in `LauncherPanelController.swift`;
/// conversion cards, result list, and row views live in `App/Sources/Launcher/`.
struct LauncherView: View {
    @Bindable var model: LauncherModel
    @Bindable var presentation: LauncherPresentationState
    var onHeightChange: (UUID, CGFloat) -> Void = { _, _ in }
    var onChromeChange: (UUID, LauncherChrome) -> Void = { _, _ in }
    var onSearchFieldCreated: (NSTextField) -> Void = { _ in }
    private var maxShellHeight: CGFloat { presentation.maxShellHeight }
    @Environment(\.colorScheme) private var colorScheme

    private var shellShape: RoundedRectangle {
        // Preserve the same circular corners before and after results expand.
        RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius, style: .circular)
    }

    private var inputHeight: CGFloat { LauncherLayout.inputHeight }
    private var staysExpanded: Bool { model.snippetForm != nil || model.launcherWindowMode == .expanded || model.isWindowSearch || model.isMenuSearch }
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
        LauncherChrome(toast: model.toast)
    }

    var body: some View {
        let sessionID = presentation.sessionID
        return searchShell
            .overlayPreferenceValue(LauncherMoreAnchorKey.self) { anchor in
                GeometryReader { geometry in
                    if presentation.isPresented, let anchor {
                        let rect = geometry[anchor]
                        let availableHeight = max(32, rect.maxY - 12)
                        let height = min(availableHeight, LauncherMorphingActions.menuHeight(actionCount: model.secondaryActions.count))
                        let hitRect = CGRect(x: rect.maxX - LauncherLayout.actionsMenuWidth,
                                             y: geometry.size.height - rect.maxY,
                                             width: LauncherLayout.actionsMenuWidth, height: height)
                        let surfaceWidth = model.isActionsMenuPresented ? LauncherLayout.actionsMenuWidth : rect.width
                        let surfaceHeight = model.isActionsMenuPresented ? height : rect.height
                        LauncherMorphingActions(model: model, availableHeight: availableHeight)
                            .frame(width: surfaceWidth, height: surfaceHeight, alignment: .bottomTrailing)
                            .position(x: rect.maxX - surfaceWidth / 2, y: rect.maxY - surfaceHeight / 2)
                            .onChange(of: hitRect, initial: true) { _, frame in
                                guard presentation.isPresented, presentation.sessionID == sessionID else { return }
                                model.actionsMenuFrame = frame
                            }
                    }
                }
            }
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
                    if model.snippetForm == nil { model.refreshForWindowModeChange() }
                } else if isEmptyRoot {
                    presentation.hasExpanded = false
                    if model.snippetForm == nil { model.refreshForWindowModeChange() }
                }
            }
    }

    private var searchShell: some View {
        Group {
            if let form = model.snippetForm {
                SnippetFormView(model: model, form: form).id(ObjectIdentifier(form))
            } else {
                searchContent
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: presentation.hasExpanded || model.snippetForm != nil ? maxShellHeight : inputHeight, alignment: .top)
        .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
        .contentShape(shellShape)
        .clipShape(shellShape)
        .windowSurfaceBackground(in: shellShape)
        .contentShape(shellShape)
        .onChange(of: model.status) { _, status in
            if status == nil { presentation.statusHeight = 0 }
        }
        .onChange(of: model.defaultCurrencyCode) { _, _ in model.refreshConversionDefaults() }
        .onChange(of: model.defaultTimeZoneIdentifier) { _, _ in model.refreshConversionDefaults() }
        .onChange(of: model.useNumberGroupingSeparator) { _, _ in model.refreshNumberFormatting() }
    }

    private var searchContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: LauncherLayout.inputSpacing) {
                if let folder = model.folderScope {
                    HStack(spacing: 6) {
                        LauncherSystemArtwork(request: .file(path: folder.path), fallback: .files)
                            .frame(width: 24, height: 24)
                        Text(folder.lastPathComponent)
                            .font(.system(size: 14, weight: .medium))
                            .fileNameLineLimit(1)
                    }
                    .frame(maxWidth: LauncherLayout.folderScopeMaxWidth, alignment: .leading)
                    .frame(height: LauncherLayout.folderScopeHeight)
                    .fixedSize(horizontal: true, vertical: false)
                    .help(folder.path)
                    .accessibilityLabel(folder.path)
                } else if model.showsScopeIcon {
                    commandIcon
                        .frame(width: 24, height: 24)
                        .accessibilityLabel(scopeAccessibilityLabel)
                }
                LauncherSearchField(
                    text: Binding(get: { model.inputText }, set: { model.inputText = $0 }),
                    fontSize: 16,
                    textColor: NSColor(ThemeColor.kText.color(for: colorScheme)),
                    placeholder: searchFieldPlaceholder,
                    placeholderColor: NSColor(ThemeColor.kTextSubtlest.color(for: colorScheme)),
                    completion: model.calculationCompletion,
                    backspaceOnEmpty: model.backspaceOnEmptyInput,
                    move: model.move,
                    submit: { model.submit($0 ? .submitToAI : .executeSelection) },
                    copyPath: model.copySelectedPath,
                    revealInFinder: model.revealSelectionInFinder,
                    copyPathShortcut: model.actionPreferences.copyPathHotKey,
                    revealInFinderShortcut: model.actionPreferences.revealInFinderHotKey,
                    enterFolder: model.enterSelectedFolder,
                    shortcuts: model.actionPreferences, shortcutScope: "launcher",
                    automaticallyFocus: false, onCreate: onSearchFieldCreated
                )
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                searchIcon
            }
            .padding(.leading, LauncherLayout.inputLeadingPadding)
            .padding(.trailing, LauncherLayout.inputTrailingPadding)
            .frame(height: inputHeight)

            if presentation.isPresented {
                sessionContent(sessionID: presentation.sessionID)
                    .id(presentation.sessionID)
            }
        }
    }

    private var scopeAccessibilityLabel: String {
        if let name = model.quicklinkScope?.name { return name }
        if let title = model.pluginScope?.command.title { return title }
        if model.filter != .all { return L10n.text(model.filter.title, table: .launcher, comment: "Launcher filter") }
        if model.isTerminalScope { return L10n.text("终端命令") }
        if model.isTabScope { return L10n.text("搜索开启的标签页") }
        if model.isBookmarkScope { return L10n.text("搜索书签") }
        if model.isAIScope { return L10n.text("询问 AI") }
        if model.isLinkScope { return L10n.text("搜索链接") }
        if let command = model.commandInput?.command { return L10n.text(command.name, comment: "Built-in website command") }
        return L10n.text("关键词命令")
    }

    private var searchFieldPlaceholder: String {
        if model.filter == .snippets { return L10n.text("搜索片段名称、关键词或内容", table: .snippets) }
        if let quicklink = model.quicklinkScope {
            return L10n.format("输入 %@ 的参数", comment: "Quicklink scope placeholder", quicklink.name)
        }
        if model.isMenuSearch {
            if let appName = model.menuSearchApplicationName {
                return L10n.format("搜索 %@ 菜单", table: .launcher, comment: "Menu search empty input placeholder with app name", appName)
            }
            return L10n.text("搜索应用菜单", comment: "Menu search empty input placeholder")
        }
        return model.isWindowSearch
            ? L10n.text("搜索窗口", comment: "Window search empty input placeholder")
            : L10n.text("搜索或输入你的任务", comment: "Launcher empty input placeholder")
    }

    /// Space below the divider shared by a conversion pair and the floating action bar.
    private var conversionAreaHeight: CGFloat {
        max(0, maxShellHeight - inputHeight - LauncherLayout.dividerHeight - presentation.statusHeight)
    }

    /// Unmounted while hidden, including scroll state, menus and terminal display.
    private func sessionContent(sessionID: UUID) -> some View {
        VStack(spacing: 0) {
            if let t = model.terminal {
                inputDivider
                TerminalOutputView(session: t, stop: model.stopTerminal)
            } else if let calculation = model.calculation {
                inputDivider
                CalculationView(expression: calculation.expression, result: calculation.result)
                    .frame(height: LauncherLayout.currencyCardHeight)
                    .padding(.bottom, LauncherLayout.actionBarHeight)
                    .frame(height: maxShellHeight - inputHeight - LauncherLayout.dividerHeight - presentation.statusHeight, alignment: .top)
                    .overlay(alignment: .bottom) { LauncherActionBar(model: model) }
            } else if let conversion = model.unitConversion {
                conversionPairSection {
                    ConversionValueCard(title: conversion.fromName,
                                        subtitle: conversion.fromAbbreviation,
                                        amount: Calculator.format(conversion.input, groupingSeparator: model.useNumberGroupingSeparator))
                } destination: {
                    ConversionValueCard(title: conversion.toName,
                                        subtitle: conversion.toAbbreviation,
                                        amount: conversion.formattedValue(groupingSeparator: model.useNumberGroupingSeparator))
                }
            } else if let conversion = model.explicitCurrencyConversion {
                conversionPairSection {
                    ConversionValueCard(title: CurrencyPresentation.name(for: conversion.query.from),
                                        subtitle: conversion.query.from,
                                        flag: CurrencyPresentation.flag(for: conversion.query.from),
                                        amount: Calculator.format(conversion.query.amount, groupingSeparator: model.useNumberGroupingSeparator))
                } destination: {
                    ConversionValueCard(title: CurrencyPresentation.name(for: conversion.query.to),
                                        subtitle: conversion.query.to,
                                        flag: CurrencyPresentation.flag(for: conversion.query.to),
                                        amount: LauncherModel.currencyAmountText(conversion.value, groupingSeparator: model.useNumberGroupingSeparator))
                }
            } else if let conversion = model.explicitTimeZoneConversion {
                conversionPairSection {
                    ConversionValueCard(
                        title: conversion.source.name,
                        subtitle: conversion.source.offsetText == conversion.source.name ? nil : conversion.source.offsetText,
                        badge: conversion.source.badgeText,
                        amount: conversion.source.formattedTime
                    )
                } destination: {
                    ConversionValueCard(
                        title: conversion.target.name,
                        subtitle: conversion.target.offsetText == conversion.target.name ? nil : conversion.target.offsetText,
                        badge: conversion.target.badgeText,
                        amount: conversion.target.formattedTime
                    )
                }
            } else if model.filter == .snippets {
                inputDivider
                SnippetBrowser(model: model)
            } else if presentation.hasExpanded || !model.results.isEmpty {
                inputDivider
                LauncherResultListView(model: model, maxHeight: maxShellHeight
                           - inputHeight - LauncherLayout.dividerHeight - presentation.statusHeight,
                           initiallyRevealed: presentation.hasExpanded)
            }
            if let s = model.status {
                Text(s).font(.system(size: 14)).foregroundStyle(ThemeColor.kTextSubtle)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, LauncherLayout.inputLeadingPadding)
                    .padding(.trailing, LauncherLayout.inputTrailingPadding)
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
        Image(mingCute: "magnifyingglass", size: LauncherLayout.searchIconSize)
            .foregroundStyle(ThemeColor.kIconSubtle.color(for: colorScheme))
            .frame(width: LauncherLayout.inputAccessoryWidth, height: LauncherLayout.inputAccessoryHeight)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var commandIcon: some View {
        if let quicklink = model.quicklinkScope {
            if let appPath = quicklink.normalizedApplicationPath {
                LauncherSystemArtwork(request: .file(path: appPath), fallback: .quickLinks)
            } else if quicklink.targetKind == .localPath,
                      let resolved = try? quicklink.resolve().get() {
                LauncherSystemArtwork(request: .file(path: resolved.displayTarget), fallback: .files)
            } else if quicklink.targetKind == .deeplink,
                      let resolved = try? quicklink.resolve().get() {
                LauncherSystemArtwork(request: .browser(resolved.url), fallback: .quickLinks)
            } else {
                LauncherFunctionIcon(kind: .quickLinks)
            }
        } else if model.pluginScope != nil {
            LauncherFunctionIcon(kind: .plugin)
        } else if model.isMenuSearch, let appPath = model.menuSearchApplicationPath {
            LauncherSystemArtwork(request: .file(path: appPath), fallback: .menuItems)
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

    private var inputDivider: some View {
        Rectangle().fill(ThemeColor.kBorder)
            .frame(height: LauncherLayout.dividerHeight)
            .padding(.horizontal, 28)
    }

    @ViewBuilder
    private func conversionPairSection<Source: View, Destination: View>(
        @ViewBuilder source: () -> Source,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        inputDivider
        ConversionPairView(source: source, destination: destination)
            .frame(height: LauncherLayout.currencyCardHeight)
            .padding(.bottom, LauncherLayout.actionBarHeight)
            .frame(height: conversionAreaHeight, alignment: .top)
            .overlay(alignment: .bottom) { LauncherActionBar(model: model) }
    }
}

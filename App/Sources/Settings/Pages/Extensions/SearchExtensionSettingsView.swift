import Contracts
import DirectActions
import SwiftUI
import Theme
import ToolService

struct SearchExtensionSettingsView: View {
    @Bindable var app: AppModel
    @State private var fullDiskAccessState: PermissionState?
    @State private var didTriggerRebuild = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsExtensionID.search.title)
        } content: {
            SettingsForm {
                Section(NSLocalizedString("搜索指令", comment: "")) {
                    LauncherSearchCommandRow(app: app, commandID: "files")
                    Toggle(NSLocalizedString("在主搜索中显示文件结果", comment: ""), isOn: $app.preferences.showFilesInRootSearch)
                        .settingsHighlightTarget("search-root-files", router: app.settingsRouter)
                }

                Section(NSLocalizedString("本地索引", comment: "")) {
                    if let state = fullDiskAccessState, state != .authorized {
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            Text(L10n.text("授权完全磁盘访问以索引桌面、文稿与下载"))
                            Spacer(minLength: 12)
                            SettingsButton(L10n.text("去授权")) {
                                PermissionAuthorizationWindow.shared.show(.fullDiskAccess, colorScheme: scheme)
                            }
                        }
                    }
                    HStack(spacing: SettingsMetrics.rowSpacing) {
                        Text(L10n.text(didTriggerRebuild ? "已触发索引重建" : "重建索引"))
                        Spacer(minLength: 12)
                        SettingsButton(L10n.text("重建索引")) {
                            app.onRebuildFileIndex?()
                            didTriggerRebuild = true
                        }
                    }
                    .settingsHighlightTarget("search-rebuild-index", router: app.settingsRouter)
                }

                Section(NSLocalizedString("搜索范围", comment: "")) {
                    SettingsNavigationRow(
                        NSLocalizedString("包含的文件夹", comment: ""),
                        value: String(format: NSLocalizedString("%d 个文件夹", comment: ""), app.settings.fileScopes.count)
                    ) {
                        app.settingsRouter.extensionPath.append(.searchIncludedFolders)
                    }
                    SettingsNavigationRow(
                        NSLocalizedString("忽略规则", comment: ""),
                        value: String(format: NSLocalizedString("%d 项", comment: ""), app.settings.excludedDirectories.count)
                    ) {
                        app.settingsRouter.extensionPath.append(.searchExcludedDirectories)
                    }
                    Toggle(NSLocalizedString("遵循 .gitignore 与 .ignore", comment: ""), isOn: $app.settings.respectsGitignore)
                        .settingsHighlightTarget("search-respect-gitignore", router: app.settingsRouter)
                }

                Section(NSLocalizedString("文件夹导航", comment: "")) {
                    LabeledContent(NSLocalizedString("输入框为空时按退格键", comment: "")) {
                        SettingsChoice(selection: $app.preferences.folderBackspaceBehavior, options: [
                            (FolderBackspaceBehavior.parent, NSLocalizedString("返回上一层", comment: "")),
                            (FolderBackspaceBehavior.exitNavigation, NSLocalizedString("退出文件夹导航", comment: ""))
                        ]).fixedSize()
                    }
                }
            }
        }
        .task {
            fullDiskAccessState = await SystemPermissions.state(.fullDiskAccess)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { fullDiskAccessState = await SystemPermissions.state(.fullDiskAccess) }
        }
    }
}

struct CalculatorSettingsView: View {
    @Bindable var app: AppModel

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.calculator.title)
        } content: {
            SettingsForm {
                Section(L10n.text("指令与快捷键")) {
                    ForEach(PanelCommand.calculations) { panel in
                        PanelShortcutRow(app: app, panel: panel, showsCommand: true)
                    }
                }

                Section(NSLocalizedString("换算默认值", comment: "")) {
                    LabeledContent(NSLocalizedString("默认目标时区", comment: "")) {
                        SettingsChoice(selection: $app.preferences.defaultTimeZoneIdentifier,
                                       options: Self.timeZoneOptions,
                                       searchable: true,
                                       searchPlaceholder: NSLocalizedString("搜索时区…", comment: ""),
                                       searchKeywords: Self.timeZoneSearchKeywords).fixedSize()
                    }
                    .settingsHighlightTarget("search-defaults", router: app.settingsRouter)

                    LabeledContent(NSLocalizedString("默认目标货币", comment: "")) {
                        SettingsChoice(selection: $app.preferences.defaultCurrencyCode,
                                       options: Self.currencyOptions,
                                       searchable: true,
                                       searchPlaceholder: NSLocalizedString("搜索货币…", comment: ""),
                                       searchKeywords: Self.currencySearchKeywords).fixedSize()
                    }
                    .settingsHighlightTarget("search-currency", router: app.settingsRouter)
                }

                Section(NSLocalizedString("计算与换算", comment: "")) {
                    Toggle(NSLocalizedString("数字千分位分隔", comment: ""), isOn: $app.preferences.useNumberGroupingSeparator)
                        .settingsHighlightTarget("search-number-format", router: app.settingsRouter)
                    LabeledContent(NSLocalizedString("历史保留时间", comment: "")) {
                        HStack(spacing: 12) {
                            SettingsChoice(selection: $app.settings.calculatorHistoryRetention, options: [
                                (CalculatorHistoryRetention.oneDay, NSLocalizedString("1 天", comment: "")),
                                (CalculatorHistoryRetention.sevenDays, NSLocalizedString("7 天", comment: "")),
                                (CalculatorHistoryRetention.thirtyDays, NSLocalizedString("30 天", comment: "")),
                                (CalculatorHistoryRetention.ninetyDays, NSLocalizedString("90 天", comment: "")),
                                (CalculatorHistoryRetention.unlimited, NSLocalizedString("不限时间", comment: ""))
                            ]).fixedSize()
                            SettingsButton(NSLocalizedString("清空历史", comment: ""), role: .destructive) {
                                do {
                                    try app.clearCalculatorHistory()
                                    app.settingsToast.showSuccess(NSLocalizedString("已清空计算与换算历史", comment: ""))
                                } catch {
                                    app.settingsToast.showError(NSLocalizedString("无法清空计算与换算历史", comment: ""))
                                }
                            }
                        }
                    }
                    .settingsHighlightTarget("calculator-history-retention", router: app.settingsRouter)
                }
            }
        }
    }

    private static var timeZoneOptions: [(String, String)] {
        let now = Date()
        return TimeZonePresentation.presets.map { preset in
            let offset = TimeZoneSpec(identifier: preset.identifier).resolveTimeZone()
                .map { TimeZonePresentation.offsetText(for: $0, at: now) } ?? ""
            let label = offset.isEmpty || preset.localizedName == offset
                ? preset.localizedName
                : "\(preset.localizedName) · \(offset)"
            return (preset.identifier, label)
        }
    }

    private static let timeZoneSearchKeywords: [String: String] = Dictionary(
        uniqueKeysWithValues: TimeZonePresentation.presets.map { preset in
            let readableID = preset.identifier.replacingOccurrences(of: "_", with: " ")
            let extra = preset.identifier == "Asia/Shanghai" ? "Beijing China CST" : ""
            let keywords = [preset.identifier, readableID, preset.nameKey, extra]
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            return (preset.identifier, keywords)
        }
    )

    @MainActor private static var currencyOptionsCache: (localeID: String, options: [(String, String)])?

    @MainActor private static var currencyOptions: [(String, String)] {
        let localeID = Locale.current.identifier
        if let cache = currencyOptionsCache, cache.localeID == localeID {
            return cache.options
        }
        let built = CurrencyPresentation.allCodes.map { code in
            let flag = CurrencyPresentation.flag(for: code).map { "\($0) " } ?? ""
            let name = CurrencyPresentation.name(for: code)
            let label = name == code ? "\(flag)\(code)" : "\(flag)\(name) · \(code)"
            return (code, label)
        }
        currencyOptionsCache = (localeID, built)
        return built
    }

    private static let currencySearchKeywords: [String: String] = {
        let enLocale = Locale(identifier: "en")
        return Dictionary(uniqueKeysWithValues: CurrencyPresentation.allCodes.map { code in
            let englishName = enLocale.localizedString(forCurrencyCode: code) ?? ""
            return (code, englishName)
        })
    }()
}

struct SearchExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.search
    let titleKey = "文件搜索"
    let subtitleKey = "文件夹导航"
    let iconAsset = "Settings-search"

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        let crumb = moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb)
        return [
            SettingsSearchItem(
                id: "search-root-files",
                title: L10n.text("在主搜索中显示文件结果"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["主搜索", "文件文档", "文件结果", "root", "inline", "file"],
                destination: .extensionModule(.search, highlightID: "search-root-files")
            ),
            SettingsSearchItem(
                id: "search-rebuild-index",
                title: L10n.text("重建索引"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["索引", "重建", "刷新", "index", "rebuild"],
                destination: .extensionModule(.search, highlightID: "search-rebuild-index")
            ),
            SettingsSearchItem(
                id: "search-folders",
                title: L10n.text("包含的文件夹"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["搜索范围", "文件夹", "folder", "scope", "file"],
                destination: .extensionPath([.module(.search), .searchIncludedFolders])
            ),
            SettingsSearchItem(
                id: "search-excluded",
                title: L10n.text("忽略规则"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["排除", "目录", "忽略", "通配符", "exclude", "ignore", "glob", "pattern"],
                destination: .extensionPath([.module(.search), .searchExcludedDirectories])
            ),
            SettingsSearchItem(
                id: "search-respect-gitignore",
                title: L10n.text("遵循 .gitignore 与 .ignore"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["gitignore", ".ignore", "忽略", "仓库", "git"],
                destination: .extensionModule(.search, highlightID: "search-respect-gitignore")
            ),
            SettingsSearchItem(
                id: "search-timezone",
                title: L10n.text("默认目标时区"),
                breadcrumb: SettingsTab.calculator.title,
                iconAsset: SettingsTab.calculator.iconAsset,
                keywords: ["时区", "换算", "timezone", "time"],
                destination: .tab(.calculator, highlightID: "search-defaults")
            ),
            SettingsSearchItem(
                id: "search-currency",
                title: L10n.text("默认目标货币"),
                breadcrumb: SettingsTab.calculator.title,
                iconAsset: SettingsTab.calculator.iconAsset,
                keywords: ["货币", "汇率", "换算", "currency", "calculator"],
                destination: .tab(.calculator, highlightID: "search-currency")
            ),
            SettingsSearchItem(
                id: "calculator-history-retention",
                title: L10n.text("历史保留时间"),
                breadcrumb: SettingsTab.calculator.title,
                iconAsset: SettingsTab.calculator.iconAsset,
                keywords: ["计算历史", "换算历史", "清空历史", "calculator", "conversion", "retention", "clear history"],
                destination: .tab(.calculator, highlightID: "calculator-history-retention")
            ),
            SettingsSearchItem(
                id: "search-number-format",
                title: L10n.text("数字千分位分隔"),
                breadcrumb: SettingsTab.calculator.title,
                iconAsset: SettingsTab.calculator.iconAsset,
                keywords: ["千分位", "number", "separator"],
                destination: .tab(.calculator, highlightID: "search-number-format")
            ),
        ]
    }


    func makeSubpageView(for route: SettingsExtensionRoute, app: AppModel, onBack: @escaping () -> Void) -> AnyView? {
        @Bindable var app = app
        switch route {
        case .searchIncludedFolders:
            return AnyView(SettingsEditableListSubpage(
                title: L10n.text("包含的文件夹"),
                emptyText: L10n.text("尚未添加搜索目录"),
                systemImage: "folder",
                items: $app.settings.fileScopes,
                onBack: onBack
            ) {
                await ToolService.chooseLauncherSearchFolder()?.path
            })
        case .searchExcludedDirectories:
            return AnyView(SearchIgnorePatternsSubpage(
                items: $app.settings.excludedDirectories,
                respectsGitignore: $app.settings.respectsGitignore,
                onBack: onBack
            ))
        default:
            return nil
        }
    }

    func subpageTitle(for route: SettingsExtensionRoute) -> String? {
        switch route {
        case .searchIncludedFolders: return L10n.text("包含的文件夹")
        case .searchExcludedDirectories: return L10n.text("忽略规则")
        default: return nil
        }
    }
}

private struct SearchIgnorePatternsSubpage: View {
    @Binding var items: [String]
    @Binding var respectsGitignore: Bool
    let onBack: () -> Void

    @State private var draftPattern = ""
    @State private var choosing = false
    @State private var pendingRemoval: String?
    @State private var confirmingRemoval = false
    @Environment(SettingsToastModel.self) private var settingsToast: SettingsToastModel?

    private var trimmedDraft: String {
        draftPattern.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let title = L10n.text("忽略规则")
        SettingsPageScaffold {
            SettingsSubpageHeader(title: title, onBack: onBack)
        } content: {
            SettingsForm {
                Section {
                    Toggle(NSLocalizedString("遵循 .gitignore 与 .ignore", comment: ""), isOn: $respectsGitignore)
                    Text(NSLocalizedString("支持目录名、路径及通配符（如 *.tmp、**/[Cc]ache/**）；开启上方开关后将自动排除仓库中 .gitignore、.ignore 与 .git/info/exclude 命中的文件", comment: ""))
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    HStack(spacing: 10) {
                        SettingsInputField(
                            NSLocalizedString("输入忽略规则，如 *.tmp 或 **/cache/**", comment: ""),
                            text: $draftPattern
                        )
                        .onSubmit { submitDraftPattern() }
                        SettingsButton(NSLocalizedString("添加", comment: ""), systemImage: "plus") {
                            submitDraftPattern()
                        }
                        .disabled(trimmedDraft.isEmpty || choosing)
                    }

                    if items.isEmpty {
                        Text(L10n.text("暂无排除项"))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .disabled(choosing)
                    } else {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            HStack(spacing: 12) {
                                Text(item)
                                    .fileNameLineLimit(1)
                                    .help(item)
                                    .textSelection(.enabled)
                                Spacer(minLength: 12)
                                SettingsIconButton(systemImage: "trash") {
                                    pendingRemoval = item
                                    confirmingRemoval = true
                                }
                                .help(NSLocalizedString("删除", comment: ""))
                                .accessibilityLabel(NSLocalizedString("删除", comment: "") + " " + item)
                            }
                            .disabled(choosing)
                        }
                    }
                } header: {
                    SettingsListHeader(title: title) {
                        HStack(spacing: 8) {
                            if items != AppSettings.defaultExcludedDirectories {
                                SettingsButton(NSLocalizedString("恢复默认", comment: "")) {
                                    items = AppSettings.defaultExcludedDirectories
                                    settingsToast?.showSuccess(NSLocalizedString("已恢复默认", comment: ""))
                                }
                                .disabled(choosing)
                            }
                            SettingsButton(NSLocalizedString("选择文件夹…", comment: ""), systemImage: "folder") {
                                pickFolder()
                            }
                            .disabled(choosing)
                        }
                    }
                }
            }
        }
        .appDialog(NSLocalizedString("删除这一项？", comment: ""), isPresented: $confirmingRemoval,
                   message: pendingRemoval ?? "",
                   buttons: [NSLocalizedString("删除", comment: ""), NSLocalizedString("取消", comment: "")],
                   destructive: true) { response in
            if response == 0, let item = pendingRemoval {
                items.removeAll { $0 == item }
                settingsToast?.showSuccess(NSLocalizedString("已删除", comment: ""))
            }
            pendingRemoval = nil
        }
    }

    private func submitDraftPattern() {
        let candidate = trimmedDraft
        guard !candidate.isEmpty else { return }
        if appendItem(candidate) {
            draftPattern = ""
        }
    }

    private func pickFolder() {
        choosing = true
        Task { @MainActor in
            defer { choosing = false }
            guard let rawPath = await ToolService.chooseLauncherSearchFolder()?.path else { return }
            let abbreviated = (rawPath as NSString).abbreviatingWithTildeInPath
            _ = appendItem(abbreviated)
        }
    }

    @discardableResult
    private func appendItem(_ value: String) -> Bool {
        if items.contains(value) {
            settingsToast?.show(NSLocalizedString("该项已存在", comment: ""), kind: .warning)
            return false
        }
        items.append(value)
        return true
    }
}

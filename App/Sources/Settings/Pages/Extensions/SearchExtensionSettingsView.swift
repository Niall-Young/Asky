import Contracts
import DirectActions
import SwiftUI
import ToolService

struct SearchExtensionSettingsView: View {
    @Bindable var app: AppModel
    @State private var requestedRebuild = false
    @State private var confirmingReset = false
    @State private var stats: FileIndexStats?

    var body: some View {
        LauncherCatalogPage(app: app, tab: .search, commands: ["files"]) {
            DSFormCardBlock {
                FeatureSwitchRow(title: L10n.text("启用文件搜索"), isOn: $app.preferences.fileSearchEnabled)
                    .settingsHighlightTarget("file-search-enabled", router: app.settingsRouter)
                FeatureSwitchRow(title: L10n.text("在主搜索中显示文件结果"), isOn: $app.preferences.showFilesInRootSearch)
                    .disabled(!app.preferences.fileSearchEnabled)
                    .settingsHighlightTarget("search-root-files", router: app.settingsRouter)
            }
            LauncherCatalogCommands(app: app, ids: ["files"])
            DSFormCardBlock(heading: L10n.text("系统权限")) {
                FeaturePermissionCell(permission: .fullDiskAccess, toast: app.settingsToast)
                    .help(L10n.text("授权完全磁盘访问以索引桌面、文稿与下载"))
            }
            DSFormCardBlock(heading: L10n.text("本地索引")) {
                FileIndexStatusRow(status: app.fileIndexStatus, rebuild: {
                    app.rebuildFileIndex()
                    requestedRebuild = app.fileIndexStatus.isIndexing
                }, cancel: {
                    requestedRebuild = false
                    app.onCancelFileIndex?()
                })
                .settingsHighlightTarget("search-rebuild-index", router: app.settingsRouter)
                .onChange(of: app.fileIndexStatus) { _, status in
                    guard !status.isIndexing else { return }
                    guard requestedRebuild || status == .failed(message: "磁盘空间不足，索引已停止") else { return }
                    requestedRebuild = false
                    if case .failed(let message) = status { app.settingsToast.showError(L10n.text(message)) }
                }
            }
            DSFormCardBlock(heading: NSLocalizedString("搜索范围", comment: "")) {
                FeatureSwitchRow(title: NSLocalizedString("遵循 .gitignore 与 .ignore", comment: ""), isOn: $app.settings.respectsGitignore)
                    .settingsHighlightTarget("search-respect-gitignore", router: app.settingsRouter)
            }

            SettingsEditableListSubpage(title: L10n.text("包含的文件夹"), emptyText: L10n.text("尚未添加搜索目录"),
                                        folderList: true, items: $app.settings.fileScopes,
                                        addTitle: L10n.text("选择文件夹…")) {
                await ToolService.chooseLauncherSearchFolder()?.path
            }.settingsHighlightTarget("settings-searchIncludedFolders", router: app.settingsRouter)
            SettingsEditableListSubpage(title: L10n.text("忽略规则"), emptyText: L10n.text("暂无排除项"),
                                        items: $app.settings.excludedDirectories,
                                        respectsGitignore: $app.settings.respectsGitignore,
                                        addTitle: L10n.text("选择文件夹…")) {
                guard let path = await ToolService.chooseLauncherSearchFolder()?.path else { return nil }
                return (path as NSString).abbreviatingWithTildeInPath
            }.settingsHighlightTarget("settings-searchExcludedDirectories", router: app.settingsRouter)

            DSFormCardBlock(heading: NSLocalizedString("文件夹导航", comment: "")) {
                DSCell(title: NSLocalizedString("输入框为空时按退格键", comment: "")) {
                    DSSelect(selection: $app.preferences.folderBackspaceBehavior, options: [
                        (FolderBackspaceBehavior.parent, NSLocalizedString("返回上一层", comment: "")),
                        (FolderBackspaceBehavior.exitNavigation, NSLocalizedString("退出文件夹导航", comment: ""))
                    ]).fixedSize()
                }
            }
            DSFormCardBlock(heading: L10n.text("索引保护")) {
                protectionSwitch(L10n.text("索引网络盘与外置磁盘"), L10n.text("包括搜索范围内挂载的网络共享卷、外置磁盘和虚拟文件系统"),
                                 "search-volumes", $app.settings.indexProtection.indexNetworkAndRemovableDrives)
                protectionSwitch(L10n.text("保留已推出卷的索引文件"), L10n.text("磁盘或网络共享断开后保留已索引的条目"),
                                 "search-keep-volumes", $app.settings.indexProtection.keepFilesFromRemovedVolumes)
                protectionSwitch(L10n.text("低磁盘空间时阻止构建索引"), L10n.text("可用空间不足以容纳预计的索引时停止构建"),
                                 "search-space", $app.settings.indexProtection.enforceLowDiskSpaceBlock)
                DSCell(title: L10n.text("重置为默认设置"), subtitle: L10n.text("恢复所有文件搜索设置，包括搜索范围和忽略规则")) {
                    DSButton(title: L10n.text("重置")) { confirmingReset = true }
                        .fixedSize()
                        .overlay(DSRadius.shape(DSRadius.sm).strokeBorder(DSColor.Border.subtle, lineWidth: DSBorderWidth.hairline))
                }
            }
            FileIndexStatsCard(stats: stats)
                .settingsHighlightTarget("search-stats", router: app.settingsRouter)
        }
        .task(id: app.fileIndexRevision) {
            guard let index = app.fileIndex else { return }
            let result = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async { continuation.resume(returning: index.statistics()) }
            }
            if !Task.isCancelled { stats = result }
        }
        .appDialog(L10n.text("重置文件搜索设置？"), isPresented: $confirmingReset,
                   details: [L10n.text("恢复所有文件搜索设置，包括搜索范围和忽略规则")], risk: .destructive,
                   buttons: [L10n.text("重置"), L10n.text("取消")]) { response in
            guard response == 0 else { return }
            let defaults = SettingsPreferences()
            app.preferences.fileSearchEnabled = defaults.fileSearchEnabled
            app.preferences.showFilesInRootSearch = defaults.showFilesInRootSearch
            app.preferences.folderBackspaceBehavior = defaults.folderBackspaceBehavior
            app.settings.resetFileSearch()
            app.fileIndexRevision &+= 1
        }
    }

    private func protectionSwitch(_ title: String, _ detail: String, _ id: String, _ value: Binding<Bool>) -> some View {
        DSCell(title: title, subtitle: detail) { DSSwitch(title: title, isOn: value) }
            .settingsHighlightTarget(id, router: app.settingsRouter)
    }
}

private struct FileIndexStatsCard: View {
    let stats: FileIndexStats?

    private var duration: String {
        guard let ms = stats?.durationMS else { return "—" }
        let duration = Duration.milliseconds(ms)
        if ms < 1000 { return duration.formatted(.units(allowed: [.milliseconds], width: .narrow)) }
        return duration.formatted(.units(allowed: [.seconds], width: .narrow, fractionalPart: .show(length: 1)))
    }

    private var rows: [(String, String)] {
        [
            (L10n.text("磁盘占用"), stats.map { ByteCountFormatter.string(fromByteCount: $0.diskBytes, countStyle: .file) } ?? "—"),
            (L10n.text("总条目数"), stats?.total.formatted() ?? "—"),
            (L10n.text("索引文件数"), stats?.files.formatted() ?? "—"),
            (L10n.text("目录"), stats?.directories.formatted() ?? "—"),
            (L10n.text("符号链接"), stats?.symlinks.formatted() ?? "—"),
            (L10n.text("无效条目"), stats?.invalid.formatted() ?? "—"),
            (L10n.text("上次耗时"), duration)
        ]
    }

    var body: some View {
        DSFormCardBlock(heading: L10n.text("索引统计")) {
            VStack(spacing: DSSpacing.none) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    HStack {
                        DSLabel(row.0).dsTextStyle(.cellTitle, color: DSColor.Text.secondary)
                        Spacer()
                        DSLabel(row.1).dsTextStyle(.cellTitle, color: DSColor.Text.primary).monospacedDigit()
                    }
                    .padding(.horizontal, DSSpacing.sm)
                    .frame(height: DSSizing.cellCompactRowHeight)
                    .background {
                        if index.isMultiple(of: 2) { DSRadius.shape(DSRadius.sm).fill(DSColor.Surface.settingsField) }
                    }
                }
            }.padding(DSSpacing.sm)
        }
    }
}

struct FileIndexStatusRow: View {
    let status: LocalFileIndex.BuildStatus
    let rebuild: () -> Void

    var cancel: () -> Void = {}
    @State private var cancelling = false

    var body: some View {
        DSActivitySnapshot(value: status, busy: status.isIndexing, fallback: .idle) { sample, visible in
            let idle = L10n.text("重建索引")
            let active = L10n.text("取消重建")
            HStack(spacing: DSSpacing.sm) {
                DSLabel(visible ? L10n.text("正在重建") : idle)
                    .dsTextStyle(.cellTitle, color: DSColor.Text.primary).fixedSize()
                    .contentTransition(.opacity)
                ZStack(alignment: .leading) {
                    if case .completed(_, let date) = sample {
                        DSLastActivityTime(date: date)
                    }
                    if case .indexing(_, let fraction) = sample {
                        DSProgressBar(fraction: fraction).frame(width: DSSizing.shortcutColumn)
                            .accessibilityLabel(L10n.text("正在重建"))
                    }
                }
                Spacer(minLength: DSSpacing.none)
                // Never turn a delayed first click into Cancel, or a dwell
                // click after completion into an unintended new rebuild.
                DSButton(title: visible ? active : idle, alternateTitle: visible ? idle : active,
                         locked: cancelling || visible != status.isIndexing) {
                    guard !cancelling, visible == status.isIndexing else { return }
                    if visible {
                        cancelling = true
                        cancel()
                    } else {
                        rebuild()
                    }
                }
                .fixedSize().contentTransition(.opacity)
            }
            .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
            .frame(height: DSSizing.cellSingleHeight).dsRowBoundary()
            .dsActivityFade(visible)
        }
        .onChange(of: status.isIndexing) { _, busy in if !busy { cancelling = false } }
    }
}

struct CalculatorSettingsView: View {
    @Bindable var app: AppModel

    var body: some View {
        let ids = PanelCommand.calculations.map(\.id)
        LauncherCatalogPage(app: app, tab: .calculator, commands: ids) {
            LauncherCatalogCommands(app: app, ids: ids, followsHero: true)
            DSFormCardBlock(heading: NSLocalizedString("换算默认值", comment: "")) {
                DSCell(title: NSLocalizedString("默认目标时区", comment: "")) {
                    FeatureChoice(selection: $app.preferences.defaultTimeZoneIdentifier,
                                   options: Self.timeZoneOptions,
                                   searchable: true,
                                   searchPlaceholder: NSLocalizedString("搜索时区…", comment: ""),
                                   searchKeywords: Self.timeZoneSearchKeywords).fixedSize()
                }
                .settingsHighlightTarget("search-defaults", router: app.settingsRouter)

                DSCell(title: NSLocalizedString("默认目标货币", comment: "")) {
                    FeatureChoice(selection: $app.preferences.defaultCurrencyCode,
                                   options: Self.currencyOptions,
                                   searchable: true,
                                   searchPlaceholder: NSLocalizedString("搜索货币…", comment: ""),
                                   searchKeywords: Self.currencySearchKeywords).fixedSize()
                }
                .settingsHighlightTarget("search-currency", router: app.settingsRouter)
            }

            DSFormCardBlock(heading: NSLocalizedString("计算与换算", comment: "")) {
                FeatureSwitchRow(title: NSLocalizedString("数字千分位分隔", comment: ""), isOn: $app.preferences.useNumberGroupingSeparator)
                    .settingsHighlightTarget("search-number-format", router: app.settingsRouter)
                DSCell(title: NSLocalizedString("历史保留时间", comment: "")) {
                    HStack(spacing: DSSpacing.md) {
                        DSSelect(selection: $app.settings.calculatorHistoryRetention, options: [
                            (CalculatorHistoryRetention.oneDay, NSLocalizedString("1 天", comment: "")),
                            (CalculatorHistoryRetention.sevenDays, NSLocalizedString("7 天", comment: "")),
                            (CalculatorHistoryRetention.thirtyDays, NSLocalizedString("30 天", comment: "")),
                            (CalculatorHistoryRetention.ninetyDays, NSLocalizedString("90 天", comment: "")),
                            (CalculatorHistoryRetention.unlimited, NSLocalizedString("不限时间", comment: ""))
                        ]).fixedSize()
                        DSButton(title: L10n.text("清空")) {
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

    private static var timeZoneOptions: [(String, String)] {
        let now = Date()
        return TimeZonePresentation.presets.map { preset in
            let offset = TimeZoneSpec(identifier: preset.identifier).resolveTimeZone()
                .map { TimeZonePresentation.offsetText(for: $0, at: now) } ?? ""
            let label = offset.isEmpty || preset.localizedName == offset
                ? preset.localizedName
                : "\(preset.localizedName) (\(offset))"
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
            let label = name == code ? "\(flag)\(code)" : "\(flag)\(name) (\(code))"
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
                id: "file-search-enabled", title: L10n.text("启用文件搜索"), breadcrumb: crumb,
                iconAsset: iconAsset, keywords: ["file search"],
                destination: .extensionModule(.search, highlightID: "file-search-enabled")
            ),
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
                destination: .extensionModule(.search, highlightID: "settings-searchIncludedFolders")
            ),
            SettingsSearchItem(
                id: "search-excluded",
                title: L10n.text("忽略规则"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["排除", "目录", "忽略", "通配符", "exclude", "ignore", "glob", "pattern"],
                destination: .extensionModule(.search, highlightID: "settings-searchExcludedDirectories")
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
                id: "search-volumes", title: L10n.text("索引网络盘与外置磁盘"), breadcrumb: crumb,
                iconAsset: iconAsset, keywords: ["network"],
                destination: .extensionModule(.search, highlightID: "search-volumes")
            ),
            SettingsSearchItem(
                id: "search-keep-volumes", title: L10n.text("保留已推出卷的索引文件"), breadcrumb: crumb,
                iconAsset: iconAsset, keywords: ["removable"],
                destination: .extensionModule(.search, highlightID: "search-keep-volumes")
            ),
            SettingsSearchItem(
                id: "search-space", title: L10n.text("低磁盘空间时阻止构建索引"), breadcrumb: crumb,
                iconAsset: iconAsset, keywords: ["disk"],
                destination: .extensionModule(.search, highlightID: "search-space")
            ),
            SettingsSearchItem(
                id: "search-stats", title: L10n.text("索引统计"), breadcrumb: crumb,
                iconAsset: iconAsset, keywords: ["stats"],
                destination: .extensionModule(.search, highlightID: "search-stats")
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
                folderList: true,
                items: $app.settings.fileScopes,
                onBack: onBack
            ) {
                await ToolService.chooseLauncherSearchFolder()?.path
            })
        case .searchExcludedDirectories:
            return AnyView(SettingsEditableListSubpage(
                title: L10n.text("忽略规则"),
                emptyText: L10n.text("暂无排除项"),
                items: $app.settings.excludedDirectories,
                respectsGitignore: $app.settings.respectsGitignore,
                onBack: onBack
            ) {
                guard let path = await ToolService.chooseLauncherSearchFolder()?.path else { return nil }
                return (path as NSString).abbreviatingWithTildeInPath
            })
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

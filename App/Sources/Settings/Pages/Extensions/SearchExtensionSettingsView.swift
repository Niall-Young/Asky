import DirectActions
import SwiftUI
import Theme
import ToolService

struct SearchExtensionSettingsView: View {
    @Bindable var app: AppModel
    let onBack: () -> Void

    var body: some View {
        SettingsPageScaffold {
            SettingsSubpageHeader(title: SettingsExtensionID.search.title, onBack: onBack)
        } content: {
            ScrollViewReader { proxy in
                SettingsForm {
                    Section(NSLocalizedString("搜索范围", comment: "")) {
                        SettingsNavigationRow(
                            NSLocalizedString("包含的文件夹", comment: ""),
                            value: String(format: NSLocalizedString("%d 个文件夹", comment: ""), app.settings.fileScopes.count)
                        ) {
                            app.settingsRouter.extensionPath.append(.searchIncludedFolders)
                        }
                        SettingsNavigationRow(
                            NSLocalizedString("排除的目录名", comment: ""),
                            value: String(format: NSLocalizedString("%d 项", comment: ""), app.settings.excludedDirectories.count)
                        ) {
                            app.settingsRouter.extensionPath.append(.searchExcludedDirectories)
                        }
                    }

                    Section(NSLocalizedString("文件夹导航", comment: "")) {
                        LabeledContent(NSLocalizedString("输入框为空时按退格键", comment: "")) {
                            SettingsChoice(selection: $app.preferences.folderBackspaceBehavior, options: [
                                (FolderBackspaceBehavior.parent, NSLocalizedString("返回上一层", comment: "")),
                                (FolderBackspaceBehavior.exitNavigation, NSLocalizedString("退出文件夹导航", comment: ""))
                            ]).fixedSize()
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
                    }

                    Section(NSLocalizedString("计算与换算", comment: "")) {
                        Toggle(NSLocalizedString("数字千分位分隔", comment: ""), isOn: $app.preferences.useNumberGroupingSeparator)
                    }
                }
                .onChange(of: app.settingsRouter.highlightNonce) { _, _ in
                    if let target = app.settingsRouter.highlightTargetID {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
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
    let titleKey = "搜索与导航"
    let subtitleKey = "文件搜索范围、文件夹导航、时区与货币换算"
    let iconAsset = "Settings-search"

    func hubSummary(app: AppModel, installedPluginCount: Int) -> String {
        L10n.format("%d 个文件夹", app.settings.fileScopes.count)
    }

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        let crumb = moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb)
        return [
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
                title: L10n.text("排除的目录名"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["排除", "目录", "exclude", "ignore"],
                destination: .extensionPath([.module(.search), .searchExcludedDirectories])
            ),
            SettingsSearchItem(
                id: "search-timezone",
                title: L10n.text("默认目标时区"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["时区", "换算", "timezone", "time"],
                destination: .extensionModule(.search, highlightID: "search-defaults")
            ),
            SettingsSearchItem(
                id: "search-currency",
                title: L10n.text("默认目标货币"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["货币", "汇率", "换算", "千分位", "currency", "calculator"],
                destination: .extensionModule(.search, highlightID: "search-defaults")
            ),
        ]
    }

    func makeRootView(app: AppModel, onBack: @escaping () -> Void) -> AnyView {
        AnyView(SearchExtensionSettingsView(app: app, onBack: onBack))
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
            return AnyView(SettingsEditableListSubpage(
                title: L10n.text("排除的目录名"),
                emptyText: L10n.text("暂无排除项"),
                systemImage: nil,
                items: $app.settings.excludedDirectories,
                onBack: onBack
            ) {
                await ToolService.chooseSettingsExclusion(.directory)
            })
        default:
            return nil
        }
    }

    func subpageTitle(for route: SettingsExtensionRoute) -> String? {
        switch route {
        case .searchIncludedFolders: return L10n.text("包含的文件夹")
        case .searchExcludedDirectories: return L10n.text("排除的目录名")
        default: return nil
        }
    }
}

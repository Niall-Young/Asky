import AppKit
import Router
import SwiftUI
import Contracts
import ToolService
import Theme

enum PluginSettingsCategory: String, CaseIterable, Identifiable {
    case ai, function
    var id: String { rawValue }
    var title: String {
        NSLocalizedString(self == .ai ? "AI 插件" : "功能插件", tableName: "Plugins", comment: "")
    }
    var emptyTitle: String {
        NSLocalizedString(self == .ai ? "尚未安装 AI 插件" : "尚未安装功能插件", tableName: "Plugins", comment: "")
    }
    var addTitle: String {
        NSLocalizedString(self == .ai ? "添加 AI 插件" : "添加功能插件", tableName: "Plugins", comment: "")
    }
    func includes(_ manifest: PluginManifest) -> Bool {
        if manifest.apiVersion == 3 {
            return self == .function && SystemPlugin.matching(id: manifest.id) != nil
        }
        let hasCommands = !(manifest.commands ?? []).isEmpty
        switch self {
        case .ai:
            return manifest.tools.contains { $0.agentVisible != false } || manifest.instructions != nil || !hasCommands
        case .function:
            return hasCommands
        }
    }
    @MainActor static func matches(_ plugin: InstalledPlugin, query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        if let module = plugin.systemPlugin?.module,
           [module.title, module.subtitle].contains(where: {
               $0.localizedStandardContains(term) || PinyinMatcher.matches(term, in: $0)
           }) { return true }
        let m = plugin.manifest
        let fields = [m.name, m.id, plugin.repository]
            + m.tools.flatMap { [$0.name, $0.description] }
            + (m.commands ?? []).flatMap { [$0.name, $0.title, $0.keyword ?? "", $0.subtitle ?? ""] }
        return fields.contains { $0.localizedStandardContains(term) || PinyinMatcher.matches(term, in: $0) }
    }
}

struct PluginExtensionSettingsView: View {
    @Bindable var app: AppModel

    private enum AddSource: String, CaseIterable, Identifiable {
        case github, local
        var id: String { rawValue }
    }
    private enum Operation: Equatable {
        case install(String), update(String), other
    }
    private enum PendingInstall: Equatable {
        case github(String)
        case local(String)
        var source: String {
            switch self {
            case .github(let value), .local(let value): return value
            }
        }
    }
    private var selectedCategory: PluginSettingsCategory {
        get { app.settingsRouter.pluginCategory }
        nonmutating set { app.settingsRouter.pluginCategory = newValue }
    }
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var plugins: [InstalledPlugin] = []
    @State private var adding = false
    @State private var addSource = AddSource.github
    @State private var repository = ""
    @State private var localDirectory = ""
    @State private var repositoryError = ""
    @State private var pendingInstall: PendingInstall?
    @State private var confirmInstall = false
    @State private var operationInProgress: Operation?
    private var busy: Bool { operationInProgress != nil }
    @State private var editing: InstalledPlugin?
    @State private var icons: [String: NSImage] = [:]
    @State private var availableUpdates: [String: PluginRelease] = [:]
    @State private var checkingUpdates = false
    @State private var updateCheckTask: Task<Void, Never>?
    @State private var updateCheckNonce: UInt64 = 0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var manager: PluginManager { app.tools.plugins }
    private func label(_ key: String) -> String { NSLocalizedString(key, comment: "") }
    private func pluginLabel(_ key: String) -> String { NSLocalizedString(key, tableName: "Plugins", comment: "") }
    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var selectedCategoryIndex: Int? {
        isSearching ? nil : PluginSettingsCategory.allCases.firstIndex(of: selectedCategory)
    }
    private var categories: [PluginSettingsCategory] { isSearching ? PluginSettingsCategory.allCases : [selectedCategory] }
    private var trimmedRepository: String { repository.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedLocalDirectory: String { localDirectory.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSubmitAddDialog: Bool {
        addSource == .github ? !trimmedRepository.isEmpty : !trimmedLocalDirectory.isEmpty
    }
    private var confirmInstallMessage: String {
        label("插件将在本机执行代码，安装即表示信任该来源")
    }

    /// One showcase row per repository: official catalog entries appear whether or not they are installed.
    private struct PluginEntry: Identifiable {
        let repository: String
        let installed: InstalledPlugin?
        var id: String { repository }
    }
    private func entries(in category: PluginSettingsCategory) -> [PluginEntry] {
        var result: [PluginEntry] = []
        var matchedIDs = Set<String>()
        for source in PluginManager.officialRepositories {
            let systemPlugin = SystemPlugin.official(source)
            if let plugin = plugins.first(where: {
                $0.repository == source || (systemPlugin != nil && $0.systemPlugin == systemPlugin)
            }) {
                matchedIDs.insert(plugin.id)
                if category.includes(plugin.manifest) && (matchesOfficial(source) || PluginSettingsCategory.matches(plugin, query: query)) {
                    result.append(PluginEntry(repository: plugin.repository, installed: plugin))
                }
            } else if category == (systemPlugin == nil ? .ai : .function) && matchesOfficial(source) {
                result.append(PluginEntry(repository: source, installed: nil))
            }
        }
        for plugin in plugins where !matchedIDs.contains(plugin.id)
            && category.includes(plugin.manifest) && PluginSettingsCategory.matches(plugin, query: query) {
            result.append(PluginEntry(repository: plugin.repository, installed: plugin))
        }
        return result
    }
    private func matchesOfficial(_ source: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || [officialName(source), officialDescription(source), source].contains {
            $0.localizedStandardContains(term) || PinyinMatcher.matches(term, in: $0)
        }
    }
    private func officialName(_ source: String) -> String {
        if let plugin = SystemPlugin.official(source) { return plugin.module.title }
        if source.hasSuffix("asky-plugin-lark") { return label("飞书") }
        return "Orca"
    }
    private func officialDescription(_ source: String) -> String {
        if let plugin = SystemPlugin.official(source) { return plugin.module.subtitle }
        if source.hasSuffix("asky-plugin-lark") { return label("管理飞书文档、日程、任务与消息") }
        return label("管理项目并指派 Agent 任务")
    }
    private func hasGitHubPlugins(in category: PluginSettingsCategory) -> Bool {
        plugins.contains { !$0.isLocal && category.includes($0.manifest) }
    }
    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsExtensionID.plugins.title)
        } content: {
            SettingsForm(slideIndex: selectedCategoryIndex) {
                SettingsToolbarBar(
                    query: $query,
                    focus: $searchFocused,
                    placeholder: "搜索插件或命令",
                    searchIdentifier: "plugin-search"
                ) {
                    SettingsSegmentedControl(selection: Bindable(app.settingsRouter).pluginCategory,
                                             options: PluginSettingsCategory.allCases.map { ($0, $0.title) },
                                             identifier: "plugin-tabs", accessibilityLabel: label("插件"))
                        .fixedSize(horizontal: true, vertical: false)
                }
            } content: {
                ForEach(categories) { category in
                    let entries = entries(in: category)
                    if !entries.isEmpty || !isSearching {
                        Section {
                            if entries.isEmpty { Text(category.emptyTitle).foregroundStyle(ThemeColor.kTextSubtle) }
                            ForEach(entries) { entry in
                                pluginRow(entry, category: category)
                                    .contextMenu {
                                        if let plugin = entry.installed, let commands = plugin.manifest.commands, !commands.isEmpty {
                                            Menu(L10n.text("复制深层链接")) {
                                                ForEach(commands, id: \.name) { command in
                                                    if let url = AskyCommandLink(.plugin, plugin.id + "/" + command.name).url {
                                                        Button(command.title) { app.copyCommandLink(url) }
                                                    }
                                                }
                                            }
                                        }
                                    }
                            }
                            if !isSearching {
                                HStack(spacing: 8) {
                                    Spacer()
                                    if hasGitHubPlugins(in: category) {
                                        SettingsButton(label("检查更新"), isLoading: checkingUpdates) {
                                            startUpdateCheck(manual: true)
                                        }
                                        .accessibilityLabel(label("检查更新"))
                                        .accessibilityIdentifier("plugin-check-updates")
                                        .disabled(busy || checkingUpdates)
                                    }
                                    SettingsButton(category.addTitle, systemImage: "plus") { openAddDialog() }
                                        .accessibilityLabel(category.addTitle)
                                        .accessibilityIdentifier("plugin-add")
                                        .disabled(busy)
                                }
                            }
                        } header: {
                            if isSearching { Text(category.title) }
                        }
                    }
                }
                if isSearching && categories.allSatisfy({ entries(in: $0).isEmpty }) {
                    Section {
                        Text(NSLocalizedString("未找到匹配的插件", tableName: "Plugins", comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .accessibilityIdentifier("plugin-no-results")
                    }
                }
            }
        }
        .onChange(of: app.settingsRouter.extensionPath.isEmpty) { _, atRoot in
            if atRoot { Task { await reload() } }
        }
        .onChange(of: app.settingsRouter.highlightNonce) { _, _ in
            if app.settingsRouter.extensionPath.isEmpty { query = "" }
        }
        .task {
            await reload()
            startUpdateCheck(manual: false)
        }
        .onDisappear {
            updateCheckTask?.cancel()
            updateCheckTask = nil
            checkingUpdates = false
        }
        .settingsDialog(isPresented: adding) { addDialog }
        .appDialog(label("安装可信插件"), isPresented: $confirmInstall,
                   message: confirmInstallMessage,
                   buttons: [label("安装"), label("取消")]) { response in
            if response == 0, let pending = pendingInstall {
                perform("安装插件", completion: "插件已安装", selectInstalledRepository: pending.source) {
                    switch pending {
                    case .github(let url): try await manager.install(repository: url)
                    case .local(let path): try await manager.install(localDirectory: path)
                    }
                }
            }
        }
        .settingsDialog(isPresented: editing != nil) {
            if let plugin = editing {
                PluginConfigurationEditor(plugin: plugin, manager: manager,
                                          saved: {
                                              app.settingsToast.showSuccess(label("已保存"))
                                              Task { await reload() }
                                          }, close: { editing = nil })
                    .id(plugin.id)
            }
        }
    }
    private func pluginRow(_ entry: PluginEntry, category: PluginSettingsCategory) -> some View {
        let source = entry.repository
        let installed = entry.installed
        let update = installed.flatMap { availableUpdates[$0.id] }
        let official = installed?.isOfficial ?? true
        let catalogID = SystemPlugin.official(source)?.id ?? source
        return HStack(spacing: SettingsMetrics.rowSpacing) {
            pluginIcon(repository: source, systemPlugin: installed?.systemPlugin)
            VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                HStack(spacing: 6) {
                    if official {
                        Text(officialName(source))
                        SettingsStatusBadge(title: label("官方"))
                    } else if let installed {
                        Text(installed.systemPlugin?.module.title ?? installed.manifest.name)
                    }
                }
                pluginSubtitle(entry)
            }
            Spacer(minLength: 12)
            if let installed {
                installedActions(installed, category: category, availableUpdate: update)
            } else {
                SettingsButton(label("安装"), systemImage: "arrow.down.to.line",
                               isLoading: operationInProgress == .install(source)) { requestInstall(source) }
                    .accessibilityLabel(label("安装"))
                    .disabled(busy)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(installed.map { "plugin-installed-" + category.rawValue + "-" + $0.id }
            ?? "plugin-official-" + String(source.split(separator: "/").last ?? ""))
        .settingsHighlightTarget(installed.map { "plugin-" + $0.id } ?? "catalog-" + catalogID, router: app.settingsRouter)
    }
    private func installedActions(_ plugin: InstalledPlugin, category: PluginSettingsCategory,
                                  availableUpdate: PluginRelease?) -> some View {
        HStack(spacing: 6) {
            if let release = availableUpdate {
                SettingsButton(label("更新"), isLoading: operationInProgress == .update(plugin.id), isProminent: true) {
                    updatePlugin(plugin, targetRelease: release)
                }
                .accessibilityLabel(String(format: pluginLabel("更新到 v%@"), release.version))
                .accessibilityIdentifier("plugin-update-" + category.rawValue + "-" + plugin.id)
                .disabled(busy)
            }
            if let system = plugin.systemPlugin, app.systemPlugins.installed(system) {
                SettingsIconButton(systemImage: "gearshape") {
                    app.settingsRouter.navigate(to: .extensionModule(system.module))
                }
                .accessibilityLabel(label("配置"))
                .help(label("配置"))
            }
            Toggle(label("启用"), isOn: Binding(get: { plugin.enabled }, set: { value in
                Task { await manager.setEnabled(plugin.id, value); await reload() }
            }))
            .labelsHidden().toggleStyle(.settingsSwitch(showsLabel: false)).controlSize(.small).fixedSize()
            .accessibilityLabel(label("启用"))
            .accessibilityValue(Text(plugin.enabled ? label("已启用") : label("已停用")))
            .accessibilityIdentifier("plugin-enabled-" + category.rawValue + "-" + plugin.id)
            .help(label("启用")).disabled(busy)
            pluginMenu(plugin, availableUpdate: availableUpdate)
        }
    }
    private func requestInstall(_ url: String) {
        if SystemPlugin.official(url) != nil {
            perform("安装插件", completion: "插件已安装", selectInstalledRepository: url) {
                try await manager.install(repository: url)
            }
            return
        }
        do { pendingInstall = .github(try PluginManager.repositoryURL(url)); confirmInstall = true }
        catch { app.settingsToast.showError(error.localizedDescription) }
    }
    private func openAddDialog() {
        addSource = .github
        repository = ""
        localDirectory = ""
        repositoryError = ""
        adding = true
    }
    private func chooseLocalDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        if !trimmedLocalDirectory.isEmpty {
            panel.directoryURL = URL(filePath: trimmedLocalDirectory).deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        localDirectory = url.path
        repositoryError = ""
    }
    private func installFromDialog() {
        do {
            let pending: PendingInstall
            switch addSource {
            case .github:
                pending = .github(try PluginManager.repositoryURL(trimmedRepository))
            case .local:
                pending = .local(try PluginManager.localDirectoryPath(trimmedLocalDirectory))
            }
            adding = false
            repository = ""
            localDirectory = ""
            repositoryError = ""
            pendingInstall = pending
            confirmInstall = true
        } catch {
            repositoryError = error.localizedDescription
        }
    }
    private var addDialog: some View {
        SettingsDialogScaffold(
            title: selectedCategory.addTitle,
            width: 480,
            primaryTitle: label("安装"),
            primaryDisabled: busy || !canSubmitAddDialog,
            primaryAction: installFromDialog,
            cancelTitle: label("取消"),
            close: { adding = false }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                SettingsSegmentedControl(
                    selection: $addSource,
                    options: [
                        (.github, pluginLabel("GitHub")),
                        (.local, pluginLabel("本地文件夹")),
                    ],
                    identifier: "plugin-add-source",
                    accessibilityLabel: pluginLabel("安装来源")
                )
                .fixedSize(horizontal: true, vertical: false)
                if addSource == .github {
                    SettingsTextField(
                        label("仓库链接"),
                        text: $repository,
                        prompt: Text(verbatim: "https://github.com/owner/repo")
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                    )
                    .onSubmit {
                        if !busy && canSubmitAddDialog { installFromDialog() }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .settingsCardSurface(cornerRadius: 12, style: .continuous)
                    .accessibilityIdentifier("plugin-repository")
                } else {
                    LabeledContent(pluginLabel("插件目录")) {
                        SettingsFilePicker(
                            value: trimmedLocalDirectory.isEmpty ? nil : URL(filePath: trimmedLocalDirectory).lastPathComponent,
                            helpText: trimmedLocalDirectory.isEmpty ? nil : trimmedLocalDirectory,
                            emptyButtonTitle: pluginLabel("选择文件夹…"),
                            changeButtonTitle: label("更换…"),
                            buttonIdentifier: "plugin-choose-local-directory",
                            onChoose: chooseLocalDirectory
                        )
                    }
                    .labeledContentStyle(SettingsLabelStyle())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .settingsCardSurface(cornerRadius: 12, style: .continuous)
                }
                if !repositoryError.isEmpty {
                    Text(repositoryError).font(.system(size: 14))
                        .foregroundStyle(ThemeColor.kTextNegative)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onChange(of: addSource) { _, _ in repositoryError = "" }
        .accessibilityIdentifier("plugin-add-dialog")
    }
    @ViewBuilder
    private func pluginSubtitle(_ entry: PluginEntry) -> some View {
        let description: String? = {
            if let plugin = entry.installed, !plugin.isOfficial {
                return plugin.isLocal ? pluginLabel("本地") : nil
            }
            return officialDescription(entry.repository)
        }()
        let needsConfig = entry.installed?.needsConfiguration == true
        if description != nil || needsConfig {
            HStack(spacing: 6) {
                if let description {
                    Text(description)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if needsConfig {
                    Text(label("需要配置")).foregroundStyle(ThemeColor.kWarning)
                }
            }
            .font(.system(size: SettingsMetrics.rowSubtitleSize))
            .foregroundStyle(ThemeColor.kTextSubtlest)
        }
    }
    private func pluginMenu(_ plugin: InstalledPlugin, availableUpdate: PluginRelease?) -> some View {
        var items: [SettingsMoreMenuItem] = []
        if !(plugin.manifest.configuration ?? []).isEmpty {
            items.append(.action(label("配置")) { editing = plugin })
        }
        let updateTitle = availableUpdate.map { String(format: pluginLabel("更新到 v%@"), $0.version) } ?? label("更新")
        items.append(.action(updateTitle) { updatePlugin(plugin, targetRelease: availableUpdate) })
        if let releaseURL = availableUpdate?.pageURL ?? plugin.releasePageURL {
            items.append(.action(label("查看发布说明")) { _ = ToolService.openLauncherURL(releaseURL) })
        }
        items.append(.action(label("回退"), disabled: plugin.previousCommit == nil) {
            perform("回退插件", completion: "插件已回退", refreshUpdateID: plugin.id) { try await manager.rollback(plugin.id) }
        })
        if plugin.isLocal {
            let folder = URL(filePath: plugin.repository)
            items.append(.action(label("在访达中显示"), disabled: !FileManager.default.fileExists(atPath: folder.path)) {
                ToolService.revealInFinder(folder)
            })
        } else if let url = URL(string: plugin.repository) {
            items.append(.action(label("在 GitHub 查看项目")) { _ = ToolService.openLauncherURL(url) })
        }
        items.append(.divider)
        items.append(.action(label("卸载"), destructive: true) {
            perform("卸载插件", completion: "插件已卸载", clearUpdateID: plugin.id) { try await manager.uninstall(plugin.id) }
        })
        return SettingsMoreMenu(items: items)
            .accessibilityLabel(label("更多操作")).help(label("更多操作")).disabled(busy)
    }
    private func pluginIcon(repository: String, systemPlugin: SystemPlugin? = nil) -> some View {
        Group {
            if let plugin = systemPlugin ?? SystemPlugin.official(repository) {
                PluginIconPlate(plugin: plugin)
            } else if let icon = icons[repository] {
                Image(nsImage: icon).renderingMode(.original).resizable().scaledToFit()
            } else {
                Image("Plugin").renderingMode(.original).resizable().scaledToFit()
            }
        }
        .frame(width: 36, height: 36)
        .accessibilityHidden(true)
    }
    private func reload() async {
        let installed = await manager.installed()
        var artwork: [String: NSImage] = [:]
        for source in PluginManager.officialRepositories {
            artwork[source] = ToolService.pluginApplicationIcon(repository: source)
        }
        for plugin in installed {
            if let data = await manager.iconData(for: plugin.id), let image = NSImage(data: data), image.isValid {
                artwork[plugin.repository] = image
            } else {
                artwork[plugin.repository] = ToolService.pluginApplicationIcon(repository: plugin.repository)
            }
        }
        icons = artwork
        plugins = installed
    }
    private func startUpdateCheck(manual: Bool) {
        guard plugins.contains(where: { !$0.isLocal }) else {
            availableUpdates = [:]
            if manual { app.settingsToast.showSuccess(label("已是最新版本")) }
            return
        }
        updateCheckTask?.cancel()
        updateCheckNonce &+= 1
        let nonce = updateCheckNonce
        if manual { checkingUpdates = true }
        updateCheckTask = Task {
            let report = await manager.checkForUpdates()
            guard nonce == updateCheckNonce, !Task.isCancelled else { return }
            let installedIDs = Set(plugins.map(\.id))
            availableUpdates = report.available.filter { installedIDs.contains($0.key) }
            if manual {
                checkingUpdates = false
                if !availableUpdates.isEmpty {
                    let count = availableUpdates.count
                    let message = count == 1
                        ? pluginLabel("发现 1 个插件更新")
                        : String(format: pluginLabel("发现 %d 个插件更新"), count)
                    app.settingsToast.showSuccess(message)
                } else if let firstError = report.failures.values.first {
                    app.settingsToast.showError(firstError)
                } else {
                    app.settingsToast.showSuccess(label("已是最新版本"))
                }
            }
        }
    }
    private func updatePlugin(_ plugin: InstalledPlugin, targetRelease: PluginRelease?) {
        operationInProgress = .update(plugin.id)
        app.settingsToast.showLoading(label("更新插件"))
        Task {
            do {
                let outcome = try await manager.update(plugin.id, release: targetRelease)
                availableUpdates.removeValue(forKey: plugin.id)
                switch outcome {
                case .updated:
                    app.settingsToast.showSuccess(label("插件已更新"))
                case .upToDate:
                    app.settingsToast.showSuccess(label("已是最新版本"))
                }
            } catch {
                app.settingsToast.showError(error.localizedDescription)
            }
            operationInProgress = nil
            await reload()
        }
    }
    private func perform(_ title: String, completion: String = "操作完成",
                         selectInstalledRepository: String? = nil,
                         clearUpdateID: String? = nil,
                         refreshUpdateID: String? = nil,
                         operation: @escaping () async throws -> Void) {
        operationInProgress = selectInstalledRepository.map(Operation.install) ?? .other
        app.settingsToast.showLoading(label(title))
        Task {
            var succeeded = false
            do {
                try await operation()
                succeeded = true
                app.settingsToast.showSuccess(label(completion))
            } catch {
                app.settingsToast.showError(error.localizedDescription)
            }
            operationInProgress = nil
            await reload()
            if succeeded {
                if let clearUpdateID {
                    availableUpdates.removeValue(forKey: clearUpdateID)
                }
                if let source = selectInstalledRepository, let plugin = plugins.first(where: { $0.repository == source }) {
                    availableUpdates.removeValue(forKey: plugin.id)
                    selectedCategory = PluginSettingsCategory.function.includes(plugin.manifest) ? .function : .ai
                    query = ""
                }
                if let refreshUpdateID {
                    if let release = try? await manager.checkForUpdate(refreshUpdateID) {
                        availableUpdates[refreshUpdateID] = release
                    } else {
                        availableUpdates.removeValue(forKey: refreshUpdateID)
                    }
                }
            }
        }
    }
}
struct PluginConfigurationEditor: View {
    let plugin: InstalledPlugin
    let manager: PluginManager
    let saved: () -> Void
    let close: () -> Void
    @State private var values: [String: JSONValue]
    @State private var error = ""
    @Environment(\.colorScheme) private var scheme
    init(plugin: InstalledPlugin, manager: PluginManager, saved: @escaping () -> Void, close: @escaping () -> Void) {
        self.plugin = plugin; self.manager = manager; self.saved = saved; self.close = close
        _values = State(initialValue: plugin.configuration)
    }
    private var fields: [PluginConfigurationField] { plugin.manifest.configuration ?? [] }
    var body: some View {
        SettingsDialogScaffold(
            title: plugin.manifest.name,
            width: 520,
            primaryTitle: NSLocalizedString("保存", comment: ""),
            primaryAction: submit,
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: close
        ) {
            VStack(alignment: .leading, spacing: 8) {
                if fields.count > 5 {
                    ScrollView { fieldsCard }
                        .frame(height: 280)
                } else {
                    fieldsCard
                }
                if !error.isEmpty {
                    Text(error).foregroundStyle(ThemeColor.kTextNegative)
                        .font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityIdentifier("plugin-configuration-dialog")
    }
    private var fieldsCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(fields.enumerated()), id: \.element.id) { index, field in
                if index > 0 {
                    Rectangle().fill(SettingsPalette.separator(scheme))
                        .frame(height: 1).padding(.horizontal, 16)
                }
                fieldRow(field)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 12)
            }
        }
        .settingsCardSurface(cornerRadius: 12, style: .continuous)
    }
    @ViewBuilder
    private func fieldRow(_ field: PluginConfigurationField) -> some View {
        if field.type == "boolean" {
            HStack(spacing: 24) {
                Text(field.label)
                Spacer(minLength: 24)
                Toggle(field.label, isOn: Binding(get: { values[field.key]?.boolValue ?? false }, set: { values[field.key] = .bool($0) }))
                    .labelsHidden().toggleStyle(.settingsSwitch(showsLabel: false)).controlSize(.small).fixedSize()
            }
        } else if field.type == "enum" {
            HStack(spacing: 24) {
                Text(field.label)
                Spacer(minLength: 24)
                SettingsChoice(selection: text(field.key), options: (field.options ?? []).map { ($0, $0) })
            }
        } else {
            SettingsTextField(field.label, text: text(field.key))
                .onSubmit(submit)
        }
    }
    private func submit() {
        Task {
            do { try await manager.configure(plugin.id, values: values); saved(); close() }
            catch { self.error = error.localizedDescription }
        }
    }
    private func text(_ key: String) -> Binding<String> {
        Binding(get: { values[key]?.stringValue ?? "" }, set: { values[key] = .string($0) })
    }
}

struct PluginExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.plugins
    let titleKey = "插件"
    let subtitleKey = "AI 插件与功能插件的安装、更新与配置"
    let iconAsset = "Settings-plugins"
    let isBuiltIn = false
}

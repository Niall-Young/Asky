import AppKit
import ImageIO
import Router
import SwiftUI
import Contracts
import ToolService
import Theme

enum PluginSettingsSearch {
    @MainActor static func matches(_ plugin: InstalledPlugin, query: String) -> Bool {
        guard plugin.manifest.commands?.isEmpty == false else { return false }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        let m = plugin.manifest
        let commandTools = Set((m.commands ?? []).map(\.tool))
        let labels = (m.configuration ?? []).map(\.label)
        let fields = [m.name, m.id, plugin.repository] + labels
            + m.tools.filter { commandTools.contains($0.name) }.flatMap { [$0.name, $0.description] }
            + (m.commands ?? []).flatMap { [$0.name, $0.title, $0.keyword ?? "", $0.subtitle ?? ""] }
        return fields.contains { $0.localizedStandardContains(term) || PinyinMatcher.matches(term, in: $0) }
    }
}

struct PluginExtensionSettingsView: View {
    @Bindable var app: AppModel

    #if DEBUG
    // Offscreen windows have no accessibility tree. Report mounted row buttons to the regression harness.
    @MainActor static var onUpdateButton: ((String, String) -> Void)?
    #endif

    private enum Operation: Equatable {
        case update(String), toggle(String), other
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
    @State private var query = ""
    @State private var localFolders: Set<String> = []
    @State private var plugins: [InstalledPlugin] = []
    @State private var hasLoaded = false
    @State private var reloading = false
    @State private var adding = false
    @State private var pendingInstall: PendingInstall?
    @State private var confirmInstall = false
    @State private var operationInProgress: Operation?
    private var busy: Bool { operationInProgress != nil }
    @State private var editing: InstalledPlugin?
    private struct Icon {
        let id, commit, path: String
        let artwork: CGImage?
    }
    @State private var icons: [String: Icon] = [:]
    @State private var reloadID = UUID()
    @State private var availableUpdates: [String: PluginRelease] = [:]
    @State private var checkingUpdates = false
    @State private var updateCheckTask: Task<Void, Never>?
    @State private var updateCheckNonce: UInt64 = 0
    private var manager: PluginManager { app.tools.plugins }
    private func label(_ key: String) -> String { NSLocalizedString(key, comment: "") }
    private func pluginLabel(_ key: String) -> String { NSLocalizedString(key, tableName: "Plugins", comment: "") }
    private var featureEnabled: Bool { app.preferences.pluginsEnabled }
    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var confirmInstallMessage: String {
        label("插件将在本机执行代码，安装即表示信任该来源")
    }

    struct PluginEntry: Identifiable {
        let installed: InstalledPlugin
        var id: String { "plugin-" + installed.id }
        var title: String { installed.manifest.name }
        var sourceTag: String? {
            installed.isLocal ? L10n.text("本地", table: .plugins) : nil
        }
        var versionLabel: String {
            let version = installed.installedVersion
            return version.lowercased().hasPrefix("v") ? version : "v" + version
        }
    }
    private func entries() -> [PluginEntry] {
        plugins.filter { PluginSettingsSearch.matches($0, query: query) }.map { PluginEntry(installed: $0) }
    }

    var body: some View {
        LauncherCatalogPage(tab: .extensions, router: app.settingsRouter,
                            search: .init(query: $query, prompt: L10n.text("搜索插件或命令"), identifier: "plugin-search"),
                            action: refreshAction) {
            DSFormCardBlock {
                FeatureSwitchRow(title: L10n.text("启用插件", table: .plugins), isOn: $app.preferences.pluginsEnabled)
                    .settingsHighlightTarget("plugins-enabled", router: app.settingsRouter)
            }
            DSFormCardBlock(heading: L10n.text("指令与快捷键"), inset: DSSpacing.cardRowHorizontalPadding) {
                PanelShortcutRow(app: app, panel: .plugins)
                    .environment(\.isShortcutsSettingsPage, true)
            }.disabled(!featureEnabled)
            catalogContent.disabled(!featureEnabled)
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
        .settingsDialog(isPresented: adding) {
            PluginInstallDialog(busy: busy, browse: { path, window in
                await PathInputMode.pluginDirectory.choose(path, in: window)
            }, submit: installFromDialog, close: { adding = false })
        }
        .appDialog(label("安装可信插件"), isPresented: $confirmInstall,
                   message: confirmInstallMessage,
                   buttons: [label("安装"), label("取消")]) { response in
            if response == 0, let pending = pendingInstall {
                perform(completion: "插件已安装", selectInstalledRepository: pending.source) {
                    switch pending {
                    case .github(let url): try await manager.install(repository: url)
                    case .local(let path): try await manager.install(localDirectory: path)
                    }
                }
            }
        }
        .settingsDialog(isPresented: editing != nil) {
            if let plugin = editing {
                PluginConfigurationEditor(plugin: plugin, manager: manager, app: app,
                                          saved: {
                                              app.settingsToast.showSuccess(label("已保存"))
                                              Task { await reload() }
                                          }, close: { editing = nil })
                    .id(plugin.id)
            }
        }
    }

    private var refreshAction: SettingsPageIconAction? {
        guard plugins.contains(where: { !$0.isLocal }) else { return nil }
        return SettingsPageIconAction(image: Image(mingCute: "arrow.clockwise"), title: label("检查更新"),
                                      identifier: "plugin-check-updates", isLoading: checkingUpdates || reloading,
                                      isDisabled: busy || !featureEnabled) {
            startUpdateCheck(manual: true)
        }
    }

    @ViewBuilder private var catalogContent: some View {
        let entries = entries()
        if hasLoaded || !entries.isEmpty || !isSearching {
            DSFormCardBlock(heading: pluginLabel("插件列表")) {
                if !isSearching {
                    DSAddActionCell(title: pluginLabel("添加功能插件"),
                                    loading: operationInProgress == .other || (reloading && refreshAction == nil),
                                    action: { adding = true })
                        .dsInteractionLocked(busy).accessibilityIdentifier("plugin-add")
                }
                ForEach(entries) { entry in
                    pluginRow(entry).contextMenu { commandLinks(entry) }
                }
            }
            if entries.isEmpty && hasLoaded {
                if isSearching {
                    LauncherCatalogEmpty(message: pluginLabel("未找到匹配的插件"))
                        .accessibilityIdentifier("plugin-no-results")
                } else {
                    emptyCatalog
                }
            }
        }
    }

    private var emptyCatalog: some View {
        VStack(spacing: 12) {
            SearchEmptyState(title: pluginLabel("尚未安装插件"), symbol: .plugin)
            DSButton(title: pluginLabel("阅读插件开发指南")) {
                _ = ToolService.openLauncherURL(URL(string: "https://github.com/Niall-Young/Asky/blob/main/docs/plugins.md")!)
            }
            .accessibilityIdentifier("plugin-development-guide")
        }
        .padding(.vertical, 40)
    }

    @ViewBuilder
    private func commandLinks(_ entry: PluginEntry) -> some View {
        let plugin = entry.installed
        if let commands = plugin.manifest.commands, !commands.isEmpty {
            Menu(L10n.text("复制深层链接")) {
                ForEach(commands, id: \.name) { command in
                    if let url = AskyCommandLink(.plugin, plugin.id + "/" + command.name).url {
                        Button(command.title) { app.copyCommandLink(url) }
                    }
                }
            }
        }
    }

    private func pluginRow(_ entry: PluginEntry) -> some View {
        let installed = entry.installed
        let update = availableUpdates[installed.id]
        let version = entry.versionLabel
        return DSCellLayout(multiline: true) {
            PluginIconPlate(customIcon: icons[installed.repository]?.artwork)
        } label: {
            HStack(spacing: DSSpacing.accessoryGap) {
                DSLabel(entry.title).dsTextStyle(.cellTitle).lineLimit(1).help(entry.title)
                if let source = entry.sourceTag { DSTag(title: source).fixedSize() }
            }
            DSLabel(version).dsTextStyle(.cellSubtitle, color: DSColor.Text.tertiary)
                .fileNameLineLimit(1).help(version)
        } accessory: {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    pluginMenu(installed, availableUpdate: update)
                    updateButton(installed, release: update)
                }
                DSActivitySlot(busy: operationInProgress == .toggle(installed.id))
                enableSwitch(installed)
            }
            .fixedSize()
        }
        .settingsHighlightTarget(entry.id, router: app.settingsRouter)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plugin-installed-" + installed.id)
    }

    private func enableSwitch(_ plugin: InstalledPlugin) -> some View {
        DSSwitch(title: label("启用"), isOn: Binding(get: { plugin.enabled }, set: { value in
            guard !busy else { return }
            operationInProgress = .toggle(plugin.id)
            Task {
                defer { operationInProgress = nil }
                await manager.setEnabled(plugin.id, value)
                await reload()
            }
        }))
        .accessibilityLabel(label("启用"))
        .accessibilityIdentifier("plugin-enabled-" + plugin.id)
        .help(label("启用")).dsInteractionLocked(busy)
    }

    private func updateButton(_ plugin: InstalledPlugin, release: PluginRelease?) -> some View {
        let title = release.map { String(format: pluginLabel("更新到 v%@"), $0.version) } ?? label("更新")
        let loading = operationInProgress == .update(plugin.id)
        return DSButton(title: title, style: .iconOnly, icon: "arrow.clockwise", loading: loading) {
            updatePlugin(plugin, targetRelease: release)
        }
        .accessibilityIdentifier("plugin-update-" + plugin.id)
        .dsInteractionLocked(busy)
        #if DEBUG
        .onChange(of: title, initial: true) { _, title in Self.onUpdateButton?(plugin.id, title) }
        #endif
    }

    private func installFromDialog(_ source: PluginInstallDialog.Source, _ value: String) {
        do {
            switch source {
            case .github:
                pendingInstall = .github(try PluginManager.repositoryURL(value))
            case .local:
                pendingInstall = .local(try PluginManager.localDirectoryPath(value))
            }
            adding = false
            confirmInstall = true
        } catch {
            app.settingsToast.showError(error.localizedDescription)
        }
    }
    private func pluginMenu(_ plugin: InstalledPlugin, availableUpdate: PluginRelease?) -> some View {
        var items: [SettingsMoreMenuItem] = []
        if plugin.manifest.apiVersion == 4 || !(plugin.manifest.configuration ?? []).isEmpty {
            items.append(.action(label("配置"), icon: "gearshape") {
                if plugin.manifest.apiVersion == 4 {
                    app.settingsRouter.navigate(to: .pluginSettings(id: plugin.id, title: plugin.manifest.name))
                } else {
                    editing = plugin
                }
            })
        }
        if let releaseURL = availableUpdate?.pageURL ?? plugin.releasePageURL, PluginRelease.validPageURL(releaseURL) {
            items.append(.action(label("查看发布说明"), icon: "doc.text") { _ = ToolService.openLauncherURL(releaseURL) })
        }
        items.append(.action(label("回退"), icon: "arrow.uturn.backward", disabled: plugin.previousCommit == nil) {
            perform(completion: "插件已回退", refreshUpdateID: plugin.id) { try await manager.rollback(plugin.id) }
        })
        if plugin.isLocal {
            let folder = URL(filePath: plugin.repository)
            items.append(.action(label("在访达中显示"),
                                 actionIcon: .application(bundleID: "com.apple.finder"),
                                 disabled: !localFolders.contains(plugin.repository)) {
                ToolService.revealInFinder(folder)
            })
        } else if let url = URL(string: plugin.repository) {
            items.append(.action(label("在 GitHub 查看项目"),
                                 actionIcon: .asset("GitHubMark")) { _ = ToolService.openLauncherURL(url) })
        }
        items.append(.divider)
        items.append(.action(label("卸载"), icon: "trash") {
            perform(completion: "插件已卸载", clearUpdateID: plugin.id) { try await manager.uninstall(plugin.id) }
        })
        return SettingsRowActions(items: items).dsInteractionLocked(busy)
    }
    private func reload() async {
        let id = UUID()
        reloadID = id
        reloading = true
        defer { if reloadID == id { reloading = false } }
        let installed = await manager.installed()
        var current: [String: Icon] = [:]
        for plugin in installed {
            guard let path = plugin.manifest.icon else { continue }
            if let cached = icons[plugin.repository], cached.id == plugin.id,
               cached.commit == plugin.commit, cached.path == path {
                current[plugin.repository] = cached
                continue
            }
            let data = await manager.iconData(for: plugin.id)
            let artwork = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
                return PluginIconPlate.visibleArtwork(image)
            }.value
            current[plugin.repository] = Icon(id: plugin.id, commit: plugin.commit, path: path, artwork: artwork)
        }
        let paths = installed.filter(\.isLocal).map(\.repository)
        let existing = await Task.detached(priority: .utility) {
            Set(paths.filter { FileManager.default.fileExists(atPath: $0) })
        }.value
        guard reloadID == id, !Task.isCancelled else { return }
        localFolders = existing
        icons = current
        plugins = installed
        hasLoaded = true
    }
    private func startUpdateCheck(manual: Bool) {
        guard !checkingUpdates else { return }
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
        guard !busy else { return }
        operationInProgress = .update(plugin.id)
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
            await reload()
            operationInProgress = nil
        }
    }
    private func perform(completion: String,
                         selectInstalledRepository: String? = nil,
                         clearUpdateID: String? = nil,
                         refreshUpdateID: String? = nil,
                         operation: @escaping () async throws -> Void) {
        guard !busy else { return }
        operationInProgress = .other
        Task {
            var succeeded = false
            do {
                try await operation()
                succeeded = true
                app.settingsToast.showSuccess(label(completion))
            } catch {
                app.settingsToast.showError(error.localizedDescription)
            }
            await reload()
            operationInProgress = nil
            if succeeded {
                if let clearUpdateID {
                    availableUpdates.removeValue(forKey: clearUpdateID)
                }
                if let source = selectInstalledRepository, let plugin = plugins.first(where: { $0.repository == source }) {
                    availableUpdates.removeValue(forKey: plugin.id)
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

struct PluginInstallDialog: View {
    enum Source { case github, local }

    let busy: Bool
    let browse: @MainActor (String, NSWindow) async -> URL?
    let submit: (Source, String) -> Void
    let close: () -> Void
    @State private var source = Source.github
    @State private var repository = ""
    @State private var localDirectory = ""
    @State private var directoryAnchor = AppDialogWeakViewBox()

    var body: some View {
        let value = (source == .github ? repository : localDirectory).trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceTitle = L10n.text("安装来源", table: .plugins)
        let fieldTitle = source == .github ? L10n.text("仓库链接") : L10n.text("插件目录", table: .plugins)
        DSSettingsDialogTemplate(
            title: L10n.text("添加功能插件", table: .plugins), width: SettingsMetrics.dialogWidthStandard,
            primaryTitle: L10n.text("安装"), primaryDisabled: busy || value.isEmpty, primaryLoading: busy,
            primaryAction: { submit(source, value) }, cancelTitle: L10n.text("取消"), close: close
        ) {
            DSSectionCard {
                DSCell(title: sourceTitle) {
                    DSSegmentedControl(selection: $source, options: [
                        (.github, L10n.text("GitHub", table: .plugins)), (.local, L10n.text("本地文件夹", table: .plugins))
                    ])
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("plugin-add-source").accessibilityLabel(sourceTitle)
                }
                DSCell(title: fieldTitle) {
                    Group {
                        if source == .github {
                            DSInput(text: $repository, placeholder: "https://github.com/owner/repo")
                                .accessibilityIdentifier("plugin-repository")
                        } else {
                            DSPathField(path: $localDirectory, placeholder: fieldTitle, browse: chooseDirectory)
                                .background(AppDialogViewReader(box: directoryAnchor))
                                .dsActionProbe("plugin-choose-local-directory", action: chooseDirectory)
                                .accessibilityIdentifier("plugin-choose-local-directory")
                        }
                    }
                    .frame(width: SettingsMetrics.standardInputWidth)
                    .accessibilityLabel(fieldTitle)
                }
            }
            .disabled(busy)
        }
        .accessibilityIdentifier("plugin-add-dialog")
    }

    private func chooseDirectory() {
        guard let window = directoryAnchor.view?.window else { return }
        Task {
            if let url = await browse(localDirectory, window) {
                localDirectory = PathInputMode.display(url)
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
    private let app: AppModel?
    private let inline: Bool
    @State private var saving = false

    init(plugin: InstalledPlugin, manager: PluginManager, app: AppModel? = nil, inline: Bool = false,
         saved: @escaping () -> Void, close: @escaping () -> Void) {
        self.app = app
        self.inline = inline
        self.plugin = plugin
        self.manager = manager
        self.saved = saved
        self.close = close
        _values = State(initialValue: plugin.configuration)
    }

    private var fields: [PluginConfigurationField] {
        (plugin.manifest.configuration ?? []).filter { field in
            guard let key = field.visibleWhen else { return true }
            return values[key]?.boolValue == true
        }
    }
    var body: some View {
        if inline {
            ForEach(fields) { field in fieldRow(field).disabled(saving) }
            HStack {
                Spacer()
                DSButton(title: L10n.text("取消"), action: close).disabled(saving)
                DSButton(title: L10n.text("保存"), loading: saving, action: submit)
            }
            .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
            .frame(height: DSSizing.cellSingleHeight).dsRowBoundary()
        } else {
            dialog
        }
    }

    private var dialog: some View {
        Group {
            if fields.count == 1, let field = fields.first, field.type != "boolean", field.type != "enum" {
                DSAlertInput(title: plugin.manifest.name, primaryTitle: L10n.text("保存"),
                             busy: saving, submit: submit, close: close) {
                    DSInput(text: text(field.key), placeholder: field.label).disabled(saving)
                }
            } else {
                configurationForm
            }
        }
        .accessibilityIdentifier("plugin-configuration-dialog")
    }

    private var configurationForm: some View {
        DSSettingsDialogTemplate(
            title: plugin.manifest.name,
            width: 520,
            primaryTitle: NSLocalizedString("保存", comment: ""),
            primaryDisabled: saving, primaryLoading: saving,
            primaryAction: submit,
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: close
        ) {
            if fields.count > 5 {
                ScrollViewReader { proxy in
                    SettingsScrollView { fieldRows }
                        .frame(height: 280)
                        .onAppear {
                            if let id = app?.settingsRouter.highlightTargetID { proxy.scrollTo(id, anchor: .center) }
                        }
                }
            } else {
                fieldRows
            }
        }
    }

    private var fieldRows: some View {
        let groups = fields.reduce(into: [[PluginConfigurationField]]()) { groups, field in
            if groups.isEmpty || groups.last?.first?.group != field.group { groups.append([]) }
            groups[groups.count - 1].append(field)
        }
        return VStack(alignment: .leading, spacing: DSSpacing.sectionGap) {
            ForEach(groups, id: \.first?.key) { group in
                DSFormCardBlock(heading: group.first?.group) {
                    ForEach(group) { field in
                        if let app {
                            fieldRow(field)
                                .settingsHighlightTarget("plugin-field/" + plugin.id + "/" + field.key, router: app.settingsRouter)
                        } else {
                            fieldRow(field)
                        }
                    }
                }
            }
        }
    }

    private func fieldRow(_ field: PluginConfigurationField) -> some View {
        DSCell(title: field.label) {
            if field.type == "boolean" {
                DSSwitch(title: field.label, isOn: Binding(
                    get: { values[field.key]?.boolValue ?? false }, set: { values[field.key] = .bool($0) }
                ))
            } else if field.type == "enum" {
                DSSelect(selection: text(field.key), options: (field.options ?? []).map { ($0, $0) })
            } else {
                DSInput(text: text(field.key), placeholder: field.label, submit: submit)
                    .frame(width: SettingsMetrics.standardInputWidth)
            }
        }.help(field.label)
    }

    private func submit() {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let keys = Set((plugin.manifest.configuration ?? []).map(\.key))
                try await manager.updateSettings(for: plugin, changes: values.filter { keys.contains($0.key) })
                saved()
                close()
            }
            catch { app?.settingsToast.showError(error.localizedDescription) }
        }
    }
    private func text(_ key: String) -> Binding<String> {
        Binding(get: { values[key]?.stringValue ?? "" }, set: { values[key] = .string($0) })
    }
}

struct PluginExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.plugins
    let titleKey = "插件"
    let subtitleKey = "功能插件的安装、更新与配置"
    let iconAsset = "Settings-plugins"
    let isBuiltIn = false

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        [SettingsSearchItem(
            id: "plugins-enabled",
            title: L10n.text("启用插件", table: .plugins),
            breadcrumb: moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb),
            iconAsset: iconAsset,
            keywords: ["插件", "plugin", "enable", "disable", "启用", "停用"],
            destination: .extensionModule(.plugins, highlightID: "plugins-enabled")
        )]
    }
}

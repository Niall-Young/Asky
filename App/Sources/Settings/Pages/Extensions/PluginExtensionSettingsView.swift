import AppKit
import Router
import SwiftUI
import Contracts
import ToolService
import Theme

enum PluginSettingsSearch {
    @MainActor static func matches(_ plugin: InstalledPlugin, query: String) -> Bool {
        guard plugin.systemPlugin != nil || plugin.manifest.commands?.isEmpty == false else { return false }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        if let module = plugin.systemPlugin?.module,
           [module.title, module.subtitle].contains(where: {
               $0.localizedStandardContains(term) || PinyinMatcher.matches(term, in: $0)
           }) { return true }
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
    // Offscreen windows have no accessibility tree. Expose only mounted install actions to the regression harness.
    @MainActor static var onInstallButton: ((String, @escaping @MainActor () -> Void) -> Void)?
    #endif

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
    private var manager: PluginManager { app.tools.plugins }
    private func label(_ key: String) -> String { NSLocalizedString(key, comment: "") }
    private func pluginLabel(_ key: String) -> String { NSLocalizedString(key, tableName: "Plugins", comment: "") }
    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var trimmedRepository: String { repository.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedLocalDirectory: String { localDirectory.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSubmitAddDialog: Bool {
        addSource == .github ? !trimmedRepository.isEmpty : !trimmedLocalDirectory.isEmpty
    }
    private var confirmInstallMessage: String {
        label("插件将在本机执行代码，安装即表示信任该来源")
    }

    /// One card per repository: official catalog entries appear whether or not they are installed.
    private struct PluginEntry: Identifiable {
        let repository: String
        let installed: InstalledPlugin?
        var id: String {
            if let installed { return "plugin-" + installed.id }
            return "catalog-" + (SystemPlugin.official(repository)?.id ?? repository)
        }
        var module: SettingsExtensionID? {
            (installed?.systemPlugin ?? SystemPlugin.official(repository))?.module
        }
        @MainActor var title: String { module?.title ?? installed?.manifest.name ?? repository }
        @MainActor func versionLabel(update: PluginRelease?) -> String {
            guard let installed else { return L10n.text("未安装") }
            let version = installed.installedVersion
            let current = version.lowercased().hasPrefix("v") ? version : "v" + version
            return update.map { current + " → v" + $0.version } ?? current
        }
        @MainActor var summary: String {
            if let module { return module.subtitle }
            let commands = installed?.manifest.commands ?? []
            if commands.count == 1, let subtitle = commands.first?.subtitle,
               !subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return subtitle
            }
            return commands.map(\.title).joined(separator: " · ")
        }
    }
    private func entries() -> [PluginEntry] {
        var result: [PluginEntry] = []
        var matchedIDs = Set<String>()
        for source in PluginManager.officialRepositories {
            let systemPlugin = SystemPlugin.official(source)
            if let plugin = plugins.first(where: {
                $0.repository == source || (systemPlugin != nil && $0.systemPlugin == systemPlugin)
            }) {
                matchedIDs.insert(plugin.id)
                if matchesOfficial(source) || PluginSettingsSearch.matches(plugin, query: query) {
                    result.append(PluginEntry(repository: plugin.repository, installed: plugin))
                }
            } else if matchesOfficial(source) {
                result.append(PluginEntry(repository: source, installed: nil))
            }
        }
        for plugin in plugins where !matchedIDs.contains(plugin.id)
            && PluginSettingsSearch.matches(plugin, query: query) {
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
        SystemPlugin.official(source)?.module.title ?? source
    }
    private func officialDescription(_ source: String) -> String {
        SystemPlugin.official(source)?.module.subtitle ?? ""
    }
    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsExtensionID.plugins.title)
        } content: {
            ScrollViewReader { proxy in
                SettingsPageScrollView {
                    toolbar
                    let entries = entries()
                    if entries.isEmpty && isSearching {
                        Text(pluginLabel("未找到匹配的插件"))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(SettingsMetrics.rowHorizontalPadding)
                            .settingsCardSurface()
                            .accessibilityIdentifier("plugin-no-results")
                    } else {
                        let highlight = app.settingsRouter.highlightTargetID ?? ""
                        let target = entries.first {
                            $0.id == highlight || $0.installed.map { highlight.hasPrefix("plugin-field/" + $0.id + "/") } == true
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12)], spacing: 12) {
                            ForEach(entries) { entry in
                                pluginCard(entry)
                                    .contextMenu { commandLinks(entry) }
                            }
                        }
                        // A search destination can be outside the mounted grid until plugins load.
                        .task(id: target == nil ? nil : app.settingsRouter.highlightNonce) {
                            guard let target else { return }
                            await Task.yield()
                            guard !Task.isCancelled else { return }
                            proxy.scrollTo(target.id, anchor: .center)
                            if highlight.hasPrefix("plugin-field/"), target.installed?.manifest.apiVersion == 4 {
                                editing = target.installed
                            }
                        }
                    }
                }
                .font(.system(size: SettingsMetrics.rowTitleSize))
                .foregroundStyle(ThemeColor.kText)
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
                PluginConfigurationEditor(plugin: plugin, manager: manager, app: app,
                                          saved: {
                                              app.settingsToast.showSuccess(label("已保存"))
                                              Task { await reload() }
                                          }, close: { editing = nil })
                    .id(plugin.id)
            }
        }
    }
    private var toolbar: some View {
        SettingsToolbarBar(
            query: $query,
            focus: $searchFocused,
            placeholder: "搜索插件或命令",
            searchIdentifier: "plugin-search",
            trailingWhenStacked: true
        ) {
            HStack(spacing: 8) {
                if plugins.contains(where: { !$0.isLocal }) {
                    SettingsButton(label("检查更新"), isLoading: checkingUpdates) {
                        startUpdateCheck(manual: true)
                    }
                    .accessibilityLabel(label("检查更新"))
                    .accessibilityIdentifier("plugin-check-updates")
                    .disabled(busy || checkingUpdates)
                }
                SettingsButton(pluginLabel("添加功能插件"), systemImage: "plus") { openAddDialog() }
                    .accessibilityLabel(pluginLabel("添加功能插件"))
                    .accessibilityIdentifier("plugin-add")
                    .disabled(busy)
            }
        }
    }

    @ViewBuilder
    private func commandLinks(_ entry: PluginEntry) -> some View {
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

    private func pluginCard(_ entry: PluginEntry) -> some View {
        let source = entry.repository
        let installed = entry.installed
        let update = installed.flatMap { availableUpdates[$0.id] }
        let version = entry.versionLabel(update: update)
        let summary = entry.summary
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                pluginIcon(repository: source, systemPlugin: installed?.systemPlugin)
                VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                    HStack(spacing: 6) {
                        Text(entry.title).fontWeight(.medium).lineLimit(1).help(entry.title)
                        if installed?.isOfficial ?? true {
                            SettingsStatusBadge(title: label("官方"))
                        } else if installed?.isLocal == true {
                            SettingsStatusBadge(title: pluginLabel("本地"))
                        }
                    }
                    Text(version)
                        .font(.system(size: SettingsMetrics.rowSubtitleSize))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(version)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let installed {
                    enableSwitch(installed)
                }
            }
            let needsConfiguration = installed?.needsConfiguration == true
            VStack(alignment: .leading, spacing: 0) {
                Text(summary)
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .lineLimit(needsConfiguration ? 1 : 2, reservesSpace: true)
                    .help(summary)
                if needsConfiguration {
                    Text(label("需要配置"))
                        .foregroundStyle(ThemeColor.kWarning)
                        .lineLimit(1)
                }
            }
            .font(.system(size: SettingsMetrics.rowSubtitleSize))
            HStack(spacing: 8) {
                if let installed {
                    pluginMenu(installed, availableUpdate: update)
                    Spacer(minLength: 0)
                    if let update {
                        updateButton(installed, release: update)
                    }
                } else {
                    Spacer(minLength: 0)
                    let install: @MainActor () -> Void = { requestInstall(source) }
                    SettingsButton(label("安装"), systemImage: "arrow.down.to.line",
                                   isLoading: operationInProgress == .install(source), action: install)
                        .accessibilityLabel(label("安装"))
                        .disabled(busy)
                        #if DEBUG
                        .onAppear { Self.onInstallButton?(source, install) }
                        #endif
                }
            }
            .frame(height: SettingsMetrics.controlHeight)
        }
        .settingsHighlightTarget(entry.id, router: app.settingsRouter)
        .padding(SettingsMetrics.rowHorizontalPadding)
        .settingsCardSurface()
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(installed.map { "plugin-installed-" + $0.id }
            ?? "plugin-official-" + String(source.split(separator: "/").last ?? ""))
    }

    private func enableSwitch(_ plugin: InstalledPlugin) -> some View {
        Toggle(label("启用"), isOn: Binding(get: { plugin.enabled }, set: { value in
            Task { await manager.setEnabled(plugin.id, value); await reload() }
        }))
        .labelsHidden().toggleStyle(.settingsSwitch(showsLabel: false)).controlSize(.small).fixedSize()
        .accessibilityLabel(label("启用"))
        .accessibilityValue(Text(plugin.enabled ? label("已启用") : label("已停用")))
        .accessibilityIdentifier("plugin-enabled-" + plugin.id)
        .help(label("启用")).disabled(busy)
    }

    private func updateButton(_ plugin: InstalledPlugin, release: PluginRelease) -> some View {
        let title = String(format: pluginLabel("更新到 v%@"), release.version)
        let loading = operationInProgress == .update(plugin.id)
        return SettingsButton(label("更新"), systemImage: "arrow.clockwise", isLoading: loading) {
            updatePlugin(plugin, targetRelease: release)
        }
        .accessibilityLabel(title)
        .accessibilityIdentifier("plugin-update-" + plugin.id)
        .help(title)
        .disabled(busy)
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
            title: pluginLabel("添加功能插件"),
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
                    .settingsCardRow()
                    .settingsCardSurface()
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
                    .settingsCardRow()
                    .settingsCardSurface()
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
    private func pluginMenu(_ plugin: InstalledPlugin, availableUpdate: PluginRelease?) -> some View {
        var items: [SettingsMoreMenuItem] = []
        if (plugin.manifest.apiVersion == 4 && !plugin.manifest.isBoundCatalog) || !(plugin.manifest.configuration ?? []).isEmpty {
            items.append(.action(label("配置"), icon: "gearshape") { editing = plugin })
        }
        let updateTitle = availableUpdate.map { String(format: pluginLabel("更新到 v%@"), $0.version) } ?? label("更新")
        items.append(.action(updateTitle, icon: "arrow.clockwise") { updatePlugin(plugin, targetRelease: availableUpdate) })
        if let releaseURL = availableUpdate?.pageURL ?? plugin.releasePageURL {
            items.append(.action(label("查看发布说明"), icon: "doc.text") { _ = ToolService.openLauncherURL(releaseURL) })
        }
        items.append(.action(label("回退"), icon: "arrow.uturn.backward", disabled: plugin.previousCommit == nil) {
            perform("回退插件", completion: "插件已回退", refreshUpdateID: plugin.id) { try await manager.rollback(plugin.id) }
        })
        if plugin.isLocal {
            let folder = URL(filePath: plugin.repository)
            items.append(.action(label("在访达中显示"),
                                 actionIcon: .application(bundleID: "com.apple.finder", fallback: "folder"),
                                 disabled: !FileManager.default.fileExists(atPath: folder.path)) {
                ToolService.revealInFinder(folder)
            })
        } else if let url = URL(string: plugin.repository) {
            items.append(.action(label("在 GitHub 查看项目"),
                                 actionIcon: .defaultAppForURL(url, fallback: "globe")) { _ = ToolService.openLauncherURL(url) })
        }
        items.append(.divider)
        items.append(.action(label("卸载"), icon: "trash", destructive: true) {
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
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
    }
    private func reload() async {
        let installed = await manager.installed()
        var artwork: [String: NSImage] = [:]
        for plugin in installed {
            if let data = await manager.iconData(for: plugin.id), let image = NSImage(data: data), image.isValid {
                artwork[plugin.repository] = image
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
    private let app: AppModel?
    @State private var bindings: [String: LauncherActionShortcut]
    init(plugin: InstalledPlugin, manager: PluginManager, app: AppModel? = nil, saved: @escaping () -> Void, close: @escaping () -> Void) {
        self.app = app
        _bindings = State(initialValue: app?.preferences.pluginHotKeys ?? [:])
        self.plugin = plugin; self.manager = manager; self.saved = saved; self.close = close
        _values = State(initialValue: plugin.configuration)
    }
    private var commands: [PluginCommand] { plugin.manifest.apiVersion == 4 ? (plugin.manifest.commands ?? []) : [] }
    private var fields: [PluginConfigurationField] {
        (plugin.manifest.configuration ?? []).filter { field in
            guard let key = field.visibleWhen else { return true }
            return values[key]?.boolValue == true
        }
    }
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
                SettingsDialogCard {
                    if fields.count + commands.count + commands.filter(\.supportsBackground).count > 5 {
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
                if !error.isEmpty {
                    Text(error).foregroundStyle(ThemeColor.kTextNegative)
                        .font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityIdentifier("plugin-configuration-dialog")
    }
    private var fieldRows: some View {
        VStack(spacing: 0) {
            if let app {
                ForEach(commands, id: \.name) { command in
                    commandRow(command, app: app).settingsCardRow()
                        .id("plugin-field/" + plugin.id + "/cmd-" + command.name)
                    if command.supportsBackground {
                        let key = "$background." + command.name
                        SettingsCardDivider()
                        Toggle(command.mode == .menuBar ? L10n.text("显示菜单栏图标") : L10n.text("定时刷新"),
                               isOn: Binding(get: { values[key]?.boolValue == true }, set: { values[key] = .bool($0) }))
                            .toggleStyle(.settingsSwitch(showsLabel: true)).settingsCardRow()
                    }
                    if command != commands.last || !fields.isEmpty { SettingsCardDivider() }
                }
            }
            ForEach(Array(fields.enumerated()), id: \.element.id) { index, field in
                if index > 0 { SettingsCardDivider() }
                if let group = field.group, index == 0 || fields[index - 1].group != group {
                    Text(group).font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                }
                fieldRow(field).settingsCardRow()
                    .id("plugin-field/" + plugin.id + "/" + field.key)
            }
        }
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
    private func commandRow(_ command: PluginCommand, app: AppModel) -> some View {
        let id = plugin.id + "/" + command.name
        let keyword = "$keyword." + command.name
        let disabled = "$disabled." + command.name
        return SettingsCommandRow(title: command.title) {
            Text(command.title).lineLimit(1)
        } controls: {
            TextField(L10n.text("关键词"), text: Binding(
                get: { values[keyword]?.stringValue ?? command.keyword ?? "" },
                set: { values[keyword] = .string($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            )).frame(width: SettingsMetrics.keywordInputWidth)
            HotKeyRecorder(label: bindings[id]?.label ?? "", allowsPlainKey: false,
                           onClear: { bindings[id] = nil },
                           onRecordingChange: { app.onHotKeyRecordingChange?($0) }) { code, modifiers, label in
                var preferences = app.preferences
                preferences.pluginHotKeys = bindings
                if let name = ShortcutCoordinator.conflictingTitle(in: preferences, for: .pluginCommand(id), code: code, modifiers: modifiers) {
                    return .rejected(name)
                }
                guard app.onHotKeyProbe?(code, modifiers) != false else { return .rejected(L10n.text("组合键已被占用，请换一个")) }
                bindings[id] = LauncherActionShortcut(code: code, modifiers: modifiers, label: label)
                return .accepted
            }.help(app.pluginHotKeyErrors[id] ?? L10n.text("快捷键"))
            Toggle(command.title, isOn: Binding(get: { values[disabled]?.boolValue != true },
                                                 set: { values[disabled] = .bool(!$0) }))
                .labelsHidden().toggleStyle(SettingsCheckboxStyle())
        }
    }

    private func submit() {
        Task {
            do {
                try await manager.configure(plugin.id, values: values)
                if let app {
                    var keys = app.preferences.pluginHotKeys
                    for command in commands {
                        let id = plugin.id + "/" + command.name
                        keys[id] = bindings[id]
                    }
                    if keys != app.preferences.pluginHotKeys { app.preferences.pluginHotKeys = keys }
                }
                saved()
                close()
            }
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
    let subtitleKey = "功能插件的安装、更新与配置"
    let iconAsset = "Settings-plugins"
    let isBuiltIn = false
}

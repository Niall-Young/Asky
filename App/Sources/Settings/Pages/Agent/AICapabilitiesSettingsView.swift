import AppKit
import SwiftUI
import ToolService

/// Keep writes ordered across page changes. A reload waits for edits already queued.
@MainActor
final class CapabilitySettingsWrites {
    private(set) var revision = 0
    private(set) var pending: Task<Void, Never>?

    func enqueue(_ write: @escaping @MainActor () async -> Void) {
        revision &+= 1
        let previous = pending
        pending = Task { [revision] in
            await previous?.value
            await write()
            if self.revision == revision { self.pending = nil }
        }
    }
}

struct AICapabilitiesSettingsView: View {
    @Bindable var app: AppModel
    @State private var settings = AICapabilitySettings()
    @State private var skills: [AISkill] = []
    @State private var loaded = false
    @State private var refreshing = false
    @State private var refreshRevision = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showBanner: Bool
    let quickBU: QuickBUSetup

    init(app: AppModel, quickBU: QuickBUSetup? = nil) {
        self.app = app
        let setup = quickBU ?? app.quickBUSetup
        self.quickBU = setup
        _showBanner = State(initialValue: setup.showBanner)
    }

    private var manager: AICapabilityManager { app.tools.capabilities }

    var body: some View {
        LauncherCatalogPage(tab: .aiCapabilities, router: app.settingsRouter,
                            horizontalPadding: DSSpacing.cardRowHorizontalPadding) {
            if showBanner { QuickBUBanner().transition(.opacity) }
            QuickBUCell(setup: quickBU, toast: app.settingsToast,
                        enabled: skillBinding(quickBU.skillName ?? QuickBUCLI.name)) {
                await reload(silent: true)
            }
            directoriesSection
            skillsSection
        }
        .onChange(of: quickBU.showBanner) { _, show in
            withAnimation(reduceMotion ? nil : DSSizing.feedback) { showBanner = show }
        }
        .task { await quickBU.detectCLI() }
        .task { await reload(silent: true) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await quickBU.detectCLI() }
            Task { await reload(silent: true) }
        }
    }

    @ViewBuilder
    private var directoriesSection: some View {
        LauncherCatalogSection(title: L10n.text("技能目录"), followsHero: true) {
            DSAddActionCell(title: L10n.text("添加技能目录"), compact: true, loading: refreshing, action: chooseDirectory)
        } content: {
            if settings.skillDirectories.isEmpty && loaded {
                LauncherCatalogEmpty(message: L10n.text("没有技能目录"))
            } else {
                VStack(spacing: DSSpacing.none) {
                    ForEach(settings.skillDirectories, id: \.self) { directory in
                        DSCompactListRow(title: directory, icon: "folder", remove: {
                            settings.skillDirectories.removeAll { $0 == directory }
                            save()
                        }).help(directory)
                    }
                }
                .padding(.vertical, DSSpacing.accessoryGap)
            }
        }
        .settingsHighlightTarget("skill-directories", router: app.settingsRouter)
    }

    private var skillsSection: some View {
        DSFormCardBlock(heading: L10n.text("已发现的技能")) {
            if skills.isEmpty && loaded {
                LauncherCatalogEmpty(message: L10n.text("没有发现技能"))
            }
            ForEach(skills) { skill in
                FeatureSwitchRow(title: skill.name, isOn: skillBinding(skill.name))
                    .help([skill.summary, skill.directory.path].filter { !$0.isEmpty }.joined(separator: "\n"))
            }
        }
    }

    private func skillBinding(_ name: String) -> Binding<Bool> {
        Binding(get: { !settings.disabledSkills.contains(name) },
                set: { on in
                    settings.disabledSkills.removeAll { $0 == name }
                    if !on { settings.disabledSkills.append(name) }
                    if name == quickBU.skillName { quickBU.setEnabled(on) }
                    save()
                })
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.beginSettingsSelection { url in
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let path = url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
            guard !settings.skillDirectories.contains(path) else { return }
            settings.skillDirectories.append(path)
            save()
        }
    }

    // MARK: persistence

    private func save() {
        let snapshot = settings
        let writes = app.capabilitySettingsWrites
        writes.enqueue { [manager] in await manager.update(snapshot) }
        Task { await reload() }
    }

    private func reload(silent: Bool = false) async {
        refreshRevision &+= 1
        let refresh = refreshRevision
        if !silent { refreshing = true }
        defer { if refreshRevision == refresh { refreshing = false } }
        let writes = app.capabilitySettingsWrites
        let saveRevision = writes.revision
        await writes.pending?.value
        let snapshot = await manager.settings()
        let found = await manager.skills()
        guard !Task.isCancelled, saveRevision == writes.revision, refresh == refreshRevision else { return }
        if settings != snapshot { settings = snapshot }
        if skills != found { skills = found }
        quickBU.sync(found)
        loaded = true
    }
}

import AppKit
import SwiftUI
import Theme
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
    @State private var refreshRevision = 0

    private var manager: AICapabilityManager { app.tools.capabilities }

    var body: some View {
        SettingsPageScaffold(tab: .aiCapabilities) {
            SettingsForm {
                directoriesSection
                skillsSection
            }
        }
        .task { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await reload() }
        }
    }

    @ViewBuilder
    private var directoriesSection: some View {
        Section {
            SettingsListAddRow(accessibilityLabel: NSLocalizedString("添加技能目录", comment: "")) { chooseDirectory() }
                .settingsHighlightTarget("skill-directories", router: app.settingsRouter)
            if settings.skillDirectories.isEmpty && loaded {
                Text(NSLocalizedString("没有技能目录", comment: ""))
                    .foregroundStyle(ThemeColor.kTextSubtle)
            }
            ForEach(settings.skillDirectories, id: \.self) { directory in
                HStack(spacing: 12) {
                    SettingsListLabel(symbol: "folder", title: directory)
                        .fileNameLineLimit(1)
                        .help(directory)
                    Spacer(minLength: 12)
                    SettingsIconButton(systemImage: "trash") {
                        settings.skillDirectories.removeAll { $0 == directory }
                        save()
                    }
                    .settingsTrailingIcon()
                    .help(NSLocalizedString("删除", comment: ""))
                    .accessibilityLabel(NSLocalizedString("删除", comment: "") + " " + directory)
                }
            }
        } header: {
            Text(NSLocalizedString("技能目录", comment: ""))
        }
    }

    @ViewBuilder
    private var skillsSection: some View {
        Section {
            if skills.isEmpty && loaded {
                Text(NSLocalizedString("没有发现技能", comment: ""))
                    .foregroundStyle(ThemeColor.kTextSubtle)
            }
            ForEach(skills) { skill in
                Toggle(isOn: skillBinding(skill.name)) {
                    VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                        Text(skill.name)
                        if !skill.summary.isEmpty {
                            Text(skill.summary)
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                                .lineLimit(2)
                        }
                    }
                    .help(skill.directory.path)
                }
                .toggleStyle(.settingsSwitch)
                .controlSize(.small)
            }
        } header: {
            Text(NSLocalizedString("已发现的技能", comment: ""))
        }
    }

    private func skillBinding(_ name: String) -> Binding<Bool> {
        Binding(get: { !settings.disabledSkills.contains(name) },
                set: { on in
                    settings.disabledSkills.removeAll { $0 == name }
                    if !on { settings.disabledSkills.append(name) }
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

    private func reload() async {
        refreshRevision &+= 1
        let refresh = refreshRevision
        let writes = app.capabilitySettingsWrites
        let saveRevision = writes.revision
        await writes.pending?.value
        let snapshot = await manager.settings()
        let found = await manager.skills()
        guard !Task.isCancelled, saveRevision == writes.revision, refresh == refreshRevision else { return }
        settings = snapshot
        skills = found
        loaded = true
    }
}

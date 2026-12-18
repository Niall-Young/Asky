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

/// Skills and command-line tools that Asky's own AI may use, reusing what is already on this Mac.
struct AICapabilitiesSettingsView: View {
    @Bindable var app: AppModel
    @State private var settings = AICapabilitySettings()
    @State private var skills: [AISkill] = []
    @State private var paths: [String: String] = [:]
    @State private var suggestions: [String] = []
    @State private var addingCLI = false
    @State private var loaded = false
    @State private var refreshRevision = 0

    private var manager: AICapabilityManager { app.tools.capabilities }

    var body: some View {
        SettingsPageScaffold(tab: .aiCapabilities) {
            SettingsForm {
                cliSection
                directoriesSection
                skillsSection
            }
        }
        .settingsDialog(isPresented: addingCLI) {
            AddCLIDialog(suggestions: suggestions, existing: Set(settings.clis.map(\.command))) { cli in
                settings.clis.append(cli)
                save()
            } close: {
                addingCLI = false
            }
        }
        .task { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await reload() }
        }
    }

    // MARK: CLI

    private var policyOptions: [(CLIApprovalPolicy, String)] {
        [(.confirm, NSLocalizedString("每次确认", comment: "")),
         (.explicitDirect, NSLocalizedString("明确要求时直接运行", comment: "")),
         (.direct, NSLocalizedString("始终直接运行", comment: ""))]
    }

    @ViewBuilder
    private var cliSection: some View {
        Section {
            if settings.clis.isEmpty && loaded {
                Text(NSLocalizedString("还没有授权命令行工具", comment: ""))
                    .foregroundStyle(ThemeColor.kTextSubtle)
            }
            ForEach(settings.clis) { cli in
                let path = paths[cli.command]
                SettingsCommandRow(title: cli.command) {
                    Image(mingCute: "terminal")
                        .foregroundStyle(ThemeColor.kIconSubtle)
                        .accessibilityHidden(true)
                    Text(cli.command)
                        .fileNameLineLimit(1)
                        .frame(minWidth: 64, alignment: .leading)
                        .layoutPriority(1)
                        .help(cli.command)
                    if let path {
                        Text((path as NSString).abbreviatingWithTildeInPath)
                            .font(.system(size: SettingsMetrics.rowSubtitleSize))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .fileNameLineLimit(1)
                            .frame(minWidth: 76, alignment: .leading)
                            .help(path)
                    } else {
                        Text(NSLocalizedString("未找到", comment: ""))
                            .font(.system(size: SettingsMetrics.rowSubtitleSize))
                            .foregroundStyle(ThemeColor.kTextNegative)
                            .layoutPriority(2)
                    }
                } controls: {
                    SettingsChoice(selection: policyBinding(cli.command), options: policyOptions)
                        .fixedSize()
                    SettingsIconButton(systemImage: "trash") { removeCLI(cli.command) }
                        .settingsTrailingIcon()
                        .help(NSLocalizedString("删除", comment: ""))
                        .accessibilityLabel(NSLocalizedString("删除", comment: "") + " " + cli.command)
                }
                .compactCommandRow()
            }
        } header: {
            SettingsListHeader(title: NSLocalizedString("命令行工具", comment: "")) {
                SettingsButton(NSLocalizedString("添加", comment: ""), systemImage: "plus") { addingCLI = true }
                    .accessibilityLabel(NSLocalizedString("添加命令行工具", comment: ""))
            }
        } footer: {
            Text(NSLocalizedString("AI 直接传入参数，不经过 shell。仅对不会修改数据的工具选择「始终直接运行」", comment: ""))
                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                .foregroundStyle(ThemeColor.kTextSubtlest)
        }
    }

    private func policyBinding(_ command: String) -> Binding<CLIApprovalPolicy> {
        Binding(get: { settings.clis.first { $0.command == command }?.policy ?? .confirm },
                set: { policy in
                    guard let index = settings.clis.firstIndex(where: { $0.command == command }) else { return }
                    settings.clis[index].policy = policy
                    save()
                })
    }

    private func removeCLI(_ command: String) {
        settings.clis.removeAll { $0.command == command }
        save()
    }

    // MARK: Skills

    @ViewBuilder
    private var directoriesSection: some View {
        Section {
            if settings.skillDirectories.isEmpty {
                Text(NSLocalizedString("没有技能目录", comment: ""))
                    .foregroundStyle(ThemeColor.kTextSubtle)
            }
            ForEach(settings.skillDirectories, id: \.self) { directory in
                HStack(spacing: 12) {
                    Label { Text(directory) } icon: { Image(mingCute: "folder") }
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
            SettingsListHeader(title: NSLocalizedString("技能目录", comment: "")) {
                SettingsButton(NSLocalizedString("添加", comment: ""), systemImage: "plus") { chooseDirectory() }
                    .accessibilityLabel(NSLocalizedString("添加技能目录", comment: ""))
            }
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
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
        guard !settings.skillDirectories.contains(path) else { return }
        settings.skillDirectories.append(path)
        save()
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
        guard !Task.isCancelled, saveRevision == writes.revision, refresh == refreshRevision else { return }
        settings = snapshot
        loaded = true
        let found = await manager.skills()
        let resolved = await Task.detached { () -> ([String: String], [String]) in
            var map: [String: String] = [:]
            for cli in snapshot.clis { map[cli.command] = AICapabilityManager.resolve(cli.command)?.path }
            let added = Set(snapshot.clis.map(\.command))
            let installed = AICapabilityManager.suggestedCommands.filter {
                !added.contains($0) && AICapabilityManager.resolve($0) != nil
            }
            return (map, installed)
        }.value
        guard !Task.isCancelled, saveRevision == writes.revision, refresh == refreshRevision else { return }
        skills = found
        paths = resolved.0
        suggestions = resolved.1
    }
}

private struct AddCLIDialog: View {
    let suggestions: [String]
    let existing: Set<String>
    let add: (AuthorizedCLI) -> Void
    let close: () -> Void

    @State private var newCommand = ""
    @State private var commandError: String?

    var body: some View {
        SettingsDialogScaffold(
            title: NSLocalizedString("添加命令行工具", comment: ""),
            width: SettingsMetrics.dialogWidthCompact,
            primaryTitle: NSLocalizedString("添加", comment: ""),
            primaryDisabled: newCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            primaryAction: { addCLI(newCommand) },
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: close
        ) {
            VStack(alignment: .leading, spacing: 8) {
                SettingsInputField(NSLocalizedString("命令名称", comment: ""), text: $newCommand)
                    .onSubmit { addCLI(newCommand) }
                    .onChange(of: newCommand) { commandError = nil }
                if let commandError {
                    Text(commandError)
                        .font(.system(size: SettingsMetrics.errorTextSize))
                        .foregroundStyle(ThemeColor.kTextNegative)
                }
                if !suggestions.isEmpty {
                    Text(NSLocalizedString("本机已安装", comment: ""))
                        .padding(.leading, SettingsMetrics.rowHorizontalPadding)
                        .font(.system(size: SettingsMetrics.sectionHeaderSize, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .padding(.top, 8)
                    SettingsDialogCard {
                        ForEach(suggestions, id: \.self) { command in
                            if command != suggestions.first { SettingsCardDivider() }
                            Button { addCLI(command) } label: {
                                HStack {
                                    Text(command)
                                    Spacer()
                                    Image(mingCute: "plus", size: SettingsMetrics.rowActionGlyphSize)
                                        .foregroundStyle(ThemeColor.kIconSubtle)
                                }
                                .settingsCardRow(compact: true)
                            }
                            .buttonStyle(SettingsChoiceRowButtonStyle(keyboardHighlighted: false))
                            .accessibilityLabel(NSLocalizedString("添加", comment: "") + " " + command)
                        }
                    }
                }
            }
        }
    }

    private func addCLI(_ raw: String) {
        let command = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }
        guard AICapabilityManager.isValidCommandName(command) else {
            commandError = NSLocalizedString("命令名称只能包含字母、数字和 . _ + -", comment: "")
            return
        }
        guard !existing.contains(command) else {
            commandError = NSLocalizedString("这个命令已经添加", comment: "")
            return
        }
        guard AICapabilityManager.resolve(command) != nil else {
            commandError = String(format: NSLocalizedString("没有在本机找到 %@", comment: ""), command)
            return
        }
        add(AuthorizedCLI(command: command))
        close()
    }
}

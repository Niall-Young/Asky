import AppKit
import SwiftUI
import Theme
import ToolService

/// Skills and command-line tools that Asky's own AI may use, reusing what is already on this Mac.
struct AICapabilitiesSettingsView: View {
    @Bindable var app: AppModel
    @State private var settings = AICapabilitySettings()
    @State private var skills: [AISkill] = []
    @State private var paths: [String: String] = [:]
    @State private var suggestions: [String] = []
    @State private var newCommand = ""
    @State private var commandError: String?
    @State private var loaded = false

    private var manager: AICapabilityManager { app.tools.capabilities }

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.aiCapabilities.title)
        } content: {
            SettingsForm {
                cliSection
                directoriesSection
                skillsSection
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
                HStack(spacing: 12) {
                    Image(mingCute: "terminal")
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                        Text(cli.command)
                            .font(.system(size: 13.5, design: .monospaced))
                        Text(paths[cli.command] ?? NSLocalizedString("未找到", comment: ""))
                            .font(.system(size: SettingsMetrics.rowSubtitleSize))
                            .foregroundStyle(paths[cli.command] == nil ? ThemeColor.kTextNegative : ThemeColor.kTextSubtlest)
                            .fileNameLineLimit(1)
                            .help(paths[cli.command] ?? "")
                    }
                    Spacer(minLength: 12)
                    SettingsChoice(selection: policyBinding(cli.command), options: policyOptions)
                        .fixedSize()
                    SettingsIconButton(systemImage: "trash") { removeCLI(cli.command) }
                        .settingsTrailingIcon()
                        .help(NSLocalizedString("删除", comment: ""))
                        .accessibilityLabel(NSLocalizedString("删除", comment: "") + " " + cli.command)
                }
            }
            HStack(spacing: 12) {
                SettingsInputField(NSLocalizedString("命令名称", comment: ""), text: $newCommand, prompt: Text(verbatim: "lark-cli"))
                    .font(.system(size: 13.5, design: .monospaced))
                    .onSubmit { addCLI(newCommand) }
                SettingsButton(NSLocalizedString("添加", comment: ""), systemImage: "plus") { addCLI(newCommand) }
                    .disabled(newCommand.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let commandError {
                Text(commandError)
                    .font(.system(size: SettingsMetrics.errorTextSize))
                    .foregroundStyle(ThemeColor.kTextNegative)
            }
            if !suggestions.isEmpty {
                HStack(spacing: 8) {
                    Text(NSLocalizedString("本机已安装", comment: ""))
                        .font(.system(size: SettingsMetrics.rowSubtitleSize))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                    ForEach(suggestions, id: \.self) { command in
                        SettingsButton(command, systemImage: "plus") { addCLI(command) }
                    }
                    Spacer(minLength: 0)
                }
            }
        } header: {
            Text(NSLocalizedString("命令行工具", comment: ""))
        } footer: {
            Text(NSLocalizedString("AI 按参数数组直接运行这些程序，不经过 shell。只有确定不会修改数据的工具才适合始终直接运行", comment: ""))
                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                .foregroundStyle(ThemeColor.kTextSubtle)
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

    private func addCLI(_ raw: String) {
        let command = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }
        guard AICapabilityManager.isValidCommandName(command) else {
            commandError = NSLocalizedString("命令名称只能包含字母、数字和 . _ + -", comment: "")
            return
        }
        guard !settings.clis.contains(where: { $0.command == command }) else {
            commandError = NSLocalizedString("这个命令已经添加", comment: "")
            return
        }
        guard AICapabilityManager.resolve(command) != nil else {
            commandError = String(format: NSLocalizedString("没有在本机找到 %@", comment: ""), command)
            return
        }
        commandError = nil
        newCommand = ""
        settings.clis.append(AuthorizedCLI(command: command))
        save()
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
        } footer: {
            Text(NSLocalizedString("对话里只放技能名称和用途，AI 需要时才读取完整内容", comment: ""))
                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                .foregroundStyle(ThemeColor.kTextSubtle)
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
        Task {
            await manager.update(snapshot)
            await refreshDerived()
        }
    }

    private func reload() async {
        settings = await manager.settings()
        await refreshDerived()
        loaded = true
    }

    private func refreshDerived() async {
        let snapshot = settings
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
        skills = found
        paths = resolved.0
        suggestions = resolved.1
    }
}

import AppKit
import SwiftUI
import Contracts
import Memory
import Theme
import ToolService

/// Subpages other windows can reveal directly, such as the chat header menu.
enum AgentSettingsDeepLink: Hashable {
    case soul, memory
}

private enum AgentSettingsRoute: Hashable {
    case soul(initialContent: String)
    case memory(initialContent: String)
    case memoryTopics(initialTopics: [LoadedMemoryTopic])

    private var kind: Int {
        switch self {
        case .soul: 0
        case .memory: 1
        case .memoryTopics: 2
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.kind == rhs.kind
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
    }
}

struct AgentSettingsView: View {
    @Bindable var app: AppModel
    @State private var path: [AgentSettingsRoute] = []
    @State private var soulDateText = ""
    @State private var memoryDateText = ""
    @State private var topicsDateText = ""
    @State private var topicCount = 0

    private func openSoul() {
        guard path.isEmpty else { return }
        try? app.memory.ensureSoulExists(
            style: app.settings.agentPromptStyle.rawValue,
            customInstructions: app.settings.agentCustomInstructions
        )
        path.append(.soul(initialContent: app.memory.readSoul()))
    }

    private func openMemory() {
        guard path.isEmpty else { return }
        try? app.memory.ensureExists()
        path.append(.memory(initialContent: app.memory.read()))
    }

    private func openTopics() {
        guard path.isEmpty else { return }
        try? app.memory.ensureExists()
        let loaded = app.memory.topicFiles().map { file in
            LoadedMemoryTopic(file: file, content: app.memory.read(file))
        }
        path.append(.memoryTopics(initialTopics: loaded))
    }

    private func consumePendingRoute() {
        guard let route = app.settingsRouter.pendingAgentRoute,
              app.settingsRouter.selectedTab == .agent else { return }
        app.settingsRouter.pendingAgentRoute = nil
        path.removeAll()
        switch route {
        case .soul: openSoul()
        case .memory: openMemory()
        }
    }

    private func popTop() {
        guard !path.isEmpty else { return }
        path.removeLast()
    }

    var body: some View {
        SettingsSubpageStack(path: $path) {
            rootView
        } detail: { activeRoute in
            switch activeRoute {
            case .soul(let initialContent):
                SoulEditorSubpage(app: app, initialContent: initialContent) {
                    popTop()
                }
            case .memory(let initialContent):
                MemoryManagerSubpage(app: app, initialContent: initialContent) {
                    popTop()
                }
            case .memoryTopics(let initialTopics):
                MemoryTopicsSubpage(app: app, initialTopics: initialTopics) {
                    popTop()
                }
            }
        }
        .onAppear {
            refreshCardMetadata()
            consumePendingRoute()
        }
        .onChange(of: app.settingsRouter.selectedTab) { _, _ in
            path.removeAll()
            consumePendingRoute()
        }
        .onChange(of: app.settingsRouter.highlightNonce) { _, _ in
            if app.settingsRouter.selectedTab == .agent { path.removeAll() }
        }
        .onChange(of: app.settingsRouter.pendingAgentRoute) { _, _ in consumePendingRoute() }
        .task(id: path.isEmpty) {
            guard path.isEmpty, !soulDateText.isEmpty else { return }
            do {
                try await Task.sleep(for: .milliseconds(240))
            } catch {
                return
            }
            guard path.isEmpty else { return }
            refreshCardMetadata()
        }
    }

    private var rootView: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.agent.title)
        } content: {
            SettingsForm {
            AgentIdentityCardsRow(
                soulDateText: soulDateText,
                memoryDateText: memoryDateText,
                topicsDateText: topicsDateText,
                memoryPaused: app.settings.memoryExtractionPaused,
                topicCount: topicCount,
                isActivePage: path.isEmpty,
                onOpenSoul: openSoul,
                onOpenMemory: openMemory,
                onOpenTopics: openTopics
            )
        } content: {
            Section {
                GlobalShortcutRow(app: app, slot: .agent)
                AgentReplyNotificationRow(app: app)
                    .settingsHighlightTarget("agent-reply-notifications", router: app.settingsRouter)
            }
            AgentPersonalizationSection(app: app)

            Section(NSLocalizedString("执行权限", comment: "")) {
                LabeledContent(NSLocalizedString("访问权限", comment: "")) {
                    SettingsChoice(selection: Binding(
                        get: { app.settings.approvalMode ?? .autoReview },
                        set: { app.settings.approvalMode = $0 }
                    ), options: [
                        (.autoReview, NSLocalizedString("自动审批", comment: "")),
                        (.fullAccess, NSLocalizedString("完全访问权限", comment: ""))
                    ]).fixedSize()
                }
                .settingsHighlightTarget("agent-data-control", router: app.settingsRouter)
            }

            Section(NSLocalizedString("数据控制", comment: "")) {
                Toggle(NSLocalizedString("开启记忆", comment: ""), isOn: Binding(
                    get: { !app.settings.memoryExtractionPaused },
                    set: { app.settings.memoryExtractionPaused = !$0 }
                ))
                .settingsHighlightTarget("agent-memory-enabled", router: app.settingsRouter)
                LabeledContent(NSLocalizedString("保留时间", comment: "")) {
                    HStack(spacing: 12) {
                        SettingsChoice(selection: $app.settings.conversationRetention, options: [
                            (.sevenDays, NSLocalizedString("7 天", comment: "")),
                            (.thirtyDays, NSLocalizedString("30 天", comment: "")),
                            (.ninetyDays, NSLocalizedString("90 天", comment: "")),
                            (.forever, NSLocalizedString("永久", comment: ""))
                        ]).fixedSize()
                        SettingsButton(NSLocalizedString("清空对话历史", comment: ""), role: .destructive,
                                       isLoading: app.isCleaningConversationHistory) {
                            Task {
                                switch await app.clearConversationHistory() {
                                case .cancelled:
                                    break
                                case .cleared:
                                    app.settingsToast.showSuccess(NSLocalizedString("已清空对话历史", comment: ""))
                                case .failed(let message):
                                    app.settingsToast.showError(message)
                                }
                            }
                        }
                        .disabled(!app.activeConversationIDs.isEmpty)
                    }
                }

                LabeledContent(NSLocalizedString("生成文件目录", comment: "")) {
                    let folderURL = app.settings.resolvedGeneratedFilesDirectory
                    SettingsFilePicker(
                        value: (folderURL.path as NSString).abbreviatingWithTildeInPath,
                        helpText: folderURL.path,
                        valueColor: .kTextSubtle,
                        emptyButtonTitle: NSLocalizedString("更换…", comment: ""),
                        showsChooseButton: false,
                        moreMenuItems: generatedFilesDirectoryMenuItems(for: folderURL),
                        onChoose: { chooseGeneratedFilesDirectory(initial: folderURL) }
                    )
                }
            }
            }
        }
    }

    private func refreshCardMetadata() {
        let soulDate = fileModificationDate(app.memory.soulURL)
        let nextSoulDate = soulDate.map(Self.formatCardDate) ?? Self.formatCardDate(Date())
        if soulDateText != nextSoulDate { soulDateText = nextSoulDate }

        let indexDate = fileModificationDate(app.memory.indexURL)
        let nextMemoryDate = indexDate.map(Self.formatCardDate) ?? Self.formatCardDate(Date())
        if memoryDateText != nextMemoryDate { memoryDateText = nextMemoryDate }

        let topics = app.memory.topicFiles()
        if topicCount != topics.count { topicCount = topics.count }
        var latestTopicDate: Date?
        for file in topics {
            if let date = fileModificationDate(app.memory.root.appendingPathComponent(file)) {
                if latestTopicDate == nil || date > latestTopicDate! {
                    latestTopicDate = date
                }
            }
        }
        let nextTopicsDate = (latestTopicDate ?? indexDate).map(Self.formatCardDate) ?? Self.formatCardDate(Date())
        if topicsDateText != nextTopicsDate { topicsDateText = nextTopicsDate }
    }

    private func fileModificationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private static let cardDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM.dd.yy"
        return formatter
    }()

    private static func formatCardDate(_ date: Date) -> String {
        cardDateFormatter.string(from: date)
    }

    private func generatedFilesDirectoryMenuItems(for folderURL: URL) -> [SettingsMoreMenuItem] {
        var items: [SettingsMoreMenuItem] = [
            .action(NSLocalizedString("更换…", comment: ""), icon: "folder.open") {
                chooseGeneratedFilesDirectory(initial: folderURL)
            },
            .action(NSLocalizedString("在访达中打开目录", comment: ""),
                    actionIcon: .application(bundleID: "com.apple.finder", fallback: "folder")) {
                GeneratedFileService.openOutputDirectory(folderURL)
            }
        ]
        if app.settings.hasCustomGeneratedFilesDirectory {
            items.append(.action(NSLocalizedString("恢复默认", comment: ""), icon: "arrow.counterclockwise") {
                app.settings.generatedFilesDirectory = nil
                app.settingsToast.showSuccess(NSLocalizedString("已恢复默认", comment: ""))
            })
        }
        return items
    }

    private func chooseGeneratedFilesDirectory(initial folderURL: URL) {
        Task { @MainActor in
            guard let chosen = await GeneratedFileService.chooseOutputDirectory(initial: folderURL) else { return }
            let next: String? = chosen.standardizedFileURL.path == FileCreateTool.defaultOutputDirectory.standardizedFileURL.path
                ? nil : chosen.path
            if app.settings.generatedFilesDirectory != next {
                app.settings.generatedFilesDirectory = next
                app.settingsToast.showSuccess(NSLocalizedString("已保存", comment: ""))
            }
        }
    }
}

private struct AgentReplyNotificationRow: View {
    @Bindable var app: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var permission: PermissionState?
    @State private var requesting = false

    var body: some View {
        LabeledContent(NSLocalizedString("AI 回复完成时通知我", comment: "")) {
            HStack(spacing: 12) {
                if permission == .denied || permission == .restricted {
                    SettingsButton(NSLocalizedString("打开系统设置", comment: "")) {
                        do { try SystemPermissions.openSettings(.notifications) }
                        catch { app.settingsToast.showError(error.localizedDescription) }
                    }
                } else if permission == .notDetermined && app.settings.agentReplyNotifications == true {
                    // A restored preference does not grant permission on this Mac.
                    SettingsButton(NSLocalizedString("请求授权", comment: "")) { setEnabled(true) }
                        .disabled(requesting)
                }
                Toggle(NSLocalizedString("AI 回复完成时通知我", comment: ""), isOn: Binding(
                    get: { app.settings.agentReplyNotifications == true },
                    set: setEnabled
                ))
                .labelsHidden().toggleStyle(.settingsSwitch(showsLabel: false))
                .disabled(requesting)
            }
            .fixedSize()
        }
        .task(id: scenePhase) {
            guard !requesting else { return }
            let status = await SystemPermissions.state(.notifications)
            guard !Task.isCancelled, !requesting else { return }
            permission = status
        }
    }

    private func setEnabled(_ enabled: Bool) {
        guard enabled else {
            app.settings.agentReplyNotifications = false
            return
        }
        requesting = true
        Task { @MainActor in
            defer { requesting = false }
            do {
                let status = try await SystemPermissions.request(.notifications)
                permission = status
                app.settings.agentReplyNotifications = status == .authorized
                if status != .authorized {
                    app.settingsToast.showError(NSLocalizedString(status.rawValue, comment: ""))
                }
            } catch {
                app.settingsToast.showError(error.localizedDescription)
            }
        }
    }
}

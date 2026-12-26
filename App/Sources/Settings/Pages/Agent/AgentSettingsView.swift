import AppKit
import SwiftUI
import Contracts
import LocalStore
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
            app.refreshMemoryMaintenanceHealth()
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
        SettingsPageScaffold(tab: .agent) {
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

            Section(NSLocalizedString("语音", comment: "")) {
                GlobalShortcutRow(app: app, slot: .voiceInput)
                if app.preferences.voiceInputEnabled {
                    VoiceGlowPicker(selection: $app.preferences.voiceGlowStyle)
                    VoicePermissionRows(toast: app.settingsToast)
                }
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
                if shouldShowMemoryHealthRow {
                    AgentMemoryHealthRow(app: app, health: app.memoryMaintenanceHealth)
                }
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
                    SettingsOutputDirectoryPicker(
                        directory: app.settings.resolvedGeneratedFilesDirectory,
                        canReset: app.settings.hasCustomGeneratedFilesDirectory,
                        onChoose: chooseGeneratedFilesDirectory
                    ) {
                        app.settings.generatedFilesDirectory = nil
                        app.settingsToast.showSuccess(NSLocalizedString("已恢复默认", comment: ""))
                    }
                }
            }
            }
        }
    }

    private var shouldShowMemoryHealthRow: Bool {
        guard !app.settings.memoryExtractionPaused,
              app.settings.enabledSources.contains(.memory) else {
            return false
        }
        let health = app.memoryMaintenanceHealth
        return health.lastReason != .healthy
            || health.consecutiveFailures > 0
            || health.pendingQueueCount >= 10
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

private struct AgentMemoryHealthRow: View {
    @Bindable var app: AppModel
    let health: MemoryMaintenanceHealth

    private var badge: (title: String, tone: SettingsStatusBadge.Tone) {
        switch health.lastReason {
        case .keychainInteractionBlocked, .missingModelConfig:
            return (NSLocalizedString("已受阻", comment: ""), .warning)
        case .requestFailed:
            return (NSLocalizedString("请求失败", comment: ""), .negative)
        case .healthy:
            if health.consecutiveFailures > 0 {
                return (NSLocalizedString("请求失败", comment: ""), .negative)
            }
            return (NSLocalizedString("待整理积压", comment: ""), .warning)
        }
    }

    private var detailText: String {
        switch health.lastReason {
        case .keychainInteractionBlocked:
            return NSLocalizedString("后台静默读取模型密钥受限，记忆整理暂时无法自动运行", comment: "")
        case .missingModelConfig:
            return NSLocalizedString("未配置有效模型，记忆整理已暂停", comment: "")
        case .requestFailed:
            return String(
                format: NSLocalizedString("后台记忆整理连续失败 %d 次，请检查模型配置或网络", comment: ""),
                max(1, health.consecutiveFailures)
            )
        case .healthy:
            if health.consecutiveFailures > 0 {
                return String(
                    format: NSLocalizedString("后台记忆整理连续失败 %d 次，请检查模型配置或网络", comment: ""),
                    health.consecutiveFailures
                )
            }
            return String(
                format: NSLocalizedString("当前有 %d 段对话等待后台整理", comment: ""),
                health.pendingQueueCount
            )
        }
    }

    var body: some View {
        let status = badge
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                HStack(spacing: 8) {
                    Text(NSLocalizedString("记忆维护状态", comment: ""))
                        .font(.system(size: SettingsMetrics.rowTitleSize))
                        .foregroundStyle(ThemeColor.kText)
                    SettingsStatusBadge(title: status.title, tone: status.tone)
                }
                Text(detailText)
                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            HStack(spacing: SettingsMetrics.rowSpacing) {
                SettingsButton(
                    NSLocalizedString("立即重试", comment: ""),
                    isLoading: app.isRunningMemoryMaintenance
                ) {
                    app.retryMemoryMaintenanceNow()
                }
                SettingsButton(NSLocalizedString("查看模型设置", comment: "")) {
                    app.openSettings(.model)
                }
            }
            .fixedSize()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent-memory-health-row")
    }
}

private struct AgentReplyNotificationRow: View {
    @Bindable var app: AppModel
    @State private var permission: PermissionState?
    @State private var requesting = false

    var body: some View {
        let title = L10n.text("AI 回复完成时通知我")
        HStack(spacing: 0) {
            PermissionSettingsLabel(title: title, state: permission)
            Spacer(minLength: 8)
            HStack(spacing: SettingsMetrics.rowSpacing) {
                if permission == .denied || permission == .restricted {
                    SettingsButton(L10n.text("去授权")) {
                        do { try SystemPermissions.openSettings(.notifications) }
                        catch { app.settingsToast.showError(error.localizedDescription) }
                    }
                } else if permission == .notDetermined && app.settings.agentReplyNotifications == true {
                    // A restored preference does not grant permission on this Mac.
                    SettingsButton(L10n.text("去授权")) { setEnabled(true) }
                        .disabled(requesting)
                }
                Toggle(title, isOn: Binding(
                    get: { app.settings.agentReplyNotifications == true },
                    set: setEnabled
                ))
                .labelsHidden().toggleStyle(.settingsSwitch(showsLabel: false))
                .disabled(requesting)
            }
            .fixedSize()
        }
        .onPermissionRefresh(poll: false) {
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

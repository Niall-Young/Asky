import AppKit
import SwiftUI
import Contracts
import Memory
import Theme
import ToolService

// MARK: - Agent Settings Root & Multi-Level Navigation

private struct LoadedMemoryTopic: Identifiable, Hashable {
    let file: String
    let content: String
    var id: String { file }
}

/// Subpages other windows can reveal directly, such as the chat header menu.
enum AgentSettingsDeepLink: Hashable {
    case soul, memory, quickActions
}

private enum AgentSettingsRoute: Hashable {
    case soul(initialContent: String)
    case memory(initialContent: String)
    case memoryTopics(initialTopics: [LoadedMemoryTopic])
    case quickActions

    private var kind: Int {
        switch self {
        case .soul: 0
        case .memory: 1
        case .memoryTopics: 2
        case .quickActions: 3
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
        case .quickActions:
            path.append(.quickActions)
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
            case .quickActions:
                AIQuickActionsSettingsSubpage(app: app) {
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
            AgentPersonalizationSection(app: app)

            Section(NSLocalizedString("快捷能力", comment: "")) {
                let enabledCount = AIQuickActionCatalog.enabledActions(
                    customActions: app.preferences.aiQuickActionsCustomActions,
                    disabledBuiltInIDs: app.preferences.aiQuickActionsDisabledBuiltInIDs
                ).count
                SettingsNavigationRow(
                    NSLocalizedString("AI 快捷动作", comment: ""),
                    subtitle: NSLocalizedString("管理全局选中文本快捷键、内置与自定义快捷动作", comment: ""),
                    value: String(format: NSLocalizedString("已启用 %d 项", comment: ""), enabledCount)
                ) {
                    path.append(.quickActions)
                }
                .accessibilityIdentifier("agent-ai-quick-actions-entry")
            }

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
            }

            Section(NSLocalizedString("数据控制", comment: "")) {
                Toggle(NSLocalizedString("开启记忆", comment: ""), isOn: Binding(
                    get: { !app.settings.memoryExtractionPaused },
                    set: { app.settings.memoryExtractionPaused = !$0 }
                ))
                LabeledContent(NSLocalizedString("保留时间", comment: "")) {
                    HStack(spacing: 12) {
                        SettingsChoice(selection: $app.settings.conversationRetention, options: [
                            (.sevenDays, NSLocalizedString("7 天", comment: "")),
                            (.thirtyDays, NSLocalizedString("30 天", comment: "")),
                            (.ninetyDays, NSLocalizedString("90 天", comment: "")),
                            (.forever, NSLocalizedString("永久", comment: ""))
                        ]).fixedSize()
                        SettingsButton(NSLocalizedString("清空对话历史", comment: ""), role: .destructive) {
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
                        .disabled(app.isCleaningConversationHistory || !app.activeConversationIDs.isEmpty)
                        if app.isCleaningConversationHistory {
                            ProgressView().controlSize(.small)
                        }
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
            .action(NSLocalizedString("更换…", comment: "")) {
                chooseGeneratedFilesDirectory(initial: folderURL)
            },
            .action(NSLocalizedString("在访达中打开目录", comment: "")) {
                GeneratedFileService.openOutputDirectory(folderURL)
            }
        ]
        if app.settings.hasCustomGeneratedFilesDirectory {
            items.append(.action(NSLocalizedString("恢复默认", comment: "")) {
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

// MARK: - Muse-Style Soul, Memory & Topic Gradient Cards

private struct AgentIdentityCardsRow: View {
    let soulDateText: String
    let memoryDateText: String
    let topicsDateText: String
    let memoryPaused: Bool
    let topicCount: Int
    let isActivePage: Bool
    let onOpenSoul: () -> Void
    let onOpenMemory: () -> Void
    let onOpenTopics: () -> Void

    private var memorySubtitle: String {
        if memoryPaused {
            return NSLocalizedString("已暂停记录", comment: "")
        }
        return NSLocalizedString("长期记忆索引", comment: "")
    }

    private var topicsSubtitle: String {
        if topicCount > 0 {
            return String(format: NSLocalizedString("已归档 %d 份主题", comment: ""), topicCount)
        }
        return NSLocalizedString("按主题自动归档", comment: "")
    }

    var body: some View {
        HStack(spacing: 14) {
            AgentIdentityCard(
                title: NSLocalizedString("人设", comment: ""),
                subtitle: NSLocalizedString("性格与原则", comment: ""),
                dateText: soulDateText,
                style: .soul,
                isActivePage: isActivePage,
                accessibilityID: "agent-card-soul",
                action: onOpenSoul
            )
            AgentIdentityCard(
                title: NSLocalizedString("记忆", comment: ""),
                subtitle: memorySubtitle,
                dateText: memoryDateText,
                style: .memory,
                isActivePage: isActivePage,
                accessibilityID: "agent-card-memory",
                action: onOpenMemory
            )
            AgentIdentityCard(
                title: NSLocalizedString("主题记忆", comment: ""),
                subtitle: topicsSubtitle,
                dateText: topicsDateText,
                style: .topics,
                isActivePage: isActivePage,
                accessibilityID: "agent-card-topics",
                action: onOpenTopics
            )
        }
    }
}

private enum AgentIdentityCardStyle {
    case soul
    case memory
    case topics

    var shaderVariant: Float {
        switch self {
        case .soul: 0
        case .memory: 1
        case .topics: 2
        }
    }

    var fallbackBaseColors: [Color] {
        switch self {
        case .soul:
            [
                Color(.sRGB, red: 0.495, green: 0.092, blue: 0.162, opacity: 1),
                Color(.sRGB, red: 0.325, green: 0.056, blue: 0.106, opacity: 1)
            ]
        case .memory:
            [
                Color(.sRGB, red: 0.162, green: 0.268, blue: 0.615, opacity: 1),
                Color(.sRGB, red: 0.092, green: 0.162, blue: 0.415, opacity: 1)
            ]
        case .topics:
            [
                Color(.sRGB, red: 0.360, green: 0.168, blue: 0.600, opacity: 1),
                Color(.sRGB, red: 0.218, green: 0.094, blue: 0.390, opacity: 1)
            ]
        }
    }
}

/// Frame-rate-independent hover & shader timeline driver that sleeps completely at rest.
@Observable
@MainActor
private final class AgentCardShaderDriver {
    var isHovered = false
    var hoverIntensity: Float = 0
    var elapsedTime: Float = 0
    var smoothPointer: CGPoint = CGPoint(x: 0.72, y: 0.56)
    var isActive = false

    private var targetPointer: CGPoint = CGPoint(x: 0.72, y: 0.56)
    private var lastFrameDate: Date?

    func suspend() {
        isHovered = false
        isActive = false
        lastFrameDate = nil
    }

    func resetAfterReturn() {
        guard !isHovered else { return }
        if hoverIntensity != 0 {
            hoverIntensity = 0
        }
        isActive = false
        lastFrameDate = nil
    }

    func handleHover(phase: HoverPhase, size: CGSize) {
        switch phase {
        case .active(let location):
            let w = max(size.width, 1)
            let h = max(size.height, 1)
            let normalized = CGPoint(
                x: min(max(location.x / w, 0), 1),
                y: min(max(location.y / h, 0), 1)
            )
            if !isHovered {
                isHovered = true
                smoothPointer = normalized
                lastFrameDate = nil
            }
            targetPointer = normalized
            isActive = true
        case .ended:
            isHovered = false
            if hoverIntensity > 0.002 {
                isActive = true
            }
        }
    }

    func step(at date: Date, reduceMotion: Bool) {
        let dt: Float
        if let last = lastFrameDate {
            dt = Float(min(max(date.timeIntervalSince(last), 0), 0.05))
        } else {
            dt = 1.0 / 60.0
        }
        lastFrameDate = date

        let target: Float = isHovered ? 1.0 : 0.0
        let tau: Float = isHovered ? 0.16 : 0.20
        let blend = 1.0 - exp(-dt / tau)
        hoverIntensity += (target - hoverIntensity) * blend

        if !reduceMotion {
            elapsedTime += dt * (0.35 + 0.65 * hoverIntensity)
        }

        let ptrBlend = CGFloat(1.0 - exp(-dt / 0.12))
        smoothPointer.x += (targetPointer.x - smoothPointer.x) * ptrBlend
        smoothPointer.y += (targetPointer.y - smoothPointer.y) * ptrBlend

        if !isHovered && hoverIntensity < 0.002 {
            hoverIntensity = 0
            lastFrameDate = nil
            isActive = false
        }
    }
}

private struct AgentIdentityCard: View {
    let title: String
    let subtitle: String
    let dateText: String
    let style: AgentIdentityCardStyle
    let isActivePage: Bool
    let accessibilityID: String
    let action: () -> Void

    @State private var driver = AgentCardShaderDriver()
    @State private var cardSize: CGSize = CGSize(width: 280, height: 176)
    @State private var hoverEnabled = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            driver.suspend()
            action()
        } label: {
            ZStack {
                cardBackdrop

                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.96))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Text(subtitle)
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.68))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 20)

                    HStack(alignment: .center) {
                        Text(dateText)
                            .font(.system(size: 13.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.74))
                        Spacer(minLength: 8)
                        Image(systemName: "heart.fill")
                            .font(.system(size: 17, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.46 + Double(driver.hoverIntensity) * 0.22))
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 176)
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { cardSize = proxy.size }
                        .onChange(of: proxy.size) { _, newSize in cardSize = newSize }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity((scheme == .dark ? 0.20 : 0.28) + Double(driver.hoverIntensity) * 0.14),
                                Color.white.opacity((scheme == .dark ? 0.06 : 0.10) + Double(driver.hoverIntensity) * 0.06)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.pressless)
        .onContinuousHover(coordinateSpace: .local) { phase in
            guard isActivePage, hoverEnabled else { return }
            driver.handleHover(phase: phase, size: cardSize)
        }
        .onChange(of: isActivePage) { _, active in
            if !active {
                hoverEnabled = false
                driver.suspend()
            }
        }
        .task(id: isActivePage) {
            if isActivePage {
                guard !hoverEnabled else { return }
                if !reduceMotion {
                    do {
                        try await Task.sleep(for: .milliseconds(240))
                    } catch {
                        return
                    }
                }
                guard isActivePage else { return }
                driver.resetAfterReturn()
                hoverEnabled = true
            } else {
                if !reduceMotion {
                    do {
                        try await Task.sleep(for: .milliseconds(240))
                    } catch {
                        return
                    }
                }
                guard !isActivePage else { return }
                driver.resetAfterReturn()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(accessibilityID)
    }

    @ViewBuilder
    private var cardBackdrop: some View {
        TimelineView(.animation(paused: !driver.isActive)) { context in
            shaderSurface
                .onChange(of: context.date) { _, newDate in
                    driver.step(at: newDate, reduceMotion: reduceMotion)
                }
        }
    }

    @ViewBuilder
    private var shaderSurface: some View {
        ZStack {
            LinearGradient(
                colors: style.fallbackBaseColors,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            AgentCardMetalSurface(
                time: driver.elapsedTime,
                hoverIntensity: driver.hoverIntensity,
                pointer: driver.smoothPointer,
                variant: style.shaderVariant
            )
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Clean Single-Surface Markdown Document Card

private struct SettingsMarkdownDocumentCard: View {
    var fileName: String? = nil
    @Binding var draft: String
    let placeholder: String
    let accessibilityLabel: String
    let accessibilityIdentifier: String
    var minEditorHeight: CGFloat = 240
    var footer: String? = nil
    var onRevealInFinder: (() -> Void)? = nil
    var trailingDestructiveTitle: String? = nil
    var onTrailingDestructive: (() -> Void)? = nil
    var onFocusLost: (() -> Void)? = nil

    @State private var editorFocused = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let fileName, !fileName.isEmpty {
                Text(fileName)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .fileNameLineLimit(1)
                    .help(fileName)
                    .padding(.horizontal, 4)
            }

            SettingsMultilineTextEditor(
                text: $draft,
                isFocused: $editorFocused,
                placeholder: placeholder,
                accessibilityLabel: accessibilityLabel,
                accessibilityIdentifier: accessibilityIdentifier,
                minHeight: minEditorHeight
            )
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                SolidWindowPalette.cardBackground(scheme),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                if editorFocused {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(SettingsPalette.focusBorder(scheme, contrast: contrast), lineWidth: 1)
                        .allowsHitTesting(false)
                } else if contrast == .increased {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(SolidWindowPalette.cardBorder(scheme, contrast: contrast), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }

            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(.system(size: 14))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .lineSpacing(2)
                    .padding(.horizontal, 4)
            }

            if onRevealInFinder != nil || (trailingDestructiveTitle != nil && onTrailingDestructive != nil) {
                HStack(spacing: 12) {
                    if let onRevealInFinder {
                        SettingsButton(NSLocalizedString("在访达中显示", comment: ""), action: onRevealInFinder)
                    }
                    Spacer(minLength: 12)
                    if let title = trailingDestructiveTitle, let onTrailingDestructive {
                        SettingsButton(title, role: .destructive, action: onTrailingDestructive)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.top, 12)
            }
        }
        .onChange(of: editorFocused) { wasFocused, isFocused in
            if wasFocused && !isFocused {
                onFocusLost?()
            }
        }
    }
}

// MARK: - Sub-Page: Soul (SOUL.md) Editor

private struct SoulEditorSubpage: View {
    @Bindable var app: AppModel
    let onBack: () -> Void

    @State private var draft: String
    @State private var savedContent: String
    @State private var confirmingReset = false

    init(app: AppModel, initialContent: String, onBack: @escaping () -> Void) {
        self.app = app
        self.onBack = onBack
        _draft = State(initialValue: initialContent)
        _savedContent = State(initialValue: initialContent)
    }

    var body: some View {
        SettingsPageScaffold {
            SettingsSubpageHeader(
                title: MarkdownMemoryFolder.soulName,
                onBack: {
                    flushSaveIfNeeded()
                    onBack()
                }
            )
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    SettingsMarkdownDocumentCard(
                        draft: $draft,
                        placeholder: NSLocalizedString("编写 Asky 的性格与长期原则…", comment: ""),
                        accessibilityLabel: NSLocalizedString("灵魂设定（SOUL.md）", comment: ""),
                        accessibilityIdentifier: "soulMarkdownEditor",
                        minEditorHeight: 280,
                        onRevealInFinder: {
                            flushSaveIfNeeded()
                            try? app.memory.ensureSoulExists(
                                style: app.settings.agentPromptStyle.rawValue,
                                customInstructions: app.settings.agentCustomInstructions
                            )
                            ToolService.revealInFinder(app.memory.soulURL)
                        },
                        trailingDestructiveTitle: NSLocalizedString("恢复默认人设模板", comment: ""),
                        onTrailingDestructive: {
                            confirmingReset = true
                        },
                        onFocusLost: {
                            flushSaveIfNeeded()
                        }
                    )
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .padding(.top, SettingsPageLayout.headerHeight - 2)
            }
        }
        .task(id: draft) {
            guard draft != savedContent else { return }
            do {
                try await Task.sleep(for: .milliseconds(400))
                saveSoul()
            } catch { }
        }
        .onDisappear {
            flushSaveIfNeeded()
        }
        .appDialog(
            NSLocalizedString("恢复默认人设模板？", comment: ""),
            isPresented: $confirmingReset,
            message: NSLocalizedString("当前的 SOUL.md 内容将被替换为默认模板", comment: ""),
            buttons: [NSLocalizedString("恢复默认", comment: ""), NSLocalizedString("取消", comment: "")],
            destructive: true
        ) { response in
            if response == 0 {
                resetToDefault()
            }
        }
    }

    private func flushSaveIfNeeded() {
        guard draft != savedContent else { return }
        saveSoul()
    }

    private func saveSoul() {
        do {
            try app.memory.writeSoul(draft)
            savedContent = draft
        } catch {
            app.settingsToast.showError(error.localizedDescription)
        }
    }

    private func resetToDefault() {
        let template = MarkdownMemoryFolder.defaultSoulTemplate(
            style: app.settings.agentPromptStyle.rawValue,
            customInstructions: app.settings.agentCustomInstructions
        )
        do {
            try app.memory.writeSoul(template)
            let reloaded = app.memory.readSoul()
            savedContent = reloaded
            draft = reloaded
            app.settingsToast.showSuccess(NSLocalizedString("已恢复默认", comment: ""))
        } catch {
            app.settingsToast.showError(error.localizedDescription)
        }
    }
}

// MARK: - Sub-Page: Memory (MEMORY.md) Manager

private struct MemoryManagerSubpage: View {
    @Bindable var app: AppModel
    let onBack: () -> Void

    @State private var indexDraft: String
    @State private var savedIndex: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    init(app: AppModel, initialContent: String, onBack: @escaping () -> Void) {
        self.app = app
        self.onBack = onBack
        _indexDraft = State(initialValue: initialContent)
        _savedIndex = State(initialValue: initialContent)
    }

    var body: some View {
        SettingsPageScaffold {
            SettingsSubpageHeader(
                title: MarkdownMemoryFolder.indexName,
                onBack: {
                    flushSaveIfNeeded()
                    onBack()
                }
            )
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 24) {
                        Text(NSLocalizedString("开启记忆", comment: ""))
                            .font(.system(size: 14))
                            .foregroundStyle(ThemeColor.kText)
                        Spacer(minLength: 24)
                        Toggle(NSLocalizedString("开启记忆", comment: ""), isOn: Binding(
                            get: { !app.settings.memoryExtractionPaused },
                            set: { app.settings.memoryExtractionPaused = !$0 }
                        ))
                        .labelsHidden()
                        .toggleStyle(.settingsSwitch(showsLabel: false))
                        .fixedSize()
                    }
                    .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(
                        SolidWindowPalette.cardBackground(scheme),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay {
                        if contrast == .increased {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(SolidWindowPalette.cardBorder(scheme, contrast: contrast), lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                    }

                    SettingsMarkdownDocumentCard(
                        draft: $indexDraft,
                        placeholder: NSLocalizedString("记忆索引内容…", comment: ""),
                        accessibilityLabel: NSLocalizedString("记忆索引（MEMORY.md）", comment: ""),
                        accessibilityIdentifier: "memoryIndexEditor",
                        minEditorHeight: 260,
                        onRevealInFinder: {
                            flushSaveIfNeeded()
                            try? app.memory.ensureExists()
                            ToolService.revealInFinder(app.memory.indexURL)
                        },
                        onFocusLost: {
                            flushSaveIfNeeded()
                        }
                    )
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .padding(.top, SettingsPageLayout.headerHeight - 2)
            }
        }
        .task(id: indexDraft) {
            guard indexDraft != savedIndex else { return }
            do {
                try await Task.sleep(for: .milliseconds(400))
                saveIndex()
            } catch { }
        }
        .onDisappear {
            flushSaveIfNeeded()
        }
    }

    private func flushSaveIfNeeded() {
        guard indexDraft != savedIndex else { return }
        saveIndex()
    }

    private func saveIndex() {
        do {
            try app.memory.replaceFile(MarkdownMemoryFolder.indexName, content: indexDraft)
            savedIndex = indexDraft
        } catch {
            app.settingsToast.showError(error.localizedDescription)
        }
    }
}

// MARK: - Sub-Page: Topic Memory Files (Inline 2nd-Level View)

private struct MemoryTopicsSubpage: View {
    @Bindable var app: AppModel
    let onBack: () -> Void

    @State private var topics: [LoadedMemoryTopic]
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    init(app: AppModel, initialTopics: [LoadedMemoryTopic], onBack: @escaping () -> Void) {
        self.app = app
        self.onBack = onBack
        _topics = State(initialValue: initialTopics)
    }

    private var headerTitle: String {
        topics.count == 1 ? topics[0].file : NSLocalizedString("主题记忆", comment: "")
    }

    var body: some View {
        SettingsPageScaffold {
            SettingsSubpageHeader(
                title: headerTitle,
                onBack: onBack
            )
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if topics.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(NSLocalizedString("暂无主题记忆", comment: ""))
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(ThemeColor.kText)
                                Text(NSLocalizedString("对话中提到的项目、偏好与背景信息会自动按主题归档到这里", comment: ""))
                                    .font(.system(size: 14))
                                    .foregroundStyle(ThemeColor.kTextSubtlest)
                                    .lineSpacing(2)
                            }
                            SettingsButton(NSLocalizedString("在访达中打开目录", comment: "")) {
                                try? app.memory.ensureExists()
                                ToolService.revealInFinder(app.memory.root)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(
                            SolidWindowPalette.cardBackground(scheme),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay {
                            if contrast == .increased {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(SolidWindowPalette.cardBorder(scheme, contrast: contrast), lineWidth: 1)
                                    .allowsHitTesting(false)
                            }
                        }
                    } else {
                        ForEach(topics) { topic in
                            MemoryTopicDocumentCard(
                                app: app,
                                file: topic.file,
                                showFileName: topics.count > 1,
                                initialContent: topic.content,
                                minEditorHeight: topics.count == 1 ? 260 : 180,
                                onMetadataChanged: { reloadTopics() }
                            )
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .padding(.top, SettingsPageLayout.headerHeight - 2)
            }
        }
    }

    private func reloadTopics() {
        try? app.memory.ensureExists()
        topics = app.memory.topicFiles().map { file in
            LoadedMemoryTopic(file: file, content: app.memory.read(file))
        }
    }
}

private struct MemoryTopicDocumentCard: View {
    @Bindable var app: AppModel
    let file: String
    let showFileName: Bool
    let minEditorHeight: CGFloat
    let onMetadataChanged: () -> Void

    @State private var draft: String
    @State private var savedContent: String
    @State private var savedDiskContent: String
    @State private var deleted = false
    @State private var confirmingDelete = false

    init(
        app: AppModel,
        file: String,
        showFileName: Bool,
        initialContent: String,
        minEditorHeight: CGFloat,
        onMetadataChanged: @escaping () -> Void
    ) {
        self.app = app
        self.file = file
        self.showFileName = showFileName
        self.minEditorHeight = minEditorHeight
        self.onMetadataChanged = onMetadataChanged
        _draft = State(initialValue: initialContent)
        _savedContent = State(initialValue: initialContent)
        _savedDiskContent = State(initialValue: initialContent)
    }

    var body: some View {
        SettingsMarkdownDocumentCard(
            fileName: showFileName ? file : nil,
            draft: $draft,
            placeholder: NSLocalizedString("主题记忆内容…", comment: ""),
            accessibilityLabel: file,
            accessibilityIdentifier: "memoryTopicEditor-\(file)",
            minEditorHeight: minEditorHeight,
            onRevealInFinder: {
                flushSaveIfNeeded()
                ToolService.revealInFinder(app.memory.root.appendingPathComponent(file))
            },
            trailingDestructiveTitle: NSLocalizedString("删除", comment: ""),
            onTrailingDestructive: {
                confirmingDelete = true
            },
            onFocusLost: {
                flushSaveIfNeeded()
            }
        )
        .task(id: draft) {
            guard !deleted, draft != savedContent else { return }
            do {
                try await Task.sleep(for: .milliseconds(400))
                saveTopic()
            } catch { }
        }
        .onDisappear {
            flushSaveIfNeeded()
        }
        .appDialog(
            NSLocalizedString("删除主题记忆？", comment: ""),
            isPresented: $confirmingDelete,
            message: String(format: NSLocalizedString("删除后将移除 %@，并在备份文件夹中保留副本", comment: ""), file),
            buttons: [NSLocalizedString("删除", comment: ""), NSLocalizedString("取消", comment: "")],
            destructive: true
        ) { response in
            if response == 0 {
                deleteTopic()
            }
        }
    }

    private func flushSaveIfNeeded() {
        guard !deleted, draft != savedContent else { return }
        saveTopic()
    }

    private func saveTopic() {
        do {
            try app.memory.replaceFile(file, content: draft)
            savedContent = draft
            savedDiskContent = app.memory.read(file)
        } catch {
            app.settingsToast.showError(error.localizedDescription)
        }
    }

    private func deleteTopic() {
        do {
            flushSaveIfNeeded()
            try app.memory.deleteTopicFile(file, ifMatching: savedDiskContent)
            deleted = true
            onMetadataChanged()
            app.settingsToast.showSuccess(NSLocalizedString("已删除", comment: ""))
        } catch {
            app.settingsToast.showError(error.localizedDescription)
        }
    }
}

// MARK: - Personalization Section (Preserves Prompt Style & Custom Instructions)

private struct AgentPersonalizationSection: View {
    @Bindable var app: AppModel
    @State private var draft = ""
    @State private var loadedDraft = false
    @State private var editorFocused = false
    @State private var saved = false
    @State private var copiedLegacy = false
    @Environment(\.colorScheme) private var scheme

    private var savedInstructions: String {
        app.settings.agentPromptConfiguration.normalizedCustomInstructions ?? ""
    }

    private var normalizedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasUnsavedChanges: Bool {
        loadedDraft && normalizedDraft != savedInstructions
    }

    private var canClear: Bool {
        !draft.isEmpty || app.settings.hasCustomAgentInstructions
    }

    var body: some View {
        Section(NSLocalizedString("个性化", comment: "")) {
            LabeledContent(NSLocalizedString("回复风格", comment: "")) {
                SettingsChoice(selection: $app.settings.agentPromptStyle, options: [
                    (.friendly, NSLocalizedString("亲和", comment: "")),
                    (.rigorous, NSLocalizedString("严谨", comment: ""))
                ]).fixedSize()
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(NSLocalizedString("自定义提示词", comment: ""))
                SettingsMultilineTextEditor(
                    text: $draft,
                    isFocused: $editorFocused,
                    placeholder: NSLocalizedString("例如：叫我 Alex；技术问题优先给 Swift 示例；回答尽量简短", comment: ""),
                    accessibilityLabel: NSLocalizedString("自定义提示词", comment: ""),
                    accessibilityIdentifier: "agentCustomInstructionsEditor",
                    minHeight: 96
                )
                .fixedSize(horizontal: false, vertical: true)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .settingsInputChrome(scheme: scheme, focused: editorFocused, cornerRadius: 12)
                HStack(spacing: 12) {
                    if hasUnsavedChanges {
                        Text(NSLocalizedString("有未保存的更改", comment: ""))
                            .font(.system(size: 14))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    }
                    Spacer()
                    if canClear {
                        SettingsButton(NSLocalizedString("清空", comment: "")) {
                            clear()
                        }
                    }
                    if hasUnsavedChanges {
                        SettingsButton(NSLocalizedString("取消", comment: "")) {
                            draft = savedInstructions
                            saved = false
                        }
                    }
                    SettingsButton(NSLocalizedString("保存", comment: ""), isComplete: saved) {
                        save()
                    }
                    .disabled(!hasUnsavedChanges || saved)
                    .accessibilityLabel(saved ? NSLocalizedString("已保存", comment: "") : NSLocalizedString("保存", comment: ""))
                }
            }
            .onAppear {
                if !loadedDraft {
                    draft = savedInstructions
                    loadedDraft = true
                }
            }
            .onChange(of: app.settings.agentCustomInstructions) { _, _ in
                if !editorFocused {
                    draft = savedInstructions
                    loadedDraft = true
                }
            }
            .onChange(of: draft) { _, _ in
                if saved && hasUnsavedChanges { saved = false }
            }
            .task(id: saved) {
                guard saved else { return }
                do { try await Task.sleep(for: .milliseconds(1500)); saved = false }
                catch { }
            }
            if let legacyPrompt = app.settings.preservedLegacySystemPrompt {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(NSLocalizedString("旧版系统提示词", comment: ""))
                        Text(NSLocalizedString("已保留升级前保存的文本，不会自动生效。可按需复制部分内容到上方自定义提示词", comment: ""))
                            .font(.system(size: 14))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                    }
                    ScrollView {
                        Text(legacyPrompt)
                            .font(.system(size: 14))
                            .foregroundStyle(ThemeColor.kText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .accessibilityIdentifier("legacyAgentSystemPromptText")
                    }
                    .frame(minHeight: 44, maxHeight: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .settingsInputChrome(scheme: scheme, focused: false, cornerRadius: 12)
                    HStack(spacing: 12) {
                        Spacer()
                        SettingsButton(NSLocalizedString("移除旧文本", comment: "")) {
                            app.settings.agentSystemPrompt = nil
                            copiedLegacy = false
                            app.settingsToast.showSuccess(NSLocalizedString("已移除", comment: ""))
                        }
                        SettingsButton(NSLocalizedString("复制旧文本", comment: ""), isComplete: copiedLegacy) {
                            if ClipboardAccess.copyText(legacyPrompt) {
                                copiedLegacy = true
                                app.settingsToast.showSuccess(NSLocalizedString("已复制", comment: ""))
                            }
                        }
                        .accessibilityLabel(copiedLegacy ? NSLocalizedString("已复制", comment: "") : NSLocalizedString("复制旧文本", comment: ""))
                    }
                }
                .task(id: copiedLegacy) {
                    guard copiedLegacy else { return }
                    do { try await Task.sleep(for: .milliseconds(1500)); copiedLegacy = false }
                    catch { }
                }
            }
        }
    }

    private func save() {
        guard hasUnsavedChanges else { return }
        let normalized = normalizedDraft
        app.settings.agentCustomInstructions = normalized.isEmpty ? nil : normalized
        draft = normalized
        saved = true
        app.settingsToast.showSuccess(NSLocalizedString("已保存", comment: ""))
    }

    private func clear() {
        draft = ""
        loadedDraft = true
        app.settings.agentCustomInstructions = nil
        saved = false
        app.settingsToast.showSuccess(NSLocalizedString("已清空", comment: ""))
    }
}

import AppKit
import SwiftUI
import Contracts
import Memory
import Theme
import ToolService

// MARK: - Agent Settings Root & Multi-Level Navigation

private enum AgentSettingsRoute: Equatable {
    case soul
    case memory
    case memoryTopic(String)
}

struct AgentSettingsView: View {
    @Bindable var app: AppModel
    @State private var route: AgentSettingsRoute?
    @State private var soulDateText = ""
    @State private var memoryDateText = ""
    @State private var topicCount = 0

    var body: some View {
        SettingsSubpageContainer(route: $route) {
            rootView
        } detail: { activeRoute in
            switch activeRoute {
            case .soul:
                SoulEditorSubpage(app: app) {
                    route = nil
                    refreshCardMetadata()
                }
            case .memory:
                MemoryManagerSubpage(
                    app: app,
                    onBack: {
                        route = nil
                        refreshCardMetadata()
                    },
                    onOpenTopic: { file in
                        route = .memoryTopic(file)
                    }
                )
            case .memoryTopic(let file):
                MemoryTopicEditorSubpage(app: app, file: file) {
                    route = .memory
                    refreshCardMetadata()
                }
            }
        }
        .onAppear { refreshCardMetadata() }
        .onChange(of: app.settingsTab) { _, _ in route = nil }
        .onChange(of: route) { _, newValue in
            if newValue == nil { refreshCardMetadata() }
        }
    }

    private var rootView: some View {
        SettingsForm {
            AgentIdentityCardsRow(
                soulDateText: soulDateText,
                memoryDateText: memoryDateText,
                memoryPaused: app.settings.memoryExtractionPaused,
                topicCount: topicCount,
                onOpenSoul: { route = .soul },
                onOpenMemory: { route = .memory }
            )
        } content: {
            AgentPersonalizationSection(app: app)

            Section {
                Toggle(NSLocalizedString("开启记忆", comment: ""), isOn: Binding(
                    get: { !app.settings.memoryExtractionPaused },
                    set: { app.settings.memoryExtractionPaused = !$0 }
                ))
                LabeledContent(NSLocalizedString("保留时间", comment: "")) {
                    SettingsChoice(selection: $app.settings.conversationRetention, options: [
                        (.sevenDays, NSLocalizedString("7 天", comment: "")),
                        (.thirtyDays, NSLocalizedString("30 天", comment: "")),
                        (.ninetyDays, NSLocalizedString("90 天", comment: "")),
                        (.forever, NSLocalizedString("永久", comment: ""))
                    ]).fixedSize()
                }
            } header: {
                Text(NSLocalizedString("数据控制", comment: ""))
            } footer: {
                Text(NSLocalizedString("过期对话会自动清理，但不会影响已保存的人设与长期记忆", comment: ""))
            }

            Section {
                SettingsActionRow(
                    title: NSLocalizedString("清空对话历史", comment: ""),
                    tone: .destructive,
                    isLoading: app.isCleaningConversationHistory
                ) {
                    Task { await app.clearConversationHistory() }
                }
                .disabled(app.isCleaningConversationHistory || !app.activeConversationIDs.isEmpty)

                if let error = app.conversationCleanupError {
                    Text(error).foregroundStyle(ThemeColor.kTextNegative)
                }
            } footer: {
                Text(NSLocalizedString("永久删除本地对话记录，不会影响人设和记忆文件", comment: ""))
            }
        }
    }

    private func refreshCardMetadata() {
        let soulDate = fileModificationDate(app.memory.soulURL)
        soulDateText = soulDate.map(Self.formatCardDate) ?? Self.formatCardDate(Date())

        let topics = app.memory.topicFiles()
        topicCount = topics.count
        var latestMemoryDate = fileModificationDate(app.memory.indexURL)
        for file in topics {
            if let date = fileModificationDate(app.memory.root.appendingPathComponent(file)) {
                if latestMemoryDate == nil || date > latestMemoryDate! {
                    latestMemoryDate = date
                }
            }
        }
        memoryDateText = latestMemoryDate.map(Self.formatCardDate) ?? Self.formatCardDate(Date())
    }

    private func fileModificationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private static func formatCardDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM.dd.yy"
        return formatter.string(from: date)
    }
}

// MARK: - Muse-Style Soul & Memory Gradient Cards

private struct AgentIdentityCardsRow: View {
    let soulDateText: String
    let memoryDateText: String
    let memoryPaused: Bool
    let topicCount: Int
    let onOpenSoul: () -> Void
    let onOpenMemory: () -> Void

    private var memorySubtitle: String {
        if memoryPaused {
            return NSLocalizedString("已暂停记录", comment: "")
        }
        if topicCount > 0 {
            return String(format: NSLocalizedString("已记录 %d 份主题", comment: ""), topicCount)
        }
        return NSLocalizedString("请谨慎访问", comment: "")
    }

    var body: some View {
        HStack(spacing: 16) {
            AgentIdentityCard(
                title: NSLocalizedString("人设", comment: ""),
                subtitle: NSLocalizedString("请谨慎访问", comment: ""),
                dateText: soulDateText,
                style: .soul,
                accessibilityID: "agent-card-soul",
                action: onOpenSoul
            )
            AgentIdentityCard(
                title: NSLocalizedString("记忆", comment: ""),
                subtitle: memorySubtitle,
                dateText: memoryDateText,
                style: .memory,
                accessibilityID: "agent-card-memory",
                action: onOpenMemory
            )
        }
    }
}

private enum AgentIdentityCardStyle {
    case soul
    case memory

    var shadowColor: Color {
        switch self {
        case .soul: Color(.sRGB, red: 0.56, green: 0.08, blue: 0.16, opacity: 0.28)
        case .memory: Color(.sRGB, red: 0.16, green: 0.28, blue: 0.72, opacity: 0.28)
        }
    }
}

private struct AgentIdentityCard: View {
    let title: String
    let subtitle: String
    let dateText: String
    let style: AgentIdentityCardStyle
    let accessibilityID: String
    let action: () -> Void

    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                cardBackdrop
                MuseCardGrainLayer()
                    .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.96))
                        Text(subtitle)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.68))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 20)

                    HStack(alignment: .center) {
                        Text(dateText)
                            .font(.system(size: 15.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.76))
                        Spacer(minLength: 8)
                        Image(systemName: "heart.fill")
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle(Color.white.opacity(hovered ? 0.68 : 0.48))
                            .scaleEffect(hovered && !reduceMotion ? 1.08 : 1.0)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 176)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(
                        Color.white.opacity(hovered ? 0.24 : (scheme == .dark ? 0.12 : 0.18)),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
            .shadow(
                color: style.shadowColor.opacity(hovered ? 0.95 : (scheme == .dark ? 0.45 : 0.6)),
                radius: hovered ? 14 : 8,
                x: 0,
                y: hovered ? 6 : 3
            )
            .scaleEffect(hovered && !reduceMotion ? 1.012 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hovered)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(accessibilityID)
    }

    @ViewBuilder
    private var cardBackdrop: some View {
        switch style {
        case .soul:
            ZStack {
                LinearGradient(
                    colors: [
                        Color(.sRGB, red: 0.46, green: 0.08, blue: 0.14, opacity: 1),
                        Color(.sRGB, red: 0.63, green: 0.12, blue: 0.21, opacity: 1),
                        Color(.sRGB, red: 0.42, green: 0.06, blue: 0.12, opacity: 1)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [
                        Color(.sRGB, red: 0.78, green: 0.16, blue: 0.24, opacity: 0.65),
                        Color(.sRGB, red: 0.78, green: 0.16, blue: 0.24, opacity: 0)
                    ],
                    center: UnitPoint(x: 0.85, y: 0.78),
                    startRadius: 10,
                    endRadius: 190
                )
                RadialGradient(
                    colors: [
                        Color(.sRGB, red: 0.22, green: 0.02, blue: 0.06, opacity: 0.52),
                        Color(.sRGB, red: 0.22, green: 0.02, blue: 0.06, opacity: 0)
                    ],
                    center: UnitPoint(x: 0.35, y: 0.62),
                    startRadius: 8,
                    endRadius: 145
                )
            }
        case .memory:
            ZStack {
                LinearGradient(
                    colors: [
                        Color(.sRGB, red: 0.17, green: 0.32, blue: 0.49, opacity: 1),
                        Color(.sRGB, red: 0.20, green: 0.31, blue: 0.80, opacity: 1),
                        Color(.sRGB, red: 0.25, green: 0.41, blue: 0.66, opacity: 1)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [
                        Color(.sRGB, red: 0.38, green: 0.62, blue: 0.79, opacity: 0.62),
                        Color(.sRGB, red: 0.38, green: 0.62, blue: 0.79, opacity: 0)
                    ],
                    center: UnitPoint(x: 0.68, y: 0.68),
                    startRadius: 12,
                    endRadius: 175
                )
                RadialGradient(
                    colors: [
                        Color(.sRGB, red: 0.18, green: 0.22, blue: 0.78, opacity: 0.72),
                        Color(.sRGB, red: 0.18, green: 0.22, blue: 0.78, opacity: 0)
                    ],
                    center: UnitPoint(x: 0.22, y: 0.82),
                    startRadius: 10,
                    endRadius: 165
                )
            }
        }
    }
}

/// Subtle procedural fine-grain texture overlay cached once for crisp tactile Muse cards.
private struct MuseCardGrainLayer: View {
    @MainActor
    private static let grainImage: CGImage? = {
        let size = 128
        var bytes = [UInt8](repeating: 0, count: size * size)
        var state: UInt64 = 0x5EED_CAFE_1234_5678
        for i in 0..<bytes.count {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            bytes[i] = UInt8(truncatingIfNeeded: state >> 56)
        }
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: size,
            height: size,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: size,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }()

    var body: some View {
        if let cgImage = Self.grainImage {
            Image(decorative: cgImage, scale: 2.0)
                .resizable(resizingMode: .tile)
                .opacity(0.08)
                .blendMode(.overlay)
        }
    }
}

// MARK: - Sub-Page: Soul (SOUL.md) Editor

private struct SoulEditorSubpage: View {
    @Bindable var app: AppModel
    let onBack: () -> Void

    @State private var draft = ""
    @State private var savedContent = ""
    @State private var editorFocused = false
    @State private var saved = false
    @State private var errorMessage: String?
    @State private var confirmingReset = false
    @Environment(\.colorScheme) private var scheme

    private var hasUnsavedChanges: Bool {
        draft != savedContent
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsSubpageHeader(
                parentTitle: NSLocalizedString("智能体", comment: ""),
                title: NSLocalizedString("人设", comment: ""),
                onBack: onBack
            ) {
                SettingsLinkButton(title: NSLocalizedString("在访达中显示", comment: "")) {
                    try? app.memory.ensureSoulExists(
                        style: app.settings.agentPromptStyle.rawValue,
                        customInstructions: app.settings.agentCustomInstructions
                    )
                    ToolService.revealInFinder(app.memory.soulURL)
                }
            }

            SettingsForm {
                Section {
                    SettingsInfoBanner(
                        systemImage: "heart.text.square",
                        title: NSLocalizedString("灵魂设定（SOUL.md）", comment: ""),
                        message: NSLocalizedString("定义 Asky 的性格、沟通风格与长期原则，每次对话都会遵循，后台记忆整理不会改写", comment: "")
                    )
                }

                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        SettingsMultilineTextEditor(
                            text: $draft,
                            isFocused: $editorFocused,
                            placeholder: NSLocalizedString("编写 Asky 的性格与长期原则…", comment: ""),
                            accessibilityLabel: NSLocalizedString("灵魂设定（SOUL.md）", comment: ""),
                            accessibilityIdentifier: "soulMarkdownEditor",
                            minHeight: 240
                        )
                        .fixedSize(horizontal: false, vertical: true)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .settingsInputChrome(scheme: scheme, focused: editorFocused, cornerRadius: 12)

                        HStack(spacing: 12) {
                            Text(statusText)
                                .font(.system(size: 12))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                            Spacer()
                            if hasUnsavedChanges {
                                SettingsButton(NSLocalizedString("取消", comment: "")) {
                                    draft = savedContent
                                    saved = false
                                    errorMessage = nil
                                }
                            }
                            SettingsButton(NSLocalizedString("保存", comment: ""), isComplete: saved) {
                                saveSoul()
                            }
                            .disabled(!hasUnsavedChanges || saved)
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.system(size: 12))
                                .foregroundStyle(ThemeColor.kTextNegative)
                        }
                    }
                } header: {
                    Text(NSLocalizedString("编辑 SOUL.md", comment: ""))
                } footer: {
                    Text(String(format: NSLocalizedString("单次对话最多读取前 %d 个字符", comment: ""), MarkdownMemoryFolder.maxSoulCharacters))
                }

                Section {
                    SettingsActionRow(
                        title: NSLocalizedString("恢复默认人设模板", comment: ""),
                        tone: .destructive
                    ) {
                        confirmingReset = true
                    }
                } footer: {
                    Text(NSLocalizedString("将 SOUL.md 重置为当前回复风格对应的默认模板，原有内容会被覆盖", comment: ""))
                }
            }
        }
        .onAppear { loadSoul() }
        .onChange(of: draft) { _, _ in
            if saved && hasUnsavedChanges { saved = false }
        }
        .task(id: saved) {
            guard saved else { return }
            do { try await Task.sleep(for: .milliseconds(1500)); saved = false }
            catch { }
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

    private var statusText: String {
        if hasUnsavedChanges {
            return NSLocalizedString("有未保存的更改", comment: "")
        }
        return String(format: NSLocalizedString("已保存 · %d 字", comment: ""), draft.count)
    }

    private func loadSoul() {
        try? app.memory.ensureSoulExists(
            style: app.settings.agentPromptStyle.rawValue,
            customInstructions: app.settings.agentCustomInstructions
        )
        let text = app.memory.readSoul()
        savedContent = text
        draft = text
    }

    private func saveSoul() {
        errorMessage = nil
        do {
            try app.memory.writeSoul(draft)
            let reloaded = app.memory.readSoul()
            savedContent = reloaded
            draft = reloaded
            saved = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func resetToDefault() {
        errorMessage = nil
        let template = MarkdownMemoryFolder.defaultSoulTemplate(
            style: app.settings.agentPromptStyle.rawValue,
            customInstructions: app.settings.agentCustomInstructions
        )
        do {
            try app.memory.writeSoul(template)
            let reloaded = app.memory.readSoul()
            savedContent = reloaded
            draft = reloaded
            saved = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Sub-Page: Memory (MEMORY.md & Topic Files) Manager

private struct MemoryManagerSubpage: View {
    @Bindable var app: AppModel
    let onBack: () -> Void
    let onOpenTopic: (String) -> Void

    @State private var indexDraft = ""
    @State private var savedIndex = ""
    @State private var topics: [MarkdownMemoryFolder.TopicMetadata] = []
    @State private var editorFocused = false
    @State private var saved = false
    @State private var errorMessage: String?
    @Environment(\.colorScheme) private var scheme

    private var hasUnsavedChanges: Bool {
        indexDraft != savedIndex
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsSubpageHeader(
                parentTitle: NSLocalizedString("智能体", comment: ""),
                title: NSLocalizedString("记忆", comment: ""),
                onBack: onBack
            ) {
                SettingsLinkButton(title: NSLocalizedString("在访达中显示", comment: "")) {
                    try? app.memory.ensureExists()
                    ToolService.revealInFinder(app.memory.indexURL)
                }
            }

            SettingsForm {
                Section {
                    Toggle(NSLocalizedString("开启记忆", comment: ""), isOn: Binding(
                        get: { !app.settings.memoryExtractionPaused },
                        set: { app.settings.memoryExtractionPaused = !$0 }
                    ))
                } footer: {
                    Text(NSLocalizedString("开启后，Asky 会在对话中自动提炼并维护长期有用的个人信息与偏好", comment: ""))
                }

                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        SettingsMultilineTextEditor(
                            text: $indexDraft,
                            isFocused: $editorFocused,
                            placeholder: NSLocalizedString("记忆索引内容…", comment: ""),
                            accessibilityLabel: NSLocalizedString("记忆索引（MEMORY.md）", comment: ""),
                            accessibilityIdentifier: "memoryIndexEditor",
                            minHeight: 180
                        )
                        .fixedSize(horizontal: false, vertical: true)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .settingsInputChrome(scheme: scheme, focused: editorFocused, cornerRadius: 12)

                        HStack(spacing: 12) {
                            Text(hasUnsavedChanges
                                 ? NSLocalizedString("有未保存的更改", comment: "")
                                 : String(format: NSLocalizedString("已保存 · %d 字", comment: ""), indexDraft.count))
                                .font(.system(size: 12))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                            Spacer()
                            if hasUnsavedChanges {
                                SettingsButton(NSLocalizedString("取消", comment: "")) {
                                    indexDraft = savedIndex
                                    saved = false
                                    errorMessage = nil
                                }
                            }
                            SettingsButton(NSLocalizedString("保存", comment: ""), isComplete: saved) {
                                saveIndex()
                            }
                            .disabled(!hasUnsavedChanges || saved)
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.system(size: 12))
                                .foregroundStyle(ThemeColor.kTextNegative)
                        }
                    }
                } header: {
                    Text(NSLocalizedString("记忆索引（MEMORY.md）", comment: ""))
                } footer: {
                    Text(NSLocalizedString("每次对话都会读取此索引，保持简短效果更好", comment: ""))
                }

                Section {
                    if topics.isEmpty {
                        Text(NSLocalizedString("暂无主题记忆文件", comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    } else {
                        ForEach(topics, id: \.file) { topic in
                            SettingsNavigationRow(
                                topic.file,
                                subtitle: topic.description.isEmpty ? nil : topic.description,
                                value: topic.updatedAt
                            ) {
                                onOpenTopic(topic.file)
                            } leading: {
                                Image(systemName: "doc.text")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(ThemeColor.kTextSubtle)
                                    .frame(width: 24, height: 24)
                            }
                        }
                    }
                } header: {
                    Text(NSLocalizedString("主题记忆文件", comment: ""))
                } footer: {
                    Text(NSLocalizedString("按需读取的主题详情文件，点击可查看、编辑或删除", comment: ""))
                }
            }
        }
        .onAppear { reload() }
        .onChange(of: indexDraft) { _, _ in
            if saved && hasUnsavedChanges { saved = false }
        }
        .task(id: saved) {
            guard saved else { return }
            do { try await Task.sleep(for: .milliseconds(1500)); saved = false }
            catch { }
        }
    }

    private func reload() {
        try? app.memory.ensureExists()
        let content = app.memory.read()
        savedIndex = content
        indexDraft = content
        topics = app.memory.topicFiles().map { app.memory.topicMetadata($0) }
    }

    private func saveIndex() {
        errorMessage = nil
        do {
            try app.memory.replaceFile(MarkdownMemoryFolder.indexName, content: indexDraft)
            let reloaded = app.memory.read()
            savedIndex = reloaded
            indexDraft = reloaded
            saved = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Sub-Page: Individual Memory Topic Editor

private struct MemoryTopicEditorSubpage: View {
    @Bindable var app: AppModel
    let file: String
    let onBack: () -> Void

    @State private var draft = ""
    @State private var savedContent = ""
    @State private var editorFocused = false
    @State private var saved = false
    @State private var errorMessage: String?
    @State private var confirmingDelete = false
    @Environment(\.colorScheme) private var scheme

    private var hasUnsavedChanges: Bool {
        draft != savedContent
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsSubpageHeader(
                parentTitle: NSLocalizedString("记忆", comment: ""),
                title: file,
                onBack: onBack
            ) {
                SettingsLinkButton(title: NSLocalizedString("在访达中显示", comment: "")) {
                    ToolService.revealInFinder(app.memory.root.appendingPathComponent(file))
                }
            }

            SettingsForm {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        SettingsMultilineTextEditor(
                            text: $draft,
                            isFocused: $editorFocused,
                            placeholder: NSLocalizedString("主题记忆内容…", comment: ""),
                            accessibilityLabel: file,
                            accessibilityIdentifier: "memoryTopicEditor",
                            minHeight: 240
                        )
                        .fixedSize(horizontal: false, vertical: true)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .settingsInputChrome(scheme: scheme, focused: editorFocused, cornerRadius: 12)

                        HStack(spacing: 12) {
                            Text(hasUnsavedChanges
                                 ? NSLocalizedString("有未保存的更改", comment: "")
                                 : String(format: NSLocalizedString("已保存 · %d 字", comment: ""), draft.count))
                                .font(.system(size: 12))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                            Spacer()
                            if hasUnsavedChanges {
                                SettingsButton(NSLocalizedString("取消", comment: "")) {
                                    draft = savedContent
                                    saved = false
                                    errorMessage = nil
                                }
                            }
                            SettingsButton(NSLocalizedString("保存", comment: ""), isComplete: saved) {
                                saveTopic()
                            }
                            .disabled(!hasUnsavedChanges || saved)
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.system(size: 12))
                                .foregroundStyle(ThemeColor.kTextNegative)
                        }
                    }
                } header: {
                    Text(NSLocalizedString("编辑主题文件", comment: ""))
                }

                Section {
                    SettingsActionRow(
                        title: NSLocalizedString("删除此主题文件", comment: ""),
                        tone: .destructive
                    ) {
                        confirmingDelete = true
                    }
                } footer: {
                    Text(NSLocalizedString("删除后将移除该主题记忆文件，并在记忆目录的备份文件夹中保留一份副本", comment: ""))
                }
            }
        }
        .onAppear {
            let content = app.memory.read(file)
            savedContent = content
            draft = content
        }
        .onChange(of: draft) { _, _ in
            if saved && hasUnsavedChanges { saved = false }
        }
        .task(id: saved) {
            guard saved else { return }
            do { try await Task.sleep(for: .milliseconds(1500)); saved = false }
            catch { }
        }
        .appDialog(
            NSLocalizedString("删除主题记忆文件？", comment: ""),
            isPresented: $confirmingDelete,
            message: file,
            buttons: [NSLocalizedString("删除", comment: ""), NSLocalizedString("取消", comment: "")],
            destructive: true
        ) { response in
            if response == 0 {
                deleteTopic()
            }
        }
    }

    private func saveTopic() {
        errorMessage = nil
        do {
            try app.memory.replaceFile(file, content: draft)
            let reloaded = app.memory.read(file)
            savedContent = reloaded
            draft = reloaded
            saved = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteTopic() {
        errorMessage = nil
        do {
            try app.memory.deleteTopicFile(file, ifMatching: savedContent)
            onBack()
        } catch {
            errorMessage = error.localizedDescription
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

    private var styleDescription: String {
        switch app.settings.agentPromptStyle {
        case .friendly:
            NSLocalizedString("自然轻松，像靠谱的朋友一样直接聊天", comment: "")
        case .rigorous:
            NSLocalizedString("客观克制、条理清晰，注重事实与逻辑", comment: "")
        }
    }

    private var statusText: String {
        if hasUnsavedChanges { return NSLocalizedString("有未保存的更改", comment: "") }
        if app.settings.hasCustomAgentInstructions { return NSLocalizedString("已保存自定义提示词", comment: "") }
        return NSLocalizedString("可选，留空仅使用所选风格", comment: "")
    }

    var body: some View {
        Section(NSLocalizedString("个性化", comment: "")) {
            LabeledContent {
                SettingsChoice(selection: $app.settings.agentPromptStyle, options: [
                    (.friendly, NSLocalizedString("亲和", comment: "")),
                    (.rigorous, NSLocalizedString("严谨", comment: ""))
                ]).fixedSize()
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("回复风格", comment: ""))
                    Text(styleDescription)
                        .font(.system(size: 12.5))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("自定义提示词", comment: ""))
                    Text(NSLocalizedString("补充称呼、回答偏好或背景信息，叠加在所选风格之上", comment: ""))
                        .font(.system(size: 12.5))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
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
                    Text(statusText)
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeColor.kTextSubtle)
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
                            .font(.system(size: 12.5))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    }
                    ScrollView {
                        Text(legacyPrompt)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.primary)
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
                        Text(NSLocalizedString("修改其他设置不会丢失此文本", comment: ""))
                            .font(.system(size: 12))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                        Spacer()
                        SettingsButton(NSLocalizedString("移除旧文本", comment: "")) {
                            app.settings.agentSystemPrompt = nil
                            copiedLegacy = false
                        }
                        SettingsButton(NSLocalizedString("复制旧文本", comment: ""), isComplete: copiedLegacy) {
                            if ClipboardAccess.copyText(legacyPrompt) {
                                copiedLegacy = true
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
    }

    private func clear() {
        draft = ""
        loadedDraft = true
        app.settings.agentCustomInstructions = nil
        saved = false
    }
}

import AppKit
import SwiftUI
import MarkdownUI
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
                HStack(spacing: 12) {
                    SettingsButton(NSLocalizedString("清空对话历史", comment: ""), role: .destructive) {
                        Task { await app.clearConversationHistory() }
                    }
                    .disabled(app.isCleaningConversationHistory || !app.activeConversationIDs.isEmpty)
                    if app.isCleaningConversationHistory {
                        ProgressView().controlSize(.small)
                    }
                    Spacer()
                }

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

    var shaderVariant: Float {
        switch self {
        case .soul: 0
        case .memory: 1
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
        }
    }

    var glowShadowColor: Color {
        switch self {
        case .soul: Color(.sRGB, red: 0.85, green: 0.18, blue: 0.28, opacity: 1)
        case .memory: Color(.sRGB, red: 0.22, green: 0.44, blue: 0.95, opacity: 1)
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

private struct AgentIdentityCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.986 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

private struct AgentIdentityCard: View {
    let title: String
    let subtitle: String
    let dateText: String
    let style: AgentIdentityCardStyle
    let accessibilityID: String
    let action: () -> Void

    @State private var driver = AgentCardShaderDriver()
    @State private var cardSize: CGSize = CGSize(width: 280, height: 176)
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                cardBackdrop

                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title)
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.96))
                        Text(subtitle)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.64))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 20)

                    HStack(alignment: .center) {
                        Text(dateText)
                            .font(.system(size: 14.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.74))
                        Spacer(minLength: 8)
                        Image(systemName: "heart.fill")
                            .font(.system(size: 18, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.46 + Double(driver.hoverIntensity) * 0.22))
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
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
            .shadow(
                color: style.glowShadowColor.opacity(
                    (scheme == .dark ? 0.16 : 0.20) + Double(driver.hoverIntensity) * (scheme == .dark ? 0.30 : 0.24)
                ),
                radius: 8 + CGFloat(driver.hoverIntensity) * 10,
                x: 0,
                y: 3 + CGFloat(driver.hoverIntensity) * 3
            )
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(AgentIdentityCardButtonStyle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            driver.handleHover(phase: phase, size: cardSize)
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
    let fileName: String
    @Binding var draft: String
    let savedContent: String
    let placeholder: String
    let accessibilityLabel: String
    let accessibilityIdentifier: String
    var minEditorHeight: CGFloat = 240
    let saved: Bool
    let errorMessage: String?
    var footer: String? = nil
    let onCancel: () -> Void
    let onSave: () -> Void

    @State private var isEditing = false
    @State private var editorFocused = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var hasUnsavedChanges: Bool {
        draft != savedContent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(fileName)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                Text("·")
                    .font(.system(size: 12.5))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                Text(hasUnsavedChanges
                     ? NSLocalizedString("有未保存的更改", comment: "")
                     : String(format: NSLocalizedString("已保存 · %d 字", comment: ""), draft.count))
                    .font(.system(size: 12))
                    .foregroundStyle(hasUnsavedChanges ? ThemeColor.kText : ThemeColor.kTextSubtlest)

                Spacer(minLength: 12)

                if isEditing {
                    SettingsButton(NSLocalizedString("取消", comment: "")) {
                        onCancel()
                        isEditing = false
                    }
                    SettingsButton(NSLocalizedString("保存", comment: ""), isComplete: saved) {
                        onSave()
                        isEditing = false
                    }
                    .disabled(!hasUnsavedChanges || saved)
                } else {
                    SettingsButton(NSLocalizedString("编辑", comment: "")) {
                        isEditing = true
                    }
                }
            }
            .padding(.horizontal, 4)

            Group {
                if isEditing {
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
                } else {
                    Group {
                        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(placeholder)
                                .font(.system(size: 13.5))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                                .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
                        } else {
                            Markdown(draft)
                                .markdownTheme(.gitHub)
                                .markdownTextStyle {
                                    ForegroundColor(ThemeColor.kText.color(for: scheme))
                                    FontSize(13.5)
                                }
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 20)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        isEditing = true
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                SolidWindowPalette.cardBackground(scheme),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isEditing && editorFocused
                            ? Color.accentColor.opacity(0.65)
                            : SolidWindowPalette.cardBorder(scheme, contrast: contrast),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(ThemeColor.kTextNegative)
                    .padding(.horizontal, 4)
            } else if let footer, !footer.isEmpty {
                Text(footer)
                    .font(.system(size: 12))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .lineSpacing(2)
                    .padding(.horizontal, 4)
            }
        }
    }
}

// MARK: - Sub-Page: Soul (SOUL.md) Editor

private struct SoulEditorSubpage: View {
    @Bindable var app: AppModel
    let onBack: () -> Void

    @State private var draft = ""
    @State private var savedContent = ""
    @State private var saved = false
    @State private var errorMessage: String?
    @State private var confirmingReset = false

    private var hasUnsavedChanges: Bool {
        draft != savedContent
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsSubpageHeader(
                title: NSLocalizedString("人设", comment: ""),
                onBack: onBack,
                trailingAction: SettingsSubpageTrailingAction(
                    title: NSLocalizedString("在访达中显示", comment: "")
                ) {
                    try? app.memory.ensureSoulExists(
                        style: app.settings.agentPromptStyle.rawValue,
                        customInstructions: app.settings.agentCustomInstructions
                    )
                    ToolService.revealInFinder(app.memory.soulURL)
                }
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    SettingsMarkdownDocumentCard(
                        fileName: "SOUL.md",
                        draft: $draft,
                        savedContent: savedContent,
                        placeholder: NSLocalizedString("编写 Asky 的性格与长期原则…", comment: ""),
                        accessibilityLabel: NSLocalizedString("灵魂设定（SOUL.md）", comment: ""),
                        accessibilityIdentifier: "soulMarkdownEditor",
                        minEditorHeight: 280,
                        saved: saved,
                        errorMessage: errorMessage,
                        footer: NSLocalizedString("定义 Asky 的性格、沟通风格与长期原则，每次对话都会遵循，后台记忆整理不会改写", comment: "") + " · " + String(
                            format: NSLocalizedString("单次对话最多读取前 %d 个字符", comment: ""),
                            MarkdownMemoryFolder.maxSoulCharacters
                        ),
                        onCancel: {
                            draft = savedContent
                            saved = false
                            errorMessage = nil
                        },
                        onSave: { saveSoul() }
                    )

                    HStack {
                        SettingsButton(NSLocalizedString("恢复默认人设模板", comment: ""), role: .destructive) {
                            confirmingReset = true
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 4)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .padding(.top, -2)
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
    @State private var saved = false
    @State private var errorMessage: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var hasUnsavedChanges: Bool {
        indexDraft != savedIndex
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsSubpageHeader(
                title: NSLocalizedString("记忆", comment: ""),
                onBack: onBack,
                trailingAction: SettingsSubpageTrailingAction(
                    title: NSLocalizedString("在访达中显示", comment: "")
                ) {
                    try? app.memory.ensureExists()
                    ToolService.revealInFinder(app.memory.indexURL)
                }
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(NSLocalizedString("开启记忆", comment: ""), isOn: Binding(
                            get: { !app.settings.memoryExtractionPaused },
                            set: { app.settings.memoryExtractionPaused = !$0 }
                        ))
                        .toggleStyle(.switch)
                        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(
                            SolidWindowPalette.cardBackground(scheme),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(SolidWindowPalette.cardBorder(scheme, contrast: contrast), lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                        Text(NSLocalizedString("开启后，Asky 会在对话中自动提炼并维护长期有用的个人信息与偏好", comment: ""))
                            .font(.system(size: 12))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .padding(.horizontal, 4)
                    }

                    SettingsMarkdownDocumentCard(
                        fileName: "MEMORY.md",
                        draft: $indexDraft,
                        savedContent: savedIndex,
                        placeholder: NSLocalizedString("记忆索引内容…", comment: ""),
                        accessibilityLabel: NSLocalizedString("记忆索引（MEMORY.md）", comment: ""),
                        accessibilityIdentifier: "memoryIndexEditor",
                        minEditorHeight: 180,
                        saved: saved,
                        errorMessage: errorMessage,
                        footer: NSLocalizedString("每次对话都会读取此索引，保持简短效果更好", comment: ""),
                        onCancel: {
                            indexDraft = savedIndex
                            saved = false
                            errorMessage = nil
                        },
                        onSave: { saveIndex() }
                    )

                    VStack(alignment: .leading, spacing: 8) {
                        Text(NSLocalizedString("主题记忆文件", comment: ""))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .padding(.leading, 4)

                        VStack(spacing: 0) {
                            if topics.isEmpty {
                                Text(NSLocalizedString("暂无主题记忆文件", comment: ""))
                                    .foregroundStyle(ThemeColor.kTextSubtle)
                                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                            } else {
                                ForEach(Array(topics.enumerated()), id: \.element.file) { index, topic in
                                    if index > 0 {
                                        Rectangle()
                                            .fill(SettingsPalette.separator(scheme))
                                            .frame(height: 1)
                                            .padding(.horizontal, 16)
                                    }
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
                                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                }
                            }
                        }
                        .background(
                            SolidWindowPalette.cardBackground(scheme),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(SolidWindowPalette.cardBorder(scheme, contrast: contrast), lineWidth: 1)
                                .allowsHitTesting(false)
                        }

                        Text(NSLocalizedString("按需读取的主题详情文件，点击可查看、编辑或删除", comment: ""))
                            .font(.system(size: 12))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .padding(.top, -2)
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
    @State private var saved = false
    @State private var errorMessage: String?
    @State private var confirmingDelete = false

    private var hasUnsavedChanges: Bool {
        draft != savedContent
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsSubpageHeader(
                title: file,
                onBack: onBack,
                trailingAction: SettingsSubpageTrailingAction(
                    title: NSLocalizedString("在访达中显示", comment: "")
                ) {
                    ToolService.revealInFinder(app.memory.root.appendingPathComponent(file))
                }
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    SettingsMarkdownDocumentCard(
                        fileName: file,
                        draft: $draft,
                        savedContent: savedContent,
                        placeholder: NSLocalizedString("主题记忆内容…", comment: ""),
                        accessibilityLabel: file,
                        accessibilityIdentifier: "memoryTopicEditor",
                        minEditorHeight: 280,
                        saved: saved,
                        errorMessage: errorMessage,
                        onCancel: {
                            draft = savedContent
                            saved = false
                            errorMessage = nil
                        },
                        onSave: { saveTopic() }
                    )

                    HStack {
                        SettingsButton(NSLocalizedString("删除此主题文件", comment: ""), role: .destructive) {
                            confirmingDelete = true
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 4)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .padding(.top, -2)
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

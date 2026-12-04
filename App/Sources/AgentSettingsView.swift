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
    @State private var hoverStart: Date?
    @State private var phaseOffset: Double = 0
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
                            .foregroundStyle(Color.white.opacity(0.5))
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
                        Color.white.opacity(scheme == .dark ? 0.12 : 0.18),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
            .shadow(
                color: style.shadowColor.opacity(scheme == .dark ? 0.45 : 0.6),
                radius: 8,
                x: 0,
                y: 3
            )
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered in
            if isHovered {
                hoverStart = .now
                hovered = true
            } else {
                if let start = hoverStart {
                    phaseOffset += Date().timeIntervalSince(start)
                }
                hoverStart = nil
                hovered = false
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(accessibilityID)
    }

    @ViewBuilder
    private var cardBackdrop: some View {
        TimelineView(.animation(paused: !hovered || reduceMotion)) { context in
            let t = phaseOffset + (hoverStart.map { max(0, context.date.timeIntervalSince($0)) } ?? 0)
            let dx1 = sin(t * 1.15) * 0.24
            let dy1 = cos(t * 0.85) * 0.20
            let dx2 = cos(t * 0.95) * 0.22
            let dy2 = sin(t * 1.25) * 0.18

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
                            Color(.sRGB, red: 0.86, green: 0.22, blue: 0.30, opacity: 0.72),
                            Color(.sRGB, red: 0.78, green: 0.16, blue: 0.24, opacity: 0)
                        ],
                        center: UnitPoint(x: 0.76 + dx1, y: 0.68 + dy1),
                        startRadius: 10,
                        endRadius: 200
                    )
                    RadialGradient(
                        colors: [
                            Color(.sRGB, red: 0.22, green: 0.02, blue: 0.06, opacity: 0.52),
                            Color(.sRGB, red: 0.22, green: 0.02, blue: 0.06, opacity: 0)
                        ],
                        center: UnitPoint(x: 0.36 + dx2, y: 0.58 + dy2),
                        startRadius: 8,
                        endRadius: 155
                    )
                    RadialGradient(
                        colors: [
                            Color.white.opacity(hovered ? 0.16 : 0.04),
                            Color.white.opacity(0)
                        ],
                        center: UnitPoint(x: 0.5 + dx2 * 1.2, y: 0.35 + dy1),
                        startRadius: 4,
                        endRadius: 160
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
                            Color(.sRGB, red: 0.44, green: 0.68, blue: 0.88, opacity: 0.68),
                            Color(.sRGB, red: 0.38, green: 0.62, blue: 0.79, opacity: 0)
                        ],
                        center: UnitPoint(x: 0.66 + dx1, y: 0.62 + dy1),
                        startRadius: 12,
                        endRadius: 190
                    )
                    RadialGradient(
                        colors: [
                            Color(.sRGB, red: 0.18, green: 0.22, blue: 0.78, opacity: 0.72),
                            Color(.sRGB, red: 0.18, green: 0.22, blue: 0.78, opacity: 0)
                        ],
                        center: UnitPoint(x: 0.28 + dx2, y: 0.74 + dy2),
                        startRadius: 10,
                        endRadius: 170
                    )
                    RadialGradient(
                        colors: [
                            Color.white.opacity(hovered ? 0.16 : 0.04),
                            Color.white.opacity(0)
                        ],
                        center: UnitPoint(x: 0.5 + dx2 * 1.2, y: 0.35 + dy1),
                        startRadius: 4,
                        endRadius: 160
                    )
                }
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

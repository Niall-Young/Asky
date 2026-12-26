import AppKit
import SwiftUI
import Contracts
import Memory
import Theme
import ToolService

struct LoadedMemoryTopic: Identifiable, Hashable {
    let file: String
    let content: String
    var id: String { file }
}

@MainActor
private struct DebouncedMarkdownAutosave: DynamicProperty {
    @Binding var draft: String
    @Binding var saved: String
    var deleted: Binding<Bool> = .constant(false)
    let toast: SettingsToastModel
    let write: (String) throws -> Void

    private var needsSave: Bool {
        !deleted.wrappedValue && draft != saved
    }

    func saveAfterDelay() async {
        guard needsSave else { return }
        do {
            try await Task.sleep(for: .milliseconds(400))
        } catch {
            return
        }
        // A focus change, reset or deletion may have occurred while waiting.
        flush()
    }

    func flush() {
        guard needsSave else { return }
        let text = draft
        do {
            try write(text)
            saved = text
        } catch {
            toast.showError(error.localizedDescription)
        }
    }
}

private struct SettingsMarkdownDocumentCard: View {
    var fileName: String? = nil
    var memoryFile: String? = nil
    var autosave: DebouncedMarkdownAutosave
    let placeholder: String
    let accessibilityLabel: String
    let accessibilityIdentifier: String
    var minEditorHeight: CGFloat = 240
    var footer: String? = nil
    var onRevealInFinder: (() -> Void)? = nil
    var trailingDestructiveTitle: String? = nil
    var onTrailingDestructive: (() -> Void)? = nil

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
            }

            if let memoryFile {
                let counts = MemoryLineKindParser.counts(in: autosave.draft, file: memoryFile)
                if !counts.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(MemoryEntryKind.allCases, id: \.rawValue) { kind in
                            if let count = counts[kind] {
                                SettingsStatusBadge(title: "\(kind.localizedTitle()) \(count)")
                                    .accessibilityHint(Text(kind.isProtectedFromAutoEviction
                                        ? NSLocalizedString("自动整理时保留", comment: "") : ""))
                            }
                        }
                    }
                }
            }
            SettingsMultilineTextEditor(
                text: autosave.$draft,
                isFocused: $editorFocused,
                placeholder: placeholder,
                accessibilityLabel: accessibilityLabel,
                accessibilityIdentifier: accessibilityIdentifier,
                minHeight: minEditorHeight,
                verticalInset: SettingsMetrics.rowVerticalPadding
            )
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsCardSurface()
            .clipShape(RoundedRectangle(cornerRadius: SettingsMetrics.cardCornerRadius, style: .continuous))
            .overlay {
                if editorFocused {
                    RoundedRectangle(cornerRadius: SettingsMetrics.cardCornerRadius, style: .continuous)
                        .strokeBorder(SettingsPalette.focusBorder(scheme, contrast: contrast), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }

            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(.system(size: 14))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .lineSpacing(2)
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
                .padding(.top, 12)
            }
        }
        .task(id: autosave.draft) {
            await autosave.saveAfterDelay()
        }
        .onDisappear { autosave.flush() }
        .onChange(of: editorFocused) { wasFocused, isFocused in
            if wasFocused && !isFocused {
                autosave.flush()
            }
        }
    }
}

// MARK: - Sub-Page: Soul (SOUL.md) Editor

struct SoulEditorSubpage: View {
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
                    autosave.flush()
                    onBack()
                }
            )
        } content: {
            SettingsPageScrollView {
                SettingsMarkdownDocumentCard(
                    autosave: autosave,
                    placeholder: NSLocalizedString("编写 Asky 的性格与长期原则…", comment: ""),
                    accessibilityLabel: NSLocalizedString("灵魂设定（SOUL.md）", comment: ""),
                    accessibilityIdentifier: "soulMarkdownEditor",
                    minEditorHeight: 280,
                    onRevealInFinder: {
                        autosave.flush()
                        try? app.memory.ensureSoulExists(
                            style: app.settings.agentPromptStyle.rawValue,
                            customInstructions: app.settings.agentCustomInstructions
                        )
                        ToolService.revealInFinder(app.memory.soulURL)
                    },
                    trailingDestructiveTitle: NSLocalizedString("恢复默认人设模板", comment: ""),
                    onTrailingDestructive: {
                        confirmingReset = true
                    }
                )
            }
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

    private var autosave: DebouncedMarkdownAutosave {
        DebouncedMarkdownAutosave(draft: $draft, saved: $savedContent, toast: app.settingsToast) {
            try app.memory.writeSoul($0)
            app.cloudSync.notifyLocalChange(.memory)
        }
    }

    private func resetToDefault() {
        let template = MarkdownMemoryFolder.defaultSoulTemplate(
            style: app.settings.agentPromptStyle.rawValue,
            customInstructions: app.settings.agentCustomInstructions
        )
        do {
            try app.memory.writeSoul(template)
            app.cloudSync.notifyLocalChange(.memory)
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

struct MemoryManagerSubpage: View {
    @Bindable var app: AppModel
    let onBack: () -> Void

    @State private var indexDraft: String
    @State private var savedIndex: String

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
                    autosave.flush()
                    onBack()
                }
            )
        } content: {
            SettingsPageScrollView {
                SettingsMarkdownDocumentCard(
                    memoryFile: MarkdownMemoryFolder.indexName,
                    autosave: autosave,
                    placeholder: NSLocalizedString("记忆索引内容…", comment: ""),
                    accessibilityLabel: NSLocalizedString("记忆索引（MEMORY.md）", comment: ""),
                    accessibilityIdentifier: "memoryIndexEditor",
                    minEditorHeight: 260,
                    onRevealInFinder: {
                        autosave.flush()
                        try? app.memory.ensureExists()
                        ToolService.revealInFinder(app.memory.indexURL)
                    }
                )
            }
        }
    }

    private var autosave: DebouncedMarkdownAutosave {
        DebouncedMarkdownAutosave(draft: $indexDraft, saved: $savedIndex, toast: app.settingsToast) {
            try app.memory.replaceFile(MarkdownMemoryFolder.indexName, content: $0)
            app.cloudSync.notifyLocalChange(.memory)
        }
    }
}

// MARK: - Sub-Page: Topic Memory Files (Inline 2nd-Level View)

struct MemoryTopicsSubpage: View {
    @Bindable var app: AppModel
    let onBack: () -> Void

    @State private var topics: [LoadedMemoryTopic]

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
            SettingsPageScrollView {
                if topics.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(NSLocalizedString("暂无主题记忆", comment: ""))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(ThemeColor.kText)
                        SettingsButton(NSLocalizedString("在访达中打开目录", comment: "")) {
                            try? app.memory.ensureExists()
                            ToolService.revealInFinder(app.memory.root)
                        }
                    }
                    .settingsCardRow()
                    .settingsCardSurface()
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
            memoryFile: file,
            autosave: autosave,
            placeholder: NSLocalizedString("主题记忆内容…", comment: ""),
            accessibilityLabel: file,
            accessibilityIdentifier: "memoryTopicEditor-\(file)",
            minEditorHeight: minEditorHeight,
            onRevealInFinder: {
                autosave.flush()
                ToolService.revealInFinder(app.memory.root.appendingPathComponent(file))
            },
            trailingDestructiveTitle: NSLocalizedString("删除", comment: ""),
            onTrailingDestructive: {
                confirmingDelete = true
            }
        )
        .appDialog(
            NSLocalizedString("删除主题记忆？", comment: ""),
            isPresented: $confirmingDelete,
            message: String(format: NSLocalizedString("将移除 %@", comment: ""), file),
            buttons: [NSLocalizedString("删除", comment: ""), NSLocalizedString("取消", comment: "")],
            destructive: true
        ) { response in
            if response == 0 {
                deleteTopic()
            }
        }
    }

    private var autosave: DebouncedMarkdownAutosave {
        DebouncedMarkdownAutosave(draft: $draft, saved: $savedContent, deleted: $deleted, toast: app.settingsToast) {
            try app.memory.replaceFile(file, content: $0)
            savedDiskContent = app.memory.read(file)
            app.cloudSync.notifyLocalChange(.memory)
        }
    }

    private func deleteTopic() {
        do {
            autosave.flush()
            try app.memory.deleteTopicFile(file, ifMatching: savedDiskContent)
            deleted = true
            app.cloudSync.notifyLocalChange(.memory)
            onMetadataChanged()
            app.settingsToast.showSuccess(NSLocalizedString("已删除", comment: ""))
        } catch {
            app.settingsToast.showError(error.localizedDescription)
        }
    }
}

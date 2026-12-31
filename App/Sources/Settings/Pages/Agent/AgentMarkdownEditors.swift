import AppKit
import SwiftUI
import Contracts
import Memory
import ToolService

@MainActor
private struct DebouncedMarkdownAutosave: DynamicProperty {
    @Binding var draft: String
    @Binding var saved: String
    let toast: SettingsToastModel
    let write: (String) throws -> Void

    private var needsSave: Bool {
        draft != saved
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

private struct MarkdownDocumentHeader: View {
    let file: String
    let revealInFinder: () -> Void
    let reset: (() -> Void)?

    var body: some View {
        HStack(spacing: DSSpacing.xs) {
            DSLabel(file).dsTextStyle(.body)
                .fileNameLineLimit(1)
            Spacer(minLength: 8)
            HStack(spacing: DSSpacing.xs) {
                icon("folder", title: NSLocalizedString("在访达中显示", comment: ""), action: revealInFinder)
                if let reset {
                    DSResetButton(action: reset)
                }
            }
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
    }

    private func icon(_ image: String, title: String, action: @escaping () -> Void) -> some View {
        DSButton(title: title, style: .iconOnly, icon: image, action: action)
            .help(title)
            .accessibilityLabel(title + " " + file)
    }
}

private struct MarkdownEditor: View {
    var autosave: DebouncedMarkdownAutosave
    let placeholder: String
    let accessibilityLabel: String
    let accessibilityIdentifier: String

    @State private var editorFocused = false
    @State private var hovered = false

    var body: some View {
        SettingsMultilineTextEditor(
            text: autosave.$draft,
            isFocused: $editorFocused,
            placeholder: placeholder,
            accessibilityLabel: accessibilityLabel,
            accessibilityIdentifier: accessibilityIdentifier,
            scrollsContent: true,
            usesDesignSystemBody: true, verticalInset: DSSpacing.sm
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(DSRadius.shape(DSRadius.md))
        .fieldChrome(focused: editorFocused, hovered: hovered)
        .onHover { hovered = $0 }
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

struct MemoryManagerSubpage: View {
    @Bindable var app: AppModel
    let document: AgentSettingsDeepLink
    let onBack: () -> Void

    var body: some View {
        SettingsPageScaffold(documentation: .memory) {
            SettingsSubpageHeader(title: document == .memory ? L10n.text("记忆") : L10n.text("人设"), onBack: onBack)
        } content: {
            PersonalDocumentEditor(app: app, soul: document == .soul)
                .id(document)
        }
    }
}

private struct PersonalDocumentEditor: View {
    @Bindable var app: AppModel
    let soul: Bool
    @Environment(\.settingsScrollTopInset) private var topInset
    @State private var draft = ""
    @State private var saved = ""
    @State private var disk = ""
    @State private var confirmingReset = false

    private var autosave: DebouncedMarkdownAutosave {
        DebouncedMarkdownAutosave(draft: $draft, saved: $saved, toast: app.settingsToast) { value in
            if soul {
                try app.memory.writeSoul(value, ifMatching: disk)
                disk = app.memory.readSoul()
            } else {
                try app.memory.saveEditedMemory(value, ifMatching: disk)
                disk = app.memory.read()
            }
            app.refreshMemoryDocuments()
            app.cloudSync.notifyLocalChange(.memory)
        }
    }

    private func refresh() {
        guard draft == saved else { return }
        let latest = soul ? app.memory.readSoul() : app.memory.read()
        guard latest != disk else { return }
        disk = latest
        saved = disk
        draft = disk
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            MarkdownDocumentHeader(
                file: soul ? MarkdownMemoryFolder.soulName : MarkdownMemoryFolder.indexName,
                revealInFinder: {
                    autosave.flush()
                    ToolService.revealInFinder(soul ? app.memory.soulURL : app.memory.indexURL)
                },
                reset: soul && draft != MarkdownMemoryFolder.defaultSoulTemplate(
                    style: app.settings.agentPromptStyle.rawValue,
                    customInstructions: MarkdownMemoryFolder.customInstructions(in: draft)
                ) ? { confirmingReset = true } : nil
            )
            MarkdownEditor(
                autosave: autosave,
                placeholder: soul ? L10n.text("编写 Asky 的性格与长期原则…") : L10n.text("长期记忆"),
                accessibilityLabel: soul ? L10n.text("灵魂设定（SOUL.md）") : L10n.text("长期记忆"),
                accessibilityIdentifier: soul ? "soulMarkdownEditor" : "memoryIndexEditor"
            )
        }
        .padding(.horizontal, SettingsMetrics.contentHorizontalPadding)
        .padding(.top, topInset + SettingsMetrics.contentTopSpacing)
        .padding(.bottom, SettingsMetrics.contentBottomSpacing)
        .onAppear { refresh() }
        .onChange(of: app.memoryRevision) { _, _ in refresh() }
        .appDialog(
            NSLocalizedString("恢复默认人设模板？", comment: ""),
            isPresented: $confirmingReset,
            message: NSLocalizedString("当前的 SOUL.md 内容将被替换为默认模板", comment: ""),
            risk: .destructive,
            buttons: [NSLocalizedString("恢复默认", comment: ""), NSLocalizedString("取消", comment: "")]
        ) { response in
            guard response == 0 else { return }
            draft = MarkdownMemoryFolder.defaultSoulTemplate(
                style: app.settings.agentPromptStyle.rawValue,
                customInstructions: MarkdownMemoryFolder.customInstructions(in: draft)
            )
            autosave.flush()
            if saved == draft { app.settingsToast.showSuccess(NSLocalizedString("已恢复默认", comment: "")) }
        }
    }
}

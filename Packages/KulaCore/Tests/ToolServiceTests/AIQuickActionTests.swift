import AppKit
import Foundation
import Testing
@testable import ToolService

@Suite
struct AIQuickActionCatalogTests {
    @Test func builtInCatalogContainsRequiredActions() {
        let ids = Set(AIQuickActionCatalog.builtIn.map(\.id))
        #expect(ids.contains("builtin.translate"))
        #expect(ids.contains("builtin.polish"))
        #expect(ids.contains("builtin.grammar"))
        #expect(ids.contains("builtin.summarize"))
        #expect(ids.contains("builtin.explain"))
        #expect(AIQuickActionCatalog.builtIn.allSatisfy { $0.isBuiltIn })
        #expect(AIQuickActionCatalog.builtIn.allSatisfy { AIQuickActionCatalog.supportedIconSymbols.contains($0.icon) })
    }

    @Test func filterSupportsKeywordsAndChinesePinyin() {
        let custom = AIQuickAction(
            id: "custom.weekly",
            title: "整理周报",
            subtitle: "将零散记录整理成结构化周报",
            promptTemplate: "整理成周报：\n{{text}}",
            icon: "pencil",
            keywords: ["weekly", "report"]
        )
        let all = AIQuickActionCatalog.allActions(customActions: [custom])

        // Direct Chinese title match
        let zhMatches = AIQuickActionCatalog.filter(all, query: "翻译")
        #expect(zhMatches.first?.id == "builtin.translate")

        // Pinyin full match on built-in action
        let pinyinBuiltIn = AIQuickActionCatalog.filter(all, query: "runse")
        #expect(pinyinBuiltIn.first?.id == "builtin.polish")

        // Pinyin initials match on custom action ("整理周报" -> "zlzb")
        let pinyinCustom = AIQuickActionCatalog.filter(all, query: "zlzb")
        #expect(pinyinCustom.first?.id == "custom.weekly")

        // English keyword match on custom action
        let keywordCustom = AIQuickActionCatalog.filter(all, query: "weekly")
        #expect(keywordCustom.first?.id == "custom.weekly")

        // Disabled built-in action excluded from enabledActions
        let enabled = AIQuickActionCatalog.enabledActions(
            customActions: [custom],
            disabledBuiltInIDs: ["builtin.translate"]
        )
        #expect(!enabled.contains(where: { $0.id == "builtin.translate" }))
        #expect(enabled.contains(where: { $0.id == "custom.weekly" }))
    }

    @Test func promptAssemblyHandlesPlaceholderAndFallback() {
        let withPlaceholder = AIQuickAction(
            title: "翻译",
            promptTemplate: "请翻译：\n{{text}}\n要求准确。"
        )
        let m1 = AIQuickActionCatalog.buildMessages(action: withPlaceholder, selectedText: "Hello world")
        #expect(!m1.system.isEmpty)
        #expect(m1.user == "请翻译：\nHello world\n要求准确。")

        let withoutPlaceholder = AIQuickAction(
            title: "提炼要点",
            promptTemplate: "请提炼 3 个要点"
        )
        let m2 = AIQuickActionCatalog.buildMessages(action: withoutPlaceholder, selectedText: "Raw paragraph")
        #expect(m2.user.contains("请提炼 3 个要点"))
        #expect(m2.user.contains("Raw paragraph"))

        let handoff = AIQuickActionCatalog.buildConversationHandoffPrompt(
            action: withPlaceholder,
            selectedText: "Hello world",
            resultText: "你好世界"
        )
        #expect(handoff.contains("翻译"))
        #expect(handoff.contains("Hello world"))
        #expect(handoff.contains("你好世界"))
    }

    @Test func customActionValidationAndSanitization() throws {
        #expect(AIQuickActionCatalog.validateCustomAction(title: "   ", promptTemplate: "abc") != nil)
        #expect(AIQuickActionCatalog.validateCustomAction(title: "测试", promptTemplate: "\n  ") != nil)
        #expect(AIQuickActionCatalog.validateCustomAction(title: "测试", promptTemplate: "总结 {{text}}") == nil)

        #expect(AIQuickActionCatalog.parseKeywords("weekly, zb，周报  WEEKLY") == ["weekly", "zb", "周报"])
        #expect(AIQuickActionCatalog.sanitizedIcon("nonexistent.icon") == AIQuickActionCatalog.defaultIcon)

        let rawJSON = #"{"title":"旧动作","promptTemplate":"处理 {{text}}","icon":"unknown"}"#
        let decoded = try JSONDecoder().decode(AIQuickAction.self, from: Data(rawJSON.utf8))
        #expect(decoded.title == "旧动作")
        #expect(decoded.icon == AIQuickActionCatalog.defaultIcon)
        #expect(decoded.isEnabled == true)
        #expect(decoded.isBuiltIn == false)
    }
}

@Suite
struct AIQuickActionStateMachineTests {
    @Test func editableAndReadOnlyTargetsExposeExpectedOperations() {
        let editable = AIQuickActionSessionState(
            sourceText: "Hello",
            selectionSource: .accessibility,
            isEditableTarget: true,
            isModelConfigured: true
        )
        #expect(editable.primaryOperation == .replace)
        #expect(editable.availableOperations == [.replace, .copy, .insertBelow, .continueInChat])

        let readOnly = AIQuickActionSessionState(
            sourceText: "Hello",
            selectionSource: .accessibility,
            isEditableTarget: false,
            isModelConfigured: true
        )
        #expect(readOnly.primaryOperation == .copy)
        #expect(readOnly.availableOperations == [.copy, .continueInChat])
    }

    @Test func emptySelectionAndUnconfiguredModelBoundaries() {
        let action = AIQuickActionCatalog.builtIn[0]

        // Empty selection blocks streaming and shows actionable guidance
        var emptyState = AIQuickActionSessionState(
            sourceText: "   ",
            selectionSource: .none,
            isEditableTarget: false,
            accessibilityAuthorized: false,
            captureFailure: .accessibilityPermissionRequired,
            isModelConfigured: true
        )
        let emptyEffect = emptyState.reduce(.startAction(action))
        #expect(emptyEffect == nil)
        #expect(emptyState.phase == .selectingAction)
        #expect(emptyState.statusBanner != nil)

        // Manual text entry allows proceeding even without Accessibility permission
        emptyState.reduce(.manualTextEdited("手动输入的文本"))
        #expect(emptyState.hasSourceText)
        #expect(emptyState.selectionSource == .manual)

        // Unconfigured model transitions cleanly to failed(needsModelSetup: true)
        emptyState.reduce(.modelConfiguredChanged(false))
        let unconfiguredEffect = emptyState.reduce(.startAction(action))
        #expect(unconfiguredEffect == nil)
        if case .failed(let failedAction, let message, let needsSetup) = emptyState.phase {
            #expect(failedAction.id == action.id)
            #expect(!message.isEmpty)
            #expect(needsSetup == true)
        } else {
            Issue.record("Expected failed state with needsModelSetup=true")
        }
    }

    @Test func streamingCancelRegenerateAndWriteBackLifecycle() {
        let action = AIQuickActionCatalog.builtIn[1]
        var state = AIQuickActionSessionState(
            sourceText: "draft text",
            selectionSource: .accessibility,
            isEditableTarget: true,
            isModelConfigured: true
        )

        let start = state.reduce(.startAction(action))
        #expect(start == .startStream(action: action, sourceText: "draft text"))
        #expect(state.isStreaming)

        state.reduce(.streamDelta("Hello "))
        state.reduce(.streamDelta("world"))
        #expect(state.displayedOutputText == "Hello world")

        // Cancel via Esc returns to selectingAction and emits cancelStream
        let cancel = state.reduce(.cancelStreaming)
        #expect(cancel == .cancelStream)
        #expect(state.phase == .selectingAction)

        // Regenerate restarts last action
        let regen = state.reduce(.regenerate)
        #expect(regen == .startStream(action: action, sourceText: "draft text"))
        state.reduce(.streamDelta("Polished"))
        state.reduce(.streamCompleted("Polished"))
        #expect(state.phase == .completed(action: action, resultText: "Polished"))

        // Write-back transition and completion
        state.reduce(.beginWriteBack(.replace))
        #expect(state.phase == .applyingWriteBack(action: action, resultText: "Polished", operation: .replace))
        state.reduce(.writeBackFinished(success: false, message: "焦点已切换"))
        #expect(state.phase == .completed(action: action, resultText: "Polished"))
        #expect(state.statusBanner == "焦点已切换")
    }
}

@Suite @MainActor
struct TextSelectionCaptureTests {
    @Test func editableClassificationDistinguishesEditorsFromReadOnlyWebText() {
        #expect(TextSelectionCapture.isEditable(role: kAXTextAreaRole, enabled: true, selectedTextSettable: false) == true)
        #expect(TextSelectionCapture.isEditable(role: kAXTextFieldRole, enabled: true, selectedTextSettable: false) == true)
        #expect(TextSelectionCapture.isEditable(role: kAXComboBoxRole, enabled: true, selectedTextSettable: false) == true)
        #expect(TextSelectionCapture.isEditable(role: "AXWebArea", enabled: true, selectedTextSettable: true) == true)

        // Read-only browser/PDF elements must not be classified as editable
        #expect(TextSelectionCapture.isEditable(role: "AXWebArea", enabled: true, selectedTextSettable: false) == false)
        #expect(TextSelectionCapture.isEditable(role: kAXStaticTextRole, enabled: true, selectedTextSettable: false) == false)
        #expect(TextSelectionCapture.isEditable(role: kAXTextAreaRole, enabled: false, selectedTextSettable: true) == false)
        #expect(TextSelectionCapture.isEditable(role: nil, enabled: nil, selectedTextSettable: false) == false)
    }

    @Test func substringAndInsertBelowComposition() {
        #expect(TextSelectionCapture.extractSubstring(from: "你好世界ABC", location: 2, length: 4) == "世界AB")
        #expect(TextSelectionCapture.extractSubstring(from: "abc", location: 0, length: 0) == nil)
        #expect(TextSelectionCapture.extractSubstring(from: "abc", location: 5, length: 1) == nil)

        #expect(TextSelectionCapture.composeInsertBelowText(original: "Original", result: "Translated") == "Original\n\nTranslated")
        #expect(TextSelectionCapture.composeInsertBelowText(original: "Original\n", result: "Translated") == "Original\n\nTranslated")
        #expect(TextSelectionCapture.composeInsertBelowText(original: "   ", result: "Translated") == "Translated")
    }

    @Test func transientCopyAndBackupRestoreDoNotPolluteClipboardHistory() {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        pb.clearContents()
        #expect(pb.setString("user original clipboard", forType: .string))

        let backup = TextSelectionCapture.PasteboardBackup.capture(from: pb)
        #expect(ClipboardAccess.copyTransient("temporary ai replacement", to: pb))

        let transientGate = ClipboardAccess.gate(from: pb)
        #expect(transientGate != nil)
        #expect(transientGate?.concealed == true)
        #expect(transientGate?.restoredFromHistory == true)
        #expect(pb.string(forType: .string) == "temporary ai replacement")

        #expect(backup.restore(to: pb))
        #expect(pb.string(forType: .string) == "user original clipboard")
        let restoredGate = ClipboardAccess.gate(from: pb)
        #expect(restoredGate?.restoredFromHistory == true)
    }

    @Test func historySuppressionCounterIsRefCounted() {
        #expect(ClipboardAccess.isHistoryRecordingSuppressed == false)
        ClipboardAccess.beginSuppressingHistoryRecording()
        #expect(ClipboardAccess.isHistoryRecordingSuppressed == true)
        ClipboardAccess.beginSuppressingHistoryRecording()
        ClipboardAccess.endSuppressingHistoryRecording()
        #expect(ClipboardAccess.isHistoryRecordingSuppressed == true)
        ClipboardAccess.endSuppressingHistoryRecording()
        #expect(ClipboardAccess.isHistoryRecordingSuppressed == false)
    }
}

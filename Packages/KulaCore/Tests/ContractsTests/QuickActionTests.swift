import Foundation
import Testing
@testable import Contracts

@Suite
struct QuickActionTests {
    private let templates: [QuickActionDefinition] = [
        .init(id: QuickActionCatalog.translateID, title: "翻译", promptTemplate: "Translate", isBuiltIn: true),
        .init(id: QuickActionCatalog.polishID, title: "润色改写", promptTemplate: "Polish", isBuiltIn: true),
        .init(id: QuickActionCatalog.fixGrammarID, title: "语法纠错", promptTemplate: "Fix", keywords: ["grammar"], isBuiltIn: true),
        .init(id: QuickActionCatalog.summarizeID, title: "精简总结", promptTemplate: "Summarize", keywords: ["zj"], isBuiltIn: true),
        .init(id: QuickActionCatalog.explainID, title: "解释说明", promptTemplate: "Explain", isBuiltIn: true)
    ]

    @Test func resolveActionsRespectsDisabledBuiltInsAndNormalizesCustom() {
        let customValid = QuickActionDefinition(
            id: "custom-email",
            title: "  转为邮件  ",
            promptTemplate: "  请改写为正式商务邮件  ",
            sfSymbol: "  ",
            keywords: [" email ", "", "商务"],
            isBuiltIn: true
        )
        let customBlank = QuickActionDefinition(
            id: "custom-blank",
            title: "   ",
            promptTemplate: "ignored"
        )
        let resolved = QuickActionCatalog.resolveActions(builtIn: templates,
            disabledBuiltInIDs: [QuickActionCatalog.explainID],
            customActions: [customValid, customBlank]
        )
        #expect(!resolved.contains(where: { $0.id == QuickActionCatalog.explainID }))
        let email = resolved.first(where: { $0.id == "custom-email" })
        #expect(email != nil)
        #expect(email?.title == "转为邮件")
        #expect(email?.promptTemplate == "请改写为正式商务邮件")
        #expect(email?.sfSymbol == "sparkles")
        #expect(email?.keywords == ["email", "商务"])
        #expect(email?.isBuiltIn == false)
        #expect(!resolved.contains(where: { $0.id == "custom-blank" }))
    }

    @Test func filterSupportsKeywordsEnglishAndChinesePinyin() {
        let custom = QuickActionDefinition(
            id: "custom-weekly",
            title: "生成周报要点",
            promptTemplate: "整理为周报：{{selection}}",
            sfSymbol: "list.bullet",
            keywords: ["weekly", "汇报"]
        )
        let actions = QuickActionCatalog.resolveActions(builtIn: templates, customActions: [custom])

        // Full Pinyin & initials match built-in titles
        #expect(QuickActionCatalog.filter(actions, query: "fanyi").first?.id == QuickActionCatalog.translateID)
        #expect(QuickActionCatalog.filter(actions, query: "fy").first?.id == QuickActionCatalog.translateID)
        #expect(QuickActionCatalog.filter(actions, query: "runse").first?.id == QuickActionCatalog.polishID)
        #expect(QuickActionCatalog.filter(actions, query: "zj").contains(where: { $0.id == QuickActionCatalog.summarizeID }))

        // English keyword match
        #expect(QuickActionCatalog.filter(actions, query: "grammar").first?.id == QuickActionCatalog.fixGrammarID)

        // Custom action Pinyin + keyword match
        #expect(QuickActionCatalog.filter(actions, query: "zhoubao").first?.id == "custom-weekly")
        #expect(QuickActionCatalog.filter(actions, query: "hb").first?.id == "custom-weekly")
        #expect(QuickActionCatalog.filter(actions, query: "weekly").first?.id == "custom-weekly")

        // Empty query returns full order
        #expect(QuickActionCatalog.filter(actions, query: "   ").map(\.id) == actions.map(\.id))
    }

    @Test func parseKeywordsDeduplicatesAcrossDelimiters() {
        let parsed = QuickActionCatalog.parseKeywords("email, 邮件，Weekly; email 商务\n汇报")
        #expect(parsed == ["email", "邮件", "Weekly", "商务", "汇报"])
    }

    @Test func promptBuilderInterpolatesPlaceholderOrAppendsSelection() {
        let withPlaceholder = QuickActionDefinition(
            id: "p1",
            title: "翻译",
            promptTemplate: "请翻译：\n{{selection}}\n注意语气。"
        )
        let built1 = QuickActionPromptBuilder.build(for: withPlaceholder, selectionText: "  Hello world  ")
        #expect(!built1.systemPrompt.isEmpty)
        #expect(built1.userPrompt == "请翻译：\nHello world\n注意语气。")

        let withoutPlaceholder = QuickActionDefinition(
            id: "p2",
            title: "总结",
            promptTemplate: "请用三句话总结以下内容"
        )
        let built2 = QuickActionPromptBuilder.build(for: withoutPlaceholder, selectionText: "Long paragraph")
        #expect(built2.userPrompt == "请用三句话总结以下内容\n\nLong paragraph")

        let adHoc = QuickActionPromptBuilder.buildAdHoc(instruction: "改成 Markdown 表格", selectionText: "A:1 B:2")
        #expect(adHoc.userPrompt == "改成 Markdown 表格\n\nA:1 B:2")
    }

    @Test func continueInChatPromptCarriesOriginalAndResultContext() {
        let handoff = QuickActionPromptBuilder.continueInChatPrompt(
            actionTitle: "翻译",
            selectionText: "Hello",
            resultText: "你好"
        )
        #expect(handoff.contains("Hello"))
        #expect(handoff.contains("翻译"))
        #expect(handoff.contains("你好"))
    }

    @Test func sessionLogicDegradesPrimaryOperationForReadOnlyOrManualTargets() {
        #expect(
            QuickActionSessionLogic.primaryOperation(
                editability: .editable,
                hasTargetAppOrEditor: true,
                isManualInputOnly: false
            ) == .replaceSelection
        )
        #expect(
            QuickActionSessionLogic.primaryOperation(
                editability: .unknown,
                hasTargetAppOrEditor: true,
                isManualInputOnly: false
            ) == .replaceSelection
        )
        #expect(
            QuickActionSessionLogic.primaryOperation(
                editability: .readOnly,
                hasTargetAppOrEditor: true,
                isManualInputOnly: false
            ) == .copyResult
        )
        #expect(
            QuickActionSessionLogic.primaryOperation(
                editability: .editable,
                hasTargetAppOrEditor: true,
                isManualInputOnly: true
            ) == .copyResult
        )
        #expect(
            QuickActionSessionLogic.primaryOperation(
                editability: .editable,
                hasTargetAppOrEditor: false,
                isManualInputOnly: false
            ) == .copyResult
        )
    }

    @Test func insertBelowPayloadFormatsCleanly() {
        #expect(
            QuickActionSessionLogic.insertBelowPayload(originalSelection: "Hello", generatedText: "你好")
                == "Hello\n你好"
        )
        #expect(
            QuickActionSessionLogic.insertBelowPayload(originalSelection: "Hello\n", generatedText: "你好")
                == "Hello\n你好"
        )
        #expect(
            QuickActionSessionLogic.insertBelowPayload(originalSelection: "", generatedText: "你好")
                == "你好"
        )
    }

    @Test func sessionStateMachineExposesExpectedFlags() {
        let selecting = QuickActionSessionState.selectingAction
        #expect(selecting.isSelecting)
        #expect(!selecting.isStreaming)
        #expect(!selecting.hasUsableOutput)

        let streaming = QuickActionSessionState.streaming(actionTitle: "翻译", output: "你")
        #expect(streaming.isStreaming)
        #expect(streaming.hasUsableOutput)
        #expect(streaming.activeActionTitle == "翻译")

        let completed = QuickActionSessionState.completed(actionTitle: "翻译", output: "你好")
        #expect(!completed.isStreaming)
        #expect(completed.hasUsableOutput)
        #expect(completed.outputText == "你好")

        let cancelled = QuickActionSessionState.cancelled(actionTitle: "翻译", partialOutput: "部")
        #expect(!cancelled.isStreaming)
        #expect(cancelled.hasUsableOutput)
        #expect(cancelled.errorMessage == nil)

        let failed = QuickActionSessionState.failed(actionTitle: "翻译", message: "网络异常", partialOutput: "")
        #expect(!failed.hasUsableOutput)
        #expect(failed.errorMessage == "网络异常")
    }
}

import Foundation
import AgentHost
import Contracts
import ToolService

/// Generates transient, persona-aware reassurance and honest stall-warning copy displayed
/// inside `ChatTypingBubble` while an active AI turn runs longer than `initialDelay`,
/// refreshing periodically when backed by real runtime activity and disappearing on completion.
enum AgentLongWaitNarration: Sendable {
    static let initialDelay: Duration = .seconds(10)
    static let rotationInterval: Duration = .seconds(25)
    static let defaultExtendedThreshold: TimeInterval = 60
    /// How long a model wait may stay completely silent (zero stream bytes / heartbeats) before
    /// switching from reassurance to an honest suspected-stall warning.
    static let defaultModelStallThreshold: TimeInterval = 45
    /// Single-tool invocations (e.g. CLI commands or web fetches) may buffer output before returning.
    static let defaultToolStallThreshold: TimeInterval = 90

    struct Status: Equatable, Hashable, Sendable {
        enum Kind: Equatable, Hashable, Sendable {
            case working
            case suspectedStall
        }

        let text: String
        let kind: Kind
    }

    enum Activity: Equatable, Sendable {
        case compacting
        case webResearch
        case mapsAndRoute
        case localData
        case fileGeneration
        case automationAndTools
        case synthesizingAfterTools
        case thinking
    }

    static func classify(
        state: AgentTaskState?,
        activeToolName: String?,
        hasCompletedTools: Bool
    ) -> Activity {
        if state == .compacting {
            return .compacting
        }
        if let rawTool = activeToolName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawTool.isEmpty {
            return classifyTool(rawTool)
        }
        if hasCompletedTools {
            return .synthesizingAfterTools
        }
        return .thinking
    }

    private static func classifyTool(_ name: String) -> Activity {
        if name == FileCreateTool.toolName {
            return .fileGeneration
        }
        if name.hasPrefix("web_") || name.hasPrefix("chrome_") {
            return .webResearch
        }
        if name.hasPrefix("maps_") {
            return .mapsAndRoute
        }
        if name.hasPrefix("calendar_")
            || name.hasPrefix("reminders_")
            || name.hasPrefix("notes_")
            || name.hasPrefix("contacts_")
            || name.hasPrefix("messages_")
            || name.hasPrefix("memory_")
            || name.hasPrefix("history_")
            || name.hasPrefix("clipboard_")
            || name.hasPrefix("snippets_")
            || name.hasPrefix("quicklinks_")
            || name.hasPrefix("asky_")
            || name.hasPrefix("calculator_") {
            return .localData
        }
        return .automationAndTools
    }

    static func stallThreshold(
        isWaitingOnTool: Bool,
        modelThreshold: TimeInterval = defaultModelStallThreshold,
        toolThreshold: TimeInterval = defaultToolStallThreshold
    ) -> TimeInterval {
        isWaitingOnTool ? toolThreshold : modelThreshold
    }

    static func stallMessage(style: AgentPromptStyle) -> String {
        switch style {
        case .friendly:
            return L10n.text("好一会儿没收到响应了，可能卡住了，可以点停止后重试", table: .localizable)
        case .rigorous:
            return L10n.text("长时间未收到响应，可能已卡住，建议停止后重试", table: .localizable)
        }
    }

    /// Resolves either a calm working status (only claiming active progress when real backend
    /// liveness is recent) or an honest suspected-stall warning when backend silence exceeds
    /// the applicable threshold.
    static func status(
        for activity: Activity,
        style: AgentPromptStyle,
        elapsed: TimeInterval = 0,
        silentFor: TimeInterval = 0,
        isWaitingOnTool: Bool = false,
        extendedThreshold: TimeInterval = defaultExtendedThreshold,
        modelStallThreshold: TimeInterval = defaultModelStallThreshold,
        toolStallThreshold: TimeInterval = defaultToolStallThreshold,
        step: Int = 0,
        avoiding previous: String? = nil
    ) -> Status {
        let stallLimit = stallThreshold(
            isWaitingOnTool: isWaitingOnTool,
            modelThreshold: modelStallThreshold,
            toolThreshold: toolStallThreshold
        )
        if silentFor >= stallLimit {
            return Status(text: stallMessage(style: style), kind: .suspectedStall)
        }
        let text = message(
            for: activity,
            style: style,
            elapsed: elapsed,
            extendedThreshold: extendedThreshold,
            step: step,
            avoiding: previous
        )
        return Status(text: text, kind: .working)
    }

    /// Selects a localized reassurance message for the current phase, mixing in calm
    /// long-running check-in lines once the turn exceeds `extendedThreshold` and avoiding
    /// repeating `previous` back-to-back whenever multiple candidates exist.
    static func message(
        for activity: Activity,
        style: AgentPromptStyle,
        elapsed: TimeInterval = 0,
        extendedThreshold: TimeInterval = defaultExtendedThreshold,
        step: Int = 0,
        avoiding previous: String? = nil
    ) -> String {
        var candidates = localizedCandidates(for: activity, style: style)
        if elapsed >= extendedThreshold {
            candidates.append(contentsOf: extendedWaitCandidates(style: style))
        }
        let index = abs(step) % candidates.count
        let picked = candidates[index]
        if let previous, picked == previous {
            if candidates.count == 1 {
                let extended = extendedWaitCandidates(style: style)
                if !extended.isEmpty {
                    let fallback = extended[abs(step) % extended.count]
                    if fallback != previous {
                        return fallback
                    }
                    if extended.count > 1 {
                        return extended[(abs(step) + 1) % extended.count]
                    }
                }
            } else {
                return candidates[(index + 1) % candidates.count]
            }
        }
        return picked
    }

    static func extendedWaitCandidates(style: AgentPromptStyle) -> [String] {
        switch style {
        case .friendly:
            return [
                L10n.text("任务有点大，还在继续跑，没有卡住", table: .localizable),
                L10n.text("这一轮耗时比较长，我还在稳步处理，稍等一下", table: .localizable),
                L10n.text("还在正常运行中，你可以先忙别的，好了会直接出结果", table: .localizable),
            ]
        case .rigorous:
            return [
                L10n.text("任务规模较大，仍在正常推进，请稍候", table: .localizable),
                L10n.text("当前处理耗时较长，任务仍在运行，未中断", table: .localizable),
                L10n.text("仍在持续处理中，完成后将直接呈现结果", table: .localizable),
            ]
        }
    }

    private static func localizedCandidates(
        for activity: Activity,
        style: AgentPromptStyle
    ) -> [String] {
        switch (activity, style) {
        case (.thinking, .friendly):
            return [
                L10n.text("这个问题有点长，我在认真整理，稍等我一下", table: .localizable),
                L10n.text("这个要多想一会儿，稍微等我一下", table: .localizable),
            ]
        case (.thinking, .rigorous):
            return [
                L10n.text("内容较多，正在整理分析，请稍候", table: .localizable),
                L10n.text("问题较复杂，正在梳理结论，请稍候", table: .localizable),
            ]
        case (.webResearch, .friendly):
            return [
                L10n.text("正在帮你查资料核对，稍微等我一下", table: .localizable),
                L10n.text("还在翻资料核实，稍微等我一下", table: .localizable),
            ]
        case (.webResearch, .rigorous):
            return [
                L10n.text("正在检索并核对资料，请稍候", table: .localizable),
                L10n.text("仍在核实相关资料，请稍候", table: .localizable),
            ]
        case (.compacting, .friendly):
            return [L10n.text("前面内容有点长，我先理一下上下文，稍等一下", table: .localizable)]
        case (.compacting, .rigorous):
            return [L10n.text("对话较长，正在整理上下文，请稍候", table: .localizable)]
        case (.mapsAndRoute, .friendly):
            return [L10n.text("正在帮你查地点和路线，马上就好", table: .localizable)]
        case (.mapsAndRoute, .rigorous):
            return [L10n.text("正在查询地点与路线信息，请稍候", table: .localizable)]
        case (.localData, .friendly):
            return [L10n.text("正在帮你翻一下本机记录，稍等一下", table: .localizable)]
        case (.localData, .rigorous):
            return [L10n.text("正在查询相关本地记录，请稍候", table: .localizable)]
        case (.fileGeneration, .friendly):
            return [L10n.text("正在帮你整理并生成文件，稍微等一下", table: .localizable)]
        case (.fileGeneration, .rigorous):
            return [L10n.text("正在整理内容并生成文件，请稍候", table: .localizable)]
        case (.automationAndTools, .friendly):
            return [L10n.text("这一步稍微有点耗时，正在处理，稍等我一下", table: .localizable)]
        case (.automationAndTools, .rigorous):
            return [L10n.text("当前操作耗时较长，正在处理，请稍候", table: .localizable)]
        case (.synthesizingAfterTools, .friendly):
            return [L10n.text("资料看得差不多了，我正在整理回复，稍等一下", table: .localizable)]
        case (.synthesizingAfterTools, .rigorous):
            return [L10n.text("相关信息已获取，正在整理回复，请稍候", table: .localizable)]
        }
    }
}

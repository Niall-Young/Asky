import AppKit
import Contracts
import Foundation
import ToolService
import UniformTypeIdentifiers

/// Assistant reply workflow actions: save reusable skill (`SKILL.md`) and hand off structured brief
/// to a local coding assistant (`orca` / `claude` / `codex` or Terminal).
@MainActor
enum AgentWorkflowActions {
    private struct TurnContext: Sendable {
        let userPrompt: String
        let assistantReply: String
        let toolSummary: String
        let conversationSummary: String
    }

    static func canRunWorkflowActions(forMessageID messageID: String, in model: AgentModel) -> Bool {
        guard let item = model.items.first(where: { $0.id == messageID }),
              item.kind == .assistant else { return false }
        return !item.copyableText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - 1. Save as Skill

    static func saveAsSkill(messageID: String, in model: AgentModel) {
        guard let context = extractTurnContext(messageID: messageID, in: model) else { return }
        model.showToast(NSLocalizedString("正在生成技能草稿", comment: ""), kind: .loading, duration: .seconds(20))

        Task { @MainActor in
            let app = AppModel.active
            let draft = await generateSkillDraft(from: context, app: app)
            let suggestedSlug = extractSkillSlug(from: draft)
            model.clearToast()

            guard let selectedURL = await presentSkillSavePanel(suggestedSlug: suggestedSlug) else {
                return
            }

            do {
                let finalURL = try resolveSkillDestination(selectedURL, slug: suggestedSlug, app: app)
                try await writeUTF8Atomically(draft, to: finalURL)
                if let app {
                    _ = await app.tools.capabilities.skills()
                }
                model.showToast(NSLocalizedString("已保存为技能", comment: ""), kind: .success)
            } catch {
                model.showToast(NSLocalizedString("保存技能失败", comment: ""), kind: .error)
            }
        }
    }

    // MARK: - 2. Handoff to Coding Assistant

    static func handoffToCodingAssistant(messageID: String, in model: AgentModel) {
        guard let context = extractTurnContext(messageID: messageID, in: model) else { return }
        model.showToast(NSLocalizedString("正在整理任务简报", comment: ""), kind: .loading, duration: .seconds(20))

        Task { @MainActor in
            let app = AppModel.active
            let brief = await generateCodingBrief(from: context, app: app)
            model.clearToast()

            guard let workspaceURL = await presentWorkspaceOpenPanel() else {
                return
            }

            await deliverCodingBrief(brief, workspace: workspaceURL, in: model,
                copy: MessageClipboard.copy, detect: detectLocalCodingAssistant,
                terminal: {
                    app?.settings.terminalApplicationID.flatMap(LauncherTerminalApplication.init(rawValue:)) ?? .system
                },
                launch: ToolService.openLauncherTerminal, openDirectory: openDirectoryInTerminal)
        }
    }

    static func deliverCodingBrief(
        _ brief: String, workspace: URL, in model: AgentModel,
        copy: (String) -> Bool, detect: @MainActor () async -> CodingAssistantCLI?,
        terminal: () -> LauncherTerminalApplication,
        launch: @MainActor (String, URL, LauncherTerminalApplication) async throws -> Void,
        openDirectory: (URL, LauncherTerminalApplication) -> Bool
    ) async {
        let copied = copy(brief)
        let tool = await detect()
        let terminalApp = terminal()
        if let tool {
            do {
                try await launch(tool.name, workspace, terminalApp)
                model.showToast(
                    String(format: NSLocalizedString("简报已复制并在 %@ 打开工作目录", comment: ""), tool.displayName),
                    kind: .success
                )
                return
            } catch {
                // Fall back to opening the workspace folder without AppleScript automation.
            }
        }

        if openDirectory(workspace, terminalApp) {
            model.showToast(NSLocalizedString("简报已复制并在终端打开工作目录", comment: ""), kind: .success)
        } else if copied {
            model.showToast(NSLocalizedString("简报已复制到剪贴板", comment: ""), kind: .success)
        } else {
            model.showToast(NSLocalizedString("移交失败", comment: ""), kind: .error)
        }
    }

    // MARK: - Context Extraction

    private static func extractTurnContext(messageID: String, in model: AgentModel) -> TurnContext? {
        let items = model.items
        guard let targetIndex = items.firstIndex(where: { $0.id == messageID }) else { return nil }
        let target = items[targetIndex]
        let responseID = target.responseID

        var userPrompt = ""
        for index in stride(from: targetIndex - 1, through: 0, by: -1) {
            if items[index].kind == .user {
                userPrompt = items[index].copyableText.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }

        let assistantParts: [String]
        let toolParts: [String]
        if let responseID {
            assistantParts = items.filter { $0.responseID == responseID && $0.kind == .assistant }
                .map { $0.copyableText.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            toolParts = items.filter { $0.responseID == responseID && isToolKind($0.kind) }
                .compactMap { item -> String? in
                    let name = item.toolName ?? "tool"
                    let summary = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    return summary.isEmpty ? name : "\(name): \(summary)"
                }
        } else {
            assistantParts = [target.copyableText.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }
            toolParts = []
        }

        let recentStart = max(0, targetIndex - 10)
        let recentDialogue = items[recentStart...targetIndex].compactMap { item -> String? in
            let text = item.copyableText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let clipped = text.count > 1200 ? String(text.prefix(1200)) + "…" : text
            switch item.kind {
            case .user: return "User: \(clipped)"
            case .assistant: return "Assistant: \(clipped)"
            case .tool:
                let name = item.toolName ?? "tool"
                return "Tool(\(name)): \(String(clipped.prefix(240)))"
            case .toolNarration, .notice, .error:
                return nil
            }
        }.joined(separator: "\n\n")

        let reply = assistantParts.joined(separator: "\n\n")
        guard !reply.isEmpty else { return nil }
        return TurnContext(
            userPrompt: String(userPrompt.prefix(2000)),
            assistantReply: String(reply.prefix(6000)),
            toolSummary: toolParts.prefix(12).joined(separator: "\n"),
            conversationSummary: String(recentDialogue.prefix(8000))
        )
    }

    private static func isToolKind(_ kind: ChatItem.Kind) -> Bool {
        if case .tool = kind { return true }
        return false
    }

    // MARK: - Draft Generators

    private static func generateSkillDraft(from context: TurnContext, app: AppModel?) async -> String {
        if let app, let cfg = app.modelConfiguration,
           let complete = await app.backgroundCompletion(for: cfg) {
            let system = """
            You convert a completed user/assistant workflow into a clean, reusable SKILL.md document.
            Output ONLY raw Markdown starting with YAML frontmatter:
            ---
            name: kebab-case-skill-name
            description: Concise single-line description of when and how to use this skill.
            ---
            Follow with clear sections: Purpose, Prerequisites (if any), Step-by-step Workflow, and Verification.
            Never include personal credentials, API keys, or secrets. Keep it concise and actionable.
            """
            let user = """
            User request:
            \(context.userPrompt)

            Tool steps used:
            \(context.toolSummary.isEmpty ? "(none)" : context.toolSummary)

            Assistant solution:
            \(context.assistantReply)
            """
            if let generated = try? await complete(system, user, 1800) {
                let cleaned = AgentReplyProtocol.visible(unwrapMarkdownFence(generated))
                if hasValidSkillFrontmatter(cleaned) {
                    return cleaned
                }
            }
        }
        return fallbackSkillDraft(from: context)
    }

    private static func generateCodingBrief(from context: TurnContext, app: AppModel?) async -> String {
        if let app, let cfg = app.modelConfiguration,
           let complete = await app.backgroundCompletion(for: cfg) {
            let system = """
            Distill the conversation into a concise, actionable engineering handoff brief in Markdown for a coding assistant (Claude Code / Codex / Orca).
            Use clear headings:
            # Task Brief
            ## Goal
            ## Constraints & Requirements
            ## Verified Findings & Decisions
            ## Suggested Next Steps
            Keep concrete file paths, symbols, commands, and constraints exact. Do not invent unverified details.
            """
            if let generated = try? await complete(system, context.conversationSummary, 1600) {
                let cleaned = AgentReplyProtocol.visible(unwrapMarkdownFence(generated)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    return cleaned
                }
            }
        }
        return fallbackCodingBrief(from: context)
    }

    private static func fallbackSkillDraft(from context: TurnContext) -> String {
        let titleLine = context.userPrompt
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Reusable Workflow"
        let slug = sanitizeSlug(titleLine)
        let summarySource = titleLine.isEmpty ? "Reusable workflow distilled from Asky conversation" : titleLine
        let description = summarySource
            .replacingOccurrences(of: "\"", with: "'")
            .replacingOccurrences(of: "\n", with: " ")
            .prefix(120)

        var lines: [String] = [
            "---",
            "name: \(slug)",
            "description: \"\(description)\"",
            "---",
            "",
            "# \(titleLine.isEmpty ? slug : titleLine)",
            "",
            "## Goal",
            context.userPrompt.isEmpty ? "Complete this workflow consistently." : context.userPrompt,
            ""
        ]
        if !context.toolSummary.isEmpty {
            lines.append("## Tools Referenced")
            lines.append(context.toolSummary)
            lines.append("")
        }
        lines.append("## Steps")
        lines.append(context.assistantReply)
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private static func fallbackCodingBrief(from context: TurnContext) -> String {
        var sections: [String] = [
            "# Task Brief",
            "",
            "## Goal",
            context.userPrompt.isEmpty ? "Continue implementation based on the context below." : context.userPrompt,
            "",
            "## Verified Findings & Context",
            context.assistantReply
        ]
        if !context.toolSummary.isEmpty {
            sections += ["", "## Tools / Checks Run", context.toolSummary]
        }
        return sections.joined(separator: "\n")
    }

    private static func unwrapMarkdownFence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        var lines = trimmed.components(separatedBy: .newlines)
        guard lines.count >= 2 else { return trimmed }
        lines.removeFirst()
        if lines.last?.trimmingCharacters(in: .whitespaces) == "```" {
            lines.removeLast()
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func hasValidSkillFrontmatter(_ text: String) -> Bool {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return false }
        var hasName = false
        var hasDescription = false
        for line in lines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" { return hasName && hasDescription }
            if trimmed.hasPrefix("name:") { hasName = true }
            if trimmed.hasPrefix("description:") { hasDescription = true }
        }
        return false
    }

    private static func extractSkillSlug(from markdown: String) -> String {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            for line in lines.dropFirst() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed == "---" { break }
                if trimmed.hasPrefix("name:") {
                    let raw = trimmed.dropFirst("name:".count)
                        .trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                    let slug = sanitizeSlug(raw)
                    if !slug.isEmpty { return slug }
                }
            }
        }
        return "asky-skill"
    }

    private static func sanitizeSlug(_ raw: String) -> String {
        let lowered = raw.lowercased()
        var out = ""
        var previousDash = false
        for scalar in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar), scalar.isASCII {
                out.unicodeScalars.append(scalar)
                previousDash = false
            } else if !previousDash && !out.isEmpty {
                out.append("-")
                previousDash = true
            }
            if out.count >= 40 { break }
        }
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return out.isEmpty ? "asky-skill" : out
    }

    // MARK: - Asynchronous File Panels (E30: never use .runModal())

    private static func presentSkillSavePanel(suggestedSlug: String) async -> URL? {
        let panel = NSSavePanel()
        panel.title = NSLocalizedString("保存为技能", comment: "")
        panel.message = NSLocalizedString("选择技能保存位置，确认后将写入 SKILL.md", comment: "")
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = "SKILL.md"
        if let mdType = UTType(filenameExtension: "md") {
            panel.allowedContentTypes = [mdType]
        }
        let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".agents/skills", isDirectory: true)
        if FileManager.default.fileExists(atPath: defaultRoot.path) {
            panel.directoryURL = defaultRoot
        } else {
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        }
        let response = await presentPanelAsynchronously(panel)
        return response == .OK ? panel.url?.standardizedFileURL : nil
    }

    private static func presentWorkspaceOpenPanel() async -> URL? {
        let panel = NSOpenPanel()
        panel.title = NSLocalizedString("选择目标工作文件夹", comment: "")
        panel.message = NSLocalizedString("选择要移交编程助手的工作目录", comment: "")
        panel.prompt = NSLocalizedString("移交", comment: "")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.resolvesAliases = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        let response = await presentPanelAsynchronously(panel)
        return response == .OK ? panel.url?.standardizedFileURL : nil
    }

    private static func presentPanelAsynchronously(_ panel: NSSavePanel) async -> NSApplication.ModalResponse {
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            return await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: window) { response in
                    continuation.resume(returning: response)
                }
            }
        }
        return await withCheckedContinuation { continuation in
            panel.begin { response in
                continuation.resume(returning: response)
            }
        }
    }

    private static func resolveSkillDestination(_ selectedURL: URL, slug: String, app: AppModel?) throws -> URL {
        let standardized = selectedURL.standardizedFileURL
        let parent = standardized.deletingLastPathComponent().standardizedFileURL
        let defaultSkillRoots = AICapabilityManager.defaultSkillDirectories.map {
            URL(filePath: ($0 as NSString).expandingTildeInPath, directoryHint: .isDirectory).standardizedFileURL.path
        }
        let filename = standardized.lastPathComponent
        if filename.lowercased() == "skill.md" {
            if defaultSkillRoots.contains(parent.path) {
                return parent
                    .appendingPathComponent(slug, isDirectory: true)
                    .appendingPathComponent("SKILL.md")
            }
            return standardized
        }
        let folderName = standardized.deletingPathExtension().lastPathComponent
        let cleanFolder = folderName.isEmpty ? slug : folderName
        return parent
            .appendingPathComponent(cleanFolder, isDirectory: true)
            .appendingPathComponent("SKILL.md")
    }

    private static func writeUTF8Atomically(_ text: String, to url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let dir = url.deletingLastPathComponent()
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try Data(text.utf8).write(to: url, options: .atomic)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Coding Assistant Detection & Terminal Launch

    struct CodingAssistantCLI: Sendable {
        let name: String
        let displayName: String
        let executable: URL
    }

    private static func detectLocalCodingAssistant() async -> CodingAssistantCLI? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let candidates: [(String, String)] = [
                    ("orca", "Orca"),
                    ("claude", "Claude Code"),
                    ("codex", "Codex")
                ]
                for (command, display) in candidates {
                    if let url = AICapabilityManager.resolve(command) {
                        continuation.resume(returning: CodingAssistantCLI(
                            name: command,
                            displayName: display,
                            executable: url
                        ))
                        return
                    }
                }
                continuation.resume(returning: nil)
            }
        }
    }

    private static func openDirectoryInTerminal(
        _ directory: URL,
        application: LauncherTerminalApplication
    ) -> Bool {
        let terminalURL = ToolService.launcherTerminalApplicationURL(application)
            ?? ToolService.launcherTerminalApplicationURL(.system)
        guard let terminalURL else { return false }
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([directory], withApplicationAt: terminalURL, configuration: config)
        return true
    }
}

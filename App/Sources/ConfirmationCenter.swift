import AppKit
import Contracts
import Router
import ToolService

/// Queue write confirmations from Launcher, Pi and external MCP one at a time.
@MainActor @Observable
final class ConfirmationCenter {
    struct Pending: Identifiable {
        let request: ConfirmationRequest
        let continuation: CheckedContinuation<ConfirmationDecision, Never>
        var id: String { request.id }
    }

    private(set) var queue: [Pending] = []
    private var alert: NSAlert?
    private var activeAlertRequestID: String?

    nonisolated init() {}

    static func isInlineAgentRequest(_ request: ConfirmationRequest) -> Bool {
        if case .agent = request.origin { return true }
        return false
    }

    static func isDeleteTool(_ tool: String) -> Bool {
        let destructiveTools: Set<String> = [
            "calendar_delete_event",
            "memory_forget",
            "snippets_delete",
            "system_actions_confirm_run",
            "notepad_delete",
            "quicklinks_delete"
        ]
        return destructiveTools.contains(tool)
            || tool.hasSuffix("_delete")
            || tool.contains("_delete_")
    }

    static func allowsSessionApproval(for request: ConfirmationRequest) -> Bool {
        isInlineAgentRequest(request) && !request.requiresFreshApproval && request.tool != AskyFeature.enableTool
            && !ScriptTool.requiresApproval(request.tool) && request.tool != AICapabilityManager.skillRunToolName && !isDeleteTool(request.tool)
    }

    static func title(for request: ConfirmationRequest) -> String {
        let titles = [
            "calendar_create_event": "创建日程",
            "calendar_update_event": "修改日程",
            "calendar_delete_event": "删除日程",
            "reminders_create": "创建提醒事项",
            "notes_create": "创建备忘录",
            "notes_append": "追加备忘录内容",
            "messages_prepare_draft": "准备信息草稿",
            "shortcuts_run": "运行快捷指令",
            "chrome_activate_tab": "切换浏览器标签页",
            "memory_save": "保存这条记忆",
            "memory_correct": "修改这条记忆",
            "memory_forget": "删除这条记忆",
            "snippets_delete": "删除文本片段",
            "notepad_delete": "删除笔记",
            "quicklinks_delete": "删除快速链接",
            "system_actions_confirm_run": "执行系统操作",
            DesktopToolNames.system: "执行系统操作",
            DesktopToolNames.preferences: "修改 Asky 偏好"
        ]
        return ChatCardTitle.normalizePlain(request.title ?? NSLocalizedString(titles[request.tool] ?? "执行这项操作", comment: ""))
    }

    static func dataSource(for tool: String) -> DataSourceID? {
        switch tool {
        case let n where ScriptTool(rawValue: n) != nil: return .launcher
        case let n where n.hasPrefix("calendar_"): return .calendar
        case let n where n.hasPrefix("reminders_"): return .reminders
        case let n where n.hasPrefix("notes_"): return .notes
        case let n where n.hasPrefix("contacts_"): return .contacts
        case let n where n.hasPrefix("messages_"): return .messages
        case let n where n.hasPrefix("chrome_"): return .chrome
        case let n where n.hasPrefix("shortcuts_"): return .shortcuts
        case let n where n.hasPrefix("snippets_"): return .snippets
        case let n where n.hasPrefix("clipboard_"): return .clipboard
        case let n where n.hasPrefix("quicklinks_"): return .quicklinks
        case let n where n.hasPrefix("window_"): return .windowManagement
        case DesktopToolNames.system: return .systemActions
        case let n where n.hasPrefix("system_actions_"): return .systemActions
        case let n where n.hasPrefix("notepad_"): return .notepad
        case let n where n.hasPrefix("memory_"): return .memory
        case let n where n.hasPrefix("maps_"): return .maps
        case AICapabilityManager.skillRunToolName: return .terminal
        case let n where n.hasPrefix("cli_"): return .terminal
        case let n where n.hasPrefix("mcp_"), let n where n.hasPrefix("plugin_"): return .plugins
        case "web_search", "web_read_page": return .web
        case "asky_inspect_settings", "asky_status", "calculator_evaluate", DesktopToolNames.preferences: return .askySettings
        case "asky_open", "asky_search", AskyFeature.enableTool: return .launcher
        case "asky_open_chat", "history_list": return .conversations
        default: return nil
        }
    }

    func pendingAgentConfirmations(for sessionID: String?) -> [Pending] {
        queue.filter { pending in
            guard case .agent(let originSessionID) = pending.request.origin else { return false }
            if let sessionID {
                return originSessionID == sessionID
            }
            return true
        }
    }

    func present(_ request: ConfirmationRequest) async -> ConfirmationDecision {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: .rejected); return }
                queue.append(Pending(request: request, continuation: continuation))
                if !Self.isInlineAgentRequest(request) {
                    showNextAlert()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(request.id) }
        }
    }

    func resolve(_ id: String, decision: ConfirmationDecision) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        let resolved = queue.remove(at: index)
        resolved.continuation.resume(returning: decision)
        if activeAlertRequestID == id, let alert {
            AppDialog.dismiss(alert)
        }
        if decision == .approvedForSession,
           case .agent(let sessionID) = resolved.request.origin,
           Self.allowsSessionApproval(for: resolved.request) {
            var remaining: [Pending] = []
            var siblingMatches: [Pending] = []
            for item in queue {
                if case .agent(let otherSessionID) = item.request.origin,
                   otherSessionID == sessionID,
                   item.request.tool == resolved.request.tool,
                   Self.allowsSessionApproval(for: item.request) {
                    siblingMatches.append(item)
                } else {
                    remaining.append(item)
                }
            }
            if !siblingMatches.isEmpty {
                queue = remaining
                siblingMatches.forEach { $0.continuation.resume(returning: .approvedForSession) }
            }
        }
    }

    private func cancel(_ id: String) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        queue.remove(at: index).continuation.resume(returning: .rejected)
        if activeAlertRequestID == id, let alert { AppDialog.dismiss(alert) }
    }

    func rejectAll() {
        let pending = queue
        queue.removeAll()
        pending.forEach { $0.continuation.resume(returning: .rejected) }
        if let alert { AppDialog.dismiss(alert) }
    }

    /// Present the resolved target and changes as one paragraph, rather than exposing
    /// the adapter's field list or raw tool arguments in the alert.
    static func message(for request: ConfirmationRequest, remaining: Int) -> String {
        details(for: request, remaining: remaining).joined(separator: "\n\n")
    }

    private static func details(for request: ConfirmationRequest, remaining: Int) -> [String] {
        let preferred = Bundle.main.preferredLocalizations.first ?? "zh-Hans"
        let lowerPreferred = preferred.lowercased()
        let isTraditionalChinese = lowerPreferred.hasPrefix("zh-hant") || lowerPreferred.hasPrefix("zh_hant")
            || lowerPreferred.hasPrefix("zh-tw") || lowerPreferred.hasPrefix("zh-hk") || lowerPreferred.hasPrefix("zh-mo")
        let isChinese = lowerPreferred.hasPrefix("zh")
        let isSimplifiedChinese = isChinese && !isTraditionalChinese
        let isJapanese = lowerPreferred.hasPrefix("ja")
        let usesCJKPunctuation = isChinese || isJapanese
        let localeIdentifier: String = switch true {
        case isTraditionalChinese: "zh_Hant"
        case isChinese: "zh_CN"
        case isJapanese: "ja"
        case lowerPreferred.hasPrefix("ko"): "ko"
        case lowerPreferred.hasPrefix("es"): "es"
        case lowerPreferred.hasPrefix("fr"): "fr"
        case lowerPreferred.hasPrefix("pt"): "pt"
        default: "en"
        }
        func format(_ key: String, _ values: CVarArg...) -> String {
            String(format: NSLocalizedString(key, comment: "Confirmation description"), arguments: values)
        }
        func text(_ value: String) -> String {
            value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
        func clause(_ value: String) -> String {
            var result = text(value)
            while let last = result.last, "。！？.!?；;".contains(last) { result.removeLast() }
            return result
        }
        var showsDates = false
        func date(_ value: String) -> String {
            let iso = ISO8601DateFormatter()
            var parsed = iso.date(from: value)
            if parsed == nil {
                iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                parsed = iso.date(from: value)
            }
            guard let parsed else { return value }
            showsDates = true
            let display = DateFormatter()
            display.locale = Locale(identifier: localeIdentifier)
            display.timeZone = .current
            if usesCJKPunctuation { display.dateFormat = "yyyy年M月d日 HH:mm" }
            else { display.setLocalizedDateFormatFromTemplate("yMMMd HHmm") }
            return display.string(from: parsed)
        }
        func change(_ value: String) -> String {
            let value = text(value)
            guard let separator = value.firstIndex(of: "：") else {
                if value == "无输入" { return NSLocalizedString("不传入任何内容", comment: "") }
                if value.hasPrefix("删除 "), value.hasSuffix(" 的这次日程") {
                    return format("时间为%@", date(String(value.dropFirst(3).dropLast(6))))
                }
                let range = value.components(separatedBy: " – ")
                if request.tool == "calendar_create_event", range.count == 2 { return format("时间为%@至%@", date(range[0]), date(range[1])) }
                for (prefix, key) in [("新建提醒「", "新建提醒「%@」"), ("新建「", "新建「%@」"), ("切换到「", "切换到「%@」")] {
                    if value.hasPrefix(prefix), value.hasSuffix("」") {
                        return format(key, String(value.dropFirst(prefix.count).dropLast()))
                    }
                }
                return clause(value)
            }
            let field = String(value[..<separator])
            let content = String(value[value.index(after: separator)...])
            let names = ["开始": "开始时间", "结束": "结束时间", "到期": "到期时间"]
            let name = NSLocalizedString(names[field] ?? field, comment: "")
            let fields = ["标题", "内容", "正文", "链接", "路径", "名称", "开始", "结束", "到期", "地点", "追加", "添加", "改为", "草稿", "输入"]
            guard fields.contains(field) else { return clause(value) }
            if request.tool == "calendar_update_event", let arrow = content.range(of: " → ") {
                var before = String(content[..<arrow.lowerBound])
                var after = String(content[arrow.upperBound...])
                if field == "开始" || field == "结束" {
                    before = date(before)
                    after = date(after)
                }
                return format("%@将从「%@」改为「%@」", name, before, after)
            }
            if field == "到期" { return format("到期时间为%@", date(content)) }
            switch field {
            case "追加": return format("追加内容「%@」", content)
            case "添加": return format("添加内容「%@」", content)
            case "改为": return format("改为「%@」", content)
            case "草稿": return format("草稿内容为「%@」", content)
            case "输入": return format("输入内容为「%@」", content)
            default: return format("%@为「%@」", name, content)
            }
        }
        var target = clause(request.target)
        if request.tool == "messages_prepare_draft", target.hasPrefix("Messages：") {
            target = String(target.dropFirst("Messages：".count))
        } else if request.tool == "notes_create", target.hasPrefix("Notes「") {
            target = "备忘录文件夹「" + target.dropFirst("Notes「".count)
        } else if request.tool == "calendar_create_event", target.hasPrefix("苹果日历 ·") {
            target = "苹果日历的" + target.dropFirst("苹果日历 ·".count)
        } else if request.tool == "memory_save", target.hasPrefix("记忆 ") {
            target = "记忆文件「" + target.dropFirst("记忆 ".count) + "」"
        }
        if !isSimplifiedChinese {
            for (prefix, key) in [("备忘录文件夹「", "备忘录文件夹"), ("备忘录「", "备忘录"),
                                  ("苹果日历的", "日历"), ("日程「", "日程"), ("提醒列表「", "提醒列表"),
                                  ("记忆文件「", "记忆文件"), ("记忆「", "记忆"), ("快捷指令「", "快捷指令")] {
                if target.hasPrefix(prefix) {
                    let suffix = String(target.dropFirst(prefix.count))
                    let separator = (isJapanese || isTraditionalChinese) ? "" : " "
                    target = NSLocalizedString(key, comment: "Confirmation target type") + separator + (prefix.hasSuffix("「") ? "「" : "") + suffix
                    break
                }
            }
            if target == "Chrome 标签页" { target = NSLocalizedString(target, comment: "") }
        }
        let operation: String
        switch request.tool {
        case "calendar_create_event", "reminders_create", "notes_create", "notes_append", "memory_save":
            operation = format("将在%@中", target)
        case "calendar_update_event": operation = format("将修改%@，", target)
        case "calendar_delete_event": operation = format("将删除%@，", target)
        case "memory_correct": operation = format("将把%@的内容", target)
        case "memory_forget": operation = format("将删除%@", target)
        case "messages_prepare_draft": operation = format("将为%@准备信息草稿，", target)
        case "shortcuts_run": operation = format("将运行%@，", target)
        case "chrome_activate_tab": operation = NSLocalizedString("将在 Chrome 中", comment: "")
        default: operation = target + (request.changes.isEmpty ? "" : usesCJKPunctuation ? (isJapanese ? "、" : "，") : ", ")
        }
        let changes = request.tool == "memory_forget" ? "" : request.changes.enumerated().map { index, value in
            if request.tool == "notes_create" {
                if index > 0 { return format("内容为「%@」", text(value)) }
                if value.hasPrefix("新建「") { return format("新建备忘录「%@」", String(value.dropFirst("新建「".count).dropLast())) }
            }
            if request.tool == "calendar_create_event", index == 0, value.hasPrefix("新建「") {
                return format("新建日程「%@」", String(value.dropFirst("新建「".count).dropLast()))
            }
            if request.tool == "chrome_activate_tab", index > 0 { return format("页面地址为「%@」", text(value)) }
            return change(value)
        }.joined(separator: usesCJKPunctuation ? (isJapanese ? "、" : "，") : "; ")
        var body = clause(operation + changes) + (usesCJKPunctuation ? "。" : ". ")
        if case .mcp = request.origin {
            let prefix = NSLocalizedString("外部应用请求执行这项操作。", comment: "")
            let separator = usesCJKPunctuation ? (prefix.hasSuffix("。") ? "" : "。") : " "
            body = prefix + separator + body
        }
        if let note = request.note, !note.isEmpty {
            let notes = ["重复日程：仅修改本次": "此次只修改重复日程中的这一次",
                         "重复日程：仅删除本次": "此次只删除重复日程中的这一次"]
            let overlap = note.components(separatedBy: " ")
            let localizedNote: String
            if overlap.count == 3, overlap[0] == "与", overlap[2] == "个日程时间重叠", let count = Int(overlap[1]) {
                localizedNote = format("与 %d 个日程时间重叠", count)
            } else {
                localizedNote = NSLocalizedString(notes[note] ?? clause(note), comment: "")
            }
            body += localizedNote + (usesCJKPunctuation ? "。" : ". ")
        }
        if showsDates {
            let zone = TimeZone.current
            let name = zone.localizedName(for: .generic, locale: Locale(identifier: localeIdentifier)) ?? zone.identifier
            body += format("以上时间均按%@显示。", name)
        }
        func paragraph(_ text: String) -> String {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            return trimmed.hasSuffix("。") ? String(trimmed.dropLast()) : trimmed
        }
        var rows = [paragraph(body)]
        if remaining > 0 { rows.append(paragraph(format("另外还有%d项操作需要你确认。", remaining))) }
        return rows
    }

    static func confirmationRisk(for request: ConfirmationRequest) -> NSAlert.ConfirmationRisk {
        if isDeleteTool(request.tool) { return .destructive }
        // Fresh approval also covers permissions and captures. Only classify system actions here.
        guard request.requiresFreshApproval else { return .ordinary }
        switch request.tool {
        case "system_actions_toggle", DesktopToolNames.system:
            return .destructive
        case "asky_open", AskyFeature.enableTool:
            guard let url = request.changes.last, case .success(.command(let link)) = AskyURLRoute.parse(url),
                  link.kind == .systemAction, DesktopActionPolicy.requiresFreshApproval(actionID: link.id)
            else { return .ordinary }
            return .destructive
        default: return .ordinary
        }
    }

    private func showNextAlert() {
        guard alert == nil,
              let pending = queue.first(where: { !Self.isInlineAgentRequest($0.request) }) else { return }
        let request = pending.request
        let externalRemaining = max(0, queue.filter { !Self.isInlineAgentRequest($0.request) }.count - 1)
        let alert = AppContentAlert.detailed(details: Self.details(for: request, remaining: externalRemaining))
        alert.messageText = Self.title(for: request)
        alert.addDeliberateButton(NSLocalizedString("确认执行", comment: ""), risk: Self.confirmationRisk(for: request))
        alert.addButton(withTitle: NSLocalizedString("不执行", comment: "")).keyEquivalent = "\u{1b}"
        self.alert = alert
        self.activeAlertRequestID = pending.id

        // Schedule presentation after the continuation has been registered.
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.queue.contains(where: { $0.id == pending.id }) else {
                self.alert = nil
                self.activeAlertRequestID = nil
                self.showNextAlert()
                return
            }
            let response = await AppDialog.present(alert)
            alert.window.orderOut(nil)
            self.alert = nil
            self.activeAlertRequestID = nil
            if let index = self.queue.firstIndex(where: { $0.id == pending.id }) {
                self.queue.remove(at: index).continuation.resume(
                    returning: response == .alertFirstButtonReturn ? .approved : .rejected)
            }
            self.showNextAlert()
        }
    }
}

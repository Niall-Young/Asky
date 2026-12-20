import AppKit
import Carbon.HIToolbox
import Contracts
import Scheduler
import ToolService

enum CalendarCommand: String, CaseIterable {
    case overview = "calendar"
    case create = "calendar-create"
    case search = "calendar-search"

    var entry: (String, String, String) {
        switch self {
        case .overview: (rawValue, "日历", "cal")
        case .create: (rawValue, "新建日程", "caln")
        case .search: (rawValue, "搜索日程", "cals")
        }
    }

    var aliases: [String] {
        switch self {
        case .overview:
            ["日历", "日程", "今日日程", "查看日程", "calendar", "events", "schedule", "today",
             "rili", "richeng", "jinriricheng", "chakanricheng"]
        case .create:
            ["新建日程", "创建日程", "新建日历日程", "new event", "create event", "add event",
             "calendar create", "schedule event", "xinjianricheng", "chuangjianricheng"]
        case .search:
            ["搜索日程", "查找日程", "搜索日历", "search events", "find event", "calendar search",
             "sousuoricheng", "chazhaoricheng"]
        }
    }

    func matchesAlias(_ query: String) -> Bool {
        guard query.count >= 2 else { return false }
        let term = query.lowercased().replacingOccurrences(of: " ", with: "")
        return !term.isEmpty && aliases.contains { $0.replacingOccurrences(of: " ", with: "").hasPrefix(term) }
    }
}

extension LauncherModel {
    // SystemPermissions.require can prompt on first access. Keep authorization in Settings.
    func submitCalendar(_ request: ActionRequest, for command: CalendarCommand) async -> ExecutionResult {
        guard await SystemPermissions.state(.calendar) == .authorized else {
            return .failure(request.requestID, .permissionDenied, LauncherCalendar.permissionMessage)
        }
        guard !Task.isCancelled, app.isSearchCommandEnabled(command.rawValue) else {
            return .failure(request.requestID, .sourceDisabled, LauncherCalendar.disabledMessage)
        }
        return await app.tools.submit(request)
    }

    func openCalendar(_ command: CalendarCommand, text: String = "", direct: Bool = false) {
        guard app.isSearchCommandEnabled(command.rawValue) else { return }
        closeActionsMenu()
        activeForm = .calendar(LauncherCalendar(command, text: text, direct: direct))
    }
}

struct LauncherCalendarEvent {
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let calendar: String
    let location: String
    let notes: String

    init?(_ value: JSONValue) {
        guard let start = try? Date(value["start"]?.stringValue ?? "", strategy: .iso8601),
              let end = try? Date(value["end"]?.stringValue ?? "", strategy: .iso8601) else { return nil }
        self.start = start
        self.end = end
        title = value["title"]?.stringValue ?? ""
        allDay = value["allDay"]?.boolValue == true
        calendar = [value["calendar"], value["account"]].compactMap { $0?.stringValue }
            .filter { !$0.isEmpty }.joined(separator: " · ")
        location = value["location"]?.stringValue ?? ""
        notes = value["notes"]?.stringValue ?? ""
    }

    var timeRange: String {
        let last = allDay ? end.addingTimeInterval(-1) : end
        let sameDay = Calendar.current.isDate(start, inSameDayAs: last)
        let first = start.formatted(date: .abbreviated, time: allDay ? .omitted : .shortened)
        if allDay && sameDay { return first + " · " + L10n.text("全天") }
        let finish = last.formatted(date: sameDay ? .omitted : .abbreviated, time: allDay ? .omitted : .shortened)
        return first + " – " + finish + (allDay ? " · " + L10n.text("全天") : "")
    }

    var details: String {
        [title, timeRange, calendar, location, notes].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

@MainActor @Observable
final class LauncherCalendar {
    typealias Submit = @MainActor (ActionRequest) async -> ExecutionResult

    let command: CalendarCommand
    let direct: Bool
    var title: String
    private(set) var start: Date
    var end: Date
    var location = ""
    var notes = ""
    var calendarID = ""
    private(set) var calendars: [MessageCalendarChoice] = []
    var query: String {
        didSet {
            guard query != oldValue else { return }
            // Do not copy a stale selection while a new query is being debounced.
            events = []
            loading = true
        }
    }
    var selection = 0
    private(set) var events: [LauncherCalendarEvent] = []
    private(set) var loading = true
    private(set) var saving = false
    private(set) var uncertain = false
    private(set) var loadError: String?
    private(set) var error: String?
    private var didValidate = false

    init(_ command: CalendarCommand, text: String = "", direct: Bool = false, now: Date = Date()) {
        self.command = command
        self.direct = direct
        title = command == .create ? text : ""
        query = command == .create ? "" : text
        let next = Calendar.current.dateInterval(of: .hour, for: now)?.end ?? now.addingTimeInterval(3600)
        start = next
        end = next.addingTimeInterval(3600)
    }

    func updateStart(_ date: Date) {
        let duration = end.timeIntervalSince(start)
        start = date
        end = date.addingTimeInterval(duration > 0 ? duration : 3600)
    }

    var options: [(String, String)] {
        calendars.map { choice in
            let account = calendars.count > 1 && !choice.account.isEmpty ? " · " + choice.account : ""
            return (choice.id, choice.name + account)
        }
    }

    var canSubmit: Bool {
        command == .create && !loading && !saving && !uncertain && loadError == nil
            && calendars.contains { $0.id == calendarID }
    }

    func validationError(at now: Date) -> String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return L10n.text("请填写日程标题") }
        if start <= now { return L10n.text("须晚于当前时间") }
        if end <= start { return L10n.text("须晚于开始时间") }
        return nil
    }

    var inlineError: String? {
        loadError ?? error ?? (didValidate ? validationError(at: Date()) : nil)
    }

    static var disabledMessage: String { L10n.text("请在设置中启用日历") }
    static var permissionMessage: String { L10n.text("请在设置中授权日历完全访问权限") }

    private func failure(_ result: ExecutionResult) -> String {
        switch result.error?.code {
        case .sourceDisabled: Self.disabledMessage
        case .permissionDenied: Self.permissionMessage
        default: result.error?.message ?? (command == .create ? L10n.text("日程未创建，请重试。") : L10n.text("无法读取日程，请重试"))
        }
    }

    func load(enabled: Bool, now: Date = Date(), using submit: Submit) async {
        guard !saving, !uncertain else { return }
        error = nil
        loading = true
        loadError = nil
        calendars = []
        events = []
        selection = 0
        guard enabled else {
            loading = false
            loadError = Self.disabledMessage
            return
        }
        let request: ActionRequest
        if command == .create {
            request = ActionRequest(tool: "calendar_list_calendars", arguments: [:], origin: .launcher, intent: .explicitRequest)
        } else {
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: now)
            let from = command == .overview ? today : calendar.date(byAdding: .day, value: -30, to: today)!
            let until = calendar.date(byAdding: .day, value: command == .overview ? 7 : 335, to: today)!
            var arguments: [String: JSONValue] = [
                "start": .string(from.ISO8601Format()), "end": .string(until.ISO8601Format()),
                "limit": .number(200), "includeNotes": .bool(true)
            ]
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !term.isEmpty { arguments["query"] = .string(term) }
            request = ActionRequest(tool: "calendar_search_events", arguments: .object(arguments),
                                    origin: .launcher, intent: .explicitRequest)
        }
        let result = await submit(request)
        guard !Task.isCancelled else { return }
        loading = false
        guard result.status == .completed else {
            loadError = failure(result)
            return
        }
        if command == .create {
            calendars = MessageCalendarChoice.writableChoices(result.output).filter { !$0.id.isEmpty }
            if !calendars.contains(where: { $0.id == calendarID }) {
                calendarID = calendars.first(where: \.isDefault)?.id ?? (calendars.count == 1 ? calendars[0].id : "")
            }
            if calendars.isEmpty { loadError = L10n.text("没有可写的日历，请先在系统日历中配置。") }
        } else {
            events = (result.output?.arrayValue ?? []).compactMap(LauncherCalendarEvent.init).sorted { $0.start < $1.start }
        }
    }

    func save(enabled: Bool, now: Date = Date(), using submit: Submit) async -> Bool {
        guard canSubmit else { return false }
        guard enabled else { loadError = Self.disabledMessage; return false }
        didValidate = true
        error = nil
        guard validationError(at: now) == nil else { return false }
        let draft = MessageCalendarDraft(title: title, start: start, end: end, location: location,
                                         calendar: calendarID, notes: notes)
        saving = true
        defer { saving = false }
        let result = await submit(ActionRequest(tool: "calendar_create_event", arguments: draft.arguments,
                                                origin: .launcher, intent: .explicitRequest))
        if result.status == .completed { return true }
        uncertain = result.status == .pendingVerification
        if uncertain { error = L10n.text("创建结果待核实，请勿重复创建。") }
        else if result.error?.code == .permissionDenied || result.error?.code == .sourceDisabled {
            loadError = failure(result)
        } else { error = failure(result) }
        return false
    }

    func submit(_ model: LauncherModel) {
        guard canSubmit else { return }
        Task { @MainActor in
            guard case .calendar(let current) = model.activeForm, current === self else { return }
            let saved = await save(enabled: model.app.isSearchCommandEnabled(command.rawValue)) { request in
                await model.submitCalendar(request, for: self.command)
            }
            guard saved, case .calendar(let current) = model.activeForm, current === self else { return }
            model.closeForm()
            model.showToast(L10n.text("日程已创建"), kind: .success)
        }
    }

    func handle(_ event: NSEvent, modifiers: NSEvent.ModifierFlags, model: LauncherModel) -> Bool {
        switch (Int(event.keyCode), modifiers) {
        case (kVK_UpArrow, []): selection = max(0, selection - 1)
        case (kVK_DownArrow, []): selection = max(0, min(events.count - 1, selection + 1))
        case (kVK_ANSI_N, .command):
            if !event.isARepeat { model.openCalendar(.create, direct: direct) }
        case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []):
            if !event.isARepeat { copyDetails(model) }
        default: return false
        }
        return true
    }

    func copyDetails(_ model: LauncherModel) {
        guard model.app.isSearchCommandEnabled(command.rawValue), events.indices.contains(selection) else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(events[selection].details, forType: .string) {
            model.showToast(L10n.text("已复制"), kind: .success)
        }
    }
}

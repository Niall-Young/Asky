import AppKit
import SwiftUI
import Contracts
import Scheduler
import Theme
import ToolService

struct MessageCalendarChoice: Identifiable {
    let id: String
    let name: String
    let account: String
    var isDefault = false
    var tagImage: NSImage?
    var tint: Color?

    @MainActor static func writableChoices(_ value: JSONValue?) -> [Self] {
        choices(value, writableOnly: true)
    }

    @MainActor static func choices(_ value: JSONValue?, writableOnly: Bool) -> [Self] {
        (value?.arrayValue ?? []).compactMap {
            guard !writableOnly || $0["writable"]?.boolValue == true,
                  let id = $0["id"]?.stringValue, !id.isEmpty, let name = $0["name"]?.stringValue else { return nil }
            let tint = tagColor(rgb: $0["colorRGB"]?.arrayValue)
            return Self(id: id, name: name, account: $0["account"]?.stringValue ?? "",
                        isDefault: $0["isDefault"]?.boolValue == true,
                        tagImage: tint.flatMap { tagImage(name: name, tint: $0) }, tint: tint)
        }
    }

    @MainActor private static func tagColor(rgb: [JSONValue]?) -> Color? {
        guard let rgb, rgb.count == 3 else { return nil }
        let channels = rgb.compactMap(\.numberValue)
        guard channels.count == 3, channels.allSatisfy({ (0...1).contains($0) }) else { return nil }
        let bytes = channels.map { UInt8(($0 * 255).rounded()) }
        return ScreenColor(red: bytes[0], green: bytes[1], blue: bytes[2]).previewColor
    }

    @MainActor private static func tagImage(name: String, tint: Color) -> NSImage? {
        let size = SettingsChoiceLayout.iconSize
        let renderer = ImageRenderer(content: LauncherTagDot(tag: name, tint: tint).frame(width: size, height: size))
        renderer.scale = 2
        return renderer.nsImage
    }
}

extension Array where Element == MessageCalendarChoice {
    var calendarOptions: [(String, String)] {
        let groups = Dictionary(grouping: self, by: \.name)
        return map { choice in
            let distinguish = !choice.account.isEmpty && groups[choice.name]?.contains { $0.account != choice.account } == true
            return (choice.id, distinguish ? "\(choice.name) (\(choice.account))" : choice.name)
        }
    }
}

struct CalendarDraftSubmission {
    let sourceID: String
    let submit: @MainActor (MessageCalendarDraft) async -> ExecutionResult
    let onComplete: @MainActor (ExecutionResult) -> Void
}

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
             "events", "calendar create", "schedule event", "xinjianricheng", "chuangjianricheng"]
        case .search:
            ["搜索日程", "查找日程", "搜索日历", "search events", "find event", "calendar search",
             "sousuoricheng", "chazhaoricheng"]
        }
    }

    func matchesAlias(_ query: String) -> Bool {
        BuiltInCommandMatcher.matches(query: query, in: aliases)
    }
}

extension LauncherModel {
    // SystemPermissions.require can prompt on first access. Keep authorization in Settings.
    func submitCalendar(_ request: ActionRequest, for command: CalendarCommand,
                        bypassSearchCommandDisable: Bool = false) async -> ExecutionResult {
        guard await SystemPermissions.state(.calendar) == .authorized else {
            return .failure(request.requestID, .permissionDenied, LauncherCalendar.permissionMessage)
        }
        let allowed = bypassSearchCommandDisable ? app.calendarEnabled : app.isSearchCommandEnabled(command.rawValue)
        guard !Task.isCancelled, allowed else {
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
    // Occurrences of a recurring event can share the same EventKit identifier.
    let id = UUID().uuidString
    let cursor: String?
    let eventID: String
    let calendarID: String
    let recurring: Bool
    let occurrence: String?
    let writable: Bool

    var target: [String: JSONValue]? {
        guard writable, !eventID.isEmpty, !recurring || occurrence?.isEmpty == false else { return nil }
        var args: [String: JSONValue] = ["id": .string(eventID)]
        if let occurrence, !occurrence.isEmpty { args["occurrence"] = .string(occurrence) }
        return args
    }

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
        cursor = value["cursor"]?.stringValue
        eventID = value["id"]?.stringValue ?? ""
        calendarID = value["calendarID"]?.stringValue ?? ""
        recurring = value["recurring"]?.boolValue == true
        occurrence = value["occurrence"]?.stringValue
        writable = value["writable"]?.boolValue == true
        self.start = start
        self.end = end
        title = value["title"]?.stringValue ?? ""
        allDay = value["allDay"]?.boolValue == true
        calendar = [value["calendar"], value["account"]].compactMap { $0?.stringValue }
            .filter { !$0.isEmpty }.joined(separator: " › ")
        location = value["location"]?.stringValue ?? ""
        notes = value["notes"]?.stringValue ?? ""
    }

    var timeRange: String {
        let last = allDay ? end.addingTimeInterval(-1) : end
        let sameDay = Calendar.current.isDate(start, inSameDayAs: last)
        let first = start.formatted(date: .abbreviated, time: allDay ? .omitted : .shortened)
        if allDay && sameDay { return "\(first) (\(L10n.text("全天")))" }
        let finish = last.formatted(date: sameDay ? .omitted : .abbreviated, time: allDay ? .omitted : .shortened)
        return first + " – " + finish + (allDay ? " (\(L10n.text("全天")))" : "")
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
    let parent: LauncherCalendar?
    let original: LauncherCalendarEvent?
    let draftSubmission: CalendarDraftSubmission?
    var draftSourceID: String? { draftSubmission?.sourceID }
    var isEditor: Bool { command == .create || original != nil }
    private var preloadedCalendars = false

    func isEnabled(in app: AppModel) -> Bool {
        draftSubmission != nil ? app.calendarEnabled : app.isSearchCommandEnabled(command.rawValue)
    }
    var selectedRow: CalendarScheduleRow? { schedule.indices.contains(selection) ? schedule[selection] : nil }
    var selectedEvent: LauncherCalendarEvent? { selectedRow?.event }
    let filter = LauncherTagMenu(allTitle: L10n.text("全部日历"), filterTitle: L10n.text("筛选日历"),
                                 emptyTitle: L10n.text("无匹配结果"))
    private(set) var selectedIDs: Set<String> = [] {
        didSet {
            if selectedIDs != oldValue {
                resetResults()
            }
        }
    }
    var filterTitle: String {
        switch selectedIDs.count {
        case 0: filter.allTitle
        case 1: calendars.calendarOptions.first { selectedIDs.contains($0.0) }?.1 ?? filter.allTitle
        default: L10n.format("已选 %d 个日历", selectedIDs.count)
        }
    }

    func toggleFilter(_ model: LauncherModel) {
        if filter.isPresented { filter.close(); return }
        guard !calendars.isEmpty else { return }
        model.closeActionsMenu()
        filter.open(calendars.map(\.id), labels: Dictionary(uniqueKeysWithValues: calendars.calendarOptions),
                    images: calendars.reduce(into: [:]) { $0[$1.id] = $1.tagImage })
    }

    func toggleGroup(_ id: String) {
        guard calendars.contains(where: { $0.id == id }) else { return }
        selectedIDs.formSymmetricDifference([id])
    }

    func clearGroups() { selectedIDs.removeAll() }

    func loadGroups(enabled: Bool, using submit: Submit) async {
        guard !isEditor else { return }
        guard enabled else { filter.close(); calendars = []; clearGroups(); return }
        let result = await submit(ActionRequest(tool: "calendar_list_calendars", arguments: [:],
                                                origin: .launcher, intent: .explicitRequest))
        guard !Task.isCancelled else { return }
        guard result.status == .completed else {
            if result.error?.code == .permissionDenied || result.error?.code == .sourceDisabled {
                filter.close()
                calendars = []
                clearGroups()
            }
            return
        }
        calendars = MessageCalendarChoice.choices(result.output, writableOnly: false)
        selectedIDs.formIntersection(calendars.map(\.id))
    }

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
            // Do not act on a stale selection while a new query is being debounced.
            resetResults()
        }
    }
    private var today: Date
    private var windows: [CalendarDirection: CalendarWindow] = [:]
    private var generation = 0
    private(set) var pageRequest: CalendarPageRequest?
    private(set) var pageErrors: [CalendarDirection: String] = [:]
    private(set) var paused: Set<CalendarDirection> = []
    var refreshRevision = 0
    var selection = 0
    // Page cursors and mutations always refer to occurrences, selection to visible days.
    private(set) var events: [LauncherCalendarEvent] = [] {
        didSet { rebuildSchedule() }
    }
    private(set) var schedule: [CalendarScheduleRow] = []

    private(set) var loading = true
    private(set) var saving = false
    private(set) var uncertain = false
    private(set) var loadError: String?
    private(set) var error: String?
    private var didValidate = false

    init(_ command: CalendarCommand, text: String = "", direct: Bool = false, now: Date = Date(),
         parent: LauncherCalendar? = nil, editing: LauncherCalendarEvent? = nil) {
        self.parent = parent
        today = Calendar.current.startOfDay(for: now)
        original = editing
        self.command = command
        self.direct = direct
        draftSubmission = nil
        title = command == .create ? text : ""
        query = command == .create ? "" : text
        let next = Calendar.current.dateInterval(of: .hour, for: now)?.end ?? now.addingTimeInterval(3600)
        start = next
        end = next.addingTimeInterval(3600)
        if let editing {
            title = editing.title
            start = editing.start
            end = editing.end
            location = editing.location
            calendarID = editing.calendarID
            notes = editing.notes
            loading = false
        } else if command == .create, let ids = parent?.selectedIDs, ids.count == 1 {
            calendarID = ids.first ?? ""
        }
    }

    init(draft: MessageCalendarDraft, calendars: [MessageCalendarChoice], source: String,
         submission: CalendarDraftSubmission, now: Date = Date()) {
        parent = nil
        today = Calendar.current.startOfDay(for: now)
        original = nil
        command = .create
        direct = true
        draftSubmission = submission
        title = draft.title
        query = ""
        start = draft.start
        end = draft.proposedEnd
        location = draft.location ?? ""
        notes = draft.notes ?? source
        self.calendars = calendars
        calendarID = calendars.first { $0.id == draft.calendar }?.id
            ?? calendars.first(where: \.isDefault)?.id ?? calendars.first?.id ?? ""
        loading = false
        preloadedCalendars = !calendars.isEmpty
    }

    func updateStart(_ date: Date) {
        let duration = end.timeIntervalSince(start)
        start = date
        end = date.addingTimeInterval(duration > 0 ? duration : 3600)
    }

    let dayField = ChatForm.Field(id: "calendar-days", type: .dateRange, label: L10n.text("全天"),
                                  required: true, options: nil, allowCustom: nil, components: nil, defaultValue: nil)
    private var partialRange: String?
    // EventKit excludes the end day. The date range picker includes it.
    var dayRange: String {
        get { partialRange ?? dayField.dateRangeString(start: start, end: end.addingTimeInterval(-1)) }
        set {
            guard let range = dayField.dateRangeComponents(newValue),
                  let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: range.end) else {
                partialRange = newValue
                return
            }
            partialRange = nil
            start = range.start
            end = nextDay
        }
    }

    var canSubmit: Bool {
        guard !loading, !saving, !uncertain, loadError == nil else { return false }
        if let original { return original.target != nil && partialRange == nil && !changes.isEmpty }
        return command == .create && calendars.contains { $0.id == calendarID }
    }

    private var changes: [String: JSONValue] {
        guard let original else { return [:] }
        var args: [String: JSONValue] = [:]
        if title != original.title { args["title"] = .string(title.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if start != original.start { args["start"] = .string(start.ISO8601Format()) }
        if end != original.end { args["end"] = .string(end.ISO8601Format()) }
        if location != original.location { args["location"] = .string(location) }
        if notes != original.notes { args["notes"] = .string(notes) }
        return args
    }

    func validationError(at now: Date) -> String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return L10n.text("请填写日程标题") }
        if original == nil && start <= now { return L10n.text("须晚于当前时间") }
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
        guard original == nil, !saving, !uncertain else { return }
        if command == .create && preloadedCalendars && loadError == nil {
            if !enabled {
                loading = false
                loadError = Self.disabledMessage
            }
            return
        }
        error = nil
        loadError = nil
        let previous = selectedRow
        resetResults()
        let revision = generation
        if command == .create { calendars = []; preloadedCalendars = false }
        guard enabled else {
            loading = false
            loadError = Self.disabledMessage
            return
        }
        today = Calendar.current.startOfDay(for: now)
        let initial = CalendarWindow.initial(today: today, selection: previous?.day)
        let request = command == .create
            ? ActionRequest(tool: "calendar_list_calendars", arguments: [:], origin: .launcher, intent: .explicitRequest)
            : initial.request(.later, query: query, groups: selectedIDs)
        let result = await submit(request)
        guard !Task.isCancelled, revision == generation else { return }
        loading = false
        guard result.status == .completed else {
            loadError = failure(result)
            return
        }
        if command == .create {
            calendars = MessageCalendarChoice.writableChoices(result.output)
            if !calendars.contains(where: { $0.id == calendarID }) {
                calendarID = calendars.first(where: \.isDefault)?.id ?? (calendars.count == 1 ? calendars[0].id : "")
            }
            if calendars.isEmpty { loadError = L10n.text("没有可写的日历，请先在系统日历中配置。") }
        } else {
            let rows = result.output?.arrayValue ?? []
            windows[.earlier] = CalendarWindow.adjacent(to: initial.start, direction: .earlier).boundedByToday(today)
            windows[.later] = initial.advanced(.later, rows: rows)
            events = scheduleEvents(rows).sorted { $0.start < $1.start }
            if let previous, !previous.event.eventID.isEmpty {
                let original = previous.event
                let matches = schedule.indices.filter {
                    let event = schedule[$0].event
                    return event.eventID == original.eventID && (!original.recurring || event.occurrence == original.occurrence)
                }
                selection = matches.first { schedule[$0].day == previous.day } ?? matches.first ?? 0
            }
        }
    }

    func save(enabled: Bool, now: Date = Date(), using submit: Submit) async -> Bool {
        guard canSubmit else { return false }
        guard enabled else { loadError = Self.disabledMessage; return false }
        didValidate = true
        error = nil
        guard validationError(at: now) == nil else { return false }
        if let draftSubmission {
            let draft = MessageCalendarDraft(title: title, start: start, end: end, location: location,
                                             calendar: calendarID, notes: notes)
            saving = true
            defer { saving = false }
            let result = await draftSubmission.submit(draft)
            if result.status == .completed {
                draftSubmission.onComplete(result)
                return true
            }
            uncertain = result.status == .pendingVerification
            if uncertain { error = L10n.text("创建结果待核实，请勿重复创建。") }
            else if result.error?.code == .permissionDenied || result.error?.code == .sourceDisabled {
                loadError = failure(result)
            } else { error = failure(result) }
            return false
        }
        let request: ActionRequest
        if let target = original?.target {
            request = ActionRequest(tool: "calendar_update_event", arguments: .object(target.merging(changes) { _, new in new }),
                                    origin: .launcher, intent: .explicitRequest)
        } else {
            let draft = MessageCalendarDraft(title: title, start: start, end: end, location: location,
                                             calendar: calendarID, notes: notes)
            request = ActionRequest(tool: "calendar_create_event", arguments: draft.arguments,
                                    origin: .launcher, intent: .explicitRequest)
        }
        saving = true
        defer { saving = false }
        let result = await submit(request)
        if result.status == .completed { return true }
        uncertain = result.status == .pendingVerification
        if uncertain { error = original == nil ? L10n.text("创建结果待核实，请勿重复创建。") : L10n.text("请在日历中核实操作结果") }
        else if result.error?.code == .permissionDenied || result.error?.code == .sourceDisabled {
            loadError = failure(result)
        } else { error = failure(result) }
        return false
    }

    func submit(_ model: LauncherModel) {
        guard canSubmit else { return }
        Task { @MainActor in
            guard case .calendar(let current) = model.activeForm, current === self else { return }
            let saved = await save(enabled: isEnabled(in: model.app)) { request in
                await model.submitCalendar(request, for: self.command,
                                           bypassSearchCommandDisable: self.draftSubmission != nil)
            }
            guard saved, case .calendar(let current) = model.activeForm, current === self else { return }
            model.closeForm()
            model.showToast(original == nil ? L10n.text("日程已创建") : L10n.text("已保存"), kind: .success)
        }
    }

    func moveSelection(_ delta: Int) {
        if delta != 0, !schedule.indices.contains(selection + delta) {
            requestPage(delta < 0 ? .earlier : .later, moveSelection: true)
            return
        }
        selection = max(0, min(schedule.count - 1, selection + delta))
    }

    func delete(_ event: LauncherCalendarEvent, using submit: Submit) async -> ExecutionResult? {
        guard !saving, selectedEvent?.id == event.id, let target = event.target else { return nil }
        saving = true
        defer { saving = false }
        let result = await submit(ActionRequest(tool: "calendar_delete_event", arguments: .object(target),
                                                origin: .launcher, intent: .explicitRequest))
        if result.status == .completed {
            events.removeAll { $0.id == event.id }
            moveSelection(0)
        }
        return result
    }
}

extension LauncherCalendar {
    private func rebuildSchedule() {
        let window = windows[.later]
        let end = window?.cursor == nil ? window?.start : window?.end
        schedule = CalendarScheduleRow.rows(for: events, from: today, until: end)
    }

    private func scheduleEvents(_ rows: [JSONValue]) -> [LauncherCalendarEvent] {
        rows.compactMap(LauncherCalendarEvent.init).filter { $0.start >= today || $0.end > today }
    }

    func hasPage(_ direction: CalendarDirection) -> Bool { windows[direction] != nil }

    private func resetResults() {
        generation &+= 1
        windows = [:]
        pageRequest = nil
        pageErrors = [:]
        paused = []
        events = []
        selection = 0
        loading = true
    }

    func emptyBoundary(_ direction: CalendarDirection) -> Date? {
        guard paused.contains(direction), let window = windows[direction] else { return nil }
        return direction == .earlier ? window.end : window.start
    }

    func requestPage(_ direction: CalendarDirection, moveSelection: Bool = false) {
        guard !loading, !saving, pageRequest == nil, hasPage(direction) else { return }
        pageRequest = CalendarPageRequest(direction: direction, moveSelection: moveSelection)
    }

    func loadPage(_ request: CalendarPageRequest, using submit: Submit) async {
        let direction = request.direction
        guard request == pageRequest else { return }
        defer { if pageRequest == request { pageRequest = nil } }
        pageErrors[direction] = nil
        paused.remove(direction)
        let selected = selectedRow?.id
        // Skip gaps without scanning an empty calendar (or a missing search term) indefinitely.
        for days in [90, 180, 180] {
            guard !Task.isCancelled, let window = windows[direction] else { return }
            let result = await submit(window.request(direction, query: query, groups: selectedIDs))
            guard !Task.isCancelled, pageRequest == request else { return }
            guard result.status == .completed else {
                if result.error?.code == .permissionDenied || result.error?.code == .sourceDisabled {
                    resetResults()
                    loading = false
                    loadError = failure(result)
                } else {
                    pageErrors[direction] = failure(result)
                    paused.insert(direction)
                }
                return
            }
            let rows = result.output?.arrayValue ?? []
            windows[direction] = window.advanced(direction, rows: rows, days: rows.isEmpty ? days : 30)
                .boundedByToday(today)
            var seen = Set(events.compactMap(\.cursor))
            let additions = scheduleEvents(rows).filter { event in
                guard let cursor = event.cursor else { return true }
                return seen.insert(cursor).inserted
            }
            if !additions.isEmpty {
                merge(additions, direction: direction, move: request.moveSelection && selected == selectedRow?.id)
                return
            }
            // An empty page can still extend an ongoing event past the old range.
            if direction == .later, events.contains(where: { $0.end > window.start }) {
                let count = schedule.count
                rebuildSchedule()
                if schedule.count > count {
                    if request.moveSelection && selected == selectedRow?.id { moveSelection(1) }
                    return
                }
            }
        }
        if hasPage(direction) { paused.insert(direction) }
    }

    private func merge(_ page: [LauncherCalendarEvent], direction: CalendarDirection, move: Bool) {
        let previous = selectedRow?.id
        let earlier = direction == .earlier
        let ordered = earlier ? Array(page.reversed()) : page
        var combined = earlier ? ordered + events : events + ordered
        // An event already underway on the first day can precede the newly loaded history.
        if earlier { combined.sort { $0.start < $1.start } }
        let excess = combined.count - CalendarWindow.capacity
        if excess > 0 {
            if earlier { combined.removeLast(excess) } else { combined.removeFirst(excess) }
            let other: CalendarDirection = earlier ? .later : .earlier
            windows[other] = CalendarWindow.resume(from: earlier ? combined.last! : combined.first!, direction: other)
                .boundedByToday(today)
            paused.remove(other)
            pageErrors[other] = nil
        }
        events = combined
        if let previous, let index = schedule.firstIndex(where: { $0.id == previous }) {
            selection = move ? min(schedule.count - 1, max(0, index + (earlier ? -1 : 1))) : index
        } else {
            let added = Set(page.map(\.id))
            selection = (earlier ? schedule.lastIndex { added.contains($0.event.id) }
                                 : schedule.firstIndex { added.contains($0.event.id) }) ?? 0
        }
    }
}

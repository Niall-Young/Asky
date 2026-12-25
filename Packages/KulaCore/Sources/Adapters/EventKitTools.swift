import AppKit
import Foundation
import EventKit
import Contracts
import ToolService

/// Owns the single EKEventStore. Access is requested only when the user enables the source.
public final class EventKitBridge: @unchecked Sendable {
    private let eventStore = EKEventStore()
    private let accessLock = NSLock()
    private var access = EventStoreAccessState()
    public init() {
        _ = access.observe(calendar: calendarAuthorized, reminders: remindersAuthorized)
    }

    /// Settings may grant access using another store. Refresh this store before using any objects
    /// after a permission transition; refreshSourcesIfNecessary alone does not clear denied data.
    public var store: EKEventStore {
        accessLock.lock()
        defer { accessLock.unlock() }
        if access.observe(calendar: calendarAuthorized, reminders: remindersAuthorized) {
            eventStore.reset()
        }
        return eventStore
    }

    func calendars(for entity: EKEntityType) throws -> [EKCalendar] {
        let store = self.store
        store.refreshSourcesIfNecessary()
        var calendars = store.calendars(for: entity)
        if calendars.isEmpty {
            // One read-only recovery attempt for a stale connection/cache, never retry a write.
            store.reset()
            store.refreshSourcesIfNecessary()
            calendars = store.calendars(for: entity)
        }
        guard !calendars.isEmpty else {
            throw ToolError(.adapterFailure, CoreLocalization.format("系统授权已开启，但 EventKit 未返回%@。无法确认是账户为空还是系统数据连接异常；不能据此断言没有日历或提醒事项。请重新打开 Asky 后重试，并核对系统 App 与 Asky 设置 › 系统权限。", String(describing: CoreLocalization.text(entity == .event ? "日历" : "提醒列表"))))
        }
        return calendars
    }

    public var calendarAuthorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    public var remindersAuthorized: Bool { EKEventStore.authorizationStatus(for: .reminder) == .fullAccess }

    func requireCalendar() throws {
        guard calendarAuthorized else { throw ToolError(.permissionDenied, CoreLocalization.text("未获得日历完全访问权限")) }
    }

    func requireReminders() throws {
        guard remindersAuthorized else { throw ToolError(.permissionDenied, CoreLocalization.text("未获得提醒事项访问权限")) }
    }

    /// Inclusive local calendar days (`yyyy-MM-dd`) covered by an event.
    /// An exclusive midnight end (`00:00:00`) belongs to the previous local day when `end > start`.
    public static func localDaySpan(start: Date, end: Date, timeZone: TimeZone = .current) -> (startDay: String, endDay: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let inclusiveEnd = end > start ? end.addingTimeInterval(-1) : start
        return (formatter.string(from: start), formatter.string(from: max(start, inclusiveEnd)))
    }

    /// Strict half-open overlap check `[eventStart, eventEnd)` against `[rangeStart, rangeEnd)`.
    /// Excludes zero-overlap midnight-adjacent events.
    public static func overlaps(eventStart: Date, eventEnd: Date, rangeStart: Date, rangeEnd: Date) -> Bool {
        eventStart < rangeEnd && eventEnd > rangeStart
    }

    func eventJSON(_ e: EKEvent) -> JSONValue { eventJSON(e, includeNotes: false) }

    func eventJSON(_ e: EKEvent, includeNotes: Bool) -> JSONValue {
        let daySpan = Self.localDaySpan(start: e.startDate, end: e.endDate)
        var o: [String: JSONValue] = [
            "id": .string(e.eventIdentifier ?? ""), "title": .string(e.title ?? ""),
            "start": .string(Args.iso(e.startDate)), "end": .string(Args.iso(e.endDate)),
            "startDay": .string(daySpan.startDay), "endDay": .string(daySpan.endDay),
            "allDay": .bool(e.isAllDay), "calendar": .string(e.calendar?.title ?? ""),
            "application": .string("Apple Calendar"),
            "calendarID": .string(e.calendar?.calendarIdentifier ?? ""),
            "account": .string(e.calendar?.source?.title ?? ""),
            "writable": .bool(e.calendar?.allowsContentModifications ?? false),
            "recurring": .bool(e.hasRecurrenceRules),
            // Identity of a series occurrence; required to modify or delete a non-first occurrence. A single
            // event is identified by its id alone, so this value is only informational for it.
            "occurrence": .string(Args.iso(e.occurrenceDate ?? e.startDate)),
        ]
        if includeNotes, let notes = e.notes, !notes.isEmpty { o["notes"] = .string(notes) }
        if let l = e.location, !l.isEmpty { o["location"] = .string(l) }
        if let tz = e.timeZone { o["timeZone"] = .string(tz.identifier) }
        return .object(o)
    }

    /// Resolves the exact occurrence the caller selected. `event(withIdentifier:)` always returns the
    /// first occurrence of a repeating series, so a later occurrence must be named by `occurrence`.
    func event(id: String, occurrence: Date? = nil, covering: DateInterval? = nil) throws -> EKEvent {
        let store = self.store
        store.refreshSourcesIfNecessary()
        let source = EventKitOccurrenceSource(store: store)
        let chosen = try EventOccurrenceLocator(source: source).locate(id: id, occurrence: occurrence, covering: covering)
        // A single event is resolved by its id alone: no year-wide scan, and a start copied from an
        // earlier search never blocks a read-back after a reschedule.
        guard chosen.inSeries else {
            guard let e = source.event(withID: id) else {
                throw ToolError(.targetNotFound, CoreLocalization.format("找不到日程 %@", String(describing: id)))
            }
            return e
        }
        let window = EventOccurrenceLocator.window(around: chosen.identity.occurrence ?? chosen.start, covering: covering)
        guard let e = source.event(matching: chosen.identity, in: window) else {
            throw ToolError(.targetNotFound, CoreLocalization.format("找不到日程 %@ 在 %@ 的这一场，可能已被修改或删除；请重新调用 calendar_search_events 确认后再试",
                                                                   String(describing: id), Args.iso(chosen.identity.occurrence ?? chosen.start)))
        }
        return e
    }

    /// True when the selected occurrence no longer exists; the rest of a series may still be there.
    func occurrenceIsGone(id: String, occurrence: Date?) -> Bool {
        let store = self.store
        store.refreshSourcesIfNecessary()
        return EventOccurrenceLocator(source: EventKitOccurrenceSource(store: store)).isGone(id: id, occurrence: occurrence)
    }

    func overlapping(start: Date, end: Date, excluding: String? = nil) -> [EKEvent] {
        let pred = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: pred).filter { !$0.isAllDay && $0.eventIdentifier != excluding && $0.availability != .free }
    }
}

extension EventOccurrence {
    init(_ e: EKEvent) {
        self.init(id: e.eventIdentifier ?? "", occurrence: e.occurrenceDate, start: e.startDate, end: e.endDate,
                  repeating: e.hasRecurrenceRules, detached: e.isDetached, title: e.title ?? "", location: e.location ?? "")
    }
}

/// Maps the two reads target selection needs onto `EKEventStore`.
struct EventKitOccurrenceSource: EventOccurrenceSource {
    let store: EKEventStore

    /// The single lookup `event(withIdentifier:)` performs; correct for a single event, first occurrence for a series.
    func event(withID id: String) -> EKEvent? {
        store.event(withIdentifier: id)
    }

    func firstOccurrence(ofID id: String) -> EventOccurrence? {
        event(withID: id).map(EventOccurrence.init)
    }

    func occurrences(ofID id: String, in window: DateInterval) -> [EventOccurrence] {
        events(ofID: id, in: window).map(EventOccurrence.init)
    }

    /// The concrete `EKEvent` of one already-selected occurrence, re-checked by identity.
    func event(matching identity: EventOccurrenceIdentity, in window: DateInterval) -> EKEvent? {
        events(ofID: identity.id, in: window).first { EventOccurrence($0).identity.matches(identity) }
    }

    private func events(ofID id: String, in window: DateInterval) -> [EKEvent] {
        let predicate = store.predicateForEvents(withStart: window.start, end: window.end, calendars: nil)
        return store.events(matching: predicate).filter { $0.eventIdentifier == id }
    }
}

// MARK: Calendar

/// Locks one occurrence of a repeating series; without it an id resolves to the first occurrence.
private let occurrenceProp: JSONValue = ["type": "string", "description": .string(CoreLocalization.text("重复日程必填：calendar_search_events 返回的 occurrence，用于锁定同一系列中的具体场次"))]

/// An unparsable occurrence is an error, never a silent fallback to the first occurrence.
private func occurrenceArgument(_ a: JSONValue) throws -> Date? {
    guard let raw = a["occurrence"], raw.stringValue?.isEmpty == false else { return nil }
    guard let date = Args.date(raw) else {
        throw ToolError(.invalidArguments, CoreLocalization.format("参数 %@ 不是有效日期时间", String(describing: "occurrence")))
    }
    return date
}

/// A range a resolved occurrence may have moved into, so read-back can still find it.
private func requestedRange(_ a: JSONValue) -> DateInterval? {
    guard let start = Args.date(a["start"]) ?? Args.date(a["occurrence"]) else { return nil }
    let end = Args.date(a["end"]) ?? start
    return DateInterval(start: min(start, end), end: max(start, end))
}

/// Confirmation target names the occurrence, so an approved change cannot drift to another one.
private func occurrenceTarget(_ e: EKEvent) -> String {
    let title = "日程「\(e.title ?? "")」"
    guard e.hasRecurrenceRules else { return title }
    return title + " · " + Args.iso(e.occurrenceDate ?? e.startDate)
}

public struct CalendarListTool: ToolAdapter {
    let ek: EventKitBridge
    public init(_ ek: EventKitBridge) { self.ek = ek }

    public var definition: ToolDefinition {
        ToolDefinition(name: "calendar_list_calendars", summary: CoreLocalization.text("列出苹果日历中的实际日历名称、ID、账户、是否可写和系统默认日历；名称不代表其他应用"),
                       inputSchema: Args.schema([:], required: []), source: .calendar, effect: .read,
                       confirmation: .never, externallyExposable: true)
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        try list(includeColors: false)
    }

    public func execute(_ a: JSONValue, requestID: String, origin: CallerOrigin) async throws -> AdapterOutput {
        try list(includeColors: origin == .launcher)
    }

    static func tagColor(_ color: NSColor?) -> JSONValue? {
        guard let rgb = color?.usingColorSpace(.sRGB) else { return nil }
        return .array([rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { .number(Double($0)) })
    }

    private func list(includeColors: Bool) throws -> AdapterOutput {
        try ek.requireCalendar()
        let calendars = try ek.calendars(for: .event)
        let defaultID = ek.store.defaultCalendarForNewEvents?.calendarIdentifier
        return AdapterOutput(output: .array(calendars.map { calendar in
            var item: [String: JSONValue] = [
                "application": "Apple Calendar",
                "id": .string(calendar.calendarIdentifier), "name": .string(calendar.title),
                "account": .string(calendar.source.title), "writable": .bool(calendar.allowsContentModifications),
                "isDefault": .bool(calendar.calendarIdentifier == defaultID)
            ]
            if includeColors { item["colorRGB"] = Self.tagColor(calendar.color) }
            return .object(item)
        }))
    }
}

// Order before limiting. Many occurrences (especially all-day events) can share a start
// time, so a date alone cannot be used to resume a dense page in either direction.
struct CalendarSearchPage {
    let descending: Bool
    let cursor: String?

    static func key(start: Date, calendar: String, id: String, occurrence: Date) -> String {
        [start.ISO8601Format(), calendar, id, occurrence.ISO8601Format()].joined(separator: "\u{1F}")
    }

    func select<T>(_ values: [T], limit: Int, key: (T) -> String) -> [(key: String, value: T)] {
        values.compactMap { value -> (key: String, value: T)? in
            let position = key(value)
            if let cursor, descending ? position >= cursor : position <= cursor { return nil }
            return (position, value)
        }
        .sorted { descending ? $0.key > $1.key : $0.key < $1.key }
        .prefix(limit).map { $0 }
    }
}

public struct CalendarSearchTool: ToolAdapter {
    let ek: EventKitBridge
    public init(_ ek: EventKitBridge) { self.ek = ek }

    public var definition: ToolDefinition {
        ToolDefinition(name: "calendar_search_events", summary: CoreLocalization.text("查询时间范围内的日程，可按关键词过滤；重复日程返回 occurrence，用于指定具体场次"),
                       inputSchema: Args.schema(["start": Args.isoDateProp, "end": Args.isoDateProp,
                                                 "query": Args.stringProp, "limit": Args.intProp,
                                                 "calendarIDs": ["type": "array", "items": Args.stringProp],
                                                 "includeNotes": ["type": "boolean"]], required: ["start", "end"]),
                       source: .calendar, effect: .read, confirmation: .never, externallyExposable: true)
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        try search(a, includeNotes: false, page: nil)
    }

    // Keep event notes out of agent and external MCP results, even if explicitly requested.
    public func execute(_ a: JSONValue, requestID: String, origin: CallerOrigin) async throws -> AdapterOutput {
        let page = origin == .launcher ? a["descending"]?.boolValue.map {
            CalendarSearchPage(descending: $0, cursor: a["cursor"]?.stringValue)
        } : nil
        return try search(a, includeNotes: origin == .launcher && a["includeNotes"]?.boolValue == true, page: page)
    }

    private func search(_ a: JSONValue, includeNotes: Bool, page: CalendarSearchPage?) throws -> AdapterOutput {
        try ek.requireCalendar()
        let start = try Args.requiredDate(a, "start"), end = try Args.requiredDate(a, "end")
        guard end > start, end.timeIntervalSince(start) <= 366 * 86400 else {
            throw ToolError(.invalidArguments, CoreLocalization.text("时间范围无效或超过一年"))
        }
        let q = try Args.string(a["query"], "query", required: false)?.lowercased()
        let limit = Args.int(a["limit"], default: 50, max: 200)
        let calendars = try ek.calendars(for: .event)
        let ids = Set(a["calendarIDs"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        let selected = calendars.filter { ids.contains($0.calendarIdentifier) }
        if !ids.isEmpty && selected.isEmpty { return AdapterOutput(output: []) }
        let predicate = ek.store.predicateForEvents(withStart: start, end: end, calendars: ids.isEmpty ? nil : selected)
        let matches = ek.store.events(matching: predicate)
            .filter { q == nil || ($0.title ?? "").lowercased().contains(q!) || ($0.location ?? "").lowercased().contains(q!) }
        if let page {
            // EventKit returns overlaps. Only the initial window needs events already in progress.
            let candidates = matches.filter {
                EventKitBridge.overlaps(eventStart: $0.startDate, eventEnd: $0.endDate, rangeStart: start, rangeEnd: end)
                    && ($0.startDate >= start || a["includeOngoing"] == true)
            }
            let rows = page.select(candidates, limit: limit) { event in
                CalendarSearchPage.key(start: event.startDate, calendar: event.calendar?.calendarIdentifier ?? "",
                                       id: event.eventIdentifier ?? "", occurrence: event.occurrenceDate ?? event.startDate)
            }
            return AdapterOutput(output: .array(rows.map { row in
                var fields = ek.eventJSON(row.value, includeNotes: includeNotes).objectValue ?? [:]
                fields["cursor"] = .string(row.key)
                return .object(fields)
            }), targets: rows.map { TargetRef(kind: "event", identifier: $0.value.eventIdentifier ?? "") })
        }
        let events = matches
            .filter { EventKitBridge.overlaps(eventStart: $0.startDate, eventEnd: $0.endDate, rangeStart: start, rangeEnd: end) }
            .prefix(limit)
        return AdapterOutput(output: .array(events.map { ek.eventJSON($0, includeNotes: includeNotes) }),
                             targets: events.map { TargetRef(kind: "event", identifier: $0.eventIdentifier ?? "") })
    }
}

public struct CalendarCreateTool: ToolAdapter {
    let ek: EventKitBridge
    public init(_ ek: EventKitBridge) { self.ek = ek }

    public var definition: ToolDefinition {
        ToolDefinition(name: "calendar_create_event", summary: CoreLocalization.text("新建日程（存在冲突时不会直接创建）"),
                       inputSchema: Args.schema(["title": Args.stringProp, "start": Args.isoDateProp, "end": Args.isoDateProp,
                                                 "location": Args.stringProp, "notes": Args.stringProp,
                                                 "calendar": ["type": "string", "description": .string(CoreLocalization.text("日历 ID 或准确名称；先用 calendar_list_calendars 查询。缺省优先默认日历，否则仅在一个可写日历时自动选择"))],
                                                 "allowConflict": ["type": "boolean"]],
                                                required: ["title", "start", "end"]),
                       source: .calendar, effect: .write, writeKind: .create, confirmation: .createDirectOtherwiseConfirm,
                       externallyExposable: true)
    }

    func calendar(_ a: JSONValue) throws -> EKCalendar {
        let selector = try Args.string(a["calendar"], "calendar", required: false)
        let calendars = try ek.calendars(for: .event)
        let id = try CalendarSelection.resolve(selector: selector,
            defaultID: ek.store.defaultCalendarForNewEvents?.calendarIdentifier,
            calendars: calendars.map(CalendarChoice.init))
        guard let cal = calendars.first(where: { $0.calendarIdentifier == id }) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("日历已变化，请调用 calendar_list_calendars 后重新选择"))
        }
        return cal
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        try ek.requireCalendar()
        let title = try Args.requiredString(a, "title")
        let start = try Args.requiredDate(a, "start"), end = try Args.requiredDate(a, "end")
        guard end > start else { throw ToolError(.invalidArguments, CoreLocalization.text("结束时间必须晚于开始时间")) }
        let cal = try calendar(a)
        let clashes = ek.overlapping(start: start, end: end)
        if !clashes.isEmpty && a["allowConflict"]?.boolValue != true {
            throw ToolError(.conflict, CoreLocalization.text("与已有日程冲突：") + clashes.prefix(3).map { $0.title ?? "" }.joined(separator: "、"))
        }
        var changes = ["新建「\(title)」", "\(Args.iso(start)) – \(Args.iso(end))"]
        if let l = a["location"]?.stringValue { changes.append("地点：\(l)") }
        return ConfirmationPreview(target: "苹果日历 ·「\(cal.title)」", changes: changes,
                                   note: clashes.isEmpty ? nil : "与 \(clashes.count) 个日程时间重叠")
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        _ = try await preview(a)
        let e = EKEvent(eventStore: ek.store)
        e.title = try Args.requiredString(a, "title")
        e.startDate = try Args.requiredDate(a, "start")
        e.endDate = try Args.requiredDate(a, "end")
        e.timeZone = .current
        e.location = a["location"]?.stringValue
        e.notes = a["notes"]?.stringValue
        e.calendar = try calendar(a)
        do { try ek.store.save(e, span: .thisEvent, commit: true) } catch {
            throw ToolError(.adapterFailure, CoreLocalization.format("保存日程失败：%@", String(describing: error.localizedDescription)))
        }
        return AdapterOutput(output: ek.eventJSON(e), targets: [TargetRef(kind: "event", identifier: e.eventIdentifier ?? "")])
    }

    public func readback(_ a: JSONValue, output: AdapterOutput?) async -> JSONValue? {
        if let id = output?.targets.first?.identifier, let e = ek.store.event(withIdentifier: id) { return ek.eventJSON(e) }
        // Unknown outcome (timeout / cancel): look for an identical event.
        guard let title = a["title"]?.stringValue, let start = Args.date(a["start"]), let end = Args.date(a["end"]) else { return nil }
        let match = ek.store.events(matching: ek.store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .first { $0.title == title && $0.startDate == start && $0.endDate == end }
        return match.map(ek.eventJSON)
    }
}

public struct CalendarUpdateTool: ToolAdapter {
    let ek: EventKitBridge
    public init(_ ek: EventKitBridge) { self.ek = ek }

    public var definition: ToolDefinition {
        ToolDefinition(name: "calendar_update_event", summary: CoreLocalization.text("修改已有日程（明确请求直接执行；重复日程须传 occurrence 指定场次，仅修改本次）"),
                       inputSchema: Args.schema(["id": Args.stringProp, "occurrence": occurrenceProp, "title": Args.stringProp,
                                                 "start": Args.isoDateProp, "end": Args.isoDateProp, "location": Args.stringProp], required: ["id"]),
                       source: .calendar, effect: .write, writeKind: .modify, confirmation: .explicitDirectOtherwiseConfirm, externallyExposable: true)
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        try ek.requireCalendar()
        let e = try ek.event(id: try Args.requiredString(a, "id"), occurrence: try occurrenceArgument(a), covering: requestedRange(a))
        guard e.calendar?.allowsContentModifications == true else { throw ToolError(.targetReadOnly, CoreLocalization.text("该日程所在日历只读")) }
        for key in ["start", "end"] where a[key] != nil { _ = try Args.requiredDate(a, key) }
        guard (Args.date(a["end"]) ?? e.endDate) > (Args.date(a["start"]) ?? e.startDate) else {
            throw ToolError(.invalidArguments, CoreLocalization.text("结束时间必须晚于开始时间"))
        }
        var changes: [String] = []
        if let t = a["title"]?.stringValue { changes.append("标题：\(e.title ?? "") → \(t)") }
        if let s = Args.date(a["start"]) { changes.append("开始：\(Args.iso(e.startDate)) → \(Args.iso(s))") }
        if let s = Args.date(a["end"]) { changes.append("结束：\(Args.iso(e.endDate)) → \(Args.iso(s))") }
        if let l = a["location"]?.stringValue { changes.append("地点：\(e.location ?? CoreLocalization.text("无")) → \(l)") }
        // Launcher-only notes never appear in an external preview or read-back.
        if a["notes"]?.stringValue != nil { changes.append(CoreLocalization.text("内容")) }
        guard !changes.isEmpty else { throw ToolError(.invalidArguments, CoreLocalization.text("没有要修改的字段")) }
        return ConfirmationPreview(target: occurrenceTarget(e), changes: changes,
                                   note: e.hasRecurrenceRules ? CoreLocalization.text("重复日程：仅修改本次") : nil)
    }

    public func execute(_ a: JSONValue, requestID: String, origin: CallerOrigin) async throws -> AdapterOutput {
        try await update(a, allowNotes: origin == .launcher)
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        try await update(a, allowNotes: false)
    }

    private func update(_ a: JSONValue, allowNotes: Bool) async throws -> AdapterOutput {
        if !allowNotes, a["notes"] != nil { throw ToolError(.invalidArguments, CoreLocalization.text("没有要修改的字段")) }
        _ = try await preview(a)
        // Re-resolved by identity, so the write lands on the same occurrence the confirmation showed.
        let e = try ek.event(id: try Args.requiredString(a, "id"), occurrence: try occurrenceArgument(a), covering: requestedRange(a))
        if let t = a["title"]?.stringValue { e.title = t }
        if let s = Args.date(a["start"]) { e.startDate = s }
        if let s = Args.date(a["end"]) { e.endDate = s }
        if let l = a["location"]?.stringValue { e.location = l }
        if let notes = a["notes"]?.stringValue { e.notes = notes.isEmpty ? nil : notes }
        guard e.endDate > e.startDate else { throw ToolError(.invalidArguments, CoreLocalization.text("结束时间必须晚于开始时间")) }
        do { try ek.store.save(e, span: .thisEvent, commit: true) } catch {
            throw ToolError(.adapterFailure, CoreLocalization.format("修改失败：%@", String(describing: error.localizedDescription)))
        }
        return AdapterOutput(output: ek.eventJSON(e), targets: [TargetRef(kind: "event", identifier: e.eventIdentifier ?? "")])
    }

    public func readback(_ a: JSONValue, output: AdapterOutput?) async -> JSONValue? {
        guard let id = a["id"]?.stringValue else { return nil }
        // The selected occurrence only; the first occurrence of the series must never stand in for it.
        guard let e = try? ek.event(id: id, occurrence: try? occurrenceArgument(a), covering: requestedRange(a)) else { return nil }
        // Only report "completed" when that occurrence really carries the requested values.
        if let notes = a["notes"]?.stringValue, (e.notes ?? "") != notes { return nil }
        guard EventOccurrenceVerification.carries(EventOccurrence(e), title: a["title"]?.stringValue, start: Args.date(a["start"]),
                                                  end: Args.date(a["end"]), location: a["location"]?.stringValue) else { return nil }
        return ek.eventJSON(e)
    }
}

public struct CalendarDeleteTool: ToolAdapter {
    let ek: EventKitBridge
    public init(_ ek: EventKitBridge) { self.ek = ek }

    public var definition: ToolDefinition {
        ToolDefinition(name: "calendar_delete_event", summary: CoreLocalization.text("删除日程（需用户确认；重复日程须传 occurrence 指定场次，仅删除本次）"),
                       inputSchema: Args.schema(["id": Args.stringProp, "occurrence": occurrenceProp], required: ["id"]),
                       source: .calendar, effect: .write, writeKind: .delete, confirmation: .always, externallyExposable: true)
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        try ek.requireCalendar()
        let e = try ek.event(id: try Args.requiredString(a, "id"), occurrence: try occurrenceArgument(a))
        guard e.calendar?.allowsContentModifications == true else { throw ToolError(.targetReadOnly, CoreLocalization.text("该日程所在日历只读")) }
        return ConfirmationPreview(target: occurrenceTarget(e), changes: ["删除 \(Args.iso(e.startDate)) 的这次日程"],
                                   note: e.hasRecurrenceRules ? CoreLocalization.text("重复日程：仅删除本次") : nil)
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        _ = try await preview(a)
        let id = try Args.requiredString(a, "id")
        // Re-resolved by identity, so the removal hits the same occurrence the confirmation showed.
        let e = try ek.event(id: id, occurrence: try occurrenceArgument(a))
        do { try ek.store.remove(e, span: .thisEvent, commit: true) } catch {
            throw ToolError(.adapterFailure, CoreLocalization.format("删除失败：%@", String(describing: error.localizedDescription)))
        }
        return AdapterOutput(output: ["deleted": .string(id)], targets: [TargetRef(kind: "event", identifier: id)])
    }

    public func readback(_ a: JSONValue, output: AdapterOutput?) async -> JSONValue? {
        guard let id = a["id"]?.stringValue else { return nil }
        // Deleting one occurrence leaves the series in place, so only that occurrence proves the delete.
        guard ek.occurrenceIsGone(id: id, occurrence: try? occurrenceArgument(a)) else { return nil }
        return ["deleted": .string(id), "verified": true]
    }
}

// MARK: Reminders

public struct RemindersListTool: ToolAdapter {
    let ek: EventKitBridge
    public init(_ ek: EventKitBridge) { self.ek = ek }

    public var definition: ToolDefinition {
        ToolDefinition(name: "reminders_list", summary: CoreLocalization.text("列出未完成的提醒事项"),
                       inputSchema: Args.schema(["limit": Args.intProp], required: []),
                       source: .reminders, effect: .read, confirmation: .never, externallyExposable: true)
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        try ek.requireReminders()
        let limit = Args.int(a["limit"], default: 50, max: 200)
        _ = try ek.calendars(for: .reminder)
        let pred = ek.store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let items: [JSONValue] = try await withCheckedThrowingContinuation { cont in
            // EventKit invokes this completion handler on a background queue; @Sendable keeps it nonisolated.
            ek.store.fetchReminders(matching: pred) { @Sendable rs in
                guard let rs else {
                    cont.resume(throwing: ToolError(.adapterFailure, CoreLocalization.text("系统提醒事项读取失败，不能据此判断没有提醒事项。请重新打开 Asky 后重试。")))
                    return
                }
                cont.resume(returning: rs.prefix(limit).map { r in
                    var o: [String: JSONValue] = ["id": .string(r.calendarItemIdentifier), "title": .string(r.title ?? ""),
                                                  "list": .string(r.calendar?.title ?? "")]
                    if let d = r.dueDateComponents?.date { o["due"] = .string(Args.iso(d)) }
                    return .object(o)
                })
            }
        }
        return AdapterOutput(output: .array(items))
    }
}

public struct RemindersCreateTool: ToolAdapter {
    let ek: EventKitBridge
    public init(_ ek: EventKitBridge) { self.ek = ek }

    public var definition: ToolDefinition {
        ToolDefinition(name: "reminders_create", summary: CoreLocalization.text("新建提醒事项"),
                       inputSchema: Args.schema(["title": Args.stringProp, "due": Args.isoDateProp, "notes": Args.stringProp],
                                                required: ["title"]),
                       source: .reminders, effect: .write, writeKind: .create, confirmation: .createDirectOtherwiseConfirm,
                       externallyExposable: true)
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        try ek.requireReminders()
        _ = try ek.calendars(for: .reminder)
        guard let cal = ek.store.defaultCalendarForNewReminders(), cal.allowsContentModifications else {
            throw ToolError(.targetReadOnly, CoreLocalization.text("默认提醒列表不可写"))
        }
        var changes = ["新建提醒「\(try Args.requiredString(a, "title"))」"]
        if let d = Args.date(a["due"]) { changes.append("到期：\(Args.iso(d))") }
        return ConfirmationPreview(target: "提醒列表「\(cal.title)」", changes: changes)
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        _ = try await preview(a)
        let r = EKReminder(eventStore: ek.store)
        r.title = try Args.requiredString(a, "title")
        r.notes = a["notes"]?.stringValue
        r.calendar = ek.store.defaultCalendarForNewReminders()
        if let d = Args.date(a["due"]) {
            r.dueDateComponents = Calendar.current.dateComponents(in: .current, from: d)
            r.addAlarm(EKAlarm(absoluteDate: d))
        }
        do { try ek.store.save(r, commit: true) } catch {
            throw ToolError(.adapterFailure, CoreLocalization.format("保存提醒失败：%@", String(describing: error.localizedDescription)))
        }
        var out: [String: JSONValue] = [
            "id": .string(r.calendarItemIdentifier),
            "title": .string(r.title ?? ""),
            "list": .string(r.calendar?.title ?? ""),
        ]
        if let d = r.dueDateComponents?.date { out["due"] = .string(Args.iso(d)) }
        return AdapterOutput(output: .object(out),
                             targets: [TargetRef(kind: "reminder", identifier: r.calendarItemIdentifier)])
    }

    public func readback(_ a: JSONValue, output: AdapterOutput?) async -> JSONValue? {
        guard let id = output?.targets.first?.identifier, let item = ek.store.calendarItem(withIdentifier: id) as? EKReminder else { return nil }
        var out: [String: JSONValue] = [
            "id": .string(id),
            "title": .string(item.title ?? ""),
            "completed": .bool(item.isCompleted),
            "list": .string(item.calendar?.title ?? ""),
        ]
        if let d = item.dueDateComponents?.date { out["due"] = .string(Args.iso(d)) }
        return .object(out)
    }
}

import Contracts
import Foundation

enum CalendarDirection { case earlier, later }

/// Contiguous windows between today and future dates, including pages evicted from memory.
struct CalendarWindow {
    static let limit = 100
    static let capacity = 6 * limit
    let start: Date
    let end: Date
    var cursor: String?
    var includeOngoing = false

    static func initial(today: Date, selection: Date?) -> Self {
        let start = max(today, Calendar.current.startOfDay(for: selection ?? today))
        return Self(start: start, end: shifted(start, days: 30), includeOngoing: true)
    }

    func boundedByToday(_ today: Date) -> Self? {
        guard end > today else { return nil }
        guard start <= today else { return self }
        // Restore overnight events when paging back to the first day.
        return Self(start: today, end: end, cursor: cursor, includeOngoing: true)
    }

    static func adjacent(to date: Date, direction: CalendarDirection, days: Int = 30) -> Self {
        direction == .earlier ? Self(start: shifted(date, days: -days), end: date)
                              : Self(start: date, end: shifted(date, days: days))
    }

    private static func shifted(_ date: Date, days: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: days, to: date)!
    }

    func request(_ direction: CalendarDirection, query: String, groups: Set<String>) -> ActionRequest {
        var args: [String: JSONValue] = [
            "start": .string(start.ISO8601Format()), "end": .string(end.ISO8601Format()),
            "limit": .number(Double(Self.limit)), "includeNotes": true,
            "descending": .bool(direction == .earlier), "includeOngoing": .bool(includeOngoing)
        ]
        if let cursor { args["cursor"] = .string(cursor) }
        if !groups.isEmpty { args["calendarIDs"] = .array(groups.sorted().map(JSONValue.string)) }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty { args["query"] = .string(term) }
        return ActionRequest(tool: "calendar_search_events", arguments: .object(args),
                             origin: .launcher, intent: .explicitRequest)
    }

    func advanced(_ direction: CalendarDirection, rows: [JSONValue], days: Int = 30) -> Self {
        if rows.count == Self.limit, let position = rows.last?["cursor"]?.stringValue, position != cursor {
            var next = self
            next.cursor = position
            return next
        }
        return .adjacent(to: direction == .earlier ? start : end, direction: direction, days: days)
    }

    // Include the boundary second again. The exclusive cursor handles ties within it.
    static func resume(from event: LauncherCalendarEvent, direction: CalendarDirection) -> Self {
        let boundary = direction == .earlier ? event.start.addingTimeInterval(1) : event.start
        var window = adjacent(to: boundary, direction: direction)
        window.cursor = event.cursor
        return window
    }
}

struct CalendarPageRequest: Equatable {
    let id = UUID()
    let direction: CalendarDirection
    let moveSelection: Bool
}

/// A day in the schedule retains the complete occurrence for actions and editing.
struct CalendarScheduleRow: Identifiable {
    enum Span { case single, start, middle, end }
    struct ID: Hashable {
        let occurrence: String
        let day: Date
    }

    let event: LauncherCalendarEvent
    let day: Date
    let span: Span
    var id: ID { ID(occurrence: event.id, day: day) }

    static func rows(for events: [LauncherCalendarEvent], from today: Date, until limit: Date?,
                     calendar: Calendar = .current) -> [Self] {
        var rows: [Self] = []
        for event in events {
            let first = calendar.startOfDay(for: event.start)
            var day = max(first, today)
            // EventKit's end is exclusive, including midnight after an all-day event.
            while limit.map({ day < $0 }) ?? true {
                guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
                let continues = event.end > next
                let span: Span = day == first ? (continues ? .start : .single) : (continues ? .middle : .end)
                rows.append(Self(event: event, day: day, span: span))
                if !continues { break }
                day = next
            }
        }
        return rows.sorted { $0.day < $1.day }
    }
}

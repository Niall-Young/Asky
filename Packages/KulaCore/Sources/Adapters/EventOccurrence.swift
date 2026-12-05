import Foundation
import Contracts

/// One occurrence of a calendar event, reduced to what target selection and read-back need.
///
/// `EKEvent.eventIdentifier` is shared by every occurrence of a repeating series, and
/// `EKEventStore.event(withIdentifier:)` documents that it returns the *first* occurrence, so an id
/// alone can never select a later occurrence. `occurrence` is the date the occurrence was originally
/// scheduled for (`EKEvent.occurrenceDate`, or the start date of a non-repeating event); EventKit keeps
/// it unchanged when an occurrence is detached and moved, which makes it the stable identity.
struct EventOccurrence: Hashable, Sendable {
    let id: String
    let occurrence: Date
    let start: Date
    let end: Date
    let repeating: Bool
    let title: String
    let location: String

    var identity: EventOccurrenceIdentity { EventOccurrenceIdentity(id: id, occurrence: occurrence) }
}

/// The pair that identifies exactly one occurrence inside a series.
struct EventOccurrenceIdentity: Hashable, Sendable {
    let id: String
    let occurrence: Date

    /// Callers hand the occurrence back as an ISO string, which drops sub-second precision.
    func matches(_ other: EventOccurrenceIdentity) -> Bool {
        id == other.id && abs(occurrence.timeIntervalSince(other.occurrence)) < 1
    }
}

/// The two reads target selection needs. The EventKit bridge wraps `EKEventStore`; tests use a fixture
/// that reproduces its documented behaviour (an id resolves to the first occurrence).
protocol EventOccurrenceSource {
    /// What `EKEventStore.event(withIdentifier:)` returns: the first occurrence, or nil when the id is gone.
    func firstOccurrence(ofID id: String) -> EventOccurrence?
    /// Occurrences of `id` intersecting `window`.
    func occurrences(ofID id: String, in window: DateInterval) -> [EventOccurrence]
}

/// Selects the occurrence the caller named, and refuses to guess.
struct EventOccurrenceLocator {
    /// A detached occurrence may have been moved away from the date it was scheduled for, and a caller may
    /// ask to cover a requested new time range, so look a full year around the identity.
    static let searchRadius: TimeInterval = 366 * 86_400
    static let listingSpan: TimeInterval = 366 * 86_400
    static let listedCandidates = 8

    let source: any EventOccurrenceSource

    /// - Parameters:
    ///   - occurrence: identity of the selected occurrence; nil only for a non-repeating event.
    ///   - covering: extra range the occurrence may have moved into (for example a requested new start/end).
    func locate(id: String, occurrence: Date?, covering: DateInterval? = nil) throws -> EventOccurrence {
        guard let first = source.firstOccurrence(ofID: id) else {
            throw ToolError(.targetNotFound, CoreLocalization.format("找不到日程 %@", String(describing: id)))
        }
        guard let occurrence else {
            let candidates = source.occurrences(ofID: id, in: Self.listingWindow(from: first))
            // An id alone cannot tell which occurrence was meant, so a series is never resolved by guessing.
            guard first.repeating || candidates.count > 1 else { return first }
            throw ToolError(.ambiguousTarget, Self.seriesMessage(id: id, candidates: candidates))
        }
        let wanted = EventOccurrenceIdentity(id: id, occurrence: occurrence)
        let matches = source.occurrences(ofID: id, in: Self.window(around: occurrence, covering: covering))
            .filter { $0.identity.matches(wanted) }
        switch matches.count {
        case 1: return matches[0]
        case 0: throw ToolError(.targetNotFound, Self.staleMessage(id: id, occurrence: occurrence))
        default: throw ToolError(.ambiguousTarget, Self.duplicateMessage(id: id, occurrence: occurrence))
        }
    }

    /// True when the selected occurrence is really gone. Deleting one occurrence leaves the rest of the
    /// series in place, so the series id alone can never prove a delete.
    func isGone(id: String, occurrence: Date?) -> Bool {
        guard let occurrence else { return source.firstOccurrence(ofID: id) == nil }
        let wanted = EventOccurrenceIdentity(id: id, occurrence: occurrence)
        return !source.occurrences(ofID: id, in: Self.window(around: occurrence)).contains { $0.identity.matches(wanted) }
    }

    static func window(around occurrence: Date, covering: DateInterval? = nil,
                       radius: TimeInterval = searchRadius) -> DateInterval {
        var lower = occurrence.addingTimeInterval(-radius)
        var upper = occurrence.addingTimeInterval(radius)
        if let covering {
            lower = min(lower, covering.start.addingTimeInterval(-radius))
            upper = max(upper, covering.end.addingTimeInterval(radius))
        }
        return DateInterval(start: lower, end: upper)
    }

    private static func listingWindow(from first: EventOccurrence) -> DateInterval {
        DateInterval(start: first.start.addingTimeInterval(-86_400), duration: listingSpan)
    }

    private static func seriesMessage(id: String, candidates: [EventOccurrence]) -> String {
        let listed = candidates.prefix(listedCandidates).map { Args.iso($0.occurrence) }.joined(separator: "、")
        return CoreLocalization.format("日程 %@ 属于重复系列，只凭 ID 会命中首场；请传入 occurrence 指定要操作的场次（calendar_search_events 返回的 occurrence）。可选场次：%@",
                                      String(describing: id), listed)
    }

    private static func staleMessage(id: String, occurrence: Date) -> String {
        CoreLocalization.format("找不到日程 %@ 在 %@ 的这一场，可能已被修改或删除；请重新调用 calendar_search_events 确认后再试",
                               String(describing: id), Args.iso(occurrence))
    }

    private static func duplicateMessage(id: String, occurrence: Date) -> String {
        CoreLocalization.format("日程 %@ 在 %@ 有多场匹配，无法确定目标；请重新调用 calendar_search_events 确认后再试",
                               String(describing: id), Args.iso(occurrence))
    }
}

/// Read-back check: the stored occurrence must carry exactly the requested values.
enum EventOccurrenceVerification {
    static func carries(_ occurrence: EventOccurrence, title: String?, start: Date?, end: Date?, location: String?) -> Bool {
        if let title, occurrence.title != title { return false }
        if let start, occurrence.start != start { return false }
        if let end, occurrence.end != end { return false }
        if let location, occurrence.location != location { return false }
        return true
    }
}

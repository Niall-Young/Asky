import Testing
import Foundation
import Contracts
@testable import Adapters

/// Counts how often a target resolution scans a window, so "no year-wide scan" is asserted, not assumed.
private final class EnumerationCounter {
    var count = 0
}

/// Reproduces the documented EventKit behaviour the fix has to defend against: an id resolves to the
/// *first* occurrence of a repeating series, never to a later one.
private struct FixtureOccurrenceSource: EventOccurrenceSource {
    var all: [EventOccurrence]
    var enumerations: EnumerationCounter?

    func firstOccurrence(ofID id: String) -> EventOccurrence? {
        all.filter { $0.id == id }.min { $0.start < $1.start }
    }

    func occurrences(ofID id: String, in window: DateInterval) -> [EventOccurrence] {
        enumerations?.count += 1
        return all.filter { $0.id == id && $0.start < window.end && $0.end > window.start }
    }
}

@Suite struct EventOccurrenceTests {
    private static let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 3_600
    private let week: TimeInterval = 7 * 86_400

    private func seriesOccurrence(_ index: Int, id: String = "series",
                                  title: String = "周会", location: String = "会议室") -> EventOccurrence {
        let start = Self.base.addingTimeInterval(Double(index) * week)
        return EventOccurrence(id: id, occurrence: start, start: start, end: start.addingTimeInterval(hour),
                               repeating: true, detached: false, title: title, location: location)
    }

    /// A single event: no series, so `occurrenceDate` is nil and its id alone identifies it.
    private func singleEvent(id: String = "single", start: Date? = nil,
                             title: String = "单次日程", location: String = "会议室") -> EventOccurrence {
        let start = start ?? Self.base
        return EventOccurrence(id: id, occurrence: nil, start: start, end: start.addingTimeInterval(hour),
                               repeating: false, detached: false, title: title, location: location)
    }

    /// Same identity, different current time (a detached series occurrence, or a rescheduled single event).
    private func moved(_ original: EventOccurrence, by offset: TimeInterval) -> EventOccurrence {
        let start = original.start.addingTimeInterval(offset)
        return EventOccurrence(id: original.id, occurrence: original.occurrence, start: start,
                               end: start.addingTimeInterval(hour), repeating: original.repeating,
                               detached: original.detached, title: original.title, location: original.location)
    }

    private func locator(_ all: [EventOccurrence], enumerations: EnumerationCounter? = nil) -> EventOccurrenceLocator {
        EventOccurrenceLocator(source: FixtureOccurrenceSource(all: all, enumerations: enumerations))
    }

    private func code(of locate: () throws -> EventOccurrence) -> ToolErrorCode? {
        do { _ = try locate(); return nil } catch let error as ToolError { return error.code } catch { return .unknownTool }
    }

    @Test func selectsTheNamedOccurrenceInsteadOfTheFirst() throws {
        let all = [seriesOccurrence(0), seriesOccurrence(1), seriesOccurrence(2)]
        let first = try #require(FixtureOccurrenceSource(all: all).firstOccurrence(ofID: "series"))
        #expect(first.start == Self.base)

        let chosen = try locator(all).locate(id: "series", occurrence: seriesOccurrence(1).occurrence)
        #expect(chosen.start == Self.base.addingTimeInterval(week))
        #expect(chosen.start != first.start)
        #expect(chosen.identity.matches(seriesOccurrence(1).identity))
    }

    @Test func repeatingSeriesWithoutOccurrenceIsNeverGuessed() throws {
        let all = [seriesOccurrence(0), seriesOccurrence(1), seriesOccurrence(2)]
        #expect(code(of: { try locator(all).locate(id: "series", occurrence: nil) }) == .ambiguousTarget)

        do { _ = try locator(all).locate(id: "series", occurrence: nil) } catch let error as ToolError {
            #expect(error.message.contains(Args.iso(seriesOccurrence(1).occurrence ?? Self.base)))
        }
    }

    /// Regression: search reports `occurrence` = the old start of a single event. Passing it back after a
    /// reschedule must still resolve and verify that event instead of reporting "not verified".
    @Test func singleEventRescheduleStillResolvesAndVerifiesByID() throws {
        let before = singleEvent()
        let after = moved(before, by: 3 * 86_400)
        let counter = EnumerationCounter()

        // The old occurrence-based identity no longer matches the rescheduled event; only id-based identity does.
        #expect(!after.identity.matches(EventOccurrenceIdentity(id: "single", occurrence: before.start)))
        #expect(after.identity.matches(before.identity))

        let chosen = try locator([after], enumerations: counter).locate(id: "single", occurrence: before.start)
        #expect(!chosen.inSeries)
        #expect(chosen.start == after.start)
        #expect(EventOccurrenceVerification.carries(chosen, title: nil, start: after.start, end: nil, location: nil))
        // A plain event write must not enumerate a year or two of events.
        #expect(counter.count == 0)
        #expect(!locator([after], enumerations: counter).isGone(id: "single", occurrence: before.start))
        #expect(counter.count == 0)
    }

    @Test func plainEventStillResolvesByID() throws {
        let single = [singleEvent()]
        #expect(try locator(single).locate(id: "single", occurrence: nil) == single[0])
        #expect(try locator(single).locate(id: "single", occurrence: single[0].start) == single[0])
        #expect(code(of: { try locator([]).locate(id: "single", occurrence: nil) }) == .targetNotFound)
    }

    @Test func staleTargetsAreRejected() {
        let all = [seriesOccurrence(0), seriesOccurrence(2)]
        // The series still exists, but the selected occurrence is gone.
        #expect(code(of: { try locator(all).locate(id: "series", occurrence: seriesOccurrence(1).occurrence) }) == .targetNotFound)
        #expect(code(of: { try locator(all).locate(id: "series", occurrence: seriesOccurrence(2).occurrence) }) == nil)
        #expect(code(of: { try locator(all).locate(id: "gone", occurrence: seriesOccurrence(1).occurrence) }) == .targetNotFound)
    }

    @Test func detachedOccurrenceKeepsItsIdentityAfterMoving() throws {
        let second = seriesOccurrence(1)
        let all = [seriesOccurrence(0), moved(second, by: 3 * 86_400), seriesOccurrence(2)]
        let chosen = try locator(all).locate(id: "series", occurrence: second.occurrence)
        #expect(chosen.start == second.start.addingTimeInterval(3 * 86_400))
        #expect(chosen.occurrence == second.occurrence)
    }

    /// A detached first occurrence no longer reports rules; it must still never be resolved by id alone.
    @Test func detachedFirstOccurrenceIsNeverResolvedByIDAlone() {
        let detachedFirst = EventOccurrence(id: "series", occurrence: Self.base, start: Self.base.addingTimeInterval(2 * 86_400),
                                            end: Self.base.addingTimeInterval(2 * 86_400 + hour), repeating: false,
                                            detached: true, title: "周会", location: "会议室")
        let all = [detachedFirst, seriesOccurrence(1)]
        #expect(detachedFirst.inSeries)
        #expect(code(of: { try locator(all).locate(id: "series", occurrence: nil) }) == .ambiguousTarget)
        #expect(code(of: { try locator(all).locate(id: "series", occurrence: Self.base) }) == nil)
    }

    @Test func identitySurvivesIsoRoundTrip() throws {
        let all = [seriesOccurrence(0), seriesOccurrence(1)]
        let wanted = try #require(seriesOccurrence(1).occurrence)
        let truncated = Date(timeIntervalSince1970: wanted.timeIntervalSince1970.rounded(.down))
        #expect(try locator(all).locate(id: "series", occurrence: truncated).start == seriesOccurrence(1).start)
    }

    @Test func duplicateIdentitiesAreAmbiguous() {
        let all = [seriesOccurrence(1), seriesOccurrence(1)]
        #expect(code(of: { try locator(all).locate(id: "series", occurrence: seriesOccurrence(1).occurrence) }) == .ambiguousTarget)
    }

    @Test func deleteVerificationNeedsTheSelectedOccurrence() {
        let remaining = [seriesOccurrence(0), seriesOccurrence(2)]
        #expect(locator(remaining).isGone(id: "series", occurrence: seriesOccurrence(1).occurrence))
        #expect(!locator(remaining).isGone(id: "series", occurrence: seriesOccurrence(0).occurrence))
        #expect(locator([]).isGone(id: "series", occurrence: seriesOccurrence(1).occurrence))
        // A series without an occurrence can never be proven deleted.
        #expect(!locator(remaining).isGone(id: "series", occurrence: nil))

        #expect(!locator([singleEvent()]).isGone(id: "single", occurrence: nil))
        #expect(locator([]).isGone(id: "single", occurrence: nil))
    }

    @Test func readbackOnlyAcceptsTheRequestedOccurrence() {
        let untouched = seriesOccurrence(0)
        let changed = EventOccurrence(id: "series", occurrence: untouched.occurrence, start: untouched.start,
                                      end: untouched.end, repeating: true, detached: true,
                                      title: "周会改期", location: "线上")
        #expect(EventOccurrenceVerification.carries(changed, title: "周会改期", start: nil, end: nil, location: "线上"))
        // The first occurrence of the series must never stand in for the changed one.
        #expect(!EventOccurrenceVerification.carries(untouched, title: "周会改期", start: nil, end: nil, location: "线上"))
        #expect(!EventOccurrenceVerification.carries(changed, title: nil, start: nil, end: nil, location: "会议室"))
    }

    @Test func updateAndDeleteAcceptAnOccurrenceArgument() throws {
        let tools = NativeTools(notesFolders: { [] }).adapters(memory: nil)
        for name in ["calendar_update_event", "calendar_delete_event"] {
            let definition = try #require(tools.first { $0.definition.name == name }?.definition)
            #expect(definition.inputSchema["properties"]?["occurrence"] != nil, Comment(rawValue: name))
        }
    }
}

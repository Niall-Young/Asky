import Testing
import Foundation
import Contracts
@testable import Adapters

/// Reproduces the documented EventKit behaviour the fix has to defend against: an id resolves to the
/// *first* occurrence of a repeating series, never to a later one.
private struct FixtureOccurrenceSource: EventOccurrenceSource {
    var all: [EventOccurrence]

    func firstOccurrence(ofID id: String) -> EventOccurrence? {
        all.filter { $0.id == id }.min { $0.start < $1.start }
    }

    func occurrences(ofID id: String, in window: DateInterval) -> [EventOccurrence] {
        all.filter { $0.id == id && $0.start < window.end && $0.end > window.start }
    }
}

@Suite struct EventOccurrenceTests {
    private static let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 3_600
    private let week: TimeInterval = 7 * 86_400

    private func occurrence(_ index: Int, id: String = "series", repeating: Bool = true,
                            title: String = "周会", location: String = "会议室") -> EventOccurrence {
        let start = Self.base.addingTimeInterval(Double(index) * week)
        return EventOccurrence(id: id, occurrence: start, start: start, end: start.addingTimeInterval(hour),
                               repeating: repeating, title: title, location: location)
    }

    /// A detached occurrence: identity stays on the original date, the start has moved.
    private func moved(_ original: EventOccurrence, by offset: TimeInterval) -> EventOccurrence {
        let start = original.start.addingTimeInterval(offset)
        return EventOccurrence(id: original.id, occurrence: original.occurrence, start: start,
                               end: start.addingTimeInterval(hour), repeating: original.repeating,
                               title: original.title, location: original.location)
    }

    private func locator(_ all: [EventOccurrence]) -> EventOccurrenceLocator {
        EventOccurrenceLocator(source: FixtureOccurrenceSource(all: all))
    }

    private func code(of locate: () throws -> EventOccurrence) -> ToolErrorCode? {
        do { _ = try locate(); return nil } catch let error as ToolError { return error.code } catch { return .unknownTool }
    }

    @Test func selectsTheNamedOccurrenceInsteadOfTheFirst() throws {
        let all = [occurrence(0), occurrence(1), occurrence(2)]
        let first = try #require(FixtureOccurrenceSource(all: all).firstOccurrence(ofID: "series"))
        #expect(first.start == Self.base)

        let chosen = try locator(all).locate(id: "series", occurrence: occurrence(1).occurrence)
        #expect(chosen.start == Self.base.addingTimeInterval(week))
        #expect(chosen.start != first.start)
        #expect(chosen.identity.matches(occurrence(1).identity))
    }

    @Test func repeatingSeriesWithoutOccurrenceIsNeverGuessed() throws {
        let all = [occurrence(0), occurrence(1), occurrence(2)]
        #expect(code(of: { try locator(all).locate(id: "series", occurrence: nil) }) == .ambiguousTarget)

        do { _ = try locator(all).locate(id: "series", occurrence: nil) } catch let error as ToolError {
            #expect(error.message.contains(Args.iso(occurrence(1).occurrence)))
        }
    }

    @Test func plainEventStillResolvesByID() throws {
        let single = [occurrence(0, id: "single", repeating: false)]
        #expect(try locator(single).locate(id: "single", occurrence: nil) == single[0])
        #expect(try locator(single).locate(id: "single", occurrence: single[0].start) == single[0])
    }

    @Test func staleTargetsAreRejected() {
        let all = [occurrence(0), occurrence(2)]
        // The series still exists, but the selected occurrence is gone.
        #expect(code(of: { try locator(all).locate(id: "series", occurrence: occurrence(1).occurrence) }) == .targetNotFound)
        #expect(code(of: { try locator(all).locate(id: "series", occurrence: occurrence(2).occurrence) }) == nil)
        #expect(code(of: { try locator(all).locate(id: "gone", occurrence: occurrence(1).occurrence) }) == .targetNotFound)
    }

    @Test func detachedOccurrenceKeepsItsIdentityAfterMoving() throws {
        let second = occurrence(1)
        let all = [occurrence(0), moved(second, by: 3 * 86_400), occurrence(2)]
        let chosen = try locator(all).locate(id: "series", occurrence: second.occurrence)
        #expect(chosen.start == second.start.addingTimeInterval(3 * 86_400))
        #expect(chosen.occurrence == second.occurrence)
    }

    @Test func identitySurvivesIsoRoundTrip() throws {
        let all = [occurrence(0), occurrence(1)]
        let truncated = Date(timeIntervalSince1970: occurrence(1).occurrence.timeIntervalSince1970.rounded(.down))
        #expect(try locator(all).locate(id: "series", occurrence: truncated).start == occurrence(1).start)
    }

    @Test func duplicateIdentitiesAreAmbiguous() {
        let all = [occurrence(1), occurrence(1)]
        #expect(code(of: { try locator(all).locate(id: "series", occurrence: occurrence(1).occurrence) }) == .ambiguousTarget)
    }

    @Test func deleteVerificationNeedsTheSelectedOccurrence() {
        let remaining = [occurrence(0), occurrence(2)]
        #expect(locator(remaining).isGone(id: "series", occurrence: occurrence(1).occurrence))
        #expect(!locator(remaining).isGone(id: "series", occurrence: occurrence(0).occurrence))
        #expect(locator([]).isGone(id: "series", occurrence: occurrence(1).occurrence))

        let plain = [occurrence(0, id: "single", repeating: false)]
        #expect(!locator(plain).isGone(id: "single", occurrence: nil))
        #expect(locator([]).isGone(id: "single", occurrence: nil))
    }

    @Test func readbackOnlyAcceptsTheRequestedOccurrence() {
        let untouched = occurrence(0)
        let changed = EventOccurrence(id: "series", occurrence: untouched.occurrence, start: untouched.start,
                                      end: untouched.end, repeating: true, title: "周会改期", location: "线上")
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

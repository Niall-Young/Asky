import AppKit
import Testing
import Contracts
@testable import Adapters

@Suite struct CalendarSelectionTests {
    let personal = CalendarChoice(id: "personal", name: "个人", account: "iCloud", writable: true)
    let work = CalendarChoice(id: "work", name: "工作", account: "Exchange", writable: true)
    let holidays = CalendarChoice(id: "holidays", name: "节假日", account: "订阅", writable: false)

    @Test func prefersWritableDefault() throws {
        #expect(try CalendarSelection.resolve(selector: nil, defaultID: "work", calendars: [personal, work]) == "work")
    }

    @Test func missingOrReadOnlyDefaultUsesOnlyWritableCalendar() throws {
        for id: String? in [nil, "deleted", "holidays"] {
            #expect(try CalendarSelection.resolve(selector: nil, defaultID: id, calendars: [holidays, personal]) == "personal")
        }
    }

    @Test func multipleCandidatesRequireChoiceAndIncludeRealTargets() {
        do {
            _ = try CalendarSelection.resolve(selector: nil, defaultID: nil, calendars: [personal, work])
            Issue.record("Should require selection")
        } catch let error as ToolError {
            #expect(error.code == .ambiguousTarget)
            #expect(error.message.contains("个人") && error.message.contains("Exchange") && error.message.contains("ID: work"))
        } catch { Issue.record("Unexpected error: \(error)") }
    }

    @Test func explicitNamesAndIDsNeverFallBack() throws {
        #expect(try CalendarSelection.resolve(selector: "工作", defaultID: "personal", calendars: [personal, work]) == "work")
        #expect(try CalendarSelection.resolve(selector: "work", defaultID: nil, calendars: [work]) == "work")
        let missingPrefix = CoreLocalization.format("找不到日历「%@」。", "不存在")
        let missingSeparator = (missingPrefix.hasSuffix(" ") || missingPrefix.hasSuffix("。")) ? "" : "。"
        #expect(throws: ToolError(.targetNotFound, missingPrefix + missingSeparator + CoreLocalization.text("可写日历：") + personal.label)) {
            try CalendarSelection.resolve(selector: "不存在", defaultID: "personal", calendars: [personal])
        }
        #expect(throws: ToolError.self) {
            try CalendarSelection.resolve(selector: "节假日", defaultID: "personal", calendars: [holidays, personal])
        }
    }

    @Test func duplicateNamesNeedID() throws {
        let other = CalendarChoice(id: "other", name: "个人", account: "本机", writable: true)
        #expect(throws: ToolError.self) {
            try CalendarSelection.resolve(selector: "个人", defaultID: nil, calendars: [personal, other])
        }
        #expect(try CalendarSelection.resolve(selector: "other", defaultID: nil, calendars: [personal, other]) == "other")
    }

    @Test func noWritableCalendarGivesRecoveryInstructions() {
        for calendars in [[], [holidays]] {
            do {
                _ = try CalendarSelection.resolve(selector: nil, defaultID: nil, calendars: calendars)
                Issue.record("Should reject unwritable calendars")
            } catch let error as ToolError {
                #expect(error.code == .targetReadOnly)
                #expect(error.message == CoreLocalization.text("没有可写日历，请在系统日历 App 中启用日历账户或创建日历后重试。"))
            } catch { Issue.record("Unexpected error: \(error)") }
        }
    }

    @Test func calendarTagColorUsesSRGBWithoutCalendarAccess() {
        let color = NSColor(srgbRed: 0.25, green: 0.5, blue: 1, alpha: 1)
        #expect(CalendarListTool.tagColor(color) == [0.25, 0.5, 1])
        #expect(CalendarListTool.tagColor(nil) == nil)
    }

    @Test func pagingKeepsTiedStartsAndSeparateOccurrencesInBothDirections() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let keys = (0..<251).map {
            CalendarSearchPage.key(start: start, calendar: "work", id: "series",
                                   occurrence: start.addingTimeInterval(Double($0) * 60))
        }
        for descending in [false, true] {
            var cursor: String?
            var seen: [String] = []
            for _ in 0..<3 {
                let page = CalendarSearchPage(descending: descending, cursor: cursor)
                let rows = page.select(keys.shuffled(), limit: 100) { $0 }
                seen += rows.map(\.value)
                cursor = rows.last?.key
            }
            #expect(seen == (descending ? Array(keys.reversed()) : keys))
        }
    }

    @Test func calendarDiscoveryIsRegisteredAndReadOnly() throws {
        let tools = NativeTools(notesFolders: { [] }).adapters(memory: nil)
        let tool = try #require(tools.first { $0.definition.name == "calendar_list_calendars" })
        #expect(tool.definition.effect == .read)
        #expect(tool.definition.source == .calendar)
        #expect(tool.definition.externallyExposable && tool.definition.agentExposable)
    }
}

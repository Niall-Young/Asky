import Foundation
import Testing
@testable import DirectActions

@Suite struct TimeZoneConverterTests {
    private static func utcDate(year: Int = 2026, month: Int = 1, day: Int = 15, hour: Int = 12, minute: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func utcEightConvertsToBeijingByDefaultAndListsOtherZones() throws {
        let query = try #require(TimeZoneConverter.parse("UTC 8"))
        #expect(query.source.identifier == "UTC")
        #expect(query.hour == 8 && query.minute == 0)
        #expect(query.target.identifier == "Asia/Shanghai")
        #expect(query.showsAllTimeZones)

        let rows = TimeZoneConverter.conversions(query, referenceDate: Self.utcDate())
        #expect(rows.count == TimeZonePresentation.presets.count - 1)
        let first = try #require(rows.first)
        #expect(first.source.formattedTime == "08:00")
        #expect(first.target.identifier == "Asia/Shanghai")
        #expect(first.target.formattedTime == "16:00")
        #expect(first.target.dayOffset == 0)
        #expect(rows.contains { $0.target.identifier == "Asia/Tokyo" && $0.target.formattedTime == "17:00" })
    }

    @Test func configurableDefaultTargetTimeZone() throws {
        let query = try #require(TimeZoneConverter.parse("UTC 8", defaultTarget: "Asia/Tokyo"))
        #expect(query.target.identifier == "Asia/Tokyo")
        let rows = TimeZoneConverter.conversions(query, referenceDate: Self.utcDate(), preferredTarget: "Asia/Tokyo")
        let first = try #require(rows.first)
        #expect(first.target.identifier == "Asia/Tokyo")
        #expect(first.target.formattedTime == "17:00")
        #expect(rows.contains { $0.target.identifier == "Asia/Shanghai" && $0.target.formattedTime == "16:00" })
    }

    @Test func sourceMatchingDefaultFallsBackToNextPreferredZone() throws {
        let query = try #require(TimeZoneConverter.parse("北京时间 8点", defaultTarget: "Asia/Shanghai"))
        #expect(query.source.identifier == "Asia/Shanghai")
        #expect(query.target.identifier == "UTC")
        let rows = TimeZoneConverter.conversions(query, referenceDate: Self.utcDate(), preferredTarget: "Asia/Shanghai")
        #expect(!rows.contains { $0.target.identifier == "Asia/Shanghai" })
        #expect(rows.first?.target.identifier == "UTC")
        #expect(rows.first?.target.formattedTime == "00:00")
    }

    @Test func explicitPairsShowOnlyRequestedTarget() throws {
        let pair1 = try #require(TimeZoneConverter.parse("UTC 8 to Tokyo"))
        #expect(!pair1.showsAllTimeZones)
        let rows1 = TimeZoneConverter.conversions(pair1, referenceDate: Self.utcDate())
        #expect(rows1.count == 1)
        #expect(rows1[0].target.identifier == "Asia/Tokyo")
        #expect(rows1[0].target.formattedTime == "17:00")

        let pair2 = try #require(TimeZoneConverter.parse("UTC 8 转 纽约"))
        let rows2 = TimeZoneConverter.conversions(pair2, referenceDate: Self.utcDate())
        #expect(rows2.count == 1)
        #expect(rows2[0].target.identifier == "America/New_York")
        #expect(rows2[0].target.formattedTime == "03:00")

        let pair3 = try #require(TimeZoneConverter.parse("8:30am PST in Beijing"))
        let rows3 = TimeZoneConverter.conversions(pair3, referenceDate: Self.utcDate())
        #expect(rows3.count == 1)
        #expect(rows3[0].source.formattedTime == "08:30")
        #expect(rows3[0].target.identifier == "Asia/Shanghai")
        #expect(rows3[0].target.formattedTime == "00:30")
        #expect(rows3[0].target.dayOffset == 1)
    }

    @Test func dayOffsetAcrossMidnight() throws {
        let nextDay = try #require(TimeZoneConverter.parse("UTC 20"))
        let nextRows = TimeZoneConverter.conversions(nextDay, referenceDate: Self.utcDate())
        #expect(nextRows.first?.target.formattedTime == "04:00")
        #expect(nextRows.first?.target.dayOffset == 1)

        let prevDay = try #require(TimeZoneConverter.parse("北京 02:00 转 UTC"))
        let prevRows = TimeZoneConverter.conversions(prevDay, referenceDate: Self.utcDate())
        #expect(prevRows.first?.target.formattedTime == "18:00")
        #expect(prevRows.first?.target.dayOffset == -1)
    }

    @Test func chineseAndOffsetFormats() throws {
        let q1 = try #require(TimeZoneConverter.parse("东京 9点半"))
        #expect(q1.source.identifier == "Asia/Tokyo" && q1.hour == 9 && q1.minute == 30)

        let q2 = try #require(TimeZoneConverter.parse("北京 下午3点"))
        #expect(q2.source.identifier == "Asia/Shanghai" && q2.hour == 15 && q2.minute == 0)

        let q3 = try #require(TimeZoneConverter.parse("UTC+8 14:00 -> UTC"))
        let rows3 = TimeZoneConverter.conversions(q3, referenceDate: Self.utcDate())
        #expect(rows3.first?.target.formattedTime == "06:00")

        let q4 = try #require(TimeZoneConverter.parse("UTC+8"))
        #expect(q4.isNow && q4.showsAllTimeZones)

        let q5 = try #require(TimeZoneConverter.parse("14:30Z"))
        #expect(q5.source.identifier == "UTC" && q5.hour == 14 && q5.minute == 30)

        let q6 = try #require(TimeZoneConverter.parse("东京时间"))
        #expect(q6.source.identifier == "Asia/Tokyo" && q6.isNow)
    }

    @Test func naturalLanguageAndUniversalTriggers() throws {
        // Regional & localized timezone names
        let pacific = try #require(TimeZoneConverter.parse("太平洋时间"))
        #expect(pacific.source.identifier == "America/Los_Angeles" && pacific.isNow && pacific.showsAllTimeZones)

        let pacificWithTime = try #require(TimeZoneConverter.parse("太平洋时间 8点"))
        #expect(pacificWithTime.source.identifier == "America/Los_Angeles" && pacificWithTime.hour == 8 && pacificWithTime.minute == 0)

        let eastern = try #require(TimeZoneConverter.parse("东部时间"))
        #expect(eastern.source.identifier == "America/New_York" && eastern.isNow)

        let englishPacific = try #require(TimeZoneConverter.parse("Pacific Time"))
        #expect(englishPacific.source.identifier == "America/Los_Angeles" && englishPacific.isNow)

        // Chinese East/West zone numbers
        let east8 = try #require(TimeZoneConverter.parse("东八区"))
        #expect(east8.source.fixedOffsetSeconds == 8 * 3600 && east8.isNow)

        let west8 = try #require(TimeZoneConverter.parse("西八区 9点"))
        #expect(west8.source.fixedOffsetSeconds == -8 * 3600 && west8.hour == 9 && west8.minute == 0)

        let zeroZone = try #require(TimeZoneConverter.parse("零时区"))
        #expect(zeroZone.source.fixedOffsetSeconds == 0 && zeroZone.isNow)

        // Universal entry keywords & prefixes
        let entry = try #require(TimeZoneConverter.parse("时区"))
        #expect(entry.source.identifier == "Asia/Shanghai" && entry.isNow && entry.showsAllTimeZones)

        let tzPrefix = try #require(TimeZoneConverter.parse("时区 太平洋"))
        #expect(tzPrefix.source.identifier == "America/Los_Angeles" && tzPrefix.isNow)

        let tzTime = try #require(TimeZoneConverter.parse("时区 8:00"))
        #expect(tzTime.source.identifier == "Asia/Shanghai" && tzTime.hour == 8 && tzTime.minute == 0)

        let timeInLondon = try #require(TimeZoneConverter.parse("time in london"))
        #expect(timeInLondon.source.identifier == "Europe/London" && timeInLondon.isNow)

        // Natural Chinese question form
        let askPacific = try #require(TimeZoneConverter.parse("太平洋现在几点"))
        #expect(askPacific.source.identifier == "America/Los_Angeles" && askPacific.isNow)

        let askTokyo = try #require(TimeZoneConverter.parse("东京几点"))
        #expect(askTokyo.source.identifier == "Asia/Tokyo" && askTokyo.isNow)
    }

    @Test(arguments: ["UTC", "北京", "Tokyo", "太平洋", "8", "UTC 25", "UTC 8:60", "UTC 8 extra", "100 USD", "1+1", "UTC to UTC"])
    func nonTimeZoneQueriesStayNil(_ input: String) {
        #expect(TimeZoneConverter.parse(input) == nil)
    }
}

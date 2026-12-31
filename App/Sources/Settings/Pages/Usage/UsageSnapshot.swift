import Foundation
import LocalStore

extension Notification.Name {
    static let usageDidChange = Notification.Name("Asky.usageDidChange")
}

struct UsageCount {
    let display: String
    let exact: String

    init(_ value: Int, locale: Locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? Locale.current.identifier)) {
        let value = max(0, value)
        let number = IntegerFormatStyle<Int>.number.locale(locale)
        exact = value.formatted(number)
        guard value >= 10_000 else {
            display = exact
            return
        }
        // Keep K/M/B/T consistent across languages. Only full counts use the app locale.
        display = value.formatted(number.locale(Locale(identifier: "en_US"))
            .notation(.compactName).grouping(.never)
            .precision(.significantDigits(1...3)).rounded(rule: .toNearestOrAwayFromZero))
    }
}

enum UsagePeriod: CaseIterable {
    case today, week, month, year, all

    var title: String {
        switch self {
        case .today: L10n.text("今天")
        case .week: L10n.format("最近 %d 天", 7)
        case .month: L10n.format("最近 %d 天", 30)
        case .year: L10n.text("最近一年")
        case .all: L10n.text("全部时间")
        }
    }

    func start(ending today: Date, calendar: Calendar) -> Date {
        switch self {
        case .today: today
        case .week: calendar.date(byAdding: .day, value: -6, to: today)!
        case .month: calendar.date(byAdding: .day, value: -29, to: today)!
        case .year: calendar.date(byAdding: .year, value: -1, to: calendar.date(byAdding: .day, value: 1, to: today)!)!
        case .all: .distantPast
        }
    }
}

private func usageSum(_ lhs: Int, _ rhs: Int) -> Int {
    let (sum, overflow) = max(0, lhs).addingReportingOverflow(max(0, rhs))
    return overflow ? .max : sum
}

extension UsageDay {
    var total: Int { usageSum(launcher, questions) }

    var usageMetrics: [TooltipMetric] {
        [TooltipMetric(label: L10n.text("总数"), value: total.formatted()),
         TooltipMetric(label: "Launcher", value: launcher.formatted()),
         TooltipMetric(label: "AI", value: questions.formatted())]
    }
}

/// The dashboard and exported image use the same frozen, Monday-first calendar.
struct UsageSnapshot {
    static let weeks = 20
    enum Activity: CaseIterable {
        case total, launcher, questions

        var title: String {
            switch self {
            case .total: L10n.text("总数")
            case .launcher: L10n.text("启动器")
            case .questions: "AI"
            }
        }
    }

    let activity: Activity
    let period: UsagePeriod
    let launches: Int
    let questions: Int
    let activeDays: Int
    let today: Date
    let days: [UsageDay]
    let canGoBack: Bool
    let calendar: Calendar

    init(records: [UsageDay], period: UsagePeriod, page: Int,
         activity: Activity = .total, now: Date = Date(), calendar: Calendar = Calendar(identifier: .gregorian)) {
        self.period = period
        self.activity = activity
        self.calendar = calendar
        let today = calendar.startOfDay(for: now)
        self.today = today
        let lower = period.start(ending: today, calendar: calendar)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        var byDay: [Date: UsageDay] = [:]
        for record in records where record.date < tomorrow && record.total > 0 {
            let date = calendar.startOfDay(for: record.date)
            var day = byDay[date] ?? UsageDay(date: date)
            day.launcher = usageSum(day.launcher, record.launcher)
            day.questions = usageSum(day.questions, record.questions)
            byDay[date] = day
        }
        let totals = byDay.values.filter { $0.date >= lower }
        launches = totals.reduce(0) { usageSum($0, $1.launcher) }
        questions = totals.reduce(0) { usageSum($0, $1.questions) }
        activeDays = totals.count

        let weekday = (calendar.component(.weekday, from: today) + 5) % 7
        let offset = weekday + (Self.weeks - 1 + page * Self.weeks) * 7
        let first = calendar.date(byAdding: .day, value: -offset, to: today)!
        canGoBack = byDay.keys.contains { $0 < first }
        days = (0..<(Self.weeks * 7)).map { index in
            let date = calendar.date(byAdding: .day, value: index, to: first)!
            return UsageDay(date: date, launcher: byDay[date]?.launcher ?? 0, questions: byDay[date]?.questions ?? 0)
        }
    }

    var range: String {
        let start = days[0].date
        let end = min(today, days[days.count - 1].date)
        return start.formatted(date: .numeric, time: .omitted) + " – " + end.formatted(date: .numeric, time: .omitted)
    }

    func level(_ day: UsageDay) -> Int {
        let count = switch activity {
        case .total: day.total
        case .launcher: day.launcher
        case .questions: day.questions
        }
        return switch count {
        case 0: 0
        case 1...4: 1
        case 5...14: 2
        case 15...29: 3
        default: 4
        }
    }
}

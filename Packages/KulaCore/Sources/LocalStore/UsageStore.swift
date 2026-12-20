import Foundation

/// Calendar days are fixed at recording time, including when the user travels.
public struct UsageDay: Sendable, Equatable {
    public let date: Date
    public var launcher: Int
    public var questions: Int

    public init(date: Date, launcher: Int = 0, questions: Int = 0) {
        self.date = date
        self.launcher = launcher
        self.questions = questions
    }
}

public struct UsageStore: Sendable {
    private let db: Database

    public init(_ db: Database) { self.db = db }

    public func recordLauncherOpen(at date: Date = Date()) throws {
        try db.run("""
            INSERT INTO daily_usage(day, launcher) VALUES(date(?, 'unixepoch', 'localtime'), 1)
            ON CONFLICT(day) DO UPDATE SET launcher = launcher + 1
            """, [date])
    }

    /// Read at local noon to avoid missing midnight during a daylight saving change.
    public func days() throws -> [UsageDay] {
        try db.query("""
            SELECT CAST(strftime('%s', day || ' 12:00:00', 'utc') AS INTEGER) AS noon, launcher, questions
            FROM daily_usage ORDER BY day
            """).compactMap { row in
                guard let date = row.date("noon") else { return nil }
                return UsageDay(date: date, launcher: row.int("launcher") ?? 0, questions: row.int("questions") ?? 0)
            }
    }
}

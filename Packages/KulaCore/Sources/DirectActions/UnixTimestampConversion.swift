import Foundation

/// Resolve the local time once so the card, clipboard and history agree even if the zone changes.
public struct UnixTimestampConversion: Sendable, Equatable {
    public let input: String
    public let output: String
    public let fromDate: Bool

    public init?(_ input: String, timeZone: TimeZone? = nil) {
        let length = input.utf8.count
        let seconds = 946_684_800...4_102_444_800
        self.input = input
        fromDate = length == 19
        if fromDate {
            guard input.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}/#) != nil else { return nil }
            let formatter = Self.formatter(timeZone ?? .current)
            guard let date = formatter.date(from: input), formatter.string(from: date) == input,
                  seconds.contains(Int(date.timeIntervalSince1970)) else { return nil }
            output = String(Int(date.timeIntervalSince1970))
        } else {
            // Never interpret shorter numbers, phone numbers or arithmetic as timestamps.
            guard length == 10 || length == 13, input.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(input) else { return nil }
            let scale = length == 13 ? 1_000 : 1
            guard (seconds.lowerBound * scale...seconds.upperBound * scale).contains(value) else { return nil }
            let date = Date(timeIntervalSince1970: TimeInterval(value / scale))
            output = Self.formatter(timeZone ?? .current).string(from: date)
        }
    }

    private static func formatter(_ zone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.isLenient = false
        return formatter
    }
}

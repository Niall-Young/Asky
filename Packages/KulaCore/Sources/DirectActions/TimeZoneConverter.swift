import Foundation
import Contracts

/// Curated world timezones, flags, and display helpers shared by the launcher, settings, and tests.
public enum TimeZonePresentation {
    public static let defaultIdentifier = "Asia/Shanghai"

    public struct Preset: Sendable, Equatable, Identifiable {
        public let identifier: String
        public let nameKey: String

        public var id: String { identifier }
        public var localizedName: String { CoreLocalization.text(nameKey) }

        public init(identifier: String, nameKey: String) {
            self.identifier = identifier
            self.nameKey = nameKey
        }
    }

    public static let presets: [Preset] = [
        Preset(identifier: "Asia/Shanghai", nameKey: "北京时间"),
        Preset(identifier: "UTC", nameKey: "UTC"),
        Preset(identifier: "America/New_York", nameKey: "纽约"),
        Preset(identifier: "America/Los_Angeles", nameKey: "洛杉矶"),
        Preset(identifier: "Europe/London", nameKey: "伦敦"),
        Preset(identifier: "Asia/Tokyo", nameKey: "东京"),
        Preset(identifier: "Asia/Singapore", nameKey: "新加坡"),
        Preset(identifier: "Asia/Hong_Kong", nameKey: "香港"),
        Preset(identifier: "Asia/Taipei", nameKey: "台北"),
        Preset(identifier: "Asia/Seoul", nameKey: "首尔"),
        Preset(identifier: "Europe/Paris", nameKey: "巴黎"),
        Preset(identifier: "Europe/Berlin", nameKey: "柏林"),
        Preset(identifier: "Australia/Sydney", nameKey: "悉尼"),
        Preset(identifier: "America/Chicago", nameKey: "芝加哥"),
        Preset(identifier: "America/Denver", nameKey: "丹佛"),
        Preset(identifier: "America/Toronto", nameKey: "多伦多"),
        Preset(identifier: "America/Vancouver", nameKey: "温哥华"),
        Preset(identifier: "Asia/Dubai", nameKey: "迪拜"),
        Preset(identifier: "Asia/Bangkok", nameKey: "曼谷"),
        Preset(identifier: "Asia/Kolkata", nameKey: "印度"),
        Preset(identifier: "Pacific/Auckland", nameKey: "奥克兰"),
    ]

    private static let presetByIdentifier: [String: Preset] = Dictionary(
        uniqueKeysWithValues: presets.map { ($0.identifier, $0) }
    )

    public static func normalizedIdentifier(_ identifier: String) -> String {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if presetByIdentifier[trimmed] != nil { return trimmed }
        if TimeZone(identifier: trimmed) != nil { return trimmed }
        return defaultIdentifier
    }

    public static func targetIdentifiers(from sourceIdentifier: String, preferredTarget: String = defaultIdentifier) -> [String] {
        let primary = normalizedIdentifier(preferredTarget)
        var ordered: [String] = []
        for id in [primary] + presets.map(\.identifier) {
            if id != sourceIdentifier, !ordered.contains(id) {
                ordered.append(id)
            }
        }
        return ordered
    }

    public static func name(for identifier: String) -> String {
        if let preset = presetByIdentifier[identifier] { return preset.localizedName }
        if identifier.hasPrefix("UTC") || identifier.hasPrefix("GMT") { return identifier }
        if let last = identifier.split(separator: "/").last {
            return last.replacingOccurrences(of: "_", with: " ")
        }
        return identifier
    }

    public static func offsetText(for timeZone: TimeZone, at date: Date = Date()) -> String {
        let seconds = timeZone.secondsFromGMT(for: date)
        if seconds == 0 { return "UTC" }
        let sign = seconds >= 0 ? "+" : "-"
        let absSeconds = abs(seconds)
        let hours = absSeconds / 3600
        let minutes = (absSeconds % 3600) / 60
        if minutes == 0 {
            return "UTC\(sign)\(hours)"
        }
        return String(format: "UTC%@%d:%02d", sign, hours, minutes)
    }

    public static func dayOffsetText(_ dayOffset: Int) -> String? {
        guard dayOffset != 0 else { return nil }
        if dayOffset > 0 {
            return CoreLocalization.format("+%d天", dayOffset)
        }
        return CoreLocalization.format("%d天", dayOffset)
    }
}

public struct TimeZoneSpec: Sendable, Equatable {
    public var identifier: String
    public var fixedOffsetSeconds: Int?
    public var displayName: String?

    public init(identifier: String, fixedOffsetSeconds: Int? = nil, displayName: String? = nil) {
        self.identifier = identifier
        self.fixedOffsetSeconds = fixedOffsetSeconds
        self.displayName = displayName
    }

    public func resolveTimeZone() -> TimeZone? {
        if let fixedOffsetSeconds {
            return TimeZone(secondsFromGMT: fixedOffsetSeconds)
        }
        if identifier == "UTC" {
            return TimeZone(secondsFromGMT: 0)
        }
        return TimeZone(identifier: identifier)
    }
}

public struct TimeZoneQuery: Sendable, Equatable {
    public var source: TimeZoneSpec
    public var target: TimeZoneSpec
    /// Nil hour/minute represents the current time ("now").
    public var hour: Int?
    public var minute: Int?
    public var showsAllTimeZones: Bool

    public init(source: TimeZoneSpec, target: TimeZoneSpec, hour: Int? = nil, minute: Int? = nil, showsAllTimeZones: Bool = false) {
        self.source = source
        self.target = target
        self.hour = hour
        self.minute = minute
        self.showsAllTimeZones = showsAllTimeZones
    }

    public var isNow: Bool { hour == nil }
}

public struct TimeZoneEndpoint: Sendable, Equatable {
    public var identifier: String
    public var name: String
    public var formattedTime: String
    public var offsetText: String
    public var dayOffset: Int

    public init(identifier: String, name: String, formattedTime: String, offsetText: String, dayOffset: Int = 0) {
        self.identifier = identifier
        self.name = name
        self.formattedTime = formattedTime
        self.offsetText = offsetText
        self.dayOffset = dayOffset
    }

    public var subtitle: String {
        if let badge = TimeZonePresentation.dayOffsetText(dayOffset) {
            return "\(offsetText) · \(badge)"
        }
        return offsetText
    }
}

public struct TimeZoneConversionResult: Sendable, Equatable {
    public var source: TimeZoneEndpoint
    public var target: TimeZoneEndpoint
    public var showsAllTimeZones: Bool

    public init(source: TimeZoneEndpoint, target: TimeZoneEndpoint, showsAllTimeZones: Bool = false) {
        self.source = source
        self.target = target
        self.showsAllTimeZones = showsAllTimeZones
    }
}

/// Parses and converts timezone expressions such as "UTC 8", "8:30 PST to Beijing", "东京 9点", "UTC+8 14:00".
public enum TimeZoneConverter {
    private static let aliases: [String: String] = [
        // Abbreviations
        "utc": "UTC",
        "gmt": "UTC",
        "bjt": "Asia/Shanghai",
        "cst": "Asia/Shanghai",
        "hkt": "Asia/Hong_Kong",
        "sgt": "Asia/Singapore",
        "jst": "Asia/Tokyo",
        "kst": "Asia/Seoul",
        "ict": "Asia/Bangkok",
        "gst": "Asia/Dubai",
        "ist": "Asia/Kolkata",
        "bst": "Europe/London",
        "cet": "Europe/Paris",
        "cest": "Europe/Paris",
        "est": "America/New_York",
        "edt": "America/New_York",
        "et": "America/New_York",
        "pst": "America/Los_Angeles",
        "pdt": "America/Los_Angeles",
        "pt": "America/Los_Angeles",
        "cdt": "America/Chicago",
        "ct": "America/Chicago",
        "mst": "America/Denver",
        "mdt": "America/Denver",
        "mt": "America/Denver",
        "aest": "Australia/Sydney",
        "aedt": "Australia/Sydney",
        "nzst": "Pacific/Auckland",
        "nzdt": "Pacific/Auckland",

        // English cities & regions (spaces stripped or joined)
        "beijing": "Asia/Shanghai",
        "shanghai": "Asia/Shanghai",
        "china": "Asia/Shanghai",
        "hongkong": "Asia/Hong_Kong",
        "taipei": "Asia/Taipei",
        "taiwan": "Asia/Taipei",
        "tokyo": "Asia/Tokyo",
        "japan": "Asia/Tokyo",
        "seoul": "Asia/Seoul",
        "korea": "Asia/Seoul",
        "singapore": "Asia/Singapore",
        "bangkok": "Asia/Bangkok",
        "thailand": "Asia/Bangkok",
        "dubai": "Asia/Dubai",
        "india": "Asia/Kolkata",
        "mumbai": "Asia/Kolkata",
        "delhi": "Asia/Kolkata",
        "london": "Europe/London",
        "paris": "Europe/Paris",
        "france": "Europe/Paris",
        "berlin": "Europe/Berlin",
        "frankfurt": "Europe/Berlin",
        "germany": "Europe/Berlin",
        "newyork": "America/New_York",
        "nyc": "America/New_York",
        "losangeles": "America/Los_Angeles",
        "sanfrancisco": "America/Los_Angeles",
        "seattle": "America/Los_Angeles",
        "chicago": "America/Chicago",
        "denver": "America/Denver",
        "toronto": "America/Toronto",
        "vancouver": "America/Vancouver",
        "sydney": "Australia/Sydney",
        "melbourne": "Australia/Sydney",
        "auckland": "Pacific/Auckland",
        "pacific": "America/Los_Angeles",
        "eastern": "America/New_York",
        "central": "America/Chicago",
        "mountain": "America/Denver",
        "europe": "Europe/Paris",
        "centraleurope": "Europe/Paris",
        "centraleuropean": "Europe/Paris",
        "uk": "Europe/London",
        "britain": "Europe/London",
        "australia": "Australia/Sydney",

        // Chinese cities & regions
        "北京": "Asia/Shanghai",
        "中国": "Asia/Shanghai",
        "上海": "Asia/Shanghai",
        "香港": "Asia/Hong_Kong",
        "台北": "Asia/Taipei",
        "台湾": "Asia/Taipei",
        "东京": "Asia/Tokyo",
        "日本": "Asia/Tokyo",
        "首尔": "Asia/Seoul",
        "韩国": "Asia/Seoul",
        "新加坡": "Asia/Singapore",
        "曼谷": "Asia/Bangkok",
        "泰国": "Asia/Bangkok",
        "迪拜": "Asia/Dubai",
        "印度": "Asia/Kolkata",
        "孟买": "Asia/Kolkata",
        "新德里": "Asia/Kolkata",
        "伦敦": "Europe/London",
        "英国": "Europe/London",
        "巴黎": "Europe/Paris",
        "法国": "Europe/Paris",
        "柏林": "Europe/Berlin",
        "法兰克福": "Europe/Berlin",
        "德国": "Europe/Berlin",
        "中欧": "Europe/Paris",
        "欧洲中部": "Europe/Paris",
        "欧洲": "Europe/Paris",
        "纽约": "America/New_York",
        "美东": "America/New_York",
        "东部": "America/New_York",
        "美国东部": "America/New_York",
        "北美东部": "America/New_York",
        "洛杉矶": "America/Los_Angeles",
        "旧金山": "America/Los_Angeles",
        "硅谷": "America/Los_Angeles",
        "西雅图": "America/Los_Angeles",
        "美西": "America/Los_Angeles",
        "太平洋": "America/Los_Angeles",
        "美国西部": "America/Los_Angeles",
        "美国太平洋": "America/Los_Angeles",
        "北美太平洋": "America/Los_Angeles",
        "芝加哥": "America/Chicago",
        "美中": "America/Chicago",
        "中部": "America/Chicago",
        "美国中部": "America/Chicago",
        "北美中部": "America/Chicago",
        "丹佛": "America/Denver",
        "山地": "America/Denver",
        "美国山地": "America/Denver",
        "北美山地": "America/Denver",
        "多伦多": "America/Toronto",
        "温哥华": "America/Vancouver",
        "悉尼": "Australia/Sydney",
        "墨尔本": "Australia/Sydney",
        "澳洲": "Australia/Sydney",
        "澳大利亚": "Australia/Sydney",
        "澳东": "Australia/Sydney",
        "澳大利亚东部": "Australia/Sydney",
        "澳洲东部": "Australia/Sydney",
        "奥克兰": "Pacific/Auckland",
        "新西兰": "Pacific/Auckland",
        "协调世界时": "UTC",
        "世界标准": "UTC",
        "格林尼治": "UTC",
        "格林威治": "UTC",
    ]

    /// Dynamic lookup from Foundation's localized timezone names (zh-Hans and en) for all presets.
    private static let localizedZoneNames: [String: String] = {
        var map: [String: String] = [:]
        let locales = [Locale(identifier: "zh_Hans"), Locale(identifier: "en_US_POSIX")]
        let styles: [TimeZone.NameStyle] = [.generic, .standard, .daylightSaving]
        for preset in TimeZonePresentation.presets {
            guard let tz = TimeZoneSpec(identifier: preset.identifier).resolveTimeZone() else { continue }
            for locale in locales {
                for style in styles {
                    if let name = tz.localizedName(for: style, locale: locale)?.lowercased(), !name.isEmpty {
                        map[name] = preset.identifier
                        map[name.replacingOccurrences(of: " ", with: "")] = preset.identifier
                    }
                }
            }
        }
        return map
    }()

    private static let explicitZoneSuffixes = [
        "标准时间", "夏令时间", "夏令时", "冬令时", "时间", "时区",
        "standardtime", "daylighttime", "time",
    ]

    private static let multiWordPhrases: [(pattern: String, replacement: String)] = [
        ("new york", "newyork"),
        ("los angeles", "losangeles"),
        ("san francisco", "sanfrancisco"),
        ("hong kong", "hongkong"),
        ("central european", "centraleuropean"),
        ("central europe", "centraleurope"),
        ("standard time", "standardtime"),
        ("daylight time", "daylighttime"),
    ]

    private static let universalEntryKeywords: Set<String> = [
        "时区", "世界时间", "世界时钟", "全球时间", "当前时间", "现在时间", "tz", "timezone", "worldclock",
    ]

    private static let entryPrefixes = [
        "时区 ", "世界时间 ", "tz ", "timezone ", "time in ", "time ",
    ]

    /// Parses timezone conversion queries.
    /// Examples: "UTC 8", "太平洋时间", "时区", "东八区 9点", "UTC 8 to Tokyo", "东京现在几点".
    public static func parse(_ input: String, defaultTarget: String = TimeZonePresentation.defaultIdentifier) -> TimeZoneQuery? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Normalize full-width colons/spaces/signs and common multi-word phrases.
        var normalized = trimmed
            .replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "＋", with: "+")
            .replacingOccurrences(of: "－", with: "-")
            .replacingOccurrences(of: "　", with: " ")

        // 1. Universal entry keyword ("时区", "世界时间", "tz", "timezone", "world clock")
        let compactLower = normalized.lowercased().replacingOccurrences(of: " ", with: "")
        if universalEntryKeywords.contains(compactLower) {
            let sourceID = TimeZonePresentation.normalizedIdentifier(defaultTarget)
            let targetID = TimeZonePresentation.targetIdentifiers(
                from: sourceID,
                preferredTarget: sourceID
            ).first ?? "UTC"
            return TimeZoneQuery(
                source: TimeZoneSpec(identifier: sourceID),
                target: TimeZoneSpec(identifier: targetID),
                hour: nil,
                minute: nil,
                showsAllTimeZones: true
            )
        }

        // 2. Entry prefix ("时区 太平洋", "时区 8:00", "tz tokyo", "time in london")
        var hadEntryPrefix = false
        for prefix in entryPrefixes {
            if normalized.lowercased().hasPrefix(prefix) {
                let rest = String(normalized.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty {
                    normalized = rest
                    hadEntryPrefix = true
                    break
                }
            }
        }
        if !hadEntryPrefix, normalized.hasPrefix("时区"), normalized.count > 2 {
            let rest = String(normalized.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty {
                normalized = rest
                hadEntryPrefix = true
            }
        }

        // If user typed "时区 8:00" or "tz 14:30" (prefix + time only), interpret in default timezone.
        if hadEntryPrefix, let onlyTime = parseTime(normalized) {
            let sourceID = TimeZonePresentation.normalizedIdentifier(defaultTarget)
            let targetID = TimeZonePresentation.targetIdentifiers(
                from: sourceID,
                preferredTarget: sourceID
            ).first ?? "UTC"
            return TimeZoneQuery(
                source: TimeZoneSpec(identifier: sourceID),
                target: TimeZoneSpec(identifier: targetID),
                hour: onlyTime.hour,
                minute: onlyTime.minute,
                showsAllTimeZones: true
            )
        }

        for (pattern, replacement) in multiWordPhrases {
            normalized = normalized.replacingOccurrences(of: pattern, with: replacement, options: .caseInsensitive)
        }

        // Normalize natural Chinese question suffixes: "太平洋现在几点", "东京几点了" -> "太平洋 现在"
        for questionSuffix in ["现在几点了", "现在几点钟", "现在几点", "几点了", "几点钟", "几点"] {
            if normalized.hasSuffix(questionSuffix), normalized.count > questionSuffix.count {
                let prefix = String(normalized.dropLast(questionSuffix.count)).trimmingCharacters(in: .whitespaces)
                if !prefix.isEmpty {
                    normalized = "\(prefix) 现在"
                    break
                }
            }
        }

        // Normalize "<zone> time" (two tokens) into "<zone>time" so "Pacific Time" / "London time" trigger standalone.
        let spaceParts = normalized.split(whereSeparator: \.isWhitespace).map(String.init)
        if spaceParts.count == 2, ["time", "standardtime", "daylighttime"].contains(spaceParts[1].lowercased()) {
            normalized = spaceParts[0] + spaceParts[1]
        }

        // Check for explicit target separator: "to", "in", "->", "→", "=", "转", "换成", "换算成", "换算"
        if let (lhs, rhs) = splitTargetPair(normalized) {
            guard let targetZone = parseZone(rhs),
                  let (sourceZone, parsedTime) = parseSourceAndTime(lhs, allowStandaloneNow: true) else {
                return nil
            }
            if sourceZone.identifier == targetZone.identifier, sourceZone.fixedOffsetSeconds == targetZone.fixedOffsetSeconds {
                return nil
            }
            return TimeZoneQuery(
                source: sourceZone,
                target: targetZone,
                hour: parsedTime?.hour,
                minute: parsedTime?.minute,
                showsAllTimeZones: false
            )
        }

        // Single-source query
        guard let (sourceZone, parsedTime) = parseSourceAndTime(normalized, allowStandaloneNow: hadEntryPrefix) else {
            return nil
        }
        let targetID = TimeZonePresentation.targetIdentifiers(
            from: sourceZone.identifier,
            preferredTarget: defaultTarget
        ).first ?? TimeZonePresentation.defaultIdentifier
        return TimeZoneQuery(
            source: sourceZone,
            target: TimeZoneSpec(identifier: targetID),
            hour: parsedTime?.hour,
            minute: parsedTime?.minute,
            showsAllTimeZones: true
        )
    }

    public static func conversions(
        _ query: TimeZoneQuery,
        referenceDate: Date = Date(),
        preferredTarget: String? = nil
    ) -> [TimeZoneConversionResult] {
        guard let sourceTZ = query.source.resolveTimeZone() else { return [] }
        let instant = resolveInstant(query: query, sourceTimeZone: sourceTZ, referenceDate: referenceDate)

        var sourceCalendar = Calendar(identifier: .gregorian)
        sourceCalendar.timeZone = sourceTZ
        let sourceDay = sourceCalendar.dateComponents([.year, .month, .day], from: instant)
        let sourceTime = formatTime(instant, in: sourceTZ)
        let sourceOffset = TimeZonePresentation.offsetText(for: sourceTZ, at: instant)
        let sourceEndpoint = TimeZoneEndpoint(
            identifier: query.source.identifier,
            name: query.source.displayName ?? TimeZonePresentation.name(for: query.source.identifier),
            formattedTime: sourceTime,
            offsetText: sourceOffset,
            dayOffset: 0
        )

        let targetSpecs: [TimeZoneSpec]
        if query.showsAllTimeZones {
            let primary = preferredTarget ?? query.target.identifier
            targetSpecs = TimeZonePresentation.targetIdentifiers(
                from: query.source.identifier,
                preferredTarget: primary
            ).map { TimeZoneSpec(identifier: $0) }
        } else {
            targetSpecs = [query.target]
        }

        return targetSpecs.compactMap { spec in
            guard let targetTZ = spec.resolveTimeZone() else { return nil }
            let targetTime = formatTime(instant, in: targetTZ)
            let targetOffset = TimeZonePresentation.offsetText(for: targetTZ, at: instant)
            let dayOffset = calendarDayOffset(from: sourceDay, instant: instant, targetTimeZone: targetTZ)
            let targetEndpoint = TimeZoneEndpoint(
                identifier: spec.identifier,
                name: spec.displayName ?? TimeZonePresentation.name(for: spec.identifier),
                formattedTime: targetTime,
                offsetText: targetOffset,
                dayOffset: dayOffset
            )
            return TimeZoneConversionResult(
                source: sourceEndpoint,
                target: targetEndpoint,
                showsAllTimeZones: query.showsAllTimeZones
            )
        }
    }

    // MARK: - Parsing Helpers

    private struct ParsedTime {
        let hour: Int
        let minute: Int
    }

    private static func splitTargetPair(_ text: String) -> (String, String)? {
        // Symbol / Chinese separators (may appear with or without spaces)
        for sep in ["换算成", "换算", "换成", "->", "→", "="] {
            if let range = text.range(of: sep) {
                let lhs = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                let rhs = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !lhs.isEmpty, !rhs.isEmpty { return (lhs, rhs) }
            }
        }
        // "转" separator
        if let range = text.range(of: "转") {
            let lhs = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let rhs = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !lhs.isEmpty, !rhs.isEmpty { return (lhs, rhs) }
        }
        // Word separators " to " / " in "
        let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        for (index, token) in tokens.enumerated() where index > 0 && index < tokens.count - 1 {
            let lower = token.lowercased()
            if lower == "to" || lower == "in" {
                let lhs = tokens[..<index].joined(separator: " ")
                let rhs = tokens[(index + 1)...].joined(separator: " ")
                return (lhs, rhs)
            }
        }
        return nil
    }

    private static func parseSourceAndTime(_ text: String, allowStandaloneNow: Bool) -> (TimeZoneSpec, ParsedTime?)? {
        // Support ISO-like "08:00Z" / "14:30Z"
        if text.hasSuffix("Z") || text.hasSuffix("z"), !text.contains(where: \.isWhitespace) {
            let timePart = String(text.dropLast())
            if timePart.contains(":"), let parsed = parseTime(timePart) {
                return (TimeZoneSpec(identifier: "UTC"), parsed)
            }
        }

        // Split whitespace tokens, and also handle glued Chinese zone + time like "东京9点" or "北京时间14:00".
        let rawTokens = tokenize(text)
        guard !rawTokens.isEmpty else { return nil }

        // Single token:
        // - In explicit pair ("UTC to Beijing") or with entry prefix ("时区 太平洋"), allow standalone zone as "now"
        // - Otherwise allow explicit time/zone suffixes ("太平洋时间", "东京时区", "PacificTime"),
        //   Chinese zone numbers ("东八区", "西八区", "零时区"), or signed offsets ("UTC+8", "GMT-5")
        if rawTokens.count == 1 {
            let token = rawTokens[0]
            if let zone = parseZone(token) {
                if allowStandaloneNow || hasExplicitZoneSuffix(token) || zone.fixedOffsetSeconds != nil {
                    return (zone, nil)
                }
            }
            return nil
        }

        // Merge "8 am" / "8:30 pm" into a single time token
        let tokens = mergeMeridiemTokens(rawTokens)
        guard tokens.count == 2 else { return nil }

        let a = tokens[0]
        let b = tokens[1]

        // "<zone> <time|now>"
        if let zone = parseZone(a) {
            if isNowKeyword(b) { return (zone, nil) }
            if let time = parseTime(b) { return (zone, time) }
        }
        // "<time|now> <zone>"
        if let zone = parseZone(b) {
            if isNowKeyword(a) { return (zone, nil) }
            if let time = parseTime(a) { return (zone, time) }
        }
        return nil
    }

    private static func tokenize(_ text: String) -> [String] {
        let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
        if parts.count > 1 { return parts }
        guard let only = parts.first else { return [] }

        // Do not split if the whole token is already a known zone like "太平洋时间", "东八区", or "UTC+8".
        if parseZone(only) != nil { return [only] }

        // Try splitting at every boundary where one side is a valid zone and the other is a valid time or "now".
        for idx in only.indices.dropFirst() {
            let left = String(only[..<idx])
            let right = String(only[idx...])
            if parseZone(left) != nil, isNowKeyword(right) || parseTime(right) != nil {
                return [left, right]
            }
            if parseZone(right) != nil, isNowKeyword(left) || parseTime(left) != nil {
                return [left, right]
            }
        }
        return [only]
    }

    private static func mergeMeridiemTokens(_ tokens: [String]) -> [String] {
        var result: [String] = []
        var i = 0
        while i < tokens.count {
            if i + 1 < tokens.count {
                let nextLower = tokens[i + 1].lowercased()
                if nextLower == "am" || nextLower == "pm" {
                    result.append(tokens[i] + nextLower)
                    i += 2
                    continue
                }
                let curr = tokens[i]
                if ["上午", "早上", "凌晨", "中午", "下午", "晚上", "傍晚"].contains(curr) {
                    result.append(curr + tokens[i + 1])
                    i += 2
                    continue
                }
            }
            result.append(tokens[i])
            i += 1
        }
        return result
    }

    private static func isNowKeyword(_ token: String) -> Bool {
        let lower = token.lowercased()
        return lower == "now" || lower == "现在" || lower == "当前" || lower == "当前时间"
    }

    private static func hasExplicitZoneSuffix(_ token: String) -> Bool {
        let lower = token.lowercased()
        if explicitZoneSuffixes.contains(where: { lower.hasSuffix($0) && lower.count > $0.count }) {
            return true
        }
        return localizedZoneNames[lower] != nil
    }

    private static func parseZone(_ token: String) -> TimeZoneSpec? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        // 1. Fixed offset: UTC+8, UTC-5, UTC+05:30, GMT+8, GMT-4
        if let fixed = parseFixedOffset(trimmed) {
            return fixed
        }

        // 2. Chinese East/West zone numbers: 东八区, 东8区, 西八区, 西5区, 零时区, 0时区
        if let zhOffset = parseChineseOffsetZone(trimmed) {
            return zhOffset
        }

        // 3. Direct alias or Foundation localized timezone name
        if let id = aliases[lower] ?? localizedZoneNames[lower] {
            return TimeZoneSpec(identifier: id)
        }

        // 4. Strip explicit time/zone suffixes ("太平洋时间" -> "太平洋", "日本标准时间" -> "日本", "PacificTime" -> "pacific")
        for suffix in explicitZoneSuffixes where lower.hasSuffix(suffix) && lower.count > suffix.count {
            let stem = String(lower.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            if let id = aliases[stem] ?? localizedZoneNames[stem] {
                return TimeZoneSpec(identifier: id)
            }
            if let fixed = parseFixedOffset(stem) {
                return fixed
            }
            if let zhOffset = parseChineseOffsetZone(stem) {
                return zhOffset
            }
        }

        // 5. Direct IANA identifier (must contain "/" to avoid matching random English words)
        if trimmed.contains("/"), let tz = TimeZone(identifier: trimmed) {
            return TimeZoneSpec(identifier: tz.identifier)
        }

        return nil
    }

    private static func parseChineseOffsetZone(_ token: String) -> TimeZoneSpec? {
        if token == "零时区" || token == "0时区" || token == "零区" {
            return TimeZoneSpec(identifier: "UTC", fixedOffsetSeconds: 0, displayName: "UTC")
        }
        guard token.hasSuffix("区"), token.count >= 3 else { return nil }
        let dir = token.first
        guard dir == "东" || dir == "西" else { return nil }
        var body = String(token.dropFirst().dropLast())
        if body.hasSuffix("时") { body = String(body.dropLast()) }
        let chineseNums: [String: Int] = [
            "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6,
            "七": 7, "八": 8, "九": 9, "十": 10, "十一": 11, "十二": 12,
        ]
        guard let hours = Int(body) ?? chineseNums[body], (1...12).contains(hours) else { return nil }
        let isEast = dir == "东"
        let seconds = hours * 3600 * (isEast ? 1 : -1)
        let label = "UTC\(isEast ? "+" : "-")\(hours)"
        return TimeZoneSpec(identifier: label, fixedOffsetSeconds: seconds, displayName: "\(dir!)\(hours)区")
    }

    private static func parseFixedOffset(_ token: String) -> TimeZoneSpec? {
        let upper = token.uppercased()
        let pattern = #"^(?:UTC|GMT)([+-])([0-9]{1,2})(?::([0-9]{2}))?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: upper, range: NSRange(upper.startIndex..., in: upper)),
              let signRange = Range(match.range(at: 1), in: upper),
              let hourRange = Range(match.range(at: 2), in: upper),
              let hours = Int(upper[hourRange]) else { return nil }
        let minutes: Int
        if let minRange = Range(match.range(at: 3), in: upper) {
            guard let m = Int(upper[minRange]), [0, 15, 30, 45].contains(m) else { return nil }
            minutes = m
        } else {
            minutes = 0
        }
        let isPositive = upper[signRange] == "+"
        let signedHours = isPositive ? hours : -hours
        guard signedHours >= -12, signedHours <= 14 else { return nil }
        if signedHours == 14 && minutes > 0 { return nil }
        if signedHours == -12 && minutes > 0 { return nil }
        let totalSeconds = (hours * 3600 + minutes * 60) * (isPositive ? 1 : -1)
        let label: String
        if totalSeconds == 0 {
            label = "UTC"
        } else if minutes == 0 {
            label = "UTC\(isPositive ? "+" : "-")\(hours)"
        } else {
            label = String(format: "UTC%@%d:%02d", isPositive ? "+" : "-", hours, minutes)
        }
        return TimeZoneSpec(identifier: label, fixedOffsetSeconds: totalSeconds, displayName: label)
    }

    private static func parseTime(_ token: String) -> ParsedTime? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Chinese period + time: 上午8点, 下午3点半, 晚上8点30分, 8点, 8点半, 14点15
        if let zh = parseChineseTime(trimmed) {
            return zh
        }

        // 2. 12-hour or 24-hour ASCII time: 8, 08, 14, 8:30, 08:30, 8am, 8:30pm
        let lower = trimmed.lowercased()
        let pattern = #"^([0-9]{1,2})(?::([0-9]{2}))?(am|pm)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
              let hourRange = Range(match.range(at: 1), in: lower),
              let rawHour = Int(lower[hourRange]) else { return nil }

        let minute: Int
        if let minRange = Range(match.range(at: 2), in: lower) {
            guard let m = Int(lower[minRange]), (0...59).contains(m) else { return nil }
            minute = m
        } else {
            minute = 0
        }

        if let merRange = Range(match.range(at: 3), in: lower) {
            let mer = lower[merRange]
            guard (1...12).contains(rawHour) else { return nil }
            let hour24: Int
            if mer == "am" {
                hour24 = rawHour == 12 ? 0 : rawHour
            } else {
                hour24 = rawHour == 12 ? 12 : rawHour + 12
            }
            return ParsedTime(hour: hour24, minute: minute)
        }

        guard (0...23).contains(rawHour) else { return nil }
        return ParsedTime(hour: rawHour, minute: minute)
    }

    private static func parseChineseTime(_ text: String) -> ParsedTime? {
        let pattern = #"^(上午|早上|凌晨|中午|下午|晚上|傍晚)?([0-9]{1,2})(?:点|时)(半|([0-9]{1,2})分?)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let hourRange = Range(match.range(at: 2), in: text),
              var hour = Int(text[hourRange]) else { return nil }

        let minute: Int
        if let tailRange = Range(match.range(at: 3), in: text) {
            let tail = String(text[tailRange])
            if tail == "半" {
                minute = 30
            } else if let minRange = Range(match.range(at: 4), in: text),
                      let m = Int(text[minRange]), (0...59).contains(m) {
                minute = m
            } else {
                return nil
            }
        } else {
            minute = 0
        }

        if let periodRange = Range(match.range(at: 1), in: text) {
            let period = String(text[periodRange])
            switch period {
            case "下午", "晚上", "傍晚":
                guard (1...12).contains(hour) else { return nil }
                if hour < 12 { hour += 12 }
            case "中午":
                guard (11...13).contains(hour) || (1...2).contains(hour) else { return nil }
                if hour <= 2 { hour += 12 }
            case "上午", "早上", "凌晨":
                guard (0...12).contains(hour) else { return nil }
                if period == "凌晨" && hour == 12 { hour = 0 }
            default:
                break
            }
        }

        guard (0...23).contains(hour) else { return nil }
        return ParsedTime(hour: hour, minute: minute)
    }

    // MARK: - Conversion Helpers

    private static func resolveInstant(query: TimeZoneQuery, sourceTimeZone: TimeZone, referenceDate: Date) -> Date {
        guard let hour = query.hour, let minute = query.minute else {
            return referenceDate
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = sourceTimeZone
        var components = cal.dateComponents([.year, .month, .day], from: referenceDate)
        components.hour = hour
        components.minute = minute
        components.second = 0
        return cal.date(from: components) ?? referenceDate
    }

    private static func formatTime(_ date: Date, in timeZone: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
    }

    private static func calendarDayOffset(from sourceDay: DateComponents, instant: Date, targetTimeZone: TimeZone) -> Int {
        var targetCal = Calendar(identifier: .gregorian)
        targetCal.timeZone = targetTimeZone
        let targetDay = targetCal.dateComponents([.year, .month, .day], from: instant)

        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let sDate = utcCal.date(from: DateComponents(year: sourceDay.year, month: sourceDay.month, day: sourceDay.day)),
              let tDate = utcCal.date(from: DateComponents(year: targetDay.year, month: targetDay.month, day: targetDay.day)) else {
            return 0
        }
        return utcCal.dateComponents([.day], from: sDate, to: tDate).day ?? 0
    }
}

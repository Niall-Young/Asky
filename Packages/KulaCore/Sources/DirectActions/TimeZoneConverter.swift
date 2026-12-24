import Foundation
import Contracts

/// Curated world timezones and display helpers shared by the launcher, settings, and tests.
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
        if let regionCode = TimeZoneData.regionCodeByTimeZone[identifier],
           let localizedRegion = Locale.current.localizedString(forRegionCode: regionCode),
           !localizedRegion.isEmpty {
            return localizedRegion
        }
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

    public static func differenceText(from source: TimeZone, to target: TimeZone, at date: Date = Date()) -> String {
        let diffMinutes = (target.secondsFromGMT(for: date) - source.secondsFromGMT(for: date)) / 60
        if diffMinutes == 0 { return "0h" }
        let sign = diffMinutes > 0 ? "+" : "-"
        let absMinutes = abs(diffMinutes)
        let hours = absMinutes / 60
        let minutes = absMinutes % 60
        if minutes == 0 {
            return "\(sign)\(hours)h"
        }
        return "\(sign)\(hours)h \(minutes)m"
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
    /// Explicit list of targets for multi-city world clock queries (e.g. "东京, 纽约, 南非").
    public var explicitTargets: [TimeZoneSpec]
    /// True for time-difference queries (e.g. "时差 纽约 东京", "diff london and tokyo").
    public var showsDifference: Bool

    public init(
        source: TimeZoneSpec,
        target: TimeZoneSpec,
        hour: Int? = nil,
        minute: Int? = nil,
        showsAllTimeZones: Bool = false,
        explicitTargets: [TimeZoneSpec] = [],
        showsDifference: Bool = false
    ) {
        self.source = source
        self.target = target
        self.hour = hour
        self.minute = minute
        self.showsAllTimeZones = showsAllTimeZones
        self.explicitTargets = explicitTargets
        self.showsDifference = showsDifference
    }

    public var isNow: Bool { hour == nil }
}

public struct TimeZoneEndpoint: Sendable, Equatable {
    public var identifier: String
    public var name: String
    public var formattedTime: String
    public var offsetText: String
    public var dayOffset: Int
    public var differenceText: String?

    public init(
        identifier: String,
        name: String,
        formattedTime: String,
        offsetText: String,
        dayOffset: Int = 0,
        differenceText: String? = nil
    ) {
        self.identifier = identifier
        self.name = name
        self.formattedTime = formattedTime
        self.offsetText = offsetText
        self.dayOffset = dayOffset
        self.differenceText = differenceText
    }

    public var badgeText: String? {
        let day = TimeZonePresentation.dayOffsetText(dayOffset)
        switch (differenceText, day) {
        case (let diff?, let d?): return "\(diff) · \(d)"
        case (let diff?, nil): return diff
        case (nil, let d?): return d
        case (nil, nil): return nil
        }
    }

    public var subtitle: String {
        if let badge = badgeText {
            return "\(offsetText) \(badge)"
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

/// Parses and converts timezone expressions across all IANA cities, 240+ countries/regions (ZH/EN),
/// curated aliases, offsets, time differences, and multi-city world clocks.
public enum TimeZoneConverter {
    // MARK: - Four-Tier Lookup Tables

    private static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func compact(_ folded: String) -> String {
        folded.replacingOccurrences(of: " ", with: "")
    }

    /// Tier 1: Curated aliases (abbreviations, non-IANA cities, airport codes, ZH/EN regions).
    private static let aliases: [String: String] = {
        var map: [String: String] = [:]
        for (tz, names) in TimeZoneData.aliasGroups {
            for raw in names {
                let key = fold(raw)
                map[key] = tz
                let comp = compact(key)
                if comp != key { map[comp] = tz }
            }
        }
        return map
    }()

    /// Tier 2: Foundation's full IANA city database (~440+ cities, never hand-listed).
    private static let ianaCities: [String: String] = {
        var map: [String: String] = [:]
        for identifier in TimeZone.knownTimeZoneIdentifiers {
            guard let last = identifier.split(separator: "/").last else { continue }
            let city = fold(last.replacingOccurrences(of: "_", with: " "))
            guard !city.isEmpty else { continue }
            if map[city] == nil { map[city] = identifier }
            let comp = compact(city)
            if comp != city, map[comp] == nil { map[comp] = identifier }
        }
        return map
    }()

    /// Tier 3: All 240+ ISO 3166-1 countries/regions localized via Foundation in supported languages.
    private static let countryZones: [String: String] = {
        var map: [String: String] = [:]
        let locales = [
            Locale(identifier: "zh_Hans"),
            Locale(identifier: "zh_Hant"),
            Locale(identifier: "en_US_POSIX"),
            Locale(identifier: "ja"),
            Locale(identifier: "ko"),
            Locale(identifier: "es"),
            Locale(identifier: "fr"),
            Locale(identifier: "pt"),
        ]
        for (regionCode, tz) in TimeZoneData.countryPrimaryTimeZones {
            for locale in locales {
                guard let name = locale.localizedString(forRegionCode: regionCode), !name.isEmpty else { continue }
                let key = fold(name)
                if map[key] == nil { map[key] = tz }
                let comp = compact(key)
                if comp != key, map[comp] == nil { map[comp] = tz }
                // Also register forms without parenthetical qualifiers, e.g. "中国香港特别行政区" / "Congo (DRC)".
                if let parenIdx = key.firstIndex(of: "(") {
                    let stripped = key[..<parenIdx].trimmingCharacters(in: .whitespaces)
                    if !stripped.isEmpty, map[stripped] == nil { map[stripped] = tz }
                }
            }
        }
        return map
    }()

    /// Tier 4: Foundation localized timezone names across all IANA identifiers in supported languages.
    private static let localizedZoneNames: [String: String] = {
        var map: [String: String] = [:]
        let locales = [
            Locale(identifier: "zh_Hans"),
            Locale(identifier: "zh_Hant"),
            Locale(identifier: "en_US_POSIX"),
            Locale(identifier: "ja"),
            Locale(identifier: "ko"),
            Locale(identifier: "es"),
            Locale(identifier: "fr"),
            Locale(identifier: "pt"),
        ]
        let styles: [TimeZone.NameStyle] = [.generic, .standard, .daylightSaving]
        // Seed presets first so canonical preset zones win over obscure aliases sharing a localized name.
        var seenIDs = Set<String>()
        let orderedIDs = (TimeZonePresentation.presets.map(\.identifier) + TimeZone.knownTimeZoneIdentifiers)
            .filter { seenIDs.insert($0).inserted }
        for id in orderedIDs {
            guard let tz = TimeZoneSpec(identifier: id).resolveTimeZone() else { continue }
            for locale in locales {
                for style in styles {
                    guard let raw = tz.localizedName(for: style, locale: locale), !raw.isEmpty else { continue }
                    let key = fold(raw)
                    if map[key] == nil { map[key] = id }
                    let comp = compact(key)
                    if comp != key, map[comp] == nil { map[comp] = id }
                }
            }
        }
        return map
    }()

    private static let explicitZoneSuffixes = [
        "标准时间", "夏令时间", "夏令时", "冬令时", "时间", "时区",
        "standard time", "daylight time", "standardtime", "daylighttime", "time",
    ]

    private static let universalEntryKeywords: Set<String> = [
        "时区", "世界时间", "世界时钟", "全球时间", "当前时间", "现在时间", "tz", "timezone", "worldclock",
    ]

    private static let entryPrefixes = [
        "时区 ", "世界时间 ", "世界时钟 ", "tz ", "timezone ", "time in ", "time at ", "time ",
    ]

    // MARK: - Public Entry Points

    /// Prewarms timezone lookup tables and regexes off the main thread so the first launcher keystroke never stalls.
    public static func prewarm() {
        _ = aliases
        _ = ianaCities
        _ = countryZones
        _ = localizedZoneNames
        _ = fixedOffsetRegex
        _ = timeTokenRegex
        _ = chineseTimeRegex
    }

    /// Entry commands do not require the localized zone-name tables.
    public static func isEntryKeyword(_ input: String) -> Bool {
        universalEntryKeywords.contains(compact(fold(input)))
    }

    /// Parses timezone conversion queries.
    /// Examples: "UTC 8", "时区 南非", "南非现在几点", "时差 纽约 东京", "东京, 纽约, 南非", "UTC 8 to Tokyo".
    public static func parse(_ input: String, defaultTarget: String = TimeZonePresentation.defaultIdentifier) -> TimeZoneQuery? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 128 else { return nil }

        // Normalize full-width colons/spaces/signs.
        var normalized = trimmed
            .replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "＋", with: "+")
            .replacingOccurrences(of: "－", with: "-")
            .replacingOccurrences(of: "　", with: " ")

        // 1. Universal entry keyword ("时区", "世界时间", "tz", "timezone", "world clock")
        if isEntryKeyword(normalized) {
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

        // 2. Time difference query ("时差 纽约 东京", "时差 南非", "北京和纽约时差", "diff london and tokyo", "diff paris")
        if let diffQuery = parseDifference(normalized, defaultTarget: defaultTarget) {
            return diffQuery
        }

        // 3. Multi-city world clock ("东京, 纽约, 南非", "tokyo, london, new york")
        if let multiQuery = parseMultiCity(normalized) {
            return multiQuery
        }

        // 4. Entry prefix ("时区 南非", "时区 8:00", "tz tokyo", "time in south africa")
        var hadEntryPrefix = false
        let loweredNormalized = normalized.lowercased()
        for prefix in entryPrefixes {
            if loweredNormalized.hasPrefix(prefix) {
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

        // Normalize natural Chinese question suffixes: "南非现在几点", "东京几点了" -> "南非 现在"
        for questionSuffix in ["现在几点了", "现在几点钟", "现在几点", "几点了", "几点钟", "几点"] {
            if normalized.hasSuffix(questionSuffix), normalized.count > questionSuffix.count {
                let prefix = String(normalized.dropLast(questionSuffix.count)).trimmingCharacters(in: .whitespaces)
                if !prefix.isEmpty {
                    normalized = "\(prefix) 现在"
                    break
                }
            }
        }

        // 5. Explicit target separator: "to", "in", "->", "→", "=", "转", "换成", "换算成", "换算"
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

        // 6. Single-source query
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
        if !query.explicitTargets.isEmpty {
            targetSpecs = query.explicitTargets
        } else if query.showsAllTimeZones {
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
            let diffText = query.showsDifference
                ? TimeZonePresentation.differenceText(from: sourceTZ, to: targetTZ, at: instant)
                : nil
            let targetEndpoint = TimeZoneEndpoint(
                identifier: spec.identifier,
                name: spec.displayName ?? TimeZonePresentation.name(for: spec.identifier),
                formattedTime: targetTime,
                offsetText: targetOffset,
                dayOffset: dayOffset,
                differenceText: diffText
            )
            return TimeZoneConversionResult(
                source: sourceEndpoint,
                target: targetEndpoint,
                showsAllTimeZones: query.showsAllTimeZones
            )
        }
    }

    // MARK: - Time Difference & Multi-City Parsers

    private static func parseDifference(_ text: String, defaultTarget: String) -> TimeZoneQuery? {
        let lower = text.lowercased()
        var body: String?

        for prefix in ["time difference between ", "time difference ", "time diff ", "difference between ", "difference ", "diff ", "时差 ", "时差"] {
            if lower.hasPrefix(prefix), text.count > prefix.count {
                body = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        if body == nil, text.hasSuffix("时差"), text.count > 2 {
            body = String(text.dropLast(2)).trimmingCharacters(in: .whitespaces)
            if let b = body, b.hasSuffix("的") {
                body = String(b.dropLast()).trimmingCharacters(in: .whitespaces)
            }
        }
        guard let body, !body.isEmpty else { return nil }

        // Try two-zone pair first ("纽约 东京", "北京和纽约", "london and tokyo", "nyc & sf")
        if let (first, second) = parseZonePair(body) {
            return TimeZoneQuery(
                source: first,
                target: second,
                hour: nil,
                minute: nil,
                showsAllTimeZones: false,
                showsDifference: true
            )
        }

        // Single zone ("时差 南非", "diff paris"): compare default timezone to target
        if let target = parseZone(body) {
            let sourceID = TimeZonePresentation.normalizedIdentifier(defaultTarget)
            return TimeZoneQuery(
                source: TimeZoneSpec(identifier: sourceID),
                target: target,
                hour: nil,
                minute: nil,
                showsAllTimeZones: false,
                showsDifference: true
            )
        }
        return nil
    }

    private static func parseZonePair(_ text: String) -> (TimeZoneSpec, TimeZoneSpec)? {
        for sep in [" and ", " & ", " to ", " 和 ", " 与 ", " 跟 ", "和", "与", "跟", "、", ",", "，"] {
            if let range = text.range(of: sep, options: .caseInsensitive) {
                let lhs = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                let rhs = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                if let a = parseZone(lhs), let b = parseZone(rhs) {
                    return (a, b)
                }
            }
        }
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count >= 2 else { return nil }
        for split in 1..<words.count {
            let lhs = words[..<split].joined(separator: " ")
            let rhs = words[split...].joined(separator: " ")
            if let a = parseZone(lhs), let b = parseZone(rhs) {
                return (a, b)
            }
        }
        return nil
    }

    private static func parseMultiCity(_ text: String) -> TimeZoneQuery? {
        guard text.contains(",") || text.contains("，") else { return nil }
        let parts = text
            .replacingOccurrences(of: "，", with: ",")
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2, parts.allSatisfy({ !$0.isEmpty }) else { return nil }

        var zones: [TimeZoneSpec] = []
        for part in parts {
            guard let z = parseZone(part) else { return nil }
            if !zones.contains(where: { $0.identifier == z.identifier && $0.fixedOffsetSeconds == z.fixedOffsetSeconds }) {
                zones.append(z)
            }
        }
        guard zones.count >= 2 else { return nil }
        let source = zones[0]
        let targets = Array(zones.dropFirst())
        return TimeZoneQuery(
            source: source,
            target: targets[0],
            hour: nil,
            minute: nil,
            showsAllTimeZones: false,
            explicitTargets: targets
        )
    }

    // MARK: - Parsing Helpers

    private struct ParsedTime {
        let hour: Int
        let minute: Int
    }

    private static func splitTargetPair(_ text: String) -> (String, String)? {
        for sep in ["换算成", "换算", "换成", "->", "→", "="] {
            if let range = text.range(of: sep) {
                let lhs = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                let rhs = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !lhs.isEmpty, !rhs.isEmpty { return (lhs, rhs) }
            }
        }
        if let range = text.range(of: "转") {
            let lhs = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let rhs = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !lhs.isEmpty, !rhs.isEmpty { return (lhs, rhs) }
        }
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

        // Whole phrase as a standalone zone (supports multi-word zones like "South Africa", "Pacific Time", "Cape Town")
        if let wholeZone = parseZone(text) {
            if allowStandaloneNow || hasExplicitZoneSuffix(text) || wholeZone.fixedOffsetSeconds != nil {
                return (wholeZone, nil)
            }
            return nil
        }

        // Split whitespace tokens, or glued Chinese zone + time like "东京9点" / "南非14:00"
        let rawTokens = tokenize(text, knownNonZone: true)
        let tokens = mergeMeridiemTokens(rawTokens)
        guard tokens.count >= 2 else { return nil }

        // "<multi-word zone> <time|now>"
        let last = tokens[tokens.count - 1]
        let leadingPhrase = tokens.dropLast().joined(separator: " ")
        if let zone = parseZone(leadingPhrase) {
            if isNowKeyword(last) { return (zone, nil) }
            if let time = parseTime(last) { return (zone, time) }
        }

        // "<time|now> <multi-word zone>"
        let first = tokens[0]
        let trailingPhrase = tokens.dropFirst().joined(separator: " ")
        if let zone = parseZone(trailingPhrase) {
            if isNowKeyword(first) { return (zone, nil) }
            if let time = parseTime(first) { return (zone, time) }
        }

        return nil
    }

    private static func tokenize(_ text: String, knownNonZone: Bool = false) -> [String] {
        let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
        if parts.count > 1 { return parts }
        guard let only = parts.first else { return [] }

        if !knownNonZone, parseZone(only) != nil { return [only] }

        // Try splitting glued zone+time or time+zone like "东京9点" or "南非8:30".
        // Check the cheap time/now predicate before running full zone lookups.
        for idx in only.indices.dropFirst() {
            let left = String(only[..<idx])
            let right = String(only[idx...])
            if (isNowKeyword(right) || parseTime(right) != nil), parseZone(left) != nil {
                return [left, right]
            }
            if (isNowKeyword(left) || parseTime(left) != nil), parseZone(right) != nil {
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
        let folded = fold(token)
        if explicitZoneSuffixes.contains(where: { folded.hasSuffix($0) && folded.count > $0.count }) {
            return true
        }
        return localizedZoneNames[folded] != nil || localizedZoneNames[compact(folded)] != nil
    }

    private static func parseZone(_ token: String) -> TimeZoneSpec? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Fixed offset: UTC+8, UTC-5, UTC+05:30, GMT+8, GMT-4
        if let fixed = parseFixedOffset(trimmed) {
            return fixed
        }

        // 2. Chinese East/West zone numbers: 东八区, 东8区, 西八区, 西5区, 零时区, 0时区
        if let zhOffset = parseChineseOffsetZone(trimmed) {
            return zhOffset
        }

        let folded = fold(trimmed)
        let comp = compact(folded)

        // 3. Four-tier lookup: curated aliases > full IANA cities > 240+ localized countries > localized TZ names
        if let id = lookupIdentifier(folded: folded, compact: comp) {
            return TimeZoneSpec(identifier: id)
        }

        // 4. Strip explicit time/zone suffixes ("南非时间" -> "南非", "South Africa Time" -> "South Africa")
        for suffix in explicitZoneSuffixes where folded.hasSuffix(suffix) && folded.count > suffix.count {
            let stem = String(folded.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            guard !stem.isEmpty else { continue }
            if let id = lookupIdentifier(folded: stem, compact: compact(stem)) {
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

    private static func lookupIdentifier(folded: String, compact: String) -> String? {
        guard folded.count >= 2 else { return nil }
        if let id = aliases[folded] ?? aliases[compact] { return id }
        if let id = ianaCities[folded] ?? ianaCities[compact] { return id }
        if let id = countryZones[folded] ?? countryZones[compact] { return id }
        if let id = localizedZoneNames[folded] ?? localizedZoneNames[compact] { return id }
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

    private static let fixedOffsetRegex = try! NSRegularExpression(pattern: #"^(?:UTC|GMT)([+-])([0-9]{1,2})(?::([0-9]{2}))?$"#)
    private static let timeTokenRegex = try! NSRegularExpression(pattern: #"^([0-9]{1,2})(?::([0-9]{2}))?(am|pm)?$"#)
    private static let chineseTimeRegex = try! NSRegularExpression(pattern: #"^(上午|早上|凌晨|中午|下午|晚上|傍晚)?([0-9]{1,2})(?:点|时)(半|([0-9]{1,2})分?)?$"#)

    private static func parseFixedOffset(_ token: String) -> TimeZoneSpec? {
        let upper = token.uppercased()
        guard let match = fixedOffsetRegex.firstMatch(in: upper, range: NSRange(upper.startIndex..., in: upper)),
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

        if let zh = parseChineseTime(trimmed) {
            return zh
        }

        let lower = trimmed.lowercased()
        guard let match = timeTokenRegex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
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
        guard let match = chineseTimeRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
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

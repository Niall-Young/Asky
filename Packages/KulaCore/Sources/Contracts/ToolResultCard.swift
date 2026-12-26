import Foundation
import os

/// Structured native result card derived directly from a completed `ToolService` execution.
/// Cards are built deterministically from authoritative tool outputs/readbacks rather than
/// model-authored prose, and persisted inside `MessagePresentation`.
public struct ToolResultCard: Sendable, Hashable, Codable, Identifiable {
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        case calendarEvent
        case calendarSchedule
        case reminder
        case reminderList
        case note
        case messagesDraft
        case mapRoutes
        case mapPlaces
        case shortcut
        case memory
        case snippet
        case bookmark
        case calculation
        case clipboardItem
        case systemCapability
    }

    public struct Action: Sendable, Hashable, Codable {
        public enum Kind: String, Sendable, Hashable, Codable {
            case openCalendar
            case openReminders
            case openNotes
            case openMessagesDraft
            case openMaps
            case openMemoryFile
            case openShortcuts
            case copyText
            case openURL
        }

        public var kind: Kind
        public var label: String
        public var target: String?
        public var detail: String?

        public init(kind: Kind, label: String, target: String? = nil, detail: String? = nil) {
            self.kind = kind
            self.label = label
            self.target = target
            self.detail = detail
        }
    }

    public struct DetailRow: Sendable, Hashable, Codable, Identifiable {
        public var id: String
        public var title: String
        public var subtitle: String?
        public var trailing: String?
        public var badge: String?
        public var dateLabel: String?

        public init(id: String = UUID().uuidString, title: String, subtitle: String? = nil,
                    trailing: String? = nil, badge: String? = nil, dateLabel: String? = nil) {
            self.id = id
            self.title = title
            self.subtitle = subtitle
            self.trailing = trailing
            self.badge = badge
            self.dateLabel = dateLabel
        }
    }

    public var id: String
    public var kind: Kind
    public var source: DataSourceID
    public var categoryTitle: String
    public var headline: String
    public var title: String
    public var subtitle: String?
    public var metadata: [String]
    public var rows: [DetailRow]
    public var footnote: String?
    public var action: Action?

    public init(id: String, kind: Kind, source: DataSourceID, categoryTitle: String,
                headline: String, title: String = "", subtitle: String? = nil,
                metadata: [String] = [], rows: [DetailRow] = [],
                footnote: String? = nil, action: Action? = nil) {
        self.id = id
        self.kind = kind
        self.source = source
        self.categoryTitle = categoryTitle
        self.headline = headline
        self.title = title
        self.subtitle = subtitle
        self.metadata = metadata
        self.rows = rows
        self.footnote = footnote
        self.action = action
    }

    /// Build a capability-specific result card from a completed tool execution.
    /// Returns `nil` for non-completed executions or tools without a dedicated card.
    public static func from(
        tool: String,
        arguments: JSONValue? = nil,
        result: ExecutionResult,
        intent: UserIntent = .explicitRequest,
        now: Date = Date(),
        calendar: Calendar = .current,
        language: String? = nil
    ) -> ToolResultCard? {
        guard result.status == .completed else { return nil }
        let payload = result.readback ?? result.output
        let id = result.requestID

        switch tool {
        case "calendar_create_event", "calendar_update_event":
            return calendarEventCard(id: id, isUpdate: tool == "calendar_update_event",
                                     payload: payload, calendar: calendar, language: language)
        case "calendar_search_events":
            return calendarScheduleCard(id: id, payload: result.output, calendar: calendar, language: language)
        case "reminders_create":
            return reminderCard(id: id, payload: payload, output: result.output,
                                arguments: arguments, calendar: calendar, language: language)
        case "reminders_list":
            return reminderListCard(id: id, payload: result.output, calendar: calendar, language: language)
        case "notes_create", "notes_append":
            return noteCard(id: id, isAppend: tool == "notes_append",
                            payload: payload, output: result.output,
                            arguments: arguments, targets: result.targets, language: language)
        case "messages_prepare_draft":
            return messagesDraftCard(id: id, output: result.output,
                                     arguments: arguments, targets: result.targets, language: language)
        case "maps_routes":
            return mapRoutesCard(id: id, output: result.output, calendar: calendar, language: language)
        case "maps_search_places":
            return mapPlacesCard(id: id, output: result.output, language: language)
        case "shortcuts_run":
            return shortcutCard(id: id, payload: payload, arguments: arguments, language: language)
        case "memory_save", "memory_correct", "memory_forget":
            guard intent == .explicitRequest else { return nil }
            return memoryCard(id: id, tool: tool, output: result.output,
                              arguments: arguments, targets: result.targets, language: language)
        case "snippets_search", "snippets_create", "snippets_update":
            return snippetCard(id: id, tool: tool, payload: payload, output: result.output, language: language)
        case "chrome_open_url", "chrome_activate_tab", "chrome_search_bookmarks":
            return bookmarkCard(id: id, tool: tool, output: result.output, language: language)
        case "calculator_evaluate":
            return calculationCard(id: id, output: result.output, language: language)
        case "clipboard_copy", "clipboard_search":
            return clipboardCard(id: id, tool: tool, output: result.output, language: language)
        case "quicklinks_open", "window_tile", "window_restore_room", "system_actions_toggle", "system_actions_confirm_run":
            return systemCapabilityCard(id: id, tool: tool, output: result.output, language: language)
        default:
            return nil
        }
    }

    /// Normalizes legacy persisted cards (created before noise-cleanup & date-headline updates)
    /// into the current display representation. Safe and idempotent on newly built cards.
    public func normalizedForDisplay(calendar: Calendar = .current) -> ToolResultCard {
        var copy = self
        copy.footnote = nil

        switch kind {
        case .note:
            if copy.title.isEmpty, let legacyExcerpt = Self.nonEmpty(footnote) {
                copy.title = legacyExcerpt
            }
            copy.subtitle = nil
            copy.metadata = []

        case .reminder:
            copy.metadata = []
            if let subtitle = copy.subtitle {
                let parts = subtitle
                    .components(separatedBy: " · ")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && !Self.isDefaultReminderList($0) }
                copy.subtitle = parts.isEmpty ? nil : parts.joined(separator: " · ")
            }

        case .memory:
            copy.subtitle = nil

        case .mapPlaces:
            if !copy.rows.isEmpty, Self.isLegacyCountHeadline(copy.headline, suffixes: ["个地点", "places", "place"]) {
                copy.headline = ""
            }

        case .calendarEvent:
            let allDayLabel = CoreLocalization.text("全天")
            let normalizedHeadline = copy.headline.trimmingCharacters(in: .whitespacesAndNewlines)
            if (normalizedHeadline == allDayLabel || normalizedHeadline == "全天" || normalizedHeadline.lowercased() == "all day"),
               normalizedHeadline != copy.title {
                let parts = (copy.subtitle ?? "")
                    .components(separatedBy: " · ")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let isoDate = copy.action?.target.flatMap(Self.parseISO)
                if let isoDate {
                    copy.headline = Self.formatMonthDayWeekday(isoDate, calendar: calendar)
                    var remaining = parts
                    if let first = remaining.first, Self.parseLeadingShortDate(first) != nil {
                        remaining.removeFirst()
                    }
                    copy.subtitle = ([allDayLabel] + remaining).joined(separator: " · ")
                } else if let first = parts.first, Self.parseLeadingShortDate(first) != nil {
                    copy.headline = first
                    let remaining = Array(parts.dropFirst())
                    copy.subtitle = ([allDayLabel] + remaining).joined(separator: " · ")
                }
            }

        case .calendarSchedule:
            if Self.isLegacyCountHeadline(copy.headline, suffixes: ["个日程", "events", "event"]) {
                let parsedRowDates = copy.rows.map { row -> (month: Int, day: Int)? in
                    guard let sub = row.subtitle else { return nil }
                    return Self.parseLeadingShortDate(sub)?.date
                }
                let validDates = parsedRowDates.compactMap { $0 }
                let allRowsHaveDate = validDates.count == copy.rows.count && !validDates.isEmpty
                let singleDay: Bool = {
                    guard allRowsHaveDate, let first = validDates.first else { return false }
                    return validDates.allSatisfy { $0.month == first.month && $0.day == first.day }
                }()

                let actionDate = copy.action?.target.flatMap(Self.parseISO)
                if singleDay, let first = validDates.first {
                    if let actionDate,
                       calendar.component(.month, from: actionDate) == first.month,
                       calendar.component(.day, from: actionDate) == first.day {
                        copy.headline = Self.formatMonthDayWeekday(actionDate, calendar: calendar)
                    } else {
                        copy.headline = "\(first.month)月\(first.day)日"
                    }
                } else if !validDates.isEmpty {
                    let ordered = Self.monthDayRange(validDates)
                    copy.headline = Self.formatMonthDayRange(ordered.earliest, ordered.latest)
                } else if let actionDate {
                    copy.headline = Self.formatMonthDayWeekday(actionDate, calendar: calendar)
                } else {
                    copy.headline = ""
                }

                copy.rows = zip(copy.rows, parsedRowDates).map { row, rowDate in
                    var updated = row
                    updated.subtitle = nil
                    if !singleDay, let rowDate {
                        let datePrefix = "\(rowDate.month)月\(rowDate.day)日"
                        if let trailing = Self.nonEmpty(updated.trailing) {
                            if !trailing.hasPrefix(datePrefix) {
                                let compactTime = trailing.components(separatedBy: "–").first?.trimmingCharacters(in: .whitespaces) ?? trailing
                                updated.trailing = "\(datePrefix) \(compactTime)"
                            }
                        } else {
                            updated.trailing = datePrefix
                        }
                    }
                    return updated
                }
            }

        case .reminderList:
            let legacyHeadline = Self.isLegacyCountHeadline(copy.headline, suffixes: ["条待办", "条提醒", "reminders", "reminder", "items", "item"])
            var parsedRowDates: [(date: (month: Int, day: Int), rest: String)?] = []
            copy.rows = copy.rows.map { row in
                var updated = row
                updated.subtitle = nil
                parsedRowDates.append(row.trailing.flatMap(Self.parseLeadingShortDate))
                return updated
            }
            if legacyHeadline {
                let validDates = parsedRowDates.compactMap { $0?.date }
                let allHaveDue = validDates.count == copy.rows.count && !validDates.isEmpty
                let singleDay: Bool = {
                    guard allHaveDue, let first = validDates.first else { return false }
                    return validDates.allSatisfy { $0.month == first.month && $0.day == first.day }
                }()
                if singleDay, let first = validDates.first {
                    copy.headline = "\(first.month)月\(first.day)日"
                    copy.rows = zip(copy.rows, parsedRowDates).map { row, parsed in
                        var updated = row
                        if let rest = Self.nonEmpty(parsed?.rest) {
                            updated.trailing = rest
                        }
                        return updated
                    }
                } else if allHaveDue {
                    let ordered = Self.monthDayRange(validDates)
                    copy.headline = Self.formatMonthDayRange(ordered.earliest, ordered.latest)
                } else {
                    copy.headline = ""
                }
            }

        case .messagesDraft, .mapRoutes, .shortcut, .snippet, .bookmark, .calculation, .clipboardItem, .systemCapability:
            break
        }

        return copy
    }

    // MARK: - Builders

    private static func calendarEventCard(
        id: String, isUpdate: Bool, payload: JSONValue?, calendar: Calendar, language: String?
    ) -> ToolResultCard? {
        guard let payload, let title = nonEmpty(payload["title"]?.stringValue) else { return nil }
        let startISO = payload["start"]?.stringValue
        let endISO = payload["end"]?.stringValue
        let allDay = payload["allDay"]?.boolValue ?? false
        let calName = nonEmpty(payload["calendar"]?.stringValue)
        let location = nonEmpty(payload["location"]?.stringValue)

        let startDate = startISO.flatMap(parseISO)
        let endDate = endISO.flatMap(parseISO)

        let headline: String
        var subtitleParts: [String] = []
        if allDay {
            headline = startDate.map { formatMonthDayWeekday($0, calendar: calendar, language: language) } ?? CoreLocalization.text("全天", language: language)
            if startDate != nil { subtitleParts.append(CoreLocalization.text("全天", language: language)) }
        } else if let startDate, let endDate {
            headline = "\(formatTime(startDate, calendar: calendar)) – \(formatTime(endDate, calendar: calendar))"
            subtitleParts.append(formatMonthDayWeekday(startDate, calendar: calendar, language: language))
        } else if let startDate {
            headline = formatTime(startDate, calendar: calendar)
            subtitleParts.append(formatMonthDayWeekday(startDate, calendar: calendar, language: language))
        } else {
            headline = title
        }
        if let calName { subtitleParts.append(calName) }

        var meta: [String] = []
        if let location { meta.append(location) }

        return ToolResultCard(
            id: id,
            kind: .calendarEvent,
            source: .calendar,
            categoryTitle: calendarCategoryTitle(groupName: calName, isUpdate: isUpdate, language: language),
            headline: headline,
            title: title,
            subtitle: subtitleParts.isEmpty ? nil : subtitleParts.joined(separator: " · "),
            metadata: meta,
            action: Action(kind: .openCalendar, label: CoreLocalization.text("查看日历", language: language), target: startISO)
        )
    }

    private static func calendarScheduleCard(
        id: String, payload: JSONValue?, calendar: Calendar, language: String?
    ) -> ToolResultCard? {
        guard let items = payload?.arrayValue, !items.isEmpty else { return nil }
        let shownItems = Array(items.prefix(5))
        let dates = shownItems.compactMap { $0["start"]?.stringValue.flatMap(parseISO) }
        let singleDay: Bool = {
            guard let first = dates.first else { return false }
            return dates.count == shownItems.count && dates.allSatisfy { calendar.isDate($0, inSameDayAs: first) }
        }()
        let headline: String = {
            guard let earliest = dates.min(), let latest = dates.max() else { return "" }
            return formatDateRange(earliest, latest, calendar: calendar, language: language)
        }()

        let rows: [DetailRow] = shownItems.enumerated().compactMap { index, item in
            guard let title = nonEmpty(item["title"]?.stringValue) else { return nil }
            let allDay = item["allDay"]?.boolValue ?? false
            let start = item["start"]?.stringValue.flatMap(parseISO)
            let end = item["end"]?.stringValue.flatMap(parseISO)
            let location = nonEmpty(item["location"]?.stringValue)

            let timePart: String?
            if allDay {
                timePart = CoreLocalization.text("全天", language: language)
            } else if let start, let end, singleDay {
                timePart = "\(formatTime(start, calendar: calendar))–\(formatTime(end, calendar: calendar))"
            } else if let start {
                timePart = formatTime(start, calendar: calendar)
            } else {
                timePart = nil
            }

            let trailing: String?
            if singleDay {
                trailing = timePart
            } else if let start, let timePart {
                trailing = "\(formatShortDate(start, calendar: calendar, language: language)) \(timePart)"
            } else if let start {
                trailing = formatShortDate(start, calendar: calendar, language: language)
            } else {
                trailing = timePart
            }

            let fullTimeRange: String?
            if allDay {
                fullTimeRange = CoreLocalization.text("全天", language: language)
            } else if let start, let end {
                fullTimeRange = "\(formatTime(start, calendar: calendar)) - \(formatTime(end, calendar: calendar))"
            } else if let start {
                fullTimeRange = formatTime(start, calendar: calendar)
            } else {
                fullTimeRange = nil
            }

            return DetailRow(
                id: nonEmpty(item["id"]?.stringValue) ?? "\(id)-\(index)",
                title: title,
                subtitle: location,
                trailing: trailing,
                badge: fullTimeRange,
                dateLabel: start.map { formatMonthDayWeekday($0, calendar: calendar, language: language) }
            )
        }
        guard !rows.isEmpty else { return nil }
        let firstStart = shownItems.first?["start"]?.stringValue
        let uniqueCalendars = Set(shownItems.compactMap { nonEmpty($0["calendar"]?.stringValue) })
        let sharedCalendar = uniqueCalendars.count == 1 ? uniqueCalendars.first : nil

        return ToolResultCard(
            id: id,
            kind: .calendarSchedule,
            source: .calendar,
            categoryTitle: calendarCategoryTitle(groupName: sharedCalendar, isUpdate: false, fallback: CoreLocalization.text("日历日程", language: language), language: language),
            headline: headline,
            rows: rows,
            action: Action(kind: .openCalendar, label: CoreLocalization.text("查看日历", language: language), target: firstStart)
        )
    }

    private static func reminderCard(
        id: String, payload: JSONValue?, output: JSONValue?, arguments: JSONValue?, calendar: Calendar, language: String?
    ) -> ToolResultCard? {
        let title = nonEmpty(payload?["title"]?.stringValue)
            ?? nonEmpty(output?["title"]?.stringValue)
            ?? nonEmpty(arguments?["title"]?.stringValue)
        guard let title else { return nil }

        let dueISO = nonEmpty(payload?["due"]?.stringValue)
            ?? nonEmpty(output?["due"]?.stringValue)
            ?? nonEmpty(arguments?["due"]?.stringValue)
        let listName = nonEmpty(payload?["list"]?.stringValue)
            ?? nonEmpty(output?["list"]?.stringValue)

        let dueDate = dueISO.flatMap(parseISO)
        let headline = dueDate.map { formatTime($0, calendar: calendar) } ?? title
        let displayTitle = dueDate != nil ? title : ""

        var subParts: [String] = []
        if let dueDate { subParts.append(formatMonthDayWeekday(dueDate, calendar: calendar, language: language)) }
        if let listName, !isDefaultReminderList(listName) { subParts.append(listName) }

        return ToolResultCard(
            id: id,
            kind: .reminder,
            source: .reminders,
            categoryTitle: reminderCategoryTitle(groupName: listName, language: language),
            headline: headline,
            title: displayTitle,
            subtitle: subParts.isEmpty ? nil : subParts.joined(separator: " · "),
            action: Action(kind: .openReminders, label: CoreLocalization.text("查看事项", language: language))
        )
    }

    private static func reminderListCard(
        id: String, payload: JSONValue?, calendar: Calendar, language: String?
    ) -> ToolResultCard? {
        guard let items = payload?.arrayValue, !items.isEmpty else { return nil }
        let shownItems = Array(items.prefix(5))
        let dueDates = shownItems.compactMap { $0["due"]?.stringValue.flatMap(parseISO) }
        let allHaveDue = dueDates.count == shownItems.count
        let singleDay: Bool = {
            guard allHaveDue, let first = dueDates.first else { return false }
            return dueDates.allSatisfy { calendar.isDate($0, inSameDayAs: first) }
        }()
        let headline: String = {
            guard allHaveDue, let earliest = dueDates.min(), let latest = dueDates.max() else { return "" }
            return formatDateRange(earliest, latest, calendar: calendar, language: language)
        }()

        let rows: [DetailRow] = shownItems.enumerated().compactMap { index, item in
            guard let title = nonEmpty(item["title"]?.stringValue) else { return nil }
            let due = item["due"]?.stringValue.flatMap(parseISO)
            let trailing: String?
            if let due {
                trailing = singleDay
                    ? formatTime(due, calendar: calendar)
                    : "\(formatShortDate(due, calendar: calendar, language: language)) \(formatTime(due, calendar: calendar))"
            } else {
                trailing = nil
            }
            let listName = nonEmpty(item["list"]?.stringValue)
            let customList = listName.flatMap { isDefaultReminderList($0) ? nil : $0 }
            return DetailRow(
                id: nonEmpty(item["id"]?.stringValue) ?? "\(id)-\(index)",
                title: title,
                trailing: trailing,
                badge: customList,
                dateLabel: due.map { formatMonthDayWeekday($0, calendar: calendar, language: language) }
            )
        }
        guard !rows.isEmpty else { return nil }
        let uniqueLists = Set(shownItems.compactMap { nonEmpty($0["list"]?.stringValue) })
        let sharedList = uniqueLists.count == 1 ? uniqueLists.first : nil

        return ToolResultCard(
            id: id,
            kind: .reminderList,
            source: .reminders,
            categoryTitle: reminderCategoryTitle(groupName: sharedList, language: language),
            headline: headline,
            rows: rows,
            action: Action(kind: .openReminders, label: CoreLocalization.text("查看事项", language: language))
        )
    }

    private static func noteCard(
        id: String, isAppend: Bool, payload: JSONValue?, output: JSONValue?,
        arguments: JSONValue?, targets: [TargetRef], language: String?
    ) -> ToolResultCard? {
        let title = nonEmpty(payload?["name"]?.stringValue)
            ?? nonEmpty(output?["name"]?.stringValue)
            ?? nonEmpty(arguments?["title"]?.stringValue)
            ?? CoreLocalization.text("备忘录", language: language)
        let excerpt = nonEmpty(arguments?["body"]?.stringValue)
            ?? nonEmpty(arguments?["text"]?.stringValue)
        let noteID = nonEmpty(payload?["id"]?.stringValue)
            ?? nonEmpty(output?["id"]?.stringValue)
            ?? targets.first?.identifier

        return ToolResultCard(
            id: id,
            kind: .note,
            source: .notes,
            categoryTitle: isAppend ? CoreLocalization.text("已追加备忘录", language: language) : CoreLocalization.text("备忘录", language: language),
            headline: title,
            title: excerpt.map { truncate($0, limit: 120) } ?? "",
            action: Action(kind: .openNotes, label: CoreLocalization.text("打开备忘录", language: language), target: noteID)
        )
    }

    private static func messagesDraftCard(
        id: String, output: JSONValue?, arguments: JSONValue?, targets: [TargetRef], language: String?
    ) -> ToolResultCard? {
        guard let output else { return nil }
        let recipient = nonEmpty(output["recipient"]?.stringValue) ?? targets.first?.identifier
        guard let recipient else { return nil }
        let body = nonEmpty(output["body"]?.stringValue) ?? nonEmpty(arguments?["body"]?.stringValue) ?? ""
        let handle = nonEmpty(output["handle"]?.stringValue) ?? targets.first?.identifier

        return ToolResultCard(
            id: id,
            kind: .messagesDraft,
            source: .messages,
            categoryTitle: CoreLocalization.text("信息草稿", language: language),
            headline: recipient,
            title: truncate(body, limit: 160),
            action: Action(kind: .openMessagesDraft, label: CoreLocalization.text("在信息中打开", language: language),
                           target: handle, detail: body)
        )
    }

    private static func mapRoutesCard(
        id: String, output: JSONValue?, calendar: Calendar, language: String?
    ) -> ToolResultCard? {
        guard let output, let routes = output["routes"]?.arrayValue, !routes.isEmpty else { return nil }
        let origin = nonEmpty(output["origin"]?["name"]?.stringValue) ?? CoreLocalization.text("起点", language: language)
        let dest = nonEmpty(output["destination"]?["name"]?.stringValue) ?? CoreLocalization.text("终点", language: language)
        let destLat = output["destination"]?["latitude"]?.numberValue
        let destLon = output["destination"]?["longitude"]?.numberValue
        let coordTarget = (destLat != nil && destLon != nil) ? "\(destLat!),\(destLon!)" : nil

        let rows: [DetailRow] = routes.enumerated().compactMap { index, route in
            guard let mode = route["mode"]?.stringValue,
                  let seconds = route["durationSeconds"]?.numberValue else { return nil }
            let meters = route["distanceMeters"]?.numberValue
            let departISO = route["suggestedDepartureTime"]?.stringValue
            let departDate = departISO.flatMap(parseISO)

            var subParts: [String] = []
            if let meters, meters.isFinite, meters > 0 { subParts.append(formatDistance(meters)) }
            if let departDate {
                subParts.append(CoreLocalization.format("建议 %@ 出发", language: language, formatTime(departDate, calendar: calendar)))
            }

            return DetailRow(
                id: "\(id)-\(mode)-\(index)",
                title: transportLabel(mode, language: language),
                subtitle: subParts.isEmpty ? nil : subParts.joined(separator: " · "),
                trailing: formatDuration(seconds, language: language)
            )
        }
        guard !rows.isEmpty else { return nil }

        return ToolResultCard(
            id: id,
            kind: .mapRoutes,
            source: .maps,
            categoryTitle: CoreLocalization.text("路线规划", language: language),
            headline: "\(origin) → \(dest)",
            rows: rows,
            action: Action(kind: .openMaps, label: CoreLocalization.text("在地图中查看", language: language),
                           target: coordTarget, detail: dest)
        )
    }

    private static func mapPlacesCard(id: String, output: JSONValue?, language: String?) -> ToolResultCard? {
        guard let places = output?["places"]?.arrayValue, !places.isEmpty else { return nil }
        let rows: [DetailRow] = places.prefix(4).enumerated().compactMap { index, place in
            guard let name = nonEmpty(place["name"]?.stringValue) else { return nil }
            let address = nonEmpty(place["address"]?.stringValue)
            return DetailRow(id: "\(id)-\(index)", title: name, subtitle: address)
        }
        guard !rows.isEmpty else { return nil }
        let first = places.first
        let lat = first?["latitude"]?.numberValue
        let lon = first?["longitude"]?.numberValue
        let coordTarget = (lat != nil && lon != nil) ? "\(lat!),\(lon!)" : nil
        let firstName = nonEmpty(first?["name"]?.stringValue)

        let headline = places.count == 1
            ? (firstName ?? CoreLocalization.text("地点", language: language))
            : ""

        return ToolResultCard(
            id: id,
            kind: .mapPlaces,
            source: .maps,
            categoryTitle: CoreLocalization.text("地点", language: language),
            headline: headline,
            subtitle: places.count == 1 ? nonEmpty(first?["address"]?.stringValue) : nil,
            rows: places.count == 1 ? [] : rows,
            action: Action(kind: .openMaps, label: CoreLocalization.text("在地图中查看", language: language),
                           target: coordTarget, detail: firstName)
        )
    }

    private static func shortcutCard(
        id: String, payload: JSONValue?, arguments: JSONValue?, language: String?
    ) -> ToolResultCard? {
        let name = nonEmpty(payload?["name"]?.stringValue) ?? nonEmpty(arguments?["name"]?.stringValue)
        guard let name else { return nil }
        let out = nonEmpty(payload?["output"]?.stringValue)
        return ToolResultCard(
            id: id,
            kind: .shortcut,
            source: .shortcuts,
            categoryTitle: CoreLocalization.text("快捷指令", language: language),
            headline: name,
            subtitle: out.map { truncate($0, limit: 120) } ?? CoreLocalization.text("已运行完成", language: language),
            action: Action(kind: .openShortcuts, label: CoreLocalization.text("打开快捷指令", language: language))
        )
    }

    private static let bundledLanguages = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "es", "fr", "pt"]

    private enum MemoryCardOperation: Hashable {
        case save
        case correct
        case forget
        case mixed
    }

    private static func memoryCardOperation(for card: ToolResultCard) -> MemoryCardOperation {
        let headline = card.headline.trimmingCharacters(in: .whitespacesAndNewlines)
        let category = card.categoryTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let rowCount = max(card.rows.count, 1)
        for lang in bundledLanguages {
            if headline == CoreLocalization.text("已记住", language: lang)
                || headline == CoreLocalization.format("已记住 %d 条", language: lang, rowCount) {
                return .save
            }
            if headline == CoreLocalization.text("记忆已更新", language: lang)
                || headline == CoreLocalization.format("已更新 %d 条记忆", language: lang, rowCount) {
                return category == CoreLocalization.text("更新记忆", language: lang) ? .correct : .mixed
            }
            if headline == CoreLocalization.text("已移除记忆", language: lang)
                || headline == CoreLocalization.format("已移除 %d 条记忆", language: lang, rowCount) {
                return .forget
            }
            if category == CoreLocalization.text("更新记忆", language: lang) {
                return .correct
            }
        }
        return .mixed
    }

    /// Merges multiple `.memory` result cards produced within the same response into one consolidated card.
    public static func mergingMemoryCards(_ cards: [ToolResultCard], language: String? = nil) -> ToolResultCard? {
        guard let first = cards.first else { return nil }
        if cards.count == 1 { return first }

        var mergedRows: [DetailRow] = []
        var uniqueTargets: [String] = []
        var seenTargets: Set<String> = []
        for card in cards {
            if let target = nonEmpty(card.action?.target), seenTargets.insert(target).inserted {
                uniqueTargets.append(target)
            }
            if !card.rows.isEmpty {
                for row in card.rows {
                    guard let text = nonEmpty(row.title) else { continue }
                    mergedRows.append(DetailRow(id: "\(first.id)-\(mergedRows.count)", title: text))
                }
            } else if let text = nonEmpty(card.title) ?? nonEmpty(card.subtitle) {
                mergedRows.append(DetailRow(id: "\(first.id)-\(mergedRows.count)", title: text))
            }
        }

        let targetFile = uniqueTargets.count == 1 ? uniqueTargets[0] : "MEMORY.md"
        let totalCount = max(mergedRows.count, cards.count)
        let ops = Set(cards.map(memoryCardOperation(for:)))

        let categoryTitle: String
        let headline: String
        if ops == [.save] {
            categoryTitle = CoreLocalization.text("记忆", language: language)
            headline = CoreLocalization.format("已记住 %d 条", language: language, totalCount)
        } else if ops == [.correct] {
            categoryTitle = CoreLocalization.text("更新记忆", language: language)
            headline = CoreLocalization.format("已更新 %d 条记忆", language: language, totalCount)
        } else if ops == [.forget] {
            categoryTitle = CoreLocalization.text("记忆", language: language)
            headline = CoreLocalization.format("已移除 %d 条记忆", language: language, totalCount)
        } else {
            categoryTitle = CoreLocalization.text("记忆", language: language)
            headline = CoreLocalization.format("已更新 %d 条记忆", language: language, totalCount)
        }

        return ToolResultCard(
            id: first.id,
            kind: .memory,
            source: .memory,
            categoryTitle: categoryTitle,
            headline: headline,
            title: mergedRows.count == 1 ? mergedRows[0].title : "",
            rows: mergedRows.count > 1 ? mergedRows : [],
            action: Action(
                kind: .openMemoryFile,
                label: CoreLocalization.text("查看记忆", language: language),
                target: targetFile
            )
        )
    }

    private static func memoryCard(
        id: String, tool: String, output: JSONValue?, arguments: JSONValue?, targets: [TargetRef], language: String?
    ) -> ToolResultCard? {
        if tool == "memory_save" {
            let rawItems = output?["items"]?.arrayValue ?? arguments?["items"]?.arrayValue ?? []
            let entries: [(content: String, file: String?)] = rawItems.compactMap { item in
                guard let content = nonEmpty(item["content"]?.stringValue) else { return nil }
                return (content, nonEmpty(item["file"]?.stringValue))
            }
            if entries.count > 1 {
                let outputFiles = output?["files"]?.arrayValue?.compactMap { nonEmpty($0.stringValue) } ?? []
                let entryFiles = entries.compactMap(\.file)
                let allFiles = !outputFiles.isEmpty ? outputFiles : (!entryFiles.isEmpty ? entryFiles : targets.map(\.identifier))
                let uniqueFiles = Array(Set(allFiles))
                let targetFile = uniqueFiles.count == 1 ? uniqueFiles[0] : (nonEmpty(output?["file"]?.stringValue) ?? "MEMORY.md")
                let rows = entries.enumerated().map { index, entry in
                    DetailRow(id: "\(id)-\(index)", title: truncate(entry.content, limit: 160))
                }
                return ToolResultCard(
                    id: id,
                    kind: .memory,
                    source: .memory,
                    categoryTitle: CoreLocalization.text("记忆", language: language),
                    headline: CoreLocalization.format("已记住 %d 条", language: language, rows.count),
                    title: "",
                    rows: rows,
                    action: Action(kind: .openMemoryFile, label: CoreLocalization.text("查看记忆", language: language), target: targetFile)
                )
            }
            if entries.count == 1 {
                let file = entries[0].file
                    ?? nonEmpty(output?["file"]?.stringValue)
                    ?? targets.first?.identifier
                    ?? nonEmpty(arguments?["file"]?.stringValue)
                    ?? "MEMORY.md"
                return ToolResultCard(
                    id: id,
                    kind: .memory,
                    source: .memory,
                    categoryTitle: CoreLocalization.text("记忆", language: language),
                    headline: CoreLocalization.text("已记住", language: language),
                    title: truncate(entries[0].content, limit: 160),
                    action: Action(kind: .openMemoryFile, label: CoreLocalization.text("查看记忆", language: language), target: file)
                )
            }
        }

        let file = nonEmpty(output?["file"]?.stringValue)
            ?? targets.first?.identifier
            ?? nonEmpty(arguments?["file"]?.stringValue)
            ?? "MEMORY.md"
        let content = nonEmpty(arguments?["content"]?.stringValue)
            ?? nonEmpty(arguments?["old"]?.stringValue)
            ?? ""
        let categoryTitle: String
        let headline: String
        switch tool {
        case "memory_save":
            categoryTitle = CoreLocalization.text("记忆", language: language)
            headline = CoreLocalization.text("已记住", language: language)
        case "memory_correct":
            categoryTitle = CoreLocalization.text("更新记忆", language: language)
            headline = CoreLocalization.text("记忆已更新", language: language)
        case "memory_forget":
            categoryTitle = CoreLocalization.text("记忆", language: language)
            headline = CoreLocalization.text("已移除记忆", language: language)
        default:
            categoryTitle = CoreLocalization.text("记忆", language: language)
            headline = CoreLocalization.text("记忆", language: language)
        }

        return ToolResultCard(
            id: id,
            kind: .memory,
            source: .memory,
            categoryTitle: categoryTitle,
            headline: headline,
            title: truncate(content, limit: 160),
            action: Action(kind: .openMemoryFile, label: CoreLocalization.text("查看记忆", language: language), target: file)
        )
    }

    private static func snippetCard(
        id: String, tool: String, payload: JSONValue?, output: JSONValue?, language: String?
    ) -> ToolResultCard? {
        let category = CoreLocalization.text("文本片段", language: language)
        let copyLabel = CoreLocalization.text("复制内容", language: language)
        if tool == "snippets_search" {
            guard let items = output?.arrayValue, !items.isEmpty else { return nil }
            if items.count == 1, let first = items.first {
                let name = nonEmpty(first["name"]?.stringValue) ?? category
                let value = nonEmpty(first["expandedText"]?.stringValue) ?? nonEmpty(first["content"]?.stringValue) ?? ""
                guard !value.isEmpty else { return nil }
                return ToolResultCard(
                    id: id,
                    kind: .snippet,
                    source: .snippets,
                    categoryTitle: category,
                    headline: name,
                    title: truncate(value, limit: 200),
                    action: Action(kind: .copyText, label: copyLabel, target: value)
                )
            }
            let rows: [DetailRow] = items.prefix(5).compactMap { item in
                guard let name = nonEmpty(item["name"]?.stringValue) else { return nil }
                let preview = nonEmpty(item["expandedText"]?.stringValue) ?? nonEmpty(item["content"]?.stringValue)
                let summary = preview.map { "\(name)：\(truncate($0, limit: 80))" } ?? name
                return DetailRow(title: summary)
            }
            guard !rows.isEmpty else { return nil }
            let primaryValue = nonEmpty(items.first?["expandedText"]?.stringValue) ?? nonEmpty(items.first?["content"]?.stringValue)
            let action = primaryValue.map { Action(kind: .copyText, label: copyLabel, target: $0) }
            return ToolResultCard(
                id: id,
                kind: .snippet,
                source: .snippets,
                categoryTitle: category,
                headline: "",
                rows: rows,
                action: action
            )
        }
        let body = payload ?? output
        guard let name = nonEmpty(body?["name"]?.stringValue) else { return nil }
        let content = nonEmpty(body?["content"]?.stringValue) ?? ""
        return ToolResultCard(
            id: id,
            kind: .snippet,
            source: .snippets,
            categoryTitle: category,
            headline: name,
            title: truncate(content, limit: 200),
            action: content.isEmpty ? nil : Action(kind: .copyText, label: copyLabel, target: content)
        )
    }

    private static func bookmarkCard(
        id: String, tool: String, output: JSONValue?, language: String?
    ) -> ToolResultCard? {
        let category = CoreLocalization.text("书签与网页", language: language)
        let openLabel = CoreLocalization.text("在浏览器中打开", language: language)
        if tool == "chrome_search_bookmarks" {
            guard let items = output?.arrayValue, !items.isEmpty else { return nil }
            if items.count == 1, let first = items.first, let url = nonEmpty(first["url"]?.stringValue) {
                let title = nonEmpty(first["title"]?.stringValue) ?? url
                return ToolResultCard(
                    id: id,
                    kind: .bookmark,
                    source: .chrome,
                    categoryTitle: category,
                    headline: title,
                    title: url,
                    action: Action(kind: .openURL, label: openLabel, target: url)
                )
            }
            let rows: [DetailRow] = items.prefix(5).compactMap { item in
                guard let url = nonEmpty(item["url"]?.stringValue) else { return nil }
                let title = nonEmpty(item["title"]?.stringValue) ?? url
                return DetailRow(title: title, subtitle: url)
            }
            guard !rows.isEmpty else { return nil }
            let firstURL = nonEmpty(items.first?["url"]?.stringValue)
            return ToolResultCard(
                id: id,
                kind: .bookmark,
                source: .chrome,
                categoryTitle: category,
                headline: "",
                rows: rows,
                action: firstURL.map { Action(kind: .openURL, label: openLabel, target: $0) }
            )
        }
        guard let url = nonEmpty(output?["url"]?.stringValue) else { return nil }
        let title = nonEmpty(output?["title"]?.stringValue) ?? url
        return ToolResultCard(
            id: id,
            kind: .bookmark,
            source: .chrome,
            categoryTitle: category,
            headline: title,
            title: url,
            action: Action(kind: .openURL, label: openLabel, target: url)
        )
    }

    private static func calculationCard(
        id: String, output: JSONValue?, language: String?
    ) -> ToolResultCard? {
        guard let kind = output?["kind"]?.stringValue, kind != "history",
              let result = nonEmpty(output?["result"]?.stringValue) else { return nil }
        let equation = nonEmpty(output?["equation"]?.stringValue) ?? nonEmpty(output?["expression"]?.stringValue) ?? ""
        return ToolResultCard(
            id: id,
            kind: .calculation,
            source: .askySettings,
            categoryTitle: CoreLocalization.text("计算与换算", language: language),
            headline: result,
            title: equation,
            action: Action(kind: .copyText, label: CoreLocalization.text("复制结果", language: language), target: result)
        )
    }

    private static func clipboardCard(
        id: String, tool: String, output: JSONValue?, language: String?
    ) -> ToolResultCard? {
        let category = CoreLocalization.text("剪贴板历史", language: language)
        let copyLabel = CoreLocalization.text("复制内容", language: language)
        if tool == "clipboard_copy" {
            let text = nonEmpty(output?["text"]?.stringValue) ?? nonEmpty(output?["preview"]?.stringValue) ?? ""
            guard !text.isEmpty else { return nil }
            return ToolResultCard(
                id: id,
                kind: .clipboardItem,
                source: .clipboard,
                categoryTitle: category,
                headline: CoreLocalization.text("已复制到剪贴板", language: language),
                title: truncate(text, limit: 160),
                action: Action(kind: .copyText, label: copyLabel, target: text)
            )
        }
        guard let items = output?.arrayValue, !items.isEmpty else { return nil }
        if items.count == 1, let first = items.first {
            let text = nonEmpty(first["text"]?.stringValue) ?? nonEmpty(first["ocrText"]?.stringValue) ?? ""
            guard !text.isEmpty else { return nil }
            let sourceApp = nonEmpty(first["sourceApp"]?.stringValue) ?? category
            return ToolResultCard(
                id: id,
                kind: .clipboardItem,
                source: .clipboard,
                categoryTitle: category,
                headline: sourceApp,
                title: truncate(text, limit: 180),
                action: Action(kind: .copyText, label: copyLabel, target: text)
            )
        }
        return nil
    }

    private static func systemCapabilityCard(
        id: String, tool: String, output: JSONValue?, language: String?
    ) -> ToolResultCard? {
        switch tool {
        case "quicklinks_open":
            guard let name = nonEmpty(output?["name"]?.stringValue) else { return nil }
            let target = nonEmpty(output?["target"]?.stringValue) ?? ""
            let isWeb = target.lowercased().hasPrefix("http://") || target.lowercased().hasPrefix("https://")
            return ToolResultCard(
                id: id,
                kind: .systemCapability,
                source: .quicklinks,
                categoryTitle: CoreLocalization.text("快速链接", language: language),
                headline: name,
                title: truncate(target, limit: 160),
                action: isWeb ? Action(kind: .openURL, label: CoreLocalization.text("在浏览器中打开", language: language), target: target) : nil
            )
        case "window_tile":
            guard let title = nonEmpty(output?["title"]?.stringValue) else { return nil }
            let app = nonEmpty(output?["application"]?.stringValue) ?? ""
            return ToolResultCard(
                id: id,
                kind: .systemCapability,
                source: .windowManagement,
                categoryTitle: CoreLocalization.text("窗口管理", language: language),
                headline: title,
                title: app
            )
        case "window_restore_room":
            guard let name = nonEmpty(output?["name"]?.stringValue) else { return nil }
            return ToolResultCard(
                id: id,
                kind: .systemCapability,
                source: .windowManagement,
                categoryTitle: CoreLocalization.text("窗口管理", language: language),
                headline: name
            )
        case "system_actions_toggle", "system_actions_confirm_run":
            guard let title = nonEmpty(output?["title"]?.stringValue) else { return nil }
            let message = nonEmpty(output?["message"]?.stringValue) ?? ""
            return ToolResultCard(
                id: id,
                kind: .systemCapability,
                source: .systemActions,
                categoryTitle: CoreLocalization.text("系统动作", language: language),
                headline: title,
                title: message
            )
        default:
            return nil
        }
    }

    // MARK: - Formatting helpers

    private static func calendarCategoryTitle(
        groupName: String?,
        isUpdate: Bool,
        fallback: String? = nil,
        language: String? = nil
    ) -> String {
        let lang = CoreLocalization.normalizedLanguage(language)
        if let raw = nonEmpty(groupName) {
            let lower = raw.lowercased()
            let genericNames: Set<String> = [
                "日历", "日曆", "行事曆", "calendar", "日程", "行程", "events",
                "カレンダー", "予定", "캘린더", "일정",
                "calendario", "eventos", "calendrier", "événements", "calendário"
            ]
            if !genericNames.contains(lower) {
                switch lang {
                case "en":
                    if lower.hasSuffix("calendar") || lower.hasSuffix("schedule") || lower.hasSuffix("events") {
                        return raw
                    }
                    return "\(raw) Calendar"
                case "ja":
                    if raw.hasSuffix("カレンダー") || raw.hasSuffix("予定") {
                        return raw
                    }
                    return "\(raw)カレンダー"
                case "ko":
                    if raw.hasSuffix("캘린더") || raw.hasSuffix("일정") {
                        return raw
                    }
                    return "\(raw) 캘린더"
                case "es":
                    if lower.hasPrefix("calendario ") || lower.hasSuffix("calendario") || lower.hasSuffix("eventos") {
                        return raw
                    }
                    return "Calendario \(raw)"
                case "fr":
                    if lower.hasPrefix("calendrier ") || lower.hasSuffix("calendrier") || lower.hasSuffix("événements") {
                        return raw
                    }
                    return "Calendrier \(raw)"
                case "pt":
                    if lower.hasPrefix("calendário ") || lower.hasSuffix("calendário") || lower.hasSuffix("eventos") {
                        return raw
                    }
                    return "Calendário \(raw)"
                case "zh-Hant":
                    if raw.hasSuffix("行程") || raw.hasSuffix("行事曆") || raw.hasSuffix("日程") {
                        return raw
                    }
                    return "\(raw)行程"
                default:
                    if raw.hasSuffix("日程") {
                        return raw
                    }
                    return "\(raw)日程"
                }
            }
        }
        if let fallback { return fallback }
        return isUpdate ? CoreLocalization.text("已更新日程", language: language) : CoreLocalization.text("日历日程", language: language)
    }

    private static func reminderCategoryTitle(groupName: String?, language: String? = nil) -> String {
        let lang = CoreLocalization.normalizedLanguage(language)
        if let raw = nonEmpty(groupName), !isDefaultReminderList(raw) {
            let lower = raw.lowercased()
            switch lang {
            case "en":
                if lower.hasSuffix("reminders") || lower.hasSuffix("reminder") {
                    return raw
                }
                return "\(raw) Reminders"
            case "ja":
                if raw.hasSuffix("リマインダー") {
                    return raw
                }
                return "\(raw)のリマインダー"
            case "ko":
                if raw.hasSuffix("미리 알림") || raw.hasSuffix("알림") {
                    return raw
                }
                return "\(raw) 미리 알림"
            case "es":
                if lower.hasPrefix("recordatorios") || lower.hasSuffix("recordatorios") {
                    return raw
                }
                return "Recordatorios: \(raw)"
            case "fr":
                if lower.hasPrefix("rappels") || lower.hasSuffix("rappels") {
                    return raw
                }
                return "Rappels : \(raw)"
            case "pt":
                if lower.hasPrefix("lembretes") || lower.hasSuffix("lembretes") {
                    return raw
                }
                return "Lembretes: \(raw)"
            case "zh-Hant":
                if raw.hasSuffix("事項提醒") || raw.hasSuffix("提醒事項") || raw.hasSuffix("提醒") {
                    return raw
                }
                return "\(raw)事項提醒"
            default:
                if raw.hasSuffix("事项提醒") || raw.hasSuffix("提醒事项") || raw.hasSuffix("提醒") {
                    return raw
                }
                return "\(raw)事项提醒"
            }
        }
        return CoreLocalization.text("提醒事项", language: language)
    }

    private static func isDefaultReminderList(_ name: String) -> Bool {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "提醒" || normalized == "提醒事项" || normalized == "提醒事項"
            || normalized == "reminders" || normalized == "リマインダー" || normalized == "미리 알림"
            || normalized == "recordatorios" || normalized == "rappels" || normalized == "lembretes"
    }

    private static func isLegacyCountHeadline(_ headline: String, suffixes: [String]) -> Bool {
        let trimmed = headline.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let digits = trimmed.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty else { return false }
        let remainder = trimmed.dropFirst(digits.count)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return suffixes.contains { remainder == $0.lowercased() }
    }

    private static func parseLeadingShortDate(_ raw: String) -> (date: (month: Int, day: Int), rest: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let monthDigits = trimmed.prefix { $0.isASCII && $0.isNumber }
        guard (1...2).contains(monthDigits.count), let month = Int(monthDigits), (1...12).contains(month) else {
            return nil
        }
        let afterMonth = trimmed.dropFirst(monthDigits.count)
        guard afterMonth.first == "月" else { return nil }
        let afterMonthMark = afterMonth.dropFirst()
        let dayDigits = afterMonthMark.prefix { $0.isASCII && $0.isNumber }
        guard (1...2).contains(dayDigits.count), let day = Int(dayDigits), (1...31).contains(day) else {
            return nil
        }
        let afterDay = afterMonthMark.dropFirst(dayDigits.count)
        guard afterDay.first == "日" else { return nil }
        let rest = String(afterDay.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        return ((month, day), rest)
    }

    private static func monthDayRange(_ dates: [(month: Int, day: Int)]) -> (earliest: (month: Int, day: Int), latest: (month: Int, day: Int)) {
        let key: ((month: Int, day: Int)) -> Int = { $0.month * 100 + $0.day }
        let minDate = dates.min { key($0) < key($1) }!
        let maxDate = dates.max { key($0) < key($1) }!
        if maxDate.month - minDate.month > 6 {
            let lateYear = dates.filter { $0.month >= 7 }.min { key($0) < key($1) } ?? minDate
            let earlyYear = dates.filter { $0.month <= 6 }.max { key($0) < key($1) } ?? maxDate
            return (lateYear, earlyYear)
        }
        return (minDate, maxDate)
    }

    private static func formatMonthDayRange(_ start: (month: Int, day: Int), _ end: (month: Int, day: Int)) -> String {
        if start.month == end.month && start.day == end.day {
            return "\(start.month)月\(start.day)日"
        }
        if start.month == end.month {
            return "\(start.month)月\(start.day)日 – \(end.day)日"
        }
        return "\(start.month)月\(start.day)日 – \(end.month)月\(end.day)日"
    }

    private static func formatDateRange(_ start: Date, _ end: Date, calendar: Calendar, language: String? = nil) -> String {
        if calendar.isDate(start, inSameDayAs: end) {
            return formatMonthDayWeekday(start, calendar: calendar, language: language)
        }
        let s = calendar.dateComponents([.year, .month, .day], from: start)
        let e = calendar.dateComponents([.year, .month, .day], from: end)
        if s.year == e.year, s.month == e.month, let eDay = e.day {
            switch CoreLocalization.normalizedLanguage(language) {
            case "en":
                return "\(formatShortDate(start, calendar: calendar, language: language)) – \(eDay)"
            case "es":
                return "\(s.day ?? 0)–\(eDay) \(spanishShortMonths[s.month ?? 0])"
            case "fr":
                return "\(s.day ?? 0)–\(eDay) \(frenchShortMonths[s.month ?? 0])"
            case "pt":
                return "\(s.day ?? 0)–\(eDay) \(portugueseShortMonths[s.month ?? 0])"
            case "ko":
                return "\(formatShortDate(start, calendar: calendar, language: language)) – \(eDay)일"
            default:
                return "\(formatShortDate(start, calendar: calendar, language: language)) – \(eDay)日"
            }
        }
        return "\(formatShortDate(start, calendar: calendar, language: language)) – \(formatShortDate(end, calendar: calendar, language: language))"
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func truncate(_ value: String, limit: Int) -> String {
        let single = value.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard single.count > limit else { return single }
        return String(single.prefix(limit)) + "…"
    }

    private struct ISOFormatterBox: @unchecked Sendable {
        let fractional: ISO8601DateFormatter
        let basic: ISO8601DateFormatter
    }

    private static let isoFormatters: OSAllocatedUnfairLock<ISOFormatterBox> = {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let basic = ISO8601DateFormatter()
        basic.formatOptions = [.withInternetDateTime]
        return OSAllocatedUnfairLock(initialState: ISOFormatterBox(fractional: withFractional, basic: basic))
    }()

    private static func parseISO(_ raw: String) -> Date? {
        isoFormatters.withLock { box in
            box.fractional.date(from: raw) ?? box.basic.date(from: raw)
        }
    }

    /// Always 24-hour `HH:mm` across all supported locales.
    private static func formatTime(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
    }

    private static let englishShortMonths = [
        "", "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
    ]

    private static let englishShortWeekdays = [
        "", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"
    ]

    private static let spanishShortMonths = [
        "", "ene", "feb", "mar", "abr", "may", "jun",
        "jul", "ago", "sep", "oct", "nov", "dic"
    ]

    private static let spanishShortWeekdays = [
        "", "dom", "lun", "mar", "mié", "jue", "vie", "sáb"
    ]

    private static let frenchShortMonths = [
        "", "janv.", "févr.", "mars", "avr.", "mai", "juin",
        "juil.", "août", "sept.", "oct.", "nov.", "déc."
    ]

    private static let frenchShortWeekdays = [
        "", "dim.", "lun.", "mar.", "mer.", "jeu.", "ven.", "sam."
    ]

    private static let portugueseShortMonths = [
        "", "jan.", "fev.", "mar.", "abr.", "mai.", "jun.",
        "jul.", "ago.", "set.", "out.", "nov.", "dez."
    ]

    private static let portugueseShortWeekdays = [
        "", "dom.", "seg.", "ter.", "qua.", "qui.", "sex.", "sáb."
    ]

    private static let japaneseShortWeekdays = [
        "", "日", "月", "火", "水", "木", "金", "土"
    ]

    private static let koreanShortWeekdays = [
        "", "일", "월", "화", "수", "목", "금", "토"
    ]

    private static func formatShortDate(_ date: Date, calendar: Calendar, language: String? = nil) -> String {
        let comps = calendar.dateComponents([.month, .day], from: date)
        let m = comps.month ?? 0
        let d = comps.day ?? 0
        switch CoreLocalization.normalizedLanguage(language) {
        case "en" where (1...12).contains(m):
            return "\(englishShortMonths[m]) \(d)"
        case "es" where (1...12).contains(m):
            return "\(d) \(spanishShortMonths[m])"
        case "fr" where (1...12).contains(m):
            return "\(d) \(frenchShortMonths[m])"
        case "pt" where (1...12).contains(m):
            return "\(d) \(portugueseShortMonths[m])"
        case "ko":
            return "\(m)월 \(d)일"
        default:
            return "\(m)月\(d)日"
        }
    }

    private static func formatMonthDayWeekday(_ date: Date, calendar: Calendar, language: String? = nil) -> String {
        let comps = calendar.dateComponents([.month, .day, .weekday], from: date)
        let m = comps.month ?? 0
        let d = comps.day ?? 0
        let wd = comps.weekday ?? 0
        switch CoreLocalization.normalizedLanguage(language) {
        case "en" where (1...12).contains(m):
            let wdLabel = (1...7).contains(wd) ? englishShortWeekdays[wd] : ""
            return wdLabel.isEmpty ? "\(englishShortMonths[m]) \(d)" : "\(englishShortMonths[m]) \(d), \(wdLabel)"
        case "es" where (1...12).contains(m):
            let wdLabel = (1...7).contains(wd) ? spanishShortWeekdays[wd] : ""
            return wdLabel.isEmpty ? "\(d) \(spanishShortMonths[m])" : "\(d) \(spanishShortMonths[m]), \(wdLabel)"
        case "fr" where (1...12).contains(m):
            let wdLabel = (1...7).contains(wd) ? frenchShortWeekdays[wd] : ""
            return wdLabel.isEmpty ? "\(d) \(frenchShortMonths[m])" : "\(d) \(frenchShortMonths[m]), \(wdLabel)"
        case "pt" where (1...12).contains(m):
            let wdLabel = (1...7).contains(wd) ? portugueseShortWeekdays[wd] : ""
            return wdLabel.isEmpty ? "\(d) \(portugueseShortMonths[m])" : "\(d) \(portugueseShortMonths[m]), \(wdLabel)"
        case "ja":
            let wdLabel = (1...7).contains(wd) ? "(\(japaneseShortWeekdays[wd]))" : ""
            return "\(m)月\(d)日\(wdLabel)"
        case "ko":
            let wdLabel = (1...7).contains(wd) ? "(\(koreanShortWeekdays[wd]))" : ""
            return "\(m)월 \(d)일 \(wdLabel)".trimmingCharacters(in: .whitespaces)
        case "zh-Hant":
            let weekdays = ["", "週日", "週一", "週二", "週三", "週四", "週五", "週六"]
            let wdLabel = (1...7).contains(wd) ? weekdays[wd] : ""
            return "\(m)月\(d)日 \(wdLabel)".trimmingCharacters(in: .whitespaces)
        default:
            let weekdays = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
            let wdLabel = (1...7).contains(wd) ? weekdays[wd] : ""
            return "\(m)月\(d)日 \(wdLabel)".trimmingCharacters(in: .whitespaces)
        }
    }

    private static func formatDuration(_ seconds: Double, language: String? = nil) -> String {
        let totalMinutes = max(1, Int(exactly: (seconds / 60).rounded()) ?? 1)
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        switch CoreLocalization.normalizedLanguage(language) {
        case "en", "es", "fr", "pt":
            if hours > 0 && mins > 0 { return "\(hours) h \(mins) min" }
            if hours > 0 { return "\(hours) h" }
            return "\(mins) min"
        case "ja":
            if hours > 0 && mins > 0 { return "\(hours)時間\(mins)分" }
            if hours > 0 { return "\(hours)時間" }
            return "\(mins)分"
        case "ko":
            if hours > 0 && mins > 0 { return "\(hours)시간 \(mins)분" }
            if hours > 0 { return "\(hours)시간" }
            return "\(mins)분"
        case "zh-Hant":
            if hours > 0 && mins > 0 { return "\(hours) 小時 \(mins) 分鐘" }
            if hours > 0 { return "\(hours) 小時" }
            return "\(mins) 分鐘"
        default:
            if hours > 0 && mins > 0 { return "\(hours) 小时 \(mins) 分钟" }
            if hours > 0 { return "\(hours) 小时" }
            return "\(mins) 分钟"
        }
    }

    private static func formatDistance(_ meters: Double) -> String {
        if meters >= 1000 {
            return String(format: "%.1f km", meters / 1000)
        }
        return "\(Int(meters.rounded())) m"
    }

    /// Concise human- and model-readable text representation for reply quoting, copying, and sharing.
    public var summaryText: String {
        let display = normalizedForDisplay()
        let category = Self.nonEmpty(display.categoryTitle)
        let headline = Self.nonEmpty(display.headline)
        let title = Self.nonEmpty(display.title)
        let subtitle = Self.nonEmpty(display.subtitle)
        let extraMeta = display.metadata.compactMap(Self.nonEmpty)

        var lines: [String] = []
        switch display.kind {
        case .calendarEvent, .reminder:
            let primary = title ?? headline
            let header = [category, primary].compactMap { $0 }.joined(separator: " · ")
            if !header.isEmpty { lines.append(header) }
            let timing = [headline == primary ? nil : headline, subtitle]
                .compactMap { $0 }
                .joined(separator: " · ")
            if !timing.isEmpty { lines.append(timing) }
            lines.append(contentsOf: extraMeta)

        case .calendarSchedule, .reminderList, .mapRoutes, .mapPlaces:
            let header = [category, headline == category ? nil : headline]
                .compactMap { $0 }
                .joined(separator: " · ")
            if !header.isEmpty { lines.append(header) }
            if let title, title != headline { lines.append(title) }
            if let subtitle, subtitle != title, subtitle != headline { lines.append(subtitle) }
            for row in display.rows {
                let parts = [
                    Self.nonEmpty(row.title),
                    Self.nonEmpty(row.dateLabel),
                    Self.nonEmpty(row.subtitle),
                    Self.nonEmpty(row.trailing),
                    Self.nonEmpty(row.badge)
                ].compactMap { $0 }
                if !parts.isEmpty {
                    lines.append("- " + parts.joined(separator: " · "))
                }
            }
            lines.append(contentsOf: extraMeta)

        case .note, .messagesDraft, .shortcut, .memory, .snippet, .bookmark, .calculation, .clipboardItem, .systemCapability:
            let header = [category, headline == category ? nil : headline]
                .compactMap { $0 }
                .joined(separator: " · ")
            if !header.isEmpty { lines.append(header) }
            let body = title ?? subtitle
            if let body, body != headline { lines.append(body) }
            for row in display.rows {
                if let rowTitle = Self.nonEmpty(row.title) {
                    lines.append("- " + rowTitle)
                }
            }
            lines.append(contentsOf: extraMeta)
        }

        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !joined.isEmpty { return joined }
        return category ?? headline ?? title ?? subtitle ?? ""
    }

    private static func transportLabel(_ mode: String, language: String? = nil) -> String {
        switch mode {
        case "walking": CoreLocalization.text("步行", language: language)
        case "transit": CoreLocalization.text("公交", language: language)
        case "driving": CoreLocalization.text("驾车", language: language)
        default: mode
        }
    }
}

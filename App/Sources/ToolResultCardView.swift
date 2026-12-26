import SwiftUI
import Contracts
import Theme

/// Dedicated native result card rendered below assistant replies for completed macOS capabilities.
struct ToolResultCardView: View {
    let card: ToolResultCard
    var grouping: ChatBubbleGrouping = .solo
    var diffContent: ToolResultDiffContent? = nil
    var onCopy: (() -> Void)? = nil
    var onReply: (() -> Void)? = nil
    var onShare: (() -> Void)? = nil
    var onAction: (ToolResultCard.Action) -> Void = { _ in }
    @State private var showingDiffPopover = false

    private var displayCard: ToolResultCard {
        card.normalizedForDisplay()
    }

    var body: some View {
        let model = displayCard
        ChatCardShell(.result, grouping: grouping, identifier: "tool-result-card-" + model.id,
                      menu: contextMenu(for: model.action)) {
            ChatCardHeader(title: model.categoryTitle) {
                DataSourceIcon(source: model.source)
            }
        } content: {
            hasContent(model) ? content : nil
        } footer: {
            model.action != nil || diffContent != nil ? actionBar : nil
        }
    }

    private func contextMenu(for action: ToolResultCard.Action?) -> ChatCardMenu {
        var menu = ChatCardMenu(onCopy: onCopy, onReply: onReply, onShare: onShare)
        if let action {
            menu.actions.append(.init(title: action.label) { onAction(action) })
        }
        return menu
    }

    // MARK: - Content

    private func hasContent(_ model: ToolResultCard) -> Bool {
        switch model.kind {
        case .calendarSchedule, .reminderList:
            return !model.rows.isEmpty
        case .mapPlaces, .mapRoutes:
            return !model.rows.isEmpty || !model.headline.isEmpty
        default:
            return !model.headline.isEmpty || !model.title.isEmpty || model.subtitle?.isEmpty == false ||
                !model.rows.isEmpty || !model.metadata.isEmpty
        }
    }

    @ViewBuilder
    private var content: some View {
        switch displayCard.kind {
        case .calendarEvent:
            calendarEventContent
        case .calendarSchedule:
            calendarScheduleContent
        case .reminder:
            reminderContent
        case .reminderList:
            reminderListContent
        case .note, .messagesDraft, .shortcut, .calculation, .systemCapability:
            summaryContent
        case .memory, .snippet, .bookmark, .clipboardItem:
            memoryContent
        case .mapRoutes:
            mapRoutesContent
        case .mapPlaces:
            mapPlacesContent
        }
    }

    // MARK: - Calendar

    private var calendarEventContent: some View {
        let parts = splitSubtitleParts(displayCard.subtitle)
        let firstPart = parts.first
        let isAllDay = firstPart.map(Self.isAllDayLabel) ?? false
        let location = displayCard.metadata.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        let eventTitle: String
        let timeText: String?
        let dateText: String?
        if isAllDay {
            eventTitle = displayCard.title.isEmpty ? displayCard.headline : displayCard.title
            timeText = firstPart
            dateText = displayCard.headline == eventTitle ? nil : displayCard.headline
        } else if !displayCard.title.isEmpty && displayCard.headline != displayCard.title {
            eventTitle = displayCard.title
            timeText = Self.normalizeTimeRange(displayCard.headline)
            dateText = firstPart
        } else {
            eventTitle = displayCard.title.isEmpty ? displayCard.headline : displayCard.title
            timeText = nil
            dateText = firstPart
        }

        return ChatCardScheduleRow(title: eventTitle, time: timeText, date: dateText, location: location)
    }

    private var calendarScheduleContent: some View {
        ChatCardDetailList(spacing: ChatCardTokens.listSpacing) {
            ChatCardDetailRows(items: displayCard.rows, limit: ChatCardTokens.entryLimit) { row in
                let parsed = resolveScheduleDateTime(for: row)
                ChatCardScheduleRow(
                    title: row.title,
                    time: parsed.time,
                    date: parsed.date,
                    location: row.subtitle
                )
            }
        }
    }

    // MARK: - Reminders

    @ViewBuilder
    private var reminderContent: some View {
        let parts = splitSubtitleParts(displayCard.subtitle)
        if !displayCard.title.isEmpty {
            ChatCardScheduleRow(
                title: displayCard.title,
                time: Self.normalizeTimeRange(displayCard.headline),
                date: parts.first,
                location: nil
            )
        } else {
            ChatCardScheduleRow(title: displayCard.headline, location: displayCard.subtitle)
        }
    }

    private var reminderListContent: some View {
        ChatCardDetailList(spacing: ChatCardTokens.listSpacing) {
            ChatCardDetailRows(items: displayCard.rows, limit: ChatCardTokens.entryLimit) { row in
                let parsed = resolveReminderDateTime(for: row)
                let hasDateTime = parsed.time != nil || parsed.date != nil
                ChatCardScheduleRow(title: row.title, time: parsed.time, date: parsed.date,
                                    location: hasDateTime ? nil : row.badge, locationLines: 1)
            }
        }
    }

    // MARK: - Summary (Notes, Messages Draft, Shortcut, Memory)

    private var summaryContent: some View {
        let rawBody = !displayCard.title.isEmpty ? displayCard.title : (displayCard.subtitle ?? "")
        let bodyText = Self.collapseLineBreaks(rawBody)
        return ChatCardDetailRow {
            if !displayCard.headline.isEmpty {
                ChatCardDetailHeading(text: displayCard.headline)
            }
            if !bodyText.isEmpty {
                ChatCardDetailText(text: bodyText, lines: 2)
            }
        }
    }

    @ViewBuilder
    private var memoryContent: some View {
        if displayCard.rows.isEmpty {
            summaryContent
        } else {
            ChatCardEntryList(title: displayCard.headline, items: displayCard.rows) { row in
                ChatCardBullet(text: Self.collapseLineBreaks(row.title))
            }
        }
    }

    // MARK: - Maps (Routes & Places)

    private var mapRoutesContent: some View {
        ChatCardRouteList(headline: displayCard.headline, rows: displayCard.rows, segments: splitSubtitleParts)
    }

    private var mapPlacesContent: some View {
        let places: [(id: String, name: String, address: String?)] = {
            if !displayCard.rows.isEmpty {
                return displayCard.rows.map { ($0.id, $0.title, $0.subtitle) }
            }
            guard !displayCard.headline.isEmpty else { return [] }
            return [(displayCard.id, displayCard.headline, displayCard.subtitle)]
        }()

        return ChatCardDetailList(spacing: ChatCardTokens.listSpacing) {
            ForEach(places, id: \.id) { place in
                ChatCardDetailRow {
                    ChatCardDetailHeading(text: place.name)
                    if let address = place.address, !address.isEmpty {
                        ChatCardDetailText(text: address, lines: 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var actionBar: some View {
        ChatCardActionBar(layout: .stacked) {
            if let action = displayCard.action {
                ChatCardActionButton(title: action.label, identifier: "tool-result-action-" + displayCard.id) {
                    onAction(action)
                }
            }
            if let diffContent {
                ChatCardActionButton(title: NSLocalizedString("查看改动", comment: ""),
                                     identifier: "tool-result-diff-button-" + displayCard.id) {
                    showingDiffPopover.toggle()
                }
                .popover(isPresented: $showingDiffPopover, arrowEdge: .trailing) {
                    ChatCardDiffView(
                        title: displayCard.headline.isEmpty ? displayCard.categoryTitle : displayCard.headline,
                        diffContent: diffContent
                    )
                }
            }
        }
    }

    // MARK: - Shared Visuals & Parsing Helpers

    private func splitSubtitleParts(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        return raw
            .components(separatedBy: " · ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func resolveScheduleDateTime(for row: ToolResultCard.DetailRow) -> (time: String?, date: String?) {
        if let date = row.dateLabel, !date.isEmpty {
            let rawTime = (row.badge?.isEmpty == false) ? row.badge : Self.stripLeadingShortDate(row.trailing).rest
            return (rawTime.map(Self.normalizeTimeRange), date)
        }
        let split = Self.stripLeadingShortDate(row.trailing)
        let date = split.date ?? (displayCard.headline.isEmpty ? nil : displayCard.headline)
        let time = split.rest.map(Self.normalizeTimeRange)
        return (time, date)
    }

    private func resolveReminderDateTime(for row: ToolResultCard.DetailRow) -> (time: String?, date: String?) {
        if let date = row.dateLabel, !date.isEmpty {
            let split = Self.stripLeadingShortDate(row.trailing)
            let time = (split.rest ?? row.trailing).map(Self.normalizeTimeRange)
            return (time, date)
        }
        guard let trailing = row.trailing, !trailing.isEmpty else {
            return (nil, nil)
        }
        let split = Self.stripLeadingShortDate(trailing)
        let date = split.date ?? (displayCard.headline.isEmpty ? nil : displayCard.headline)
        let time = split.rest.map(Self.normalizeTimeRange)
        return (time, date)
    }

    private static func isAllDayLabel(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "全天" || lower == "all day"
    }

    private static func collapseLineBreaks(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeTimeRange(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("–") else { return trimmed }
        let parts = trimmed.components(separatedBy: "–").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return trimmed }
        return "\(parts[0]) - \(parts[1])"
    }

    private static let englishShortMonths: Set<String> = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
    ]

    private static func stripLeadingShortDate(_ raw: String?) -> (date: String?, rest: String?) {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return (nil, nil)
        }
        // Chinese short date prefix: "11月28日 ..."
        let monthDigits = trimmed.prefix { $0.isASCII && $0.isNumber }
        if (1...2).contains(monthDigits.count),
           let month = Int(monthDigits), (1...12).contains(month) {
            let afterMonth = trimmed.dropFirst(monthDigits.count)
            if afterMonth.first == "月" {
                let afterMonthMark = afterMonth.dropFirst()
                let dayDigits = afterMonthMark.prefix { $0.isASCII && $0.isNumber }
                if (1...2).contains(dayDigits.count),
                   let day = Int(dayDigits), (1...31).contains(day) {
                    let afterDay = afterMonthMark.dropFirst(dayDigits.count)
                    if afterDay.first == "日" {
                        let dateStr = "\(month)月\(day)日"
                        let rest = String(afterDay.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                        return (dateStr, rest.isEmpty ? nil : rest)
                    }
                }
            }
        }
        // English short date prefix: "Nov 28 ..."
        let tokens = trimmed.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        if tokens.count >= 2,
           englishShortMonths.contains(String(tokens[0])),
           let day = Int(tokens[1]), (1...31).contains(day) {
            let dateStr = "\(tokens[0]) \(day)"
            let rest = tokens.count == 3 ? String(tokens[2]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
            return (dateStr, rest.isEmpty ? nil : rest)
        }
        return (nil, trimmed)
    }
}

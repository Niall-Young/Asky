import SwiftUI
import Contracts
import Theme
import ToolService

struct ToolResultDiffContent: Hashable, Sendable {
    let before: String
    let after: String
}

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

    private static let bodyLineHeight = ChatCardTokens.bodyLineHeight
    private static let headingLineHeight = ChatCardTokens.headingLineHeight
    private static let maxVisibleMemoryRows = 5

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
        ChatCardDetailList(spacing: 16) {
            ForEach(displayCard.rows) { row in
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
        ChatCardDetailList(spacing: 16) {
            ForEach(displayCard.rows) { row in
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
            VStack(alignment: .leading, spacing: 8) {
                if !displayCard.headline.isEmpty {
                    ChatCardDetailHeading(text: displayCard.headline)
                }
                ChatCardDetailList(spacing: 6) {
                    ChatCardDetailRows(items: displayCard.rows, limit: Self.maxVisibleMemoryRows) { row in
                        let bodyText = Self.collapseLineBreaks(row.title)
                        if !bodyText.isEmpty {
                            HStack(alignment: .top, spacing: 6) {
                                Text("·")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(ThemeColor.kTextSubtlest)
                                Text(bodyText)
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundStyle(ThemeColor.kTextSubtlest)
                                    .lineSpacing(4)
                                    .lineLimit(2)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Maps (Routes & Places)

    private var mapRoutesContent: some View {
        ChatCardDetailList(spacing: 12) {
            routeHeadline

            ForEach(displayCard.rows) { row in
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(row.title)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(ThemeColor.kText)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: Self.bodyLineHeight, alignment: .leading)

                        let segments = splitSubtitleParts(row.subtitle)
                        if !segments.isEmpty {
                            HStack(spacing: 8) {
                                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                                    if index > 0 {
                                        verticalRule(height: 12)
                                    }
                                    Text(segment)
                                        .font(.system(size: 14, weight: .regular))
                                        .monospacedDigit()
                                        .foregroundStyle(ThemeColor.kTextSubtlest)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.88)
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(height: Self.bodyLineHeight)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if let trailing = row.trailing, !trailing.isEmpty {
                        Text(trailing)
                            .font(.system(size: 14, weight: .regular))
                            .monospacedDigit()
                            .foregroundStyle(ThemeColor.kText)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(height: Self.bodyLineHeight)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var routeHeadline: some View {
        let components = displayCard.headline.components(separatedBy: " → ")
        if components.count == 2 {
            HStack(spacing: 8) {
                Text(components[0])
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(NSLocalizedString("至", comment: ""))
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Text(components[1])
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .frame(height: Self.headingLineHeight)
        } else if !displayCard.headline.isEmpty {
            ChatCardDetailHeading(text: displayCard.headline)
        }
    }

    private var mapPlacesContent: some View {
        let places: [(id: String, name: String, address: String?)] = {
            if !displayCard.rows.isEmpty {
                return displayCard.rows.map { ($0.id, $0.title, $0.subtitle) }
            }
            guard !displayCard.headline.isEmpty else { return [] }
            return [(displayCard.id, displayCard.headline, displayCard.subtitle)]
        }()

        return ChatCardDetailList(spacing: 16) {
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
                    ToolResultDiffPopover(
                        title: displayCard.headline.isEmpty ? displayCard.categoryTitle : displayCard.headline,
                        diffContent: diffContent
                    )
                }
            }
        }
    }

    // MARK: - Shared Visuals & Parsing Helpers

    private func verticalRule(height: CGFloat) -> some View {
        Rectangle()
            .fill(ThemeColor("borderPrimary"))
            .frame(width: 1, height: height)
    }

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

/// Computes `QuickActionDiff` off the main thread (E27/E30) and renders red-deletion / green-insertion comparison
/// inside `AskyScrollView` (E24).
private struct ToolResultDiffPopover: View {
    let title: String
    let diffContent: ToolResultDiffContent

    @Environment(\.colorScheme) private var scheme
    @State private var computedDiff: QuickActionDiff?
    @State private var isComputing = true
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(NSLocalizedString("改动对比", comment: ""))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ThemeColor.kText.color(for: scheme))
                if !title.isEmpty {
                    Text(title)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(ThemeColor.kTextSubtlest.color(for: scheme))
                        .fileNameLineLimit(1)
                }
                Spacer(minLength: 8)
                Button(copied ? NSLocalizedString("已复制", comment: "") : NSLocalizedString("复制新内容", comment: "")) {
                    if MessageClipboard.copy(diffContent.after) {
                        copied = true
                    }
                }
                .buttonStyle(.pressless)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ThemeColor.kTextSubtle.color(for: scheme))
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(ThemeColor("backgroundPrimarySubtle").color(for: scheme))
                )
            }

            AskyScrollView(.vertical) {
                Group {
                    if isComputing {
                        HStack {
                            Spacer(minLength: 0)
                            ProgressView()
                                .controlSize(.small)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 24)
                    } else if let computedDiff {
                        Text(computedDiff.attributed(for: scheme))
                            .font(.system(size: 13))
                            .lineSpacing(4)
                            .foregroundStyle(ThemeColor.kText.color(for: scheme))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(NSLocalizedString("暂无差异", comment: ""))
                            .font(.system(size: 13))
                            .foregroundStyle(ThemeColor.kTextSubtle.color(for: scheme))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: 300)
        }
        .padding(14)
        .frame(width: 380)
        .task(id: diffContent) {
            isComputing = true
            let before = diffContent.before
            let after = diffContent.after
            let result = await Task.detached(priority: .userInitiated) {
                QuickActionDiff(before: before, after: after)
            }.value
            guard !Task.isCancelled else { return }
            computedDiff = result
            isComputing = false
        }
    }
}

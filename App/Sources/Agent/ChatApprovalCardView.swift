import SwiftUI
import Contracts
import Theme

/// Non-focus-stealing inline HITL approval card rendered inside the active chat transcript.
/// Reuses the exact card shell, border, typography, open list rhythm, and button tokens from `ToolResultCardView`.
struct ChatApprovalCardView: View {
    let request: ConfirmationRequest
    var remaining: Int = 0
    var grouping: ChatBubbleGrouping = .solo
    let onResolve: (ConfirmationDecision) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var isDeleteAction: Bool {
        ConfirmationCenter.isDeleteTool(request.tool)
    }

    private var allowsSessionApproval: Bool {
        ConfirmationCenter.allowsSessionApproval(for: request)
    }

    private var presentation: ApprovalCardPresentation {
        ApprovalCardPresentation.build(
            for: request,
            title: ConfirmationCenter.title(for: request),
            remaining: remaining
        )
    }

    var body: some View {
        let bubbleShape = UnevenRoundedRectangle(
            cornerRadii: grouping.cornerRadii(for: .leading, outerRadius: ToolResultCardView.cardCornerRadius),
            style: .circular
        )
        let model = presentation
        VStack(alignment: .leading, spacing: 0) {
            header(title: model.headerTitle, remainingLabel: model.remainingLabel)
            Rectangle()
                .fill(SolidWindowPalette.chatCardDivider(contrast: contrast))
                .frame(height: 1)

            contentSection(model)
                .padding(.vertical, 12)

            actionSection
                .padding(.top, 4)
                .padding(.bottom, 16)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 360, alignment: .leading)
        .background {
            bubbleShape.fill(SolidWindowPalette.chatBubble(scheme))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat-approval-card-" + request.id)
    }

    private func header(title: String, remainingLabel: String?) -> some View {
        HStack(spacing: 12) {
            DataSourceIcon(source: ConfirmationCenter.dataSource(for: request.tool))
                .frame(width: 24, height: 24)
            Text(title)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(ThemeColor.kText)
                .lineLimit(1)
                .frame(minHeight: 22, alignment: .leading)
            Spacer(minLength: 8)
            if let remainingLabel {
                Text(remainingLabel)
                    .font(.system(size: 12, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .lineLimit(1)
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 11)
    }

    private func contentSection(_ model: ApprovalCardPresentation) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let externalBanner = model.externalBanner {
                Text(externalBanner)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let schedule = model.schedule {
                scheduleBlock(schedule)
            } else if let headline = model.headline, !headline.isEmpty {
                Text(headline)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let command = model.commandBlock, !command.isEmpty {
                Text(command)
                    .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(ThemeColor.kText)
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !model.rows.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(model.rows) { row in
                        rowView(row)
                    }
                }
            }
        }
    }

    private func scheduleBlock(_ schedule: ApprovalScheduleBlock) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !schedule.title.isEmpty {
                Text(schedule.title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if schedule.time != nil || schedule.date != nil {
                timeDateRow(time: schedule.time, date: schedule.date, size: 16, weight: .medium,
                            color: ThemeColor.kText, strikethrough: false)
                    .frame(minHeight: 24)
            }
            if let location = schedule.location, !location.isEmpty {
                Text(location)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func rowView(_ row: ApprovalCardRow) -> some View {
        switch row.kind {
        case let .diff(label, after, before):
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                if case let .timeDate(afterTime, afterDate) = after,
                   case let .timeDate(beforeTime, beforeDate) = before {
                    alignedTimeDateDiff(
                        afterTime: afterTime, afterDate: afterDate,
                        beforeTime: beforeTime, beforeDate: beforeDate
                    )
                } else {
                    valueView(after, size: 15, weight: .medium, color: ThemeColor.kText, strikethrough: false)
                    valueView(before, size: 13.5, weight: .regular, color: ThemeColor.kTextSubtlest, strikethrough: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case let .field(label, value):
            VStack(alignment: .leading, spacing: 4) {
                if let label, !label.isEmpty {
                    Text(label)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                }
                valueView(value, size: 14, weight: .medium, color: ThemeColor.kTextSubtle, strikethrough: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case let .notice(text):
            Text(text)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .lineSpacing(5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func valueView(
        _ value: ApprovalDisplayValue,
        size: CGFloat,
        weight: Font.Weight,
        color: ThemeColor,
        strikethrough: Bool
    ) -> some View {
        switch value {
        case let .text(text, monospaced):
            Text(text)
                .font(.system(size: size, weight: weight))
                .strikethrough(strikethrough, color: color.color(for: scheme))
                .foregroundStyle(color)
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(OptionalMonospacedDigit(enabled: monospaced))
        case let .timeDate(time, date):
            timeDateRow(time: time, date: date, size: size, weight: weight, color: color, strikethrough: strikethrough)
        }
    }

    private func timeDateRow(
        time: String?,
        date: String?,
        size: CGFloat,
        weight: Font.Weight,
        color: ThemeColor,
        strikethrough: Bool
    ) -> some View {
        let hasTime = !(time?.isEmpty ?? true)
        let hasDate = !(date?.isEmpty ?? true)
        return HStack(spacing: 8) {
            if let time, !time.isEmpty {
                Text(time)
                    .font(.system(size: size, weight: weight))
                    .monospacedDigit()
                    .strikethrough(strikethrough, color: color.color(for: scheme))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if hasTime && hasDate {
                Rectangle()
                    .fill(ThemeColor("borderPrimary"))
                    .frame(width: 1, height: max(12, size - 1))
            }
            if let date, !date.isEmpty {
                Text(date)
                    .font(.system(size: size, weight: weight))
                    .monospacedDigit()
                    .strikethrough(strikethrough, color: color.color(for: scheme))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
    }

    private func alignedTimeDateDiff(
        afterTime: String?,
        afterDate: String?,
        beforeTime: String?,
        beforeDate: String?
    ) -> some View {
        let hasAnyTime = !(afterTime?.isEmpty ?? true) || !(beforeTime?.isEmpty ?? true)
        let hasAnyDate = !(afterDate?.isEmpty ?? true) || !(beforeDate?.isEmpty ?? true)
        return Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
            alignedTimeDateDiffRow(
                time: afterTime, date: afterDate,
                hasAnyTime: hasAnyTime, hasAnyDate: hasAnyDate,
                weight: .medium, color: ThemeColor.kText, strikethrough: false
            )
            alignedTimeDateDiffRow(
                time: beforeTime, date: beforeDate,
                hasAnyTime: hasAnyTime, hasAnyDate: hasAnyDate,
                weight: .regular, color: ThemeColor.kTextSubtlest, strikethrough: true
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func alignedTimeDateDiffRow(
        time: String?,
        date: String?,
        hasAnyTime: Bool,
        hasAnyDate: Bool,
        weight: Font.Weight,
        color: ThemeColor,
        strikethrough: Bool
    ) -> some View {
        let hasTime = !(time?.isEmpty ?? true)
        let hasDate = !(date?.isEmpty ?? true)
        GridRow {
            if hasAnyTime {
                Text(time ?? "")
                    .font(.system(size: 15, weight: weight))
                    .monospacedDigit()
                    .strikethrough(strikethrough, color: color.color(for: scheme))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if hasAnyTime && hasAnyDate {
                Rectangle()
                    .fill(ThemeColor("borderPrimary"))
                    .frame(width: 1, height: 14)
                    .opacity(hasTime && hasDate ? 1 : 0)
            }
            if hasAnyDate {
                Text(date ?? "")
                    .font(.system(size: 15, weight: weight))
                    .monospacedDigit()
                    .strikethrough(strikethrough, color: color.color(for: scheme))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private var actionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            ApprovalActionButton(
                title: NSLocalizedString("批准一次", comment: ""),
                tone: isDeleteAction ? .destructive : .prominent
            ) {
                onResolve(.approved)
            }
            .accessibilityIdentifier("chat-approval-once-" + request.id)

            if allowsSessionApproval {
                ApprovalActionButton(
                    title: NSLocalizedString("本次对话允许", comment: ""),
                    tone: .subtle
                ) {
                    onResolve(.approvedForSession)
                }
                .accessibilityIdentifier("chat-approval-session-" + request.id)
            }

            ApprovalActionButton(
                title: NSLocalizedString("拒绝", comment: ""),
                tone: .subtle
            ) {
                onResolve(.rejected)
            }
            .accessibilityIdentifier("chat-approval-reject-" + request.id)
        }
    }
}

private struct OptionalMonospacedDigit: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.monospacedDigit()
        } else {
            content
        }
    }
}

private enum ApprovalDisplayValue: Sendable {
    case text(String, monospaced: Bool)
    case timeDate(time: String?, date: String?)
}

private struct ApprovalScheduleBlock: Sendable {
    var title: String
    var time: String?
    var date: String?
    var location: String?
}

private struct ApprovalCardRow: Identifiable, Sendable {
    enum Kind: Sendable {
        case field(label: String?, value: ApprovalDisplayValue)
        case diff(label: String, after: ApprovalDisplayValue, before: ApprovalDisplayValue)
        case notice(String)
    }

    let id: String
    let kind: Kind
}

private struct ApprovalCardPresentation: Sendable {
    let headerTitle: String
    let externalBanner: String?
    let schedule: ApprovalScheduleBlock?
    let headline: String?
    let commandBlock: String?
    let rows: [ApprovalCardRow]
    let remainingLabel: String?

    static func build(for request: ConfirmationRequest, title: String, remaining: Int) -> ApprovalCardPresentation {
        let externalBanner: String? = if case .mcp = request.origin {
            stripTrailingSentencePeriod(NSLocalizedString("外部应用请求执行这项操作。", comment: ""))
        } else {
            nil
        }
        let remainingLabel = remaining > 0
            ? String(format: NSLocalizedString("还有 %d 项", comment: ""), remaining)
            : nil

        var schedule: ApprovalScheduleBlock?
        var headline: String?
        var commandBlock: String?
        var rows: [ApprovalCardRow] = []

        func appendRow(_ kind: ApprovalCardRow.Kind) {
            rows.append(ApprovalCardRow(id: "row-\(rows.count)", kind: kind))
        }

        let rawTarget = cleanWhitespace(request.target)
        var pendingCalendarName: String?

        if request.tool.hasPrefix("cli_") {
            commandBlock = rawTarget
        } else if request.tool == "calendar_create_event" {
            let calendarName = extractBracketedValue(from: rawTarget) ?? stripMiddleDotPrefix(rawTarget)
            if !calendarName.isEmpty {
                pendingCalendarName = calendarName
            }
            schedule = ApprovalScheduleBlock(title: "", time: nil, date: nil, location: nil)
        } else if request.tool == "calendar_delete_event" {
            schedule = ApprovalScheduleBlock(title: unwrapTargetTitle(rawTarget), time: nil, date: nil, location: nil)
        } else if request.tool == "reminders_create" {
            let listName = extractBracketedValue(from: rawTarget) ?? rawTarget
            if !listName.isEmpty {
                appendRow(.field(
                    label: NSLocalizedString("提醒列表", comment: ""),
                    value: .text(listName, monospaced: false)
                ))
            }
        } else if request.tool == "notes_create" {
            let folderName = extractBracketedValue(from: rawTarget) ?? rawTarget
            if !folderName.isEmpty {
                appendRow(.field(
                    label: NSLocalizedString("文件夹", comment: ""),
                    value: .text(folderName, monospaced: false)
                ))
            }
        } else if request.tool == "notes_append" {
            let parsed = parseNoteAppendTarget(rawTarget)
            headline = parsed.title
            if let folder = parsed.folder, !folder.isEmpty {
                appendRow(.field(
                    label: NSLocalizedString("文件夹", comment: ""),
                    value: .text(folder, monospaced: false)
                ))
            }
        } else if request.tool == "messages_prepare_draft" {
            let recipient = rawTarget.hasPrefix("Messages：")
                ? String(rawTarget.dropFirst("Messages：".count))
                : rawTarget
            if !recipient.isEmpty {
                appendRow(.field(
                    label: NSLocalizedString("收件人", comment: ""),
                    value: .text(recipient, monospaced: false)
                ))
            }
        } else if request.tool == "memory_correct" || request.tool == "chrome_activate_tab" {
            // Headline/diff comes from `changes`.
        } else if rawTarget.contains(" · ") {
            let segments = splitMiddleDotSegments(rawTarget)
            if let first = segments.first {
                headline = unwrapTargetTitle(first)
            }
            for segment in segments.dropFirst() {
                appendStructuredSegment(segment, append: appendRow)
            }
        } else if !rawTarget.isEmpty {
            headline = unwrapTargetTitle(rawTarget)
        }

        for (index, rawChange) in request.changes.enumerated() {
            let value = cleanWhitespace(rawChange)
            guard !value.isEmpty else { continue }

            if request.tool == "memory_forget" && value == "删除这一行" {
                continue
            }
            if request.tool == "shortcuts_run" && value == "无输入" {
                continue
            }
            if request.tool == "memory_correct", value.hasPrefix("改为：") {
                let before = unwrapTargetTitle(rawTarget)
                let after = String(value.dropFirst("改为：".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                appendRow(.diff(
                    label: NSLocalizedString("内容", comment: ""),
                    after: .text(after, monospaced: false),
                    before: .text(before, monospaced: false)
                ))
                continue
            }
            if request.tool == "calendar_delete_event",
               value.hasPrefix("删除 "), value.hasSuffix(" 的这次日程") {
                let rawDate = String(value.dropFirst(3).dropLast(6))
                let split = splitTimeAndDate(rawDate)
                schedule?.time = split.time
                schedule?.date = split.date
                continue
            }
            if request.tool == "calendar_create_event" {
                if index == 0, let created = extractPrefixedBracket(value, prefix: "新建「") {
                    schedule?.title = created
                    continue
                }
                let rangeParts = value.components(separatedBy: " – ")
                if rangeParts.count == 2 {
                    let split = splitTimeAndDateRange(start: rangeParts[0], end: rangeParts[1])
                    schedule?.time = split.time
                    schedule?.date = split.date
                    continue
                }
                if value.hasPrefix("地点：") {
                    schedule?.location = String(value.dropFirst("地点：".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    continue
                }
            }
            if request.tool == "reminders_create",
               let created = extractPrefixedBracket(value, prefix: "新建提醒「") {
                headline = created
                continue
            }
            if request.tool == "notes_create" {
                if index == 0, let created = extractPrefixedBracket(value, prefix: "新建「") {
                    headline = created
                    continue
                }
                if index > 0 {
                    appendRow(.field(
                        label: NSLocalizedString("内容", comment: ""),
                        value: .text(value, monospaced: false)
                    ))
                    continue
                }
            }
            if request.tool == "chrome_activate_tab" {
                if index == 0, let tabTitle = extractPrefixedBracket(value, prefix: "切换到「") {
                    headline = tabTitle
                    continue
                }
                if index > 0 {
                    appendRow(.field(
                        label: NSLocalizedString("页面地址", comment: ""),
                        value: .text(value, monospaced: false)
                    ))
                    continue
                }
            }

            if let parsed = parseLabeledChange(value) {
                appendRow(parsed)
            } else {
                appendStructuredSegment(value, append: appendRow)
            }
        }

        if let pendingCalendarName {
            appendRow(.field(
                label: NSLocalizedString("日历", comment: ""),
                value: .text(pendingCalendarName, monospaced: false)
            ))
        }

        if let rawNote = request.note?.trimmingCharacters(in: .whitespacesAndNewlines), !rawNote.isEmpty {
            appendNoteRow(rawNote, append: appendRow)
        }

        if let rawDetails = request.details?.trimmingCharacters(in: .whitespacesAndNewlines), !rawDetails.isEmpty {
            let lines = rawDetails
                .components(separatedBy: .newlines)
                .flatMap { splitMiddleDotSegments($0) }
                .map { cleanWhitespace($0) }
                .filter { !$0.isEmpty }
            for line in lines {
                if let parsed = parseLabeledChange(line) {
                    appendRow(parsed)
                } else {
                    appendRow(.field(
                        label: NSLocalizedString("说明", comment: ""),
                        value: .text(line, monospaced: false)
                    ))
                }
            }
        }

        if let s = schedule, s.title.isEmpty && s.time == nil && s.date == nil && s.location == nil {
            schedule = nil
        }

        if schedule == nil && headline == nil && commandBlock == nil && rows.isEmpty && !rawTarget.isEmpty {
            headline = rawTarget
        }

        return ApprovalCardPresentation(
            headerTitle: stripHeaderPunctuation(title),
            externalBanner: externalBanner,
            schedule: schedule,
            headline: headline,
            commandBlock: commandBlock,
            rows: rows,
            remainingLabel: remainingLabel
        )
    }

    private static func parseLabeledChange(_ text: String) -> ApprovalCardRow.Kind? {
        let separator: String.Index
        if let idx = text.firstIndex(of: "：") {
            separator = idx
        } else if let idx = text.firstIndex(of: ":"), !text.hasPrefix("http://"), !text.hasPrefix("https://") {
            separator = idx
        } else {
            return nil
        }

        let rawField = String(text[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
        let content = String(text[text.index(after: separator)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawField.isEmpty, !content.isEmpty, rawField.count <= 12 else { return nil }

        let labelMap = [
            "开始": "开始时间",
            "结束": "结束时间",
            "到期": "到期时间",
            "工作目录": "工作目录",
            "标题": "标题",
            "内容": "内容",
            "正文": "正文",
            "链接": "链接",
            "路径": "路径",
            "名称": "名称",
            "地点": "地点",
            "追加": "追加",
            "添加": "追加",
            "草稿": "草稿",
            "输入": "输入",
            "日历": "日历"
        ]
        let label = NSLocalizedString(labelMap[rawField] ?? rawField, comment: "")
        let isDateField = rawField == "开始" || rawField == "结束" || rawField == "到期"
        let isMonospaced = isDateField || rawField == "工作目录" || rawField == "路径"

        if let arrow = content.range(of: " → ") {
            let beforeRaw = String(content[..<arrow.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let afterRaw = String(content[arrow.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if isDateField {
                let beforeSplit = splitTimeAndDate(beforeRaw)
                let afterSplit = splitTimeAndDate(afterRaw)
                return .diff(
                    label: label,
                    after: .timeDate(time: afterSplit.time, date: afterSplit.date),
                    before: .timeDate(time: beforeSplit.time, date: beforeSplit.date)
                )
            }
            return .diff(
                label: label,
                after: .text(afterRaw, monospaced: isMonospaced),
                before: .text(beforeRaw, monospaced: isMonospaced)
            )
        }

        if isDateField {
            let split = splitTimeAndDate(content)
            return .field(label: label, value: .timeDate(time: split.time, date: split.date))
        }
        return .field(label: label, value: .text(content, monospaced: isMonospaced))
    }

    private static func appendNoteRow(_ rawNote: String, append: (ApprovalCardRow.Kind) -> Void) {
        if rawNote == "重复日程：仅修改本次" {
            append(.notice(NSLocalizedString("此次只修改重复日程中的这一次", comment: "")))
            return
        }
        if rawNote == "重复日程：仅删除本次" {
            append(.notice(NSLocalizedString("此次只删除重复日程中的这一次", comment: "")))
            return
        }
        let overlap = rawNote.components(separatedBy: " ")
        if overlap.count == 3, overlap[0] == "与", overlap[2] == "个日程时间重叠", let count = Int(overlap[1]) {
            append(.notice(String(format: NSLocalizedString("与 %d 个日程时间重叠", comment: ""), count)))
            return
        }
        append(.notice(stripTrailingSentencePeriod(NSLocalizedString(rawNote, comment: ""))))
    }

    private static func appendStructuredSegment(_ segment: String, append: (ApprovalCardRow.Kind) -> Void) {
        let parts = splitMiddleDotSegments(segment)
        for part in parts {
            let trimmed = cleanWhitespace(part)
            guard !trimmed.isEmpty else { continue }
            if let labeled = parseLabeledChange(trimmed) {
                append(labeled)
            } else {
                append(.field(label: nil, value: .text(stripTrailingSentencePeriod(trimmed), monospaced: false)))
            }
        }
    }

    private static func unwrapTargetTitle(_ raw: String) -> String {
        let prefixes = ["日程「", "备忘录「", "快捷指令「", "记忆「", "提醒列表「", "Notes「"]
        for prefix in prefixes {
            if let extracted = extractPrefixedBracket(raw, prefix: prefix) {
                return extracted
            }
        }
        return raw
    }

    private static func parseNoteAppendTarget(_ raw: String) -> (title: String, folder: String?) {
        guard raw.hasPrefix("备忘录「"),
              let close = raw.firstIndex(of: "」") else {
            return (unwrapTargetTitle(raw), nil)
        }
        let title = String(raw[raw.index(raw.startIndex, offsetBy: 4)..<close])
        let rest = String(raw[raw.index(after: close)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if rest.hasPrefix("（"), rest.hasSuffix("）") {
            let folder = String(rest.dropFirst().dropLast())
            return (title, folder)
        }
        return (title, nil)
    }

    private static func extractPrefixedBracket(_ text: String, prefix: String) -> String? {
        guard text.hasPrefix(prefix), text.hasSuffix("」") else { return nil }
        return String(text.dropFirst(prefix.count).dropLast())
    }

    private static func extractBracketedValue(from text: String) -> String? {
        guard let open = text.firstIndex(of: "「"),
              let close = text.lastIndex(of: "」"),
              open < close else { return nil }
        return String(text[text.index(after: open)..<close])
    }

    private static func stripMiddleDotPrefix(_ text: String) -> String {
        splitMiddleDotSegments(text).last ?? text
    }

    private static func splitMiddleDotSegments(_ text: String) -> [String] {
        guard text.contains("·") else { return [text] }
        return text
            .components(separatedBy: "·")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func cleanWhitespace(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func stripHeaderPunctuation(_ value: String) -> String {
        let leadingPunctuation = CharacterSet(charactersIn: "¿¡")
        let trailingPunctuation = CharacterSet(charactersIn: "?？!！。.")
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = result.unicodeScalars.first, leadingPunctuation.contains(first) {
            result.unicodeScalars.removeFirst()
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        while let last = result.unicodeScalars.last, trailingPunctuation.contains(last) {
            result.unicodeScalars.removeLast()
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    private static func stripTrailingSentencePeriod(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasSuffix("。") {
            result.removeLast()
        }
        return result
    }

    private static func parseISODate(_ value: String) -> Date? {
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: value) { return date }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso.date(from: value)
    }

    private static func displayLocale() -> (locale: Locale, usesCJK: Bool) {
        let preferred = (Bundle.main.preferredLocalizations.first ?? "zh-Hans").lowercased()
        let isTraditional = preferred.hasPrefix("zh-hant") || preferred.hasPrefix("zh_hant")
            || preferred.hasPrefix("zh-tw") || preferred.hasPrefix("zh-hk") || preferred.hasPrefix("zh-mo")
        let isChinese = preferred.hasPrefix("zh")
        let isJapanese = preferred.hasPrefix("ja")
        let identifier: String = switch true {
        case isTraditional: "zh_Hant"
        case isChinese: "zh_CN"
        case isJapanese: "ja"
        case preferred.hasPrefix("ko"): "ko"
        case preferred.hasPrefix("es"): "es"
        case preferred.hasPrefix("fr"): "fr"
        case preferred.hasPrefix("pt"): "pt"
        default: "en"
        }
        return (Locale(identifier: identifier), isChinese || isJapanese)
    }

    private static func formatDateLabel(_ date: Date) -> String {
        let (locale, usesCJK) = displayLocale()
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = .current
        let sameYear = Calendar.current.component(.year, from: date) == Calendar.current.component(.year, from: Date())
        if usesCJK {
            formatter.dateFormat = sameYear ? "M月d日 EEE" : "yyyy年M月d日"
        } else {
            formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd EEE" : "yMMMd")
        }
        return formatter.string(from: date)
    }

    private static func formatTimeLabel(_ date: Date) -> String {
        let (locale, _) = displayLocale()
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = .current
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private static func splitTimeAndDate(_ raw: String) -> (time: String?, date: String?) {
        guard let date = parseISODate(raw) else { return (nil, raw) }
        return (formatTimeLabel(date), formatDateLabel(date))
    }

    private static func splitTimeAndDateRange(start rawStart: String, end rawEnd: String) -> (time: String?, date: String?) {
        guard let start = parseISODate(rawStart), let end = parseISODate(rawEnd) else {
            return (nil, "\(rawStart) - \(rawEnd)")
        }
        if Calendar.current.isDate(start, inSameDayAs: end) {
            return ("\(formatTimeLabel(start)) - \(formatTimeLabel(end))", formatDateLabel(start))
        }
        return (
            "\(formatTimeLabel(start)) - \(formatTimeLabel(end))",
            "\(formatDateLabel(start)) - \(formatDateLabel(end))"
        )
    }
}

private struct ApprovalActionButton: View {
    enum Tone {
        case prominent
        case subtle
        case destructive
    }

    let title: String
    let tone: Tone
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    private var fillColor: Color {
        switch tone {
        case .prominent:
            return SolidWindowPalette.actionFill(scheme).opacity(hovered ? 0.90 : 1)
        case .destructive:
            return hovered
                ? ThemeColor.kBackgroundNegative.color(for: scheme).opacity(0.18)
                : ThemeColor("backgroundPrimarySubtle").color(for: scheme)
        case .subtle:
            return hovered
                ? ThemeColor("borderIntense").color(for: scheme)
                : ThemeColor("backgroundPrimarySubtle").color(for: scheme)
        }
    }

    private var foregroundColor: Color {
        switch tone {
        case .prominent:
            return SolidWindowPalette.actionForeground(scheme)
        case .destructive:
            return ThemeColor.kTextNegative.color(for: scheme)
        case .subtle:
            return hovered
                ? ThemeColor.kText.color(for: scheme)
                : ThemeColor.kTextSubtle.color(for: scheme)
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(foregroundColor)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background {
                    shape.fill(fillColor)
                }
                .contentShape(shape)
        }
        .buttonStyle(.pressScale)
        .actionArrowCursor()
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    }
}

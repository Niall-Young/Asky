import SwiftUI
import Contracts
import Theme

/// Non-focus-stealing inline HITL approval card rendered inside the active chat transcript.
/// Reuses the exact card shell, border, typography, and button tokens from `ToolResultCardView` and `ChatFormView`.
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
        ApprovalCardPresentation.build(for: request, remaining: remaining)
    }

    var body: some View {
        let bubbleShape = UnevenRoundedRectangle(
            cornerRadii: grouping.cornerRadii(for: .leading, outerRadius: ToolResultCardView.cardCornerRadius),
            style: .circular
        )
        let model = presentation
        VStack(alignment: .leading, spacing: 0) {
            header(remainingLabel: model.remainingLabel)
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

    private func header(remainingLabel: String?) -> some View {
        HStack(spacing: 12) {
            DataSourceIcon(source: ConfirmationCenter.dataSource(for: request.tool))
                .frame(width: 24, height: 24)
            Text(ConfirmationCenter.title(for: request))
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
        VStack(alignment: .leading, spacing: 10) {
            if let externalBanner = model.externalBanner {
                Text(externalBanner)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let headline = model.headline, !headline.isEmpty {
                Text(headline)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let command = model.commandBlock, !command.isEmpty {
                Text(command)
                    .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(ThemeColor.kText)
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(SolidWindowPalette.chatCodeBlock(scheme))
                    )
            }

            if !model.rows.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 {
                            Rectangle()
                                .fill(SolidWindowPalette.chatCardDivider(contrast: contrast))
                                .frame(height: 1)
                        }
                        rowView(row)
                    }
                }
                .padding(.horizontal, 12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(ThemeColor("backgroundPrimarySubtle").color(for: scheme))
                )
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: ApprovalCardRow) -> some View {
        switch row.kind {
        case let .diff(label, before, after, monospaced):
            VStack(alignment: .leading, spacing: 5) {
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: "−")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                        Text(before)
                            .font(.system(size: 13.5, weight: .regular))
                            .strikethrough(true, color: ThemeColor.kTextSubtlest.color(for: scheme))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: "→")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(ThemeColor.kText)
                        Text(after)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(ThemeColor.kText)
                            .lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .modifier(OptionalMonospacedDigit(enabled: monospaced))
            }
            .padding(.vertical, 9)

        case let .field(label, value, monospaced):
            if let label, !label.isEmpty {
                if Self.prefersStackedField(label: label, value: value) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(label)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                        Text(value)
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundStyle(ThemeColor.kText)
                            .lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .modifier(OptionalMonospacedDigit(enabled: monospaced))
                    }
                    .padding(.vertical, 9)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(label)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 8)
                        Text(value)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(ThemeColor.kText)
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                            .modifier(OptionalMonospacedDigit(enabled: monospaced))
                    }
                    .padding(.vertical, 9)
                }
            } else {
                Text(value)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(OptionalMonospacedDigit(enabled: monospaced))
                    .padding(.vertical, 9)
            }

        case let .notice(text):
            Text(text)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 9)
        }
    }

    private static func prefersStackedField(label: String, value: String) -> Bool {
        value.contains("\n") || value.count > 22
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

private struct ApprovalCardRow: Identifiable, Sendable {
    enum Kind: Sendable {
        case field(label: String?, value: String, monospaced: Bool)
        case diff(label: String, before: String, after: String, monospaced: Bool)
        case notice(String)
    }

    let id: String
    let kind: Kind
}

private struct ApprovalCardPresentation: Sendable {
    let externalBanner: String?
    let headline: String?
    let commandBlock: String?
    let rows: [ApprovalCardRow]
    let remainingLabel: String?

    static func build(for request: ConfirmationRequest, remaining: Int) -> ApprovalCardPresentation {
        let externalBanner: String? = if case .mcp = request.origin {
            stripTrailingSentencePeriod(NSLocalizedString("外部应用请求执行这项操作。", comment: ""))
        } else {
            nil
        }
        let remainingLabel = remaining > 0
            ? String(format: NSLocalizedString("还有 %d 项", comment: ""), remaining)
            : nil

        var headline: String?
        var commandBlock: String?
        var rows: [ApprovalCardRow] = []

        func appendRow(_ kind: ApprovalCardRow.Kind) {
            rows.append(ApprovalCardRow(id: "row-\(rows.count)", kind: kind))
        }

        let rawTarget = cleanWhitespace(request.target)
        if request.tool.hasPrefix("cli_") {
            commandBlock = rawTarget
        } else if request.tool == "calendar_create_event" {
            let calendarName = extractBracketedValue(from: rawTarget) ?? stripMiddleDotPrefix(rawTarget)
            if !calendarName.isEmpty {
                appendRow(.field(label: NSLocalizedString("日历", comment: ""), value: calendarName, monospaced: false))
            }
        } else if request.tool == "reminders_create" {
            let listName = extractBracketedValue(from: rawTarget) ?? rawTarget
            if !listName.isEmpty {
                appendRow(.field(label: NSLocalizedString("提醒列表", comment: ""), value: listName, monospaced: false))
            }
        } else if request.tool == "notes_create" {
            let folderName = extractBracketedValue(from: rawTarget) ?? rawTarget
            if !folderName.isEmpty {
                appendRow(.field(label: NSLocalizedString("文件夹", comment: ""), value: folderName, monospaced: false))
            }
        } else if request.tool == "notes_append" {
            let parsed = parseNoteAppendTarget(rawTarget)
            headline = parsed.title
            if let folder = parsed.folder, !folder.isEmpty {
                appendRow(.field(label: NSLocalizedString("文件夹", comment: ""), value: folder, monospaced: false))
            }
        } else if request.tool == "messages_prepare_draft" {
            let recipient = rawTarget.hasPrefix("Messages：")
                ? String(rawTarget.dropFirst("Messages：".count))
                : rawTarget
            if !recipient.isEmpty {
                appendRow(.field(label: NSLocalizedString("收件人", comment: ""), value: recipient, monospaced: false))
            }
        } else if request.tool == "memory_correct" {
            // Rendered as a before → after diff row below.
        } else if request.tool == "chrome_activate_tab" {
            // Headline comes from the tab title in `changes`.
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
                appendRow(.diff(label: NSLocalizedString("内容", comment: ""), before: before, after: after, monospaced: false))
                continue
            }
            if request.tool == "calendar_delete_event",
               value.hasPrefix("删除 "), value.hasSuffix(" 的这次日程") {
                let rawDate = String(value.dropFirst(3).dropLast(6))
                appendRow(.field(
                    label: NSLocalizedString("时间", comment: ""),
                    value: formatDisplayDate(rawDate),
                    monospaced: true
                ))
                continue
            }
            if request.tool == "calendar_create_event" {
                if index == 0, let created = extractPrefixedBracket(value, prefix: "新建「") {
                    headline = created
                    continue
                }
                let rangeParts = value.components(separatedBy: " – ")
                if rangeParts.count == 2 {
                    appendRow(.field(
                        label: NSLocalizedString("时间", comment: ""),
                        value: formatDisplayDateRange(start: rangeParts[0], end: rangeParts[1]),
                        monospaced: true
                    ))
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
                    appendRow(.field(label: NSLocalizedString("内容", comment: ""), value: value, monospaced: false))
                    continue
                }
            }
            if request.tool == "chrome_activate_tab" {
                if index == 0, let tabTitle = extractPrefixedBracket(value, prefix: "切换到「") {
                    headline = tabTitle
                    continue
                }
                if index > 0 {
                    appendRow(.field(label: NSLocalizedString("页面地址", comment: ""), value: value, monospaced: false))
                    continue
                }
            }

            if let parsed = parseLabeledChange(value, tool: request.tool) {
                appendRow(parsed)
            } else {
                appendStructuredSegment(value, append: appendRow)
            }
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
                if let parsed = parseLabeledChange(line, tool: request.tool) {
                    appendRow(parsed)
                } else {
                    appendRow(.field(label: NSLocalizedString("说明", comment: ""), value: line, monospaced: false))
                }
            }
        }

        // Preserve headline/target if everything else was empty.
        if headline == nil && commandBlock == nil && rows.isEmpty && !rawTarget.isEmpty {
            headline = rawTarget
        }

        return ApprovalCardPresentation(
            externalBanner: externalBanner,
            headline: headline,
            commandBlock: commandBlock,
            rows: rows,
            remainingLabel: remainingLabel
        )
    }

    private static func parseLabeledChange(_ text: String, tool: String) -> ApprovalCardRow.Kind? {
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
            var before = String(content[..<arrow.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            var after = String(content[arrow.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if isDateField {
                before = formatDisplayDate(before)
                after = formatDisplayDate(after)
            }
            return .diff(label: label, before: before, after: after, monospaced: isMonospaced)
        }

        let formattedValue = isDateField ? formatDisplayDate(content) : content
        return .field(label: label, value: formattedValue, monospaced: isMonospaced)
    }

    private static func appendNoteRow(_ rawNote: String, append: (ApprovalCardRow.Kind) -> Void) {
        if rawNote == "重复日程：仅修改本次" {
            append(.field(
                label: NSLocalizedString("范围", comment: ""),
                value: NSLocalizedString("此次只修改重复日程中的这一次", comment: ""),
                monospaced: false
            ))
            return
        }
        if rawNote == "重复日程：仅删除本次" {
            append(.field(
                label: NSLocalizedString("范围", comment: ""),
                value: NSLocalizedString("此次只删除重复日程中的这一次", comment: ""),
                monospaced: false
            ))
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
            if let labeled = parseLabeledChange(trimmed, tool: "") {
                append(labeled)
            } else {
                append(.field(label: nil, value: stripTrailingSentencePeriod(trimmed), monospaced: false))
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

    private static func formatDisplayDate(_ raw: String) -> String {
        guard let date = parseISODate(raw) else { return raw }
        let (locale, usesCJK) = displayLocale()
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = .current
        let sameYear = Calendar.current.component(.year, from: date) == Calendar.current.component(.year, from: Date())
        if usesCJK {
            formatter.dateFormat = sameYear ? "M月d日 HH:mm" : "yyyy年M月d日 HH:mm"
        } else {
            formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd HHmm" : "yMMMd HHmm")
        }
        return formatter.string(from: date)
    }

    private static func formatDisplayDateRange(start rawStart: String, end rawEnd: String) -> String {
        guard let start = parseISODate(rawStart), let end = parseISODate(rawEnd) else {
            return "\(formatDisplayDate(rawStart)) - \(formatDisplayDate(rawEnd))"
        }
        if Calendar.current.isDate(start, inSameDayAs: end) {
            let (locale, _) = displayLocale()
            let timeOnly = DateFormatter()
            timeOnly.locale = locale
            timeOnly.timeZone = .current
            timeOnly.dateFormat = "HH:mm"
            return "\(formatDisplayDate(rawStart)) - \(timeOnly.string(from: end))"
        }
        return "\(formatDisplayDate(rawStart)) - \(formatDisplayDate(rawEnd))"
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

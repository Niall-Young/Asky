import SwiftUI
import Contracts
import Theme

/// Contiguous run of cardless `.tool` items aggregated into one compact collapsible rail.
struct ChatActivityRun: Identifiable, Equatable {
    let id: String
    let items: [ChatItem]
    let isGroupRunning: Bool

    static func isCardlessTool(_ item: ChatItem) -> Bool {
        if case .tool = item.kind {
            return item.resultCard == nil && item.generatedFiles.isEmpty && !item.isLiveCalendarResult
        }
        return false
    }

    static func extract(from items: [ChatItem], isGroupRunning: Bool) -> [ChatActivityRun] {
        var runs: [ChatActivityRun] = []
        var buffer: [ChatItem] = []

        func flush() {
            guard let first = buffer.first else { return }
            runs.append(ChatActivityRun(id: "activity-run-\(first.id)", items: buffer, isGroupRunning: isGroupRunning))
            buffer.removeAll(keepingCapacity: true)
        }

        for item in items {
            if isCardlessTool(item) {
                buffer.append(item)
            } else {
                flush()
            }
        }
        flush()
        return runs
    }

    var hasRunningItem: Bool {
        items.contains { $0.kind == .tool(nil) }
    }

    var failedCount: Int {
        items.reduce(0) { count, item in
            guard case .tool(let status) = item.kind else { return count }
            switch status {
            case .failed, .rejected, .pendingVerification:
                return count + 1
            default:
                return count
            }
        }
    }

    var hasError: Bool { failedCount > 0 }
}

/// Compact single-line auto-collapsing tool activity rail for cardless tool executions
/// (`cli_*`, `mcp_*`, `skill_read`, `web_search`, etc.).
/// Reuses Asky's chat bubble surface, border, warning tint, `.pressless`, `AskyScrollView`, and middle truncation.
struct ChatActivityRailView: View {
    let run: ChatActivityRun
    var onOpenPermissions: () -> Void = {}

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false
    @State private var headerHovered = false

    private static let cornerRadius: CGFloat = 16

    private var summaryText: String {
        if run.hasRunningItem {
            if run.items.count == 1, let only = run.items.first {
                let name = only.toolName ?? only.text
                return String(format: NSLocalizedString("正在调用 %@", comment: ""), name)
            }
            return String(format: NSLocalizedString("正在执行 %d 项工具调用", comment: ""), run.items.count)
        }
        if run.hasError {
            return String(format: NSLocalizedString("%d 项工具执行异常", comment: ""), run.failedCount)
        }
        if run.items.count == 1, let only = run.items.first {
            let clean = only.text.replacingOccurrences(of: "…", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { return clean }
            return only.toolName ?? NSLocalizedString("工具调用记录", comment: "")
        }
        return String(format: NSLocalizedString("已完成 %d 项工具调用", comment: ""), run.items.count)
    }

    private var leadingDetailPreview: String? {
        guard !isExpanded else { return nil }
        if run.items.count == 1, let summary = run.items.first?.toolArgumentSummary, !summary.isEmpty {
            return summary
        }
        let names = run.items.compactMap(\.toolName)
        guard !names.isEmpty, run.items.count > 1 else { return nil }
        return names.prefix(3).joined(separator: ", ")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        let border = SolidWindowPalette.chatCardBorder(contrast: contrast)
        let surfaceFill = run.hasError
            ? ThemeColor.kBackgroundWarningSubtle.color(for: scheme)
            : SolidWindowPalette.chatBubble(scheme)

        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    leadingStatusIcon
                    Text(summaryText)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(run.hasError ? ThemeColor.kWarning : (headerHovered ? ThemeColor.kText : ThemeColor.kTextSubtle))
                        .lineLimit(1)
                    if let detail = leadingDetailPreview {
                        Text(detail)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .fileNameLineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(mingCute: "chevron.down", size: 12)
                        .foregroundStyle(run.hasError ? ThemeColor.kWarning : ThemeColor.kIconSubtle)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)
            .onHover { headerHovered = $0 }
            .accessibilityLabel(summaryText)
            .accessibilityIdentifier("chat-activity-rail-toggle-" + run.id)

            if isExpanded {
                Rectangle()
                    .fill(border)
                    .frame(height: 1)
                    .padding(.horizontal, 12)

                AskyScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(run.items) { item in
                            ActivityToolStepRow(
                                item: item,
                                onOpenPermissions: onOpenPermissions
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
                .frame(maxHeight: 200)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: AgentLayout.assistantBubbleMaxWidth, alignment: .leading)
        .background {
            shape.fill(surfaceFill)
        }
        .overlay {
            shape.strokeBorder(border, lineWidth: 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(run.id)
    }

    @ViewBuilder
    private var leadingStatusIcon: some View {
        if run.hasRunningItem {
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.66)
                .frame(width: 14, height: 14)
        } else if run.hasError {
            Image(mingCute: "warning", size: 14)
                .foregroundStyle(ThemeColor.kWarning)
        } else {
            Image(mingCute: run.items.last?.toolSymbol ?? "gearshape", size: 14)
                .foregroundStyle(ThemeColor.kIconSubtle)
        }
    }
}

private struct ActivityToolStepRow: View {
    let item: ChatItem
    let onOpenPermissions: () -> Void

    private var status: ExecutionStatus? {
        if case .tool(let s) = item.kind { return s }
        return nil
    }

    private var isErrorStatus: Bool {
        status == .failed || status == .rejected || status == .pendingVerification
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center, spacing: 8) {
                stepIcon
                Text(item.toolName ?? item.text)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isErrorStatus ? ThemeColor.kWarning : ThemeColor.kText)
                    .lineLimit(1)
                if let argSummary = item.toolArgumentSummary, !argSummary.isEmpty {
                    Text(argSummary)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .fileNameLineLimit(1)
                }
                Spacer(minLength: 0)
            }

            if let error = item.toolError?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
                Text(error)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(ThemeColor.kWarning)
                    .lineLimit(2)
                    .padding(.leading, 22)
            }

            if item.needsPermissionSettings {
                Button(NSLocalizedString("管理权限…", comment: ""), action: onOpenPermissions)
                    .buttonStyle(.pressless)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .padding(.leading, 22)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var stepIcon: some View {
        switch status {
        case nil, .awaitingConfirmation:
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.6)
                .frame(width: 14, height: 14)
        case .completed:
            Image(mingCute: "checkmark", size: 12)
                .foregroundStyle(ThemeColor.kTextPositive)
                .frame(width: 14, height: 14)
        case .failed, .rejected, .pendingVerification:
            Image(mingCute: "warning", size: 13)
                .foregroundStyle(ThemeColor.kWarning)
                .frame(width: 14, height: 14)
        case .cancelled, .suggestion:
            Image(mingCute: "xmark", size: 11)
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .frame(width: 14, height: 14)
        }
    }
}

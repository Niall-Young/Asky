import SwiftUI
import Contracts
import Theme

/// Inline confirmation. Session permissions and resolution stay with ConfirmationCenter.
struct ChatApprovalCardView: View {
    let request: ConfirmationRequest
    var remaining: Int = 0
    var grouping: ChatBubbleGrouping = .solo
    let onResolve: (ConfirmationDecision) -> Void

    private var presentation: ApprovalCardPresentation {
        ApprovalCardPresentation.build(
            for: request,
            title: ConfirmationCenter.title(for: request),
            remaining: remaining
        )
    }

    var body: some View {
        let model = presentation
        ChatCardShell(.approval, grouping: grouping, identifier: "chat-approval-card-" + request.id) {
            ChatCardHeader(title: .plain(model.headerTitle),
                           icon: ConfirmationCenter.dataSource(for: request.tool).map(ChatCardIcon.dataSource) ?? .fallbackSymbol,
                           trailing: model.remainingCount > 0 ? .remainingCount(model.remainingCount) : .none)
        } content: {
            model.hasContent ? contentSection(model) : nil
        } footer: {
            decision
        }
    }

    private var decision: ChatCardFooter {
        let approve = ChatCardAction(title: NSLocalizedString("批准一次", comment: ""),
                                     identifier: "chat-approval-once-" + request.id) { onResolve(.approved) }
        var secondary: [ChatCardAction] = []
        if ConfirmationCenter.allowsSessionApproval(for: request) {
            secondary.append(.init(title: NSLocalizedString("本次对话允许", comment: ""),
                                   identifier: "chat-approval-session-" + request.id) { onResolve(.approvedForSession) })
        }
        secondary.append(.init(title: NSLocalizedString("拒绝", comment: ""),
                               identifier: "chat-approval-reject-" + request.id) { onResolve(.rejected) })
        return .decision(primary: approve, secondary: secondary)
    }

    private func contentSection(_ model: ApprovalCardPresentation) -> some View {
        ChatCardDetailList {
            if let externalBanner = model.externalBanner {
                Text(externalBanner)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let schedule = model.schedule {
                ChatCardScheduleRow(title: schedule.title, time: schedule.time, date: schedule.date,
                                    location: schedule.location, expanded: true)
            } else if let headline = model.headline, !headline.isEmpty {
                ChatCardDetailHeading(text: headline, lines: nil)
            }

            if let command = model.commandBlock, !command.isEmpty {
                ChatCardCommandBlock(command: command)
            }

            ForEach(model.rows) { row in
                rowView(row)
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: ApprovalCardRow) -> some View {
        switch row.kind {
        case let .diff(label, after, before):
            ChatCardChangeRow(label: label, value: after, previous: before)
        case let .field(label, value):
            ChatCardChangeRow(label: label, value: value)
        case let .notice(text):
            ChatCardDetailText(text: text)
        }
    }
}

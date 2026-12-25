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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingReasonInput = false
    @State private var rejectionReason = ""
    @FocusState private var reasonFieldFocused: Bool

    private var isDeleteAction: Bool {
        ConfirmationCenter.isDeleteTool(request.tool)
    }

    private var allowsSessionApproval: Bool {
        ConfirmationCenter.allowsSessionApproval(for: request)
    }

    private var trimmedReason: String {
        rejectionReason.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let border = SolidWindowPalette.chatCardBorder(contrast: contrast)
        let bubbleShape = UnevenRoundedRectangle(
            cornerRadii: grouping.cornerRadii(for: .leading, outerRadius: ToolResultCardView.cardCornerRadius),
            style: .circular
        )
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle()
                .fill(border)
                .frame(height: 1)

            VStack(alignment: .leading, spacing: 6) {
                Text(ConfirmationCenter.message(for: request, remaining: remaining))
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)

                if let details = request.details?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !details.isEmpty {
                    Text(details)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .lineSpacing(4)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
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
        .overlay {
            bubbleShape.strokeBorder(border, lineWidth: 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat-approval-card-" + request.id)
    }

    private var header: some View {
        HStack(spacing: 12) {
            DataSourceIcon(source: ConfirmationCenter.dataSource(for: request.tool))
                .frame(width: 24, height: 24)
            Text(ConfirmationCenter.title(for: request))
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(ThemeColor.kText)
                .lineLimit(1)
                .frame(minHeight: 22, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(.top, 12)
        .padding(.bottom, 11)
    }

    private var actionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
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
            }

            HStack(spacing: 8) {
                ApprovalActionButton(
                    title: NSLocalizedString("拒绝", comment: ""),
                    tone: .subtle
                ) {
                    onResolve(.rejected)
                }
                .accessibilityIdentifier("chat-approval-reject-" + request.id)

                ApprovalActionButton(
                    title: NSLocalizedString("拒绝并说明", comment: ""),
                    tone: .subtle,
                    isActive: showingReasonInput
                ) {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                        showingReasonInput.toggle()
                    }
                    if showingReasonInput {
                        reasonFieldFocused = true
                    }
                }
                .accessibilityIdentifier("chat-approval-reject-reason-toggle-" + request.id)
            }

            if showingReasonInput {
                HStack(spacing: 8) {
                    TextField(
                        NSLocalizedString("输入拒绝原因", comment: ""),
                        text: $rejectionReason,
                        prompt: Text(NSLocalizedString("输入拒绝原因", comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                    )
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(ThemeColor.kText)
                    .focused($reasonFieldFocused)
                    .environment(\.settingsInputStyle, .borderlessSolid)
                    .environment(\.settingsInputFill, SolidWindowPalette.inputBackground(scheme))
                    .environment(\.settingsInputHeight, ChatFormMetrics.controlHeight)
                    .environment(\.settingsInputCornerRadius, ChatFormMetrics.controlCornerRadius)
                    .settingsInputSurface(scheme: scheme, focused: reasonFieldFocused)
                    .onSubmit(submitRejectionWithReason)
                    .accessibilityIdentifier("chat-approval-reason-input-" + request.id)

                    ApprovalActionButton(
                        title: NSLocalizedString("发送拒绝", comment: ""),
                        tone: .prominent,
                        compact: true,
                        isDisabled: trimmedReason.isEmpty
                    ) {
                        submitRejectionWithReason()
                    }
                    .accessibilityIdentifier("chat-approval-reason-submit-" + request.id)
                }
                .transition(.opacity)
            }
        }
    }

    private func submitRejectionWithReason() {
        let reason = trimmedReason
        guard !reason.isEmpty else { return }
        onResolve(.rejectedWithReason(reason))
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
    var isActive: Bool = false
    var compact: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    private var cornerRadius: CGFloat { compact ? ChatFormMetrics.controlCornerRadius : 12 }
    private var height: CGFloat { compact ? ChatFormMetrics.controlHeight : 36 }

    private var fillColor: Color {
        switch tone {
        case .prominent:
            return SolidWindowPalette.actionFill(scheme).opacity(isDisabled ? 0.42 : (hovered ? 0.90 : 1))
        case .destructive:
            return hovered
                ? ThemeColor.kBackgroundNegative.color(for: scheme).opacity(0.18)
                : ThemeColor("backgroundPrimarySubtle").color(for: scheme)
        case .subtle:
            if hovered || isActive {
                return ThemeColor("borderIntense").color(for: scheme)
            }
            return ThemeColor("backgroundPrimarySubtle").color(for: scheme)
        }
    }

    private var foregroundColor: Color {
        switch tone {
        case .prominent:
            return SolidWindowPalette.actionForeground(scheme).opacity(isDisabled ? 0.65 : 1)
        case .destructive:
            return ThemeColor.kTextNegative.color(for: scheme)
        case .subtle:
            return (hovered || isActive)
                ? ThemeColor.kText.color(for: scheme)
                : ThemeColor.kTextSubtle.color(for: scheme)
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Button(action: action) {
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(foregroundColor)
                .lineLimit(1)
                .padding(.horizontal, compact ? 12 : 10)
                .frame(maxWidth: compact ? nil : .infinity)
                .frame(height: height)
                .background {
                    shape.fill(fillColor)
                }
                .contentShape(shape)
        }
        .buttonStyle(.pressless)
        .disabled(isDisabled)
        .onHover { hovered = !isDisabled && $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    }
}

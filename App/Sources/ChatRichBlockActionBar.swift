import SwiftUI
import Theme

private struct ChatRichCopyToastKey: EnvironmentKey {
    static var defaultValue: (() -> Void)? { nil }
}

extension EnvironmentValues {
    @Entry var chatIsInsidePreviewModal = false
    var chatRichCopyToastAction: (() -> Void)? {
        get { self[ChatRichCopyToastKey.self] }
        set { self[ChatRichCopyToastKey.self] = newValue }
    }
}

struct ChatRichBlockActionBar: View {
    var previewHelp = L10n.text("预览")
    var copyHelp = L10n.text("复制")
    var onPreview: (() -> Void)?
    let onCopy: () -> Bool

    @Environment(\.chatIsInsidePreviewModal) private var insidePreview
    @Environment(\.chatRichCopyToastAction) private var toast
    @State private var feedbackID: UUID?
    @State private var hovered: Action?

    private enum Action { case preview, copy }

    static func needsCodePreview(_ code: String) -> Bool {
        var lines = 1
        var length = 0
        for character in code {
            if character.isNewline {
                lines += 1
                length = 0
            } else {
                length += 1
            }
            if lines >= 12 || length > 96 { return true }
        }
        return false
    }

    @discardableResult
    static func copy(_ write: () -> Bool, toast: (() -> Void)?) -> UUID? {
        guard write() else { return nil }
        if let toast { toast() }
        else { WindowRoomHUD.shared.show(L10n.text("复制成功"), kind: .success) }
        return UUID()
    }

    var body: some View {
        HStack(spacing: 4) {
            if let onPreview, !insidePreview {
                button(.preview, help: previewHelp, action: onPreview) {
                    Image(mingCute: "arrow.up.left.and.arrow.down.right", size: 14)
                }
            }
            button(.copy, help: feedbackID == nil ? copyHelp : L10n.text("复制成功"), action: {
                feedbackID = Self.copy(onCopy, toast: toast)
            }) {
                if feedbackID != nil {
                    Image(mingCute: "checkmark", size: 14)
                } else {
                    Image("ChatCopy").resizable().scaledToFit().frame(width: 14, height: 14)
                }
            }
        }
        .task(id: feedbackID) {
            guard feedbackID != nil else { return }
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { feedbackID = nil }
        }
    }

    private func button(_ kind: Action, help: String, action: @escaping () -> Void,
                        @ViewBuilder icon: () -> some View) -> some View {
        let active = hovered == kind || (kind == .copy && feedbackID != nil)
        return Button(action: action) {
            icon()
                .frame(width: ChatCardTokens.richActionSize, height: ChatCardTokens.richActionSize)
                .foregroundStyle(active ? ThemeColor.kText : ThemeColor("iconSubtlest"))
                .background { if hovered == kind { Circle().fill(ThemeColor.kInteractionHover) } }
                .contentShape(Circle())
        }
        .buttonStyle(.pressScale)
        .onHover { inside in
            if inside { hovered = kind } else if hovered == kind { hovered = nil }
        }
        .help(help)
        .accessibilityLabel(help)
        .chatCardAccessibility(kind == .copy ? "chat-rich-copy" : "chat-rich-preview", action: action)
    }
}

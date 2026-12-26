import SwiftUI
import Theme
import ToolService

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

struct ChatCardHeaderIconAction {
    fileprivate enum Kind {
        case copy(() -> Bool)
        case expand(() -> Void)
        case symbol(String, () -> Void)
    }

    fileprivate let kind: Kind
    fileprivate let label: String
    fileprivate let identifier: String

    @MainActor
    static func copy(text: String, accessibilityLabel: String,
                     write: @escaping (String) -> Bool = { MessageClipboard.copy($0) }) -> Self {
        copy(accessibilityLabel: accessibilityLabel) { write(text) }
    }

    // Rich blocks can copy PNG data, CSV or attributed content.
    fileprivate static func copy(accessibilityLabel: String, write: @escaping () -> Bool) -> Self {
        Self(kind: .copy(write), label: accessibilityLabel, identifier: "chat-rich-copy")
    }

    static func expand(action: @escaping () -> Void, accessibilityLabel: String) -> Self {
        Self(kind: .expand(action), label: accessibilityLabel, identifier: "chat-rich-preview")
    }

    static func revealInFinder(action: @escaping () -> Void, accessibilityLabel: String) -> Self {
        .action(symbol: "folder", accessibilityLabel: accessibilityLabel, action: action)
    }

    static func action(symbol: String, accessibilityLabel: String, action: @escaping () -> Void) -> Self {
        Self(kind: .symbol(symbol, action), label: accessibilityLabel, identifier: "chat-rich-" + symbol)
    }
}

struct ChatRichBlockActionBar: View {
    private let actions: [ChatCardHeaderIconAction]
    @Environment(\.chatIsInsidePreviewModal) private var insidePreview

    init(actions: [ChatCardHeaderIconAction]) {
        precondition((1...3).contains(actions.count), "Use one to three header icons")
        self.actions = actions
    }

    init(previewHelp: String = L10n.text("预览"), copyHelp: String = L10n.text("复制"),
         onPreview: (() -> Void)? = nil, onCopy: @escaping () -> Bool) {
        var items: [ChatCardHeaderIconAction] = []
        if let onPreview { items.append(.expand(action: onPreview, accessibilityLabel: previewHelp)) }
        items.append(.copy(accessibilityLabel: copyHelp, write: onCopy))
        self.init(actions: items)
    }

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
        HStack(spacing: 6) {
            ForEach(actions.indices, id: \.self) { index in
                let item = actions[index]
                if case .expand = item.kind, insidePreview {
                    EmptyView()
                } else {
                    ChatCardHeaderIconButton(item: item).id(item.identifier)
                }
            }
        }
    }
}

private struct ChatCardHeaderIconButton: View {
    let item: ChatCardHeaderIconAction
    @Environment(\.chatRichCopyToastAction) private var toast
    @State private var feedbackID: UUID?
    @State private var hovered = false

    // Multiple previewable blocks can coexist in the transcript. Bind ⌘Y only on the hovered preview.
    private var shortcut: KeyboardShortcut? {
        if hovered, case .expand = item.kind { return KeyboardShortcut("y", modifiers: .command) }
        return nil
    }

    private func perform() {
        switch item.kind {
        case .copy(let write): feedbackID = ChatRichBlockActionBar.copy(write, toast: toast)
        case .expand(let action), .symbol(_, let action): action()
        }
    }

    @ViewBuilder private var glyph: some View {
        switch item.kind {
        case .expand:
            Image(mingCute: "arrow.up.left.and.arrow.down.right", size: 14)
        case .symbol(let symbol, _):
            Image(mingCute: symbol, size: 14)
        case .copy:
            if feedbackID != nil {
                Image(mingCute: "checkmark", size: 14)
            } else {
                Image("ChatCopy").resizable().scaledToFit().frame(width: 14, height: 14)
            }
        }
    }

    var body: some View {
        let help = feedbackID == nil ? item.label : L10n.text("复制成功")
        Button(action: perform) {
            glyph
                .frame(width: ChatCardTokens.richActionSize, height: ChatCardTokens.richActionSize)
                .foregroundStyle(hovered || feedbackID != nil ? ThemeColor.kText : ThemeColor("iconSubtlest"))
                .background { if hovered { Circle().fill(ThemeColor.kInteractionHover) } }
                .contentShape(Circle())
        }
        .keyboardShortcut(shortcut)
        .buttonStyle(.pressScale)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(help)
        .chatCardAccessibility(item.identifier, action: perform)
        .task(id: feedbackID) {
            guard feedbackID != nil else { return }
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { feedbackID = nil }
        }
    }
}

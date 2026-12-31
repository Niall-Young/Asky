import SwiftUI

struct DSConfirmDialog: View {
    let title: String
    let message: String
    var details: [String] = []
    let buttons: [AppDialogButtonSpec]
    var dialogAccessibilityID = "app-dialog-card"
    var surface: DSDialogSurface = .glass
    var bodyLimit = AppDialogLayout.maxBodyHeight

    var body: some View {
        let cancel = buttons.first { $0.role == .cancel }
        let primary = buttons.first { $0.role == .prominent }
        // Some failures put a complete diagnostic in messageText.
        let diagnostic = title.count > 100 || title.contains("\n")
        let structured = details.isEmpty && (message.contains("\n") || message.count > 180)
        let rows = diagnostic ? [title, message] + details :
            structured ? message.components(separatedBy: "\n\n") : details
        DSAlertDialog(title: diagnostic ? "" : title, message: diagnostic || structured ? "" : message,
                      details: rows.filter { !$0.isEmpty },
                      surface: surface, bodyLimit: bodyLimit,
                      cancel: cancel?.dialogAction, alternatives: buttons.filter { $0.role == .neutral }.map(\.dialogAction),
                      primary: primary?.dialogAction,
                      close: { (cancel ?? (buttons.count == 1 ? primary : nil))?.dialogAction.invoke() }) {
            EmptyView()
        }
        .accessibilityIdentifier(dialogAccessibilityID)
    }
}

extension AppDialogButtonSpec {
    var dialogAction: DSDialogAction {
        DSDialogAction(title: title, identifier: accessibilityID,
                       shortcut: keyEquivalent == "\r" ? .enter : .none,
                       disabled: isDisabled, isDestructive: isDestructive, perform: action)
    }
}

import AppKit
import SwiftUI
import ToolService

extension View {
    func appDialog(_ title: String, isPresented: Binding<Bool>, message: String = "",
                   details: [String] = [], risk: NSAlert.ConfirmationRisk = .ordinary,
                   buttons: [String],
                   onResponse: @escaping (Int) -> Void = { _ in }) -> some View {
        modifier(AppDialogModifier(title: title, isPresented: isPresented,
                                   message: message, details: details, risk: risk, buttons: buttons,
                                   onResponse: onResponse))
    }
}

private struct AppDialogModifier: ViewModifier {
    let title: String
    @Binding var isPresented: Bool
    let message: String
    let details: [String]
    let risk: NSAlert.ConfirmationRisk
    let buttons: [String]
    let onResponse: (Int) -> Void
    @State private var anchorBox = AppDialogWeakViewBox()

    func body(content: Content) -> some View {
        content
            .background(AppDialogViewReader(box: anchorBox).allowsHitTesting(false))
            .onChange(of: isPresented) { _, presented in
                guard presented else { return }
                Task { @MainActor in
                    guard isPresented else { return }
                    let alert = AppContentAlert.detailed(message: message, details: details)
                    alert.messageText = title
                    for (index, buttonTitle) in buttons.enumerated() {
                        if buttons.count == 1 {
                            alert.addButton(withTitle: buttonTitle).keyEquivalent = "\r"
                        } else if index == buttons.count - 1 {
                            alert.addButton(withTitle: buttonTitle).keyEquivalent = "\u{1b}"
                        } else {
                            alert.addDeliberateButton(buttonTitle, risk: index == 0 ? risk : .ordinary)
                        }
                    }
                    let response = await AppDialog.present(alert, for: anchorBox.view?.window)
                    // Invoke onResponse before clearing isPresented so bindings derived from
                    // optional state (e.g. pendingDelete != nil) still hold their target.
                    onResponse(response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue)
                    isPresented = false
                }
            }
    }
}

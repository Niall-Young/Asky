import SwiftUI

enum DSLauncherContentState: View {
    case empty(String, LauncherIllustration.Symbol)
    case loading

    var body: some View {
        Group {
            switch self {
            case let .empty(title, symbol):
                ViewThatFits(in: .vertical) {
                    VStack(spacing: DSSpacing.md) {
                        LauncherIllustration(symbol: symbol)
                        message(title)
                    }
                    message(title)
                }
            case .loading:
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    private func message(_ title: String) -> some View {
        DSLabel(title).launcherText(.message).foregroundStyle(DSColor.Text.secondary)
            .lineLimit(1)
    }
}

struct DSLauncherPermissionRow: View {
    let title: String
    let actionTitle: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        DSLauncherFieldRow(title) {
            SettingsButton(actionTitle, isProminent: prominent, action: action)
        }
    }
}

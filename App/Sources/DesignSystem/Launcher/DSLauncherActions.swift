import SwiftUI

typealias DSLauncherActionTrigger = LauncherActionLabel

struct DSLauncherFooter: View {
    let primary: LauncherAction?
    let secondary: LauncherModel.SecondaryActionPresentation
    let shortcut: String
    let perform: (LauncherAction) -> Void

    var body: some View {
        HStack(spacing: 8) {
            LauncherAppMenuTriggerPlaceholder()
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                if let primary = primary {
                    actionButton(primary)
                }
                switch secondary {
                case .none:
                    EmptyView()
                case .direct(let action):
                    actionButton(action)
                        .fixedSize()
                        .accessibilityIdentifier("launcher-secondary-button")
                case .menu:
                    DSLauncherActionTrigger(title: "更多", shortcut: shortcut)
                        .fixedSize()
                        .hidden()
                        .accessibilityHidden(true)
                        .anchorPreference(key: LauncherMoreAnchorKey.self, value: .bounds) { $0 }
                }
            }
        }
        .padding([.horizontal, .bottom], GlassWindowLayout.edgeInset)
        .frame(height: LauncherLayout.actionBarHeight, alignment: .bottom)
    }

    private func actionButton(_ action: LauncherAction) -> some View {
        Button { perform(action) } label: {
            DSLauncherActionTrigger(title: action.title, shortcut: action.shortcut,
                                tableName: action.localizationTable.rawValue,
                                titleArgument: action.titleArgument)
        }
        .buttonStyle(LauncherActionButtonStyle())
    }
}

struct DSLauncherActionPanel: View {
    let presented: Bool
    var focusSearch = true
    let menuHeight: CGFloat
    let shortcut: String
    let actions: [LauncherAction]
    @Binding var query: String
    @Binding var selection: Int
    let navigation: MoreActionsNavigation
    let toggle: () -> Void
    let perform: (LauncherAction) -> Void

    var body: some View {
        MorphingActionsContainer(
            isPresented: presented,
            menuHeight: menuHeight,
            shortcutLabel: shortcut,
            accessibilityIdentifier: "launcher-more-button",
            toggle: toggle
        ) {
            SearchableActionsMenu(
                query: $query, isPresented: presented && focusSearch,
                height: menuHeight, listHeight: LauncherMorphingActions.listHeight(for: actions),
                navigation: navigation,
                lastID: actions.indices.last, identifier: "launcher-actions"
            ) {
                LauncherActionsMenu.content(actions: actions, selection: $selection, perform: perform)
            }
            .frame(width: LauncherLayout.searchableActionsMenuWidth)
        }
    }
}

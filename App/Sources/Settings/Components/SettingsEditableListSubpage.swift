import SwiftUI

/// Inline lists and legacy deep links share validation and removal confirmation.
struct SettingsEditableListSubpage: View {
    let title: String
    let emptyText: String
    var folderList = false
    @Binding var items: [String]
    var respectsGitignore: Binding<Bool>? = nil
    var onBack: (() -> Void)?
    var addTitle: String?
    let choose: @MainActor () async -> String?

    @State private var choosing = false
    @State private var pendingRemoval: String?
    @State private var confirmingRemoval = false
    @Environment(SettingsToastModel.self) private var settingsToast: SettingsToastModel?

    private struct Entry: Identifiable {
        let id: String
    }

    var body: some View {
        Group {
            if let onBack {
                DSSettingsSubpageTemplate(title: title, back: onBack, action: SettingsPageIconAction(
                    image: Image(mingCute: "plus"), title: L10n.text("添加"),
                    identifier: "settings-list-add", isDisabled: choosing, action: add)) {
                    if let respectsGitignore {
                        DSFormCardBlock {
                            FeatureSwitchRow(title: L10n.text("遵循 .gitignore 与 .ignore"), isOn: respectsGitignore)
                        }
                    }
                    list
                }
            } else {
                list
            }
        }
        .appDialog(NSLocalizedString("删除这一项？", comment: ""), isPresented: $confirmingRemoval,
                   details: [pendingRemoval ?? ""], risk: .destructive,
                   buttons: [NSLocalizedString("删除", comment: ""), NSLocalizedString("取消", comment: "")]) { response in
            if response == 0, let item = pendingRemoval {
                items.removeAll { $0 == item }
                settingsToast?.showSuccess(NSLocalizedString("已删除", comment: ""))
            }
            pendingRemoval = nil
        }
    }

    private var list: some View {
        DSCompactListBlock(title: title, subtitle: "", inline: true,
                           items: items.map(Entry.init), empty: emptyText) {
            if let addTitle { DSAddActionCell(title: addTitle, compact: true, action: add) }
            if respectsGitignore != nil, items != AppSettings.defaultExcludedDirectories {
                DSCell(title: L10n.text("忽略规则")) {
                    DSResetButton {
                        items = AppSettings.defaultExcludedDirectories
                        settingsToast?.showSuccess(L10n.text("已恢复默认"))
                    }
                }
            }
        } row: { entry in
            DSCompactListRow(title: entry.id, icon: folderList ? "folder" : nil, remove: {
                pendingRemoval = entry.id
                confirmingRemoval = true
            })
        }
        .disabled(choosing)
    }

    private func add() {
        choosing = true
        Task { @MainActor in
            defer { choosing = false }
            guard let value = await choose() else { return }
            if items.contains(value) {
                settingsToast?.show(NSLocalizedString("该项已存在", comment: ""), kind: .warning)
                return
            }
            items.append(value)
        }
    }
}

import SwiftUI
import Theme

struct SettingsListHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
            Spacer()
            trailing
        }
    }
}

/// Drilled-in list management sub-page reusing Asky's standard header and `SettingsButton`.
struct SettingsEditableListSubpage: View {
    let title: String
    let emptyText: String
    var systemImage: String? = nil
    @Binding var items: [String]
    let onBack: () -> Void
    let choose: @MainActor () async -> String?

    @State private var choosing = false
    @State private var pendingRemoval: String?
    @State private var confirmingRemoval = false
    @Environment(SettingsToastModel.self) private var settingsToast: SettingsToastModel?

    var body: some View {
        SettingsPageScaffold {
            SettingsSubpageHeader(title: title, onBack: onBack)
        } content: {
            SettingsForm {
                Section {
                    if items.isEmpty {
                        Text(emptyText)
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .disabled(choosing)
                    } else {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            HStack(spacing: 12) {
                                Group {
                                    if let systemImage {
                                        Label { Text(item) } icon: { Image(mingCute: systemImage) }
                                    } else {
                                        Text(item)
                                    }
                                }
                                .fileNameLineLimit(1)
                                .help(item)
                                .textSelection(.enabled)
                                Spacer(minLength: 12)
                                SettingsIconButton(systemImage: "trash") {
                                    pendingRemoval = item
                                    confirmingRemoval = true
                                }
                                .settingsTrailingIcon()
                                .help(NSLocalizedString("删除", comment: ""))
                                .accessibilityLabel(NSLocalizedString("删除", comment: "") + " " + item)
                            }
                            .disabled(choosing)
                        }
                    }
                } header: {
                    SettingsListHeader(title: title) {
                        SettingsButton(NSLocalizedString("添加", comment: ""), systemImage: "add-circle-dash") { add() }
                            .accessibilityLabel(NSLocalizedString("添加", comment: "") + " " + title)
                            .disabled(choosing)
                    }
                }
            }
        }
        .appDialog(NSLocalizedString("删除这一项？", comment: ""), isPresented: $confirmingRemoval,
                   message: pendingRemoval ?? "",
                   buttons: [NSLocalizedString("删除", comment: ""), NSLocalizedString("取消", comment: "")],
                   destructive: true) { response in
            if response == 0, let item = pendingRemoval {
                items.removeAll { $0 == item }
                settingsToast?.showSuccess(NSLocalizedString("已删除", comment: ""))
            }
            pendingRemoval = nil
        }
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

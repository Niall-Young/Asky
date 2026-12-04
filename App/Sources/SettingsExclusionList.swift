import SwiftUI
import ToolService

/// Adds exclusions through a picker and removes them individually.
struct SettingsExclusionList: View {
    let title: String
    let selection: SettingsExclusionSelection
    @Binding var items: [String]

    var body: some View {
        SettingsEditableList(title: title, emptyText: NSLocalizedString("暂无排除项", comment: ""), items: $items) {
            await ToolService.chooseSettingsExclusion(selection)
        }
    }
}

/// Shared flat section ("title + 添加 button in header, items as direct card rows with 删除") used across settings.
struct SettingsEditableList: View {
    let title: String
    let emptyText: String
    var systemImage: String?
    @Binding var items: [String]
    let choose: @MainActor () async -> String?
    @State private var choosing = false
    @State private var pendingRemoval: String?
    @State private var confirmingRemoval = false

    var body: some View {
        Section {
            if items.isEmpty {
                Text(emptyText)
                    .foregroundStyle(.secondary)
                    .disabled(choosing)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 12) {
                    Group {
                        if let systemImage { Label { Text(item) } icon: { Image(mingCute: systemImage) } } else { Text(item) }
                    }
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item)
                    .textSelection(.enabled)
                    Spacer(minLength: 12)
                    SettingsIconButton(systemImage: "trash") {
                        pendingRemoval = item
                        confirmingRemoval = true
                    }
                    .help(NSLocalizedString("删除", comment: ""))
                    .accessibilityLabel(NSLocalizedString("删除", comment: "") + " " + item)
                }
                .disabled(choosing)
            }
        } header: {
            SettingsListHeader(title: title) {
                SettingsButton(NSLocalizedString("添加", comment: ""), systemImage: "plus") { add() }
                    .accessibilityLabel(NSLocalizedString("添加", comment: "") + " " + title)
                    .disabled(choosing)
            }
            .appDialog(NSLocalizedString("删除这一项？", comment: ""), isPresented: $confirmingRemoval,
                       message: pendingRemoval ?? "",
                       buttons: [NSLocalizedString("删除", comment: ""), NSLocalizedString("取消", comment: "")],
                       destructive: true) { response in
                if response == 0, let item = pendingRemoval {
                    items.removeAll { $0 == item }
                }
                pendingRemoval = nil
            }
        }
    }

    private func add() {
        choosing = true
        Task { @MainActor in
            defer { choosing = false }
            guard let value = await choose(), !items.contains(value) else { return }
            items.append(value)
        }
    }
}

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

/// Muse-style drilled-in list management sub-page with a dedicated blue action card to add items.
struct SettingsEditableListSubpage: View {
    let parentTitle: String
    let title: String
    let emptyText: String
    let addTitle: String
    let footerText: String
    var systemImage: String? = nil
    @Binding var items: [String]
    let onBack: () -> Void
    let choose: @MainActor () async -> String?

    @State private var choosing = false
    @State private var pendingRemoval: String?
    @State private var confirmingRemoval = false

    var body: some View {
        VStack(spacing: 0) {
            SettingsSubpageHeader(parentTitle: parentTitle, title: title, onBack: onBack)

            SettingsForm {
                Section {
                    if items.isEmpty {
                        Text(emptyText)
                            .foregroundStyle(.secondary)
                            .disabled(choosing)
                    } else {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            HStack(spacing: 12) {
                                Group {
                                    if let systemImage {
                                        Label { Text(item) } icon: {
                                            Image(systemName: systemImage)
                                                .foregroundStyle(.secondary)
                                        }
                                    } else {
                                        Text(item)
                                    }
                                }
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(item)
                                .textSelection(.enabled)
                                Spacer(minLength: 12)
                                SettingsIconButton(systemImage: "trash") {
                                    pendingRemoval = item
                                    confirmingRemoval = true
                                }
                                .help(NSLocalizedString("删除", comment: ""))
                                .accessibilityLabel(NSLocalizedString("删除", comment: "") + " " + item)
                            }
                            .disabled(choosing)
                        }
                    }
                } header: {
                    Text(title)
                } footer: {
                    Text(footerText)
                }

                Section {
                    SettingsActionRow(title: addTitle, tone: .accent, isLoading: choosing) {
                        add()
                    }
                    .disabled(choosing)
                }
            }
        }
        .appDialog(NSLocalizedString("删除这一项？", comment: ""), isPresented: $confirmingRemoval,
                   message: pendingRemoval ?? "",
                   buttons: [NSLocalizedString("删除", comment: ""), NSLocalizedString("取消", comment: "")],
                   destructive: true) { response in
            if response == 0, let item = pendingRemoval {
                items.removeAll { $0 == item }
            }
            pendingRemoval = nil
        }
    }

    private func add() {
        choosing = true
        Task { @MainActor in
            defer { choosing = false }
            guard let value = await choose(), !items.contains(value) else { return }
            items.append(value)
        }
    }
}

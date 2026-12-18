import SwiftUI
import Theme

struct ModelSelectionDialog: View {
    @State var selection: ModelSelection
    let apply: ([String]) -> Void
    let close: () -> Void

    @State private var query = ""
    @State private var highlighted: String?
    @State private var hovered: String?
    @FocusState private var searching: Bool

    var body: some View {
        let filtered = query.isEmpty ? selection.options : selection.options.filter { $0.localizedCaseInsensitiveContains(query) }
        SettingsDialogScaffold(
            title: L10n.format("选择模型（已选 %d 个）", selection.selected.count),
            width: SettingsMetrics.dialogWidthStandard,
            primaryTitle: L10n.text("完成"),
            primaryDisabled: selection.selected.isEmpty,
            primaryAction: { apply(selection.selected) },
            cancelTitle: L10n.text("取消"),
            close: close
        ) {
            SettingsDialogCard {
                SettingsSearchField(query: $query, focus: $searching, placeholder: L10n.text("搜索…"),
                                    identifier: "model-search", surface: .menu(horizontalInset: SettingsMetrics.rowHorizontalPadding))
                    .onAppear { searching = true }
                    .onChange(of: query) { _, _ in highlighted = filtered.first }
                    .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                        guard !filtered.isEmpty else { return .ignored }
                        let down = press.key == .downArrow
                        let current = highlighted.flatMap { filtered.firstIndex(of: $0) } ?? (down ? -1 : filtered.count)
                        highlighted = filtered[min(filtered.count - 1, max(0, current + (down ? 1 : -1)))]
                        return .handled
                    }
                    .onKeyPress(.return) {
                        guard let highlighted, filtered.contains(highlighted) else { return .ignored }
                        selection.toggle(highlighted)
                        return .handled
                    }
                SettingsCardDivider()
                ScrollViewReader { reader in
                    SearchResultsScrollView {
                        LazyVStack(spacing: SettingsChoiceLayout.rowSpacing) {
                            ForEach(filtered, id: \.self) { name in
                                modelRow(name)
                            }
                        }
                        .padding(SettingsChoiceLayout.menuPadding)
                    }
                    .frame(height: 240)
                    .overlay {
                        if filtered.isEmpty {
                            Text(L10n.text("没有匹配的内容")).foregroundStyle(ThemeColor.kTextSubtle)
                        }
                    }
                    .onChange(of: highlighted) { _, name in
                        if let name { reader.scrollTo(name) }
                    }
                }
            }
        }
    }

    private func modelRow(_ name: String) -> some View {
        Toggle(isOn: Binding(
            get: { selection.selected.contains(name) },
            set: { _ in selection.toggle(name) }
        )) {
            Text(name).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(SettingsCheckboxStyle(showsLabel: true))
        .padding(.horizontal, SettingsChoiceLayout.rowHorizontalPadding)
        .background {
            if (highlighted ?? hovered) == name {
                RoundedRectangle(cornerRadius: SettingsChoiceLayout.rowCornerRadius)
                    .fill(ThemeColor.kInteractionHover)
            }
        }
        .onHover { inside in
            if inside { hovered = name; highlighted = nil }
            else if hovered == name { hovered = nil }
        }
        .help(name)
    }
}

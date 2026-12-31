import SwiftUI

struct DSReorderableListBlock: View {
    struct Item: Identifiable {
        let id: String
        let title: String
        let icon: LauncherFunctionIcon.Kind
        let category: String
    }

    struct Drag {
        let id: String
        let origin: Int
        var translation: CGFloat = 0

        func position(count: Int) -> CGFloat {
            min(CGFloat(max(0, count - 1)), max(0, CGFloat(origin) + translation / DSSizing.commandRow))
        }

        func reorder(_ items: inout [Item]) {
            guard let index = items.firstIndex(where: { $0.id == id }) else { return }
            let target = Int(position(count: items.count).rounded())
            guard target != index else { return }
            let item = items.remove(at: index)
            items.insert(item, at: target)
        }
    }

    let title: String
    let addTitle: String
    @Binding var items: [Item]
    let candidates: [Item]
    var inline = false
    @State private var menu = SettingsListMenu()
    @Namespace private var space
    @State var hovered: String? = nil
    @FocusState private var focused: String?
    @State private var drag: Drag?
    @GestureState private var tracking = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var available: [Item] {
        candidates.filter { candidate in !items.contains { $0.id == candidate.id } }
    }

    private func showChoices() {
        let choices = available
        menu.open(choices.map { .init(id: $0.id, title: $0.title, icon: $0.icon) }) { id in
            if let item = choices.first(where: { $0.id == id }), !items.contains(where: { $0.id == id }) {
                items.append(item)
            }
        }
    }

    var body: some View {
        if inline { rows }
        else { DSSectionCard(heading: title) { rows } }
    }

    @ViewBuilder private var rows: some View {
        DSCell(title: addTitle) {
            DSButton(title: L10n.text("添加"), style: .iconOnly, icon: "plus", action: showChoices)
                .settingsListAnchor(menu, open: showChoices)
                .accessibilityIdentifier("reorder-add-" + addTitle)
                .dsActionProbe("add:" + addTitle, action: showChoices)
                .disabled(available.isEmpty)
        }
        if items.isEmpty {
            LauncherCatalogEmpty(message: L10n.text("暂无项目"))
        } else {
            ZStack(alignment: .top) {
                ForEach(items) { item in
                    if let index = items.firstIndex(where: { $0.id == item.id }) {
                        let floating = drag?.id == item.id
                        let position = floating ? drag?.position(count: items.count) ?? CGFloat(index) : CGFloat(index)
                        row(item, floating: floating)
                            .overlay(alignment: .bottom) {
                                if index < items.count - 1 && !floating { DSDivider(inset: DSSpacing.cardRowHorizontalPadding) }
                            }
                            .offset(y: position * DSSizing.commandRow)
                            .zIndex(floating ? DSSizing.dragLayer : 0)
                            .animation(floating || reduceMotion ? nil : DSSizing.slide, value: position)
                    }
                }
            }
            .frame(height: CGFloat(items.count) * DSSizing.commandRow, alignment: .top)
            .dsRowBoundary()
            .coordinateSpace(name: space)
            .onChange(of: tracking) { _, active in if !active { drag = nil } }
        }
    }

    private func row(_ item: Item, floating: Bool) -> some View {
        let reveal = floating || ((hovered == item.id || focused == item.id) && drag == nil)
        return HStack(spacing: DSSpacing.sm) {
            if reveal {
                DSDragHandle(dragging: floating)
            } else {
                LauncherFunctionIcon(kind: item.icon).dsRowIcon()
            }
            DSLabel(item.title).dsTextStyle(.body).lineLimit(1)
            Spacer()
            ZStack(alignment: .trailing) {
                if !reveal {
                    DSLabel(item.category).dsTextStyle(.body, color: DSColor.Text.tertiary).lineLimit(1)
                }
                DSRemoveButton(revealed: reveal, title: item.title) { items.removeAll { $0.id == item.id } }
                    .focused($focused, equals: item.id)
            }
        }
        .frame(height: DSSizing.commandRow)
        .padding(.leading, DSSpacing.cardRowHorizontalPadding)
        .padding(.trailing, DSSpacing.cardRowHorizontalPadding)
        .background {
            if floating { DSRadius.shape(DSRadius.md).fill(DSColor.Surface.card).dsElevation(.card) }
        }
        .contentShape(Rectangle())
        .dsActionProbe("hover:" + item.id) { hovered = item.id }
        .onHover { inside in
            if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
        }
        .simultaneousGesture(DragGesture(minimumDistance: DSSizing.dragThreshold, coordinateSpace: .named(space))
            .updating($tracking) { _, state, _ in state = true }
            .onChanged { gesture in
                guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
                var current = drag ?? Drag(id: item.id, origin: index)
                current.translation = gesture.translation.height
                drag = current
                current.reorder(&items)
            }
            .onEnded { _ in drag = nil })
    }
}

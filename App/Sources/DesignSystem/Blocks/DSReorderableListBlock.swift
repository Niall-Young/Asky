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
    @Namespace private var space
    @State var hovered: String? = nil
    @FocusState private var focused: String?
    @State private var drag: Drag?
    @GestureState private var tracking = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var next: Item? {
        candidates.first { candidate in !items.contains { $0.id == candidate.id } }
    }

    var body: some View {
        VStack(spacing: DSSpacing.sm) {
            DSFormCardBlock(heading: title, inset: DSSpacing.md) {
                Button { if let next { items.append(next) } } label: {
                    HStack(spacing: DSSpacing.sm) {
                        Image(mingCute: "add-square", size: DSSizing.cellIconSize).foregroundStyle(DSColor.Icon.secondary)
                        DSLabel(addTitle).dsTextStyle(.body)
                        Spacer()
                    }
                    .frame(height: DSSizing.commandRow).padding(.horizontal, DSSpacing.md)
                    .contentShape(Rectangle())
                }.buttonStyle(.pressless).dsControlFocus().disabled(next == nil)
                    .opacity(next == nil ? DSColor.Interaction.disabledOpacity : 1)
            }
            if !items.isEmpty {
                ZStack(alignment: .top) {
                    ForEach(items) { item in
                        if let index = items.firstIndex(where: { $0.id == item.id }) {
                            let floating = drag?.id == item.id
                            let position = floating ? drag?.position(count: items.count) ?? CGFloat(index) : CGFloat(index)
                            row(item, floating: floating)
                                .overlay(alignment: .bottom) {
                                    if index < items.count - 1 && !floating { DSDivider(inset: DSSpacing.md) }
                                }
                                .offset(y: position * DSSizing.commandRow)
                                .zIndex(floating ? DSSizing.dragLayer : 0)
                                .animation(floating || reduceMotion ? nil : DSSizing.slide, value: position)
                        }
                    }
                }
                .frame(height: CGFloat(items.count) * DSSizing.commandRow, alignment: .top)
                .background(DSColor.Surface.card, in: DSRadius.shape(DSRadius.xl))
                .coordinateSpace(name: space)
                .onChange(of: tracking) { _, active in if !active { drag = nil } }
            }
        }
    }

    private func row(_ item: Item, floating: Bool) -> some View {
        let reveal = floating || ((hovered == item.id || focused == item.id) && drag == nil)
        return HStack(spacing: DSSpacing.sm) {
            if reveal {
                DSDragHandle(dragging: floating)
            } else {
                LauncherFunctionIcon(kind: item.icon).frame(width: DSSizing.cellIconSize, height: DSSizing.cellIconSize)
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
        .frame(height: DSSizing.commandRow).padding(.horizontal, DSSpacing.md)
        .background {
            if floating { DSRadius.shape(DSRadius.md).fill(DSColor.Surface.card).dsElevation(.card) }
        }
        .contentShape(Rectangle())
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

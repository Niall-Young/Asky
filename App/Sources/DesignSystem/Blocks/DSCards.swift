import SwiftUI

struct DSDivider: View {
    @Environment(\.displayScale) private var scale
    var inset = DSSpacing.lg
    var body: some View {
        Rectangle().fill(DSColor.Border.divider).frame(height: 1 / scale)
            .padding(.horizontal, inset).accessibilityHidden(true)
    }
}

/// Bounds come from complete rows, including rows emitted by conditionals and ForEach.
/// Overlaying the dividers preserves a 46 pt pitch regardless of display scale.
struct DSFormCardBlock<Content: View>: View {
    @Environment(\.displayScale) private var scale
    var heading: String?
    var inset = DSSpacing.lg
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            if let heading {
                DSLabel(heading).dsTextStyle(.sectionHeader, color: DSColor.Text.primary)
                    .padding(.horizontal, inset)
            }
            VStack(alignment: .leading, spacing: DSSpacing.none, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DSColor.Surface.card)
                .overlayPreferenceValue(DSRowBounds.self) { anchors in
                    GeometryReader { proxy in
                        ForEach(anchors.indices.dropLast(), id: \.self) { index in
                            DSDivider(inset: inset).offset(y: proxy[anchors[index]].maxY - 1 / scale)
                        }
                    }.allowsHitTesting(false)
                }
                .clipShape(DSRadius.shape(DSRadius.xl))
                .transformPreference(DSRowBounds.self) { $0.removeAll() }
        }
    }
}

struct DSCompactListBlock<Item: Identifiable, Header: View>: View {
    let title: String
    let subtitle: String
    let items: [Item]
    let empty: String
    @ViewBuilder var header: () -> Header
    let row: (Item) -> DSCompactListRow

    var body: some View {
        DSFormCardBlock(inset: DSSpacing.md) {
            HStack(alignment: .top, spacing: DSSpacing.md) {
                VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                    DSLabel(title).dsTextStyle(.cellTitle)
                    DSLabel(subtitle).dsTextStyle(.cellSubtitle, color: DSColor.Text.secondary)
                }
                Spacer(minLength: DSSpacing.none)
                header()
            }.padding(.horizontal, DSSpacing.md).padding(.top, DSSpacing.sm)
            VStack(alignment: .leading, spacing: DSSpacing.none) {
                if items.isEmpty {
                    DSLabel(empty).dsTextStyle(.compactRow, color: DSColor.Text.tertiary)
                        .padding(.horizontal, DSSpacing.lg).frame(height: DSSizing.cellCompactRowHeight)
                }
                ForEach(items, content: row)
            }.padding(.top, DSSpacing.sm).padding(.bottom, DSSpacing.accessoryGap)
        }
    }
}

struct DSConnectionListBlock<Item: Identifiable, Accessory: View>: View {
    let heading: String
    let items: [Item]
    let title: (Item) -> String
    let icon: (Item) -> String?
    var detail: (Item) -> String? = { _ in nil }
    @ViewBuilder var accessory: (Item) -> Accessory

    var body: some View {
        DSFormCardBlock(heading: heading) {
            ForEach(items) { item in
                DSCell(title: title(item), subtitle: detail(item), icon: icon(item)) { accessory(item) }
            }
        }
    }
}

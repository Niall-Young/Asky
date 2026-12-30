import SwiftUI

struct DSRowBounds: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] { [] }
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    func dsRowBoundary() -> some View {
        anchorPreference(key: DSRowBounds.self, value: .bounds) { [$0] }
    }
}

struct DSCell<Accessory: View>: View {
    let title: String
    var subtitle: String?
    var icon: String?
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(spacing: DSSizing.cellIconSpacing) {
            if let icon {
                Image(mingCute: icon, size: DSSizing.cellIconSize)
                    .foregroundStyle(DSColor.Icon.secondary).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                DSLabel(title).dsTextStyle(.cellTitle).lineLimit(1)
                if let subtitle {
                    DSLabel(subtitle).dsTextStyle(.cellSubtitle, color: DSColor.Text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: DSSpacing.none)
            accessory().layoutPriority(1)
        }
        .padding(.horizontal, DSSpacing.lg)
        .padding(.vertical, subtitle == nil ? DSSpacing.none : DSSpacing.md)
        .frame(height: subtitle == nil ? DSSizing.cellSingleHeight : nil)
        .dsRowBoundary().dsMetrics()
    }
}

private struct DSRowAction<Content: View>: View {
    let action: () -> Void
    @State private var pressed = false
    @ViewBuilder var content: () -> Content
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            content().background(pressed ? DSColor.Interaction.pressed :
                                    hovered && enabled ? DSColor.Interaction.hover : DSColor.Border.none)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressTrackingButtonStyle(isPressed: $pressed)).dsControlFocus(inset: DSSpacing.xxs)
        .onHover { hovered = $0 }
        .opacity(enabled ? 1 : DSColor.Interaction.disabledOpacity)
    }
}

struct DSNavigationCell: View {
    let title: String
    var detail: String?
    var icon: String?
    let action: () -> Void

    var body: some View {
        DSRowAction(action: action) {
            DSCell(title: title, icon: icon) {
                HStack(spacing: DSSpacing.sm) {
                    if let detail { DSLabel(detail).dsTextStyle(.subheadline, color: DSColor.Text.tertiary) }
                    Image(mingCute: "chevron.right", size: DSSizing.glyph)
                        .foregroundStyle(DSColor.Icon.tertiary).accessibilityHidden(true)
                }
            }
        }
    }
}

struct DSAddActionCell: View {
    let title: String
    let action: () -> Void
    var body: some View {
        DSRowAction(action: action) { DSCell(title: title, icon: "plus") { EmptyView() } }
    }
}

struct DSRemoveButton: View {
    let revealed: Bool
    let title: String
    let action: () -> Void
    @State private var hovered = false
    @FocusState private var focused: Bool
    @State private var pressed = false

    private var fill: Color {
        if pressed { return DSColor.Interaction.actionPressed }
        return hovered ? DSColor.Interaction.actionHover : DSColor.Surface.action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: "minus").font(DSTypography.minusSymbol)
                .foregroundStyle(DSColor.Text.primary)
                .frame(width: DSSizing.removeButton, height: DSSizing.removeButton)
                .background(fill, in: DSRadius.shape(DSRadius.sm))
                .buttonPressScale(pressed)
                .frame(width: DSSizing.iconButtonSize, height: DSSizing.iconButtonSize)
                .contentShape(Rectangle())
                .opacity(revealed || focused ? 1 : 0)
                .allowsHitTesting(revealed || focused)
        }
        .dsActionProbe("minus:" + title, action: action)
        .buttonStyle(PressTrackingButtonStyle(isPressed: $pressed))
        .focused($focused).focusEffectDisabled()
        .onHover { hovered = $0 }
        .accessibilityLabel(L10n.text("删除"))
    }
}

struct DSCompactListRow: View {
    let title: String
    var icon: String?
    var remove: (() -> Void)?
    @State var hovered = false

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            if let icon {
                Image(mingCute: icon, size: DSSizing.folder).foregroundStyle(DSColor.Icon.primary)
                    .accessibilityHidden(true)
            }
            DSLabel(title).dsTextStyle(.compactRow, color: icon == nil ? DSColor.Text.secondary : DSColor.Text.primary)
                .fileNameLineLimit(1)
            Spacer(minLength: DSSpacing.none)
            if let remove { DSRemoveButton(revealed: hovered, title: title, action: remove) }
        }
        .padding(.horizontal, DSSpacing.md).frame(height: DSSizing.cellCompactRowHeight)
        .contentShape(Rectangle()).onHover { hovered = $0 }.dsRowBoundary().dsMetrics()
    }
}

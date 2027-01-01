import SwiftUI

/// The asset catalog caches the vector. Keep its transparent viewBox margin
/// outside the 16 pt slot without letting the strokes reach the title gap.
struct DSCellGlyph: View {
    let symbol: String
    var size: CGFloat = DSSizing.cellIconSize

    var body: some View {
        Image(MingCute.assets[symbol] ?? symbol)
            .renderingMode(.template).resizable().scaledToFit()
            .frame(width: size * 1.25, height: size * 1.25)
            .frame(width: size, height: size)
            .clipped()
    }
}

struct DSRowBounds: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] { [] }
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    func dsInlineFields() -> some View {
        environment(\.settingsInputHeight, DSSizing.inlineInputHeight)
            .environment(\.settingsInputCornerRadius, DSRadius.md)
    }

    // Launcher artwork has an intrinsic 20 pt tile inside a larger layout slot.
    func dsRowIcon(size: CGFloat = DSSizing.cellIconSize) -> some View {
        frame(width: LauncherIconTile.size, height: LauncherIconTile.size)
            .scaleEffect(size / LauncherIconTile.size)
            .frame(width: size, height: size)
            .clipShape(DSRadius.shape(DSRadius.xs))
            .dsGeometrySample("artwork")
            .accessibilityHidden(true)
    }

    func dsRowBoundary() -> some View {
        anchorPreference(key: DSRowBounds.self, value: .bounds) { [$0] }
    }
}

extension EnvironmentValues {
    @Entry var dsSettingsDialog = false
    @Entry var dsDialogCellAccessory = false
}

/// One cell owns the text stack, first-line alignment and insets. A catalog
/// passes its editable columns as a single accessory, just like a toggle.
struct DSCell<Accessory: View, Artwork: View>: View {
    let title: String
    var subtitle: String?
    var icon: String?
    var preview = false
    var middleTruncate = false
    var disclosure: Binding<Bool>?
    var helpText: String?
    var edit: (() -> Void)?
    @ViewBuilder var artwork: () -> Artwork
    @ViewBuilder var accessory: () -> Accessory

    init(title: String, subtitle: String? = nil, icon: String? = nil, preview: Bool = false,
         middleTruncate: Bool = false, helpText: String? = nil, edit: (() -> Void)? = nil,
         disclosure: Binding<Bool>? = nil,
         @ViewBuilder artwork: @escaping () -> Artwork = { EmptyView() },
         @ViewBuilder accessory: @escaping () -> Accessory) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.preview = preview
        self.middleTruncate = middleTruncate
        self.disclosure = disclosure
        self.helpText = helpText
        self.edit = edit
        self.artwork = artwork
        self.accessory = accessory
    }

    var body: some View {
        DSCellLayout(multiline: subtitle != nil, helpText: helpText, edit: edit) {
            if let icon {
                DSCellGlyph(symbol: icon)
                    .foregroundStyle(DSColor.Icon.secondary).accessibilityHidden(true)
            } else {
                artwork()
            }
        } label: {
            if let disclosure {
                DSDisclosureTitle(title: title, expanded: disclosure)
                    .frame(height: DSTypography.Token.cellTitle.lineHeight)
            } else {
                DSLabel(title).dsTextStyle(.cellTitle).lineLimit(1)
                    .truncationMode(middleTruncate ? .middle : .tail)
                    .dsGeometrySample(Artwork.self == EmptyView.self && icon == nil ? "title" : "iconTitle")
            }
            if let subtitle {
                DSLabel(subtitle).dsTextStyle(.cellSubtitle, color: DSColor.Text.tertiary)
                    .lineLimit(preview ? 1 : nil).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } accessory: {
            accessory()
        }
    }
}

private struct DSCellLabelActions: ViewModifier {
    let helpText: String?
    let edit: (() -> Void)?

    @ViewBuilder func body(content: Content) -> some View {
        if let edit {
            content.contentShape(Rectangle()).onTapGesture(count: 2, perform: edit).help(helpText ?? "")
        } else if let helpText {
            content.help(helpText)
        } else {
            content
        }
    }
}

struct DSCellLayout<Artwork: View, Label: View, Accessory: View>: View {
    @Environment(\.dsSettingsDialog) private var dialog
    let multiline: Bool
    var helpText: String?
    var edit: (() -> Void)?
    @ViewBuilder var artwork: () -> Artwork
    @ViewBuilder var label: () -> Label
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        let compact = dialog && multiline
        HStack(alignment: compact ? .top : .center, spacing: DSSpacing.sm) {
            HStack(alignment: .top, spacing: DSSpacing.sm) {
                artwork().padding(.top, (DSTypography.Token.cellTitle.lineHeight - DSSizing.cellIconSize) / 2)
                VStack(alignment: .leading, spacing: DSSpacing.cellTextGap, content: label)
                    .dsGeometrySample("cellLabel")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(DSCellLabelActions(helpText: helpText, edit: edit))
            HStack(spacing: DSSpacing.accessoryGap) { accessory() }
                .dsInlineFields()
                .environment(\.dsDialogCellAccessory, dialog)
                .layoutPriority(1)
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
        .padding(.vertical, multiline ? (dialog ? DSSpacing.sm : DSSpacing.md) : DSSpacing.none)
        .frame(height: multiline ? nil : DSSizing.cellSingleHeight)
        .dsGeometrySample("cell").dsRowBoundary().dsMetrics()
    }
}

private struct DSRowAction<Content: View>: View {
    let action: () -> Void
    @State private var pressed = false
    @ViewBuilder var content: () -> Content
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.dsInteractionLocked) private var interactionLocked

    var body: some View {
        Button(action: action) {
            content().background(pressed ? DSColor.Interaction.pressed :
                                    hovered && enabled ? DSColor.Interaction.hover : DSColor.Border.none)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressTrackingButtonStyle(isPressed: $pressed)).dsControlFocus(inset: DSSpacing.xxs)
        .onHover { hovered = $0 }
        .opacity(enabled || interactionLocked ? 1 : DSColor.Interaction.disabledOpacity)
    }
}

struct DSNavigationCell<Artwork: View>: View {
    let title: String
    let detail: String?
    let icon: String?
    let artwork: () -> Artwork
    let action: () -> Void

    init(title: String, detail: String? = nil, icon: String? = nil,
         @ViewBuilder artwork: @escaping () -> Artwork = { EmptyView() },
         action: @escaping () -> Void) {
        self.title = title
        self.detail = detail
        self.icon = icon
        self.artwork = artwork
        self.action = action
    }

    var body: some View {
        DSRowAction(action: action) {
            DSCell(title: title, icon: icon, artwork: artwork) {
                HStack(spacing: DSSpacing.sm) {
                    if let detail { DSLabel(detail).dsTextStyle(.cellTitle, color: DSColor.Text.tertiary) }
                    Image(mingCute: "chevron.right", size: DSSizing.glyph)
                        .foregroundStyle(DSColor.Icon.tertiary).accessibilityHidden(true)
                }
            }
        }
    }
}

struct DSAddActionCell: View {
    let title: String
    var icon = "add-square"
    var compact = false
    var checkboxColumn = false
    var loading = false
    let action: () -> Void
    var body: some View {
        if compact {
            DSCell(title: title) {
                DSButton(title: title, style: .iconOnly, icon: "plus", loading: loading, action: action)
            }
        } else {
            DSRowAction(action: action) {
                DSCell(title: title, icon: icon) {
                    Group {
                        if checkboxColumn {
                            Image(mingCute: "chevron.right", size: DSSizing.glyph)
                                .foregroundStyle(DSColor.Icon.tertiary)
                                .frame(width: DSSizing.checkbox)
                                .dsGeometrySample("entryChevron")
                                .accessibilityHidden(true)
                        } else {
                            Image(mingCute: icon == "arrow.down.to.line" ? icon : "plus", size: DSSizing.glyph)
                                .foregroundStyle(DSColor.Text.primary)
                                .frame(width: DSSizing.iconButtonSize, height: DSSizing.iconButtonSize)
                                .background(DSColor.Surface.controlFill, in: DSRadius.shape(DSRadius.sm))
                                .dsGeometrySample("entryButton")
                                .accessibilityHidden(true)
                        }
                    }
                    .dsActivityOverlay(loading)
                }
            }
            .dsActionProbe(title, action: action).dsInteractionLocked(loading)
        }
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
                .frame(width: DSSizing.iconButtonSize, height: DSSizing.iconButtonSize, alignment: .trailing)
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
                DSCellGlyph(symbol: icon).foregroundStyle(DSColor.Icon.primary)
                    .accessibilityHidden(true)
            }
            DSLabel(title).dsTextStyle(.compactRow, color: icon == nil ? DSColor.Text.secondary : DSColor.Text.primary)
                .fileNameLineLimit(1).help(title).textSelection(.enabled)
            Spacer(minLength: DSSpacing.none)
            if let remove { DSRemoveButton(revealed: hovered, title: title, action: remove) }
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding).frame(height: DSSizing.cellCompactRowHeight)
        .contentShape(Rectangle()).onHover { hovered = $0 }.dsRowBoundary().dsMetrics()
    }
}

extension View {
    @ViewBuilder func dsGeometrySample(_ role: String) -> some View {
        #if DEBUG
        if DSSettingsMeasurement.record != nil {
            onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                DSSettingsMeasurement.record?(role, $0)
            }
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if DEBUG
@MainActor enum DSSettingsMeasurement {
    static var record: ((String, CGRect) -> Void)?
}
#endif

import SwiftUI

/// Standalone fields use a lighter label than the title of a Settings cell.
struct DSFormLabel: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        DSLabel(title).dsTextStyle(.body, color: DSColor.Text.formLabel)
    }
}

enum DSFieldVariant {
    case settings, launcher

    func stroke(focused: Bool) -> Color {
        if focused { return DSColor.Border.focus }
        return self == .launcher ? DSColor.Border.launcherField : DSColor.Border.default
    }

    func fill(hovered: Bool) -> Color {
        switch self {
        case .settings: hovered ? DSColor.Surface.settingsFieldHover : DSColor.Surface.settingsField
        case .launcher: DSColor.Surface.inputFill
        }
    }
}

extension View {
    func fieldChrome(_ variant: DSFieldVariant = .settings, focused: Bool, hovered: Bool) -> some View {
        let shape = DSRadius.shape(DSRadius.md)
        return background(variant.fill(hovered: hovered), in: shape)
            .overlay {
                // A zero-width Core Graphics stroke can still draw a device hairline.
                if focused || variant == .launcher {
                    shape.strokeBorder(variant.stroke(focused: focused),
                                       lineWidth: DSBorderWidth.field(variant, focused: focused))
                        .allowsHitTesting(false)
                }
            }
            .animation(DSSizing.feedback, value: focused)
            .dsMetrics()
    }
}

extension EnvironmentValues {
    @Entry var dsFieldTagRadius = DSRadius.sm
}

/// Only a rendered chip changes the leading inset. Keep the trailing action fixed.
struct DSTagFieldSurface: ViewModifier {
    @Environment(\.settingsInputHeight) private var height
    let hasTags: Bool
    var variant: DSFieldVariant = .settings
    let focused: Bool
    var hovered = false

    func body(content: Content) -> some View {
        let inset = (height - DSSizing.tagHeight) / 2
        content
            .environment(\.dsFieldTagRadius, DSRadius.concentric(outer: DSRadius.md, inset: inset, minRadius: DSRadius.none))
            .padding(.leading, hasTags ? inset : DSSpacing.sm)
            .padding(.trailing, DSSpacing.sm)
            .frame(height: height)
            .fieldChrome(variant, focused: focused, hovered: hovered)
            .dsGeometrySample("field")
            .contentShape(Rectangle())
    }
}

private struct DSFieldEditor: View {
    @Binding var text: String
    let placeholder: String
    let focus: FocusState<Bool>.Binding

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundColor(DSColor.Text.placeholder))
            .textFieldStyle(.plain).focusEffectDisabled().focused(focus)
            .font(Font(DSTypography.Token.control.font)).foregroundStyle(DSColor.Text.primary)
            .lineLimit(1).offset(y: DSTypography.editorOffset)
            .accessibilityLabel(placeholder)
    }
}

struct DSIconInput: View {
    @Binding var text: String
    let placeholder: String
    var variant: DSFieldVariant = .settings
    let picker: DSIconPicker
    @FocusState private var focused: Bool

    var body: some View {
        DSIconField(variant: variant, focused: focused, picker: picker) {
            DSFieldEditor(text: $text, placeholder: placeholder, focus: $focused)
        }
    }
}

struct DSInput: View {
    @Environment(\.settingsInputHeight) private var fieldHeight
    enum Size { case compact, regular }
    @Binding var text: String
    let placeholder: String
    var size: Size = .regular
    var variant: DSFieldVariant = .settings
    var icon: String?
    var showsClear = false
    var submit: () -> Void = {}
    var focusChanged: ((Bool) -> Void)?
    @FocusState private var focused: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        HStack(alignment: .center, spacing: DSSpacing.xs) {
            if let icon { Image(mingCute: icon, size: DSSizing.glyph).foregroundStyle(DSColor.Icon.secondary) }
            DSFieldEditor(text: $text, placeholder: placeholder, focus: $focused)
                .dsGeometrySample("plainEditor").onSubmit(submit)
            if showsClear && !text.isEmpty {
                Button { text.removeAll(); focused = true } label: {
                    Image(mingCute: "xmark.circle.fill", size: DSSizing.glyph).foregroundStyle(DSColor.Icon.secondary)
                }.buttonStyle(.pressScale).dsControlFocus().accessibilityLabel(L10n.text("清空"))
            }
        }
        .padding(.horizontal, DSSpacing.sm)
        .frame(height: size == .compact ? DSSizing.inlineInputHeight : fieldHeight)
        .fieldChrome(variant, focused: focused, hovered: hovered && enabled)
        .dsGeometrySample("field")
        .onChange(of: focused) { _, value in focusChanged?(value) }
        .onHover { hovered = $0 }.opacity(enabled ? 1 : DSColor.Interaction.disabledOpacity)
    }
}

struct DSAddressField: View {
    let title: String
    @Binding var text: String
    let placeholder: String
    @Environment(\.settingsInputHeight) private var fieldHeight
    @FocusState private var focused: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let display = text.isEmpty ? placeholder : text
        TextField("", text: $text).accessibilityLabel(title)
            .labelsHidden().textFieldStyle(.plain).focusEffectDisabled().focused($focused)
            .font(Font(DSTypography.Token.control.font))
            .foregroundStyle(focused ? DSColor.Text.primary : DSColor.Border.none)
            .offset(y: DSTypography.editorOffset)
            .overlay(alignment: .leading) {
                if !focused {
                    DSLabel(display).dsTextStyle(.control, color: text.isEmpty ? DSColor.Text.placeholder : DSColor.Text.primary)
                        .lineLimit(1).truncationMode(.middle).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, DSSpacing.sm)
            .frame(height: fieldHeight)
            .dsGeometrySample("field")
            .fieldChrome(focused: focused, hovered: hovered && enabled).onHover { hovered = $0 }
    }
}

struct DSSecureField: View {
    let title: String
    @Binding var text: String
    let placeholder: String
    @Environment(\.settingsInputHeight) private var fieldHeight
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    @State private var hovered = false

    var body: some View {
        SecureField(title, text: $text, prompt: Text(placeholder).foregroundColor(DSColor.Text.placeholder))
            .labelsHidden().textFieldStyle(.plain).focusEffectDisabled().focused($focused)
            .font(Font(DSTypography.Token.control.font)).foregroundStyle(DSColor.Text.primary)
            .offset(y: DSTypography.editorOffset).padding(.horizontal, DSSpacing.sm)
            .frame(height: fieldHeight)
            .fieldChrome(focused: focused, hovered: hovered && enabled)
            .dsGeometrySample("field")
            .onHover { hovered = $0 }
    }
}

struct DSInlineSearchField: View {
    @Binding var text: String
    var placeholder: String = L10n.text("搜索…")
    var body: some View {
        DSInput(text: $text, placeholder: placeholder, size: .compact, icon: "magnifyingglass", showsClear: true)
    }
}

struct DSPathField: View {
    @Environment(\.settingsInputHeight) private var fieldHeight
    @Binding var path: String
    let placeholder: String
    var variant: DSFieldVariant = .settings
    let browse: () -> Void
    @FocusState private var focused: Bool
    @State private var hovered = false
    @State var browseHovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.displayScale) private var scale

    var body: some View {
        HStack(alignment: .center, spacing: DSSpacing.none) {
            DSFieldEditor(text: $path, placeholder: placeholder, focus: $focused)
                .truncationMode(.middle).padding(.horizontal, DSSpacing.md)
            DSColor.Border.subtle.frame(width: 1 / scale).padding(.vertical, DSSpacing.accessoryGap)
            Button(action: browse) {
                Image(mingCute: "folder", size: DSSizing.folder)
                    .foregroundStyle(browseHovered && enabled ? DSColor.Icon.primary : DSColor.Icon.secondary)
                    .frame(width: fieldHeight, height: fieldHeight, alignment: .center)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressScale).dsControlFocus(inset: DSSpacing.xs)
            .onHover { browseHovered = $0 }
            .accessibilityLabel(L10n.text("选择")).help(L10n.text("选择"))
        }
        .frame(height: fieldHeight).dsGeometrySample("path").clipShape(DSRadius.shape(DSRadius.md))
        .fieldChrome(variant, focused: focused, hovered: hovered && enabled)
        .dsGeometrySample("field")
        .onHover { hovered = $0 }.opacity(enabled ? 1 : DSColor.Interaction.disabledOpacity)
    }
}

struct DSMultilineField: View {
    @Binding var text: String
    let placeholder: String
    var variant: DSFieldVariant = .settings
    @State private var focused = false
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        SettingsMultilineTextEditor(text: $text, isFocused: $focused, placeholder: placeholder,
                                    accessibilityLabel: placeholder, scrollsContent: true,
                                    usesDesignSystemBody: true, minHeight: DSSizing.multiline,
                                    verticalInset: DSSpacing.sm)
            .frame(height: DSSizing.multiline)
            .clipShape(DSRadius.shape(DSRadius.md))
            .fieldChrome(variant, focused: focused, hovered: hovered && enabled)
            .onHover { hovered = $0 }.opacity(enabled ? 1 : DSColor.Interaction.disabledOpacity)
    }
}

struct DSSelect<Value: Hashable>: View {
    @Environment(\.settingsInputHeight) private var fieldHeight
    @Environment(\.dsDialogCellAccessory) private var dialogCell
    enum Style { case inline, field }
    @Binding var selection: Value
    let options: [(Value, String)]
    var style: Style = .inline
    var variant: DSFieldVariant = .settings
    var placeholder: String?
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        SettingsChoice(selection: $selection, options: options, triggerSize: .compact,
                       presentation: .anchoredSelect, fullWidth: style == .field,
                       allowsNoSelection: placeholder != nil, customTrigger: { expanded, focused in
            AnyView(trigger(expanded: expanded, focused: focused))
        })
        .onHover { hovered = $0 }
        // Compensate for the inline chevron’s side bearing at the card edge.
        .padding(.trailing, dialogCell && style == .inline ? -DSSpacing.xs : DSSpacing.none)
    }

    @ViewBuilder private func trigger(expanded: Bool, focused: Bool) -> some View {
        let value = options.first { $0.0 == selection }?.1 ?? placeholder ?? ""
        let label = HStack(spacing: DSSpacing.xs) {
            DSLabel(value).dsTextStyle(.control).lineLimit(1)
            if style == .field { Spacer(minLength: DSSpacing.sm) }
            SelectChevron(expanded: expanded, size: DSSizing.glyph, slot: DSSizing.compactIcon)
                .foregroundStyle(DSColor.Icon.secondary)
        }.padding(.leading, DSSpacing.sm)
            .padding(.trailing, style == .field ? DSSpacing.sm : DSSpacing.none).contentShape(Rectangle())
        if style == .field {
            label.frame(height: fieldHeight).fieldChrome(variant, focused: focused, hovered: (hovered || expanded) && enabled)
        } else {
            let shape = DSRadius.shape(DSRadius.sm)
            label.frame(height: DSSizing.buttonHeight).dsGeometrySample("select")
                .background((hovered || expanded) && enabled ? DSColor.Surface.controlFill : DSColor.Border.none, in: shape)
                .overlay {
                    if focused { shape.strokeBorder(DSColor.Border.focus, lineWidth: DSBorderWidth.regular) }
                }.dsMetrics()
        }
    }
}

/// An icon picker or insertion action aligned with adjacent form fields.
struct DSFieldButton: View {
    @Environment(\.settingsInputHeight) private var fieldHeight
    let title: String
    let icon: String
    let variant: DSFieldVariant
    var showsTitle = false
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: DSSpacing.buttonGap) {
                Image(mingCute: icon, size: showsTitle ? DSSizing.glyph : DSSizing.compactIcon)
                if showsTitle { DSLabel(title).dsTextStyle(.button) }
            }
            .foregroundStyle(DSColor.Text.primary)
            .padding(.horizontal, showsTitle ? DSSpacing.md : DSSpacing.none)
            .frame(width: showsTitle ? nil : fieldHeight, height: fieldHeight)
            .frame(maxWidth: showsTitle ? .infinity : nil)
            .fieldChrome(variant, focused: false, hovered: hovered && enabled)
            .contentShape(DSRadius.shape(DSRadius.md))
        }
        .buttonStyle(.pressScale).dsControlFocus(in: DSRadius.shape(DSRadius.md))
        .onHover { hovered = $0 }
        .accessibilityLabel(title).help(title)
        .dsActionProbe(title, action: action)
    }
}

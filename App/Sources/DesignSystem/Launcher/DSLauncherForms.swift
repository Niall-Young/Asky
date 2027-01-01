import SwiftUI

enum LauncherFormLayoutKind { case single, columns }

extension EnvironmentValues {
    @Entry var launcherFormLayout: LauncherFormLayoutKind? = nil
}

extension View {
    @ViewBuilder func launcherFormProbe(_ id: String) -> some View {
        #if DEBUG
        background(LauncherFormProbe(id: id))
        #else
        self
        #endif
    }
}

#if DEBUG
private struct LauncherFormProbe: View {
    let id: String
    @Environment(\.dsActionProbe) private var probe
    var body: some View {
        if probe != nil { ChatFormControlMarker(id: id).allowsHitTesting(false) }
    }
}
#endif

struct LauncherFormLabel: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        DSLabel(title).launcherText(.form)
            .foregroundStyle(DSColor.Text.launcherLabel)
            .launcherFormProbe("label-" + title)
            .accessibilityIdentifier("launcher-editor-label-\(title)")
    }
}

/// The same field box is used for plain and secure editors, paths, combos and selects.
/// Keep focus bindings and menu anchors on the original controls.
extension View {
    func launcherEditorText(ink: Color = DSColor.Text.primary) -> some View {
        font(DSLauncherType.form.font)
            .foregroundStyle(ink)
            .focusEffectDisabled().lineLimit(1)
            .offset(y: DSTypography.editorOffset)
    }

    func launcherFieldSurface(focused: Bool, inset: CGFloat = DSSpacing.sm) -> some View {
        padding(.horizontal, inset)
            .frame(height: DSSizing.formInputHeight)
            .fieldChrome(.launcher, focused: focused, hovered: false)
            .contentShape(Rectangle())
    }
}

struct DSLauncherFormScaffold<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        let footer = DSLauncherSizing.footer
        LauncherScrollView(headerHeight: LauncherLayout.secondaryHeaderHeight, footerHeight: footer,
                           indicatorTrailingInset: GlassWindowLayout.edgeInset - ScrollIndicatorStyle.edgeInset) {
            VStack(spacing: 22) { content }
                .frame(maxWidth: .infinity)
                .alignHorizontalFormLabels(singleColumn: true)
                .padding(.horizontal, GlassWindowLayout.contentInset)
                .padding(.top, DSSpacing.md)
                .padding(.bottom, footer + 28)
        }
        .padding(.bottom, -footer)
        .contentShape(Rectangle())
        .font(DSLauncherType.form.font)
        .environment(\.settingsInputStyle, .translucent)
        .environment(\.choiceMenuRows, .launcher)
        .environment(\.settingsInputHeight, DSSizing.formInputHeight)
        .environment(\.settingsInputCornerRadius, DSRadius.md)
        .environment(\.launcherFormLayout, .single)
        .toggleStyle(LauncherCheckboxStyle())
    }
}

struct DSLauncherFieldRow<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    @Environment(\.launcherFormLayout) private var layout

    init(_ title: String = "", @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        let value = content.launcherFormProbe("value-" + title)
        if layout == .columns {
            VStack(alignment: .leading, spacing: DSLauncherSizing.labelGap) {
                if !title.isEmpty { LauncherFormLabel(title) }
                value
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            LabeledContent { value } label: { LauncherFormLabel(title) }
        }
    }
}

// Retain the shell-wide scroll probe, fixed editor and wheel routing in one implementation.
struct DSLauncherEditorColumns<Editor: View, Details: View>: View {
    @ViewBuilder let editor: Editor
    @ViewBuilder let details: Details

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let columns = min(LauncherLayout.editorColumnsWidth, max(0, width - 2 * GlassWindowLayout.contentInset))
            let column = max(0, (columns - 24) / 2)
            LauncherEditorScrollView(width: width) {
                VStack(alignment: .leading, spacing: 18) { details }
                    .alignHorizontalFormLabels()
                    .frame(width: column, alignment: .topLeading)
                    .frame(width: columns, alignment: .trailing)
            }
            // Keep AppKit text and its chrome outside the moving clip view and both edge effects.
            .overlay(alignment: .leading) {
                VStack(alignment: .leading, spacing: DSLauncherSizing.labelGap) { editor }
                    .alignHorizontalFormLabels()
                    .frame(width: column, alignment: .topLeading)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .padding(.leading, (width - columns) / 2)
            }
        }
        .environment(\.launcherFormLayout, .columns)
        .toggleStyle(LauncherCheckboxStyle())
        .font(DSLauncherType.form.font)
        .environment(\.settingsInputStyle, .translucent)
        .environment(\.choiceMenuRows, .launcher)
        .padding(.vertical, LauncherLayout.editorVerticalInset)
    }
}

struct DSLauncherPathField: View {
    let title: String
    @Binding var text: String
    let focus: FocusState<String?>.Binding
    let index: String
    let actionTitle: String
    let browse: () -> Void
    @Environment(\.displayScale) private var scale

    var body: some View {
        HStack(spacing: DSSpacing.none) {
            TextField(title, text: $text, prompt: Text(title).foregroundStyle(DSColor.Text.quaternary))
                .labelsHidden().textFieldStyle(.plain)
                .focused(focus, equals: index).accessibilityLabel(title)
                .launcherEditorText().truncationMode(.middle).padding(.horizontal, DSSpacing.md)
            DSColor.Border.subtle.frame(width: 1 / scale).padding(.vertical, DSSpacing.accessoryGap)
            Button(action: browse) {
                Image(mingCute: "folder", size: DSSizing.folder).foregroundStyle(DSColor.Icon.secondary)
                    .frame(width: DSSizing.formInputHeight, height: DSSizing.formInputHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressScale).focusable(false).focusEffectDisabled()
            .background(FormButtonAnchor(action: browse))
            .accessibilityIdentifier(index + "-choose-path")
            .accessibilityLabel(actionTitle).help(actionTitle)
        }
        .launcherFieldSurface(focused: focus.wrappedValue == index, inset: DSSpacing.none)
    }
}

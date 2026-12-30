import AppKit
import Carbon.HIToolbox
import Contracts
import SwiftUI
import Theme

/// Shared shortcut and request channel for the token/placeholder menu inside Launcher editors.
enum LauncherTokenMenu {
    static let shortcut = LauncherActionShortcut(code: UInt32(kVK_ANSI_P), modifiers: UInt32(cmdKey), label: "⌘ P")
    static let openNotification = Notification.Name("Asky.launcher.openTokenMenu")

    static func helpText(for title: String) -> String {
        title + "  " + shortcut.label
    }

    static func requestOpen() {
        NotificationCenter.default.post(name: openNotification, object: nil)
    }
}

@MainActor
enum LauncherForm {
    case calendar(LauncherCalendar)
    case contact(ContactForm)
    case snippet(SnippetForm)
    case script(ScriptForm)
    case quickAction(QuickActionForm)
    case quicklink(QuicklinkForm)
    case capture(WindowRoomCaptureForm)
    case pluginItem(PluginItemForm)

    func handle(_ event: NSEvent, model: LauncherModel) -> Bool {
        if case .calendar(let calendar) = self, !calendar.isEditor {
            return calendar.handle(event, model: model)
        }
        guard event.type == .keyDown, (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if case .snippet(let form) = self, !form.isPrompt, model.canAskAboutSnippets,
           model.actionPreferences.shortcut(.askAI).matches(event) {
            if !event.isARepeat {
                model.askAIFromSnippetForm(form)
            }
            return true
        }
        if case .quicklink(let form) = self, LauncherTokenMenu.shortcut.matches(event),
           let editor = form.editor, editor.window?.firstResponder === editor {
            if !event.isARepeat { LauncherTokenMenu.requestOpen() }
            return true
        }
        if case .snippet(let form) = self, !form.isPrompt,
           form.focusOrder.indices.contains(form.focusIndex), form.focusOrder[form.focusIndex] == "content" {
            if LauncherTokenMenu.shortcut.matches(event) {
                if !event.isARepeat { LauncherTokenMenu.requestOpen() }
                return true
            }
            if let action = SnippetFormatAction.action(for: event), let editor = form.editor {
                if !event.isARepeat {
                    RichTextFormatting.perform(action, in: editor, scheme: RichTextFormatting.colorScheme(for: editor))
                }
                return true
            }
        }
        switch Int(event.keyCode) {
        case kVK_Escape:
            model.closeForm()
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard modifiers == .command || (modifiers.isEmpty && model.snippetForm?.isPrompt == true) else { return false }
            if !event.isARepeat {
                switch self {
                case .calendar(let form): form.submit(model)
                case .contact(let form): form.submit(model)
                case .snippet(let form): form.submit(model)
                case .script(let form): form.submit(model)
                case .quickAction(let form): form.submit(model)
                case .quicklink(let form): form.submit(model)
                case .capture(let form): form.submit(model)
                case .pluginItem(let form): form.submit(model)
                }
            }
        default:
            if case .script(let form) = self {
                return form.navigate(key: Int(event.keyCode), modifiers: modifiers)
            }
            guard case .snippet(let form) = self else { return false }
            return form.navigate(key: Int(event.keyCode), modifiers: modifiers)
        }
        return true
    }
}

extension LauncherModel {
    func closeForm() {
        guard let activeForm else { return }
        if case .calendar(let form) = activeForm {
            guard !form.saving else { return }
            closeActionsMenu()
            form.filter.close()
            if let parent = form.parent {
                self.activeForm = .calendar(parent)
                return
            }
        }
        if case .script(let form) = activeForm { form.cancelTest() }
        self.activeForm = nil
        switch activeForm {
        case .calendar(let form) where !form.direct: return
        case .contact(let form) where !form.direct: return
        case .snippet(let form) where !form.direct: return
        case .script(let form) where !form.direct: return
        case .quicklink(let form) where !form.direct: return
        case .capture(let form) where !form.direct: return
        case .pluginItem(let form) where !form.direct: return
        default: break
        }
        onHide()
    }
}

struct LauncherFormLayout<Content: View>: View {
    var isPrompt = false
    var cancelTitle = "取消"
    var submitTitle = "保存"
    var canSubmit = true
    let error: String?
    var askAIShortcut: String? = nil
    var askAI: (() -> Void)? = nil
    let cancel: () -> Void
    let submit: () -> Void
    @ViewBuilder let content: Content
    @State private var picker = FormPickerOverlayController()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: LauncherLayout.iconSpacing) {
                LauncherBackButton(action: cancel)
                Spacer()
            }
            .padding(.horizontal, GlassWindowLayout.contentInset)
            .frame(height: LauncherLayout.secondaryHeaderHeight)
            .background(WindowSnapDragArea(placement: .launcher))
            .contentShape(Rectangle())
            .zIndex(1)

            content.alignHorizontalFormLabels()

            HStack(spacing: 8) {
                LauncherAppMenuTriggerPlaceholder()
                Spacer(minLength: 12)
                if let error {
                    Text(error).font(.system(size: 12)).foregroundStyle(ThemeColor.kTextNegative).lineLimit(2)
                }
                HStack(spacing: 8) {
                    Button(action: cancel) {
                        LauncherActionLabel(title: cancelTitle, shortcut: "Esc", tableName: "Localizable")
                    }
                    .accessibilityIdentifier("launcher-form-cancel")
                    if let askAI {
                        Button(action: askAI) {
                            LauncherActionLabel(title: "询问 AI", shortcut: askAIShortcut, tableName: "Launcher")
                        }
                    }
                    Button(action: submit) {
                        LauncherActionLabel(title: isPrompt ? "确定" : submitTitle, shortcut: isPrompt ? "↵" : "⌘ ↵",
                                            tableName: "Localizable", isPrimary: true)
                    }
                    .accessibilityIdentifier("launcher-form-submit")
                    .disabled(!canSubmit)
                    .opacity(canSubmit ? 1 : 0.5)
                }
                .buttonStyle(LauncherActionButtonStyle())
            }
            .padding([.horizontal, .bottom], GlassWindowLayout.edgeInset)
            .frame(height: LauncherLayout.actionBarHeight, alignment: .bottom)
            .zIndex(1)
        }
        .background(ChatBubbleAnchorReader(box: picker.shell).allowsHitTesting(false))
        .modifier(FormPickerOverlayPresentation(controller: picker, footerHeight: LauncherLayout.actionBarHeight))
        .environment(\.formPickerOverlay, picker)
    }
}

extension LauncherLayout {
    static let editorColumnsWidth: CGFloat = 640
    static let editorVerticalInset: CGFloat = 8
}

enum LauncherEditorAnchor { case end }

/// The document spans the shell. Its leading half is empty underneath the fixed editor.
struct LauncherEditorScrollView<Content: View>: View {
    let width: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        let bottom = LauncherLayout.actionBarHeight + LauncherLayout.editorVerticalInset
        LauncherScrollView(headerHeight: LauncherLayout.secondaryHeaderHeight,
                           topInset: LauncherLayout.editorVerticalInset,
                           footerHeight: LauncherLayout.actionBarHeight,
                           indicatorTrailingInset: GlassWindowLayout.edgeInset - ScrollIndicatorStyle.edgeInset,
                           fadeLeadingInset: width / 2) {
            content
                .frame(width: width, alignment: .center)
                .padding(.bottom, bottom)
                .background(EditorScrollProbe())
                .overlay(alignment: .bottom) { Color.clear.frame(height: 0).id(LauncherEditorAnchor.end) }
        }
        .padding(.bottom, -bottom)
        .contentShape(Rectangle())
    }

    private struct EditorScrollProbe: NSViewRepresentable {
        func makeNSView(context: Context) -> Probe { Probe() }
        func updateNSView(_ view: Probe, context: Context) {}

        final class Probe: NSView {
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                (window as? LauncherPanel)?.editorDocumentProbe = self
            }
        }
    }
}

struct LauncherEditorColumns<Editor: View, Details: View>: View {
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
                VStack(alignment: .leading, spacing: 8) { editor }
                    .alignHorizontalFormLabels()
                    .frame(width: column, alignment: .topLeading)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .padding(.leading, (width - columns) / 2)
            }
        }
        .toggleStyle(LauncherCheckboxStyle(usesTranslucentBorder: true))
        .font(.system(size: 13))
        .environment(\.settingsInputStyle, .translucent)
        .environment(\.choiceMenuRows, .compact)
        .padding(.vertical, LauncherLayout.editorVerticalInset)
    }
}

struct LauncherMultilineEditor: View {
    @Binding var text: String
    @Binding var isFocused: Bool
    let label: String
    var placeholder = ""
    var toolbar: AnyView? = nil
    var monospaced = false
    var richText = false
    var styleRuns: Binding<[SnippetTextStyleRun]?>? = nil
    var onStyleStateChange: ((SnippetTextStyle) -> Void)? = nil
    var onAttach: ((NSTextView) -> Void)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            SettingsMultilineTextEditor(
                text: $text, isFocused: $isFocused, placeholder: placeholder, accessibilityLabel: label,
                scrollsContent: true, monospaced: monospaced, richText: richText, styleRuns: styleRuns,
                onStyleStateChange: onStyleStateChange,
                minHeight: 0, verticalInset: 8,
                onAttach: onAttach
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let toolbar {
                toolbar
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                    .zIndex(2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 100, maxHeight: .infinity)
        .settingsInputChrome(scheme: scheme, focused: isFocused)
    }
}

struct LauncherSelectGroup<Content: View>: View {
    let title: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title, !title.isEmpty {
                Text(title).font(.system(size: 13)).frame(minHeight: 18)
                    .accessibilityIdentifier("launcher-editor-label-\(title)")
            }
            content
        }
        .modifier(FormValueColumn())
    }
}

struct LauncherSelectField<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]
    var images: [Value: NSImage] = [:]
    var searchable = false
    var showsLabel = true
    var focusRequested = false
    var onFocus: () -> Void = {}

    var body: some View {
        LauncherSelectGroup(title: showsLabel ? title : nil) {
            SettingsChoice(selection: $selection, options: options, images: images,
                           searchable: searchable, fullWidth: true)
                .onChoiceFocus(when: focusRequested, onFocus)
                .accessibilityLabel(title)
        }
    }
}

extension View {
    func launcherSelectSurface(scheme: ColorScheme, focused: Bool) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .settingsInputSurface(scheme: scheme, focused: focused)
            .environment(\.settingsInputStyle, .translucent)
            .environment(\.settingsInputHeight, 32)
            .environment(\.settingsInputCornerRadius, 10)
            .contentShape(Rectangle())
    }
}

struct LauncherSelectLabel: View {
    let title: String
    let image: NSImage?
    let focused: Bool
    let expanded: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 4) {
            if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 16, height: 16)
            }
            Text(verbatim: title)
                .font(.system(size: 14)).foregroundStyle(ThemeColor.kText)
                .lineLimit(1).truncationMode(.middle)
                .singleLineInputOpticalCenter()
                .frame(maxWidth: .infinity, alignment: .leading)
            SelectChevron(expanded: expanded).foregroundStyle(ThemeColor.kIconSubtle)
        }
        .launcherSelectSurface(scheme: scheme, focused: focused || expanded)
    }
}

struct LauncherEditorField<Field: Hashable>: View {
    let title: String
    let prompt: String
    @Binding var text: String
    let focus: FocusState<Field?>.Binding
    let index: Field
    var trailingAction: AnyView?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).frame(minHeight: 18)
                .accessibilityIdentifier("launcher-editor-label-\(title)")
            let input = TextField(title, text: $text, prompt: Text(prompt).foregroundStyle(ThemeColor.kTextSubtlest))
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused(focus, equals: index)
                .singleLineInputOpticalCenter()
                .accessibilityLabel(title)
            if let trailingAction {
                HStack(spacing: 8) {
                    input
                    Rectangle().fill(ThemeColor.kBorder).frame(width: 1, height: 18)
                    trailingAction
                }
                .padding(.leading, 4)
                .settingsInputSurface(scheme: scheme, focused: focus.wrappedValue == index, horizontalPadding: 8)
            } else {
                input.settingsInputSurface(scheme: scheme, focused: focus.wrappedValue == index)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { focus.wrappedValue = index }
    }
}


struct LauncherEditorAccessoryLabel<Content: View>: View {
    var width: CGFloat = 44
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(width: width, height: 28)
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .glassHoverFeedback(in: RoundedRectangle(cornerRadius: 8))
    }
}

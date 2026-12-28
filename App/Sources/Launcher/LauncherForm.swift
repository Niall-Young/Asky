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
                                            tableName: "Localizable")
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
        .modifier(FormPickerOverlayPresentation(controller: picker, footerHeight: LauncherLayout.actionBarHeight))
        .environment(\.formPickerOverlay, picker)
    }
}

extension LauncherLayout {
    static let editorColumnsWidth: CGFloat = 640
    static let editorVerticalInset: CGFloat = 8
}

enum LauncherEditorAnchor { case end }

/// Expand only the scrolling viewport so the thumb and its drag target stay outside the fields.
struct LauncherEditorScrollView<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        let gutter = ScrollIndicatorStyle.hitWidth + ScrollIndicatorStyle.edgeInset
        let bottom = LauncherLayout.actionBarHeight + LauncherLayout.editorVerticalInset
        LauncherScrollView(headerHeight: LauncherLayout.secondaryHeaderHeight,
                           topInset: LauncherLayout.editorVerticalInset,
                           footerHeight: LauncherLayout.actionBarHeight) {
            content
                .padding(.trailing, gutter)
                .padding(.bottom, bottom)
                .overlay(alignment: .bottom) { Color.clear.frame(height: 0).id(LauncherEditorAnchor.end) }
        }
        .padding(.bottom, -bottom)
        .padding(.trailing, -gutter)
        .contentShape(Rectangle())
    }
}

struct LauncherEditorColumns<Editor: View, Details: View>: View {
    @ViewBuilder let editor: Editor
    @ViewBuilder let details: Details

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) { editor }
                .alignHorizontalFormLabels()
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            LauncherEditorScrollView {
                VStack(alignment: .leading, spacing: 18) { details }
                    .alignHorizontalFormLabels()
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: LauncherLayout.editorColumnsWidth)
        .toggleStyle(LauncherCheckboxStyle(usesTranslucentBorder: true))
        .font(.system(size: 13))
        .environment(\.settingsInputStyle, .translucent)
        .padding(.horizontal, GlassWindowLayout.contentInset)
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

struct LauncherEditorField<Field: Hashable>: View {
    let title: String
    let prompt: String
    @Binding var text: String
    let focus: FocusState<Field?>.Binding
    let index: Field
    var chooseDirectory: (() -> Void)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).frame(minHeight: 18)
                .accessibilityIdentifier("launcher-editor-label-\(title)")
            HStack(spacing: 4) {
                TextField(title, text: $text, prompt: Text(prompt).foregroundStyle(ThemeColor.kTextSubtlest))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused(focus, equals: index)
                    .accessibilityLabel(title)
                if let chooseDirectory {
                    Button(action: chooseDirectory) {
                        Image(mingCute: "folder.open", size: 16)
                            .foregroundStyle(ThemeColor.kIconSubtle)
                            .frame(width: 24, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressless)
                    .accessibilityIdentifier("script-choose-directory")
                    .accessibilityLabel(L10n.text("选择文件夹…"))
                    .help(L10n.text("选择文件夹…"))
                }
            }
            .settingsInputSurface(scheme: scheme, focused: focus.wrappedValue == index)
        }
        .contentShape(Rectangle())
        .onTapGesture { focus.wrappedValue = index }
    }
}

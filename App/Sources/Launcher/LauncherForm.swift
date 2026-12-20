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
                case .quickAction(let form): form.submit(model)
                case .quicklink(let form): form.submit(model)
                case .capture(let form): form.submit(model)
                case .pluginItem(let form): form.submit(model)
                }
            }
        default:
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
        self.activeForm = nil
        switch activeForm {
        case .calendar(let form) where !form.direct: return
        case .contact(let form) where !form.direct: return
        case .snippet(let form) where !form.direct: return
        case .quicklink(let form) where !form.direct: return
        case .capture(let form) where !form.direct: return
        case .pluginItem(let form) where !form.direct: return
        default: break
        }
        onHide()
    }
}

struct LauncherFormLayout<Content: View>: View {
    let icon: LauncherFunctionIcon.Kind
    let title: String
    var singleColumn = false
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
                if singleColumn {
                    LauncherBackButton(action: cancel)
                } else {
                    LauncherFunctionIcon(kind: icon).allowsHitTesting(false)
                    Text(title).font(.system(size: 16, weight: .medium)).lineLimit(1)
                        .allowsHitTesting(false)
                }
                Spacer()
            }
            .padding(.horizontal, GlassWindowLayout.contentInset)
            .frame(height: LauncherLayout.secondaryHeaderHeight)
            .background(WindowSnapDragArea(placement: .launcher))
            .contentShape(Rectangle())
            .zIndex(1)

            content

            HStack {
                if singleColumn {
                    HStack(spacing: 6) {
                        LauncherFunctionIcon(kind: icon)
                        Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 14)
                    .frame(height: 36)
                    .nativeGlassBackground(in: Capsule())
                } else {
                    Button(action: cancel) {
                        LauncherActionLabel(title: cancelTitle, shortcut: "Esc", tableName: "Localizable")
                    }
                }
                Spacer()
                if let error {
                    Text(error).font(.system(size: 12)).foregroundStyle(ThemeColor.kTextNegative).lineLimit(2)
                }
                if let askAI {
                    Button(action: askAI) {
                        LauncherActionLabel(title: "询问 AI", shortcut: askAIShortcut, tableName: "Launcher")
                    }
                }
                Button(action: submit) {
                    LauncherActionLabel(title: isPrompt ? "确定" : submitTitle, shortcut: isPrompt ? "↵" : "⌘ ↵",
                                        tableName: "Localizable")
                }
                .disabled(!canSubmit)
                .opacity(canSubmit ? 1 : 0.5)
            }
            .buttonStyle(LauncherActionButtonStyle())
            .padding([.horizontal, .bottom], GlassWindowLayout.edgeInset)
            .frame(height: LauncherLayout.actionBarHeight, alignment: .bottom)
        }
        .modifier(FormPickerOverlayPresentation(controller: picker, footerHeight: LauncherLayout.actionBarHeight))
        .environment(\.formPickerOverlay, picker)
    }
}

struct LauncherEditorColumns<Editor: View, Details: View>: View {
    @ViewBuilder let editor: Editor
    @ViewBuilder let details: Details

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) { editor }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            VStack(alignment: .leading, spacing: 18) { details }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: 640)
        .toggleStyle(LauncherCheckboxStyle(usesTranslucentBorder: true))
        .font(.system(size: 13))
        .environment(\.settingsInputStyle, .translucent)
        .padding(.horizontal, GlassWindowLayout.contentInset)
        .padding(.vertical, 8)
    }
}

struct LauncherMultilineEditor: View {
    @Binding var text: String
    @Binding var isFocused: Bool
    let label: String
    var placeholder = ""
    var toolbar: AnyView? = nil
    var richText = false
    var styleRuns: Binding<[SnippetTextStyleRun]?>? = nil
    var onStyleStateChange: ((SnippetTextStyle) -> Void)? = nil
    var onAttach: ((NSTextView) -> Void)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            SettingsMultilineTextEditor(
                text: $text, isFocused: $isFocused, placeholder: placeholder, accessibilityLabel: label,
                scrollsContent: true, richText: richText, styleRuns: styleRuns,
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
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).frame(minHeight: 18)
            TextField(title, text: $text, prompt: Text(prompt).foregroundStyle(ThemeColor.kTextSubtlest))
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused(focus, equals: index)
                .settingsInputSurface(scheme: scheme, focused: focus.wrappedValue == index)
                .accessibilityLabel(title)
        }
        .contentShape(Rectangle())
        .onTapGesture { focus.wrappedValue = index }
    }
}

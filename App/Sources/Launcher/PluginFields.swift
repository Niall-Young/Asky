import AppKit
import SwiftUI
import Theme
import ToolService

extension PluginPage.Field {
    var temporalField: ChatForm.Field? {
        guard let kind = ChatForm.Field.Kind(rawValue: type) else { return nil }
        switch kind {
        case .text, .multi, .radio: return nil
        default:
            return ChatForm.Field(id: id, type: kind, label: label, required: required, options: nil,
                                  allowCustom: nil, components: components?.compactMap(ChatForm.TimeUnit.init(rawValue:)),
                                  defaultValue: nil)
        }
    }

    func acceptsFormValue(_ value: String) -> Bool {
        if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return required != true }
        if type == "number" { return Double(value.trimmingCharacters(in: .whitespacesAndNewlines))?.isFinite == true }
        return temporalField?.accepts([value]) ?? true
    }
}

/// Both script pages and native record bindings render this tree. The data owner supplies the bindings.
struct PluginFields: View {
    typealias Field = PluginPage.Field
    struct Token {
        let text, title, keywords: String
    }

    let nodes: [Field]
    @Binding var focused: String?
    let binding: (Field) -> Binding<String>
    var tokens: [Token] = []
    var attachEditor: (NSTextView) -> Void = { _ in }
    var submit: () -> Void
    @FocusState private var focus: String?
    @Environment(\.colorScheme) private var scheme

    private var usesCells: Bool { nodes.first?.type != "columns" }

    // A group starts a new card. Bare fields share a card, with inset dividers between rows.
    struct Section: Identifiable {
        let id: String
        let title: String
        var rows: [Field]

        static func cards(_ nodes: [Field], title: String = "") -> [Section] {
            var sections: [Section] = []
            var heading = title
            var rows: [Field] = []
            func flush() {
                guard let first = rows.first else { return }
                sections.append(Section(id: first.id, title: heading, rows: rows))
                rows.removeAll()
                heading = ""
            }
            for field in nodes {
                switch field.type {
                case "group":
                    flush()
                    sections += cards(field.children ?? [], title: [heading, field.label].filter { !$0.isEmpty }.joined(separator: " · "))
                    heading = ""
                case "divider": flush()
                case "preview" where field.text?.isEmpty != false: continue
                default: rows.append(field)
                }
            }
            flush()
            return sections
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            Group {
                if nodes.first?.type == "columns", let columns = nodes.first?.children, columns.count == 2 {
                    LauncherEditorColumns {
                        node(columns[0])
                    } details: {
                        SettingsScrollView { node(columns[1]).padding(.horizontal, 2) }
                    }
                } else {
                    SettingsScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Section.cards(nodes)) { section in
                                if !section.title.isEmpty {
                                    Text(section.title).font(.system(size: 13, weight: .medium))
                                }
                                SettingsDialogCard {
                                    ForEach(section.rows) { field in
                                        if field.id != section.rows.first?.id { SettingsCardDivider() }
                                        SettingsCardRow {
                                            VStack(alignment: .leading, spacing: 6) { node(field) }
                                        }
                                        .id(field.id)
                                    }
                                }
                            }
                        }
                        .font(.system(size: 13))
                        .padding(.horizontal, GlassWindowLayout.contentInset)
                        .padding(.vertical, 8)
                    }
                }
            }
            .onChange(of: focused, initial: true) { _, next in
                focus = next
                if let next { proxy.scrollTo(next, anchor: .center) }
            }
            .onChange(of: focus) { _, next in if let next { focused = next } }
        }
    }

    @ViewBuilder private func node(_ field: Field) -> some View {
        let value = binding(field)
        switch field.type {
        case "group":
            VStack(alignment: .leading, spacing: 12) {
                if !field.label.isEmpty { Text(field.label).font(.headline) }
                ForEach(field.children ?? []) { child in AnyView(node(child)) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        case "divider": Divider()
        case "description":
            Text(field.text ?? field.label).foregroundStyle(ThemeColor.kTextSubtle)
        case "preview":
            if let text = field.text, !text.isEmpty {
                if !field.label.isEmpty { Text(field.label).foregroundStyle(ThemeColor.kTextSubtle) }
                SettingsScrollView {
                    Text(text).font(.system(size: 13)).textSelection(.enabled)
                        .foregroundStyle(ThemeColor.kTextSubtle).frame(maxWidth: .infinity, alignment: .topLeading)
                }.frame(maxHeight: 120)
            }
        case "editor":
            PluginTextEditor(label: field.label, text: value, focused: Binding(
                get: { focused == field.id }, set: { if $0 { focused = field.id } }
            ), tokens: field.id == "content" && !tokens.isEmpty ? tokens :
                (field.tokens ?? []).map { Token(text: $0, title: $0, keywords: $0) },
                attach: field.id == "content" ? attachEditor : { _ in })
        case "toggle":
            Toggle(field.label, isOn: Binding(get: { value.wrappedValue == "true" },
                                               set: { value.wrappedValue = String($0) }))
                .toggleStyle(.settingsSwitch).focused($focus, equals: field.id)
        case "select":
            LabeledContent(field.label) {
                SettingsChoice(selection: value, options: (field.options ?? []).map { ($0, $0) },
                               searchable: true).focused($focus, equals: field.id)
            }
        case "choices", "tags":
            Text(field.label).font(.system(size: 13, weight: .medium))
            ForEach(field.options ?? [], id: \.self) { option in
                choice(option, field: field, value: value)
            }
        case "file", "folder":
            HStack {
                Text(field.label)
                Spacer()
                Text(verbatim: value.wrappedValue).fileNameLineLimit(1)
                Button(L10n.text(field.type == "file" ? "选择文件…" : "选择文件夹…")) {
                    guard let window = NSApp.keyWindow else { return }
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = field.type == "folder"
                    panel.canChooseFiles = field.type == "file"
                    panel.canCreateDirectories = false
                    panel.allowsMultipleSelection = false
                    panel.beginSheetModal(for: window) { result in
                        if result == .OK, let path = panel.url?.path { value.wrappedValue = path }
                    }
                }.buttonStyle(.pressless)
            }
        case "password" where !usesCells:
            VStack(alignment: .leading, spacing: 8) {
                Text(field.label)
                SecureField(field.label, text: value).labelsHidden().focused($focus, equals: field.id)
                    .textFieldStyle(.plain).settingsInputSurface(scheme: scheme, focused: focus == field.id)
            }
        case "password":
            SettingsSecureField(field.label, text: value, prompt: field.prompt.map { Text($0) })
                .focused($focus, equals: field.id)
        default:
            if let temporal = field.temporalField {
                let picker = FormTemporalInput(field: temporal, value: value)
                    .focused($focus, equals: field.id)
                if usesCells {
                    HStack {
                        Text(field.label)
                        Spacer(minLength: 12)
                        picker.frame(maxWidth: 320, alignment: .trailing)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(field.label)
                        picker
                    }
                }
            } else if usesCells {
                SettingsTextField(field.label, text: value, prompt: field.prompt.map { Text($0) })
                    .focused($focus, equals: field.id)
            } else {
                LauncherEditorField(title: field.label, prompt: field.prompt ?? "", text: value, focus: $focus, index: field.id)
            }
        }
    }

    private func choice(_ option: String, field: Field, value: Binding<String>) -> some View {
        let multiple = field.type == "tags"
        let entries = value.wrappedValue.components(separatedBy: "\n")
        let selected = multiple ? entries.contains(option) : value.wrappedValue == option
        return HStack {
            Text(option)
            Spacer()
            if selected { Image(mingCute: "checkmark", size: 14) }
        }.padding(.horizontal, 10).frame(height: 32)
        .background(selected ? AnyShapeStyle(ThemeColor.kBackgroundSelected) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture {
            focus = nil
            focused = field.id
            if multiple {
                let updated = selected ? entries.filter { $0 != option } : entries + [option]
                value.wrappedValue = updated.filter { !$0.isEmpty }.joined(separator: "\n")
            } else { value.wrappedValue = option }
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            if !multiple { value.wrappedValue = option; submit() }
        })
        .accessibilityAddTraits(.isButton)
    }
}

private struct PluginTextEditor: View {
    let label: String
    @Binding var text: String
    @Binding var focused: Bool
    let tokens: [PluginFields.Token]
    let attach: (NSTextView) -> Void
    @State private var editor: NSTextView?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label)
                Spacer()
                if !tokens.isEmpty {
                    SettingsChoice(actionTitle: L10n.text("插入占位符", table: .snippets),
                        options: tokens.map { ($0.text, $0.title) },
                        searchPlaceholder: L10n.text("搜索占位符或片段…", table: .snippets),
                        searchKeywords: Dictionary(tokens.map { ($0.text, $0.keywords) }, uniquingKeysWith: { a, _ in a }),
                        onSelect: { token in
                            guard let editor else { return }
                            focused = true
                            editor.insertText(token, replacementRange: editor.selectedRange())
                        },
                        onDismiss: {
                            if focused, let editor, let window = editor.window, window.isKeyWindow {
                                window.makeFirstResponder(editor)
                            }
                        }).fixedSize().frame(height: 18)
                }
            }
            PluginBodyEditor(text: $text, focused: $focused, label: label) { view in
                editor = view
                attach(view)
            }
            .padding(.horizontal, 8)
            .overlay {
                if let editor, let clip = editor.enclosingScrollView?.contentView {
                    EditorScrollIndicator(editor: editor, clip: clip)
                }
            }
            .padding(.vertical, 8)
            .frame(minHeight: 100, maxHeight: .infinity)
            .settingsInputChrome(scheme: scheme, focused: focused)
        }
    }
}

private final class PluginBodyTextView: NSTextView {
    override func cursorUpdate(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        super.mouseMoved(with: event)
    }
}

private struct PluginBodyEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let label: String
    let attach: (NSTextView) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = PluginBodyTextView.scrollableTextView()
        let view = scroll.documentView as! PluginBodyTextView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.contentView.postsBoundsChangedNotifications = true
        view.postsFrameChangedNotifications = true
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.font = .systemFont(ofSize: 14)
        view.string = text
        view.delegate = context.coordinator
        view.setAccessibilityLabel(label)
        DispatchQueue.main.async { [weak view] in
            guard let view else { return }
            attach(view)
            if focused, view.window?.isKeyWindow == true { view.window?.makeFirstResponder(view) }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.owner = self
        guard let view = scroll.documentView as? NSTextView else { return }
        if !view.hasMarkedText(), view.string != text { view.string = text }
        if focused && !context.coordinator.wasFocused && view.window?.isKeyWindow == true {
            view.window?.makeFirstResponder(view)
        }
        context.coordinator.wasFocused = focused
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var owner: PluginBodyEditor
        var wasFocused = false
        init(_ owner: PluginBodyEditor) { self.owner = owner }
        func textDidBeginEditing(_ notification: Notification) { owner.focused = true }
        func textDidChange(_ notification: Notification) {
            if let view = notification.object as? NSTextView { owner.text = view.string }
        }
    }
}

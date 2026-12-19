import AppKit
import Contracts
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
    var richTextStyles: Binding<[SnippetTextStyleRun]?>? = nil
    var attachEditor: (NSTextView) -> Void = { _ in }
    var submit: () -> Void
    @FocusState private var focus: String?
    @Environment(\.colorScheme) private var scheme

    private var singleColumn: Bool { nodes.first?.type != "columns" }

    // Only explicit groups and dividers separate adjacent fields.
    struct Section: Identifiable {
        let id: String
        let title: String
        var rows: [Field]

        static func sections(_ nodes: [Field], title: String = "") -> [Section] {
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
                    sections += Self.sections(field.children ?? [], title: [heading, field.label].filter { !$0.isEmpty }.joined(separator: " · "))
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
                    LauncherSingleColumn {
                        let sections = Section.sections(nodes)
                        ForEach(sections) { section in
                            if section.id != sections.first?.id { Divider().padding(.horizontal, 16) }
                            if !section.title.isEmpty {
                                LauncherField { Text(section.title).font(.system(size: 13, weight: .medium)) }
                            }
                            VStack(spacing: 0) {
                                ForEach(Array(section.rows.enumerated()), id: \.element.id) { index, field in
                                    let previous = index > 0 ? section.rows[index - 1].type : nil
                                    row(field)
                                        .padding(.top, previous == nil ? 0 : field.type != "toggle" ? 22 : previous == "toggle" ? 0 : 10)
                                        .id(field.id)
                                }
                            }
                        }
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

    @ViewBuilder private func row(_ field: Field) -> some View {
        let title = ["toggle", "description", "editor", "preview"].contains(field.type) ? "" : field.label
        LauncherField(title) {
            VStack(alignment: .leading, spacing: 6) { node(field) }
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
                styleRuns: field.id == "content" ? richTextStyles : nil,
                attach: field.id == "content" ? attachEditor : { _ in })
        case "toggle":
            let toggle = Toggle(field.label, isOn: Binding(get: { value.wrappedValue == "true" },
                set: { value.wrappedValue = String($0) })).focused($focus, equals: field.id)
            if singleColumn { toggle } else { toggle.toggleStyle(.settingsSwitch) }
        case "select":
            let options = (field.options ?? []).map { ($0, $0) }
            if singleColumn {
                SettingsChoice(selection: value, options: options, searchable: true, triggerLabel: AnyView(
                    HStack {
                        Text(verbatim: value.wrappedValue).font(.system(size: 14)).lineLimit(1)
                        Spacer()
                        Image(mingCute: "chevron.down", size: 14).foregroundStyle(ThemeColor.kIconSubtle)
                    }
                    .modifier(LauncherInputSurface(focused: focus == field.id))
                ))
                .focused($focus, equals: field.id)
                .accessibilityLabel(field.label)
            } else {
                LabeledContent(field.label) {
                    SettingsChoice(selection: value, options: options, searchable: true).focused($focus, equals: field.id)
                }
            }
        case "combo":
            PluginComboField(title: field.label, prompt: field.prompt ?? "", text: value,
                             options: field.options ?? [], focus: $focus, index: field.id,
                             showsLabel: !singleColumn)
        case "choices", "tags":
            if !singleColumn { Text(field.label).font(.system(size: 13, weight: .medium)) }
            ForEach(field.options ?? [], id: \.self) { option in
                choice(option, field: field, value: value)
            }
        case "file", "folder":
            HStack {
                if !singleColumn {
                    Text(field.label)
                    Spacer()
                }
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
        case "password" where !singleColumn:
            VStack(alignment: .leading, spacing: 8) {
                Text(field.label)
                SecureField(field.label, text: value).labelsHidden().focused($focus, equals: field.id)
                    .textFieldStyle(.plain).settingsInputSurface(scheme: scheme, focused: focus == field.id)
            }
        default:
            if let temporal = field.temporalField {
                let picker = FormTemporalInput(field: temporal, value: value)
                    .focused($focus, equals: field.id)
                if singleColumn {
                    picker.accessibilityLabel(field.label)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(field.label)
                        picker
                    }
                }
            } else if singleColumn {
                LauncherFieldInput(title: field.label, prompt: field.prompt, text: value,
                                   focus: $focus, index: field.id, secure: field.type == "password")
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

/// Free text that can also pick an existing option from a menu: typing creates, choosing reuses.
private struct PluginComboField: View {
    let title: String
    let prompt: String
    @Binding var text: String
    let options: [String]
    let focus: FocusState<String?>.Binding
    let index: String
    let showsLabel: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsLabel { Text(title).frame(minHeight: 18) }
            HStack(spacing: 4) {
                TextField(title, text: $text, prompt: Text(prompt).foregroundStyle(ThemeColor.kTextSubtlest))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused(focus, equals: index)
                    .accessibilityLabel(title)
                if !options.isEmpty {
                    SettingsChoice(selection: $text, options: options.map { ($0, $0) }, searchable: true,
                                   triggerLabel: AnyView(
                                       Image(mingCute: "chevron.down", size: 14)
                                           .foregroundStyle(ThemeColor.kIconSubtle)
                                           .frame(width: 24, height: 24)
                                           .contentShape(Rectangle())
                                   ),
                                   onOpenChanged: { open in if !open { focus.wrappedValue = index } })
                        .accessibilityLabel(title)
                }
            }
            .settingsInputSurface(scheme: scheme, focused: focus.wrappedValue == index)
        }
        .contentShape(Rectangle())
        .onTapGesture { focus.wrappedValue = index }
    }
}

private struct PluginTextEditor: View {
    let label: String
    @Binding var text: String
    @Binding var focused: Bool
    let tokens: [PluginFields.Token]
    var styleRuns: Binding<[SnippetTextStyleRun]?>? = nil
    let attach: (NSTextView) -> Void
    @State private var editor: NSTextView?
    @State private var tokenAnchor = SettingsChoiceAnchorBox()
    @State private var formatting = SnippetTextStyle()
    @Environment(\.colorScheme) private var scheme

    private var tokenMenuTitle: String { L10n.text("插入占位符", table: .snippets) }

    private var tokenButton: some View {
        SettingsChoice(actionTitle: tokenMenuTitle,
            options: tokens.map { ($0.text, $0.title) },
            searchPlaceholder: L10n.text("搜索占位符或片段…", table: .snippets),
            searchKeywords: Dictionary(tokens.map { ($0.text, $0.keywords) }, uniquingKeysWith: { a, _ in a }),
            triggerLabel: AnyView(
                Image(mingCute: "text.token", size: 16)
                    .foregroundStyle(ThemeColor.kIconSubtle)
                    .frame(width: 28, height: 28)
            ),
            anchorBox: tokenAnchor,
            preferUpward: true,
            onSelect: { token in
                guard let editor else { return }
                focused = true
                editor.insertText(token, replacementRange: editor.selectedRange())
            },
            onDismiss: {
                if focused, let editor, let window = editor.window, window.isKeyWindow {
                    window.makeFirstResponder(editor)
                }
            })
            .launcherEditorToolbarTooltip(title: tokenMenuTitle, shortcut: LauncherTokenMenu.shortcut.label, alignment: .topTrailing)
            .accessibilityLabel(tokenMenuTitle)
    }

    private var formattingControls: some View {
        HStack(spacing: 3) {
            formatButton(.bold, active: formatting.bold) {
                Text("B").font(.system(size: 15, weight: .bold))
            }
            formatButton(.italic, active: formatting.italic) {
                Text("I").font(.system(size: 15, weight: .semibold, design: .serif)).italic()
            }
            formatButton(.underline, active: formatting.underline) {
                Text("U").font(.system(size: 15, weight: .medium)).underline()
            }
            formatButton(.strikethrough, active: formatting.strikethrough) {
                Text("S").font(.system(size: 15, weight: .medium)).strikethrough()
            }
            formatButton(.link, active: formatting.link != nil) {
                Image(mingCute: "link", size: 16)
            }
            Rectangle()
                .fill(ThemeColor.kBorder)
                .frame(width: 1, height: 18)
                .padding(.horizontal, 4)
                .accessibilityHidden(true)
            formatButton(.clear, active: false) {
                Image(mingCute: "format.clear", size: 16)
            }
        }
    }

    private func formatButton<Label: View>(
        _ action: SnippetFormatAction,
        active: Bool,
        @ViewBuilder label: @escaping () -> Label
    ) -> some View {
        LauncherEditorToolbarButton(
            title: action.title,
            shortcut: action.shortcut.label,
            isActive: active,
            action: { performFormat(action) },
            label: label
        )
    }

    private func performFormat(_ action: SnippetFormatAction) {
        guard let editor else { return }
        if let window = editor.window, window.firstResponder !== editor {
            window.makeFirstResponder(editor)
        }
        RichTextFormatting.perform(action, in: editor, scheme: scheme)
        formatting = RichTextFormatting.style(in: editor)
    }

    private var toolbar: AnyView? {
        if styleRuns != nil {
            return AnyView(
                HStack(spacing: 0) {
                    formattingControls
                    Spacer(minLength: 8)
                    if !tokens.isEmpty { tokenButton }
                }
            )
        }
        guard !tokens.isEmpty else { return nil }
        return AnyView(
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                tokenButton
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
            LauncherMultilineEditor(
                text: $text, isFocused: $focused, label: label, toolbar: toolbar,
                richText: styleRuns != nil, styleRuns: styleRuns,
                onStyleStateChange: { formatting = $0 }
            ) { view in
                editor = view
                attach(view)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: LauncherTokenMenu.openNotification)) { _ in
            guard !tokens.isEmpty,
                  focused || (editor.map { $0.window?.firstResponder === $0 } ?? false) else { return }
            tokenAnchor.view?.openMenu()
        }
    }
}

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
    var categoryFieldID: String?
    var tokens: [Token] = []
    var richTextStyles: Binding<[SnippetTextStyleRun]?>? = nil
    var attachEditor: (NSTextView) -> Void = { _ in }
    var submit: () -> Void
    var browsePath: ((Field) -> Void)?
    @FocusState private var focus: String?

    // Only explicit groups and dividers separate adjacent fields.
    struct Section: Identifiable {
        let id: String
        let title: String
        var rows: [Field]

        static let maxDepth = 8

        static func sections(_ nodes: [Field], title: String = "", depth: Int = 0) -> [Section] {
            guard depth < maxDepth else { return [] }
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
                    sections += Self.sections(
                        field.children ?? [],
                        title: [heading, field.label].filter { !$0.isEmpty }.joined(separator: " › "),
                        depth: depth + 1
                    )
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
                        columnNode(columns[0])
                    } details: {
                        columnNode(columns[1])
                    }
                } else {
                    LauncherSingleColumn {
                        let sections = Section.sections(nodes)
                        ForEach(sections) { section in
                            if section.id != sections.first?.id { Divider().padding(.horizontal, 16) }
                            if !section.title.isEmpty {
                                LauncherField {
                                    Text(section.title).font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(DSColor.Text.formLabel)
                                }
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
        let title = ["toggle", "description", "preview"].contains(field.type) ? "" : field.label
        LauncherField(title) {
            VStack(alignment: .leading, spacing: DSLauncherSizing.labelGap) { node(field) }
        }
    }

    static func toggleBinding(_ value: Binding<String>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue == "true" }, set: { value.wrappedValue = String($0) })
    }

    @ViewBuilder private func columnNode(_ field: Field, depth: Int = 0) -> some View {
        switch field.type {
        case "group", "divider", "description", "preview", "toggle":
            node(field, depth: depth)
        default:
            row(field)
        }
    }

    @ViewBuilder private func node(_ field: Field, depth: Int = 0) -> some View {
        let value = binding(field)
        switch field.type {
        case "group":
            if depth >= Section.maxDepth {
                EmptyView()
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    if !field.label.isEmpty { LauncherFormLabel(field.label) }
                    ForEach(field.children ?? []) { child in AnyView(columnNode(child, depth: depth + 1)).id(child.id) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        case "divider": Divider()
        case "description":
            Text(field.text ?? field.label).foregroundStyle(ThemeColor.kTextSubtle)
        case "preview":
            if let text = field.text, !text.isEmpty {
                if !field.label.isEmpty { LauncherFormLabel(field.label) }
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
            Toggle(field.label, isOn: Self.toggleBinding(value))
                .focused($focus, equals: field.id)
        case "select":
            let options = (field.options ?? []).map { ($0, $0) }
            LauncherSelectField(title: field.label, selection: value, options: options, searchable: true, showsLabel: false,
                                focusRequested: focused == field.id, onFocus: { focused = field.id })
        case "combo":
            PluginComboField(title: field.label, prompt: field.prompt ?? "", text: value,
                             options: field.options ?? [], focus: $focus, index: field.id,
                             showsLabel: false, category: field.id == categoryFieldID)
        case "choices", "tags":
            ForEach(field.options ?? [], id: \.self) { option in
                choice(option, field: field, value: value)
            }
        case "file", "folder":
            LauncherPluginPathInput(
                title: field.label, text: value, mode: field.type == "file" ? .file : .folder,
                focus: $focus, index: field.id, browse: browsePath.map { action in { action(field) } }
            )
        default:
            if let temporal = field.temporalField {
                FormTemporalInput(field: temporal, value: value)
                    .focused($focus, equals: field.id)
                    .accessibilityLabel(field.label)
            } else {
                LauncherFieldInput(title: field.label, prompt: field.prompt, text: value,
                                   focus: $focus, index: field.id, secure: field.type == "password")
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

/// Live suggestion state for a combo box, kept outside the view so the open overlay
/// re-reads it on every keystroke instead of holding a stale snapshot.
@MainActor @Observable
private final class PluginComboSuggestions {
    var query = ""
    var options: [String] = []

    var matches: [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return options }
        return options.filter { $0.localizedStandardContains(term) || PinyinMatcher.matches(term, in: $0) }
    }

    /// Typed text that no existing option covers becomes a new tag.
    var created: String? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return nil }
        return options.contains { $0.compare(term, options: [.caseInsensitive]) == .orderedSame } ? nil : term
    }

    var rows: [String] { matches + (created.map { [$0] } ?? []) }
    var highlight: String?
    var scrollRevision = 0

    func handle(_ event: NSEvent, pick: (String) -> Void) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        switch event.keyCode {
        case 125, 126:
            if let next = MenuSelectionNavigation.clampedElement(in: rows, current: highlight,
                                                                  delta: event.keyCode == 125 ? 1 : -1),
               next != highlight {
                highlight = next
                scrollRevision &+= 1
            }
        case 36, 76:
            if !event.isARepeat, let highlight, rows.contains(highlight) { pick(highlight) }
        default: return false
        }
        return true
    }

    /// Set when a row is picked so the resulting text change does not reopen the list.
    var justPicked = false
}

/// Free text that suggests existing options as you type: picking reuses one, typing a new
/// value offers to create it. The list opens on focus, so no click is needed.
struct PluginComboField: View {
    let title: String
    let prompt: String
    @Binding var text: String
    let options: [String]
    let focus: FocusState<String?>.Binding
    let index: String
    let showsLabel: Bool
    var category = false
    @Environment(\.formPickerOverlay) private var overlay
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dsGlassOverride) private var glassOverride
    @State private var anchorBox = ChatBubbleAnchorBox()
    @State private var suggestions = PluginComboSuggestions()

    private var pickerID: String { "plugin-combo-" + index }
    private var isOpen: Bool { overlay?.isOpen(pickerID) == true }

    var body: some View {
        let showTag = category && focus.wrappedValue != index && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        LauncherSelectGroup(title: showsLabel ? title : nil) {
            HStack(spacing: 4) {
                TextField(title, text: $text, prompt: Text(prompt).foregroundStyle(DSColor.Text.quaternary))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .focused(focus, equals: index)
                    .launcherEditorText(ink: showTag ? DSColor.Border.none : DSColor.Text.primary)
                    .dsGeometrySample("comboEditor")
                    .overlay(alignment: .leading) {
                        if showTag {
                            DSTag(title: text).truncationMode(.middle)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel(title)
                Button { toggleMenu() } label: {
                    SelectChevron(expanded: overlay?.expanded == true && isOpen)
                        .foregroundStyle(ThemeColor.kIconSubtle)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .accessibilityLabel(title)
                .accessibilityIdentifier("plugin-combo-trigger-" + index)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(DSTagFieldSurface(hasTags: showTag, variant: .launcher,
                                        focused: focus.wrappedValue == index || isOpen))
            .background(ChatBubbleAnchorReader(box: anchorBox).allowsHitTesting(false))
        }
        .contentShape(Rectangle())
        .onTapGesture { focus.wrappedValue = index }
        .onAppear {
            suggestions.options = options
            suggestions.query = text
        }
        .onChange(of: options) { _, value in
            suggestions.options = value
            if focus.wrappedValue == index { sync() }
        }
        .onChange(of: text) { _, value in
            suggestions.query = value
            guard focus.wrappedValue == index else { return }
            sync()
        }
        .onChange(of: focus.wrappedValue) { _, value in
            guard value == index else {
                if isOpen { overlay?.dismiss() }
                return
            }
            suggestions.query = text
            sync()
        }
        .onDisappear { if isOpen { overlay?.dismiss(animated: false) } }
    }

    private func toggleMenu() {
        if isOpen {
            overlay?.dismiss()
        } else {
            focus.wrappedValue = index
            sync()
        }
    }

    /// Opens the list, or refreshes the one already showing; nothing to suggest closes it.
    private func sync() {
        guard !suggestions.justPicked else {
            suggestions.justPicked = false
            return
        }
        guard let overlay else { return }
        let model = suggestions
        let rows = model.rows
        guard !rows.isEmpty, let anchor = anchorBox.view else {
            if isOpen { overlay.dismiss() }
            return
        }
        model.highlight = rows.first
        model.scrollRevision &+= 1
        let binding = $text
        let pick: (String) -> Void = { [weak overlay] picked in
            model.justPicked = model.query != picked
            binding.wrappedValue = picked
            overlay?.dismiss()
        }
        let insets = 2 * SettingsChoiceLayout.menuPadding
        let rowHeight = DSLauncherSizing.fieldOption
        overlay.showSelect(id: pickerID, scheme: scheme, glassOverride: glassOverride, anchor: anchor, height: CGFloat(rows.count) * rowHeight + insets,
                           minimum: rowHeight + insets, onKeyDown: { model.handle($0, pick: pick) }) { _ in
            AnyView(PluginComboSuggestionList(model: model, pick: pick))
        }
    }
}

private struct PluginComboSuggestionList: View {
    let model: PluginComboSuggestions
    let pick: (String) -> Void

    var body: some View {
        let rows = model.rows
        let created = model.created
        MenuScrollReader { proxy in
            SearchResultsScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element) { index, tag in
                        let create = tag == created
                        PluginComboSuggestionRow(
                            tag: tag,
                            title: create ? L10n.format("创建 %@", table: .snippets, comment: "Combo box create row", tag) : tag,
                            identifier: create ? "plugin-combo-create" : "plugin-combo-option-" + tag,
                            pick: pick, highlighted: model.highlight == tag
                        )
                        .onMenuPointerMove(index: index) { if model.highlight != tag { model.highlight = tag } }
                        .menuScrollTarget(tag)
                    }
                }
                .padding(SettingsChoiceLayout.menuPadding)
            }
            .onChange(of: model.scrollRevision, initial: true) { _, _ in
                if let tag = model.highlight { proxy.scrollTo(tag, first: rows.first, last: rows.last) }
            }
        }
    }
}

private struct PluginComboSuggestionRow: View {
    let tag: String
    let title: String
    let identifier: String
    let pick: (String) -> Void
    let highlighted: Bool

    var body: some View {
        Button { pick(tag) } label: {
            HStack(spacing: 8) {
                LauncherTagDot(tag: tag)
                Text(verbatim: title)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(DSLauncherType.fieldOption.font)
            .foregroundStyle(ThemeColor.kText)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: DSLauncherSizing.fieldOption)
            .background {
                if highlighted {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ThemeColor.kInteractionHover)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .background(ChatFormControlMarker(id: identifier).allowsHitTesting(false))
        .accessibilityIdentifier(identifier)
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
    @State private var formatting = SnippetTextStyle()
    @Environment(\.colorScheme) private var scheme

    private var tokenButton: some View {
        LauncherEditorTokenButton(tokens: tokens, searchPlaceholder: L10n.text("搜索占位符或片段…", table: .snippets),
                                  focused: $focused, editor: { editor })
    }

    private var formattingControls: some View {
        HStack(spacing: 2) {
            formatButton(.bold, icon: "bold", active: formatting.bold)
            formatButton(.italic, icon: "italic", active: formatting.italic)
            formatButton(.underline, icon: "underline", active: formatting.underline)
            formatButton(.strikethrough, icon: "strikethrough", active: formatting.strikethrough)
            formatButton(.link, icon: "link", active: formatting.link != nil)
            Rectangle()
                .fill(ThemeColor.kBorder)
                .frame(width: 1, height: 14)
                .padding(.horizontal, 4)
                .accessibilityHidden(true)
            formatButton(.clear, icon: "format.clear")
        }
    }

    private func formatButton(_ action: SnippetFormatAction, icon: String, active: Bool = false) -> some View {
        LauncherEditorToolbarButton(
            title: action.title,
            shortcut: action.shortcut.label,
            icon: icon,
            isActive: active,
            action: { performFormat(action) }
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
        LauncherMultilineEditor(
            text: $text, isFocused: $focused, label: label, toolbar: toolbar,
            richText: styleRuns != nil, styleRuns: styleRuns,
            onStyleStateChange: { formatting = $0 }
        ) { view in
            editor = view
            attach(view)
        }
    }
}

private struct LauncherPluginPathInput: View {
    let title: String
    @Binding var text: String
    let mode: PathInputMode
    let focus: FocusState<String?>.Binding
    let index: String
    let browse: (() -> Void)?
    @State private var choosing = false
    @State private var anchor = AppDialogWeakViewBox()

    var body: some View {
        let action = mode.isFile ? L10n.text("选择文件…") : L10n.text("选择文件夹…")
        DSLauncherPathField(title: title, text: $text, focus: focus, index: index,
                            actionTitle: action, browse: browse ?? choose)
            .background(AppDialogViewReader(box: anchor).allowsHitTesting(false))
    }

    private func choose() {
        guard !choosing, let window = anchor.view?.window else { return }
        choosing = true
        let path = text
        Task {
            defer { choosing = false }
            let selection: URL?
            if let panel = window as? LauncherPanel {
                selection = await panel.selectPath { await mode.choose(path, in: panel) }
            } else {
                selection = await mode.choose(path, in: window)
            }
            if let selection { text = selection.path }
            focus.wrappedValue = index
        }
    }
}

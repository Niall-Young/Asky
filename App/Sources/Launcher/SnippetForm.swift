import AppKit
import Carbon.HIToolbox
import Contracts
import SwiftUI
import Theme

@MainActor @Observable
final class SnippetForm {
    var draft: Snippet
    let original: Snippet?
    let direct: Bool
    let arguments: [SnippetArgument]
    var values: [String: String] = [:]
    var error: String?
    private let completion: (([String: String]) -> Void)?
    @ObservationIgnored weak var editor: NSTextView?
    var isPrompt: Bool { completion != nil }
    var focusIndex = 0

    init(draft: Snippet, original: Snippet?, direct: Bool) {
        self.draft = draft
        self.original = original
        self.direct = direct
        arguments = []
        completion = nil
    }

    init(name: String, arguments: [SnippetArgument], direct: Bool, completion: @escaping ([String: String]) -> Void) {
        draft = Snippet(name: name, content: "")
        self.direct = direct
        self.arguments = arguments
        self.completion = completion
        original = nil
        for field in arguments { values[field.name] = field.options.first ?? "" }
    }

    func handle(_ event: NSEvent, model: LauncherModel) -> Bool {
        guard event.type == .keyDown, (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch Int(event.keyCode) {
        case kVK_Escape:
            model.closeSnippetForm()
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard modifiers == .command || (modifiers.isEmpty && isPrompt) else { return false }
            if !event.isARepeat { submit(model) }
        case kVK_Tab:
            if modifiers == .option, !isPrompt { insert("\t"); return true }
            guard modifiers.isEmpty || modifiers == .shift else { return false }
            let count = isPrompt ? arguments.count : 3
            focusIndex = (focusIndex + (modifiers == .shift ? -1 : 1) + count) % count
        case kVK_UpArrow, kVK_DownArrow:
            guard isPrompt, modifiers.isEmpty, arguments.indices.contains(focusIndex) else { return false }
            let field = arguments[focusIndex]
            guard !field.options.isEmpty else { return false }
            let index = field.options.firstIndex(of: values[field.name] ?? "") ?? 0
            let delta = Int(event.keyCode) == kVK_UpArrow ? -1 : 1
            values[field.name] = field.options[min(field.options.count - 1, max(0, index + delta))]
        default: return false
        }
        return true
    }

    func insert(_ token: String) {
        guard let editor else { return }
        focusIndex = 0
        editor.window?.makeFirstResponder(editor)
        editor.insertText(token, replacementRange: editor.selectedRange())
    }

    func submit(_ model: LauncherModel) {
        guard model.snippetForm === self, model.app.systemPlugins.active(.snippets) else { return }
        if let completion {
            if let index = arguments.firstIndex(where: { values[$0.name, default: ""].isEmpty }) {
                focusIndex = index
                error = L10n.text("请填写参数", table: .snippets)
                return
            }
            model.closeSnippetForm()
            completion(values)
            return
        }
        var snippet = draft
        snippet.name = snippet.name.trimmingCharacters(in: .whitespacesAndNewlines)
        snippet.keyword = snippet.normalizedKeyword
        guard !snippet.name.isEmpty else { error = L10n.text("请输入片段名称", table: .snippets); focusIndex = 1; return }
        guard !snippet.content.isEmpty else { error = L10n.text("请输入片段内容", table: .snippets); focusIndex = 0; return }
        if let problem = model.app.snippetKeywordProblem(snippet.keyword, excludingSnippetID: original?.id) {
            error = problem
            focusIndex = 2
            return
        }
        if let original, !model.app.snippets.contains(original) {
            error = L10n.text("片段已更改，请重新打开", table: .snippets)
            return
        }
        model.app.upsertSnippet(snippet)
        model.closeSnippetForm()
        let message = L10n.text(original == nil ? "已创建文本片段" : "已保存文本片段", table: .snippets)
        if direct { WindowRoomHUD.shared.show(message, kind: .success) }
        else {
            model.refreshSnippets(select: snippet.id)
            model.showToast(message, kind: .success)
        }
    }
}

struct SnippetFormView: View {
    let model: LauncherModel
    @Bindable var form: SnippetForm
    @FocusState private var field: Int?
    @State private var cachedLibrary: [Snippet] = []
    @State private var hasLoadedLibrary = false
    private var librarySnapshot: [Snippet] {
        hasLoadedLibrary ? cachedLibrary : model.app.snippets
    }
    private var title: String {
        form.isPrompt ? form.draft.name : L10n.text(form.original == nil ? "新建片段" : "编辑片段", table: .snippets)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                LauncherFunctionIcon(kind: !form.isPrompt && form.original == nil ? .snippetCreate : .snippets)
                Text(title).font(.system(size: 16, weight: .medium)).lineLimit(1)
                Spacer()
            }.padding(.horizontal, GlassWindowLayout.contentInset).frame(height: LauncherLayout.secondaryHeaderHeight)
            .contentShape(Rectangle())
            .zIndex(1)
            if form.isPrompt { arguments } else { editor }
            HStack {
                Button { model.closeSnippetForm() } label: {
                    LauncherActionLabel(title: "取消", shortcut: "Esc", tableName: "Localizable")
                }
                Spacer()
                if let error = form.error {
                    Text(error).font(.system(size: 12)).foregroundStyle(ThemeColor.kTextNegative).lineLimit(2)
                }
                Button { form.submit(model) } label: {
                    LauncherActionLabel(title: form.isPrompt ? "确定" : "保存", shortcut: form.isPrompt ? "↵" : "⌘ ↵", tableName: "Localizable")
                }
            }
            .buttonStyle(LauncherActionButtonStyle())
            .padding([.horizontal, .bottom], GlassWindowLayout.edgeInset)
        }
        .onAppear {
            cachedLibrary = model.app.snippets
            hasLoadedLibrary = true
        }
        .onChange(of: field) { _, next in if let next { form.focusIndex = next } }
        .onChange(of: form.focusIndex, initial: true) { _, index in
            if !form.isPrompt && index == 0 {
                field = nil
                if let editor = form.editor { editor.window?.makeFirstResponder(editor) }
            } else { field = index }
        }
    }

    private var arguments: some View {
        ScrollViewReader { proxy in
            LauncherScrollView(headerHeight: LauncherLayout.secondaryHeaderHeight) {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(form.arguments.enumerated()), id: \.element.name) { index, arg in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(arg.name).font(.system(size: 13, weight: .medium))
                                .launcherSearchBlur(headerHeight: LauncherLayout.secondaryHeaderHeight)
                            if arg.options.isEmpty {
                                TextField("", text: Binding(get: { form.values[arg.name] ?? "" }, set: { form.values[arg.name] = $0 }))
                                    .textFieldStyle(.roundedBorder).focused($field, equals: index)
                                    .accessibilityLabel(arg.name)
                                    .launcherSearchBlur(headerHeight: LauncherLayout.secondaryHeaderHeight)
                            } else {
                                ForEach(Array(arg.options.enumerated()), id: \.offset) { _, option in
                                    choice(option, for: arg, at: index)
                                        .launcherSearchBlur(headerHeight: LauncherLayout.secondaryHeaderHeight)
                                }
                            }
                        }.id(index)
                    }
                }.padding(GlassWindowLayout.contentInset)
            }
            .onChange(of: form.focusIndex) { _, index in proxy.scrollTo(index, anchor: .center) }
        }
    }

    private func choice(_ option: String, for arg: SnippetArgument, at index: Int) -> some View {
        let selected = form.values[arg.name] == option
        return HStack {
            Text(option)
            Spacer()
            if form.values[arg.name] == option { Image(mingCute: "checkmark", size: 14) }
        }
        .padding(.horizontal, 10).frame(height: 32)
        .background(selected ? AnyShapeStyle(ThemeColor.kBackgroundSelected) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture { field = nil; form.focusIndex = index; form.values[arg.name] = option }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            form.values[arg.name] = option
            form.submit(model)
        })
        .accessibilityAddTraits(.isButton)
    }

    private var editor: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L10n.text("片段内容", table: .snippets))
                    Spacer()
                    placeholderMenu
                }
                SnippetBodyEditor(form: form)
                    .padding(8)
                    .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 10))
                if form.original != nil, !form.draft.content.isEmpty {
                    Text(L10n.text("展开预览", table: .snippets)).foregroundStyle(ThemeColor.kTextSubtle)
                    ScrollView {
                        Text(preview).font(.system(size: 13)).foregroundStyle(ThemeColor.kTextSubtle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: 62)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle().fill(ThemeColor.kBorder).frame(width: 1)
            VStack(alignment: .leading, spacing: 24) {
                detailField("名称", prompt: "例如：邮件签名", text: $form.draft.name, index: 1)
                detailField("关键词", prompt: "可选，例如 ;sig 或 //date", text: $form.draft.keyword, index: 2)
                Toggle(L10n.text("启用此片段", table: .snippets), isOn: $form.draft.enabled)
                    .toggleStyle(SettingsSwitchToggleStyle(usesBrandTint: false))
            }
            .frame(width: 210)
        }
        .font(.system(size: 13)).padding(GlassWindowLayout.contentInset)
    }

    private func detailField(_ label: String, prompt: String, text: Binding<String>, index: Int) -> some View {
        let title = L10n.text(label)
        return VStack(alignment: .leading, spacing: 8) {
            Text(title)
            TextField(L10n.text(prompt, table: .snippets), text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($field, equals: index)
                .accessibilityLabel(title)
                .frame(height: 32)
            Rectangle().fill(ThemeColor.kBorder).frame(height: 1)
        }
        .contentShape(Rectangle())
        .onTapGesture { field = index }
    }

    private var preview: String {
        let library = librarySnapshot
        let context = model.app.snippetContext(form.draft, library: library, target: model.snippetPasteTarget)
        return SnippetRenderer.render(form.draft, allSnippets: library, context: context).text
    }

    private var placeholderMenu: some View {
        var options = Self.tokens.map { ($0.token, L10n.text($0.label, table: .snippets)) }
        var keywords = Dictionary(uniqueKeysWithValues: Self.tokens.map { ($0.token, $0.token) })
        for snippet in librarySnapshot where snippet.enabled && snippet.id != form.draft.id {
            let token = "{snippet:\(snippet.name)}"
            options.append((token, snippet.name))
            keywords[token] = "\(token) \(snippet.normalizedKeyword) \(L10n.text("文本片段"))"
        }
        return SettingsChoice(
            actionTitle: L10n.text("插入占位符", table: .snippets),
            options: options,
            searchPlaceholder: L10n.text("搜索占位符或片段…", table: .snippets),
            searchKeywords: keywords,
            onSelect: form.insert,
            onDismiss: restoreEditorFocus
        )
        .fixedSize()
        .frame(height: 18)
    }

    private func restoreEditorFocus() {
        guard model.snippetForm === form, let editor = form.editor, let window = editor.window,
              window.isKeyWindow else { return }
        if form.focusIndex == 0 { window.makeFirstResponder(editor) }
        else { field = form.focusIndex }
    }

    private static let tokens: [(token: String, label: String)] = [
        ("{selection}", "选中文字"),
        ("{clipboard}", "剪贴板"),
        ("{clipboard offset=1}", "上一条剪贴板记录"),
        ("{cursor}", "光标位置"),
        ("{date}", "日期"),
        ("{time}", "时间"),
        ("{datetime}", "日期和时间"),
        ("{day}", "星期"),
        ("{date offset=\"+1d\"}", "明天"),
        ("{date:yyyy-MM-dd}", "日期格式"),
        ("{uuid}", "唯一标识符"),
        ("{argument}", "参数"),
        ("{argument name=\"Name\"}", "命名参数"),
        ("{argument name=\"Choice\" options=\"A, B\"}", "选项参数"),
        ("{argument default=\"Hi\"}", "默认值参数"),
        ("{clipboard | trim}", "剪贴板去除首尾空格"),
        ("{selection | uppercase}", "选中文字转大写"),
        ("{selection | lowercase}", "选中文字转小写"),
        ("{selection | percent-encode}", "选中文字 URL 编码"),
        ("{selection | json-stringify}", "选中文字 JSON 转义"),
    ]
}

private final class SnippetBodyTextView: NSTextView {
    override func cursorUpdate(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        super.mouseMoved(with: event)
    }
}

private struct SnippetBodyEditor: NSViewRepresentable {
    let form: SnippetForm

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = SnippetBodyTextView.scrollableTextView()
        let text = scroll.documentView as! SnippetBodyTextView
        scroll.drawsBackground = false
        text.drawsBackground = false
        text.isRichText = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.font = .systemFont(ofSize: 14)
        text.string = form.draft.content
        text.delegate = context.coordinator
        text.setAccessibilityLabel(L10n.text("片段内容", table: .snippets))
        form.editor = text
        DispatchQueue.main.async { [weak text] in
            if let text, form.focusIndex == 0 { text.window?.makeFirstResponder(text) }
        }
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(form) }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        let form: SnippetForm
        init(_ form: SnippetForm) { self.form = form }
        func textDidBeginEditing(_ notification: Notification) { form.focusIndex = 0 }
        func textDidChange(_ notification: Notification) {
            if let text = notification.object as? NSTextView { form.draft.content = text.string }
        }
    }
}

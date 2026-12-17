import AppKit
import Carbon.HIToolbox
import Contracts
import SwiftUI
import Theme
import ToolService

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
    var focusOrder = ["content", "name", "keyword"]
    private func locate(_ id: String) { focusIndex = focusOrder.firstIndex(of: id) ?? 0 }

    func binding(_ field: PluginPage.Field) -> Binding<String> {
        let id = field.id
        return Binding(get: {
            if self.isPrompt { return self.values[id] ?? "" }
            switch id {
            case "content": return self.draft.content
            case "name": return self.draft.name
            case "keyword": return self.draft.keyword
            case "enabled": return String(self.draft.enabled)
            default: return self.draft.attributes?[id] ?? field.defaultValue
            }
        }, set: { value in
            self.error = nil
            if self.isPrompt { self.values[id] = value; return }
            switch id {
            case "content": self.draft.content = value
            case "name": self.draft.name = value
            case "keyword": self.draft.keyword = value
            case "enabled": self.draft.enabled = value == "true"
            default:
                var attributes = self.draft.attributes ?? [:]
                attributes[id] = value
                self.draft.attributes = attributes
            }
        })
    }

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

    func navigate(key: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        switch key {
        case kVK_Tab:
            if modifiers == .option, !isPrompt { insert("\t"); return true }
            guard modifiers.isEmpty || modifiers == .shift else { return false }
            let count = isPrompt ? arguments.count : focusOrder.count
            focusIndex = (focusIndex + (modifiers == .shift ? -1 : 1) + count) % count
        case kVK_UpArrow, kVK_DownArrow:
            guard isPrompt, modifiers.isEmpty, arguments.indices.contains(focusIndex) else { return false }
            let field = arguments[focusIndex]
            guard !field.options.isEmpty else { return false }
            let index = field.options.firstIndex(of: values[field.name] ?? "") ?? 0
            let delta = key == kVK_UpArrow ? -1 : 1
            values[field.name] = field.options[min(field.options.count - 1, max(0, index + delta))]
        default: return false
        }
        return true
    }

    func insert(_ token: String) {
        guard let editor else { return }
        locate("content")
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
            model.closeForm()
            completion(values)
            return
        }
        var snippet = draft
        snippet.name = snippet.name.trimmingCharacters(in: .whitespacesAndNewlines)
        snippet.keyword = snippet.normalizedKeyword
        guard !snippet.name.isEmpty else { error = L10n.text("请输入片段名称", table: .snippets); locate("name"); return }
        guard !snippet.content.isEmpty else { error = L10n.text("请输入片段内容", table: .snippets); locate("content"); return }
        if let problem = model.app.snippetKeywordProblem(snippet.keyword, excludingSnippetID: original?.id) {
            error = problem
            locate("keyword")
            return
        }
        for field in (model.app.systemPlugins.snippets?.interface?.form ?? []).flatMap(\.inputs)
            where field.id.hasPrefix("extra.") && model.app.showsSnippetField(field.visibleWhen) {
            let value = binding(field).wrappedValue
            if (field.required == true && value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                || (field.type == "number" && !value.isEmpty && Double(value) == nil) {
                error = field.label
                locate(field.id)
                return
            }
            if !value.isEmpty {
                var attributes = snippet.attributes ?? [:]
                attributes[field.id] = value
                snippet.attributes = attributes
            }
        }
        if let original, !model.app.snippets.contains(original) {
            error = L10n.text("片段已更改，请重新打开", table: .snippets)
            return
        }
        model.app.upsertSnippet(snippet)
        model.closeForm()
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
    typealias Field = PluginPage.Field
    @State private var cachedLibrary: [Snippet] = []
    @State private var hasLoadedLibrary = false
    private var librarySnapshot: [Snippet] {
        hasLoadedLibrary ? cachedLibrary : model.app.snippets
    }
    private var title: String {
        form.isPrompt ? form.draft.name : L10n.text(form.original == nil ? "新建片段" : "编辑片段", table: .snippets)
    }

    var body: some View {
        LauncherFormLayout(
            icon: !form.isPrompt && form.original == nil ? .snippetCreate : .snippets,
            title: title, isPrompt: form.isPrompt, error: form.error,
            askAIShortcut: form.isPrompt ? nil : model.actionPreferences.shortcut(.askAI).label,
            askAI: form.isPrompt ? nil : { model.askAIFromSnippetForm(form) },
            cancel: model.closeForm, submit: { form.submit(model) }
        ) {
            let fields = nodes
            let order = fields.flatMap(\.inputs).filter { $0.type != "toggle" }.map(\.id)
            PluginFields(nodes: fields, focused: Binding(get: {
                order.indices.contains(form.focusIndex) ? order[form.focusIndex] : nil
            }, set: { id in
                if let id, let index = order.firstIndex(of: id) { form.focusIndex = index }
            }), binding: form.binding, tokens: form.isPrompt ? [] : insertionTokens,
                         attachEditor: { form.editor = $0 }, submit: { form.submit(model) })
                .onChange(of: order, initial: true) { _, ids in
                    if !ids.isEmpty { form.focusOrder = ids }
                }
        }
        .onAppear {
            cachedLibrary = model.app.snippets
            hasLoadedLibrary = true
        }
    }

    private var layout: SystemPlugin.SnippetInterface? { model.app.systemPlugins.snippets?.interface }

    /// The same native form renderer accepts the old catalog, v4 trees and dynamic prompt fields.
    var nodes: [Field] {
        if form.isPrompt {
            return form.arguments.map {
                Field($0.name, $0.options.isEmpty ? "text" : (layout?.promptStyle == "select" ? "select" : "choices"),
                      $0.name, options: $0.options)
            }
        }
        func resolve(_ field: Field) -> Field {
            var result = field
            result.label = ["name","keyword"].contains(field.id) ? L10n.text(field.label) : L10n.text(field.label, table: .snippets)
            result.prompt = field.prompt.map { L10n.text($0, table: .snippets) }
            result.children = field.children?.filter { model.app.showsSnippetField($0.visibleWhen) }.map(resolve)
            if field.type == "preview" {
                let show = layout?.preview != false && form.original != nil && !form.draft.content.isEmpty
                result.text = show ? preview : nil
            }
            return result
        }
        if let fields = layout?.form { return fields.filter { model.app.showsSnippetField($0.visibleWhen) }.map(resolve) }
        let properties: [Field] = (layout?.editor ?? [.name, .keyword, .enabled]).map {
            switch $0 {
            case .name: Field("name", "text", "名称", prompt: "例如：邮件签名")
            case .keyword: Field("keyword", "text", "关键词", prompt: "可选，例如 ;sig 或 //date")
            case .enabled: Field("enabled", "toggle", "启用此片段")
            }
        }
        return [resolve(Field("layout", "columns", "", children: [
            Field("main", "group", "", children: [
                Field("content", "editor", "片段内容"), Field("preview", "preview", "展开预览")
            ]), Field("properties", "group", "", children: properties)
        ]))]
    }

    private var preview: String {
        let library = librarySnapshot
        let context = model.app.snippetContext(form.draft, library: library, target: model.snippetPasteTarget)
        return SnippetRenderer.render(form.draft, allSnippets: library, context: context).text
    }

    private var insertionTokens: [PluginFields.Token] {
        let tokens = layout?.placeholders.map { (token: $0.token, label: $0.label) } ?? Self.tokens
        var result = tokens.map { PluginFields.Token(text: $0.token, title: L10n.text($0.label, table: .snippets), keywords: $0.token) }
        for snippet in librarySnapshot where snippet.enabled && snippet.id != form.draft.id {
            let token = "{snippet:\(snippet.name)}"
            result.append(.init(text: token, title: snippet.name,
                keywords: "\(token) \(snippet.normalizedKeyword) \(L10n.text("文本片段"))"))
        }
        return result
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

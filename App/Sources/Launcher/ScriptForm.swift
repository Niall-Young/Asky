import AppKit
import Carbon.HIToolbox
import LocalStore
import SwiftUI
import Theme
import ToolService

extension ScriptCommand.OutputMode {
    var displayName: String {
        switch self {
        case .silentToast: L10n.text("静默轻提示")
        case .previewPanel: L10n.text("输出面板")
        case .silent: L10n.text("静默")
        case .clipboard: L10n.text("复制到剪贴板")
        }
    }
}

@MainActor @Observable
final class ScriptForm {
    enum Field: Hashable { case source, name, interpreter, output, alias, hint, directory, argument }

    let direct: Bool
    let original: ScriptCommand?
    private let originalAlias: String
    var draft: ScriptCommand
    var alias: String
    var argument = ""
    var focus = Field.source
    var error: String?
    private(set) var output: String?
    private(set) var failed = false
    private var testTask: Task<Void, Never>?
    var testing: Bool { testTask != nil }
    @ObservationIgnored var pickDirectory: @MainActor (NSWindow, URL) async -> URL? = { window, initial in
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = initial
        return await panel.beginSheetModal(for: window) == .OK ? panel.url : nil
    }

    func chooseDirectory(in window: LauncherPanel) async {
        let path = draft.workingDirectory ?? ""
        let result = await window.selectPath {
            let initial = await Task.detached(priority: .userInitiated) {
                let expanded = (path as NSString).expandingTildeInPath
                var directory: ObjCBool = false
                guard expanded.hasPrefix("/"), FileManager.default.fileExists(atPath: expanded, isDirectory: &directory),
                      directory.boolValue else { return FileManager.default.homeDirectoryForCurrentUser }
                return URL(fileURLWithPath: expanded, isDirectory: true)
            }.value
            return await pickDirectory(window, initial)
        }
        if let result { draft.workingDirectory = (result.path as NSString).abbreviatingWithTildeInPath }
        focus = .directory
    }

    @ObservationIgnored weak var editor: NSTextView?

    init(app: AppModel, editing item: ScriptCommand? = nil, direct: Bool) {
        original = item
        self.direct = direct
        draft = item ?? ScriptCommand()
        let alias = item.flatMap { app.preferences.scriptAlias(for: $0.id.uuidString) } ?? ""
        self.alias = alias
        originalAlias = alias
    }

    static func interpreterName(_ line: String) -> String {
        var words = line.split(whereSeparator: \.isWhitespace)[...]
        if words.first == "/usr/bin/env" {
            words = words.dropFirst().drop { $0.hasPrefix("-") || $0.contains("=") }
        }
        guard let tool = words.first?.split(separator: "/").last else { return line }
        switch tool {
        case "zsh", "bash", "sh": return "Shell (\(tool))"
        case "python3": return "Python 3"
        case "osascript" where !words.contains("-l"): return "AppleScript"
        case "node": return "Node.js"
        default: return String(tool)
        }
    }

    func navigate(key: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard key == kVK_Tab else { return false }
        if modifiers == .option, focus == .source, let editor {
            editor.insertText("\t", replacementRange: editor.selectedRange())
            return true
        }
        guard modifiers.isEmpty || modifiers == .shift else { return false }
        var fields: [Field] = [.source, .name]
        if !draft.script.hasPrefix("#!") { fields.append(.interpreter) }
        fields += [.output, .alias, .hint, .directory]
        if draft.requiresArgument { fields.append(.argument) }
        let index = fields.firstIndex(of: focus) ?? 0
        focus = fields[(index + (modifiers == .shift ? -1 : 1) + fields.count) % fields.count]
        return true
    }

    func test() {
        guard !testing, draft.isValid else { return }
        var sample = draft
        sample.isEnabled = true
        let input = sample.requiresArgument ? argument : nil
        output = nil
        failed = false
        testTask = Task { [weak self] in
            do {
                let result = try await ScriptCommandRunner.run(sample, argument: input)
                guard let self, !Task.isCancelled else { return }
                failed = result.exitCode != 0
                let status = failed ? L10n.format("脚本退出码 %d", Int(result.exitCode)) : L10n.format("已执行：%@", sample.title)
                output = result.text.isEmpty ? status : (failed ? status + "\n" : "") + result.text
            } catch {
                guard let self, !Task.isCancelled else { return }
                failed = true
                output = error.localizedDescription
            }
            self?.testTask = nil
        }
    }

    func cancelTest() {
        testTask?.cancel()
        testTask = nil
    }

    func submit(_ model: LauncherModel) {
        guard case .script(let current) = model.activeForm, current === self, draft.isValid else { return }
        let app = model.app
        let id = draft.id.uuidString
        let alias = self.alias.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = app.commandCoordinator.validateKeyword(alias, for: .script(id)) {
            error = problem
            focus = .alias
            return
        }
        var item = draft
        item.title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        item.updatedAt = Date()
        do {
            guard try app.scriptStore.command(id: item.id) == original,
                  (app.preferences.scriptAlias(for: id) ?? "") == originalAlias else {
                error = L10n.text("脚本已更改，请重新打开")
                return
            }
            try app.scriptStore.upsert(item)
            _ = try app.commandCoordinator.saveAlias(alias, for: .script(id)).get()
            app.reloadScriptCommands()
        } catch {
            self.error = error.localizedDescription
            return
        }
        model.closeForm()
        // A history row refers to the original run. Saving the script must keep that row selected.
        guard !direct, model.filter != .scriptHistory else { return }
        if model.scriptScope?.id == item.id {
            if item.requiresArgument { model.scriptScope = item }
            else { model.leaveCommand() }
        }
        model.update()
        if model.filter == .scriptSearch, let index = model.results.firstIndex(where: { $0.target.identifier == id }) {
            model.selection = index
        }
    }
}

struct ScriptFormView: View {
    let model: LauncherModel
    @Bindable var form: ScriptForm
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var directoryAnchor = AppDialogWeakViewBox()
    @FocusState private var focus: ScriptForm.Field?

    var body: some View {
        LauncherFormLayout(canSubmit: form.draft.isValid, error: form.error,
                           cancel: model.closeForm, submit: { form.submit(model) }) {
            ScrollViewReader { proxy in
                LauncherEditorColumns {
                    Text(L10n.text("脚本代码"))
                        .frame(minHeight: 18)
                        .accessibilityIdentifier("script-code-title")
                    LauncherMultilineEditor(text: $form.draft.script, isFocused: Binding(
                        get: { form.focus == .source }, set: { if $0 { form.focus = .source } }
                    ), label: L10n.text("脚本代码"), monospaced: true, onAttach: { form.editor = $0 })
                } details: {
                    details
                }
                .onChange(of: form.focus) { _, field in
                    if field != .source { proxy.scrollTo(field, anchor: .center) }
                }
                .onChange(of: form.output, initial: true) { _, output in
                    guard output != nil else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                        proxy.scrollTo(LauncherEditorAnchor.end, anchor: .bottom)
                    }
                }
            }
        }
        .onChange(of: form.focus, initial: true) { _, field in
            if ![.source, .interpreter, .output].contains(field) { focus = field }
        }
        .onChange(of: focus) { _, field in if let field { form.focus = field } }
        .onChange(of: form.alias) { form.error = nil }
        .onDisappear { form.cancelTest() }
    }

    private func chooseDirectory() {
        guard let window = directoryAnchor.view?.window as? LauncherPanel, !window.selectingPath else { return }
        Task {
            await form.chooseDirectory(in: window)
            if case .script(let current) = model.activeForm, current === form { focus = .directory }
        }
    }

    private var directoryButton: some View {
        Button(action: chooseDirectory) {
            LauncherEditorAccessoryLabel {
                Image(mingCute: "folder.open", size: 16).foregroundStyle(ThemeColor.kIconSubtle)
            }
        }
        .buttonStyle(.pressScale)
        .background(FormButtonAnchor(action: chooseDirectory))
        .accessibilityIdentifier("script-choose-directory")
        .accessibilityLabel(L10n.text("选择文件夹…"))
        .help(L10n.text("选择文件夹…"))
    }

    private var testButton: some View {
        Button(action: form.test) {
            Text(form.testing ? L10n.text("试运行中") : L10n.text("试运行"))
                .foregroundStyle(ThemeColor.kText)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .settingsInputChrome(scheme: scheme, focused: false)
                .environment(\.settingsInputFill, ThemeColor.kText.color(for: scheme).opacity(0.06))
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .background(FormButtonAnchor(action: form.test))
        .disabled(!form.draft.isValid || form.testing)
        .opacity(form.draft.isValid && !form.testing ? 1 : 0.5)
        .accessibilityIdentifier("script-test")
    }

    private func optional(_ path: WritableKeyPath<ScriptCommand, String?>) -> Binding<String> {
        Binding(get: { form.draft[keyPath: path] ?? "" },
                set: { form.draft[keyPath: path] = $0.isEmpty ? nil : $0 })
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            LauncherEditorField(title: L10n.text("名称"), prompt: L10n.text("名称"),
                                text: $form.draft.title, focus: $focus, index: .name)
                .id(ScriptForm.Field.name)
            Group {
                if form.draft.script.hasPrefix("#!") {
                    LauncherSelectGroup(title: L10n.text("解释器")) {
                        Text(ScriptForm.interpreterName(form.draft.effectiveInterpreter))
                            .fileNameLineLimit(1)
                            .help(form.draft.effectiveInterpreter)
                    }
                } else {
                    LauncherSelectField(title: L10n.text("解释器"), selection: $form.draft.interpreter,
                                        options: ScriptCommand.Interpreter.allCases.map {
                                            ($0, ScriptForm.interpreterName($0.rawValue))
                                        }, onFocus: { form.focus = .interpreter })
                }
            }.id(ScriptForm.Field.interpreter)
            LauncherSelectField(title: L10n.text("输出模式"), selection: $form.draft.outputMode,
                                options: ScriptCommand.OutputMode.allCases.map { ($0, $0.displayName) },
                                onFocus: { form.focus = .output })
                .id(ScriptForm.Field.output)
            LauncherEditorField(title: L10n.text("别名"), prompt: L10n.text("别名"),
                                text: $form.alias, focus: $focus, index: .alias)
                .id(ScriptForm.Field.alias)
            LauncherEditorField(title: L10n.text("参数提示"), prompt: L10n.text("例如：输入要解析的网址"),
                                text: optional(\.argumentPlaceholder), focus: $focus, index: .hint)
                .id(ScriptForm.Field.hint)
            LauncherEditorField(title: L10n.text("工作目录"), prompt: "~",
                                text: optional(\.workingDirectory), focus: $focus, index: .directory,
                                trailingAction: AnyView(directoryButton))
                .background(AppDialogViewReader(box: directoryAnchor))
                .id(ScriptForm.Field.directory)
            if form.draft.requiresArgument {
                LauncherEditorField(title: L10n.text("试跑参数"), prompt: L10n.text("可选，仅在试跑时传入"),
                                    text: $form.argument, focus: $focus, index: .argument)
                    .id(ScriptForm.Field.argument)
            }
            testButton
            if let output = form.output {
                Text(verbatim: output)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(form.failed ? ThemeColor.kTextNegative : ThemeColor.kText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .settingsInputChrome(scheme: scheme, focused: false)
                    .accessibilityIdentifier("script-test-output")
                    .id("script-test-output")
            }
        }
        .padding(.bottom, 2)
    }
}

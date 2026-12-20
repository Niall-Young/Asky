import AppKit
import DirectActions
import SwiftUI
import Theme
import ToolService

extension Quicklink {
    static func tags(in links: [Quicklink]) -> [String] {
        Set(links.compactMap(\.tag)).sorted { $0.localizedCompare($1) == .orderedAscending }
    }
}

@MainActor @Observable
final class QuicklinkForm {
    let id: UUID
    let isNew: Bool
    let direct: Bool
    var name: String
    var template: String
    var keyword: String
    var applicationPath: String
    var iconSymbol: String?
    var tag: String
    private(set) var attemptedSave = false
    @ObservationIgnored weak var editor: NSTextView?

    init(_ item: Quicklink? = nil, direct: Bool = true) {
        self.direct = direct
        id = item?.id ?? UUID()
        isNew = item == nil
        iconSymbol = item?.iconSymbol
        tag = item?.tag ?? ""
        name = item?.name ?? ""
        template = item?.template ?? ""
        keyword = item?.normalizedKeyword ?? ""
        applicationPath = item?.normalizedApplicationPath ?? ""
    }

    convenience init(duplicating item: Quicklink) {
        self.init()
        name = L10n.format("%@ 副本", table: .commands, item.name)
        template = item.template
        applicationPath = item.normalizedApplicationPath ?? ""
        iconSymbol = item.iconSymbol
        tag = item.tag ?? ""
    }

    var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedTemplate: String {
        template.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedKeyword: String {
        keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var nameError: String? {
        trimmedName.isEmpty ? L10n.text("请输入快速链接名称", table: .commands) : nil
    }

    var templateError: String? {
        if case .failure(let error) = Quicklink.validateTemplate(trimmedTemplate) {
            return CommandCoordinator.quicklinkErrorMessage(error)
        }
        return nil
    }

    func keywordError(_ app: AppModel) -> String? {
        app.commandCoordinator.quicklinkKeywordProblem(trimmedKeyword, excludingQuicklinkID: id)
    }

    func canSave(_ app: AppModel) -> Bool {
        nameError == nil && templateError == nil && keywordError(app) == nil
    }

    var draft: Quicklink {
        Quicklink(id: id, name: trimmedName, template: trimmedTemplate, keyword: trimmedKeyword.lowercased(),
                  applicationPath: applicationPath, iconSymbol: iconSymbol, tag: tag)
    }

    func pasteClipboard(_ text: String) {
        insert(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func insert(_ text: String) {
        guard !text.isEmpty else { return }
        guard let editor else { template += text; return }
        editor.window?.makeFirstResponder(editor)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    func submit(_ model: LauncherModel) {
        let app = model.app
        guard case .quicklink(let current) = model.activeForm, current === self else { return }
        attemptedSave = true
        guard canSave(app) else { return }
        let item = draft
        if let index = app.preferences.quicklinks.firstIndex(where: { $0.id == item.id }) {
            app.preferences.quicklinks[index] = item
        } else if isNew {
            app.preferences.quicklinks.append(item)
        } else {
            model.showToast(L10n.text("快速链接已删除", table: .commands), kind: .error)
            return
        }
        if model.quicklinkScope?.id == item.id { model.quicklinkScope = item }
        model.closeForm()
        let message = L10n.text(isNew ? "已创建快速链接" : "已保存快速链接", table: .commands)
        if direct {
            WindowRoomHUD.shared.show(message, kind: .success)
        } else {
            model.update()
            if model.filter == .quickLinks, let index = model.results.firstIndex(where: { $0.target.identifier == item.id.uuidString }) {
                model.selection = index
            }
            model.showToast(message, kind: .success)
        }
    }
}

private struct QuicklinkIconPicker: View {
    let form: QuicklinkForm
    @Environment(\.formPickerOverlay) private var overlay
    @State private var anchor = ChatBubbleAnchorBox()

    private var symbol: String { QuicklinkIconCatalog.resolve(form.iconSymbol) }

    var body: some View {
        Button {
            guard let overlay, let rect = anchor.swiftUIFrameInWindow() else { return }
            overlay.toggle(id: "quicklink-icon", anchor: rect, preferredSize: CGSize(width: 246, height: 170)) {
                AnyView(QuicklinkIconGrid(form: form) { [weak overlay] in overlay?.dismiss() })
            }
        } label: {
            HStack(spacing: 8) {
                Image(mingCute: symbol, size: 16)
                Image(mingCute: "chevron.down", size: 12)
                    .foregroundStyle(ThemeColor.kIconSubtle)
                    .rotationEffect(.degrees(overlay?.isOpen("quicklink-icon") == true ? 180 : 0))
            }
            .frame(width: 44, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .background(ChatBubbleAnchorReader(box: anchor).allowsHitTesting(false))
        .accessibilityIdentifier("quicklink-icon-picker")
        .help(L10n.text("图标"))
        .accessibilityLabel(L10n.text("图标"))
    }
}

struct QuicklinkIconGrid: View {
    let form: QuicklinkForm
    let dismiss: () -> Void

    func select(_ choice: String) {
        form.iconSymbol = choice == "link" ? nil : choice
        dismiss()
    }

    var body: some View {
        let symbol = QuicklinkIconCatalog.resolve(form.iconSymbol)
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 6), count: 6), spacing: 6) {
            ForEach(QuicklinkIconCatalog.symbols, id: \.self) { choice in
                Button { select(choice) } label: {
                    Image(mingCute: choice, size: 16)
                        .frame(width: 32, height: 32)
                        .background(choice == symbol ? AnyShapeStyle(ThemeColor.kBackgroundSelected) : AnyShapeStyle(.clear),
                                    in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .glassHoverFeedback(in: RoundedRectangle(cornerRadius: 8))
                .accessibilityIdentifier("quicklink-icon-" + choice)
                .accessibilityLabel(choice)
                .accessibilityAddTraits(choice == symbol ? .isSelected : [])
            }
        }
        .foregroundStyle(ThemeColor.kText)
        .frame(width: 222)
        .padding(12)
    }
}

struct QuicklinkEditor: View {
    let model: LauncherModel
    @Bindable var form: QuicklinkForm
    @FocusState private var focus: String?
    @State private var editingTemplate = true
    @State private var touchedTemplate = false
    @State private var touchedName = false
    @Environment(\.colorScheme) private var scheme

    private var applicationDisplayName: String? {
        guard !form.applicationPath.isEmpty else { return nil }
        return URL(filePath: form.applicationPath).deletingPathExtension().lastPathComponent
    }

    var body: some View {
        LauncherFormLayout(icon: form.isNew ? .quicklinkCreate : .quickLinks,
                           title: L10n.text(form.isNew ? AppModel.quicklinkCreate.1 : "编辑快速链接"), singleColumn: false,
                           canSubmit: form.canSave(model.app), error: nil,
                           cancel: model.closeForm, submit: { form.submit(model) }) {
            LauncherEditorColumns {
                templateEditor
            } details: {
                VStack(alignment: .leading, spacing: 6) {
                    nameField
                    if touchedName || form.attemptedSave { errorLabel(form.nameError) }
                }
                applicationPicker
                VStack(alignment: .leading, spacing: 6) {
                    LauncherEditorField(title: L10n.text("关键词（可选）", table: .commands),
                                        prompt: L10n.text("不能包含空格，不区分大小写。", table: .commands),
                                        text: $form.keyword, focus: $focus, index: "keyword")
                    if let error = form.keywordError(model.app) {
                        errorLabel(error)
                    } else if model.app.commandCoordinator.isSharedQuicklinkKeyword(form.keyword, excluding: form.id) {
                        Text(L10n.text("此关键词已被使用，搜索时将显示多个结果", table: .commands))
                            .font(.system(size: 12)).foregroundStyle(ThemeColor.kTextSubtle)
                    }
                }
                PluginComboField(title: L10n.text("分类", table: .snippets),
                                 prompt: L10n.text("输入或选择标签", table: .snippets),
                                 text: $form.tag, options: Quicklink.tags(in: model.app.preferences.quicklinks),
                                 focus: $focus, index: "quicklink-tag", showsLabel: true)
            }
        }
        .onChange(of: form.name) { touchedName = true }
        .onChange(of: form.template) { touchedTemplate = true }
        .onChange(of: focus) { old, _ in
            if old == "name" { touchedName = true }
        }
        .onChange(of: editingTemplate) { if !editingTemplate { touchedTemplate = true } }
    }

    private var nameField: some View {
        let title = L10n.text("名称")
        let prompt = L10n.text("例如：Linear 搜索、项目目录", table: .commands)
        return VStack(alignment: .leading, spacing: 8) {
            Text(title).frame(minHeight: 18)
            HStack(spacing: 8) {
                TextField(title, text: $form.name, prompt: Text(prompt).foregroundStyle(ThemeColor.kTextSubtlest))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($focus, equals: "name")
                    .accessibilityLabel(title)
                Rectangle().fill(ThemeColor.kBorder).frame(width: 1, height: 18)
                QuicklinkIconPicker(form: form)
            }
            .padding(.leading, 4)
            .settingsInputSurface(scheme: scheme, focused: focus == "name", horizontalPadding: 8)
        }
    }

    @ViewBuilder private var templateEditor: some View {
        let title = L10n.text("链接或路径", table: .commands)
        Text(title).frame(minHeight: 18)
        LauncherMultilineEditor(text: $form.template, isFocused: $editingTemplate, label: title,
                                placeholder: "https://example.com/?q={query}",
                                toolbar: AnyView(toolbar), onAttach: { form.editor = $0 })
        if touchedTemplate || form.attemptedSave || !form.template.isEmpty { errorLabel(form.templateError) }
    }

    private var insertionTokens: [PluginFields.Token] {
        Quicklink.supportedPlaceholders.map { token in
            let title = switch token {
            case "{query}": L10n.text("搜索词", table: .commands)
            case "{clipboard}": L10n.text("剪贴板", table: .snippets)
            case "{date}": L10n.text("日期", table: .snippets)
            case "{time}": L10n.text("时间", table: .snippets)
            case "{datetime}": L10n.text("日期和时间", table: .snippets)
            default: token
            }
            return PluginFields.Token(text: token, title: title, keywords: token)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 4) {
            LauncherEditorToolbarButton(title: L10n.text("粘贴"), shortcut: "⌘ V",
                                        action: { form.pasteClipboard(model.clipboardTextProvider()) }) {
                Image(mingCute: "paste", size: 16)
            }
            LauncherEditorToolbarButton(title: L10n.text("选择路径…", table: .commands), shortcut: "",
                                        action: chooseLocalTarget) {
                Image(mingCute: "folder", size: 16)
            }
            Spacer(minLength: 0)
            LauncherEditorTokenButton(tokens: insertionTokens, searchPlaceholder: L10n.text("搜索…"),
                                      focused: $editingTemplate, editor: { form.editor })
        }
    }

    private var applicationPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text("打开方式", table: .commands)).frame(minHeight: 18)
            HStack(spacing: 8) {
                Button(action: chooseApplication) {
                    HStack(spacing: 8) {
                        if let applicationDisplayName {
                            AliasTargetIcon(kind: "app", target: form.applicationPath, size: 18)
                            Text(applicationDisplayName).fileNameLineLimit(1)
                        } else {
                            Text(L10n.text("默认应用…", table: .commands))
                        }
                        Spacer(minLength: 0)
                        Image(mingCute: "folder", size: 16).foregroundStyle(ThemeColor.kIconSubtle)
                    }
                    .settingsInputSurface(scheme: scheme, focused: false)
                    .contentShape(Rectangle())
                }
                .help(applicationDisplayName == nil ? L10n.text("默认应用…", table: .commands) : form.applicationPath)
                if applicationDisplayName != nil {
                    Button { form.applicationPath = "" } label: {
                        Image(mingCute: "arrow.counterclockwise", size: 16).frame(width: 24, height: 32)
                    }
                    .help(L10n.text("使用默认应用", table: .commands))
                    .accessibilityLabel(L10n.text("使用默认应用", table: .commands))
                }
            }
            .buttonStyle(.pressless)
        }
    }

    @ViewBuilder private func errorLabel(_ message: String?) -> some View {
        if let message {
            Text(message).font(.system(size: 12)).foregroundStyle(ThemeColor.kTextNegative)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func chooseLocalTarget() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            form.template = url.path
            if form.trimmedName.isEmpty { form.name = url.lastPathComponent }
        }
    }

    private func chooseApplication() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            form.applicationPath = url.path
        }
    }
}

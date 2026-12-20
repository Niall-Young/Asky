import AppKit
import DirectActions
import SwiftUI
import Theme
import ToolService

@MainActor @Observable
final class QuicklinkForm {
    let id: UUID
    let isNew: Bool
    let direct: Bool
    var name: String { didSet { nameEdited = true } }
    var template: String { didSet { templateEdited = true } }
    private(set) var nameEdited = false
    private(set) var templateEdited = false
    var keyword: String
    var applicationPath: String
    var iconSymbol: String?
    var choosingIcon = false
    private(set) var attemptedSave = false
    @ObservationIgnored weak var editor: NSTextView?

    init(_ item: Quicklink? = nil, direct: Bool = true) {
        self.direct = direct
        id = item?.id ?? UUID()
        isNew = item == nil
        name = item?.name ?? ""
        template = item?.template ?? ""
        keyword = item?.normalizedKeyword ?? ""
        applicationPath = item?.normalizedApplicationPath ?? ""
        iconSymbol = item?.iconSymbol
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
                  applicationPath: applicationPath, iconSymbol: iconSymbol)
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
        choosingIcon = false
        attemptedSave = true
        guard canSave(app) else { return }
        var item = draft
        if let index = app.preferences.quicklinks.firstIndex(where: { $0.id == item.id }) {
            item.enabled = app.preferences.quicklinks[index].enabled
            app.preferences.quicklinks[index] = item
        } else if isNew {
            app.preferences.quicklinks.append(item)
        } else {
            model.showToast(L10n.text("快速链接已删除", table: .commands), kind: .error)
            return
        }
        if model.quicklinkScope?.id == item.id { model.quicklinkScope = item }
        model.closeForm()
        if !direct { model.update() }
        model.showToast(L10n.text("已保存"), kind: .success)
    }
}

private struct QuicklinkPlaceholderChip: View {
    let token: String
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Text(verbatim: token)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity, minHeight: 24)
                .background(
                    hovered ? ThemeColor.kInteractionHover.color(for: scheme) : SolidWindowPalette.settingsButtonBackground(scheme),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(SolidWindowPalette.settingsButtonBorder(scheme), lineWidth: 1)
                )
        }
        .buttonStyle(.pressless)
        .onHover { hovered = $0 }
    }
}

struct QuicklinkEditor: View {
    let model: LauncherModel
    @Bindable var form: QuicklinkForm
    @Environment(\.colorScheme) private var scheme
    @State private var templateFocused = false
    private enum Field { case name, keyword }
    @FocusState private var focus: Field?

    private var title: String {
        form.isNew ? L10n.text(AppModel.quicklinkCreate.1) : L10n.text("编辑快速链接")
    }

    private var applicationDisplayName: String? {
        guard !form.applicationPath.isEmpty else { return nil }
        return URL(filePath: form.applicationPath).deletingPathExtension().lastPathComponent
    }

    var body: some View {
        LauncherFormLayout(icon: form.isNew ? .quicklinkCreate : .quickLinks, title: title, singleColumn: true,
                           error: nil, cancel: model.closeForm, submit: { form.submit(model) }) {
            LauncherSingleColumn(spacing: form.choosingIcon ? 11 : 22) {
                templateSection
                nameSection
                LauncherField(L10n.text("打开方式", table: .commands)) {
                    SettingsFilePicker(
                        value: applicationDisplayName,
                        helpText: form.applicationPath.isEmpty ? nil : form.applicationPath,
                        emptyButtonTitle: L10n.text("默认应用…", table: .commands),
                        changeButtonTitle: L10n.text("更换…"),
                        moreMenuItems: applicationDisplayName == nil ? [] : [
                            .action(L10n.text("使用默认应用", table: .commands), icon: "arrow.counterclockwise") {
                                form.applicationPath = ""
                            }
                        ],
                        onChoose: chooseApplication
                    ) {
                        if !form.applicationPath.isEmpty {
                            AliasTargetIcon(kind: "app", target: form.applicationPath, size: 22)
                        }
                    }
                }
                let keyword = L10n.text("关键词（可选）", table: .commands)
                VStack(spacing: 5) {
                    LauncherField(keyword) {
                        LauncherFieldInput(title: keyword, prompt: L10n.text("不能包含空格，不区分大小写。", table: .commands),
                                           text: $form.keyword, focus: $focus, index: .keyword)
                    }
                    errorRow(form.keywordError(model.app))
                }
            }
        }
    }

    private var templateSection: some View {
        let target = L10n.text("链接或路径", table: .commands)
        let choose = L10n.text("选择路径…", table: .commands)
        let paste = L10n.text("从剪贴板粘贴", table: .commands)
        return VStack(spacing: 7) {
            LauncherField(target) {
                HStack(spacing: 8) {
                    SettingsMultilineTextEditor(
                        text: $form.template, isFocused: $templateFocused,
                        placeholder: "https://example.com/?q={query}", accessibilityLabel: target,
                        scrollsContent: true, minHeight: 0,
                        onAttach: { editor in
                            form.editor = editor
                            editor.window?.makeFirstResponder(editor)
                        }
                    )
                    .frame(height: 70)
                    .settingsInputChrome(scheme: scheme, focused: templateFocused, cornerRadius: 13)
                    VStack(spacing: 6) {
                        SettingsButton("", systemImage: "doc.on.clipboard") {
                            form.pasteClipboard(model.clipboardTextProvider())
                        }
                        .help(paste).accessibilityLabel(paste)
                        SettingsButton("", systemImage: "folder", action: chooseLocalTarget)
                            .help(choose).accessibilityLabel(choose)
                    }
                }
            }
            if form.attemptedSave || form.templateEdited {
                errorRow(form.templateError)
            }
            LauncherField {
                HStack(spacing: 4) {
                    ForEach(Quicklink.supportedPlaceholders, id: \.self) { token in
                        QuicklinkPlaceholderChip(token: token) { form.insert(token) }
                    }
                }
            }
            LauncherField {
                Text(L10n.text("打开时自动填入搜索词、剪贴板内容、日期、时间或日期和时间", table: .commands))
                    .font(.system(size: 12))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var nameSection: some View {
        let name = L10n.text("名称")
        return VStack(spacing: 6) {
            LauncherField(name) {
                HStack(spacing: 8) {
                    Button { form.choosingIcon.toggle() } label: {
                        QuicklinkIcon(item: form.draft)
                            .frame(width: 34, height: 34)
                            .settingsInputChrome(scheme: scheme, focused: form.choosingIcon)
                    }
                    .buttonStyle(.pressless)
                    .accessibilityLabel(L10n.text("图标"))
                    .help(L10n.text("图标"))
                    LauncherFieldInput(title: name, prompt: L10n.text("例如：Linear 搜索、项目目录", table: .commands),
                                       text: $form.name, focus: $focus, index: .name)
                }
            }
            if form.attemptedSave || form.nameEdited { errorRow(form.nameError) }
            if form.choosingIcon {
                LauncherField(L10n.text("图标")) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
                        iconChoice(nil)
                        ForEach(WindowRoomIconCatalog.curatedSymbols, id: \.self) { symbol in
                            iconChoice(symbol)
                        }
                    }
                }
            }
        }
    }

    private func iconChoice(_ symbol: String?) -> some View {
        var item = form.draft
        item.iconSymbol = symbol
        let label = symbol ?? L10n.text("默认图标", table: .commands)
        return Button {
            form.iconSymbol = symbol
            form.choosingIcon = false
        } label: {
            QuicklinkIcon(item: item)
                .frame(width: 40, height: 34)
                .settingsInputChrome(scheme: scheme, focused: form.iconSymbol == symbol,
                                     borderWidth: form.iconSymbol == symbol ? 2 : 1)
        }
        .buttonStyle(.pressless)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(form.iconSymbol == symbol ? .isSelected : [])
    }

    @ViewBuilder private func errorRow(_ error: String?) -> some View {
        if let error {
            LauncherField {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(ThemeColor.kTextNegative)
                    .fixedSize(horizontal: false, vertical: true)
            }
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

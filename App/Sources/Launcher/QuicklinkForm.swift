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
    var name: String
    var template: String
    var keyword: String
    var applicationPath: String
    var iconSymbol: String?
    private(set) var attemptedSave = false
    @ObservationIgnored weak var editor: NSTextView?

    init(_ item: Quicklink? = nil, direct: Bool = true) {
        self.direct = direct
        id = item?.id ?? UUID()
        isNew = item == nil
        iconSymbol = item?.iconSymbol
        name = item?.name ?? ""
        template = item?.template ?? ""
        keyword = item?.normalizedKeyword ?? ""
        applicationPath = item?.normalizedApplicationPath ?? ""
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

    func insert(_ text: String) {
        guard !text.isEmpty else { return }
        guard let editor else {
            template += text
            return
        }
        editor.window?.makeFirstResponder(editor)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    func submit(_ model: LauncherModel) {
        let app = model.app
        guard case .quicklink(let current) = model.activeForm, current === self else { return }
        attemptedSave = true
        guard canSave(app) else { return }
        let normalizedKeyword = trimmedKeyword.isEmpty ? nil : trimmedKeyword.lowercased()
        let normalizedApp = applicationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = Quicklink(
            id: id,
            name: trimmedName,
            template: trimmedTemplate,
            keyword: normalizedKeyword,
            applicationPath: normalizedApp.isEmpty ? nil : normalizedApp,
            iconSymbol: iconSymbol,
            enabled: app.preferences.quicklinks.first { $0.id == id }?.enabled ?? true
        )
        if let index = app.preferences.quicklinks.firstIndex(where: { $0.id == item.id }) {
            app.preferences.quicklinks[index] = item
        } else if isNew {
            app.preferences.quicklinks.append(item)
        } else { return }
        if model.quicklinkScope?.id == item.id { model.quicklinkScope = item }
        model.closeForm()
        let message = L10n.text(isNew ? "已创建快速链接" : "已保存快速链接", table: .commands)
        if direct {
            WindowRoomHUD.shared.show(message, kind: .success)
        } else {
            model.update()
            model.showToast(message, kind: .success)
        }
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
                .background(hovered ? ThemeColor.kInteractionHover.color(for: scheme) : .clear,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .settingsInputChrome(scheme: scheme, focused: false)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .onHover { hovered = $0 }
    }
}

private struct QuicklinkIconPicker: View {
    @Bindable var form: QuicklinkForm
    @Environment(\.formPickerOverlay) private var overlay
    @Environment(\.colorScheme) private var scheme
    @State private var anchor = ChatBubbleAnchorBox()

    var body: some View {
        Button {
            guard let overlay, let rect = anchor.swiftUIFrameInWindow() else { return }
            overlay.toggle(id: "quicklink-icon", anchor: rect, preferredSize: CGSize(width: 244, height: 128)) {
                AnyView(iconGrid)
            }
        } label: {
            QuicklinkArtwork(item: Quicklink(id: form.id, name: form.name, template: form.template,
                                            applicationPath: form.applicationPath, iconSymbol: form.iconSymbol))
                .frame(width: 24, height: 24)
                .settingsInputSurface(scheme: scheme, focused: overlay?.isOpen("quicklink-icon") == true, horizontalPadding: 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .background(ChatBubbleAnchorReader(box: anchor).allowsHitTesting(false))
        .help(L10n.text("图标"))
        .accessibilityLabel(L10n.text("图标"))
    }

    private var iconGrid: some View {
        VStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 6), count: 6), spacing: 6) {
                ForEach(WindowRoomIconCatalog.curatedSymbols, id: \.self) { symbol in
                    Button {
                        form.iconSymbol = symbol
                        overlay?.dismiss()
                    } label: {
                        Image(mingCute: symbol, size: 16)
                            .frame(width: 32, height: 32)
                            .background(form.iconSymbol == symbol ? ThemeColor.kInteractionHover.color(for: scheme) : .clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(symbol)
                }
            }
            Button {
                form.iconSymbol = nil
                overlay?.dismiss()
            } label: {
                Text(L10n.text("使用自动图标", table: .commands))
                    .font(.system(size: 13))
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.pressless)
        .frame(width: 222)
        .padding(12)
    }
}

struct QuicklinkEditor: View {
    let model: LauncherModel
    @Bindable var form: QuicklinkForm
    private enum Field { case name, keyword }
    @FocusState private var focus: Field?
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
                           title: L10n.text(form.isNew ? "创建快速链接" : "编辑快速链接"), singleColumn: false,
                           canSubmit: form.canSave(model.app), error: nil,
                           cancel: model.closeForm, submit: { form.submit(model) }) {
            LauncherEditorColumns {
                templateEditor
            } details: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .bottom, spacing: 8) {
                        LauncherEditorField(title: L10n.text("名称"),
                                            prompt: L10n.text("例如：Linear 搜索、项目目录", table: .commands),
                                            text: $form.name, focus: $focus, index: .name)
                        QuicklinkIconPicker(form: form)
                    }
                    if touchedName || form.attemptedSave { errorLabel(form.nameError) }
                }
                applicationPicker
                VStack(alignment: .leading, spacing: 6) {
                    LauncherEditorField(title: L10n.text("关键词（可选）", table: .commands),
                                        prompt: L10n.text("不能包含空格，不区分大小写。", table: .commands),
                                        text: $form.keyword, focus: $focus, index: .keyword)
                    if let error = form.keywordError(model.app) {
                        errorLabel(error)
                    } else if model.app.commandCoordinator.isSharedQuicklinkKeyword(form.keyword, excluding: form.id) {
                        Text(L10n.text("此关键词已被使用，搜索时将显示多个结果", table: .commands))
                            .font(.system(size: 12)).foregroundStyle(ThemeColor.kTextSubtle)
                    }
                }
            }
        }
        .onChange(of: form.name) { touchedName = true }
        .onChange(of: form.template) { touchedTemplate = true }
        .onChange(of: focus) { old, _ in
            if old == .name { touchedName = true }
        }
        .onChange(of: editingTemplate) { if !editingTemplate { touchedTemplate = true } }
    }

    @ViewBuilder private var templateEditor: some View {
        let title = L10n.text("链接或路径", table: .commands)
        Text(title).frame(minHeight: 18)
        LauncherMultilineEditor(text: $form.template, isFocused: $editingTemplate, label: title,
                                placeholder: "https://example.com/?q={query}",
                                toolbar: AnyView(toolbar), onAttach: { form.editor = $0 })
        if touchedTemplate || form.attemptedSave || !form.template.isEmpty { errorLabel(form.templateError) }
        Text(L10n.text("占位符可插入搜索词、剪贴板内容或当前日期时间", table: .commands))
            .font(.system(size: 12)).foregroundStyle(ThemeColor.kTextSubtle)
            .fixedSize(horizontal: false, vertical: true)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
            ForEach(Quicklink.supportedPlaceholders, id: \.self) { token in
                QuicklinkPlaceholderChip(token: token) { form.insert(token) }
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 4) {
            LauncherEditorToolbarButton(title: L10n.text("粘贴"), shortcut: "⌘ V",
                                        action: { form.insert(model.clipboardTextProvider()) }) {
                Image(mingCute: "paste", size: 16)
            }
            LauncherEditorToolbarButton(title: L10n.text("选择路径…", table: .commands), shortcut: "",
                                        action: chooseLocalTarget) {
                Image(mingCute: "folder", size: 16)
            }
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

import AppKit
import DirectActions
import SwiftUI
import Theme

@MainActor @Observable
final class QuicklinkForm {
    let id: UUID
    let isNew: Bool
    let direct: Bool
    var name: String
    var template: String
    var keyword: String
    var applicationPath: String

    init(_ item: Quicklink? = nil, direct: Bool = true) {
        self.direct = direct
        id = item?.id ?? UUID()
        isNew = item == nil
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

    private var templateError: String? {
        guard !trimmedTemplate.isEmpty else { return nil }
        if case .failure(let error) = Quicklink.validateTemplate(trimmedTemplate) {
            return CommandCoordinator.quicklinkErrorMessage(error)
        }
        return nil
    }

    private func keywordError(_ app: AppModel) -> String? {
        app.commandCoordinator.quicklinkKeywordProblem(trimmedKeyword, excludingQuicklinkID: id)
    }

    func validationError(_ app: AppModel) -> String? {
        templateError ?? keywordError(app)
    }

    func canSave(_ app: AppModel) -> Bool {
        !trimmedName.isEmpty && !trimmedTemplate.isEmpty && validationError(app) == nil
    }

    func submit(_ model: LauncherModel) {
        let app = model.app
        guard case .quicklink(let current) = model.activeForm, current === self, canSave(app) else { return }
        let normalizedKeyword = trimmedKeyword.isEmpty ? nil : trimmedKeyword.lowercased()
        let normalizedApp = applicationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = Quicklink(
            id: id,
            name: trimmedName,
            template: trimmedTemplate,
            keyword: normalizedKeyword,
            applicationPath: normalizedApp.isEmpty ? nil : normalizedApp,
            enabled: app.preferences.quicklinks.first { $0.id == id }?.enabled ?? true
        )
        if let index = app.preferences.quicklinks.firstIndex(where: { $0.id == item.id }) {
            app.preferences.quicklinks[index] = item
        } else if isNew {
            app.preferences.quicklinks.append(item)
        }
        if model.quicklinkScope?.id == item.id { model.quicklinkScope = item }
        model.closeForm()
        if !direct { model.update() }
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
    private enum Field { case name, template, keyword }
    @FocusState private var focus: Field?

    private var title: String {
        form.isNew ? L10n.text("添加快速链接", table: .commands) : L10n.text("编辑快速链接")
    }

    private var applicationDisplayName: String? {
        guard !form.applicationPath.isEmpty else { return nil }
        return URL(filePath: form.applicationPath).deletingPathExtension().lastPathComponent
    }

    var body: some View {
        LauncherFormLayout(icon: .link, title: title, singleColumn: true,
                           canSubmit: form.canSave(model.app), error: form.validationError(model.app),
                           cancel: model.closeForm, submit: { form.submit(model) }) {
            LauncherSingleColumn {
                let name = L10n.text("名称")
                LauncherField(name) {
                    LauncherFieldInput(title: name, prompt: L10n.text("例如：Linear 搜索、项目目录", table: .commands),
                                       text: $form.name, focus: $focus, index: .name)
                }
                let target = L10n.text("链接或路径", table: .commands)
                VStack(spacing: 8) {
                    LauncherField(target) {
                        LauncherFieldInput(title: target, prompt: "https://example.com/?q={query}",
                                           text: $form.template, focus: $focus, index: .template)
                            .overlay(alignment: .trailing) {
                                SettingsButton("", systemImage: "folder", action: chooseLocalTarget)
                                    .help(L10n.text("选择路径…", table: .commands))
                                    .accessibilityLabel(L10n.text("选择路径…", table: .commands))
                                    .offset(x: 42)
                            }
                    }
                    LauncherField {
                        HStack(spacing: 4) {
                            ForEach(Quicklink.supportedPlaceholders, id: \.self) { token in
                                QuicklinkPlaceholderChip(token: token) {
                                    form.template += token
                                    focus = .template
                                }
                            }
                        }
                    }
                }
                let keyword = L10n.text("关键词（可选）", table: .commands)
                LauncherField(keyword) {
                    LauncherFieldInput(title: keyword, prompt: L10n.text("不能包含空格，不区分大小写。", table: .commands),
                                       text: $form.keyword, focus: $focus, index: .keyword)
                }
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
            }
        }
        .onAppear { focus = .name }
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

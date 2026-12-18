import AppKit
import DirectActions
import SwiftUI
import Theme

struct QuicklinkDraft: Identifiable {
    let id: UUID
    let isNew: Bool
    var name = ""
    var template = ""
    var keyword = ""
    var applicationPath = ""

    init() {
        id = UUID()
        isNew = true
    }

    init(_ item: Quicklink) {
        id = item.id
        isNew = false
        name = item.name
        template = item.template
        keyword = item.normalizedKeyword ?? ""
        applicationPath = item.normalizedApplicationPath ?? ""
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
                .padding(.horizontal, 8)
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
    @Bindable var app: AppModel
    @State var draft: QuicklinkDraft
    let close: () -> Void

    private var dialogTitle: String {
        draft.isNew ? L10n.text("添加快速链接", table: .commands) : L10n.text("编辑快速链接")
    }

    private var trimmedName: String {
        draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedTemplate: String {
        draft.template.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedKeyword: String {
        draft.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var templateError: String? {
        guard !trimmedTemplate.isEmpty else { return nil }
        if case .failure(let error) = Quicklink.validateTemplate(trimmedTemplate) {
            return CommandCoordinator.quicklinkErrorMessage(error)
        }
        return nil
    }

    private var keywordError: String? {
        app.commandCoordinator.quicklinkKeywordProblem(trimmedKeyword, excludingQuicklinkID: draft.id)
    }

    private var validationError: String? {
        templateError ?? keywordError
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && !trimmedTemplate.isEmpty && validationError == nil
    }

    private var applicationDisplayName: String? {
        let trimmed = draft.applicationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(filePath: trimmed).deletingPathExtension().lastPathComponent
    }

    var body: some View {
        SettingsDialogScaffold(
            title: dialogTitle,
            width: SettingsMetrics.dialogWidthStandard,
            primaryTitle: L10n.text("保存"),
            primaryDisabled: !canSave,
            primaryAction: save,
            cancelTitle: L10n.text("取消"),
            close: close
        ) {
            VStack(alignment: .leading, spacing: 10) {
                SettingsDialogCard {
                    SettingsCardRow {
                        quicklinkField(
                            L10n.text("名称"),
                            text: $draft.name,
                            prompt: L10n.text("例如：Linear 搜索、项目目录", table: .commands)
                        )
                    }
                    SettingsCardDivider()
                    SettingsCardRow {
                        VStack(alignment: .leading, spacing: 8) {
                            quicklinkField(
                                L10n.text("链接或路径", table: .commands),
                                text: $draft.template,
                                prompt: "https://example.com/?q={query}",
                                choosePath: chooseLocalTarget
                            )
                            HStack(spacing: 6) {
                                ForEach(Quicklink.supportedPlaceholders, id: \.self) { token in
                                    QuicklinkPlaceholderChip(token: token) {
                                        draft.template += token
                                    }
                                }
                            }
                        }
                    }
                    SettingsCardDivider()
                    SettingsCardRow {
                        quicklinkField(
                            L10n.text("关键词（可选）", table: .commands),
                            text: $draft.keyword,
                            prompt: L10n.text("不能包含空格，不区分大小写。", table: .commands)
                        )
                    }
                    SettingsCardDivider()
                    SettingsCardRow {
                        LabeledContent(L10n.text("打开方式", table: .commands)) {
                            SettingsFilePicker(
                                value: applicationDisplayName,
                                helpText: draft.applicationPath.isEmpty ? nil : draft.applicationPath,
                                emptyButtonTitle: L10n.text("默认应用…", table: .commands),
                                changeButtonTitle: L10n.text("更换…"),
                                moreMenuItems: applicationDisplayName == nil ? [] : [
                                    .action(L10n.text("使用默认应用", table: .commands), icon: "arrow.counterclockwise") { draft.applicationPath = "" },
                                ],
                                onChoose: chooseApplication
                            ) {
                                if !draft.applicationPath.isEmpty {
                                    AliasTargetIcon(kind: "app", target: draft.applicationPath, size: 22)
                                }
                            }
                        }
                    }
                }
                if let error = validationError {
                    Text(error)
                        .foregroundStyle(ThemeColor.kTextNegative)
                        .font(.system(size: SettingsMetrics.errorTextSize))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .labeledContentStyle(SettingsLabelStyle())
    }

    private func quicklinkField(
        _ title: String, text: Binding<String>, prompt: String, choosePath: (() -> Void)? = nil
    ) -> some View {
        let spacing: CGFloat = 8
        return HStack(spacing: spacing) {
            Text(title)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
            HStack(spacing: spacing) {
                SettingsInputField(title, text: text, prompt: Text(verbatim: prompt))
                    .onSubmit(save)
                if let choosePath {
                    SettingsButton("", systemImage: "folder", action: choosePath)
                        .help(L10n.text("选择路径…", table: .commands))
                        .accessibilityLabel(L10n.text("选择路径…", table: .commands))
                }
            }
            .frame(maxWidth: SettingsMetrics.standardInputWidth + spacing + SettingsMetrics.controlHeight)
        }
    }

    private func chooseLocalTarget() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft.template = url.path
        if trimmedName.isEmpty {
            draft.name = url.lastPathComponent
        }
    }

    private func chooseApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft.applicationPath = url.path
    }

    private func save() {
        guard canSave else { return }
        let normalizedKeyword = trimmedKeyword.isEmpty ? nil : trimmedKeyword.lowercased()
        let normalizedApp = draft.applicationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = Quicklink(
            id: draft.id,
            name: trimmedName,
            template: trimmedTemplate,
            keyword: normalizedKeyword,
            applicationPath: normalizedApp.isEmpty ? nil : normalizedApp,
            enabled: app.preferences.quicklinks.first { $0.id == draft.id }?.enabled ?? true
        )
        if let index = app.preferences.quicklinks.firstIndex(where: { $0.id == item.id }) {
            app.preferences.quicklinks[index] = item
        } else {
            app.preferences.quicklinks.append(item)
        }
        app.settingsToast.showSuccess(L10n.text("已保存"))
        close()
    }
}

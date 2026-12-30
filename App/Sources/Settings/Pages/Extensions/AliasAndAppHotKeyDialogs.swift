import AppKit
import SwiftUI
import Theme
import ToolService

struct AliasDraft: Identifiable {
    let id: UUID
    let isNew: Bool
    var alias = ""
    var kind: String
    var target = ""

    init(kind: String, target: String) {
        id = UUID()
        isNew = true
        self.kind = kind
        self.target = target
        if kind == "app", !target.isEmpty {
            self.alias = Self.displayName(kind: "app", target: target)
                .split(whereSeparator: \.isWhitespace).first.map { $0.lowercased() } ?? ""
        }
    }
    init(_ item: LauncherAlias) {
        id = item.id; isNew = false; alias = item.alias; kind = item.kind; target = item.target
    }

    static func displayName(kind: String, target: String) -> String {
        kind == "app" ? URL(filePath: target).deletingPathExtension().lastPathComponent : target
    }
}

struct AppHotKeyDraft: Identifiable {
    let id = UUID()
    let isNew: Bool
    let addingApplication: Bool
    var alias = ""
    var originalTarget: String?
    var target: String
    var shortcut: LauncherActionShortcut?

    init(target: String, shortcut: LauncherActionShortcut?) {
        self.addingApplication = target.isEmpty
        self.isNew = shortcut == nil
        self.originalTarget = shortcut == nil ? nil : target
        self.target = target
        self.shortcut = shortcut
    }
}

struct AppHotKeyEditor: View {
    @Bindable var app: AppModel
    @State var draft: AppHotKeyDraft
    let close: () -> Void

    private var dialogTitle: String {
        draft.isNew ? L10n.text("添加应用快捷键", table: .commands) : L10n.text("编辑应用快捷键", table: .commands)
    }

    private var trimmedAlias: String { draft.alias.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canSave: Bool {
        !draft.target.isEmpty && (draft.shortcut != nil || !trimmedAlias.isEmpty)
    }

    var body: some View {
        SettingsDialogScaffold(
            title: dialogTitle,
            width: SettingsMetrics.dialogWidthCompact,
            primaryTitle: L10n.text("保存"),
            primaryDisabled: !canSave,
            primaryAction: save,
            cancelTitle: L10n.text("取消"),
            close: close
        ) {
            VStack(alignment: .leading, spacing: 8) {
                SettingsDialogCard {
                    SettingsCardRow {
                        LabeledContent(L10n.text("应用")) {
                            SettingsFilePicker(
                                value: draft.target.isEmpty ? nil : AliasDraft.displayName(kind: "app", target: draft.target),
                                emptyButtonTitle: L10n.text("选择应用…", table: .commands),
                                changeButtonTitle: L10n.text("更换…"),
                                onChoose: chooseApp
                            ) {
                                if !draft.target.isEmpty {
                                    AliasTargetIcon(kind: "app", target: draft.target, size: 22)
                                }
                            }
                        }
                    }
                    if draft.addingApplication {
                        SettingsCardDivider()
                        SettingsCardRow {
                            SettingsTextField(L10n.text("别名"), text: $draft.alias,
                                              prompt: Text(verbatim: L10n.text("不能包含空格，不区分大小写。", table: .commands)))
                                .onSubmit(save)
                        }
                    }
                    SettingsCardDivider()
                    SettingsCardRow {
                        LabeledContent(L10n.text("快捷键")) {
                            HStack(spacing: 8) {
                                HotKeyRecorder(
                                    label: draft.shortcut?.label ?? "",
                                    allowsPlainKey: false,
                                    onClear: { draft.shortcut = nil },
                                    onRecordingChange: { app.onHotKeyRecordingChange?($0) }
                                ) { code, modifiers, label in
                                    let result = app.shortcutCoordinator.validateHotKey(
                                        .applicationHotKey(draft.target), code: code, modifiers: modifiers, movingFrom: draft.originalTarget
                                    )
                                    guard result == .accepted else { return result }
                                    draft.shortcut = LauncherActionShortcut(code: code, modifiers: modifiers, label: label)
                                    return .accepted
                                }
                            }
                        }
                    }
                }
            }
        }
        .labeledContentStyle(SettingsLabelStyle())
    }

    static func pickApplication(_ selected: @escaping @MainActor (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.canChooseDirectories = false
        panel.beginSettingsSelection(selected)
    }

    private func chooseApp() {
        Self.pickApplication { url in
            if draft.isNew && draft.target != url.path {
                draft.shortcut = app.preferences.applicationHotKey(forPath: url.path)
            }
            draft.target = url.path
            if draft.shortcut == nil, let existing = app.preferences.applicationHotKey(forPath: url.path) {
                draft.shortcut = existing
            }
        }
    }

    private func save() {
        guard canSave else { return }
        if !trimmedAlias.isEmpty, let problem = app.commandCoordinator.aliasProblem(trimmedAlias, excludingAliasID: draft.id) {
            app.settingsToast.showError(problem)
            return
        }
        if let shortcut = draft.shortcut, case .rejected(let message) = app.shortcutCoordinator.validateHotKey(
            .applicationHotKey(draft.target), code: shortcut.code, modifiers: shortcut.modifiers, movingFrom: draft.originalTarget
        ) {
            app.settingsToast.showError(message)
            return
        }
        var updated = app.preferences
        if let original = draft.originalTarget, original != draft.target {
            updated.setApplicationHotKey(nil, forPath: original)
        }
        if let shortcut = draft.shortcut {
            updated.setApplicationHotKey(shortcut, forPath: draft.target)
        }
        if draft.addingApplication {
            updated.addedApplicationPaths.insert(draft.target)
            if !trimmedAlias.isEmpty {
                updated.aliases.append(LauncherAlias(id: draft.id, alias: trimmedAlias, kind: "app", target: draft.target))
            }
        }
        app.preferences = updated
        close()
    }
}

struct AliasTargetIcon: View {
    let kind: String
    let target: String
    // System application icons include a transparent border around the visible 24 pt tile.
    var size: CGFloat = LauncherLayout.rowIconSize
    var body: some View {
        let path = kind == "app" ? target : "/System/Applications/Shortcuts.app"
        LauncherSystemArtwork(request: .file(path: path), fallback: .applications)
            .frame(width: size, height: size)
            .frame(width: min(size, LauncherLayout.rowIconSize), height: min(size, LauncherLayout.rowIconSize))
            .accessibilityHidden(true)
    }
}

struct AliasEditor: View {
    @Bindable var app: AppModel
    @State var draft: AliasDraft
    let close: () -> Void
    private var dialogTitle: String { L10n.text(draft.isNew ? "添加应用别名" : "编辑应用别名", table: .commands) }

    var body: some View {
        SettingsDialogScaffold(
            title: dialogTitle,
            width: SettingsMetrics.dialogWidthCompact,
            primaryTitle: L10n.text("保存"),
            primaryDisabled: !canSave,
            primaryAction: save,
            cancelTitle: L10n.text("取消"),
            close: close
        ) {
            VStack(alignment: .leading, spacing: 8) {
                SettingsDialogCard {
                    SettingsCardRow {
                        appPicker
                    }
                    SettingsCardDivider()
                    SettingsCardRow {
                        SettingsTextField(L10n.text("别名"), text: $draft.alias,
                                          prompt: Text(verbatim: L10n.text("不能包含空格，不区分大小写。", table: .commands)))
                            .onSubmit(save)
                    }
                }
            }
        }
        .labeledContentStyle(SettingsLabelStyle())
    }

    private var appPicker: some View {
        LabeledContent(L10n.text("应用")) {
            SettingsFilePicker(
                value: draft.target.isEmpty ? nil : AliasDraft.displayName(kind: "app", target: draft.target),
                emptyButtonTitle: L10n.text("选择应用…", table: .commands),
                changeButtonTitle: L10n.text("更换…"),
                onChoose: chooseApp
            ) {
                if !draft.target.isEmpty {
                    AliasTargetIcon(kind: "app", target: draft.target, size: 22)
                }
            }
        }
    }

    private var trimmedAlias: String { draft.alias.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var validationError: String? {
        app.commandCoordinator.aliasProblem(trimmedAlias, excludingAliasID: draft.id)
    }

    private var canSave: Bool { !trimmedAlias.isEmpty && !draft.target.isEmpty }

    private func chooseApp() {
        AppHotKeyEditor.pickApplication { url in
            draft.target = url.path
            if trimmedAlias.isEmpty {
                draft.alias = AliasDraft.displayName(kind: "app", target: url.path)
                    .split(whereSeparator: \.isWhitespace).first.map { $0.lowercased() } ?? ""
            }
        }
    }

    private func save() {
        guard canSave else { return }
        if let validationError { app.settingsToast.showError(validationError); return }
        let item = LauncherAlias(id: draft.id, alias: trimmedAlias, kind: draft.kind, target: draft.target)
        if let index = app.preferences.aliases.firstIndex(where: { $0.id == item.id }) {
            var updated = item
            updated.hotKey = app.preferences.aliases[index].hotKey
            app.preferences.aliases[index] = updated
        } else {
            app.preferences.aliases.append(item)
        }
        app.settingsToast.showSuccess(L10n.text("已保存"))
        close()
    }
}

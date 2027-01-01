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

private struct CatalogApplicationPicker: View {
    let path: String
    let choose: () -> Void
    var body: some View {
        DSCell(title: L10n.text("应用")) {
            if !path.isEmpty {
                AliasTargetIcon(kind: "app", target: path, size: DSSizing.cellIconSize)
                DSLabel(AliasDraft.displayName(kind: "app", target: path)).dsTextStyle(.body)
                    .fileNameLineLimit(1).help(path)
            }
            DSButton(title: path.isEmpty ? L10n.text("选择应用…", table: .commands) : L10n.text("更换…"),
                     action: choose).fixedSize()
        }
    }
}

private struct CatalogAliasInput: View {
    @Binding var alias: String
    let save: () -> Void
    var body: some View {
        DSInput(text: $alias, placeholder: L10n.text("不能包含空格，不区分大小写。", table: .commands),
                variant: .settings, submit: save)
            .dsInlineFields()
            .accessibilityLabel(L10n.text("别名"))
            .padding(.horizontal, DSSpacing.cardRowHorizontalPadding).frame(height: DSSizing.cellSingleHeight).dsRowBoundary()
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
        DSSettingsDialogTemplate(
            title: dialogTitle,
            width: SettingsMetrics.dialogWidthCompact,
            primaryTitle: L10n.text("保存"),
            primaryDisabled: !canSave,
            primaryAction: save,
            cancelTitle: L10n.text("取消"),
            close: close
        ) {
            DSFormCardBlock {
                CatalogApplicationPicker(path: draft.target, choose: chooseApp)
                if draft.addingApplication { CatalogAliasInput(alias: $draft.alias, save: save) }
                DSCell(title: L10n.text("快捷键")) {
                    LauncherCatalogRecorder(app: app, title: AliasDraft.displayName(kind: "app", target: draft.target),
                        icon: .applications, shortcut: draftShortcut)
                        .frame(width: max(DSSizing.shortcutColumn,
                            DSKeycaps.width(for: draftShortcut.label) + DSSizing.shortcutAccessory))
                }
            }
        }
    }

    private var draftShortcut: LauncherCatalogShortcut {
        LauncherCatalogShortcut(label: draft.shortcut?.label ?? "", clear: { draft.shortcut = nil }) { code, modifiers, label in
            let result = app.shortcutCoordinator.validateHotKey(
                .applicationHotKey(draft.target), code: code, modifiers: modifiers, movingFrom: draft.originalTarget
            )
            guard result == .accepted else { return result }
            draft.shortcut = LauncherActionShortcut(code: code, modifiers: modifiers, label: label)
            return .accepted
        }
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
    var size: CGFloat = LauncherIconTile.slotSize
    var body: some View {
        let path = kind == "app" ? target : "/System/Applications/Shortcuts.app"
        LauncherSystemArtwork(request: .file(path: path), fallback: .applications)
            .frame(width: size, height: size)
            .frame(width: min(size, LauncherIconTile.slotSize), height: min(size, LauncherIconTile.slotSize))
            .accessibilityHidden(true)
    }
}

struct AliasEditor: View {
    @Bindable var app: AppModel
    @State var draft: AliasDraft
    let close: () -> Void
    private var dialogTitle: String { L10n.text(draft.isNew ? "添加应用别名" : "编辑应用别名", table: .commands) }

    var body: some View {
        DSSettingsDialogTemplate(
            title: dialogTitle,
            width: SettingsMetrics.dialogWidthCompact,
            primaryTitle: L10n.text("保存"),
            primaryDisabled: !canSave,
            primaryAction: save,
            cancelTitle: L10n.text("取消"),
            close: close
        ) {
            DSFormCardBlock {
                CatalogApplicationPicker(path: draft.target, choose: chooseApp)
                CatalogAliasInput(alias: $draft.alias, save: save)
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

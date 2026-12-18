import Contracts
import SwiftUI
import ToolService

/// Indexed records are edited through the manifest. Opening an editor never runs plugin code.
@MainActor @Observable
final class PluginItemForm {
    let plugin: InstalledPlugin
    let list: PluginSettingsList
    let original: JSONValue?
    let direct: Bool
    var values: [String: JSONValue]
    var focused: String?
    var saving = false
    var error: String?

    init(plugin: InstalledPlugin, list: PluginSettingsList, original: JSONValue?, direct: Bool = true) {
        self.plugin = plugin
        self.list = list
        self.original = original
        self.direct = direct
        var draft = original?.objectValue ?? [:]
        for field in list.fields where draft[field.key] == nil {
            draft[field.key] = field.defaultValue.flatMap { field.isValid($0) ? $0 : nil }
                ?? (field.type == "enum" ? field.options?.first.map(JSONValue.string) : nil)
                ?? (field.type == "boolean" ? .bool(false) : .string(""))
        }
        values = draft
        focused = list.fields.first { field in
            field.type == "text" && (field.visibleWhen.map { draft[$0]?.boolValue == true } ?? true)
        }?.key
    }

    var nodes: [PluginPage.Field] {
        var nodes: [PluginPage.Field] = []
        var group: String?
        for field in list.fields {
            if let key = field.visibleWhen, values[key]?.boolValue != true { continue }
            if let title = field.group, title != group {
                nodes.append(.init("group/" + field.key, "description", title))
            }
            group = field.group
            let type = field.type == "boolean" ? "toggle" : field.type == "enum" ? "select" : "text"
            nodes.append(.init(field.key, type, field.label, options: field.options))
        }
        return nodes
    }

    func binding(_ field: PluginPage.Field) -> Binding<String> {
        Binding(get: {
            let value = self.values[field.id]
            return value?.stringValue ?? String(value?.boolValue ?? false)
        }, set: { input in
            self.error = nil
            self.values[field.id] = field.type == "toggle" ? .bool(input == "true") : .string(input)
        })
    }

    var canSave: Bool { !saving && list.accepts(values) }

    func submit(_ model: LauncherModel) {
        guard case .pluginItem(let current) = model.activeForm, current === self, canSave else { return }
        saving = true
        Task { [values] in
            defer { saving = false }
            do {
                try await model.app.tools.plugins.updateSettingsItem(for: plugin, original: original, values: values)
                guard case .pluginItem(let current) = model.activeForm, current === self else { return }
                model.closeForm()
                model.rebuildProviders()
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct PluginItemEditor: View {
    let model: LauncherModel
    @Bindable var form: PluginItemForm

    var body: some View {
        LauncherFormLayout(icon: .pluginCommand(nil, logo: model.app.pluginLogo(form.plugin.id)),
                           title: form.original == nil ? form.list.createTitle : form.list.editTitle,
                           singleColumn: true, canSubmit: form.canSave, error: form.error,
                           cancel: model.closeForm, submit: { form.submit(model) }) {
            PluginFields(nodes: form.nodes, focused: $form.focused, binding: form.binding,
                         submit: { form.submit(model) })
                .disabled(form.saving)
        }
    }
}

extension LauncherModel {
    private func collection(_ id: String) -> (InstalledPlugin, PluginSettingsList, PluginCommand)? {
        guard let entry = pluginCommands.first(where: { $0.id == id }),
              let plugin = app.systemPlugins.uiPlugins.first(where: { $0.id == entry.pluginID && $0.enabled }),
              let list = plugin.manifest.settingsList, list.command == entry.command.entryName else { return nil }
        return (plugin, list, entry.command)
    }

    func pluginItemActions(for result: SearchResult) -> [LauncherAction] {
        let id = result.target.identifier
        guard result.target.kind == "plugin-command", let (_, list, command) = collection(id) else { return [] }
        var actions: [LauncherAction] = []
        if command.indexedID != nil {
            actions.append(LauncherAction(title: list.editTitle, icon: "edit-3", shortcut: nil,
                                          kind: .pluginItem(id, create: false)))
        }
        actions.append(LauncherAction(title: list.createTitle, icon: "add-circle-dash", shortcut: nil,
                                      kind: .pluginItem(id, create: true)))
        return actions
    }

    func openPluginItem(_ id: String, create: Bool) {
        guard let (plugin, list, command) = collection(id), activeForm == nil else { return }
        if create {
            activeForm = .pluginItem(PluginItemForm(plugin: plugin, list: list, original: nil, direct: false))
        } else if let key = command.indexedID {
            let revision = inputRevision
            Task {
                do {
                    let item = try await app.tools.plugins.settingsItem(for: plugin, id: key)
                    guard isCurrentAction(revision), activeForm == nil, selectedActionResult?.target.identifier == id else { return }
                    activeForm = .pluginItem(PluginItemForm(plugin: plugin, list: list, original: item, direct: false))
                } catch {
                    if isCurrentAction(revision) { status = error.localizedDescription }
                }
            }
        }
    }
}

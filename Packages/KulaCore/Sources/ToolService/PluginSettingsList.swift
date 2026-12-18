import Contracts
import Foundation

extension PluginSettingsList {
    public func accepts(_ values: [String: JSONValue]) -> Bool {
        guard let title = values["title"]?.stringValue, title.count <= 200,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return fields.allSatisfy { field in
            let required = field.required == true && (field.visibleWhen.map { values[$0]?.boolValue == true } ?? true)
            guard let value = values[field.key] else { return !required }
            switch field.type {
            case "boolean": return value.boolValue != nil
            case "enum": return field.options?.contains(value.stringValue ?? "") == true
            default:
                guard let text = value.stringValue else { return false }
                return !required || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
    }
}

extension PluginManager {
    private func collection(for snapshot: InstalledPlugin) throws -> (InstalledPlugin, PluginSettingsList, String) {
        guard let plugin = records.first(where: { $0.id == snapshot.id && $0.commit == snapshot.commit }),
              plugin.enabled, plugin.manifest.apiVersion == 4,
              let list = plugin.manifest.settingsList,
              let key = plugin.manifest.commands?.first(where: { $0.name == list.command })?.indexKey
        else { throw PluginManifest.invalidUI }
        return (plugin, list, key)
    }

    public func settingsItem(for snapshot: InstalledPlugin, id: String) throws -> JSONValue {
        let (plugin, _, key) = try collection(for: snapshot)
        let matches = Self.uiState(plugin, store: store)[key]?.arrayValue?.filter { $0["id"]?.stringValue == id }
        guard matches?.count == 1, let item = matches?.first else { throw PluginManifest.invalidUI }
        return item
    }

    /// Only change the selected record. Reject stale edits and retain plugin-owned properties and other drafts.
    public func updateSettingsItem(for snapshot: InstalledPlugin, original: JSONValue?,
                                   values: [String: JSONValue]?) throws {
        let (plugin, list, key) = try collection(for: snapshot)
        let current = Self.uiState(plugin, store: store)
        guard var state = current.objectValue, state[key] == nil || state[key]?.arrayValue != nil
        else { throw PluginManifest.invalidUI }
        var items = state[key]?.arrayValue ?? []
        let index: Int
        if let original {
            guard let id = original["id"]?.stringValue else { throw PluginManifest.invalidUI }
            let matches = items.indices.filter { items[$0]["id"]?.stringValue == id }
            guard matches.count == 1, let match = matches.first, items[match] == original
            else { throw PluginManifest.invalidUI }
            index = match
        } else {
            guard values != nil, items.count < 500,
                  (projected(plugin).manifest.commands ?? []).filter({ $0.indexedID != nil }).count < 500
            else { throw PluginManifest.invalidUI }
            index = items.endIndex
        }
        if let values {
            var item = original?.objectValue ?? ["id": .string(UUID().uuidString)]
            for field in list.fields { item[field.key] = values[field.key] }
            guard list.accepts(item) else { throw PluginManifest.invalidUI }
            if index == items.endIndex { items.append(.object(item)) } else { items[index] = .object(item) }
        } else {
            items.remove(at: index)
        }
        state[key] = .array(items)
        try validateSession(plugin, saving: .object(state), expectedState: current)
        if values == nil, let id = original?["id"]?.stringValue {
            clearItemOverrides(pluginID: plugin.id, name: list.command + "." + id)
        }
    }
}

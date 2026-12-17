import SwiftUI
import ToolService

struct CommandPluginDescriptor: SettingsExtensionDescriptor {
    let id: SettingsExtensionID
    let titleKey: String
    let subtitleKey: String
    var iconAsset: String { id.sidebarTab.iconAsset }
}

struct CommandPluginSettingsView: View {
    @Bindable var app: AppModel
    let plugin: SystemPlugin

    var body: some View {
        let active = app.systemPlugins.active(plugin)
        SettingsPageScaffold {
            SettingsPageHeader(title: plugin.module.title)
        } content: {
            SettingsForm {
                Section {
                    Toggle(L10n.text("启用"), isOn: app.pluginBinding(plugin))
                }
                Section(L10n.text("指令与快捷键")) {
                    ForEach(plugin.commandIDs, id: \.self) { id in
                        LauncherSearchCommandRow(app: app, commandID: id)
                    }
                }
                .disabled(!active)
                .opacity(active ? 1 : 0.5)
            }
        }
    }
}

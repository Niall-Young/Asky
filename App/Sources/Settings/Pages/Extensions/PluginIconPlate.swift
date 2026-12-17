import SwiftUI
import ToolService

struct PluginIconPlate: View {
    let plugin: SystemPlugin

    var body: some View {
        switch plugin {
        case .snippets: artwork("PluginSnippets")
        case .windows: artwork("PluginWindowManagement")
        case .systemActions: artwork("PluginSystemActions")
        case .colorPicker: artwork("Launcher-colorPicker")
        case .chrome: DataSourceIcon(source: .chrome)
        }
    }

    private func artwork(_ name: String) -> some View {
        Image(name)
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
    }
}

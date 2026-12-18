import SwiftUI
import ToolService

struct PluginIconPlate: View {
    let plugin: SystemPlugin

    private var artworkName: String {
        switch plugin {
        case .snippets: "PluginSnippets"
        case .colorPicker: "PluginColorPicker"
        case .chrome: "PluginChrome"
        case .windows: "PluginWindowManagement"
        case .systemActions: "PluginSystemActions"
        }
    }

    var body: some View {
        Image(artworkName)
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .padding(4)
    }
}

import SwiftUI
import ToolService

struct PluginIconPlate: View {
    let plugin: SystemPlugin

    private var assetName: String {
        switch plugin {
        case .snippets: "PluginSnippets"
        case .windows: "PluginWindowManagement"
        case .systemActions: "PluginSystemActions"
        }
    }

    var body: some View {
        Image(assetName)
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
    }
}

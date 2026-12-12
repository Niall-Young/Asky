import SwiftUI
import Theme
import ToolService

struct PluginIconPlate: View {
    let plugin: SystemPlugin
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            switch plugin {
            case .snippets: Image("PluginSnippets").resizable()
            case .windows: Image("PluginWindowManagement").resizable()
            case .systemActions: Image("PluginSystemActions").resizable()
            case .quickActions:
                Image(plugin.module.iconAsset)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 16, height: 16)
                    .foregroundStyle(ThemeColor.kIconSubtle)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(SolidWindowPalette.settingsButtonBackground(scheme))
            }
        }
        .frame(width: 30, height: 30)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
    }
}

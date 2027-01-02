import AppKit
import SwiftUI
import Theme

/// Shared geometry and typography for in-window glass action menus in AI chat and Settings.
enum AgentMenuLayout {
    static let width: CGFloat = 220
    static let cornerRadius = SettingsChoiceLayout.menuCornerRadius
    static let padding = SettingsChoiceLayout.menuPadding
    static let rowHeight: CGFloat = 36
    static let rowSpacing = SettingsChoiceLayout.rowSpacing
    static let rowCornerRadius = SettingsChoiceLayout.rowCornerRadius
    static let rowHorizontalPadding = SettingsChoiceLayout.rowHorizontalPadding
    static let iconSize = SettingsChoiceLayout.iconSize
    static let iconSlotWidth = SettingsChoiceLayout.iconSize
    static let iconSpacing = SettingsChoiceLayout.iconSpacing
    static let rows = MenuRowMetrics(
        minimumWidth: width, height: rowHeight, fontSize: 14,
        iconSlotWidth: iconSlotWidth, iconSpacing: iconSpacing
    )
    static let rowFont = rows.font
}

struct WindowHeaderMenuIcon: View {
    let symbol: String
    let measurement: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Image(mingCute: symbol, size: FrostedWindowChrome.iconSize)
            .measureWindowChrome(measurement)
            .foregroundStyle(ThemeColor.kIcon.color(for: scheme))
            .frame(width: FrostedWindowChrome.controlSize, height: FrostedWindowChrome.controlSize)
            .contentShape(Circle())
    }
}

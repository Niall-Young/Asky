import SwiftUI
import Theme

/// The Launcher capture form and chat card header retain their compact pill treatment.
struct InlineStatusPill: View {
    let title: String
    var warning = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(warning ? ThemeColor.kWarning : ThemeColor.kTextSubtle)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(minHeight: 24)
            .background(warning ? ThemeColor.kBackgroundWarningSubtle.color(for: scheme)
                                : SolidWindowPalette.settingsButtonBackground(scheme), in: Capsule())
            .overlay {
                if !warning {
                    Capsule()
                        .strokeBorder(SolidWindowPalette.settingsBadgeBorder(scheme, contrast: contrast), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .fixedSize()
    }
}

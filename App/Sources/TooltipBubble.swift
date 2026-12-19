import SwiftUI
import Theme

/// Shared appearance for in-window tooltips. The host controls placement and timing.
struct TooltipBubble: View {
    let text: String
    var shortcut: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: text)
                .font(.system(size: 12))
                .foregroundStyle(ThemeColor.kText)
            if let shortcut {
                Text(verbatim: shortcut)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .nativeGlassBackground(in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .legacyFloatingShadow(radius: 6, y: 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

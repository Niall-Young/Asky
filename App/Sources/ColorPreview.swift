import SwiftUI
import Theme
import ToolService

extension ScreenColor {
    var previewColor: Color {
        let rgb = UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue)
        return RGBA(hex: rgb, alpha: Double(alpha) / 255).color
    }
}

struct ColorRowSwatch: View {
    let color: Color

    var body: some View {
        let swatch = RoundedRectangle(cornerRadius: 6)
        swatch.fill(color)
            .overlay { swatch.strokeBorder(ThemeColor.kBorderIntense, lineWidth: 0.5) }
            .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
            .accessibilityHidden(true)
    }
}

struct ColorPreviewCard: View {
    let color: Color
    let text: String

    var body: some View {
        let swatch = RoundedRectangle(cornerRadius: 8)
        VStack(spacing: 0) {
            swatch.fill(color)
                .overlay { swatch.strokeBorder(.black.opacity(0.25), lineWidth: 0.5) }
                .frame(maxHeight: 120)
                .accessibilityHidden(true)
            Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.black)
                .lineLimit(2)
                .textSelection(.enabled)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 40)
        }
        .frame(maxWidth: 180)
        .padding(4)
        .background(.white, in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

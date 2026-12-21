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
            if let shortcut, !shortcut.isEmpty {
                ShortcutKeyCapSequence(value: shortcut)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .nativeGlassBackground(in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .legacyFloatingShadow(radius: 6, y: 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Renders one or more Launcher-styled shortcut keycap groups (supporting `" / "` alternatives).
struct ShortcutKeyCapSequence: View {
    let value: String

    private var groups: [String] {
        value
            .components(separatedBy: " / ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                if index > 0 {
                    Text("/")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                }
                LauncherActionKeyCap(value: group)
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }
}

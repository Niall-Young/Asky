import SwiftUI
import Theme

struct TooltipMetric: Equatable {
    let label: String
    let value: String
}

/// Shared appearance for in-window tooltips. The host controls placement and timing.
struct TooltipBubble: View {
    static let leadingPadding: CGFloat = 10
    static let verticalPadding: CGFloat = 5
    static let trailingPaddingWithoutShortcut: CGFloat = 10
    static let trailingPaddingWithShortcut: CGFloat = verticalPadding
    static let cornerRadiusWithoutShortcut: CGFloat = 9
    static let cornerRadiusWithShortcut: CGFloat = LauncherActionKeyCap.tagCornerRadius + verticalPadding

    var text: String = ""
    var shortcut: String? = nil
    var metrics: [TooltipMetric] = []

    private var hasShortcut: Bool {
        guard let shortcut else { return false }
        return !shortcut.isEmpty
    }

    @Environment(\.colorScheme) private var scheme
    var isBreakdown: Bool { !metrics.isEmpty && !text.isEmpty }

    var body: some View {
        if isBreakdown {
            breakdown
        } else {
            compact
        }
    }

    private var breakdown: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: text)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ThemeColor.kText)
            VStack(spacing: 8) {
                ForEach(metrics, id: \.label) { metric in
                    HStack(spacing: 0) {
                        Text(verbatim: metric.label)
                            .foregroundStyle(ThemeColor.kTextSubtle)
                        Spacer(minLength: 36)
                        Text(verbatim: metric.value)
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .foregroundStyle(ThemeColor.kText)
                    }
                    .frame(minWidth: 152)
                }
            }
            .font(.system(size: 13))
        }
        .fixedSize()
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .nativeGlassBackground(in: RoundedRectangle(cornerRadius: 12, style: .continuous),
                               followsLiquidGlassSetting: true)
        // Dense heatmap colors must not compete with the numbers under translucent material.
        .background(SolidWindowPalette.settingsWindowBackground(scheme).opacity(0.94),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(scheme == .dark ? 0.32 : 0.12), radius: 8, y: 3)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var compact: some View {
        let cornerRadius = hasShortcut ? Self.cornerRadiusWithShortcut : Self.cornerRadiusWithoutShortcut
        return HStack(spacing: 6) {
            if metrics.isEmpty {
                Text(verbatim: text)
                    .font(.system(size: 12))
                    .foregroundStyle(ThemeColor.kText)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(metrics, id: \.label) { metric in
                        HStack(spacing: 0) {
                            Text(verbatim: metric.label).foregroundStyle(ThemeColor.kTextSubtle)
                            Spacer(minLength: 16)
                            Text(verbatim: metric.value).monospacedDigit().foregroundStyle(ThemeColor.kText)
                        }
                    }
                }
                .font(.system(size: 12))
                .fixedSize()
            }
            if let shortcut, !shortcut.isEmpty {
                ShortcutKeyCapSequence(value: shortcut)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, Self.leadingPadding)
        .padding(.trailing, hasShortcut ? Self.trailingPaddingWithShortcut : Self.trailingPaddingWithoutShortcut)
        .padding(.vertical, Self.verticalPadding)
        .nativeGlassBackground(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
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

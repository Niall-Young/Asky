import SwiftUI
import Theme

struct OnboardingShortcutRecorder: View {
    let app: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dsGlassOverride) private var glass

    var body: some View {
        let slot = GlobalHotKeySlot.launcher
        let label = slot.shortcut(in: app.preferences).label
        let tokens = HotKeyRecorderField.keyCaps(for: label)
        HStack(spacing: 10) {
            if tokens.isEmpty {
                Text(L10n.text("录制快捷键"))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
            } else {
                ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                    prominentKey(token, compact: tokens.count > 4)
                }
            }
        }
        .fixedSize()
        .frame(minWidth: SettingsMetrics.controlHeight, minHeight: SettingsMetrics.controlHeight)
        .accessibilityHidden(true)
        .overlay {
            HotKeyRecorderControl(label: label, allowsPlainKey: false, allowsDoubleTapModifier: true,
                onClear: { app.shortcutCoordinator.clearGlobal(slot) },
                onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                onVisualStateChange: nil,
                apply: { app.shortcutCoordinator.applyGlobal(slot, code: $0, modifiers: $1, label: $2) },
                destination: .init(title: slot.localizedTitle, icon: .settingsPage(SettingsTab.general.id),
                                   scheme: scheme, showsClear: false, glassOverride: glass))
        }
    }

    private func prominentKey(_ token: String, compact: Bool) -> some View {
        let dark = scheme == .dark
        let face = SolidWindowPalette.keycapFace(scheme)
        return Text(token)
            .font(.system(size: 21, weight: .semibold))
            .foregroundStyle(dark ? Color.white : .black.opacity(0.86))
            .padding(.horizontal, 11)
            .frame(minWidth: token == "Space" && !compact ? 164 : 66, minHeight: 58)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(face.shadow(.inner(color: .white.opacity(dark ? 0.28 : 0.95), radius: 1, y: 1)))
            }
            .padding(.horizontal, 2)
            .padding(.bottom, 6)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(SolidWindowPalette.keycapSide(scheme))
                    .shadow(color: .black.opacity(dark ? 0.08 : 0.025), radius: 1, y: 1)
                    .shadow(color: .black.opacity(dark ? 0.05 : 0.02), radius: 3, y: 2)
            }
    }
}

import SwiftUI
import Theme

struct OnboardingShortcutRecorder: View {
    let app: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var recording = false
    @State private var state = HotKeyRecorderPopoverState()

    var body: some View {
        let label = app.preferences.launcherHotKey.label
        let pending = recording && state.displayedTokens.isEmpty
        let tokens = recording && !pending ? state.displayedTokens : HotKeyRecorderField.keyCaps(for: label)
        let tint = state.errorMessage == nil ? DSColor.Border.focus : DSColor.Text.danger
        let status = app.shortcutCoordinator.status(for: .launcher)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if tokens.isEmpty {
                    prominentKey(L10n.text("录制快捷键"), compact: false)
                } else {
                    ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                        prominentKey(token, compact: tokens.count > 4)
                    }
                }
            }
            .fixedSize()
            .opacity(pending ? 0.6 : 1)
            .overlay {
                let ring = DSRadius.shape(20)
                ring.strokeBorder(tint, lineWidth: 1.5)
                    .background { ring.strokeBorder(tint.opacity(0.46), lineWidth: 4).blur(radius: 6) }
                    .padding(-5)
                    .opacity(recording ? 1 : 0)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: recording)
            .accessibilityHidden(true)
            .overlay {
                HotKeyRecorderControl(label: label, allowsPlainKey: false, allowsDoubleTapModifier: true,
                    onClear: { app.shortcutCoordinator.clearGlobal(.launcher) },
                    onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                    onVisualStateChange: { active, _ in recording = active },
                    apply: { code, modifiers, label in
                        app.shortcutCoordinator.applyGlobal(.launcher, code: code, modifiers: modifiers, label: label)
                    }, inlineState: state)
            }
            .help(recording ? state.promptText : L10n.text("如要使用 ⌘ Space，请先在系统设置中停用 Spotlight 快捷键", table: .onboarding))

            if !recording, !status.isEmpty, status != L10n.text("已注册") {
                DSFeedback(message: status).padding(.vertical, 12)
            } else {
                HStack(spacing: 8) {
                    if recording {
                        DSLabel(state.promptText)
                            .dsTextStyle(.body, color: state.errorMessage == nil ? DSColor.Text.secondary : DSColor.Text.danger)
                            .fixedSize(horizontal: false, vertical: true)
                        DSKeycaps(shortcut: "Esc")
                        DSLabel(L10n.text("取消")).dsTextStyle(.body, color: DSColor.Text.secondary).fixedSize()
                    }
                }
                .frame(minHeight: 48, alignment: .leading)
            }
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

import SwiftUI
import Theme

enum ComposerVoicePlacement: Equatable {
    case hidden, primary, secondary

    static func resolve(enabled: Bool, action: AgentModel.ComposerPrimaryAction) -> Self {
        guard enabled else { return .hidden }
        return action == .send(enabled: false) ? .primary : .secondary
    }
}

struct ComposerTrailingActionCluster: View {
    let model: any AgentWindowState
    let hasMarkedText: Bool
    let toggle: () -> Void
    let submit: () -> Void

    var body: some View {
        let action = model.composerPrimaryAction
        let placement = ComposerVoicePlacement.resolve(enabled: model.shortcutPreferences.voiceInputEnabled,
                                                        action: action)
        if placement != .hidden {
            ComposerVoiceButton(controller: model.runtime?.voice, primary: placement == .primary, toggle: toggle)
                .disabled(model.isCleaningHistory)
        }
        if placement != .primary {
            let stop = action == .stop
            Button { if stop { model.stop(taskID: nil) } else { submit() } } label: {
                Image(mingCute: stop ? "stop.fill" : "arrow.up", size: 14)
                    .frame(width: AgentLayout.composerButtonSize, height: AgentLayout.composerButtonSize)
            }
            .buttonStyle(ComposerSubmitButtonStyle())
            .disabled(action == .send(enabled: false) || (!stop && hasMarkedText))
            .accessibilityLabel(stop ? L10n.text("停止生成") : L10n.text("发送消息"))
        }
    }
}

struct ComposerVoiceButton: View {
    let controller: VoiceInputController?
    let primary: Bool
    let toggle: () -> Void

    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    @ViewBuilder private var glyph: some View {
        if let controller, controller.inWindow {
            VoiceFrame(controller: controller) { sample, _ in VoiceBars(sample: sample) }
        } else {
            Image(mingCute: "waveform", size: VoiceBars.size)
        }
    }

    var body: some View {
        Group {
            if primary {
                Button(action: toggle) {
                    glyph.frame(width: AgentLayout.composerButtonSize, height: AgentLayout.composerButtonSize)
                }
                .buttonStyle(ComposerSubmitButtonStyle())
            } else {
                Button(action: toggle) {
                    glyph
                        .foregroundStyle(ThemeColor.kIconSubtle)
                        .frame(width: SettingsMoreMenuLayout.triggerSize, height: SettingsMoreMenuLayout.triggerSize)
                        .settingsRowHoverFill(hovered && enabled)
                        .contentShape(Capsule())
                }
                .buttonStyle(.pressScale)
                .onHover { hovered = $0 }
                .actionArrowCursor()
            }
        }
        .accessibilityLabel(controller?.inWindow == true ? L10n.text("停止语音输入") : L10n.text("语音输入"))
    }
}

/// Match the 24-unit MingCute-voice SVG, including its round caps and four-unit pitch.
struct VoiceBars: View {
    static let size: CGFloat = 14
    private static let stroke = size * 2 / 24
    let sample: VoiceEnvelopeSample
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func height(_ index: Int, sample: VoiceEnvelopeSample) -> CGFloat {
        let band = max(sample.bands[index], sample.bands[4 - index])
        let peak = CGFloat(18 - abs(2 - index) * 6)
        return stroke * 0.5 * (3 + (peak - 3) * CGFloat(0.55 * band + 0.45 * sample.rms))
    }

    var body: some View {
        HStack(spacing: Self.stroke) {
            ForEach(0..<5, id: \.self) { i in
                Capsule().frame(width: Self.stroke, height: Self.height(i, sample: sample))
            }
        }
        .frame(width: Self.size, height: Self.size)
        .animation(reduceMotion ? nil : .linear(duration: 0.075), value: sample)
        .accessibilityHidden(true)
    }
}

struct ComposerVoiceGlowOverlay: View {
    let controller: VoiceInputController
    let shape: RoundedRectangle

    var body: some View {
        VoiceFrame(controller: controller) { sample, _ in
            let tint = controller.glowStyle.tint
            shape.fill(.linearGradient(colors: [tint.opacity(0.08 + Double(sample.rms) * 0.17), .clear],
                                       startPoint: .bottom, endPoint: .center))
        }
    }
}

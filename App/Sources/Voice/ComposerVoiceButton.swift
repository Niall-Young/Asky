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
    let model: AgentModel
    let hasMarkedText: Bool
    let toggle: () -> Void
    let submit: () -> Void

    var body: some View {
        let action = model.composerPrimaryAction
        let placement = ComposerVoicePlacement.resolve(enabled: model.app.preferences.voiceInputEnabled,
                                                        action: action)
        if placement != .hidden {
            ComposerVoiceButton(controller: model.voice, primary: placement == .primary, toggle: toggle)
                .disabled(model.app.isCleaningConversationHistory)
        }
        if placement != .primary {
            let stop = action == .stop
            Button { if stop { model.stop() } else { submit() } } label: {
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
    let controller: VoiceInputController
    let primary: Bool
    let toggle: () -> Void

    private var button: some View {
        Button(action: toggle) {
            if controller.inWindow {
                VoiceFrame(controller: controller) { sample, _ in
                    VoiceBars(sample: sample)
                        .shadow(color: BrandTheme.shared.color.tint.opacity(0.65), radius: 2)
                        .frame(width: AgentLayout.composerButtonSize, height: AgentLayout.composerButtonSize)
                        .overlay {
                            Circle().stroke(BrandTheme.shared.color.tint.opacity(0.28 + Double(sample.rms) * 0.65),
                                            lineWidth: 1.5)
                        }
                }
            } else {
                VoiceBars(sample: nil)
                    .frame(width: AgentLayout.composerButtonSize, height: AgentLayout.composerButtonSize)
            }
        }
        .accessibilityLabel(controller.inWindow ? L10n.text("停止语音输入") : L10n.text("语音输入"))
    }

    var body: some View {
        if primary || controller.inWindow {
            button.buttonStyle(ComposerSubmitButtonStyle())
        } else {
            button.buttonStyle(ComposerTriggerButtonStyle(cornerRadius: 14))
                .foregroundStyle(ThemeColor.kIconSubtle)
        }
    }
}

struct VoiceBars: View {
    let sample: VoiceEnvelopeSample?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 1.5) {
            ForEach(0..<5, id: \.self) { i in
                let base = CGFloat([5, 10, 15, 10, 5][i])
                let height = sample.map { 3 + CGFloat($0.bands[i]) * 11 + base * 0.18 } ?? base
                Capsule().frame(width: 2, height: height)
            }
        }
        .frame(width: 16, height: 17)
        .animation(reduceMotion ? nil : .linear(duration: 0.075), value: sample)
        .accessibilityHidden(true)
    }
}

struct ComposerVoiceGlowOverlay: View {
    let controller: VoiceInputController
    let shape: RoundedRectangle

    var body: some View {
        VoiceFrame(controller: controller) { sample, _ in
            let tint = BrandTheme.shared.color.tint
            shape.strokeBorder(.linearGradient(colors: [tint, tint.opacity(0.35), tint],
                                               startPoint: .bottomLeading, endPoint: .topTrailing), lineWidth: 1.5)
                .opacity(0.18 + Double(sample.rms) * 0.62)
                .shadow(color: tint, radius: 4)
        }
    }
}

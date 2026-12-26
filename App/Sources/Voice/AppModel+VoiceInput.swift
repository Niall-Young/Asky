import SwiftUI
import ToolService

extension AppModel {
    func pressVoiceShortcut(in window: AgentWindowController) {
        guard preferences.voiceInputEnabled else { return }
        if voiceInputController.active {
            voiceInputController.finish(send: true)
            return
        }
        let start = hotKeyManager?.voicePressStart ?? ProcessInfo.processInfo.systemUptime
        if window.isFocused {
            window.model.beginWindowVoiceInput(pressedAt: start)
        } else {
            voiceInputController.begin(.globalDirect, pressedAt: start) { [weak window] text in
                window?.showAndSubmitVoicePrompt(text)
            } showError: { message in
                WindowRoomHUD.shared.show(message, kind: .warning)
            }
        }
    }
}

struct VoicePermissionRows: View {
    let toast: SettingsToastModel
    @State private var permissions = PermissionSettingsModel()

    var body: some View {
        ForEach(VoiceAuthorization.required) { permission in
            if let state = permissions.states[permission], state != .authorized {
                PermissionSettingsRow(permission: permission, model: permissions, toast: toast)
            }
        }
        .onPermissionRefresh { await permissions.refresh(VoiceAuthorization.required) }
    }
}

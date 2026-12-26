import Foundation

extension AgentModel {
    var voice: VoiceInputController { app.voiceInputController }

    func toggleWindowVoiceInput() {
        if voice.inWindow { voice.finish(send: false) }
        else {
            if voice.active { voice.cancel() }
            beginWindowVoiceInput()
        }
    }

    func beginWindowVoiceInput(pressedAt: TimeInterval? = nil) {
        guard app.preferences.voiceInputEnabled, !app.isCleaningConversationHistory,
              let editor = composerCapabilityEditor.editor, pendingTextInsertions.isEmpty,
              let bridge = ComposerVoiceDictationBridge(editor: editor) else { return }
        let revision = composerResetRevision
        voice.begin(pressedAt == nil ? .composer : .inWindowHotkey, pressedAt: pressedAt,
                    bridge: bridge) { [weak self] _ in
            guard let self, composerResetRevision == revision, pendingTextInsertions.isEmpty,
                  !composerCapabilityEditor.isComposing, canSend else { return }
            send()
        } showError: { [weak self] message in
            self?.showToast(message, kind: .warning)
        }
    }
}

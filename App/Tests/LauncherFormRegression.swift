import AppKit
import Carbon.HIToolbox
import Contracts
import SwiftUI

/// Exercise both editors without ordering a window or reading the user's selection.
@main @MainActor
private enum LauncherFormRegression {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try await check()
                print("PASS: launcher forms in both appearances")
                exit(0)
            } catch {
                print(error)
                exit(1)
            }
        }
        NSApp.run()
    }

    static func check() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        var dismissed = 0
        model.onHide = { dismissed += 1 }
        func press(_ code: Int, _ flags: NSEvent.ModifierFlags = []) -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: UInt16(code))!
            return model.activeForm?.handle(event, model: model) == true
        }

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let panel = LauncherPanel()
            let size = NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
            panel.setContentSize(size)
            let presentation = LauncherPresentationState()
            presentation.isPresented = true
            model.editSnippet(nil)
            let view = NSHostingView(rootView: LauncherView(model: model, presentation: presentation)
                .background(Color(nsColor: .windowBackgroundColor),
                            in: RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius, style: .circular)))
            panel.contentView = view
            func capture(_ name: String) async throws {
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(150))
                view.layoutSubtreeIfNeeded()
                precondition(!panel.isVisible && !NSApp.isActive && view.bounds.size == size)
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                guard let png = bitmap.representation(using: .png, properties: [:]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                try png.write(to: URL(filePath: "build/form-\(name)-\(appearance.rawValue).png"))
            }

            try await capture("snippet")
            guard let snippet = model.snippetForm else { throw CocoaError(.coderValueNotFound) }
            precondition(snippet.editor != nil && snippet.draft.enabled)
            snippet.draft.enabled = false
            precondition(press(kVK_Tab) && snippet.focusIndex == 1)
            try await capture("disabled")
            precondition(press(kVK_Tab, .shift) && snippet.focusIndex == 0)
            precondition(press(kVK_Escape) && model.activeForm == nil)
            let action = QuickActionForm(nil)
            model.activeForm = .quickAction(action)
            precondition(!action.canSubmit && model.snippetForm == nil)
            try await capture("action")
            precondition(!press(kVK_Return))
            precondition(press(kVK_Return, .command) && model.activeForm != nil)
            precondition(press(kVK_Escape) && model.activeForm == nil)
            precondition(!app.preferences.quickActions.actions.contains { $0.id == action.draft.id })
            for item in app.preferences.quickActions.actions {
                let form = QuickActionForm(item)
                model.activeForm = .quickAction(form)
                precondition(form.canSubmit && form.draft.prompt == item.instructions)
                try await capture(item.id)
            }
            model.reset()
            precondition(model.activeForm == nil)
        }
        precondition(dismissed == 2)
        let new = QuickActionForm(nil)
        model.activeForm = .quickAction(new)
        new.draft.name = " Mail "
        new.draft.prompt = " Preserve names. "
        new.draft.alias = " maildraft "
        precondition(press(kVK_Return, .command) && model.activeForm == nil && dismissed == 3)
        guard let saved = app.preferences.quickActions.active(new.draft.id) else { throw CocoaError(.coderValueNotFound) }
        precondition(saved.name == "Mail" && saved.prompt == "Preserve names." && saved.alias == "maildraft")
        let editing = QuickActionForm(saved)
        model.activeForm = .quickAction(editing)
        editing.draft.alias = String(repeating: "x", count: 513)
        precondition(press(kVK_Return, .command) && editing.error != nil && model.activeForm != nil)
        editing.draft.alias = "editmail"
        precondition(press(kVK_Return, .command) && app.preferences.quickActions.active(saved.id)?.alias == "editmail")
        let preset = app.preferences.quickActions.actions.first { $0.preset == .rewrite }!
        let rewrite = QuickActionForm(preset)
        model.activeForm = .quickAction(rewrite)
        rewrite.draft.alias = "editmail"
        precondition(press(kVK_Return, .command) && rewrite.error != nil && model.activeForm != nil)
        rewrite.draft.alias = ""
        precondition(press(kVK_Return, .command) && app.preferences.quickActions.active(preset.id) == preset)
        model.editSnippet(nil, direct: true)
        precondition(press(kVK_Escape) && dismissed == 6)
        precondition(QuickActionBubble.radius == LauncherLayout.shellCornerRadius)
    }
}

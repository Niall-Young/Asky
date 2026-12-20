import AppKit
import Carbon.HIToolbox
import Contracts
import SwiftUI
import ToolService

/// Render the editors without showing a window or reading desktop contents.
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

        model.editSnippet(nil)
        var settingsOpened = 0
        let shortcutPanel = LauncherPanel()
        shortcutPanel.onOpenSettings = { settingsOpened += 1 }
        shortcutPanel.onActionKey = { model.activeForm?.handle($0, model: model) == true }
        shortcutPanel.editingForm = true
        let comma = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: 0, context: nil, characters: ",", charactersIgnoringModifiers: ",",
            isARepeat: false, keyCode: 43)!
        shortcutPanel.sendEvent(comma)
        precondition(settingsOpened == 1, "Cmd-comma must open Settings from a launcher form")
        shortcutPanel.editingForm = false
        shortcutPanel.typeMenuPresented = { true }
        shortcutPanel.sendEvent(comma)
        precondition(settingsOpened == 2, "Cmd-comma must open Settings from the type menu")

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let panel = LauncherPanel()
            let size = NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
            panel.setContentSize(size)
            let presentation = LauncherPresentationState()
            presentation.isPresented = true
            model.editSnippet(nil)
            // A tinted backdrop makes opaque white and near-black input fills detectable.
            let backdrop = appearance == .aqua
                ? [Color(red: 0.87, green: 0.78, blue: 0.73), Color(red: 1, green: 0.83, blue: 0.86)]
                : [Color(red: 0.23, green: 0.21, blue: 0.21), Color(red: 0.19, green: 0.20, blue: 0.22)]
            let view = NSHostingView(rootView: LauncherView(model: model, presentation: presentation)
                .background(LinearGradient(colors: backdrop, startPoint: .leading, endPoint: .trailing),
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
                if name == "action" || name == "snippet" {
                    // Compare the empty editor and trailing fields with the backdrop at the same x.
                    func green(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                        bitmap.colorAt(x: Int(x * CGFloat(bitmap.pixelsWide)),
                                       y: Int(y * CGFloat(bitmap.pixelsHigh)))!.usingColorSpace(.sRGB)!.greenComponent
                    }
                    precondition(abs(green(0.3, 0.5) - green(0.3, 0.15)) < 0.04)
                    let rows = name == "action" ? [0.21, 0.37] : [0.21, 0.36, 0.5]
                    for y in rows {
                        precondition(abs(green(0.91, y) - green(0.91, 0.15)) < 0.04)
                    }
                }
                guard let png = bitmap.representation(using: .png, properties: [:]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                try png.write(to: URL(filePath: "build/form-\(name)-\(appearance.rawValue).png"))
            }

            try await capture("snippet")
            guard let snippet = model.snippetForm else { throw CocoaError(.coderValueNotFound) }
            guard let scroll = snippet.editor?.enclosingScrollView else { throw CocoaError(.coderValueNotFound) }
            let editor = scroll.convert(scroll.bounds, to: view)
            precondition(abs(editor.minX - (size.width - 640) / 2) <= 1 && abs(editor.maxX - (size.width - 24) / 2) <= 1,
                         "The snippet editor should occupy the left half of the centered form")
            precondition(snippet.draft.enabled)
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
            let link = QuicklinkForm()
            model.activeForm = .quicklink(link)
            try await capture("quicklink")
            precondition(press(kVK_Return, .command) && link.attemptedSave && model.activeForm != nil)
            precondition(link.nameError != nil && link.templateError != nil && app.preferences.quicklinks.isEmpty)
            try await capture("quicklink-errors")
            guard let editor = link.editor else { throw CocoaError(.coderValueNotFound) }
            link.pasteClipboard(" \thttps://example.com/?q=\r\n")
            link.insert("{query}")
            precondition(link.template == "https://example.com/?q={query}" && link.templateError == nil)
            editor.selectAll(nil)
            link.pasteClipboard("  ~/My Projects/Notes.txt\n")
            precondition(link.template == "~/My Projects/Notes.txt" && link.templateError == nil)
            editor.selectAll(nil)
            link.insert("https://example.com/key?x=1")
            editor.setSelectedRange((editor.string as NSString).range(of: "key"))
            link.insert("{query}")
            precondition(link.template == "https://example.com/{query}?x=1")
            link.name = " Search "
            link.template = "https://example.com/{query}"
            link.keyword = "bad keyword"
            precondition(press(kVK_Return, .command) && model.activeForm != nil)
            precondition(link.keywordError(app) != nil)
            link.keyword = "Web"
            link.iconSymbol = "book"
            link.choosingIcon = true
            try await capture("quicklink-icons")
            link.choosingIcon = false
            precondition(press(kVK_Return, .command) && model.activeForm == nil)
            guard let item = app.preferences.quicklinks.last else { throw CocoaError(.coderValueNotFound) }
            precondition(item.name == "Search" && item.keyword == "web" && item.iconSymbol == "book" && item.enabled)
            app.preferences.quicklinks[app.preferences.quicklinks.count - 1].enabled = false
            let edit = QuicklinkForm(item)
            model.activeForm = .quicklink(edit)
            precondition(edit.iconSymbol == "book")
            try await capture("quicklink-edit")
            edit.iconSymbol = nil
            edit.name = "Updated"
            precondition(press(kVK_Return, .command) && app.preferences.quicklinks.last?.enabled == false)
            precondition(app.preferences.quicklinks.last?.id == item.id && app.preferences.quicklinks.last?.name == "Updated")
            precondition(app.preferences.quicklinks.last?.iconSymbol == nil)
            app.preferences.quicklinks.removeAll()
            let room = WindowRoomCaptureForm(app: app, direct: false) {
                [WindowRoomCapturedWindow(id: "sample", bundleIdentifier: "com.apple.Safari",
                    applicationName: "Safari", applicationPath: "/Applications/Safari.app", windowTitle: "Asky",
                    frame: CGRect(x: 0, y: 0, width: 720, height: 900), display: .primary,
                    displayName: "Display", normalizedRect: .init(x: 0, y: 0, width: 0.5, height: 1),
                    isFullScreen: false, appRank: 0)]
            }
            model.activeForm = .capture(room)
            try await capture("room")
            precondition(room.canSave && room.selectedIDs == ["sample"])
            room.name = " Project "
            room.hideOtherWindows = true
            precondition(press(kVK_Return, .command) && model.activeForm == nil)
            precondition(app.preferences.windowRooms.last?.name == "Project")
            precondition(app.preferences.windowRooms.last?.hideOtherWindows == true)
            precondition(app.preferences.windowRooms.last?.items.count == 1)
            app.preferences.windowRooms.removeAll()
            model.reset()
            precondition(model.activeForm == nil)
        }
        precondition(dismissed == 6)
        let new = QuickActionForm(nil)
        model.activeForm = .quickAction(new)
        new.draft.name = " Mail "
        new.draft.prompt = " Preserve names. "
        new.draft.alias = " maildraft "
        precondition(press(kVK_Return, .command) && model.activeForm == nil && dismissed == 7)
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
        rewrite.draft.alias = "bad alias"
        precondition(press(kVK_Return, .command) && rewrite.error != nil && model.activeForm != nil)
        rewrite.draft.alias = "editmail"
        precondition(press(kVK_Return, .command) && app.preferences.quickActions.active(preset.id)?.alias == "editmail")
        model.editSnippet(nil, direct: true)
        precondition(press(kVK_Escape) && dismissed == 10)
        precondition(QuickActionBubble.radius == LauncherLayout.shellCornerRadius)
    }
}

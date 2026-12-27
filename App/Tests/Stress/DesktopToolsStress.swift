import AppKit
import Contracts
import LocalStore
import SwiftUI
import ToolService

extension VisualToolsStress {
    /// Press the real NSAlert buttons without ever presenting a sheet or entering a modal loop.
    @MainActor
    private final class Dialog: NSObject, AppDialogPresenting {
        var confirm = false
        var count = 0
        private var response = NSApplication.ModalResponse.abort
        func present(_ alert: NSAlert, for owner: NSWindow?) async -> NSApplication.ModalResponse {
            precondition(alert.buttons.count == 2 && owner?.isVisible != true)
            response = .abort
            let button = alert.buttons[confirm ? 0 : 1]
            button.target = self
            button.action = #selector(answer(_:))
            button.performClick(nil)
            return response
        }
        @objc private func answer(_ sender: NSButton) {
            count += 1
            response = sender.keyEquivalent == "\u{1B}" ? .alertSecondButtonReturn : .alertFirstButtonReturn
        }
        func dismiss(_ alert: NSAlert) {}
    }

    static func desktop(_ app: AppModel) async throws {
        let old = AppDialog.presenter
        let dialogs = Dialog()
        AppDialog.presenter = dialogs
        defer { AppDialog.presenter = old }
        try await clipboard(app, dialogs)
        try await snippets(app, dialogs)
        try await notes(app, dialogs)
    }

    private static func clipboard(_ app: AppModel, _ dialogs: Dialog) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        app.settings.clipboardEnabled = true
        let monitor = ClipboardMonitor(app: app, pasteboard: board)
        monitor.start()
        monitor.pause(.system)
        monitor.pause(.display)
        board.clearContents()
        board.setString("private-test", forType: .string)
        monitor.resume(.display)
        monitor.poll(pasteboard: board)
        guard monitor.pollingInterval == nil, app.clipboardStore.recent(limit: 1).isEmpty else {
            throw StressFailure("Partial resume recorded a private item")
        }
        monitor.resume(.system)
        await ClipboardWrites.finishPending()
        guard monitor.pollingInterval != nil, app.clipboardStore.textClip(at: 0) == "private-test" else {
            throw StressFailure("Monitor resume")
        }
        monitor.stop()
        try await ClipboardWrites.clear(app.clipboardStore)
        let db = app.store
        try await Task.detached {
            try StressFixtures.clipboard(db, full: false)
        }.value
        let store = app.clipboardStore
        let images = ClipboardController(app: app, pasteTargetProvider: { .unavailable }, imagePasteboard: board)
        let photo = db.clipboardDirectory.appending(path: "photo.png")
        let image = ClipboardItem(kind: .image, filePath: photo.path, byteSize: 0, contentHash: "async-copy")
        images.items = [image, ClipboardItem(kind: .text, text: "other", byteSize: 5, contentHash: "other")]
        board.clearContents()
        board.setString("private", forType: .string)
        images.copySelection()
        guard let stale = images.payloadTask else { throw StressFailure("Image copy ran synchronously") }
        board.clearContents()
        board.setString("newer", forType: .string)
        await stale.value
        let newer = board.changeCount
        guard board.string(forType: .string) == "newer" else { throw StressFailure("Stale image replaced newer clipboard") }
        images.copySelection()
        let changed = images.payloadTask
        images.selection = 1
        await changed?.value
        images.selection = 0
        images.copySelection()
        let dismissed = images.payloadTask
        images.hide()
        await dismissed?.value
        guard board.changeCount == newer else { throw StressFailure("Cancelled image replaced clipboard") }
        images.items = [image]
        images.copySelection()
        await images.payloadTask?.value
        let expected = try Data(contentsOf: photo)
        guard board.data(forType: .png) == expected else { throw StressFailure("PNG copy changed the original") }
        log("async PNG copy, newer clipboard, selection change and dismissal verified")
        let bad = db.clipboardDirectory.appending(path: "damaged.png")
        try FileManager.default.copyItem(at: db.clipboardDirectory.appending(path: "photo.png"), to: bad)
        let deleted = db.root.appending(path: "deleted.txt")
        try Data("gone".utf8).write(to: deleted)
        var extras = [
            ClipboardItem(kind: .file, filePaths: [deleted.path], byteSize: 4, contentHash: "missing"),
            ClipboardItem(kind: .image, filePath: bad.path, byteSize: 8, contentHash: "damaged")
        ]
        for text in ["#FF9317", "rgb(255, 147, 23)"] {
            let item = ClipboardItem(kind: .text, text: text, byteSize: text.utf8.count, contentHash: text)
            guard ClipboardColor(item: item)?.hex == "#FF9317" else { throw StressFailure("Color parsing") }
            extras.append(item)
        }
        for item in extras { _ = try store.insert(item) }
        let controller = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
        let window = controller.preparePanel()
        defer { controller.hide(); window.close() }
        try await wait("clipboard first page") { !controller.isLoading }
        // Warm both tiers before changing the files, even if the list is slow to mount.
        for side in [160, 1600] {
            guard await ClipboardAccess.thumbnail(at: bad.path, maxPixelSize: side) != nil else {
                throw StressFailure("Cannot prime thumbnail cache")
            }
        }
        try FileManager.default.removeItem(at: deleted)
        try Data([137, 80, 78, 71, 13, 10, 26, 10]).write(to: bad)
        for item in extras {
            guard let row = controller.items.first(where: { $0.id == item.id }) else {
                throw StressFailure("Missing fixture \(item.contentHash), rows=\(controller.items.count)")
            }
            controller.select(row)
            try draw(window)
            try await Task.sleep(for: .milliseconds(40))
            try draw(window)
        }
        for path in [bad.path, deleted.path] {
            for side in [160, 1600] {
                guard await ClipboardAccess.thumbnail(at: path, maxPixelSize: side) == nil else {
                    throw StressFailure("Invalid thumbnail")
                }
            }
        }
        for step in 1...20 { try scroll(window, step: step) }
        let scopes = ClipboardAccess.SearchScope.allCases
        for scope in Array(scopes.dropFirst()) + [.all] {
            try await click("launcher-type-filter", in: window)
            try await click(scope.typeLabel.title, in: window)
            try await wait("scope \(scope)") { !controller.isLoading }
            try draw(window)
            guard controller.scope == scope else { throw StressFailure("Clipboard scope") }
        }
        guard let field = controller.typeMenu.mainField, window.makeFirstResponder(field),
              let input = field.currentEditor() as? NSTextView else { throw StressFailure("Missing clipboard input") }
        input.insertText("rareprobe", replacementRange: NSRange(location: 0, length: input.string.utf16.count))
        try await wait("clipboard search") { !controller.isLoading && controller.items.count == 3 }
        guard let first = controller.selectedItem else { throw StressFailure("Missing search result") }
        func action(_ kind: ClipboardHistoryAction) async throws {
            try await click("clipboard-more-button", in: window)
            try draw(window)
            guard controller.actionKinds.contains(kind) else { throw StressFailure("Missing action") }
            try await click(kind.localizedTitle, in: window)
        }
        try await action(.delete)
        await ClipboardWrites.finishPending()
        try await wait("delete") { !controller.isLoading && store.item(id: first.id) == nil }
        for confirm in [false, true] {
            dialogs.confirm = confirm
            let before = dialogs.count
            try await action(.clearAll)
            try await wait("clear clipboard") { dialogs.count > before && !controller.isConfirmingClearAllDialog }
            guard store.recent(limit: 1).isEmpty == confirm else { throw StressFailure("Clear records") }
        }
        log("clipboard 2504 records and one monitor sample, seven scopes, 20 scrolls, corrupt and missing previews, pause/resume, delete, cancel/clear")
    }

    private static func snippets(_ app: AppModel, _ dialogs: Dialog) async throws {
        let empty = SnippetForm(name: "empty", arguments: [], direct: false) { _ in }
        guard !empty.navigate(key: 48, modifiers: []) else { throw StressFailure("Empty prompt Tab") }
        app.preferences.snippetsEnabled = true
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false,
                                  clipboardTextProvider: { "" })
        model.setFilter(.snippets, query: "")
        let token = #"{argument name="name"}"#
        for index in 0..<3 {
            let operation: SnippetOperation = index == 1 ? .edit : .create
            let commands = model.snippetOperations
            try await Task.sleep(for: .milliseconds(120))
            model.isActionsMenuPresented = true
            let menu = panel(LauncherActionsMenu(model: model, menuActions: commands.map(\.action)))
            defer { _ = teardown(menu) }
            try draw(menu)
            try await click(operation.action.localizedTitle, in: menu)
            guard let form = model.snippetForm else { throw StressFailure("Snippet form") }
            let window = panel(SnippetFormView(model: model, form: form))
            defer { _ = teardown(window) }
            try draw(window)
            try await wait("snippet text field") { form.editor != nil }
            form.draft.name = index == 2 ? "duplicate" : "visual-snippet"
            form.draft.keyword = ";visual"
            form.insert(index == 1 ? token : "Hello")
            try draw(window)
            try await click(L10n.text("保存"), in: window)
            if index == 2 {
                guard let error = form.error, error == app.snippetKeywordProblem(";visual"),
                      model.snippetForm === form, app.snippets.count == 1 else {
                    throw StressFailure("Duplicate warning lost or conflicting snippet saved")
                }
                model.closeForm()
            } else {
                guard model.snippetForm == nil else { throw StressFailure("Save failed") }
            }
        }
        model.setFilter(.snippets, query: "visual-snippet")
        model.searchSnippets()
        guard model.snippetRows.count == 1, let item = model.snippetRows.first, item.content.contains(token) else {
            throw StressFailure("Snippet filter or token")
        }
        let window = panel(SnippetBrowser(model: model))
        defer { _ = teardown(window) }
        try draw(window)
        for confirm in [false, true] {
            dialogs.confirm = confirm
            let removed = await app.confirmSnippetDeletion(item, in: window)
            guard removed == confirm, app.snippets.contains(item) != confirm else { throw StressFailure("Delete snippet") }
        }
        log("snippet create/edit, token, duplicate, filter, cancel/delete")
    }

    private static func notes(_ app: AppModel, _ dialogs: Dialog) async throws {
        let model = app.notepadModel
        let window = panel(NotepadView(model: model, deleteNote: { _ in }))
        defer { _ = teardown(window) }
        try draw(window)
        try await wait("note editor") { model.editor != nil }
        guard let editor = model.editor else { throw StressFailure("Missing editor") }
        var expected = [String: String]()
        for i in 0..<12 {
            try await click("notepad-new-note-button", in: window)
            try await wait("new note") { editor.string.isEmpty }
            let prefix = "visual-\(i)-"
            editor.insertText(prefix, replacementRange: NSRange(location: 0, length: 0))
            for _ in 0..<50 { editor.insertText("x", replacementRange: editor.selectedRange()) }
            editor.flushPendingEdit()
            guard let id = model.selectedNoteID else { throw StressFailure("Note creation") }
            expected[id] = prefix + String(repeating: "x", count: 50)
        }
        let ids = expected.keys.sorted()
        for i in 0..<60 {
            let id = ids[i % ids.count]
            model.selectNote(id: id)
            try await wait("replace editor") {
                window.contentView?.layoutSubtreeIfNeeded()
                return editor.string == expected[id]
            }
            editor.insertText("z", replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
            expected[id]?.append("z")
            if i.isMultiple(of: 10) {
                try await click("notepad-note-list-button", in: window)
                model.searchQuery = "visual-"
                guard model.filteredNotes.count == ids.count else { throw StressFailure("Search during edit") }
                model.closePicker()
            }
        }
        try await Task.sleep(for: .milliseconds(1400))
        model.flushPendingSave(wait: true)
        let persisted = model.store.loadState().notes
        guard persisted.count == expected.count, persisted.allSatisfy({ expected[$0.id] == $0.content }) else {
            throw StressFailure("Cross-note save or lost edit")
        }
        // Force SQLite to abort deletion while the current draft is still dirty.
        guard let current = model.selectedNoteID else { throw StressFailure("Lost current note") }
        try app.store.db.run("CREATE TEMP TRIGGER reject_clear BEFORE DELETE ON notepad_notes BEGIN SELECT RAISE(ABORT, 'fixture'); END")
        model.userDidEditText("dirty-on-failed-clear")
        guard !model.clearAllNotes() else { throw StressFailure("False clear success") }
        try app.store.db.run("DROP TRIGGER reject_clear")
        model.flushPendingSave(wait: true)
        guard model.store.note(id: current)?.content == "dirty-on-failed-clear" else { throw StressFailure("Draft discarded") }
        app.preferences.notepadEnabled = true
        let settings = panel(NotepadExtensionSettingsView(app: app), width: 900, height: 900)
        defer { _ = teardown(settings) }
        try draw(settings)
        for confirm in [false, true] {
            dialogs.confirm = confirm
            let before = dialogs.count
            try await click("notepad-clear-all-button", in: settings)
            try await wait("clear notes") { dialogs.count > before && model.notes.isEmpty == confirm }
        }
        try await Task.sleep(for: .milliseconds(1200))
        guard model.store.loadState().notes.isEmpty else { throw StressFailure("Resurrected notes") }
        log("notepad 12 notes, 672 insertions, 60 switches, 6 searches, SQLite verified, cancel/clear verified")
    }
}

#if ASKY_TEST_BUILT_APP
@testable import Asky
#endif
import AppKit
import Carbon.HIToolbox
import Contracts
import Foundation
import LocalStore
import Router
import SwiftUI
import Theme
import ToolService

@main @MainActor
enum NotepadRegression {
    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw NSError(
                domain: "NotepadRegression",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }
    }

    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited) // Suppress Launcher HUD windows during offscreen checks.
        Task { @MainActor in
            do {
                try await run()
                precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
                print("Notepad native regression passed, isActive=\(NSApp.isActive), Keychain.systemOperationCount=\(Keychain.systemOperationCount)")
                exit(0)
            } catch {
                fputs("Notepad regression failed: \(error.localizedDescription) (\(error))\n", stderr)
                exit(1)
            }
        }
        application.run()
    }

    private static var renderOutputDirectory: URL? {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--render-dir"), idx + 1 < args.count {
            return URL(fileURLWithPath: args[idx + 1], isDirectory: true)
        }
        return nil
    }

    private static func run() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("Asky-notepad-regression-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        try checkMenuShortcut(root: tempRoot.appendingPathComponent("menu-shortcut"))
        if CommandLine.arguments.contains("--app-menus-only") {
            try checkActions(root: tempRoot.appendingPathComponent("actions"))
            try await checkPickerScrolling(root: tempRoot.appendingPathComponent("picker-scroll"))
            try await checkInsertionIndicators(root: tempRoot.appendingPathComponent("carets"))
            return
        }
        try await checkPersistenceAndEmptyGuard(root: tempRoot.appendingPathComponent("persist", isDirectory: true))
        try await checkMultiNoteCRUDSearchAndEmptyStates(root: tempRoot.appendingPathComponent("crud", isDirectory: true))
        try await checkPendingEditorChanges(root: tempRoot.appendingPathComponent("editor"))
        try await checkImages(root: tempRoot.appendingPathComponent("images"))
        try checkActions(root: tempRoot.appendingPathComponent("actions", isDirectory: true))
        try await checkPickerScrolling(root: tempRoot.appendingPathComponent("picker-scroll"))
        try await checkHeadingCommands(root: tempRoot.appendingPathComponent("commands"))
        try await checkInsertionIndicators(root: tempRoot.appendingPathComponent("carets"))
        try await checkWindowSurfaceMultiScreenAndVisualRender(root: tempRoot.appendingPathComponent("window", isDirectory: true))
        try checkMarkdownEditorListsAndIMEGuard()
        try await checkSettingsHotKeyLauncherAndAssets(root: tempRoot.appendingPathComponent("integration", isDirectory: true))
    }

    // MARK: - 1. Persistence & Empty-Note Guard

    private static func checkPersistenceAndEmptyGuard(root: URL) async throws {
        let store = try LocalStore(root: root)
        let model = NotepadModel(store: store)
        try require(model.notes.isEmpty && model.selectedNoteID == nil && model.draftText.isEmpty,
                    "Fresh NotepadModel must start empty")
        try require(!model.showingPostDeleteEmptyState,
                    "Fresh NotepadModel must show blank editor directly, not post-delete empty state")

        // Opening, flushing, and hiding with no input must leave 0 persisted notes.
        await model.prepareForShow()
        model.flushPendingSave(wait: true)
        model.handleWindowWillHide()
        try require(NotepadStore(store: store).notes().isEmpty,
                    "Closing without typing must persist zero empty notes")

        // First non-empty input lazily creates and persists a note.
        let initialContent = "# Meeting Notes\nAction items for Q4"
        model.userDidEditText(initialContent)
        guard let createdID = model.selectedNoteID else {
            throw NSError(domain: "NotepadRegression", code: 2, userInfo: [NSLocalizedDescriptionKey: "Expected lazy note creation"])
        }
        try require(model.noteCount == 1, "Expected 1 note after first input")
        try require(model.activeNoteTitle == "Meeting Notes", "derivedTitle must strip leading heading marker")

        // Persist window frame and reload in a fresh store/model instance.
        let savedRect = NSRect(x: 140, y: 180, width: 510, height: 560)
        model.saveWindowFrameNow(savedRect)
        model.flushPendingSave(wait: true)

        let reopenedStore = try LocalStore(root: root)
        let reopenedModel = NotepadModel(store: reopenedStore)
        try require(reopenedModel.noteCount == 1, "Reloaded model must restore saved note")
        try require(reopenedModel.selectedNoteID == createdID, "Reloaded model must restore lastSelectedNoteID")
        try require(reopenedModel.draftText == initialContent, "Reloaded model must restore exact content")
        let restoredFrame = reopenedModel.savedWindowFrame()
        try require(restoredFrame == NotepadWindowRect(x: 140, y: 180, width: 510, height: 560),
                    "Reloaded model must restore exact saved window frame")
        let changes = try reopenedStore.db.scalarInt("SELECT total_changes()")
        reopenedModel.scheduleSaveWindowFrame(savedRect.offsetBy(dx: 1, dy: 0))
        reopenedModel.scheduleSaveWindowFrame(savedRect)
        reopenedModel.userDidEditText("autosave")
        try await Task.sleep(for: .milliseconds(400))
        try require(try reopenedStore.db.scalarInt("SELECT total_changes()") == changes,
                    "Returning to the saved frame and typing for less than one second must not write")
        reopenedModel.saveWindowFrameNow(savedRect)
        try require(try reopenedStore.db.scalarInt("SELECT total_changes()") == changes,
                    "Hiding at the saved frame must skip a redundant write")
        for _ in 0..<50 {
            if reopenedModel.store.notes().first?.content == "autosave" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(reopenedModel.store.notes() == reopenedModel.notes, "Debounced save must persist the live edit timestamp")
        reopenedModel.userDidEditText("flush on hide")
        reopenedModel.handleWindowWillHide()
        for _ in 0..<50 where reopenedModel.store.notes().first?.content != "flush on hide" {
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(reopenedModel.store.notes().first?.content == "flush on hide", "Hide must enqueue the last edit immediately")
        print("1. Persistence and empty-note guard passed")
    }

    // MARK: - 2. Multi-Note CRUD, Search, Sorting & Empty States

    private static func checkMultiNoteCRUDSearchAndEmptyStates(root: URL) async throws {
        let store = try LocalStore(root: root)
        let model = NotepadModel(store: store)

        model.userDidEditText("# Alpha Plan\nFirst body text")
        guard let firstID = model.selectedNoteID else { fatalError("missing firstID") }
        try await Task.sleep(for: .milliseconds(20))

        // ⌘N starts a fresh draft without overwriting Note 1.
        model.prepareForNewNote()
        try require(model.selectedNoteID == nil && model.draftText.isEmpty, "prepareForNewNote must clear draft")
        try require(model.noteCount == 1, "prepareForNewNote alone must not create an empty note")

        model.userDidEditText("- [ ] Beta Checklist\n包含中文搜索关键词")
        guard let secondID = model.selectedNoteID else { fatalError("missing secondID") }
        try require(secondID != firstID && model.noteCount == 2, "Second note must have distinct ID")
        try require(model.notes.first?.id == secondID, "Notes must be sorted by updatedAt desc")
        try require(model.activeNoteTitle == "Beta Checklist", "derivedTitle must strip task list marker")

        // Pending edit on Note 2 must flush cleanly before switching to Note 1.
        let editedSecond = "- [x] Beta Checklist\n包含中文搜索关键词\nUpdated before switch"
        model.userDidEditText(editedSecond)
        let nonceBeforeSwitch = model.editorDocumentNonce
        model.selectNote(id: firstID)
        try require(model.selectedNoteID == firstID, "selectNote must switch active note")
        try require(model.draftText == "# Alpha Plan\nFirst body text", "Target note must load without cross-contamination")
        try require(model.editorDocumentNonce != nonceBeforeSwitch, "Switching notes must bump editorDocumentNonce")
        try require(model.notes.first(where: { $0.id == secondID })?.content == editedSecond,
                    "Previous note edits must flush synchronously before switching")

        // Marker-only note must display localized untitled placeholder.
        try await Task.sleep(for: .milliseconds(20))
        model.prepareForNewNote()
        model.userDidEditText("###   \n> \n- [ ] ")
        guard let blankID = model.selectedNoteID else { fatalError("missing blankID") }
        try require(model.selectedNote?.derivedTitle == nil, "Marker-only note must have nil derivedTitle")
        try require(model.activeNoteTitle == L10n.text("空白笔记", table: .notepad),
                    "Marker-only note must display localized untitled title")

        // Verify stripping of ordered list, unordered list, blockquote markers.
        let orderedItem = NoteItem(content: "1. Ordered Title\nDetail line")
        let quoteItem = NoteItem(content: "> Quoted Heading\nMore")
        let bulletItem = NoteItem(content: "- Bullet Title\nSub")
        try require(orderedItem.derivedTitle == "Ordered Title", "Ordered marker strip failed")
        try require(quoteItem.derivedTitle == "Quoted Heading", "Blockquote marker strip failed")
        try require(bulletItem.derivedTitle == "Bullet Title", "Bullet marker strip failed")

        // ⌘P live search (case-insensitive English + Chinese across title and body) and keyboard navigation.
        model.openNoteList()
        try require(model.isNoteListOpen, "openNoteList must open overlay")
        model.searchQuery = "alpha"
        try require(model.filteredNotes.map(\.id) == [firstID], "Case-insensitive English search failed")
        model.searchQuery = "中文搜索"
        try require(model.filteredNotes.map(\.id) == [secondID], "Chinese body search failed")
        model.searchQuery = ""
        try require(model.filteredNotes.count == 3, "Clearing query must restore all 3 notes")

        let pinned = model.filteredNotes.last!
        model.togglePin(id: pinned.id)
        try require(model.filteredNotes.first?.id == pinned.id && model.listSelectionIndex == 0,
                    "Pinning should move both note and highlight to the top")
        model.togglePin(id: pinned.id)
        try require(model.listSelectionIndex == 2 && model.filteredNotes.last?.id == pinned.id,
                    "Unpinning should restore chronological order and retain highlight")
        let activeID = model.selectedNoteID
        model.searchQuery = "alpha"
        model.togglePin(id: firstID)
        model.togglePin(id: firstID)
        model.togglePin(id: firstID)
        try require(model.filteredNotes.first?.isPinned == true && model.searchQuery == "alpha" &&
                    model.selectedNoteID == activeID, "Rapid pin changes must preserve the filter and editor")
        model.flushPendingSave(wait: true)
        try require(model.store.notes().first?.id == firstID && model.store.notes().first?.isPinned == true,
                    "Flushing must preserve the final pin state")
        model.togglePin(id: firstID)
        model.searchQuery = ""
        model.listSelectionIndex = 0
        model.moveListSelection(delta: 1)
        try require(model.listSelectionIndex == 1, "Down navigation failed")
        model.moveListSelection(delta: -1)
        try require(model.listSelectionIndex == 0, "Up navigation failed")
        model.moveListSelection(delta: 2)
        let targetID = model.filteredNotes[model.listSelectionIndex].id
        model.openHighlightedListNote()
        try require(!model.isNoteListOpen && model.selectedNoteID == targetID,
                    "Enter on highlighted row must open note and close list")

        model.openNoteList()
        model.closePicker()
        try require(!model.isNoteListOpen, "Esc/closePicker must close list")

        // Deleting a non-selected note preserves selectedNoteID and persisted lastSelectedNoteID.
        let orderBeforeDelete = model.notes.map(\.id)
        try require(orderBeforeDelete.count == 3, "Expected 3 notes before deletion")
        model.selectNote(id: orderBeforeDelete[0])
        try require(model.performDelete(id: orderBeforeDelete[2]), "Deleting an existing note must succeed")
        try require(model.toast == StatusToast(message: L10n.text("已删除笔记", table: .notepad), kind: .success),
                    "Deleting a note must show a success toast")
        try require(model.selectedNoteID == orderBeforeDelete[0],
                    "Deleting a non-selected note must preserve active selection immediately")
        model.flushPendingSave(wait: true)
        try require(NotepadStore(store: store).loadState().lastSelectedNoteID == orderBeforeDelete[0],
                    "Deleting a non-selected note must preserve persisted selection after queued writes")

        // Recreate third note so we can test deleting selected first, selected last, and final remaining note.
        model.prepareForNewNote()
        model.userDidEditText("Third note for delete sequence")
        let threeIDs = model.notes.map(\.id)
        try require(threeIDs.count == 3, "Expected 3 notes before deletion sequence")
        model.selectNote(id: threeIDs[0])
        model.performDelete(id: threeIDs[0])
        try require(model.selectedNoteID == threeIDs[1] && model.noteCount == 2,
                    "Deleting first note must select next note")

        let remainingTwo = model.notes.map(\.id)
        model.selectNote(id: remainingTwo[1])
        model.performDelete(id: remainingTwo[1])
        try require(model.selectedNoteID == remainingTwo[0] && model.noteCount == 1,
                    "Deleting last item must select previous note")

        model.performDelete(id: remainingTwo[0])
        try require(model.notes.isEmpty && model.selectedNoteID == nil && model.showingPostDeleteEmptyState,
                    "Deleting final note must enter post-delete empty state")
        try require(model.toast == StatusToast(message: L10n.text("已删除笔记", table: .notepad), kind: .success),
                    "Deleting final note must keep the delete toast visible")
        model.handleWindowWillHide()
        try require(model.toast == nil, "Hiding the Notepad window must clear any active toast")

        // ⌘N from post-delete empty state still creates a fresh note.
        model.prepareForNewNote()
        try require(!model.showingPostDeleteEmptyState, "prepareForNewNote must exit post-delete empty state")
        model.userDidEditText("Reborn note")
        try require(model.noteCount == 1 && model.draftText == "Reborn note", "Creating note after empty state failed")

        // clearAllNotes empties all notes while preserving window frame.
        model.saveWindowFrameNow(NSRect(x: 200, y: 210, width: 480, height: 500))
        model.clearAllNotes()
        try require(model.noteCount == 0 && model.selectedNoteID == nil && model.draftText.isEmpty,
                    "clearAllNotes must reset all notes and draft")
        try require(model.savedWindowFrame() == NotepadWindowRect(x: 200, y: 210, width: 480, height: 500),
                    "clearAllNotes must preserve saved window frame")
        _ = blankID
        print("2. Multi-note CRUD, search, sorting and empty states passed")
    }

    private static func checkPendingEditorChanges(root: URL) async throws {
        let model = NotepadModel(store: try LocalStore(root: root))
        let editor = NotepadTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 400))
        let coordinator = NotepadEditorView.Coordinator(allowsAutoFocus: false, onTextChange: model.userDidEditText)
        editor.delegate = coordinator
        coordinator.textView = editor
        model.editor = editor
        defer { withExtendedLifetime(coordinator) {} }
        editor.replaceEntireDocument("")
        for char in "rapid" { editor.insertText(String(char), replacementRange: editor.selectedRange()) }
        try require(editor.hasPendingEdit && model.notes.isEmpty, "Typing should coalesce before serialization")
        model.openActions()
        try require(model.draftText == "rapid" && !editor.hasPendingEdit, "Menu must see the live draft")
        model.closePicker()
        editor.insertText(" edit", replacementRange: editor.selectedRange())
        model.prepareForNewNote()
        editor.replaceEntireDocument("")
        editor.insertText("second", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(300))
        try require(model.notes.map(\.content) == ["second", "rapid edit"], "Debounce crossed a document boundary")
        model.handleWindowWillHide()
        await model.prepareForShow()
        try require(model.draftText == "second", "Queued writes must preserve selection across hide and reopen")

        func composeAfterCommit() throws {
            editor.replaceEntireDocument(model.draftText)
            editor.insertText("中文", replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
            editor.setMarkedText("pinyin", selectedRange: NSRange(location: 6, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.flushPendingEdit()
            try require(editor.hasMarkedText() && !model.draftText.hasSuffix("中文"),
                        "Debounced flush must leave active composition untouched")
        }
        let firstID = model.notes.last!.id
        let secondID = model.selectedNoteID!
        try composeAfterCommit()
        model.selectNote(id: firstID)
        try require(!editor.hasPendingEdit && model.notes.first { $0.id == secondID }?.content == "second中文",
                    "Switching notes must preserve the commit and discard the preedit")
        try composeAfterCommit()
        model.prepareForNewNote()
        try require(!editor.hasPendingEdit && model.notes.first { $0.id == firstID }?.content == "rapid edit中文",
                    "Creating a note must preserve the previous commit")
        try composeAfterCommit()
        model.handleWindowWillHide()
        try require(!editor.hasPendingEdit && editor.markdownString == "中文", "Hide must remove marked syllables")
        await model.prepareForShow()
        try require(model.draftText == "中文" && Set(model.notes.map(\.content)) == ["second中文", "rapid edit中文", "中文"],
                    "All three committed edits must survive a reload without pinyin")
        model.prepareForNewNote()
        try composeAfterCommit()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        model.perform(.copyMarkdown, pasteboard: pasteboard)
        try require(pasteboard.string(forType: .string) == "中文", "Actions must flush before checking availability")
        model.flushPendingSave(wait: true)

        editor.replaceEntireDocument("first\n\nother\n\n~~~swift\nlet value = 1\n~~~\n\nend")
        let start = editor.markdown.blocks.first!.start
        editor.insertText("abc", replacementRange: NSRange(location: 0, length: 0))
        try require(editor.markdown.blocks.first?.start == start + 3, "Edit must shift later code blocks")
        editor.insertText("x", replacementRange: NSRange(location: start + 4, length: 0))
        let incremental = editor.markdown.blocks
        editor.applyTypographyToStorage()
        try require(editor.markdown.blocks == incremental, "Incremental code block metadata diverged")
        editor.discardPendingEdit()

        for separator in ["\u{2028}", "\u{2029}"] {
            editor.replaceEntireDocument("code\(separator)body")
            let style = NotepadBlockStyle(.codeBlock(id: "unicode", language: nil))
            editor.textStorage!.addAttribute(.notepadBlock, value: style, range: NSRange(location: 0, length: 5))
            editor.applyTypographyToStorage()
            let blocks = editor.markdown.blocks
            editor.markdown.render(in: editor, editedRange: NSRange(location: 7, length: 1))
            try require(blocks.count == 1 && editor.markdown.blocks == blocks,
                        "A Unicode separator must not drop the preceding code block")
        }
    }

    private static func checkImages(root: URL) async throws {
        let model = NotepadModel(store: try LocalStore(root: root))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = NotepadTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 600))
        let window = NSWindow(contentRect: editor.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = editor
        editor.isRichText = true
        editor.allowsUndo = true
        editor.images = model.images
        editor.replaceEntireDocument("📷杭州")
        editor.setSelectedRange(NSRange(location: 2, length: 2))
        board.setString("plain", forType: .string)
        try require(!editor.pasteImage(from: board), "Text paste must fall through")
        board.clearContents()
        guard let data = NSImage(named: "ShareCardBackdropLight")?.tiffRepresentation else {
            throw CocoaError(.fileReadUnknown)
        }
        board.setData(data, forType: .tiff)
        board.setString("A\tB", forType: .string)
        try require(!editor.pasteImage(from: board), "Spreadsheet text wins over TIFF")
        board.clearContents()
        let textFile = root.appending(path: "note.md")
        try "notes".write(to: textFile, atomically: true, encoding: .utf8)
        board.setString(textFile.absoluteString, forType: .fileURL)
        board.setData(data, forType: .tiff)
        try require(!editor.pasteImage(from: board), "Finder file icons are not inline images")
        let other = NotepadTextView(frame: editor.frame)
        other.replaceEntireDocument("")
        try require(other.pasteMarkdownOrPlainText(from: board) && other.string == textFile.lastPathComponent,
                    "Finder non-image paste must fall back to the filename")
        board.clearContents()
        board.setData(data, forType: .tiff)
        try require(editor.pasteImage(from: board), "Image paste must be recognized")
        let source = editor.markdownString
        try require(source.hasPrefix("📷\n![") && source.hasSuffix(")\n") && !source.contains("杭州"),
                    "Pasting an image must replace the selected text with its Markdown reference: \(source.debugDescription)")
        try require(!editor.string.contains("NotepadImages/"),
                    "Editor buffer must store native NSTextAttachment rather than raw image Markdown")
        try require(editor.imageAttachmentLocations().count == 1,
                    "Pasting an image must insert a single atomic NotepadImageAttachment")
        editor.undoManager?.undo()
        try require(editor.markdownString == "📷杭州", "Image insertion must undo as one edit")
        editor.undoManager?.redo()
        try require(editor.markdownString == source, "Image insertion redo lost the reference")

        // Atomic image interactions: select, Backspace delete, Undo, Return below, IME after/before image.
        if let imgLoc = editor.imageAttachmentLocations().first {
            // Selecting the image attachment and pressing Backspace deletes the image cleanly.
            editor.setSelectedRange(NSRange(location: imgLoc, length: 1))
            editor.deleteBackward(nil)
            try require(editor.imageAttachmentLocations().isEmpty && editor.markdownString == "📷\n",
                        "Backspace on selected image attachment must delete it cleanly: \(editor.markdownString.debugDescription)")
            editor.undoManager?.undo()
            try require(editor.markdownString == source && editor.imageAttachmentLocations().count == 1,
                        "Undo must restore the image attachment cleanly")

            // Return on selected image inserts a new line below without erasing the image.
            editor.setSelectedRange(NSRange(location: imgLoc, length: 1))
            editor.insertNewline(nil)
            try require(editor.imageAttachmentLocations().count == 1 && editor.markdownString.contains(")\n\n"),
                        "Return on selected image must create a line below without erasing the image")
            editor.undoManager?.undo()
            try require(editor.markdownString == source, "Undo after Return on selected image must restore source")

            // Typing or Chinese IME right after or before an image attachment must never break the image.
            editor.setSelectedRange(NSRange(location: imgLoc + 1, length: 0))
            editor.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.insertText("你好", replacementRange: NSRange(location: NSNotFound, length: 0))
            try require(editor.imageAttachmentLocations().count == 1 && editor.markdownString.contains(")\n你好"),
                        "IME commit after image attachment must stay on its own line: \(editor.markdownString.debugDescription)")
            editor.replaceEntireDocument(source)
            if let loc2 = editor.imageAttachmentLocations().first {
                editor.setSelectedRange(NSRange(location: loc2, length: 0))
                editor.setMarkedText("qian", selectedRange: NSRange(location: 4, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                editor.insertText("前", replacementRange: NSRange(location: NSNotFound, length: 0))
                try require(editor.imageAttachmentLocations().count == 1 && editor.markdownString.contains("前\n!["),
                            "IME commit before image attachment must stay on its own line: \(editor.markdownString.debugDescription)")
            }
            editor.replaceEntireDocument(source)
        }

        let file = root.appendingPathComponent("sample.tiff")
        try data.write(to: file)
        board.clearContents()
        board.writeObjects([file as NSURL])
        editor.replaceEntireDocument("📷\n")
        editor.setSelectedRange(NSRange(location: editor.textStorage?.length ?? 0, length: 0))
        try require(editor.acceptableDragTypes.contains(.fileURL) && editor.readSelection(from: board, type: .fileURL)
                    && editor.markdownString.contains("NotepadImages/"), "A dragged image must be copied into the note library")
        let imported = editor.markdownString
        try FileManager.default.removeItem(at: file)
        model.userDidEditText(imported)
        let original = model.selectedNoteID!
        model.perform(.duplicate)
        model.performDelete(id: original)
        let restored = NotepadModel(store: try LocalStore(root: root))
        editor.images = restored.images
        editor.replaceEntireDocument(restored.draftText)
        try require(restored.draftText == imported && editor.imageAttachmentLocations().count == 1,
                    "The duplicate must reload the image attachment after deleting the original")
        try require(restored.images.preview(for: "../private.png") == nil &&
                    restored.images.preview(for: "https://example.com/image.jpg") == nil,
                    "Pasted Markdown cannot read arbitrary files or fetch remote images")
        let path = String(imported.split(separator: "(").last!.prefix(while: { $0 != ")" }))
        for _ in 0..<100 {
            if let img = restored.images.preview(for: path), img !== NotepadImages.loadingPlaceholder { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let preview = restored.images.preview(for: path), preview !== NotepadImages.loadingPlaceholder else {
            throw NSError(domain: "NotepadRegression", code: 11)
        }
        if let loc = editor.imageAttachmentLocations().first,
           let att = editor.textStorage?.attribute(.attachment, at: loc, effectiveRange: nil) as? NotepadImageAttachment {
            try require(att.previewImage === preview,
                        "Cold decode must replace the placeholder in the live attachment")
        } else {
            throw NSError(domain: "NotepadRegression", code: 11)
        }
        restored.clearAllNotes()
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("NotepadImages").path)
        try require(files.isEmpty, "Clearing all notes must remove their images")

        // Deleting a non-selected note must immediately clean up its unreferenced images on disk.
        let orphanModel = NotepadModel(store: try LocalStore(root: root))
        let orphanRef = try orphanModel.images.save(data)
        orphanModel.userDidEditText(orphanRef)
        let noteWithImg = orphanModel.selectedNoteID!
        orphanModel.prepareForNewNote()
        orphanModel.userDidEditText("Active note without images")
        orphanModel.performDelete(id: noteWithImg, showFeedback: false)
        let afterOrphanDelete = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("NotepadImages").path)
        try require(afterOrphanDelete.isEmpty,
                    "Deleting a non-selected note must remove its unreferenced images immediately: \(afterOrphanDelete)")

        // Multi-image drop must insert all images on separate lines in one undoable edit.
        let file1 = root.appendingPathComponent("drop1.tiff")
        let file2 = root.appendingPathComponent("drop2.tiff")
        try data.write(to: file1)
        try data.write(to: file2)
        board.clearContents()
        board.writeObjects([file1 as NSURL, file2 as NSURL])
        editor.images = orphanModel.images
        editor.replaceEntireDocument("多图")
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        try require(editor.pasteImage(from: board) && editor.imageAttachmentLocations().count == 2,
                    "Dropping multiple images must insert every image attachment: \(editor.markdownString.debugDescription)")
        editor.undoManager?.undo()
        try require(editor.markdownString == "多图", "Multi-image drop must undo cleanly")
        try? FileManager.default.removeItem(at: file1)
        try? FileManager.default.removeItem(at: file2)
        orphanModel.clearAllNotes()
        print("Image paste, undo, reload and cleanup passed")
    }

    private static func checkActions(root: URL) throws {
        let model = NotepadModel(store: try LocalStore(root: root))
        model.openActions()
        try require(model.picker == .actions && !model.canPerform(.duplicate) && !model.canPerform(.back),
                    "A blank note cannot be duplicated or navigated back")
        let items = model.windowMenuItems
        try require(items.count == 11 && items.map(\.shortcut) == NotepadAction.allCases.map { $0.shortcut }
                    && items.prefix(7).allSatisfy { $0.group == .window }
                    && items.suffix(4).allSatisfy { $0.group == .editing }, "Note command order and shortcuts")
        for term in [L10n.text("复制笔记链接", table: .notepad), "⇧⌘D"] {
            let matches = LauncherAppMenuCatalog.filteredItems(query: term, actions: .preview, windowItems: items)
            try require(matches.map(\.id) == ["note-copyLink"] && matches[0].disabled, "Search disabled note commands")
        }
        model.perform(.new)
        let source = "`ytag`打撒的\n**Hello** [Asky](https://example.com)"
        model.userDidEditText(source)
        let original = model.selectedNoteID
        try require(model.activeNoteTitle == "ytag打撒的" && NotepadMarkdown.plainText(source).contains("Hello Asky"),
                    "The header, list and plain-text copy must not expose Markdown delimiters")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        model.perform(.copyMarkdown, pasteboard: board)
        try require(model.toast == StatusToast(message: L10n.text("复制成功"), kind: .success), "Missing Markdown copy toast")
        model.clearToast()
        try require(board.string(forType: .string) == source, "Markdown copy changed the source")
        model.perform(.copyText, pasteboard: board)
        try require(model.toast?.message == L10n.text("复制成功"), "Missing text copy toast")
        model.clearToast()
        try require(board.string(forType: .string)?.contains("Hello Asky") == true, "Plain copy kept the link markup")
        model.perform(.copyLink, pasteboard: board)
        try require(model.toast?.message == L10n.text("复制成功"), "Missing note link copy toast")
        try require(board.string(forType: .string) == "asky://note/" + (original ?? ""), "Link must point at the active note")
        model.perform(.duplicate)
        let copy = model.selectedNoteID
        try require(copy != original && model.noteCount == 2 && model.draftText == source,
                    "Duplicating must create a separate note with intact Markdown")
        model.perform(.pin)
        try require(model.selectedNote?.isPinned == true, "Pin command must keep the current note")
        model.perform(.back)
        try require(model.selectedNoteID == original && model.canPerform(.forward), "Back navigation lost selection")
        model.perform(.forward)
        try require(model.selectedNoteID == copy && !model.canPerform(.forward), "Forward navigation lost selection")
        var prompt = ""
        model.onAddToChat = { prompt = $0 }
        model.perform(.chat)
        try require(prompt == source, "AI draft handoff must preserve the original note")
        model.perform(.back)
        if let copy { model.performDelete(id: copy) }
        try require(!model.canPerform(.forward), "Deleted notes must be removed from navigation history")
        model.perform(.browse)
        try require(model.isNoteListOpen, "Browse should open the note list")
        let old = NotepadWindowRect(x: 5, y: 5, width: 460, height: 520)
        let custom = NotepadWindowRect(x: 5, y: 5, width: 490, height: 580)
        try require(NotepadWindowController.adjustedFrame(old)?.height == 620 &&
                    NotepadWindowController.adjustedFrame(custom) == custom, "Preserve user-resized windows")
        print("Note commands, history, draft handoff and window migration passed")
    }

    // MARK: - 3. Window Surface, Multi-Screen Clamping & Offscreen Visual Render

    // Let AppKit create its real insertion indicator without ordering a window onscreen.
    private final class OffscreenEditingPanel: NSPanel {
        override var isKeyWindow: Bool { true }
    }

    private static func checkMenuShortcut(root: URL) throws {
        let app = try AppModel(root: root)
        let controller = NotepadWindowController(app: app)
        let panel = controller.preparePanelForTesting()
        defer { controller.releaseIfHidden() }
        let model = app.notepadModel
        let toggle = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "K",
            charactersIgnoringModifiers: "K", isARepeat: false, keyCode: UInt16(kVK_ANSI_K))!
        model.openNoteList()
        try require(panel.handleKey(toggle) && model.picker == .actions && !model.isNoteListOpen, "⇧⌘K replaces note picker")
        try require(panel.handleKey(toggle) && model.picker == nil, "⇧⌘K closes action menu")
        model.openActions()
        let previousFocus = model.editorFocusNonce
        model.perform(.browse)
        try require(model.isNoteListOpen && model.editorFocusNonce == previousFocus, "Browse must keep focus in the picker")
        model.closePicker()
        try require(!panel.isVisible && !NSApp.isActive, "Menu shortcut must leave the panel unordered")
    }

    private static func checkPickerScrolling(root: URL) async throws {
        let model = NotepadModel(store: try LocalStore(root: root))
        for index in 0..<24 { _ = try model.store.createNote(content: "Sample \(index)") }
        await model.prepareForShow()
        let size = NSSize(width: 340, height: 320)
        let panel = OffscreenEditingPanel(contentRect: NSRect(origin: .zero, size: size),
                                          styleMask: NotepadPanel.windowStyle, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: NotepadView(model: model, deleteNote: { _ in })
            .frame(width: size.width, height: size.height).ignoresSafeArea())
        panel.contentView = host
        func pickerScroll(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll !== model.editor?.enclosingScrollView,
               let document = scroll.documentView, document.bounds.height > scroll.contentSize.height {
                return scroll
            }
            for child in view.subviews {
                if let scroll = pickerScroll(in: child) { return scroll }
            }
            return nil
        }

        for picker in [NotepadModel.Picker.notes, .actions] {
            if picker == .notes { model.openNoteList() } else { model.openActions() }
            try await Task.sleep(for: .milliseconds(350))
            host.layoutSubtreeIfNeeded()
            guard let scroll = pickerScroll(in: host), let document = scroll.documentView else {
                throw CocoaError(.coderValueNotFound)
            }
            try require(!panel.isVisible && !NSApp.isActive, "Picker test must stay offscreen")
            if picker == .notes {
                try require(abs(document.bounds.height - CGFloat(model.noteCount * 64) - 2 * AgentMenuLayout.padding) < 1,
                            "Expected only notes and two shared menu insets, got height \(document.bounds.height)")
            }
            let focus = model.actionFocus
            let actions = LauncherAppMenuCatalog.filteredItems(query: "", actions: .preview, windowItems: model.windowMenuItems)
            func move(_ delta: Int) {
                if picker == .notes { model.moveListSelection(delta: delta); return }
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: delta < 0 ? 126 : 125)!
                for _ in 0..<abs(delta) { focus.moveFocus(event, items: actions) }
            }
            func highlight(_ index: Int) {
                if picker == .notes { model.listSelectionIndex = index } else { focus.selectedIndex = index }
            }
            var selected: Int { picker == .notes ? model.listSelectionIndex : focus.selectedIndex }
            var revision: Int { picker == .notes ? Int(model.listScrollRevision) : focus.actionNavigation.revision }
            if picker == .actions {
                let width = AppMenuWidth.preferred(for: actions)
                try require(actions.count == 20 && actions.last?.id == "quit" && width <= 324 && scroll.contentSize.width == width
                            && abs(scroll.contentSize.height + LauncherActionsSearchFooter.totalHeight - 280) <= 1,
                            "Twenty actions must fit the smallest window above the search footer")
            }
            move(picker == .notes ? model.noteCount : actions.count)
            try await Task.sleep(for: .milliseconds(200))
            let bottom = scroll.documentVisibleRect
            try require(bottom.minY > 0 && bottom.maxY >= document.bounds.maxY - 1,
                        "Keyboard must reveal the last \(picker) row and bottom inset: \(bottom) in \(document.bounds)")
            // Simulate highlight changes as rows pass the pointer, including the old top snap.
            for index in [1, 0, 2, 0] {
                highlight(index)
                try await Task.sleep(for: .milliseconds(60))
                try require(scroll.documentVisibleRect == bottom, "Hover scrolled \(picker) away from \(bottom)")
            }
            let before = revision
            move(-1)
            try await Task.sleep(for: .milliseconds(200))
            try require(selected == 0 && revision == before &&
                        scroll.documentVisibleRect == bottom, "Up at the first row must preserve the wheel position")
            highlight(1)
            move(-1)
            try await Task.sleep(for: .milliseconds(200))
            try require(selected == 0 && scroll.documentVisibleRect.minY < 1,
                        "Moving up from the second row must reveal the first row")
            // Leave the first row partially visible, as when a wheel gesture stops near the top.
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 20))
            scroll.reflectScrolledClipView(scroll.contentView)
            highlight(1)
            try await Task.sleep(for: .milliseconds(60))
            highlight(0)
            try await Task.sleep(for: .milliseconds(160))
            try require(abs(scroll.documentVisibleRect.minY - 20) < 1,
                        "Highlighting a partially visible first row must not snap \(picker) to the top")
        }
        // A query with only a disabled result must leave no activatable selection.
        let focus = model.actionFocus
        focus.query = "⌘]"
        try await Task.sleep(for: .milliseconds(160))
        try require(focus.selectedIndex == -1, "No forward history on a fresh session")
        focus.query = "community"
        try await Task.sleep(for: .milliseconds(160))
        try require(focus.selectedIndex == 0, "Filtering must reset to the first available row")
        focus.query = ""
        try await Task.sleep(for: .milliseconds(160))
        try require(pickerScroll(in: host)?.documentVisibleRect.minY == 0, "Clearing search must reset the list")
        print("Note and action picker scrolling passed")
    }

    /// Snapshot the transparent document itself. Alpha isolates actual ink and decoration
    /// pixels from the frosted window, including the area outside the text container.
    private static func checkBlockPixels(_ editor: NotepadTextView) throws {
        guard let layout = editor.layoutManager as? NotepadLayoutManager, let container = editor.textContainer,
              let storage = editor.textStorage else { throw CocoaError(.coderValueNotFound) }
        let origin = editor.textContainerOrigin
        let left = origin.x + container.lineFragmentPadding
        let height = layout.defaultLineHeight(for: NotepadTextView.editorFont)
        let original = editor.editorScheme
        let appearance = editor.appearance
        defer {
            editor.editorScheme = original
            editor.appearance = appearance
            editor.replaceEntireDocument("")
        }
        func hasLanguageAnchor(_ view: NSView) -> Bool {
            view is SettingsChoiceAnchorView || view.subviews.contains(where: { hasLanguageAnchor($0) })
        }
        func snapshot() throws -> NSBitmapImageRep {
            layout.ensureLayout(for: container)
            editor.layoutSubtreeIfNeeded()
            let rect = editor.bounds
            guard let rep = editor.bitmapImageRepForCachingDisplay(in: rect) else { throw CocoaError(.coderInvalidValue) }
            editor.cacheDisplay(in: rect, to: rep)
            return rep
        }
        func caret(at offset: Int) throws -> CGRect {
            editor.setSelectedRange(NSRange(location: offset, length: 0))
            editor.updateInsertionPointStateAndRestartTimer(false)
            editor.layoutSubtreeIfNeeded()
            guard let indicator = editor.subviews.compactMap({ $0 as? NSTextInsertionIndicator }).first else {
                throw CocoaError(.coderValueNotFound)
            }
            return indicator.frame
        }
        func alpha(_ image: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) -> CGFloat {
            let scale = CGFloat(image.pixelsWide) / image.size.width
            return image.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? 0
        }
        func checkBar(_ image: NSBitmapImageRep, first: CGRect, last: CGRect) throws {
            let top = first.minY - NotepadMarkdown.quoteVerticalPadding
            let bottom = last.maxY + NotepadMarkdown.quoteVerticalPadding
            let x = left + MarkdownTextStyle.quoteWidth / 2
            for (y, sign) in [(top, CGFloat(1)), (bottom, CGFloat(-1))] {
                let inside = y + sign * 0.25
                try require(alpha(image, x, inside) > 0.15 && alpha(image, left, inside) < 0.12 &&
                            alpha(image, x, y - sign * 0.25) < 0.01 &&
                            alpha(image, x + 6, inside) > 0.02 && alpha(image, x + 6, y - sign * 0.25) < 0.01,
                            "Clipped or offset quote cap/gradient at \(y) in \(editor.string.prefix(25)): \(alpha(image,x,inside)), \(alpha(image,left,inside)), \(alpha(image,x+6,inside))")
            }
        }
        let wrapped = String(repeating: "换行 Wrap 中文 ", count: 6)
        for scheme in [ColorScheme.light, .dark] {
            editor.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            editor.editorScheme = scheme
            for token in ["> ", "[] ", "[x] "] {
                for start in ["", "上一段\n"] {
                    editor.replaceEntireDocument(start)
                    editor.setSelectedRange(NSRange(location: storage.length, length: 0))
                    editor.insertText(token, replacementRange: editor.selectedRange())
                    let bar = try caret(at: storage.length)
                    let image = try snapshot()
                    if token == "> " {
                        try checkBar(image, first: bar, last: bar)
                    } else {
                        let point = CGPoint(x: left + DSSizing.checkbox / 2, y: bar.midY)
                        let before = editor.explicitPendingBlock
                        try require(editor.toggleTask(at: point) && editor.explicitPendingBlock == before?.toggledTask(),
                                    "Empty task must toggle at the painted center")
                    }
                }
            }
            for text in ["", "中文", "English", "混排 Kit", wrapped] {
                for prefix in ["> ", "- [ ] ", "- [x] ", "- ", "12. ", "# ", "## ", "### ", ""] {
                    editor.replaceEntireDocument(prefix + text + "\n尾行")
                    layout.ensureLayout(for: container)
                    let first = try caret(at: 0)
                    let glyph = layout.glyphIndexForCharacter(at: 0)
                    let last = layout.glyphIndexForCharacter(at: (text as NSString).length)
                    let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                    let end = layout.lineFragmentUsedRect(forGlyphAt: last, effectiveRange: nil)
                    let font = editor.markdown.caretFont(in: editor, at: 0)
                    let lineHeight = layout.defaultLineHeight(for: font)
                    let paragraph = storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
                    let image = try snapshot()
                    let expectedX = left + (paragraph?.firstLineHeadIndent ?? 0)
                    try require(first.height == lineHeight && first.minY == origin.y + used.minY &&
                                abs(first.minX - expectedX) < 0.51 && used.minX == end.minX &&
                                abs(used.height - font.pointSize - 8) <= 0.5,
                                "Incorrect line height, caret or hanging indent for \(prefix)\(text.prefix(10)): \(first), \(used), \(end), x=\(expectedX)")
                    if text == wrapped {
                        try require(end.minY > used.minY, "Expected a wrapped line")
                    }
                    if prefix == "> " {
                        let tail = CGRect(x: first.minX, y: origin.y + end.minY, width: 1, height: height)
                        try checkBar(image, first: first, last: tail)
                    } else if let mark = storage.attribute(.notepadTask, at: 0, effectiveRange: nil) as? NSImage,
                              let rect = layout.taskRect(at: 0, image: mark, in: container) {
                        let center = CGPoint(x: rect.midX, y: rect.midY)
                        try require(rect.minX == container.lineFragmentPadding && rect.midY + origin.y == first.midY &&
                                    layout.taskParagraphLocation(at: center) == 0 &&
                                    alpha(image, left + rect.width / 2, rect.minY + origin.y + 0.25) > 0.08 &&
                                    alpha(image, left + rect.width / 2, rect.maxY + origin.y - 0.25) > 0.08,
                                    "Task ink, target and caret must share a center: \(rect), \(first)")
                    } else if prefix == "- " || prefix == "12. " {
                        let occupied = (0..<Int(height * 2)).filter { row in
                            (0..<Int(expectedX - left)).contains { col in
                                alpha(image, left + CGFloat(col), first.minY + CGFloat(row) / 2) > 0.35
                            }
                        }
                        guard let top = occupied.first, let bottom = occupied.last else { throw CocoaError(.coderValueNotFound) }
                        let mid = CGFloat(top + bottom + 1) / 4
                        try require(abs(mid - height / 2) <= 1, "List marker offset for \(prefix)\(text.prefix(10)): \(mid)")
                    }
                }
            }

            for ending in ["> ", "- [ ] ", "- [x] ", "1. ", "- ", "# ", "```swift\n\n```"] {
                let source = "正文\n" + ending
                editor.replaceEntireDocument(source)
                try require(editor.markdownString == source && storage.length > 3 &&
                            editor.markdown.blockStyle(at: 3, in: storage) != .body,
                            "An empty last block must survive reload without adding a newline: \(source.debugDescription) -> \(editor.markdownString.debugDescription)")
            }
            // The header and card must neither absorb the line's leading nor jump
            // when an originally final block is followed by another paragraph.
            for source in ["", "中文", "print(42)", "let name = \"杭州\"", wrapped + "\n第二行"] {
                editor.replaceEntireDocument("```swift\n" + source + "\n```\n尾行")
                editor.setSelectedRange(NSRange(location: storage.length, length: 0))
                let bitmap = try snapshot()
                var full = NSRange()
                guard storage.attribute(.notepadCodeBlock, at: 0, longestEffectiveRange: &full,
                                        in: NSRange(location: 0, length: storage.length)) != nil else {
                    throw CocoaError(.coderValueNotFound)
                }
                let glyphs = layout.glyphRange(forCharacterRange: full, actualCharacterRange: nil)
                let card = layout.codeBlockBounds(for: glyphs)
                let first = layout.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                let last = layout.lineFragmentUsedRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
                let codeHeight = layout.defaultLineHeight(for: NotepadMarkdown.codeFont)
                let controls = editor.subviews.filter { !$0.isHidden && ($0 is NotepadBlockControls.Button ||
                    hasLanguageAnchor($0)) }.map(\.frame).sorted { $0.minX < $1.minX }
                try require(first.minY - card.top == NotepadCodeBlock.headerHeight &&
                            card.bottom - last.minY - codeHeight == MarkdownTextStyle.blockVerticalInset &&
                            first.minX == NotepadCodeBlock.inset && last.minX == first.minX &&
                            alpha(bitmap, left + 1, origin.y + card.top + NotepadCodeBlock.headerHeight / 2) > 0.02 &&
                            alpha(bitmap, left, origin.y + card.top) < 0.01 &&
                            alpha(bitmap, editor.bounds.midX, origin.y + card.bottom - 0.5) > 0.02 &&
                            alpha(bitmap, editor.bounds.midX, origin.y + card.bottom + 0.5) < 0.01,
                            "Code background, insets or corner clipping for \(source.prefix(10)): \(card) \(first) \(last)")
                try require(controls.count == 2 && controls[0].maxX < controls[1].minX &&
                            controls[1].maxX == editor.bounds.width - left - 6 &&
                            controls.allSatisfy { $0.midY == origin.y + card.top + NotepadCodeBlock.headerHeight / 2 },
                            "Language and copy controls drifted: \(controls) vs \(card)")
            }

            editor.replaceEntireDocument("**加粗 Bold** *斜体 Italic*\n~~中文 HHH~~\n[链接 HHH](https://asky.app)\n行内 `code` 示例\n---\n尾行")
            editor.setSelectedRange(NSRange(location: storage.length, length: 0))
            let image = try snapshot()
            for (key, name) in [(NSAttributedString.Key.strikethroughStyle, "中文 HHH"), (.underlineStyle, "链接 HHH"),
                                (.notepadInlineCode, "code"), (.notepadBold, "加粗"), (.notepadItalic, "斜体"), (.attachment, "\u{fffc}")] {
                let range = (editor.string as NSString).range(of: name)
                try require(range.location != NSNotFound && storage.attribute(key, at: range.location, effectiveRange: nil) != nil,
                            "Missing \(key) fixture")
                let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let rect = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
                let box = layout.bodyLineBox(at: glyphs.location).offsetBy(dx: origin.x, dy: origin.y)
                if key == .notepadInlineCode {
                    let pill = layout.inlineCodePillRect(for: glyphs, in: container,
                        fragment: layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil),
                        font: NotepadMarkdown.codeFont, origin: origin)
                    try require(pill.midY == box.midY && pill.height <= 22 &&
                                alpha(image, pill.minX + 1, pill.midY) > 0.02,
                                "Inline code fill must center on the font box: \(pill), \(box)")
                } else if key == .attachment {
                    let rows = (Int(rect.minY * 2)..<Int(rect.maxY * 2)).filter {
                        alpha(image, left + 2, CGFloat($0) / 2) > 0.04 &&
                        alpha(image, editor.bounds.width - left - 2, CGFloat($0) / 2) > 0.04
                    }
                    try require(rows.count == 2, "Divider must span both margins at 1 pt: \(rows)")
                } else {
                    let widths = (0..<Int(height * 2)).map { row in
                        (Int(rect.minX)..<Int(rect.maxX)).filter { col in
                            alpha(image, CGFloat(col), box.minY + CGFloat(row) / 2) > 0.28
                        }.count
                    }
                    let y = CGFloat(widths.firstIndex(of: widths.max()!)!) / 2
                    if key == .strikethroughStyle || key == .underlineStyle {
                        let expected = key == .strikethroughStyle ? height / 2 : height - 2
                        try require(abs(y - expected) <= 1.5 && CGFloat(widths.max()!) >= rect.width * 0.65,
                                    "Misplaced \(key) for \(name): y=\(y) \(widths)")
                    } else {
                        try require(widths.max()! > 0 && widths.first == 0 && widths.last == 0,
                                    "Clipped bold/italic glyphs: \(widths)")
                    }
                }
            }
        }
        print("Notepad block, marker, caret, decoration and hit-test pixels passed in both appearances")
    }

    /// Replay actual window dispatch as well as the NSTextInputClient and delegate
    /// callbacks. A separate marker callback is simulated, not generated by a key.
    private static func checkHeadingCommands(root: URL) async throws {
        let app = try AppModel(root: root)
        let controller = NotepadWindowController(app: app)
        var headingFrame = CGRect.zero
        WindowChromeMeasurement.record = { if $0 == "notepad-format-heading" { headingFrame = $1 } }
        defer { WindowChromeMeasurement.record = nil }
        let panel = controller.preparePanelForTesting()
        defer { controller.releaseIfHidden() }
        let model = controller.model
        panel.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(160))
        guard !panel.isVisible, !NSApp.isActive, let editor = model.editor, panel.makeFirstResponder(editor),
              let storage = editor.textStorage, let layout = editor.layoutManager as? NotepadLayoutManager else {
            throw CocoaError(.coderValueNotFound)
        }
        let insertion = NSRange(location: NSNotFound, length: 0)
        func input(_ text: String) { editor.insertText(text, replacementRange: insertion) }
        func key(_ value: String, _ code: Int) throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                                               windowNumber: panel.windowNumber, context: nil, characters: value,
                                               charactersIgnoringModifiers: value, isARepeat: false, keyCode: UInt16(code)) else {
                throw CocoaError(.coderInvalidValue)
            }
            panel.sendEvent(event)
        }

        func pressHeading() throws {
            // The hidden host does not expose SwiftUI AX children. Verify the
            // control is mounted and dispatch its exact formatting callback.
            try require(!headingFrame.isEmpty && !panel.isVisible && !NSApp.isActive, "Missing offscreen heading control")
            model.requestFormat(.heading)
        }

        enum Path: CaseIterable { case toolbarFirst, hashes, toolbarLast, reopened }
        enum Delivery: CaseIterable { case key, command, text, delegate, combined, split }
        let title = "1. 罚款链接罚款链接"
        for path in Path.allCases {
            for delivery in Delivery.allCases {
                for offset in [7, title.utf16.count] {
                    editor.replaceEntireDocument("")
                    if path == .reopened {
                        editor.replaceEntireDocument("# " + title)
                    } else {
                        if path == .toolbarFirst { try pressHeading() }
                        if path == .hashes {
                            input("#")
                            try key(" ", kVK_Space)
                        }
                        try key("1", kVK_ANSI_1)
                        try key(".", kVK_ANSI_Period)
                        try key(" ", kVK_Space)
                        editor.setMarkedText("fa", selectedRange: NSRange(location: 2, length: 0), replacementRange: insertion)
                        input("罚款链接罚款链接")
                        if path == .toolbarLast {
                            try require(editor.markdown.blockStyle(at: 0, in: storage).isList, "Expected a real list item")
                            try pressHeading()
                        }
                    }
                    let context = "\(path), \(delivery), \(offset)"
                    try require(editor.string == title && editor.markdownString == "# " + title &&
                                editor.markdown.blockStyle(at: 0, in: storage).headingLevel == 1 &&
                                storage.attribute(.notepadListMarker, at: 0, effectiveRange: nil) == nil,
                                "Lost visible title number: \(context) -> \(editor.markdownString)")
                    if path == .reopened || offset != title.utf16.count {
                        editor.setSelectedRange(NSRange(location: offset, length: 0))
                    }
                    editor.flushPendingEdit()
                    switch delivery {
                    case .key: try key("\r", kVK_Return)
                    case .command: editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                    case .text: input("\n")
                    case .delegate:
                        let selection = editor.selectedRange()
                        if editor.shouldChangeText(in: selection, replacementString: "\n") {
                            editor.replaceCharacters(in: selection, with: "\n")
                            editor.didChangeText()
                        }
                    case .combined: input("\n2. ")
                    case .split:
                        try key("\r", kVK_Return)
                        input("2. ")
                    }
                    let expected = "# " + title.prefix(offset) + "\n" + title.dropFirst(offset)
                    try require(editor.hasPendingEdit && editor.selectedRange() == NSRange(location: offset + 1, length: 0) &&
                                editor.typingAttributes[.notepadBlock] as? NotepadBlockStyle == .body &&
                                editor.typingAttributes[.notepadListMarker] == nil &&
                                (layout.trailingEmptyBlock == nil || layout.trailingEmptyBlock == .body),
                                "Unexpected continuation: \(context) -> \(editor.markdownString), \(editor.selectedRange())")
                    editor.flushPendingEdit()
                    try require(editor.markdownString == expected && model.draftText == expected,
                                "Wrong saved heading split: \(context) -> \(model.draftText)")
                }
            }
        }
        // A new editing event can intentionally start a numbered list.
        try await Task.sleep(for: .milliseconds(20))
        input("2. ")
        try require(editor.explicitPendingBlock?.kind == .ordered(level: 0, number: 2),
                    "The next editing event must still be able to start a list")
        editor.replaceEntireDocument("1. 独立列表")
        editor.setSelectedRange(NSRange(location: storage.length, length: 0))
        try key("\r", kVK_Return)
        input("继续")
        try require(editor.markdownString == "1. 独立列表\n2. 继续",
                    "A real new list must remain editable: \(editor.markdownString)")
        editor.replaceEntireDocument("3. 中文\n4. English")
        let range = NSRange(location: 0, length: storage.length)
        editor.setSelectedRange(range)
        try pressHeading()
        try require(editor.markdownString == "# 3. 中文\n# 4. English", "Promote all selected list numbers")
        editor.undoManager?.undo()
        try require(editor.markdownString == "3. 中文\n4. English" && editor.selectedRange() == range,
                    "Undo must restore the original list and selection")
        print("Notes heading toolbar, input rule, promoted list and reopened title passed via native Return and text callbacks")
    }

    // Exercise the mounted NSTextView and its textDidChange delegate, including
    // the marked-text replacement used to commit a Chinese input candidate.
    private static func checkNumberedHeadingReturn(_ editor: NotepadTextView, model: NotepadModel) throws {
        guard let storage = editor.textStorage, editor.delegate != nil, let container = editor.textContainer,
              let layout = editor.layoutManager as? NotepadLayoutManager else { throw CocoaError(.coderValueNotFound) }
        enum Input: CaseIterable { case reopened, commit, unmark }
        let insertion = NSRange(location: NSNotFound, length: 0)
        let title = "罚款链接罚款链接"
        func type(_ text: String) { editor.insertText(text, replacementRange: insertion) }
        for level in 1...6 {
            let prefix = String(repeating: "#", count: level) + " "
            for number in ["1.", "1. "] {
                for split in [4, title.count] {
                    for input in Input.allCases {
                        let heading = prefix + number + title
                        if input != .reopened {
                            editor.replaceEntireDocument("")
                            for c in prefix + number { type(String(c)) }
                            editor.setMarkedText("fa", selectedRange: NSRange(location: 2, length: 0),
                                                 replacementRange: insertion)
                            try require(editor.hasMarkedText(), "Missing marked text for \(heading)")
                            if input == .commit {
                                type(title)
                            } else {
                                editor.setMarkedText(title, selectedRange: NSRange(location: title.utf16.count, length: 0),
                                                     replacementRange: insertion)
                                editor.unmarkText()
                            }
                        } else {
                            editor.replaceEntireDocument(heading)
                        }
                        let offset = number.utf16.count + split
                        if input == .reopened || split < title.count {
                            editor.setSelectedRange(NSRange(location: offset, length: 0))
                        }
                        try require(!editor.hasMarkedText() && editor.markdownString == heading &&
                                    editor.markdown.blockStyle(at: 0, in: storage).headingLevel == level,
                                    "Lost heading before Return: \(editor.markdownString), input=\(input)")
                        editor.insertNewline(nil)
                        let next = offset + 1
                        try require(editor.selectedRange() == NSRange(location: next, length: 0) &&
                                    editor.typingAttributes[.notepadBlock] as? NotepadBlockStyle == .body &&
                                    editor.typingAttributes[.notepadListMarker] == nil,
                                    "Return left a list marker in \(heading), offset=\(offset), input=\(input)")
                        if split == title.count {
                            let caret = editor.caretRect(NSRect(x: 0, y: 0, width: 1, height: 16))
                            try require(layout.trailingEmptyBlock == .body && editor.explicitPendingBlock == .body &&
                                        caret.minX == editor.textContainerOrigin.x + container.lineFragmentPadding,
                                        "Empty body after \(heading) must not draw a marker or indent the caret: \(caret)")
                        }
                        type("正文")
                        try require(editor.hasPendingEdit, "Editing must reach textDidChange")
                        editor.flushPendingEdit()
                        let expected = prefix + number + title.prefix(split) + "\n正文" + title.dropFirst(split)
                        try require(editor.markdownString == expected && model.draftText == expected &&
                                    editor.markdown.blockStyle(at: next, in: storage) == .body &&
                                    storage.attribute(.notepadListMarker, at: next, effectiveRange: nil) == nil,
                                    "Unexpected numbering after \(heading): \(model.draftText), input=\(input)")
                    }
                }
            }
        }
        print("Mounted H1–H6 Return passed for spaced/unspaced numbers at mid/end, loaded, IME committed and unmarked")
    }

    private static func checkInsertionIndicators(root: URL) async throws {
        let model = NotepadModel(store: try LocalStore(root: root))
        _ = try model.store.createNote(content: "笔记一")
        _ = try model.store.createNote(content: "笔记二")
        await model.prepareForShow()
        let size = NotepadWindowController.defaultSize
        let panel = OffscreenEditingPanel(contentRect: NSRect(origin: .zero, size: size),
                                          styleMask: NotepadPanel.windowStyle, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: NotepadView(model: model, deleteNote: { _ in })
            .frame(width: size.width, height: size.height).ignoresSafeArea())
        FrostedWindowChrome.install(host, in: panel)
        try await Task.sleep(for: .milliseconds(160))
        guard let editor = model.editor, let layout = editor.layoutManager else {
            throw NSError(domain: "NotepadRegression", code: 7)
        }
        try checkNumberedHeadingReturn(editor, model: model)
        let originalScheme = editor.editorScheme
        editor.replaceEntireDocument("正文\n**第二段**")
        let selection = NSRange(location: 1, length: 4)
        editor.setSelectedRange(selection)
        for scheme in [originalScheme, originalScheme == .light ? .dark : .light, originalScheme] {
            if editor.editorScheme != scheme { editor.editorScheme = scheme }
            let colors = editor.selectedTextAttributes
            try require(colors[.backgroundColor] as? NSColor == DSColor.Interaction.textSelection(scheme) &&
                        colors[.foregroundColor] == nil,
                        "Notepad selection must match AI chat in \(scheme)")
            try require(editor.selectedRange() == selection, "Changing appearance must preserve the selection")
        }

        func indicator(in view: NSTextView, under root: NSView? = nil) throws -> NSTextInsertionIndicator {
            func find(in parent: NSView) -> NSTextInsertionIndicator? {
                if let caret = parent as? NSTextInsertionIndicator { return caret }
                for child in parent.subviews {
                    if let caret = find(in: child) { return caret }
                }
                return nil
            }
            view.updateInsertionPointStateAndRestartTimer(true)
            view.layoutSubtreeIfNeeded()
            guard let caret = find(in: root ?? view) else {
                throw NSError(domain: "NotepadRegression", code: 8)
            }
            return caret
        }
        let bodyHeight = layout.defaultLineHeight(for: NotepadTextView.editorFont)
        try checkBlockPixels(editor)
        let headingHeight = layout.defaultLineHeight(for: MarkdownTextStyle(fontSize: 22).headingFont)
        let image = try model.images.save(NSImage(named: "ShareCardBackdropLight")!.tiffRepresentation!)
        let codeHeight = layout.defaultLineHeight(for: NotepadMarkdown.codeFont)
        for (source, offset, height) in [
            ("", 0, bodyHeight), ("正文\n\n第二段", 1, bodyHeight), ("正文\n\n第二段", 3, bodyHeight),
            ("正文\n\n第二段", 6, bodyHeight), ("**粗体**", 2, bodyHeight), (image, 0, bodyHeight),
            ("# 标题", 0, headingHeight), ("# 标题", 2, headingHeight), ("# 标题\n正文", 3, bodyHeight),
            ("```\n代码\n```", 1, codeHeight)
        ] {
            editor.replaceEntireDocument(source)
            editor.setSelectedRange(NSRange(location: offset, length: 0))
            let caret = try indicator(in: editor)
            try require(abs(caret.frame.height - height) < 0.5,
                        "Caret must track the text font at offset \(offset) in \(source.debugDescription): \(caret.frame)")
        }

        // A brand-new empty trailing line must not resize the caret on a later frame. AppKit copies
        // typingAttributes from the character before the caret, which is still the preceding block
        // until the selection delegate resolves them.
        for source in ["正文\n", "# 标题\n", "## 二级标题\n", "```\n代码\n```\n"] {
            editor.replaceEntireDocument(source)
            let end = (source as NSString).length
            for scheme in [originalScheme, originalScheme == .light ? .dark : .light] {
                if editor.editorScheme != scheme { editor.editorScheme = scheme }
                editor.explicitPendingBlock = nil
                editor.setSelectedRange(NSRange(location: end, length: 0))
                let first = editor.caretRect(NSRect(x: 0, y: 0, width: 1, height: 16))
                try require(editor.typingAttributes[.notepadBlock] as? NotepadBlockStyle == .body,
                            "A new empty line after \(source.debugDescription) must resolve the block style before the caret is drawn")
                editor.updateMarkdownSelection()
                let settled = editor.caretRect(NSRect(x: 0, y: 0, width: 1, height: 16))
                try require(abs(first.height - settled.height) < 0.01 && abs(first.minY - settled.minY) < 0.01,
                            "Caret must not jump on a new empty line after \(source.debugDescription) in \(scheme): first=\(first) settled=\(settled)")
                try require(abs(first.height - bodyHeight) < 0.5,
                            "A new empty line after \(source.debugDescription) must use the body caret height in \(scheme): \(first)")
            }
        }

        // Code block caret must stay strictly inside the drawn code block card bounds.
        let codeDoc = "三块理发师哪里看\n\n```\nprintf:(fasnl)\n```"
        editor.replaceEntireDocument(codeDoc)
        if let container = editor.textContainer, let notepadLayout = layout as? NotepadLayoutManager,
           let block = editor.markdown.blocks.first {
            layout.ensureLayout(for: container)
            let glyphs = layout.glyphRange(forCharacterRange: block.range, actualCharacterRange: nil)
            let bounds = notepadLayout.codeBlockBounds(for: glyphs)
            let minY = editor.textContainerOrigin.y + bounds.top
            let maxY = editor.textContainerOrigin.y + bounds.bottom
            for offset in [block.range.location, NSMaxRange(block.range)] {
                editor.setSelectedRange(NSRange(location: offset, length: 0))
                let caret = try indicator(in: editor)
                try require(caret.frame.minY >= minY - 0.5 && caret.frame.maxY <= maxY + 0.5,
                            "Code block caret at offset \(offset) must stay within block bounds [\(minY), \(maxY)]: \(caret.frame)")
            }
        } else {
            throw NSError(domain: "NotepadRegression", code: 13)
        }
        if let container = editor.textContainer, let scrollView = editor.enclosingScrollView {
            let originalFrame = scrollView.frame
            editor.replaceEntireDocument("宽窗居中光标测试")
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            scrollView.setFrameSize(NSSize(width: 1200, height: originalFrame.height))
            scrollView.layoutSubtreeIfNeeded()
            let wideCaret = try indicator(in: editor)
            let expectedX = editor.textContainerOrigin.x + container.lineFragmentPadding
            try require(expectedX > NotepadLayout.readingInset &&
                        abs(wideCaret.frame.minX - expectedX) <= 2,
                        "Caret must follow the centered column on wide windows: caret=\(wideCaret.frame), expectedX=\(expectedX)")
            scrollView.setFrameSize(originalFrame.size)
            scrollView.layoutSubtreeIfNeeded()
            let margin = editor.textContainerOrigin.x + container.lineFragmentPadding
            try require(abs(margin - NotepadLayout.readingInset) < 0.5,
                        "Narrowing the window must restore the reading margin")
        }
        for picker in [NotepadModel.Picker.notes, .actions] {
            if picker == .notes { model.openNoteList() } else { model.openActions() }
            try await Task.sleep(for: .milliseconds(360))
            host.layoutSubtreeIfNeeded()
            guard let fieldEditor = panel.firstResponder as? NSTextView, fieldEditor.isFieldEditor,
                  let field = fieldEditor.delegate as? NSTextField else {
                throw NSError(domain: "NotepadRegression", code: 9)
            }
            for query in ["", "笔"] {
                if picker == .notes { model.searchQuery = query } else { model.actionFocus.query = query }
                host.layoutSubtreeIfNeeded()
                let caret = try indicator(in: fieldEditor, under: field)
                let rect = caret.convert(caret.bounds, to: field)
                try require(abs(rect.midY - field.bounds.midY) <= 0.5 && abs(rect.height - field.bounds.height) <= 1,
                            "Opening \(picker) must keep the caret centered and unclipped: \(rect), \(field.bounds)")
            }
        }
    }

    // Use production window factories. Compare the actual AppKit button bounds
    // with SwiftUI layout frames, independently of the shared token values.
    private static func compareWindowChrome(ai: AgentWindow, notes: NotepadPanel, frames: [String: CGRect],
                                            scheme: ColorScheme) throws -> [NSBitmapImageRep] {
        func buttons(in view: NSView) -> [GlassPointerButton] {
            if let button = view as? GlassPointerButton { return [button] }
            return view.subviews.flatMap { buttons(in: $0) }
        }
        func bounds(of button: NSButton, in surface: NSView) -> CGRect {
            let rect = surface.convert(button.bounds, from: button)
            return CGRect(x: rect.minX, y: surface.isFlipped ? rect.minY : surface.bounds.maxY - rect.maxY,
                          width: rect.width, height: rect.height)
        }
        guard let chat = ai.contentView as? FrostedSurfaceContainerView,
              let pad = notes.contentView as? FrostedSurfaceContainerView,
              let aiMenu = frames["ai-menu"], let aiActions = frames["ai-actions"],
              let menu = frames["menu"], let actions = frames["actions"],
              let aiIcon = frames["ai-menu-icon"], let icon = frames["icon-notepad-actions"],
              let closeFrame = frames["notepad-close-button"] else {
            throw NSError(domain: "NotepadRegression", code: 21,
                          userInfo: [NSLocalizedDescriptionKey: "Missing common chrome: \(frames)"])
        }
        let aiButtons = buttons(in: chat).sorted { bounds(of: $0, in: chat).minX < bounds(of: $1, in: chat).minX }
        let noteButtons = buttons(in: pad).sorted { bounds(of: $0, in: pad).minX < bounds(of: $1, in: pad).minX }
        try require(!ai.isVisible && !notes.isVisible && !NSApp.isActive && ai.hasShadow && notes.hasShadow &&
                    chat.bounds == pad.bounds && aiMenu == menu && aiIcon == icon &&
                    aiActions.height == actions.height && aiActions.minY == actions.minY &&
                    aiActions.maxX == actions.maxX && aiButtons.count == 2 && noteButtons.count == 3 &&
                    aiActions.width == 2 * DSAISizing.headerAction && actions.width == 116 &&
                    closeFrame.width == menu.width && actions.maxX - closeFrame.maxX == DSSpacing.xs &&
                    (aiButtons + noteButtons).allSatisfy { $0.image?.size == icon.size && $0.isEnabled },
                    "AI vs Notes frame mismatch: \(frames)")
        for (surface, controls) in [(chat, aiButtons), (pad, noteButtons)] {
            for (index, button) in controls.reversed().enumerated() {
                let width = surface === chat ? DSAISizing.headerAction : menu.width
                let right = surface === chat ? aiActions.maxX : actions.maxX - DSSpacing.xs
                let slot = CGRect(x: right - CGFloat(index + 1) * width, y: menu.minY, width: width, height: menu.height)
                let actual = bounds(of: button, in: surface)
                let center = CGPoint(x: button.bounds.midX, y: button.bounds.midY)
                let hit = surface.hitTest(button.convert(center, to: surface.superview))
                try require(actual == slot && hit === button,
                            "Every native toolbar button must fill its slot and respond at its center: \(actual) vs \(slot)")
            }
        }
        var shots: [NSBitmapImageRep] = []
        for surface in [chat, pad] {
            guard let root = surface.superview, let host = surface.hostedContent,
                  let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) else {
                throw CocoaError(.coderValueNotFound)
            }
            for view in [root, surface, surface.effectView, surface.washView, host] {
                try require(view.bounds == chat.bounds && view.layer?.cornerRadius == chat.layer?.cornerRadius &&
                            view.layer?.cornerCurve == .circular && view.layer?.masksToBounds == true && view.layer?.borderWidth == 0,
                            "AI / Notes masks must coincide: \(view)")
            }
            root.cacheDisplay(in: root.bounds, to: bitmap)
            shots.append(bitmap)
        }
        for pair in [[aiMenu, menu], [bounds(of: aiButtons[1], in: chat), closeFrame]] {
            let ink = zip(shots, pair).map { bitmap, rect in
                inkBounds(bitmap, in: rect.insetBy(dx: 5, dy: 5), scheme: scheme)
                    .offsetBy(dx: -rect.midX, dy: -rect.midY)
            }
            try require(!ink[0].isNull && ink[0] == ink[1], "Menu / power ink mismatch at \(pair): \(ink)")
        }
        // Compare the silhouette in both top corners all the way through the inner rim.
        let scale = CGFloat(shots[0].pixelsWide) / chat.bounds.width
        for y in 0..<Int(AgentLayout.radius * scale) {
            for x in 0..<Int(AgentLayout.headerControlInset * scale) {
                for edge in [x, shots[0].pixelsWide - 1 - x] {
                    let alpha = shots.map { $0.colorAt(x: edge, y: y)?.alphaComponent }
                    try require(alpha[0] != nil && alpha[0] == alpha[1], "Mask mismatch at (\(edge), \(y)): \(alpha)")
                }
            }
        }
        print("AI vs Notes Δradius=Δheight=Δinset=0 pt, menu=\(menu), actions=\(aiActions) / \(actions), icon=\(icon.size)")
        return shots
    }

    private static func saveChromeAudit(_ shots: [NSBitmapImageRep]) throws {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--chrome-audit-path"), index + 1 < args.count else { return }
        let width = shots[0].size.width
        let height = AgentLayout.headerHeight
        let gap = GlassWindowLayout.contentInset
        let size = CGSize(width: 2 * width + 3 * gap, height: 2 * height + 3 * gap)
        guard let output = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
                                            pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0) else { throw CocoaError(.coderInvalidValue) }
        output.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: output) else { throw CocoaError(.coderInvalidValue) }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        NSColor.gray.setFill()
        CGRect(origin: .zero, size: size).fill()
        for (i, bitmap) in shots.enumerated() {
            try require(bitmap.pixelsWide == Int(width * 2), "Native 2× window capture required")
            let rect = CGRect(x: gap + CGFloat(i % 2) * (width + gap), y: i < 2 ? height + 2 * gap : gap,
                              width: width, height: height)
            NSGraphicsContext.saveGraphicsState()
            rect.clip()
            bitmap.draw(in: CGRect(x: rect.minX, y: rect.maxY - bitmap.size.height, width: width, height: bitmap.size.height))
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let png = output.representation(using: .png, properties: [:]) else { throw CocoaError(.coderInvalidValue) }
        try png.write(to: URL(fileURLWithPath: args[index + 1]))
    }

    private static func checkChrome(app: AppModel) async throws {
        var shots: [NSBitmapImageRep] = []
        let original = SurfaceCompatibility.state.liquidGlassEnabled
        let originalAppearance = NSApp.appearance
        defer {
            NSApp.appearance = originalAppearance
            WindowChromeMeasurement.record = nil
            SurfaceCompatibility.state.liquidGlassEnabled = original
        }
        for scheme in [ColorScheme.light, .dark] {
            // Resolve both SwiftUI icon colors before creating the two window hosts.
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            for glass in [false, true] {
                SurfaceCompatibility.state.liquidGlassEnabled = glass
                var frames: [String: CGRect] = [:]
                WindowChromeMeasurement.record = { frames[$0] = $1 }
                let controller = NotepadWindowController(app: app)
                defer { controller.releaseIfHidden() }
                let panel = controller.preparePanelForTesting()
                panel.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let ai = AgentWindowController.makeWindow(model: DSAIConversation(.window))
                defer { ai.close() }
                ai.appearance = panel.appearance
                panel.setContentSize(ai.contentLayoutRect.size)
                for window in [ai as NSWindow, panel] {
                    WindowSurface.reconcile(window)
                    window.contentView?.layoutSubtreeIfNeeded()
                }
                // Let both material transitions settle before comparing antialiased icon edges.
                try await Task.sleep(for: .milliseconds(320))
                let pair = try compareWindowChrome(ai: ai, notes: panel, frames: frames, scheme: scheme)
                if glass { shots += pair }
                panel.setContentSize(glass ? panel.minSize : NotepadWindowController.defaultSize)
                WindowSurface.reconcile(panel)
                panel.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(160))
                guard let surface = panel.contentView as? FrostedSurfaceContainerView,
                      let frame = surface.superview, let host = surface.hostedContent,
                      let editor = controller.model.editor, let scroll = editor.enclosingScrollView,
                      let container = editor.textContainer, let layout = editor.layoutManager,
                      let menu = frames["menu"], let actions = frames["actions"], let bar = frames["format"] else {
                    throw NSError(domain: "NotepadRegression", code: 20,
                                  userInfo: [NSLocalizedDescriptionKey: "Missing Notes chrome or editor: \(frames)"])
                }
                let bounds = surface.bounds
                let radius = DSRadius.window
                try require(radius == 24 && radius == AgentLayout.radius && radius == LauncherLayout.shellCornerRadius &&
                            NotepadLayout.surface.cornerSize == CGSize(width: radius, height: radius) &&
                            NotepadLayout.surface.style == .circular,
                            "The SwiftUI clip and inner rim must share the circular window radius")
                for layerView in [frame, surface, surface.effectView, surface.washView, host] {
                    let layer = layerView.layer
                    try require(layerView.bounds.size == bounds.size && layer?.cornerRadius == radius &&
                                layer?.cornerCurve == .circular && layer?.masksToBounds == true && layer?.borderWidth == 0,
                                "All window layers must clip to the same curve, leaving the rim to SwiftUI: \(layerView)")
                }
                try require(!panel.isVisible && !NSApp.isActive && panel.hasShadow && !panel.isOpaque &&
                            surface.effectView.blendingMode == .behindWindow && surface.washView.layer?.backgroundColor != nil,
                            "The offscreen frosted workspace must retain its backing and system shadow")
                let height = DSSizing.floatingToolbarHeight
                try require(menu.size == CGSize(width: height, height: height) &&
                            menu.minX == AgentLayout.headerControlInset && menu.minY == menu.minX &&
                            actions.size == CGSize(width: NotepadLayout.actionsWidth, height: height) &&
                            bounds.width - actions.maxX == menu.minX && actions.midY == menu.midY &&
                            bar.height == height && abs(bar.midX - bounds.midX) <= 0.5 &&
                            bar.minX >= menu.minX && bounds.height - bar.maxY == AgentLayout.composerBottomPadding,
                            "Misaligned Notes chrome in \(bounds), \(scheme), glass=\(glass): \(frames)")
                let buttons = frames.filter { $0.key.hasPrefix("notepad-") }.map(\.value)
                let header = buttons.filter { $0.midY == menu.midY }.sorted { $0.minX < $1.minX }
                let footer = buttons.filter { $0.midY == bar.midY }.sorted { $0.minX < $1.minX }
                try require(header.count == 4 && footer.count == 9 && header.first == menu &&
                            header[1].minX == actions.minX + DSSpacing.xs && header[3].maxX == actions.maxX - DSSpacing.xs &&
                            header[2].midX - header[1].midX == height && header[3].midX - header[2].midX == height &&
                            footer.last?.maxX == bar.maxX &&
                            footer.first?.minX == bar.minX + DSSpacing.xs &&
                            buttons.allSatisfy { bounds.contains($0) && $0.height == height } &&
                            zip(footer, footer.dropFirst()).allSatisfy { $0.maxX <= $1.minX },
                            "Every icon must be centered on its own toolbar without overlaps: \(frames)")
                let insets = scroll.contentInsets
                let margin = editor.textContainerOrigin.x + container.lineFragmentPadding
                try require(margin == 20 && insets.top == insets.bottom &&
                            insets.top - menu.maxY >= 12 && bar.minY - (bounds.height - insets.bottom) >= 12,
                            "Text must clear both floating toolbars and keep its own reading margin")
                try require(scroll.contentView.layer?.mask == nil, "Fitting notes must stay clear")
                for font in [NotepadTextView.editorFont, NotepadMarkdown.headingFont(level: 1), NotepadMarkdown.codeFont] {
                    let spacing = NotepadMarkdown.paragraph(for: font).lineSpacing
                    try require(abs(layout.defaultLineHeight(for: font) + spacing - font.pointSize - 8) < 0.5,
                                "Expected font size + 8 leading for \(font)")
                }
                let longText = String(repeating: "长文滚动测试 Markdown\n", count: 40)
                editor.replaceEntireDocument(longText + "```swift\nlet name = \"中文\"\n```\n" + longText)
                layout.ensureLayout(for: container)
                editor.sizeToFit()
                scroll.layoutSubtreeIfNeeded()
                let clip = scroll.contentView
                let bottom = editor.frame.height + insets.bottom - clip.bounds.height
                try require(bottom > 100, "The note must overflow")
                let positions = [(-insets.top, false, true), (bottom / 2, true, true), (bottom, true, false)]
                for (y, topActive, bottomActive) in positions {
                    clip.scroll(to: NSPoint(x: 0, y: y))
                    scroll.reflectScrolledClipView(clip)
                    editor.layoutSubtreeIfNeeded()
                    guard let code = editor.markdown.blocks.first, let glyph = layout.notepadGlyph(at: code.start),
                          let copy = editor.subviews.compactMap({ $0 as? NotepadBlockControls.Button }).first else {
                        throw CocoaError(.coderValueNotFound)
                    }
                    let firstLine = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                    let centerY = editor.textContainerOrigin.y + firstLine.minY - NotepadCodeBlock.headerHeight / 2
                    let atCode = topActive && bottomActive
                    try require(copy.isHidden != atCode && (!atCode || copy.frame.midY == centerY),
                                "Scrolling must keep the copy button attached to its header: \(copy.frame) at \(y)")
                    guard let blur = scroll.subviews.compactMap({ $0 as? ScrollEdgeBlurOverlay.EdgeBlurHostView }).first else {
                        throw CocoaError(.coderValueNotFound)
                    }
                    if topActive && bottomActive, let directory = renderOutputDirectory,
                       let image = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        frame.cacheDisplay(in: frame.bounds, to: image)
                        let name = "notepad-scroll-\(scheme)-glass-\(glass).png"
                        try image.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name))
                    }
                    try require(clip.layer?.mask is CAGradientLayer &&
                                blur.spec.isTopActive == topActive && blur.spec.isBottomActive == bottomActive &&
                                blur.spec.topFadeEnd == (topActive ? insets.top : 0) &&
                                blur.spec.bottomFadeHeight == (bottomActive ? insets.bottom : 0),
                                "Gradient and progressive blur must follow the exposed edges at \(y): \(blur.spec)")
                }
                print("Notes chrome passed \(scheme), glass=\(glass), nativeControls=\(WindowSurface.usesNativeGlass(for: .control)), buttons=\(buttons.count)")
            }
        }
        try saveChromeAudit(shots)
    }

    /// Measure ink within a known button/row, excluding the frosted backdrop.
    private static func inkBounds(_ bitmap: NSBitmapImageRep, in rect: CGRect, scheme: ColorScheme) -> CGRect {
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        let region = rect.intersection(CGRect(origin: .zero, size: bitmap.size))
        guard !region.isEmpty else { return .null }
        var result = CGRect.null
        for y in Int(region.minY * scale)..<Int(region.maxY * scale) {
            for x in Int(region.minX * scale)..<Int(region.maxX * scale) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      color.alphaComponent > 0.4,
                      scheme == .dark ? color.brightnessComponent > 0.54 : color.brightnessComponent < 0.55 else { continue }
                result = result.union(CGRect(x: CGFloat(x) / scale, y: CGFloat(y) / scale,
                                             width: 1 / scale, height: 1 / scale))
            }
        }
        return result
    }

    // Reuse the actual window captures so menu anchoring, text and AppKit controls
    // in the artifact are the same pixels that the regression exercised.
    private static func saveBlockAudit(_ shots: [String: NSBitmapImageRep]) throws {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--blocks-audit-path"), index + 1 < arguments.count else { return }
        let size = NotepadWindowController.defaultSize
        let width = size.width * 4
        let height = size.height * 2
        guard let result = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * 2), pixelsHigh: Int(height * 2),
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw CocoaError(.coderInvalidValue)
        }
        result.size = CGSize(width: width, height: height)
        guard let context = NSGraphicsContext(bitmapImageRep: result) else { throw CocoaError(.coderInvalidValue) }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        for (column, theme) in ["light", "dark"].enumerated() {
            let x = CGFloat(column) * size.width
            for (name, rect) in [
                ("blocks", CGRect(x: x, y: 0, width: size.width, height: height)),
                ("list-menu", CGRect(origin: CGPoint(x: x + 2 * size.width, y: size.height), size: size)),
                ("list", CGRect(origin: CGPoint(x: x + 2 * size.width, y: 0), size: size))
            ] {
                guard let bitmap = shots[name + theme] else { throw CocoaError(.coderValueNotFound) }
                try require(bitmap.pixelsWide == Int(rect.width * 2) && bitmap.pixelsHigh == Int(rect.height * 2),
                            "The audit requires native 2× captures")
                (theme == "light" ? NSColor.white : NSColor.black).setFill()
                rect.fill()
                bitmap.draw(in: rect)
            }
        }
        guard let png = result.representation(using: .png, properties: [:]) else { throw CocoaError(.coderInvalidValue) }
        try png.write(to: URL(fileURLWithPath: arguments[index + 1]))
    }

    private static func checkWindowSurfaceMultiScreenAndVisualRender(root: URL) async throws {
        let app = try AppModel(root: root)
        try await checkChrome(app: app)
        let controller = NotepadWindowController(app: app)
        let panel = controller.preparePanelForTesting()

        try require(panel.canBecomeKey && panel.canBecomeMain, "NotepadPanel must become key and main")
        try require(!panel.styleMask.contains(.titled) && !panel.isOpaque && panel.backgroundColor == .clear,
                    "A system title bar or opaque window would cover the frosted surface")
        try require(panel.contentView?.layer?.cornerRadius == DSRadius.window &&
                    panel.contentView?.layer?.cornerCurve == .circular,
                    "Notepad must share the circular window shape")
        guard let frosted = panel.contentView as? FrostedSurfaceContainerView else {
            throw NSError(domain: "NotepadRegression", code: 12,
                          userInfo: [NSLocalizedDescriptionKey: "Notepad must share the AI window's FrostedSurfaceContainerView"])
        }
        let opaqueFallback = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let washAlpha = frosted.washView.layer?.backgroundColor?.alpha ?? 0
        if opaqueFallback {
            try require(frosted.effectView.isHidden && washAlpha >= 0.99,
                        "Notepad must fall back to an opaque surface when Reduce Transparency / Increase Contrast is enabled")
        } else {
            try require(!frosted.effectView.isHidden && frosted.effectView.material == .hudWindow
                            && frosted.effectView.blendingMode == .behindWindow && frosted.effectView.state == .active,
                        "Notepad must use an active behind-window .hudWindow blur")
            try require(washAlpha >= 0.40 && washAlpha < 0.70,
                        "Notepad must use the same balanced frosted wash as AI window, got alpha=\(washAlpha)")
        }
        try require(controller.windowShouldClose(panel) == false, "Red button must reuse the floating panel")
        try require(panel.level == .floating, "NotepadPanel must float at .floating level")
        try require(panel.collectionBehavior.contains(.canJoinAllSpaces)
                    && panel.collectionBehavior.contains(.fullScreenAuxiliary),
                    "NotepadPanel must join all spaces and full-screen auxiliary")
        try require(!panel.hidesOnDeactivate, "NotepadPanel must not auto-hide on deactivate")
        try require(panel.hasShadow, "NotepadPanel must have system shadow")
        try require(panel.minSize == NSSize(width: 340, height: 320), "NotepadPanel minSize mismatch")
        try require(panel.contentView != nil && !(panel.contentView is NSHostingView<NotepadView>),
                    "NotepadPanel contentView must be wrapped via WindowSurface.frostedContentView")

        // Multi-screen placement recovery: off-screen (disconnected display) & oversized frames.
        let primary = NotepadWindowRect(x: 0, y: 25, width: 1440, height: 875)
        let disconnected = NotepadWindowRect(x: 3200, y: 300, width: 460, height: 520)
        let relocated = NotepadWindowPlacement.resolvedFrame(
            saved: disconnected,
            visibleScreens: [primary],
            activeScreen: primary
        )
        try require(relocated.minX >= primary.minX && relocated.maxX <= primary.maxX
                    && relocated.minY >= primary.minY && relocated.maxY <= primary.maxY,
                    "Off-screen saved frame must relocate inside visible screen bounds")

        let oversized = NotepadWindowRect(x: -100, y: -50, width: 2200, height: 1500)
        let clamped = NotepadWindowPlacement.resolvedFrame(
            saved: oversized,
            visibleScreens: [primary],
            activeScreen: primary
        )
        try require(clamped.width <= primary.width && clamped.height <= primary.height
                    && clamped.minX >= primary.minX && clamped.maxX <= primary.maxX
                    && clamped.minY >= primary.minY && clamped.maxY <= primary.maxY,
                    "Oversized frame must shrink and clamp inside visible screen bounds")

        // Offscreen render Light & Dark modes across live editing, search and a minimum-size new note.
        let model = app.notepadModel
        model.userDidEditText("""
        # 周末去杭州

        周六 **上午九点** 出发，在 *龙井村* 碰面

        ## 出发前
        - [x] 订好往返车票
        - [ ] 带上相机和备用电池

        ## 散步路线
        1. 龙井村 → 九溪烟树
        2. 九溪烟树 → 钱塘江边

        在 [地图](https://maps.apple.com) 里收藏路线，车次是 `G7351`

        """)
        model.prepareForNewNote()
        model.userDidEditText("# 设计评审\n整理本周会议结论与待办清单")
        model.prepareForNewNote()
        model.userDidEditText("# 下个月的读书清单\n- 设计心理学\n- 看不见的城市")
        model.selectNote(id: model.notes.last!.id)

        var previews: [String] = []
        controller.presentPreview = { note, directory in
            precondition(directory == app.store.root)
            previews.append(note.content)
        }
        for repeated in [false, true] {
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "y",
                charactersIgnoringModifiers: "y", isARepeat: repeated, keyCode: UInt16(kVK_ANSI_Y))!
            try require(panel.handleKey(key), "Notepad should handle its preview shortcut")
        }
        try require(previews == [model.draftText], "Preview the current draft once, including unsaved edits")
        model.openNoteList()
        model.listSelectionIndex = 0
        func sendPickerKey(_ key: Int) -> Bool {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                               timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                               characters: "", charactersIgnoringModifiers: "",
                                               isARepeat: false, keyCode: UInt16(key)) else { return false }
            return panel.handleKey(event)
        }
        try require(sendPickerKey(kVK_DownArrow) && model.listSelectionIndex == 1,
                    "Down must advance exactly one note with an empty search")
        try require(!sendPickerKey(kVK_RightArrow) && !sendPickerKey(kVK_LeftArrow)
                    && model.listSelectionIndex == 1, "Horizontal arrows belong to the search field")
        try require(sendPickerKey(kVK_UpArrow) && model.listSelectionIndex == 0,
                    "Up must move back exactly one note")
        model.closePicker()

        let sample = NotepadModel(store: try LocalStore(root: root.appendingPathComponent("search-list")))
        let day: TimeInterval = 24 * 60 * 60
        _ = try sample.store.createNote(content: "Welcome to Asky Notepad!", now: Date().addingTimeInterval(-6 * day))
        _ = try sample.store.createNote(content: "#", now: Date().addingTimeInterval(-5 * day))
        _ = try sample.store.createNote(content: "")
        await sample.prepareForSearch()

        let outDir = renderOutputDirectory
        if let outDir {
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        }

        let imageData = NSImage(named: "ShareCardBackdropLight")!.tiffRepresentation!
        let projectID = model.selectedNoteID!
        model.prepareForNewNote()
        let imageReference = try model.images.save(imageData)
        model.userDidEditText("# 杭州的周末\n\n" + imageReference + "\n\n- [x] 订好往返车票\n- [ ] 带上相机和备用电池")
        let imageID = model.selectedNoteID!
        let deleted = NotepadModel(store: try LocalStore(root: root.appendingPathComponent("last-note")))
        deleted.userDidEditText("Last note")
        try require(deleted.performDelete(id: deleted.notes[0].id) && deleted.showingPostDeleteEmptyState,
                    "The last deletion must enter the illustrated state")
        deleted.handleWindowWillHide()
        var shots: [String: NSBitmapImageRep] = [:]
        let modes: [(name: String, configure: () -> Void)] = [
            ("post-delete", {}),
            ("image", { model.selectNote(id: imageID) }),
            ("edit", { model.selectNote(id: projectID) }),
            ("commands", { model.openActions() }),
            ("filtered-actions", { model.openActions(); model.actionFocus.query = "复制" }),
            ("search", { model.openNoteList() }),
            ("list", { sample.openNoteList() }),
            ("single", { model.openNoteList(); model.searchQuery = "心理学" }),
            ("compact", { model.prepareForNewNote() }),
            ("long-title", {
                model.prepareForNewNote()
                model.userDidEditText("# 设计评审与开发排期会议纪要及下周跟进事项")
            }),
            ("empty-code", {
                model.prepareForNewNote()
                model.userDidEditText("`ytag`打撒的\n```\n\n```")
            }),
            ("open-code", {
                model.prepareForNewNote()
                model.userDidEditText("`ytag`打撒的\n``` ")
            }),
            ("list-hover", { model.selectNote(id: projectID) }),
            ("list-menu", {
                model.prepareForNewNote()
                model.userDidEditText("# 周末计划\n- [x] 订好往返车票\n- [ ] 带上相机和备用电池")
            }),
            ("code-auto", {
                model.prepareForNewNote()
                model.userDidEditText("""
                # Heading
                今天把常用的代码片段整理到一起。
                > 先检查输入，再保存结果。

                行内代码 `count` 和正文
                ```
                const count = 42
                console.log("Hello, Asky", count)
                ```
                ## Python
                ```python
                def greet(name):
                    return "Hello, " + name
                ```
                """)
            }),
            ("headings", {
                model.prepareForNewNote()
                model.userDidEditText("""
                # 设计评审
                正文与 **粗体**、*斜体*、~~删除线~~
                ## 界面布局
                ### 窗口与工具栏
                #### 编辑区
                ##### 文字格式
                ###### 参考资料
                阅读 [设计文档](https://example.com) 与 `README.md`

                > 先确认标题层级，再核对正文样式

                - [x] 检查浅色模式
                - [ ] 检查深色模式
                """)
            }),
            ("markdown", {
                model.prepareForNewNote()
                model.userDidEditText("""
                # Heading
                中文正文与行内代码 `asklnf`，还有 **粗体** 和 [链接](url)。

                > 一段引用文字
                > 第二行也保留引用样式。

                - 完成设计
                - 检查代码

                ```swift
                let message = "Hello, Asky"
                print(message)
                ```
                """)
            }),
            ("blocks", {
                model.clearToast()
                model.prepareForNewNote()
                model.userDidEditText("""
                >
                # 1. 旅行笔记
                ## 清晨出发
                ### 随身物品
                **加粗 Bold**   *斜体 Italic*   ~~删除线 Strike~~   [链接 Link](https://asky.app)
                行内 `code` 与 `中文 + English` 混排
                > 走到河边的时候，阳光正好落在桥面上。
                > Keep walking. 沿着河岸继续向前，穿过两座小桥，再往左走到旧书店。
                - [ ]
                - [ ] 带好相机
                - [x] Tickets and passports
                - [ ] 记得检查地图 Maps，下载离线区域，并确认周末的末班车时间。
                - 穿过老街，沿着河畔的步道慢慢走到对岸的咖啡店，坐下来休息。
                1. 先到车站寄存行李，再乘坐地铁前往博物馆，下午步行回酒店。
                2. 整理照片
                ```swift
                let name = "杭州"
                print(name)
                ```
                ---
                \(imageReference)
                """)
            }),
            ("wide-buttons", { model.prepareForNewNote() }),
            ("wide", {
                model.prepareForNewNote()
                let wideImage = (try? model.images.save(NSImage(named: "ShareCardBackdropLight")!.tiffRepresentation!)) ?? ""
                model.userDidEditText("""
                # 宽窗排版居中检查
                当记事本窗口拉宽时，正文、标题、代码块与图片应当保持在可读的最大宽度内居中显示，而不是无限拉长铺满整个窗口。

                ```swift
                let greeting = "Hello, Asky"
                print(greeting)
                ```

                ---

                \(wideImage)
                """)
            }),
        ]

        for scheme in [ColorScheme.light, .dark] {
            for mode in modes {
                mode.configure()
                var chrome: [String: CGRect] = [:]
                WindowChromeMeasurement.record = { chrome[$0] = $1 }
                defer { WindowChromeMeasurement.record = nil }
                let renderSize: NSSize
                if mode.name == "blocks" {
                    renderSize = NSSize(width: NotepadWindowController.defaultSize.width,
                                        height: NotepadWindowController.defaultSize.height * 2)
                } else if mode.name == "wide" || mode.name == "wide-buttons" {
                    renderSize = NSSize(width: 1280, height: 560)
                } else if ["compact", "long-title"].contains(mode.name) {
                    renderSize = panel.minSize
                } else {
                    renderSize = NotepadWindowController.defaultSize
                }
                let frame = CGRect(origin: .zero, size: renderSize)
                let renderWindow: NSPanel = mode.name == "blocks"
                    ? OffscreenEditingPanel(contentRect: frame, styleMask: panel.styleMask, backing: .buffered, defer: false)
                    : NotepadPanel(contentRect: frame, styleMask: panel.styleMask, backing: .buffered, defer: false)
                renderWindow.isOpaque = false
                renderWindow.backgroundColor = .clear
                renderWindow.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let renderedModel = mode.name == "post-delete" ? deleted : (mode.name == "list" ? sample : model)
                let host = NSHostingView(
                    rootView: NotepadView(model: renderedModel, deleteNote: { _ in })
                        .frame(width: renderSize.width, height: renderSize.height)
                        .ignoresSafeArea()
                        .environment(\.colorScheme, scheme)
                )
                FrostedWindowChrome.install(host, in: renderWindow)
                try await Task.sleep(for: .milliseconds(160))
                renderWindow.contentView?.layoutSubtreeIfNeeded()
                guard let view = renderWindow.contentView?.superview,
                      let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    throw NSError(domain: "NotepadRegression", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to create offscreen bitmap"])
                }
                func descendant<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
                    if let match = view as? T { return match }
                    for child in view.subviews {
                        if let match = descendant(type, in: child) { return match }
                    }
                    return nil
                }
                if mode.name == "blocks" {
                    guard let editor = renderedModel.editor, let storage = editor.textStorage,
                          let index = editor.imageAttachmentLocations().first,
                          let image = storage.attribute(.attachment, at: index, effectiveRange: nil) as? NotepadImageAttachment,
                          let layout = editor.layoutManager, let container = editor.textContainer else {
                        throw CocoaError(.coderValueNotFound)
                    }
                    editor.setSelectedRange(NSRange(location: 0, length: 0))
                    editor.updateInsertionPointStateAndRestartTimer(false)
                    editor.layoutSubtreeIfNeeded()
                    guard let caret = descendant(NSTextInsertionIndicator.self, in: editor) else {
                        throw CocoaError(.coderValueNotFound)
                    }
                    caret.displayMode = .visible
                    let glyph = layout.glyphIndexForCharacter(at: index)
                    let cell = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                    let size = image.displaySize
                    let ratio = image.previewImage.size.width / image.previewImage.size.height
                    try require(!renderWindow.isVisible && !NSApp.isActive && size.width <= editor.availableContentWidth &&
                                abs(size.width - ratio * size.height) <= 1 && cell.height >= size.height &&
                                cell.maxY + editor.textContainerOrigin.y <= editor.visibleRect.maxY,
                                "Image attachment must fit the column without cropping or stretching: \(cell) / \(size)")
                }
                if mode.name == "post-delete" {
                    try require(descendant(NotepadTextView.self, in: host) == nil && !renderWindow.isVisible && !NSApp.isActive,
                                "The empty page must replace the editor and remain offscreen")
                }
                if mode.name == "list-hover" || mode.name == "list-menu" {
                    guard let anchor = descendant(SettingsMoreMenuAnchorView.self, in: host),
                          let initial = anchor.resolveWindowPlacement()?.rect else {
                        throw NSError(domain: "NotepadRegression", code: 6)
                    }
                    try require(anchor.itemTitles == [
                        L10n.text("无序列表", table: .notepad),
                        L10n.text("有序列表", table: .notepad),
                        L10n.text("任务列表", table: .notepad),
                    ], "List menu titles must stay clean without inline shortcut text: \(anchor.itemTitles)")
                    try require(initial.size == CGSize(width: 46, height: NotepadLayout.headerControlSize),
                                "The list and chevron must share the entire glass capsule: \(initial)")
                    anchor.hoverAction?(true)
                    try await Task.sleep(for: .milliseconds(50))
                    try require(anchor.resolveWindowPlacement()?.rect == initial, "Hover must not shift or resize the list button")
                }
                if mode.name == "list-menu" {
                    let anchor = descendant(SettingsMoreMenuAnchorView.self, in: host)
                    anchor?.openMenu()
                    try await Task.sleep(for: .milliseconds(250))
                    let menu = SettingsMoreMenuPresenter.shared.activeOverlay
                    try require(menu?.window === renderWindow && menu?.model.placement.expandsUpward == true &&
                                menu?.model.menuRows == AgentMenuLayout.rows,
                                "List choices must open upward inside the note")
                    menu?.model.moveHighlight(delta: 1)
                    try require(menu?.model.highlightedID == 0, "Keyboard navigation must start with the first list")
                    menu?.layoutSubtreeIfNeeded()
                    if let menu {
                        let menuRect = menu.model.placement.menuRect
                        let trigger = menu.model.triggerRect
                        try require(abs(menuRect.maxX - trigger.maxX) <= 0.5 &&
                                    abs(menuRect.maxY + 8 - trigger.minY) <= 0.5,
                                    "List choices must expand upward from the right capsule without covering the toolbar")
                        let hit = view.hitTest(NSPoint(x: menuRect.midX, y: view.bounds.height - menuRect.midY))
                        try require(hit?.isDescendant(of: menu) == true, "List choices must receive clicks over the editor")
                    }
                }
                if mode.name == "edit", let editor = model.editor {
                    try require(editor.usesFindBar, "Find must stay inside the note")
                    let expectedTopInset = NotepadLayout.editorInset
                    try require(expectedTopInset >= NotepadLayout.headerControlInset + NotepadLayout.headerControlSize + 12,
                                "Notepad header inset must keep breathing room below top buttons: \(expectedTopInset)")
                    try require(abs((editor.enclosingScrollView?.contentInsets.top ?? 0) - expectedTopInset) < 0.5,
                                "Notepad editor scroll view top inset must match headerInset: \(String(describing: editor.enclosingScrollView?.contentInsets.top))")
                }
                if mode.name == "commands" || mode.name == "filtered-actions" {
                    let all = model.windowMenuItems + LauncherAppMenuCatalog.items(actions: .preview)
                    let items = LauncherAppMenuCatalog.filteredItems(query: model.actionFocus.query, in: all)
                    let expected = AppMenuPlacement.topLeading.frame(anchor: CGRect(x: 8, y: 8, width: 36, height: 36),
                        in: renderSize, listHeight: LauncherAppMenuCatalog.listHeight(for: items),
                        preferredWidth: AppMenuWidth.preferred(for: all))
                    try require(expected.width == AppMenuWidth.preferred(for: all) && expected.minX == 8 && expected.minY == 8
                                && expected.maxY <= renderSize.height - 12, "Top-leading menu bounds")
                    guard let field = descendant(NSTextField.self, in: host) else { throw CocoaError(.coderValueNotFound) }
                    let rect = field.convert(field.bounds, to: host)
                    let midY = host.isFlipped ? rect.midY : host.bounds.height - rect.midY
                    try require(abs(midY - expected.maxY + SettingsSearchField.menuHeight / 2) <= 1
                                && rect.minX >= expected.minX && rect.maxX <= expected.maxX,
                                "Action search must stay below the list: \(rect) in \(expected)")
                }
                if mode.name == "long-title" {
                    func allButtons(in root: NSView) -> [NSButton] {
                        var result: [NSButton] = []
                        if let button = root as? NSButton { result.append(button) }
                        for child in root.subviews { result.append(contentsOf: allButtons(in: child)) }
                        return result
                    }
                    let trafficActions = Set(
                        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                            .compactMap { NSWindow.standardWindowButton($0, for: panel.styleMask)?.action }
                    )
                    let trafficLights = allButtons(in: host).filter { button in
                        button.action.map { trafficActions.contains($0) } ?? false
                    }
                    try require(trafficLights.isEmpty, "Notepad must not render macOS traffic light buttons")

                    let leftButtonPoint = NSPoint(
                        x: NotepadLayout.headerControlInset + NotepadLayout.headerControlSize / 2,
                        y: view.bounds.height - NotepadLayout.headerControlInset - NotepadLayout.headerControlSize / 2
                    )
                    let leftHit = view.hitTest(leftButtonPoint)
                    try require(leftHit === host || leftHit?.isDescendant(of: host) == true,
                                "Top-left actions menu button must be reachable: \(String(describing: leftHit))")

                    for index in 0..<3 {
                        let offset = NotepadLayout.headerControlInset + NotepadLayout.actionPadding
                            + (CGFloat(index) + 0.5) * NotepadLayout.headerControlSize
                        let point = NSPoint(x: view.bounds.width - offset, y: leftButtonPoint.y)
                        let hit = view.hitTest(point)
                        try require(hit === host || hit?.isDescendant(of: host) == true,
                                    "Header right-side action must be reachable: \(String(describing: hit))")
                    }
                    let dragFrame = descendant(WindowSnapDragArea.DragView.self, in: host).map { $0.convert($0.bounds, to: host) } ?? .zero
                    try require(dragFrame.width > 0
                                && dragFrame.minX >= NotepadLayout.headerControlInset + NotepadLayout.headerControlSize - 0.5
                                && dragFrame.maxX <= host.bounds.width - NotepadLayout.headerControlInset - NotepadLayout.actionsWidth + 0.5,
                                "Dragging the title must sit between left menu and right 3 buttons: \(dragFrame)")
                    try require(dragFrame.height >= NotepadLayout.editorInset - 1,
                                "Header drag area must span the full top chrome inset (including top padding): \(dragFrame)")
                    // Top padding above title, title center, below title, and top-left margin must all hit drag views (not the text view).
                    for pt in [
                        NSPoint(x: host.bounds.midX, y: host.bounds.height - 4),
                        NSPoint(x: host.bounds.midX, y: host.bounds.height - NotepadLayout.headerControlInset - NotepadLayout.headerControlSize / 2),
                        NSPoint(x: host.bounds.midX, y: host.bounds.height - NotepadLayout.editorInset + 4),
                        NSPoint(x: DSRadius.window, y: host.bounds.height - NotepadLayout.headerControlInset / 2),
                    ] {
                        let hit = host.hitTest(pt)
                        try require(hit is WindowSnapDragArea.DragView || hit is NotepadWindowDragStrip.DragStripView,
                                    "Header point \(pt) must hit a window drag view instead of \(String(describing: hit))")
                    }

                    try require(TooltipBubble.trailingPaddingWithShortcut == TooltipBubble.verticalPadding
                                && TooltipBubble.trailingPaddingWithoutShortcut == TooltipBubble.leadingPadding
                                && TooltipBubble.cornerRadiusWithShortcut == LauncherActionKeyCap.tagCornerRadius + TooltipBubble.verticalPadding,
                                "TooltipBubble must balance top, bottom, and trailing padding around shortcut keycaps")
                    if let outDir {
                        let tipSize = NSSize(width: 180, height: 64)
                        let tipWindow = NSWindow(
                            contentRect: NSRect(origin: .zero, size: tipSize),
                            styleMask: [.borderless],
                            backing: .buffered,
                            defer: false
                        )
                        tipWindow.isOpaque = false
                        tipWindow.backgroundColor = .clear
                        tipWindow.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                        let tipHost = NSHostingView(
                            rootView: ZStack {
                                ThemeColor.kBackground.color(for: scheme, opaque: true)
                                TooltipBubble(text: L10n.text("新建笔记"), shortcut: "⌘N")
                                    .fixedSize()
                            }
                            .frame(width: tipSize.width, height: tipSize.height)
                            .environment(\.colorScheme, scheme)
                        )
                        tipHost.frame = NSRect(origin: .zero, size: tipSize)
                        tipWindow.contentView = tipHost
                        tipHost.layoutSubtreeIfNeeded()
                        if let tipBitmap = tipHost.bitmapImageRepForCachingDisplay(in: tipHost.bounds) {
                            tipHost.cacheDisplay(in: tipHost.bounds, to: tipBitmap)
                            let tipName = "notepad-tooltip-\(scheme == .dark ? "dark" : "light").png"
                            try tipBitmap.representation(using: .png, properties: [:])?.write(
                                to: outDir.appendingPathComponent(tipName)
                            )
                        }
                    }
                }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                // Use an empty wide document for icon ink. cacheDisplay omits the native
                // glass compositor, so a photo behind it would be counted as button ink.
                if ["compact", "blocks", "wide-buttons"].contains(mode.name) {
                    let buttons = chrome.filter { $0.key.hasPrefix("notepad-") }
                    try require(buttons.count == 13, "Missing toolbar controls")
                    for (name, rect) in buttons {
                        let ink = inkBounds(bitmap, in: rect.insetBy(dx: 3, dy: 4), scheme: scheme)
                        try require(!ink.isNull && abs(ink.midX - rect.midX) <= 1.5 && abs(ink.midY - rect.midY) <= 1.5,
                                    "Off-center icon \(name) for \(mode.name) \(scheme): \(ink) vs \(rect)")
                    }
                }
                if mode.name == "list" || mode.name == "list-menu" {
                    let menu = SettingsMoreMenuPresenter.shared.activeOverlay
                    let overlay = mode.name == "list" ? chrome["picker"] : menu?.model.placement.menuRect
                    guard let rect = overlay else { throw CocoaError(.coderValueNotFound) }
                    try require(CGRect(origin: .zero, size: renderSize).contains(rect), "Menu clipped: \(rect)")
                    if mode.name == "list" {
                        try require(rect.midX == renderSize.width / 2 && abs(rect.midY - renderSize.height / 2) <= 0.5,
                                    "Notes drawer must stay centered: \(rect)")
                    }
                    let height: CGFloat = mode.name == "list" ? 64 : AgentMenuLayout.rowHeight
                    for row in 0..<3 {
                        let y = rect.maxY - AgentMenuLayout.padding - CGFloat(3 - row) * height
                            - CGFloat(2 - row) * (mode.name == "list" ? 0 : AgentMenuLayout.rowSpacing)
                        let area = CGRect(x: rect.minX + 12, y: y + 2, width: rect.width - 24, height: height - 4)
                        let ink = inkBounds(bitmap, in: area, scheme: scheme)
                        try require(!ink.isNull && abs(ink.midY - area.midY) <= 3,
                                    "Clipped row in \(mode.name) \(scheme): \(ink) vs \(area)")
                    }
                }
                if ["blocks", "list", "list-menu"].contains(mode.name) {
                    shots[mode.name + (scheme == .dark ? "dark" : "light")] = bitmap
                }
                guard let png = bitmap.representation(using: .png, properties: [:]), !png.isEmpty else {
                    throw NSError(domain: "NotepadRegression", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to encode rendered PNG"])
                }
                if let outDir {
                    let fileName = "notepad-\(mode.name)-\(scheme == .dark ? "dark" : "light").png"
                    try png.write(to: outDir.appendingPathComponent(fileName))
                }
                if mode.name == "headings" || mode.name == "long-title" {
                    guard let editor = descendant(NotepadTextView.self, in: host), let container = editor.textContainer else {
                        throw NSError(domain: "NotepadRegression", code: 14)
                    }
                    let left = editor.textContainerOrigin.x + container.lineFragmentPadding
                    let right = editor.bounds.width - editor.textContainerOrigin.x - container.containerSize.width
                        + container.lineFragmentPadding
                    try require(abs(left - NotepadLayout.readingInset) <= 1 && abs(left - right) <= 1,
                                "Heading and body must share independent reading margins")
                    try require(!editor.subviews.contains { $0 is NotepadBlockControls.Button },
                                "Headings must have no buttons in the editor margin")
                }
                if mode.name == "wide", let editor = descendant(NotepadTextView.self, in: host),
                   let container = editor.textContainer {
                    let padding = container.lineFragmentPadding
                    let expectedInset = NotepadTextView.horizontalInset(for: editor.bounds.width, lineFragmentPadding: padding)
                    let left = editor.textContainerOrigin.x + padding
                    let right = editor.textContainerOrigin.x + container.containerSize.width - padding
                    let contentWidth = right - left
                    let rightMargin = editor.bounds.width - right
                    try require(left > NotepadLayout.readingInset &&
                                abs(editor.textContainerInset.width - expectedInset) < 0.5,
                                "Wide note must compute centered horizontal inset: actual=\(editor.textContainerInset.width), expected=\(expectedInset)")
                    try require(abs(contentWidth - NotepadTextView.maxContentWidth) <= 1,
                                "Wide note content width must cap at maxContentWidth: actual=\(contentWidth)")
                    try require(abs(left - rightMargin) <= 1,
                                "Wide note content column must be centered: left=\(left), rightMargin=\(rightMargin)")
                    let buttons = editor.subviews.compactMap { $0 as? NSButton }
                    let copy = L10n.text("复制代码")
                    if let copyButton = buttons.first(where: { $0.toolTip == copy }) {
                        try require(copyButton.frame.maxX <= right && copyButton.frame.minX > left,
                                    "Code copy button must stay inside centered code block: \(copyButton.frame), column=\(left)...\(right)")
                    }
                    if let choice = editor.subviews.compactMap({ descendant(SettingsChoiceAnchorView.self, in: $0) }).first {
                        let choiceRect = choice.convert(choice.bounds, to: editor)
                        try require(choiceRect.minX >= left && choiceRect.maxX <= right,
                                    "Code language choice must stay inside centered code block: \(choiceRect), column=\(left)...\(right)")
                    }
                }
                if mode.name == "code-auto", let editor = descendant(NotepadTextView.self, in: host) {
                    let codeBoard = NSPasteboard.withUniqueName()
                    editor.blockControls.copyPasteboard = codeBoard
                    defer { codeBoard.releaseGlobally() }
                    let buttons = editor.subviews.compactMap { $0 as? NSButton }
                    let copy = L10n.text("复制代码")
                    let choices = editor.subviews.compactMap { descendant(SettingsChoiceAnchorView.self, in: $0) }
                        .sorted { $0.convert($0.bounds, to: editor).minY < $1.convert($1.bounds, to: editor).minY }
                    let titles = ["Auto"] + SyntaxLanguage.allCases.map(\.displayName).sorted()
                    try require(buttons.filter { $0.toolTip == copy }.count == 2 && choices.count == 2 &&
                                choices.allSatisfy { $0.itemTitles == titles } && choices[0].selectedIndex == 0 &&
                                choices[1].selectedIndex == titles.firstIndex(of: "Python"),
                                "Each block must have a shared choice with its own selected language and copy button")
                    for choice in choices {
                        let rect = choice.convert(choice.bounds, to: editor)
                        let center = NSPoint(x: rect.midX, y: rect.midY)
                        let hit = view.hitTest(editor.convert(center, to: view.superview))
                        try require(rect.height == SettingsChoiceTriggerSize.compact.height &&
                                    hit !== editor && hit?.isDescendant(of: editor) == true,
                                    "Language selector must use compact height and receive clicks inside the editor")
                    }
                    for button in buttons {
                        let center = NSPoint(x: button.bounds.midX, y: button.bounds.midY)
                        try require(view.hitTest(button.convert(center, to: view.superview)) === button,
                                    "Block button must be reachable: \(String(describing: button.toolTip))")
                    }
                    // Hovering over copy and language controls must never leave an I-beam cursor.
                    let savedCursor = NSCursor.current
                    defer { savedCursor.set() }
                    for target in (buttons as [NSView]) + choices {
                        let rect = target.convert(target.bounds, to: editor)
                        let loc = editor.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
                        let move = NSEvent.mouseEvent(with: .mouseMoved, location: loc, modifierFlags: [],
                            timestamp: 0, windowNumber: renderWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
                        let update = NSEvent.enterExitEvent(with: .cursorUpdate, location: loc, modifierFlags: [],
                            timestamp: 0, windowNumber: renderWindow.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
                        NSCursor.iBeam.set()
                        editor.mouseMoved(with: move)
                        try require(NSCursor.current == .arrow, "Block control hover must set arrow cursor on mouseMoved")
                        NSCursor.iBeam.set()
                        editor.cursorUpdate(with: update)
                        try require(NSCursor.current == .arrow, "Block control hover must set arrow cursor on cursorUpdate")
                    }
                    let original = editor.markdownString
                    let before = editor.subviews.filter { $0 is NotepadBlockControls.Button || descendant(SettingsChoiceAnchorView.self, in: $0) != nil }
                    let offset = (editor.string as NSString).range(of: "今天").location
                    let decoration = editor.textStorage?.attribute(.notepadCodeBlock, at: editor.markdown.blocks[0].start,
                                                                   effectiveRange: nil) as? NSObject
                    editor.insertText("🙂", replacementRange: NSRange(location: offset, length: 0))
                    view.layoutSubtreeIfNeeded()
                    let shifted = editor.textStorage?.attribute(.notepadCodeBlock, at: editor.markdown.blocks[0].start,
                                                                effectiveRange: nil) as? NSObject
                    try require(decoration != nil && decoration == shifted,
                                "Downstream block attributes must remain equal when only the UTF-16 offset changes")
                    try require(before.count == 4 && before.allSatisfy { $0.superview === editor } &&
                                choices.allSatisfy { $0.isDescendant(of: editor) },
                                "Typing above code must retain both hosting views, their choices and native buttons")
                    choices[0].selectItem(at: titles.firstIndex(of: "Swift")!)
                    try await Task.sleep(for: .milliseconds(50))
                    view.layoutSubtreeIfNeeded()
                    try require(editor.markdownString.contains("```swift") && editor.markdown.blocks.last?.label == "Python",
                                "A reused picker must edit the shifted fence")
                    choices[0].selectItem(at: 0)
                    try await Task.sleep(for: .milliseconds(50))
                    editor.insertText("", replacementRange: NSRange(location: offset, length: 2))
                    view.layoutSubtreeIfNeeded()
                    try require(editor.markdownString == original,
                                "Reused controls must preserve the source above both blocks:\nGOT:\n\(editor.markdownString.debugDescription)\nEXPECTED:\n\(original.debugDescription)")
                    choices[0].openMenu()
                    try await Task.sleep(for: .milliseconds(360))
                    guard let menu = SettingsChoicePresenter.shared.activeOverlay, menu.window === renderWindow,
                          menu.model.searchable, menu.model.isExpanded else {
                        throw NSError(domain: "NotepadRegression", code: 10)
                    }
                    view.layoutSubtreeIfNeeded()
                    let rect = menu.model.placement.menuRect
                    let hit = view.hitTest(NSPoint(x: rect.midX, y: view.bounds.height - rect.midY))
                    let trigger = menu.model.triggerRect
                    let limit = view.bounds.width - SettingsChoiceLayout.edgeMargin
                    let preferred = trigger.minX + rect.width <= limit ? trigger.minX : trigger.maxX - rect.width
                    let expectedX = min(max(SettingsChoiceLayout.edgeMargin, preferred), limit - rect.width)
                    let gap = menu.model.placement.expandsUpward ? trigger.minY - rect.maxY : rect.minY - trigger.maxY
                    let alignedToTrigger = abs(rect.minX - expectedX) <= 0.5 && gap == 6 && !rect.intersects(trigger)
                    try require(alignedToTrigger && hit?.isDescendant(of: menu) == true,
                                "Language choices must align to the trigger and receive clicks above the editor")
                    if let outDir {
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        let name = "notepad-language-\(scheme == .dark ? "dark" : "light").png"
                        try bitmap.representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent(name))
                    }
                    menu.model.searchQuery = "swi"
                    try require(menu.model.filteredOptions.map(\.title) == ["Swift"], "Filter code languages by name")
                    menu.model.onSelect(menu.model.filteredOptions[0].id)
                    try await Task.sleep(for: .milliseconds(320))
                    view.layoutSubtreeIfNeeded()
                    try require(editor.markdown.blocks.map(\.label) == ["Swift", "Python"] &&
                                choices[0].selectedIndex == titles.firstIndex(of: "Swift"),
                                "Choosing a filtered language must update only the corresponding block")
                    choices[0].selectItem(at: 0)
                    view.layoutSubtreeIfNeeded()
                    try require(editor.markdownString == original, "Auto must restore the original fence")
                    if let copyButton = buttons.first(where: { $0.toolTip == copy }) as? NotepadBlockControls.Button {
                        let pt = copyButton.convert(NSPoint(x: copyButton.bounds.midX, y: copyButton.bounds.midY), to: nil)
                        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            let ev = NSEvent.mouseEvent(with: type, location: pt, modifierFlags: [],
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: renderWindow.windowNumber,
                                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                            if type == .leftMouseDown { copyButton.mouseDown(with: ev) } else { copyButton.mouseUp(with: ev) }
                        }
                        view.layoutSubtreeIfNeeded()
                        try require(model.toast?.message == L10n.text("复制成功"), "Code copy must also show a toast")
                        try require(copyButton.isShowingCopied && copyButton.symbol == "checkmark",
                                    "Clicking copy must immediately switch to checkmark feedback and survive relayout")
                    }
                }
                if mode.name == "list", let id = sample.selectedNoteID {
                    let identifier = "notepad-list-pin-" + id
                    func pinButton(in root: NSView) -> NSButton? {
                        if let button = root as? NSButton, button.identifier?.rawValue == identifier { return button }
                        for child in root.subviews {
                            if let button = pinButton(in: child) { return button }
                        }
                        return nil
                    }
                    guard let pin = pinButton(in: host) else { throw NSError(domain: "NotepadRegression", code: 10) }
                    let rect = pin.convert(pin.bounds, to: nil)
                    let point = NSPoint(x: rect.midX, y: rect.midY)
                    func clickPin() throws {
                        guard let target = view.hitTest(view.convert(point, from: nil)) as? NSButton,
                              target.identifier?.rawValue == identifier else {
                            throw NSError(domain: "NotepadRegression", code: 11)
                        }
                        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: renderWindow.windowNumber,
                                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                            if type == .leftMouseDown { target.mouseDown(with: event) } else { target.mouseUp(with: event) }
                        }
                    }
                    let outline = pin.image?.tiffRepresentation
                    try clickPin()
                    try require(sample.selectedNote?.isPinned == true && sample.isNoteListOpen,
                                "Pinning the first row must take effect on mouse-up without opening the note")
                    try await Task.sleep(for: .milliseconds(50))
                    host.layoutSubtreeIfNeeded()
                    try require(pinButton(in: host)?.image?.tiffRepresentation != outline &&
                                pinButton(in: host)?.toolTip == L10n.text("取消置顶"),
                                "The first row must switch to a filled pin even when its index stays unchanged")
                    if let outDir {
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        let name = "notepad-pinned-\(scheme == .dark ? "dark" : "light").png"
                        try bitmap.representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent(name))
                    }
                    sample.listSelectionIndex = 1
                    try await Task.sleep(for: .milliseconds(50))
                    host.layoutSubtreeIfNeeded()
                    try clickPin()
                    try require(sample.selectedNote?.isPinned == false && sample.isNoteListOpen,
                                "The pin must stay clickable in the same place when Delete disappears")
                    sample.flushPendingSave(wait: true)
                    try require(sample.store.notes().first?.isPinned == false, "Unpinning must survive reload")
                }
                if mode.name == "list-menu" {
                    let menu = SettingsMoreMenuPresenter.shared.activeOverlay
                    menu?.model.onInvoke(2)
                    try require(model.pendingFormatAction?.action == .taskList && menu?.model.isExpanded == false,
                                "Choosing a task list must format the selection and close the menu")
                    try await Task.sleep(for: .milliseconds(150))
                }
            }
        }
        try saveBlockAudit(shots)
        await app.shutdown()
        print("3. Window surface, multi-screen clamping and offscreen visual renders passed")
    }

    // MARK: - 4. Semantic Native Markdown Editing, Format Clearing, List Editing & IME Guard

    private static func checkSemanticBlockInputRules(_ editor: NotepadTextView, storage: NSTextStorage) throws {
        func type(_ text: String) {
            editor.insertText(text, replacementRange: editor.selectedRange())
        }

        // H1-H6 via `# `..`###### ` InputRules, Enter returns to body, Backspace at start clears heading.
        var previousSize = CGFloat.greatestFiniteMagnitude
        for level in 1...6 {
            editor.replaceEntireDocument("")
            let hashes = String(repeating: "#", count: level)
            type(hashes)
            try require(editor.string == hashes, "Bare hashes stay literal until Space")
            type(" ")
            try require(editor.string.isEmpty &&
                        (editor.typingAttributes[.notepadBlock] as? NotepadBlockStyle)?.headingLevel == level,
                        "Space after \(hashes) must activate H\(level) without keeping literal hashes")
            type("标题")
            try require(editor.string == "标题" && editor.markdownString == "\(hashes) 标题",
                        "H\(level) must store clean text and serialize canonical Markdown: \(editor.markdownString.debugDescription)")
            let size = (storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize ?? 0
            try require(size < previousSize && size > NotepadTextView.editorFont.pointSize,
                        "H\(level) font size must decrease monotonically")
            previousSize = size

            // Enter moves to a plain body line below.
            editor.insertNewline(nil)
            type("正文")
            try require(editor.markdown.blockStyle(at: storage.length - 1, in: storage) == .body,
                        "Heading must not leak into the next paragraph")

            // Backspace at start of heading immediately clears heading back to body.
            editor.replaceEntireDocument("\(hashes) 标题")
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            editor.deleteBackward(nil)
            try require(editor.markdownString == "标题" &&
                        editor.markdown.blockStyle(at: 0, in: storage) == .body,
                        "Backspace at start of H\(level) must clear heading format cleanly")
        }

        for marker in ["- [ ]", "- [x]"] {
            editor.replaceEntireDocument("")
            for c in marker + " 任务" { type(String(c)) }
            try require(editor.markdownString == marker + " 任务" &&
                        storage.attribute(.notepadTask, at: 0, effectiveRange: nil) != nil,
                        "Typing a task marker one key at a time must replace the bullet")
            editor.replaceEntireDocument(marker + "\n尾行")
            try require(storage.attribute(.notepadTask, at: 0, effectiveRange: nil) != nil,
                        "Empty task without a trailing space must keep its checkbox")
        }
        editor.replaceEntireDocument("1. 第一行\n2. 第二行")
        let indents = [0, storage.length - 1].map {
            (storage.attribute(.paragraphStyle, at: $0, effectiveRange: nil) as? NSParagraphStyle)?.headIndent
        }
        try require(indents[0] != nil && indents[0] == indents[1], "Equal-length numbers need a shared text column")

        // Typing, pasting into a pending heading, or reopening Markdown must never
        // turn a title marker into the next paragraph's list continuation.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        for level in 1...6 {
            let hashes = String(repeating: "#", count: level)
            editor.replaceEntireDocument(hashes + " 1. 标题选中正文")
            editor.setSelectedRange((editor.string as NSString).range(of: "选中"))
            editor.insertNewlineIgnoringFieldEditor(nil)
            try require(editor.markdownString == hashes + " 1. 标题\n正文", "Return on selected title text must start a body")
            editor.undoManager?.undo()
            try require(editor.markdownString == hashes + " 1. 标题选中正文", "Undo must restore the entire numbered title")
            for title in ["1. 标题", "1. **标题**", "- 标题", "- [ ] 标题", "- [x] 标题"] {
                for method in ["type", "paste", "load"] {
                    let heading = hashes + " " + title
                    editor.replaceEntireDocument(method == "load" ? heading : "")
                    if method == "load" {
                        editor.setSelectedRange(NSRange(location: storage.length, length: 0))
                    } else {
                        type(hashes + " ")
                        if method == "paste" {
                            pasteboard.clearContents()
                            pasteboard.setString(title, forType: .string)
                            try require(editor.pasteMarkdownOrPlainText(from: pasteboard), "Heading paste failed")
                        } else {
                            for character in title { type(String(character)) }
                        }
                    }
                    try require(editor.markdown.blockStyle(at: 0, in: storage).headingLevel == level &&
                                editor.markdownString == heading, "Lost \(method) heading: \(heading) -> \(editor.markdownString)")
                    editor.insertNewline(nil)
                    try require(editor.explicitPendingBlock == .body, "Return after \(heading) must arm plain text")
                    type("正文")
                    try require(editor.markdownString == heading + "\n正文" &&
                                editor.markdown.blockStyle(at: storage.length - 1, in: storage) == .body,
                                "Unexpected list continuation after \(method) \(heading): \(editor.markdownString)")
                }
            }
        }

        // Bullet, ordered, task, quote, divider, and fenced code block InputRules.
        for token in ["-", "*", "+"] {
            editor.replaceEntireDocument("")
            type(token + " ")
            type("项目")
            try require(editor.string == "项目" && editor.markdownString == "- 项目",
                        "InputRule for \(token) must produce semantic bullet list")
        }
        editor.replaceEntireDocument("")
        type("1. ")
        type("第一项")
        try require(editor.string == "第一项" && editor.markdownString == "1. 第一项",
                    "InputRule for 1. must produce semantic ordered list")

        editor.replaceEntireDocument("")
        type("[] ")
        type("待办")
        try require(editor.string == "待办" && editor.markdownString == "- [ ] 待办",
                    "InputRule for [] must produce semantic task list")

        editor.replaceEntireDocument("")
        type("> ")
        type("引用")
        try require(editor.string == "引用" && editor.markdownString == "> 引用",
                    "InputRule for > must produce semantic blockquote")
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.deleteBackward(nil)
        try require(editor.markdownString == "引用" && editor.markdown.blockStyle(at: 0, in: storage) == .body,
                    "Backspace at start of quote must clear quote back to body")

        editor.replaceEntireDocument("")
        type("--- ")
        try require(editor.markdownString.hasPrefix("---\n") && !editor.string.contains("---"),
                    "InputRule for --- must insert atomic divider attachment")

        editor.replaceEntireDocument("")
        type("```swift ")
        type("let x = 1")
        try require(editor.string == "let x = 1" && editor.markdownString == "```swift\nlet x = 1\n```",
                    "Fence InputRule must create semantic code block without fence lines in buffer: \(editor.markdownString.debugDescription)")
    }

    private static func checkInlineInputRulesAndFormatClearing(_ editor: NotepadTextView, storage: NSTextStorage) throws {
        func type(_ text: String) {
            editor.insertText(text, replacementRange: editor.selectedRange())
        }

        // Inline InputRules: **bold**, *italic*, ~~strike~~, `code`, [label](url).
        editor.replaceEntireDocument("")
        type("**加粗**")
        try require(editor.string == "加粗" && editor.markdownString == "**加粗**" &&
                    (storage.attribute(.notepadBold, at: 0, effectiveRange: nil) as? Bool) == true,
                    "Bold InputRule must remove asterisks and apply semantic bold")
        type("正常")
        try require(editor.markdownString == "**加粗**正常" &&
                    storage.attribute(.notepadBold, at: 2, effectiveRange: nil) == nil,
                    "Typing after bold InputRule must naturally return to plain text")

        editor.replaceEntireDocument("")
        type("*斜体*")
        type(" ")
        type("~~删除~~")
        type(" ")
        type("`code`")
        type(" ")
        type("[Asky](https://asky.app)")
        try require(editor.string == "斜体 删除 code Asky" &&
                    editor.markdownString == "*斜体* ~~删除~~ `code` [Asky](https://asky.app)",
                    "All inline InputRules must strip syntax and round-trip cleanly: \(editor.markdownString.debugDescription)")

        // Format CLEARING: selection toggle, collapsed-caret-inside-span clear, and Undo.
        editor.replaceEntireDocument("**加粗词**")
        editor.setSelectedRange(NSRange(location: 1, length: 0)) // collapsed caret strictly inside "加粗词"
        editor.applyMarkdownAction(.bold)
        try require(editor.markdownString == "加粗词" && storage.attribute(.notepadBold, at: 0, effectiveRange: nil) == nil,
                    "Pressing Cmd+B inside a bold span must clear bold cleanly: \(editor.markdownString.debugDescription)")
        editor.undoManager?.undo()
        try require(editor.markdownString == "**加粗词**", "Undo must restore cleared bold")

        editor.replaceEntireDocument("`inline`")
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        editor.applyMarkdownAction(.inlineCode)
        try require(editor.markdownString == "inline" && storage.attribute(.notepadInlineCode, at: 0, effectiveRange: nil) == nil,
                    "Pressing Cmd+E inside inline code must clear inline code cleanly")

        editor.replaceEntireDocument("[Asky](https://asky.app)")
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        editor.applyMarkdownAction(.link)
        try require(editor.markdownString == "Asky" && storage.attribute(.notepadLink, at: 0, effectiveRange: nil) == nil,
                    "Pressing Cmd+K on a link must clear the link cleanly")

        // Code block toggle/unwrap via action and Backspace at line 1.
        editor.replaceEntireDocument("```swift\nlet a = 1\n```")
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        editor.applyMarkdownAction(.codeBlock)
        try require(editor.markdownString == "let a = 1" && editor.markdown.blocks.isEmpty,
                    "Pressing codeBlock shortcut inside a code block must unwrap it cleanly")
        editor.undoManager?.undo()
        try require(editor.markdownString == "```swift\nlet a = 1\n```", "Undo must restore unwrapped code block")

        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.deleteBackward(nil)
        try require(editor.markdownString == "let a = 1" && editor.markdown.blocks.isEmpty,
                    "Backspace at start of code block line 1 must unwrap cleanly")
    }

    private static func checkCodeBlocksListsAndLinks(_ editor: NotepadTextView, layout: NotepadLayoutManager,
                                                     container: NSTextContainer, storage: NSTextStorage) throws {
        // Syntax highlighting, Auto detection, copy, language switch + Undo.
        let code = "const answer = 42\nconsole.log(\"你好😄\")"
        let source = "# 示例\n正文\n```\n" + code + "\n```\n结尾"
        editor.replaceEntireDocument(source)
        try require(editor.markdown.blocks.count == 1 && editor.markdown.blocks[0].label == "Auto",
                    "Unlabeled fence should default to Auto")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try require(editor.copyCode(editor.markdown.blocks[0], to: board) && board.string(forType: .string) == code,
                    "copyCode must copy pure code body without fences")
        editor.setLanguage(.swift, for: editor.markdown.blocks[0])
        try require(editor.markdown.blocks[0].language == .swift && editor.markdownString.contains("```swift\n"),
                    "Changing language must persist in serialized Markdown")
        editor.undoManager?.undo()
        try require(editor.markdown.blocks[0].label == "Auto", "Language change must undo cleanly")

        // Code block exit via Cmd+Return and Down arrow at EOF.
        editor.replaceEntireDocument("```\nlet a = 1\n```")
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        try require(editor.exitCurrentCodeBlock() && editor.selectedRange().location == storage.length,
                    "exitCurrentCodeBlock must create and move to a body line below")
        editor.insertText("正文", replacementRange: editor.selectedRange())
        try require(editor.markdownString == "```\nlet a = 1\n```\n正文",
                    "Text typed after exiting code block must be plain body: \(editor.markdownString.debugDescription)")

        editor.replaceEntireDocument("```\nlet a = 1\n```")
        editor.setSelectedRange(NSRange(location: storage.length, length: 0))
        editor.moveDown(nil)
        editor.insertText("下", replacementRange: editor.selectedRange())
        try require(editor.markdownString == "```\nlet a = 1\n```\n下",
                    "Down arrow at trailing code block end must exit cleanly")

        // Plain prose in Auto code block must not receive bogus keyword colors.
        editor.replaceEntireDocument("```\ncoding is beautiful\n那是健康法\n```")
        let isOffset = (editor.string as NSString).range(of: "is").location
        try require(storage.attribute(.foregroundColor, at: isOffset, effectiveRange: nil) as? NSColor == editor.editorTextColor,
                    "Plain prose in Auto code block must not be falsely syntax-colored")

        // Deeply indented lists (Tab x 4) and 4-space / Tab lines must NEVER turn into code blocks!
        for sample in ["    - 四空格无序列表", "    - [ ] 四空格任务", "    1. 四空格有序", "    普通缩进正文", "\t制表符正文"] {
            editor.replaceEntireDocument(sample)
            try require(editor.markdown.blocks.isEmpty && !editor.markdown.isCode(at: max(0, storage.length - 1)),
                        "Indented non-fenced content must NEVER become a code block: \(sample.debugDescription)")
        }
        editor.replaceEntireDocument("- 项")
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        for _ in 0..<4 { editor.insertTab(nil) }
        editor.insertText("内容", replacementRange: editor.selectedRange())
        try require(editor.markdown.blocks.isEmpty &&
                    editor.markdown.blockStyle(at: 0, in: storage).isList &&
                    editor.markdownString == "        - 项内容",
                    "Deeply tabbed list item must stay a list item when typing: \(editor.markdownString.debugDescription)")

        // Ordered list auto-continuation, Tab nesting, Shift-Tab outdenting, and renumbering.
        editor.replaceEntireDocument("1. one\n2. two\n3. three")
        let twoLoc = (editor.string as NSString).range(of: "two").location
        editor.setSelectedRange(NSRange(location: twoLoc, length: 0))
        editor.insertTab(nil)
        try require(editor.markdownString == "1. one\n  1. two\n2. three",
                    "Tab must indent and renumber ordered lists: \(editor.markdownString.debugDescription)")
        editor.insertBacktab(nil)
        try require(editor.markdownString == "1. one\n2. two\n3. three",
                    "Shift-Tab must outdent and renumber ordered lists: \(editor.markdownString.debugDescription)")

        // Return continuation and empty list item exit.
        editor.replaceEntireDocument("- first")
        editor.setSelectedRange(NSRange(location: storage.length, length: 0))
        editor.insertNewline(nil)
        editor.insertText("second", replacementRange: editor.selectedRange())
        try require(editor.markdownString == "- first\n- second",
                    "Return must auto-continue unordered list: \(editor.markdownString.debugDescription)")
        editor.insertNewline(nil)
        editor.insertNewline(nil)
        try require(editor.markdownString == "- first\n- second\n",
                    "Return on empty list item must exit list: \(editor.markdownString.debugDescription)")

        // Clickable links: safe schemes resolve while unsafe schemes are rejected.
        editor.replaceEntireDocument("[Asky](https://asky.app) [危险](javascript:alert(1))")
        layout.ensureLayout(for: container)
        let askyGlyph = layout.glyphIndexForCharacter(at: 1)
        let askyRect = layout.boundingRect(forGlyphRange: NSRange(location: askyGlyph, length: 1), in: container)
            .offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
        try require(editor.linkURL(at: NSPoint(x: askyRect.midX, y: askyRect.midY))?.absoluteString == "https://asky.app",
                    "Safe link must resolve for click-to-open")
        let badLoc = (editor.string as NSString).range(of: "危").location
        let badGlyph = layout.glyphIndexForCharacter(at: badLoc)
        let badRect = layout.boundingRect(forGlyphRange: NSRange(location: badGlyph, length: 1), in: container)
            .offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
        try require(editor.linkURL(at: NSPoint(x: badRect.midX, y: badRect.midY)) == nil,
                    "Unsafe javascript: link must never resolve for click-to-open")
    }

    private static func checkTaskMarks(_ editor: NotepadTextView, layout: NotepadLayoutManager,
                                       container: NSTextContainer) throws {
        let originalInset = editor.textContainerInset
        let originalCursor = NSCursor.current
        defer {
            editor.textContainerInset = originalInset
            originalCursor.set()
        }
        editor.textContainerInset = NSSize(width: 19, height: 20)
        let source = "- [ ] 计划拍照\n- [x] 订好车票\n- 普通项目"
        editor.replaceEntireDocument(source)
        let selection = (editor.string as NSString).range(of: "车票")
        func point(_ text: String) -> NSPoint {
            layout.ensureLayout(for: container)
            let index = (editor.string as NSString).range(of: text).location
            let glyph = layout.glyphIndexForCharacter(at: index)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            return NSPoint(x: editor.textContainerOrigin.x + container.lineFragmentPadding + 8,
                           y: editor.textContainerOrigin.y + line.midY)
        }
        for scheme in [ColorScheme.light, .dark] {
            editor.editorScheme = scheme
            for checked in [false, true] {
                let task = NotepadBlockStyle(.task(level: 0, checked: checked))
                let glyph = editor.markdown.visualDecorationAttributes(for: task, editor: editor)[.notepadTask] as? NSImage
                try require(glyph?.size == CGSize(width: DSSizing.checkbox, height: DSSizing.checkbox),
                            "Task lists must use the shared checkbox glyph")
            }
            editor.setSelectedRange(selection)
            let first = point("计划")
            let body = NSPoint(x: first.x + 30, y: first.y)
            try require(!editor.toggleTask(at: point("普通")) && !editor.toggleTask(at: body) &&
                        !editor.toggleTask(at: first, modifiers: .shift),
                        "Ordinary bullets and task text must remain editable")
            try require(editor.toggleTask(at: first) &&
                        editor.markdownString == source.replacingOccurrences(of: "[ ]", with: "[x]") &&
                        editor.selectedRange() == selection,
                        "Checking a task must preserve selection and update Markdown")
            editor.undoManager?.undo()
            try require(editor.markdownString == source, "Undo must restore unchecked task")
        }
        editor.editorScheme = .light
    }

    private static func checkQuoteCaretEmptyLinesAndChineseIME(
        _ editor: NotepadTextView,
        coordinator: NotepadEditorView.Coordinator,
        layout: NotepadLayoutManager,
        container: NSTextContainer,
        storage: NSTextStorage
    ) throws {
        var latestMarkdown = ""
        let prevOnTextChange = coordinator.onTextChange
        coordinator.onTextChange = { latestMarkdown = $0 }
        defer { coordinator.onTextChange = prevOnTextChange }

        let baseX = editor.textContainerOrigin.x + container.lineFragmentPadding
        let probeCaret = NSRect(x: baseX, y: 20, width: 2, height: 18)

        // 1. Blockquote: Return continues quote with caret cleanly right of the quote bar;
        //    Chinese IME preserves quote; double Return exits back to body & left margin.
        editor.replaceEntireDocument("> 你发了开始分开了")
        editor.setSelectedRange(NSRange(location: storage.length, length: 0))
        editor.insertNewline(nil)
        let quoteBlock = editor.typingAttributes[.notepadBlock] as? NotepadBlockStyle
        try require(quoteBlock?.quoteDepth == 1 && layout.trailingEmptyBlock?.quoteDepth == 1,
                    "Return inside blockquote must continue quote on the live empty trailing line")
        let quoteCaret = editor.caretRect(probeCaret)
        let expectedQuoteX = baseX + MarkdownTextStyle.quoteWidth + MarkdownTextStyle.quoteGap
        try require(abs(quoteCaret.origin.x - expectedQuoteX) < 0.5,
                    "Blockquote trailing empty line caret must clear the quote bar: actual=\(quoteCaret.origin.x), expected=\(expectedQuoteX)")

        // Chinese IME composition on empty trailing quote line must keep `.notepadQuote` visible & commit cleanly.
        editor.setMarkedText("dierhang", selectedRange: NSRange(location: 8, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        let quoteMarkedLoc = editor.markedRange().location
        try require(quoteMarkedLoc != NSNotFound &&
                    storage.attribute(.notepadQuote, at: quoteMarkedLoc, effectiveRange: nil) != nil,
                    "Quote bar decoration must remain visible during Chinese IME composition")
        editor.insertText("第二行", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.flushPendingEdit()
        try require(editor.markdownString == "> 你发了开始分开了\n> 第二行" &&
                    latestMarkdown == "> 你发了开始分开了\n> 第二行",
                    "Chinese IME commit on quote line must preserve quote and notify model: \(editor.markdownString.debugDescription)")

        // Second Return on an empty quote line exits cleanly to `.body` and returns caret to baseX.
        editor.insertNewline(nil)
        editor.insertNewline(nil)
        try require((editor.typingAttributes[.notepadBlock] as? NotepadBlockStyle) == .body &&
                    layout.trailingEmptyBlock == .body,
                    "Second Return on empty quote line must exit to .body")
        try require(abs(editor.caretRect(probeCaret).origin.x - baseX) < 0.5,
                    "Caret must return to left margin after exiting quote")

        // 2. Unordered list on empty doc + toolbar toggle + Chinese IME compose/cancel/commit + Return + Backspace.
        editor.replaceEntireDocument("")
        editor.applyMarkdownAction(.unorderedList)
        try require((editor.typingAttributes[.notepadBlock] as? NotepadBlockStyle)?.kind == .bullet(level: 0) &&
                    layout.trailingEmptyBlock?.kind == .bullet(level: 0),
                    "Toolbar unorderedList on empty doc must arm .bullet(0)")
        let bulletIndent = MarkdownTextStyle.bulletWidth + MarkdownTextStyle.markerGap
        try require(abs(editor.caretRect(probeCaret).origin.x - (baseX + bulletIndent)) < 0.5,
                    "Empty unordered list caret must indent past bullet: actual=\(editor.caretRect(probeCaret).origin.x)")

        // Compose pinyin -> bullet decoration stays visible; cancel with Esc -> bullet still armed!
        editor.setMarkedText("diyixiang", selectedRange: NSRange(location: 9, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try require(storage.length > 0 &&
                    storage.attribute(.notepadListMarker, at: 0, effectiveRange: nil) != nil,
                    "Bullet marker must stay visible while typing Chinese pinyin")
        editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try require(storage.length == 0 &&
                    (editor.typingAttributes[.notepadBlock] as? NotepadBlockStyle)?.kind == .bullet(level: 0),
                    "Cancelling IME on empty bullet line must keep .bullet(0) armed")

        // Re-compose and commit Chinese text -> stays bullet and notifies document change.
        editor.setMarkedText("diyixiang", selectedRange: NSRange(location: 9, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.insertText("第一项", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.flushPendingEdit()
        try require(editor.markdownString == "- 第一项" && latestMarkdown == "- 第一项",
                    "Chinese IME commit on empty bullet line must serialize '- 第一项' and notify: \(editor.markdownString.debugDescription)")

        // Return continues bullet with indented caret; Chinese IME commits second item.
        editor.insertNewline(nil)
        try require(abs(editor.caretRect(probeCaret).origin.x - (baseX + bulletIndent)) < 0.5,
                    "Continued empty bullet line caret must indent past bullet")
        editor.setMarkedText("dierxiang", selectedRange: NSRange(location: 9, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.insertText("第二项", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.flushPendingEdit()
        try require(editor.markdownString == "- 第一项\n- 第二项" &&
                    latestMarkdown == "- 第一项\n- 第二项",
                    "Second bullet item via Chinese IME failed: \(editor.markdownString.debugDescription)")

        // Return then Backspace on empty trailing bullet line clears back to `.body`.
        editor.insertNewline(nil)
        editor.deleteBackward(nil)
        try require((editor.typingAttributes[.notepadBlock] as? NotepadBlockStyle) == .body &&
                    abs(editor.caretRect(probeCaret).origin.x - baseX) < 0.5,
                    "Backspace on empty trailing bullet line must clear back to .body")

        // Toggle whole unordered list OFF via toolbar action.
        editor.replaceEntireDocument("- 第一项\n- 第二项")
        editor.setSelectedRange(NSRange(location: 0, length: storage.length))
        editor.applyMarkdownAction(.unorderedList)
        try require(editor.markdownString == "第一项\n第二项",
                    "Toggling unorderedList on an existing list must clear it cleanly: \(editor.markdownString.debugDescription)")

        // 3. Empty middle line (non-EOF `\n`) list activation, caret indentation, and Chinese IME commit.
        editor.replaceEntireDocument("第一行\n\n第三行")
        let midLineOffset = ("第一行\n" as NSString).length
        editor.setSelectedRange(NSRange(location: midLineOffset, length: 0))
        editor.applyMarkdownAction(.unorderedList)
        try require(abs(editor.caretRect(probeCaret).origin.x - (baseX + bulletIndent)) < 0.5,
                    "Empty middle bullet line caret must indent past bullet: actual=\(editor.caretRect(probeCaret).origin.x)")
        editor.setMarkedText("zhongjian", selectedRange: NSRange(location: 9, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.insertText("中间项", replacementRange: NSRange(location: NSNotFound, length: 0))
        try require(editor.markdownString == "第一行\n- 中间项\n第三行",
                    "Middle empty bullet line Chinese IME commit failed: \(editor.markdownString.debugDescription)")

        // 4. Ordered list, task list, and heading with Chinese IME on empty doc.
        editor.replaceEntireDocument("")
        editor.applyMarkdownAction(.orderedList)
        editor.setMarkedText("youxu", selectedRange: NSRange(location: 5, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.insertText("有序", replacementRange: NSRange(location: NSNotFound, length: 0))
        try require(editor.markdownString == "1. 有序", "Ordered list Chinese IME failed: \(editor.markdownString.debugDescription)")

        editor.replaceEntireDocument("")
        editor.applyMarkdownAction(.taskList)
        editor.setMarkedText("renwu", selectedRange: NSRange(location: 5, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.insertText("任务", replacementRange: NSRange(location: NSNotFound, length: 0))
        try require(editor.markdownString == "- [ ] 任务", "Task list Chinese IME failed: \(editor.markdownString.debugDescription)")

        editor.replaceEntireDocument("")
        editor.applyMarkdownAction(.heading1)
        editor.setMarkedText("biaoti", selectedRange: NSRange(location: 6, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.insertText("标题", replacementRange: NSRange(location: NSNotFound, length: 0))
        try require(editor.markdownString == "# 标题", "Heading Chinese IME failed: \(editor.markdownString.debugDescription)")

        // 5. Exiting a trailing code block must clear `trailingEmptyBlock` so card background stops cleanly.
        editor.replaceEntireDocument("```swift\nlet a = 1\n```")
        editor.setSelectedRange(NSRange(location: storage.length, length: 0))
        try require(editor.exitCurrentCodeBlock() && layout.trailingEmptyBlock == .body,
                    "Exiting trailing code block must reset trailingEmptyBlock to .body")

        // 6. List item spacing must stay constant before and after pressing Return (zero sudden jump),
        //    and block transitions (quote -> body -> bullet -> ordered -> task -> quote) must have clean gaps.
        editor.replaceEntireDocument("上文段落\n- 列表一")
        let bullet1Loc = (editor.string as NSString).range(of: "列表一").location
        let bodySpacingBefore = (storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacing ?? 0
        let bulletSpacingBefore = (storage.attribute(.paragraphStyle, at: bullet1Loc, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacing ?? 0
        editor.setSelectedRange(NSRange(location: storage.length, length: 0))
        editor.insertNewline(nil)
        editor.insertText("列表二", replacementRange: editor.selectedRange())
        let bodySpacingAfter = (storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacing ?? 0
        let bulletSpacingAfter = (storage.attribute(.paragraphStyle, at: bullet1Loc, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacing ?? 0
        try require(abs(bodySpacingBefore - bodySpacingAfter) < 0.01 && bodySpacingBefore >= 6,
                    "Body paragraph spacing above list must not jump after Enter: before=\(bodySpacingBefore), after=\(bodySpacingAfter)")
        try require(abs(bulletSpacingBefore - bulletSpacingAfter) < 0.01 && bulletSpacingBefore == NotepadMarkdown.listItemSpacing,
                    "List item spacing must stay uniform before and after Enter: before=\(bulletSpacingBefore), after=\(bulletSpacingAfter)")

        editor.replaceEntireDocument("> 引用一\n正文段落\n- 无序一\n1. 有序一\n- [ ] 任务一\n> 引用二")
        func paraAt(_ needle: String) -> NSParagraphStyle? {
            let loc = (editor.string as NSString).range(of: needle).location
            guard loc != NSNotFound else { return nil }
            return storage.attribute(.paragraphStyle, at: loc, effectiveRange: nil) as? NSParagraphStyle
        }
        let q1 = paraAt("引用一"), b1 = paraAt("正文段落"), u1 = paraAt("无序一"), o1 = paraAt("有序一"), t1 = paraAt("任务一"), q2 = paraAt("引用二")
        try require((q1?.paragraphSpacing ?? 0) + (b1?.paragraphSpacingBefore ?? 0) >= 8,
                    "Quote-to-body transition must have visible paragraph spacing")
        try require((b1?.paragraphSpacing ?? 0) + (u1?.paragraphSpacingBefore ?? 0) >= 8,
                    "Body-to-list transition must have visible paragraph spacing")
        try require((u1?.paragraphSpacing ?? 0) + (o1?.paragraphSpacingBefore ?? 0) >= 10,
                    "Bullet-to-ordered transition must separate distinct list kinds")
        try require((t1?.paragraphSpacing ?? 0) + (q2?.paragraphSpacingBefore ?? 0) >= 10,
                    "Task-to-quote transition must separate task list and blockquote")

        // 7. Inline code badge must enclose the full glyph run AND maintain visible white gap
        //    from adjacent CJK/Latin characters via `.kern` (both with and without spaces).
        editor.replaceEntireDocument("三联付款`nsadklj`sdfnlsanf asbfjk `nsafklasdn`")
        layout.ensureLayout(for: container)
        let tightRange = (editor.string as NSString).range(of: "nsadklj")
        let spacedRange = (editor.string as NSString).range(of: "nsafklasdn")
        try require(storage.attribute(.notepadInlineCode, at: tightRange.location, effectiveRange: nil) as? Bool == true &&
                    storage.attribute(.chatInlineCode, at: tightRange.location, effectiveRange: nil) == nil &&
                    layout.inlineCodeOuterGap == 0,
                    "Notepad inline code must render via .notepadInlineCode without legacy inward backtick gap")
        let leftTightKern = (storage.attribute(.kern, at: tightRange.location - 1, effectiveRange: nil) as? CGFloat) ?? 0
        let rightTightKern = (storage.attribute(.kern, at: NSMaxRange(tightRange) - 1, effectiveRange: nil) as? CGFloat) ?? 0
        try require(abs(leftTightKern - NotepadMarkdown.inlineCodeTightKern) < 0.01 &&
                    abs(rightTightKern - NotepadMarkdown.inlineCodeTightKern) < 0.01,
                    "Inline code adjacent to text without spaces must add symmetric breathing kern: left=\(leftTightKern), right=\(rightTightKern)")
        let tightGlyphs = layout.glyphRange(forCharacterRange: tightRange, actualCharacterRange: nil)
        let tightFrag = layout.lineFragmentRect(forGlyphAt: tightGlyphs.location, effectiveRange: nil)
        let codeFont = (storage.attribute(.font, at: tightRange.location, effectiveRange: nil) as? NSFont)
            ?? NotepadTextView.typography.inlineCodeFont
        let tightPill = layout.inlineCodePillRect(for: tightGlyphs, in: container, fragment: tightFrag,
                                                  font: codeFont, origin: editor.textContainerOrigin)
        let afterCharGlyph = layout.glyphIndexForCharacter(at: NSMaxRange(tightRange))
        let afterCharBounds = layout.boundingRect(forGlyphRange: NSRange(location: afterCharGlyph, length: 1), in: container)
        try require(tightPill.maxX + 2.0 <= afterCharBounds.minX + editor.textContainerOrigin.x,
                    "Inline code pill must leave clean white gap before following text: pillMaxX=\(tightPill.maxX), nextMinX=\(afterCharBounds.minX + editor.textContainerOrigin.x)")
        let spacedGlyphs = layout.glyphRange(forCharacterRange: spacedRange, actualCharacterRange: nil)
        let spacedFrag = layout.lineFragmentRect(forGlyphAt: spacedGlyphs.location, effectiveRange: nil)
        let spacedBounds = layout.boundingRect(forGlyphRange: spacedGlyphs, in: container)
        let spacedPill = layout.inlineCodePillRect(for: spacedGlyphs, in: container, fragment: spacedFrag,
                                                   font: codeFont, origin: editor.textContainerOrigin)
        try require(spacedPill.minX <= spacedBounds.minX + editor.textContainerOrigin.x &&
                    spacedPill.maxX >= spacedBounds.maxX + editor.textContainerOrigin.x,
                    "Inline code pill must fully enclose first and last glyphs: pill=\(spacedPill), glyphs=\(spacedBounds)")

        // 8. Empty middle list item (`\n`) must use the font's standard baseline (not dropped to bottom).
        editor.replaceEntireDocument("- 列表一\n- 列表二")
        editor.setSelectedRange(NSRange(location: ("列表一" as NSString).length, length: 0))
        editor.insertNewline(nil)
        layout.ensureLayout(for: container)
        let emptyBulletOffset = ("列表一\n" as NSString).length
        let emptyBulletGlyph = layout.glyphIndexForCharacter(at: emptyBulletOffset)
        let emptyBaseline = layout.markerBaselineY(at: emptyBulletOffset, glyph: emptyBulletGlyph, font: NotepadTextView.editorFont)
        let expectedBaseline = layout.defaultBaselineOffset(for: NotepadTextView.editorFont)
        try require(abs(emptyBaseline - expectedBaseline) < 0.01,
                    "Empty middle bullet line must use standard font baseline instead of fragment bottom: actual=\(emptyBaseline), expected=\(expectedBaseline)")

        // 9. Blockquote visual bounds must add symmetric top & bottom padding around CJK line fragments.
        editor.replaceEntireDocument("> 你发了开始分开了\n> 拿上来了发顺丰")
        layout.ensureLayout(for: container)
        let quoteFull = NSRange(location: 0, length: storage.length)
        let quoteGlyphs = layout.glyphRange(forCharacterRange: quoteFull, actualCharacterRange: nil)
        let (qTop, qBottom) = layout.quoteVisualBounds(for: quoteGlyphs, fullBlock: quoteFull, depth: 1)
        let firstUsed = layout.lineFragmentUsedRect(forGlyphAt: quoteGlyphs.location, effectiveRange: nil)
        let expectedTop = firstUsed.minY - NotepadMarkdown.quoteVerticalPadding
        let lastFrag = layout.lineFragmentRect(forGlyphAt: NSMaxRange(quoteGlyphs) - 1, effectiveRange: nil)
        let lastBaseline = lastFrag.minY + layout.location(forGlyphAt: NSMaxRange(quoteGlyphs) - 1).y
        let expectedBottom = lastBaseline - NotepadTextView.editorFont.descender + NotepadMarkdown.quoteVerticalPadding
        try require(abs(qTop - expectedTop) < 0.5 && abs(qBottom - expectedBottom) < 0.5 && qBottom > qTop,
                    "Quote box must frame CJK top and bottom symmetrically: top=\(qTop)/\(expectedTop), bottom=\(qBottom)/\(expectedBottom)")

        // 10. Single-line blockquote after a list has `paragraphSpacingBefore > 0`; its bottom must
        // not double-count `paragraphSpacingBefore` or leak `.quote` onto a trailing empty line.
        editor.replaceEntireDocument("- This is another one;\n> Hello, I'm Niall Young!\n")
        editor.setSelectedRange(NSRange(location: storage.length, length: 0))
        editor.markdown.selectionChanged(in: editor)
        layout.ensureLayout(for: container)
        try require((editor.typingAttributes[.notepadBlock] as? NotepadBlockStyle) == .body &&
                    layout.trailingEmptyBlock == .body,
                    "Navigating to trailing empty line after quote must not inherit .quote from preceding newline")
        let afterListQuoteStart = ("This is another one;\n" as NSString).length
        var singleQuoteFull = NSRange()
        _ = storage.attribute(.notepadQuote, at: afterListQuoteStart, longestEffectiveRange: &singleQuoteFull,
                              in: NSRange(location: 0, length: storage.length))
        let singleQuoteGlyphs = layout.glyphRange(forCharacterRange: singleQuoteFull, actualCharacterRange: nil)
        let (sqTop, sqBottom) = layout.quoteVisualBounds(for: singleQuoteGlyphs, fullBlock: singleQuoteFull, depth: 1)
        let sqFirstUsed = layout.lineFragmentUsedRect(forGlyphAt: singleQuoteGlyphs.location, effectiveRange: nil)
        let sqFrag = layout.lineFragmentRect(forGlyphAt: singleQuoteGlyphs.location, effectiveRange: nil)
        let sqBaseline = sqFrag.minY + layout.location(forGlyphAt: singleQuoteGlyphs.location).y
        let sqExpectedTop = sqFirstUsed.minY - NotepadMarkdown.quoteVerticalPadding
        let sqExpectedBottom = sqBaseline - NotepadTextView.editorFont.descender + NotepadMarkdown.quoteVerticalPadding
        try require(abs(sqTop - sqExpectedTop) < 0.5 && abs(sqBottom - sqExpectedBottom) < 0.5,
                    "Single-line quote after list must not double-count paragraphSpacingBefore: top=\(sqTop)/\(sqExpectedTop), bottom=\(sqBottom)/\(sqExpectedBottom)")
        try require(sqBottom < layout.extraLineFragmentRect.minY,
                    "Single-line quote bottom must stay cleanly above the trailing line caret: bottom=\(sqBottom), extraMinY=\(layout.extraLineFragmentRect.minY)")

        // 11. Empty bullet line after a quote has `paragraphSpacingBefore > 0`; marker baseline must
        // include that offset so bullets/checkboxes stay aligned with the caret.
        editor.replaceEntireDocument("> Quote\n- \nNext")
        layout.ensureLayout(for: container)
        let emptyAfterQuoteOffset = ("Quote\n" as NSString).length
        let emptyAfterQuoteGlyph = layout.glyphIndexForCharacter(at: emptyAfterQuoteOffset)
        let emptyAfterQuoteFrag = layout.lineFragmentRect(forGlyphAt: emptyAfterQuoteGlyph, effectiveRange: nil)
        let emptyAfterQuoteUsed = layout.lineFragmentUsedRect(forGlyphAt: emptyAfterQuoteGlyph, effectiveRange: nil)
        let emptyAfterQuoteBase = layout.markerBaselineY(at: emptyAfterQuoteOffset, glyph: emptyAfterQuoteGlyph, font: NotepadTextView.editorFont)
        let expectedEmptyAfterQuoteBase = (emptyAfterQuoteUsed.minY - emptyAfterQuoteFrag.minY) + layout.defaultBaselineOffset(for: NotepadTextView.editorFont)
        try require(abs(emptyAfterQuoteBase - expectedEmptyAfterQuoteBase) < 0.01,
                    "Empty bullet after quote must preserve paragraphSpacingBefore offset: actual=\(emptyAfterQuoteBase), expected=\(expectedEmptyAfterQuoteBase)")

        try checkGlobalBlockMatrixAndZeroJitter(editor, layout: layout, container: container, storage: storage)
    }

    /// Global geometric invariant suite across ALL block pairs, Return transitions, caret positions,
    /// and first-keystroke zero-jump checks so spacing/caret regressions cannot recur.
    private static func checkGlobalBlockMatrixAndZeroJitter(
        _ editor: NotepadTextView,
        layout: NotepadLayoutManager,
        container: NSTextContainer,
        storage: NSTextStorage
    ) throws {
        let baseX = editor.textContainerOrigin.x + container.lineFragmentPadding
        let originY = editor.textContainerOrigin.y
        let defaultProbe = NSRect(x: baseX + 24, y: 0, width: 2, height: 18)

        func paragraphBounds(at offset: Int) -> (top: CGFloat, bottom: CGFloat) {
            layout.ensureLayout(for: container)
            let style = editor.markdown.blockStyle(at: offset, in: storage)
            let nsText = storage.string as NSString
            let lineRange = nsText.lineRange(for: NSRange(location: offset, length: 0))
            if style.quoteDepth != nil {
                var full = NSRange()
                _ = storage.attribute(.notepadQuote, at: lineRange.location, longestEffectiveRange: &full,
                                      in: NSRange(location: 0, length: storage.length))
                let glyphs = layout.glyphRange(forCharacterRange: full, actualCharacterRange: nil)
                return layout.quoteVisualBounds(for: glyphs, fullBlock: full, depth: style.quoteDepth ?? 1)
            }
            if style.isCodeBlock {
                var full = NSRange()
                _ = storage.attribute(.notepadCodeBlock, at: lineRange.location, longestEffectiveRange: &full,
                                      in: NSRange(location: 0, length: storage.length))
                let glyphs = layout.glyphRange(forCharacterRange: full, actualCharacterRange: nil)
                return layout.codeBlockBounds(for: glyphs)
            }
            let glyph = layout.glyphIndexForCharacter(at: lineRange.location)
            let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let font = editor.markdown.caretFont(in: editor, at: lineRange.location)
            return (used.minY, used.minY + layout.defaultLineHeight(for: font))
        }

        // 12. Full 8×8 all-pairs block clearance matrix: no decoration box (quote / code block) may
        // EVER collide with or touch any preceding or following block (including empty blank lines).
        let samples: [(name: String, markdown: String)] = [
            ("body", "正文段落"),
            ("emptyBody", ""),
            ("heading", "# 标题"),
            ("bullet", "- 无序项"),
            ("ordered", "1. 有序项"),
            ("task", "- [ ] 待办项"),
            ("quote", "> 引用内容"),
            ("code", "```swift\nlet x = 1\n```"),
        ]
        for a in samples {
            for b in samples {
                if a.name == "quote" && b.name == "quote" { continue }
                if a.name == "code" && b.name == "code" { continue }
                let doc = "\(a.markdown)\n\(b.markdown)\n尾行"
                editor.replaceEntireDocument(doc)
                layout.ensureLayout(for: container)
                let nsText = storage.string as NSString
                let line0 = nsText.lineRange(for: NSRange(location: 0, length: 0))
                let secondStart = NSMaxRange(line0)
                guard secondStart < storage.length else { continue }
                let aBounds = paragraphBounds(at: 0)
                let bBounds = paragraphBounds(at: secondStart)
                let clearance = bBounds.top - aBounds.bottom
                try require(clearance >= 4.0,
                            "All-pairs clearance violation for \(a.name) -> \(b.name): aBottom=\(aBounds.bottom), bTop=\(bBounds.top), clearance=\(clearance)")
            }
        }

        // 13. Exact user scenario: ordered list -> double Return (blank body line) -> blockquote.
        // Caret on blank line must sit cleanly at baseX with >= 6pt clearance above quote top,
        // and typing/deleting text on that blank line must cause strictly 0pt vertical jump.
        editor.replaceEntireDocument("# Heading\n1. 那是开了发\n2. 那是快乐发撒离开\n3. 三没法看你看\n> 按时间开了发烧了可能哪里开始反思快乐福那斯洛伐克卡上三连\n> 奉上啊\n- 不能看拉屎")
        let item3End = (storage.string as NSString).range(of: "三没法看你看")
        editor.setSelectedRange(NSRange(location: NSMaxRange(item3End), length: 0))
        editor.insertNewline(nil) // creates empty `4. `
        editor.insertNewline(nil) // exits list -> empty `.body` line right above quote
        layout.ensureLayout(for: container)
        let blankLoc = editor.selectedRange().location
        let blankCaret = editor.caretRect(defaultProbe)
        let quoteStartBefore = (storage.string as NSString).range(of: "按时间").location
        let quoteBoundsBefore = paragraphBounds(at: quoteStartBefore)
        try require(abs(blankCaret.origin.x - baseX) < 0.5,
                    "Blank body line after exiting list must reset caret X to baseX: actual=\(blankCaret.origin.x), expected=\(baseX)")
        let blankCaretBottomContainer = blankCaret.maxY - originY
        try require(quoteBoundsBefore.top - blankCaretBottomContainer >= 6.0,
                    "Blank line caret above blockquote must never collide with quote top: caretMaxY=\(blankCaretBottomContainer), quoteTop=\(quoteBoundsBefore.top)")

        // Type Chinese text on that blank line -> 0pt jump for both active line and quote below!
        editor.insertText("新段落", replacementRange: NSRange(location: NSNotFound, length: 0))
        layout.ensureLayout(for: container)
        let typedGlyph = layout.glyphIndexForCharacter(at: blankLoc)
        let typedUsed = layout.lineFragmentUsedRect(forGlyphAt: typedGlyph, effectiveRange: nil)
        let quoteStartAfterType = (storage.string as NSString).range(of: "按时间").location
        let quoteBoundsAfterType = paragraphBounds(at: quoteStartAfterType)
        try require(abs(typedUsed.minY - (blankCaret.origin.y - originY)) < 0.5,
                    "Typing on blank body line must not jump active line Y: before=\(blankCaret.origin.y - originY), after=\(typedUsed.minY)")
        try require(abs(quoteBoundsAfterType.top - quoteBoundsBefore.top) < 0.5,
                    "Typing on blank body line must not jump blockquote below: before=\(quoteBoundsBefore.top), after=\(quoteBoundsAfterType.top)")

        // Delete the typed text back to empty -> still 0pt jump!
        editor.setSelectedRange(NSRange(location: blankLoc, length: ("新段落" as NSString).length))
        editor.deleteBackward(nil)
        layout.ensureLayout(for: container)
        let quoteStartAfterDelete = (storage.string as NSString).range(of: "按时间").location
        let quoteBoundsAfterDelete = paragraphBounds(at: quoteStartAfterDelete)
        try require(abs(quoteBoundsAfterDelete.top - quoteBoundsBefore.top) < 0.5,
                    "Deleting back to blank line must not jump blockquote below: before=\(quoteBoundsBefore.top), after=\(quoteBoundsAfterDelete.top)")

        // 14. Zero-jump middle-line & trailing-line Return + first-keystroke checks across ALL blocks.
        let middleZeroJumpCases: [(name: String, doc: String, afterMarker: String)] = [
            ("body->empty->heading", "正文\n\n# 标题", "标题"),
            ("bullet->emptyBullet->body", "- 项一\n- \n正文", "正文"),
            ("ordered->emptyOrdered->bullet", "1. 一\n2. \n- 无序", "无序"),
            ("quote->emptyBody->body", "> 引用\n\n正文", "正文"),
            ("quote->emptyBullet->body", "> 引用\n- \n正文", "正文"),
            ("bullet->emptyQuote->body", "- 项\n> \n正文", "正文"),
        ]
        for tc in middleZeroJumpCases {
            editor.replaceEntireDocument(tc.doc)
            layout.ensureLayout(for: container)
            let nsText = storage.string as NSString
            let line0 = nsText.lineRange(for: NSRange(location: 0, length: 0))
            let midLoc = NSMaxRange(line0)
            editor.setSelectedRange(NSRange(location: midLoc, length: 0))
            editor.markdown.selectionChanged(in: editor)
            layout.ensureLayout(for: container)

            let caretBefore = editor.caretRect(defaultProbe)
            let afterLocBefore = (storage.string as NSString).range(of: tc.afterMarker).location
            let afterTopBefore = paragraphBounds(at: afterLocBefore).top

            editor.insertText("测", replacementRange: NSRange(location: NSNotFound, length: 0))
            layout.ensureLayout(for: container)
            let typedUsed = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: midLoc), effectiveRange: nil)
            let afterLocAfter = (storage.string as NSString).range(of: tc.afterMarker).location
            let afterTopAfter = paragraphBounds(at: afterLocAfter).top

            try require(abs(typedUsed.minY - (caretBefore.origin.y - originY)) < 0.5,
                        "Zero-jump active line failed for \(tc.name): caretY=\(caretBefore.origin.y - originY), typedY=\(typedUsed.minY)")
            try require(abs(afterTopAfter - afterTopBefore) < 0.5,
                        "Zero-jump following block failed for \(tc.name): before=\(afterTopBefore), after=\(afterTopAfter)")
        }

        // Trailing empty line after Return + InputRule / double-Return must also have 0pt jump on 1st char!
        let trailingCases: [(name: String, initial: String, actions: (NotepadTextView) -> Void)] = [
            ("quote->doubleReturn(body)", "> 引用内容", { ed in ed.insertNewline(nil); ed.insertNewline(nil) }),
            ("bullet->doubleReturn(body)", "- 列表项", { ed in ed.insertNewline(nil); ed.insertNewline(nil) }),
            ("ordered->Return(ordered)", "1. 有序项", { ed in ed.insertNewline(nil) }),
            ("task->Return(task)", "- [ ] 任务项", { ed in ed.insertNewline(nil) }),
            ("quote->Return(quote)", "> 引用行", { ed in ed.insertNewline(nil) }),
            ("body->Return+# (heading)", "正文行", { ed in
                ed.insertNewline(nil)
                ed.insertText("# ", replacementRange: NSRange(location: NSNotFound, length: 0))
            }),
            ("bullet->doubleReturn+> (quote)", "- 列表项", { ed in
                ed.insertNewline(nil)
                ed.insertNewline(nil)
                ed.insertText("> ", replacementRange: NSRange(location: NSNotFound, length: 0))
            }),
            ("quote->doubleReturn+- (bullet)", "> 引用行", { ed in
                ed.insertNewline(nil)
                ed.insertNewline(nil)
                ed.insertText("- ", replacementRange: NSRange(location: NSNotFound, length: 0))
            }),
            ("body->Return+``` (code)", "正文行", { ed in
                ed.insertNewline(nil)
                ed.insertText("```", replacementRange: NSRange(location: NSNotFound, length: 0))
                ed.insertNewline(nil)
            }),
        ]
        for tc in trailingCases {
            editor.replaceEntireDocument(tc.initial)
            editor.setSelectedRange(NSRange(location: storage.length, length: 0))
            tc.actions(editor)
            layout.ensureLayout(for: container)
            let caretBefore = editor.caretRect(defaultProbe)
            let insertLoc = storage.length
            editor.insertText("字", replacementRange: NSRange(location: NSNotFound, length: 0))
            layout.ensureLayout(for: container)
            let typedUsed = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: insertLoc), effectiveRange: nil)
            try require(abs(typedUsed.minY - (caretBefore.origin.y - originY)) < 0.5,
                        "Trailing zero-jump failed for \(tc.name): caretY=\(caretBefore.origin.y - originY), typedY=\(typedUsed.minY)")
        }
    }

    private static func checkMarkdownEditorListsAndIMEGuard() throws {
        let storage = NSTextStorage()
        let layoutManager = NotepadLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 400, height: 1000))
        layoutManager.addTextContainer(container)
        let textView = NotepadTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 400), textContainer: container)
        textView.isRichText = true
        textView.allowsUndo = true

        let hostPanel = NotepadPanel(
            contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 400),
            styleMask: [.borderless, .resizable],
            backing: .buffered,
            defer: false
        )
        hostPanel.contentView = textView
        hostPanel.makeFirstResponder(textView)

        let coordinator = NotepadEditorView.Coordinator(allowsAutoFocus: false, onTextChange: { _ in })
        coordinator.textView = textView
        textView.delegate = coordinator
        try withExtendedLifetime(coordinator) {
            try checkSemanticBlockInputRules(textView, storage: storage)
            try checkInlineInputRulesAndFormatClearing(textView, storage: storage)
            try checkCodeBlocksListsAndLinks(textView, layout: layoutManager, container: container, storage: storage)
            try checkTaskMarks(textView, layout: layoutManager, container: container)
            try checkQuoteCaretEmptyLinesAndChineseIME(textView, coordinator: coordinator, layout: layoutManager, container: container, storage: storage)
        }
        textView.delegate = nil

        // Toolbar / shortcut formatting actions + clean toggle-off + native Undo.
        func checkAction(_ initial: String, range: NSRange, action: NotepadMarkdownAction, expected: String) throws {
            textView.replaceEntireDocument(initial)
            textView.setSelectedRange(range)
            textView.applyMarkdownAction(action)
            try require(textView.markdownString == expected,
                        "Action \(action.rawValue) expected \(expected.debugDescription), got \(textView.markdownString.debugDescription)")
        }

        try checkAction("hello", range: NSRange(location: 0, length: 5), action: .bold, expected: "**hello**")
        try checkAction("hello", range: NSRange(location: 0, length: 5), action: .italic, expected: "*hello*")
        try checkAction("hello", range: NSRange(location: 0, length: 5), action: .strikethrough, expected: "~~hello~~")
        try checkAction("code", range: NSRange(location: 0, length: 4), action: .inlineCode, expected: "`code`")
        try checkAction("let x = 1", range: NSRange(location: 0, length: 9), action: .codeBlock, expected: "```\nlet x = 1\n```")
        try checkAction("Title", range: NSRange(location: 0, length: 0), action: .heading1, expected: "# Title")
        try checkAction("Title", range: NSRange(location: 0, length: 0), action: .heading2, expected: "## Title")
        try checkAction("Title", range: NSRange(location: 0, length: 0), action: .heading3, expected: "### Title")
        try checkAction("Title", range: NSRange(location: 0, length: 0), action: .heading, expected: "# Title")
        try checkAction("Item", range: NSRange(location: 0, length: 0), action: .unorderedList, expected: "- Item")
        try checkAction("Item", range: NSRange(location: 0, length: 0), action: .orderedList, expected: "1. Item")
        try checkAction("Task", range: NSRange(location: 0, length: 0), action: .taskList, expected: "- [ ] Task")
        try checkAction("Asky", range: NSRange(location: 0, length: 4), action: .link, expected: "[Asky](url)")

        textView.undoManager?.undo()
        try require(textView.markdownString == "Asky", "Native Undo after formatting failed")

        // IME marked-text guard: formatting and Esc must not fire while marked text is active.
        var escapeFired = false
        hostPanel.onEscape = { escapeFired = true }
        textView.replaceEntireDocument("你好")
        textView.setSelectedRange(NSRange(location: 2, length: 0))
        textView.setMarkedText("shijie", selectedRange: NSRange(location: 6, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try require(textView.hasMarkedText(), "Expected active IME marked text")

        let textDuringIME = textView.string
        textView.applyMarkdownAction(.bold)
        try require(textView.string == textDuringIME, "Formatting must not modify text during IME composition")
        hostPanel.cancelOperation(nil)
        try require(!escapeFired, "Esc must not dismiss window during IME composition")

        textView.unmarkText()
        textView.setSelectedRange(NSRange(location: 0, length: 2))
        textView.applyMarkdownAction(.bold)
        try require(textView.markdownString.hasPrefix("**你好**"), "Formatting must work after IME unmark")
        hostPanel.cancelOperation(nil)
        try require(escapeFired, "Esc must work once IME composition ends")

        // Explicit document switch while IME marked text is active must discard marked text cleanly.
        textView.replaceEntireDocument("Note A")
        textView.setSelectedRange(NSRange(location: 6, length: 0))
        textView.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        textView.replaceEntireDocument("Note B clean content")
        try require(!textView.hasMarkedText() && textView.markdownString == "Note B clean content",
                    "replaceEntireDocument must discard IME marked text cleanly")

        // Dialog blocking must block Command shortcuts and Esc.
        var dialogActive = true
        var closeCalledDuringDialog = false
        var keyHandledDuringDialog = false
        var escapeDuringDialog = false
        hostPanel.isBlockedByDialog = { dialogActive }
        hostPanel.onCloseShortcut = { closeCalledDuringDialog = true }
        hostPanel.handleKey = { _ in keyHandledDuringDialog = true; return true }
        hostPanel.onEscape = { escapeDuringDialog = true }
        for (code, chars) in [(UInt16(kVK_ANSI_W), "w"), (UInt16(kVK_ANSI_N), "n"),
                              (UInt16(kVK_ANSI_P), "p"), (UInt16(kVK_ANSI_B), "b")] {
            if let keyEvent = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
                windowNumber: hostPanel.windowNumber, context: nil, characters: chars,
                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code
            ) {
                hostPanel.sendEvent(keyEvent)
            }
        }
        hostPanel.cancelOperation(nil)
        try require(!closeCalledDuringDialog && !keyHandledDuringDialog && !escapeDuringDialog,
                    "Command shortcuts and Esc must be blocked while dialog is active")
        dialogActive = false

        // When allowsAutoFocus is false, Coordinator must not steal firstResponder.
        let searchField = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        let containerView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        containerView.addSubview(textView)
        containerView.addSubview(searchField)
        hostPanel.contentView = containerView
        hostPanel.makeFirstResponder(searchField)
        let focusCoordinator = NotepadEditorView.Coordinator(allowsAutoFocus: false, onTextChange: { _ in })
        focusCoordinator.textView = textView
        focusCoordinator.scheduleFocus(nonce: 42)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        try require(hostPanel.firstResponder !== textView,
                    "NotepadEditorView must not steal focus when allowsAutoFocus is false")

        // Full Markdown document round-trip without hidden punctuation in buffer.
        let markdown = "# 标题😀\n\n- [ ] **加粗**、*斜体*、~~删除~~、`code`、[链接](https://asky.app)\n\n```swift\n**literal**\n```"
        textView.replaceEntireDocument(markdown)
        try require(!textView.string.contains("**加粗**") && !textView.string.contains("```swift") &&
                    textView.markdownString == markdown,
                    "Full semantic document must hide all raw Markdown and round-trip losslessly: \(textView.markdownString.debugDescription)")
        print("4. Semantic Markdown, format clearing, list editing, undo and IME guard passed")
    }

    // MARK: - 5. Settings, HotKey, Launcher & Asset Catalog Integration

    private static func checkSettingsHotKeyLauncherAndAssets(root: URL) async throws {
        let app = try AppModel(root: root)
        defer { Task { @MainActor in await app.shutdown() } }

        // Default ⌥ N registered when enabled, omitted when disabled.
        try require(!app.preferences.notepadEnabled, "Notepad must be disabled by default")
        try require(app.preferences.notepadHotKey == nil, "Notepad starts unbound")
        app.preferences.notepadHotKey = .defaultNotepad
        try require(HotKeyManager.bindings(in: app.preferences)[.panel(.notepad)] == nil,
                    "A fresh installation must leave ⌥ N available")
        app.preferences.notepadEnabled = true

        let createKey = LauncherActionShortcut(code: UInt32(kVK_ANSI_J), modifiers: UInt32(optionKey | shiftKey), label: "⌥⇧ J")
        let searchKey = LauncherActionShortcut(code: UInt32(kVK_ANSI_K), modifiers: UInt32(optionKey | shiftKey), label: "⌥⇧ K")
        app.preferences.searchCommandHotKeys = [
            NotepadCommand.create.rawValue: createKey,
            NotepadCommand.search.rawValue: searchKey,
        ]
        let enabledBindings = HotKeyManager.bindings(in: app.preferences)
        try require(enabledBindings[.panel(.notepad)] == .defaultNotepad
                    && enabledBindings[.panel(.command(id: NotepadCommand.create.rawValue, titleKey: NotepadCommand.create.entry.1))] == createKey
                    && enabledBindings[.panel(.command(id: NotepadCommand.search.rawValue, titleKey: NotepadCommand.search.entry.1))] == searchKey,
                    "HotKeyManager.bindings must include all configured Notepad hotkeys when notepadEnabled is true")

        app.preferences.notepadEnabled = false
        let disabledBindings = HotKeyManager.bindings(in: app.preferences)
        try require(disabledBindings[.panel(.notepad)] == nil
                    && disabledBindings[.panel(.command(id: NotepadCommand.create.rawValue, titleKey: NotepadCommand.create.entry.1))] == nil
                    && disabledBindings[.panel(.command(id: NotepadCommand.search.rawValue, titleKey: NotepadCommand.search.entry.1))] == nil,
                    "HotKeyManager.bindings must NOT register any Notepad hotkeys when notepadEnabled is false")
        try require(!app.isCommandAvailable("notepad")
                    && !app.isCommandAvailable("notepad-create")
                    && !app.isCommandAvailable("notepad-search"),
                    "All 3 Notepad Launcher commands must be unavailable when notepadEnabled is false")

        // When disabled, inactive Notepad bindings must not conflict with another binding.
        for key in [LauncherActionShortcut.defaultNotepad, createKey, searchKey] {
            let disabledConflict = ShortcutCoordinator.conflictingTitle(
                in: app.preferences,
                for: .panel(.snippets),
                code: key.code,
                modifiers: key.modifiers
            )
            try require(disabledConflict == nil, "Disabled Notepad hotkey \(key.label) must not cause false conflicts")
        }
        app.preferences.searchCommandHotKeys = nil

        app.preferences.notepadEnabled = true
        try require(app.isCommandAvailable("notepad")
                    && app.isCommandAvailable("notepad-create")
                    && app.isCommandAvailable("notepad-search"),
                    "All 3 Notepad Launcher commands must be available when notepadEnabled is true")
        try require(app.commandKeyword("notepad") == "note"
                    && app.commandKeyword("notepad-create") == "nc"
                    && app.commandKeyword("notepad-search") == "ns",
                    "Default Notepad keywords must be note / nc / ns")

        // Conflict detection and clearing + Codable persistence of explicit nil vs missing key.
        let activeConflict = ShortcutCoordinator.conflictingTitle(
            in: app.preferences,
            for: .panel(.snippets),
            code: LauncherActionShortcut.defaultNotepad.code,
            modifiers: LauncherActionShortcut.defaultNotepad.modifiers
        )
        try require(activeConflict != nil, "Active Notepad hotkey must report conflict with duplicate binding")

        app.shortcutCoordinator.clearPanelHotKey(.notepad)
        try require(app.preferences.notepadHotKey == nil, "clearPanelHotKey must clear notepadHotKey to nil")
        let encodedCleared = try JSONEncoder().encode(app.preferences)
        let decodedCleared = try JSONDecoder().decode(SettingsPreferences.self, from: encodedCleared)
        try require(decodedCleared.notepadHotKey == nil, "Explicitly cleared nil notepadHotKey must survive Codable round-trip")

        let legacyDecoded = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
        try require(legacyDecoded.notepadHotKey == .defaultNotepad && !legacyDecoded.notepadEnabled,
                    "Missing keys must leave Notepad off with ⌥ N ready for opt-in")

        // Launcher aliases.
        try require(NotepadCommand.open.matchesAlias("note")
                    && NotepadCommand.open.matchesAlias("notes")
                    && NotepadCommand.open.matchesAlias("notepad")
                    && NotepadCommand.open.matchesAlias("记事本")
                    && NotepadCommand.open.matchesAlias("笔记"),
                    "NotepadCommand.open alias matching failed")
        try require(NotepadCommand.create.matchesAlias("新建笔记")
                    && NotepadCommand.create.matchesAlias("new note"),
                    "NotepadCommand.create alias matching failed")
        try require(NotepadCommand.search.matchesAlias("搜索笔记")
                    && NotepadCommand.search.matchesAlias("search notes"),
                    "NotepadCommand.search alias matching failed")

        // Menu bar icon setting defaults OFF, tracks notepadEnabled, and survives Codable round-trip.
        try require(!app.preferences.showNotepadMenuBarIcon && !app.isNotepadMenuBarIconVisible,
                    "Notepad menu bar icon must default to OFF")
        var menuBarEvents: [Bool] = []
        app.onNotepadMenuBarIconVisibilityChange = { menuBarEvents.append($0) }
        app.preferences.showNotepadMenuBarIcon = true
        try require(app.isNotepadMenuBarIconVisible && menuBarEvents == [true],
                    "Enabling showNotepadMenuBarIcon must publish visibility true")
        app.preferences.notepadEnabled = false
        try require(!app.isNotepadMenuBarIconVisible && menuBarEvents == [true, false],
                    "Disabling notepadEnabled must hide the Notepad menu bar icon")
        app.preferences.notepadEnabled = true
        try require(app.isNotepadMenuBarIconVisible && menuBarEvents == [true, false, true],
                    "Re-enabling notepadEnabled must restore the Notepad menu bar icon")
        let encodedMenuBar = try JSONEncoder().encode(app.preferences)
        let decodedMenuBar = try JSONDecoder().decode(SettingsPreferences.self, from: encodedMenuBar)
        try require(decodedMenuBar.showNotepadMenuBarIcon,
                    "showNotepadMenuBarIcon must survive Codable round-trip")
        app.preferences.showNotepadMenuBarIcon = false
        app.onNotepadMenuBarIconVisibilityChange = nil

        // SettingsSearchIndex discovery.
        for term in ["记事本", "Notepad", "note"] {
            let results = SettingsSearchIndex.search(term, app: app)
            try require(results.contains {
                if case .extensionModule(.notepad, _) = $0.destination { return true }
                return false
            }, "SettingsSearchIndex must find Notepad settings for query \(term.debugDescription)")
        }
        try require(SettingsSearchIndex.search("菜单栏", app: app).contains {
            if case .extensionModule(.notepad, let highlightID) = $0.destination {
                return highlightID == "notepad-menubar-icon"
            }
            return false
        }, "SettingsSearchIndex must find Notepad menu bar icon toggle")

        // Asset Catalog icons load cleanly.
        let assetNames = [
            "NotepadStatusIcon",
            "MingCute-hashtag",
            "MingCute-list_ordered",
            "SettingsSidebar-notepad",
            "SettingsHeader-notepad",
            "Launcher-notepad",
            "Launcher-notepad-create",
            "Launcher-notepad-search",
        ]
        for asset in assetNames {
            try require(NSImage(named: asset) != nil, "Missing Asset Catalog image \(asset)")
        }

        // Search Notes Launcher secondary page, date grouping, and actions.
        let now = Date()
        let cal = Calendar.current
        let pinnedNote = try app.notepadModel.store.createNote(content: "# Pinned Guide\n> Quote block\n\n```swift\nlet x = 1\n```", now: now)
        try app.notepadModel.store.setPinned(true, id: pinnedNote.id)
        let todayNote = try app.notepadModel.store.createNote(content: "# Today Plan\n- [x] Ship search view", now: now)
        let earlierDate = cal.date(byAdding: .month, value: -2, to: now) ?? now.addingTimeInterval(-60 * 86400)
        let earlierNote = try app.notepadModel.store.createNote(content: "# Archive Note\nOlder markdown body", now: earlierDate)
        await app.notepadModel.prepareForShow()

        try require(NotepadSearchGroup.group(for: app.notepadModel.notes.first(where: { $0.id == pinnedNote.id })!, now: now, calendar: cal) == .pinned,
                    "Pinned note must group under .pinned")
        try require(NotepadSearchGroup.group(for: app.notepadModel.notes.first(where: { $0.id == todayNote.id })!, now: now, calendar: cal) == .today,
                    "Today's note must group under .today")
        try require(NotepadSearchGroup.group(for: app.notepadModel.notes.first(where: { $0.id == earlierNote.id })!, now: now, calendar: cal) == .earlier,
                    "Two-month-old note must group under .earlier")

        var copiedTexts: [String] = []
        let launcher = LauncherModel(app: app, searchProviders: [], transientCopier: {
            copiedTexts.append($0)
            return true
        })
        var openedCommands: [NotepadCommand] = []
        var openedNoteIDs: [String] = []
        var hideCount = 0
        launcher.onOpenNotepad = { openedCommands.append($0) }
        launcher.onOpenNotepadNote = { openedNoteIDs.append($0) }
        launcher.onHide = { hideCount += 1 }

        launcher.query = "ns "
        try require(launcher.filter == .notepadSearch && openedCommands.isEmpty,
                    "Typing 'ns ' must enter .notepadSearch Launcher subpage directly")
        try require(launcher.notepadSearchRows.count == 3 && launcher.selectedNotepadNote?.id == pinnedNote.id,
                    "Search Notes subpage must list all notes with pinned note first")
        guard case .markdown(let text, let directory, _, let copy) = launcher.quickPreviewPayload else {
            preconditionFailure("Search Notes should route to a rendered Markdown preview")
        }
        try require(text == pinnedNote.content && text == copy && directory == app.store.root, "Incorrect note preview")
        try require(launcher.primaryLauncherAction?.title == "打开笔记",
                    "Primary action in Search Notes must be 打开笔记")

        app.notepadModel.userDidEditText("unsaved live draft")
        launcher.inputText = "live draft"
        try require(launcher.notepadSearchRows.map(\.id) == [earlierNote.id] &&
                    app.notepadModel.store.notes().first(where: { $0.id == earlierNote.id })?.content == earlierNote.content,
                    "Launcher must find unsaved edits without flushing them")
        launcher.inputText = "Today"
        try require(launcher.notepadSearchRows.map(\.id) == [todayNote.id],
                    "Query in Search Notes must filter notes live")
        launcher.submit(.executeSelection)
        try require(openedNoteIDs == [todayNote.id] && hideCount == 1,
                    "Submitting a selected note must hide Launcher and open that exact note")

        launcher.performNotepadSearchOperation(.copyMarkdown)
        try require(copiedTexts.last == todayNote.content,
                    "copyMarkdown must copy full note Markdown source")
        launcher.performNotepadSearchOperation(.copyLink)
        try require(copiedTexts.last == AskyURLRoute.noteURL(id: todayNote.id)?.absoluteString,
                    "copyLink must copy note deep link URL")

        launcher.performNotepadSearchOperation(.delete)
        try require(!app.notepadModel.notes.contains(where: { $0.id == todayNote.id })
                    && launcher.notepadSearchRows.isEmpty
                    && launcher.toast == StatusToast(message: L10n.text("已删除笔记", table: .notepad), kind: .success)
                    && app.notepadModel.toast == nil,
                    "Deleting a note from Launcher must delete immediately without confirmation and show Launcher toast")
        WindowRoomHUD.shared.dismiss()

        launcher.inputText = "no-such-note-xyz"
        try require(launcher.notepadSearchRows.isEmpty && launcher.primaryLauncherAction?.title == "新建笔记",
                    "Empty Search Notes results must offer 新建笔记 as primary action")
        launcher.submit(.executeSelection)
        try require(openedCommands == [.create],
                    "Submitting empty Search Notes must trigger create note")

        // Render NotepadSearchBrowser offscreen to verify Markdown preview + metadata layout.
        launcher.inputText = ""
        let host = NSHostingView(rootView: NotepadSearchBrowser(model: launcher).frame(width: 750, height: 428))
        host.layoutSubtreeIfNeeded()
        try require(host.fittingSize.width > 0 && host.fittingSize.height > 0,
                    "NotepadSearchBrowser must lay out cleanly")

        app.notepadModel.clearAllNotes()
        print("5. Settings, HotKey, Launcher and Asset Catalog integration passed")
    }
}

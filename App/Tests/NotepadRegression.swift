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
                print("Notepad native regression passed")
                exit(0)
            } catch {
                fputs("Notepad regression failed: \(error)\n", stderr)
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

        try await checkPersistenceAndEmptyGuard(root: tempRoot.appendingPathComponent("persist", isDirectory: true))
        try await checkMultiNoteCRUDSearchAndEmptyStates(root: tempRoot.appendingPathComponent("crud", isDirectory: true))
        try await checkImages(root: tempRoot.appendingPathComponent("images"))
        try checkActions(root: tempRoot.appendingPathComponent("actions", isDirectory: true))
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
        model.prepareForShow()
        model.flushPendingSave()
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
        model.flushPendingSave()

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
        try require(reopenedModel.store.notes().first?.content == "flush on hide", "Hide must synchronously flush the last edit")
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
        model.flushPendingSave()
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
        try require(model.selectedNoteID == orderBeforeDelete[0]
                    && NotepadStore(store: store).loadState().lastSelectedNoteID == orderBeforeDelete[0],
                    "Deleting a non-selected note must preserve active and persisted selection")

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

    private static func checkImages(root: URL) async throws {
        let model = NotepadModel(store: try LocalStore(root: root))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = NotepadTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 600))
        let window = NSWindow(contentRect: editor.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = editor
        editor.isRichText = false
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
        try require(editor.pasteImage(from: board), "Image paste must be recognized")
        let source = editor.string
        try require(source.hasPrefix("📷\n![") && source.hasSuffix(")\n") && !source.contains("杭州"),
                    "Pasting an image must replace the selected text with its Markdown reference")
        editor.undoManager?.undo()
        try require(editor.string == "📷杭州", "Image insertion must undo as one edit")
        editor.undoManager?.redo()
        try require(editor.string == source, "Image insertion redo lost the reference")
        if let imgRange = editor.markdown.imageRanges.first {
            editor.setSelectedRange(NSRange(location: NSMaxRange(imgRange), length: 0))
            editor.moveLeft(nil)
            editor.updateMarkdownSelection()
            try require(editor.selectedRange().location == imgRange.location &&
                        editor.textStorage?.attribute(.foregroundColor, at: imgRange.location, effectiveRange: nil) as? NSColor == .clear,
                        "Left arrow from image end must jump over hidden image without revealing Markdown")
            editor.moveRight(nil)
            editor.updateMarkdownSelection()
            try require(editor.selectedRange().location == NSMaxRange(imgRange) &&
                        editor.textStorage?.attribute(.foregroundColor, at: imgRange.location, effectiveRange: nil) as? NSColor == .clear,
                        "Right arrow from image start must jump over hidden image without revealing Markdown")
            editor.insertText("字", replacementRange: editor.selectedRange())
            try require(editor.markdown.hasImages && editor.string.contains(")\n字"),
                        "Typing immediately after an image must start on a new line instead of breaking the image")
            editor.undoManager?.undo()
            try require(editor.string == source, "Undoing text typed after an image must restore source")
            editor.setSelectedRange(NSRange(location: imgRange.location, length: 0))
            editor.deleteForward(nil)
            try require(!editor.markdown.hasImages && editor.string == "📷\n\n",
                        "Delete forward before an image must remove the entire image cleanly: \(editor.string.debugDescription)")
            editor.undoManager?.undo()
            try require(editor.string == source, "Undoing forward image deletion must restore source")

            // Selecting across or moving caret inside an image must keep the image atomic
            // (never reveal raw `![图片](NotepadImages/...)` text) and snap partial ranges.
            let midInside = NSRange(location: imgRange.location + 3, length: 0)
            let snappedForward = editor.adjustProposedSelection(from: NSRange(location: 0, length: 0), to: midInside)
            try require(snappedForward == NSRange(location: NSMaxRange(imgRange), length: 0),
                        "Forward caret entering an image must snap past the atomic image: \(snappedForward)")
            let snappedBackward = editor.adjustProposedSelection(from: NSRange(location: NSMaxRange(imgRange), length: 0), to: midInside)
            try require(snappedBackward == NSRange(location: imgRange.location, length: 0),
                        "Backward caret entering an image must snap before the atomic image: \(snappedBackward)")
            let partial = NSRange(location: imgRange.location + 2, length: 4)
            let snappedRange = editor.adjustProposedSelection(from: NSRange(location: 0, length: 0), to: partial)
            try require(snappedRange == imgRange,
                        "Partial selection touching an image must snap to the full atomic image: \(snappedRange)")
            editor.setSelectedRange(NSRange(location: 0, length: (editor.string as NSString).length))
            editor.updateMarkdownSelection()
            try require(editor.textStorage?.attribute(.notepadImage, at: imgRange.location, effectiveRange: nil) != nil &&
                        editor.textStorage?.attribute(.foregroundColor, at: imgRange.location, effectiveRange: nil) as? NSColor == .clear,
                        "Cmd+A / full selection must never explode an image back into raw Markdown")

            // Up/Down navigation across an image must never expose raw Markdown.
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            editor.moveDown(nil)
            editor.updateMarkdownSelection()
            try require(editor.selectedRange().location == imgRange.location &&
                        editor.textStorage?.attribute(.notepadImage, at: imgRange.location, effectiveRange: nil) != nil,
                        "Down arrow from line start above image must land before image without revealing Markdown")
            editor.setSelectedRange(NSRange(location: 2, length: 0)) // after "📷" (2 UTF-16 units)
            editor.moveDown(nil)
            editor.updateMarkdownSelection()
            try require(editor.selectedRange().location == NSMaxRange(imgRange) &&
                        editor.textStorage?.attribute(.notepadImage, at: imgRange.location, effectiveRange: nil) != nil,
                        "Down arrow from end of line above image must keep image rendered and avoid inside-range caret")
            editor.moveUp(nil)
            editor.updateMarkdownSelection()
            try require(editor.selectedRange().location == 2,
                        "Up arrow from image must return to the line above")

            // Chinese IME composition right after or before an image must insert a newline first
            // instead of concatenating pinyin/CJK onto `![图片](...)` and breaking the image.
            editor.setSelectedRange(NSRange(location: NSMaxRange(imgRange), length: 0))
            editor.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.insertText("你好", replacementRange: NSRange(location: NSNotFound, length: 0))
            try require(editor.markdown.hasImages && editor.string.contains(")\n你好"),
                        "IME commit after image must land on a new line and preserve image: \(editor.string.debugDescription)")
            editor.replaceEntireDocument(source)
            if let freshImg = editor.markdown.imageRanges.first {
                editor.setSelectedRange(NSRange(location: freshImg.location, length: 0))
                editor.setMarkedText("qian", selectedRange: NSRange(location: 4, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                editor.insertText("前", replacementRange: NSRange(location: NSNotFound, length: 0))
                try require(editor.markdown.hasImages && editor.string.contains("前\n!["),
                            "IME commit before image must land on its own line above image: \(editor.string.debugDescription)")
            }
            editor.replaceEntireDocument(source)

            // Trailing/leading spaces on a standalone image line must still render as an image.
            let paddedImage = "  " + (source as NSString).substring(with: imgRange) + "  "
            editor.replaceEntireDocument(paddedImage)
            try require(editor.markdown.hasImages, "Standalone image with stray spaces must still render")
            editor.replaceEntireDocument(source)
        }
        editor.setSelectedRange(NSRange(location: (source as NSString).length, length: 0))
        editor.deleteBackward(nil)
        try require(editor.string == "📷\n", "Backspace must remove the entire image")
        let file = root.appendingPathComponent("sample.tiff")
        try data.write(to: file)
        board.clearContents()
        board.writeObjects([file as NSURL])
        try require(editor.acceptableDragTypes.contains(.fileURL) && editor.readSelection(from: board, type: .fileURL)
                    && editor.string.contains("NotepadImages/"), "A dragged image must be copied into the note library")
        let imported = editor.string
        try FileManager.default.removeItem(at: file)
        model.userDidEditText(imported)
        let original = model.selectedNoteID!
        model.perform(.duplicate)
        model.performDelete(id: original)
        let restored = NotepadModel(store: try LocalStore(root: root))
        editor.images = restored.images
        editor.replaceEntireDocument(restored.draftText)
        let style = editor.textStorage?.attribute(.paragraphStyle, at: 3, effectiveRange: nil) as? NSParagraphStyle
        try require(restored.draftText == imported && (style?.minimumLineHeight ?? 0) > 40,
                    "The duplicate must reload the preview after deleting the original")
        try require(restored.images.preview(for: "../private.png") == nil &&
                    restored.images.preview(for: "https://example.com/image.jpg") == nil,
                    "Pasted Markdown cannot read arbitrary files or fetch remote images")
        let path = String(imported.split(separator: "(").last!.prefix(while: { $0 != ")" }))
        for _ in 0..<100 {
            if restored.images.preview(for: path) != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let preview = restored.images.preview(for: path) else {
            throw NSError(domain: "NotepadRegression", code: 11)
        }
        try require(editor.textStorage?.attribute(.init("NotepadImage"), at: 3, effectiveRange: nil) as? NSImage === preview,
                    "Cold decode must replace the placeholder in the live editor")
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
        try require(editor.pasteImage(from: board) && editor.markdown.imageRanges.count == 2,
                    "Dropping multiple images must insert every image: \(editor.string.debugDescription)")
        editor.undoManager?.undo()
        try require(editor.string == "多图", "Multi-image drop must undo cleanly")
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
        model.searchQuery = L10n.text("复制笔记链接", table: .notepad)
        try require(model.filteredActions == [.copyLink], "Commands must filter using the localized label")
        model.perform(.new)
        let source = "`ytag`打撒的\n**Hello** [Asky](https://example.com)"
        model.userDidEditText(source)
        let original = model.selectedNoteID
        try require(model.activeNoteTitle == "ytag打撒的" && NotepadMarkdown.plainText(source).contains("Hello Asky"),
                    "The header, list and plain-text copy must not expose Markdown delimiters")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        model.perform(.copyMarkdown, pasteboard: board)
        try require(board.string(forType: .string) == source, "Markdown copy changed the source")
        model.perform(.copyText, pasteboard: board)
        try require(board.string(forType: .string)?.contains("Hello Asky") == true, "Plain copy kept the link markup")
        model.perform(.copyLink, pasteboard: board)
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

    private static func checkInsertionIndicators(root: URL) async throws {
        let model = NotepadModel(store: try LocalStore(root: root))
        _ = try model.store.createNote(content: "笔记一")
        _ = try model.store.createNote(content: "笔记二")
        model.prepareForShow()
        let size = NotepadWindowController.defaultSize
        let panel = OffscreenEditingPanel(contentRect: NSRect(origin: .zero, size: size),
                                          styleMask: NotepadPanel.windowStyle, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: NotepadView(model: model, deleteNote: { _ in })
            .frame(width: size.width, height: size.height).ignoresSafeArea())
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = WindowSurface.frostedContentView(host, cornerRadius: NotepadWindowController.cornerRadius, circular: true)
        try await Task.sleep(for: .milliseconds(160))
        guard let editor = model.editor, let layout = editor.layoutManager else {
            throw NSError(domain: "NotepadRegression", code: 7)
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
        let headingHeight = layout.defaultLineHeight(for: MarkdownTextStyle(fontSize: 22).headingFont)
        let image = try model.images.save(NSImage(named: "ShareCardBackdropLight")!.tiffRepresentation!)
        let codeHeight = layout.defaultLineHeight(for: NotepadMarkdown.codeFont)
        for (source, offset, height) in [
            ("", 0, bodyHeight), ("正文\n\n第二段", 1, bodyHeight), ("正文\n\n第二段", 3, bodyHeight),
            ("正文\n\n第二段", 7, bodyHeight), ("**粗体**", 6, bodyHeight), (image, 0, bodyHeight),
            ("# 标题", 0, headingHeight), ("# 标题", 4, headingHeight), ("# 标题\n正文", 5, bodyHeight),
            ("```\n代码\n```", 4, codeHeight)
        ] {
            editor.replaceEntireDocument(source)
            editor.setSelectedRange(NSRange(location: offset, length: 0))
            let caret = try indicator(in: editor)
            try require(abs(caret.frame.height - height) < 0.5,
                        "Caret must track the text font at offset \(offset) in \(source.debugDescription): \(caret.frame)")
        }

        // Image caret: Chinese alt text ("图片") must collapse to 0 advance width and caret must sit
        // outside the image's left/right bottom edge rather than overlapping the top of the image.
        let imageDoc = "哪里上课发\n" + image + "\n"
        editor.replaceEntireDocument(imageDoc)
        if let container = editor.textContainer, let imgRange = editor.markdown.imageRanges.first,
           let imgInfo = editor.markdown.hiddenImage(at: imgRange.location, in: editor) {
            layout.ensureLayout(for: container)
            let imgGlyph = layout.glyphIndexForCharacter(at: imgRange.location)
            let used = layout.lineFragmentUsedRect(forGlyphAt: imgGlyph, effectiveRange: nil)
            try require(used.width <= 2 * container.lineFragmentPadding + 0.5,
                        "Hidden image markdown (including CJK alt text) must have zero advance width: \(used)")
            editor.setSelectedRange(NSRange(location: imgRange.location, length: 0))
            let beforeImgCaret = try indicator(in: editor)
            try require(beforeImgCaret.frame.minX < imgInfo.rect.minX &&
                        abs(beforeImgCaret.frame.maxY - imgInfo.rect.maxY) < 1.0,
                        "Caret before hidden image must align outside bottom-left of image: \(beforeImgCaret.frame), \(imgInfo.rect)")
            editor.setSelectedRange(NSRange(location: NSMaxRange(imgRange), length: 0))
            let afterImgCaret = try indicator(in: editor)
            try require(afterImgCaret.frame.minX > imgInfo.rect.maxX &&
                        abs(afterImgCaret.frame.maxY - imgInfo.rect.maxY) < 1.0,
                        "Caret after hidden image must align outside bottom-right of image: \(afterImgCaret.frame), \(imgInfo.rect)")
        } else {
            throw NSError(domain: "NotepadRegression", code: 12)
        }

        // Code block caret must never protrude outside the drawn code block background (even at closing fence offsets).
        let codeDoc = "三块理发师哪里看\n\n```\nprintf:(fasnl)\n```"
        editor.replaceEntireDocument(codeDoc)
        if let container = editor.textContainer, let notepadLayout = layout as? NotepadLayoutManager,
           let block = editor.markdown.blocks.first, let closing = block.closing {
            layout.ensureLayout(for: container)
            let blockRange = NSRange(location: block.start, length: NSMaxRange(closing) - block.start)
            let glyphs = layout.glyphRange(forCharacterRange: blockRange, actualCharacterRange: nil)
            let bounds = notepadLayout.blockBounds(for: glyphs, open: false)
            let minY = editor.textContainerOrigin.y + bounds.top
            let maxY = editor.textContainerOrigin.y + bounds.bottom
            for offset in [block.body.location, NSMaxRange(block.body), closing.location, NSMaxRange(closing)] {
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
            try require(editor.textContainerInset.width > NotepadTextView.minHorizontalInset &&
                        abs(wideCaret.frame.minX - expectedX) <= 2,
                        "Caret must follow the centered column on wide windows: caret=\(wideCaret.frame), expectedX=\(expectedX)")
            scrollView.setFrameSize(originalFrame.size)
            scrollView.layoutSubtreeIfNeeded()
            try require(abs(editor.textContainerInset.width - NotepadTextView.minHorizontalInset) < 0.5,
                        "Narrowing the window must restore minHorizontalInset: \(editor.textContainerInset.width)")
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
                model.searchQuery = query
                host.layoutSubtreeIfNeeded()
                let caret = try indicator(in: fieldEditor, under: field)
                let rect = caret.convert(caret.bounds, to: field)
                try require(abs(rect.midY - field.bounds.midY) <= 0.5 && abs(rect.height - field.bounds.height) <= 1,
                            "Opening \(picker) must keep the caret centered and unclipped: \(rect), \(field.bounds)")
            }
        }
    }

    private static func checkWindowSurfaceMultiScreenAndVisualRender(root: URL) async throws {
        let app = try AppModel(root: root)
        let controller = NotepadWindowController(app: app)
        let panel = controller.preparePanelForTesting()

        try require(panel.canBecomeKey && panel.canBecomeMain, "NotepadPanel must become key and main")
        try require(!panel.styleMask.contains(.titled) && !panel.isOpaque && panel.backgroundColor == .clear,
                    "A system title bar or opaque window would cover the frosted surface")
        try require(panel.contentView?.layer?.cornerRadius == AgentLayout.radius &&
                    panel.contentView?.layer?.cornerCurve == .circular,
                    "Notepad must share the AI window shell radius and curve")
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
        sample.prepareForSearch()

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
        let modes: [(name: String, configure: () -> Void)] = [
            ("image", { model.selectNote(id: imageID) }),
            ("edit", { model.selectNote(id: projectID) }),
            ("commands", { model.openActions() }),
            ("filtered-actions", { model.openActions(); model.searchQuery = "复制" }),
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
                let renderSize: NSSize
                if mode.name == "wide" {
                    renderSize = NSSize(width: 1280, height: 560)
                } else if ["compact", "long-title"].contains(mode.name) {
                    renderSize = panel.minSize
                } else {
                    renderSize = NotepadWindowController.defaultSize
                }
                let renderWindow = NotepadPanel(
                    contentRect: NSRect(origin: .zero, size: renderSize),
                    styleMask: panel.styleMask,
                    backing: .buffered,
                    defer: false
                )
                renderWindow.isOpaque = false
                renderWindow.backgroundColor = .clear
                renderWindow.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let host = NSHostingView(
                    rootView: NotepadView(model: mode.name == "list" ? sample : model, deleteNote: { _ in })
                        .frame(width: renderSize.width, height: renderSize.height)
                        .ignoresSafeArea()
                        .environment(\.colorScheme, scheme)
                )
                host.sizingOptions = []
                host.frame = NSRect(origin: .zero, size: renderSize)
                renderWindow.contentView = WindowSurface.frostedContentView(host, cornerRadius: NotepadWindowController.cornerRadius, circular: true)
                if let surface = renderWindow.contentView {
                    WindowSurface.updateCorners(of: surface, radius: NotepadWindowController.cornerRadius, circular: true)
                }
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
                    try require(initial.size == CGSize(width: 46, height: AgentLayout.headerControlSize),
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
                    try require(menu?.window === renderWindow && menu?.model.placement.expandsUpward == true,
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
                    let expectedTopInset = NotepadView.headerInset
                    try require(expectedTopInset >= AgentLayout.headerControlInset + AgentLayout.headerControlSize + 12,
                                "Notepad header inset must keep breathing room below top buttons: \(expectedTopInset)")
                    try require(abs((editor.enclosingScrollView?.contentInsets.top ?? 0) - expectedTopInset) < 0.5,
                                "Notepad editor scroll view top inset must match headerInset: \(String(describing: editor.enclosingScrollView?.contentInsets.top))")
                }
                if mode.name == "commands" || mode.name == "filtered-actions" {
                    let expected = NotepadView.actionsMenuFrame(in: renderSize, count: model.filteredActions.count)
                    try require(expected.minX == AgentLayout.headerControlInset
                                && expected.minY == AgentLayout.headerControlInset,
                                "Actions menu must anchor to the top-left button instead of centering: \(expected)")
                    if let searchField = descendant(NSTextField.self, in: host) {
                        let rect = searchField.convert(searchField.bounds, to: host)
                        let topEdgeInTopDown = host.isFlipped ? rect.minY : host.bounds.height - rect.maxY
                        try require(rect.minX >= expected.minX && rect.minX <= expected.minX + 48
                                    && topEdgeInTopDown >= expected.minY && topEdgeInTopDown <= expected.minY + 32,
                                    "Actions menu search field must render near the top-left anchor: \(rect)")
                    }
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
                        x: AgentLayout.headerControlInset + AgentLayout.headerControlSize / 2,
                        y: view.bounds.height - AgentLayout.headerControlInset - AgentLayout.headerControlSize / 2
                    )
                    let leftHit = view.hitTest(leftButtonPoint)
                    try require(leftHit === host || leftHit?.isDescendant(of: host) == true,
                                "Top-left actions menu button must be reachable: \(String(describing: leftHit))")

                    for offset in [36, 72, 108] {
                        let point = NSPoint(x: view.bounds.width - CGFloat(offset), y: view.bounds.height - 36)
                        let hit = view.hitTest(point)
                        try require(hit === host || hit?.isDescendant(of: host) == true,
                                    "Header right-side action must be reachable: \(String(describing: hit))")
                    }
                    let dragFrame = descendant(WindowSnapDragArea.DragView.self, in: host).map { $0.convert($0.bounds, to: host) } ?? .zero
                    try require(dragFrame.width > 0
                                && dragFrame.minX >= AgentLayout.headerControlInset + AgentLayout.headerControlSize - 0.5
                                && dragFrame.maxX <= host.bounds.width - AgentLayout.headerControlInset - 3 * AgentLayout.headerControlSize + 0.5,
                                "Dragging the title must sit between left menu and right 3 buttons: \(dragFrame)")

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
                guard let png = bitmap.representation(using: .png, properties: [:]), !png.isEmpty else {
                    throw NSError(domain: "NotepadRegression", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to encode rendered PNG"])
                }
                if let outDir {
                    let fileName = "notepad-\(mode.name)-\(scheme == .dark ? "dark" : "light").png"
                    try png.write(to: outDir.appendingPathComponent(fileName))
                }
                if mode.name == "wide", let editor = descendant(NotepadTextView.self, in: host),
                   let container = editor.textContainer {
                    let padding = container.lineFragmentPadding
                    let expectedInset = NotepadTextView.horizontalInset(for: editor.bounds.width, lineFragmentPadding: padding)
                    let left = editor.textContainerOrigin.x + padding
                    let right = editor.textContainerOrigin.x + container.containerSize.width - padding
                    let contentWidth = right - left
                    let rightMargin = editor.bounds.width - right
                    try require(expectedInset > NotepadTextView.minHorizontalInset &&
                                abs(editor.textContainerInset.width - expectedInset) < 0.5,
                                "Wide note must compute centered horizontal inset: actual=\(editor.textContainerInset.width), expected=\(expectedInset)")
                    try require(abs(contentWidth - NotepadTextView.maxContentWidth) <= 1,
                                "Wide note content width must cap at maxContentWidth: actual=\(contentWidth)")
                    try require(abs(left - rightMargin) <= 1,
                                "Wide note content column must be centered: left=\(left), rightMargin=\(rightMargin)")
                    let buttons = editor.subviews.compactMap { $0 as? NSButton }
                    let collapse = L10n.text("折叠标题", table: .notepad)
                    let copy = L10n.text("复制代码")
                    if let toggle = buttons.first(where: { $0.toolTip == collapse }) {
                        try require(abs(toggle.frame.minX - (left - 22)) <= 1,
                                    "Heading toggle must align with centered column: \(toggle.frame), left=\(left)")
                    }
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
                    let collapse = L10n.text("折叠标题", table: .notepad)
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
                    // Hovering over copy, language, and heading fold controls must never leave an I-beam cursor.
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
                    let original = editor.string
                    let before = editor.subviews.filter { $0 is NotepadBlockControls.Button || descendant(SettingsChoiceAnchorView.self, in: $0) != nil }
                    let offset = (original as NSString).range(of: "今天").location
                    let decoration = editor.textStorage?.attribute(.notepadCodeBlock, at: editor.markdown.blocks[0].start,
                                                                   effectiveRange: nil) as? NSObject
                    editor.insertText("🙂", replacementRange: NSRange(location: offset, length: 0))
                    view.layoutSubtreeIfNeeded()
                    let shifted = editor.textStorage?.attribute(.notepadCodeBlock, at: editor.markdown.blocks[0].start,
                                                                effectiveRange: nil) as? NSObject
                    try require(decoration != nil && decoration == shifted,
                                "Downstream block attributes must remain equal when only the UTF-16 offset changes")
                    try require(before.count >= 5 && before.allSatisfy { $0.superview === editor } &&
                                choices.allSatisfy { $0.isDescendant(of: editor) },
                                "Typing above code must retain both hosting views, their choices and native buttons")
                    choices[0].selectItem(at: titles.firstIndex(of: "Swift")!)
                    try await Task.sleep(for: .milliseconds(50))
                    view.layoutSubtreeIfNeeded()
                    try require(editor.string.contains("```swift") && editor.markdown.blocks.last?.label == "Python",
                                "A reused picker must edit the shifted fence")
                    choices[0].selectItem(at: 0)
                    try await Task.sleep(for: .milliseconds(50))
                    editor.insertText("", replacementRange: NSRange(location: offset, length: 2))
                    view.layoutSubtreeIfNeeded()
                    try require(editor.string == original, "Reused controls must preserve the source above both blocks")
                    choices[0].openMenu()
                    try await Task.sleep(for: .milliseconds(360))
                    guard let menu = SettingsChoicePresenter.shared.activeOverlay, menu.window === renderWindow,
                          menu.model.searchable, menu.model.isExpanded else {
                        throw NSError(domain: "NotepadRegression", code: 10)
                    }
                    view.layoutSubtreeIfNeeded()
                    let rect = menu.model.placement.menuRect
                    let hit = view.hitTest(NSPoint(x: rect.midX, y: view.bounds.height - rect.midY))
                    let alignedToTrigger = abs(rect.minX - menu.model.triggerRect.minX) <= 0.5
                        || abs(rect.maxX - menu.model.triggerRect.maxX) <= 0.5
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
                    try require(editor.string == original, "Auto must restore the original fence")
                    let first = buttons.filter { $0.toolTip == collapse }.min { $0.frame.minY < $1.frame.minY }
                    if let toggle = first as? NotepadBlockControls.Button {
                        try require(toggle.frame.minX >= 10 && toggle.symbol == "arrowtriangle.right.fill" &&
                                    abs(toggle.rotationAngle - .pi / 2) < 0.01,
                                    "Expanded heading disclosure must sit comfortably inset and rotate 90°: \(toggle.frame), \(toggle.rotationAngle)")
                    }
                    if let copyButton = buttons.first(where: { $0.toolTip == copy }) as? NotepadBlockControls.Button {
                        let pt = copyButton.convert(NSPoint(x: copyButton.bounds.midX, y: copyButton.bounds.midY), to: nil)
                        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            let ev = NSEvent.mouseEvent(with: type, location: pt, modifierFlags: [],
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: renderWindow.windowNumber,
                                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                            if type == .leftMouseDown { copyButton.mouseDown(with: ev) } else { copyButton.mouseUp(with: ev) }
                        }
                        view.layoutSubtreeIfNeeded()
                        try require(copyButton.isShowingCopied && copyButton.symbol == "checkmark",
                                    "Clicking copy must immediately switch to checkmark feedback and survive relayout")
                    }
                    first?.performClick(nil)
                    view.layoutSubtreeIfNeeded()
                    if let toggle = first as? NotepadBlockControls.Button {
                        try require(abs(toggle.rotationAngle) < 0.01,
                                    "Collapsed heading disclosure must rotate back to 0°: \(toggle.rotationAngle)")
                    }
                    try require(editor.string == original && editor.markdown.sections.first?.collapsed == true &&
                                !editor.subviews.contains { $0.toolTip == copy } &&
                                descendant(SettingsChoiceAnchorView.self, in: editor) == nil,
                                "The disclosure button must hide child controls without editing Markdown")
                    if let outDir {
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        let name = "notepad-folded-\(scheme == .dark ? "dark" : "light").png"
                        try bitmap.representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent(name))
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
                    sample.flushPendingSave()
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
        await app.shutdown()
        print("3. Window surface, multi-screen clamping and offscreen visual renders passed")
    }

    // MARK: - 4. Markdown Editing, List Editing & IME Marked-Text Guard

    private static func checkBlockTriggers(_ editor: NotepadTextView, storage: NSTextStorage,
                                           layout: NSLayoutManager, container: NSTextContainer) throws {
        func type(_ text: String) {
            editor.insertText(text, replacementRange: editor.selectedRange())
        }
        func font(at offset: Int) -> NSFont? {
            storage.attribute(.font, at: offset, effectiveRange: nil) as? NSFont
        }
        func isPlain(at offset: Int) -> Bool {
            font(at: offset) == NotepadTextView.editorFont &&
            storage.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? NSColor == editor.editorTextColor
        }

        var previousSize = CGFloat.greatestFiniteMagnitude
        for level in 1...6 {
            editor.replaceEntireDocument("")
            let hashes = String(repeating: "#", count: level)
            for _ in 0..<level {
                type("#")
                try require(isPlain(at: 0), "Bare hashes must stay visible at body size until Space")
            }
            type(" ")
            layout.ensureLayout(for: container)
            let line = layout.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
            try require(editor.string == hashes + " " && editor.selectedRange().location == level + 1 &&
                        line.width <= 2 * container.lineFragmentPadding + 0.01 && line.height >= 17 &&
                        (editor.typingAttributes[.font] as? NSFont)?.pointSize == font(at: 0)?.pointSize,
                        "A space must collapse the prefix and leave a full-height caret for H\(level): \(line)")
            type("标题")
            let size = font(at: level + 1)?.pointSize ?? 0
            try require(size < previousSize && size > NotepadTextView.editorFont.pointSize &&
                        font(at: 0)?.pointSize == size && (editor.typingAttributes[.font] as? NSFont)?.pointSize == size,
                        "H\(level) must keep its own size for the prefix, Chinese text and caret")
            previousSize = size
            editor.insertNewline(nil)
            type("正文")
            try require(font(at: storage.length - 1)?.pointSize == NotepadTextView.editorFont.pointSize,
                        "Headings must not leak into the next paragraph")
            editor.replaceEntireDocument(hashes + " 标题")
            editor.setSelectedRange(NSRange(location: level + 1, length: 0))
            editor.deleteBackward(nil)
            try require(editor.string == hashes + "标题" && isPlain(at: 0), "Deleting the space must undo heading styling")
        }

        for token in ["-", "*", "+", ">"] {
            editor.replaceEntireDocument("")
            type(token)
            layout.ensureLayout(for: container)
            let original = layout.glyph(at: 0)
            type(" ")
            layout.ensureLayout(for: container)
            try require(layout.glyph(at: 0) != original, "Only Space should convert \(token) into a block marker")
        }

        editor.replaceEntireDocument("前一行\n")
        editor.setSelectedRange(NSRange(location: storage.length, length: 0))
        type("-")
        try require(font(at: 0)?.pointSize == NotepadTextView.editorFont.pointSize, "Typing a dash must not turn the previous line into a heading")
        type(" ")
        try require(font(at: 0)?.pointSize == NotepadTextView.editorFont.pointSize,
                    "Starting a list must preserve the previous paragraph")
        editor.replaceEntireDocument("")
        type("```")
        try require(isPlain(at: 0), "An unfinished code fence must stay visible")
        editor.insertNewline(nil)
        layout.ensureLayout(for: container)
        if let layout = layout as? NotepadLayoutManager {
            let bounds = layout.blockBounds(for: NSRange(location: 0, length: layout.numberOfGlyphs), open: true)
            try require(bounds.bottom - bounds.top >= 44 && bounds.bottom >= layout.extraLineFragmentRect.maxY,
                        "An unfinished code block must include the empty input line")
            try require((editor.typingAttributes[.font] as? NSFont)?.isFixedPitch == true,
                        "Empty code blocks need a full-height monospace insertion point")
        }
        type("# literal")
        try require(font(at: 4)?.isFixedPitch == true, "Heading triggers must stay literal in fenced code")
        editor.replaceEntireDocument("")
        type("```")
        type(" ")
        type("print(1)")
        try require(editor.string == "```\nprint(1)" && font(at: 4)?.isFixedPitch == true,
                    "Space after a fence must start a visible code line")
        editor.replaceEntireDocument("```\nprint(1)\n```")
        editor.setSelectedRange(NSRange(location: storage.length, length: 0))
        type(" ")
        try require(editor.string.hasSuffix("``` "), "A closing fence must not start another code block")
        editor.replaceEntireDocument("")
        editor.applyMarkdownAction(.heading)
        try require(editor.string == "# " && editor.selectedRange().location == 2 &&
                    storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .clear,
                    "The toolbar must create an empty heading ready for input")
    }

    private static func checkCodeBlockLayout(_ editor: NotepadTextView, layout: NotepadLayoutManager,
                                             container: NSTextContainer) throws {
        guard let window = editor.window else { throw NSError(domain: "NotepadRegression", code: 5) }
        let prefix = "`ytag`打撒的\n"
        for fence in ["``` ", "```\n", "~~~ ", "```\n\n```"] {
            let source = prefix + fence
            editor.replaceEntireDocument(source)
            let start = prefix.utf16.count
            editor.setSelectedRange(NSRange(location: start + 4, length: 0))
            layout.ensureLayout(for: container)
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: start, length: fence.utf16.count),
                                           actualCharacterRange: nil)
            let bounds = layout.blockBounds(for: glyphs, open: !fence.hasSuffix("```"))
            let previous = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            let screen = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
            let caret = editor.convert(window.convertFromScreen(screen), from: nil)
            let header = fence.hasSuffix(" ") ? MarkdownTextStyle.blockVerticalInset : NotepadCodeBlock.headerHeight
            let middle = editor.textContainerOrigin.y + (bounds.top + header + bounds.bottom - MarkdownTextStyle.blockVerticalInset) / 2
            try require(abs(bounds.top - previous.maxY - MarkdownTextStyle.paragraphGap) < 0.5 &&
                        abs(caret.midY - middle) < 1.5 && caret.height >= layout.defaultLineHeight(for: NotepadMarkdown.codeFont) &&
                        abs(caret.minX - editor.textContainerOrigin.x - container.lineFragmentPadding -
                            NotepadCodeBlock.inset) < 0.5,
                        "Code caret must be full height and centered below the code header: \(caret), \(bounds)")
            try require(editor.string == source, "Layout must preserve the original Markdown")
            editor.insertText("let x", replacementRange: editor.selectedRange())
            try require(editor.string.contains("\nlet x"), "Code must not disappear into the opening fence")
        }
        editor.replaceEntireDocument(prefix + "```")
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        editor.insertText(NSAttributedString(string: " "), replacementRange: editor.selectedRange())
        try require(editor.string == prefix + "```\n", "An attributed Space must also start the body")

        guard let storage = editor.textStorage else { throw NSError(domain: "NotepadRegression", code: 5) }
        let body = prefix + "```\ncoding is beautiful\n中文\nlet x = 1\n"
        let automatic = NSRange(location: NSNotFound, length: 0)
        for suffix in ["", "\n```\n正文"] {
            editor.replaceEntireDocument(body + suffix)
            editor.setSelectedRange(NSRange(location: body.utf16.count, length: 0))
            for spelling in ["pei'n'd", String(repeating: "pin'yin", count: 9), "pin"] {
                editor.setMarkedText(NSAttributedString(string: spelling),
                                     selectedRange: NSRange(location: spelling.utf16.count, length: 0),
                                     replacementRange: automatic)
                layout.ensureLayout(for: container)
                let marked = editor.markedRange()
                try require(editor.hasMarkedText() && marked.length == spelling.utf16.count,
                            "Layout must preserve the active composition")
                var block = NSRange()
                _ = storage.attribute(.notepadCodeBlock, at: prefix.utf16.count,
                                      longestEffectiveRange: &block, in: NSRange(location: 0, length: storage.length))
                let open = storage.attribute(.notepadOpenFence, at: marked.location, effectiveRange: nil) != nil
                try require(open == suffix.isEmpty &&
                            storage.attribute(.notepadCodeBlock, at: marked.location, effectiveRange: nil) != nil,
                            "Redrawing only marked text must preserve the code background and bottom inset")
                let glyphs = layout.glyphRange(forCharacterRange: block, actualCharacterRange: nil)
                let bounds = layout.blockBounds(for: glyphs, open: open)
                let last = layout.glyphIndexForCharacter(at: NSMaxRange(marked) - 1)
                let line = layout.lineFragmentUsedRect(forGlyphAt: last, effectiveRange: nil)
                try require(NSMaxRange(block) >= NSMaxRange(marked) &&
                            bounds.bottom >= line.maxY + MarkdownTextStyle.blockVerticalInset - 0.5,
                            "Code background must contain the composition: \(block), \(marked), \(bounds), \(line)")
            }
            editor.insertText("拼", replacementRange: automatic)
            try require(!editor.hasMarkedText() && editor.string == body + "拼" + suffix,
                        "Committing a candidate must preserve the surrounding Markdown")
        }
    }

    private static func checkSectionsAndCode(_ editor: NotepadTextView, layout: NotepadLayoutManager,
                                             container: NSTextContainer, storage: NSTextStorage) throws {
        let code = "const answer = 42\r\nconsole.log(\"你好😄\")"
        let source = "# 示例\r\n正文\r\n## 子标题\r\n```\r\n" + code + "\r\n```\r\n# 下一节\r\n结尾"
        editor.replaceEntireDocument(source)
        let text = source as NSString
        let child = text.range(of: "##").location
        let selection = text.range(of: "你好😄")
        let next = text.range(of: "# 下一节").location
        func top(_ index: Int) -> CGFloat {
            layout.ensureLayout(for: container)
            return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: nil).minY
        }
        func color(_ word: String) -> NSColor? {
            storage.attribute(.foregroundColor, at: text.range(of: word).location, effectiveRange: nil) as? NSColor
        }
        let light = color("const")
        for scheme in [ColorScheme.dark, .light] {
            editor.editorScheme = scheme
            try require(color("const") != editor.editorTextColor && color("42") != color("const") &&
                        color("你好") != editor.editorTextColor && (color("const") == light) == (scheme == .light),
                        "Auto code should color keywords, strings and numbers in both themes")
        }
        try require(editor.markdown.blocks.count == 1 && editor.markdown.blocks[0].label == "Auto",
                    "An unlabeled fence should offer automatic language detection")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try require(editor.copyCode(editor.markdown.blocks[0], to: board) && board.string(forType: .string) == code,
                    "Copy must keep internal CRLFs and omit both fences")
        editor.setSelectedRange(selection)
        editor.setLanguage(.swift, for: editor.markdown.blocks[0])
        try require(editor.string == source.replacingOccurrences(of: "```\r\nconst", with: "```swift\r\nconst") &&
                    (editor.string as NSString).substring(with: editor.selectedRange()) == "你好😄",
                    "Changing language must preserve code and the UTF-16 selection")
        editor.undoManager?.undo()
        try require(editor.string == source, "Language changes must undo as a single edit")
        editor.setSelectedRange(selection)
        let expanded = top(next)
        editor.markdown.toggleSection(at: child, in: editor)
        let partial = top(next)
        try require(partial < expanded - 30 && storage.attribute(.notepadCodeBlock, at: selection.location, effectiveRange: nil) == nil,
                    "Folding a child must hide the entire code block including its decoration")
        editor.markdown.toggleSection(at: 0, in: editor)
        try require(top(next) < partial && top(next) > top(0) && editor.string == source,
                    "Collapsing a parent must stop before its next peer and preserve Markdown")
        try require(layout.notepadGlyph(at: selection.location) == nil &&
                    layout.notepadGlyph(at: text.length) == nil && layout.notepadGlyph(at: NSNotFound) == nil,
                    "Folded characters and invalid offsets must never yield a drawable glyph")
        editor.layoutSubtreeIfNeeded()
        editor.scrollRangeToVisible(NSRange(location: next, length: 0))
        _ = layout.taskIndex(at: NSPoint(x: 12, y: top(next)))
        editor.markdown.toggleSection(at: 0, in: editor)
        try require(top(next) == partial, "Reopening a parent must retain nested folds")
        editor.setSelectedRange(selection)
        try require(top(next) == expanded, "Selecting a hidden search result must reveal its section")
        editor.markdown.toggleSection(at: 0, in: editor)
        editor.deleteForward(nil)
        try require(editor.string == source && top(next) == expanded, "Delete must reveal hidden content before editing it")
        editor.markdown.toggleSection(at: 0, in: editor)
        editor.setSelectedRange(NSRange(location: next, length: 0))
        editor.deleteBackward(nil)
        try require(editor.string == source && top(next) == expanded, "Backspace must reveal the preceding folded section")
        editor.replaceEntireDocument("# A\n```js title=test\n# literal\n```\n# B\n末尾")
        try require(editor.markdown.sections.count == 2 && editor.markdown.blocks.first?.language == .javascript,
                    "Code headings must stay literal and aliases must resolve")
        editor.setLanguage(.python, for: editor.markdown.blocks[0])
        try require(editor.string.contains("```python title=test"), "Keep metadata after the language")
        editor.setLanguage(nil, for: editor.markdown.blocks[0])
        try require(editor.markdown.blocks[0].label == "Auto" && editor.string.contains("auto title=test"),
                    "Switching back to Auto must retain metadata")
        editor.markdown.toggleSection(at: 0, in: editor)
        editor.replaceEntireDocument("# A\n另一篇笔记")
        try require(editor.markdown.sections.first?.collapsed == false, "Folds must not leak between notes")
        for language in SyntaxLanguage.allCases {
            try require(SyntaxLanguage(fenceLanguage: language.displayName.lowercased()) == language,
                        "Language selector must write a supported fence for \(language)")
        }

        let folded = "# Fold\n- [ ] hidden\n```swift\nlet hidden = 1\n```\n# Visible\n```swift\nlet x = 2\n```\nend"
        editor.replaceEntireDocument(folded)
        editor.markdown.toggleSection(at: 0, in: editor)
        layout.ensureLayout(for: container)
        editor.layoutSubtreeIfNeeded()
        let visibleBody = (folded as NSString).range(of: "let x").location
        editor.setSelectedRange(NSRange(location: visibleBody + 2, length: 0))
        editor.moveDown(nil)
        try require(editor.selectedRange().location == (folded as NSString).range(of: "end").location,
                    "Down must cross only the visible closing fence after a fold")
        editor.moveUp(nil)
        editor.moveUp(nil)
        editor.layoutSubtreeIfNeeded()
        try require(editor.markdown.sections.first?.collapsed == true && editor.string == folded &&
                    editor.selectedRange().fitsNotepadLength(storage.length), "Folded navigation must keep a valid selection")
        editor.setClampedSelection(NSRange(location: NSNotFound, length: 10))
        try require(editor.selectedRange() == NSRange(location: storage.length, length: 0), "Clamp a stale selection to EOF")

        // Plain prose inside an auto code block must not falsely highlight English words as TypeScript.
        let prose = "```\ncoding is beautiful\n那是健康法\n```"
        editor.replaceEntireDocument(prose)
        let isOffset = (prose as NSString).range(of: "is").location
        try require(storage.attribute(.foregroundColor, at: isOffset, effectiveRange: nil) as? NSColor == editor.editorTextColor,
                    "Plain prose in an Auto code block must not receive bogus keyword colors")

        // Backspace at the start of line 1 of a code block must unwrap rather than swallow line 1 into the fence.
        let fenced = "```\ncoding is beautiful\n```\nnext"
        editor.replaceEntireDocument(fenced)
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        editor.deleteBackward(nil)
        try require(editor.string == "coding is beautiful\nnext",
                    "Backspace at start of code block must unwrap cleanly: \(editor.string.debugDescription)")
        editor.undoManager?.undo()
        try require(editor.string == fenced, "Code block unwrap must undo cleanly")

        // Backspace in an empty code block must remove the entire block.
        editor.replaceEntireDocument("```\n\n```\nnext")
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        editor.deleteBackward(nil)
        try require(editor.string == "next", "Backspace in empty code block must remove it cleanly")

        // Adjacent code blocks must never merge into one background run.
        let adjacent = "```\na\n```\n```\nb\n```"
        editor.replaceEntireDocument(adjacent)
        var firstRun = NSRange()
        _ = storage.attribute(.notepadCodeBlock, at: 0, longestEffectiveRange: &firstRun, in: NSRange(location: 0, length: storage.length))
        try require(NSMaxRange(firstRun) < storage.length, "Adjacent code blocks must keep separate background runs")

        // Unclosed code block with multiple trailing blank lines must stay inside the code block.
        let openMulti = "```\nhello\n\n"
        editor.replaceEntireDocument(openMulti)
        try require(storage.attribute(.notepadOpenFence, at: storage.length - 1, effectiveRange: nil) != nil &&
                    storage.attribute(.notepadCodeBlock, at: storage.length - 1, effectiveRange: nil) != nil,
                    "Unclosed code block with trailing blank lines must stay styled to EOF")

        // Pressing Return on trailing blank lines exits an open code block onto a normal line.
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.insertNewline(nil)
        try require(editor.string == "```\nhello\n```\n" && !editor.markdown.isCode(at: (editor.string as NSString).length),
                    "Pressing Return after trailing blank lines must close and exit the code block: \(editor.string.debugDescription)")

        // ⌘Return (exitCurrentCodeBlock) exits a closed code block at EOF onto a fresh body line.
        editor.replaceEntireDocument("```\nlet a = 1\n```")
        editor.setSelectedRange(NSRange(location: 8, length: 0))
        try require(editor.exitCurrentCodeBlock() && editor.string == "```\nlet a = 1\n```\n" &&
                    editor.selectedRange().location == (editor.string as NSString).length,
                    "exitCurrentCodeBlock must move caret onto a normal line below the closing fence")

        // Down arrow on the last line of a trailing closed code block exits below it.
        editor.replaceEntireDocument("```\nlet a = 1\n```")
        editor.setSelectedRange(NSRange(location: 13, length: 0))
        editor.moveDown(nil)
        try require(editor.string == "```\nlet a = 1\n```\n" &&
                    editor.selectedRange().location == (editor.string as NSString).length,
                    "Down arrow on the last line of a trailing code block must create and enter a body line below")

        // Caret on an empty line immediately below a closed code block must already sit
        // paragraphGap below the block background, without jumping when typing begins.
        if let window = editor.window {
            let blockLength = ("```\nlet a = 1\n```\n" as NSString).length
            layout.ensureLayout(for: container)
            let blockGlyphs = layout.glyphRange(forCharacterRange: NSRange(location: 0, length: blockLength),
                                                actualCharacterRange: nil)
            let bounds = layout.blockBounds(for: blockGlyphs, open: false)
            let beforeScreen = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
            let beforeCaret = editor.convert(window.convertFromScreen(beforeScreen), from: nil)
            let expectedY = editor.textContainerOrigin.y + bounds.bottom + MarkdownTextStyle.paragraphGap
            let expectedX = editor.textContainerOrigin.x + container.lineFragmentPadding
            try require(abs(beforeCaret.minY - expectedY) < 0.5 && abs(beforeCaret.minX - expectedX) < 0.5,
                        "Empty-line caret below closed code block must preserve paragraph gap: \(beforeCaret), expectedY=\(expectedY), bounds=\(bounds)")

            editor.insertText("x", replacementRange: editor.selectedRange())
            layout.ensureLayout(for: container)
            let afterScreen = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
            let afterCaret = editor.convert(window.convertFromScreen(afterScreen), from: nil)
            try require(abs(afterCaret.minY - beforeCaret.minY) < 0.5,
                        "Typing on the line below a closed code block must not shift the caret vertically: before=\(beforeCaret), after=\(afterCaret)")

            // Multiple trailing blank lines after a closed code block must also keep the gap on the first blank line.
            editor.replaceEntireDocument("```\nlet a = 1\n```\n\n")
            editor.setSelectedRange(NSRange(location: blockLength, length: 0))
            layout.ensureLayout(for: container)
            let blankGlyphs = layout.glyphRange(forCharacterRange: NSRange(location: 0, length: blockLength),
                                                actualCharacterRange: nil)
            let blankBounds = layout.blockBounds(for: blankGlyphs, open: false)
            let blankLine = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: blockLength),
                                                    effectiveRange: nil)
            try require(abs(blankLine.minY - (blankBounds.bottom + MarkdownTextStyle.paragraphGap)) < 0.5,
                        "First trailing blank line below a closed code block must keep paragraphGap: \(blankLine), \(blankBounds)")

            // A single compressed blank separator line before a following block must not double the gap.
            editor.replaceEntireDocument("```\nlet a = 1\n```\n\n正文")
            layout.ensureLayout(for: container)
            let sepGlyphs = layout.glyphRange(forCharacterRange: NSRange(location: 0, length: blockLength),
                                              actualCharacterRange: nil)
            let sepBounds = layout.blockBounds(for: sepGlyphs, open: false)
            let bodyLoc = (editor.string as NSString).range(of: "正文").location
            let bodyLine = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: bodyLoc),
                                                   effectiveRange: nil)
            try require(abs(bodyLine.minY - (sepBounds.bottom + MarkdownTextStyle.paragraphGap)) < 0.5,
                        "Single blank separator line after closed code block must keep single paragraphGap: \(bodyLine), \(sepBounds)")

            // Clicking the bottom padding of a closed code block must focus code body end without revealing ```.
            // Clicking the gap below the block must focus the line below without revealing ```.
            editor.replaceEntireDocument("```\nlet a = 1\n```\nnext")
            layout.ensureLayout(for: container)
            if let block = editor.markdown.blocks.first, let closing = block.closing {
                let closingGlyph = layout.glyphIndexForCharacter(at: closing.location)
                let used = layout.lineFragmentUsedRect(forGlyphAt: closingGlyph, effectiveRange: nil)
                    .offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
                let full = layout.lineFragmentRect(forGlyphAt: closingGlyph, effectiveRange: nil)
                    .offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
                func click(_ local: NSPoint) {
                    let pt = editor.convert(local, to: nil)
                    if let ev = NSEvent.mouseEvent(with: .leftMouseDown, location: pt, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil,
                                                   eventNumber: 0, clickCount: 1, pressure: 1) {
                        editor.mouseDown(with: ev)
                    }
                    editor.updateMarkdownSelection()
                }
                click(NSPoint(x: used.minX + 10, y: used.midY))
                try require(editor.selectedRange().location == NSMaxRange(block.body) &&
                            storage.attribute(.foregroundColor, at: closing.location, effectiveRange: nil) as? NSColor == .clear,
                            "Clicking code block bottom padding must land at body end without revealing closing fence")
                click(NSPoint(x: used.minX + 10, y: used.maxY + (full.maxY - used.maxY) / 2))
                try require(editor.selectedRange().location == NSMaxRange(closing) &&
                            storage.attribute(.foregroundColor, at: closing.location, effectiveRange: nil) as? NSColor == .clear,
                            "Clicking gap below code block must land on next line without revealing closing fence")

                // Up/Down arrows across hidden closing fence must skip it without revealing ```.
                editor.setSelectedRange(NSRange(location: NSMaxRange(closing) + 2, length: 0))
                editor.moveUp(nil)
                editor.updateMarkdownSelection()
                try require(editor.selectedRange().location == NSMaxRange(block.body) &&
                            storage.attribute(.foregroundColor, at: closing.location, effectiveRange: nil) as? NSColor == .clear,
                            "Up arrow from line below closed code block must skip closing fence without revealing it")
                editor.moveDown(nil)
                editor.updateMarkdownSelection()
                try require(editor.selectedRange().location == NSMaxRange(closing) &&
                            storage.attribute(.foregroundColor, at: closing.location, effectiveRange: nil) as? NSColor == .clear,
                            "Down arrow from last line of closed code block must skip closing fence without revealing it")

                // Left/Right arrows across hidden opening and closing fences must skip fences cleanly.
                editor.replaceEntireDocument("上行\n```\nprintf:(fasnl)\n```\n下行")
                if let b = editor.markdown.blocks.first, let c = b.closing {
                    editor.setSelectedRange(NSRange(location: 2, length: 0)) // end of "上行"
                    editor.moveDown(nil)
                    editor.updateMarkdownSelection()
                    try require(editor.selectedRange().location == b.body.location &&
                                storage.attribute(.foregroundColor, at: b.start, effectiveRange: nil) as? NSColor == .clear,
                                "Down arrow from line above code block must enter body without revealing opening fence")
                    editor.moveLeft(nil)
                    editor.updateMarkdownSelection()
                    try require(editor.selectedRange().location == 2 &&
                                storage.attribute(.foregroundColor, at: b.start, effectiveRange: nil) as? NSColor == .clear,
                                "Left arrow at code body start must jump to line above without revealing opening fence")
                    editor.moveRight(nil)
                    editor.updateMarkdownSelection()
                    try require(editor.selectedRange().location == b.body.location &&
                                storage.attribute(.foregroundColor, at: b.start, effectiveRange: nil) as? NSColor == .clear,
                                "Right arrow before code block must enter body without revealing opening fence")
                    editor.setSelectedRange(NSRange(location: NSMaxRange(b.body), length: 0))
                    editor.moveRight(nil)
                    editor.updateMarkdownSelection()
                    try require(editor.selectedRange().location == NSMaxRange(c) &&
                                storage.attribute(.foregroundColor, at: c.location, effectiveRange: nil) as? NSColor == .clear,
                                "Right arrow at code body end must skip closing fence onto next line")
                    editor.moveLeft(nil)
                    editor.updateMarkdownSelection()
                    try require(editor.selectedRange().location == NSMaxRange(b.body) &&
                                storage.attribute(.foregroundColor, at: c.location, effectiveRange: nil) as? NSColor == .clear,
                                "Left arrow at line below code block must return to code body end without revealing closing fence")

                    // Delete Forward at body end must not break closing fence.
                    editor.deleteForward(nil)
                    try require(editor.string == "上行\n```\nprintf:(fasnl)\n```\n下行",
                                "Delete forward at code body end must not destroy closing fence")

                    // Backspace at start of line below closed code block must not corrupt closing fence.
                    editor.setSelectedRange(NSRange(location: NSMaxRange(c), length: 0))
                    editor.deleteBackward(nil)
                    try require(editor.string == "上行\n```\nprintf:(fasnl)\n```\n下行" &&
                                editor.selectedRange().location == NSMaxRange(b.body),
                                "Backspace on non-empty line below closed code block must enter body without corrupting fence")
                }

                // Trailing closed code block: Right arrow & Cmd+Down must stay at body end (never park on hidden closing),
                // and Backspace on an empty line below must delete only the trailing newline and enter body end.
                editor.replaceEntireDocument("```\nprintf:(fasnl)\n```")
                if let b = editor.markdown.blocks.first, let c = b.closing {
                    editor.setSelectedRange(NSRange(location: NSMaxRange(b.body), length: 0))
                    editor.moveRight(nil)
                    editor.updateMarkdownSelection()
                    try require(editor.selectedRange().location == NSMaxRange(b.body) &&
                                !editor.markdown.isCode(at: c.location),
                                "Right arrow at trailing closed code block end must stay at body end")
                    editor.moveToEndOfDocument(nil)
                    try require(editor.selectedRange().location == NSMaxRange(b.body),
                                "Cmd+Down at trailing closed code block must land at body end, not hidden closing fence")
                    editor.moveToBeginningOfDocument(nil)
                    try require(editor.selectedRange().location == b.body.location,
                                "Cmd+Up at leading code block must land at body start, not hidden opening fence")
                }
                editor.replaceEntireDocument("```\nprintf:(fasnl)\n```\n")
                if let b = editor.markdown.blocks.first, let c = b.closing {
                    editor.setSelectedRange(NSRange(location: NSMaxRange(c), length: 0))
                    editor.deleteBackward(nil)
                    try require(editor.string == "```\nprintf:(fasnl)\n```" &&
                                editor.selectedRange().location == NSMaxRange(b.body),
                                "Backspace on trailing blank line below code block must remove blank line and land at body end")
                }

                // Adjacent code blocks must navigate cleanly without stopping on hidden fences.
                editor.replaceEntireDocument("```\na\n```\n```\nb\n```")
                if editor.markdown.blocks.count == 2 {
                    let b1 = editor.markdown.blocks[0]
                    let b2 = editor.markdown.blocks[1]
                    editor.setSelectedRange(NSRange(location: NSMaxRange(b1.body), length: 0))
                    editor.moveDown(nil)
                    try require(editor.selectedRange().location == b2.body.location,
                                "Down arrow between adjacent code blocks must skip both fences")
                    editor.moveUp(nil)
                    try require(editor.selectedRange().location == NSMaxRange(b1.body),
                                "Up arrow between adjacent code blocks must skip both fences")
                }
            }
        }

        // Horizontal rule must collapse its raw markers.
        editor.replaceEntireDocument("above\n\n---\n\nbelow")
        let hrLoc = (editor.string as NSString).range(of: "---").location
        try require(storage.attribute(.foregroundColor, at: hrLoc, effectiveRange: nil) as? NSColor == .clear,
                    "Thematic break markers must collapse cleanly")

        // Nested task list and ordered list hanging indentation.
        editor.replaceEntireDocument("- [ ] parent\n  - [ ] child\n1. ordered item")
        let childLoc = (editor.string as NSString).range(of: "child").location
        let parentLoc = (editor.string as NSString).range(of: "parent").location
        let childPara = storage.attribute(.paragraphStyle, at: childLoc, effectiveRange: nil) as? NSParagraphStyle
        let parentPara = storage.attribute(.paragraphStyle, at: parentLoc, effectiveRange: nil) as? NSParagraphStyle
        let orderedLoc = (editor.string as NSString).range(of: "ordered").location
        let orderedPara = storage.attribute(.paragraphStyle, at: orderedLoc, effectiveRange: nil) as? NSParagraphStyle
        try require((childPara?.headIndent ?? 0) > (parentPara?.headIndent ?? 0),
                    "Nested task items must indent deeper than parent items")
        try require((orderedPara?.headIndent ?? 0) > 0,
                    "Ordered list items must have hanging indentation")

        // Word/line deletion inside a code block must never corrupt hidden fences.
        editor.replaceEntireDocument("上文\n```\nlet x = 1\n```\n下文")
        if let b = editor.markdown.blocks.first {
            editor.setSelectedRange(NSRange(location: b.body.location, length: 0))
            editor.deleteWordBackward(nil)
            try require(editor.string == "上文\nlet x = 1\n下文",
                        "Option-Backspace at code block start must unwrap cleanly instead of corrupting fence: \(editor.string.debugDescription)")
        }
        editor.replaceEntireDocument("上文\n```\nlet x = 1\n```\n下文")
        if let b = editor.markdown.blocks.first {
            editor.setSelectedRange(NSRange(location: NSMaxRange(b.body), length: 0))
            editor.deleteWordForward(nil)
            editor.deleteToEndOfLine(nil)
            try require(editor.string == "上文\n```\nlet x = 1\n```\n下文",
                        "Forward word/line delete at code block end must never destroy closing fence")
            // Formatting shortcuts inside a code block must not inject Markdown syntax into code.
            editor.setSelectedRange(NSRange(location: b.body.location, length: 3))
            editor.applyMarkdownAction(.bold)
            editor.applyMarkdownAction(.codeBlock)
            try require(editor.string == "上文\n```\nlet x = 1\n```\n下文",
                        "Markdown formatting actions must be suppressed inside code blocks")
        }

        // Typing the 3rd backtick on a blank line in the middle of a note must auto-close
        // instead of swallowing all trailing content into an unclosed code block.
        editor.replaceEntireDocument("上文\n``\n下文")
        editor.setSelectedRange(NSRange(location: 5, length: 0))
        editor.insertText("`", replacementRange: editor.selectedRange())
        try require(editor.string == "上文\n```\n\n```\n下文" && editor.selectedRange().location == 7,
                    "Mid-document third backtick must auto-close without swallowing trailing content: \(editor.string.debugDescription)")

        // Revealing inline markers inside a heading must preserve heading font size.
        let headingInline = "# 标题 **加粗**"
        editor.replaceEntireDocument(headingInline)
        let starLoc = (headingInline as NSString).range(of: "**").location
        editor.setSelectedRange(NSRange(location: starLoc + 1, length: 0))
        editor.updateMarkdownSelection()
        let revealedFont = storage.attribute(.font, at: starLoc, effectiveRange: nil) as? NSFont
        let titleFont = storage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont
        try require(revealedFont?.pointSize == titleFont?.pointSize && (revealedFont?.pointSize ?? 0) > NotepadTextView.editorFont.pointSize,
                    "Revealing inline delimiters inside a heading must keep heading font size: \(String(describing: revealedFont))")

        // List inside a blockquote must preserve blockquote indentation.
        editor.replaceEntireDocument("> - 引用列表项")
        let quoteListLoc = (editor.string as NSString).range(of: "引用").location
        let quoteListPara = storage.attribute(.paragraphStyle, at: quoteListLoc, effectiveRange: nil) as? NSParagraphStyle
        try require((quoteListPara?.headIndent ?? 0) > MarkdownTextStyle.quoteWidth + MarkdownTextStyle.quoteGap,
                    "List item inside a blockquote must indent past the quote bar: \(String(describing: quoteListPara?.headIndent))")

        // Safe links must be registered for click-to-open while unsafe schemes are ignored.
        editor.replaceEntireDocument("打开 [Asky](https://asky.app) 或 [危险](javascript:alert(1))")
        try require(editor.markdown.linkRanges.count == 1 &&
                    editor.markdown.linkRanges[0].url.absoluteString == "https://asky.app",
                    "Only safe link schemes should be registered for click-to-open: \(editor.markdown.linkRanges)")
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
        let selection = (source as NSString).range(of: "车票")
        func point(_ text: String) -> NSPoint {
            layout.ensureLayout(for: container)
            let index = (editor.string as NSString).range(of: text).location
            let glyph = layout.glyphIndexForCharacter(at: index)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            return NSPoint(x: editor.textContainerOrigin.x + container.lineFragmentPadding + 8,
                           y: editor.textContainerOrigin.y + line.midY)
        }
        func checkCursor(at point: NSPoint, expected: NSCursor, modifiers: NSEvent.ModifierFlags = []) throws {
            let location = editor.convert(point, to: nil)
            let number = editor.window!.windowNumber
            let move = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: modifiers,
                timestamp: 0, windowNumber: number, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
            let update = NSEvent.enterExitEvent(with: .cursorUpdate, location: location, modifierFlags: modifiers,
                timestamp: 0, windowNumber: number, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
            let previous: NSCursor = expected == .arrow ? .iBeam : .arrow
            previous.set()
            editor.mouseMoved(with: move)
            try require(NSCursor.current == expected, "Wrong task cursor on mouseMoved at \(point): \(NSCursor.current)")
            previous.set()
            editor.cursorUpdate(with: update)
            try require(NSCursor.current == expected, "Wrong task cursor on cursorUpdate at \(point): \(NSCursor.current)")
        }
        for scheme in [ColorScheme.light, .dark] {
            editor.editorScheme = scheme
            editor.setSelectedRange(selection)
            let first = point("计划")
            let body = NSPoint(x: first.x + 25, y: first.y)
            try checkCursor(at: first, expected: .arrow)
            try checkCursor(at: body, expected: .iBeam)
            try checkCursor(at: point("订好"), expected: .arrow)
            try checkCursor(at: point("普通"), expected: .iBeam)
            try checkCursor(at: first, expected: .iBeam, modifiers: .shift)
            try require(!editor.toggleTask(at: point("普通")) && !editor.toggleTask(at: body) &&
                        !editor.toggleTask(at: first, modifiers: .shift),
                        "Ordinary bullets and task text must remain editable")
            try require(editor.toggleTask(at: first) && editor.string == source.replacingOccurrences(of: "[ ]", with: "[x]") &&
                        editor.selectedRange() == selection, "Checking a task must preserve the text selection")
            editor.undoManager?.undo()
            try require(editor.string == source, "Undo must restore the unchecked Markdown source")
            try require(editor.toggleTask(at: point("订好")) && editor.string == source.replacingOccurrences(of: "[x]", with: "[ ]"),
                        "Clicking a checked task must clear only that item")
            editor.undoManager?.undo()
        }
        editor.editorScheme = .light
    }

    private static func checkMarkdownEditorListsAndIMEGuard() throws {
        let storage = NSTextStorage()
        let layoutManager = NotepadLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 400, height: 1000))
        layoutManager.addTextContainer(container)
        let textView = NotepadTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 400), textContainer: container)
        textView.isRichText = false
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
            try checkSectionsAndCode(textView, layout: layoutManager, container: container, storage: storage)
            try checkTaskMarks(textView, layout: layoutManager, container: container)
            try checkBlockTriggers(textView, storage: storage, layout: layoutManager, container: container)
            try checkCodeBlockLayout(textView, layout: layoutManager, container: container)
        }
        textView.delegate = nil

        // Formatting actions via NotepadTextView.applyMarkdownAction + native Undo.
        func checkAction(_ initial: String, range: NSRange, action: NotepadMarkdownAction, expected: String) throws {
            textView.replaceEntireDocument(initial)
            textView.setSelectedRange(range)
            textView.applyMarkdownAction(action)
            try require(textView.string == expected,
                        "Action \(action.rawValue) expected \(expected.debugDescription), got \(textView.string.debugDescription)")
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

        // Undo restores pre-formatting text.
        textView.undoManager?.undo()
        try require(textView.string == "Asky", "Native Undo after formatting failed; got \(textView.string.debugDescription)")

        // ComposerListEditing inside NotepadTextView.
        textView.replaceEntireDocument("- first")
        textView.setSelectedRange(NSRange(location: 7, length: 0))
        textView.insertNewline(nil)
        try require(textView.string == "- first\n- ", "Return must auto-continue unordered list")

        textView.insertNewline(nil)
        try require(textView.string == "- first\n", "Return on empty list item must exit list")

        textView.replaceEntireDocument("1. one\n2. two\n3. three")
        textView.setSelectedRange(NSRange(location: 10, length: 0))
        textView.insertTab(nil)
        try require(textView.string == "1. one\n  1. two\n2. three",
                    "Tab must indent and renumber ordered lists; got \(textView.string.debugDescription)")

        textView.insertBacktab(nil)
        try require(textView.string == "1. one\n2. two\n3. three",
                    "Shift-Tab must outdent and renumber ordered lists; got \(textView.string.debugDescription)")

        textView.replaceEntireDocument("```\n- fenced")
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        textView.insertNewline(nil)
        try require(textView.string == "```\n- fenced\n",
                    "Code fence must suppress list continuation; got \(textView.string.debugDescription)")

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
        try require(!textView.hasMarkedText(), "Expected marked text cleared")
        textView.setSelectedRange(NSRange(location: 0, length: 2))
        textView.applyMarkdownAction(.bold)
        try require(textView.string.hasPrefix("**你好**"), "Formatting must work after IME unmark")
        hostPanel.cancelOperation(nil)
        try require(escapeFired, "Esc must work once IME composition ends")

        // Explicit document switch while IME marked text is active must discard marked text and load Note B cleanly.
        textView.replaceEntireDocument("Note A")
        textView.setSelectedRange(NSRange(location: 6, length: 0))
        textView.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try require(textView.hasMarkedText(), "Expected active IME marked text before document switch")
        textView.replaceEntireDocument("Note B clean content")
        try require(!textView.hasMarkedText() && textView.string == "Note B clean content",
                    "replaceEntireDocument must discard IME marked text and replace cleanly without cross-note leakage")

        // While isConfirmingDelete / dialog blocking is active, Command shortcuts (⌘W, ⌘N, ⌘P, ⌘B) must be blocked.
        var dialogActive = true
        var closeCalledDuringDialog = false
        var keyHandledDuringDialog = false
        var escapeDuringDialog = false
        hostPanel.isBlockedByDialog = { dialogActive }
        hostPanel.onCloseShortcut = { closeCalledDuringDialog = true }
        hostPanel.handleKey = { _ in
            keyHandledDuringDialog = true
            return true
        }
        hostPanel.onEscape = { escapeDuringDialog = true }

        let blockedKeys: [(UInt16, String)] = [
            (UInt16(kVK_ANSI_W), "w"),
            (UInt16(kVK_ANSI_N), "n"),
            (UInt16(kVK_ANSI_P), "p"),
            (UInt16(kVK_ANSI_B), "b"),
        ]
        for (code, chars) in blockedKeys {
            if let keyEvent = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: hostPanel.windowNumber,
                context: nil,
                characters: chars,
                charactersIgnoringModifiers: chars,
                isARepeat: false,
                keyCode: code
            ) {
                hostPanel.sendEvent(keyEvent)
            }
        }
        hostPanel.cancelOperation(nil)
        try require(!closeCalledDuringDialog && !keyHandledDuringDialog && !escapeDuringDialog,
                    "Command shortcuts and Esc must be blocked while delete confirmation dialog is active")
        dialogActive = false

        // When allowsAutoFocus is false (e.g. showSearch / ⌘P overlay open), Coordinator must not steal firstResponder.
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
                    "NotepadEditorView must not steal focus when allowsAutoFocus is false (showSearch)")

        let markdown = "# 标题😀\r\n\r\n- [ ] **加粗**、*斜体*、~~删除~~、`code`、[链接](url)\n\n```swift\n**literal**\n```"
        textView.replaceEntireDocument(markdown)
        func attribute(_ key: NSAttributedString.Key, _ word: String) -> Any? {
            storage.attribute(key, at: (markdown as NSString).range(of: word).location, effectiveRange: nil)
        }
        func font(_ word: String) -> NSFont? { attribute(.font, word) as? NSFont }
        try require(textView.string == markdown && (font("标题")?.pointSize ?? 0) > NotepadTextView.editorFont.pointSize &&
                    font("#")?.pointSize == font("标题")?.pointSize,
                    "Heading must render without changing source or UTF-16 positions")
        try require(attribute(.foregroundColor, "#") as? NSColor == .clear && (font("**加粗")?.pointSize ?? 10) < 1,
                    "Markdown punctuation should collapse in the live editor")
        try require(font("加粗")?.fontDescriptor.symbolicTraits.contains(.bold) == true,
                    "Bold text must render after multibyte input")
        try require(attribute(.obliqueness, "斜体") != nil,
                    "Italic text must render inline")
        try require(attribute(.strikethroughStyle, "删除") != nil && attribute(.underlineStyle, "链接") != nil,
                    "Strikethrough and links should render inline")
        try require(font("code")?.isFixedPitch == true && font("**literal")?.isFixedPitch == true,
                    "Inline and fenced code must use monospace and preserve literal markers")
        try require(font("code") == NotepadTextView.typography.inlineCodeFont &&
                    attribute(.chatInlineCode, "code") as? NSColor == ThemeColor.kBackgroundNeutral.nsColor(for: .light) &&
                    attribute(.backgroundColor, "code") == nil,
                    "Inline code must use the preview's padded, rounded background")
        textView.editorScheme = .dark
        try require(attribute(.chatInlineCode, "code") as? NSColor == ThemeColor.kBackgroundNeutral.nsColor(for: .dark) &&
                    attribute(.foregroundColor, "链接") as? NSColor == ThemeColor.kTextLink.nsColor(for: .dark),
                    "Changing appearance must refresh the inline code and link palette")
        textView.setSelectedRange((markdown as NSString).range(of: "url"))
        textView.updateMarkdownSelection()
        try require((font("url")?.pointSize ?? 0) >= 12 && textView.string == markdown,
                    "Selecting link destination should reveal it without changing source")
        textView.replaceEntireDocument("**Asky*")
        textView.setSelectedRange(NSRange(location: 7, length: 0))
        textView.insertText("*", replacementRange: textView.selectedRange())
        try require(textView.string == "**Asky**" && (storage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)?
                        .fontDescriptor.symbolicTraits.contains(.bold) == true,
                    "Typing a closing marker must update formatting immediately")
        print("4. Live Markdown, list editing, undo and IME guard passed")
    }

    // MARK: - 5. Settings, HotKey, Launcher & Asset Catalog Integration

    private static func checkSettingsHotKeyLauncherAndAssets(root: URL) async throws {
        let app = try AppModel(root: root)
        defer { Task { @MainActor in await app.shutdown() } }

        // Default ⌥ N registered when enabled, omitted when disabled.
        try require(app.preferences.notepadEnabled, "Notepad must be enabled by default")
        try require(app.preferences.notepadHotKey == .defaultNotepad, "Default Notepad hotkey must be ⌥ N")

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
        try require(legacyDecoded.notepadHotKey == .defaultNotepad && legacyDecoded.notepadEnabled,
                    "Missing keys in legacy JSON must default to notepadEnabled=true and ⌥ N")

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
            "MingCute-filled-down_small",
            "MingCute-filled-right_small",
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
        app.notepadModel.prepareForShow()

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

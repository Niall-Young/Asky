import Foundation
import Testing
@testable import Contracts
@testable import LocalStore

@Suite
struct NotepadStoreTests {
    private static func makeTempStore() throws -> (root: URL, store: LocalStore, notepad: NotepadStore) {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "asky-notepad-store-\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = try LocalStore(root: root)
        return (root, store, NotepadStore(store: store))
    }

    private static func date(offsetSeconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_700_000_000 + offsetSeconds)
    }

    @Test
    func importsLegacyLibraryOnceAndRollsBackOnFailure() throws {
        let (root, store, notepad) = try Self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        var first = NoteItem(id: "a", content: "你好\0🙂")
        first.lastOpenedAt = Date()
        first.isPinned = true
        let second = NoteItem(id: "b", content: "")
        let legacy = NotepadState(notes: [first, second], lastSelectedNoteID: second.id,
                                   windowFrame: NotepadWindowRect(x: -24, y: 18, width: 380, height: 460))
        store.setCodableSetting(NotepadStore.storageKey, legacy)
        try store.db.execute("""
            CREATE TEMP TRIGGER interrupt_import BEFORE INSERT ON notepad_notes WHEN NEW.id = 'b'
            BEGIN SELECT RAISE(ABORT, 'interrupted'); END;
            """)
        #expect(throws: SQLiteError.self) { try notepad.setPinned(false, id: first.id) }
        #expect(try store.db.scalarInt("SELECT COUNT(*) FROM notepad_notes") == 0)
        #expect(store.codableSetting(NotepadStore.storageKey, as: NotepadState.self) == legacy)
        try store.db.execute("DROP TRIGGER interrupt_import")
        #expect(notepad.loadState() == legacy)
        #expect(store.setting(NotepadStore.storageKey) == nil)
        #expect(store.setting("notepad.lastSelectedNoteID.v1") == second.id)
        #expect(store.codableSetting("notepad.windowFrame.v1", as: NotepadWindowRect.self) == legacy.windowFrame)
        try notepad.clearAllNotes()
        #expect(NotepadStore(try LocalStore(root: root)).notes().isEmpty)
    }

    @Test
    func isolatesNoteWritesAndSkipsUnchangedFrame() throws {
        let (root, store, notepad) = try Self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let untouched = try notepad.createNote(content: "untouched")
        try store.db.execute("""
            CREATE TEMP TABLE writes (id TEXT);
            CREATE TEMP TRIGGER record_insert AFTER INSERT ON notepad_notes BEGIN INSERT INTO writes VALUES(NEW.id); END;
            CREATE TEMP TRIGGER record_update AFTER UPDATE ON notepad_notes BEGIN INSERT INTO writes VALUES(NEW.id); END;
            CREATE TEMP TRIGGER record_delete AFTER DELETE ON notepad_notes BEGIN INSERT INTO writes VALUES(OLD.id); END;
            """)
        let other = try notepad.createNote(content: "edit")
        _ = try notepad.updateNote(id: other.id, content: "edited")
        try notepad.setPinned(true, id: other.id)
        try notepad.setLastSelectedNoteID(untouched.id)
        let frame = NotepadWindowRect(x: 10, y: 20, width: 380, height: 500)
        try notepad.setWindowFrame(frame)
        let changes = try store.db.scalarInt("SELECT total_changes()")
        try notepad.setWindowFrame(frame)
        #expect(try store.db.scalarInt("SELECT total_changes()") == changes)
        _ = try notepad.deleteNote(id: other.id)
        #expect(try store.db.query("SELECT id FROM writes").compactMap { $0.string("id") } == Array(repeating: other.id, count: 4))
        #expect(notepad.notes() == [untouched])
        #expect(store.setting(NotepadStore.storageKey) == nil)
    }

    // MARK: - Persistence, CRUD, Sorting

    @Test
    func persistsCreateUpdateSelectionAndWindowFrameAcrossFreshReload() throws {
        let (root, _, notepad) = try Self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }

        // Empty initial state.
        let initial = notepad.loadState()
        #expect(initial.notes.isEmpty)
        #expect(initial.lastSelectedNoteID == nil)
        #expect(initial.windowFrame == nil)
        #expect(notepad.notes().isEmpty)

        // Create two notes and set window frame.
        let frame = NotepadWindowRect(x: 120, y: 180, width: 500, height: 600)
        try notepad.setWindowFrame(frame)

        let first = try notepad.createNote(content: "# First\nBody 1", now: Self.date(offsetSeconds: 10))
        let second = try notepad.createNote(content: "# Second\nBody 2", now: Self.date(offsetSeconds: 20))

        #expect(notepad.notes().map(\.id) == [second.id, first.id])
        #expect(notepad.loadState().lastSelectedNoteID == second.id)

        // Update older note -> moves to top, preserves createdAt, updates lastSelectedNoteID.
        let updatedFirst = try notepad.updateNote(
            id: first.id,
            content: "# First Edited\nUpdated body",
            now: Self.date(offsetSeconds: 30)
        )
        #expect(updatedFirst?.createdAt == first.createdAt)
        #expect(updatedFirst?.updatedAt == Self.date(offsetSeconds: 30))
        #expect(updatedFirst?.content == "# First Edited\nUpdated body")

        // Non-existent note returns nil without modifying state.
        let missing = try notepad.updateNote(id: "does-not-exist", content: "noop", now: Self.date(offsetSeconds: 40))
        #expect(missing == nil)

        // Reopen fresh LocalStore + NotepadStore from disk.
        let reopenedStore = try LocalStore(root: root)
        let reopened = NotepadStore(store: reopenedStore)
        let reloadedState = reopened.loadState()

        #expect(reloadedState.notes.map(\.id) == [first.id, second.id])
        #expect(reloadedState.notes.first?.content == "# First Edited\nUpdated body")
        #expect(reloadedState.lastSelectedNoteID == first.id)
        #expect(reloadedState.windowFrame == frame)

        // Explicit selection update persists.
        let opened = Self.date(offsetSeconds: 60)
        try reopened.setLastSelectedNoteID(second.id, openedAt: opened)
        let afterOpen = NotepadStore(store: try LocalStore(root: root)).loadState()
        #expect(afterOpen.lastSelectedNoteID == second.id)
        #expect(afterOpen.notes.last?.lastOpenedAt == opened)
        #expect(afterOpen.notes.last?.updatedAt == second.updatedAt)
    }

    @Test
    func pinningSurvivesReloadAndSearchWithoutChangingSelectionOrEditTime() throws {
        let (root, _, notepad) = try Self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try notepad.createNote(content: "Note A", now: Self.date(offsetSeconds: 10))
        let second = try notepad.createNote(content: "Note B", now: Self.date(offsetSeconds: 20))
        try notepad.setPinned(true, id: first.id)
        let reopened = NotepadStore(store: try LocalStore(root: root))
        let state = reopened.loadState()
        #expect(state.notes.first?.isPinned == true)
        #expect(state.notes.first?.updatedAt == first.updatedAt)
        #expect(state.lastSelectedNoteID == second.id)
        #expect(NotepadStore.search("note", in: state.notes).map(\.id) == [first.id, second.id])
        try reopened.setPinned(false, id: first.id)
        #expect(reopened.notes() == [second, first])
    }

    @Test
    func sortsNotesByUpdatedAtDescThenCreatedAtDesc() throws {
        let (root, _, notepad) = try Self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let n1 = NoteItem(id: "n1", content: "One", createdAt: Self.date(offsetSeconds: 10), updatedAt: Self.date(offsetSeconds: 50))
        let n2 = NoteItem(id: "n2", content: "Two", createdAt: Self.date(offsetSeconds: 20), updatedAt: Self.date(offsetSeconds: 50))
        let n3 = NoteItem(id: "n3", content: "Three", createdAt: Self.date(offsetSeconds: 5), updatedAt: Self.date(offsetSeconds: 100))

        try notepad.saveState(NotepadState(notes: [n1, n2, n3], lastSelectedNoteID: nil, windowFrame: nil))
        #expect(notepad.notes().map(\.id) == ["n3", "n2", "n1"])
    }

    @Test
    func decodesBackwardCompatibleNotepadStateWithMissingKeys() throws {
        let emptyJSON = Data("{}".utf8)
        let emptyState = try JSONDecoder().decode(NotepadState.self, from: emptyJSON)
        #expect(emptyState.notes.isEmpty)
        #expect(emptyState.lastSelectedNoteID == nil)
        #expect(emptyState.windowFrame == nil)

        let partialJSON = Data(#"{"lastSelectedNoteID":"abc"}"#.utf8)
        let partialState = try JSONDecoder().decode(NotepadState.self, from: partialJSON)
        #expect(partialState.notes.isEmpty)
        #expect(partialState.lastSelectedNoteID == "abc")
        #expect(partialState.windowFrame == nil)
    }

    // MARK: - Delete Selection & Clear All

    @Test
    func deleteSelectsNextThenPreviousThenNilAndUpdatesLastSelected() throws {
        let (root, _, notepad) = try Self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }

        // Sorted order will be: d (40), c (30), b (20), a (10)
        let a = try notepad.createNote(content: "A", now: Self.date(offsetSeconds: 10))
        let b = try notepad.createNote(content: "B", now: Self.date(offsetSeconds: 20))
        let c = try notepad.createNote(content: "C", now: Self.date(offsetSeconds: 30))
        let d = try notepad.createNote(content: "D", now: Self.date(offsetSeconds: 40))

        // Delete first (d) -> selects next (c).
        let afterFirst = try notepad.deleteNote(id: d.id)
        #expect(afterFirst.remaining.map(\.id) == [c.id, b.id, a.id])
        #expect(afterFirst.nextSelectedID == c.id)
        #expect(notepad.loadState().lastSelectedNoteID == c.id)

        // Delete middle selected note (b) -> selects next (a).
        try notepad.setLastSelectedNoteID(b.id)
        let afterMiddle = try notepad.deleteNote(id: b.id)
        #expect(afterMiddle.remaining.map(\.id) == [c.id, a.id])
        #expect(afterMiddle.nextSelectedID == a.id)
        #expect(notepad.loadState().lastSelectedNoteID == a.id)

        // Delete last selected note (a) -> selects previous (c).
        let afterLast = try notepad.deleteNote(id: a.id)
        #expect(afterLast.remaining.map(\.id) == [c.id])
        #expect(afterLast.nextSelectedID == c.id)
        #expect(notepad.loadState().lastSelectedNoteID == c.id)

        // Delete unknown id -> leaves state unchanged.
        let afterMissing = try notepad.deleteNote(id: "unknown")
        #expect(afterMissing.remaining.map(\.id) == [c.id])
        #expect(afterMissing.nextSelectedID == c.id)

        // Delete only remaining (c) -> nil.
        let afterOnly = try notepad.deleteNote(id: c.id)
        #expect(afterOnly.remaining.isEmpty)
        #expect(afterOnly.nextSelectedID == nil)
        #expect(notepad.loadState().lastSelectedNoteID == nil)
    }

    @Test
    func deleteNonSelectedNotePreservesLastSelectedNoteID() throws {
        let (root, _, notepad) = try Self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let a = try notepad.createNote(content: "A", now: Self.date(offsetSeconds: 10))
        let b = try notepad.createNote(content: "B", now: Self.date(offsetSeconds: 20))
        let c = try notepad.createNote(content: "C", now: Self.date(offsetSeconds: 30))

        // Select c, delete non-selected b -> lastSelectedNoteID stays c.
        try notepad.setLastSelectedNoteID(c.id)
        let afterDeleteB = try notepad.deleteNote(id: b.id)
        #expect(afterDeleteB.remaining.map(\.id) == [c.id, a.id])
        #expect(afterDeleteB.nextSelectedID == c.id)
        #expect(notepad.loadState().lastSelectedNoteID == c.id)

        // Reload from disk to confirm persistence.
        let reloaded = NotepadStore(store: try LocalStore(root: root)).loadState()
        #expect(reloaded.lastSelectedNoteID == c.id)
        #expect(reloaded.notes.map(\.id) == [c.id, a.id])
    }

    @Test
    func clearAllNotesClearsNotesAndSelectionWhilePreservingWindowFrame() throws {
        let (root, _, notepad) = try Self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let frame = NotepadWindowRect(x: 240, y: 160, width: 480, height: 540)
        try notepad.setWindowFrame(frame)
        _ = try notepad.createNote(content: "Note 1", now: Self.date(offsetSeconds: 10))
        _ = try notepad.createNote(content: "Note 2", now: Self.date(offsetSeconds: 20))

        try notepad.clearAllNotes()

        let reloaded = NotepadStore(store: try LocalStore(root: root)).loadState()
        #expect(reloaded.notes.isEmpty)
        #expect(reloaded.lastSelectedNoteID == nil)
        #expect(reloaded.windowFrame == frame)
    }

    // MARK: - Search

    @Test
    func searchesCaseInsensitivelyAcrossTitleAndContentInChineseAndEnglish() {
        let n1 = NoteItem(
            id: "1",
            content: "# Architecture Plan\nReview SQLite persistence",
            createdAt: Self.date(offsetSeconds: 10),
            updatedAt: Self.date(offsetSeconds: 10)
        )
        let n2 = NoteItem(
            id: "2",
            content: "- [ ] 周会纪要\n讨论记事本 Markdown 快捷键",
            createdAt: Self.date(offsetSeconds: 20),
            updatedAt: Self.date(offsetSeconds: 30)
        )
        let n3 = NoteItem(
            id: "3",
            content: "Shopping list\nMilk and coffee",
            createdAt: Self.date(offsetSeconds: 15),
            updatedAt: Self.date(offsetSeconds: 20)
        )
        let notes = [n1, n2, n3]

        // Empty / whitespace query returns all sorted by updatedAt desc.
        #expect(NotepadStore.search("", in: notes).map(\.id) == ["2", "3", "1"])
        #expect(NotepadStore.search("   \n\t ", in: notes).map(\.id) == ["2", "3", "1"])

        // Case-insensitive English title & body matches.
        #expect(NotepadStore.search("architecture", in: notes).map(\.id) == ["1"])
        #expect(NotepadStore.search("SQLITE", in: notes).map(\.id) == ["1"])
        #expect(NotepadStore.search("markdown", in: notes).map(\.id) == ["2"])

        // Chinese title & body matches.
        #expect(NotepadStore.search("周会", in: notes).map(\.id) == ["2"])
        #expect(NotepadStore.search("快捷键", in: notes).map(\.id) == ["2"])

        // No match.
        #expect(NotepadStore.search("nonexistent-token", in: notes).isEmpty)
    }

    // MARK: - Derived Title & Excerpt

    @Test
    func derivesTitleByStrippingLeadingMarkdownBlockMarkers() {
        #expect(NoteItem(content: "# Heading One").derivedTitle == "Heading One")
        #expect(NoteItem(content: "###### Heading Six").derivedTitle == "Heading Six")
        #expect(NoteItem(content: "####### Not A Heading").derivedTitle == "####### Not A Heading")
        #expect(NoteItem(content: "#hashtag stays").derivedTitle == "#hashtag stays")
        #expect(NoteItem(content: "- Bullet dash").derivedTitle == "Bullet dash")
        #expect(NoteItem(content: "* Bullet star").derivedTitle == "Bullet star")
        #expect(NoteItem(content: "+ Bullet plus").derivedTitle == "Bullet plus")
        #expect(NoteItem(content: "1. First ordered").derivedTitle == "First ordered")
        #expect(NoteItem(content: "23) Paren ordered").derivedTitle == "Paren ordered")
        #expect(NoteItem(content: "2026.12 Release").derivedTitle == "2026.12 Release")
        #expect(NoteItem(content: "- [ ] Pending task").derivedTitle == "Pending task")
        #expect(NoteItem(content: "- [x] Done lower").derivedTitle == "Done lower")
        #expect(NoteItem(content: "- [X] Done upper").derivedTitle == "Done upper")
        #expect(NoteItem(content: "* [ ] Star task").derivedTitle == "Star task")
        #expect(NoteItem(content: "> Quoted title").derivedTitle == "Quoted title")
        #expect(NoteItem(content: "> > Nested quote").derivedTitle == "Nested quote")
        #expect(NoteItem(content: "> # - [x] Combined markers").derivedTitle == "Combined markers")
        #expect(NoteItem(content: "\n\n   \t\n   ## Leading Blanks  \nSecond").derivedTitle == "Leading Blanks")

        // Whitespace-only or marker-only notes return nil.
        #expect(NoteItem(content: "").derivedTitle == nil)
        #expect(NoteItem(content: "   \n\t\n  ").derivedTitle == nil)
        #expect(NoteItem(content: "#   ").derivedTitle == nil)
        #expect(NoteItem(content: "- [ ]   ").derivedTitle == nil)
        #expect(NoteItem(content: "> >  ").derivedTitle == nil)
    }

    @Test
    func derivesConciseSingleLineExcerpt() {
        let multi = NoteItem(content: "# 会议记录\n\n- 确认发布时间\n> 同步设计稿   和   测试用例")
        #expect(multi.derivedTitle == "会议记录")
        #expect(multi.derivedExcerpt == "确认发布时间 同步设计稿 和 测试用例")

        let single = NoteItem(content: "## Quick reminder")
        #expect(single.derivedTitle == "Quick reminder")
        #expect(single.derivedExcerpt == "Quick reminder")

        let empty = NoteItem(content: "  \n  ")
        #expect(empty.derivedExcerpt == "")

        let longBody = String(repeating: "a", count: 220)
        let longNote = NoteItem(content: "Title\n\(longBody)")
        #expect(longNote.derivedExcerpt.count == 161)
        #expect(longNote.derivedExcerpt.hasSuffix("…"))
    }

    // MARK: - Window Placement

    @Test
    func resolvesWindowFrameAcrossSingleMultiAndDisconnectedDisplays() {
        let primary = NotepadWindowRect(x: 0, y: 0, width: 1440, height: 900)
        let external = NotepadWindowRect(x: 1440, y: 0, width: 1920, height: 1080)

        // 1. No saved frame -> centered defaultSize on active screen.
        let defaultPlaced = NotepadWindowPlacement.resolvedFrame(
            saved: nil,
            visibleScreens: [primary, external],
            activeScreen: external
        )
        #expect(defaultPlaced == NotepadWindowRect(x: 1440 + (1920 - 460) / 2.0, y: (1080 - 520) / 2.0, width: 460, height: 520))

        // 2. Valid saved frame inside primary -> preserved unchanged.
        let validSaved = NotepadWindowRect(x: 100, y: 120, width: 480, height: 540)
        let preserved = NotepadWindowPlacement.resolvedFrame(
            saved: validSaved,
            visibleScreens: [primary],
            activeScreen: primary
        )
        #expect(preserved == validSaved)

        // 3. Partially off-screen -> clamped fully inside intersecting screen.
        let partiallyOff = NotepadWindowRect(x: 1200, y: -60, width: 460, height: 520)
        let clamped = NotepadWindowPlacement.resolvedFrame(
            saved: partiallyOff,
            visibleScreens: [primary],
            activeScreen: primary
        )
        #expect(clamped == NotepadWindowRect(x: 1440 - 460, y: 0, width: 460, height: 520))
        #expect(clamped.minX >= primary.minX && clamped.maxX <= primary.maxX)
        #expect(clamped.minY >= primary.minY && clamped.maxY <= primary.maxY)

        // 4. Completely off-screen (external monitor disconnected) -> relocated cleanly onto active screen.
        let externalSaved = NotepadWindowRect(x: 2000, y: 200, width: 500, height: 600)
        let relocated = NotepadWindowPlacement.resolvedFrame(
            saved: externalSaved,
            visibleScreens: [primary],
            activeScreen: primary
        )
        #expect(relocated.width == 500)
        #expect(relocated.height == 600)
        #expect(relocated.minX >= primary.minX && relocated.maxX <= primary.maxX)
        #expect(relocated.minY >= primary.minY && relocated.maxY <= primary.maxY)

        // 5. Screen smaller than saved size -> shrunk to screen bounds and clamped inside.
        let smallScreen = NotepadWindowRect(x: 0, y: 0, width: 400, height: 350)
        let oversized = NotepadWindowRect(x: 100, y: 100, width: 700, height: 600)
        let shrunk = NotepadWindowPlacement.resolvedFrame(
            saved: oversized,
            visibleScreens: [smallScreen],
            activeScreen: smallScreen
        )
        #expect(shrunk == NotepadWindowRect(x: 0, y: 0, width: 400, height: 350))

        // 6. Saved smaller than minimumSize -> expanded to minimumSize.
        let tiny = NotepadWindowRect(x: 1300, y: 800, width: 100, height: 100)
        let expanded = NotepadWindowPlacement.resolvedFrame(
            saved: tiny,
            visibleScreens: [primary],
            activeScreen: primary
        )
        #expect(expanded.width == 340)
        #expect(expanded.height == 320)
        #expect(expanded.maxX <= primary.maxX && expanded.maxY <= primary.maxY)
    }

    // MARK: - Markdown Formatter

    @Test
    func formatsInlineStylesWithWrapToggleAndEmptySelection() {
        // Bold: wrap, unwrap surrounding, unwrap inside selection, empty selection insert & toggle off.
        let boldWrapped = NotepadMarkdownFormatter.apply(.bold, to: "hello world", selectedRange: NSRange(location: 6, length: 5))
        #expect(boldWrapped == NotepadMarkdownEdit(text: "hello **world**", selectedRange: NSRange(location: 8, length: 5)))

        let boldUnwrappedSurrounding = NotepadMarkdownFormatter.apply(.bold, to: boldWrapped.text, selectedRange: boldWrapped.selectedRange)
        #expect(boldUnwrappedSurrounding == NotepadMarkdownEdit(text: "hello world", selectedRange: NSRange(location: 6, length: 5)))

        let boldUnwrappedInside = NotepadMarkdownFormatter.apply(.bold, to: "hello **world**", selectedRange: NSRange(location: 6, length: 9))
        #expect(boldUnwrappedInside == NotepadMarkdownEdit(text: "hello world", selectedRange: NSRange(location: 6, length: 5)))

        let boldEmpty = NotepadMarkdownFormatter.apply(.bold, to: "hi ", selectedRange: NSRange(location: 3, length: 0))
        #expect(boldEmpty == NotepadMarkdownEdit(text: "hi ****", selectedRange: NSRange(location: 5, length: 0)))
        let boldEmptyToggleOff = NotepadMarkdownFormatter.apply(.bold, to: boldEmpty.text, selectedRange: boldEmpty.selectedRange)
        #expect(boldEmptyToggleOff == NotepadMarkdownEdit(text: "hi ", selectedRange: NSRange(location: 3, length: 0)))

        // Italic: wrap, toggle off, compose cleanly with bold (**text** <-> ***text***).
        let italicWrapped = NotepadMarkdownFormatter.apply(.italic, to: "hello", selectedRange: NSRange(location: 0, length: 5))
        #expect(italicWrapped == NotepadMarkdownEdit(text: "*hello*", selectedRange: NSRange(location: 1, length: 5)))
        let italicUnwrapped = NotepadMarkdownFormatter.apply(.italic, to: italicWrapped.text, selectedRange: italicWrapped.selectedRange)
        #expect(italicUnwrapped == NotepadMarkdownEdit(text: "hello", selectedRange: NSRange(location: 0, length: 5)))
        let italicEmpty = NotepadMarkdownFormatter.apply(.italic, to: "", selectedRange: NSRange(location: 0, length: 0))
        #expect(italicEmpty == NotepadMarkdownEdit(text: "**", selectedRange: NSRange(location: 1, length: 0)))

        let boldThenItalic = NotepadMarkdownFormatter.apply(.italic, to: "**hello**", selectedRange: NSRange(location: 2, length: 5))
        #expect(boldThenItalic == NotepadMarkdownEdit(text: "***hello***", selectedRange: NSRange(location: 3, length: 5)))
        let italicOffFromBoldItalic = NotepadMarkdownFormatter.apply(.italic, to: boldThenItalic.text, selectedRange: boldThenItalic.selectedRange)
        #expect(italicOffFromBoldItalic == NotepadMarkdownEdit(text: "**hello**", selectedRange: NSRange(location: 2, length: 5)))
        let boldOffFromBoldItalic = NotepadMarkdownFormatter.apply(.bold, to: "***hello***", selectedRange: NSRange(location: 3, length: 5))
        #expect(boldOffFromBoldItalic == NotepadMarkdownEdit(text: "*hello*", selectedRange: NSRange(location: 1, length: 5)))

        // Strikethrough.
        let strikeWrapped = NotepadMarkdownFormatter.apply(.strikethrough, to: "old", selectedRange: NSRange(location: 0, length: 3))
        #expect(strikeWrapped == NotepadMarkdownEdit(text: "~~old~~", selectedRange: NSRange(location: 2, length: 3)))
        let strikeUnwrapped = NotepadMarkdownFormatter.apply(.strikethrough, to: strikeWrapped.text, selectedRange: strikeWrapped.selectedRange)
        #expect(strikeUnwrapped == NotepadMarkdownEdit(text: "old", selectedRange: NSRange(location: 0, length: 3)))
        let strikeEmpty = NotepadMarkdownFormatter.apply(.strikethrough, to: "", selectedRange: NSRange(location: 0, length: 0))
        #expect(strikeEmpty == NotepadMarkdownEdit(text: "~~~~", selectedRange: NSRange(location: 2, length: 0)))

        // Inline code.
        let codeWrapped = NotepadMarkdownFormatter.apply(.inlineCode, to: "foo()", selectedRange: NSRange(location: 0, length: 5))
        #expect(codeWrapped == NotepadMarkdownEdit(text: "`foo()`", selectedRange: NSRange(location: 1, length: 5)))
        let codeUnwrapped = NotepadMarkdownFormatter.apply(.inlineCode, to: codeWrapped.text, selectedRange: codeWrapped.selectedRange)
        #expect(codeUnwrapped == NotepadMarkdownEdit(text: "foo()", selectedRange: NSRange(location: 0, length: 5)))
        let codeEmpty = NotepadMarkdownFormatter.apply(.inlineCode, to: "", selectedRange: NSRange(location: 0, length: 0))
        #expect(codeEmpty == NotepadMarkdownEdit(text: "``", selectedRange: NSRange(location: 1, length: 0)))
    }

    @Test
    func formatsCodeBlockForSelectionAndEmptyCaret() {
        // Standalone line selection.
        let wrapped = NotepadMarkdownFormatter.apply(.codeBlock, to: "let x = 1", selectedRange: NSRange(location: 0, length: 9))
        #expect(wrapped == NotepadMarkdownEdit(text: "```\nlet x = 1\n```", selectedRange: NSRange(location: 4, length: 9)))

        // Toggle off surrounding fence.
        let unwrapped = NotepadMarkdownFormatter.apply(.codeBlock, to: wrapped.text, selectedRange: wrapped.selectedRange)
        #expect(unwrapped == NotepadMarkdownEdit(text: "let x = 1", selectedRange: NSRange(location: 0, length: 9)))

        // Mid-line selection gets its own lines.
        let midLine = NotepadMarkdownFormatter.apply(.codeBlock, to: "before code after", selectedRange: NSRange(location: 7, length: 4))
        #expect(midLine == NotepadMarkdownEdit(text: "before \n```\ncode\n```\n after", selectedRange: NSRange(location: 12, length: 4)))

        // Empty selection inserts empty fenced block with caret on inner line.
        let empty = NotepadMarkdownFormatter.apply(.codeBlock, to: "", selectedRange: NSRange(location: 0, length: 0))
        #expect(empty == NotepadMarkdownEdit(text: "```\n\n```", selectedRange: NSRange(location: 4, length: 0)))

        let endOfLine = NotepadMarkdownFormatter.apply(.codeBlock, to: "intro", selectedRange: NSRange(location: 5, length: 0))
        #expect(endOfLine == NotepadMarkdownEdit(text: "intro\n```\n\n```", selectedRange: NSRange(location: 10, length: 0)))
    }

    @Test
    func formatsHeadingsAndCyclesGenericHeading() {
        // Specific heading levels & toggle off & switching.
        let h1 = NotepadMarkdownFormatter.apply(.heading1, to: "Title", selectedRange: NSRange(location: 5, length: 0))
        #expect(h1 == NotepadMarkdownEdit(text: "# Title", selectedRange: NSRange(location: 7, length: 0)))

        let h2 = NotepadMarkdownFormatter.apply(.heading2, to: h1.text, selectedRange: h1.selectedRange)
        #expect(h2 == NotepadMarkdownEdit(text: "## Title", selectedRange: NSRange(location: 8, length: 0)))

        let h3 = NotepadMarkdownFormatter.apply(.heading3, to: h2.text, selectedRange: h2.selectedRange)
        #expect(h3 == NotepadMarkdownEdit(text: "### Title", selectedRange: NSRange(location: 9, length: 0)))

        let h3Off = NotepadMarkdownFormatter.apply(.heading3, to: h3.text, selectedRange: h3.selectedRange)
        #expect(h3Off == NotepadMarkdownEdit(text: "Title", selectedRange: NSRange(location: 5, length: 0)))

        // Generic `.heading` cycles # -> ## -> ### -> off.
        let c1 = NotepadMarkdownFormatter.apply(.heading, to: "Note", selectedRange: NSRange(location: 4, length: 0))
        #expect(c1 == NotepadMarkdownEdit(text: "# Note", selectedRange: NSRange(location: 6, length: 0)))
        let c2 = NotepadMarkdownFormatter.apply(.heading, to: c1.text, selectedRange: c1.selectedRange)
        #expect(c2 == NotepadMarkdownEdit(text: "## Note", selectedRange: NSRange(location: 7, length: 0)))
        let c3 = NotepadMarkdownFormatter.apply(.heading, to: c2.text, selectedRange: c2.selectedRange)
        #expect(c3 == NotepadMarkdownEdit(text: "### Note", selectedRange: NSRange(location: 8, length: 0)))
        let c4 = NotepadMarkdownFormatter.apply(.heading, to: c3.text, selectedRange: c3.selectedRange)
        #expect(c4 == NotepadMarkdownEdit(text: "Note", selectedRange: NSRange(location: 4, length: 0)))
    }

    @Test
    func formatsUnorderedOrderedAndTaskListsIncludingMultilineSelection() {
        let source = "alpha\nbeta\ngamma"
        let fullRange = NSRange(location: 0, length: (source as NSString).length)

        // Unordered list on multiline selection + toggle off.
        let bulleted = NotepadMarkdownFormatter.apply(.unorderedList, to: source, selectedRange: fullRange)
        #expect(bulleted.text == "- alpha\n- beta\n- gamma")
        let unBulleted = NotepadMarkdownFormatter.apply(.unorderedList, to: bulleted.text, selectedRange: bulleted.selectedRange)
        #expect(unBulleted.text == source)

        // Switch directly from unordered list to sequential ordered list.
        let ordered = NotepadMarkdownFormatter.apply(.orderedList, to: bulleted.text, selectedRange: bulleted.selectedRange)
        #expect(ordered.text == "1. alpha\n2. beta\n3. gamma")
        let unOrdered = NotepadMarkdownFormatter.apply(.orderedList, to: ordered.text, selectedRange: ordered.selectedRange)
        #expect(unOrdered.text == source)

        // Switch directly from ordered list to task list, then toggle off.
        let tasks = NotepadMarkdownFormatter.apply(.taskList, to: ordered.text, selectedRange: ordered.selectedRange)
        #expect(tasks.text == "- [ ] alpha\n- [ ] beta\n- [ ] gamma")
        let unTasks = NotepadMarkdownFormatter.apply(.taskList, to: tasks.text, selectedRange: tasks.selectedRange)
        #expect(unTasks.text == source)

        // Empty line caret lands right after prefix.
        let emptyTask = NotepadMarkdownFormatter.apply(.taskList, to: "", selectedRange: NSRange(location: 0, length: 0))
        #expect(emptyTask == NotepadMarkdownEdit(text: "- [ ] ", selectedRange: NSRange(location: 6, length: 0)))
    }

    @Test
    func formatsLinksForPlainTextURLAndEmptySelection() {
        // Plain text selection -> [selection](url) with `url` selected.
        let plain = NotepadMarkdownFormatter.apply(.link, to: "Check Asky now", selectedRange: NSRange(location: 6, length: 4))
        #expect(plain == NotepadMarkdownEdit(text: "Check [Asky](url) now", selectedRange: NSRange(location: 13, length: 3)))
        #expect((plain.text as NSString).substring(with: plain.selectedRange) == "url")

        // HTTPS URL selection -> [title](url) with `title` selected.
        let urlText = "Visit https://example.com/docs today"
        let httpsRange = (urlText as NSString).range(of: "https://example.com/docs")
        let httpsEdit = NotepadMarkdownFormatter.apply(.link, to: urlText, selectedRange: httpsRange)
        #expect(httpsEdit.text == "Visit [title](https://example.com/docs) today")
        #expect((httpsEdit.text as NSString).substring(with: httpsEdit.selectedRange) == "title")

        // HTTP URL selection.
        let httpEdit = NotepadMarkdownFormatter.apply(.link, to: "http://localhost:8080", selectedRange: NSRange(location: 0, length: 21))
        #expect(httpEdit.text == "[title](http://localhost:8080)")
        #expect((httpEdit.text as NSString).substring(with: httpEdit.selectedRange) == "title")

        // Empty selection -> [](url) with caret inside [].
        let empty = NotepadMarkdownFormatter.apply(.link, to: "See ", selectedRange: NSRange(location: 4, length: 0))
        #expect(empty == NotepadMarkdownEdit(text: "See [](url)", selectedRange: NSRange(location: 5, length: 0)))
    }

    @Test
    func handlesChineseEmojiUTF16RangesAndOutOfBoundsSelectionSafely() {
        // "你好🚀世界": 你(1) 好(1) 🚀(2) 世(1) 界(1) => total UTF-16 length = 6.
        let text = "你好🚀世界"
        let emojiWordRange = NSRange(location: 2, length: 4) // "🚀世界"
        #expect((text as NSString).substring(with: emojiWordRange) == "🚀世界")

        let bold = NotepadMarkdownFormatter.apply(.bold, to: text, selectedRange: emojiWordRange)
        #expect(bold.text == "你好**🚀世界**")
        #expect((bold.text as NSString).substring(with: bold.selectedRange) == "🚀世界")

        let unbold = NotepadMarkdownFormatter.apply(.bold, to: bold.text, selectedRange: bold.selectedRange)
        #expect(unbold.text == text)
        #expect(unbold.selectedRange == emojiWordRange)

        let linked = NotepadMarkdownFormatter.apply(.link, to: text, selectedRange: emojiWordRange)
        #expect(linked.text == "你好[🚀世界](url)")
        #expect((linked.text as NSString).substring(with: linked.selectedRange) == "url")

        let heading = NotepadMarkdownFormatter.apply(.heading1, to: text, selectedRange: NSRange(location: 4, length: 0))
        #expect(heading.text == "# 你好🚀世界")
        #expect(heading.selectedRange == NSRange(location: 6, length: 0))

        // Out-of-bounds and NSNotFound ranges clamp cleanly without crashing.
        for action in NotepadMarkdownAction.allCases {
            let overflow = NotepadMarkdownFormatter.apply(action, to: text, selectedRange: NSRange(location: 999, length: 50))
            #expect(NSMaxRange(overflow.selectedRange) <= (overflow.text as NSString).length)

            let notFound = NotepadMarkdownFormatter.apply(action, to: text, selectedRange: NSRange(location: NSNotFound, length: 0))
            #expect(NSMaxRange(notFound.selectedRange) <= (notFound.text as NSString).length)
        }
    }

    @Test
    func unwrapsHalfSelectedHiddenInlineDelimitersInsteadOfDoubling() {
        // Selecting "**hello" inside "**hello**" must unwrap cleanly rather than producing "****hello**".
        let boldLeading = NotepadMarkdownFormatter.apply(.bold, to: "**hello**", selectedRange: NSRange(location: 0, length: 7))
        #expect(boldLeading == NotepadMarkdownEdit(text: "hello", selectedRange: NSRange(location: 0, length: 5)))

        // Selecting "hello**" inside "**hello**" must also unwrap cleanly.
        let boldTrailing = NotepadMarkdownFormatter.apply(.bold, to: "**hello**", selectedRange: NSRange(location: 2, length: 7))
        #expect(boldTrailing == NotepadMarkdownEdit(text: "hello", selectedRange: NSRange(location: 0, length: 5)))

        let strikeLeading = NotepadMarkdownFormatter.apply(.strikethrough, to: "a ~~mid~~ b", selectedRange: NSRange(location: 2, length: 5))
        #expect(strikeLeading == NotepadMarkdownEdit(text: "a mid b", selectedRange: NSRange(location: 2, length: 3)))

        let codeTrailing = NotepadMarkdownFormatter.apply(.inlineCode, to: "`foo`", selectedRange: NSRange(location: 1, length: 4))
        #expect(codeTrailing == NotepadMarkdownEdit(text: "foo", selectedRange: NSRange(location: 0, length: 3)))
    }

    @Test
    func corruptLegacyNotepadV1BacksUpWithoutHidingOrDeadlockingExistingNotes() throws {
        let (root, store, notepad) = try Self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let existing = try notepad.createNote(content: "# Existing Note\nPreserved body", now: Self.date(offsetSeconds: 10))
        store.setSetting(NotepadStore.storageKey, "{corrupt")

        let loaded = notepad.loadState()
        #expect(loaded.notes.map(\.id) == [existing.id])
        #expect(loaded.notes.first?.content == existing.content)
        #expect(store.setting(NotepadStore.storageKey) == nil)

        let backupRows = try store.db.query("SELECT key, value FROM settings WHERE key LIKE 'notepad.v1.corrupt.%'")
        #expect(backupRows.count == 1)
        #expect(backupRows.first?.string("value") == "{corrupt")

        // All subsequent mutations must succeed without deadlock.
        let created = try notepad.createNote(content: "Second note", now: Self.date(offsetSeconds: 20))
        let updated = try notepad.updateNote(id: created.id, content: "Second note updated", now: Self.date(offsetSeconds: 30))
        #expect(updated?.content == "Second note updated")
        let deleted = try notepad.deleteNote(id: created.id)
        #expect(deleted.remaining.map(\.id) == [existing.id])
        try notepad.clearAllNotes()
        #expect(notepad.notes().isEmpty)
    }

    @Test
    func fastSingleDeleteAndBulkSearchStayResponsiveAndAccurate() throws {
        let (root, _, notepad) = try Self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let filler = String(repeating: "这是一段用于压测检索和删除性能的常规中文与英文 mixed note body 1234567890。\n", count: 220)
        var bulkNotes: [NoteItem] = []
        bulkNotes.reserveCapacity(500)
        for i in 0..<500 {
            let extra = (i == 250) ? "\n特别命中关键词：会议纪要 🚀 AlphaBeta" : ""
            let ts = Self.date(offsetSeconds: TimeInterval(i))
            bulkNotes.append(NoteItem(id: "note-\(i)", content: "# Note \(i)\n\(filler)\(extra)", createdAt: ts, updatedAt: ts))
        }
        try notepad.saveState(NotepadState(notes: bulkNotes, lastSelectedNoteID: "note-499"))

        // Lightweight removeNote(id:) must avoid loading note bodies and complete well under 50ms.
        let delStart = ContinuousClock.now
        let nextSelected = try notepad.removeNote(id: "note-499")
        let delElapsed = delStart.duration(to: .now)
        #expect(nextSelected == "note-498")
        #expect(delElapsed < .milliseconds(50))

        // In-memory search on ~500 x 16KB corpus (~8MB) and isolated SQLite search must match identically.
        let sorted = NotepadStore.sortedNotes(bulkNotes.filter { $0.id != "note-499" })
        let searchStart = ContinuousClock.now
        let cjkHits = NotepadStore.search("会议", in: sorted)
        let asciiHits = NotepadStore.search("alphabeta", in: sorted)
        let emojiHits = NotepadStore.search("🚀", in: sorted)
        let searchElapsed = searchStart.duration(to: .now)

        #expect(searchElapsed < .milliseconds(250))
        #expect(cjkHits.map(\.id) == ["note-250"])
        #expect(asciiHits.map(\.id) == ["note-250"])
        #expect(emojiHits.map(\.id) == ["note-250"])
        #expect(notepad.searchNotes("会议").map(\.id) == ["note-250"])
        #expect(notepad.searchNotes("AlphaBeta").map(\.id) == ["note-250"])
    }

    @Test
    func formatterNeverSplitsEmojiSurrogatePairsAcrossAllActions() {
        func containsLoneSurrogate(_ text: String) -> Bool {
            let ns = text as NSString
            var i = 0
            while i < ns.length {
                let u = ns.character(at: i)
                if u >= 0xD800 && u <= 0xDBFF {
                    guard i + 1 < ns.length else { return true }
                    let next = ns.character(at: i + 1)
                    guard next >= 0xDC00 && next <= 0xDFFF else { return true }
                    i += 2
                    continue
                }
                if u >= 0xDC00 && u <= 0xDFFF {
                    return true
                }
                i += 1
            }
            return false
        }

        let source = "🚀hello" // 🚀 occupies UTF-16 [0, 2); location 1 is inside the surrogate pair.
        for action in NotepadMarkdownAction.allCases {
            for badRange in [NSRange(location: 1, length: 0), NSRange(location: 1, length: 2)] {
                let edit = NotepadMarkdownFormatter.apply(action, to: source, selectedRange: badRange)
                #expect(!containsLoneSurrogate(edit.text), "Lone surrogate produced by \(action) for range \(badRange)")
                #expect(NSMaxRange(edit.selectedRange) <= (edit.text as NSString).length)
            }
        }
    }

    @Test
    func repeatedLinesKeepExactSearchAndOriginalBody() throws {
        let (root, _, notes) = try Self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let repeated = String(repeating: "Alpha 中文\nBeta line\n", count: 6000)
        let note = try notes.createNote(content: repeated)
        _ = try notes.createNote(content: "Beta line\nAlpha 中文\nTail marker")
        let edited = repeated + "Alpha 中文\nTail marker"
        _ = try notes.updateNote(id: note.id, content: edited)
        let all = notes.notes()
        #expect(notes.note(id: note.id)?.content == edited)
        for query in ["Alpha 中文", "Beta line\nAlpha", "中文\nTail", "Tail marker", "Beta line\nTail"] {
            #expect(notes.searchNotes(query).map(\.id) == NotepadStore.search(query, in: all).map(\.id))
        }
    }

    @Test
    func searchNotesMatchesInMemoryRecallForUnicodeCaseFoldingAndDerivedTitles() throws {
        let (root, _, notepad) = try Self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let n1 = try notepad.createNote(content: "# äpfel kuchen\nBody 1", now: Self.date(offsetSeconds: 10))
        let n2 = try notepad.createNote(content: "> ## Äpfel Strudel\nBody 2", now: Self.date(offsetSeconds: 20))
        let n3 = try notepad.createNote(content: "- [x] CAFÉ Menu\nBody 3", now: Self.date(offsetSeconds: 30))
        let n4 = try notepad.createNote(content: "1. café notes\nBody 4", now: Self.date(offsetSeconds: 40))

        let all = notepad.notes()
        for query in ["äpfel", "Äpfel", "café", "CAFÉ", "Strudel"] {
            let expected = NotepadStore.search(query, in: all).map(\.id)
            let actual = notepad.searchNotes(query).map(\.id)
            #expect(actual == expected, "Recall mismatch for query '\(query)'")
        }
        #expect(notepad.searchNotes("äpfel").map(\.id) == [n2.id, n1.id])
        #expect(notepad.searchNotes("café").map(\.id) == [n4.id, n3.id])
    }
}

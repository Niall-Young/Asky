import Contracts
import Foundation
import LocalStore
import Memory
import Testing
import ToolService
@testable import Adapters

@Suite("AlmaAdaptersEnhancements")
struct AlmaAdaptersEnhancementTests {
    private func makeStore() throws -> (LocalStore, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "alma-adapters-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (try LocalStore(inMemoryWithRoot: root), root)
    }

    // MARK: - 1. Background Application Menu Tools & Forbidden Target Guard

    @Test func nativeToolsRegistersBackgroundMenuToolsWithExpectedPolicies() {
        let native = NativeTools(notesFolders: { [] })
        let defs = Dictionary(uniqueKeysWithValues: native.adapters(memory: nil).map { ($0.definition.name, $0.definition) })

        let search = defs["app_menu_search"]
        #expect(search?.effect == .read)
        #expect(search?.confirmation == .never)

        let click = defs["app_menu_click"]
        #expect(click?.effect == .write)
        #expect(click?.confirmation == .always)
    }

    @Test func appMenuToolsBlockForbiddenTargetsBeforeAccessibility() async {
        let searchTool = ApplicationMenuSearchTool()
        let clickTool = ApplicationMenuClickTool()

        for bundle in ["com.apple.systempreferences", "com.apple.Passwords", "com.1password.1password", "com.apple.tccd"] {
            do {
                _ = try await searchTool.execute(["bundleID": .string(bundle)])
                Issue.record("Expected forbidden target error for \(bundle)")
            } catch let error as ToolError {
                #expect(error.code == .permissionDenied)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }

            do {
                _ = try await clickTool.preview(["bundleID": .string(bundle), "menuPath": "File › Quit"])
                Issue.record("Expected forbidden target error for click preview on \(bundle)")
            } catch let error as ToolError {
                #expect(error.code == .permissionDenied)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }

    @Test func applicationMenuPathMatcherHandlesFullPathAndDetectsAmbiguity() throws {
        let entries = [
            ApplicationMenuSnapshot.Entry(id: "1", title: "New Tab", path: ["File"], applicationName: "Safari"),
            ApplicationMenuSnapshot.Entry(id: "2", title: "Copy", path: ["Edit"], applicationName: "Safari"),
            ApplicationMenuSnapshot.Entry(id: "3", title: "Copy", path: ["Format"], applicationName: "Safari"),
        ]
        #expect(try ApplicationMenuPathMatcher.match("File › New Tab", in: entries).id == "1")
        #expect(try ApplicationMenuPathMatcher.match("File -> New Tab", in: entries).id == "1")
        #expect(try ApplicationMenuPathMatcher.match("Format › Copy", in: entries).id == "3")
        #expect(throws: ToolError.self) {
            _ = try ApplicationMenuPathMatcher.match("Copy", in: entries)
        }
    }

    // MARK: - 2. MemorySearchTool Bilingual Retrieval Hint

    @Test func memorySearchToolSchemaIncludesBilingualRetrievalHint() {
        let folder = MemoryFolder(root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let tool = MemorySearchTool(folder)
        let desc = tool.definition.inputSchema["properties"]?["query"]?["description"]?.stringValue ?? ""
        #expect(desc == CoreLocalization.text("memory.search.query"))
        let hint = CoreLocalization.text("memory.search.query", language: "zh-Hans")
        #expect(hint.contains("原语言") && hint.contains("英文"))
        #expect(!hint.contains("归一化"))
    }

    // MARK: - 3. Calendar Midnight Boundary Overlap & Inclusive Local Day Span

    @Test func calendarOverlapAndLocalDaySpanHandleMidnightBoundariesAccurately() throws {
        let shanghai = try #require(TimeZone(identifier: "Asia/Shanghai"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = shanghai

        func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
            cal.date(from: DateComponents(timeZone: shanghai, year: y, month: m, day: d, hour: h, minute: min))!
        }

        let rangeStart = date(2026, 5, 10, 0, 0)
        let rangeEnd = date(2026, 5, 11, 0, 0)

        // Previous day's all-day event ending exactly at 2026-05-10 00:00:00 has ZERO overlap with May 10.
        #expect(!EventKitBridge.overlaps(eventStart: date(2026, 5, 9, 0, 0), eventEnd: rangeStart, rangeStart: rangeStart, rangeEnd: rangeEnd))
        // Next day's all-day event starting exactly at 2026-05-11 00:00:00 has ZERO overlap with May 10.
        #expect(!EventKitBridge.overlaps(eventStart: rangeEnd, eventEnd: date(2026, 5, 12, 0, 0), rangeStart: rangeStart, rangeEnd: rangeEnd))
        // Spanning event ending 1 minute after midnight overlaps May 10.
        #expect(EventKitBridge.overlaps(eventStart: date(2026, 5, 9, 23, 0), eventEnd: date(2026, 5, 10, 0, 1), rangeStart: rangeStart, rangeEnd: rangeEnd))

        // Single-day all-day event ending at next day's midnight belongs to startDay only.
        let oneDay = EventKitBridge.localDaySpan(start: date(2026, 5, 10, 0, 0), end: date(2026, 5, 11, 0, 0), timeZone: shanghai)
        #expect(oneDay.startDay == "2026-05-10")
        #expect(oneDay.endDay == "2026-05-10")

        // Three-day event ending at 2026-05-13 00:00:00 covers May 10..12.
        let multiDay = EventKitBridge.localDaySpan(start: date(2026, 5, 10, 0, 0), end: date(2026, 5, 13, 0, 0), timeZone: shanghai)
        #expect(multiDay.startDay == "2026-05-10")
        #expect(multiDay.endDay == "2026-05-12")

        // Zero-duration event stays on start day.
        let instant = EventKitBridge.localDaySpan(start: date(2026, 5, 10, 9, 0), end: date(2026, 5, 10, 9, 0), timeZone: shanghai)
        #expect(instant.startDay == "2026-05-10")
        #expect(instant.endDay == "2026-05-10")
    }

    // MARK: - 4. Pre-Edit Snapshots in readback["before"] / readback["after"]

    @Test func updateAdaptersPopulateBeforeAndAfterInReadback() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let memory = MemoryFolder(root: root.appending(path: "memory"))
        try memory.add("User's favorite drink is green tea", section: "Preferences")

        let config = AskyBuiltinToolsConfig(store: store)
        let service = ToolService(
            store: store,
            policy: { PolicySnapshot(enabledSources: [.notepad, .snippets, .memory]) },
            presenter: { _ in .approved }
        )
        await service.register(NotepadCreateTool(config))
        await service.register(NotepadUpdateTool(config))
        await service.register(NotepadAppendTool(config))
        await service.register(SnippetsCreateTool(config))
        await service.register(SnippetsUpdateTool(config))
        await service.register(MemoryCorrectTool(memory))

        let origin = CallerOrigin.agent(sessionID: "diff-session")

        // 1) notepad_update + notepad_append
        let createdNote = await service.submit(ActionRequest(
            tool: "notepad_create",
            arguments: ["content": "Old note body"],
            origin: origin,
            intent: .explicitRequest
        ))
        let noteID = try #require(createdNote.output?["id"]?.stringValue)

        let updatedNote = await service.submit(ActionRequest(
            tool: "notepad_update",
            arguments: ["id": .string(noteID), "content": "New note body"],
            origin: origin,
            intent: .explicitRequest
        ))
        #expect(updatedNote.status == .completed)
        #expect(updatedNote.readback?["before"]?.stringValue == "Old note body")
        #expect(updatedNote.readback?["after"]?.stringValue == "New note body")

        let appendedNote = await service.submit(ActionRequest(
            tool: "notepad_append",
            arguments: ["id": .string(noteID), "content": "Appended line"],
            origin: origin,
            intent: .explicitRequest
        ))
        #expect(appendedNote.status == .completed)
        #expect(appendedNote.readback?["before"]?.stringValue == "New note body")
        #expect(appendedNote.readback?["after"]?.stringValue == "New note body\n\nAppended line")

        // 2) snippets_update
        let createdSnippet = await service.submit(ActionRequest(
            tool: "snippets_create",
            arguments: ["name": "Greeting", "content": "Hello old"],
            origin: origin,
            intent: .explicitRequest
        ))
        let snippetID = try #require(createdSnippet.output?["id"]?.stringValue)

        let updatedSnippet = await service.submit(ActionRequest(
            tool: "snippets_update",
            arguments: ["id": .string(snippetID), "content": "Hello new"],
            origin: origin,
            intent: .explicitRequest
        ))
        #expect(updatedSnippet.status == .completed)
        #expect(updatedSnippet.readback?["before"]?.stringValue == "Hello old")
        #expect(updatedSnippet.readback?["after"]?.stringValue == "Hello new")

        // 3) memory_correct
        let correctedMemory = await service.submit(ActionRequest(
            tool: "memory_correct",
            arguments: ["old": "User's favorite drink is green tea", "content": "User's favorite drink is oat latte"],
            origin: origin,
            intent: .explicitRequest
        ))
        #expect(correctedMemory.status == .completed)
        #expect(correctedMemory.readback?["before"]?.stringValue?.contains("green tea") == true)
        #expect(correctedMemory.readback?["after"]?.stringValue?.contains("oat latte") == true)
    }
}

import Foundation
import Testing
import CloudSync
import Contracts
import LocalStore

@Suite("CloudSync resilience tests")
struct CloudSyncResilienceTests {
    @Test("Disabled entitlement degrades silently with zero cloud calls")
    func stubEntitlementUnavailableMakesZeroCloudCalls() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("cloudsync-noent-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let store = try LocalStore(inMemoryWithRoot: base)
        let server = InMemoryCloudServer()
        let coord = CloudSyncCoordinator(
            store: store,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: false),
            transport: await server.makeTransport(deviceID: "UnentitledMac"),
            debounceNanoseconds: 20_000_000
        )

        await coord.updatePreferences(CloudSyncPreferences(isEnabled: true))
        await coord.start()
        await coord.syncNow()
        await coord.scheduleSync()
        try await Task.sleep(nanoseconds: 50_000_000)

        let status = await coord.currentStatus()
        #expect(status.availability == .entitlementUnavailable)
        #expect(status.phase == .unavailable(.entitlementUnavailable))
        #expect(await server.pushCallCount == 0)
        #expect(await server.fetchCallCount == 0)
    }

    @Test("SystemCloudSyncEntitlementChecker safely returns false in unsigned test process without CKContainer crash")
    func systemEntitlementCheckerSafeInUnsignedProcess() async throws {
        let checker = SystemCloudSyncEntitlementChecker()
        #expect(checker.checkCloudKitEntitlement(expectedContainerID: CloudSyncConstants.defaultContainerID) == false)

        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("cloudsync-sysent-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let store = try LocalStore(inMemoryWithRoot: base)
        // Intentionally uses default transport (CKSyncEngineTransport) + real SystemCloudSyncEntitlementChecker.
        let coord = CloudSyncCoordinator(
            store: store,
            entitlementChecker: checker,
            debounceNanoseconds: 20_000_000
        )

        await coord.updatePreferences(CloudSyncPreferences(isEnabled: true))
        await coord.start()
        await coord.syncNow()
        await coord.scheduleSync()

        let status = await coord.currentStatus()
        #expect(status.availability == .entitlementUnavailable)
        #expect(status.phase == .unavailable(.entitlementUnavailable))
    }

    @Test("Offline failure retains local dirty markers and converges once network recovers")
    func offlineFailureAndRecovery() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("cloudsync-offline-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let storeA = try LocalStore(root: base.appendingPathComponent("MacA", isDirectory: true))
        let storeB = try LocalStore(root: base.appendingPathComponent("MacB", isDirectory: true))
        let server = InMemoryCloudServer()

        let coordA = CloudSyncCoordinator(
            store: storeA,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "MacA"),
            debounceNanoseconds: 20_000_000
        )
        let coordB = CloudSyncCoordinator(
            store: storeB,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "MacB"),
            debounceNanoseconds: 20_000_000
        )

        let prefs = CloudSyncPreferences(isEnabled: true, syncNotepad: true, syncSnippets: false, syncMemory: false, syncSettings: false)
        await coordA.updatePreferences(prefs)
        await coordB.updatePreferences(prefs)

        // Go offline and create a note on Mac A.
        await server.setOffline(true)
        let notesA = NotepadStore(store: storeA)
        let notesB = NotepadStore(store: storeB)
        let offlineNote = try notesA.createNote(content: "# Offline Note\nMust survive outage")

        await coordA.syncNow()
        let offlineStatus = await coordA.currentStatus()
        if case .error = offlineStatus.phase {
            // expected
        } else {
            Issue.record("Expected .error phase while offline, got \(offlineStatus.phase)")
        }
        #expect(offlineStatus.lastErrorMessage != nil)
        #expect(offlineStatus.pendingUploadCount >= 1)
        #expect(notesA.note(id: offlineNote.id)?.content == "# Offline Note\nMust survive outage")
        #expect(notesB.note(id: offlineNote.id) == nil)

        // Restore connectivity; sync converges cleanly and clears dirty state.
        await server.setOffline(false)
        await coordA.syncNow()
        await coordB.syncNow()

        let recoveredStatus = await coordA.currentStatus()
        #expect(recoveredStatus.phase == .idle)
        #expect(recoveredStatus.lastErrorMessage == nil)
        #expect(recoveredStatus.pendingUploadCount == 0)
        #expect(notesB.note(id: offlineNote.id)?.content == "# Offline Note\nMust survive outage")
    }

    @Test("Debounce coalesces 10 rapid edits within 30ms into a single batch push")
    func debounceCoalescesRapidEditsIntoSinglePush() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("cloudsync-debounce-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let storeA = try LocalStore(root: base.appendingPathComponent("MacA", isDirectory: true))
        let storeB = try LocalStore(root: base.appendingPathComponent("MacB", isDirectory: true))
        let server = InMemoryCloudServer()

        let coordA = CloudSyncCoordinator(
            store: storeA,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "MacA"),
            debounceNanoseconds: 100_000_000
        )
        let coordB = CloudSyncCoordinator(
            store: storeB,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "MacB"),
            debounceNanoseconds: 100_000_000
        )

        let prefs = CloudSyncPreferences(isEnabled: true, syncNotepad: true, syncSnippets: false, syncMemory: false, syncSettings: false)
        await coordA.updatePreferences(prefs)
        await coordB.updatePreferences(prefs)
        await server.resetCounters()

        let notesA = NotepadStore(store: storeA)
        let note = try notesA.createNote(content: "# Typing\nStep 0")

        // 10 rapid modifications + scheduleSync calls within ~20ms (< 30ms), well inside the 100ms debounce window.
        for step in 1...10 {
            _ = try notesA.updateNote(id: note.id, content: "# Typing\nStep \(step)")
            await coordA.scheduleSync(domains: [.notepad])
            try await Task.sleep(nanoseconds: 2_000_000)
        }

        // Wait for the debounce window to flush.
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            let pushCount = await server.pushCallCount
            let pending = await coordA.currentStatus().pendingUploadCount
            if pushCount >= 1 && pending == 0 {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        // Wait one more debounce interval to confirm no stray duplicate push fires.
        try await Task.sleep(nanoseconds: 150_000_000)

        #expect(await server.pushCallCount == 1)

        await coordB.syncNow()
        let notesB = NotepadStore(store: storeB)
        #expect(notesB.note(id: note.id)?.content == "# Typing\nStep 10")
    }

    @Test("Disabling syncSnippets isolates snippets while notepad continues bidirectional sync")
    func perDomainToggleIsolatesSnippets() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("cloudsync-domains-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let storeA = try LocalStore(root: base.appendingPathComponent("MacA", isDirectory: true))
        let storeB = try LocalStore(root: base.appendingPathComponent("MacB", isDirectory: true))
        let storeC = try LocalStore(root: base.appendingPathComponent("MacC", isDirectory: true))
        let server = InMemoryCloudServer()

        let coordA = CloudSyncCoordinator(
            store: storeA,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "MacA"),
            debounceNanoseconds: 20_000_000
        )
        let coordB = CloudSyncCoordinator(
            store: storeB,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "MacB"),
            debounceNanoseconds: 20_000_000
        )
        let coordC = CloudSyncCoordinator(
            store: storeC,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "MacC"),
            debounceNanoseconds: 20_000_000
        )

        let notepadOnlyPrefs = CloudSyncPreferences(
            isEnabled: true,
            syncNotepad: true,
            syncSnippets: false,
            syncMemory: false,
            syncSettings: false
        )
        await coordA.updatePreferences(notepadOnlyPrefs)
        await coordB.updatePreferences(notepadOnlyPrefs)

        let notesA = NotepadStore(store: storeA)
        let notesB = NotepadStore(store: storeB)
        let snippetsA = SnippetStore(storeA)
        let snippetsB = SnippetStore(storeB)
        let snippetsC = SnippetStore(storeC)

        let noteFromA = try notesA.createNote(content: "# Synced Note\nFrom A")
        snippetsA.upsert(Snippet(id: "snip-a", name: "Local Only A", content: "Do not upload", keyword: ";la"))

        await coordA.syncNow()
        await coordB.syncNow()

        // Notepad synced, snippets did NOT upload to server or appear on B.
        #expect(notesB.note(id: noteFromA.id)?.content == "# Synced Note\nFrom A")
        #expect(snippetsB.snippet(id: "snip-a") == nil)
        let recordsAfterA = await server.snapshotRecords()
        #expect(recordsAfterA.values.allSatisfy { $0.domain != .snippets })

        // Even when a third device C pushes snippets to the cloud, Mac B (with syncSnippets == false)
        // must neither import remote snippets nor overwrite its local snippet.
        snippetsB.upsert(Snippet(id: "snip-shared", name: "Local B", content: "Keep local B", keyword: ";lb"))
        await coordC.updatePreferences(CloudSyncPreferences(
            isEnabled: true,
            syncNotepad: false,
            syncSnippets: true,
            syncMemory: false,
            syncSettings: false
        ))
        snippetsC.upsert(Snippet(id: "snip-shared", name: "Remote C", content: "Overwrite attempt", keyword: ";rc"))
        snippetsC.upsert(Snippet(id: "snip-remote-only", name: "Remote Only", content: "Should not land on B", keyword: ";ro"))
        await coordC.syncNow()

        let noteFromB = try notesB.createNote(content: "# Synced Note\nFrom B")
        await coordB.syncNow()
        await coordA.syncNow()

        #expect(snippetsB.snippet(id: "snip-shared")?.content == "Keep local B")
        #expect(snippetsB.snippet(id: "snip-remote-only") == nil)
        #expect(notesA.note(id: noteFromB.id)?.content == "# Synced Note\nFrom B")
    }
}

import Foundation
import Testing
import CloudSync
import Contracts
import LocalStore
import ToolService

private actor MockDriveSettingsBridge: CloudSyncSettingsBridge {
    private var current: SyncedGeneralSettingsPayload

    init(initial: SyncedGeneralSettingsPayload) {
        self.current = initial
    }

    func exportWhitelistedSettings() async -> SyncedGeneralSettingsPayload? {
        current
    }

    func applyWhitelistedSettings(_ payload: SyncedGeneralSettingsPayload) async throws {
        current = payload
    }

    func snapshot() -> SyncedGeneralSettingsPayload {
        current
    }
}

@Suite("ICloudDriveSyncBackend multi-device headless tests")
struct ICloudDriveSyncBackendTests {
    @Test("Mac A writes notepad+image, snippet, memory, settings and Mac B pulls incrementally without SQLite in sync folder")
    func twoMacFullDomainIncrementalSync() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("icloud-drive-sync-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let cloudDocs = base.appendingPathComponent("CloudDocs", isDirectory: true)
        let syncRoot = cloudDocs.appendingPathComponent("AskySync", isDirectory: true)
        try FileManager.default.createDirectory(at: cloudDocs, withIntermediateDirectories: true)

        let storeA = try LocalStore(root: base.appendingPathComponent("MacA", isDirectory: true))
        let storeB = try LocalStore(root: base.appendingPathComponent("MacB", isDirectory: true))
        let memA = MarkdownMemoryFolder(storeA)
        let memB = MarkdownMemoryFolder(storeB)

        let now = Date()
        let bridgeA = MockDriveSettingsBridge(initial: SyncedGeneralSettingsPayload(
            appearance: "dark",
            brandColor: "blue",
            updatedAt: now
        ))
        let bridgeB = MockDriveSettingsBridge(initial: SyncedGeneralSettingsPayload(
            appearance: "light",
            brandColor: "green",
            updatedAt: now.addingTimeInterval(-120)
        ))

        let backendA = ICloudDriveSyncBackend(cloudDocsURL: cloudDocs, syncRootURL: syncRoot, deviceID: "MacA", reconciliationIntervalNanoseconds: 0)
        let backendB = ICloudDriveSyncBackend(cloudDocsURL: cloudDocs, syncRootURL: syncRoot, deviceID: "MacB", reconciliationIntervalNanoseconds: 0)

        let coordA = CloudSyncCoordinator(
            store: storeA,
            memoryFolder: memA,
            settingsBridge: bridgeA,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: false),
            transport: backendA,
            debounceNanoseconds: 20_000_000
        )
        let coordB = CloudSyncCoordinator(
            store: storeB,
            memoryFolder: memB,
            settingsBridge: bridgeB,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: false),
            transport: backendB,
            debounceNanoseconds: 20_000_000
        )

        // Create Notepad note with image attachment on Mac A.
        let imageName = "\(UUID().uuidString).png"
        let imageBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x42])
        let imagesDirA = storeA.root.appendingPathComponent(NotepadSyncAdapter.imagesDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: imagesDirA, withIntermediateDirectories: true)
        try imageBytes.write(to: imagesDirA.appendingPathComponent(imageName), options: .atomic)

        let notesA = NotepadStore(store: storeA)
        let note = try notesA.createNote(content: "# iCloud Drive Note\n![shot](NotepadImages/\(imageName))")

        // Create Snippet on Mac A.
        let snippetsA = SnippetStore(storeA)
        let snippet = Snippet(id: UUID().uuidString, name: "Greeting", content: "Hello from Mac A", keyword: ";hi", enabled: true)
        snippetsA.upsert(snippet)

        // Write Memory SOUL.md on Mac A.
        try memA.writeSoul("# Soul\nSynced via iCloud Drive")

        let allOn = CloudSyncPreferences(isEnabled: true, syncNotepad: true, syncSnippets: true, syncMemory: true, syncSettings: true)
        await coordA.updatePreferences(allOn)
        await coordB.updatePreferences(allOn)

        // Verify Mac B received all 4 domains + image attachment.
        let notesB = NotepadStore(store: storeB)
        #expect(notesB.note(id: note.id)?.content == "# iCloud Drive Note\n![shot](NotepadImages/\(imageName))")
        let syncedImageURL = storeB.root
            .appendingPathComponent(NotepadSyncAdapter.imagesDirectoryName, isDirectory: true)
            .appendingPathComponent(imageName)
        #expect(try Data(contentsOf: syncedImageURL) == imageBytes)

        let snippetsB = SnippetStore(storeB)
        #expect(snippetsB.snippet(id: snippet.id)?.content == "Hello from Mac A")

        #expect(memB.readSoul() == memA.readSoul())
        #expect(memB.readSoul().contains("Synced via iCloud Drive"))
        #expect(await bridgeB.snapshot().appearance == "dark")

        let statusA = await coordA.currentStatus()
        #expect(statusA.backendKind == .iCloudDrive)
        #expect(statusA.availability == .available)
        #expect(statusA.phase == .idle)

        // Verify SQLite database is NEVER placed inside the iCloud Drive sync directory.
        let enumerator = FileManager.default.enumerator(at: syncRoot, includingPropertiesForKeys: nil)
        var foundSQLite = false
        while let fileURL = enumerator?.nextObject() as? URL {
            if fileURL.pathExtension == "sqlite" || fileURL.lastPathComponent.contains("kulahere.sqlite") {
                foundSQLite = true
            }
        }
        #expect(foundSQLite == false)
    }

    @Test("Deletion tombstone propagates from Mac A to Mac B via iCloud Drive")
    func tombstoneDeletionSync() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("icloud-drive-del-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let cloudDocs = base.appendingPathComponent("CloudDocs", isDirectory: true)
        let syncRoot = cloudDocs.appendingPathComponent("AskySync", isDirectory: true)
        try FileManager.default.createDirectory(at: cloudDocs, withIntermediateDirectories: true)

        let storeA = try LocalStore(root: base.appendingPathComponent("MacA", isDirectory: true))
        let storeB = try LocalStore(root: base.appendingPathComponent("MacB", isDirectory: true))
        let coordA = CloudSyncCoordinator(
            store: storeA,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: false),
            transport: ICloudDriveSyncBackend(cloudDocsURL: cloudDocs, syncRootURL: syncRoot, deviceID: "MacA", reconciliationIntervalNanoseconds: 0),
            debounceNanoseconds: 20_000_000
        )
        let coordB = CloudSyncCoordinator(
            store: storeB,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: false),
            transport: ICloudDriveSyncBackend(cloudDocsURL: cloudDocs, syncRootURL: syncRoot, deviceID: "MacB", reconciliationIntervalNanoseconds: 0),
            debounceNanoseconds: 20_000_000
        )

        let prefs = CloudSyncPreferences(isEnabled: true, syncNotepad: true, syncSnippets: true, syncMemory: false, syncSettings: false)
        await coordA.updatePreferences(prefs)
        await coordB.updatePreferences(prefs)

        let notesA = NotepadStore(store: storeA)
        let notesB = NotepadStore(store: storeB)
        let note = try notesA.createNote(content: "# Temporary Note")
        await coordA.syncNow()
        await coordB.syncNow()
        #expect(notesB.note(id: note.id) != nil)

        _ = try notesA.deleteNote(id: note.id)
        await coordA.syncNow()
        await coordB.syncNow()
        #expect(notesB.note(id: note.id) == nil)
    }

    @Test("Concurrent edits on Mac A and Mac B generate a zero-data-loss conflict copy")
    func concurrentConflictPreservesBothVersions() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("icloud-drive-conflict-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let cloudDocs = base.appendingPathComponent("CloudDocs", isDirectory: true)
        let syncRoot = cloudDocs.appendingPathComponent("AskySync", isDirectory: true)
        try FileManager.default.createDirectory(at: cloudDocs, withIntermediateDirectories: true)

        let storeA = try LocalStore(root: base.appendingPathComponent("MacA", isDirectory: true))
        let storeB = try LocalStore(root: base.appendingPathComponent("MacB", isDirectory: true))
        let coordA = CloudSyncCoordinator(
            store: storeA,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: false),
            transport: ICloudDriveSyncBackend(cloudDocsURL: cloudDocs, syncRootURL: syncRoot, deviceID: "MacA", reconciliationIntervalNanoseconds: 0),
            debounceNanoseconds: 20_000_000
        )
        let coordB = CloudSyncCoordinator(
            store: storeB,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: false),
            transport: ICloudDriveSyncBackend(cloudDocsURL: cloudDocs, syncRootURL: syncRoot, deviceID: "MacB", reconciliationIntervalNanoseconds: 0),
            debounceNanoseconds: 20_000_000
        )

        let prefs = CloudSyncPreferences(isEnabled: true, syncNotepad: true, syncSnippets: false, syncMemory: false, syncSettings: false)
        await coordA.updatePreferences(prefs)
        await coordB.updatePreferences(prefs)

        let notesA = NotepadStore(store: storeA)
        let notesB = NotepadStore(store: storeB)
        let note = try notesA.createNote(content: "# Shared\nBase")
        await coordA.syncNow()
        await coordB.syncNow()
        #expect(notesB.note(id: note.id)?.content == "# Shared\nBase")

        // Both Macs edit concurrently before syncing.
        _ = try notesA.updateNote(id: note.id, content: "# Shared\nEdit from Mac A")
        _ = try notesB.updateNote(id: note.id, content: "# Shared\nEdit from Mac B")

        await coordA.syncNow()
        await coordB.syncNow()
        await coordA.syncNow()

        let allContentsA = notesA.notes().map(\.content).joined(separator: "\n---\n")
        let allContentsB = notesB.notes().map(\.content).joined(separator: "\n---\n")
        #expect(allContentsA.contains("Edit from Mac A"))
        #expect(allContentsA.contains("Edit from Mac B"))
        #expect(allContentsB.contains("Edit from Mac A"))
        #expect(allContentsB.contains("Edit from Mac B"))
        #expect(notesA.notes().count == 2)
        #expect(notesB.notes().count == 2)
    }

    @Test("Missing CloudDocs directory reports accountUnavailable and EPERM reports permissionDenied")
    func missingDirectoryAndPermissionDeniedStates() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("icloud-drive-states-\(UUID().uuidString)", isDirectory: true)
        defer {
            // Ensure permissions are restored before cleanup.
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base.appendingPathComponent("LockedDocs").path)
            try? FileManager.default.removeItem(at: base)
        }

        // 1. Static error classification for NSCocoaErrorDomain 257/513 and POSIX EPERM/EACCES.
        #expect(ICloudDriveSyncBackend.isPermissionDeniedError(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)))
        #expect(ICloudDriveSyncBackend.isPermissionDeniedError(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)))
        #expect(ICloudDriveSyncBackend.isPermissionDeniedError(NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))))
        #expect(ICloudDriveSyncBackend.isPermissionDeniedError(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))))
        let wrapped = NSError(
            domain: NSCocoaErrorDomain,
            code: 0,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))]
        )
        #expect(ICloudDriveSyncBackend.isPermissionDeniedError(wrapped))

        // 2. Missing com~apple~CloudDocs directory -> State C (.accountUnavailable).
        let missingCloudDocs = base.appendingPathComponent("NonExistentCloudDocs", isDirectory: true)
        let storeC = try LocalStore(inMemoryWithRoot: base.appendingPathComponent("StoreC", isDirectory: true))
        let coordC = CloudSyncCoordinator(
            store: storeC,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: false),
            transport: ICloudDriveSyncBackend(cloudDocsURL: missingCloudDocs, reconciliationIntervalNanoseconds: 0),
            debounceNanoseconds: 20_000_000
        )
        let availC = await coordC.refreshAvailability(probeAccess: true)
        #expect(availC == .accountUnavailable(reason: "iCloudDriveUnavailable"))

        // 3. Unreadable / unwritable directory -> State B (.permissionDenied), recovering after chmod 755.
        let lockedDocs = base.appendingPathComponent("LockedDocs", isDirectory: true)
        try FileManager.default.createDirectory(at: lockedDocs, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedDocs.path)

        let storeB = try LocalStore(inMemoryWithRoot: base.appendingPathComponent("StoreB", isDirectory: true))
        let coordB = CloudSyncCoordinator(
            store: storeB,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: false),
            transport: ICloudDriveSyncBackend(cloudDocsURL: lockedDocs, reconciliationIntervalNanoseconds: 0),
            debounceNanoseconds: 20_000_000
        )
        await coordB.updatePreferences(CloudSyncPreferences(isEnabled: true))
        let statusDenied = await coordB.currentStatus()
        if case .permissionDenied = statusDenied.availability {
            // expected
        } else {
            Issue.record("Expected .permissionDenied, got \(statusDenied.availability)")
        }
        if case .unavailable(.permissionDenied) = statusDenied.phase {
            // expected
        } else {
            Issue.record("Expected .unavailable(.permissionDenied), got \(statusDenied.phase)")
        }

        // Restore permissions and re-check -> recovers to .available.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDocs.path)
        let recovered = await coordB.refreshAvailability(probeAccess: true)
        #expect(recovered == .available)
    }

    @Test("Database with PRAGMA user_version = 99 missing snippets and cloud_sync tables self-heals and syncs with zero errors")
    func highUserVersionMissingTablesSelfHealsAndSyncs() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("icloud-drive-uv99-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let storeDir = base.appendingPathComponent("MacLegacy", isDirectory: true)
        let cloudDocs = base.appendingPathComponent("CloudDocs", isDirectory: true)
        let syncRoot = cloudDocs.appendingPathComponent("AskySync", isDirectory: true)
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cloudDocs, withIntermediateDirectories: true)

        // Simulate a database touched by another branch: PRAGMA user_version = 99,
        // has `settings` (with legacy snippets.v1 payload) and `notepad_notes`,
        // but is missing `snippets`, `notepad_notes_fts`, and all `cloud_sync_*` tables.
        let dbPath = storeDir.appendingPathComponent("kulahere.sqlite").path
        do {
            let rawDB = try Database(path: dbPath)
            try rawDB.execute("""
                CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                CREATE TABLE notepad_notes (
                    id TEXT PRIMARY KEY NOT NULL, content BLOB NOT NULL,
                    created_at REAL NOT NULL, updated_at REAL NOT NULL, last_opened_at REAL,
                    pinned INTEGER NOT NULL DEFAULT 0
                );
                PRAGMA user_version = 99;
                """)
            let legacySnippet = Snippet(id: "legacy-1", name: "Sig", content: "Best regards", keyword: ";sig", enabled: true)
            let rawJSON = String(decoding: try JSONEncoder().encode([legacySnippet]), as: UTF8.self)
            try rawDB.run("INSERT INTO settings(key, value) VALUES(?, ?)", [SnippetStore.storageKey, rawJSON])
        }

        // Opening LocalStore must idempotently create all missing tables regardless of user_version = 99.
        let store = try LocalStore(root: storeDir)
        let snippets = SnippetStore(store)
        let migrated = snippets.all()
        #expect(migrated.count == 1)
        #expect(migrated.first?.id == "legacy-1")
        #expect(store.setting(SnippetStore.storageKey) == nil)

        // Running CloudSyncCoordinator against this store must succeed with zero SQLite errors.
        let coord = CloudSyncCoordinator(
            store: store,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: false),
            transport: ICloudDriveSyncBackend(cloudDocsURL: cloudDocs, syncRootURL: syncRoot, deviceID: "MacLegacy", reconciliationIntervalNanoseconds: 0),
            debounceNanoseconds: 20_000_000
        )
        await coord.updatePreferences(CloudSyncPreferences(isEnabled: true, syncNotepad: true, syncSnippets: true, syncMemory: true, syncSettings: false))

        let status = await coord.currentStatus()
        #expect(status.availability == .available)
        #expect(status.phase == .idle)
        #expect(status.lastErrorMessage == nil)
        #expect(status.lastSyncedAt != nil)
    }
}

import Foundation
import LocalStore
import Testing
import ToolService

struct ManagedStorageSweeperTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let fm = FileManager.default

    private func fixture(_ body: (LocalStore, URL, URL) throws -> Void) throws {
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let images = root.appending(path: "NotepadImages")
        try fm.createDirectory(at: images, withIntermediateDirectories: true)
        try body(store, store.clipboardDirectory, images)
    }

    private func write(_ dir: URL, _ name: String, age: TimeInterval = 200_000) throws {
        let url = dir.appending(path: name)
        try Data(name.utf8).write(to: url)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
    }

    @Test func preservesBothClipboardPathsAndCurrentAndLegacyImages() throws {
        try fixture { store, clips, images in
            let names = (0..<3).map { _ in UUID().uuidString + ".png" }
            for name in names { try write(images, name) }
            try store.db.run("""
                INSERT INTO notepad_notes(id, content, created_at, updated_at) VALUES ('a', ?, 0, 0), ('b', ?, 0, 0)
                """, [Data("NotepadImages/\(names[0])".utf8), "NotepadImages/\(names[1])"])
            store.setSetting(NotepadStore.storageKey, "NotepadImages/\(names[2])")
            try write(clips, "original")
            try write(clips, "thumb")
            try store.db.run("""
                INSERT INTO clipboard(id, kind, file_path, thumb_path, byte_size, content_hash, created_at)
                VALUES ('c', 'image', ?, ?, 1, 'hash', 0)
                """, [clips.appending(path: "original").path, clips.appending(path: "thumb").path])
            for dir in [clips, images] { try write(dir, "orphan") }
            #expect(ManagedStorageSweeper.sweepClipboardOrphans(store: store, now: now) == 1)
            #expect(ManagedStorageSweeper.sweepNotepadImageOrphans(store: store, now: now) == 1)
            #expect(try Set(fm.contentsOfDirectory(atPath: clips.path)) == ["original", "thumb"])
            #expect(try Set(fm.contentsOfDirectory(atPath: images.path)) == Set(names))
        }
    }

    @Test(arguments: [0.0, 172_800.0])
    func onlyDeletesVisibleRegularFilesStrictlyBeforeCutoff(grace: TimeInterval) throws {
        try fixture { store, clips, images in
            let cutoffAge = max(86_400, grace)
            for dir in [clips, images] {
                try write(dir, "expired", age: cutoffAge + 1)
                try write(dir, "boundary", age: cutoffAge)
                try write(dir, "recent", age: cutoffAge - 1)
                try write(dir, ".hidden")
                let folder = dir.appending(path: "folder")
                try fm.createDirectory(at: folder, withIntermediateDirectories: false)
                try write(folder, "nested")
                try fm.setAttributes([.modificationDate: now.addingTimeInterval(-200_000)], ofItemAtPath: folder.path)
            }
            #expect(ManagedStorageSweeper.sweepClipboardOrphans(store: store, now: now, graceInterval: grace) == 1)
            #expect(ManagedStorageSweeper.sweepNotepadImageOrphans(store: store, now: now, graceInterval: grace) == 1)
            for dir in [clips, images] {
                #expect(try Set(fm.contentsOfDirectory(atPath: dir.path)) == ["boundary", "recent", ".hidden", "folder"])
                #expect(fm.fileExists(atPath: dir.appending(path: "folder/nested").path))
            }
        }
    }

    @Test(arguments: ["clipboard", "notepad_notes", "settings"])
    func missingReferenceTableStopsDeletion(table: String) throws {
        try fixture { store, clips, images in
            let dir = table == "clipboard" ? clips : images
            try write(dir, "candidate")
            try store.db.execute("DROP TABLE \(table)")
            let count = table == "clipboard"
                ? ManagedStorageSweeper.sweepClipboardOrphans(store: store, now: now)
                : ManagedStorageSweeper.sweepNotepadImageOrphans(store: store, now: now)
            #expect(count == 0)
            #expect(fm.fileExists(atPath: dir.appending(path: "candidate").path))
        }
    }
}

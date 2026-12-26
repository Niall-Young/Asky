import DirectActions
import Foundation
import LocalStore

/// Reconciles managed on-disk storage directories against SQLite / live file ownership,
/// deleting only unreferenced orphans older than a safety grace period (>= 24 hours).
public enum ManagedStorageSweeper {
    public struct SweepReport: Sendable, Equatable {
        public var expiredSuspendedTasks = 0
        public var clipboardOrphans = 0
        public var notepadImageOrphans = 0
        public var screenshotBackdropStaging = 0
        public var memoryBackupOrphans = 0

        public init(
            clipboardOrphans: Int = 0,
            notepadImageOrphans: Int = 0,
            screenshotBackdropStaging: Int = 0,
            memoryBackupOrphans: Int = 0,
            expiredSuspendedTasks: Int = 0
        ) {
            self.expiredSuspendedTasks = expiredSuspendedTasks
            self.clipboardOrphans = clipboardOrphans
            self.notepadImageOrphans = notepadImageOrphans
            self.screenshotBackdropStaging = screenshotBackdropStaging
            self.memoryBackupOrphans = memoryBackupOrphans
        }
    }

    public static let minimumGraceInterval: TimeInterval = 86_400 // 24 hours
    public static let defaultMemoryBackupGraceInterval: TimeInterval = 7 * 86_400 // 7 days

    /// Sweeps the three directories rooted directly inside `LocalStore.root`:
    /// `Clipboard/`, `NotepadImages/`, and `Memory/.previous/`.
    @discardableResult
    public static func sweepStoreDirectories(
        store: LocalStore,
        now: Date = Date(),
        graceInterval: TimeInterval = minimumGraceInterval,
        memoryBackupGraceInterval: TimeInterval = defaultMemoryBackupGraceInterval
    ) -> SweepReport {
        let effectiveGrace = max(graceInterval, minimumGraceInterval)
        let effectiveMemoryGrace = max(memoryBackupGraceInterval, minimumGraceInterval)
        let clipboard = sweepClipboardOrphans(store: store, now: now, graceInterval: effectiveGrace)
        let notepad = sweepNotepadImageOrphans(store: store, now: now, graceInterval: effectiveGrace)
        let memoryRoot = store.root.appendingPathComponent(MarkdownMemoryFolder.directoryName, isDirectory: true)
        let memoryBackups = sweepMemoryPreviousOrphans(
            memoryRoot: memoryRoot,
            now: now,
            graceInterval: effectiveMemoryGrace
        )
        TerminalRunner.pruneExpiredSpillLogs(in: store.outputDirectory)
        return SweepReport(
            clipboardOrphans: clipboard,
            notepadImageOrphans: notepad,
            screenshotBackdropStaging: 0,
            memoryBackupOrphans: memoryBackups,
            expiredSuspendedTasks: (try? SuspendedTaskStore(store).purgeExpired(now: now)) ?? 0
        )
    }

    /// Sweeps all 4 managed directories including `ScreenshotBackdrops/`.
    @discardableResult
    public static func sweepAll(
        store: LocalStore,
        screenshotBackdropsRoot: URL,
        now: Date = Date(),
        graceInterval: TimeInterval = minimumGraceInterval,
        memoryBackupGraceInterval: TimeInterval = defaultMemoryBackupGraceInterval
    ) -> SweepReport {
        var report = sweepStoreDirectories(
            store: store,
            now: now,
            graceInterval: graceInterval,
            memoryBackupGraceInterval: memoryBackupGraceInterval
        )
        report.screenshotBackdropStaging = sweepScreenshotBackdropStaging(
            in: screenshotBackdropsRoot,
            now: now,
            graceInterval: max(graceInterval, minimumGraceInterval)
        )
        return report
    }

    /// 1) Reconciles `Clipboard/` against `clipboard(file_path, thumb_path)`.
    @discardableResult
    public static func sweepClipboardOrphans(
        store: LocalStore,
        now: Date = Date(),
        graceInterval: TimeInterval = minimumGraceInterval
    ) -> Int {
        let dir = store.clipboardDirectory
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { return 0 }
        guard let rows = try? store.db.query(
            "SELECT file_path, thumb_path FROM clipboard WHERE file_path IS NOT NULL OR thumb_path IS NOT NULL"
        ) else { return 0 }

        var referencedNames = Set<String>()
        for row in rows {
            for col in ["file_path", "thumb_path"] {
                guard let path = row.string(col), !path.isEmpty else { continue }
                referencedNames.insert(URL(fileURLWithPath: path).lastPathComponent)
            }
        }

        let cutoff = now.addingTimeInterval(-max(graceInterval, minimumGraceInterval))
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var removed = 0
        for entry in entries {
            guard !referencedNames.contains(entry.lastPathComponent) else { continue }
            guard let values = try? entry.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  modified < cutoff else { continue }
            if (try? fm.removeItem(at: entry)) != nil {
                removed += 1
            }
        }
        return removed
    }

    /// 2) Reconciles `NotepadImages/` against `notepad_notes` (and any unmigrated `notepad.v1` setting).
    @discardableResult
    public static func sweepNotepadImageOrphans(
        store: LocalStore,
        now: Date = Date(),
        graceInterval: TimeInterval = minimumGraceInterval
    ) -> Int {
        let dir = store.root.appendingPathComponent("NotepadImages", isDirectory: true)
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { return 0 }
        guard let rows = try? store.db.query("SELECT content FROM notepad_notes") else { return 0 }

        var referencedNames = Set<String>()
        let notepadImagePattern = /NotepadImages\/([0-9A-Fa-f-]{36}\.[A-Za-z0-9]+)/
        for row in rows {
            let text: String
            if let blob = row.data("content") {
                text = String(decoding: blob, as: UTF8.self)
            } else if let str = row.string("content") {
                text = str
            } else {
                continue
            }
            for match in text.matches(of: notepadImagePattern) {
                referencedNames.insert(String(match.1))
            }
        }
        if let legacy = store.setting(NotepadStore.storageKey), !legacy.isEmpty {
            for match in legacy.matches(of: notepadImagePattern) {
                referencedNames.insert(String(match.1))
            }
        }

        let cutoff = now.addingTimeInterval(-max(graceInterval, minimumGraceInterval))
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var removed = 0
        for entry in entries {
            guard !referencedNames.contains(entry.lastPathComponent) else { continue }
            guard let values = try? entry.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  modified < cutoff else { continue }
            if (try? fm.removeItem(at: entry)) != nil {
                removed += 1
            }
        }
        return removed
    }

    /// 3) Removes stale hidden staging directories (`.` prefix) under `ScreenshotBackdrops/`.
    @discardableResult
    public static func sweepScreenshotBackdropStaging(
        in root: URL,
        now: Date = Date(),
        graceInterval: TimeInterval = minimumGraceInterval
    ) -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return 0 }
        let cutoff = now.addingTimeInterval(-max(graceInterval, minimumGraceInterval))
        guard let entries = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: []
        ) else { return 0 }

        var removed = 0
        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasPrefix("."), name != ".", name != "..", name != ".DS_Store" else { continue }
            guard let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]),
                  values.isDirectory == true,
                  let modified = values.contentModificationDate,
                  modified < cutoff else { continue }
            if (try? fm.removeItem(at: entry)) != nil {
                removed += 1
            }
        }
        return removed
    }

    /// 4) Removes stale orphan backups inside `Memory/.previous/` whose primary file no longer exists
    /// and whose modification time is older than `graceInterval` (default 7 days).
    /// Always retains the latest backup for every existing memory file.
    @discardableResult
    public static func sweepMemoryPreviousOrphans(
        memoryRoot: URL,
        now: Date = Date(),
        graceInterval: TimeInterval = defaultMemoryBackupGraceInterval
    ) -> Int {
        let backupDir = memoryRoot.appendingPathComponent(".previous", isDirectory: true)
        let fm = FileManager.default
        guard fm.fileExists(atPath: backupDir.path) else { return 0 }
        let cutoff = now.addingTimeInterval(-max(graceInterval, minimumGraceInterval))
        guard let entries = try? fm.contentsOfDirectory(
            at: backupDir,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var removed = 0
        for entry in entries {
            let primary = memoryRoot.appendingPathComponent(entry.lastPathComponent)
            if fm.fileExists(atPath: primary.path) { continue }
            guard let values = try? entry.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  modified < cutoff else { continue }
            if (try? fm.removeItem(at: entry)) != nil {
                removed += 1
            }
        }
        return removed
    }
}

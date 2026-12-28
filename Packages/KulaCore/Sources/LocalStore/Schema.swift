import Foundation
import os

/// Ordered schema migrations, tracked with PRAGMA user_version.
public enum Schema {
    private static let suspendedTasksDDL = """
        CREATE TABLE IF NOT EXISTS suspended_agent_tasks (
            form_message_id TEXT PRIMARY KEY NOT NULL,
            conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
            original_task_id TEXT NOT NULL, runtime_session_ref TEXT,
            original_prompt TEXT NOT NULL DEFAULT '', form_markdown TEXT NOT NULL,
            context_delta_json TEXT NOT NULL DEFAULT '[]', draft_answers_json TEXT,
            status TEXT NOT NULL DEFAULT 'suspended', created_at REAL NOT NULL, expires_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS suspended_agent_tasks_status_expiry
            ON suspended_agent_tasks(status, expires_at);
        CREATE INDEX IF NOT EXISTS suspended_agent_tasks_conversation
            ON suspended_agent_tasks(conversation_id);
        """
    private static let suspendedTasksCleanup = """
        CREATE TRIGGER IF NOT EXISTS suspended_agent_tasks_cleanup_conversation
        AFTER DELETE ON conversations
        BEGIN
            DELETE FROM suspended_agent_tasks WHERE conversation_id = OLD.id;
        END;
        """

    private static let scriptsDDL = """
        CREATE TABLE IF NOT EXISTS script_commands (
            id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, script TEXT NOT NULL,
            interpreter TEXT NOT NULL, output_mode TEXT NOT NULL, argument_placeholder TEXT,
            working_directory TEXT, enabled INTEGER NOT NULL, created_at REAL NOT NULL, updated_at REAL NOT NULL
        );
        """

    public static let migrations: [String] = [
        // v1
        """
        CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);

        CREATE TABLE sources (
            id TEXT PRIMARY KEY, kind TEXT NOT NULL, title TEXT NOT NULL DEFAULT '',
            permissions INTEGER NOT NULL, state TEXT NOT NULL DEFAULT 'active',
            created_at REAL NOT NULL);

        CREATE TABLE activity (
            id TEXT PRIMARY KEY, kind TEXT NOT NULL, source_id TEXT NOT NULL, text TEXT NOT NULL,
            created_at REAL NOT NULL, expires_at REAL NOT NULL);
        CREATE INDEX activity_expiry ON activity(expires_at);
        CREATE INDEX activity_source ON activity(source_id);

        CREATE TABLE memories (
            id TEXT PRIMARY KEY, content TEXT NOT NULL, kind TEXT NOT NULL, status TEXT NOT NULL,
            source_ids TEXT NOT NULL, subjects TEXT NOT NULL, project TEXT, confirmed INTEGER NOT NULL,
            pinned INTEGER NOT NULL, supersedes TEXT, superseded_by TEXT, permissions INTEGER NOT NULL,
            source_deleted INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL, updated_at REAL NOT NULL);
        CREATE TABLE memory_sources (memory_id TEXT NOT NULL REFERENCES memories(id) ON DELETE CASCADE,
            source_id TEXT NOT NULL, PRIMARY KEY (memory_id, source_id));
        CREATE INDEX memory_sources_source ON memory_sources(source_id);
        CREATE VIRTUAL TABLE memories_fts USING fts5(id UNINDEXED, content, subjects, project, tokenize = 'trigram');

        CREATE TABLE deletion_markers (source_id TEXT PRIMARY KEY, deleted_at REAL NOT NULL);
        CREATE TABLE extraction_queue (source_id TEXT PRIMARY KEY, enqueued_at REAL NOT NULL);

        CREATE TABLE executions (
            request_id TEXT PRIMARY KEY, tool TEXT NOT NULL, args_digest TEXT NOT NULL, origin TEXT NOT NULL,
            task_id TEXT, status TEXT NOT NULL, result TEXT, created_at REAL NOT NULL, updated_at REAL NOT NULL);
        CREATE INDEX executions_digest ON executions(args_digest);

        CREATE TABLE reminder_plans (
            id TEXT PRIMARY KEY, event_id TEXT NOT NULL, reason TEXT NOT NULL, title TEXT NOT NULL,
            body TEXT NOT NULL, evidence TEXT NOT NULL, fire_date REAL NOT NULL, status TEXT NOT NULL,
            fingerprint TEXT NOT NULL, user_requested INTEGER NOT NULL, dedupe_key TEXT NOT NULL,
            updated_at REAL NOT NULL);
        CREATE INDEX reminder_dedupe ON reminder_plans(dedupe_key);
        CREATE TABLE reminder_category_state (reason TEXT PRIMARY KEY, enabled INTEGER NOT NULL);

        CREATE TABLE conversations (
            id TEXT PRIMARY KEY, title TEXT NOT NULL, runtime_session_ref TEXT,
            created_at REAL NOT NULL, updated_at REAL NOT NULL);
        CREATE TABLE messages (
            id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
            seq INTEGER NOT NULL, role TEXT NOT NULL, text TEXT NOT NULL, created_at REAL NOT NULL,
            UNIQUE (conversation_id, seq));
        CREATE VIRTUAL TABLE messages_fts USING fts5(id UNINDEXED, conversation_id UNINDEXED, text, tokenize = 'trigram');
        CREATE TABLE attachments (
            id TEXT PRIMARY KEY, conversation_id TEXT REFERENCES conversations(id) ON DELETE CASCADE,
            kind TEXT NOT NULL, path TEXT NOT NULL, temporary INTEGER NOT NULL, created_at REAL NOT NULL);

        CREATE TABLE clipboard (
            id TEXT PRIMARY KEY, kind TEXT NOT NULL, text TEXT, file_path TEXT, thumb_path TEXT,
            byte_size INTEGER NOT NULL, source_app TEXT, pinned INTEGER NOT NULL DEFAULT 0,
            content_hash TEXT NOT NULL, created_at REAL NOT NULL);
        CREATE INDEX clipboard_created ON clipboard(created_at);
        CREATE VIRTUAL TABLE clipboard_fts USING fts5(id UNINDEXED, text, tokenize = 'trigram');

        CREATE TABLE mcp_instances (
            id TEXT PRIMARY KEY, name TEXT NOT NULL, enabled INTEGER NOT NULL, read_only INTEGER NOT NULL,
            sources TEXT NOT NULL, credential_hash TEXT NOT NULL, created_at REAL NOT NULL);
        """,
        // v2: attachment references belong to the submitted message, in selection order.
        "ALTER TABLE messages ADD COLUMN attachments_json TEXT NOT NULL DEFAULT '[]';",
        // v3: bundle ID resolves source icons even when the app is not running or its name is localized.
        "ALTER TABLE clipboard ADD COLUMN source_bundle_id TEXT;",
        // v4: last time a memory was given to the model, for pruning unused memories.
        "ALTER TABLE memories ADD COLUMN last_used_at REAL;",
        // v5: one copied selection preserves all original file references.
        "ALTER TABLE clipboard ADD COLUMN file_paths_json TEXT NOT NULL DEFAULT '[]';",
        // v6: native transcript presentation, independent of the model session format.
        "ALTER TABLE messages ADD COLUMN presentation_json TEXT;",
        // v7: failed history file deletions survive process exits and can be retried.
        "CREATE TABLE conversation_file_cleanup (path TEXT PRIMARY KEY, kind TEXT NOT NULL);",
        // v8: indexes for clipboard deduplication/pagination, message timeline, conversations, and executions.
        """
        CREATE INDEX IF NOT EXISTS clipboard_content_hash ON clipboard(content_hash);
        CREATE INDEX IF NOT EXISTS clipboard_created_id ON clipboard(created_at DESC, id DESC);
        CREATE INDEX IF NOT EXISTS messages_created_id ON messages(created_at DESC, id DESC);
        CREATE INDEX IF NOT EXISTS messages_role_created_id ON messages(role, created_at DESC, id DESC);
        CREATE INDEX IF NOT EXISTS conversations_updated ON conversations(updated_at DESC);
        CREATE INDEX IF NOT EXISTS executions_lookup ON executions(origin, tool, status, updated_at DESC);
        """,
        // v9: locally recognized text extracted from clipboard images for search.
        "ALTER TABLE clipboard ADD COLUMN ocr_text TEXT;",
        // v10: indexes on attachments foreign key and file path for conversation cleanup and deletion.
        """
        CREATE INDEX IF NOT EXISTS attachments_conversation ON attachments(conversation_id);
        CREATE INDEX IF NOT EXISTS attachments_path ON attachments(path);
        """,
        // v11: drop redundant prefix index, add scoped indexes, and align FTS5 rowids with base tables.
        """
        DROP INDEX IF EXISTS clipboard_created;
        CREATE INDEX IF NOT EXISTS clipboard_kind_created_id ON clipboard(kind, created_at DESC, id DESC);
        CREATE INDEX IF NOT EXISTS clipboard_file_path ON clipboard(file_path);
        CREATE INDEX IF NOT EXISTS executions_status_updated ON executions(status, updated_at DESC);
        CREATE INDEX IF NOT EXISTS reminder_plans_status_fire ON reminder_plans(status, fire_date);
        DELETE FROM messages_fts;
        INSERT INTO messages_fts(rowid, id, conversation_id, text)
            SELECT rowid, id, conversation_id, text FROM messages;
        DELETE FROM clipboard_fts;
        INSERT INTO clipboard_fts(rowid, id, text)
            SELECT rowid, id, SUBSTR(TRIM(COALESCE(text, '') || CASE WHEN text IS NOT NULL AND ocr_text IS NOT NULL THEN char(10) ELSE '' END || COALESCE(ocr_text, '')), 1, 65536)
            FROM clipboard
            WHERE (text IS NOT NULL AND text != '') OR (ocr_text IS NOT NULL AND ocr_text != '');
        """,
        // v12: aggregate retained prompts once. Count future inserts atomically with the
        // message, including form replies and queued follow-ups. Deletion never replays history.
        """
        CREATE TABLE daily_usage (
            day TEXT PRIMARY KEY NOT NULL,
            launcher INTEGER NOT NULL DEFAULT 0,
            questions INTEGER NOT NULL DEFAULT 0
        );
        INSERT INTO daily_usage(day, questions)
            SELECT date(created_at, 'unixepoch', 'localtime'), COUNT(*) FROM messages
            WHERE role = 'user' AND date(created_at, 'unixepoch', 'localtime') IS NOT NULL GROUP BY 1;
        CREATE TRIGGER daily_usage_prompt AFTER INSERT ON messages WHEN NEW.role = 'user'
        BEGIN
            INSERT INTO daily_usage(day, questions) VALUES(date(NEW.created_at, 'unixepoch', 'localtime'), 1)
            ON CONFLICT(day) DO UPDATE SET questions = questions + 1;
        END;
        """,
        // v13: persistent launcher frecency, query-to-target affinity, and pinned items.
        """
        CREATE TABLE launcher_item_usage (
            item_key TEXT PRIMARY KEY NOT NULL,
            item_kind TEXT NOT NULL,
            target_id TEXT NOT NULL,
            title TEXT NOT NULL DEFAULT '',
            decayed_score REAL NOT NULL DEFAULT 0,
            last_used_at REAL NOT NULL DEFAULT 0,
            pinned INTEGER NOT NULL DEFAULT 0,
            pinned_at REAL
        );
        CREATE INDEX IF NOT EXISTS launcher_item_usage_kind ON launcher_item_usage(item_kind, last_used_at DESC);
        CREATE TABLE launcher_query_affinity (
            query_norm TEXT NOT NULL,
            item_key TEXT NOT NULL,
            decayed_score REAL NOT NULL DEFAULT 0,
            last_used_at REAL NOT NULL DEFAULT 0,
            PRIMARY KEY (query_norm, item_key)
        );
        CREATE INDEX IF NOT EXISTS launcher_query_affinity_query ON launcher_query_affinity(query_norm, last_used_at DESC);
        """,
        // v14: NotepadStore imports the legacy settings payload on first access.
        """
        CREATE TABLE IF NOT EXISTS notepad_notes (
            id TEXT PRIMARY KEY NOT NULL, content BLOB NOT NULL,
            created_at REAL NOT NULL, updated_at REAL NOT NULL, last_opened_at REAL,
            pinned INTEGER NOT NULL DEFAULT 0
        );
        """,
        // v15: check shared thumbnail ownership during clipboard deletion.
        "CREATE INDEX IF NOT EXISTS clipboard_thumb_path ON clipboard(thumb_path);",
        // v16: Dedicated snippets table (replaces whole-array JSON writes in settings('snippets.v1')).
        """
        CREATE TABLE IF NOT EXISTS snippets (
            id TEXT PRIMARY KEY NOT NULL,
            name TEXT NOT NULL,
            content TEXT NOT NULL,
            keyword TEXT NOT NULL DEFAULT '',
            enabled INTEGER NOT NULL DEFAULT 1,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            sort_order INTEGER NOT NULL DEFAULT 0,
            attributes_json TEXT,
            text_styles_json TEXT
        );
        CREATE INDEX IF NOT EXISTS snippets_sort_order ON snippets(sort_order ASC, updated_at DESC);
        """,
        // v17: Covering order index and trigram FTS5 index for fast notepad deletion & search.
        """
        CREATE INDEX IF NOT EXISTS notepad_notes_order ON notepad_notes(pinned DESC, updated_at DESC, created_at DESC, id);
        CREATE VIRTUAL TABLE IF NOT EXISTS notepad_notes_fts USING fts5(content, tokenize='trigram');
        INSERT INTO notepad_notes_fts(rowid, content)
        SELECT rowid, CAST(content AS TEXT) FROM notepad_notes;
        """,
        // v18: CloudSync metadata, deletion tombstones, and CKSyncEngine state persistence.
        """
        CREATE TABLE IF NOT EXISTS cloud_sync_records (
            entity_type TEXT NOT NULL,
            entity_id TEXT NOT NULL,
            record_name TEXT NOT NULL UNIQUE,
            system_fields BLOB,
            content_hash TEXT NOT NULL DEFAULT '',
            local_updated_at REAL NOT NULL DEFAULT 0,
            dirty INTEGER NOT NULL DEFAULT 1,
            PRIMARY KEY (entity_type, entity_id)
        );
        CREATE INDEX IF NOT EXISTS cloud_sync_records_dirty ON cloud_sync_records(dirty, entity_type);
        CREATE TABLE IF NOT EXISTS cloud_sync_tombstones (
            entity_type TEXT NOT NULL,
            entity_id TEXT NOT NULL,
            record_name TEXT NOT NULL,
            deleted_at REAL NOT NULL,
            synced INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (entity_type, entity_id)
        );
        CREATE INDEX IF NOT EXISTS cloud_sync_tombstones_synced ON cloud_sync_tombstones(synced, entity_type);
        CREATE TABLE IF NOT EXISTS cloud_sync_engine_state (
            key TEXT PRIMARY KEY NOT NULL,
            data BLOB NOT NULL,
            updated_at REAL NOT NULL
        );
        """,
        // v19: step-boundary turn/step execution traces (strictly metadata-only, no prompt text or API keys),
        // background memory maintenance health telemetry, and adaptive per-(endpoint, model) context watermarks.
        """
        CREATE TABLE IF NOT EXISTS agent_turn_traces (
            turn_id TEXT PRIMARY KEY NOT NULL,
            conversation_id TEXT NOT NULL,
            model TEXT NOT NULL DEFAULT '',
            status TEXT NOT NULL DEFAULT 'running',
            turn_end_reason TEXT NOT NULL DEFAULT 'unrecorded',
            step_count INTEGER NOT NULL DEFAULT 0,
            total_prompt_tokens INTEGER NOT NULL DEFAULT 0,
            total_cached_tokens INTEGER NOT NULL DEFAULT 0,
            total_output_tokens INTEGER NOT NULL DEFAULT 0,
            total_duration_ms INTEGER NOT NULL DEFAULT 0,
            error_category TEXT,
            started_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            completed_at REAL
        );
        CREATE INDEX IF NOT EXISTS agent_turn_traces_conversation ON agent_turn_traces(conversation_id, started_at DESC);
        CREATE INDEX IF NOT EXISTS agent_turn_traces_status ON agent_turn_traces(status, updated_at DESC);

        CREATE TABLE IF NOT EXISTS agent_step_traces (
            id TEXT PRIMARY KEY NOT NULL,
            turn_id TEXT NOT NULL REFERENCES agent_turn_traces(turn_id) ON DELETE CASCADE,
            step_index INTEGER NOT NULL,
            phase TEXT NOT NULL,
            status TEXT NOT NULL,
            duration_ms INTEGER NOT NULL DEFAULT 0,
            raw_finish_reason TEXT,
            prompt_tokens INTEGER NOT NULL DEFAULT 0,
            cached_tokens INTEGER NOT NULL DEFAULT 0,
            output_tokens INTEGER NOT NULL DEFAULT 0,
            cumulative_prompt_tokens INTEGER NOT NULL DEFAULT 0,
            cumulative_cached_tokens INTEGER NOT NULL DEFAULT 0,
            cumulative_output_tokens INTEGER NOT NULL DEFAULT 0,
            tool_names_json TEXT NOT NULL DEFAULT '[]',
            created_at REAL NOT NULL,
            UNIQUE (turn_id, step_index)
        );
        CREATE INDEX IF NOT EXISTS agent_step_traces_turn ON agent_step_traces(turn_id, step_index ASC);

        CREATE TRIGGER IF NOT EXISTS agent_turn_traces_cleanup_conversation
        AFTER DELETE ON conversations
        BEGIN
            DELETE FROM agent_turn_traces WHERE conversation_id = OLD.id;
        END;

        CREATE TABLE IF NOT EXISTS memory_maintenance_health (
            singleton_id INTEGER PRIMARY KEY CHECK (singleton_id = 1),
            last_succeeded_at REAL,
            consecutive_failures INTEGER NOT NULL DEFAULT 0,
            status_kind TEXT NOT NULL DEFAULT 'healthy',
            status_detail TEXT,
            updated_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS model_context_watermarks (
            endpoint_key TEXT NOT NULL,
            model_key TEXT NOT NULL,
            min_rejected_tokens INTEGER,
            max_accepted_tokens INTEGER,
            effective_threshold INTEGER,
            rejection_count INTEGER NOT NULL DEFAULT 0,
            acceptance_count INTEGER NOT NULL DEFAULT 0,
            updated_at REAL NOT NULL,
            PRIMARY KEY (endpoint_key, model_key)
        );
        """,
        // v20: zero-residency suspended asky-form / clarification task snapshots.
        suspendedTasksDDL + "\n" + suspendedTasksCleanup,
        // v21: local script commands
        scriptsDDL,
    ]

    public static func migrate(_ db: Database) throws {
        let current = try db.scalarInt("PRAGMA user_version")
        if current < migrations.count {
            for v in current..<migrations.count {
                try db.transaction {
                    try db.execute(migrations[v])
                    try db.execute("PRAGMA user_version = \(v + 1)")
                }
            }
        }
        try ensureRequiredTables(db)
    }

    /// Idempotently guarantees required tables and indexes exist even if an existing database
    /// has a higher or conflicting `PRAGMA user_version` written by another branch.
    public static func ensureRequiredTables(_ db: Database) throws {
        let ftsExisted = (try? db.scalarInt(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'notepad_notes_fts')"
        )) == 1
        let conversationsExisted = (try? db.scalarInt(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'conversations')"
        )) == 1

        try db.transaction {
            try db.execute("""
                CREATE TABLE IF NOT EXISTS notepad_notes (
                    id TEXT PRIMARY KEY NOT NULL, content BLOB NOT NULL,
                    created_at REAL NOT NULL, updated_at REAL NOT NULL, last_opened_at REAL,
                    pinned INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX IF NOT EXISTS notepad_notes_order ON notepad_notes(pinned DESC, updated_at DESC, created_at DESC, id);
                CREATE VIRTUAL TABLE IF NOT EXISTS notepad_notes_fts USING fts5(content, tokenize='trigram');

                CREATE TABLE IF NOT EXISTS snippets (
                    id TEXT PRIMARY KEY NOT NULL,
                    name TEXT NOT NULL,
                    content TEXT NOT NULL,
                    keyword TEXT NOT NULL DEFAULT '',
                    enabled INTEGER NOT NULL DEFAULT 1,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL,
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    attributes_json TEXT,
                    text_styles_json TEXT
                );
                CREATE INDEX IF NOT EXISTS snippets_sort_order ON snippets(sort_order ASC, updated_at DESC);

                CREATE TABLE IF NOT EXISTS cloud_sync_records (
                    entity_type TEXT NOT NULL,
                    entity_id TEXT NOT NULL,
                    record_name TEXT NOT NULL UNIQUE,
                    system_fields BLOB,
                    content_hash TEXT NOT NULL DEFAULT '',
                    local_updated_at REAL NOT NULL DEFAULT 0,
                    dirty INTEGER NOT NULL DEFAULT 1,
                    PRIMARY KEY (entity_type, entity_id)
                );
                CREATE INDEX IF NOT EXISTS cloud_sync_records_dirty ON cloud_sync_records(dirty, entity_type);

                CREATE TABLE IF NOT EXISTS cloud_sync_tombstones (
                    entity_type TEXT NOT NULL,
                    entity_id TEXT NOT NULL,
                    record_name TEXT NOT NULL,
                    deleted_at REAL NOT NULL,
                    synced INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (entity_type, entity_id)
                );
                CREATE INDEX IF NOT EXISTS cloud_sync_tombstones_synced ON cloud_sync_tombstones(synced, entity_type);

                CREATE TABLE IF NOT EXISTS cloud_sync_engine_state (
                    key TEXT PRIMARY KEY NOT NULL,
                    data BLOB NOT NULL,
                    updated_at REAL NOT NULL
                );

                CREATE TABLE IF NOT EXISTS agent_turn_traces (
                    turn_id TEXT PRIMARY KEY NOT NULL,
                    conversation_id TEXT NOT NULL,
                    model TEXT NOT NULL DEFAULT '',
                    status TEXT NOT NULL DEFAULT 'running',
                    turn_end_reason TEXT NOT NULL DEFAULT 'unrecorded',
                    step_count INTEGER NOT NULL DEFAULT 0,
                    total_prompt_tokens INTEGER NOT NULL DEFAULT 0,
                    total_cached_tokens INTEGER NOT NULL DEFAULT 0,
                    total_output_tokens INTEGER NOT NULL DEFAULT 0,
                    total_duration_ms INTEGER NOT NULL DEFAULT 0,
                    error_category TEXT,
                    started_at REAL NOT NULL,
                    updated_at REAL NOT NULL,
                    completed_at REAL
                );
                CREATE INDEX IF NOT EXISTS agent_turn_traces_conversation ON agent_turn_traces(conversation_id, started_at DESC);
                CREATE INDEX IF NOT EXISTS agent_turn_traces_status ON agent_turn_traces(status, updated_at DESC);

                CREATE TABLE IF NOT EXISTS agent_step_traces (
                    id TEXT PRIMARY KEY NOT NULL,
                    turn_id TEXT NOT NULL REFERENCES agent_turn_traces(turn_id) ON DELETE CASCADE,
                    step_index INTEGER NOT NULL,
                    phase TEXT NOT NULL,
                    status TEXT NOT NULL,
                    duration_ms INTEGER NOT NULL DEFAULT 0,
                    raw_finish_reason TEXT,
                    prompt_tokens INTEGER NOT NULL DEFAULT 0,
                    cached_tokens INTEGER NOT NULL DEFAULT 0,
                    output_tokens INTEGER NOT NULL DEFAULT 0,
                    cumulative_prompt_tokens INTEGER NOT NULL DEFAULT 0,
                    cumulative_cached_tokens INTEGER NOT NULL DEFAULT 0,
                    cumulative_output_tokens INTEGER NOT NULL DEFAULT 0,
                    tool_names_json TEXT NOT NULL DEFAULT '[]',
                    created_at REAL NOT NULL,
                    UNIQUE (turn_id, step_index)
                );
                CREATE INDEX IF NOT EXISTS agent_step_traces_turn ON agent_step_traces(turn_id, step_index ASC);

                CREATE TABLE IF NOT EXISTS memory_maintenance_health (
                    singleton_id INTEGER PRIMARY KEY CHECK (singleton_id = 1),
                    last_succeeded_at REAL,
                    consecutive_failures INTEGER NOT NULL DEFAULT 0,
                    status_kind TEXT NOT NULL DEFAULT 'healthy',
                    status_detail TEXT,
                    updated_at REAL NOT NULL
                );

                CREATE TABLE IF NOT EXISTS model_context_watermarks (
                    endpoint_key TEXT NOT NULL,
                    model_key TEXT NOT NULL,
                    min_rejected_tokens INTEGER,
                    max_accepted_tokens INTEGER,
                    effective_threshold INTEGER,
                    rejection_count INTEGER NOT NULL DEFAULT 0,
                    acceptance_count INTEGER NOT NULL DEFAULT 0,
                    updated_at REAL NOT NULL,
                    PRIMARY KEY (endpoint_key, model_key)
                );
                """)

            // Also upgrade stores whose user_version was advanced by a different branch.
            let clientColumns = try db.query("PRAGMA table_info(mcp_instances)").compactMap { $0.string("name") }
            if !clientColumns.isEmpty {
                if !clientColumns.contains("app_path") {
                    try db.execute("ALTER TABLE mcp_instances ADD COLUMN app_path TEXT")
                }
                if !clientColumns.contains("bundle_identifier") {
                    try db.execute("ALTER TABLE mcp_instances ADD COLUMN bundle_identifier TEXT")
                }
            }

            try db.execute(scriptsDDL)
            try db.execute(suspendedTasksDDL)
            if conversationsExisted {
                try db.execute(suspendedTasksCleanup)
                try db.execute("""
                    CREATE TRIGGER IF NOT EXISTS agent_turn_traces_cleanup_conversation
                    AFTER DELETE ON conversations
                    BEGIN
                        DELETE FROM agent_turn_traces WHERE conversation_id = OLD.id;
                    END;
                    """)
            }

            if !ftsExisted {
                try db.execute("""
                    INSERT INTO notepad_notes_fts(rowid, content)
                    SELECT rowid, CAST(content AS TEXT) FROM notepad_notes
                    WHERE rowid NOT IN (SELECT rowid FROM notepad_notes_fts);
                    """)
            }
        }
    }
}

/// Builds a safe query for trigram FTS. Tokens shorter than 3 characters cannot be served by
/// the trigram index; callers fall back to bounded LIKE matching for those.
public enum FTSQuery {
    public static func tokens(_ input: String) -> [String] {
        input.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { !$0.isEmpty }
    }

    public static func canUseIndex(_ tokens: [String]) -> Bool {
        !tokens.isEmpty && tokens.allSatisfy { $0.count >= 3 }
    }

    /// Quotes each token as a phrase so user input is never interpreted as FTS syntax.
    public static func match(_ tokens: [String]) -> String {
        tokens.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: " AND ")
    }

    public static func likePattern(_ token: String) -> String {
        "%" + token.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_") + "%"
    }
}

public final class LocalStore: Sendable {
    public let db: Database
    public let root: URL
    public let scriptRunHistory: ScriptRunHistoryStore
    private let settingsRev = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    public var settingsRevision: UInt64 { settingsRev.withLock { $0 } }

    public var attachmentsDirectory: URL { root.appendingPathComponent("Attachments", isDirectory: true) }
    public var clipboardDirectory: URL { root.appendingPathComponent("Clipboard", isDirectory: true) }
    public var outputDirectory: URL { root.appendingPathComponent("Output", isDirectory: true) }

    public init(root: URL) throws {
        self.root = root
        scriptRunHistory = ScriptRunHistoryStore(root: root)
        if root.standardizedFileURL.path == Self.defaultRoot.standardizedFileURL.path {
            let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: attributes)
            try FileManager.default.setAttributes(attributes, ofItemAtPath: root.path)
        }
        db = try Database(path: root.appendingPathComponent("kulahere.sqlite").path)
        try Schema.migrate(db)
        for d in [attachmentsDirectory, clipboardDirectory, outputDirectory] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
    }

    /// In-memory store for tests.
    public init(inMemoryWithRoot root: URL) throws {
        self.root = root
        scriptRunHistory = ScriptRunHistoryStore(root: root)
        db = try Database(path: ":memory:")
        try Schema.migrate(db)
    }

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KulaHere", isDirectory: true)
    }

    public static func isCorruptionError(_ error: Error) -> Bool {
        if let sqlite = error as? SQLiteError {
            return sqlite.isDatabaseCorruption
        }
        return false
    }

    /// Moves corrupted `kulahere.sqlite`, `-wal`, and `-shm` files into
    /// `<root>/CorruptedBackups/<timestamp>/` without deleting user data, then creates a fresh store.
    @discardableResult
    public static func quarantineAndRecreate(
        root: URL,
        now: Date = Date()
    ) throws -> (store: LocalStore, backupDirectory: URL) {
        let fm = FileManager.default
        let backupsRoot = root.appendingPathComponent("CorruptedBackups", isDirectory: true)
        try fm.createDirectory(at: backupsRoot, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let baseName = formatter.string(from: now)
        var backupDir = backupsRoot.appendingPathComponent(baseName, isDirectory: true)
        var suffix = 1
        while fm.fileExists(atPath: backupDir.path) {
            backupDir = backupsRoot.appendingPathComponent("\(baseName)-\(suffix)", isDirectory: true)
            suffix += 1
        }
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)

        for fileName in ["kulahere.sqlite", "kulahere.sqlite-wal", "kulahere.sqlite-shm"] {
            let source = root.appendingPathComponent(fileName)
            if fm.fileExists(atPath: source.path) {
                try fm.moveItem(at: source, to: backupDir.appendingPathComponent(fileName))
            }
        }
        let store = try LocalStore(root: root)
        return (store, backupDir)
    }

    // MARK: settings

    public func setting(_ key: String) -> String? {
        try? db.query("SELECT value FROM settings WHERE key = ?", [key]).first?.string("value")
    }

    public func setSetting(_ key: String, _ value: String?) {
        let succeeded: Bool
        if let value {
            succeeded = (try? db.run("INSERT INTO settings(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [key, value])) != nil
        } else {
            succeeded = (try? db.run("DELETE FROM settings WHERE key = ?", [key])) != nil
        }
        if succeeded, !key.hasPrefix("plugins.state.") {
            settingsRev.withLock { $0 &+= 1 }
        }
    }

    public func codableSetting<T: Decodable>(_ key: String, as: T.Type) -> T? {
        setting(key).flatMap { try? JSONDecoder().decode(T.self, from: Data($0.utf8)) }
    }

    public func setCodableSetting<T: Encodable>(_ key: String, _ value: T) {
        if let d = try? JSONEncoder().encode(value) { setSetting(key, String(decoding: d, as: UTF8.self)) }
    }

    /// Atomically persists or removes multiple setting keys inside one SQLite transaction.
    /// If any write or `beforeCommit` check throws, every change rolls back and `settingsRevision` stays unchanged.
    public func replaceSettings(
        _ updates: [(key: String, value: String?)],
        beforeCommit: (() throws -> Void)? = nil
    ) throws {
        try db.transaction {
            for (key, value) in updates {
                if let value {
                    _ = try db.run(
                        "INSERT INTO settings(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                        [key, value]
                    )
                } else {
                    _ = try db.run("DELETE FROM settings WHERE key = ?", [key])
                }
            }
            try beforeCommit?()
        }
        if updates.contains(where: { !$0.key.hasPrefix("plugins.state.") }) {
            settingsRev.withLock { $0 &+= 1 }
        }
    }
}

public enum JSONText {
    public static func encode<T: Encodable>(_ v: T) -> String {
        (try? JSONEncoder().encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }
    public static func decode<T: Decodable>(_ s: String?, as: T.Type) -> T? {
        guard let s else { return nil }
        return try? JSONDecoder().decode(T.self, from: Data(s.utf8))
    }
}

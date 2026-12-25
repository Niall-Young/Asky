import Foundation
import Contracts

// MARK: - Privacy & Secret Sanitization

/// Scrubs credentials, bearer tokens, URL query secrets, and multi-line prose so diagnostic
/// and execution-trace tables strictly persist structural telemetry without PII or API keys.
public enum TracePrivacySanitizer {
    private static let secretPatterns: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]+"#),
        try! NSRegularExpression(pattern: #"\bsk-[A-Za-z0-9_-]{8,}\b"#),
        try! NSRegularExpression(pattern: #"\bkey-[A-Za-z0-9_-]{8,}\b"#),
        try! NSRegularExpression(pattern: #"\bAIza[A-Za-z0-9_-]{16,}\b"#),
        try! NSRegularExpression(pattern: #"\bgh[pousr]_[A-Za-z0-9_]{12,}\b"#),
        try! NSRegularExpression(pattern: #"(?i)(?:api[_-]?key|access[_-]?token|secret|password|authorization)\s*[:=]\s*["']?[A-Za-z0-9._~+/=-]{6,}["']?"#),
        try! NSRegularExpression(pattern: #"(?i)([?&](?:api[_-]?key|key|token|secret|sig|signature)=)[^&\s]+"#),
        try! NSRegularExpression(pattern: #"https?://[^/\s:@]+:[^/\s@]+@"#),
    ]

    public static func redactSecrets(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var out = raw
        for regex in secretPatterns {
            let range = NSRange(location: 0, length: out.utf16.count)
            out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: "[redacted]")
        }
        return out
    }

    /// Sanitizes short identifier tokens (`model`, `rawFinishReason`, `turnEndReason`, `errorCategory`).
    /// Collapses whitespace, strips secrets, and caps length so raw user dialogue can never slip in.
    public static func sanitizeIdentifier(_ raw: String?, maxLength: Int = 96) -> String? {
        guard let raw else { return nil }
        let collapsed = redactSecrets(raw)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: "_")
        guard !collapsed.isEmpty else { return nil }
        return collapsed.count <= maxLength ? collapsed : String(collapsed.prefix(maxLength))
    }

    /// Sanitizes tool names, retaining only safe tool identifier characters (no arguments or payloads).
    public static func sanitizeToolName(_ raw: String) -> String? {
        let trimmed = redactSecrets(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("[redacted]") else { return nil }
        // Strip anything after whitespace, `(`, `{`, or `:` argument separators if a caller passed more than a name.
        let head = trimmed.prefix { ch in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "-" || ch == ".")
        }
        guard !head.isEmpty else { return nil }
        return String(head.prefix(96))
    }

    /// Sanitizes bounded diagnostic failure summaries (for background health status only, never chat transcripts).
    public static func sanitizeDiagnostic(_ raw: String, maxLength: Int = 240) -> String {
        let collapsed = redactSecrets(raw)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > maxLength else { return collapsed }
        return String(collapsed.prefix(maxLength))
    }

    /// Canonicalizes an endpoint URL/string for watermark keying while stripping credentials, query, and `/chat/completions`.
    public static func canonicalEndpointKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased() else {
            return sanitizeIdentifier(trimmed, maxLength: 160)?.lowercased() ?? ""
        }
        components.scheme = scheme
        components.host = host
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        var path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path == "chat/completions" {
            path = ""
        } else if path.hasSuffix("/chat/completions") {
            path = String(path.dropLast("/chat/completions".count))
        }
        components.path = path.isEmpty ? "" : "/" + path
        return components.string ?? "\(scheme)://\(host)"
    }
}

// MARK: - 1. Step-Boundary Turn & Step Execution Traces

public enum AgentTurnTraceStatus: String, Codable, Sendable, CaseIterable {
    case running
    case completed
    case cancelled
    case failed
}

public enum AgentStepPhase: String, Codable, Sendable, CaseIterable {
    case initial
    case continuation
    case compaction
    case correction
    case finalSummary
}

public enum AgentStepTraceStatus: String, Codable, Sendable, CaseIterable {
    case succeeded
    case failed
    case cancelled
    case interrupted
}

public struct AgentTurnTrace: Sendable, Equatable, Identifiable {
    public var id: String { turnID }
    public var turnID: String
    public var conversationID: String
    public var model: String
    public var status: AgentTurnTraceStatus
    public var turnEndReason: String
    public var stepCount: Int
    public var totalPromptTokens: Int
    public var totalCachedTokens: Int
    public var totalOutputTokens: Int
    public var totalDurationMs: Int
    public var errorCategory: String?
    public var startedAt: Date
    public var updatedAt: Date
    public var completedAt: Date?

    public init(
        turnID: String,
        conversationID: String,
        model: String,
        status: AgentTurnTraceStatus,
        turnEndReason: String,
        stepCount: Int = 0,
        totalPromptTokens: Int = 0,
        totalCachedTokens: Int = 0,
        totalOutputTokens: Int = 0,
        totalDurationMs: Int = 0,
        errorCategory: String? = nil,
        startedAt: Date,
        updatedAt: Date,
        completedAt: Date? = nil
    ) {
        self.turnID = turnID
        self.conversationID = conversationID
        self.model = model
        self.status = status
        self.turnEndReason = turnEndReason
        self.stepCount = stepCount
        self.totalPromptTokens = totalPromptTokens
        self.totalCachedTokens = totalCachedTokens
        self.totalOutputTokens = totalOutputTokens
        self.totalDurationMs = totalDurationMs
        self.errorCategory = errorCategory
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.completedAt = completedAt
    }
}

public struct AgentStepTrace: Sendable, Equatable, Identifiable {
    public var id: String
    public var turnID: String
    public var stepIndex: Int
    public var phase: AgentStepPhase
    public var status: AgentStepTraceStatus
    public var durationMs: Int
    public var rawFinishReason: String?
    public var promptTokens: Int
    public var cachedTokens: Int
    public var outputTokens: Int
    public var cumulativePromptTokens: Int
    public var cumulativeCachedTokens: Int
    public var cumulativeOutputTokens: Int
    public var toolNames: [String]
    public var createdAt: Date

    public init(
        id: String,
        turnID: String,
        stepIndex: Int,
        phase: AgentStepPhase,
        status: AgentStepTraceStatus,
        durationMs: Int,
        rawFinishReason: String? = nil,
        promptTokens: Int = 0,
        cachedTokens: Int = 0,
        outputTokens: Int = 0,
        cumulativePromptTokens: Int = 0,
        cumulativeCachedTokens: Int = 0,
        cumulativeOutputTokens: Int = 0,
        toolNames: [String] = [],
        createdAt: Date
    ) {
        self.id = id
        self.turnID = turnID
        self.stepIndex = stepIndex
        self.phase = phase
        self.status = status
        self.durationMs = durationMs
        self.rawFinishReason = rawFinishReason
        self.promptTokens = promptTokens
        self.cachedTokens = cachedTokens
        self.outputTokens = outputTokens
        self.cumulativePromptTokens = cumulativePromptTokens
        self.cumulativeCachedTokens = cumulativeCachedTokens
        self.cumulativeOutputTokens = cumulativeOutputTokens
        self.toolNames = toolNames
        self.createdAt = createdAt
    }
}

public enum AgentTraceStoreError: Error, Sendable, Equatable {
    case invalidIdentifier
    case turnNotFound(String)
}

/// Persists step-boundary turn & step telemetry into SQLite using bound parameters.
/// Stores strictly structural execution metrics (phase, duration, finish reason, token counts, tool names)
/// and NEVER stores API keys, headers, user prompts, assistant replies, or tool arguments/outputs.
public struct AgentTraceStore: Sendable {
    public static let unrecordedEndReason = "unrecorded"

    let db: Database

    public init(_ store: LocalStore) {
        db = store.db
    }

    /// Writes the initial `status = 'running'`, `turn_end_reason = 'unrecorded'` sentinel row at turn start.
    /// Idempotent if called again for an already-started `turnID`.
    @discardableResult
    public func startTurn(
        turnID: String = UUID().uuidString,
        conversationID: String,
        model: String = "",
        now: Date = Date()
    ) throws -> AgentTurnTrace {
        guard let cleanTurnID = TracePrivacySanitizer.sanitizeIdentifier(turnID, maxLength: 128),
              let cleanConversationID = TracePrivacySanitizer.sanitizeIdentifier(conversationID, maxLength: 128) else {
            throw AgentTraceStoreError.invalidIdentifier
        }
        let cleanModel = TracePrivacySanitizer.sanitizeIdentifier(model, maxLength: 96) ?? ""
        return try db.transaction {
            try db.run(
                """
                INSERT INTO agent_turn_traces(
                    turn_id, conversation_id, model, status, turn_end_reason,
                    step_count, total_prompt_tokens, total_cached_tokens, total_output_tokens, total_duration_ms,
                    error_category, started_at, updated_at, completed_at
                ) VALUES(?, ?, ?, ?, ?, 0, 0, 0, 0, 0, NULL, ?, ?, NULL)
                ON CONFLICT(turn_id) DO NOTHING
                """,
                [
                    cleanTurnID,
                    cleanConversationID,
                    cleanModel,
                    AgentTurnTraceStatus.running.rawValue,
                    Self.unrecordedEndReason,
                    now,
                    now,
                ]
            )
            return turn(turnID: cleanTurnID) ?? AgentTurnTrace(
                turnID: cleanTurnID,
                conversationID: cleanConversationID,
                model: cleanModel,
                status: .running,
                turnEndReason: Self.unrecordedEndReason,
                startedAt: now,
                updatedAt: now
            )
        }
    }

    /// Records a single execution step in real time and updates cumulative token & duration counters on the parent turn.
    @discardableResult
    public func recordStep(
        turnID: String,
        conversationID: String? = nil,
        stepIndex: Int? = nil,
        phase: AgentStepPhase,
        durationMs: Int,
        rawFinishReason: String? = nil,
        promptTokens: Int = 0,
        cachedTokens: Int = 0,
        outputTokens: Int = 0,
        cumulativePromptTokens: Int? = nil,
        cumulativeCachedTokens: Int? = nil,
        cumulativeOutputTokens: Int? = nil,
        toolNames: [String] = [],
        status: AgentStepTraceStatus = .succeeded,
        now: Date = Date()
    ) throws -> AgentStepTrace {
        guard let cleanTurnID = TracePrivacySanitizer.sanitizeIdentifier(turnID, maxLength: 128) else {
            throw AgentTraceStoreError.invalidIdentifier
        }
        let safeDuration = max(0, durationMs)
        let safePrompt = max(0, promptTokens)
        let safeCached = max(0, cachedTokens)
        let safeOutput = max(0, outputTokens)
        let cleanFinish = TracePrivacySanitizer.sanitizeIdentifier(rawFinishReason, maxLength: 64)
        let cleanTools = Array(toolNames.compactMap(TracePrivacySanitizer.sanitizeToolName).prefix(64))

        return try db.transaction {
            if turn(turnID: cleanTurnID) == nil {
                guard let conversationID else {
                    throw AgentTraceStoreError.turnNotFound(cleanTurnID)
                }
                _ = try startTurn(turnID: cleanTurnID, conversationID: conversationID, now: now)
            }

            let resolvedIndex: Int
            if let stepIndex {
                resolvedIndex = max(0, stepIndex)
            } else {
                let next = try db.scalarInt(
                    "SELECT COALESCE(MAX(step_index), -1) + 1 FROM agent_step_traces WHERE turn_id = ?",
                    [cleanTurnID]
                )
                resolvedIndex = max(0, next)
            }

            let priorTotalsRow = try db.query(
                """
                SELECT
                    COALESCE(SUM(prompt_tokens), 0) AS sum_prompt,
                    COALESCE(SUM(cached_tokens), 0) AS sum_cached,
                    COALESCE(SUM(output_tokens), 0) AS sum_output
                FROM agent_step_traces
                WHERE turn_id = ? AND step_index < ?
                """,
                [cleanTurnID, resolvedIndex]
            ).first

            let priorPrompt = priorTotalsRow?.int("sum_prompt") ?? 0
            let priorCached = priorTotalsRow?.int("sum_cached") ?? 0
            let priorOutput = priorTotalsRow?.int("sum_output") ?? 0

            let cumPrompt = max(safePrompt, cumulativePromptTokens ?? (priorPrompt + safePrompt))
            let cumCached = max(safeCached, cumulativeCachedTokens ?? (priorCached + safeCached))
            let cumOutput = max(safeOutput, cumulativeOutputTokens ?? (priorOutput + safeOutput))

            let stepID = "\(cleanTurnID):\(resolvedIndex)"
            try db.run(
                """
                INSERT INTO agent_step_traces(
                    id, turn_id, step_index, phase, status, duration_ms, raw_finish_reason,
                    prompt_tokens, cached_tokens, output_tokens,
                    cumulative_prompt_tokens, cumulative_cached_tokens, cumulative_output_tokens,
                    tool_names_json, created_at
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(turn_id, step_index) DO UPDATE SET
                    phase = excluded.phase,
                    status = excluded.status,
                    duration_ms = excluded.duration_ms,
                    raw_finish_reason = excluded.raw_finish_reason,
                    prompt_tokens = excluded.prompt_tokens,
                    cached_tokens = excluded.cached_tokens,
                    output_tokens = excluded.output_tokens,
                    cumulative_prompt_tokens = excluded.cumulative_prompt_tokens,
                    cumulative_cached_tokens = excluded.cumulative_cached_tokens,
                    cumulative_output_tokens = excluded.cumulative_output_tokens,
                    tool_names_json = excluded.tool_names_json
                """,
                [
                    stepID,
                    cleanTurnID,
                    resolvedIndex,
                    phase.rawValue,
                    status.rawValue,
                    safeDuration,
                    cleanFinish,
                    safePrompt,
                    safeCached,
                    safeOutput,
                    cumPrompt,
                    cumCached,
                    cumOutput,
                    JSONText.encode(cleanTools),
                    now,
                ]
            )

            let aggRow = try db.query(
                """
                SELECT
                    COUNT(*) AS step_count,
                    COALESCE(MAX(cumulative_prompt_tokens), 0) AS max_cum_prompt,
                    COALESCE(MAX(cumulative_cached_tokens), 0) AS max_cum_cached,
                    COALESCE(MAX(cumulative_output_tokens), 0) AS max_cum_output,
                    COALESCE(SUM(duration_ms), 0) AS sum_duration
                FROM agent_step_traces
                WHERE turn_id = ?
                """,
                [cleanTurnID]
            ).first

            try db.run(
                """
                UPDATE agent_turn_traces SET
                    step_count = ?,
                    total_prompt_tokens = ?,
                    total_cached_tokens = ?,
                    total_output_tokens = ?,
                    total_duration_ms = ?,
                    updated_at = ?
                WHERE turn_id = ?
                """,
                [
                    aggRow?.int("step_count") ?? 1,
                    aggRow?.int("max_cum_prompt") ?? cumPrompt,
                    aggRow?.int("max_cum_cached") ?? cumCached,
                    aggRow?.int("max_cum_output") ?? cumOutput,
                    aggRow?.int("sum_duration") ?? safeDuration,
                    now,
                    cleanTurnID,
                ]
            )

            return AgentStepTrace(
                id: stepID,
                turnID: cleanTurnID,
                stepIndex: resolvedIndex,
                phase: phase,
                status: status,
                durationMs: safeDuration,
                rawFinishReason: cleanFinish,
                promptTokens: safePrompt,
                cachedTokens: safeCached,
                outputTokens: safeOutput,
                cumulativePromptTokens: cumPrompt,
                cumulativeCachedTokens: cumCached,
                cumulativeOutputTokens: cumOutput,
                toolNames: cleanTools,
                createdAt: now
            )
        }
    }

    /// Idempotently finalizes a turn (`completed`, `cancelled`, or `failed`), overwriting the `'running'` / `'unrecorded'`
    /// sentinel row. Once a turn has entered a terminal status (`completed`/`cancelled`/`failed`), duplicate or late
    /// teardown calls preserve the recorded terminal state and `completedAt` timestamp without failing.
    @discardableResult
    public func finalizeTurn(
        turnID: String,
        status: AgentTurnTraceStatus,
        endReason: String? = nil,
        errorCategory: String? = nil,
        now: Date = Date()
    ) throws -> AgentTurnTrace? {
        guard let cleanTurnID = TracePrivacySanitizer.sanitizeIdentifier(turnID, maxLength: 128) else {
            return nil
        }
        let terminalStatus: AgentTurnTraceStatus = (status == .running) ? .completed : status
        let cleanReason = TracePrivacySanitizer.sanitizeIdentifier(endReason, maxLength: 64) ?? terminalStatus.rawValue
        let cleanError = TracePrivacySanitizer.sanitizeIdentifier(errorCategory, maxLength: 64)

        return try db.transaction {
            guard let existing = turn(turnID: cleanTurnID) else { return nil }
            guard existing.status == .running else {
                // Terminal state is already finalized; idempotent replay leaves it intact.
                return existing
            }
            try db.run(
                """
                UPDATE agent_turn_traces SET
                    status = ?,
                    turn_end_reason = ?,
                    error_category = COALESCE(?, error_category),
                    updated_at = ?,
                    completed_at = COALESCE(completed_at, ?)
                WHERE turn_id = ? AND status = ?
                """,
                [
                    terminalStatus.rawValue,
                    cleanReason,
                    cleanError,
                    now,
                    now,
                    cleanTurnID,
                    AgentTurnTraceStatus.running.rawValue,
                ]
            )
            return turn(turnID: cleanTurnID)
        }
    }

    public func turn(turnID: String) -> AgentTurnTrace? {
        guard let cleanTurnID = TracePrivacySanitizer.sanitizeIdentifier(turnID, maxLength: 128) else { return nil }
        return (try? db.query("SELECT * FROM agent_turn_traces WHERE turn_id = ? LIMIT 1", [cleanTurnID]))?
            .first.map(Self.decodeTurn)
    }

    public func steps(turnID: String) -> [AgentStepTrace] {
        guard let cleanTurnID = TracePrivacySanitizer.sanitizeIdentifier(turnID, maxLength: 128) else { return [] }
        let rows = (try? db.query(
            "SELECT * FROM agent_step_traces WHERE turn_id = ? ORDER BY step_index ASC",
            [cleanTurnID]
        )) ?? []
        return rows.map(Self.decodeStep)
    }

    public func turns(conversationID: String, limit: Int = 50) -> [AgentTurnTrace] {
        guard limit > 0,
              let cleanConversationID = TracePrivacySanitizer.sanitizeIdentifier(conversationID, maxLength: 128) else {
            return []
        }
        let rows = (try? db.query(
            "SELECT * FROM agent_turn_traces WHERE conversation_id = ? ORDER BY started_at DESC, turn_id DESC LIMIT ?",
            [cleanConversationID, min(limit, 500)]
        )) ?? []
        return rows.map(Self.decodeTurn)
    }

    /// Returns sentinel rows that never reached `finalizeTurn` (e.g. interrupted by force-quit or crash).
    public func unrecordedTurns(limit: Int = 50) -> [AgentTurnTrace] {
        guard limit > 0 else { return [] }
        let rows = (try? db.query(
            """
            SELECT * FROM agent_turn_traces
            WHERE status = ? AND turn_end_reason = ?
            ORDER BY started_at DESC LIMIT ?
            """,
            [AgentTurnTraceStatus.running.rawValue, Self.unrecordedEndReason, min(limit, 500)]
        )) ?? []
        return rows.map(Self.decodeTurn)
    }

    /// Explicitly removes all turn and step traces for a conversation (in addition to the SQLite `AFTER DELETE ON conversations` trigger).
    @discardableResult
    public func deleteTraces(conversationID: String) throws -> Int {
        guard let cleanConversationID = TracePrivacySanitizer.sanitizeIdentifier(conversationID, maxLength: 128) else {
            return 0
        }
        return try db.run("DELETE FROM agent_turn_traces WHERE conversation_id = ?", [cleanConversationID])
    }

    /// Removes a specific turn trace and cascades to its step traces.
    @discardableResult
    public func deleteTurn(turnID: String) throws -> Int {
        guard let cleanTurnID = TracePrivacySanitizer.sanitizeIdentifier(turnID, maxLength: 128) else {
            return 0
        }
        return try db.run("DELETE FROM agent_turn_traces WHERE turn_id = ?", [cleanTurnID])
    }

    /// Clears all stored turn and step traces (e.g. when clearing all history).
    @discardableResult
    public func deleteAllTraces() throws -> Int {
        try db.run("DELETE FROM agent_turn_traces")
    }

    private static func decodeTurn(_ row: Row) -> AgentTurnTrace {
        AgentTurnTrace(
            turnID: row.string("turn_id") ?? "",
            conversationID: row.string("conversation_id") ?? "",
            model: row.string("model") ?? "",
            status: AgentTurnTraceStatus(rawValue: row.string("status") ?? "") ?? .running,
            turnEndReason: row.string("turn_end_reason") ?? unrecordedEndReason,
            stepCount: row.int("step_count") ?? 0,
            totalPromptTokens: row.int("total_prompt_tokens") ?? 0,
            totalCachedTokens: row.int("total_cached_tokens") ?? 0,
            totalOutputTokens: row.int("total_output_tokens") ?? 0,
            totalDurationMs: row.int("total_duration_ms") ?? 0,
            errorCategory: row.string("error_category"),
            startedAt: row.date("started_at") ?? .distantPast,
            updatedAt: row.date("updated_at") ?? .distantPast,
            completedAt: row.date("completed_at")
        )
    }

    private static func decodeStep(_ row: Row) -> AgentStepTrace {
        let tools = JSONText.decode(row.string("tool_names_json"), as: [String].self) ?? []
        return AgentStepTrace(
            id: row.string("id") ?? "",
            turnID: row.string("turn_id") ?? "",
            stepIndex: row.int("step_index") ?? 0,
            phase: AgentStepPhase(rawValue: row.string("phase") ?? "") ?? .initial,
            status: AgentStepTraceStatus(rawValue: row.string("status") ?? "") ?? .succeeded,
            durationMs: row.int("duration_ms") ?? 0,
            rawFinishReason: row.string("raw_finish_reason"),
            promptTokens: row.int("prompt_tokens") ?? 0,
            cachedTokens: row.int("cached_tokens") ?? 0,
            outputTokens: row.int("output_tokens") ?? 0,
            cumulativePromptTokens: row.int("cumulative_prompt_tokens") ?? 0,
            cumulativeCachedTokens: row.int("cumulative_cached_tokens") ?? 0,
            cumulativeOutputTokens: row.int("cumulative_output_tokens") ?? 0,
            toolNames: tools,
            createdAt: row.date("created_at") ?? .distantPast
        )
    }
}

// MARK: - 2. Background Memory Maintenance Health Store

public enum MemoryMaintenanceReason: Sendable, Equatable {
    case healthy
    case keychainInteractionBlocked
    case missingModelConfig
    case requestFailed(String)

    fileprivate var rawKind: String {
        switch self {
        case .healthy: "healthy"
        case .keychainInteractionBlocked: "keychainInteractionBlocked"
        case .missingModelConfig: "missingModelConfig"
        case .requestFailed: "requestFailed"
        }
    }

    fileprivate var rawDetail: String? {
        switch self {
        case .healthy, .keychainInteractionBlocked, .missingModelConfig:
            return nil
        case .requestFailed(let message):
            let sanitized = TracePrivacySanitizer.sanitizeDiagnostic(message)
            return sanitized.isEmpty ? "request_failed" : sanitized
        }
    }

    fileprivate static func decode(kind: String?, detail: String?) -> MemoryMaintenanceReason {
        switch kind {
        case "keychainInteractionBlocked":
            return .keychainInteractionBlocked
        case "missingModelConfig":
            return .missingModelConfig
        case "requestFailed":
            return .requestFailed(detail ?? "request_failed")
        default:
            return .healthy
        }
    }
}

public struct MemoryMaintenanceHealth: Sendable, Equatable {
    public var lastExtractionSucceededAt: Date?
    public var pendingQueueCount: Int
    public var consecutiveFailures: Int
    public var lastReason: MemoryMaintenanceReason
    public var updatedAt: Date?

    public init(
        lastExtractionSucceededAt: Date? = nil,
        pendingQueueCount: Int = 0,
        consecutiveFailures: Int = 0,
        lastReason: MemoryMaintenanceReason = .healthy,
        updatedAt: Date? = nil
    ) {
        self.lastExtractionSucceededAt = lastExtractionSucceededAt
        self.pendingQueueCount = pendingQueueCount
        self.consecutiveFailures = consecutiveFailures
        self.lastReason = lastReason
        self.updatedAt = updatedAt
    }
}

/// Tracks background memory extraction health so Settings can surface actionable diagnostics
/// instead of silently stalling when Keychain interaction is blocked or requests fail.
public struct MemoryMaintenanceHealthStore: Sendable {
    public typealias Reason = MemoryMaintenanceReason
    public typealias Snapshot = MemoryMaintenanceHealth

    let db: Database

    public init(_ store: LocalStore) {
        db = store.db
    }

    /// Reads the current persisted health state alongside the live `extraction_queue` depth.
    public func snapshot() -> MemoryMaintenanceHealth {
        let queueCount = (try? db.scalarInt(
            """
            SELECT COUNT(*) FROM extraction_queue q
            WHERE NOT EXISTS (SELECT 1 FROM deletion_markers d WHERE d.source_id = q.source_id)
            """
        )) ?? 0

        let row = (try? db.query("SELECT * FROM memory_maintenance_health WHERE singleton_id = 1 LIMIT 1"))?.first
        let fallbackLastRun = (try? db.query("SELECT value FROM settings WHERE key = ?", ["memory.extract.last"]))?
            .first?.string("value")
            .flatMap(Double.init)
            .map(Date.init(timeIntervalSince1970:))

        guard let row else {
            return MemoryMaintenanceHealth(
                lastExtractionSucceededAt: fallbackLastRun,
                pendingQueueCount: queueCount,
                consecutiveFailures: 0,
                lastReason: .healthy,
                updatedAt: nil
            )
        }

        return MemoryMaintenanceHealth(
            lastExtractionSucceededAt: row.date("last_succeeded_at") ?? fallbackLastRun,
            pendingQueueCount: queueCount,
            consecutiveFailures: max(0, row.int("consecutive_failures") ?? 0),
            lastReason: MemoryMaintenanceReason.decode(
                kind: row.string("status_kind"),
                detail: row.string("status_detail")
            ),
            updatedAt: row.date("updated_at")
        )
    }

    /// Records a successful extraction pass, resetting consecutive failures and marking status `.healthy`.
    public func recordSuccess(now: Date = Date()) throws {
        try db.run(
            """
            INSERT INTO memory_maintenance_health(
                singleton_id, last_succeeded_at, consecutive_failures, status_kind, status_detail, updated_at
            ) VALUES(1, ?, 0, ?, NULL, ?)
            ON CONFLICT(singleton_id) DO UPDATE SET
                last_succeeded_at = excluded.last_succeeded_at,
                consecutive_failures = 0,
                status_kind = excluded.status_kind,
                status_detail = NULL,
                updated_at = excluded.updated_at
            """,
            [now, MemoryMaintenanceReason.healthy.rawKind, now]
        )
    }

    /// Records a skipped or failed background extraction attempt (`.keychainInteractionBlocked`,
    /// `.missingModelConfig`, `.requestFailed(...)`, or `.healthy`), incrementing `consecutiveFailures` on non-healthy reasons.
    public func recordStatus(_ reason: MemoryMaintenanceReason, now: Date = Date()) throws {
        if reason == .healthy {
            try db.run(
                """
                INSERT INTO memory_maintenance_health(
                    singleton_id, last_succeeded_at, consecutive_failures, status_kind, status_detail, updated_at
                ) VALUES(1, NULL, 0, ?, NULL, ?)
                ON CONFLICT(singleton_id) DO UPDATE SET
                    consecutive_failures = 0,
                    status_kind = excluded.status_kind,
                    status_detail = NULL,
                    updated_at = excluded.updated_at
                """,
                [reason.rawKind, now]
            )
            return
        }
        try db.run(
            """
            INSERT INTO memory_maintenance_health(
                singleton_id, last_succeeded_at, consecutive_failures, status_kind, status_detail, updated_at
            ) VALUES(1, NULL, 1, ?, ?, ?)
            ON CONFLICT(singleton_id) DO UPDATE SET
                consecutive_failures = memory_maintenance_health.consecutive_failures + 1,
                status_kind = excluded.status_kind,
                status_detail = excluded.status_detail,
                updated_at = excluded.updated_at
            """,
            [reason.rawKind, reason.rawDetail, now]
        )
    }

    public func reset() throws {
        try db.run("DELETE FROM memory_maintenance_health")
    }
}

// MARK: - 3. Adaptive Model Context Watermark Store

public struct ModelContextWatermark: Sendable, Equatable {
    public var endpointKey: String
    public var modelKey: String
    public var minRejectedTokens: Int?
    public var maxAcceptedTokens: Int?
    public var effectiveThreshold: Int?
    public var rejectionCount: Int
    public var acceptanceCount: Int
    public var updatedAt: Date
}

/// Learns real context window limits dynamically per `(baseURL, model)` pair from runtime
/// token rejections (`contextTooLong`) and successful prompt token acceptances.
public struct ModelContextWatermarkStore: Sendable {
    /// Leaves 15% headroom below a rejected prompt size for completion output and tool schemas.
    public static let rejectionSafetyFactor: Double = 0.85
    /// Gentle upward factor when proven accepted prompts exceed a conservative default threshold with no rejection ceiling.
    public static let acceptanceGrowthFactor: Double = 0.90
    /// Hard floor so anomalous token reports can never starve compaction into an unusable tiny window.
    public static let minimumThreshold: Int = 2_048

    let db: Database

    public init(_ store: LocalStore) {
        db = store.db
    }

    private static func normalizedKeys(endpoint: String, model: String) -> (endpointKey: String, modelKey: String)? {
        let e = TracePrivacySanitizer.canonicalEndpointKey(endpoint)
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !e.isEmpty, !m.isEmpty else { return nil }
        return (e, String(m.prefix(128)))
    }

    /// Records a `contextTooLong` rejection at `promptTokens`, immediately lowering the learned compaction threshold
    /// to `max(minimumThreshold, Int(promptTokens * 0.85))`.
    public func recordRejection(endpoint: String, model: String, promptTokens: Int, now: Date = Date()) throws {
        guard promptTokens > 0, let keys = Self.normalizedKeys(endpoint: endpoint, model: model) else { return }
        let candidateThreshold = max(
            Self.minimumThreshold,
            Int((Double(promptTokens) * Self.rejectionSafetyFactor).rounded(.down))
        )
        try db.transaction {
            let existing = watermark(endpointKey: keys.endpointKey, modelKey: keys.modelKey)
            let newMinRejected = existing?.minRejectedTokens.map { min($0, promptTokens) } ?? promptTokens
            let newEffective = existing?.effectiveThreshold.map { min($0, candidateThreshold) } ?? candidateThreshold
            let clampedAccepted = existing?.maxAcceptedTokens.flatMap { accepted in
                accepted >= promptTokens ? max(0, promptTokens - 1) : accepted
            }
            try db.run(
                """
                INSERT INTO model_context_watermarks(
                    endpoint_key, model_key, min_rejected_tokens, max_accepted_tokens,
                    effective_threshold, rejection_count, acceptance_count, updated_at
                ) VALUES(?, ?, ?, ?, ?, 1, 0, ?)
                ON CONFLICT(endpoint_key, model_key) DO UPDATE SET
                    min_rejected_tokens = ?,
                    max_accepted_tokens = ?,
                    effective_threshold = ?,
                    rejection_count = model_context_watermarks.rejection_count + 1,
                    updated_at = excluded.updated_at
                """,
                [
                    keys.endpointKey,
                    keys.modelKey,
                    newMinRejected,
                    clampedAccepted,
                    newEffective,
                    now,
                    newMinRejected,
                    clampedAccepted,
                    newEffective,
                ]
            )
        }
    }

    public func recordRejection(endpoint: URL, model: String, promptTokens: Int, now: Date = Date()) throws {
        try recordRejection(endpoint: endpoint.absoluteString, model: model, promptTokens: promptTokens, now: now)
    }

    /// Records a successfully accepted prompt of `promptTokens`.
    /// If a provider later accepts a prompt at or above a prior `minRejectedTokens` ceiling (e.g. model upgraded),
    /// clears the stale rejection ceiling so the model is no longer artificially constrained.
    public func recordAcceptance(endpoint: String, model: String, promptTokens: Int, now: Date = Date()) throws {
        guard promptTokens > 0, let keys = Self.normalizedKeys(endpoint: endpoint, model: model) else { return }
        try db.transaction {
            let existing = watermark(endpointKey: keys.endpointKey, modelKey: keys.modelKey)
            let newMaxAccepted = max(existing?.maxAcceptedTokens ?? 0, promptTokens)
            var newMinRejected = existing?.minRejectedTokens
            var newEffective = existing?.effectiveThreshold

            if let minRejected = newMinRejected, promptTokens >= minRejected {
                // The endpoint accepted >= the previous rejection point; lift the outdated ceiling.
                newMinRejected = nil
                newEffective = max(
                    Self.minimumThreshold,
                    Int((Double(newMaxAccepted) * Self.acceptanceGrowthFactor).rounded(.down))
                )
            }

            try db.run(
                """
                INSERT INTO model_context_watermarks(
                    endpoint_key, model_key, min_rejected_tokens, max_accepted_tokens,
                    effective_threshold, rejection_count, acceptance_count, updated_at
                ) VALUES(?, ?, ?, ?, ?, 0, 1, ?)
                ON CONFLICT(endpoint_key, model_key) DO UPDATE SET
                    min_rejected_tokens = ?,
                    max_accepted_tokens = ?,
                    effective_threshold = ?,
                    acceptance_count = model_context_watermarks.acceptance_count + 1,
                    updated_at = excluded.updated_at
                """,
                [
                    keys.endpointKey,
                    keys.modelKey,
                    newMinRejected,
                    newMaxAccepted,
                    newEffective,
                    now,
                    newMinRejected,
                    newMaxAccepted,
                    newEffective,
                ]
            )
        }
    }

    public func recordAcceptance(endpoint: URL, model: String, promptTokens: Int, now: Date = Date()) throws {
        try recordAcceptance(endpoint: endpoint.absoluteString, model: model, promptTokens: promptTokens, now: now)
    }

    /// Computes the effective compaction threshold for `(endpoint, model)`:
    /// - When a rejection ceiling is active, returns `min(defaultThreshold, learnedThreshold)` (clamped >= `minimumThreshold`).
    /// - When no rejection has occurred, keeps `defaultThreshold` unless proven accepted prompts safely support a larger threshold.
    public func effectiveCompactionThreshold(endpoint: String, model: String, defaultThreshold: Int) -> Int {
        let safeDefault = max(Self.minimumThreshold, defaultThreshold)
        guard let keys = Self.normalizedKeys(endpoint: endpoint, model: model),
              let record = watermark(endpointKey: keys.endpointKey, modelKey: keys.modelKey) else {
            return safeDefault
        }
        if let rejected = record.minRejectedTokens {
            let ceiling = record.effectiveThreshold ?? Int((Double(rejected) * Self.rejectionSafetyFactor).rounded(.down))
            return max(Self.minimumThreshold, min(safeDefault, ceiling))
        }
        if let maxAccepted = record.maxAcceptedTokens {
            let proven = Int((Double(maxAccepted) * Self.acceptanceGrowthFactor).rounded(.down))
            if proven > safeDefault {
                return proven
            }
        }
        if let effective = record.effectiveThreshold, effective > safeDefault {
            return effective
        }
        return safeDefault
    }

    public func effectiveCompactionThreshold(endpoint: URL, model: String, defaultThreshold: Int) -> Int {
        effectiveCompactionThreshold(endpoint: endpoint.absoluteString, model: model, defaultThreshold: defaultThreshold)
    }

    public func watermark(endpoint: String, model: String) -> ModelContextWatermark? {
        guard let keys = Self.normalizedKeys(endpoint: endpoint, model: model) else { return nil }
        return watermark(endpointKey: keys.endpointKey, modelKey: keys.modelKey)
    }

    private func watermark(endpointKey: String, modelKey: String) -> ModelContextWatermark? {
        guard let row = (try? db.query(
            "SELECT * FROM model_context_watermarks WHERE endpoint_key = ? AND model_key = ? LIMIT 1",
            [endpointKey, modelKey]
        ))?.first else {
            return nil
        }
        return ModelContextWatermark(
            endpointKey: row.string("endpoint_key") ?? endpointKey,
            modelKey: row.string("model_key") ?? modelKey,
            minRejectedTokens: row.int("min_rejected_tokens"),
            maxAcceptedTokens: row.int("max_accepted_tokens"),
            effectiveThreshold: row.int("effective_threshold"),
            rejectionCount: row.int("rejection_count") ?? 0,
            acceptanceCount: row.int("acceptance_count") ?? 0,
            updatedAt: row.date("updated_at") ?? .distantPast
        )
    }
}

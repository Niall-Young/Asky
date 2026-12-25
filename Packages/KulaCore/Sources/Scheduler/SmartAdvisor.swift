import Foundation
import os
import Contracts
import ToolService

public typealias TaskSnapshot = Contracts.TaskSnapshot

/// Everything the advisor may look at. Callers pass only sources the user allowed for AI use.
public struct AdvisorInput: Sendable {
    public var events: [EventSnapshot]
    public var tasks: [TaskSnapshot]
    public var memories: [ContextSnippet]
    /// Open items `MessageTriage` kept from Messages history. Empty unless the user opted in.
    public var messages: [MessageNote]
    /// Titles of suggestions the user already saw or handled recently, so the model does not repeat them.
    public var recentSuggestions: [String]
    public var now: Date
    public init(events: [EventSnapshot], tasks: [TaskSnapshot], memories: [ContextSnippet],
                messages: [MessageNote] = [], recentSuggestions: [String] = [], now: Date) {
        self.events = events
        self.tasks = tasks
        self.memories = memories
        self.messages = messages
        self.recentSuggestions = recentSuggestions
        self.now = now
    }

    /// Stable digest of the input; unchanged context does not need another model call.
    public var fingerprint: String {
        var h = StableHasher()
        for e in events.sorted(by: { $0.id < $1.id }) { h.add("e|\(e.id)|\(e.title)|\(e.fingerprint)") }
        for t in tasks.sorted(by: { $0.id < $1.id }) { h.add("t|\(t.id)|\(t.title)|\(t.due?.timeIntervalSince1970 ?? 0)") }
        for m in memories.sorted(by: { $0.sourceID < $1.sourceID }) { h.add("m|\(m.sourceID)|\(m.text)") }
        for s in messages.sorted(by: { $0.id < $1.id }) { h.add("s|\(s.id)|\(References.Ref.message(s).fingerprint)") }
        return h.hex
    }
}

/// Asks the configured model which items genuinely need the user's attention, then validates every answer
/// against the input: no evidence, unknown references or out-of-range times means the suggestion is dropped.
public struct SmartAdvisor: Sendable {
    public typealias Complete = @Sendable (_ system: String, _ user: String) async throws -> String

    public var maxSuggestions = 3
    public var horizon: TimeInterval = 7 * 24 * 3600
    public var calendar: Calendar
    let complete: Complete

    public init(calendar: Calendar = .current, complete: @escaping Complete) {
        self.calendar = calendar
        self.complete = complete
    }

    public func suggest(_ input: AdvisorInput) async throws -> [ReminderPlan] {
        let refs = References(input)
        guard !refs.isEmpty else { return [] }
        let reply = try await complete(Self.systemPrompt, prompt(input, refs))
        return plans(from: reply, input: input, refs: refs)
    }

    static let systemPrompt = """
        你是用户的私人助理，负责判断哪些事情值得主动提醒。你会看到用户未来几天的日程、未完成的待办、已授权的记忆，以及（如果用户开启）从近期短信和 iMessage 中摘出的待处理事项。

        只提醒日历和提醒事项本身做不到的事，例如：
        - 需要提前准备的事项：会前材料、礼物、订票、预约、带证件或物品；
        - 日程、待办与记忆之间的关联或矛盾：截止日期前已被日程排满、记忆里提过的事与某个日程有关、承诺过的事还没有对应待办；
        - 临近截止却没有安排时间的待办；
        - 短信中的明确预约、会议或出行尚未加入日程：尽早建议创建日程，不要等到开始时才提醒；
        - 短信事项里需要用户行动、且日程或待办里还没有对应安排的事：别人的请求或约定、用户答应过的事、取件/缴费/预约/改期等通知。

        不要做这些事：
        - 重复“某日程即将开始”这类普通提醒，系统日历已经会提醒；
        - 编造没有依据的信息，例如天气、路况、到货时间、对方的偏好；
        - 提醒广告、营销、群聊闲聊、已经处理完的事（短信事项如果日程或待办表明已安排、已完成或已过期，就不要提醒），或在提醒中复述验证码、账号等敏感内容；
        - 为了凑数给出建议。没有真正值得提醒的事时，返回空数组。

        只输出一个 JSON 对象，不要其他文字：
        {"suggestions":[{"anchor":"E1","title":"不超过20字","body":"不超过80字，说清为什么和建议做什么","fire_at":"ISO8601 带时区，建议在需要行动的合适时间","evidence":["E1","M2"]}]}
        anchor 和 evidence 只能使用输入中出现的编号（E 日程、T 待办、M 记忆、S 短信事项），anchor 不能是 M，evidence 至少包含 anchor。最多 3 条。
        """

    func prompt(_ input: AdvisorInput, _ refs: References) -> String {
        let f = Self.formatter(calendar)
        var lines = ["当前时间：\(f.string(from: input.now))", "", "日程："]
        lines += refs.events.isEmpty ? ["（无）"] : refs.events.map { alias, e in
            let time = e.isAllDay ? "\(Self.day(calendar).string(from: e.start)) 全天" : "\(f.string(from: e.start)) – \(f.string(from: e.end))"
            return "\(alias) \(time) \(e.title)" + (e.location.map { $0.isEmpty ? "" : " @\($0)" } ?? "")
        }
        lines += ["", "待办："]
        lines += refs.tasks.isEmpty ? ["（无）"] : refs.tasks.map { alias, t in
            "\(alias) \(t.title)" + (t.due.map { "（截止 \(f.string(from: $0))）" } ?? "") + (t.list.isEmpty ? "" : " [\(t.list)]")
        }
        lines += ["", "记忆："]
        lines += refs.memories.isEmpty ? ["（无）"] : refs.memories.map { alias, m in "\(alias) \(m.text)" }
        if !refs.messages.isEmpty {
            lines += ["", "短信事项（从近期短信中摘出）："]
            lines += refs.messages.map { alias, n in
                "\(alias) \(f.string(from: n.date)) \(n.sender)：\(n.summary)" + (n.due.map { "（截止 \(f.string(from: $0))）" } ?? "")
                    + (n.calendarDraft.map { "（待创建日程：\($0.title)，开始 \(f.string(from: $0.start))）" } ?? "")
            }
        }
        if !input.recentSuggestions.isEmpty {
            lines += ["", "最近已经提醒过（不要重复）："] + input.recentSuggestions.map { "- \($0)" }
        }
        return lines.joined(separator: "\n")
    }

    func plans(from reply: String, input: AdvisorInput, refs: References) -> [ReminderPlan] {
        guard let data = Self.jsonObject(in: reply).data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Reply.self, from: data) else { return [] }
        let latest = input.now.addingTimeInterval(horizon)
        var out: [ReminderPlan] = []
        for s in decoded.suggestions {
            guard out.count < maxSuggestions, let anchor = refs.ref(s.anchor), anchor.canAnchor else { continue }
            let title = s.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = s.body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, !body.isEmpty, let fire = Self.parseDate(s.fire_at) else { continue }
            var cited = [s.anchor] + (s.evidence ?? [])
            cited = cited.reduce(into: []) { if refs.ref($1) != nil && !$0.contains($1) { $0.append($1) } }
            // Never later than the anchored event itself, never in the past or beyond the horizon.
            var fireDate = max(input.now, fire)
            if case .event(let e) = anchor { fireDate = min(fireDate, e.start) }
            guard fireDate <= latest, out.allSatisfy({ $0.eventID != anchor.key }) else { continue }
            if case .message(let note) = anchor, let draft = note.calendarDraft,
               (!draft.isValid(at: input.now) || draft.matchingEvent(in: input.events) != nil) { continue }
            out.append(ReminderPlan(eventID: anchor.key, reason: .insight, title: String(title.prefix(40)),
                                    body: String(body.prefix(200)),
                                    evidence: cited.compactMap { refs.ref($0)?.key } + cited.compactMap { refs.describe($0) },
                                    fireDate: fireDate, eventFingerprint: anchor.fingerprint))
        }
        return out
    }

    public static func matchesMessage(_ note: MessageNote, plan: ReminderPlan) -> Bool {
        plan.eventID == References.Ref.message(note).key && plan.eventFingerprint == References.Ref.message(note).fingerprint
    }

    /// An explicit appointment needs no second model decision to offer a calendar draft.
    public static func calendarSuggestions(in input: AdvisorInput) -> [ReminderPlan] {
        var seen = Set<String>()
        return input.messages.sorted { $0.date > $1.date }.compactMap { note in
            guard let draft = note.calendarDraft, draft.isValid(at: input.now),
                  draft.start <= input.now.addingTimeInterval(7 * 86400),
                  draft.matchingEvent(in: input.events) == nil else { return nil }
            let key = draft.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                + "|\(Int(draft.start.timeIntervalSince1970 / 60))"
            guard seen.insert(key).inserted else { return nil }
            let anchor = References.Ref.message(note)
            return ReminderPlan(eventID: anchor.key, reason: .insight, title: CoreLocalization.format("待添加日程：%@", String(describing: draft.title)),
                body: note.summary, evidence: [anchor.key, CoreLocalization.format("短信（%@）：%@", note.sender, note.summary)],
                fireDate: input.now, eventFingerprint: anchor.fingerprint)
        }
    }

    /// Cached suggestions stay valid only while their anchor still exists unchanged in the current input.
    public static func stillValid(_ plans: [ReminderPlan], in input: AdvisorInput) -> [ReminderPlan] {
        let refs = References(input)
        let anchors = refs.events.map { References.Ref.event($0.1) } + refs.tasks.map { .task($0.1) } + refs.messages.map { .message($0.1) }
        let live = Dictionary(anchors.map { ($0.key, $0.fingerprint) },
                              uniquingKeysWith: { a, _ in a })
        return plans.filter { plan in
            guard plan.reason == .insight, live[plan.eventID] == plan.eventFingerprint else { return false }
            if let note = input.messages.first(where: { "message:\($0.id)" == plan.eventID }), let draft = note.calendarDraft {
                return draft.isValid(at: input.now) && draft.matchingEvent(in: input.events) == nil
            }
            return true
        }
    }

    // MARK: Parsing

    struct Reply: Decodable {
        struct Suggestion: Decodable {
            var anchor: String
            var title: String
            var body: String
            var fire_at: String
            var evidence: [String]?
        }
        var suggestions: [Suggestion]
    }

    /// Tolerates code fences or prose around the object.
    static func jsonObject(in text: String) -> String {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return text }
        return String(text[start...end])
    }

    static func parseDate(_ s: String) -> Date? {
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso.date(from: s)
    }

    static func formatter(_ cal: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = cal
        f.timeZone = cal.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd EEE HH:mm xxx"
        return f
    }

    static func day(_ cal: Calendar) -> DateFormatter {
        let f = formatter(cal)
        f.dateFormat = "yyyy-MM-dd EEE"
        return f
    }
}

/// Short aliases (E1, T1, M1) so the model never has to echo long system identifiers.
struct References {
    enum Ref {
        case event(EventSnapshot), task(TaskSnapshot), memory(ContextSnippet), message(MessageNote)

        /// Memories only support a suggestion; they change too rarely to be its trigger.
        var canAnchor: Bool { if case .memory = self { false } else { true } }

        var key: String {
            switch self {
            case .event(let e): "event:\(e.id)"
            case .task(let t): "task:\(t.id)"
            case .memory(let m): m.sourceID
            case .message(let m): "message:\(m.id)"
            }
        }

        var fingerprint: String {
            switch self {
            case .event(let e): e.fingerprint
            case .task(let t): "\(t.title)|\(t.due?.timeIntervalSince1970 ?? 0)"
            case .memory(let m): m.text
            case .message(let n): "\(n.summary)|\(n.due?.timeIntervalSince1970 ?? 0)|\(n.calendarDraft.map { $0.arguments.canonicalData().base64EncodedString() } ?? "")"
            }
        }
    }

    var events: [(String, EventSnapshot)]
    var tasks: [(String, TaskSnapshot)]
    var memories: [(String, ContextSnippet)]
    var messages: [(String, MessageNote)]
    private var table: [String: Ref] = [:]

    init(_ input: AdvisorInput) {
        events = input.events.sorted { $0.start < $1.start }.prefix(40).enumerated().map { ("E\($0 + 1)", $1) }
        tasks = input.tasks.prefix(30).enumerated().map { ("T\($0 + 1)", $1) }
        memories = input.memories.prefix(20).enumerated().map { ("M\($0 + 1)", $1) }
        messages = input.messages.sorted { $0.date > $1.date }.prefix(30).enumerated().map { ("S\($0 + 1)", $1) }
        for (a, e) in events { table[a] = .event(e) }
        for (a, t) in tasks { table[a] = .task(t) }
        for (a, m) in memories { table[a] = .memory(m) }
        for (a, m) in messages { table[a] = .message(m) }
    }

    var isEmpty: Bool { events.isEmpty && tasks.isEmpty && messages.isEmpty }

    func ref(_ alias: String) -> Ref? { table[alias.trimmingCharacters(in: .whitespaces).uppercased()] }

    /// Human-readable evidence line shown under “提醒原因”.
    func describe(_ alias: String) -> String? {
        switch ref(alias) {
        case .event(let e): CoreLocalization.format("日程：%@", String(describing: e.title))
        case .task(let t): CoreLocalization.format("待办：%@", String(describing: t.title))
        case .memory(let m): CoreLocalization.format("记忆：%@", String(describing: m.text.prefix(80)))
        case .message(let n): CoreLocalization.format("短信（%@）：%@", String(describing: n.sender), String(describing: n.summary))
        case nil: nil
        }
    }
}

/// FNV-1a; `Hasher` is randomly seeded per process and cannot be persisted.
struct StableHasher {
    private var value: UInt64 = 0xcbf2_9ce4_8422_2325
    mutating func add(_ s: String) {
        for b in s.utf8 { value = (value ^ UInt64(b)) &* 0x100_0000_01b3 }
        value = (value ^ 0x0a) &* 0x100_0000_01b3
    }
    var hex: String { String(value, radix: 16) }
}

/// Errors surfaced by `ChatCompletionClient` with HTTP status + redacted body summary or stream timeout details.
public enum ChatCompletionError: LocalizedError, Sendable, Equatable {
    case httpStatus(code: Int, bodySummary: String)
    case idleTimeout(seconds: TimeInterval)
    case streamError(String)
    case malformedResponse(String)

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code, let summary):
            return summary.isEmpty
                ? "Chat completion failed with HTTP \(code)"
                : "Chat completion failed with HTTP \(code): \(summary)"
        case .idleTimeout(let seconds):
            return "Chat completion stream stalled for \(Int(seconds.rounded()))s without model output"
        case .streamError(let message):
            return "Chat completion stream error: \(message)"
        case .malformedResponse(let detail):
            return "Chat completion returned malformed response: \(detail)"
        }
    }
}

/// OpenAI-compatible chat completions call, the same protocol the configured runtime uses.
/// Defaults to SSE streaming (`"stream": true`) with a 120s idle-frame deadline renewed on every
/// content or reasoning delta, falls back transparently to non-streaming `application/json` responses,
/// performs a single exponential-backoff retry on HTTP 429/502/503/504, and preserves redacted error summaries.
public struct ChatCompletionClient: Sendable {
    public static let defaultIdleTimeout: TimeInterval = ModelHTTPConnection.Timeouts.streaming.stall
    public static let retryableStatusCodes: Set<Int> = [429, 502, 503, 504]
    private static let maxResponseBytes = 2 * 1024 * 1024
    private static let maxErrorBodyBytes = 4096

    public var baseURL: URL
    public var model: String
    public var apiKey: String
    /// Idle deadline between meaningful model frames (content/reasoning deltas). Default is 120s.
    public var idleTimeout: TimeInterval
    /// Maximum number of retries for transient HTTP 429/502/503/504 responses. Default is 1 (single retry).
    public var maxRetries: Int
    /// Base delay (in seconds) for exponential backoff (`retryBaseDelay * 2^attempt`). Default is 1.0s.
    public var retryBaseDelay: TimeInterval

    public init(baseURL: URL, model: String, apiKey: String) {
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.idleTimeout = Self.defaultIdleTimeout
        self.maxRetries = 1
        self.retryBaseDelay = 1.0
    }

    public init(
        baseURL: URL,
        model: String,
        apiKey: String,
        idleTimeout: TimeInterval,
        maxRetries: Int = 1,
        retryBaseDelay: TimeInterval = 1.0
    ) {
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.idleTimeout = max(0.05, idleTimeout)
        self.maxRetries = max(0, maxRetries)
        self.retryBaseDelay = max(0, retryBaseDelay)
    }

    public func complete(system: String, user: String, maxTokens: Int = 2048) async throws -> String {
        let endpoint = try ModelHTTPConnection.endpoint(baseURL.absoluteString)
        let stall = max(0.05, idleTimeout)
        var req = URLRequest(url: endpoint, timeoutInterval: stall)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        let tokenKey = ModelHTTPConnection.usesMaxCompletionTokens(endpoint: endpoint, model: model)
            ? "max_completion_tokens" : "max_tokens"
        var body: [String: Any] = [
            "model": model,
            "temperature": 0.2,
            tokenKey: maxTokens,
            "stream": true,
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
        ]
        if ModelHTTPConnection.usesOpenAIReasoningEffortNone(endpoint: endpoint, model: model) {
            body["reasoning_effort"] = "none"
        } else {
            switch ModelHTTPConnection.reasoningControl(endpoint: endpoint, model: model) {
            case .deepSeekThinking:
                body["thinking"] = ["type": "disabled"]
            case .qwenEnableThinking:
                body["enable_thinking"] = false
            case .miniMaxReasoningEffort, .standardReasoningEffort:
                body["reasoning_effort"] = "low"
            case .unsupported:
                break
            }
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let connection = ModelHTTPConnection(timeouts: .init(stall: stall, total: nil))
        defer { connection.session.invalidateAndCancel() }

        let totalAttempts = max(0, maxRetries)
        for attempt in 0...totalAttempts {
            try Task.checkCancellation()
            let (stream, resp) = try await connection.session.bytes(for: req)
            let taskHandle = ChatStreamTaskHandle(stream.task)
            defer { taskHandle.cancel() }

            guard let http = resp as? HTTPURLResponse else {
                throw ChatCompletionError.malformedResponse("non-HTTP response")
            }

            if !(200..<300).contains(http.statusCode) {
                let errorData = try await Self.readErrorBody(stream: stream, taskHandle: taskHandle, stall: stall)
                let summary = Self.summarizeErrorBody(errorData, apiKey: apiKey)
                if attempt < totalAttempts, Self.retryableStatusCodes.contains(http.statusCode) {
                    let delay = Self.retryDelay(attempt: attempt, baseDelay: retryBaseDelay)
                    if delay > 0 {
                        try await Task.sleep(nanoseconds: UInt64((delay * 1_000_000_000).rounded()))
                    }
                    continue
                }
                throw ChatCompletionError.httpStatus(code: http.statusCode, bodySummary: summary)
            }

            let raw = try await withTaskCancellationHandler {
                let deadline = ChatIdleFrameDeadline(stall: stall)
                let watchdog = Task { await deadline.watch(taskHandle) }
                defer { watchdog.cancel() }
                do {
                    let text = try await Self.consumeResponse(
                        stream: stream,
                        http: http,
                        taskHandle: taskHandle,
                        deadline: deadline,
                        apiKey: apiKey
                    )
                    if deadline.expired {
                        throw ChatCompletionError.idleTimeout(seconds: stall)
                    }
                    return text
                } catch {
                    try Task.checkCancellation()
                    if deadline.expired {
                        throw ChatCompletionError.idleTimeout(seconds: stall)
                    }
                    if let urlError = error as? URLError, urlError.code == .timedOut {
                        throw ChatCompletionError.idleTimeout(seconds: stall)
                    }
                    throw error
                }
            } onCancel: {
                taskHandle.cancel()
            }

            return Self.stripThinking(raw)
        }

        throw ChatCompletionError.malformedResponse("exhausted retry attempts")
    }

    /// Exponential backoff delay for retry attempt `0, 1, ...` (`baseDelay * 2^attempt`).
    static func retryDelay(attempt: Int, baseDelay: TimeInterval) -> TimeInterval {
        max(0, baseDelay) * pow(2.0, Double(max(0, attempt)))
    }

    private static func readErrorBody(
        stream: URLSession.AsyncBytes,
        taskHandle: ChatStreamTaskHandle,
        stall: TimeInterval
    ) async throws -> Data {
        let deadline = ChatIdleFrameDeadline(stall: min(stall, 15))
        let watchdog = Task { await deadline.watch(taskHandle) }
        defer { watchdog.cancel() }
        var data = Data()
        do {
            for try await byte in stream {
                data.append(byte)
                if data.count >= maxErrorBodyBytes {
                    taskHandle.cancel()
                    break
                }
            }
        } catch {
            // If we already captured partial error body before cancel/EOF, preserve it.
            if data.isEmpty, !(error is CancellationError) {
                return data
            }
        }
        return data
    }

    private static func consumeResponse(
        stream: URLSession.AsyncBytes,
        http: HTTPURLResponse,
        taskHandle: ChatStreamTaskHandle,
        deadline: ChatIdleFrameDeadline,
        apiKey: String
    ) async throws -> String {
        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if contentType.contains("application/json") {
            var jsonData = Data()
            for try await byte in stream {
                try Task.checkCancellation()
                jsonData.append(byte)
                guard jsonData.count <= maxResponseBytes else {
                    throw ChatCompletionError.malformedResponse("JSON payload exceeded size limit")
                }
            }
            return try Self.decodeNonStreamingJSON(jsonData, apiKey: apiKey)
        }

        var accumulated = ""
        var lineBytes = Data()
        var pendingEventLines: [String] = []
        var rawFallbackLines: [String] = []
        var sawSSEData = false
        var totalBytes = 0

        func flushPendingEvent() throws {
            guard !pendingEventLines.isEmpty else { return }
            let joined = pendingEventLines.joined(separator: "\n")
            pendingEventLines.removeAll(keepingCapacity: true)
            let result = try Self.processSSEPayload(joined, apiKey: apiKey)
            if !result.content.isEmpty {
                accumulated += result.content
            }
            if result.renewDeadline {
                deadline.advance()
            }
        }

        func handleLine(_ rawLine: String) throws -> Bool {
            if rawLine.isEmpty {
                try flushPendingEvent()
                return false
            }
            // SSE comment / heartbeat (`: keep-alive`) must NOT renew the model idle deadline.
            if rawLine.hasPrefix(":") {
                return false
            }
            if rawLine.hasPrefix("data:") {
                sawSSEData = true
                let payload = String(rawLine.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" {
                    try flushPendingEvent()
                    deadline.advance()
                    taskHandle.cancel()
                    return true
                }
                guard !payload.isEmpty else { return false }
                if pendingEventLines.isEmpty,
                   let json = try? JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8)) {
                    let result = try Self.extractChunk(from: json, apiKey: apiKey)
                    if !result.content.isEmpty {
                        accumulated += result.content
                    }
                    if result.renewDeadline {
                        deadline.advance()
                    }
                } else {
                    pendingEventLines.append(payload)
                }
                return false
            }
            if rawLine.hasPrefix("event:") || rawLine.hasPrefix("id:") || rawLine.hasPrefix("retry:") {
                return false
            }
            if !sawSSEData {
                rawFallbackLines.append(rawLine)
            }
            return false
        }

        for try await byte in stream {
            try Task.checkCancellation()
            totalBytes += 1
            guard totalBytes <= maxResponseBytes else {
                throw ChatCompletionError.malformedResponse("stream exceeded size limit")
            }
            if byte == 0x0A { // '\n'
                if lineBytes.last == 0x0D { lineBytes.removeLast() }
                let line = String(decoding: lineBytes, as: UTF8.self)
                lineBytes.removeAll(keepingCapacity: true)
                if try handleLine(line) {
                    break
                }
            } else {
                lineBytes.append(byte)
            }
        }

        if !lineBytes.isEmpty {
            if lineBytes.last == 0x0D { lineBytes.removeLast() }
            let trailing = String(decoding: lineBytes, as: UTF8.self)
            _ = try handleLine(trailing)
        }
        try flushPendingEvent()

        if !sawSSEData, !rawFallbackLines.isEmpty {
            let fallbackText = rawFallbackLines.joined(separator: "\n")
            return try Self.decodeNonStreamingJSON(Data(fallbackText.utf8), apiKey: apiKey)
        }
        return accumulated
    }

    private struct SSEChunkResult {
        var content: String
        var renewDeadline: Bool
    }

    private static func processSSEPayload(_ payload: String, apiKey: String) throws -> SSEChunkResult {
        guard let data = payload.data(using: .utf8),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return SSEChunkResult(content: "", renewDeadline: false)
        }
        return try extractChunk(from: json, apiKey: apiKey)
    }

    private static func extractChunk(from json: JSONValue, apiKey: String) throws -> SSEChunkResult {
        if let err = json["error"] {
            throw ChatCompletionError.streamError(summarizeErrorValue(err, apiKey: apiKey))
        }
        guard let choices = json["choices"]?.arrayValue, let first = choices.first else {
            return SSEChunkResult(content: "", renewDeadline: false)
        }
        let delta = first["delta"] ?? first["message"]
        var content = ""
        var hasActivity = false

        if let text = extractTextContent(delta?["content"]) {
            content += text
            if !text.isEmpty { hasActivity = true }
        }
        if let reasoning = delta?["reasoning_content"]?.stringValue ?? delta?["reasoning"]?.stringValue,
           !reasoning.isEmpty {
            hasActivity = true
        }
        if delta?["role"]?.stringValue != nil || first["finish_reason"]?.stringValue != nil {
            hasActivity = true
        }
        return SSEChunkResult(content: content, renewDeadline: hasActivity)
    }

    private static func decodeNonStreamingJSON(_ data: Data, apiKey: String) throws -> String {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            let snippet = summarizeErrorBody(data, apiKey: apiKey)
            throw ChatCompletionError.malformedResponse(snippet.isEmpty ? "invalid JSON body" : snippet)
        }
        if let err = json["error"] {
            throw ChatCompletionError.streamError(summarizeErrorValue(err, apiKey: apiKey))
        }
        guard let first = json["choices"]?.arrayValue?.first else {
            return ""
        }
        if let text = extractTextContent(first["message"]?["content"]) {
            return text
        }
        if let text = extractTextContent(first["delta"]?["content"]) {
            return text
        }
        return ""
    }

    private static func extractTextContent(_ value: JSONValue?) -> String? {
        guard let value else { return nil }
        if let str = value.stringValue {
            return str
        }
        if let parts = value.arrayValue {
            let joined = parts.compactMap { part -> String? in
                part["text"]?.stringValue ?? part["content"]?.stringValue
            }.joined()
            return joined
        }
        return nil
    }

    static func summarizeErrorBody(_ data: Data, apiKey: String) -> String {
        guard !data.isEmpty else { return "" }
        if let json = try? JSONDecoder().decode(JSONValue.self, from: data) {
            if let err = json["error"] {
                let summarized = summarizeErrorValue(err, apiKey: apiKey)
                if !summarized.isEmpty { return summarized }
            }
            let direct = summarizeErrorValue(json, apiKey: apiKey)
            if !direct.isEmpty { return direct }
        }
        let raw = String(decoding: data.prefix(1024), as: UTF8.self)
        return sanitizeSummary(raw, apiKey: apiKey)
    }

    private static func summarizeErrorValue(_ value: JSONValue, apiKey: String) -> String {
        if let str = value.stringValue {
            return sanitizeSummary(str, apiKey: apiKey)
        }
        if let obj = value.objectValue {
            let orderedKeys = ["message", "detail", "type", "code", "status"]
            var parts: [String] = []
            for key in orderedKeys {
                if let text = obj[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !text.isEmpty, !parts.contains(text) {
                    parts.append(text)
                }
            }
            if !parts.isEmpty {
                return sanitizeSummary(parts.joined(separator: " | "), apiKey: apiKey)
            }
        }
        return ""
    }

    private static func sanitizeSummary(_ raw: String, apiKey: String) -> String {
        var text = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if !apiKey.isEmpty {
            text = text.replacingOccurrences(of: apiKey, with: "[redacted]")
        }
        if let regex = try? NSRegularExpression(pattern: #"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]+|\bsk-[A-Za-z0-9_-]{8,}\b"#) {
            let range = NSRange(location: 0, length: text.utf16.count)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "[redacted]")
        }
        return text.count <= 320 ? text : String(text.prefix(320))
    }

    /// Removes `<think>...</think>` blocks emitted by reasoning models before downstream JSON parsing.
    public static func stripThinking(_ text: String) -> String {
        var out = text
        while let start = out.range(of: "<think>"),
              let end = out.range(of: "</think>", range: start.upperBound..<out.endIndex) {
            out.removeSubrange(start.lowerBound..<end.upperBound)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Application-level idle deadline renewed only when model content or reasoning deltas arrive.
private final class ChatIdleFrameDeadline: Sendable {
    private let stall: Duration
    private let deadline: OSAllocatedUnfairLock<ContinuousClock.Instant?>

    init(stall seconds: TimeInterval) {
        self.stall = .seconds(seconds)
        self.deadline = OSAllocatedUnfairLock(initialState: .now + .seconds(seconds))
    }

    var expired: Bool {
        deadline.withLock { $0 == nil }
    }

    func advance() {
        deadline.withLock {
            if $0 != nil {
                $0 = .now + stall
            }
        }
    }

    func watch(_ handle: ChatStreamTaskHandle) async {
        while let next = deadline.withLock({ $0 }) {
            do {
                try await Task.sleep(until: next, clock: .continuous)
            } catch {
                return
            }
            let didExpire = deadline.withLock { current in
                guard current == next else { return false }
                current = nil
                return true
            }
            if didExpire {
                handle.cancel()
                return
            }
        }
    }
}

private final class ChatStreamTaskHandle: @unchecked Sendable {
    private let task: URLSessionTask
    init(_ task: URLSessionTask) { self.task = task }
    func cancel() { task.cancel() }
}

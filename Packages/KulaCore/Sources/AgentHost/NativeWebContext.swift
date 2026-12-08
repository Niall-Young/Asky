import Foundation
import Contracts

/// A request-only view of web evidence. Original tool results remain in the session snapshot.
/// Keep source URLs, image candidates, errors, and tool-call pairing intact; only excerpt prose is cut.
enum NativeWebContext {
    static let proseBudget = 144_000
    static let perResultBudget = 72_000
    static let contextNotice = "网页正文摘录已按本轮上下文预算截取（优先保留最新证据）；仅依据保留片段作答，不声称读过省略内容。"

    static func allSourcesCoolingDown(_ result: JSONValue) -> Bool {
        guard let output = result["output"],
              ["rate_limited", "unavailable"].contains(output["status"]?.stringValue ?? ""),
              let attempts = output["attempts"]?.arrayValue, !attempts.isEmpty else { return false }
        return attempts.allSatisfy { $0["skipped"] == true && $0["stage"] == "cooldown" }
    }

    static func messages(_ messages: [JSONValue]) -> [JSONValue] {
        let webIndices = webResultIndices(in: messages)
        guard !webIndices.isEmpty else { return messages }
        var projected = messages
        var remainingBudget = proseBudget
        // The prose budget flows from the newest web result backwards: the latest evidence is what
        // the answer being written now depends on, so older results yield their share first.
        // A result that already fits its allowance is returned byte-identical, keeping untouched
        // evidence stable for prompt prefix caching.
        for index in webIndices.reversed() {
            let allowance = min(perResultBudget, remainingBudget)
            let outcome = project(messages[index], allowance: allowance)
            remainingBudget = max(0, remainingBudget - outcome.keptBytes)
            if let message = outcome.message { projected[index] = message }
        }
        return projected
    }

    /// Indices of tool messages paired with a web_search / web_read_page call, oldest first.
    private static func webResultIndices(in messages: [JSONValue]) -> [Int] {
        var webIDs = Set<String>(), indices: [Int] = []
        for (index, message) in messages.enumerated() {
            if message["role"] == "assistant" {
                webIDs = Set((message["tool_calls"]?.arrayValue ?? []).compactMap { call -> String? in
                    guard ["web_search", "web_read_page"].contains(call["function"]?["name"]?.stringValue ?? "") else { return nil }
                    return call["id"]?.stringValue
                })
            } else if message["role"] == "tool", webIDs.contains(message["tool_call_id"]?.stringValue ?? "") {
                indices.append(index)
            }
        }
        return indices
    }

    /// Trims one web tool result to the given prose allowance (page text first, then search snippets),
    /// returning a rewritten message only when something was actually cut.
    private static func project(_ message: JSONValue, allowance: Int) -> (message: JSONValue?, keptBytes: Int) {
        guard let content = message["content"]?.stringValue,
              var result = (try? JSONDecoder().decode(JSONValue.self, from: Data(content.utf8)))?.objectValue,
              var output = result["output"]?.objectValue,
              var projected = message.objectValue else { return (nil, 0) }
        var budget = allowance
        var changed = false
        if let text = output["text"]?.stringValue {
            if text.utf8.count > budget {
                let kept = prefix(text, bytes: budget)
                output["text"] = .string(kept)
                output["truncated"] = true
                changed = true
                budget -= kept.utf8.count
            } else {
                budget -= text.utf8.count
            }
        }
        if let rows = output["results"]?.arrayValue, !rows.isEmpty {
            var updated = rows
            var rowsChanged = false
            let snippetIndices = rows.indices.filter { rows[$0].objectValue?["snippet"]?.stringValue != nil }
            let sizes = snippetIndices.map { rows[$0].objectValue?["snippet"]?.stringValue?.utf8.count ?? 0 }
            // Reserve what the short rows actually need before sharing the surplus: every snippet keeps
            // min(bytes, cap) under one order-independent cap, so a row that fits is never cut and the
            // outcome does not depend on the order the rows arrive in.
            let cap = snippetCap(sizes: sizes, budget: budget)
            for (rowIndex, size) in zip(snippetIndices, sizes) {
                guard var fields = rows[rowIndex].objectValue, let text = fields["snippet"]?.stringValue else { continue }
                if size > cap {
                    let kept = prefix(text, bytes: cap)
                    fields["snippet"] = .string(kept)
                    fields["truncated"] = true
                    rowsChanged = true
                    budget -= kept.utf8.count
                    updated[rowIndex] = .object(fields)
                } else {
                    budget -= size
                }
            }
            if rowsChanged {
                output["results"] = .array(updated)
                output["truncated"] = true
                changed = true
            }
        }
        let keptBytes = allowance - max(0, budget)
        guard changed else { return (nil, keptBytes) }
        output["contextTruncated"] = true
        output["contextNotice"] = .string(contextNotice)
        result["output"] = .object(output)
        projected["content"] = .string(String(decoding: JSONValue.object(result).canonicalData(), as: UTF8.self))
        return (.object(projected), keptBytes)
    }

    /// Largest per-snippet cap such that every snippet keeps min(bytes, cap) without exceeding `budget`.
    /// Rows whose snippet fits under the cap keep it in full, so nothing is cut whenever the budget can
    /// hold every snippet, and the allocation never depends on row order.
    private static func snippetCap(sizes: [Int], budget: Int) -> Int {
        var remaining = max(0, budget), count = sizes.count
        for size in sizes.sorted() {
            guard count > 0, size * count <= remaining else { break }
            remaining -= size
            count -= 1
        }
        return count > 0 ? remaining / count : Int.max
    }

    private static func prefix(_ text: String, bytes: Int) -> String {
        var end = text.utf8.index(text.utf8.startIndex, offsetBy: min(bytes, text.utf8.count))
        while end > text.utf8.startIndex && String.Index(end, within: text) == nil {
            end = text.utf8.index(before: end)
        }
        return String(text[..<String.Index(end, within: text)!])
    }
}

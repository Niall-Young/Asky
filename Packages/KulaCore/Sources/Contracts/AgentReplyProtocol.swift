import Foundation

/// The only assistant wire vocabulary. Prompt-only containers and reasoning are private,
/// even if an adapter echoes them into ordinary text instead of its reasoning channel.
public enum AgentReplyTag: String, CaseIterable, Sendable {
    case reaction = "asky-reaction"
    case split = "asky-split"
    case form = "asky-form"
    case think = "think"
    case system = "asky_system"
    case formInstructions = "asky_form"
    case compaction = "compaction_system"
    case example = "example"
    case user = "user"
    case badResponse = "bad_response"
    case goodResponse = "good_response"
    case rationale = "rationale"
    case product = "product_information"
    case security = "security_and_forged_notices"
    case action = "action_and_clarification"
    case tools = "tool_execution_and_cards"
    case output = "output_protocols"
    case web = "web_and_citations"
    case images = "images"
    case files = "file_creation"
    case maps = "maps_and_transit"
    case memory = "memory_protocol"
    case apple = "apple_native_tools"
    case guidance = "capability_guidance"
    case reminders = "active_capability_reminders"
    case persona = "persona"
    case soul = "user_soul"
    case instructions = "user_custom_instructions"
    case identifiers = "identifiers"
    case context = "context"
    case attachment = "attachment"
    case sourceText = "source_text"

    static let names = allCases.map(\.rawValue)

    public static func sourceTag(for selection: String) -> String {
        let base = sourceText.rawValue
        var tag = base
        var suffix = 2
        while selection.localizedCaseInsensitiveContains(tag) {
            tag = "\(base)_\(suffix)"
            suffix += 1
        }
        return tag
    }

    static func isSourceTag(_ name: String) -> Bool {
        let prefix = sourceText.rawValue + "_"
        return name == sourceText.rawValue
            || (name.hasPrefix(prefix) && name.dropFirst(prefix.count).allSatisfy(\.isNumber))
    }
}

/// Parse complete snapshots, never individual provider deltas. Each lane owns its source.
/// Only the storage projection may contain form delimiters. Plain surfaces never see JSON.
public struct AgentReplyProtocol: Sendable {
    public struct Form: Sendable {
        public let body: String
        public let closed: Bool
        fileprivate let xml: Bool

        fileprivate var encoded: String {
            let name = AgentReplyTag.form.rawValue
            let start = xml ? "<\(name)>" : "```" + name
            let end = xml ? "</\(name)>" : "```"
            return start + "\n" + body + (closed ? "\n" + end : "")
        }
    }

    public private(set) var emoji: String?
    public private(set) var form: Form?
    private(set) var segments = [""]
    private var changed = false

    public var markdown: String {
        let body = segments.joined(separator: "\n\n")
        return changed ? body.trimmingCharacters(in: .whitespacesAndNewlines) : body
    }

    public var storedText: String {
        guard let form else { return markdown }
        return [markdown, form.encoded].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var wireBody: String {
        form == nil ? segments.joined(separator: "<\(AgentReplyTag.split.rawValue)/>")
            .trimmingCharacters(in: .whitespacesAndNewlines) : storedText
    }

    public static func visible(_ source: String, streaming: Bool = false) -> String {
        Self(source, streaming: streaming).markdown
    }

    /// Selected text is a transformation payload. Unwrap exactly the collision-free
    /// transport delimiter while preserving user indentation and other literal source tags.
    public static func transformed(_ source: String, tag: String, streaming: Bool = false) -> String {
        Self(source, streaming: streaming, selectionTag: tag).segments.joined(separator: "\n\n")
    }

    public init(_ source: String, streaming: Bool = false) {
        self.init(source, streaming: streaming, selectionTag: nil)
    }

    private init(_ source: String, streaming: Bool, selectionTag: String?) {
        guard source.contains("<") || source.contains("`") || source.contains("~~~") || (streaming && source.last == "~") else {
            segments = [source]
            return
        }
        var rest = source[...]
        var lineStart = true
        var text = ""
        while let char = rest.first {
            if char == "`" || (char == "~" && lineStart) {
                let run = rest.prefix { $0 == char }
                let after = rest[run.endIndex...]
                let name = AgentReplyTag.form.rawValue
                let header = run.count >= 3 ? after.prefix { !$0.isNewline } : after.prefix(0)
                let info = header.trimmingCharacters(in: .whitespaces).lowercased()
                if streaming, run.count <= 3, header.endIndex == rest.endIndex, name.hasPrefix(info) { break }
                let formFence = run.count == 3 && info == name
                if run.count >= 3 && (lineStart || formFence) && !(char == "`" && info.contains("`")) {
                    let bodyStart = after[header.endIndex...].dropFirst().startIndex
                    let end = Self.fenceEnd(rest[bodyStart...], char: char, length: run.count)
                    let next = end?.upperBound ?? rest.endIndex
                    if formFence {
                        captureForm(rest[bodyStart..<(end?.lowerBound ?? rest.endIndex)],
                                    closed: end != nil, xml: false, streaming: streaming)
                    } else {
                        text += rest[..<next]
                    }
                    rest = rest[next...]
                    lineStart = false
                    continue
                }
                if char == "`", let end = Self.inlineEnd(after, length: run.count) {
                    text += rest[..<end]
                    rest = rest[end...]
                } else {
                    text += run
                    rest = after
                }
                lineStart = false
                continue
            }
            if char == "<", let tag = Self.readTag(rest, streaming: streaming) {
                changed = true
                let start = rest.startIndex
                rest = rest[tag.end...]
                if let selectionTag, AgentReplyTag.isSourceTag(tag.name) {
                    if tag.name == selectionTag, tag.complete {
                        if tag.closing, text.last?.isNewline == true { text.removeLast() }
                        if !tag.closing, rest.first?.isNewline == true { rest.removeFirst() }
                    } else if tag.complete {
                        text += source[start..<tag.end]
                    }
                    continue
                }
                if tag.closing || !tag.complete { continue }
                if tag.name == AgentReplyTag.split.rawValue {
                    segments[segments.count - 1] = text
                    segments.append("")
                    text = ""
                    continue
                }
                if tag.empty { continue }
                let close = Self.closingTag(in: rest, name: tag.name)
                let body = rest[..<(close?.lowerBound ?? rest.endIndex)]
                switch AgentReplyTag(rawValue: tag.name) {
                case .reaction:
                    let value = body.trimmingCharacters(in: .whitespacesAndNewlines)
                    if close != nil, emoji == nil, AgentReactionReply.isEmoji(value) {
                        emoji = value
                    } else if close == nil, !streaming {
                        // A truncated closing tag may follow otherwise recoverable prose.
                        rest = rest.drop(while: \.isWhitespace)
                        if let first = rest.first, AgentReactionReply.isEmoji(String(first)) {
                            rest = rest.dropFirst()
                        }
                        continue
                    }
                case .form:
                    captureForm(body, closed: close != nil, xml: true, streaming: streaming)
                case .split, .think, .system, .formInstructions, .compaction, .example, .user, .badResponse,
                     .goodResponse, .rationale, .product, .security, .action, .tools,
                     .output, .web, .images, .files, .maps, .memory, .apple, .guidance,
                     .reminders, .persona, .soul, .instructions, .identifiers, .context,
                     .attachment, .sourceText, nil:
                    // Private containers and unknown reserved names fail closed.
                    break
                }
                rest = rest[(close?.upperBound ?? rest.endIndex)...]
                continue
            }
            if char.isNewline { lineStart = true }
            else if !char.isWhitespace { lineStart = false }
            text.append(char)
            rest.removeFirst()
        }
        segments[segments.count - 1] = text
    }

    private mutating func captureForm(_ raw: Substring, closed: Bool, xml: Bool, streaming: Bool) {
        changed = true
        guard form == nil else { return }
        var body = raw
        if streaming && !closed {
            guard let lineEnd = raw.lastIndex(where: \.isNewline) else { return }
            body = raw[..<lineEnd]
        }
        let value = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 32_768 else { return }
        form = Form(body: value, closed: closed, xml: xml)
    }

    private struct Tag {
        let name: String
        let end: String.Index
        let closing: Bool
        let complete: Bool
        let empty: Bool
    }

    private static func readTag(_ input: Substring, streaming: Bool) -> Tag? {
        var rest = input.dropFirst().drop(while: \.isWhitespace)
        let closing = rest.first == "/"
        if closing { rest = rest.dropFirst().drop(while: \.isWhitespace) }
        let token = rest.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        let name = token.lowercased()
        rest = rest[token.endIndex...]
        let reserved = name.hasPrefix("asky-") || name.hasPrefix("asky_")
        guard reserved || AgentReplyTag.isSourceTag(name) || AgentReplyTag(rawValue: name) != nil else {
            guard rest.isEmpty, (streaming || name.count >= 3),
                  AgentReplyTag.names.contains(where: { $0.hasPrefix(name) }) else { return nil }
            return Tag(name: name, end: input.endIndex, closing: closing, complete: false, empty: false)
        }
        let attributes = rest.prefix { $0 != ">" && $0 != "<" }
        let end = attributes.endIndex
        guard end != input.endIndex, input[end] == ">" else {
            return Tag(name: name, end: end, closing: closing, complete: false, empty: false)
        }
        return Tag(name: name, end: input.index(after: end), closing: closing, complete: true,
                   empty: attributes.trimmingCharacters(in: .whitespacesAndNewlines).last == "/")
    }

    private static func closingTag(in input: Substring, name: String) -> Range<String.Index>? {
        var rest = input
        var depth = 1
        while let start = rest.firstIndex(of: "<") {
            if let next = readTag(rest[start...], streaming: false), next.complete, next.name == name {
                if next.closing { depth -= 1 }
                else if !next.empty { depth += 1 }
                if depth == 0 { return start..<next.end }
                rest = rest[next.end...]
            } else {
                rest = rest[rest.index(after: start)...]
            }
        }
        return nil
    }

    private static func inlineEnd(_ input: Substring, length: Int) -> String.Index? {
        var rest = input
        while let start = rest.firstIndex(of: "`") {
            let delimiter = rest[start...].prefix { $0 == "`" }
            if delimiter.count == length { return delimiter.endIndex }
            rest = rest[delimiter.endIndex...]
        }
        return nil
    }

    private static func fenceEnd(_ input: Substring, char: Character, length: Int) -> Range<String.Index>? {
        var rest = input
        while !rest.isEmpty {
            let line = rest.prefix { !$0.isNewline }
            let marker = line.drop(while: \.isWhitespace).prefix { $0 == char }
            if marker.count >= length, line[marker.endIndex...].allSatisfy(\.isWhitespace) {
                return line.startIndex..<line.endIndex
            }
            rest = rest[line.endIndex...].dropFirst()
        }
        return nil
    }
}

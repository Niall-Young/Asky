import Foundation
import Contracts

/// Zero-LLM, four-pass deterministic tool call name & argument healer aligned against `ToolDefinition.inputSchema`.
///
/// Passes:
/// 1. Normalize tool name prefixes (`default_api:`, `functions.`, `mcp__asky__`, etc.) and strip Markdown code fences.
/// 2. Escape bare control characters inside JSON strings, strip trailing commas, and balance missing/extra brackets.
/// 3. Unwrap double-encoded JSON strings (e.g. `"{\"q\":\"swift\"}"` -> `{"q":"swift"}`).
/// 4. Schema-aware coercion & validation: coerce safe primitives (`"12"` -> `12`, `"true"` -> `true`),
///    align `enum` case-insensitively, strip `null` on non-nullable optional keys, and verify required fields & types.
public enum NativeToolCallHealer {
    public struct HealedCall: Sendable, Equatable {
        public let name: String
        public let arguments: JSONValue
        public let canonicalJSON: String
        public let didHeal: Bool
    }

    public enum ValidationError: Error, Sendable, Equatable, CustomStringConvertible {
        case emptyName
        case unparseableJSON(String)
        case nonObjectArguments
        case missingRequiredKey(String)
        case typeMismatch(key: String, expected: String, actual: String)
        case enumMismatch(key: String, value: String, allowed: [String])
        case unexpectedAdditionalProperty(String)

        public var description: String {
            switch self {
            case .emptyName:
                return "tool name is empty"
            case .unparseableJSON(let detail):
                return "arguments JSON could not be parsed (\(detail))"
            case .nonObjectArguments:
                return "arguments root must be a JSON object"
            case .missingRequiredKey(let key):
                return "missing required parameter '\(key)'"
            case .typeMismatch(let key, let expected, let actual):
                return "parameter '\(key)' expected \(expected) but received \(actual)"
            case .enumMismatch(let key, let value, let allowed):
                return "parameter '\(key)' value '\(value)' is not in allowed enum [\(allowed.joined(separator: ", "))]"
            case .unexpectedAdditionalProperty(let key):
                return "unexpected additional parameter '\(key)'"
            }
        }
    }

    private static let knownToolPrefixes = [
        "default_api:",
        "default_api.",
        "functions:",
        "functions.",
        "function:",
        "function.",
        "tools:",
        "tools.",
        "tool:",
        "tool.",
        "mcp__asky__"
    ]

    /// Strips common LLM wrapper prefixes (`default_api:`, `functions.`, `mcp__asky__`, backticks) and
    /// optionally aligns to a known name in `knownNames`.
    public static func normalizeToolName(_ rawName: String, knownNames: [String] = []) -> (name: String, didNormalize: Bool) {
        var name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        while (name.hasPrefix("`") && name.hasSuffix("`")) || (name.hasPrefix("\"") && name.hasSuffix("\"")),
              name.count >= 2 {
            name = String(name.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var changed = (name != rawName)
        var stripped = true
        while stripped {
            stripped = false
            let lower = name.lowercased()
            for prefix in knownToolPrefixes where lower.hasPrefix(prefix) {
                name = String(name.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
                stripped = true
                break
            }
        }
        if !knownNames.isEmpty && !knownNames.contains(name) {
            let matches = knownNames.filter { $0.caseInsensitiveCompare(name) == .orderedSame }
            if matches.count == 1 {
                name = matches[0]
                changed = true
            }
        }
        return (name, changed)
    }

    /// Runs the four-pass repair & schema validation pipeline on a tool call.
    public static func heal(
        name rawName: String,
        rawArguments: String,
        schema: JSONValue? = nil,
        knownNames: [String] = []
    ) -> Result<HealedCall, ValidationError> {
        let (normalizedName, nameChanged) = normalizeToolName(rawName, knownNames: knownNames)
        guard !normalizedName.isEmpty else { return .failure(.emptyName) }

        let trimmedRaw = rawArguments.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedRaw.isEmpty {
            let emptyObj: JSONValue = .object([:])
            return validateAndFinish(name: normalizedName, value: emptyObj, schema: schema, didHeal: nameChanged || !rawArguments.isEmpty)
        }

        // Fast path: raw JSON already decodes cleanly to an object.
        var didHeal = nameChanged
        var decoded: JSONValue?
        if let direct = try? JSONDecoder().decode(JSONValue.self, from: Data(trimmedRaw.utf8)) {
            decoded = direct
        }

        // Pass 1 & Pass 2: strip fences/prefixes, escape bare control chars, strip trailing commas, balance brackets.
        if decoded == nil || decoded?.objectValue == nil {
            let pass1 = stripCodeFencesAndEnvelope(trimmedRaw)
            if pass1 != trimmedRaw { didHeal = true }
            if let parsed1 = try? JSONDecoder().decode(JSONValue.self, from: Data(pass1.utf8)) {
                decoded = parsed1
            } else {
                let pass2 = repairJSONSyntax(pass1)
                if pass2 != pass1 { didHeal = true }
                if let parsed2 = try? JSONDecoder().decode(JSONValue.self, from: Data(pass2.utf8)) {
                    decoded = parsed2
                } else {
                    return .failure(.unparseableJSON("syntax repair failed"))
                }
            }
        }

        // Pass 3: unwrap double-encoded JSON strings up to depth 2.
        var current = decoded!
        for _ in 0..<2 {
            guard case .string(let inner) = current else { break }
            let trimmedInner = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedInner.isEmpty else {
                current = .object([:])
                didHeal = true
                break
            }
            let strippedInner = stripCodeFencesAndEnvelope(trimmedInner)
            let repairedInner = repairJSONSyntax(strippedInner)
            if let unwrapped = (try? JSONDecoder().decode(JSONValue.self, from: Data(strippedInner.utf8)))
                ?? (try? JSONDecoder().decode(JSONValue.self, from: Data(repairedInner.utf8))) {
                current = unwrapped
                didHeal = true
            } else {
                break
            }
        }

        if current == .null {
            current = .object([:])
            didHeal = true
        }
        guard current.objectValue != nil else {
            return .failure(.nonObjectArguments)
        }

        return validateAndFinish(name: normalizedName, value: current, schema: schema, didHeal: didHeal)
    }

    // MARK: - Pass 1: Strip Code Fences & Prefix Wrappers

    static func stripCodeFencesAndEnvelope(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }

        // Strip leading markdown fence ```json ... ``` or ~~~json ... ~~~
        for fence in ["```", "~~~"] {
            if text.hasPrefix(fence) {
                var inner = text.dropFirst(fence.count)
                if let nl = inner.firstIndex(of: "\n") {
                    let infoLine = inner[..<nl].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !infoLine.contains("{") && !infoLine.contains("[") {
                        inner = inner[inner.index(after: nl)...]
                    }
                }
                if let close = inner.range(of: fence, options: .backwards) {
                    inner = inner[..<close.lowerBound]
                }
                text = String(inner).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Strip stray leading label like `default_api:tool_name(` or `json:` or `arguments:`
        let lower = text.lowercased()
        for label in ["arguments:", "json:", "parameters:", "args:"] where lower.hasPrefix(label) {
            text = String(text.dropFirst(label.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        // If there is leading prose before the first `{` or `"` (e.g. `default_api:foo {"a":1}`), slice to `{`.
        if !text.hasPrefix("{"), !text.hasPrefix("\""), let brace = text.firstIndex(of: "{") {
            let prefix = text[..<brace].trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty && !prefix.hasPrefix("[") {
                text = String(text[brace...])
            }
        }
        return text
    }

    // MARK: - Pass 2: Escape Bare Control Chars, Remove Trailing Commas, Balance Brackets

    static func repairJSONSyntax(_ input: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(input.count + 16)
        var inString = false
        var isEscaped = false
        var stack: [Character] = []

        for scalar in input.unicodeScalars {
            let ch = Character(scalar)
            if inString {
                if isEscaped {
                    escaped.unicodeScalars.append(scalar)
                    isEscaped = false
                    continue
                }
                if scalar == "\\" {
                    escaped.append("\\")
                    isEscaped = true
                    continue
                }
                if scalar == "\"" {
                    escaped.append("\"")
                    inString = false
                    continue
                }
                // Escape bare ASCII control characters (0x00...0x1F) inside JSON strings.
                switch scalar.value {
                case 0x0A: escaped += "\\n"
                case 0x0D: escaped += "\\r"
                case 0x09: escaped += "\\t"
                case 0x08: escaped += "\\b"
                case 0x0C: escaped += "\\f"
                case 0x00...0x1F:
                    escaped += String(format: "\\u%04x", scalar.value)
                default:
                    escaped.unicodeScalars.append(scalar)
                }
            } else {
                if scalar == "\"" {
                    inString = true
                    escaped.append("\"")
                } else if ch == "{" || ch == "[" {
                    stack.append(ch == "{" ? "}" : "]")
                    escaped.append(ch)
                } else if ch == "}" || ch == "]" {
                    if let expected = stack.last, expected == ch {
                        stack.removeLast()
                        escaped.append(ch)
                    } else if let matchIdx = stack.lastIndex(of: ch) {
                        // Close any unclosed inner delimiters before matching this outer closer.
                        while stack.count - 1 > matchIdx {
                            escaped.append(stack.removeLast())
                        }
                        stack.removeLast()
                        escaped.append(ch)
                    } else {
                        // Drop stray unmatched closing bracket (`}` / `]`).
                        continue
                    }
                } else {
                    escaped.unicodeScalars.append(scalar)
                }
            }
        }

        if inString {
            if isEscaped { escaped.append("\\") }
            escaped.append("\"")
        }

        // Remove trailing commas right before `}` or `]` outside strings, and also a trailing comma at EOF.
        var cleaned = removeTrailingCommas(escaped)
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasSuffix(",") {
            cleaned.removeLast()
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Append missing closing brackets in reverse nesting order.
        for closer in stack.reversed() {
            cleaned.append(closer)
        }
        return removeTrailingCommas(cleaned)
    }

    private static func removeTrailingCommas(_ input: String) -> String {
        let chars = Array(input)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var inString = false
        var escaped = false
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if inString {
                out.append(ch)
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
                i += 1
                continue
            }
            if ch == "\"" {
                inString = true
                out.append(ch)
                i += 1
                continue
            }
            if ch == "," {
                var j = i + 1
                while j < chars.count && (chars[j] == " " || chars[j] == "\t" || chars[j] == "\n" || chars[j] == "\r") {
                    j += 1
                }
                if j < chars.count && (chars[j] == "}" || chars[j] == "]") {
                    i += 1
                    continue
                }
            }
            out.append(ch)
            i += 1
        }
        return String(out)
    }

    // MARK: - Pass 4: Schema Coercion & Validation

    private static func validateAndFinish(
        name: String,
        value: JSONValue,
        schema: JSONValue?,
        didHeal initialHealed: Bool
    ) -> Result<HealedCall, ValidationError> {
        var didHeal = initialHealed
        let coerced: JSONValue
        if let schema {
            switch coerceAndValidate(value, schema: schema, path: "", didHeal: &didHeal) {
            case .success(let valid):
                coerced = valid
            case .failure(let error):
                return .failure(error)
            }
        } else {
            coerced = value
        }
        let canonical = String(decoding: coerced.canonicalData(), as: UTF8.self)
        return .success(HealedCall(name: name, arguments: coerced, canonicalJSON: canonical, didHeal: didHeal))
    }

    private static func coerceAndValidate(
        _ value: JSONValue,
        schema: JSONValue,
        path: String,
        didHeal: inout Bool
    ) -> Result<JSONValue, ValidationError> {
        let allowedTypes = schemaTypes(schema)
        let nullable = isNullable(schema, allowedTypes: allowedTypes)
        var current = value

        // Handle null
        if current == .null {
            if nullable || allowedTypes.isEmpty {
                return .success(.null)
            }
            return .failure(.typeMismatch(key: path, expected: allowedTypes.joined(separator: "|"), actual: "null"))
        }

        // Primitive safe coercions when value is a string
        if case .string(let str) = current {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if allowedTypes.contains("boolean") && !allowedTypes.contains("string") {
                switch trimmed.lowercased() {
                case "true":
                    current = .bool(true)
                    didHeal = true
                case "false":
                    current = .bool(false)
                    didHeal = true
                default: break
                }
            } else if allowedTypes.contains("integer") && !allowedTypes.contains("string") {
                if let intVal = Int(trimmed) {
                    current = .number(Double(intVal))
                    didHeal = true
                }
            } else if allowedTypes.contains("number") && !allowedTypes.contains("string") {
                if let doubleVal = Double(trimmed), doubleVal.isFinite {
                    current = .number(doubleVal)
                    didHeal = true
                }
            }
        }

        // Enum case-insensitive alignment
        if let enumValues = schema["enum"]?.arrayValue, !enumValues.isEmpty {
            if !enumValues.contains(current) {
                if case .string(let str) = current {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    let matches = enumValues.compactMap(\.stringValue).filter {
                        $0.caseInsensitiveCompare(trimmed) == .orderedSame
                    }
                    if matches.count == 1 {
                        current = .string(matches[0])
                        didHeal = true
                    } else {
                        return .failure(.enumMismatch(key: path, value: str, allowed: enumValues.compactMap(\.stringValue)))
                    }
                } else {
                    return .failure(.enumMismatch(
                        key: path,
                        value: String(decoding: current.canonicalData(), as: UTF8.self),
                        allowed: enumValues.map { String(decoding: $0.canonicalData(), as: UTF8.self) }
                    ))
                }
            }
        }

        // Type check
        if !allowedTypes.isEmpty && !matchesAnyType(current, allowedTypes: allowedTypes) {
            return .failure(.typeMismatch(key: path, expected: allowedTypes.joined(separator: "|"), actual: jsonTypeName(current)))
        }

        // Recurse into objects
        if case .object(var dict) = current {
            let properties = schema["properties"]?.objectValue ?? [:]
            let required = Set(schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            let allowAdditional = schema["additionalProperties"]?.boolValue ?? true

            // Strip `null` values on optional non-nullable keys before validating properties.
            for (key, propValue) in dict where propValue == .null && !required.contains(key) {
                if let propSchema = properties[key] {
                    if !isNullable(propSchema, allowedTypes: schemaTypes(propSchema)) {
                        dict.removeValue(forKey: key)
                        didHeal = true
                    }
                } else {
                    dict.removeValue(forKey: key)
                    didHeal = true
                }
            }

            // Validate & coerce known properties
            for (key, propValue) in dict {
                let childPath = path.isEmpty ? key : "\(path).\(key)"
                if let propSchema = properties[key] {
                    switch coerceAndValidate(propValue, schema: propSchema, path: childPath, didHeal: &didHeal) {
                    case .success(let validChild):
                        dict[key] = validChild
                    case .failure(let error):
                        return .failure(error)
                    }
                } else if !allowAdditional && key != "userRequested" {
                    return .failure(.unexpectedAdditionalProperty(childPath))
                }
            }

            // Check required keys
            for reqKey in required.sorted() {
                guard let present = dict[reqKey] else {
                    let missingPath = path.isEmpty ? reqKey : "\(path).\(reqKey)"
                    return .failure(.missingRequiredKey(missingPath))
                }
                if present == .null {
                    if let propSchema = properties[reqKey], !isNullable(propSchema, allowedTypes: schemaTypes(propSchema)) {
                        let missingPath = path.isEmpty ? reqKey : "\(path).\(reqKey)"
                        return .failure(.missingRequiredKey(missingPath))
                    }
                }
            }
            return .success(.object(dict))
        }

        // Recurse into arrays
        if case .array(var items) = current, let itemSchema = schema["items"], itemSchema.objectValue != nil {
            for idx in items.indices {
                let childPath = "\(path)[\(idx)]"
                switch coerceAndValidate(items[idx], schema: itemSchema, path: childPath, didHeal: &didHeal) {
                case .success(let validItem):
                    items[idx] = validItem
                case .failure(let error):
                    return .failure(error)
                }
            }
            return .success(.array(items))
        }

        return .success(current)
    }

    private static func schemaTypes(_ schema: JSONValue) -> [String] {
        if let single = schema["type"]?.stringValue {
            return [single]
        }
        if let list = schema["type"]?.arrayValue {
            return list.compactMap(\.stringValue)
        }
        return []
    }

    private static func isNullable(_ schema: JSONValue, allowedTypes: [String]) -> Bool {
        if schema["nullable"] == .bool(true) { return true }
        if allowedTypes.contains("null") { return true }
        for combinator in ["anyOf", "oneOf"] {
            if let variants = schema[combinator]?.arrayValue,
               variants.contains(where: { $0["type"]?.stringValue == "null" }) {
                return true
            }
        }
        return false
    }

    private static func matchesAnyType(_ value: JSONValue, allowedTypes: [String]) -> Bool {
        for type in allowedTypes {
            switch (type, value) {
            case ("null", .null): return true
            case ("boolean", .bool): return true
            case ("string", .string): return true
            case ("array", .array): return true
            case ("object", .object): return true
            case ("number", .number(let n)) where n.isFinite: return true
            case ("integer", .number(let n)) where n.isFinite && n.rounded(.towardZero) == n: return true
            default: continue
            }
        }
        return false
    }

    private static func jsonTypeName(_ value: JSONValue) -> String {
        switch value {
        case .null: "null"
        case .bool: "boolean"
        case .number(let n): n.rounded(.towardZero) == n ? "integer" : "number"
        case .string: "string"
        case .array: "array"
        case .object: "object"
        }
    }
}

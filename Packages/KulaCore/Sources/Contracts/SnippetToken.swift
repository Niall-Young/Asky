import Foundation

/// Retains the original colon syntax, including colons in time formats.
struct SnippetToken {
    let kind: String
    var value: String?
    var attributes: [String: String] = [:]
    private var modifiers: [String] = []

    init?(_ source: String) {
        var parts = [""]
        var quoted = false
        for character in source {
            if character == "\"" { quoted.toggle() }
            if character == "|", !quoted { parts.append("") }
            else { parts[parts.count - 1].append(character) }
        }
        guard !quoted else { return nil }
        let head = parts[0].trimmingCharacters(in: .whitespaces)
        let key = head.prefix { $0 != ":" && !$0.isWhitespace }
        kind = key.lowercased()
        let allowed: Set<String>
        switch kind {
        case "clipboard": allowed = ["offset"]
        case "date", "day", "time", "datetime": allowed = ["offset", "format"]
        case "argument": allowed = ["name", "options", "default"]
        case "snippet": allowed = ["name"]
        case "selection", "selectedtext", "cursor", "uuid": allowed = []
        default: return nil
        }
        var rest = head.dropFirst(key.count)[...]
        while rest.first?.isWhitespace == true { rest.removeFirst() }
        if rest.first == ":" {
            guard !allowed.isEmpty else { return nil }
            value = rest.dropFirst().trimmingCharacters(in: .whitespaces)
        } else {
            while !rest.isEmpty {
                let name = String(rest.prefix { $0.isLetter })
                guard allowed.contains(name), attributes[name] == nil else { return nil }
                rest = rest.dropFirst(name.count)
                guard rest.popFirst() == "=" else { return nil }
                if rest.first == "\"" {
                    rest.removeFirst()
                    guard let end = rest.firstIndex(of: "\"") else { return nil }
                    attributes[name] = String(rest[..<end])
                    rest = rest[rest.index(after: end)...]
                } else {
                    let word = rest.prefix { !$0.isWhitespace }
                    guard !word.isEmpty else { return nil }
                    attributes[name] = String(word)
                    rest = rest.dropFirst(word.count)
                }
                guard rest.isEmpty || rest.first?.isWhitespace == true else { return nil }
                while rest.first?.isWhitespace == true { rest.removeFirst() }
            }
        }
        modifiers = parts.dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }
        guard modifiers.isEmpty || (kind != "cursor" && kind != "snippet"),
              modifiers.allSatisfy({ ["trim", "uppercase", "lowercase", "percent-encode", "json-stringify"].contains($0) })
        else { return nil }
    }

    func shiftedDate(_ date: Date, in zone: TimeZone) -> Date? {
        guard let offset = attributes["offset"] else { return date }
        let units: [Character: Calendar.Component] = ["m": .minute, "h": .hour, "d": .day, "M": .month, "y": .year]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var result = date
        for part in offset.split(separator: " ") {
            guard let suffix = part.last, let unit = units[suffix],
                  let amount = Int(part.dropLast()), (-100_000...100_000).contains(amount),
                  let next = calendar.date(byAdding: unit, value: amount, to: result) else { return nil }
            result = next
        }
        return result
    }

    func transform(_ value: String) -> String {
        modifiers.reduce(value) { text, operation in
            switch operation {
            case "trim": return text.trimmingCharacters(in: .whitespacesAndNewlines)
            case "uppercase": return text.uppercased()
            case "lowercase": return text.lowercased()
            case "percent-encode":
                return text.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? text
            case "json-stringify":
                guard let data = try? JSONEncoder().encode(text) else { return text }
                return String(decoding: data.dropFirst().dropLast(), as: UTF8.self)
            default: return text
            }
        }
    }
}

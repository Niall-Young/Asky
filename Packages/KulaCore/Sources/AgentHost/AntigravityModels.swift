import Contracts
import Foundation

public enum AntigravityModels {
    static let environment: Set<String> = [
        "HOME", "TMPDIR", "USER", "LOGNAME", "LANG", "LC_ALL", "SSL_CERT_FILE", "SSL_CERT_DIR",
        "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy"
    ]

    private static let families = [
        "gemini-4-neon": "Gemini Neon", "gemini-helium": "Gemini Helium",
        "gemini-4-carbon": "Gemini Carbon", "gemini-4-hydrogen": "Gemini Hydrogen"
    ]
    private static let preferred = ["gemini-4-neon", "gemini-helium"]

    public static func displayName(for id: String) -> String {
        switch id {
        case "gemini-pro-orchestrator-neon": "Orchestrator (Neon)"
        case "gemini-pro-orchestrator": "Orchestrator (Carbon)"
        default: families[id] ?? id
        }
    }

    /// agy models prints slug<TAB>label. Only known variant families lose their suffix.
    public static func catalog(_ data: Data) throws -> LocalAICatalog {
        var order: [String] = []
        var variants: [String: Set<String>] = [:]
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2, !fields[1].trimmingCharacters(in: .whitespaces).isEmpty,
                  fields[0].wholeMatch(of: /[a-z0-9][a-z0-9._-]{0,199}/) != nil,
                  !["id", "slug", "model"].contains(String(fields[0])) else { continue }
            let slug = String(fields[0])
            let family = String(slug.prefix(upTo: slug.lastIndex(of: "-") ?? slug.endIndex))
            let suffix = String(slug.dropFirst(family.count + 1))
            let grouped = families[family] != nil && ["low", "medium", "high", "xhigh"].contains(suffix)
                && !(family == "gemini-4-carbon" && suffix == "xhigh")
            let id = grouped ? family : slug
            if variants[id] == nil { order.append(id) }
            variants[id, default: []].insert(grouped ? suffix : "")
        }
        if let first = preferred.first(where: { variants[$0] != nil }) {
            order.removeAll { $0 == first }
            order.insert(first, at: 0)
        }
        return try LocalAICatalog(order.map { id in
            let levels = ["low", "medium", "high", "xhigh"].filter { variants[id]?.contains($0) == true }
            return LocalAIModel(id, efforts: levels, preferred: preferred.contains(id) ? "high" : "medium")
        })
    }
}

import Contracts
import Foundation
import Search

/// The bridge owns the shared contact index. Obsolete queries stop on cancellation.
public struct ContactsSearchProvider: SearchProvider {
    public let source = SearchSource.contact
    public static let rootLimit = 4
    private let category: Bool
    private let authorized: @Sendable () -> Bool
    private let load: @Sendable (String, Int, Bool) throws -> [ContactsBridge.Person]

    public init(contacts: ContactsBridge, category: Bool) {
        self.init(category: category, authorized: { contacts.authorized }, load: contacts.launcherPeople)
    }

    init(category: Bool, authorized: @escaping @Sendable () -> Bool,
         load: @escaping @Sendable (String, Int, Bool) throws -> [ContactsBridge.Person]) {
        self.category = category
        self.authorized = authorized
        self.load = load
    }

    public func search(_ query: String, limit: Int) async -> [SearchResult] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 0, category || !text.isEmpty, !Task.isCancelled, authorized() else { return [] }
        let count = category ? limit : min(limit, Self.rootLimit)
        do {
            // Root typing must leave the fast providers free to publish first.
            if !category { try await Task.sleep(for: .milliseconds(80)) }
            let people = try await PeopleLookup.run {
                guard authorized() else { return [ContactsBridge.Person]() }
                return try load(text, count, category)
            }
            guard !Task.isCancelled, authorized() else { return [] }
            let browsing = category && text.isEmpty
            let results = people.prefix(count).compactMap { Self.result($0, browsing: browsing) }
            guard browsing else { return results }
            // Keep the address book order within each initial and leave ranked searches untouched.
            return results.sorted {
                if $0.contact?.isMyCard != $1.contact?.isMyCard { return $0.contact?.isMyCard == true }
                let lhs = $0.contact?.browseSection ?? "#"
                let rhs = $1.contact?.browseSection ?? "#"
                return lhs != "#" && (rhs == "#" || lhs < rhs)
            }
        } catch {
            return []
        }
    }

    private static func initial(_ name: String) -> String {
        guard let first = name.first else { return "#" }
        let letter = String(first)
        let latin = (letter.applyingTransform(.mandarinToLatin, reverse: false) ?? letter)
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil).uppercased()
        guard let initial = latin.first, initial.isASCII, initial.isLetter else { return "#" }
        return String(initial)
    }

    public static func result(_ person: ContactsBridge.Person, browsing: Bool = false) -> SearchResult? {
        guard !person.name.isEmpty else { return nil }
        let detail = ([person.organization, person.nickname] + person.handles)
            .first { !$0.isEmpty && $0 != person.name } ?? ""
        var result = SearchResult(source: .contact, target: TargetRef(kind: "contact", identifier: person.id),
                                  title: person.name, subtitle: detail, actions: [.open], score: 0.78)
        result.contact = .init(phoneFields: person.phoneFields, emailFields: person.emailFields,
                               organization: person.organization, nickname: person.nickname,
                               thumbnailImageData: person.thumbnailImageData,
                               browseSection: browsing && !person.isMyCard ? initial(person.name) : nil,
                               additionalFields: person.additionalFields, isMyCard: person.isMyCard)
        return result
    }
}

/// Only a single recipient or identifier is encoded, never a body, query or additional recipients.
public enum ContactDestination: Sendable {
    case card, email, message, call, faceTime, faceTimeAudio

    public func url(for value: String) -> URL? {
        guard value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        var handle = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !handle.isEmpty else { return nil }
        let prefix: String = switch self {
        case .card: "addressbook://"
        case .email: "mailto:"
        case .message: "sms:"
        case .call: "tel:"
        case .faceTime: "facetime:"
        case .faceTimeAudio: "facetime-audio:"
        }
        if self != .card && self != .email && !handle.contains("@") {
            handle.removeAll { $0.isWhitespace || "().-".contains($0) }
            guard handle.contains(where: \.isNumber) else { return nil }
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: self == .card ? "-._~:" : "-._~@+"))
        guard let encoded = handle.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: prefix + encoded)
    }
}

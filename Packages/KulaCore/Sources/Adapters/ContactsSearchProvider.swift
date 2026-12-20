import Contracts
import Foundation
import Search

/// One cancellable local scan per settled query. The provider never owns a contact index.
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
            let people = try load(text, count, category)
            guard !Task.isCancelled, authorized() else { return [] }
            return people.prefix(count).compactMap(Self.result)
        } catch {
            return []
        }
    }

    public static func result(_ person: ContactsBridge.Person) -> SearchResult? {
        guard !person.name.isEmpty else { return nil }
        let detail = ([person.organization, person.nickname] + person.handles)
            .first { !$0.isEmpty && $0 != person.name } ?? ""
        var result = SearchResult(source: .contact, target: TargetRef(kind: "contact", identifier: person.id),
                                  title: person.name, subtitle: detail, actions: [.open], score: 0.78)
        result.contact = .init(phones: person.phones, emails: person.emails, thumbnailImageData: person.thumbnailImageData)
        return result
    }
}

/// Only a single recipient or identifier is encoded, never a body, query or additional recipients.
public enum ContactDestination: Sendable {
    case card, email, message, call, faceTime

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

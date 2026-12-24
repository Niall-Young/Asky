import Foundation
import os
import AppKit
@preconcurrency import Contacts
import Contracts
import ToolService
import DirectActions

/// Synchronous framework calls need their own queues. Bind the flag explicitly
/// around the synchronous callbacks (including the optional Messages name lookup).
enum PeopleLookup {
    static let contacts = DispatchQueue(label: "asky.contacts.lookup", qos: .userInitiated)
    static let messages = DispatchQueue(label: "asky.messages.lookup", qos: .userInitiated)
    @TaskLocal private static var cancellation: OSAllocatedUnfairLock<Bool>?

    static var isCancelled: Bool { Task.isCancelled || cancellation?.withLock { $0 } == true }
    static func checkCancellation() throws {
        if isCancelled { throw CancellationError() }
    }

    static func run<T: Sendable>(on queue: DispatchQueue = contacts,
                                 _ work: @escaping @Sendable () throws -> T) async throws -> T {
        let flag = OSAllocatedUnfairLock(initialState: false)
        let waiter = OSAllocatedUnfairLock<CheckedContinuation<T, Error>?>(initialState: nil)
        @Sendable func takeWaiter() -> CheckedContinuation<T, Error>? {
            waiter.withLock { value in
                defer { value = nil }
                return value
            }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiter.withLock { $0 = continuation }
                if flag.withLock({ $0 }) {
                    takeWaiter()?.resume(throwing: CancellationError())
                    return
                }
                queue.async {
                    let result = Result {
                        try $cancellation.withValue(flag) {
                            try checkCancellation()
                            let value = try work()
                            try checkCancellation()
                            return value
                        }
                    }
                    takeWaiter()?.resume(with: result)
                }
            }
        } onCancel: {
            flag.withLock { $0 = true }
            takeWaiter()?.resume(throwing: CancellationError())
        }
    }
}

// MARK: Contacts

public final class ContactsBridge: @unchecked Sendable {
    let store = CNContactStore()
    private let cache = IndexCache()
    func invalidateContactIndex() { cache.invalidate() }
    public init() {}

    struct Index: Sendable {
        var records: [SearchRecord] = []
        var positions: [String: Int] = [:]
        var names: [String: String] = [:]

        mutating func append(_ record: SearchRecord) {
            let person = record.person
            guard positions[person.id] == nil else { return }
            positions[person.id] = records.count
            records.append(record)
            guard !person.name.isEmpty else { return }
            for handle in person.handles { names[MessagesHistoryReader.normalize(handle)] = person.name }
        }
    }

    final class IndexCache: @unchecked Sendable {
        private struct State {
            var index: Index?
            var expires = ContinuousClock.now
            var generation = 0
        }
        private let state = OSAllocatedUnfairLock(initialState: State())
        private let loading = NSLock()
        private var observer: NSObjectProtocol?

        init() {
            observer = NotificationCenter.default.addObserver(forName: .CNContactStoreDidChange,
                                                               object: nil, queue: nil) { [weak self] _ in
                self?.invalidate()
            }
        }

        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

        func invalidate() {
            state.withLock {
                $0.generation += 1
                $0.index = nil
            }
        }

        func load(now: ContinuousClock.Instant = .now, _ build: () throws -> Index) throws -> Index {
            try loading.withLock {
                try PeopleLookup.checkCancellation()
                let snapshot = state.withLock { $0 }
                if let index = snapshot.index, now < snapshot.expires { return index }
                let index = try build()
                try PeopleLookup.checkCancellation()
                state.withLock { current in
                    // A mid-scan change requires a fresh scan on the next lookup.
                    // The current caller can still use the records just enumerated.
                    guard current.generation == snapshot.generation else { return }
                    current.index = index
                    current.expires = now + .seconds(60)
                }
                return index
            }
        }
    }

    private func index() throws -> Index {
        try cache.load {
            var index = Index()
            let request = CNContactFetchRequest(keysToFetch: Self.keys)
            try store.enumerateContacts(with: request) { contact, stop in
                if PeopleLookup.isCancelled { stop.pointee = true; return }
                index.append(self.searchRecord(contact))
            }
            return index
        }
    }

    public var authorized: Bool {
        SystemPermissions.contactsState == .authorized
    }

    public func request() async -> Bool { (try? await store.requestAccess(for: .contacts)) ?? false }

    public struct NewContact: Sendable {
        public struct Entry: Sendable, Identifiable {
            public enum Label: Hashable, Sendable { case mobile, work, home, other, custom(String?) }
            public let id = UUID()
            var originalID: String?
            public var label: Label
            public var value: String

            public init(_ label: Label, _ value: String = "") {
                self.label = label
                self.value = value
            }

            var systemLabel: String? {
                switch label {
                case .mobile: CNLabelPhoneNumberMobile
                case .work: CNLabelWork
                case .home: CNLabelHome
                case .other: CNLabelOther
                case .custom(let label): label
                }
            }
        }

        public var familyName = ""
        public var givenName = ""
        public var nickname = ""
        public var organizationName = ""
        public var jobTitle = ""
        public var phones: [Entry] = [.init(.mobile)]
        public var emails: [Entry] = [.init(.home)]

        public init() {}

        public var isValid: Bool {
            [givenName, familyName, nickname, organizationName].contains {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
    }

    public static func mutableContact(from input: NewContact) -> CNMutableContact {
        let contact = CNMutableContact()
        func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        contact.familyName = trim(input.familyName)
        contact.givenName = trim(input.givenName)
        contact.nickname = trim(input.nickname)
        contact.organizationName = trim(input.organizationName)
        contact.jobTitle = trim(input.jobTitle)
        contact.phoneNumbers = input.phones.compactMap { entry in
            let value = trim(entry.value)
            guard !value.isEmpty else { return nil }
            return CNLabeledValue(label: entry.systemLabel, value: CNPhoneNumber(stringValue: value))
        }
        contact.emailAddresses = input.emails.compactMap { entry in
            let value = trim(entry.value)
            guard !value.isEmpty else { return nil }
            return CNLabeledValue(label: entry.systemLabel, value: value as NSString)
        }
        return contact
    }

    public enum CreationError: Error { case missingIdentity }

    public func createContact(_ input: NewContact) throws -> String {
        guard input.isValid else { throw CreationError.missingIdentity }
        let contact = Self.mutableContact(from: input)
        let request = CNSaveRequest()
        request.add(contact, toContainerWithIdentifier: nil)
        try store.execute(request)
        invalidateContactIndex()
        return contact.identifier
    }

    static let keys: [CNKeyDescriptor] = [
        CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
        CNContactGivenNameKey as CNKeyDescriptor,
        CNContactFamilyNameKey as CNKeyDescriptor,
        CNContactMiddleNameKey as CNKeyDescriptor,
        CNContactNicknameKey as CNKeyDescriptor,
        CNContactPhoneticGivenNameKey as CNKeyDescriptor,
        CNContactPhoneticFamilyNameKey as CNKeyDescriptor,
        CNContactPhoneticMiddleNameKey as CNKeyDescriptor,
        CNContactPhoneNumbersKey as CNKeyDescriptor,
        CNContactEmailAddressesKey as CNKeyDescriptor,
        CNContactOrganizationNameKey as CNKeyDescriptor,
        CNContactIdentifierKey as CNKeyDescriptor,
    ]

    public struct Person: Sendable, Hashable {
        public var id: String
        public var name: String
        public var nickname: String
        public var isMyCard = false
        typealias Field = SearchResult.ContactDetails.Field
        var phoneFields: [Field]
        var emailFields: [Field]
        var additionalFields: [Field] = []
        public var phones: [String] {
            get { phoneFields.map(\.value) }
            set { phoneFields = newValue.map { Field($0) } }
        }
        public var emails: [String] {
            get { emailFields.map(\.value) }
            set { emailFields = newValue.map { Field($0) } }
        }
        public var organization: String
        public var thumbnailImageData: Data?
        public var handles: [String] { phones + emails }

        public init(id: String, name: String, nickname: String = "", phones: [String], emails: [String], organization: String,
                    thumbnailImageData: Data? = nil) {
            self.init(id: id, name: name, nickname: nickname, phoneFields: phones.map { Field($0) },
                      emailFields: emails.map { Field($0) }, organization: organization, thumbnailImageData: thumbnailImageData)
        }

        init(id: String, name: String, nickname: String, phoneFields: [Field], emailFields: [Field],
             organization: String, thumbnailImageData: Data?) {
            self.id = id
            self.name = name
            self.nickname = nickname
            self.phoneFields = phoneFields
            self.emailFields = emailFields
            self.organization = organization
            self.thumbnailImageData = thumbnailImageData
        }
    }

    struct SearchRecord: Sendable {
        var person: Person
        var primaryNames: [String]
        var secondaryNames: [String]
    }

    func person(_ c: CNContact) -> Person {
        let formatted = CNContactFormatter.string(from: c, style: .fullName)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let nickname = c.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let organization = c.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
        let phones = c.phoneNumbers.map { Person.Field($0.value.stringValue, label: $0.label) }
        let emails = c.emailAddresses.map { Person.Field($0.value as String, label: $0.label) }
        let displayName = [formatted, nickname, organization].first { !$0.isEmpty }
            ?? phones.first?.value ?? emails.first?.value ?? ""
        return Person(
            id: c.identifier,
            name: displayName,
            nickname: nickname,
            phoneFields: phones,
            emailFields: emails,
            organization: organization,
            thumbnailImageData: c.isKeyAvailable(CNContactThumbnailImageDataKey) ? c.thumbnailImageData : nil
        )
    }

    func searchRecord(_ c: CNContact, myCardID: String? = nil) -> SearchRecord {
        var p = person(c)
        p.isMyCard = p.id == myCardID
        let family = c.familyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let middle = c.middleName.trimmingCharacters(in: .whitespacesAndNewlines)
        let given = c.givenName.trimmingCharacters(in: .whitespacesAndNewlines)
        let familyGiven = [family, middle, given].filter { !$0.isEmpty }.joined()
        let givenFamily = [given, middle, family].filter { !$0.isEmpty }.joined()
        let primary = [p.name, familyGiven, givenFamily, family, middle, given, p.nickname]
            .filter { !$0.isEmpty }
        let phoneticFamily = c.phoneticFamilyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let phoneticMiddle = c.phoneticMiddleName.trimmingCharacters(in: .whitespacesAndNewlines)
        let phoneticGiven = c.phoneticGivenName.trimmingCharacters(in: .whitespacesAndNewlines)
        let phoneticCombined = [phoneticFamily, phoneticMiddle, phoneticGiven].filter { !$0.isEmpty }.joined(separator: " ")
        let secondary = [p.organization, phoneticCombined, phoneticFamily, phoneticMiddle, phoneticGiven]
            .filter { !$0.isEmpty }
        return SearchRecord(person: p, primaryNames: primary, secondaryNames: secondary)
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func compact(_ value: String) -> String {
        String(value.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
    }

    static func match(
        query rawQuery: String,
        in records: [SearchRecord],
        predicateMatchedIDs: Set<String> = [],
        limit: Int
    ) -> [Person] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        let normalizedQuery = normalize(trimmed)
        let compactQuery = compact(normalizedQuery)
        let tokens = normalizedQuery.split(whereSeparator: \.isWhitespace).map { token in
            (text: String(token), pinyin: PinyinMatcher.normalizeQuery(String(token)))
        }
        let queryDigits = normalizedQuery.contains { $0.isLetter || $0 == "@" }
            ? "" : String(normalizedQuery.filter(\.isNumber))
        let pinyin = PinyinMatcher.normalizeQuery(normalizedQuery)

        var ranked: [(rank: Int, person: Person)] = []
        for record in records {
            guard !PeopleLookup.isCancelled else { return [] }
            let primaryNorms = record.primaryNames.map(normalize).filter { !$0.isEmpty }
            let primaryCompacts = primaryNorms.map(compact).filter { !$0.isEmpty }
            let secondaryNorms = record.secondaryNames.map(normalize).filter { !$0.isEmpty }
            let secondaryCompacts = secondaryNorms.map(compact).filter { !$0.isEmpty }

            lazy var names = primaryCompacts + secondaryCompacts
            lazy var candidates = Set(names).compactMap { PinyinCandidate($0) }
            func matchesPinyin(_ bytes: [UInt8]?) -> Bool {
                guard let bytes else { return false }
                return candidates.contains { PinyinMatcher.matches(queryBytes: bytes, in: $0) }
            }

            let rank: Int?
            if primaryNorms.contains(normalizedQuery)
                || (!compactQuery.isEmpty && primaryCompacts.contains(compactQuery)) {
                rank = 0
            } else if primaryNorms.contains(where: { name in
                name.hasPrefix(normalizedQuery)
                    || name.split(whereSeparator: \.isWhitespace).contains(where: { $0.hasPrefix(normalizedQuery) })
            }) || (!compactQuery.isEmpty && primaryCompacts.contains(where: { $0.hasPrefix(compactQuery) }))
                || predicateMatchedIDs.contains(record.person.id) {
                rank = 1
            } else if primaryNorms.contains(where: { $0.contains(normalizedQuery) })
                || (!compactQuery.isEmpty && primaryCompacts.contains(where: { $0.contains(compactQuery) })) {
                rank = 2
            } else if tokens.count > 1 && tokens.allSatisfy({ token in
                names.contains { $0.contains(token.text) } || matchesPinyin(token.pinyin)
            }) {
                rank = 3
            } else if secondaryNorms.contains(where: { $0.contains(normalizedQuery) })
                || secondaryCompacts.contains(where: { $0.contains(compactQuery) })
                || matchesPinyin(pinyin) {
                rank = 4
            } else if queryDigits.count >= 3,
                      record.person.phones.contains(where: { String(normalize($0).filter(\.isNumber)).contains(queryDigits) }) {
                rank = 5
            } else if (normalizedQuery.contains("@") || compactQuery.count >= 3),
                      record.person.emails.contains(where: { normalize($0).contains(normalizedQuery) }) {
                rank = 5
            } else {
                rank = nil
            }

            if let rank {
                ranked.append((rank, record.person))
            }
        }

        ranked.sort { lhs, rhs in
            if lhs.person.isMyCard != rhs.person.isMyCard { return lhs.person.isMyCard }
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            if lhs.person.name.count != rhs.person.name.count { return lhs.person.name.count < rhs.person.name.count }
            let order = lhs.person.name.localizedStandardCompare(rhs.person.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.person.id < rhs.person.id
        }
        return Array(ranked.prefix(limit).map(\.person))
    }

    static func browse(_ records: [SearchRecord], limit: Int) -> [Person] {
        guard limit > 0 else { return [] }
        let sorted = records.map(\.person).filter { !$0.name.isEmpty }.sorted {
            if $0.isMyCard != $1.isMyCard { return $0.isMyCard }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        return Array(sorted.prefix(limit))
    }

    public func search(_ name: String, limit: Int, allowEmpty: Bool = false) throws -> [Person] {
        try search(name, limit: limit, allowEmpty: allowEmpty, forLauncher: false)
    }

    private func search(_ name: String, limit: Int, allowEmpty: Bool, forLauncher: Bool) throws -> [Person] {
        guard authorized else { throw ToolError(.permissionDenied, CoreLocalization.text("未获得通讯录访问权限")) }
        let query = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowEmpty || !query.isEmpty, limit > 0 else { return [] }
        try PeopleLookup.checkCancellation()
        // Identify My Card before truncating results. Other tools keep their normal ranking.
        let myCardID = forLauncher ? launcherMyCardID : nil
        // Apple's predicateForContacts(matchingName:) only matches word prefixes, so searching "爸"
        // misses "老爸" or "张爸爸". Combine it with the cached unified records for substring and nickname matches.
        let predicateMatched: [CNContact] = query.isEmpty ? [] : (try? store.unifiedContacts(
            matching: CNContact.predicateForContacts(matchingName: query),
            keysToFetch: Self.keys
        )) ?? []
        try PeopleLookup.checkCancellation()
        let predicateIDs = Set(predicateMatched.map(\.identifier))
        let snapshot = try index()
        var records = snapshot.records
        if let myCardID, let position = snapshot.positions[myCardID] {
            records[position].person.isMyCard = true
        }
        if query.isEmpty { return Self.browse(records, limit: limit) }
        for contact in predicateMatched where snapshot.positions[contact.identifier] == nil {
            records.append(self.searchRecord(contact, myCardID: myCardID))
        }
        return Self.match(query: query, in: records, predicateMatchedIDs: predicateIDs, limit: limit)
    }

    /// Keep photos and personal details out of the full scan and the AI tools.
    func launcherPeople(_ query: String, limit: Int, allowEmpty: Bool) throws -> [Person] {
        var people = try search(query, limit: limit, allowEmpty: allowEmpty, forLauncher: true)
        try PeopleLookup.checkCancellation()
        guard !people.isEmpty, authorized else { return [] }
        let predicate = CNContact.predicateForContacts(withIdentifiers: people.map(\.id))
        let matches = try? store.unifiedContacts(matching: predicate, keysToFetch: Self.launcherDetailKeys)
        let byID = Dictionary((matches ?? []).map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        for i in people.indices {
            try PeopleLookup.checkCancellation()
            if let card = byID[people[i].id] {
                people[i].thumbnailImageData = card.thumbnailImageData
                people[i].additionalFields = Self.additionalFields(card)
            }
        }
        return people
    }

    public func get(_ id: String) throws -> Person {
        guard authorized else { throw ToolError(.permissionDenied, CoreLocalization.text("未获得通讯录访问权限")) }
        let keys = Self.keys + [CNContactThumbnailImageDataKey as CNKeyDescriptor]
        do { return person(try store.unifiedContact(withIdentifier: id, keysToFetch: keys)) } catch {
            throw ToolError(.targetNotFound, CoreLocalization.text("找不到联系人"))
        }
    }

    /// Normalized phone/email → display name, for labelling Messages senders. Empty without Contacts access.
    public func nameIndex() -> [String: String] {
        guard authorized else { return [:] }
        return (try? index().names) ?? [:]
    }
}

public struct ContactsSearchTool: ToolAdapter {
    let contacts: ContactsBridge
    public init(_ c: ContactsBridge) { contacts = c }
    public var definition: ToolDefinition {
        ToolDefinition(name: "contacts_search", summary: CoreLocalization.text("按姓名、昵称或关键词模糊查找联系人（返回全部匹配候选）"),
                       inputSchema: Args.schema(["name": Args.stringProp, "limit": Args.intProp], required: ["name"]),
                       source: .contacts, effect: .read, confirmation: .never, externallyExposable: true)
    }
    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let r = try await PeopleLookup.run {
            try contacts.search(try Args.requiredString(a, "name"), limit: Args.int(a["limit"], default: 10, max: 50))
        }
        return AdapterOutput(output: .array(r.map {
            var entry: [String: JSONValue] = [
                "id": .string($0.id),
                "name": .string($0.name),
                "organization": .string($0.organization),
                "phones": .array($0.phones.map { .string($0) }),
                "emails": .array($0.emails.map { .string($0) })
            ]
            if !$0.nickname.isEmpty { entry["nickname"] = .string($0.nickname) }
            return .object(entry)
        }), targets: r.map { TargetRef(kind: "contact", identifier: $0.id) })
    }
}

// MARK: Messages draft hand-off

/// Prepares a Messages draft without sending or reading history.
/// In-app Agent calls prepare the draft card without activating Messages so the AI window stays uncovered
/// until the user clicks "Open in Messages"; external/direct callers hand off to Messages immediately.
public struct MessagesDraftTool: ToolAdapter {
    public typealias Handoff = @Sendable (URL, String) async -> Bool

    let contacts: ContactsBridge
    let handoff: Handoff

    public init(_ c: ContactsBridge, handoff: @escaping Handoff = MessagesDraftTool.defaultHandoff) {
        contacts = c
        self.handoff = handoff
    }

    public static let defaultHandoff: Handoff = { url, body in
        await MainActor.run {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(body, forType: .string)
            return NSWorkspace.shared.open(url)
        }
    }

    public var definition: ToolDefinition {
        ToolDefinition(name: "messages_prepare_draft", summary: CoreLocalization.text("准备信息草稿（对话中生成草稿卡片，点击按钮后在 Messages 中打开并由用户手动发送）"),
                       inputSchema: Args.schema(["contactID": Args.stringProp,
                                                 "handle": ["type": "string", "description": .string(CoreLocalization.text("电话号码或邮箱；联系人有多个时必填"))],
                                                 "body": Args.stringProp], required: ["body"]),
                       source: .messages, effect: .write, writeKind: .handoff, confirmation: .explicitDirectOtherwiseConfirm, externallyExposable: true)
    }

    /// Resolves exactly one recipient handle; multiple numbers require an explicit choice.
    func recipient(_ a: JSONValue) throws -> (handle: String, display: String) {
        let handle = try Args.string(a["handle"], "handle", required: false)
        if let cid = try Args.string(a["contactID"], "contactID", required: false) {
            let p = try contacts.get(cid)
            if let handle {
                guard p.handles.contains(handle) else { throw ToolError(.invalidArguments, CoreLocalization.format("该号码不属于「%@」", String(describing: p.name))) }
                return (handle, "\(p.name)（\(handle)）")
            }
            guard p.handles.count == 1 else {
                if p.handles.isEmpty { throw ToolError(.targetNotFound, CoreLocalization.format("「%@」没有电话或邮箱", String(describing: p.name))) }
                throw ToolError(.ambiguousTarget, CoreLocalization.format("请选择「%@」的号码：", String(describing: p.name)) + p.handles.joined(separator: "、"))
            }
            return (p.handles[0], "\(p.name)（\(p.handles[0])）")
        }
        guard let handle, Self.isValidHandle(handle) else { throw ToolError(.invalidArguments, CoreLocalization.text("缺少有效的收件人")) }
        return (handle, handle)
    }

    public static func isValidHandle(_ h: String) -> Bool {
        if h.contains("@") { return h.split(separator: "@").count == 2 && !h.contains(" ") }
        let digits = h.filter(\.isNumber)
        return digits.count >= 3 && h.allSatisfy { $0.isNumber || "+-() ".contains($0) }
    }

    public static func draftURL(handle: String, body: String) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        guard let h = handle.filter({ !" ()-".contains($0) }).addingPercentEncoding(withAllowedCharacters: allowed),
              let b = body.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "sms:\(h)&body=\(b)")
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let r = try await PeopleLookup.run { try recipient(a) }
        return ConfirmationPreview(target: "Messages：\(r.display)", changes: ["草稿：" + (try Args.requiredString(a, "body"))],
                                   note: "只会打开草稿，需要你在 Messages 中手动发送")
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        try await executeDraft(a, openImmediately: true)
    }

    public func execute(_ a: JSONValue, requestID: String, origin: CallerOrigin) async throws -> AdapterOutput {
        switch origin {
        case .agent:
            return try await executeDraft(a, openImmediately: false)
        case .launcher, .mcp:
            return try await executeDraft(a, openImmediately: true)
        }
    }

    private func executeDraft(_ a: JSONValue, openImmediately: Bool) async throws -> AdapterOutput {
        let r = try await PeopleLookup.run { try recipient(a) }
        let body = try Args.requiredString(a, "body")
        let url = Self.draftURL(handle: r.handle, body: body)
        if !openImmediately {
            return AdapterOutput(output: ["recipient": .string(r.display), "handle": .string(r.handle),
                                          "body": .string(body), "opened": .bool(false), "copiedToClipboard": .bool(false),
                                          "sent": false,
                                          "note": .string(CoreLocalization.text("草稿已准备好，请点击「在信息中打开」在 Messages 中查看并手动发送"))],
                                 targets: [TargetRef(kind: "messagesDraft", identifier: r.handle)])
        }
        let opened: Bool
        if let url {
            opened = await handoff(url, body)
        } else {
            await MainActor.run {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(body, forType: .string)
            }
            opened = false
        }
        return AdapterOutput(output: ["recipient": .string(r.display), "handle": .string(r.handle),
                                      "body": .string(body), "opened": .bool(opened), "copiedToClipboard": true,
                                      "sent": false,
                                      "note": .string(opened ? CoreLocalization.text("已打开草稿；若正文未预填，可直接粘贴") : CoreLocalization.text("未能打开 Messages，正文已复制"))],
                             targets: [TargetRef(kind: "messagesDraft", identifier: r.handle)])
    }
}

// MARK: Shortcuts

public struct ShortcutsListTool: ToolAdapter {
    public init() {}
    public var definition: ToolDefinition {
        ToolDefinition(name: "shortcuts_list", summary: CoreLocalization.text("列出可用的快捷指令"), inputSchema: Args.schema([:], required: []),
                       source: .shortcuts, effect: .read, confirmation: .never, externallyExposable: true)
    }
    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        AdapterOutput(output: .array(await ShortcutsService.list().map { .string($0) }))
    }
}

public struct ShortcutsRunTool: ToolAdapter {
    public init() {}
    public var definition: ToolDefinition {
        ToolDefinition(name: "shortcuts_run", summary: CoreLocalization.text("运行指定快捷指令（需确认；报告开始与结束状态）"),
                       inputSchema: Args.schema(["name": Args.stringProp, "input": Args.stringProp], required: ["name"]),
                       source: .shortcuts, effect: .write, writeKind: .handoff, confirmation: .always, externallyExposable: true)
    }
    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let name = try Args.requiredString(a, "name")
        guard await ShortcutsService.list().contains(name) else { throw ToolError(.targetNotFound, CoreLocalization.format("找不到快捷指令「%@」", String(describing: name))) }
        return ConfirmationPreview(target: "快捷指令「\(name)」",
                                   changes: a["input"]?.stringValue.map { ["输入：" + String($0.prefix(200))] } ?? ["无输入"],
                                   note: "快捷指令可能执行其自身定义的任意操作")
    }
    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let name = try Args.requiredString(a, "name")
        for await state in ShortcutsService.run(name: name, input: a["input"]?.stringValue) {
            switch state {
            case .started: continue
            case .completed(let out): return AdapterOutput(output: ["name": .string(name), "output": .string(out)])
            case .failed(let m): throw ToolError(.adapterFailure, CoreLocalization.format("快捷指令失败：%@", String(describing: m)))
            }
        }
        throw ToolError(.cancelled, CoreLocalization.text("快捷指令已取消"))
    }
    /// A shortcut's effects cannot be read back; only report what the run itself returned.
    public func readback(_ a: JSONValue, output: AdapterOutput?) async -> JSONValue? { output?.output }
}

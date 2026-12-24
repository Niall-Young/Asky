@preconcurrency import Contacts
import Foundation
import ToolService

extension ContactsBridge {
    public struct Edit: Sendable {
        public let id: String
        public let original: NewContact

        public init(id: String, original: NewContact) {
            self.id = id
            self.original = original
        }
    }

    private func editableCard(_ identifier: String) throws -> CNContact {
        guard authorized else { throw EditError.unavailable }
        let card = try store.unifiedContact(withIdentifier: identifier,
                                            keysToFetch: Self.keys + [CNContactJobTitleKey as CNKeyDescriptor])
        guard card.identifier == identifier else { throw EditError.unavailable }
        return card
    }

    enum EditError: Error { case unavailable, changed }

    static func draft(_ card: CNContact) -> NewContact {
        func entry(_ id: String, _ label: String?, _ value: String) -> NewContact.Entry {
            let type: NewContact.Entry.Label = switch label {
            case CNLabelPhoneNumberMobile: .mobile
            case CNLabelHome: .home
            case CNLabelWork: .work
            case CNLabelOther: .other
            default: .custom(label)
            }
            var item = NewContact.Entry(type, value)
            item.originalID = id
            return item
        }
        var input = NewContact()
        input.familyName = card.familyName
        input.givenName = card.givenName
        input.nickname = card.nickname
        input.organizationName = card.organizationName
        input.jobTitle = card.jobTitle
        input.phones = card.phoneNumbers.map { entry($0.identifier, $0.label, $0.value.stringValue) }
        input.emails = card.emailAddresses.map { entry($0.identifier, $0.label, $0.value as String) }
        return input
    }

    public func beginEdit(id: String) throws -> Edit {
        Edit(id: id, original: Self.draft(try editableCard(id)))
    }

    /// Refetch on save. Keep fields outside the editor and existing labeled-value identifiers intact.
    static func applying(_ input: NewContact, to card: CNContact, original: NewContact) throws -> CNMutableContact {
        let current = draft(card)
        func matches(_ a: [NewContact.Entry], _ b: [NewContact.Entry]) -> Bool {
            a.elementsEqual(b) { $0.originalID == $1.originalID && $0.label == $1.label && $0.value == $1.value }
        }
        guard current.familyName == original.familyName, current.givenName == original.givenName,
              current.nickname == original.nickname, current.organizationName == original.organizationName,
              current.jobTitle == original.jobTitle, matches(current.phones, original.phones),
              matches(current.emails, original.emails) else { throw EditError.changed }
        guard let updated = card.mutableCopy() as? CNMutableContact else { throw EditError.unavailable }
        func trim(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
        if input.familyName != original.familyName { updated.familyName = trim(input.familyName) }
        if input.givenName != original.givenName { updated.givenName = trim(input.givenName) }
        if input.nickname != original.nickname { updated.nickname = trim(input.nickname) }
        if input.organizationName != original.organizationName { updated.organizationName = trim(input.organizationName) }
        if input.jobTitle != original.jobTitle { updated.jobTitle = trim(input.jobTitle) }
        if !matches(input.phones, original.phones) {
            updated.phoneNumbers = input.phones.compactMap { entry in
                let text = trim(entry.value)
                guard !text.isEmpty else { return nil }
                let number = CNPhoneNumber(stringValue: text)
                let old = card.phoneNumbers.first { $0.identifier == entry.originalID }
                return old?.settingLabel(entry.systemLabel, value: number) ?? CNLabeledValue(label: entry.systemLabel, value: number)
            }
        }
        if !matches(input.emails, original.emails) {
            updated.emailAddresses = input.emails.compactMap { entry in
                let text = trim(entry.value) as NSString
                guard text.length > 0 else { return nil }
                let old = card.emailAddresses.first { $0.identifier == entry.originalID }
                return old?.settingLabel(entry.systemLabel, value: text) ?? CNLabeledValue(label: entry.systemLabel, value: text)
            }
        }
        return updated
    }

    public func saveEdit(_ edit: Edit, input: NewContact) throws {
        let updated = try Self.applying(input, to: editableCard(edit.id), original: edit.original)
        let request = CNSaveRequest()
        request.update(updated)
        try store.execute(request)
        invalidateContactIndex()
    }

    public func deleteContact(id: String, expectedName: String) throws {
        let card = try editableCard(id)
        guard person(card).name == expectedName, let target = card.mutableCopy() as? CNMutableContact else {
            throw EditError.changed
        }
        let request = CNSaveRequest()
        request.delete(target)
        try store.execute(request)
        invalidateContactIndex()
    }
}

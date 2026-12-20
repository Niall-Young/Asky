@preconcurrency import Contacts
import Contracts
import Foundation

extension ContactsBridge {
    var launcherMyCardID: String? {
        try? store.unifiedMeContactWithKeys(toFetch: [CNContactIdentifierKey as CNKeyDescriptor]).identifier
    }

    static let launcherDetailKeys = [
        CNContactIdentifierKey, CNContactThumbnailImageDataKey, CNContactJobTitleKey, CNContactDepartmentNameKey,
        CNContactInstantMessageAddressesKey, CNContactSocialProfilesKey, CNContactUrlAddressesKey,
        CNContactPostalAddressesKey, CNContactBirthdayKey, CNContactDatesKey, CNContactRelationsKey
    ] as [CNKeyDescriptor]

    static func additionalFields(_ card: CNContact) -> [SearchResult.ContactDetails.Field] {
        var fields: [SearchResult.ContactDetails.Field] = []
        func add(_ value: String, label: String? = nil, key: String) {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            let raw = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = raw.isEmpty ? CNContact.localizedString(forKey: key) : CNLabeledValue<NSString>.localizedString(forLabel: raw)
            let field = SearchResult.ContactDetails.Field(value, label: name)
            if !fields.contains(field) { fields.append(field) }
        }
        for entry in card.instantMessageAddresses {
            let account = entry.value
            add(account.username, label: account.service.isEmpty ? entry.label : account.service,
                key: CNContactInstantMessageAddressesKey)
        }
        for entry in card.socialProfiles {
            let profile = entry.value
            let label = profile.service.isEmpty ? entry.label : profile.service
            add(profile.username.isEmpty ? profile.userIdentifier : profile.username,
                label: label, key: CNContactSocialProfilesKey)
            add(profile.urlString, label: label, key: CNContactUrlAddressesKey)
        }
        for entry in card.urlAddresses {
            add(entry.value as String, label: entry.label, key: CNContactUrlAddressesKey)
        }
        add(card.jobTitle, key: CNContactJobTitleKey)
        add(card.departmentName, key: CNContactDepartmentNameKey)
        for entry in card.postalAddresses {
            add(CNPostalAddressFormatter.string(from: entry.value, style: .mailingAddress),
                label: entry.label, key: CNContactPostalAddressesKey)
        }
        func dateText(_ components: DateComponents) -> String {
            guard let month = components.month, let day = components.day else { return "" }
            let year = components.year.map { String($0) + "-" } ?? ""
            return year + String(format: "%02d-%02d", month, day)
        }
        if let birthday = card.birthday { add(dateText(birthday), key: CNContactBirthdayKey) }
        for entry in card.dates {
            add(dateText(entry.value as DateComponents), label: entry.label, key: CNContactDatesKey)
        }
        for entry in card.contactRelations {
            add(entry.value.name, label: entry.label, key: CNContactRelationsKey)
        }
        return fields
    }

    public func launcherContact(id: String) throws -> SearchResult? {
        guard authorized else { return nil }
        let card = try store.unifiedContact(withIdentifier: id, keysToFetch: Self.keys + Self.launcherDetailKeys)
        guard card.identifier == id, authorized else { return nil }
        var person = person(card)
        person.isMyCard = card.identifier == launcherMyCardID
        person.additionalFields = Self.additionalFields(card)
        return ContactsSearchProvider.result(person)
    }
}

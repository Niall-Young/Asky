@preconcurrency import Contacts
import Contracts
import CryptoKit
import Foundation
import ToolService

func operationRevision(_ data: Data) -> String {
    Data(SHA256.hash(data: data)).base64EncodedString()
}

struct ContactSnapshot: Sendable, Equatable {
    let id: String
    let fields: JSONValue
    let revision: String

    init(id: String, fields: JSONValue, token: Data) {
        self.id = id
        self.fields = fields
        revision = operationRevision(token + Data(id.utf8) + fields.canonicalData())
    }

    func field(_ key: String, index: Int) throws -> String {
        let value = fields[key]?.arrayValue.flatMap { $0.indices.contains(index) ? $0[index].stringValue : nil }
            ?? (index == 0 ? fields[key]?.stringValue : nil)
        guard let value, !value.isEmpty else { throw invalidTarget("field") }
        return value
    }
}

struct ContactRuntime: Sendable {
    var authorized: @Sendable () -> Bool
    var search: @Sendable (String, Int) async throws -> [String]
    var snapshot: @Sendable (String) throws -> ContactSnapshot
    var save: @Sendable (ContactSnapshot, JSONValue, Bool) throws -> String

    init(_ bridge: ContactsBridge = ContactsBridge()) {
        authorized = { bridge.authorized }
        search = { query, limit in
            let output = try await ContactsSearchTool(bridge).execute(["name": .string(query), "limit": .number(Double(limit))])
            return output.output.arrayValue?.compactMap { $0["id"]?.stringValue } ?? []
        }
        snapshot = { try bridge.operationContact($0).0 }
        save = { try bridge.saveOperation($0, changes: $1, deleting: $2) }
    }
}

private extension ContactsBridge {
    func operationContact(_ id: String) throws -> (ContactSnapshot, CNMutableContact) {
        guard authorized else { throw permissionStop(.contacts) }
        let contact: CNMutableContact
        if id.isEmpty {
            contact = CNMutableContact()
        } else {
            guard let record = try? store.unifiedContact(withIdentifier: id, keysToFetch: Self.keys),
                  let editable = record.mutableCopy() as? CNMutableContact else { throw staleTarget() }
            contact = editable
        }
        let fields: JSONValue = [
            "givenName": .string(contact.givenName), "familyName": .string(contact.familyName),
            "nickname": .string(contact.nickname), "organization": .string(contact.organizationName),
            "phones": .array(contact.phoneNumbers.map { .string($0.value.stringValue) }),
            "emails": .array(contact.emailAddresses.map { .string($0.value as String) })
        ]
        return (ContactSnapshot(id: id, fields: fields, token: store.currentHistoryToken ?? Data()), contact)
    }

    func saveOperation(_ expected: ContactSnapshot, changes: JSONValue, deleting: Bool) throws -> String {
        let (actual, contact) = try operationContact(expected.id)
        guard actual == expected else { throw staleTarget() }
        let request = CNSaveRequest()
        if deleting {
            request.delete(contact)
        } else {
            if let name = changes["givenName"]?.stringValue { contact.givenName = name }
            if let name = changes["familyName"]?.stringValue { contact.familyName = name }
            if let value = changes["nickname"]?.stringValue { contact.nickname = value }
            if let value = changes["organization"]?.stringValue { contact.organizationName = value }
            if let phones = changes["phones"]?.arrayValue {
                contact.phoneNumbers = phones.enumerated().map { i, field in
                    let number = CNPhoneNumber(stringValue: field.stringValue ?? "")
                    return contact.phoneNumbers.indices.contains(i) ? contact.phoneNumbers[i].settingValue(number)
                        : CNLabeledValue(label: CNLabelPhoneNumberMobile, value: number)
                }
            }
            if let emails = changes["emails"]?.arrayValue {
                contact.emailAddresses = emails.enumerated().map { i, field in
                    let email = (field.stringValue ?? "") as NSString
                    return contact.emailAddresses.indices.contains(i) ? contact.emailAddresses[i].settingValue(email)
                        : CNLabeledValue(label: CNLabelHome, value: email)
                }
            }
            if expected.id.isEmpty { request.add(contact, toContainerWithIdentifier: nil) }
            else { request.update(contact) }
        }
        try store.execute(request)
        invalidateContactIndex()
        return contact.identifier
    }
}

extension OperationTool {
    private func contact(_ ref: String?) async throws -> ContactSnapshot {
        guard host.people.authorized() else { throw permissionStop(.contacts) }
        guard let ref else { return try await desktopIO { try host.people.snapshot("") } }
        guard case .contact(let previous) = try refs.operation(ref),
              try await desktopIO({ try host.people.snapshot(previous.id) }) == previous else { throw staleTarget() }
        return previous
    }

    private func contactJSON(_ value: ContactSnapshot) throws -> JSONValue {
        ["contactRef": .string(try refs.issue(.operation(.contact(value)))),
         "revision": .string(value.revision), "fields": value.fields]
    }

    func contactRead(_ action: String, _ a: JSONValue) async throws -> AdapterOutput {
        if action == "get" {
            let item = try await contact(Args.requiredString(a, "contactRef"))
            return AdapterOutput(output: try contactJSON(item))
        }
        guard action == "search" else { throw invalidTarget("action") }
        let initial = try await contact(nil)
        let revision = try refs.issue(.operation(.contact(initial)))
        let ids = a["query"] == nil ? [] : try await host.people.search(a.text("query"), a.pageLimit)
        let rows = try await desktopIO { try ids.map(host.people.snapshot) }
        return desktopResult(action, "completed", ["matches": .array(try rows.map(contactJSON)), "createRevision": .string(revision)])
    }

    private func validRecipient(_ value: String, email: Bool) -> Bool {
        guard MessagesDraftTool.isValidHandle(value), email == value.contains("@") else { return false }
        guard email else { return true }
        return value.filter { $0 == "@" }.count == 1 &&
            value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)
                .union(CharacterSet(charactersIn: ",;:?&#%<>"))) == nil
    }

    private func diff(_ item: ContactSnapshot, _ a: JSONValue, deleting: Bool) throws -> JSONValue {
        let revision = try Args.requiredString(a, "revision")
        if item.id.isEmpty {
            guard case .contact(item) = try refs.operation(revision) else { throw staleTarget() }
        } else if item.revision != revision { throw staleTarget() }
        if deleting { return ["before": item.fields, "after": .null] }
        guard let changes = a["fields"]?.objectValue, !changes.isEmpty else { throw invalidTarget("fields") }
        var after = item.fields.objectValue ?? [:]
        for (key, value) in changes {
            switch key {
            case "givenName", "familyName", "organization", "nickname":
                guard let text = value.stringValue, text.count < 512, !text.contains("\0") else { throw invalidTarget(key) }
            case "phones", "emails":
                guard let fields = value.arrayValue, fields.count <= 30, fields.allSatisfy({
                    guard let text = $0.stringValue, text.count <= 256 else { return false }
                    return validRecipient(text, email: key == "emails")
                }) else { throw invalidTarget(key) }
            default: throw invalidTarget(key)
            }
            after[key] = value
        }
        guard after.values.contains(where: { !($0.stringValue ?? "").isEmpty || !($0.arrayValue ?? []).isEmpty }),
              .object(after) != item.fields else { throw invalidTarget("fields") }
        return ["before": item.fields, "after": .object(after)]
    }

    func contactPlan(_ action: String, _ a: JSONValue) async throws -> DesktopWrite {
        let ref = action == "create" ? nil : try Args.requiredString(a, "contactRef")
        let item = try await contact(ref)
        let title = [item.fields.text("givenName"), item.fields.text("familyName"), item.fields.text("organization")]
            .filter { !$0.isEmpty }.joined(separator: " ")
        let index = a["index"]?.clampedInt(in: 0...30) ?? 0
        if action == "copyField" {
            if let denial = ToolAccess.denial(for: .clipboard) { throw DesktopStop(denial) }
            let value = try item.field(a.text("field"), index: index)
            return DesktopWrite(definition, .init(target: title, changes: [value])) {
                _ = try await contact(ref)
                if let denial = ToolAccess.denial(for: .clipboard) { throw DesktopStop(denial) }
                return await copied(value, action: action)
            }
        }
        if action == "handoff" {
            let destination: ContactDestination
            switch a.text("destination") {
            case "email": destination = .email
            case "phone", "call": destination = .call
            case "message": destination = .message
            default: throw invalidTarget("destination")
            }
            let value = try item.field(destination == .email ? "emails" : "phones", index: index)
            guard validRecipient(value, email: destination == .email), let url = destination.url(for: value) else { throw invalidTarget("destination") }
            return DesktopWrite(definition, .init(target: title, changes: [a.text("destination"), value]), fresh: true) {
                _ = try await contact(ref)
                let ok = await host.open(url)
                return desktopResult(action, ok ? "opened" : "failed", ["draftOpened": .bool(ok), "sent": false])
            }
        }
        let deleting = action == "delete"
        let changes = try diff(item, a, deleting: deleting)
        let details = String(decoding: changes.canonicalData(), as: UTF8.self)
        return DesktopWrite(definition, .init(target: title.isEmpty ? domain.summary : title, changes: [action], details: details), fresh: true) {
            guard try await contact(ref) == item, try diff(item, a, deleting: deleting) == changes else { throw staleTarget() }
            let id = try await desktopIO { try host.people.save(item, a["fields"] ?? [:], deleting) }
            var result = ["diff": changes]
            if !deleting {
                let saved = try await desktopIO { try host.people.snapshot(id) }
                result.merge(try contactJSON(saved).objectValue ?? [:]) { _, new in new }
                guard saved.fields == changes["after"] else { return desktopResult(action, "pending", result) }
            }
            return desktopResult(action, "completed", result)
        }
    }
}

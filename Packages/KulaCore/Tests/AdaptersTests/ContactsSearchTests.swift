import Testing
import os
import Foundation
@preconcurrency import Contacts
@testable import Adapters

@Suite struct ContactsSearchTests {
    @Test func cachedSnapshotExpiresAndStoreChangesPreventCachingInProgressScans() throws {
        let cache = ContactsBridge.IndexCache()
        let start = ContinuousClock.now
        var loads = 0
        func read(_ now: ContinuousClock.Instant) throws -> ContactsBridge.Index {
            try cache.load(now: now) {
                loads += 1
                var index = ContactsBridge.Index()
                index.append(record(id: "1", name: "Alex", emails: ["alex@example.com"]))
                return index
            }
        }
        #expect(try read(start).records.count == 1)
        #expect(try read(start + .seconds(59)).names["alex@example.com"] == "Alex")
        #expect(loads == 1)
        _ = try read(start + .seconds(60))
        #expect(loads == 2)
        NotificationCenter.default.post(name: .CNContactStoreDidChange, object: nil)
        let scanned = try cache.load(now: start + .seconds(61)) {
            var index = ContactsBridge.Index()
            index.append(record(id: "2", name: "Sam", emails: ["sam@example.com"]))
            NotificationCenter.default.post(name: .CNContactStoreDidChange, object: nil)
            return index
        }
        #expect(scanned.records.first?.person.name == "Sam")
        #expect(scanned.names["sam@example.com"] == "Sam")
        let rebuilt = try read(start + .seconds(62))
        #expect(rebuilt.names["alex@example.com"] == "Alex")
        #expect(rebuilt.names["sam@example.com"] == nil)
        _ = try read(start + .seconds(63))
        #expect(loads == 3)
    }

    @Test func cancelledLookupResumesBeforeBlockedFrameworkCallReturns() async throws {
        let queue = DispatchQueue(label: "test.people.lookup")
        let started = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        let task = Task {
            try await PeopleLookup.run(on: queue) {
                started.withLock { $0 = true }
                _ = release.wait(timeout: .now() + 4)
                #expect(PeopleLookup.isCancelled)
            }
        }
        for _ in 0..<100 where !started.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(started.withLock { $0 })
        let start = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        release.signal()
        #expect(start.duration(to: .now) < .seconds(2))
        try await PeopleLookup.run(on: queue) { #expect(!PeopleLookup.isCancelled) }
    }

    @Test func contactRequiresIdentity() {
        var draft = ContactsBridge.NewContact()
        draft.jobTitle = "Developer"
        draft.phones = [.init(.mobile, "123")]
        draft.emails = [.init(.work, "test@example.org")]
        for key in [\ContactsBridge.NewContact.familyName, \.givenName, \.nickname, \.organizationName] {
            draft[keyPath: key] = " \n "
            #expect(!draft.isValid)
            draft[keyPath: key] = " A "
            #expect(draft.isValid)
            draft[keyPath: key] = ""
        }
    }

    @Test func mapsContactWithoutAccessingStore() {
        var draft = ContactsBridge.NewContact()
        draft.familyName = " 林 "
        draft.givenName = "\nAlex "
        draft.nickname = " Lex "
        draft.organizationName = " Example "
        draft.jobTitle = " Designer\n"
        draft.phones = [.init(.mobile, " 123 "), .init(.home, " "), .init(.work, "456"),
                        .init(.home, "789"), .init(.other, " 000 ")]
        draft.emails = [.init(.home, " a@example.org "), .init(.work, "\n"),
                        .init(.work, "b@example.org"), .init(.other, "c@example.org ")]
        let card = ContactsBridge.mutableContact(from: draft)
        #expect(card.familyName == "林" && card.givenName == "Alex" && card.nickname == "Lex")
        #expect(card.organizationName == "Example" && card.jobTitle == "Designer")
        #expect(card.phoneNumbers.map(\.value.stringValue) == ["123", "456", "789", "000"])
        #expect(card.phoneNumbers.map(\.label) == [CNLabelPhoneNumberMobile, CNLabelWork, CNLabelHome, CNLabelOther])
        #expect(card.emailAddresses.map { $0.value as String } == ["a@example.org", "b@example.org", "c@example.org"])
        #expect(card.emailAddresses.map(\.label) == [CNLabelHome, CNLabelWork, CNLabelOther])
    }

    private func record(
        id: String,
        name: String,
        nickname: String = "",
        primaryExtras: [String] = [],
        organization: String = "",
        phonetics: [String] = [],
        phones: [String] = [],
        emails: [String] = []
    ) -> ContactsBridge.SearchRecord {
        let person = ContactsBridge.Person(
            id: id,
            name: name,
            nickname: nickname,
            phones: phones,
            emails: emails,
            organization: organization
        )
        let primary = ([name, nickname] + primaryExtras).filter { !$0.isEmpty }
        let secondary = ([organization] + phonetics).filter { !$0.isEmpty }
        return ContactsBridge.SearchRecord(person: person, primaryNames: primary, secondaryNames: secondary)
    }

    @Test func substringMatchesChineseContactsMissedByPrefixSearch() {
        let records = [
            record(id: "mom", name: "老妈 Mum", phones: ["13900001111"]),
            record(id: "dad", name: "老爸 Dad", phones: ["13800002222"]),
            record(id: "zhang", name: "张小明", phones: ["13700003333"]),
        ]

        let dadHits = ContactsBridge.match(query: "爸", in: records, limit: 10)
        #expect(dadHits.map(\.id) == ["dad"])

        let momHits = ContactsBridge.match(query: "妈", in: records, limit: 10)
        #expect(momHits.map(\.id) == ["mom"])

        let givenHits = ContactsBridge.match(query: "小明", in: records, limit: 10)
        #expect(givenHits.map(\.id) == ["zhang"])
    }

    @Test func ranksExactBeforePrefixBeforeSubstringAndNickname() {
        let records = [
            record(id: "sub", name: "张老爸"),
            record(id: "prefix", name: "老爸 Dad"),
            record(id: "exact", name: "老爸"),
            record(id: "nick", name: "张建国", nickname: "老爸"),
        ]

        let hits = ContactsBridge.match(query: "老爸", in: records, limit: 10)
        #expect(hits.map(\.id) == ["exact", "nick", "prefix", "sub"])
    }

    @Test func matchesCompactedSpacesCaseDiacriticsWidthAndMultiTokens() {
        let records = [
            record(id: "spaced", name: "张 三", primaryExtras: ["张三"]),
            record(id: "dad", name: "老爸 Dad", organization: "杭州家居"),
            record(id: "accent", name: "René Martin"),
        ]

        #expect(ContactsBridge.match(query: "张三", in: records, limit: 10).map(\.id) == ["spaced"])
        #expect(ContactsBridge.match(query: "dad", in: records, limit: 10).map(\.id) == ["dad"])
        #expect(ContactsBridge.match(query: "老爸 杭州", in: records, limit: 10).map(\.id) == ["dad"])
        #expect(ContactsBridge.match(query: "ｒｅｎｅ", in: records, limit: 10).map(\.id) == ["accent"])
    }

    @Test func matchesOrganizationPhoneticPhoneEmailAndPredicateUnion() {
        let records = [
            record(id: "org", name: "王五", organization: "天谷信息"),
            record(id: "phonetic", name: "李四", phonetics: ["lisi"]),
            record(id: "handle", name: "Alice", phones: ["+86 138-1234-5678"], emails: ["alice@example.com"]),
            record(id: "predicate", name: "Special Contact"),
        ]

        #expect(ContactsBridge.match(query: "天谷", in: records, limit: 10).map(\.id) == ["org"])
        #expect(ContactsBridge.match(query: "lisi", in: records, limit: 10).map(\.id) == ["phonetic"])
        #expect(ContactsBridge.match(query: "12345678", in: records, limit: 10).map(\.id) == ["handle"])
        #expect(ContactsBridge.match(query: "alice@example", in: records, limit: 10).map(\.id) == ["handle"])
        #expect(ContactsBridge.match(query: "unmatched", in: records, predicateMatchedIDs: ["predicate"], limit: 10).map(\.id) == ["predicate"])
        #expect(ContactsBridge.match(query: "   ", in: records, limit: 10).isEmpty)
        #expect(ContactsBridge.match(query: "王", in: records, limit: 0).isEmpty)
    }

    @Test func searchRecordExtractsNicknameAndFallbacksFromCNContact() {
        let bridge = ContactsBridge()
        let nicknameOnly = CNMutableContact()
        nicknameOnly.nickname = "老爸"
        nicknameOnly.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "13800138000"))]

        let built = bridge.searchRecord(nicknameOnly)
        #expect(built.person.name == "老爸")
        #expect(built.person.nickname == "老爸")
        #expect(ContactsBridge.match(query: "爸", in: [built], limit: 5).map(\.name) == ["老爸"])
    }

    @Test func pinyinDoesNotRequirePhoneticFields() {
        let rows = [
            record(id: "name", name: "张小明"),
            record(id: "nickname", name: "王先生", nickname: "老爸"),
            record(id: "company", name: "Alice", organization: "杭州家居")
        ]
        for query in ["zhang", "zxm", "zhang xiao ming", "ＺＸＭ"] {
            #expect(ContactsBridge.match(query: query, in: rows, limit: 10).map(\.id) == ["name"])
        }
        #expect(ContactsBridge.match(query: "laoba", in: rows, limit: 10).map(\.id) == ["nickname"])
        #expect(ContactsBridge.match(query: "hzjj", in: rows, limit: 10).map(\.id) == ["company"])
        #expect(ContactsBridge.match(query: "Alice 杭州", in: rows, limit: 10).map(\.id) == ["company"])
    }

    @Test func mixedTokensMatchPinyinAndLiteralFieldsOnTheSameContact() {
        let rows = [
            record(id: "zhang", name: "张小明", organization: "杭州家居"),
            record(id: "dad", name: "老爸 Dad", organization: "杭州家居"),
            record(id: "other", name: "张三", organization: "上海家居")
        ]
        #expect(ContactsBridge.match(query: "zhang 杭州", in: rows, limit: 10).map(\.id) == ["zhang"])
        #expect(ContactsBridge.match(query: "laoba 杭州", in: rows, limit: 10).map(\.id) == ["dad"])
        #expect(ContactsBridge.match(query: "杭州 zxm", in: rows, limit: 10).map(\.id) == ["zhang"])
        #expect(ContactsBridge.match(query: "老爸 hangzhou", in: rows, limit: 10).map(\.id) == ["dad"])
        #expect(ContactsBridge.match(query: "laoba 上海", in: rows, limit: 10).isEmpty)
    }

    @Test func directNamesRankAbovePinyinAndHandles() {
        let rows = [
            record(id: "email", name: "A", emails: ["other@example.org", "zhang@example.org"]),
            record(id: "pinyin", name: "张三"),
            record(id: "substring", name: "Xzhang"),
            record(id: "prefix", name: "Zhang Li"),
            record(id: "exact", name: "Zhāng")
        ]
        #expect(ContactsBridge.match(query: "zhang", in: rows, limit: 10).map(\.id)
                == ["exact", "prefix", "substring", "pinyin", "email"])
        #expect(ContactsBridge.match(query: "zhang", in: rows, limit: 2).map(\.id) == ["exact", "prefix"])
        #expect(ContactsBridge.match(query: "zhang", in: rows, limit: -1).isEmpty)
    }

    @Test func browseIsStableAndBounded() {
        let rows = [record(id: "z", name: "Zed"), record(id: "b", name: "Alice"), record(id: "a", name: "Alice")]
        #expect(ContactsBridge.browse(rows, limit: 2).map(\.id) == ["a", "b"])
        #expect(ContactsBridge.browse(rows, limit: 0).isEmpty)
        #expect(ContactsBridge.browse([], limit: 20).isEmpty)
    }

    @Test func myCardIsIdentifiedBySystemIDNotDisplayName() {
        let bridge = ContactsBridge()
        let mine = CNMutableContact()
        let other = CNMutableContact()
        mine.givenName = "Alex"
        other.givenName = "Alex"
        let rows = [other, mine].map { bridge.searchRecord($0, myCardID: mine.identifier) }
        #expect(rows.map { $0.person.isMyCard } == [false, true])
        #expect(!bridge.searchRecord(mine).person.isMyCard)
        #expect(ContactsBridge.match(query: "Alex", in: rows, limit: 1).first?.id == mine.identifier)
    }

    @Test func myCardPrecedesLimitAndAlphabeticSectionsButMustMatchSearch() async {
        var mine = record(id: "self", name: "Zoe Alex")
        mine.person.isMyCard = true
        let rows = [record(id: "a", name: "Alex"), record(id: "b", name: "Bob"), mine]
        #expect(ContactsBridge.browse(rows, limit: 1).map(\.id) == ["self"])
        #expect(ContactsBridge.match(query: "Alex", in: rows, limit: 1).map(\.id) == ["self"])
        #expect(ContactsBridge.match(query: "Bob", in: rows, limit: 3).map(\.id) == ["b"])
        let provider = ContactsSearchProvider(category: true, authorized: { true }) { query, limit, _ in
            query.isEmpty ? ContactsBridge.browse(rows, limit: limit)
                : ContactsBridge.match(query: query, in: rows, limit: limit)
        }
        let results = await provider.search("", limit: 3)
        #expect(results.map(\.target.identifier) == ["self", "a", "b"])
        #expect(results.map { $0.contact?.browseSection } == [nil, "A", "B"])
        #expect(results.map { $0.contact?.isMyCard } == [true, false, false])
        let matches = await provider.search("Alex", limit: 3)
        #expect(matches.map(\.target.identifier) == ["self", "a"])
        #expect(matches.first?.contact?.isMyCard == true)
        #expect(matches.allSatisfy { $0.contact?.browseSection == nil })
    }

    @Test func handlesAndThumbnailsStayInMemoryOnTheirOwnRow() throws {
        let row = record(id: "one", name: "Alex", phones: ["555-0100", "+1 (555) 0123"],
                         emails: ["a@example.org", "b+tag@example.org"])
        #expect(ContactsBridge.match(query: "５５５ ０１２３", in: [row], limit: 1).map(\.id) == ["one"])
        #expect(ContactsBridge.match(query: "B+TAG@", in: [row], limit: 1).map(\.id) == ["one"])
        var person = row.person
        #expect(person.thumbnailImageData == nil)
        person.thumbnailImageData = Data([1, 2, 3])
        let hit = try #require(ContactsSearchProvider.result(person))
        #expect(hit.target.identifier == "one")
        #expect(hit.subtitle == "555-0100")
        #expect(hit.contact?.phones == person.phones)
        #expect(hit.contact?.emails == person.emails)
        #expect(hit.contact?.thumbnailImageData == person.thumbnailImageData)
    }

    @Test func previewKeepsContactLabelsWithUniqueValues() throws {
        let card = CNMutableContact()
        card.givenName = "Alex"
        card.nickname = "Lex"
        card.organizationName = "Studio"
        card.phoneNumbers = [
            CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "555-0100")),
            CNLabeledValue(label: CNLabelHome, value: CNPhoneNumber(stringValue: "555-0100")),
            CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "555-0123"))
        ]
        card.emailAddresses = [CNLabeledValue(label: nil, value: " " as NSString),
                               CNLabeledValue(label: "Studio", value: " alex@example.org " as NSString)]
        let details = try #require(ContactsSearchProvider.result(ContactsBridge().person(card))?.contact)
        #expect(details.phones == ["555-0100", "555-0123"])
        #expect(details.phoneFields.map(\.label) == [CNLabelPhoneNumberMobile, CNLabelPhoneNumberMobile])
        #expect(details.emails == ["alex@example.org"])
        #expect(details.emailFields.first?.label == "Studio")
        #expect(details.nickname == "Lex" && details.organization == "Studio")
    }

    @Test func launcherDetailsKeepSocialAccountsAndFormattedValues() {
        let card = CNMutableContact()
        card.instantMessageAddresses = [
            CNLabeledValue(label: CNLabelHome, value: CNInstantMessageAddress(username: " @local_user ", service: "Telegram")),
            CNLabeledValue(label: CNLabelWork, value: CNInstantMessageAddress(username: "@work", service: "Telegram"))
        ]
        card.socialProfiles = [CNLabeledValue(label: nil, value: CNSocialProfile(urlString: "https://example.org/profile",
                                      username: "@local_user", userIdentifier: nil, service: "Telegram"))]
        card.urlAddresses = [CNLabeledValue(label: "Portfolio", value: "https://example.org" as NSString)]
        card.jobTitle = "Designer"
        card.departmentName = "Design"
        card.birthday = DateComponents(month: 2, day: 29)
        let address = CNMutablePostalAddress()
        address.street = "15 Example St"
        card.postalAddresses = [CNLabeledValue(label: CNLabelHome, value: address)]
        let fields = ContactsBridge.additionalFields(card)
        #expect(fields.filter { $0.label == "Telegram" }.map(\.value) == ["@local_user", "@work", "https://example.org/profile"])
        #expect(fields.contains { $0.label == "Portfolio" && $0.value == "https://example.org" })
        for value in ["Designer", "Design", "02-29", "15 Example St"] {
            #expect(fields.contains { $0.value.contains(value) && $0.label?.isEmpty == false })
        }
        #expect(ContactsBridge.additionalFields(CNMutableContact()).isEmpty)
    }

    @Test func editPreservesLabelsIdentifiersAndUnrelatedFieldsAndRejectsConflicts() throws {
        let card = CNMutableContact()
        card.givenName = "Alex"
        card.middleName = "A"
        card.instantMessageAddresses = [CNLabeledValue(label: nil, value: CNInstantMessageAddress(username: "alex", service: "Telegram"))]
        card.phoneNumbers = [CNLabeledValue(label: "Studio", value: CNPhoneNumber(stringValue: "555-0100")),
                             CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "555-0101"))]
        card.emailAddresses = [CNLabeledValue(label: nil, value: "a@example.org" as NSString)]
        let original = ContactsBridge.draft(card)
        var edited = original
        edited.givenName = " Mary "
        edited.phones.removeLast()
        edited.phones[0].value = "555-0102"
        edited.emails.append(.init(.work, "b@example.org"))
        let updated = try ContactsBridge.applying(edited, to: card, original: original)
        #expect(updated.givenName == "Mary" && updated.middleName == "A")
        #expect(updated.phoneNumbers.count == 1 && updated.phoneNumbers.first?.label == "Studio")
        #expect(updated.phoneNumbers.first?.identifier == card.phoneNumbers.first?.identifier)
        #expect(updated.phoneNumbers.first?.value.stringValue == "555-0102")
        #expect(updated.emailAddresses.first?.label == nil && updated.emailAddresses.last?.label == CNLabelWork)
        #expect(updated.instantMessageAddresses.first?.value.username == "alex")
        card.phoneNumbers = []
        #expect(throws: ContactsBridge.EditError.self) {
            try ContactsBridge.applying(edited, to: card, original: original)
        }
    }

    @Test func onlyBrowsingGroupsContactsByInitial() async {
        let people = ["123", "张三", "Émile", "Alice", "赵明"].map { record(id: $0, name: $0).person }
        let provider = ContactsSearchProvider(category: true, authorized: { true }) { _, _, _ in people }
        let browse = await provider.search("", limit: 10)
        #expect(browse.map(\.title) == ["Alice", "Émile", "张三", "赵明", "123"])
        #expect(browse.map { $0.contact?.browseSection } == ["A", "E", "Z", "Z", "#"])
        let matches = await provider.search("a", limit: 10)
        #expect(matches.map(\.title) == people.map(\.name))
        #expect(matches.allSatisfy { $0.contact?.browseSection == nil })
    }

    @Test func providerNeverLoadsUnauthorizedEmptyRootOrInvalidLimits() async {
        let unavailable = ContactsSearchProvider(category: true, authorized: { false }) { _, _, _ in
            Issue.record("Accessed an unauthorized store")
            return []
        }
        #expect(await unavailable.search("Alex", limit: 3).isEmpty)
        #expect(await unavailable.search("", limit: 3).isEmpty)
        let rows = (0..<10).map { record(id: String($0), name: "Alex \($0)").person }
        let root = ContactsSearchProvider(category: false, authorized: { true }) { query, limit, allowEmpty in
            #expect(query == "Alex" && !allowEmpty)
            #expect(limit == 4)
            return rows
        }
        #expect(await root.search("   ", limit: 8).isEmpty)
        #expect(await root.search("Alex", limit: 0).isEmpty)
        #expect(await root.search("Alex", limit: 8).count == 4)
        let category = ContactsSearchProvider(category: true, authorized: { true }) { query, limit, allowEmpty in
            #expect(query.isEmpty && allowEmpty && limit == 8)
            return rows
        }
        #expect(await category.search("", limit: 8).count == 8)
    }

    @Test func handoffURLsEncodeRecipientsWithoutAddingParameters() {
        let mail = "first-last+tag@example.org"
        #expect(ContactDestination.email.url(for: mail)?.absoluteString == "mailto:first-last+tag@example.org")
        #expect(ContactDestination.message.url(for: mail)?.absoluteString == "sms:first-last+tag@example.org")
        #expect(ContactDestination.call.url(for: "+1 (555) 01-23")?.absoluteString == "tel:+15550123")
        #expect(ContactDestination.faceTimeAudio.url(for: "+15550123")?.absoluteString == "facetime-audio:+15550123")
        #expect(ContactDestination.faceTime.url(for: "+15550123")?.absoluteString == "facetime:+15550123")
        #expect(ContactDestination.message.url(for: "+15550123")?.absoluteString == "sms:+15550123")
        #expect(ContactDestination.card.url(for: "abc:ABPerson")?.absoluteString == "addressbook://abc:ABPerson")
        #expect(ContactDestination.email.url(for: "a?bcc=x&body=#%@example.org")?.absoluteString
                == "mailto:a%3Fbcc%3Dx%26body%3D%23%25@example.org")
        #expect(ContactDestination.email.url(for: "a@example.org\nbcc:other@example.org") == nil)
        #expect(ContactDestination.message.url(for: "  ") == nil)
        #expect(ContactDestination.card.url(for: "a/b ?#@%:ABPerson")?.absoluteString
                == "addressbook://a%2Fb%20%3F%23%40%25:ABPerson")
        for destination in [ContactDestination.email, .message, .call, .faceTime] {
            let url = destination.url(for: "+1/2;,?&#%")
            #expect(url?.absoluteString.hasSuffix(":+1%2F2%3B%2C%3F%26%23%25") == true)
            #expect(url?.query == nil && url?.fragment == nil)
        }
        #expect(ContactDestination.email.url(for: "a b@example.org")?.absoluteString == "mailto:a%20b@example.org")
        for destination in [ContactDestination.card, .email, .message, .call, .faceTime] {
            #expect(destination.url(for: "123\r\n") == nil)
            #expect(destination.url(for: "12\t3") == nil)
        }
    }
}

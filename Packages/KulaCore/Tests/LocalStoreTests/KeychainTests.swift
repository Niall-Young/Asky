import Testing
import Foundation
import Contracts
@testable import LocalStore
import Security

@Suite struct KeychainTests {
    @Test func isolatedProcessesCannotOpenAliasesOfTheLoginDatabase() throws {
        #expect(!StoreHost.isApplication)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let target = root.appending(path: "fake-login/kulahere.sqlite")
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let link = root.appending(path: "alias")
        try fm.createSymbolicLink(at: link, withDestinationURL: target.deletingLastPathComponent())
        #expect(throws: CocoaError.self) { try StoreHost.rejectAlias(target, of: target) }
        #expect(throws: CocoaError.self) { try StoreHost.rejectAlias(link.appending(path: "kulahere.sqlite"), of: target) }
        try Data().write(to: target)
        let hardLink = root.appending(path: "other.sqlite")
        try fm.linkItem(at: target, to: hardLink)
        #expect(throws: CocoaError.self) { try StoreHost.rejectAlias(hardLink, of: target) }
        try StoreHost.rejectAlias(root.appending(path: "sandbox/kulahere.sqlite"), of: target)
    }

    @Test func authorizationFailuresHaveActionableMessages() {
        #expect(Keychain.KeychainError.status(errSecUserCanceled).localizedDescription == CoreLocalization.text("钥匙串授权已取消，请重新发送消息并允许 Asky 访问模型 Key"))
        for status in [errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed, errSecNotAvailable] {
            #expect(!Keychain.KeychainError.status(status).localizedDescription.hasSuffix("。"))
        }
        #expect(Keychain.KeychainError.status(errSecAuthFailed).requiresAuthentication)
        #expect(Keychain.KeychainError.status(errSecInteractionNotAllowed).requiresAuthentication)
        #expect(!Keychain.KeychainError.status(errSecUserCanceled).requiresAuthentication)
        #expect(Keychain.KeychainError.status(errSecNotAvailable).localizedDescription.contains(String(errSecNotAvailable)))
    }

    @Test func testProcessesAndTemporaryStoresNeverReachSecurity() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = Keychain(root: root)
        let other = Keychain(root: root.appending(path: "other"))
        try #require(store.isIsolated && other.isIsolated && Keychain().isIsolated)
        for n in 0..<200 {
            try store.set("synthetic-\(n)", account: "model")
            #expect(try Keychain(root: root).read(account: "model", allowInteraction: true) == "synthetic-\(n)")
            #expect(!other.contains(account: "model"))
            store.delete(account: "model")
            #expect(!store.contains(account: "model"))
        }
        #if DEBUG
        #expect(Keychain.systemOperationCount == 0)
        #endif
    }

    @Test func metadataAndNoninteractiveReadsUseOnlyTheRequestedAccount() throws {
        let keychain = Keychain(service: "app.asky.tests.\(UUID().uuidString)")
        defer { keychain.delete(account: "model") }
        #expect(!keychain.contains(account: "model"))
        #expect(try keychain.read(account: "model", allowInteraction: false) == nil)

        try keychain.set("synthetic-test-credential", account: "model")
        #expect(keychain.contains(account: "model"))
        #expect(!keychain.contains(account: "other"))
        #expect(try keychain.read(account: "model") == "synthetic-test-credential")
        #expect(try keychain.read(account: "model", allowInteraction: false) == "synthetic-test-credential")

        keychain.delete(account: "model")
        #expect(!keychain.contains(account: "model"))
        #expect(try keychain.read(account: "model", allowInteraction: false) == nil)
    }
    @Test func legacyReadMigratesAndNewSavesTakePrecedence() throws {
        let service = "app.asky.tests.\(UUID().uuidString)"
        let keychain = Keychain(service: service)
        defer { keychain.delete(account: "model") }
        try #require(keychain.isIsolated)
        keychain.seedLegacy("legacy-synthetic", account: "model")
        #expect(keychain.contains(account: "model"))
        #expect(try keychain.read(account: "model", allowInteraction: false) == "legacy-synthetic")

        // Remove only the fixture: further reads must come from the migrated item.
        keychain.seedLegacy(nil, account: "model")
        #expect(try keychain.read(account: "model", allowInteraction: false) == "legacy-synthetic")
        keychain.seedLegacy("legacy-synthetic", account: "model")
        try keychain.set("new-synthetic", account: "model")
        try keychain.set("updated-synthetic", account: "model")
        #expect(try keychain.read(account: "model", allowInteraction: false) == "updated-synthetic")
        keychain.delete(account: "model")
        #expect(!keychain.contains(account: "model"))
        #expect(try keychain.read(account: "model", allowInteraction: false) == nil)
    }

}

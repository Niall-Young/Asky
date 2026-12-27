import Foundation
import Contracts
import Security
import LocalAuthentication
import os
import Darwin

/// Keychain wrapper for API keys and MCP instance credentials. Values never go to SQLite, logs or exports.
public struct Keychain: Sendable {
    public let service: String

    // A fresh namespace lets the signed app own migrated items without changing
    // legacy ACLs (which requires a separate system authorization).
    private var ownedService: String { service + ".signed.v1" }

    // A test may own several stores. Reopening one shares its synthetic credentials
    // within this process, while a fresh root always starts with a separate namespace.
    private struct Item: Hashable, Sendable {
        let root: String
        let service: String
        let account: String
    }
    private static let memory = OSAllocatedUnfairLock(initialState: [Item: String]())
    private let isolatedRoot: String?
    public var isIsolated: Bool { isolatedRoot != nil }

    public init(service: String = "app.kulahere.credentials", root: URL? = nil) {
        self.service = service
        let path = root?.standardizedFileURL.path
        let useSystem = Self.isAppProcess && !service.hasPrefix("app.asky.tests.") &&
            (path == nil || path == LocalStore.defaultRoot.standardizedFileURL.path)
        isolatedRoot = useSystem ? nil : path ?? ""
    }

    // Only the application running with the login user's real home can use Security.
    // Test bundles, command-line helpers, AppStress and offscreen runners fail closed.
    private static let isAppProcess: Bool = {
        let env = ProcessInfo.processInfo.environment
        guard let id = Bundle.main.bundleIdentifier,
              ["app.kulahere.KulaHere", "app.kulahere.KulaHere.Debug"].contains(id),
              Bundle.main.executableURL?.lastPathComponent == "Asky",
              env["XCTestConfigurationFilePath"] == nil, env["XCTestBundlePath"] == nil,
              env["ASKY_STRESS_HOME"] == nil, env["ASKY_TEST_MODE"] == nil,
              env["ASKY_ISOLATED_CREDENTIALS"] == nil, env["CFFIXED_USER_HOME"] == nil,
              !CommandLine.arguments.contains("--offscreen") else { return false }
        var entry = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16_384)
        return buffer.withUnsafeMutableBufferPointer { storage in
            guard getpwuid_r(getuid(), &entry, storage.baseAddress, storage.count, &result) == 0,
                  result != nil, let directory = entry.pw_dir else { return false }
            let home = String(cString: directory)
            return home == NSHomeDirectory() && (env["HOME"] ?? home) == home
        }
    }()

    #if DEBUG
    private static let calls = OSAllocatedUnfairLock(initialState: 0)
    public static var systemOperationCount: Int { calls.withLock { $0 } }
    #endif

    private func systemCall(_ operation: () -> OSStatus) -> OSStatus {
        precondition(!isIsolated)
        #if DEBUG
        Self.calls.withLock { $0 += 1 }
        #endif
        return operation()
    }

    // Legacy fixture access is restricted to the volatile backend.
    func seedLegacy(_ value: String?, account: String) {
        guard let isolatedRoot else { preconditionFailure("Expected isolated credentials") }
        Self.memory.withLock { $0[Item(root: isolatedRoot, service: service, account: account)] = value }
    }

    public enum KeychainError: LocalizedError {
        case status(OSStatus)

        public var errorDescription: String? {
            switch self {
            case .status(let status):
                switch status {
                case errSecUserCanceled: return CoreLocalization.text("钥匙串授权已取消，请重新发送消息并允许 Asky 访问模型 Key")
                case errSecAuthFailed: return CoreLocalization.text("钥匙串授权失败，请重新发送消息并完成模型 Key 的访问授权")
                case errSecInteractionNotAllowed: return CoreLocalization.text("钥匙串暂时无法交互，请解锁登录钥匙串后重新发送消息")
                default: return CoreLocalization.format("读取模型 Key 失败（钥匙串状态码 %@）。请检查钥匙串授权或在设置 › 模型中重新保存 Key", String(describing: status))
                }
            }
        }

        public var requiresAuthentication: Bool {
            switch self {
            case .status(let status): status == errSecInteractionNotAllowed || status == errSecAuthFailed
            }
        }
    }

    public func set(_ secret: String, account: String) throws {
        try persist(secret, account: account, updateExisting: true)
    }

    private func persist(_ secret: String, account: String, updateExisting: Bool) throws {
        if let isolatedRoot {
            let item = Item(root: isolatedRoot, service: ownedService, account: account)
            Self.memory.withLock {
                if updateExisting || $0[item] == nil { $0[item] = secret }
            }
            return
        }
        let base = query(service: ownedService, account: account)
        let data = Data(secret.utf8)
        // Add first so new items inherit the creating app's trusted identity.
        // Update existing items without deleting the user's only saved value.
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var status = systemCall { SecItemAdd(add as CFDictionary, nil) }
        if status == errSecDuplicateItem {
            guard updateExisting else { return }
            status = systemCall { SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary) }
        }
        guard status == errSecSuccess else { throw KeychainError.status(status) }
    }

    private func query(service: String, account: String, allowInteraction: Bool = false) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        if !allowInteraction {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }
        return query
    }

    /// Metadata checks must never decrypt a secret or present authentication UI.
    public func contains(account: String) -> Bool {
        [ownedService, service].contains { itemService in
            if let isolatedRoot {
                let item = Item(root: isolatedRoot, service: itemService, account: account)
                return Self.memory.withLock { $0[item] != nil }
            }
            var q = query(service: itemService, account: account)
            q[kSecReturnAttributes as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            return systemCall { SecItemCopyMatching(q as CFDictionary, nil) } == errSecSuccess
        }
    }

    /// Call interactive reads off the main thread, only for an explicit credential use.
    public func read(account: String, allowInteraction: Bool = false) throws -> String? {
        if let value = try readItem(service: ownedService, account: account, allowInteraction: allowInteraction) {
            return value
        }
        guard let legacy = try readItem(service: service, account: account, allowInteraction: allowInteraction) else {
            return nil
        }
        // A successful one-time legacy read is enough to migrate. Never change its
        // ACL or remove it: failed persistence must not destroy a working credential.
        // Failure here does not block this request; a later read retries migration.
        try? persist(legacy, account: account, updateExisting: false)
        return legacy
    }

    private func readItem(service: String, account: String, allowInteraction: Bool) throws -> String? {
        if let isolatedRoot {
            let item = Item(root: isolatedRoot, service: service, account: account)
            return Self.memory.withLock { $0[item] }
        }
        var q = query(service: service, account: account, allowInteraction: allowInteraction)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = systemCall { SecItemCopyMatching(q as CFDictionary, &out) }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.status(status) }
        guard let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    public func delete(account: String) {
        for itemService in [ownedService, service] {
            if let isolatedRoot {
                let item = Item(root: isolatedRoot, service: itemService, account: account)
                Self.memory.withLock { $0[item] = nil }
                continue
            }
            _ = systemCall { SecItemDelete(query(service: itemService, account: account) as CFDictionary) }
        }
    }
}

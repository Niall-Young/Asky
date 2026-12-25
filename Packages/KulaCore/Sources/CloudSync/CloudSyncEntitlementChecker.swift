import Foundation
import Security

/// Verifies whether the current process has valid CloudKit entitlements before touching `CKContainer`.
public protocol CloudSyncEntitlementChecking: Sendable {
    func checkCloudKitEntitlement(expectedContainerID: String?) -> Bool
}

/// Production entitlement checker backed by `SecTaskCopyValueForEntitlement`.
/// Never instantiates `CKContainer` or triggers CloudKit daemon calls.
public struct SystemCloudSyncEntitlementChecker: CloudSyncEntitlementChecking {
    public init() {}

    public func checkCloudKitEntitlement(expectedContainerID: String?) -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }

        guard let rawContainers = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.developer.icloud-container-identifiers" as CFString,
            nil
        ) as? [String], !rawContainers.isEmpty else {
            return false
        }

        if let expectedContainerID, !expectedContainerID.isEmpty,
           !rawContainers.contains(expectedContainerID) {
            return false
        }

        guard let rawServices = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.developer.icloud-services" as CFString,
            nil
        ) as? [String] else {
            return false
        }

        return rawServices.contains("CloudKit") || rawServices.contains("CloudKit-Anonymous")
    }
}

/// Deterministic entitlement checker stub for unit and integration tests.
public struct StubCloudSyncEntitlementChecker: CloudSyncEntitlementChecking {
    public let isEntitled: Bool

    public init(isEntitled: Bool) {
        self.isEntitled = isEntitled
    }

    public func checkCloudKitEntitlement(expectedContainerID: String?) -> Bool {
        isEntitled
    }
}

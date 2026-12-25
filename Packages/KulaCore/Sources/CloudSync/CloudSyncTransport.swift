import Foundation

/// Shared constants for CloudKit zone, container, and persisted engine state keys.
public enum CloudSyncConstants {
    public static let zoneName = "AskySyncZone"
    public static let defaultContainerID = "iCloud.app.kulahere.KulaHere"
    public static let serverChangeTokenStateKey = "server.change.token.v1"
    public static let ckSyncEngineStateKey = "ck.sync.engine.state.v1"
}

/// Errors surfaced by `CloudSyncTransport` implementations.
public enum CloudSyncTransportError: Error, Equatable, LocalizedError, Sendable {
    case entitlementUnavailable
    case permissionDenied(String)
    case accountUnavailable(String)
    case offline
    case transportFailure(String)

    public var errorDescription: String? {
        switch self {
        case .entitlementUnavailable:
            return "CloudKit entitlement unavailable"
        case .permissionDenied(let reason):
            return reason
        case .accountUnavailable(let reason):
            return reason
        case .offline:
            return "Network offline"
        case .transportFailure(let message):
            return message
        }
    }
}

/// Abstraction over CloudKit (`CKSyncEngineTransport`), iCloud Drive (`ICloudDriveSyncBackend`),
/// and headless test doubles (`InMemoryCloudSyncTransport`).
public protocol CloudSyncTransport: Sendable {
    var requiresCloudKitEntitlement: Bool { get }
    var backendKind: CloudSyncBackendKind { get }

    func checkAccountAvailability() async -> CloudSyncAvailability
    func checkAccountAvailability(probeAccess: Bool) async -> CloudSyncAvailability
    func fetchChanges(since token: Data?) async throws -> CloudSyncFetchResult
    func pushChanges(_ batch: CloudSyncBatchPush) async throws -> CloudSyncBatchPushResult
    func startEngineIfSupported(onRemoteChange: @escaping @Sendable () -> Void) async
    func stopEngine() async
}

public extension CloudSyncTransport {
    var requiresCloudKitEntitlement: Bool { true }
    var backendKind: CloudSyncBackendKind { .cloudKit }

    func checkAccountAvailability(probeAccess: Bool) async -> CloudSyncAvailability {
        await checkAccountAvailability()
    }
}

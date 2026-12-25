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
    case accountUnavailable(String)
    case offline
    case transportFailure(String)

    public var errorDescription: String? {
        switch self {
        case .entitlementUnavailable:
            return "CloudKit entitlement unavailable"
        case .accountUnavailable(let reason):
            return reason
        case .offline:
            return "Network offline"
        case .transportFailure(let message):
            return message
        }
    }
}

/// Abstraction over CloudKit (`CKSyncEngineTransport`) and headless test doubles (`InMemoryCloudSyncTransport`).
public protocol CloudSyncTransport: Sendable {
    func checkAccountAvailability() async -> CloudSyncAvailability
    func fetchChanges(since token: Data?) async throws -> CloudSyncFetchResult
    func pushChanges(_ batch: CloudSyncBatchPush) async throws -> CloudSyncBatchPushResult
    func startEngineIfSupported(onRemoteChange: @escaping @Sendable () -> Void) async
    func stopEngine() async
}

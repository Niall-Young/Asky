import CryptoKit
import Foundation

/// Data domains supported by iCloud sync.
public enum CloudSyncDomain: String, CaseIterable, Codable, Hashable, Sendable {
    case notepad
    case snippets
    case memory
    case settings

    public var recordType: String {
        switch self {
        case .notepad: return "AskyNotepadNote"
        case .snippets: return "AskySnippet"
        case .memory: return "AskyMemoryFile"
        case .settings: return "AskyGeneralSettings"
        }
    }

    public init?(recordType: String) {
        switch recordType {
        case "AskyNotepadNote": self = .notepad
        case "AskySnippet": self = .snippets
        case "AskyMemoryFile": self = .memory
        case "AskyGeneralSettings": self = .settings
        default: return nil
        }
    }
}

/// User-facing iCloud sync preferences persisted locally (never synced as a recursive setting).
public struct CloudSyncPreferences: Codable, Equatable, Hashable, Sendable {
    public static let storageKey = "icloud.sync.preferences.v1"

    public var isEnabled: Bool
    public var syncNotepad: Bool
    public var syncSnippets: Bool
    public var syncMemory: Bool
    public var syncSettings: Bool

    public init(
        isEnabled: Bool = false,
        syncNotepad: Bool = true,
        syncSnippets: Bool = true,
        syncMemory: Bool = true,
        syncSettings: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.syncNotepad = syncNotepad
        self.syncSnippets = syncSnippets
        self.syncMemory = syncMemory
        self.syncSettings = syncSettings
    }

    public func isDomainEnabled(_ domain: CloudSyncDomain) -> Bool {
        guard isEnabled else { return false }
        switch domain {
        case .notepad: return syncNotepad
        case .snippets: return syncSnippets
        case .memory: return syncMemory
        case .settings: return syncSettings
        }
    }

    public var enabledDomains: Set<CloudSyncDomain> {
        Set(CloudSyncDomain.allCases.filter { isDomainEnabled($0) })
    }
}

/// Active transport backend used for iCloud sync.
public enum CloudSyncBackendKind: String, Equatable, Hashable, Sendable {
    case cloudKit
    case iCloudDrive
}

/// Result of checking local CloudKit entitlement, iCloud Drive access, and account availability.
public enum CloudSyncAvailability: Equatable, Hashable, Sendable {
    case available
    case entitlementUnavailable
    case permissionDenied(reason: String)
    case accountUnavailable(reason: String)

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }
}

/// Current lifecycle phase of the CloudSync engine.
public enum CloudSyncPhase: Equatable, Hashable, Sendable {
    case disabled
    case unavailable(CloudSyncAvailability)
    case idle
    case syncing
    case error(String)
}

/// Immutable status snapshot suitable for Settings UI and diagnostics.
public struct CloudSyncStatusSnapshot: Equatable, Sendable {
    public let phase: CloudSyncPhase
    public let availability: CloudSyncAvailability
    public let backendKind: CloudSyncBackendKind
    public let lastSyncedAt: Date?
    public let pendingUploadCount: Int
    public let lastErrorMessage: String?

    public init(
        phase: CloudSyncPhase = .disabled,
        availability: CloudSyncAvailability = .entitlementUnavailable,
        backendKind: CloudSyncBackendKind = .cloudKit,
        lastSyncedAt: Date? = nil,
        pendingUploadCount: Int = 0,
        lastErrorMessage: String? = nil
    ) {
        self.phase = phase
        self.availability = availability
        self.backendKind = backendKind
        self.lastSyncedAt = lastSyncedAt
        self.pendingUploadCount = pendingUploadCount
        self.lastErrorMessage = lastErrorMessage
    }
}

/// Transport-agnostic representation of a synced record and its binary assets.
public struct CloudSyncRecord: Codable, Equatable, Hashable, Sendable {
    public let recordName: String
    public let recordType: String
    public let domain: CloudSyncDomain
    public let entityID: String
    public let updatedAt: Date
    public let payload: Data
    public let assets: [String: Data]
    public let systemFields: Data?
    public let changeTag: String?

    public init(
        recordName: String,
        recordType: String,
        domain: CloudSyncDomain,
        entityID: String,
        updatedAt: Date,
        payload: Data,
        assets: [String: Data] = [:],
        systemFields: Data? = nil,
        changeTag: String? = nil
    ) {
        self.recordName = recordName
        self.recordType = recordType
        self.domain = domain
        self.entityID = entityID
        self.updatedAt = updatedAt
        self.payload = payload
        self.assets = assets
        self.systemFields = systemFields
        self.changeTag = changeTag
    }
}

/// Transport-agnostic representation of a deleted record.
public struct CloudSyncRecordDeletion: Codable, Equatable, Hashable, Sendable {
    public let recordName: String
    public let domain: CloudSyncDomain
    public let entityID: String
    public let deletedAt: Date

    public init(
        recordName: String,
        domain: CloudSyncDomain,
        entityID: String,
        deletedAt: Date = Date()
    ) {
        self.recordName = recordName
        self.domain = domain
        self.entityID = entityID
        self.deletedAt = deletedAt
    }
}

/// Server-reported optimistic concurrency conflict between a local save and the current server record.
public struct CloudSyncConflict: Equatable, Sendable {
    public let local: CloudSyncRecord
    public let server: CloudSyncRecord

    public init(local: CloudSyncRecord, server: CloudSyncRecord) {
        self.local = local
        self.server = server
    }
}

/// Outbound batch of record saves and deletions.
public struct CloudSyncBatchPush: Equatable, Sendable {
    public let saves: [CloudSyncRecord]
    public let deletions: [CloudSyncRecordDeletion]

    public init(saves: [CloudSyncRecord] = [], deletions: [CloudSyncRecordDeletion] = []) {
        self.saves = saves
        self.deletions = deletions
    }

    public var isEmpty: Bool {
        saves.isEmpty && deletions.isEmpty
    }
}

/// Result of pushing an outbound batch to the cloud transport.
public struct CloudSyncBatchPushResult: Equatable, Sendable {
    public let saved: [CloudSyncRecord]
    public let deletedRecordNames: [String]
    public let conflicts: [CloudSyncConflict]
    public let failedRecordNames: [String: String]

    public init(
        saved: [CloudSyncRecord] = [],
        deletedRecordNames: [String] = [],
        conflicts: [CloudSyncConflict] = [],
        failedRecordNames: [String: String] = [:]
    ) {
        self.saved = saved
        self.deletedRecordNames = deletedRecordNames
        self.conflicts = conflicts
        self.failedRecordNames = failedRecordNames
    }
}

/// Result of fetching incremental remote changes since a server change token.
public struct CloudSyncFetchResult: Equatable, Sendable {
    public let changedRecords: [CloudSyncRecord]
    public let deletedRecords: [CloudSyncRecordDeletion]
    public let conflictRecords: [CloudSyncRecord]
    public let serverChangeToken: Data?
    public let moreComing: Bool

    public init(
        changedRecords: [CloudSyncRecord] = [],
        deletedRecords: [CloudSyncRecordDeletion] = [],
        conflictRecords: [CloudSyncRecord] = [],
        serverChangeToken: Data? = nil,
        moreComing: Bool = false
    ) {
        self.changedRecords = changedRecords
        self.deletedRecords = deletedRecords
        self.conflictRecords = conflictRecords
        self.serverChangeToken = serverChangeToken
        self.moreComing = moreComing
    }
}

/// Deterministic SHA-256 content hashing helpers for deduplication and tie-breaking.
public enum CloudSyncHasher {
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(_ text: String) -> String {
        sha256Hex(Data(text.utf8))
    }
}

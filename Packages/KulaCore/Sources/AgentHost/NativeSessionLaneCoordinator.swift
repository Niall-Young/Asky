import Foundation
import Contracts
import ToolService

/// A solo turn uses the normal incremental journal. On first overlap move its uncommitted
/// checkpoint aside and restore the common prefix before opening the second branch.
actor NativeSessionLaneCoordinator {
    private struct Lane {
        let sessionID: String
        let base: [JSONValue]
        let temporaryID: String
        var isolated: Bool
        var latest: [JSONValue]
        var compactedPrefix: Int?
        var compactedDelta: [JSONValue] = []
    }

    private let storage: AgentSessionStorage
    private var lanes: [String: Lane] = [:]
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(storage: AgentSessionStorage) { self.storage = storage }

    // Actor reentrancy must not interleave a load/merge/save across storage awaits.
    // Only file operations take this gate, never a model call or tool execution.
    private func enter() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func leave() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    func beginLane(sessionID: String, taskID: String, legacyPath: String?, readTools: Set<String>) async throws
        -> (messages: [JSONValue], cliSessionID: String) {
        await enter()
        defer { leave() }
        try Task.checkCancellation()
        let peers = lanes.filter { $0.value.sessionID == sessionID }
        for (id, var peer) in peers where !peer.isolated {
            try await storage.save(sessionID: peer.temporaryID, messages: peer.latest)
            try await storage.save(sessionID: sessionID, messages: peer.base)
            peer.isolated = true
            lanes[id] = peer
        }
        let base = try await storage.load(sessionID: sessionID, legacyPath: legacyPath, readTools: readTools)
        let temporaryID = String(sessionID.prefix(80)) + "__lane_" + UUID().uuidString
        lanes[taskID] = Lane(sessionID: sessionID, base: base, temporaryID: temporaryID,
                             isolated: !peers.isEmpty, latest: base)
        return (base, peers.isEmpty ? sessionID : temporaryID)
    }

    func checkpoint(_ id: String, messages: [JSONValue], compacted: Bool = false) async throws -> String {
        await enter()
        defer { leave() }
        guard var lane = lanes[id] else { throw CancellationError() }
        if compacted {
            // Preserve exact tool receipts even when compaction rewrites the current turn.
            lane.compactedDelta += lane.latest.dropFirst(lane.compactedPrefix ?? lane.base.count)
            lane.compactedPrefix = messages.count
        }
        lane.latest = messages
        lanes[id] = lane
        let key = lane.isolated ? lane.temporaryID : lane.sessionID
        let path = try await storage.save(sessionID: key, messages: messages, checkpoint: true)
        if lane.isolated { return try await storage.sessionPath(lane.sessionID) }
        return path
    }

    func commitLane(_ id: String, messages: [JSONValue]) async throws -> String {
        await enter()
        defer { leave() }
        guard let lane = lanes.removeValue(forKey: id) else { throw CancellationError() }
        if !lane.isolated { return try await storage.save(sessionID: lane.sessionID, messages: messages) }
        let current = try await storage.load(sessionID: lane.sessionID, legacyPath: nil)
        let delta = lane.compactedDelta + messages.dropFirst(lane.compactedPrefix ?? lane.base.count)
        let path = try await storage.save(sessionID: lane.sessionID, messages: current + delta)
        await storage.removeLaneCheckpoint(lane.temporaryID)
        return path
    }
}

extension NativeAgentEngine {
    /// Timeline turns have distinct storage IDs but share one window's conversational state.
    func parallelGuidance(for request: AgentRequest) -> JSONValue? {
        guard overlapped.contains(request.taskID) else { return nil }
        let group = request.parallelGroupID ?? request.sessionID
        let remaining = runningGroups.values.filter { $0 == group }.count
        let text = remaining > 1 ? NativeAgentPrompt.parallelProgressGuidance : NativeAgentPrompt.parallelClosingGuidance
        return ["role": "system", "content": .string(text)]
    }
}

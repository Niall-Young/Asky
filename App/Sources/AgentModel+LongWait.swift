import Foundation
import Contracts

extension ActiveTaskLane {
    func clearLongWaitStatus() {
        longWaitStatusTask?.cancel()
        longWaitStatusTask = nil
        longWaitLastActivity = nil
        if longWaitStatus != nil {
            longWaitStatus = nil
        }
    }

    func recordBackendActivity(for expectedTaskID: String, now: Date = Date()) {
        guard taskID == expectedTaskID else { return }
        lastBackendActivityAt = now
        if longWaitStatus?.kind == .suspectedStall, isEligibleForLongWaitStatus(for: expectedTaskID) {
            publishLongWaitStatus(for: expectedTaskID, now: now)
            startLongWaitStatusLoop(for: expectedTaskID, initialDelay: nextLongWaitSleep(for: expectedTaskID, now: now))
        }
    }

    private func currentLongWaitContext(for expectedTaskID: String) -> (activity: AgentLongWaitNarration.Activity, isWaitingOnTool: Bool) {
        let turnItems = model?.items.filter { $0.responseID == expectedTaskID } ?? []
        let activeToolName = turnItems.last(where: { $0.kind == .tool(nil) })?.toolName
        let hasCompletedTools = turnItems.contains { item in
            if case .tool(let status) = item.kind { return status != nil }
            return false
        }
        let activity = AgentLongWaitNarration.classify(
            state: state,
            activeToolName: activeToolName,
            hasCompletedTools: hasCompletedTools
        )
        let isWaitingOnTool = activeToolName != nil && state != .compacting
        return (activity, isWaitingOnTool)
    }

    private func isEligibleForLongWaitStatus(for expectedTaskID: String) -> Bool {
        guard taskID == expectedTaskID,
              !isStopped,
              pendingReply == nil else {
            return false
        }
        switch state {
        case .starting, .running, .compacting:
            return true
        case .awaitingInput, .awaitingConfirmation, .completed, .cancelled, .failed, .pendingVerification:
            return false
        }
    }

    private func nextLongWaitSleep(for expectedTaskID: String, now: Date = Date()) -> Duration {
        guard let model else { return .seconds(10) }
        let context = currentLongWaitContext(for: expectedTaskID)
        let silentFor = max(0, now.timeIntervalSince(lastBackendActivityAt))
        let stallLimit = AgentLongWaitNarration.stallThreshold(
            isWaitingOnTool: context.isWaitingOnTool,
            modelThreshold: model.longWaitModelStallThreshold,
            toolThreshold: model.longWaitToolStallThreshold
        )
        let remainingToStall = max(0.01, stallLimit - silentFor)
        let stallSleep = Duration.seconds(remainingToStall)
        return stallSleep < model.longWaitRotationInterval ? stallSleep : model.longWaitRotationInterval
    }

    func startLongWaitStatusLoop(for expectedTaskID: String, initialDelay: Duration) {
        guard isEligibleForLongWaitStatus(for: expectedTaskID) else { return }
        longWaitStatusTask?.cancel()
        longWaitStatusTask = Task { @MainActor [weak self] in
            var waitDuration = initialDelay
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: waitDuration)
                } catch {
                    return
                }
                guard let self, self.isEligibleForLongWaitStatus(for: expectedTaskID) else {
                    self?.clearLongWaitStatus()
                    return
                }
                let now = Date()
                self.publishLongWaitStatus(for: expectedTaskID, now: now)
                if self.longWaitStatus?.kind == .suspectedStall {
                    // Stay on the honest stall warning until real backend activity arrives or the task ends.
                    self.longWaitStatusTask = nil
                    return
                }
                waitDuration = self.nextLongWaitSleep(for: expectedTaskID, now: now)
            }
        }
    }

    private func publishLongWaitStatus(for expectedTaskID: String, now: Date = Date()) {
        guard isEligibleForLongWaitStatus(for: expectedTaskID) else { return }
        let context = currentLongWaitContext(for: expectedTaskID)
        guard let model else { return }
        let elapsed = max(0, now.timeIntervalSince(startedAt))
        let silentFor = max(0, now.timeIntervalSince(lastBackendActivityAt))
        let next = AgentLongWaitNarration.status(
            for: context.activity,
            style: model.app.settings.agentPromptStyle,
            elapsed: elapsed,
            silentFor: silentFor,
            isWaitingOnTool: context.isWaitingOnTool,
            extendedThreshold: model.longWaitExtendedThreshold,
            modelStallThreshold: model.longWaitModelStallThreshold,
            toolStallThreshold: model.longWaitToolStallThreshold,
            step: longWaitRotationStep,
            avoiding: longWaitStatus?.text
        )
        if next.kind == .working {
            longWaitRotationStep += 1
        }
        longWaitLastActivity = context.activity
        longWaitStatus = next
    }

    func refreshLongWaitStatusIfActivityChanged(for expectedTaskID: String) {
        guard longWaitStatus != nil, isEligibleForLongWaitStatus(for: expectedTaskID) else { return }
        let context = currentLongWaitContext(for: expectedTaskID)
        guard context.activity != longWaitLastActivity || longWaitStatus?.kind == .suspectedStall else { return }
        let now = Date()
        publishLongWaitStatus(for: expectedTaskID, now: now)
        if longWaitStatus?.kind != .suspectedStall {
            // Reset the rotation beat so a phase transition does not immediately flip again.
            startLongWaitStatusLoop(for: expectedTaskID, initialDelay: nextLongWaitSleep(for: expectedTaskID, now: now))
        }
    }

}

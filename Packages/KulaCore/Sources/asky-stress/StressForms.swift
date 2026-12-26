import Contracts
import Foundation
import LocalStore

// Drop the writer and reopen the on-disk store before resuming. No suspended Task is retained.
func formCycle(root: URL, count: Int) throws -> (resume: Double, sweep: Double) {
    let now = Date()
    do {
        let db = try LocalStore(root: root)
        let conversation = try ConversationStore(db).create(title: "Suspension")
        let tasks = SuspendedTaskStore(db)
        for i in 0...count {
            let id = "form-\(i)"
            try tasks.save(.init(formMessageID: id, conversationID: conversation, originalTaskID: id,
                                 originalPrompt: "Plan", formMarkdown: "<asky-form>\n{\"id\":\"day\"}\n</asky-form>",
                                 contextDelta: [["role": "assistant", "tool_calls": [["id": "lookup", "function": ["name": "notes_list_folders"]]]],
                                                ["role": "tool", "tool_call_id": "lookup", "content": "plan"]],
                                 draftAnswers: ["day": ["Friday"]], createdAt: now))
        }
    }
    let cold = Tick.now
    let db = try LocalStore(root: root)
    let tasks = SuspendedTaskStore(db)
    let restored = try tasks.consumeForResume(formMessageID: "form-0", now: now)
    let resume = elapsed(cold)
    guard restored?.draftAnswers == ["day": ["Friday"]],
          restored?.contextDelta.last?["content"] == "plan",
          try tasks.consumeForResume(formMessageID: "form-0", now: now) == nil,
          try tasks.purgeExpired(now: now) == 0 else { throw StressFailure("Invalid cold resume") }
    let start = Tick.now
    let removed = try tasks.purgeExpired(now: now.addingTimeInterval(SuspendedAgentTaskSnapshot.defaultTTL + 1))
    let sweep = elapsed(start)
    guard removed == count + 1, try db.db.scalarInt("SELECT COUNT(*) FROM suspended_agent_tasks") == 0
    else { throw StressFailure("Expired forms left behind") }
    return (resume, sweep)
}

import Foundation
import AgentHost
import Contracts
import LocalStore
import ToolService
import os

extension AgentModel {
    func suspensionContext(for lane: ActiveTaskLane, agent: AgentHost) async -> [JSONValue] {
        guard !lane.isStopped, let reply = lane.pendingReply,
              lane.state == .awaitingInput || reply.contains("asky-form") else { return [] }
        let messages = await agent.detachSuspendedSession(lane.conversationID)
        return await Task.detached(priority: .userInitiated) {
            SuspendedAgentTaskSnapshot.boundedDelta(messages)
        }.value
    }

    func freezeIfNeeded(_ lane: ActiveTaskLane, delta: [JSONValue]) -> Bool {
        guard !lane.isStopped, let reply = lane.pendingReply,
              lane.state == .awaitingInput || reply.contains("asky-form") else { return false }
        let cid = lane.conversationID
        let messages = store.responseMessages(conversationID: cid, responseID: lane.taskID)
        var suspended = false
        for message in messages where message.role == "assistant" {
            guard lane.state == .awaitingInput || ChatReplyContent.resolve(message.text).form != nil else { continue }
            suspended = true
            let snapshot = SuspendedAgentTaskSnapshot(formMessageID: message.id, conversationID: cid,
                originalTaskID: lane.taskID, runtimeSessionRef: cid, originalPrompt: lane.request.text,
                formMarkdown: message.text, contextDelta: delta)
            do {
                try SuspendedTaskStore(app.store).save(snapshot)
            } catch {
                Self.logger.error("Saving suspended turn failed: \(error, privacy: .private)")
            }
        }
        return suspended
    }

    func restoreFormDrafts(in page: [ChatItem]? = nil) {
        let snapshots = SuspendedTaskStore(app.store)
        for item in page ?? items where item.canAnswerForm && item.text.contains("asky-form") && formValues[item.id] == nil {
            if let draft = snapshots.draftAnswers(for: item.id) { formValues[item.id] = draft }
        }
    }

    func formAnswers(_ messageID: String) -> [String: [String]] {
        guard let item = items.first(where: { $0.id == messageID }) else { return [:] }
        if let submitted = item.submittedFormValues { return submitted }
        let draft = formValues[messageID] ?? [:]
        return ChatReplyContent.resolve(item.text).form?.prefilling(draft) ?? draft
    }

    func setFormAnswers(_ values: [String: [String]], for messageID: String) {
        guard formIsActive(messageID) else { return }
        formValues[messageID] = values
        draftSaveTasks[messageID]?.cancel()
        let snapshots = SuspendedTaskStore(app.store)
        draftSaveTasks[messageID] = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(400))
                try await Task.detached(priority: .utility) {
                    try snapshots.updateDraftAnswers(values, for: messageID)
                }.value
                try Task.checkCancellation()
            } catch is CancellationError { return }
            catch { Self.logger.error("Saving form draft failed: \(error, privacy: .private)") }
            self?.draftSaveTasks[messageID] = nil
        }
    }

    @discardableResult func submitForm(_ messageID: String) -> Bool {
        guard formIsActive(messageID), let item = items.first(where: { $0.id == messageID }),
              let cid = item.conversationID, let stored = store.message(messageID, conversationID: cid),
              stored.presentation?.submittedFormValues == nil,
              let form = ChatReplyContent.resolve(stored.text).form else { return false }
        guard hasAvailableParallelSlot else {
            showToast(NSLocalizedString("当前同时运行的任务已达上限，请稍候再发", comment: ""), kind: .warning)
            return false
        }
        let values = form.prefilling(formValues[messageID] ?? [:])
        guard form.accepts(values) else { return false }
        resumingFormMessageIDs.insert(messageID)
        defer { resumingFormMessageIDs.remove(messageID) }
        let sent = sendInput(form.reply(values), fromComposer: false, formSubmission: (messageID, cid, values))
        if sent { draftSaveTasks.removeValue(forKey: messageID)?.cancel() }
        return sent
    }

    func appendFormSubmission(_ submission: (messageID: String, conversationID: String, values: [String: [String]]),
                              cid: String, text: String, context: inout [ContextSnippet]) throws
        -> (StoredMessage, SuspendedAgentTaskSnapshot?) {
        try app.store.db.transaction {
            guard let source = store.message(submission.messageID, conversationID: submission.conversationID) else {
                throw ConversationStore.FormReplyError.unavailable
            }
            let snapshot = try SuspendedTaskStore(app.store).consumeForResume(formMessageID: source.id)
            let prompt = snapshot?.originalPrompt ?? store.messages(conversationID: source.conversationID, limit: 8,
                beforeSeq: source.seq, dialogueOnly: true).last(where: { $0.role == "user" })?.text ?? ""
            let title = ChatReplyContent.resolve(source.text).form?.title ?? (prompt.isEmpty ? source.text : prompt)
            let quote = items.last?.id == source.id ? nil :
                MessageQuote(sourceMessageID: source.id, text: String(title.prefix(100)), kind: .reply)
            let message = try store.appendFormReply(sourceID: source.id, sourceConversationID: source.conversationID,
                conversationID: cid, text: text, values: submission.values, quote: quote)
            context.append(resumeContext(prompt: prompt, question: source.text))
            return (message, snapshot)
        }
    }

    /// An explicit reply may resume a distant clarification. Plain text only answers a
    /// clarification immediately adjacent to it, never a form or an earlier unrelated turn.
    func appendUserInput(cid: String, text: String, attachments: [AttachmentRef], presentation: MessagePresentation?,
                         context: inout [ContextSnippet]) throws -> (StoredMessage, SuspendedAgentTaskSnapshot?) {
        try app.store.db.transaction {
            let target = presentation?.quotes?.first(where: { $0.kind == .reply })?.sourceMessageID
                ?? (items.last?.kind == .assistant && !text.hasSuffix("?") && !text.hasSuffix("？") ? items.last?.id : nil)
            var resumed: SuspendedAgentTaskSnapshot?
            if let target, let source = store.message(target), source.role == "assistant",
               !source.text.contains("asky-form") {
                resumed = try SuspendedTaskStore(app.store).consumeForResume(formMessageID: target)
                if let resumed { context.append(resumeContext(prompt: resumed.originalPrompt, question: source.text)) }
            }
            let message = try store.append(conversationID: cid, role: "user", text: text,
                                           attachments: attachments, presentation: presentation)
            return (message, resumed)
        }
    }

    private func resumeContext(prompt: String, question: String) -> ContextSnippet {
        ContextSnippet(sourceID: "resumed-form",
                       text: "继续这项请求。原问题：\(prompt)\n待补充内容：\(question)\n本轮消息是用户的回答。不要重放已执行的操作，不扩大授权。")
    }

    func seedResumedSession(_ snapshot: SuspendedAgentTaskSnapshot, cid: String) async {
        guard !snapshot.contextDelta.isEmpty else { return }
        let storage = AgentSessionStorage(root: app.store.root.appending(path: "runtime"))
        let original: JSONValue = ["role": "user", "content": .string(snapshot.originalPrompt)]
        let question: JSONValue = ["role": "assistant", "content": .string(snapshot.formMarkdown)]
        do {
            try await storage.save(sessionID: cid, messages: [original] + snapshot.contextDelta + [question])
        } catch {
            Self.logger.error("Restoring suspended context failed: \(error, privacy: .private)")
        }
    }
}

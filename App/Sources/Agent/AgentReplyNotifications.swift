import AppKit
import Contracts
import Foundation
import LocalStore
import ToolService
import UserNotifications

/// One local alert per completed reply or blocked background task. Only opaque identifiers leave the chat.
@MainActor
final class AgentReplyNotifications: NSObject, UNUserNotificationCenterDelegate {
    private nonisolated static let prefix = "asky.agent.reply."
    private nonisolated static let blockedPrefix = "asky.agent.blocked."
    static let defaultReplyCooldown: TimeInterval = 60
    static let defaultBlockedDedupeInterval: TimeInterval = 10

    weak static var current: AgentReplyNotifications?

    private let shouldNotify: @MainActor () -> Bool
    private let openReply: @MainActor (String) -> Void
    private let isChatKeyWindow: @MainActor () -> Bool
    private let replyCooldown: TimeInterval
    private let blockedDedupeInterval: TimeInterval
    private let clock: () -> Date
    private var lastReplySentByConversation: [String: Date] = [:]
    private var lastBlockedSentByKey: [String: Date] = [:]

    init(
        shouldNotify: @escaping @MainActor () -> Bool,
        openReply: @escaping @MainActor (String) -> Void,
        isChatKeyWindow: @escaping @MainActor () -> Bool = {
            NSApp.isActive && (NSApp.keyWindow is AgentWindow)
        },
        replyCooldown: TimeInterval = AgentReplyNotifications.defaultReplyCooldown,
        blockedDedupeInterval: TimeInterval = AgentReplyNotifications.defaultBlockedDedupeInterval,
        clock: @escaping () -> Date = Date.init
    ) {
        self.shouldNotify = shouldNotify
        self.openReply = openReply
        self.isChatKeyWindow = isChatKeyWindow
        self.replyCooldown = replyCooldown
        self.blockedDedupeInterval = blockedDedupeInterval
        self.clock = clock
        super.init()
        Self.current = self
    }

    private func allowsAlert() -> Bool {
        guard !isChatKeyWindow() else { return false }
        return shouldNotify()
    }

    private func resolvedConversationKey(replyID: String, explicitConversationID: String?) -> String {
        if let explicitConversationID, !explicitConversationID.isEmpty {
            return explicitConversationID
        }
        if let store = AppModel.active?.store,
           let message = ConversationStore(store).message(replyID),
           !message.conversationID.isEmpty {
            return message.conversationID
        }
        return "default"
    }

    func post(replyID: String, conversationID: String? = nil) {
        guard allowsAlert() else { return }
        Task {
            let permission = await SystemPermissions.state(.notifications)
            guard let request = requestIfNeeded(
                replyID: replyID,
                conversationID: conversationID,
                permission: permission
            ) else { return }
            do { try await UNUserNotificationCenter.current().add(request) }
            catch { NSLog("Unable to deliver AI reply notification: %@", error.localizedDescription) }
        }
    }

    func requestIfNeeded(
        replyID: String,
        conversationID: String? = nil,
        permission: PermissionState
    ) -> UNNotificationRequest? {
        guard permission == .authorized, allowsAlert() else { return nil }
        let now = clock()
        let key = resolvedConversationKey(replyID: replyID, explicitConversationID: conversationID)
        if replyCooldown > 0,
           let previous = lastReplySentByConversation[key],
           now.timeIntervalSince(previous) < replyCooldown {
            return nil
        }
        lastReplySentByConversation[key] = now
        let content = UNMutableNotificationContent()
        content.title = "Asky"
        content.body = NSLocalizedString("AI 已完成回复", comment: "")
        return UNNotificationRequest(identifier: Self.prefix + replyID, content: content, trigger: nil)
    }

    func postPendingConfirmation(request confirmation: ConfirmationRequest) {
        let sessionKey: String?
        switch confirmation.origin {
        case .agent(let sid): sessionKey = sid
        case .mcp(let instanceID): sessionKey = "mcp:\(instanceID)"
        case .launcher: return
        }
        let body = confirmation.title ?? NSLocalizedString("有操作等待你的确认", comment: "")
        postBlockedAttention(
            id: "confirm.\(confirmation.id)",
            conversationID: sessionKey,
            body: body
        )
    }

    func postAwaitingInput(taskID: String, conversationID: String) {
        postBlockedAttention(
            id: "input.\(taskID)",
            conversationID: conversationID,
            body: NSLocalizedString("AI 任务需要你确认或补充信息", comment: "")
        )
    }

    func postBlockedAttention(id: String, conversationID: String? = nil, body: String) {
        guard allowsAlert() else { return }
        Task {
            let permission = await SystemPermissions.state(.notifications)
            guard let request = blockedRequestIfNeeded(
                id: id,
                conversationID: conversationID,
                body: body,
                permission: permission
            ) else { return }
            do { try await UNUserNotificationCenter.current().add(request) }
            catch { NSLog("Unable to deliver AI blocked-task notification: %@", error.localizedDescription) }
        }
    }

    func blockedRequestIfNeeded(
        id: String,
        conversationID: String? = nil,
        body: String,
        permission: PermissionState
    ) -> UNNotificationRequest? {
        guard permission == .authorized, allowsAlert() else { return nil }
        let now = clock()
        let dedupeKey = "\(conversationID ?? "default"):\(id)"
        if blockedDedupeInterval > 0,
           let previous = lastBlockedSentByKey[dedupeKey],
           now.timeIntervalSince(previous) < blockedDedupeInterval {
            return nil
        }
        lastBlockedSentByKey[dedupeKey] = now
        let content = UNMutableNotificationContent()
        content.title = "Asky"
        content.body = AgentReplyProtocol.visible(body)
        return UNNotificationRequest(identifier: Self.blockedPrefix + id, content: content, trigger: nil)
    }

    nonisolated static func replyID(for identifier: String) -> String? {
        guard identifier.hasPrefix(prefix), identifier.count > prefix.count else { return nil }
        return String(identifier.dropFirst(prefix.count))
    }

    nonisolated static func blockedID(for identifier: String) -> String? {
        guard identifier.hasPrefix(blockedPrefix), identifier.count > blockedPrefix.count else { return nil }
        return String(identifier.dropFirst(blockedPrefix.count))
    }

    // macOS also considers Asky foreground when a different Asky window has focus.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let identifier = notification.request.identifier
        guard Self.replyID(for: identifier) != nil || Self.blockedID(for: identifier) != nil else { return [] }
        return await allowsAlert() ? [.banner, .list] : []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let identifier = response.notification.request.identifier
        if let id = Self.replyID(for: identifier) {
            await openReply(id)
        } else if Self.blockedID(for: identifier) != nil {
            await openReply("")
        }
    }
}

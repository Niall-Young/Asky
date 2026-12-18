import Foundation
import ToolService
import UserNotifications

/// One local alert per completed reply. Only an opaque message ID leaves the chat.
@MainActor
final class AgentReplyNotifications: NSObject, UNUserNotificationCenterDelegate {
    private nonisolated static let prefix = "asky.agent.reply."
    private let shouldNotify: @MainActor () -> Bool
    private let openReply: @MainActor (String) -> Void

    init(shouldNotify: @escaping @MainActor () -> Bool, openReply: @escaping @MainActor (String) -> Void) {
        self.shouldNotify = shouldNotify
        self.openReply = openReply
    }

    func post(replyID: String) {
        guard shouldNotify() else { return }
        Task {
            let permission = await SystemPermissions.state(.notifications)
            guard let request = requestIfNeeded(replyID: replyID, permission: permission) else { return }
            do { try await UNUserNotificationCenter.current().add(request) }
            catch { NSLog("Unable to deliver AI reply notification: %@", error.localizedDescription) }
        }
    }

    func requestIfNeeded(replyID: String, permission: PermissionState) -> UNNotificationRequest? {
        guard permission == .authorized, shouldNotify() else { return nil }
        let content = UNMutableNotificationContent()
        content.title = "Asky"
        content.body = NSLocalizedString("AI 已完成回复", comment: "")
        return UNNotificationRequest(identifier: Self.prefix + replyID, content: content, trigger: nil)
    }

    nonisolated static func replyID(for identifier: String) -> String? {
        guard identifier.hasPrefix(prefix), identifier.count > prefix.count else { return nil }
        return String(identifier.dropFirst(prefix.count))
    }

    // macOS also considers Asky foreground when a different Asky window has focus.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        guard Self.replyID(for: notification.request.identifier) != nil else { return [] }
        return await shouldNotify() ? [.banner, .list] : []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let id = Self.replyID(for: response.notification.request.identifier) else { return }
        await openReply(id)
    }
}

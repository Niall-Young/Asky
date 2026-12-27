import Foundation

/// Optional presentation metadata in a completed assistant reply.
/// Ordinary emoji in prose and quoted/code examples remain ordinary message text.
public struct AgentReactionReply: Equatable, Sendable {
    public let emoji: String?
    public let text: String

    public init(_ source: String) {
        let reply = AgentReplyProtocol(source)
        emoji = reply.emoji
        text = reply.wireBody
    }

    public static func isEmoji(_ value: String) -> Bool {
        guard value.count == 1, value.utf8.count <= 64 else { return false }
        let scalars = value.unicodeScalars
        return scalars.contains { $0.properties.isEmojiPresentation }
            || (scalars.contains { $0.value == 0xFE0F || $0.value == 0x20E3 }
                && scalars.contains { $0.properties.isEmoji })
    }
}

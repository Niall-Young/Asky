import SafariServices

final class RequestHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        defer { context.completeRequest(returningItems: nil) }
        guard let item = context.inputItems.first as? NSExtensionItem,
              let message = item.userInfo?[SFExtensionMessageKey] as? [String: Any],
              let folder = BrowserMailbox.safari else { return }
        try? BrowserMailbox.reply(message, in: folder)
    }
}

import Contracts
import DirectActions
import Foundation

extension AppModel {
    /// Stable preset identities keep enablement independent of custom trigger tokens.
    var keywords: KeywordRegistry {
        KeywordRegistry(disabledCommands: preferences.disabledBuiltInCommands,
                        triggerKeywords: preferences.commandKeywords)
    }
}

extension LauncherModel {
    func openSearchURL(_ url: URL, result: SearchResult? = nil,
                       failure: String = L10n.text("无法打开链接，请检查网址或默认浏览器。")) {
        let id = app.webSearchBrowserID
        func openDefault() {
            if urlOpener(url) { onHide() }
            else { status = failure }
        }
        guard !id.isEmpty, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            openDefault()
            return
        }

        let revision = inputRevision
        func stillCurrent() -> Bool {
            isCurrentAction(revision) && (result.map { isPermitted($0) && results.contains($0) } ?? true)
        }
        Task {
            let application = await resolveWebBrowser(id)
            guard stillCurrent() else { return }
            guard let application else { openDefault(); return }
            do {
                try await quicklinkTargetOpener(url, application)
                if stillCurrent() { onHide() }
            } catch {
                // The selected application can disappear after resolution.
                if stillCurrent() { openDefault() }
            }
        }
    }
}

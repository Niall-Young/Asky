import AppKit
import SwiftUI
import Theme
import ToolService

/// Invites the user to star the Asky repository and shows a filled star once they have.
struct StarRepositoryRow: View {
    /// Last known star state; a GitHub CLI answer overrides it, otherwise visiting the page counts.
    @AppStorage("about.starredRepository") private var starred = false
    @State private var openedPage = false
    @State private var bounce = 0

    var body: some View {
        HStack(spacing: 8) {
            Text(NSLocalizedString("开源项目", comment: ""))
            Spacer(minLength: 0)
            if starred {
                Image(mingCute: "star.fill", size: 14)
                    .foregroundStyle(BrandColor.yellow.tint)
                    .symbolEffect(.bounce, value: bounce)
                    .accessibilityLabel(NSLocalizedString("已点亮 Star，感谢支持！", comment: ""))
            }
            SettingsButton(starred ? NSLocalizedString("查看仓库", comment: "")
                                   : NSLocalizedString("去点 Star", comment: ""),
                           assetImage: "GitHubMark", horizontalPadding: 14) {
                openedPage = true
                _ = ToolService.openLauncherURL(ToolService.appRepositoryURL)
            }
            .accessibilityIdentifier("about-repository")
            .help(ToolService.appRepositoryURL.absoluteString)
        }
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if openedPage { Task { await refresh() } }
        }
    }

    private func refresh() async {
        #if DEBUG
        guard ProcessInfo.processInfo.environment["ASKY_ISOLATED_CREDENTIALS"] != "1" else { return }
        #endif
        let known = await ToolService.appRepositoryStarred()
        let visited = openedPage
        openedPage = false
        let next = known ?? (starred || visited)
        guard next != starred else { return }
        withAnimation(.snappy) { starred = next }
        if next { bounce += 1 }
    }
}

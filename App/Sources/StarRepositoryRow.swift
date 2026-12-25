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
        HStack(spacing: SettingsMetrics.rowSpacing) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(NSLocalizedString("开源项目", comment: ""))
                    if starred {
                        Image(mingCute: "star.fill", size: 14)
                            .foregroundStyle(BrandColor.yellow.tint)
                            .symbolEffect(.bounce, value: bounce)
                            .accessibilityLabel(NSLocalizedString("已点亮 Star，感谢支持！", comment: ""))
                    }
                }
                Text(verbatim: ToolService.appRepositoryURL.pathComponents.dropFirst().joined(separator: "/"))
                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
            }
            Spacer(minLength: 0)
            SettingsButton(starred ? NSLocalizedString("查看仓库", comment: "")
                                   : NSLocalizedString("去点 Star", comment: ""),
                           assetImage: "GitHubMark") {
                openedPage = true
                _ = ToolService.openLauncherURL(ToolService.appRepositoryURL)
            }
        }
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if openedPage { Task { await refresh() } }
        }
    }

    private func refresh() async {
        let known = await ToolService.appRepositoryStarred()
        let visited = openedPage
        openedPage = false
        let next = known ?? (starred || visited)
        guard next != starred else { return }
        withAnimation(.snappy) { starred = next }
        if next { bounce += 1 }
    }
}

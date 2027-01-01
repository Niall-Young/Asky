import AppKit
import DirectActions
import SwiftUI

/// Shared artwork and geometry for command settings, scope icons and results.
struct CommandIcon: View {
    enum Brand: String, CaseIterable {
        case google = "go", chatGPT = "chat", deepSeek = "ds", youtube = "yt", douyin = "dy"
        case taobao = "tb", jd = "jd", bilibili = "bl", github = "gh"

        case baidu = "bd", huaban = "hb", zhihu = "zh", xiaohongshu = "xhs", weibo = "wb", x = "x"

        var asset: String {
            switch self {
            case .google: "CommandGoogle"
            case .chatGPT: "CommandChatGPT"
            case .deepSeek: "CommandDeepSeek"
            case .youtube: "CommandYouTube"
            case .douyin: "CommandDouyin"
            case .taobao: "CommandTaobao"
            case .jd: "CommandJD"
            case .bilibili: "CommandBilibili"
            case .github: "CommandGitHub"
            case .baidu: "CommandBaidu"
            case .huaban: "CommandHuaban"
            case .zhihu: "CommandZhihu"
            case .xiaohongshu: "CommandXiaohongshu"
            case .weibo: "CommandWeibo"
            case .x: "CommandX"
            }
        }
    }

    static let size: CGFloat = 24

    /// Host suffixes for built-in website brands, including common alternates and subdomains.
    private static let siteDomains: [(domain: String, keyword: String)] = [
        ("google.com", "go"), ("chatgpt.com", "chat"), ("deepseek.com", "ds"),
        ("youtube.com", "yt"), ("youtu.be", "yt"), ("douyin.com", "dy"),
        ("taobao.com", "tb"), ("jd.com", "jd"), ("bilibili.com", "bl"), ("b23.tv", "bl"),
        ("github.com", "gh"), ("baidu.com", "bd"), ("huaban.com", "hb"), ("zhihu.com", "zh"),
        ("xiaohongshu.com", "xhs"), ("xhslink.com", "xhs"), ("weibo.com", "wb"), ("weibo.cn", "wb"),
        ("x.com", "x"), ("twitter.com", "x")
    ]

    /// Built-in website keyword for a link host so known brands reuse bundled artwork instantly.
    static func siteKeyword(for url: URL) -> String? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return siteDomains.first { host == $0.domain || host.hasSuffix("." + $0.domain) }?.keyword
    }

    /// Bundled artwork name for a link host, or nil when the site needs a fetched favicon.
    static func brandAsset(for url: URL) -> String? {
        siteKeyword(for: url).flatMap { Brand(rawValue: $0.lowercased())?.asset }
    }

    private enum Content {
        case brand(String)
        case terminal(NSImage)
        case fallback(LauncherFunctionIcon.Kind)
    }

    private let content: Content

    init(keyword: String) {
        if let brand = Brand(rawValue: keyword.lowercased()) {
            content = .brand(brand.asset)
        } else {
            content = .fallback(.link)
        }
    }

    init(terminalIcon: NSImage?) {
        if let terminalIcon {
            content = .terminal(terminalIcon)
        } else {
            content = .fallback(.applications)
        }
    }

    @Environment(\.launcherCommandIconScale) private var commandScale

    var body: some View {
        Group {
            switch content {
            case .brand(let asset):
                // User-supplied square canvases already contain the intended logo spacing.
                Image(asset).renderingMode(.original).resizable().scaledToFit()
                    .frame(width: LauncherIconTile.size, height: LauncherIconTile.size)
                    .launcherIconTile()
                    .scaleEffect(commandScale)
            case .terminal(let nsImage):
                // macOS application artwork also includes an inset around the app tile.
                Image(nsImage: nsImage).resizable().scaledToFit()
                    .frame(width: Self.size, height: Self.size)
            case .fallback(let kind):
                LauncherFunctionIcon(kind: kind)
            }
        }
        .fixedSize()
        .frame(width: Self.size, height: Self.size)
        .fixedSize()
    }
}

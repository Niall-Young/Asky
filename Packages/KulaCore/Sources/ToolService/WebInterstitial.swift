import Foundation

enum WebInterstitial {
    private static let blockedTitles: Set<String> = [
        "just a moment...", "just a moment", "attention required!", "attention required",
        "attention required! | cloudflare", "one moment, please...", "checking your browser...",
        "access denied", "403 forbidden", "404 not found", "502 bad gateway", "503 service unavailable",
        "verify you are human", "are you a robot?", "robot or human?", "security check",
        "title", "untitled", "document", "loading...", "loading",
        "sina visitor system", "新浪访客系统",
        "微博", "新浪微博", "微博正文", "微博正文 - 微博",
        "微博-随时随地发现新鲜事", "微博 - 随时随地发现新鲜事", "微博 – 随时随地发现新鲜事",
        "微博登录", "登录 - 微博", "微博通行证", "新浪通行证",
        "x", "twitter", "x (formerly twitter)", "log in to x", "log in / x", "sign in to x",
        "x. it's what's happening / x", "x. it’s what’s happening / x",
        "小红书", "小红书 - 你的生活兴趣社区", "小红书 - 你的生活指南",
        "安全验证", "安全限制", "访问异常", "请稍候", "请稍候...", "验证", "页面不存在", "访问被拒绝"
    ]

    private static let interstitialHosts: Set<String> = [
        "passport.weibo.com", "passport.weibo.cn", "visitor.passport.weibo.cn", "login.sina.com.cn"
    ]

    private static let blockedMarkers: [String] = [
        "just a moment",
        "attention required! | cloudflare",
        "checking your browser before accessing",
        "verifying you are human",
        "enable javascript and cookies to continue",
        "please enable javascript to view this page",
        "access denied",
        "captcha",
        "环境异常",
        "当前环境异常",
        "完成验证后即可继续访问",
        "去验证",
        "安全验证",
        "访问过于频繁",
        "请开启javascript",
        "请开启 javascript"
    ]

    static func isBlockedTitle(_ raw: String) -> Bool {
        let title = ChatLinkService.decode(raw).split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        return isBlockedNormalizedTitle(title)
    }

    static func isBlockedNormalizedTitle(_ title: String) -> Bool {
        isPlaceholder(title) || blockedMarkers.contains(where: title.contains)
    }

    static func isPlaceholder(_ normalized: String) -> Bool {
        blockedTitles.contains(normalized)
    }

    static func looksBlockedOrThin(title: String, content: String) -> Bool {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 120 || isBlockedTitle(title) { return true }
        guard trimmed.count < 1200 else { return false }
        let lower = trimmed.lowercased()
        return blockedMarkers.contains(where: lower.contains)
    }

    static func isInterstitialURL(_ base: URL?, original: URL?) -> Bool {
        guard let base, let host = base.host?.lowercased() else { return false }
        let originalHost = original?.host?.lowercased()
        if interstitialHosts.contains(host), originalHost != host {
            return true
        }
        let path = base.path.lowercased()
        let originalPath = original?.path.lowercased() ?? ""
        if (path.hasPrefix("/visitor/") || path.hasPrefix("/login.php") || path.hasPrefix("/i/flow/login")),
           originalPath != path {
            return true
        }
        return false
    }
}

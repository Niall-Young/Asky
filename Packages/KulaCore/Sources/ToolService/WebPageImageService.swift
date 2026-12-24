import Foundation

/// On-demand public HTML metadata and Wikipedia REST lookup for chat illustrations. No cookies or files.
public enum WebPageImageService {
    public struct Candidate: Sendable, Equatable {
        public let url: String
        public let alt: String
        public let sourceURL: String
        public let width: Int?
        public let height: Int?

        public init(url: String, alt: String, sourceURL: String, width: Int? = nil, height: Int? = nil) {
            self.url = url
            self.alt = alt
            self.sourceURL = sourceURL
            self.width = width
            self.height = height
        }
    }

    public typealias DimensionProbe = @Sendable ([URL]) async -> [URL: ChatImageService.ImageDimensions?]

    public static func images(from address: String) async throws -> [Candidate] {
        try await images(from: address, probe: { urls in
            await ChatImageService.shared.probeIllustrations(urls)
        })
    }

    static func images(from address: String, probe: DimensionProbe) async throws -> [Candidate] {
        try await images(from: address, session: nil, policy: .shared, transfer: SystemFetchTransfer(), probe: probe)
    }

    /// The first request, the Wikipedia fast path and every redirect hop are judged by one policy,
    /// and each gate runs immediately before its own connection attempt.
    static func images(from address: String, session injected: URLSession?, policy: PublicFetchPolicy,
                       transfer: any PublicFetchTransferring = SystemFetchTransfer(),
                       probe: DimensionProbe) async throws -> [Candidate] {
        guard let url = PublicFetchPolicy.publicURL(address) else { throw URLError(.unsupportedURL) }
        try policy.validate(url)

        var owned: URLSession?
        let session: URLSession
        if let injected {
            session = injected
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            configuration.urlCache = nil
            configuration.timeoutIntervalForResource = 3
            // The pinned transport owns every connection, so the socket only reaches approved addresses.
            configuration.protocolClasses = [PinnedPublicFetchProtocol.self]
            let created = URLSession(configuration: configuration, delegate: PublicPageRedirects(policy: policy), delegateQueue: nil)
            owned = created
            session = created
        }
        defer { owned?.invalidateAndCancel() }

        if let wiki = wikipediaArticle(from: url) {
            let jsonStamp = PublicFetchStamp(policy: policy, transfer: transfer, maxBodyBytes: 512 * 1024, timeout: .seconds(3))
            let wikiCandidates = await fetchWikipediaCandidates(wiki, sourceURL: url, session: session, stamp: jsonStamp)
            if !wikiCandidates.isEmpty {
                let verified = await filterByProbe(wikiCandidates, limit: 8, probe: probe)
                if !verified.isEmpty { return verified }
            }
        }

        if let lemma = baiduBaikeLemma(from: url) {
            let jsonStamp = PublicFetchStamp(policy: policy, transfer: transfer, maxBodyBytes: 512 * 1024, timeout: .seconds(3))
            let baikeCandidates = await fetchBaiduBaikeCandidates(lemma, sourceURL: url, session: session, stamp: jsonStamp)
            if !baikeCandidates.isEmpty {
                let verified = await filterByProbe(baikeCandidates, limit: 8, probe: probe)
                if !verified.isEmpty { return verified }
            }
        }

        var request = URLRequest(url: url, timeoutInterval: 3)
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue("Asky/1.0", forHTTPHeaderField: "User-Agent")
        request = request.stamped(PublicFetchStamp(policy: policy, transfer: transfer,
                                                   maxBodyBytes: 2 * 1024 * 1024, timeout: .seconds(3)))
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              let finalURL = response.url, policy.allows(finalURL),
              ["text/html", "application/xhtml+xml"].contains(response.mimeType?.lowercased() ?? "") else {
            throw URLError(.badServerResponse)
        }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            if data.count >= 2 * 1024 * 1024 { break }
            data.append(byte)
        }
        let raw = candidates(in: String(decoding: data, as: UTF8.self), sourceURL: finalURL, limit: 12)
        return await filterByProbe(raw, limit: 8, probe: probe)
    }

    public static func filterByProbe(_ raw: [Candidate], limit: Int = 8) async -> [Candidate] {
        await filterByProbe(raw, limit: limit) { urls in
            await ChatImageService.shared.probeIllustrations(urls)
        }
    }

    static func filterByProbe(_ raw: [Candidate], limit: Int = 8, probe: DimensionProbe) async -> [Candidate] {
        guard !raw.isEmpty else { return [] }
        let urls = raw.compactMap { URL(string: $0.url) }
        let probed = await probe(urls)
        var verified: [Candidate] = []
        var inconclusive: [Candidate] = []
        for candidate in raw {
            guard let url = URL(string: candidate.url) else { continue }
            if let entry = probed[url] {
                guard let dims = entry else { continue } // Conclusively failed or tiny UI icon.
                verified.append(Candidate(url: candidate.url, alt: candidate.alt, sourceURL: candidate.sourceURL,
                                          width: dims.width, height: dims.height))
            } else {
                // Timed out before probe finished; keep only as trailing fallback so publication validation decides.
                inconclusive.append(candidate)
            }
        }
        return Array((verified + inconclusive).prefix(limit))
    }

    private static let trackerHostSuffixes = [
        "scorecardresearch.com",
        "doubleclick.net",
        "google-analytics.com",
        "googletagmanager.com",
        "googlesyndication.com",
        "adservice.google.com",
        "quantserve.com",
        "chartbeat.net",
        "omtrdc.net"
    ]

    private static let noiseDirectorySegments = [
        "/icons/", "/icon/", "/sprites/", "/sprite/", "/emoji/", "/emojis/",
        "/badges/", "/avatars/", "/avatar/"
    ]

    private static let noiseTokenRegex = try! NSRegularExpression(
        pattern: #"(?<![a-z0-9])(favicon|sprite|sprites|spacer|blank|transparent|1x1|pixel|spinner|loading|placeholder|qrcode|arrow|arrows|chevron|caret|rating|ratings|score-\d+|dianping-score|btn|ic|icon|icons|badge|badges)(?![a-z])"#,
        options: .caseInsensitive
    )

    private static let chromeClassRegex = try! NSRegularExpression(
        pattern: #"(?<![a-z0-9])(icon|icons|arrow|arrows|chevron|caret|sprite|badge|badges|avatar|emoji|spinner|loading|placeholder|rating|star|qrcode|qr|btn-icon|nav-icon|logo-icon|site-logo|custom-logo|header-logo|brand-logo|site-banner|header-banner)(?![a-z])"#,
        options: .caseInsensitive
    )

    private static let inlinePixelDimensionRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:^|;)\s*(?:max-)?(width|height)\s*:\s*([0-9]+(?:\.[0-9]+)?)\s*px\b"#
    )

    private static let inlineHiddenStyleRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:^|;)\s*(?:display\s*:\s*none|visibility\s*:\s*hidden|opacity\s*:\s*0(?:\.0+)?(?:\s|;|$))"#
    )

    public static func isLikelyTrackerOrNoise(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        if trackerHostSuffixes.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return true
        }
        if host.hasPrefix("pixel.") || host.hasPrefix("beacon.") || host.hasPrefix("metrics.") {
            return true
        }
        let path = url.path.lowercased()
        if (host == "www.facebook.com" || host == "facebook.com") && path == "/tr" {
            return true
        }
        if noiseDirectorySegments.contains(where: { path.contains($0) }) {
            return true
        }
        let filename = url.deletingPathExtension().lastPathComponent
        let filenameRange = NSRange(location: 0, length: (filename as NSString).length)
        if noiseTokenRegex.firstMatch(in: filename, range: filenameRange) != nil {
            return true
        }
        return false
    }

    // MARK: - Wikipedia REST API fast-path

    struct WikipediaArticle: Equatable {
        let lang: String
        let encodedTitle: String
    }

    private static let wikipediaIgnoredNamespaces = [
        "special:", "file:", "help:", "category:", "talk:", "portal:", "wikipedia:", "template:", "module:",
        "特殊:", "文件:", "分类:", "维基百科:", "模板:", "讨论:", "帮助:"
    ]

    static func wikipediaArticle(from url: URL) -> WikipediaArticle? {
        guard let host = url.host?.lowercased() else { return nil }
        let parts = host.split(separator: ".")
        let lang: String
        if parts.count == 3, parts[1] == "wikipedia", parts[2] == "org" {
            lang = String(parts[0])
        } else if parts.count == 4, parts[1] == "m", parts[2] == "wikipedia", parts[3] == "org" {
            lang = String(parts[0])
        } else {
            return nil
        }
        guard !lang.isEmpty, lang != "www", lang.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
        let path = url.path
        guard path.hasPrefix("/wiki/") else { return nil }
        let rawTitle = String(path.dropFirst("/wiki/".count))
        guard !rawTitle.isEmpty, !rawTitle.contains("/") else { return nil }
        let lowerTitle = rawTitle.lowercased()
        if wikipediaIgnoredNamespaces.contains(where: { lowerTitle.hasPrefix($0) }) { return nil }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?&")
        guard let encoded = rawTitle.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return WikipediaArticle(lang: lang, encodedTitle: encoded)
    }

    private static func fetchWikipediaCandidates(_ article: WikipediaArticle, sourceURL: URL,
                                                 session: URLSession, stamp: PublicFetchStamp) async -> [Candidate] {
        let summaryURL = URL(string: "https://\(article.lang).wikipedia.org/api/rest_v1/page/summary/\(article.encodedTitle)")
        let mediaListURL = URL(string: "https://\(article.lang).wikipedia.org/api/rest_v1/page/media-list/\(article.encodedTitle)")
        async let summaryDataTask = fetchJSON(summaryURL, session: session, stamp: stamp)
        async let mediaListDataTask = fetchJSON(mediaListURL, session: session, stamp: stamp)
        let summaryData = await summaryDataTask
        let mediaListData = await mediaListDataTask
        let direct = wikipediaCandidates(mediaListData: mediaListData, summaryData: summaryData, sourceURL: sourceURL)
        if !direct.isEmpty { return direct }

        guard let summaryInfo = wikipediaSummaryMetadata(from: summaryData),
              let qid = summaryInfo.wikibaseItem else { return [] }
        return await fetchWikidataFallbackCandidates(
            qid: qid,
            preferredAlt: summaryInfo.alt,
            originalLang: article.lang,
            sourceURL: sourceURL,
            session: session,
            stamp: stamp
        )
    }

    struct WikipediaSummaryMetadata: Equatable {
        let alt: String
        let wikibaseItem: String?
    }

    static func wikipediaSummaryMetadata(from summaryData: Data?) -> WikipediaSummaryMetadata? {
        guard let summaryData,
              let json = try? JSONSerialization.jsonObject(with: summaryData) as? [String: Any] else { return nil }
        let title = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let description = (json["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let alt = description.isEmpty ? title : "\(title)（\(description)）"
        let rawQID = (json["wikibase_item"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let qid: String?
        if let rawQID, rawQID.range(of: #"^Q\d+$"#, options: .regularExpression) != nil {
            qid = rawQID
        } else {
            qid = nil
        }
        return WikipediaSummaryMetadata(alt: String(alt.prefix(300)), wikibaseItem: qid)
    }

    struct WikidataFallbackTarget: Equatable {
        let englishTitle: String?
        let commonsFileName: String?
    }

    static func wikidataFallbackTarget(from data: Data?, qid: String) -> WikidataFallbackTarget? {
        guard let data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entities = json["entities"] as? [String: Any],
              let entity = entities[qid] as? [String: Any] else { return nil }
        let englishTitle = ((entity["sitelinks"] as? [String: Any])?["enwiki"] as? [String: Any])?["title"] as? String
        var commonsFileName: String?
        if let claims = entity["claims"] as? [String: Any],
           let p18 = claims["P18"] as? [[String: Any]] {
            for claim in p18 {
                if let name = ((claim["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"] as? String,
                   !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
                    if !["svg", "ico"].contains(ext) {
                        commonsFileName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        break
                    }
                }
            }
        }
        guard englishTitle != nil || commonsFileName != nil else { return nil }
        return WikidataFallbackTarget(englishTitle: englishTitle, commonsFileName: commonsFileName)
    }

    private static func fetchWikidataFallbackCandidates(
        qid: String,
        preferredAlt: String,
        originalLang: String,
        sourceURL: URL,
        session: URLSession,
        stamp: PublicFetchStamp
    ) async -> [Candidate] {
        var components = URLComponents(string: "https://www.wikidata.org/w/api.php")
        components?.queryItems = [
            URLQueryItem(name: "action", value: "wbgetentities"),
            URLQueryItem(name: "ids", value: qid),
            URLQueryItem(name: "props", value: "sitelinks|claims"),
            URLQueryItem(name: "sitefilter", value: "enwiki"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let wikidataData = await fetchJSON(components?.url, session: session, stamp: stamp),
              let target = wikidataFallbackTarget(from: wikidataData, qid: qid) else { return [] }

        if originalLang != "en", let englishTitle = target.englishTitle, !englishTitle.isEmpty {
            let normalized = englishTitle.replacingOccurrences(of: " ", with: "_")
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "/?&")
            if let encoded = normalized.addingPercentEncoding(withAllowedCharacters: allowed),
               let enSummaryURL = URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/\(encoded)"),
               let enSummaryData = await fetchJSON(enSummaryURL, session: session, stamp: stamp) {
                let candidates = wikipediaCandidates(mediaListData: nil, summaryData: enSummaryData, sourceURL: sourceURL)
                if !candidates.isEmpty {
                    guard !preferredAlt.isEmpty else { return candidates }
                    return candidates.map {
                        Candidate(url: $0.url, alt: preferredAlt, sourceURL: $0.sourceURL, width: $0.width, height: $0.height)
                    }
                }
            }
        }

        if let fileName = target.commonsFileName {
            let normalized = fileName.replacingOccurrences(of: " ", with: "_")
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "/?&")
            if let encoded = normalized.addingPercentEncoding(withAllowedCharacters: allowed),
               let fileURL = URL(string: "https://commons.wikimedia.org/wiki/Special:FilePath/\(encoded)?width=1280"),
               PublicFetchPolicy.publicURL(fileURL.absoluteString) != nil {
                let alt = preferredAlt.isEmpty ? fileName : preferredAlt
                return [Candidate(url: fileURL.absoluteString, alt: String(alt.prefix(300)), sourceURL: sourceURL.absoluteString)]
            }
        }
        return []
    }

    // MARK: - Baidu Baike Lemma Card Fast Path

    struct BaiduBaikeLemma: Equatable {
        let name: String
    }

    static func baiduBaikeLemma(from url: URL) -> BaiduBaikeLemma? {
        guard let host = url.host?.lowercased(),
              ["baike.baidu.com", "baike.baidu.hk", "wapbaike.baidu.com"].contains(host) else { return nil }
        let components = url.path.split(separator: "/").map(String.init)
        guard components.count >= 2, components[0] == "item" else { return nil }
        let name = components[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 120 else { return nil }
        return BaiduBaikeLemma(name: name)
    }

    private static func fetchBaiduBaikeCandidates(_ lemma: BaiduBaikeLemma, sourceURL: URL,
                                                  session: URLSession, stamp: PublicFetchStamp) async -> [Candidate] {
        var components = URLComponents(string: "https://baike.baidu.com/api/openapi/BaikeLemmaCardApi")
        components?.queryItems = [
            URLQueryItem(name: "scope", value: "103"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "appid", value: "379020"),
            URLQueryItem(name: "bk_key", value: lemma.name),
            URLQueryItem(name: "bk_length", value: "200")
        ]
        guard let data = await fetchJSON(components?.url, session: session, stamp: stamp) else { return [] }
        return baiduBaikeCandidates(cardData: data, sourceURL: sourceURL)
    }

    static func baiduBaikeCandidates(cardData: Data?, sourceURL: URL) -> [Candidate] {
        guard let cardData,
              let json = try? JSONSerialization.jsonObject(with: cardData) as? [String: Any],
              let rawImage = (json["image"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawImage.isEmpty,
              let resolved = URL(string: rawImage, relativeTo: sourceURL)?.absoluteURL,
              PublicFetchPolicy.publicURL(resolved.absoluteString) != nil,
              !["svg", "ico"].contains(resolved.pathExtension.lowercased()),
              !isLikelyTrackerOrNoise(resolved) else { return [] }

        let width = json["imageWidth"] as? Int
        let height = json["imageHeight"] as? Int
        if let width, let height, !ChatImageService.isAcceptableIllustration(width: width, height: height) {
            return []
        }
        let title = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let desc = (json["desc"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let alt: String
        if !title.isEmpty && !desc.isEmpty {
            alt = "\(title)（\(desc)）"
        } else if !title.isEmpty {
            alt = title
        } else {
            alt = desc
        }
        return [Candidate(
            url: resolved.absoluteString,
            alt: String(alt.prefix(300)),
            sourceURL: sourceURL.absoluteString,
            width: width,
            height: height
        )]
    }

    private static func fetchJSON(_ url: URL?, session: URLSession, stamp: PublicFetchStamp) async -> Data? {
        guard let url, stamp.policy.allows(url) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Asky/1.0", forHTTPHeaderField: "User-Agent")
        request = request.stamped(stamp)
        guard let (bytes, response) = try? await session.bytes(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                try Task.checkCancellation()
                if data.count >= 512 * 1024 { break }
                data.append(byte)
            }
            return data
        } catch {
            return nil
        }
    }

    static func wikipediaCandidates(mediaListData: Data?, summaryData: Data?, sourceURL: URL) -> [Candidate] {
        var summaryTitle = ""
        var summaryLead: Candidate?
        if let summaryData,
           let json = try? JSONSerialization.jsonObject(with: summaryData) as? [String: Any] {
            let title = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let description = (json["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            summaryTitle = description.isEmpty ? title : "\(title)（\(description)）"
            for key in ["originalimage", "thumbnail"] {
                if let img = json[key] as? [String: Any],
                   let raw = img["source"] as? String,
                   let resolved = URL(string: raw, relativeTo: sourceURL)?.absoluteURL,
                   PublicFetchPolicy.publicURL(resolved.absoluteString) != nil,
                   !["svg", "ico"].contains(resolved.pathExtension.lowercased()),
                   !isLikelyTrackerOrNoise(resolved) {
                    let width = img["width"] as? Int
                    let height = img["height"] as? Int
                    if let width, let height, !ChatImageService.isAcceptableIllustration(width: width, height: height) {
                        continue
                    }
                    summaryLead = Candidate(url: resolved.absoluteString, alt: String(summaryTitle.prefix(300)),
                                            sourceURL: sourceURL.absoluteString, width: width, height: height)
                    break
                }
            }
        }

        var leadPhotos: [Candidate] = []
        var bodyPhotos: [Candidate] = []
        var diagramPhotos: [Candidate] = []

        if let mediaListData,
           let json = try? JSONSerialization.jsonObject(with: mediaListData) as? [String: Any],
           let items = json["items"] as? [[String: Any]] {
            for item in items {
                guard (item["type"] as? String) == "image",
                      (item["showInGallery"] as? Bool) != false,
                      let srcset = item["srcset"] as? [[String: Any]], !srcset.isEmpty else { continue }
                let bestSrc = srcset.max { lhs, rhs in
                    let ls = Double(((lhs["scale"] as? String) ?? "1x").trimmingCharacters(in: CharacterSet(charactersIn: "xX"))) ?? 1
                    let rs = Double(((rhs["scale"] as? String) ?? "1x").trimmingCharacters(in: CharacterSet(charactersIn: "xX"))) ?? 1
                    return ls < rs
                }?["src"] as? String ?? srcset.first?["src"] as? String
                guard let bestSrc,
                      let resolved = URL(string: bestSrc, relativeTo: sourceURL)?.absoluteURL,
                      PublicFetchPolicy.publicURL(resolved.absoluteString) != nil,
                      !["svg", "ico"].contains(resolved.pathExtension.lowercased()),
                      !isLikelyTrackerOrNoise(resolved) else { continue }

                let isLead = (item["leadImage"] as? Bool) == true
                let captionText = ((item["caption"] as? [String: Any])?["text"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let fileTitle = (item["title"] as? String) ?? ""
                let cleanedTitle = fileTitle.replacingOccurrences(of: #"^(?:File|Image|文件):"#, with: "", options: [.regularExpression, .caseInsensitive])
                    .replacingOccurrences(of: "_", with: " ")
                let alt: String
                if !captionText.isEmpty {
                    alt = String(captionText.prefix(300))
                } else if isLead && !summaryTitle.isEmpty {
                    alt = String(summaryTitle.prefix(300))
                } else {
                    alt = String(cleanedTitle.prefix(300))
                }

                let candidate = Candidate(url: resolved.absoluteString, alt: alt, sourceURL: sourceURL.absoluteString)
                let isRasterizedSVG = fileTitle.lowercased().hasSuffix(".svg") || resolved.path.lowercased().contains(".svg/")
                if isLead && !isRasterizedSVG {
                    leadPhotos.append(candidate)
                } else if isRasterizedSVG {
                    diagramPhotos.append(candidate)
                } else {
                    bodyPhotos.append(candidate)
                }
            }
        }

        // Prefer curated 1280px lead thumbnail from media-list (fast to load) or summary originalimage,
        // deduplicated by Wikimedia filename so the same photo isn't returned twice.
        var seenFiles = Set<String>()
        var combined: [Candidate] = []
        let ordered = leadPhotos + (summaryLead.map { [$0] } ?? []) + bodyPhotos + diagramPhotos
        for candidate in ordered {
            let key = wikimediaDedupKey(candidate.url)
            if seenFiles.insert(key).inserted {
                combined.append(candidate)
            }
            if combined.count == 10 { break }
        }
        return combined
    }

    private static func wikimediaDedupKey(_ rawURL: String) -> String {
        guard let url = URL(string: rawURL) else { return rawURL }
        let path = url.path.lowercased()
        // Wikimedia thumb paths look like /wikipedia/commons/thumb/a/ab/Name.jpg/1280px-Name.jpg
        if let range = path.range(of: "/thumb/") {
            let rest = path[range.upperBound...]
            let parts = rest.split(separator: "/")
            if parts.count >= 3 { return String(parts[2]) }
        }
        return url.lastPathComponent.lowercased()
    }

    // MARK: - HTML Extraction with Chrome Stripping

    private static let metaTagRegex = try! NSRegularExpression(pattern: #"(?is)<meta\b(?:[^>"']|"[^"]*"|'[^']*')*>"#)
    private static let imgTagRegex = try! NSRegularExpression(pattern: #"(?is)<img\b(?:[^>"']|"[^"]*"|'[^']*')*>"#)

    static func candidates(in html: String, sourceURL: URL, limit: Int = 8) -> [Candidate] {
        // Match only image metadata/attributes; never execute scripts or render the page.
        let cleaned = html.replacingOccurrences(of: #"(?is)<!--.*?-->|<(script|style)\b[^>]*>.*?</\1\s*>"#,
            with: "", options: .regularExpression)
        let metaTags = Self.metaTagRegex
        let imgTags = Self.imgTagRegex

        func parseAttributes(_ tag: NSString) -> [String: String] {
            ChatLinkService.parseAttributes(in: tag as String, decodeValues: true)
        }

        // 1. Extract <meta> social previews & title from full cleaned HTML (including <head>).
        let cleanedNS = cleaned as NSString
        var social: [Candidate] = []
        var pageTitle: String?
        for match in metaTags.matches(in: cleaned, range: NSRange(location: 0, length: cleanedNS.length)) {
            let values = parseAttributes(cleanedNS.substring(with: match.range) as NSString)
            let metaKey = (values["property"] ?? values["name"] ?? "").lowercased()
            if pageTitle == nil, ["og:title", "twitter:title"].contains(metaKey),
               let title = values["content"]?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                pageTitle = String(title.prefix(160))
                continue
            }
            guard ["og:image", "og:image:url", "twitter:image", "twitter:image:src"].contains(metaKey),
                  let raw = values["content"],
                  let url = URL(string: raw, relativeTo: sourceURL)?.absoluteURL,
                  PublicFetchPolicy.publicURL(url.absoluteString) != nil,
                  !["svg", "ico"].contains(url.pathExtension.lowercased()),
                  !isLikelyTrackerOrNoise(url) else { continue }
            social.append(Candidate(url: url.absoluteString, alt: "", sourceURL: sourceURL.absoluteString))
            if social.count >= 8 { break }
        }
        if pageTitle == nil,
           let titleRegex = try? NSRegularExpression(pattern: #"(?is)<title\b[^>]*>(.*?)</title\s*>"#),
           let match = titleRegex.firstMatch(in: cleaned, range: NSRange(location: 0, length: cleanedNS.length)) {
            let text = ChatLinkService.decode(cleanedNS.substring(with: match.range(at: 1)))
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { pageTitle = String(text.prefix(160)) }
        }

        // 2. Strip navigation, footer, sidebar, form, and button chrome before scanning <img> tags.
        let bodyHTML = cleaned.replacingOccurrences(
            of: #"(?is)<(nav|footer|aside|button|svg|template|form)\b[^>]*>.*?</\1\s*>"#,
            with: "", options: .regularExpression
        )
        let bodyNS = bodyHTML as NSString
        var captionedPhotos: [Candidate] = []
        var uncaptionedPhotos: [Candidate] = []
        for match in imgTags.matches(in: bodyHTML, range: NSRange(location: 0, length: bodyNS.length)) {
            let values = parseAttributes(bodyNS.substring(with: match.range) as NSString)
            if isLikelyDecorativeImage(values) { continue }
            guard let raw = values["data-src"] ?? values["src"],
                  let url = URL(string: raw, relativeTo: sourceURL)?.absoluteURL,
                  PublicFetchPolicy.publicURL(url.absoluteString) != nil,
                  !["svg", "ico"].contains(url.pathExtension.lowercased()),
                  !isLikelyTrackerOrNoise(url) else { continue }
            let rawAlt = String((values["alt"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
            let candidate = Candidate(url: url.absoluteString, alt: rawAlt, sourceURL: sourceURL.absoluteString)
            if rawAlt.isEmpty {
                uncaptionedPhotos.append(candidate)
            } else {
                captionedPhotos.append(candidate)
            }
            if captionedPhotos.count + uncaptionedPhotos.count >= 32 { break }
        }

        // 3. Rank: captioned body photos first, then titled og:image cover, then uncaptioned fallback images.
        let titledSocial = social.map { candidate -> Candidate in
            guard candidate.alt.isEmpty, let pageTitle else { return candidate }
            return Candidate(url: candidate.url, alt: pageTitle, sourceURL: candidate.sourceURL)
        }
        var seen = Set<String>()
        let uniqueCaptioned = captionedPhotos.filter { seen.insert($0.url).inserted }
        let uniqueSocial = titledSocial.filter { seen.insert($0.url).inserted }
        let uniqueUncaptioned = uncaptionedPhotos.filter { seen.insert($0.url).inserted }

        if uniqueCaptioned.count >= limit, let primarySocial = uniqueSocial.first {
            return Array(uniqueCaptioned.prefix(max(0, limit - 1))) + [primarySocial]
        }
        let hasTitledSocial = pageTitle != nil && !uniqueSocial.isEmpty
        let ordered = hasTitledSocial
            ? (uniqueCaptioned + uniqueSocial + uniqueUncaptioned)
            : (uniqueCaptioned + uniqueUncaptioned + uniqueSocial)
        return Array(ordered.prefix(limit))
    }

    private static func isLikelyDecorativeImage(_ values: [String: String]) -> Bool {
        if values["aria-hidden"]?.lowercased() == "true" { return true }
        if let role = values["role"]?.lowercased(), ["presentation", "none"].contains(role) { return true }
        for key in ["width", "height"] {
            if let raw = values[key]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                let numeric = raw.hasSuffix("px") ? String(raw.dropLast(2)) : raw
                if let px = Double(numeric), px < 120 { return true }
            }
        }
        if let style = values["style"], !style.isEmpty {
            let range = NSRange(location: 0, length: (style as NSString).length)
            if inlineHiddenStyleRegex.firstMatch(in: style, range: range) != nil { return true }
            for match in inlinePixelDimensionRegex.matches(in: style, range: range) {
                let numStr = (style as NSString).substring(with: match.range(at: 2))
                if let px = Double(numStr), px < 120 { return true }
            }
        }
        for key in ["class", "id"] {
            if let value = values[key], !value.isEmpty {
                let range = NSRange(location: 0, length: (value as NSString).length)
                if chromeClassRegex.firstMatch(in: value, range: range) != nil { return true }
            }
        }
        return false
    }
}

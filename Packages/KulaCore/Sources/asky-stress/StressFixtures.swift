import Foundation
import Contracts
import LocalStore
import Search
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

struct StressSeed {
    var state: UInt64 = 0xA55C
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

enum StressFixtures {
    static func ascii(_ pattern: String, _ size: Int) -> String {
        let count = pattern.utf8.count
        return String(repeating: pattern, count: size / count) + pattern.prefix(size % count)
    }

    static func clipboard(_ db: LocalStore, full: Bool) throws {
        let store = ClipboardStore(db)
        let image = db.clipboardDirectory.appending(path: "photo.png")
        let doc = db.root.appending(path: "release-notes.txt")
        try Data("Release notes".utf8).write(to: doc)
        try autoreleasepool {
            guard let bitmap = CGContext(data: nil, width: 4096, height: 2304, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
                  let target = CGImageDestinationCreateWithURL(image as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { throw StressFailure("PNG setup") }
            for y in 0..<2304 {
                bitmap.setFillColor(red: CGFloat(y % 256) / 255, green: 0.4, blue: 0.6, alpha: 1)
                bitmap.fill(CGRect(x: 0, y: y, width: 4096, height: 1))
            }
            CGImageDestinationAddImage(target, bitmap.makeImage()!, nil)
            guard CGImageDestinationFinalize(target) else { throw StressFailure("PNG write") }
        }
        let pngBytes = try image.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        let count = full ? 10000 : 2500
        let now = Date()
        var seed = StressSeed()
        try db.db.transaction {
            for i in 0..<count {
                let id = "clip-\(i)"
                var kind = ClipboardKind.text
                var text: String?
                var path, ocr: String?
                let rank = count - i
                switch rank {
                case 2:
                    text = ascii("[INFO] worker=42 processing event 12345\n", 4 << 20)
                case 3:
                    text = "{\"data\":\"" + ascii("eyJwYXlsb2FkIjoxMjN9", (4 << 20) - 11) + "\"}"
                case 4: kind = .image
                case 5: text = ascii("QUJDREVGR0hJSktMTU5P", 2 << 20)
                case 6: text = ascii("trace process - 0123456789\n", 512 << 10)
                case 1: text = "release project"
                default:
                    if i % 997 == 0 { text = "rareprobe \(i)" }
                    else {
                        switch seed.next() % 7 {
                        case 0: text = "https://example.invalid/docs/\(i)"
                        case 1: text = "dev\(i)@example.invalid"
                        case 2: kind = .file; path = doc.path; text = "project \(i)"
                        case 3: kind = .image
                        case 4: text = "重庆银行 project \(i) 🐈"
                        default: text = "project \(i) release notes"
                        }
                    }
                }
                if kind == .image { path = image.path; ocr = "invoice OCR \(i)" }
                _ = try store.insert(ClipboardItem(id: id, kind: kind, text: text, ocrText: ocr,
                    filePath: path, byteSize: text?.utf8.count ?? pngBytes,
                    contentHash: id, createdAt: now.addingTimeInterval(-Double(rank))))
            }
        }
        guard try db.db.scalarInt("SELECT COUNT(*) FROM clipboard") == count else {
            throw StressFailure("Incomplete clipboard")
        }
    }

    static let keys = ["p", "pr", "pro", "proj", "pro", "pr", "c", "cq", "chong", "chongqing",
                       "yh", "yinhang", "重庆", "重庆p", "重庆pro🚀", String(repeating: "x", count: 500), "project"]

    static let markdown = """
    ## Project 重庆 🚀

    **Analysis** with inline math $a^2+b^2=c^2$ and a [reference](https://example.invalid/docs).

    | Name | Value |
    | ---- | ----- |
    | Cost | 42    |

    ```swift
    let message = "hello"
    ```

    $$\\frac{1}{2} + \\sqrt{x}$$

    ```json
    {"count": 123}
    ```

    """

    static func conversation(_ db: LocalStore, full: Bool) throws -> String {
        let store = ConversationStore(db)
        let id = try store.create(title: "Transcript")
        let example = markdown.replacingOccurrences(of: "[reference](https://example.invalid/docs)", with: "reference")
        let prose = String(repeating: "The **project** includes several steps. Check the final output. ", count: full ? 40 : 20)
        try db.db.transaction {
            for i in 0..<(full ? 640 : 500) {
                let user = i % 2 == 0
                let reply = i % 8 == 1 ? example + prose : prose
                try store.append(conversationID: id, role: user ? "user" : "assistant",
                                 text: user ? "Explain project \(i)" : "\(i)\n\(reply)", id: "msg-\(i)")
            }
        }
        return id
    }
}

struct StressProvider: SearchProvider {
    static let sources: [SearchSource] = [.app, .bookmark, .browserHistory, .chromeTab, .keyword,
        .link, .contact, .file, .clipboard, .shortcut, .terminal]
    let source: SearchSource
    let rows: [SearchResult]
    let prepared: [FuzzyMatch.PreparedCandidate]

    init(_ source: SearchSource) {
        self.source = source
        let rows = (0..<1000).map { i in
            SearchResult(source: source, target: TargetRef(kind: source.rawValue, identifier: "\(source.rawValue)-\(i)"),
                         title: "\(source.rawValue) 重庆银行 project \(i) 🚀", actions: [], score: Double(i % 71))
        }
        self.rows = rows
        prepared = rows.map { FuzzyMatch.PreparedCandidate($0.title) }
    }

    func search(_ query: String, limit: Int) async -> [SearchResult] {
        // Deliberately return one late batch even after cancellation.
        if source == .terminal {
            await withCheckedContinuation { done in
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(80)) { done.resume() }
            }
            return Array(rows.prefix(limit))
        }
        let q = FuzzyMatch.normalize(query)
        let pinyin = PinyinMatcher.normalizeQuery(q)
        var matches = [SearchResult]()
        for (i, candidate) in prepared.enumerated() {
            if Task.isCancelled { return [] }
            if let score = FuzzyMatch.score(normalizedQuery: q, pinyinQuery: pinyin, in: candidate) {
                var row = rows[i]
                row.score = score
                matches.append(row)
            }
        }
        return Array(matches.sorted { $0.score > $1.score }.prefix(limit))
    }
}

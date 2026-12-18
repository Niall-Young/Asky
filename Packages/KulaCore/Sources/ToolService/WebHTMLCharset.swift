import Foundation

enum WebHTMLCharset {
    private static let charsetMetaRegex = try! NSRegularExpression(pattern: #"(?i)charset\s*=\s*["']?([a-zA-Z0-9._-]+)"#)

    static func decode(_ data: Data, headerCharset: String? = nil) -> String {
        guard !data.isEmpty else { return "" }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(decoding: data.dropFirst(3), as: UTF8.self)
        }
        if data.starts(with: [0xFF, 0xFE]), let utf16 = String(data: data, encoding: .utf16LittleEndian) {
            return utf16.hasPrefix("\u{FEFF}") ? String(utf16.dropFirst()) : utf16
        }
        if data.starts(with: [0xFE, 0xFF]), let utf16 = String(data: data, encoding: .utf16BigEndian) {
            return utf16.hasPrefix("\u{FEFF}") ? String(utf16.dropFirst()) : utf16
        }
        let header = (headerCharset ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Servers often send Latin-1 as a default even when the document declares another encoding.
        let weakHeader = ["iso-8859-1", "latin1", "latin-1"].contains(header)
        if !weakHeader, let decoded = decodeData(data, ianaCharset: header) { return decoded }

        let head = String(decoding: data.prefix(4096), as: UTF8.self)
        if let match = charsetMetaRegex.firstMatch(in: head, range: NSRange(head.startIndex..., in: head)),
           let range = Range(match.range(at: 1), in: head) {
            let declared = head[range].lowercased()
            if declared != header || weakHeader, let decoded = decodeData(data, ianaCharset: declared) {
                return decoded
            }
        }
        if weakHeader, let decoded = String(data: data, encoding: .isoLatin1) { return decoded }
        if header != "utf-8", header != "utf8", let decoded = String(data: data, encoding: .utf8) { return decoded }
        return decodeData(data, ianaCharset: "gb18030") ?? String(decoding: data, as: UTF8.self)
    }

    private static func decodeData(_ data: Data, ianaCharset: String) -> String? {
        let normalized: String
        switch ianaCharset {
        case "": return nil
        case "latin-1", "latin1": normalized = "iso-8859-1"
        case "gb_2312", "gb2312", "gbk", "gb_2312-80", "x-gbk": normalized = "gb18030"
        case "utf8": normalized = "utf-8"
        default: normalized = ianaCharset
        }
        let cfEncoding = CFStringConvertIANACharSetNameToEncoding(normalized as CFString)
        guard cfEncoding != kCFStringEncodingInvalidId else { return nil }
        let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        return String(data: data, encoding: String.Encoding(rawValue: nsEncoding))
    }
}

import Foundation

public enum CSVTableFormatter {
    public static let utf8BOM = Data([0xEF, 0xBB, 0xBF])

    /// Use CRLF between records and preserve embedded line breaks inside quoted fields.
    public static func serialize(headers: [String], rows: [[String]]) -> String {
        let width = rows.reduce(headers.count) { max($0, $1.count) }
        guard width > 0 else { return "" }
        func record(_ cells: [String]) -> String {
            cells.map(escapeCell).joined(separator: ",")
                + String(repeating: ",", count: width - max(1, cells.count))
        }
        var result = headers.isEmpty ? "" : record(headers)
        for (index, row) in rows.enumerated() {
            if index > 0 || !headers.isEmpty { result += "\r\n" }
            result += record(row)
        }
        return result
    }

    /// Only files get a BOM so spreadsheet apps detect UTF-8 without polluting clipboard text.
    public static func exportData(headers: [String], rows: [[String]]) -> Data {
        utf8BOM + Data(serialize(headers: headers, rows: rows).utf8)
    }

    public static func escapeCell(_ raw: String) -> String {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard text.contains(",") || text.contains("\"") || text.contains("\n")
                || text.first?.isWhitespace == true || text.last?.isWhitespace == true else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

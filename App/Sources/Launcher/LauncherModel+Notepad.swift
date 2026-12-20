import Foundation

/// Built-in Launcher commands for the Notepad feature.
enum NotepadCommand: String, CaseIterable, Sendable {
    case open = "notepad"
    case create = "notepad-create"
    case search = "notepad-search"

    var entry: (String, String, String) {
        switch self {
        case .open: (rawValue, "记事本", "note")
        case .create: (rawValue, "新建笔记", "nc")
        case .search: (rawValue, "搜索笔记", "ns")
        }
    }

    func matchesAlias(_ query: String) -> Bool {
        guard query.count >= 2 else { return false }
        let lower = query.lowercased()
        let isASCII = query.allSatisfy(\.isASCII)
        let aliases: [String] = switch self {
        case .open:
            ["note", "notes", "notepad", "记事本", "笔记", "便签"]
        case .create:
            ["新建笔记", "创建笔记", "new note", "create note"]
        case .search:
            ["搜索笔记", "查找笔记", "search notes", "find note"]
        }
        return aliases.contains { alias in
            alias.caseInsensitiveCompare(query) == .orderedSame
                || alias.lowercased().hasPrefix(lower)
                || (!isASCII && alias.localizedStandardContains(query))
        }
    }
}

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
        let aliases: [String] = switch self {
        case .open:
            ["note", "notes", "notepad", "记事本", "笔记", "便签"]
        case .create:
            ["新建笔记", "创建笔记", "new note", "create note", "notes", "notepad"]
        case .search:
            ["搜索笔记", "查找笔记", "search notes", "find note", "notepad"]
        }
        return BuiltInCommandMatcher.matches(query: query, in: aliases)
    }
}

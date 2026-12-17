import AppKit
import ToolService

enum PluginShortcut {
    static func label(_ chord: String) -> String {
        let symbols = ["ctrl":"⌃", "cmd":"⌘", "shift":"⇧", "alt":"⌥", "enter":"↵", "space":"␣", "backspace":"⌫"]
        return chord.components(separatedBy: "+").map { symbols[$0] ?? $0.uppercased() }.joined(separator: " ")
    }

    static func matches(_ event: NSEvent, _ chord: String?) -> Bool {
        guard let chord, PluginPage.validShortcut(chord) else { return false }
        var parts = chord.components(separatedBy: "+")
        let key = parts.removeLast()
        var flags: NSEvent.ModifierFlags = []
        if parts.contains("cmd") { flags.insert(.command) }
        if parts.contains("ctrl") { flags.insert(.control) }
        if parts.contains("shift") { flags.insert(.shift) }
        if parts.contains("alt") { flags.insert(.option) }
        guard event.modifierFlags.intersection([.control,.option,.command,.shift]) == flags else { return false }
        switch key {
        case "enter": return [36,76].contains(event.keyCode)
        case "space": return event.keyCode == 49
        case "backspace": return event.keyCode == 51
        default: return event.characters(byApplyingModifiers: [])?.lowercased() == key
        }
    }
}

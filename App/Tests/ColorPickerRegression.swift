import AppKit
import Contracts
import LocalStore
import ToolService
import SwiftUI

@main @MainActor
private enum ColorPickerRegression {
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "ColorPicker", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-color-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        var copied: String?
        let model = LauncherModel(app: app, searchProviders: [], resultCopier: { copied = $0; return true })
        try require(!app.isSearchCommandEnabled("colorHistory"), "uninstalled history available")
        try require(!app.isSearchCommandEnabled("colorPicker"), "uninstalled command available")
        try await installCommandPlugin(.colorPicker, in: app)
        for query in ["co", "CO", "取色", "屏幕取色", "eyedropper"] {
            model.query = query
            try require(model.results.first?.target.identifier == "colorPicker", "query must prioritize color picker: \(query)")
            try require(model.primaryLauncherAction?.title == L10n.text("屏幕取色"), "primary action must describe color picking")
        }
        app.preferences.commandKeywords["colorPicker"] = "pick"
        model.query = "pick"
        try require(model.results.first?.target.identifier == "colorPicker", "custom keyword must keep the stable command identity")
        model.setFilter(.files, query: "pick")
        try require(!model.results.contains { $0.target.identifier == "colorPicker" }, "file scope must not expose global tools")
        let hex = ToolService.screenColorHex(NSColor(srgbRed: 1, green: 147.0 / 255, blue: 23.0 / 255, alpha: 1))!
        let item = ClipboardItem(kind: .text, text: hex, byteSize: hex.utf8.count, contentHash: "test")
        try require(ClipboardColor(item: item)?.hex == "#FF9317", "sampled text must be recognized by the existing clipboard preview")
        model.setFilter(.all, query: "coh")
        try require(model.results.first?.target.identifier == "colorHistory", "missing history command")
        model.submit(.executeSelection)
        try require(model.filter == .colorHistory && model.emptySearchTitle != nil, "empty history")
        try require(app.preferences.screenColorFormat == .hex, "default format")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let orange = NSColor(srgbRed: 1, green: 147.0 / 255, blue: 23.0 / 255, alpha: 1)
        let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        for color in [orange, red, NSColor.white, NSColor.black, orange] {
            try require(ToolService.copyScreenColor(color, to: board) { sample in
                try? app.colorHistory.record(sample)
            }, "sample copy")
        }
        model.update()
        try require(model.results.map(\.title) == ["#FF9317", "#000000", "#FFFFFF", "#FF0000"], "recency and deduplication")
        try require(ColorHistory(store: app.store).entries == app.colorHistory.entries, "persistent history")
        for format in ScreenColorFormat.allCases {
            app.preferences.screenColorFormat = format
            model.inputText = "ff9317"
            let value = ScreenColor(orange)!.formatted(format)
            try require(model.results.count == 1 && model.results[0].title == value, "cross-format search")
            model.submit(.executeSelection)
            try require(copied == value && app.colorHistory.entries.count == 4, "copy displayed format")
            let item = ClipboardItem(kind: .text, text: value, byteSize: value.utf8.count, contentHash: "color")
            try require(ClipboardColor(item: item)?.hex == hex, "clipboard round-trip: \(value)")
        }
        let reopened = try AppModel(root: root)
        try require(reopened.preferences.screenColorFormat == .hsla, "persisted format")
        model.inputText = "RGBA(255,147,23,1)"
        try require(model.results.count == 1, "RGBA search")
        model.inputText = "hsl(0, 100%, 50%)"
        try require(model.results.count == 1 && model.results.first?.title == "hsla(0, 100%, 50%, 1)", "HSL search")
        let actions = model.secondaryActions
        try require(actions.count == 5 && actions.last?.isNegative == true, "alternate formats and delete")
        model.performLauncherAction(actions[0])
        try require(copied == "#FF0000" && app.preferences.screenColorFormat == .hsla, "one-off copy")
        model.inputText = "unknown"
        try require(model.results.isEmpty && model.emptySearchTitle != nil, "no unrelated results")
        app.preferences.screenColorFormat = .rgba
        model.inputText = ""
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            try await render(model, appearance)
        }
        model.performLauncherAction(model.secondaryActions.last!)
        try require(model.results.count == 3 && ColorHistory(store: app.store).entries.count == 3, "single deletion")
        try require(model.backspaceOnEmptyInput() && !model.hasScope, "leave history")
        app.preferences.commandKeywords["colorHistory"] = "recentcolors"
        model.query = "recentcolors ff0000"
        try require(model.filter == .colorHistory && model.results.count == 1, "custom history trigger")
        app.preferences.disabledSearchCommands.insert("colorHistory")
        model.update()
        try require(model.results.isEmpty && app.isSearchCommandEnabled("colorPicker"), "independent commands")
        try app.colorHistory.clear()
        try require(ColorHistory(store: app.store).entries.isEmpty, "clear history")
        let legacy = Data(#"{"commandKeywords":{"files":"coh"}}"#.utf8)
        let migrated = try JSONDecoder().decode(SettingsPreferences.self, from: legacy)
        try require(migrated.screenColorFormat == .hex && migrated.commandKeywords == ["files": "coh"],
                    "preserve shared triggers without renaming color history")
        print("Screen color sampling, formats, history, clipboard preview and offscreen launcher checks passed")
    }

    static func render(_ model: LauncherModel, _ appearance: NSAppearance.Name) async throws {
        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        presentation.hasExpanded = true
        let panel = LauncherPanel()
        panel.appearance = NSAppearance(named: appearance)
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
        let view = NSHostingView(rootView: LauncherView(model: model, presentation: presentation)
            .background(Color(nsColor: .windowBackgroundColor)))
        panel.contentView = view
        try await Task.sleep(for: .milliseconds(150))
        view.layoutSubtreeIfNeeded()
        try require(!panel.isVisible && !NSApp.isActive, "history must stay offscreen")
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(
            to: URL(filePath: "build/color-history-\(appearance.rawValue).png"))
    }
}

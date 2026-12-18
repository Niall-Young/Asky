import Contracts
import LocalStore
import SwiftUI
import Theme
import ToolService

/// The system clipboard is an output only. Never import arbitrary copied text here.
@MainActor @Observable
final class ColorHistory {
    struct Entry: Codable, Equatable, Identifiable {
        let color: ScreenColor
        let date: Date
        let id: String

        init(color: ScreenColor) {
            self.color = color
            date = Date()
            id = color.formatted(.hex) + String(color.alpha)
        }
    }

    private static let limit = 200
    private static let key = "launcher.colorHistory"
    private let store: LocalStore
    private(set) var entries: [Entry]

    init(store: LocalStore) {
        self.store = store
        entries = store.codableSetting(Self.key, as: [Entry].self) ?? []
    }

    func record(_ color: ScreenColor) throws {
        let recent = entries.filter { $0.color != color }
        try save([Entry(color: color)] + recent.prefix(Self.limit - 1))
    }

    func delete(_ entry: Entry) throws {
        try save(entries.filter { $0.id != entry.id })
    }

    func clear() throws { try save([]) }

    private func save(_ updated: [Entry]) throws {
        let value = updated.isEmpty ? nil : String(decoding: try JSONEncoder().encode(updated), as: UTF8.self)
        try store.replaceSettings([(Self.key, value)])
        entries = updated
    }
}

extension LauncherModel {
    func searchColorHistory() {
        batches = []
        isSearching = false
        remainingSearchProviders = 0
        let query = inputText.lowercased().filter { !$0.isWhitespace }
        let format = app.preferences.screenColorFormat
        direct = app.colorHistory.entries.compactMap { entry in
            guard query.isEmpty || ScreenColorFormat.allCases.contains(where: {
                entry.color.formatted($0).replacingOccurrences(of: " ", with: "").lowercased().contains(query)
            }) else { return nil }
            let value = entry.color.formatted(format)
            return SearchResult(source: .keyword, target: TargetRef(kind: "color-history", identifier: entry.id),
                                title: value, actions: [.copy(value)], score: 100)
        }
        publish()
    }

    func colorEntry(for result: SearchResult) -> ColorHistory.Entry? {
        guard result.target.kind == "color-history" else { return nil }
        return app.colorHistory.entries.first { $0.id == result.target.identifier }
    }
}

struct ColorHistorySwatch: View {
    let sample: ScreenColor
    let radius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let rgb = UInt32(sample.red) << 16 | UInt32(sample.green) << 8 | UInt32(sample.blue)
        shape.fill(RGBA(hex: rgb, alpha: Double(sample.alpha) / 255).color)
            .overlay(shape.strokeBorder(ThemeColor.kBorder, lineWidth: 1))
            .accessibilityHidden(true)
    }
}

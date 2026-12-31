import Contracts
import LocalStore
import SwiftUI
import Theme
import ToolService

/// Mount the same LauncherView used by LauncherPanelController, including the
/// clipboard branch. Each step owns its models and never presents a second window.
struct OnboardingLauncherPreview: View {
    @StateObject private var session: Session
    let selection: Int
    let query: String

    init(app: AppModel, step: OnboardingFlow.Step, selection: Int, query: String) {
        _session = StateObject(wrappedValue: Session(app: app, step: step))
        self.selection = selection
        self.query = query
    }

    var body: some View {
        LauncherView(model: session.model, presentation: session.presentation, clipboard: session.clipboard,
                     keepsExpanded: true, onSearchFieldCreated: Self.readOnly, onClipboardSearchFieldCreated: Self.readOnly)
            .onboardingPreviewWindow()
            .onChange(of: query) { _, value in session.search(value) }
            .onChange(of: selection) { _, index in
                if let clipboard = session.clipboard { clipboard.selection = index }
                else if session.model.results.indices.contains(index) { session.model.selection = index }
            }
    }

    private static func readOnly(_ field: NSTextField) {
        field.isEditable = false
        field.isSelectable = false
    }

    @MainActor private final class Session: ObservableObject {
        let model: LauncherModel
        let presentation = LauncherPresentationState()
        let clipboard: ClipboardController?

        init(app: AppModel, step: OnboardingFlow.Step) {
            model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false,
                                  clipboardTextProvider: { "" })
            presentation.isPresented = true
            presentation.hasExpanded = true
            presentation.isClipboard = step == .ready
            clipboard = step == .ready ? ClipboardController(app: app) : nil
            switch step {
            case .ready:
                // Supply complete records directly. Never start monitoring, refresh
                // from history, capture a paste target or read the pasteboard.
                let palette = ["#6C63FF", "#4B99FF", "#24C0A0", "#FFAB5B", "#FF7081", "#C369D3", "#373E54", "#DCE1EE"]
                clipboard?.items = palette.enumerated().map { index, text in
                    ClipboardItem(id: "tour-" + text, kind: .text, text: text, byteSize: text.utf8.count,
                                  sourceApp: "Asky", contentHash: text, createdAt: Date().addingTimeInterval(-60 * Double(index)))
                }
            case .permissions:
                model.filter = .windowManagement
                model.results = LauncherModel.preparedWindowCommands.map { item in
                    SearchResult(source: .keyword, target: TargetRef(kind: "window-command", identifier: item.command.id.rawValue),
                                 title: item.localizedTitle, subtitle: item.command.englishTitle, actions: [.open], score: 85)
                }
            case .welcome, .shortcut: search("")
            case .ai: break
            }
        }

        func search(_ value: String) {
            // Bypass the live query setter, which dispatches external providers.
            model.inputState.replaceRawQuery(value, keywords: model.app.keywords, bookmarksEnabled: false)
            model.selection = 0
            model.isShowingDefaultExpandedResults = value.isEmpty
            if value.isEmpty {
                let suggested = ["clipboard", "ai", "notepad", "windows", "files", "calculator",
                                 "systemSettings", "applications", "bookmark", "contacts"]
                model.results = suggested.compactMap { id in
                    guard let command = LauncherModel.preparedSearchCommands.first(where: { $0.id == id }) else { return nil }
                    return SearchResult(source: .keyword, target: TargetRef(kind: "search-command", identifier: id),
                                        title: command.localizedTitle, actions: [.open], score: 50)
                }
                model.defaultExpandedSectionOverrides = Dictionary(uniqueKeysWithValues:
                    model.results.prefix(LauncherModel.defaultExpandedSuggestedLimit).map {
                        ($0.id, L10n.text("常用推荐", table: .launcher))
                    })
            } else {
                model.results = model.matchSearchCommands(for: value, pinyinQuery: nil)
            }
        }
    }
}

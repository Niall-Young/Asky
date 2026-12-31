import Contracts
import LocalStore
import SwiftUI
import Theme
import ToolService

private enum BrowsingSelection: TransactionKey {
    static let defaultValue = false
}

/// A page owns its production model for the whole push/pop transition. The
/// outgoing view keeps its selection and never observes the incoming page's data.
struct OnboardingLauncherPreview: View {
    @StateObject private var session: Session
    @Namespace private var selection
    let visit: OnboardingVisit
    let frame: OnboardingFrame
    let playing: Bool

    init(app: AppModel, visit: OnboardingVisit, frame: OnboardingFrame, playing: Bool) {
        self.visit = visit
        _session = StateObject(wrappedValue: Session(app: app, step: visit.step, frame: frame))
        self.frame = frame
        self.playing = playing
    }

    var body: some View {
        LauncherView(model: session.model, presentation: session.presentation, clipboard: session.clipboard,
                     keepsExpanded: true, onSearchFieldCreated: Self.readOnly, onClipboardSearchFieldCreated: Self.readOnly)
            .environment(\.launcherSelectionMotion, .init(namespace: selection, listID: session.listID))
            .transaction { transaction in
                // The outer slide and subpage fade must never animate the list itself.
                if !transaction[BrowsingSelection.self] {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .onChange(of: frame) { previous, next in
                guard visit.isCurrent else { return }
                session.update(from: previous, to: next, playing: playing, restarting: visit.cursor == 0)
            }
    }

    private static var refresh: Transaction {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        return transaction
    }

    static func listTransaction(from previous: OnboardingFrame, to next: OnboardingFrame,
                                playing: Bool, restarting: Bool) -> Transaction {
        guard playing, !restarting, next.continuesList(from: previous) else { return refresh }
        let response = next.page == .windows ? 0.36 : 0.33
        var transaction = Transaction(animation: .spring(response: response, dampingFraction: 0.86))
        transaction[BrowsingSelection.self] = true
        return transaction
    }

    private static func readOnly(_ field: NSTextField) {
        field.isEditable = false
        field.isSelectable = false
    }

    @MainActor final class Session: ObservableObject {
        @Published private(set) var listID = 0
        let model: LauncherModel
        let presentation = LauncherPresentationState()
        let clipboard: ClipboardController?

        init(app: AppModel, step: OnboardingFlow.Step, frame: OnboardingFrame) {
            model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false,
                                  clipboardTextProvider: { "" })
            presentation.isPresented = true
            presentation.hasExpanded = true
            presentation.isClipboard = frame.page == .clipboard
            clipboard = presentation.isClipboard ? ClipboardController(app: app) : nil
            switch frame {
            case .clipboard:
                // No monitoring, history queries, paste targets or live pasteboard.
                let samples = [
                    L10n.text("欢迎使用 Asky", table: .onboarding) + "\n" +
                        L10n.text("任何操作，只需要快捷键，全部收录在启动台中", table: .onboarding),
                    "struct Workspace {\n    let name = \"Asky\"\n    let shortcut = \"⌥ Space\"\n}",
                    "Asky", "let tools = [\"Search\", \"Notes\", \"Clipboard\"]",
                    "⌘ C   ⌘ V", "Niall Young"
                ]
                clipboard?.items = samples.enumerated().map { index, text in
                    // The bundled app icon keeps the image preview offline.
                    let icon = index == 2 ? Bundle.main.url(forResource: "AskyNative", withExtension: "icns") : nil
                    return ClipboardItem(id: "tour-\(index)", kind: icon == nil ? .text : .image,
                                         text: icon == nil ? text : nil, ocrText: "", filePath: icon?.path,
                                         byteSize: icon == nil ? text.utf8.count : 0, sourceApp: "Asky",
                                         contentHash: text, createdAt: Date().addingTimeInterval(-60 * Double(index + 1)))
                }
            case .actions:
                // Use the catalog without probing hardware or executing an action.
                model.filter = .systemActions
                model.results = SystemActionCatalog.all.prefix(10).map { action in
                    SearchResult(source: .keyword, target: TargetRef(kind: "system-action", identifier: action.id.rawValue),
                                 title: L10n.text(action.titleKey, table: .systemActions),
                                 subtitle: model.systemActionRowStatus(for: action), actions: [.open], score: 100)
                }
            case .window:
                model.filter = .windowManagement
                model.results = LauncherModel.preparedWindowCommands.map { item in
                    SearchResult(source: .keyword, target: TargetRef(kind: "window-command", identifier: item.command.id.rawValue),
                                 title: item.localizedTitle, subtitle: item.command.englishTitle, actions: [.open], score: 85)
                }
            case .home:
                var suggested = ["clipboard", "ai", "notepad", "windows", "files", "calculator",
                                 "systemSettings", "applications", "bookmark", "contacts"]
                if step == .welcome { suggested.insert("systemActions", at: 1) }
                recommendations = suggested.compactMap { id in
                    guard let command = LauncherModel.preparedSearchCommands.first(where: { $0.id == id }) else { return nil }
                    return SearchResult(source: .keyword, target: TargetRef(kind: "search-command", identifier: id),
                                        title: command.localizedTitle, actions: [.open], score: 50)
                }
                model.defaultExpandedSectionOverrides = Dictionary(uniqueKeysWithValues:
                    recommendations.prefix(LauncherModel.defaultExpandedSuggestedLimit).map {
                        ($0.id, L10n.text("常用推荐", table: .launcher))
                    })
            case .chat: break
            }
            display(frame)
        }

        private var recommendations = [SearchResult]()

        func update(from previous: OnboardingFrame, to next: OnboardingFrame, playing: Bool, restarting: Bool) {
            let transaction = OnboardingLauncherPreview.listTransaction(from: previous, to: next,
                                                                        playing: playing, restarting: restarting)
            withTransaction(transaction) {
                display(next, browsing: transaction[BrowsingSelection.self])
            }
        }

        func display(_ frame: OnboardingFrame, browsing: Bool = false) {
            // A new result set has no geometric relationship to its predecessor.
            if !browsing { listID += 1 }
            switch frame {
            case .home(let index, let query):
                if model.query != query || model.results.isEmpty { search(query) }
                model.selection = min(index, max(0, model.results.count - 1))
            case .window(let id):
                model.selection = model.results.firstIndex { $0.target.identifier == id.rawValue } ?? 0
            case .clipboard(let index): clipboard?.selection = index
            case .actions(let index): model.selection = index
            case .chat: break
            }
        }

        private func search(_ value: String) {
            // Bypass the query setter and its external providers. Use the production
            // command matcher and calculator, keeping results visible between operands.
            model.inputState.replaceRawQuery(value, keywords: model.app.keywords, bookmarksEnabled: false)
            model.isShowingDefaultExpandedResults = value.isEmpty
            let router = model.router
            let route = router.route(value, includeTimeZone: false)
            if case .calculation = route {
                model.cachedRoute = route
                model.results = router.directResults(for: route)
            } else {
                model.cachedRoute = .empty
                let matches = value.isEmpty ? [] : model.matchSearchCommands(for: value, pinyinQuery: nil)
                model.results = matches.isEmpty ? recommendations : matches
            }
        }
    }
}

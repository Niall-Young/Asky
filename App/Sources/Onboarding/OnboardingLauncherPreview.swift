import Contracts
import LocalStore
import SwiftUI
import Theme
import ToolService

/// A page owns its production model for the whole push/pop transition. The
/// outgoing view keeps its selection and never observes the incoming page's data.
struct OnboardingLauncherPreview: View {
    @StateObject private var session: Session
    @Namespace private var selection
    let frame: OnboardingFrame
    let playing: Bool

    init(app: AppModel, step: OnboardingFlow.Step, frame: OnboardingFrame, playing: Bool) {
        _session = StateObject(wrappedValue: Session(app: app, step: step, frame: frame))
        self.frame = frame
        self.playing = playing
    }

    var body: some View {
        LauncherView(model: session.model, presentation: session.presentation, clipboard: session.clipboard,
                     keepsExpanded: true, onSearchFieldCreated: Self.readOnly, onClipboardSearchFieldCreated: Self.readOnly)
            .environment(\.launcherSelectionMotion, selection)
            .onChange(of: frame) { _, next in
                withAnimation(playing ? next.animation : nil) { session.display(next) }
            }
    }

    private static func readOnly(_ field: NSTextField) {
        field.isEditable = false
        field.isSelectable = false
    }

    @MainActor final class Session: ObservableObject {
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
                    L10n.text("产品原型评审", table: .onboarding),
                    L10n.text("整理同步会反馈，更新原型并发给参会人", table: .onboarding),
                    L10n.text("检查演示链接和访问权限，预演关键流程", table: .onboarding),
                    L10n.text("设计同步会", table: .onboarding),
                    L10n.text("看看周五的日程，帮我安排评审前的准备工作", table: .onboarding),
                    L10n.text("官方使用文档", table: .onboarding)
                ]
                clipboard?.items = samples.enumerated().map { index, text in
                    ClipboardItem(id: "tour-\(index)", kind: .text, text: text, byteSize: text.utf8.count,
                                  sourceApp: "Asky", contentHash: text, createdAt: Date().addingTimeInterval(-60 * Double(index + 1)))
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
                if step == .welcome { suggested.insert("windowManagement", at: 2) }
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

        func display(_ frame: OnboardingFrame) {
            switch frame {
            case .home(let index, let query):
                if model.query != query || model.results.isEmpty { search(query) }
                model.selection = min(index, max(0, model.results.count - 1))
            case .window(let id):
                model.selection = model.results.firstIndex { $0.target.identifier == id.rawValue } ?? 0
            case .clipboard(let index): clipboard?.selection = index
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

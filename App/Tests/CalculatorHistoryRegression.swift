import AppKit
import Contracts
import DirectActions
import SwiftUI
import ToolService

@main @MainActor
private enum CalculatorHistoryRegression {
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "CalculatorHistory", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    NSApp.appearance = NSAppearance(named: appearance)
                    try await check(appearance)
                }
                print("Calculator history regression passed in light and dark appearances")
                exit(0)
            } catch {
                fputs("Calculator history regression failed: \(error)\n", stderr)
                exit(1)
            }
        }
        NSApp.run()
    }

    static func check(_ appearance: NSAppearance.Name) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-calculator-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        var copied: String?
        let model = LauncherModel(app: app, searchProviders: [], resultCopier: { text in
            copied = text
            return true
        })
        func waitForHistory() async throws {
            // A settings write during the load can invalidate its revision.
            for _ in 0..<4 where model.calculatorHistoryTask != nil { await model.calculatorHistoryTask?.value }
            try require(model.calculatorHistoryTask == nil, "history snapshot did not settle")
        }
        model.query = "128 * 0.85"
        try require(ToolService.calculatorHistory(in: app.store).isEmpty, "typing must not save intermediate expressions")
        model.submit(.executeSelection)
        try require(ToolService.calculatorHistory(in: app.store).first?.result == "108.8", "confirming copy must save the calculation")
        model.query = "2 + 3"
        model.submit(.executeSelection)
        model.query = "计算历史"
        try require(model.results.first?.target.identifier == "calculatorHistory", "legacy history name")
        model.query = "calc"
        try require(model.results.first?.target.identifier == "calculatorHistory", "calc must expose entry")
        model.submit(.executeSelection)
        try await waitForHistory()
        try require(model.filter == .calculatorHistory && model.results.count == 2, "entry must show recent history")
        try require(model.results.first?.title == "2 + 3 = 5", "history must show expression and result newest first")
        let historyActions = model.secondaryActions
        guard historyActions.count == 3, case .continueCalculation = historyActions[0].kind,
              case .askAIScoped = historyActions[1].kind, case .deleteCalculation = historyActions[2].kind else {
            throw NSError(domain: "CalculatorHistory", code: 3, userInfo: [NSLocalizedDescriptionKey: "Missing history actions"])
        }
        try require(historyActions[2].isNegative, "delete must use negative action styling")
        model.submit(.executeSelection)
        try require(copied == "5", "primary action must copy result")
        try require(ToolService.calculatorHistory(in: app.store).count == 2, "copying history must not add records")
        model.performLauncherAction(model.secondaryActions[0])
        try require(model.filter == .all && model.inputText == "2 + 3", "continue must return the original expression to root input")
        model.inputText += " * 2"
        try require(model.calculation?.result == "8", "continued expression must retain its operators and arithmetic precedence")
        model.query = "calc "
        model.inputText = "108.8"
        try require(model.calculatorHistoryTask == nil, "warm history search must stay synchronous and cache-only")
        try require(model.results.count == 1, "history must be searchable")
        model.inputText = ""
        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        presentation.hasExpanded = true
        let panel = LauncherPanel()
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
        let view = NSHostingView(rootView: LauncherView(model: model, presentation: presentation)
            .background(Color(nsColor: .windowBackgroundColor)))
        panel.contentView = view
        view.layoutSubtreeIfNeeded()
        _ = model.toggleActionsMenu()
        try await Task.sleep(for: .milliseconds(150))
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: "build/calculator-history-\(appearance.rawValue).png"))
        try require(!panel.isVisible && !NSApp.isActive, "regression must stay offscreen")
        model.performLauncherAction(historyActions[2])
        try await waitForHistory()
        try require(model.results.count == 1 && !model.isActionsMenuPresented, "delete must refresh and close menu")
        model.performLauncherAction(historyActions[2])
        try await waitForHistory()
        try require(model.results.isEmpty && model.emptySearchTitle != nil, "last deletion must display empty state")
        try require(model.backspaceOnEmptyInput() && !model.hasScope, "empty backspace must leave history")
        let old = Data(#"{"commandKeywords":{"calculatorHistory":"math","files":"fx","tabs":"currency"}}"#.utf8)
        let migrated = try JSONDecoder().decode(SettingsPreferences.self, from: old)
        try require(migrated.commandKeywords == ["calculatorHistory": "math", "files": "fx", "tabs": "currency"],
                    "decoding must preserve shared triggers without inventing new overrides")
        var rates = Dictionary(uniqueKeysWithValues: CurrencyPresentation.allCodes.map { ($0, 1.0) })
        rates["CNY"] = 7
        let snapshot = ExchangeRates(date: "2026-10-08", perEUR: rates, fetchedAt: Date())
        try JSONEncoder().encode(snapshot).write(to: root.appending(path: "ecb-rates.json"))
        _ = await app.exchange.cachedRates()
        app.preferences.defaultCurrencyCode = "CNY"
        for (panel, trigger) in zip(PanelCommand.calculations, ["math", "unit", "fx", "calc"]) {
            model.reset()
            model.query = trigger.uppercased()
            try require(model.results.first?.target.identifier == panel.id, "missing entry for \(trigger)")
            model.submit(.executeSelection)
            try require(model.filter == panel.filter && model.inputText.isEmpty, "Return must enter \(trigger)")
            try require(model.backspaceOnEmptyInput(), "Backspace must exit \(trigger)")
            let custom = "custom" + trigger
            _ = try app.commandCoordinator.saveLauncherKeyword(custom, for: panel.id).get()
            model.query = custom + " test"
            try await waitForHistory()
            try require(model.filter == panel.filter && model.results.map(\.target.kind) == ["scoped-ask-ai"],
                        "Only the scoped AI fallback may appear for unmatched input")
            model.reset()
            app.preferences.disabledSearchCommands.insert(panel.id)
            model.query = custom + " "
            try require(!model.hasScope, "disabled command must not enter a panel")
            app.preferences.disabledSearchCommands.remove(panel.id)
            _ = try app.commandCoordinator.resetLauncherKeyword(for: panel.id).get()
            model.enterLauncherFilter(panel.filter, directly: true)
            try require(model.filter == panel.filter && model.isDirectFilterSession, "direct hotkey session")
        }
        model.reset()
        model.query = "math 3*4"
        try require(model.hasAnswerCard && model.results.count == 1 && model.calculation?.result == "12", "math scope")
        model.inputText = "2 km to m"
        try require(model.results.map(\.target.kind) == ["scoped-ask-ai"] && !model.hasAnswerCard,
                    "math scope must reject conversions")
        model.reset()
        model.query = "unit 2 km to m"
        try require(model.answerCardLabel == "2 km = 2000 m" && model.results.count == 1, "unit scope")
        let failedCopy = LauncherModel(app: app, searchProviders: [], resultCopier: { _ in false })
        failedCopy.query = "unit 2 km to m"
        failedCopy.submit(.executeSelection)
        try require(ToolService.calculatorHistory(in: app.store).isEmpty, "a failed copy must not save")
        model.submit(.executeSelection)
        try require(copied == "2000", "primary copy keeps the plain numeric value")
        model.reset()
        model.query = "fx 10 USD"
        try require(model.answerCardLabel == "10 USD = 70.00 CNY" && model.results.count == 1, "currency scope")
        try require(ToolService.calculatorHistory(in: app.store).count == 1, "preview must not save")
        model.performLauncherAction(model.secondaryActions[1])
        try require(copied == "10 USD = 70.00 CNY", "copy full conversion")
        model.reset()
        model.query = "2 km to m"
        model.submit(.executeSelection)
        model.query = "calc "
        try await waitForHistory()
        try require(model.results.map(\.title) == ["2 km = 2000 m", "10 USD = 70.00 CNY"], "deduplicate and preserve units")
        try require(model.usesSplitResultLayout, "preserve the split history preview")
        model.selection = 1
        try require(model.selectedSplitResult.flatMap { model.calculatorHistoryRecord(for: $0) }?.launcherCategory == .currency,
                    "currency snapshots must not be labeled as unit conversions")
        model.inputText = "CNY"
        try require(model.results.count == 1, "search by implicit target currency")
        model.submit(.executeSelection)
        try require(copied == "70.00" && ToolService.calculatorHistory(in: app.store).count == 2, "history copy must not save")
        model.performLauncherAction(model.secondaryActions[0])
        try require(model.filter == .all && model.answerCardLabel == "10 USD = 70.00 CNY", "replay currency query")
        model.reset()
        ToolService.saveCalculatorHistory(expression: "2+2", result: "4", in: app.store)
        for (scope, title) in [("math", "2+2 = 4"), ("unit", "2 km = 2000 m"), ("fx", "10 USD = 70.00 CNY")] {
            model.reset()
            model.query = scope + " "
            try await waitForHistory()
            try require(!model.usesSplitResultLayout && model.results.map(\.title) == [title], "filtered history for \(scope)")
            model.inputText = "partial"
            try require(model.results.map(\.target.kind) == ["scoped-ask-ai"], "no stale calculation")
            model.inputText = ""
            try require(model.results.first?.title == title, "clearing restores history")
            model.submit(.executeSelection)
            try require(ToolService.calculatorHistory(in: app.store).count == 3, "history copy must not save again")
        }
        model.reset()
        app.preferences.commandKeywords["calculatorHistory"] = "history"
        model.query = "history "
        try await waitForHistory()
        try require(model.filter == .calculatorHistory, "custom trigger must work")
        try await checkRetention(app, model, appearance)
        model.reset()
        try require(!model.hasScope && model.results.isEmpty, "hide/reset must clear history scope")
    }

    static func checkRetention(_ app: AppModel, _ model: LauncherModel, _ appearance: NSAppearance.Name) async throws {
        try require(app.settings.calculatorHistoryRetention == .unlimited, "default must retain the newest 200 regardless of age")
        let oldRecord = CalculatorHistoryRecord(id: "old", expression: "4+5", result: "9", createdAt: Date().addingTimeInterval(-2 * 86400))
        let recent = ToolService.calculatorHistory(in: app.store)
        app.store.setCodableSetting("launcher.calculatorHistory", recent + [oldRecord])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 670, height: 740),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let settings = NSHostingView(rootView: CalculatorSettingsView(app: app))
        window.contentView = settings
        settings.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        let titles = ["1 天", "7 天", "30 天", "90 天", "不限时间"].map { L10n.text($0) }
        func findRetention(in view: NSView) -> SettingsChoiceAnchorView? {
            if let choice = view as? SettingsChoiceAnchorView, choice.itemTitles == titles { return choice }
            for subview in view.subviews {
                if let choice = findRetention(in: subview) { return choice }
            }
            return nil
        }
        guard let choice = findRetention(in: settings), choice.selectedIndex == 4 else {
            throw NSError(domain: "CalculatorHistory", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing retention choice"])
        }
        if let bitmap = settings.bitmapImageRepForCachingDisplay(in: settings.bounds) {
            settings.cacheDisplay(in: settings.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: "build/calculator-settings-\(appearance.rawValue).png"))
        }
        choice.selectItem(at: 0)
        try require(!window.isVisible && !NSApp.isActive, "settings regression must stay offscreen")
        try require(ToolService.calculatorHistory(in: app.store).map(\.id) == recent.map(\.id), "shortening retention must clean immediately")
        try require(app.settings.clipboardRetention == .threeDays && app.settings.conversationRetention == .thirtyDays,
                    "calculator retention must not change clipboard or chat retention")
        app.store.setCodableSetting("launcher.calculatorHistory", recent + [oldRecord])
        app.settings.calculatorHistoryRetention = .sevenDays
        try require(ToolService.calculatorHistoryRecord(id: "old", in: app.store) == nil, "extending retention must not restore expired records")
        try app.clearCalculatorHistory()
        try await Task.sleep(for: .milliseconds(150))
        try require(model.results.isEmpty && ToolService.calculatorHistory(in: app.store).isEmpty, "clear must refresh the open panel")
        try require(app.settings.calculatorHistoryRetention == .sevenDays, "clear must keep the selected retention")
    }
}

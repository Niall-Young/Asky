import AppKit
import DirectActions
import LocalStore
import SwiftUI

/// Exercises the actual launcher in both appearances using a deterministic dated rate cache.
@main
@MainActor
enum LauncherCalculationRegression {
    static let offscreen = CommandLine.arguments.contains("--offscreen")

    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(offscreen ? .prohibited : .accessory)
        Task { @MainActor in
            do {
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    application.appearance = NSAppearance(named: appearance)
                    try await check(appearance.rawValue)
                }
                print("Launcher calculation/currency native regression passed")
                exit(0)
            } catch {
                print("FAILED: \(error.localizedDescription)")
                exit(1)
            }
        }
        application.run()
    }

    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "CalculatorRegression", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func check(_ appearance: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Asky-calculation-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        // Keep the test cache complete so the service never schedules a network refresh.
        var rates = Dictionary(uniqueKeysWithValues: CurrencyPresentation.allCodes.map { ($0, 1.0) })
        rates["USD"] = 1
        rates["CNY"] = 7
        rates["JPY"] = 150
        let snapshot = ExchangeRates(date: "2026-10-08", perEUR: rates, fetchedAt: Date())
        try JSONEncoder().encode(snapshot).write(to: root.appendingPathComponent("ecb-rates.json"))
        var openedURL: URL?
        let model = LauncherModel(app: app, searchProviders: [], urlOpener: { openedURL = $0; return true })
        let panel: LauncherPanel
        let controller: LauncherController?
        if offscreen {
            controller = nil
            let presentation = LauncherPresentationState()
            presentation.isPresented = true
            presentation.hasExpanded = true
            panel = LauncherPanel()
            panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
            // AppKit supplies the glass behind the live launcher. Use an opaque surface
            // here so an offscreen PNG also shows translucent fills and selection.
            let view = LauncherView(model: model, presentation: presentation)
                .background(Color(nsColor: .windowBackgroundColor),
                            in: RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius, style: .circular))
            panel.contentView = NSHostingView(rootView: view)
            panel.contentView?.layoutSubtreeIfNeeded()
        } else {
            let launcher = LauncherController(model: model)
            controller = launcher
            launcher.show()
            guard let visible = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel else {
                throw NSError(domain: "CalculatorRegression", code: 2)
            }
            panel = visible
            panel.onBlur = {}
        }
        defer { controller?.hide() }
        try await Task.sleep(for: .milliseconds(100))
        guard let field = findField(panel.contentView!), offscreen || field.currentEditor() is NSTextView else {
            throw NSError(domain: "CalculatorRegression", code: 3)
        }
        func setQuery(_ value: String) {
            // Keep the active field editor in sync so a later edit callback cannot
            // replace the model query with text left over from the previous case.
            field.stringValue = value
            if let editor = field.currentEditor() as? NSTextView { editor.string = value }
            model.query = value
        }
        func waitForCurrency(_ value: String, expectSynchronous: Bool = false) async throws {
            setQuery(value)
            if expectSynchronous {
                try require(!model.isSearching, "warm cached currency must resolve synchronously without flicker: \(value)")
                try require(model.status == nil, "warm cached currency must not show a loading hint")
                try require(model.results.first?.source == .currency, "warm cached currency must populate immediately: \(value)")
                return
            }
            if model.isSearching {
                try require(model.status == nil, "cached currency must not flash a loading hint")
                try require(model.results.isEmpty, "currency loading must not publish an AI-only fallback")
                var submittedAI = false
                model.onAskAI = { _ in submittedAI = true }
                model.submit(.executeSelection)
                try require(!submittedAI, "Return during currency loading must not submit AI")
                for _ in 0..<100 {
                    if !model.isSearching { break }
                    try require(!model.results.contains { $0.source == .askAI }, "AI must stay deferred throughout currency loading")
                    try await Task.sleep(for: .milliseconds(25))
                }
            }
            try require(!model.isSearching, "currency loading must finish")
            try require(model.status == nil, "cached currency must finish without a loading hint")
            try require(model.results.first?.source == .currency, "currency result must precede AI after loading: requested=\(value), actual=\(model.query), sources=\(model.results.map { $0.source })")
        }
        func checkCommands() throws {
            try require(model.hasAnswerCard && model.selection == 0, "answer card is initially selected")
            let label = model.answerCardLabel
            try require(!label.isEmpty && label == model.selectedCalculationAnswer?.expression, "card describes both values")
            model.move(1)
            try require(model.selectedActionResult?.primaryAction == .askAI(prompt: model.query), "AI uses the full input")
            try require(model.selectedCalculationAnswer == nil && model.answerCardLabel == label, "commands have independent actions")
            model.move(1)
            let google = KeywordCommand.builtIn.first { $0.keyword == "go" }!
            try require(model.selectedActionResult?.primaryAction == .openURL(google.url(for: model.query)!), "search uses the full input")
            try require(model.results.dropFirst(2).allSatisfy { $0.source == .keyword }, "only website commands follow AI")
            model.move(-2)
            try require(model.selectedCalculationAnswer?.expression == label, "keyboard returns to the answer card")
        }
        let currencyOnly = CommandLine.arguments.contains("--currency-only")
        if currencyOnly {
            panel.makeFirstResponder(nil)
            panel.resignKey()
        } else {
        setQuery("1+1")
        try await Task.sleep(for: .milliseconds(250))
        try require(model.calculationCompletion == "= 2", "calculator completion")
        try require(model.results.first?.primaryAction == .copy("2"), "Return copies the computed value")
        try require(model.selectedCalculationAnswer == LauncherModel.CalculationAnswer(answer: "2", expression: "1+1 = 2"), "calculator answer actions")
        try require(model.secondaryActions.map(\.title) == ["将答案放入搜索栏", "拷贝计算"], "calculator more actions")
        try checkCommands()
        field.updateCompletion()
        try require(field.stringValue == "1+1", "ghost must not enter query")
        try require(field.subviews.contains { ($0 as? NSTextField)?.stringValue == "= 2" && !$0.isHidden }, "ghost must be visible")
        try capture(panel, "calculator-\(appearance)")
        if let editor = field.currentEditor() as? NSTextView {
            editor.setSelectedRange(NSRange(location: 1, length: 0))
            field.updateCompletion()
            try require(!field.subviews.contains { ($0 as? NSTextField)?.stringValue == "= 2" && !$0.isHidden }, "mid-text caret hides suffix")
            editor.setSelectedRange(NSRange(location: 3, length: 0))
        }
        for expression in ["(12-1)*3", "(12–1)*3", "(12−1)×3", "（１２－１）＊３"] {
            setQuery(expression)
            try await Task.sleep(for: .milliseconds(250))
            try require(model.calculation?.expression == expression, "original formula remains visible")
            try require(model.calculation?.result == "33", "parenthesized formula: \(expression)")
            try require(model.calculationCompletion == "= 33", "parenthesized completion")
            try require(model.results.first?.primaryAction == .copy("33"), "parenthesized copy action")
        }
        try capture(panel, "calculator-parentheses-\(appearance)")
        for (expression, expected) in [("【 (12-12) +1】*12", "12"), ("{[2+3]*(4-1)}", "15"),
                                       ("2(3+4)", "14"), ("-2^2", "-4"), ("100*20%", "20"),
                                       ("√9+sqrt(16)", "7")] {
            setQuery(expression)
            try await Task.sleep(for: .milliseconds(250))
            try require(model.calculation?.expression == expression, "grouped formula preserved")
            try require(model.calculation?.result == expected, "basic arithmetic: \(expression)")
            try require(model.calculationCompletion == "= \(expected)", "basic arithmetic completion")
            try require(model.results.first?.primaryAction == .copy(expected), "basic arithmetic copy action")
        }
        setQuery("【 (12-12) +1】*12")
        try await Task.sleep(for: .milliseconds(250))
        try capture(panel, "calculator-square-brackets-\(appearance)")
        let formula = "12+1-(12/2)*12+22222222222"
        setQuery(formula)
        try await Task.sleep(for: .milliseconds(150))
        let preview = AnswerPairView.formattedExpression(formula, in: appearance == NSAppearance.Name.aqua.rawValue ? .light : .dark)
        try require(String(preview.characters) == "12+1−(12÷2)×12+22222222222", "preview uses mathematical operators")
        try require(model.answerCardLabel == "\(formula) = 22222222163", "copy and accessibility preserve the original expression")
        try checkCommands()
        try capture(panel, "calculator-expression-\(appearance)")
        model.move(1)
        try await Task.sleep(for: .milliseconds(100))
        try capture(panel, "calculator-command-\(appearance)")
        if offscreen {
            var prompt: String?
            model.onAskAI = { prompt = $0 }
            model.submit(.executeSelection)
            try require(prompt == formula, "Return on Ask AI passes the original formula")
            model.move(1)
            model.submit(.executeSelection)
            let google = KeywordCommand.builtIn.first { $0.keyword == "go" }!
            try require(openedURL == google.url(for: formula), "Return on search passes the original formula")
        }
        let longExpression = Array(repeating: "123456789", count: 24).joined(separator: "+")
        setQuery(longExpression)
        try await Task.sleep(for: .milliseconds(250))
        try checkCommands()
        try require(model.calculation?.expression == longExpression, "long expression remains complete")
        try require(model.calculation?.result == "2962962936", "long expression result")
        try capture(panel, "calculator-long-\(appearance)")
        setQuery("123456789012345 * 123456789012345")
        try await Task.sleep(for: .milliseconds(250))
        try capture(panel, "calculator-large-\(appearance)")
        setQuery("1+")
        try require(model.calculationCompletion == nil, "incomplete expression clears ghost")
        try require(model.calculation == nil && !model.hasAnswerCard, "incomplete expression clears card")
        }
        for (query, expected) in [("1 kg 斤", 2.0), ("1km in cm", 100000.0), ("32 F C", 0.0), ("1 l ml", 1000.0)] {
            setQuery(query)
            try await Task.sleep(for: .milliseconds(250))
            try require(model.unitConversion.map { abs($0.value - expected) < 0.000001 } == true, "unit card value: \(query)")
            try require(model.primaryLauncherAction?.title == "复制结果", "unit Return copies the value")
            try require(model.secondaryActions.map(\.title) == ["将答案放入搜索栏", "拷贝计算"], "unit more actions")
            try require(model.selectedCalculationAnswer?.expression == model.unitConversion?.display, "unit copy calculation")
            try checkCommands()
            try capture(panel, "unit-\(expected)-\(appearance)")
        }
        setQuery("1 kg unknown")
        try require(model.unitConversion == nil, "invalid unit clears card")
        try await waitForCurrency("1美元")
        let rows = model.results.filter { $0.source == .currency }
        try require(rows.count == 1, "only default currency is shown")
        try require(rows.first?.target.identifier == "CNY", "CNY first")
        try require(rows.allSatisfy { if case .copy = $0.primaryAction { true } else { false } }, "currencies copy their value")
        guard case .converted(let converted, _, _, _, let pair) = model.currencyConversion else {
            throw NSError(domain: "CalculatorRegression", code: 4)
        }
        try require(pair.from == "USD" && pair.to == "CNY" && pair.amount == 1 && converted == 7,
                    "card shows the input amount and yuan conversion")
        try checkCommands()
        try await Task.sleep(for: .milliseconds(200))
        try capture(panel, "currency-\(appearance)")
        try require(model.selectedCalculationAnswer == LauncherModel.CalculationAnswer(answer: "7.00 CNY", expression: "1 USD = 7.00 CNY"),
                    "currency answer actions: \(String(describing: model.selectedCalculationAnswer)) sel=\(model.selection)")
        try require(model.secondaryActions.map(\.title) == ["将答案放入搜索栏", "拷贝计算"], "currency more actions")
        model.move(1)
        try require(model.selectedActionResult?.source == .askAI, "command selected below currency")
        try await Task.sleep(for: .milliseconds(100))
        try capture(panel, "currency-selected-\(appearance)")
        model.move(-1)
        model.performLauncherAction(model.secondaryActions[0])
        try require(model.query == "7.00 CNY", "⌘↵ puts the answer in the search bar: \(model.query)")
        setQuery("1美元")
        setQuery("Safari")
        try await Task.sleep(for: .milliseconds(400))
        try require(!model.results.contains { $0.source == .currency }, "cancelled FX cannot overwrite new query")
        try await waitForCurrency("100人民币", expectSynchronous: true)
        try require(model.results.first?.target.identifier == "USD", "CNY converts outward")
        try await waitForCurrency("100 USD CNY", expectSynchronous: true)
        try require(model.results.filter { $0.source == .currency }.count == 1, "explicit pairs show only requested currency")
        try checkCommands()
        try await waitForCurrency("1000 USD CNY", expectSynchronous: true)
        try require(model.selectedCalculationAnswer?.expression == "1000 USD = 7000.00 CNY", "warm amount updates immediately")
        try await waitForCurrency("1美元 in 人民币", expectSynchronous: true)
        try checkCommands()
        try await Task.sleep(for: .milliseconds(100))
        try capture(panel, "currency-explicit-\(appearance)")

        // Configurable default currency
        app.preferences.defaultCurrencyCode = "JPY"
        try await waitForCurrency("1美元")
        guard case .converted(_, _, _, _, let customPair) = model.currencyConversion else {
            throw NSError(domain: "CalculatorRegression", code: 5)
        }
        try require(customPair.to == "JPY", "custom default currency should appear in top card")
        try await waitForCurrency("1美元 in 人民币", expectSynchronous: true)
        try require(model.results.first?.target.identifier == "CNY", "in overrides custom currency")
        app.preferences.defaultCurrencyCode = CurrencyPresentation.defaultCode

        // Number grouping separator: legacy decode default, live toggle, copy/fill, and persistence
        let legacyDecoded = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
        try require(legacyDecoded.useNumberGroupingSeparator == false, "legacy preferences must default grouping separator to false")
        try require(app.preferences.useNumberGroupingSeparator == false, "fresh preferences must default grouping separator to false")

        setQuery("1234567 + 1")
        try await Task.sleep(for: .milliseconds(150))
        try require(model.calculation?.result == "1234568", "ungrouped calculation result")
        try require(model.calculationCompletion == "= 1234568", "ungrouped calculation completion")
        try require(model.results.first?.primaryAction == .copy("1234568"), "ungrouped calculation copy")

        app.preferences.useNumberGroupingSeparator = true
        try await Task.sleep(for: .milliseconds(150))
        try require(model.calculation?.result == "1,234,568", "grouped calculation result after live toggle")
        try require(model.calculationCompletion == "= 1,234,568", "grouped calculation completion after live toggle")
        try require(model.results.first?.primaryAction == .copy("1,234,568"), "grouped calculation copy after live toggle")
        try require(model.selectedCalculationAnswer == LauncherModel.CalculationAnswer(answer: "1,234,568", expression: "1234567 + 1 = 1,234,568"),
                    "grouped calculation answer actions")
        model.performLauncherAction(model.secondaryActions[0])
        try require(model.query == "1,234,568", "⌘↵ puts grouped answer in search bar")
        setQuery(model.query + " + 2")
        try await Task.sleep(for: .milliseconds(150))
        try require(model.calculation?.result == "1,234,570", "grouped answer remains calculable after ⌘↵")

        setQuery("1000 km in m")
        try await Task.sleep(for: .milliseconds(150))
        try require(model.results.first?.primaryAction == .copy("1,000,000"), "grouped unit copy")
        try require(model.selectedCalculationAnswer == LauncherModel.CalculationAnswer(answer: "1,000,000 m", expression: "1,000 km = 1,000,000 m"),
                    "grouped unit answer actions")

        try await waitForCurrency("10000 USD CNY")
        guard case .converted(let explicitGrouped, _, _, _, _) = model.currencyConversion else {
            throw NSError(domain: "CalculatorRegression", code: 6)
        }
        let expectedGroupedCurrency = Calculator.format(explicitGrouped, fractionDigits: 2, groupingSeparator: true)
        let expectedUngroupedCurrency = Calculator.format(explicitGrouped, fractionDigits: 2, groupingSeparator: false)
        try require(expectedGroupedCurrency.contains(",") && !expectedUngroupedCurrency.contains(","),
                    "10000 USD CNY must produce a >=1000 amount for grouping test: \(expectedGroupedCurrency)")
        try require(model.results.first?.primaryAction == .copy(expectedGroupedCurrency), "grouped explicit currency copy")
        try require(model.selectedCalculationAnswer == LauncherModel.CalculationAnswer(
            answer: "\(expectedGroupedCurrency) CNY",
            expression: "10,000 USD = \(expectedGroupedCurrency) CNY"
        ), "grouped explicit currency answer actions")

        try await waitForCurrency("10000美元")
        guard case .converted(let defaultCurrencyValue, _, _, _, _) = model.currencyConversion else {
            throw NSError(domain: "CalculatorRegression", code: 7)
        }
        let expectedDefaultGrouped = Calculator.format(defaultCurrencyValue, fractionDigits: 2, groupingSeparator: true)
        let expectedDefaultUngrouped = Calculator.format(defaultCurrencyValue, fractionDigits: 2, groupingSeparator: false)
        try require(model.results.first?.primaryAction == .copy(expectedDefaultGrouped), "grouped default currency copy")
        try require(model.results.first?.title.contains(expectedDefaultGrouped) == true, "grouped default currency title")

        let persisted = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(app.preferences))
        try require(persisted.useNumberGroupingSeparator == true, "enabled grouping separator must persist")

        app.preferences.useNumberGroupingSeparator = false
        try await Task.sleep(for: .milliseconds(150))
        try require(model.results.first?.primaryAction == .copy(expectedDefaultUngrouped), "disabling grouping live-refreshes currency card copy")
        try require(model.results.first?.title.contains(expectedDefaultUngrouped) == true, "disabling grouping live-refreshes currency card title")
        try require(model.results.first?.title.contains(",") == false, "disabled currency card must omit commas")

        try await waitForCurrency("10000 USD CNY")
        try require(model.results.first?.primaryAction == .copy(expectedUngroupedCurrency), "disabled explicit currency copy")
        try require(model.selectedCalculationAnswer == LauncherModel.CalculationAnswer(
            answer: "\(expectedUngroupedCurrency) CNY",
            expression: "10000 USD = \(expectedUngroupedCurrency) CNY"
        ), "disabled explicit currency answer actions")

        // Timezone conversion (default Beijing Time + configurable target)
        setQuery("UTC 8")
        try await Task.sleep(for: .milliseconds(150))
        try require(model.timeZoneConversion?.source.formattedTime == "08:00", "UTC 8 source time")
        try require(model.timeZoneConversion?.target.identifier == "Asia/Shanghai", "UTC 8 defaults to Beijing Time")
        try require(model.timeZoneConversion?.target.formattedTime == "16:00", "UTC 8 converts to 16:00 Beijing Time")
        let tzRows = model.results.filter { $0.source == .timeZone }
        try require(tzRows.count == 1 && tzRows.first?.primaryAction == .copy("16:00"), "only preferred timezone is shown")
        try checkCommands()
        try require(tzRows.allSatisfy { !$0.title.contains("·") }, "timezone rows must not use middot separators")
        try require(rows.allSatisfy { !$0.title.contains("·") }, "currency rows must not use middot separators")
        try capture(panel, "timezone-\(appearance)")

        setQuery("太平洋时间 16:00")
        try await Task.sleep(for: .milliseconds(200))
        try require(model.timeZoneConversion?.source.identifier == "America/Los_Angeles", "Pacific time source")
        try require(model.timeZoneConversion?.target.identifier == "Asia/Shanghai", "Pacific time defaults to Beijing")
        try require(model.timeZoneConversion?.target.dayOffset == 1, "Pacific 16:00 is next day in Beijing")
        try capture(panel, "timezone-pacific-\(appearance)")

        app.preferences.defaultTimeZoneIdentifier = "Asia/Tokyo"
        setQuery("UTC 8")
        try await Task.sleep(for: .milliseconds(150))
        try require(model.timeZoneConversion?.target.identifier == "Asia/Tokyo", "custom default timezone respected")
        try require(model.timeZoneConversion?.target.formattedTime == "17:00", "UTC 8 converts to 17:00 Tokyo Time")
        app.preferences.defaultTimeZoneIdentifier = TimeZonePresentation.defaultIdentifier

        setQuery("UTC 8 to Tokyo")
        try await Task.sleep(for: .milliseconds(150))
        try require(model.results.filter { $0.source == .timeZone }.count == 1, "explicit timezone pair shows only requested zone")
        try require(model.timeZoneConversion?.target.identifier == "Asia/Tokyo", "explicit timezone pair")
        try checkCommands()
        try capture(panel, "timezone-explicit-\(appearance)")
        setQuery("UTC 8 in Tokyo")
        try require(model.timeZoneConversion?.target.identifier == "Asia/Tokyo", "in overrides default timezone")
        try checkCommands()
        setQuery("东京, 纽约, 南非")
        try require(!model.hasAnswerCard && model.timeZoneConversions.count == 2, "explicit multi-city comparison")
        app.preferences.disabledBuiltInCommands.insert("go")
        setQuery("12+1")
        try require(model.results.first?.primaryAction == .copy("13"), "command preferences keep the calculator first")
        try require(!model.results.contains { model.keyword(for: $0) == "go" }, "calculator omits disabled commands")
        setQuery("UTC 8")
        try require(!model.results.contains { model.keyword(for: $0) == "go" }, "disabled commands are omitted")
        if offscreen { try require(!panel.isVisible && !NSApp.isActive, "regression stayed offscreen") }
        print("\(appearance): conversion cards, query commands, keyboard navigation, loading and defaults passed")
    }

    static func findField(_ view: NSView) -> CompletionTextField? {
        if let field = view as? CompletionTextField { return field }
        return view.subviews.lazy.compactMap(findField).first
    }

    static func capture(_ panel: NSPanel, _ name: String) throws {
        guard let view = panel.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw NSError(domain: "CalculatorRegression", code: 8)
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "CalculatorRegression", code: 9)
        }
        try data.write(to: URL(filePath: "build/\(name).png"))
    }
}

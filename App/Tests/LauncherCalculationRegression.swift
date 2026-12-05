import AppKit
import DirectActions
import LocalStore

/// Exercises the actual launcher in both appearances using a deterministic dated rate cache.
@main
@MainActor
enum LauncherCalculationRegression {
    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    application.appearance = NSAppearance(named: appearance)
                    try await check(appearance.rawValue)
                }
                print("Launcher calculation/currency native regression passed")
                exit(0)
            } catch {
                print("FAILED: \(error)")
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
        let snapshot = ExchangeRates(date: "2026-10-08", perEUR: ["USD": 1.1, "CNY": 7.7, "JPY": 165,
            "GBP": 0.85, "HKD": 8.6, "KRW": 1500, "SGD": 1.5, "AUD": 1.65, "CAD": 1.5], fetchedAt: Date())
        try JSONEncoder().encode(snapshot).write(to: root.appendingPathComponent("ecb-rates.json"))
        let model = LauncherModel(app: app, searchProviders: [])
        let controller = LauncherController(model: model)
        controller.show()
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel else {
            throw NSError(domain: "CalculatorRegression", code: 2)
        }
        panel.onBlur = {}
        defer { controller.hide() }
        try await Task.sleep(for: .milliseconds(100))
        guard let field = findField(panel.contentView!), field.currentEditor() is NSTextView else {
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
        let longExpression = Array(repeating: "123456789", count: 24).joined(separator: "+")
        setQuery(longExpression)
        try await Task.sleep(for: .milliseconds(250))
        try require(model.calculation?.expression == longExpression, "long expression remains complete")
        try require(model.calculation?.result == "2962962936", "long expression result")
        try capture(panel, "calculator-long-\(appearance)")
        setQuery("123456789012345 * 123456789012345")
        try await Task.sleep(for: .milliseconds(250))
        try capture(panel, "calculator-large-\(appearance)")
        setQuery("1+")
        try require(model.calculationCompletion == nil, "incomplete expression clears ghost")
        try require(model.calculation == nil, "incomplete expression clears card")
        }
        for (query, expected) in [("1 kg 斤", 2.0), ("1km in cm", 100000.0), ("32 F C", 0.0), ("1 l ml", 1000.0)] {
            setQuery(query)
            try await Task.sleep(for: .milliseconds(250))
            try require(model.unitConversion.map { abs($0.value - expected) < 0.000001 } == true, "unit card value: \(query)")
            try require(model.primaryLauncherAction?.title == "复制结果", "unit Return copies the value")
            try require(model.secondaryActions.map(\.title) == ["将答案放入搜索栏", "拷贝计算"], "unit more actions")
            try require(model.selectedCalculationAnswer?.expression == model.unitConversion?.display, "unit copy calculation")
            model.move(1)
            try require(model.selection == 0, "single unit result keeps selection")
            try capture(panel, "unit-\(expected)-\(appearance)")
        }
        setQuery("1 kg unknown")
        try require(model.unitConversion == nil, "invalid unit clears card")
        try await waitForCurrency("1美元")
        let rows = model.results.filter { $0.source == .currency }
        try require(rows.count == snapshot.perEUR.count - 1, "all other currencies remain below the card")
        try require(rows.first?.target.identifier == "CNY", "CNY first")
        try require(rows.allSatisfy { if case .copy = $0.primaryAction { true } else { false } }, "currencies copy their value")
        guard case .converted(let converted, _, _, _, let pair) = model.currencyConversion else {
            throw NSError(domain: "CalculatorRegression", code: 4)
        }
        try require(pair.from == "USD" && pair.to == "CNY" && pair.amount == 1 && converted == 7,
                    "card shows the input amount and yuan conversion")
        try require(rows.allSatisfy { $0.subtitle.isEmpty && CurrencyPresentation.flag(for: $0.target.identifier) != nil }, "value-only rows and flags")
        try await Task.sleep(for: .milliseconds(200))
        try capture(panel, "currency-\(appearance)")
        try require(model.selectedCalculationAnswer == LauncherModel.CalculationAnswer(answer: "7.00 CNY", expression: "1 USD = 7.00 CNY"),
                    "currency answer actions: \(String(describing: model.selectedCalculationAnswer)) sel=\(model.selection)")
        try require(model.secondaryActions.map(\.title) == ["将答案放入搜索栏", "拷贝计算"], "currency more actions")
        model.move(1)
        try require(model.selection == 1, "currency rows are keyboard selectable")
        try require(model.selectedActionResult?.target.identifier == rows[1].target.identifier, "selection follows rows")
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
        try require(model.explicitCurrencyConversion?.query.from == "USD" && model.explicitCurrencyConversion?.query.to == "CNY",
                    "explicit currency pair uses two-card view")
        try await waitForCurrency("1000 USD CNY", expectSynchronous: true)
        try require(model.explicitCurrencyConversion?.query.amount == 1000,
                    "editing warm currency amount must update synchronously without clearing the card")
        try await waitForCurrency("100 USD CNY", expectSynchronous: true)
        try require(model.isCardOnlyConversion, "explicit currency pair is card-only")
        model.move(1)
        try require(model.selection == 0, "explicit currency card keeps selection")
        try capture(panel, "currency-explicit-\(appearance)")

        // Configurable default currency
        app.preferences.defaultCurrencyCode = "JPY"
        try await waitForCurrency("1美元")
        guard case .converted(_, _, _, _, let customPair) = model.currencyConversion else {
            throw NSError(domain: "CalculatorRegression", code: 5)
        }
        try require(customPair.to == "JPY", "custom default currency should appear in top card")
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
        guard let explicitGrouped = model.explicitCurrencyConversion else {
            throw NSError(domain: "CalculatorRegression", code: 6)
        }
        let expectedGroupedCurrency = Calculator.format(explicitGrouped.value, fractionDigits: 2, groupingSeparator: true)
        let expectedUngroupedCurrency = Calculator.format(explicitGrouped.value, fractionDigits: 2, groupingSeparator: false)
        try require(expectedGroupedCurrency.contains(",") && !expectedUngroupedCurrency.contains(","),
                    "10000 USD CNY must produce a >=1000 amount for grouping test: \(expectedGroupedCurrency)")
        try require(model.results.first?.primaryAction == .copy(expectedGroupedCurrency), "grouped explicit currency copy")
        try require(model.selectedCalculationAnswer == LauncherModel.CalculationAnswer(
            answer: "\(expectedGroupedCurrency) CNY",
            expression: "10,000 USD = \(expectedGroupedCurrency) CNY"
        ), "grouped explicit currency answer actions")

        try await waitForCurrency("10000美元")
        guard case .converted(let multiCurrencyValue, _, _, _, _) = model.currencyConversion else {
            throw NSError(domain: "CalculatorRegression", code: 7)
        }
        let expectedMultiGrouped = Calculator.format(multiCurrencyValue, fractionDigits: 2, groupingSeparator: true)
        let expectedMultiUngrouped = Calculator.format(multiCurrencyValue, fractionDigits: 2, groupingSeparator: false)
        try require(model.results.first?.primaryAction == .copy(expectedMultiGrouped), "grouped multi-currency list copy")
        try require(model.results.first?.title.contains(expectedMultiGrouped) == true, "grouped multi-currency list title")

        let persisted = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(app.preferences))
        try require(persisted.useNumberGroupingSeparator == true, "enabled grouping separator must persist")

        app.preferences.useNumberGroupingSeparator = false
        try await Task.sleep(for: .milliseconds(150))
        try require(model.results.first?.primaryAction == .copy(expectedMultiUngrouped), "disabling grouping live-refreshes currency list copy")
        try require(model.results.first?.title.contains(expectedMultiUngrouped) == true, "disabling grouping live-refreshes currency list title")
        try require(model.results.first?.title.contains(",") == false, "disabled currency list must omit commas")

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
        try require(tzRows.count == TimeZonePresentation.presets.count - 1, "other world timezones listed below card")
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
        try require(model.explicitTimeZoneConversion?.target.identifier == "Asia/Tokyo", "explicit timezone pair uses two-card view")
        try require(model.isCardOnlyConversion, "explicit timezone pair is card-only")
        model.move(1)
        try require(model.selection == 0, "explicit timezone card keeps selection")
        try capture(panel, "timezone-explicit-\(appearance)")

        print("\(appearance): deferred currency AI fallback, loading Return, ghost, flags, CNY, reverse conversion, cancellation, explicit pair, timezone and custom defaults passed")
    }

    static func findField(_ view: NSView) -> CompletionTextField? {
        if let field = view as? CompletionTextField { return field }
        return view.subviews.lazy.compactMap(findField).first
    }

    static func capture(_ panel: NSPanel, _ name: String) throws {
        guard let view = panel.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let data = bitmap.representation(using: .png, properties: [:]) {
            try data.write(to: URL(filePath: "build/\(name).png"))
        }
    }
}

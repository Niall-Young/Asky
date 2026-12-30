import AppKit
import LocalStore
import SwiftUI
import Theme

extension ScriptCommandsRegression {
    private final class OffscreenInputWindow: NSWindow {
        override var canBecomeKey: Bool { true }
    }

    private struct MeasuredInk {
        let minY: CGFloat
        let maxY: CGFloat
        let minX: CGFloat
        let maxX: CGFloat
        var midY: CGFloat { (minY + maxY) / 2 }
        var midX: CGFloat { (minX + maxX) / 2 }
    }

    private struct SearchSampleView: View {
        @State var query: String
        @FocusState var focused: Bool
        let surface: SettingsSearchField.Surface
        let placeholder: String
        var body: some View {
            SettingsSearchField(query: $query, focus: $focused, placeholder: placeholder,
                                identifier: "input-center-search", surface: surface)
        }
    }

    private struct PageSearchSampleView: View {
        @State var query: String
        @FocusState var focused: Bool
        var body: some View {
            ZStack(alignment: .leading) {
                SettingsSearchField(query: $query, focus: $focused, placeholder: "搜索设置",
                                    identifier: "input-center-page", surface: .page)
                SettingsSearchField.magnifier.padding(.leading, 12)
            }
            .frame(width: 220, height: SettingsMetrics.controlHeight)
            .nativeGlassBackground(in: Capsule())
        }
    }

    private struct SettingsInputSampleView: View {
        @State var text: String
        let placeholder: String
        var body: some View {
            SettingsInputField(placeholder, text: $text)
                .font(.system(size: SettingsMetrics.rowTitleSize))
        }
    }

    private struct PathInputSampleView: View {
        @State var text: String
        @FocusState var focus: String?
        var body: some View {
            PathInput(title: "保存位置", text: $text, mode: .folder, focus: $focus, index: "folder")
        }
    }

    private struct SettingsAliasSampleView: View {
        @FocusState var focus: String?
        let initialValue: String
        var body: some View {
            SettingsAliasField(
                placeholder: "别名",
                accessibilityLabel: "别名",
                identifier: "input-center-alias",
                initialValue: initialValue,
                width: 120,
                focus: $focus,
                focusValue: "alias",
                onCommit: { .success($0) }
            )
            .padding(.trailing, 5)
        }
    }

    private struct LauncherSearchSampleView: View {
        @State var text: String
        let placeholder: String
        let completion: String?
        let scheme: ColorScheme
        var body: some View {
            HStack(spacing: LauncherLayout.iconSpacing) {
                Image(mingCute: "magnifyingglass", size: LauncherLayout.searchIconSize)
                    .foregroundStyle(ThemeColor.kIconSubtle)
                LauncherSearchField(
                    text: $text,
                    fontSize: LauncherLayout.inputFontSize,
                    textColor: NSColor(ThemeColor.kText.color(for: scheme)),
                    placeholder: placeholder,
                    placeholderColor: NSColor(ThemeColor.kTextSubtlest.color(for: scheme)),
                    completion: completion,
                    backspaceOnEmpty: { false },
                    move: { _ in },
                    submit: { _ in },
                    automaticallyFocus: false
                )
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, GlassWindowLayout.contentInset)
            .frame(height: LauncherLayout.inputHeight)
        }
    }

    private struct LauncherFieldSampleView: View {
        @State var text: String
        @FocusState var focus: String?
        let prompt: String
        var body: some View {
            LauncherFieldInput(title: "名称", prompt: prompt, text: $text, focus: $focus, index: "field")
                .environment(\.settingsInputHeight, 34)
        }
    }

    private struct ChoiceSearchSampleView: View {
        @State var query: String
        var body: some View {
            VStack(spacing: 0) {
                SettingsChoiceSearchHeader(query: $query, placeholder: "搜索…", canFocus: { false })
                Spacer(minLength: 0)
            }
        }
    }

    private struct MenuFooterSampleView: View {
        @State var query: String
        var body: some View {
            VStack(spacing: 0) {
                LauncherActionsSearchFooter(query: $query, isPresented: false, identifier: "input-center-footer")
                Spacer(minLength: 0)
            }
        }
    }

    private static func inputColorDistance(_ a: NSColor, _ b: NSColor) -> CGFloat {
        let ca = a.usingColorSpace(.sRGB) ?? a
        let cb = b.usingColorSpace(.sRGB) ?? b
        let dr = ca.redComponent - cb.redComponent
        let dg = ca.greenComponent - cb.greenComponent
        let db = ca.blueComponent - cb.blueComponent
        return sqrt(dr * dr + dg * dg + db * db)
    }

    private static func measureInputInk(
        _ rep: NSBitmapImageRep,
        roi: CGRect,
        bgPoint: CGPoint,
        minFloor: CGFloat = 0.06
    ) -> MeasuredInk? {
        let pw = rep.pixelsWide
        let ph = rep.pixelsHigh
        let bx = max(0, min(pw - 1, Int(round(bgPoint.x * 2))))
        let by = max(0, min(ph - 1, Int(round(bgPoint.y * 2))))
        guard let bg = rep.colorAt(x: bx, y: by) else { return nil }
        let x0 = max(0, Int(floor(roi.minX * 2)))
        let x1 = min(pw, Int(ceil(roi.maxX * 2)))
        let y0 = max(0, Int(floor(roi.minY * 2)))
        let y1 = min(ph, Int(ceil(roi.maxY * 2)))
        var peak: CGFloat = 0
        var dists: [(Int, Int, CGFloat)] = []
        for y in y0..<y1 {
            for x in x0..<x1 {
                guard let c = rep.colorAt(x: x, y: y) else { continue }
                let d = inputColorDistance(c, bg)
                if d > peak { peak = d }
                if d > minFloor * 0.5 { dists.append((x, y, d)) }
            }
        }
        guard peak >= minFloor else { return nil }
        let threshold = max(minFloor, peak * 0.35)
        var minPX = Int.max, maxPX = Int.min, minPY = Int.max, maxPY = Int.min
        for (x, y, d) in dists where d >= threshold {
            if x < minPX { minPX = x }
            if x > maxPX { maxPX = x }
            if y < minPY { minPY = y }
            if y > maxPY { maxPY = y }
        }
        guard minPX <= maxPX, minPY <= maxPY else { return nil }
        return MeasuredInk(
            minY: CGFloat(minPY) / 2.0,
            maxY: CGFloat(maxPY + 1) / 2.0,
            minX: CGFloat(minPX) / 2.0,
            maxX: CGFloat(maxPX + 1) / 2.0
        )
    }

    private static func captureInputSample<V: View>(
        name: String,
        size: CGSize,
        scheme: ColorScheme,
        focusField: Bool,
        hideCaretForMeasure: Bool = true,
        exportDir: URL?,
        @ViewBuilder content: () -> V
    ) async throws -> (rep: NSBitmapImageRep, hasEditor: Bool) {
        NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let wrapped = content()
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(SolidWindowPalette.settingsWindowBackground(scheme))
            .environment(\.colorScheme, scheme)
            .environment(\.displayScale, 2)
        let host = NSHostingView(rootView: wrapped)
        host.frame = NSRect(origin: .zero, size: size)
        let window = OffscreenInputWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSApp.appearance
        window.contentView = host
        defer { window.close() }

        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(60))
        host.layoutSubtreeIfNeeded()

        var hasEditor = false
        if focusField, let field = descendants(NSTextField.self, in: host).first(where: \.isEditable) {
            _ = window.makeFirstResponder(field)
            if let editor = field.currentEditor() as? NSTextView {
                hasEditor = true
                let end = (editor.string as NSString).length
                editor.setSelectedRange(NSRange(location: end, length: 0))
                if hideCaretForMeasure {
                    editor.insertionPointColor = .clear
                }
            }
            (field as? CompletionTextField)?.updateCompletion()
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
        }

        let rep = ToastActionRegression.bitmap(host)
        if let exportDir {
            let url = exportDir.appending(path: "\(name).png")
            if let data = rep.representation(using: .png, properties: [:]) {
                try data.write(to: url)
            }
        }
        return (rep, hasEditor)
    }

    static func inputCenteringChecks() async throws {
        NSApp.finishLaunching()
        let originalGlass = SurfaceCompatibility.state.liquidGlassEnabled
        defer { SurfaceCompatibility.state.liquidGlassEnabled = originalGlass }
        SurfaceCompatibility.state.liquidGlassEnabled = false

        let exportDir = ProcessInfo.processInfo.environment["ASKY_INPUT_CENTER_IMAGES"].map { URL(filePath: $0) }
        if let exportDir {
            try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
        }

        for scheme in [ColorScheme.light, .dark] {
            let tag = scheme == .light ? "light" : "dark"

            // 1. SettingsSearchField (.settings 32pt)
            var searchUnfocMid: CGFloat = 0
            for (state, query, focus) in [("placeholder", "", false), ("unfocused-cjk", "文本", false), ("focused-cjk", "文本", true), ("latin-agpy", "Agpy", false)] {
                let sz = CGSize(width: 220, height: 32)
                let (rep, hasEd) = try await captureInputSample(name: "settings-search-\(tag)-\(state)", size: sz, scheme: scheme, focusField: focus, exportDir: exportDir) {
                    SearchSampleView(query: query, surface: .settings, placeholder: "搜索设置")
                }
                let bg = CGPoint(x: 150, y: 16)
                let icon = measureInputInk(rep, roi: CGRect(x: 10, y: 4, width: 20, height: 24), bgPoint: bg)!
                let text = measureInputInk(rep, roi: CGRect(x: 34, y: 3, width: 80, height: 26), bgPoint: bg)!
                let clear = query.isEmpty ? nil : measureInputInk(rep, roi: CGRect(x: sz.width - 30, y: 4, width: 26, height: 24), bgPoint: bg)
                if focus { precondition(hasEd, "SettingsSearchField must activate field editor") }
                if state == "latin-agpy" {
                    precondition(text.minY >= 4 && text.maxY <= sz.height - 4, "SettingsSearchField latin descender clipped: \(text)")
                } else {
                    precondition(abs(text.midY - 16.0) <= 0.5, "SettingsSearch \(tag) \(state) textMid=\(text.midY)")
                    precondition(abs(text.midY - icon.midY) <= 0.5, "SettingsSearch \(tag) \(state) textMid=\(text.midY) iconMid=\(icon.midY)")
                }
                if state == "unfocused-cjk" { searchUnfocMid = text.midY }
                if state == "focused-cjk" {
                    precondition(abs(text.midY - searchUnfocMid) <= 0.25, "SettingsSearch focus jump: \(searchUnfocMid) -> \(text.midY)")
                }
                if let clear {
                    let distR = sz.width - clear.midX
                    precondition(abs(distR - 16.0) <= 0.5, "SettingsSearch clear button right dist=\(distR)")
                }
                print("INPUT SettingsSearch[32] \(tag) \(state) cMid=16.00 icon=\(icon.midY) text=\(text.midY) clearR=\(clear.map { sz.width - $0.midX } ?? -1)")
            }

            // 1b. SettingsSearchField (.page 32pt)
            do {
                let sz = CGSize(width: 220, height: 32)
                let (rep, _) = try await captureInputSample(name: "page-search-\(tag)-unfocused-cjk", size: sz, scheme: scheme, focusField: false, exportDir: exportDir) {
                    PageSearchSampleView(query: "文本")
                }
                let bg = CGPoint(x: 150, y: 16)
                let icon = measureInputInk(rep, roi: CGRect(x: 10, y: 4, width: 20, height: 24), bgPoint: bg)!
                let text = measureInputInk(rep, roi: CGRect(x: 34, y: 3, width: 80, height: 26), bgPoint: bg)!
                let clear = measureInputInk(rep, roi: CGRect(x: sz.width - 30, y: 4, width: 26, height: 24), bgPoint: bg)!
                precondition(abs(text.midY - 16.0) <= 0.5 && abs(text.midY - icon.midY) <= 0.5 && abs((sz.width - clear.midX) - 16.0) <= 0.5)
            }

            // 2. SettingsInputField (32pt)
            var inputUnfocMid: CGFloat = 0
            for (state, val, focus) in [("placeholder", "", false), ("unfocused-cjk", "文本", false), ("focused-cjk", "文本", true), ("latin-agpy", "Agpy", false)] {
                let sz = CGSize(width: 220, height: 32)
                let (rep, hasEd) = try await captureInputSample(name: "settings-input-\(tag)-\(state)", size: sz, scheme: scheme, focusField: focus, exportDir: exportDir) {
                    SettingsInputSampleView(text: val, placeholder: "文本")
                        .environment(\.settingsControlSurface, .page)
                }
                let bg = CGPoint(x: 180, y: 16)
                let text = measureInputInk(rep, roi: CGRect(x: 10, y: 3, width: 80, height: 26), bgPoint: bg)!
                if focus { precondition(hasEd) }
                if state == "latin-agpy" {
                    precondition(text.minY >= 4 && text.maxY <= sz.height - 4)
                } else {
                    precondition(abs(text.midY - 16.0) <= 0.5, "SettingsInput \(tag) \(state) textMid=\(text.midY)")
                }
                if state == "unfocused-cjk" { inputUnfocMid = text.midY }
                if state == "focused-cjk" { precondition(abs(text.midY - inputUnfocMid) <= 0.25) }
                print("INPUT SettingsInput[32] \(tag) \(state) cMid=16.00 text=\(text.midY)")
            }

            for (state, value, focus) in [("placeholder", "", false), ("unfocused", "目录", false), ("focused", "目录", true)] {
                let size = CGSize(width: SettingsMetrics.standardInputWidth, height: SettingsMetrics.controlHeight)
                let (image, hasEditor) = try await captureInputSample(
                    name: "path-input-\(tag)-\(state)", size: size, scheme: scheme, focusField: focus, exportDir: exportDir
                ) {
                    PathInputSampleView(text: value)
                        .environment(\.settingsControlSurface, .page)
                }
                let ink = measureInputInk(image, roi: CGRect(x: 10, y: 3, width: 80, height: 26),
                                          bgPoint: CGPoint(x: 180, y: 16))!
                precondition(!focus || hasEditor)
                precondition(abs(ink.midY - size.height / 2) <= 0.5, "Path input \(tag) \(state) midY=\(ink.midY)")
                print("INPUT PathInput \(tag) \(state) midY=\(ink.midY)")
            }

            // 3. SettingsAliasField (32pt, 13pt font)
            var aliasUnfocMid: CGFloat = 0
            for (state, val, focus) in [("placeholder", "", false), ("unfocused-cjk", "文本", false), ("focused-cjk", "文本", true), ("latin-agpy", "Agpy", false)] {
                let sz = CGSize(width: 120, height: 32)
                let (rep, hasEd) = try await captureInputSample(name: "settings-alias-\(tag)-\(state)", size: sz, scheme: scheme, focusField: focus, exportDir: exportDir) {
                    SettingsAliasSampleView(initialValue: val)
                        .environment(\.settingsControlSurface, .page)
                }
                let bg = CGPoint(x: 95, y: 16)
                let text = measureInputInk(rep, roi: CGRect(x: 5, y: 3, width: 65, height: 26), bgPoint: bg)!
                if focus { precondition(hasEd) }
                if state == "latin-agpy" {
                    precondition(text.minY >= 4 && text.maxY <= sz.height - 4)
                } else {
                    precondition(abs(text.midY - 16.0) <= 0.5, "SettingsAlias \(tag) \(state) textMid=\(text.midY)")
                }
                if state == "unfocused-cjk" { aliasUnfocMid = text.midY }
                if state == "focused-cjk" { precondition(abs(text.midY - aliasUnfocMid) <= 0.25) }
                print("INPUT SettingsAlias[32] \(tag) \(state) cMid=16.00 text=\(text.midY)")
            }

            // 4. LauncherSearchField (64pt, 18pt font)
            var launcherUnfocMid: CGFloat = 0
            for (state, val, comp, focus) in [("placeholder", "", nil as String?, false), ("unfocused-cjk", "文本", nil, false), ("focused-cjk", "文本", nil, true), ("completion", "文本", "补全", true), ("latin-agpy", "Agpy", nil, false)] {
                let sz = CGSize(width: 340, height: 64)
                let (rep, hasEd) = try await captureInputSample(name: "launcher-search-\(tag)-\(state)", size: sz, scheme: scheme, focusField: focus, exportDir: exportDir) {
                    LauncherSearchSampleView(text: val, placeholder: "搜索设置", completion: comp, scheme: scheme)
                }
                let bg = CGPoint(x: 280, y: 32)
                let icon = measureInputInk(rep, roi: CGRect(x: 12, y: 14, width: 28, height: 36), bgPoint: bg)!
                let text = measureInputInk(rep, roi: CGRect(x: 44, y: 10, width: 46, height: 44), bgPoint: bg)!
                if focus { precondition(hasEd) }
                if state == "latin-agpy" {
                    precondition(text.minY >= 12 && text.maxY <= sz.height - 12)
                } else {
                    precondition(abs(text.midY - 32.0) <= 0.5, "LauncherSearch \(tag) \(state) textMid=\(text.midY)")
                    precondition(abs(text.midY - icon.midY) <= 0.5, "LauncherSearch \(tag) \(state) textMid=\(text.midY) iconMid=\(icon.midY)")
                }
                if state == "unfocused-cjk" { launcherUnfocMid = text.midY }
                if state == "focused-cjk" { precondition(abs(text.midY - launcherUnfocMid) <= 0.25) }
                if comp != nil {
                    let compInk = measureInputInk(rep, roi: CGRect(x: 86, y: 10, width: 80, height: 44), bgPoint: bg)!
                    precondition(abs(compInk.midY - text.midY) <= 0.5, "LauncherSearch completion misaligned: \(compInk.midY) vs \(text.midY)")
                }
                print("INPUT LauncherSearch[64] \(tag) \(state) cMid=32.00 icon=\(icon.midY) text=\(text.midY)")
            }

            // 5. LauncherFieldInput (34pt, 14pt font)
            var lfUnfocMid: CGFloat = 0
            for (state, val, focus) in [("placeholder", "", false), ("unfocused-cjk", "文本", false), ("focused-cjk", "文本", true), ("latin-agpy", "Agpy", false)] {
                let sz = CGSize(width: 220, height: 34)
                let (rep, hasEd) = try await captureInputSample(name: "launcher-field-\(tag)-\(state)", size: sz, scheme: scheme, focusField: focus, exportDir: exportDir) {
                    LauncherFieldSampleView(text: val, prompt: "文本")
                }
                let bg = CGPoint(x: 180, y: 17)
                let text = measureInputInk(rep, roi: CGRect(x: 11, y: 3, width: 80, height: 28), bgPoint: bg)!
                if focus { precondition(hasEd) }
                if state == "latin-agpy" {
                    precondition(text.minY >= 4 && text.maxY <= sz.height - 4)
                } else {
                    precondition(abs(text.midY - 17.0) <= 0.5, "LauncherField \(tag) \(state) textMid=\(text.midY)")
                }
                if state == "unfocused-cjk" { lfUnfocMid = text.midY }
                if state == "focused-cjk" { precondition(abs(text.midY - lfUnfocMid) <= 0.25) }
                print("INPUT LauncherField[34] \(tag) \(state) cMid=17.00 text=\(text.midY)")
            }

            // 6. SettingsChoiceSearchHeader (44pt menu search) & LauncherActionsSearchFooter (44pt)
            var choiceUnfocMid: CGFloat = 0
            for (state, query, focus) in [("placeholder", "", false), ("unfocused-cjk", "文本", false), ("focused-cjk", "文本", true)] {
                let sz = CGSize(width: 240, height: 48)
                let (rep, hasEd) = try await captureInputSample(name: "choice-search-\(tag)-\(state)", size: sz, scheme: scheme, focusField: focus, exportDir: exportDir) {
                    ChoiceSearchSampleView(query: query)
                }
                let bg = CGPoint(x: 170, y: 22)
                let icon = measureInputInk(rep, roi: CGRect(x: 12, y: 6, width: 22, height: 32), bgPoint: bg)!
                let text = measureInputInk(rep, roi: CGRect(x: 36, y: 6, width: 80, height: 32), bgPoint: bg)!
                let clear = query.isEmpty ? nil : measureInputInk(rep, roi: CGRect(x: sz.width - 36, y: 6, width: 32, height: 32), bgPoint: bg)
                if focus { precondition(hasEd) }
                precondition(abs(text.midY - 22.0) <= 0.5, "ChoiceSearch \(tag) \(state) textMid=\(text.midY)")
                precondition(abs(text.midY - icon.midY) <= 0.5, "ChoiceSearch \(tag) \(state) textMid=\(text.midY) iconMid=\(icon.midY)")
                if state == "unfocused-cjk" { choiceUnfocMid = text.midY }
                if state == "focused-cjk" { precondition(abs(text.midY - choiceUnfocMid) <= 0.25) }
                if let clear {
                    let distR = sz.width - clear.midX
                    precondition(abs(distR - 22.0) <= 0.5, "ChoiceSearch clear right dist=\(distR)")
                }
                print("INPUT ChoiceSearch[44] \(tag) \(state) cMid=22.00 icon=\(icon.midY) text=\(text.midY) clearR=\(clear.map { sz.width - $0.midX } ?? -1)")
            }

            do {
                let sz = CGSize(width: 240, height: 48)
                let (rep, _) = try await captureInputSample(name: "menu-footer-\(tag)-unfocused-cjk", size: sz, scheme: scheme, focusField: false, exportDir: exportDir) {
                    MenuFooterSampleView(query: "文本")
                }
                let bg = CGPoint(x: 170, y: 23)
                let icon = measureInputInk(rep, roi: CGRect(x: 14, y: 7, width: 22, height: 32), bgPoint: bg)!
                let text = measureInputInk(rep, roi: CGRect(x: 38, y: 7, width: 80, height: 32), bgPoint: bg)!
                let clear = measureInputInk(rep, roi: CGRect(x: sz.width - 36, y: 7, width: 32, height: 32), bgPoint: bg)!
                precondition(abs(text.midY - 22.5) <= 0.5 && abs(text.midY - icon.midY) <= 0.5 && abs((sz.width - clear.midX) - 22.0) <= 0.5)
                print("INPUT MenuFooter[44] \(tag) cMid=22.50 icon=\(icon.midY) text=\(text.midY) clearR=\(sz.width - clear.midX)")
            }
        }
    }
}

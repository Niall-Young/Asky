import AppKit
import Contracts
import DirectActions
import LocalStore
import SwiftUI
import Theme
import ToolService

/// The shared glass modifier can render its hover state without ordering a window or posting events.
@MainActor private final class LayoutWindow: NSWindow {
    let hover = HoverState()
}

@MainActor @Observable private final class HoverState {
    var active = false
}

private struct HoverFixture<Content: View>: View {
    let hover: HoverState
    let content: Content

    var body: some View {
        content.environment(\.simulateGlassHover, hover.active)
    }
}

extension ScriptCommandsRegression {
    private static func mount(_ view: some View, _ scheme: ColorScheme, width: CGFloat, height: CGFloat) -> LayoutWindow {
        let window = LayoutWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height),
                                  styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: HoverFixture(hover: window.hover, content: view)
            .frame(width: width, height: height)
            .background(SolidWindowPalette.settingsWindowBackground(scheme))
            .environment(\.displayScale, 2).environment(\.colorScheme, scheme))
        window.contentView!.layoutSubtreeIfNeeded()
        return window
    }

    /// Screen coordinates returned by the accessibility tree are independent of SwiftUI's layout origin.
    private static func frames(_ window: NSWindow, role: NSAccessibility.Role? = nil, id: String? = nil) -> [CGRect] {
        let root = window.contentView!
        var seen = Set<ObjectIdentifier>()
        var result: [CGRect] = []
        func walk(_ node: NSObject) {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return }
            func value(_ selector: Selector) -> AnyObject? {
                guard node.responds(to: selector) else { return nil }
                return node.perform(selector)?.takeUnretainedValue()
            }
            if (id == nil || value(#selector(NSAccessibilityProtocol.accessibilityIdentifier)) as? String == id),
               (role == nil || value(#selector(NSAccessibilityProtocol.accessibilityRole)) as? String == role?.rawValue),
               node.responds(to: NSSelectorFromString("accessibilityFrame")),
               let rect = (node.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue, !rect.isEmpty {
                result.append(root.convert(window.convertFromScreen(rect), from: nil))
            }
            for child in value(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [NSObject] ?? [] { walk(child) }
            if let view = node as? NSView { view.subviews.forEach(walk) }
        }
        walk(root)
        return result
    }

    private static func frame(_ id: String, _ window: NSWindow) -> CGRect {
        let matches = frames(window, id: id)
        guard let rect = matches.first, matches.allSatisfy({ $0 == rect }),
              window.contentView!.bounds.contains(rect) else { fatalError("Invalid \(id) bounds \(matches)") }
        return rect
    }

    private static func checkHover(_ name: String, _ rect: CGRect, in window: LayoutWindow, positive: Bool = false) async throws {
        window.hover.active = false
        let before = try await snapshot(window)
        window.hover.active = true
        let after = try await snapshot(window)
        window.hover.active = false
        let region = rect.insetBy(dx: -2, dy: -2).intersection(window.contentView!.bounds)
        var changes = 0
        var colors = Set<UInt32>()
        for y in Int(region.minY * 2)..<Int(region.maxY * 2) {
            for x in Int(region.minX * 2)..<Int(region.maxX * 2) {
                let a = before.bitmapData!.advanced(by: y * before.bytesPerRow + x * 4).withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee }
                let b = after.bitmapData!.advanced(by: y * after.bytesPerRow + x * 4).withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee }
                colors.insert(a)
                if a != b { changes += 1 }
            }
        }
        precondition(colors.count > 3 && (positive ? changes > 0 : changes == 0), "\(name) hover \(changes) pixels, \(colors.count) colors")
        print("HOVER", name, window.effectiveAppearance.name.rawValue, changes)
    }

    private static func choices(_ window: NSWindow) -> [CGRect] {
        let root = window.contentView!
        let frames = descendants(SettingsChoiceAnchorView.self, in: root)
            .map { $0.convert($0.bounds, to: root) }.sorted { $0.minY < $1.minY }
        precondition(frames.count >= 2 && frames.allSatisfy { !$0.isEmpty && abs(frames[0].minX - $0.minX) <= 0.5 },
                     "Unaligned controls \(frames)")
        return frames
    }

    @Observable final class Visibility { var expanded = false }

    private static func checkResize(_ scheme: ColorScheme) async throws -> [CGFloat] {
        let visibility = Visibility()
        let view = SettingsDialogCard {
            SettingsCardRow { LabeledContent("A") { SettingsChoice(selection: .constant(1), options: [(1, "A")]) } }
            SettingsCardRow { LabeledContent("BB") { SettingsChoice(selection: .constant(2), options: [(2, "B")]) } }
            if visibility.expanded {
                SettingsCardRow {
                    LabeledContent(String(repeating: "W", count: 80)) {
                        SettingsChoice(selection: .constant(3), options: [(3, "C")])
                    }
                }
            }
        }
        let window = mount(view, scheme, width: 420, height: 220)
        defer { window.close() }
        var xs: [CGFloat] = []
        for expanded in [false, true, false] {
            visibility.expanded = expanded
            _ = try await snapshot(window)
            let positions = choices(window)
            precondition(positions.count == (expanded ? 3 : 2))
            xs.append(positions[0].minX)
        }
        precondition(xs[1] > xs[0] + 20 && xs[1] <= 16 + (420 - 32) * 0.45 + 12.5 && abs(xs[2] - xs[0]) <= 0.5, "\(xs)")
        return xs
    }

    static func polishChecks(_ app: AppModel) async throws {
        NSApp.finishLaunching()
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        let env = ProcessInfo.processInfo.environment
        let language = env["ASKY_LAYOUT_LANGUAGE"]!
        precondition(Bundle.main.preferredLocalizations.first == language, "\(Bundle.main.preferredLocalizations)")
        let target = URL(filePath: env["ASKY_SCRIPT_IMAGES"]!)
        let script = ScriptCommand(title: "提取网址信息", script: """
            from urllib.parse import urlsplit
            import sys

            url = urlsplit(sys.argv[1])
            print("Host  ", url.hostname)
            print("Path  ", url.path)
            """, interpreter: .python, outputMode: .previewPanel, argumentPlaceholder: "输入网址")
        try app.scriptStore.upsert(script)
        app.preferences.scriptAliases[script.id.uuidString] = "urlp"
        app.reloadScriptCommands()
        app.upsertSnippet(Snippet(name: "工作邮箱", content: "hello@example.com", keyword: ";mail", enabled: false))
        app.preferences.quicklinks = [Quicklink(name: "项目文档", template: "https://example.com/docs", keyword: "docs")]
        var defaults: [NSBitmapImageRep] = [], forms: [NSBitmapImageRep] = [], dialogs: [NSBitmapImageRep] = []
        var pages = [[NSBitmapImageRep]](repeating: [], count: 6)
        for scheme in [ColorScheme.light, .dark] {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            app.preferences.appearance = scheme == .dark ? "dark" : "light"
            let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false, clipboardTextProvider: { "" })
            let state = LauncherPresentationState()
            state.isPresented = true
            state.hasExpanded = true
            model.isPresented = true
            let form = ScriptForm(app: app, editing: script, direct: true)
            form.draft.argumentPlaceholder = nil
            form.draft.script = script.script.replacingOccurrences(of: "import sys", with: #"link = "https://example.com/docs""#)
                .replacingOccurrences(of: "sys.argv[1]", with: "link")
            model.activeForm = .script(form)
            let view = LauncherView(model: model, presentation: state)
                .frame(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
                .background(SolidWindowPalette.settingsDialogBackground(scheme), in: RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius))
            let launcher = mount(view, scheme, width: LauncherLayout.toolbarWidth + 32, height: LauncherLayout.expandedHeight + 32)
            let dialog = mount(VStack(spacing: 12) {
                SettingsSubpageHeader(title: L10n.text("模型"), onBack: {}).frame(height: SettingsMetrics.headerHeight)
                ModelProfileEditorDialog(app: app, initialProfileID: nil, onSaved: { _ in }, close: {})
            }, scheme, width: 584, height: 530)
            defer { launcher.close(); dialog.close() }
            let initial = try await snapshot(launcher)
            let scriptX = choices(launcher).map(\.minX)
            precondition(scriptX.count == 2 && scriptX[0] == scriptX[1])
            let dialogX = choices(dialog).map(\.minX)
            let resize = try await checkResize(scheme)
            print("GEOMETRY", language, scheme, scriptX, dialogX, resize, L10n.text("解释器"), L10n.text("输出模式"))
            if language == "zh-Hans" {
                defaults.append(initial)
                let root = launcher.contentView!
                let fields = descendants(NSTextField.self, in: root).filter(\.isEditable)
                precondition(fields.count == 4 && fields.allSatisfy { $0.convert($0.bounds, to: root).minX > root.bounds.midX })
                let scroll = fields.first!.enclosingScrollView!
                let viewport = scroll.convert(scroll.bounds, to: root)
                let button = frame("script-test", launcher)
                precondition(scroll.documentVisibleRect.minY == 0 && viewport.contains(button), "\(button) \(viewport)")
                precondition(fields.allSatisfy { $0.convert($0.bounds, to: root).maxY < button.minY })
                let editor = form.editor!.enclosingScrollView!
                precondition(abs(editor.convert(editor.bounds, to: root).maxY - viewport.maxY) <= 1)
                print("DEFAULT", scheme, "scroll", scroll.documentVisibleRect.minY, "button", button)
                try await checkHover("trial", button, in: launcher)
            }
            form.draft.script = "#!/bin/sh\necho OK"
            _ = try await snapshot(launcher)
            precondition(descendants(SettingsChoiceAnchorView.self, in: launcher.contentView!).count == 1)
            form.draft = script
            _ = try await snapshot(launcher)
            precondition(choices(launcher).map(\.minX) == scriptX)
            guard language == "zh-Hans" else { continue }
            let root = launcher.contentView!
            func field(_ prompt: String) -> NSTextField? {
                descendants(NSTextField.self, in: root).first {
                    $0.isEditable && ($0.placeholderAttributedString?.string ?? $0.placeholderString) == prompt
                }
            }
            let directory = field("~")!
            let argument = field(L10n.text("可选，仅在试跑时传入"))!
            let scroll = directory.enclosingScrollView!
            let viewport = scroll.convert(scroll.bounds, to: root)
            let editor = form.editor!.enclosingScrollView!
            let code = editor.convert(editor.bounds, to: root)
            let title = frame("script-code-title", launcher)
            precondition(viewport.minX > root.bounds.midX && argument.enclosingScrollView === scroll)
            precondition(title.maxX < viewport.minX && code.minY > title.maxY && code.maxX < viewport.minX)
            precondition(abs(code.maxY - viewport.maxY) <= 1 && abs(code.minY - viewport.minY - 26) <= 1, "\(code) \(viewport)")
            let document = scroll.documentView!
            document.scrollToVisible(CGRect(x: 0, y: document.bounds.maxY - 1, width: 1, height: 1))
            _ = try await snapshot(launcher)
            let dir = directory.convert(directory.bounds, to: root)
            let arg = argument.convert(argument.bounds, to: root)
            let test = frame("script-test", launcher)
            precondition(arg.minX == dir.minX && arg.minY > dir.maxY && viewport.contains(arg))
            precondition(viewport.contains(test) && test.minY > arg.maxY && test.height == 32, "\(test) \(viewport) \(arg)")
            let cancel = frame("launcher-form-cancel", launcher)
            let submit = frame("launcher-form-submit", launcher)
            precondition(cancel.minY > test.maxY && submit.minX > cancel.maxX && abs(submit.midY - cancel.midY) <= 1)
            let footer = frames(launcher, role: .button).filter { $0.midX >= cancel.minX && abs($0.midY - cancel.midY) < 2 }
            precondition(footer.count == 2, "Unexpected footer \(footer)")
            form.argument = "https://example.com/docs"
            _ = element("script-test", in: root)!.perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
            for _ in 0..<100 where form.testing { try await Task.sleep(for: .milliseconds(50)) }
            precondition(form.output?.contains("example.com") == true && !form.failed)
            // Let the shared scroll indicator fade before capturing the output.
            try await Task.sleep(for: ScrollIndicatorStyle.fadeDelay)
            forms.append(try await snapshot(launcher))
            let result = frame("script-test-output", launcher)
            let moved = frame("script-test", launcher)
            precondition(viewport.contains(result) && result.minY > moved.maxY && moved.minY < test.minY, "\(result) \(moved) \(viewport)")
            precondition(editor.convert(editor.bounds, to: root) == code)
            print("SCRIPT", scheme, "code", code, "viewport", viewport, "directory", dir, "argument", arg, "button", test, "after", moved, "output", result)
            dialogs.append(try await snapshot(dialog))
            try await checkHover("cancel-control", cancel, in: launcher, positive: true)
            try await checkHover("form", frame("launcher-back", launcher), in: launcher)
            try await checkHover("settings", frame("settings-subpage-back", dialog), in: dialog)
            model.activeForm = nil
            model.setFilter(.scriptSearch, query: "")
            _ = try await snapshot(launcher)
            try await checkHover("browser", frame("launcher-back", launcher), in: launcher)
            for (index, tab) in [SettingsTab.scriptCommands, .snippets, .quicklinks].enumerated() {
                app.settingsRouter.selectTab(tab)
                let page = mount(SettingsView(app: app).environment(\.previewRecordActions, true),
                                 scheme, width: 608, height: [652, 896, 630][index])
                defer { page.close() }
                _ = try await snapshot(page)
                let root = page.contentView!
                let fields = descendants(NSTextField.self, in: root).filter(\.isEditable)
                let boxes = frames(page, role: .checkBox)
                func field(_ keyword: String) -> CGRect {
                    guard let input = fields.first(where: { $0.stringValue == keyword }) else { fatalError("Missing \(keyword)") }
                    return input.convert(input.bounds, to: root)
                }
                let item = field(["urlp", ";mail", "docs"][index])
                for keyword in [["scr", "scrc"], ["sn", "snc", "snm"], ["ql", "qlc"]][index] {
                    let command = field(keyword)
                    precondition(boxes.contains { abs($0.midY - command.midY) < 2 && $0.minX > command.maxX }, "\(keyword) \(boxes)")
                }
                precondition(!boxes.contains { abs($0.midY - item.midY) < 2 })
                let recorder = descendants(HotKeyRecorderField.self, in: root).map { $0.convert($0.bounds, to: root) }
                    .first { abs($0.midY - item.midY) < 2 }!
                let anchor = descendants(SettingsMoreMenuAnchorView.self, in: root).first {
                    abs($0.convert($0.bounds, to: root).midY - item.midY) < 2
                }!
                let menu = anchor.convert(anchor.bounds, to: root)
                precondition(item.maxX < recorder.minX && recorder.maxX < menu.minX)
                precondition(anchor.itemTitles == [L10n.text("编辑"), L10n.text("删除")])
                print("LIST", tab.rawValue, scheme, item.maxX, recorder.maxX, menu.minX)
                precondition(root.bounds.contains(menu.insetBy(dx: 0, dy: -18)))
                pages[index * 2].append(try await snapshot(page))
                anchor.openMenu()
                guard let overlay = SettingsMoreMenuPresenter.shared.activeOverlay,
                      overlay.model.entries.compactMap(\.title) == anchor.itemTitles else { fatalError("Menu mismatch") }
                for entry in overlay.model.entries {
                    if case .action(_, _, let destructive, _) = entry.kind { precondition(!destructive) }
                }
                let expanded = try await snapshot(page)
                // Pair each full page with the expanded menu detail from the same window.
                let top = min(expanded.size.height - 204, floor(menu.midY - 118))
                let crop = CGRect(x: 0, y: 2 * top, width: CGFloat(expanded.pixelsWide), height: 408)
                let detail = NSBitmapImageRep(cgImage: expanded.cgImage!.cropping(to: crop)!)
                detail.size = CGSize(width: expanded.size.width, height: 204)
                pages[index * 2 + 1].append(detail)
                SettingsMoreMenuPresenter.shared.dismiss(animated: false)
            }
        }
        if !forms.isEmpty {
            try save([defaults, forms], to: target.appending(path: "script-form-right-bottom-testrun-light-dark@2x.png"))
            try save(pages, to: target.appending(path: "self-created-lists-right-menu-light-dark@2x.png"))
            try save([dialogs], to: target.appending(path: "settings-dialogs-aligned-labels-light-dark@2x.png"))
        }
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
    }
}

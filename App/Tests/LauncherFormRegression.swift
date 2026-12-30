import AppKit
import Carbon.HIToolbox
import Contracts
import DirectActions
import LocalStore
import SwiftUI
import ToolService

/// Render the editors without showing a window or reading desktop contents.
@main @MainActor
private enum LauncherFormRegression {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try await check()
                print("PASS: launcher forms in both appearances, system Keychain operations=0")
                exit(0)
            } catch {
                print(error)
                exit(1)
            }
        }
        NSApp.run()
    }

    static func checkLauncherMetrics() {
        func height(_ view: some View) -> CGFloat {
            NSHostingView(rootView: view.frame(width: 750).fixedSize(horizontal: false, vertical: true)).fittingSize.height
        }
        precondition(height(DSLauncherCommandBar { DSLauncherMark() } input: {
            LauncherSearchField(text: .constant(""), fontSize: LauncherLayout.inputFontSize, textColor: .labelColor,
                                placeholder: "", backspaceOnEmpty: { false }, move: { _ in }, submit: { _ in },
                                automaticallyFocus: false)
        } trailing: { EmptyView() }) == 56)
        precondition(height(DSLauncherCommandRow(selected: true, hovered: true) { Text("Command") }) == 38)
        precondition(height(DSLauncherSectionHeader(title: "APP 应用")) == 27)
        precondition(height(DSLauncherSectionHeader(title: "文件文档", isFirst: false)) == 28)
        precondition(height(DSLauncherFooter(primary: nil, secondary: .none, shortcut: "", perform: { _ in })) == 56)
        precondition(height(LauncherSelectLabel(title: "Group", image: nil, focused: true, expanded: false)) == 32)
        precondition(DSBorderWidth.field(.launcher, focused: false) == 1 &&
                     DSBorderWidth.field(.launcher, focused: true) == 1.5)
        for scheme in [ColorScheme.light, .dark] {
            let renderer = ImageRenderer(content: DSLauncherSelectionBackground(selected: true, hovered: true)
                .frame(width: 40, height: 40).environment(\.colorScheme, scheme))
            let sample = NSBitmapImageRep(cgImage: renderer.cgImage!).colorAt(x: 20, y: 20)!.usingColorSpace(.sRGB)!
            var environment = EnvironmentValues()
            environment.colorScheme = scheme
            let color = DSColor.Launcher.row(selected: true, hovered: true, enabled: true).resolve(in: environment)
            precondition(abs(sample.alphaComponent - 0.10) < 0.01 &&
                         abs(color.red - color.blue) < 0.02, "Selection \(scheme) \(sample) resolved \(color)")
        }
    }

    static func checkLabelAlignment() async throws {
        for launcher in [true, false] {
            let heights: [CGFloat] = [22, 32, 100]
            var centers: [CGFloat: CGFloat] = [:]
            var tops: [CGFloat: CGFloat] = [:]
            let rows = ForEach(heights, id: \.self) { height in
                LabeledContent {
                    Color.clear.frame(width: 120, height: height)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { tops[height] = $0 }
                } label: {
                    Text("Label")
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midY } action: { centers[height] = $0 }
                }
            }
            let panel = LauncherPanel()
            panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
            let host = NSHostingView(rootView: Group {
                if launcher { LauncherSingleColumn { rows } }
                else { VStack { rows }.labeledContentStyle(SettingsLabelStyle()) }
            })
            panel.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            precondition(!panel.isVisible && !NSApp.isActive)
            for height in heights {
                guard let center = centers[height], let top = tops[height] else { throw CocoaError(.coderValueNotFound) }
                let expected = min(height, 32) / 2
                precondition(abs(center - top - expected) <= 1, "Label should align with the first input line")
            }
        }
    }

    static func checkPluginPaths() async throws {
        let panel = LauncherPanel()
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
        let directory = FileManager.default.temporaryDirectory.standardizedFileURL
        let selected = directory.appending(path: "sample.txt")
        var values = ["source": selected.path, "destination": directory.path]
        var focused: String?
        let fields = PluginFields(nodes: [.init("source", "file", "Source"), .init("destination", "folder", "Destination")],
            focused: Binding(get: { focused }, set: { focused = $0 }),
            binding: { field in Binding(get: { values[field.id]! }, set: { values[field.id] = $0 }) }, submit: {})
        let host = NSHostingView(rootView: fields)
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        defer { SettingsFileSelectionFixture.pathSelection = nil }
        try await Task.sleep(for: .milliseconds(150))
        let buttons = FormKeyLoop.controls(in: host).compactMap { $0 as? FormButtonAnchor.Anchor }
        precondition(buttons.count == 2)
        var modes = [Bool]()
        SettingsFileSelectionFixture.pathSelection = { initial, isFile in
            precondition(panel.selectingPath && initial.path == directory.path)
            modes.append(isFile)
            return isFile ? directory.appending(path: "next.txt") : nil
        }
        for (index, id) in ["source", "destination"].enumerated() {
            buttons[index].action?()
            try await Task.sleep(for: .milliseconds(180))
            precondition(!panel.selectingPath && focused == id && !panel.isVisible && !NSApp.isActive)
        }
        precondition(modes == [true, false] && values["source"] == directory.appending(path: "next.txt").path)
        precondition(values["destination"] == directory.path)
    }

    static func checkFloatingFields() async throws {
        let options = (0..<20).map { "Group \($0)" }
        let fields: [PluginPage.Field] = [.init("name", "text", "姓名"), .init("path", "file", "文件路径"),
            .init("title", "text", "标题"), .init("group", "select", "分组", options: options), .init("date", "date", "日期")]
        for scheme in [ColorScheme.light, .dark] {
            let owner = LauncherPanel()
            owner.editingForm = true
            let size = CGSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
            let area = NSScreen.main!.visibleFrame
            owner.setFrame(CGRect(origin: CGPoint(x: area.midX - size.width / 2, y: area.minY + 210), size: size), display: false)
            var blurs = 0
            owner.onBlur = { blurs += 1 }
            defer { owner.close() }
            var values = ["group": options[0], "date": "2026-12-01"]
            let form = LauncherFormLayout(error: nil, cancel: {}, submit: {}) {
                PluginFields(nodes: fields, focused: .constant(nil), binding: { item in
                    Binding(get: { values[item.id] ?? "" }, set: { values[item.id] = $0 })
                }, submit: {})
            }
            let host = NSHostingView(rootView: form.frame(width: size.width, height: size.height)
                .environment(\.colorScheme, scheme).environment(\.dsActionProbe, DSActionProbe()))
            owner.contentView = host
            func settle() async throws {
                try await Task.sleep(for: .milliseconds(170))
                host.layoutSubtreeIfNeeded()
                precondition(!owner.isVisible && !NSApp.isActive && blurs == 0)
            }
            func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap { views($0) } }
            try await settle()
            let all = views(host)
            guard let date = all.first(where: { $0.identifier?.rawValue == "chat-form-picker-date" }) as? ChatFormControlMarker.MarkerView,
                  let open = date.trigger, let select = all.compactMap({ $0 as? SettingsChoiceAnchorView }).first
            else { throw CocoaError(.coderValueNotFound) }
            let controls = all.filter { ["value-姓名", "value-文件路径", "value-分组", "chat-form-picker-date"].contains($0.identifier?.rawValue ?? "") }
            func frames() -> [CGRect] { controls.map { $0.convert($0.bounds, to: nil) } }
            let stable = frames()
            precondition(stable.count == 4)
            for trigger in [select as NSView, date] {
                let rect = owner.convertToScreen(trigger.convert(trigger.bounds, to: nil))
                if trigger === date { open() } else { select.openMenu() }
                try await settle()
                guard let child = owner.childWindows?.first as? FormPopoverPanel, let root = child.contentView
                else { throw CocoaError(.coderValueNotFound) }
                let frame = child.frame
                precondition(child.parent === owner && !child.isVisible && !child.canBecomeKey && frames() == stable)
                precondition(frame.minX == rect.minX && rect.minY - frame.maxY == 6 && frame.minY < owner.frame.minY,
                             "Expected overflow: \(rect), \(frame), \(owner.frame)")
                let kind = trigger === date ? "date" : "select"
                print("Plugin \(scheme) \(kind) trigger=\(rect) panel=\(frame) overflow=\(owner.frame.minY - frame.minY) Δfields=0")
                if trigger === date {
                    guard let day = views(root).first(where: { $0.identifier?.rawValue == "chat-form-day-2026-12-30" }) as? ChatFormControlMarker.MarkerView,
                          let pick = day.trigger else { throw CocoaError(.coderValueNotFound) }
                    let box = day.convert(day.bounds, to: nil)
                    let point = CGPoint(x: box.midX, y: box.midY)
                    let screen = child.convertPoint(toScreen: point)
                    precondition(!owner.frame.contains(screen) && owner.containsFormPopover(screen))
                    // An unordered panel can have windowNumber -1. Supply its actual target
                    // to the same local monitor and use the button action without system input.
                    let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: child.windowNumber, context: nil,
                        eventNumber: 1, clickCount: 1, pressure: 1)!
                    precondition(FormPickerOverlayController.active?.handleLocalEvent(event, in: child) == false)
                    precondition(child.parent === owner && FormPickerOverlayController.active != nil)
                    pick()
                    precondition(values["date"] == "2026-12-30" && FormPickerOverlayController.active == nil)
                } else {
                    precondition(frame.height == SettingsChoiceLayout.maxMenuHeight && frame.width == rect.width)
                    let query = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: owner.windowNumber,
                        context: nil, characters: "2", charactersIgnoringModifiers: "2", isARepeat: false, keyCode: 19)!
                    NSApp.sendEvent(query)
                    try await settle()
                    let menu = SettingsChoicePresenter.shared.activeOverlay?.model
                    precondition(menu?.searchQuery == "2" && menu?.filteredOptions.count == 2,
                                 "Search did not reach the child field editor: \(String(describing: menu?.searchQuery))")
                    SettingsChoicePresenter.shared.dismiss(animated: false)
                }
                try await settle()
                precondition(frames() == stable && (owner.childWindows ?? []).isEmpty && child.parent == nil)
            }
            open()
            try await settle()
            let outside = NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 20, y: 20), modifierFlags: [],
                timestamp: 0, windowNumber: owner.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            precondition(FormPickerOverlayController.active?.handleLocalEvent(outside, in: owner) == false &&
                         (owner.childWindows ?? []).isEmpty)
            open()
            try await settle()
            owner.orderOut(nil)
            precondition((owner.childWindows ?? []).isEmpty && FormPickerOverlayController.active == nil)
        }
    }

    static func check() async throws {
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        checkLauncherMetrics()
        try await checkLabelAlignment()
        try await checkPluginPaths()
        try await checkFloatingFields()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated)
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(contentsOf:
            URL(filePath: "examples/plugins/studio/asky-plugin.json")))
        let plugin = InstalledPlugin(manifest: manifest, repository: root.path, commit: "fixture",
                                     enabled: true, configuration: [:])
        guard let list = manifest.settingsList, let command = plugin.availableCommands.first else {
            throw CocoaError(.coderValueNotFound)
        }
        var dismissed = 0
        model.onHide = { dismissed += 1 }
        func press(_ code: Int, _ flags: NSEvent.ModifierFlags = []) -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: UInt16(code))!
            return model.activeForm?.handle(event, model: model) == true
        }

        model.editSnippet(nil)
        var settingsOpened = 0
        let shortcutPanel = LauncherPanel()
        shortcutPanel.onOpenSettings = { settingsOpened += 1 }
        shortcutPanel.onActionKey = { model.activeForm?.handle($0, model: model) == true }
        shortcutPanel.editingForm = true
        let comma = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: 0, context: nil, characters: ",", charactersIgnoringModifiers: ",",
            isARepeat: false, keyCode: 43)!
        shortcutPanel.sendEvent(comma)
        precondition(settingsOpened == 1, "Cmd-comma must open Settings from a launcher form")
        shortcutPanel.editingForm = false
        shortcutPanel.typeMenuPresented = { true }
        shortcutPanel.sendEvent(comma)
        precondition(settingsOpened == 2, "Cmd-comma must open Settings from the type menu")

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let panel = LauncherPanel()
            let size = NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
            panel.setContentSize(size)
            let screen = NSScreen.main!.visibleFrame
            panel.setFrameOrigin(CGPoint(x: screen.midX - size.width / 2, y: screen.minY + 176))
            var blurs = 0
            panel.onBlur = { blurs += 1 }
            let presentation = LauncherPresentationState()
            presentation.isPresented = true
            model.editSnippet(nil)
            // A tinted backdrop makes opaque white and near-black input fills detectable.
            let backdrop = appearance == .aqua
                ? [Color(red: 0.87, green: 0.78, blue: 0.73), Color(red: 1, green: 0.83, blue: 0.86)]
                : [Color(red: 0.23, green: 0.21, blue: 0.21), Color(red: 0.19, green: 0.20, blue: 0.22)]
            var view: NSView = NSHostingView(rootView: LauncherView(model: model, presentation: presentation)
                .background(LinearGradient(colors: backdrop, startPoint: .leading, endPoint: .trailing),
                            in: RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius, style: .circular)))
            panel.contentView = view
            panel.editingForm = true
            panel.onActionKey = { model.activeForm?.handle($0, model: model) == true }
            func key(_ code: Int, _ modifiers: NSEvent.ModifierFlags = []) async throws {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: UInt16(code))!
                if SettingsChoicePresenter.shared.activeOverlay != nil || FormPickerOverlayController.active != nil {
                    NSApp.sendEvent(event)
                } else {
                    panel.sendEvent(event)
                }
                try await Task.sleep(for: .milliseconds(90))
                precondition(!panel.isVisible && !NSApp.isActive && model.activeForm != nil)
            }
            func tour(_ start: NSTextView, prompts: [String]) async throws {
                let editor = start.enclosingScrollView!
                let fixed = editor.convert(editor.bounds, to: nil)
                precondition(panel.makeFirstResponder(start))
                try await Task.sleep(for: .milliseconds(90))
                for reverse in [false, true] {
                    let order = reverse ? Array(prompts.reversed()) : prompts
                    for prompt in order + ["editor"] {
                        try await key(kVK_Tab, reverse ? .shift : [])
                        precondition(editor.convert(editor.bounds, to: nil) == fixed)
                        let responder = panel.firstResponder
                        if prompt == "editor" {
                            precondition(responder === start, "Expected multiline editor, got \(String(describing: responder))")
                        } else if prompt == "script-choose-directory" || prompt == "script-test" {
                            guard let button = responder as? FormButtonAnchor.Anchor else { fatalError("Expected \(prompt)") }
                            precondition(button.convert(button.bounds, to: view) == footerFrame(prompt))
                        } else if prompt == "choice" {
                            precondition(responder is SettingsChoiceAnchorView, "Missing application picker")
                        } else {
                            let field = (responder as? NSTextView)?.delegate as? NSTextField
                            let actual = field?.placeholderAttributedString?.string ?? field?.placeholderString
                            precondition(actual == prompt, "Expected \(prompt), got \(String(describing: actual))")
                        }
                        if prompt != "editor" {
                            let control = (responder as? FormButtonAnchor.Anchor) as NSView?
                                ?? (responder as? SettingsChoiceAnchorView)
                                ?? ((responder as? NSTextView)?.delegate as? NSTextField)
                            guard let control else { fatalError("Missing focused control") }
                            let frame = control.convert(control.bounds, to: nil)
                            let halfHeight = max(frame.height, SettingsMetrics.controlHeight) / 2
                            let shell = panel.contentLayoutRect
                            precondition(frame.midY - halfHeight >= shell.minY + LauncherLayout.actionBarHeight &&
                                         frame.midY + halfHeight <= shell.maxY - LauncherLayout.secondaryHeaderHeight,
                                         "Tab reverse=\(reverse) \(prompt) under chrome: \(frame) in \(shell)")
                        }
                    }
                }
            }
            func capture(_ name: String) async throws {
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(150))
                view.layoutSubtreeIfNeeded()
                precondition(!panel.isVisible && !NSApp.isActive && view.bounds.size == size)
                let submit = footerFrame("launcher-form-submit")
                let menu = footerFrame("launcher-app-menu-button")
                precondition(submit.maxX == view.bounds.width - GlassWindowLayout.edgeInset &&
                             menu.minX == GlassWindowLayout.edgeInset, "\(name) submit \(submit) menu \(menu)")
                print("FOOTER", appearance.rawValue, name, submit.maxX, menu.minX)
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                if name == "action" || name == "snippet" || name == "quicklink" {
                    // Compare the empty editor and trailing fields with the backdrop at the same x.
                    func green(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                        bitmap.colorAt(x: Int(x * CGFloat(bitmap.pixelsWide)),
                                       y: Int(y * CGFloat(bitmap.pixelsHigh)))!.usingColorSpace(.sRGB)!.greenComponent
                    }
                    precondition(abs(green(0.3, 0.5) - green(0.3, 0.15)) < 0.04)
                    // Sample inside the field, away from the Quicklink icon picker.
                    let x: CGFloat = name == "quicklink" ? 0.85 : 0.91
                    let rows: [CGFloat] = switch name {
                    case "quicklink": [0.21, 0.37, 0.53]
                    case "action": [0.21, 0.37]
                    default: [0.21, 0.36, 0.5]
                    }
                    for y in rows {
                        let background = green(x, 0.15)
                        let fill: CGFloat = appearance == .aqua ? 0.025 : 0.04
                        let expected = background * (1 - fill) + (appearance == .aqua ? 0 : fill)
                        precondition(abs(green(x, y) - expected) < 0.025,
                                     "\(name) \(appearance) at \(x),\(y) \(green(x,y)) vs \(expected)")
                    }
                }
                guard let png = bitmap.representation(using: .png, properties: [:]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                try png.write(to: URL(filePath: "build/form-\(name)-\(appearance.rawValue).png"))
            }

            func tokenButton(in parent: NSView) -> SettingsChoiceAnchorView? {
                if let trigger = parent as? SettingsChoiceAnchorView, !trigger.canFocus { return trigger }
                for child in parent.subviews {
                    if let trigger = tokenButton(in: child) { return trigger }
                }
                return nil
            }

            func footerFrame(_ id: String) -> CGRect {
                var visited = Set<ObjectIdentifier>()
                func find(_ node: NSObject) -> CGRect? {
                    guard visited.insert(ObjectIdentifier(node)).inserted else { return nil }
                    func value(_ selector: Selector) -> AnyObject? {
                        guard node.responds(to: selector) else { return nil }
                        return node.perform(selector)?.takeUnretainedValue()
                    }
                    if value(#selector(NSAccessibilityProtocol.accessibilityIdentifier)) as? String == id,
                       let rect = (node.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue {
                        return view.convert(panel.convertFromScreen(rect), from: nil)
                    }
                    for child in value(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [NSObject] ?? [] {
                        if let rect = find(child) { return rect }
                    }
                    return (node as? NSView)?.subviews.compactMap(find).first
                }
                guard let rect = find(view), !rect.isEmpty else { fatalError("Missing \(id)") }
                return rect
            }

            try await capture("snippet")
            let snippetSubmit = footerFrame("launcher-form-submit")
            guard let snippet = model.snippetForm else { throw CocoaError(.coderValueNotFound) }
            guard let scroll = snippet.editor?.enclosingScrollView else { throw CocoaError(.coderValueNotFound) }
            let editor = scroll.convert(scroll.bounds, to: view)
            precondition(abs(editor.minX - (size.width - 640) / 2) <= 1 && abs(editor.maxX - (size.width - 24) / 2) <= 1,
                         "The snippet editor should occupy the left half of the centered form")
            // Mounting the editor queues first-responder assignment, which in turn
            // queues the binding update. Drain both before simulating Tab.
            for _ in 0..<2 {
                await withCheckedContinuation { continuation in
                    DispatchQueue.main.async { continuation.resume() }
                }
            }
            let picker = SettingsChoicePresenter.shared
            precondition(press(kVK_ANSI_P, .command))
            precondition(picker.activeOverlay?.model.searchPlaceholder == L10n.text("搜索占位符或片段…", table: .snippets))
            picker.dismiss(animated: false)
            precondition(snippet.draft.enabled)
            precondition(!SnippetFormView(model: model, form: snippet).nodes.flatMap(\.inputs).contains { $0.id == "enabled" })
            precondition(press(kVK_Tab) && snippet.focusIndex == 1)
            try await capture("snippet-name")
            precondition(press(kVK_Tab, .shift) && snippet.focusIndex == 0)
            precondition(press(kVK_Escape) && model.activeForm == nil)
            model.activeForm = .script(ScriptForm(app: app, direct: false))
            try await capture("script")
            guard case .script(let active) = model.activeForm, let codeEditor = active.editor else { fatalError("Script editor") }
            active.draft.title = "Test"
            active.draft.script = "echo ok"
            active.draft.argumentPlaceholder = "value"
            try await Task.sleep(for: .milliseconds(150))
            let prompts = [L10n.text("名称"), "choice", "choice", L10n.text("别名"),
                           L10n.text("例如：输入要解析的网址"), "~", "script-choose-directory",
                           L10n.text("可选，仅在试跑时传入"), "script-test"]
            guard let editorPage = panel.editorDocumentProbe?.enclosingScrollView,
                  let inner = codeEditor.enclosingScrollView else { fatalError("Missing editor page") }
            let fixed = inner.convert(inner.bounds, to: nil)
            let point = NSPoint(x: fixed.midX, y: fixed.midY)
            func wheel(_ location: NSPoint) async throws {
                let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                    wheel1: -48, wheel2: 0, wheel3: 0)!
                precondition(panel.routeEditorWheel(NSEvent(cgEvent: event)!, at: location))
                try await Task.sleep(for: .milliseconds(150))
                precondition(inner.convert(inner.bounds, to: nil) == fixed && !panel.isVisible && !NSApp.isActive)
            }
            for x in [point.x, size.width / 2, size.width * 0.75, size.width - 4] {
                editorPage.contentView.scroll(to: .zero)
                try await wheel(NSPoint(x: x, y: point.y))
                precondition(editorPage.documentVisibleRect.minY > 0 && inner.documentVisibleRect.minY == 0, "Page wheel at \(x)")
            }
            active.draft.script = String(repeating: "echo ok\n", count: 100)
            try await Task.sleep(for: .milliseconds(180))
            inner.contentView.scroll(to: .zero)
            editorPage.contentView.scroll(to: .zero)
            try await wheel(point)
            precondition(inner.documentVisibleRect.minY > 0 && editorPage.documentVisibleRect.minY == 0, "Code wheel")
            active.draft.script = "echo ok"
            try await Task.sleep(for: .milliseconds(150))
            try await tour(codeEditor, prompts: prompts)
            active.draft.script = "#!/bin/sh\necho ok"
            try await Task.sleep(for: .milliseconds(120))
            var shebangPrompts = prompts
            shebangPrompts.remove(at: 1)
            try await tour(codeEditor, prompts: shebangPrompts)
            active.draft.script = "echo ok"
            try await Task.sleep(for: .milliseconds(120))
            try await key(kVK_Tab)
            try await key(kVK_Tab)
            let interpreter = panel.firstResponder as! SettingsChoiceAnchorView
            precondition(active.focus == .interpreter && interpreter.showsKeyboardFocusRing)
            try await key(kVK_Space)
            precondition(picker.activeOverlay?.model.selectedIndex == 0)
            let openInterpreter = picker.activeOverlay!.model
            precondition(openInterpreter.presentation == .anchoredSelect &&
                         openInterpreter.placement.menuRect.width == interpreter.bounds.width &&
                         openInterpreter.placement.menuRect.minY == openInterpreter.triggerRect.maxY + 6)
            try await key(kVK_DownArrow)
            try await key(kVK_Return)
            try await Task.sleep(for: .milliseconds(320))
            precondition(active.draft.interpreter == .bash && panel.firstResponder === interpreter && interpreter.showsKeyboardFocusRing)
            try await key(kVK_Tab)
            let output = panel.firstResponder as! SettingsChoiceAnchorView
            precondition(interpreter.bounds.size == CGSize(width: 308, height: 32) && output.bounds.size == interpreter.bounds.size)
            precondition(active.focus == .output && output !== interpreter && !interpreter.showsKeyboardFocusRing)
            try await key(kVK_Return)
            precondition(picker.activeOverlay != nil)
            try await key(kVK_Escape)
            try await Task.sleep(for: .milliseconds(320))
            precondition(panel.firstResponder === output && output.showsKeyboardFocusRing && picker.activeOverlay == nil)
            try await key(kVK_DownArrow)
            try await key(kVK_DownArrow)
            try await key(kVK_Space)
            try await Task.sleep(for: .milliseconds(320))
            precondition(active.draft.outputMode == .previewPanel && panel.firstResponder === output)
            let outside = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 10, y: 100), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1)!
            panel.sendEvent(outside)
            precondition(panel.firstResponder !== output && !output.showsKeyboardFocusRing)
            let scriptSubmit = footerFrame("launcher-form-submit")
            precondition(scriptSubmit.maxX == snippetSubmit.maxX)
            precondition(press(kVK_Escape) && model.activeForm == nil)
            // Exercise the disabled form without requesting permission or reading real events.
            app.calendarEnabled = false
            let day = ChatForm.date("2026-12-20")!
            let calendar = LauncherCalendar(.create, now: day.addingTimeInterval(12 * 3600))
            calendar.notes = "第一行\n第二行"
            model.activeForm = .calendar(calendar)
            try await capture("calendar")
            precondition(calendar.loadError == LauncherCalendar.disabledMessage && !calendar.canSubmit)
            func find(_ id: String, in root: NSView) -> NSView? {
                if root.identifier?.rawValue == id { return root }
                for child in root.subviews {
                    if let match = find(id, in: child) { return match }
                }
                return nil
            }
            for field in ["start-date", "start-time", "end-date", "end-time"] {
                let id = "calendar-" + field
                guard let marker = find("chat-form-picker-" + id, in: view) as? ChatFormControlMarker.MarkerView,
                      let open = marker.trigger else { throw CocoaError(.coderValueNotFound) }
                let resting = marker.convert(marker.bounds, to: nil)
                let trigger = panel.convertToScreen(resting)
                let originalResponder = panel.firstResponder
                open()
                try await capture(id)
                guard let child = panel.childWindows?.first as? FormPopoverPanel, let root = child.contentView,
                      let overlay = find("form-picker-overlay", in: root) else { throw CocoaError(.coderValueNotFound) }
                root.layoutSubtreeIfNeeded()
                let bounds = child.frame
                precondition(panel.childWindows?.count == 1 && child.parent === panel && !child.isVisible &&
                             child.styleMask.contains(.nonactivatingPanel) && !child.canBecomeKey && !child.canBecomeMain)
                precondition(marker.convert(marker.bounds, to: nil) == resting && bounds.minX == trigger.minX &&
                             trigger.minY - bounds.maxY == 6 && overlay.bounds.size == bounds.size,
                             "\(id) resting=\(resting) now=\(marker.convert(marker.bounds, to: nil)) trigger=\(trigger) panel=\(bounds) overlay=\(overlay.bounds) screen=\(screen)")
                precondition(child.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == appearance)
                print("\(id) trigger=\(trigger) panel=\(bounds) overflow=\(panel.frame.minY - bounds.minY)")
                if field.hasSuffix("date") {
                    precondition(bounds.size == CGSize(width: 276, height: 308))
                    let date = field == "start-date" ? "2026-12-21" : "2026-12-23"
                    guard let cell = find("chat-form-day-" + date, in: root) as? ChatFormControlMarker.MarkerView,
                          let select = cell.trigger else { throw CocoaError(.coderValueNotFound) }
                    let local = cell.convert(cell.bounds, to: nil)
                    let point = CGPoint(x: local.midX, y: local.midY)
                    let click = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                        timestamp: 0, windowNumber: child.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                    precondition(panel.containsFormPopover(child.convertPoint(toScreen: point)) &&
                                 FormPickerOverlayController.active?.handleLocalEvent(click, in: child) == false)
                    select()
                    precondition(ChatForm.dateString(field == "start-date" ? calendar.start : calendar.end) == date)
                    precondition(FormPickerOverlayController.active == nil && panel.firstResponder === originalResponder)
                    precondition(model.activeForm != nil && presentation.isPresented && blurs == 0)
                } else {
                    let minute = field == "start-time" ? 35 : 50
                    precondition(find("chat-form-unit-minute-\(minute)", in: root)?.accessibilityPerformPress() == true)
                    precondition(Calendar.current.component(.minute, from: field == "start-time" ? calendar.start : calendar.end) == minute)
                    try await key(kVK_Escape)
                }
                if field.hasPrefix("start") { precondition(calendar.end.timeIntervalSince(calendar.start) == 3600) }
                view.layoutSubtreeIfNeeded()
                precondition(child.parent == nil && child.contentView == nil && (panel.childWindows ?? []).isEmpty)
                precondition(marker.convert(marker.bounds, to: nil) == resting)
            }
            precondition(calendar.start == ChatForm.date("2026-12-21")!.addingTimeInterval(13 * 3600 + 35 * 60))
            precondition(calendar.end == ChatForm.date("2026-12-23")!.addingTimeInterval(14 * 3600 + 50 * 60))
            precondition(press(kVK_Return, .command) && !calendar.saving)
            await calendar.load(enabled: true) { request in
                .init(requestID: request.requestID, status: .completed, output: [
                    ["id": "work", "name": "工作", "account": "iCloud", "writable": true, "colorRGB": [1, 0.27, 0.23]],
                    ["id": "home", "name": "个人", "account": "iCloud", "writable": true, "isDefault": true,
                     "colorRGB": [0.15, 0.56, 1]]
                ])
            }
            try await capture("calendar-destination")
            func choice(in root: NSView) -> SettingsChoiceAnchorView? {
                if let anchor = root as? SettingsChoiceAnchorView { return anchor }
                for child in root.subviews {
                    if let anchor = choice(in: child) { return anchor }
                }
                return nil
            }
            guard let anchor = choice(in: view) else { throw CocoaError(.coderValueNotFound) }
            precondition(anchor.bounds.size == CGSize(width: 362, height: 32))
            anchor.scrollToVisible(anchor.bounds.insetBy(dx: 0, dy: -64))
            try await Task.sleep(for: .milliseconds(180))
            precondition(anchor.itemTitles == ["工作", "个人"] && anchor.selectedIndex == 1)
            anchor.openMenu()
            try await Task.sleep(for: .milliseconds(250))
            try await capture("calendar-destination-menu")
            guard let menu = SettingsChoicePresenter.shared.activeOverlay?.model else { throw CocoaError(.coderValueNotFound) }
            precondition(menu.options.allSatisfy { $0.image != nil } && menu.selectedIndex == 1)
            menu.onSelect(0)
            precondition(calendar.calendarID == "work" && menu.placement.menuRect.width == anchor.bounds.width)
            SettingsChoicePresenter.shared.dismiss(animated: false)
            calendar.calendarID = ""
            try await Task.sleep(for: .milliseconds(100))
            precondition(anchor.itemTitles.first == L10n.text("请选择日历"))
            await calendar.load(enabled: true) { request in
                let calendars: [JSONValue] = (0..<8).map { index in
                    ["id": .string("id-\(index)"), "name": .string("日历 \(index)"), "writable": true]
                }
                return .init(requestID: request.requestID, status: .completed, output: .array(calendars))
            }
            try await Task.sleep(for: .milliseconds(180))
            guard let longCalendar = choice(in: view) else { fatalError("Missing calendar choices") }
            longCalendar.openMenu()
            try await Task.sleep(for: .milliseconds(220))
            precondition(picker.activeOverlay?.model.searchable == true && longCalendar.itemTitles.count == 9)
            picker.dismiss(animated: false)
            precondition(press(kVK_Escape) && model.activeForm == nil)
            app.calendarEnabled = true
            let action = QuickActionForm(nil)
            model.activeForm = .quickAction(action)
            precondition(!action.canSubmit && model.snippetForm == nil)
            try await capture("action")
            func checkAction(_ draft: QuickActionForm) {
                let fields = FormKeyLoop.controls(in: view).compactMap { $0 as? SettingsChoiceAnchorView }
                let hidesModel = draft.draft.preset == .translate && app.preferences.quickActions.useAppleTranslation
                let count = (hidesModel ? 0 : 1) + (draft.draft.preset == .summarize ? 0 : 1)
                precondition(fields.count == count)
                let width: CGFloat = draft.draft.preset == .translate ? 362 : 308
                precondition(fields.allSatisfy { $0.bounds.size == CGSize(width: width, height: 32) })
            }
            checkAction(action)
            precondition(!press(kVK_Return))
            precondition(press(kVK_Return, .command) && model.activeForm != nil)
            precondition(press(kVK_Escape) && model.activeForm == nil)
            precondition(!app.preferences.quickActions.actions.contains { $0.id == action.draft.id })
            for item in app.preferences.quickActions.actions {
                let form = QuickActionForm(item)
                model.activeForm = .quickAction(form)
                precondition(form.canSubmit && form.draft.prompt == item.instructions)
                try await capture(item.id)
                checkAction(form)
                if form.draft.preset == .translate {
                    app.preferences.quickActions.useAppleTranslation.toggle()
                    try await Task.sleep(for: .milliseconds(120))
                    checkAction(form)
                    app.preferences.quickActions.useAppleTranslation.toggle()
                }
            }
            let link = QuicklinkForm()
            model.activeForm = .quicklink(link)
            try await capture("quicklink")
            var iconSelections = 0
            let grid = QuicklinkIconGrid(form: link) { iconSelections += 1 }
            precondition(link.iconSymbol == nil)
            grid.select("book")
            precondition(link.iconSymbol == "book" && iconSelections == 1)
            // The hover surface uses AppKit, so capture the grid in a hidden hosting view.
            let gridPanel = LauncherPanel()
            let gridView = NSHostingView(rootView: grid.background(Color(nsColor: .windowBackgroundColor)))
            gridPanel.setContentSize(gridView.fittingSize)
            gridPanel.contentView = gridView
            gridView.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            precondition(!gridPanel.isVisible && !NSApp.isActive)
            guard let bitmap = gridView.bitmapImageRepForCachingDisplay(in: gridView.bounds) else {
                throw CocoaError(.fileWriteUnknown)
            }
            gridView.cacheDisplay(in: gridView.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try png.write(to: URL(filePath: "build/quicklink-grid-\(appearance.rawValue).png"))
            grid.select("link")
            precondition(link.iconSymbol == nil && iconSelections == 2)
            guard let linkScroll = link.editor?.enclosingScrollView else { throw CocoaError(.coderValueNotFound) }
            let bounds = linkScroll.convert(linkScroll.bounds, to: view)
            precondition(abs(bounds.minX - editor.minX) <= 1 && abs(bounds.width - editor.width) <= 1)
            guard let trigger = tokenButton(in: view) else { preconditionFailure("Missing Quicklink placeholder button") }
            let triggerFrame = trigger.convert(trigger.bounds, to: nil)
            let textFrame = linkScroll.convert(linkScroll.bounds, to: nil)
            precondition(abs(triggerFrame.maxX - (textFrame.maxX - 8)) <= 1.5)
            precondition(abs(triggerFrame.maxY - textFrame.minY) <= 1.5)
            precondition(picker.activeOverlay == nil)
            precondition(!link.canSave(app) && link.nameError != nil && link.templateError != nil)
            precondition(press(kVK_Return, .command) && link.attemptedSave && model.activeForm != nil)
            try await capture("quicklink-errors")
            guard let linkEditor = link.editor else { throw CocoaError(.coderValueNotFound) }
            try await tour(linkEditor, prompts: [L10n.text("例如：Linear 搜索、项目目录", table: .commands),
                "choice", L10n.text("不能包含空格，不区分大小写。", table: .commands), L10n.text("输入或选择标签", table: .snippets)])
            try await key(kVK_Tab)
            try await key(kVK_Tab)
            let application = panel.firstResponder as! SettingsChoiceAnchorView
            // The catalog is loaded asynchronously. Navigate only after there is
            // an installed app below the system default, even on a cold build.
            for _ in 0..<200 where application.itemTitles.count < 2 {
                try await Task.sleep(for: .milliseconds(50))
                view.layoutSubtreeIfNeeded()
            }
            precondition(application.itemTitles.count > 1 && application.showsKeyboardFocusRing)
            try await key(kVK_Space)
            precondition(FormPickerOverlayController.active?.isOpen("quicklink-application") == true)
            // Exercise the return from the actual search editor, not just the opening transition.
            guard let appPanel = panel.childWindows?.first as? FormPopoverPanel else { fatalError("Missing app panel") }
            for _ in 0..<80 where !(appPanel.firstResponder is NSTextView) {
                try await Task.sleep(for: .milliseconds(25))
                view.layoutSubtreeIfNeeded()
            }
            precondition(appPanel.firstResponder is NSTextView && !application.showsKeyboardFocusRing)
            try await Task.sleep(for: .milliseconds(300))
            let appPicker = FormPickerOverlayController.active!
            let appRect = appPicker.selectRect!, appAnchor = appPicker.anchorRect!
            precondition(appRect.width == appAnchor.width && appAnchor.height == 32 && appRect.height <= 280)
            precondition(appRect.minY == appAnchor.maxY + 6 || appRect.maxY == appAnchor.minY - 6)
            func childScroll(in root: NSView) -> NSScrollView? {
                if let scroll = root as? NSScrollView { return scroll }
                return root.subviews.compactMap { childScroll(in: $0) }.first
            }
            guard let apps = childScroll(in: appPanel.contentView!),
                  let linkPage = panel.editorDocumentProbe?.enclosingScrollView else { fatalError("Missing application list") }
            if apps.documentView!.frame.height > apps.contentSize.height {
                let origin = linkPage.contentView.bounds.origin
                let rect = apps.convert(apps.bounds, to: nil)
                let before = apps.contentView.bounds.minY
                let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -3, wheel2: 0, wheel3: 0)!
                cg.location = CGPoint(x: rect.midX, y: NSScreen.screens[0].frame.maxY - rect.midY)
                apps.scrollWheel(with: NSEvent(cgEvent: cg)!)
                try await Task.sleep(for: .milliseconds(150))
                precondition(apps.contentView.bounds.minY > before && linkPage.contentView.bounds.origin == origin,
                             "App menu \(before) -> \(apps.contentView.bounds.minY), page \(origin) -> \(linkPage.contentView.bounds.origin), viewport \(rect)")
            }
            try await key(kVK_DownArrow)
            try await key(kVK_Return)
            precondition(FormPickerOverlayController.active == nil, "App menu stayed open after Return")
            precondition(panel.firstResponder === application, "After Return: \(String(describing: panel.firstResponder)) vs \(application)")
            precondition(!link.applicationPath.isEmpty, "Return did not select the next application")
            try await key(kVK_UpArrow)
            precondition(FormPickerOverlayController.active?.isOpen("quicklink-application") == true)
            try await key(kVK_Escape)
            precondition(FormPickerOverlayController.active == nil, "App menu stayed open after Escape")
            precondition(panel.firstResponder === application, "After Escape: \(String(describing: panel.firstResponder)) vs \(application)")
            precondition(application.showsKeyboardFocusRing)
            try await key(kVK_Space)
            guard let appMenu = FormPickerOverlayController.active else { preconditionFailure("Missing app menu") }
            precondition(!appMenu.handleLocalEvent(outside), "Swallowed outside click")
            precondition(!appMenu.isPresented && panel.firstResponder !== application && !application.showsKeyboardFocusRing)
            try await Task.sleep(for: .milliseconds(240))
            precondition(appMenu.sessionID == nil && find("form-picker-overlay", in: view) == nil)
            link.applicationPath = ""
            let savedLinks = app.preferences.quicklinks
            app.preferences.quicklinks = (0..<40).map {
                Quicklink(name: "Item \($0)", template: "https://example.com", tag: String(format: "分类 %02d", $0))
            }
            let combo = FormKeyLoop.controls(in: view).compactMap { $0 as? NSTextField }.first {
                $0.placeholderAttributedString?.string == L10n.text("输入或选择标签", table: .snippets)
            }!
            precondition(panel.makeFirstResponder(combo))
            try await Task.sleep(for: .milliseconds(350))
            guard let suggestions = FormPickerOverlayController.active, let listRect = suggestions.selectRect,
                  let comboRect = suggestions.anchorRect else { fatalError("Missing combo") }
            guard let comboPanel = suggestions.popover else { fatalError("Missing suggestions panel") }
            precondition(listRect.width == comboRect.width && listRect.height == SettingsChoiceLayout.maxMenuHeight &&
                         comboPanel.frame.size == listRect.size && comboPanel.parent === panel)
            let comboScreen = panel.convertToScreen(CGRect(x: comboRect.minX, y: size.height - comboRect.maxY,
                                                         width: comboRect.width, height: comboRect.height))
            precondition(comboPanel.frame == FormPopoverPanel.placement(trigger: comboScreen, size: listRect.size, screen: screen))
            func comboKey(_ code: Int) -> NSEvent {
                NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                 windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                                 isARepeat: false, keyCode: UInt16(code))!
            }
            precondition(!suggestions.handleLocalEvent(comboKey(kVK_Space)))
            let editorIME = combo.currentEditor() as! NSTextView
            editorIME.setMarkedText("分", selectedRange: NSRange(location: 1, length: 0),
                                    replacementRange: NSRange(location: 0, length: 0))
            precondition(editorIME.hasMarkedText() && !suggestions.handleLocalEvent(comboKey(kVK_Return)) &&
                         !suggestions.handleLocalEvent(comboKey(kVK_Escape)) && suggestions.isPresented)
            editorIME.insertText("", replacementRange: editorIME.markedRange())
            try await Task.sleep(for: .milliseconds(150))
            precondition(!editorIME.hasMarkedText() && link.tag.isEmpty)
            for _ in 0..<10 { try await key(kVK_DownArrow) }
            try await key(kVK_Return)
            try await Task.sleep(for: .milliseconds(200))
            precondition(link.tag == "分类 10" && suggestions.sessionID == nil && combo.currentEditor() === panel.firstResponder)
            link.tag = "新标签"
            try await Task.sleep(for: .milliseconds(250))
            precondition(find("plugin-combo-create", in: suggestions.popover!.contentView!) != nil && suggestions.selectRect?.height == 44)
            try await key(kVK_Return)
            try await Task.sleep(for: .milliseconds(200))
            precondition(link.tag == "新标签" && suggestions.sessionID == nil)
            link.tag = ""
            try await Task.sleep(for: .milliseconds(200))
            precondition(suggestions.isPresented)
            try await key(kVK_Escape)
            precondition(!suggestions.isPresented && model.activeForm != nil)
            panel.makeFirstResponder(linkEditor)
            app.preferences.quicklinks = savedLinks
            try await Task.sleep(for: .milliseconds(100))
            link.pasteClipboard(" \thttps://example.com/?q=\r\n")
            link.insert("{query}")
            precondition(link.template == "https://example.com/?q={query}" && link.templateError == nil)
            linkEditor.selectAll(nil)
            link.pasteClipboard("  ~/My Projects/Notes.txt\n")
            precondition(link.template == "~/My Projects/Notes.txt" && link.templateError == nil)
            linkEditor.selectAll(nil)
            link.insert("https://example.com/key?x=1")
            linkEditor.setSelectedRange((linkEditor.string as NSString).range(of: "key"))
            precondition(press(kVK_ANSI_P, .command))
            guard let menu = picker.activeOverlay?.model else { preconditionFailure("Missing Quicklink menu") }
            precondition(menu.presentation == .morph)
            precondition(menu.searchable && menu.placement.expandsUpward && !menu.placement.isScrollable)
            precondition(menu.selectedIndex == -1)
            precondition(menu.options.map(\.searchKeywords) == Quicklink.supportedPlaceholders)
            try await Task.sleep(for: .seconds(SettingsChoiceLayout.openFrameDelay + SettingsChoiceLayout.openAnimationDuration))
            try await capture("quicklink-placeholders")
            menu.searchQuery = "query"
            precondition(menu.filteredOptions.map(\.title) == [L10n.text("搜索词", table: .commands)])
            menu.onSelect(menu.filteredOptions[0].id)
            precondition(link.template == "https://example.com/{query}?x=1")
            precondition(menu.isClosing || picker.activeOverlay == nil)
            picker.dismiss(animated: false)
            link.name = " Search "
            for invalid in ["javascript:alert(1)", "https://example.org/a b", "~/../etc"] {
                link.template = invalid
                precondition(link.templateError != nil && !link.canSave(app))
            }
            link.iconSymbol = "book"
            link.applicationPath = "/Applications/Safari.app"
            link.template = "https://example.com/{query}"
            link.tag = "工作"
            link.keyword = "qlc"
            precondition(app.commandCoordinator.isSharedQuicklinkKeyword(link.keyword, excluding: link.id))
            try await capture("quicklink-shared")
            link.keyword = "bad keyword"
            precondition(link.keywordError(app) != nil && !link.canSave(app))
            precondition(press(kVK_Return, .command) && model.activeForm != nil)
            link.keyword = "Web"
            precondition(press(kVK_Return, .command) && model.activeForm == nil)
            guard let item = app.preferences.quicklinks.last else { throw CocoaError(.coderValueNotFound) }
            precondition(item.name == "Search" && item.keyword == "web" && item.iconSymbol == "book")
            precondition(WindowRoomHUD.shared.current?.message == L10n.text("已创建快速链接", table: .commands))
            let edit = QuicklinkForm(item)
            model.activeForm = .quicklink(edit)
            precondition(edit.iconSymbol == "book" && edit.applicationPath == link.applicationPath && edit.tag == "工作")
            try await capture("quicklink-edit")
            guard let editTrigger = tokenButton(in: view) else { preconditionFailure("Missing edit menu") }
            editTrigger.openMenu()
            precondition(picker.activeOverlay?.model.options.map(\.searchKeywords) == Quicklink.supportedPlaceholders)
            picker.dismiss(animated: false)
            edit.iconSymbol = nil
            edit.name = "Updated"
            precondition(press(kVK_Return, .command) && model.activeForm == nil)
            precondition(app.preferences.quicklinks.last?.id == item.id && app.preferences.quicklinks.last?.name == "Updated")
            precondition(app.preferences.quicklinks.last?.iconSymbol == nil)
            precondition(WindowRoomHUD.shared.current?.message == L10n.text("已保存快速链接", table: .commands))
            app.preferences.quicklinks.removeAll()
            app.preferences.windowManagementEnabled = true
            let room = WindowRoomCaptureForm(app: app, direct: false) {
                [WindowRoomCapturedWindow(id: "sample", bundleIdentifier: "com.apple.Safari",
                    applicationName: "Safari", applicationPath: "/Applications/Safari.app", windowTitle: "Asky",
                    frame: CGRect(x: 0, y: 0, width: 720, height: 900), display: .primary,
                    displayName: "Display", normalizedRect: .init(x: 0, y: 0, width: 0.5, height: 1),
                    isFullScreen: false, appRank: 0)]
            }
            model.activeForm = .capture(room)
            try await capture("room")
            precondition(room.canSave && room.selectedIDs == ["sample"])
            room.name = " Project "
            room.hideOtherWindows = true
            precondition(press(kVK_Return, .command) && model.activeForm == nil)
            precondition(app.preferences.windowRooms.last?.name == "Project")
            precondition(app.preferences.windowRooms.last?.hideOtherWindows == true)
            precondition(app.preferences.windowRooms.last?.items.count == 1)
            app.preferences.windowRooms.removeAll()

            let contact = ContactForm(direct: false)
            model.activeForm = .contact(contact)
            try await capture("contact")
            func descendants(_ node: NSView) -> [NSView] {
                [node] + node.subviews.flatMap { descendants($0) }
            }
            func choices() -> [SettingsChoiceAnchorView] {
                descendants(view).compactMap { $0 as? SettingsChoiceAnchorView }
            }
            func entryFrames() -> [CGRect] {
                let fields = descendants(view).compactMap { $0 as? NSTextField }.filter(\.isEditable)
                    .map { $0.convert($0.bounds, to: view) }
                let entries = contact.input.phones + contact.input.emails
                precondition(!entries.isEmpty && entries.count == choices().count)
                let nickname = fields.max { $0.width < $1.width }!
                return entries.map { entry in
                    let label = find("contact-label-\(entry.id)", in: view)!
                    let input = find("contact-input-\(entry.id)", in: view)!
                    let center = label.convert(label.bounds, to: view).midY
                    let top = choices().map { $0.convert($0.bounds, to: view) }.first { abs($0.midY - center) < 1 }!
                    let bottom = input.convert(input.bounds, to: view)
                    precondition(top.height == 32 && top.width == 362 && bottom.minY == top.maxY + 8)
                    precondition(top.minX == bottom.minX && top.width == bottom.width)
                    precondition(fields.contains { abs($0.midY - bottom.midY) < 2 && abs($0.maxX - nickname.maxX) < 1 },
                                 "Row actions must not reduce the width of contact fields")
                    return bottom
                }
            }
            let initial = choices()
            precondition(initial.count == 2)
            let phone = initial.first { $0.itemTitles.contains(L10n.text("手机")) }!
            let email = initial.first { !$0.itemTitles.contains(L10n.text("手机")) }!
            let firstFrame = phone.convert(phone.bounds, to: view)
            let inputs = entryFrames()
            precondition(inputs.count == 2)
            phone.selectItem(at: 2)
            email.selectItem(at: 1)
            precondition(contact.input.phones[0].label == .work && contact.input.emails[0].label == .work)
            contact.input.phones.append(.init(.mobile))
            contact.input.emails.append(.init(.home))
            try await capture("contact-multiple")
            let expanded = entryFrames()
            precondition(expanded.count == 4 && phone.convert(phone.bounds, to: view) == firstFrame)
            precondition(expanded.allSatisfy { $0.minX == inputs[0].minX && $0.width == inputs[0].width })
            guard let scroll = phone.enclosingScrollView, let document = scroll.documentView else {
                throw CocoaError(.coderValueNotFound)
            }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, document.bounds.height - scroll.contentSize.height)))
            try await capture("contact-bottom")
            precondition(scroll.documentVisibleRect.maxY >= document.bounds.maxY - 1)
            scroll.contentView.scroll(to: .zero)
            contact.input.phones.removeFirst()
            contact.input.emails.removeFirst()
            try await capture("contact-removed")
            precondition(entryFrames() == inputs && choices().allSatisfy { $0.selectedIndex == 0 })
            contact.input.phones.removeAll()
            try await capture("contact-email-only")
            let emailOnly = entryFrames()
            precondition(emailOnly.count == 1 && emailOnly[0].minX == inputs[0].minX && emailOnly[0].width == inputs[0].width)
            contact.input.emails.removeAll()
            try await capture("contact-empty")
            precondition(choices().isEmpty)
            contact.input.phones.append(.init(.mobile))
            contact.input.emails.append(.init(.home))
            try await capture("contact-restored")
            precondition(entryFrames() == inputs && choices().count == 2)
            precondition(press(kVK_Escape) && model.activeForm == nil)
            let record = PluginItemForm(plugin: plugin, list: list, original: nil, direct: false)
            model.activeForm = .pluginItem(record)
            try await capture("plugin-item")
            precondition(choices().count == 1 && choices()[0].bounds.width == 362)
            choices()[0].selectItem(at: 1)
            precondition(record.values["style"]?.stringValue == choices()[0].itemTitles[1])
            let beforeCount = record.nodes.count
            record.values["details"] = .bool(false)
            try await capture("plugin-item-details")
            precondition(record.nodes.count == beforeCount - 1 && choices().count == 1)
            record.values["details"] = .bool(true)
            try await capture("plugin-item-restored")
            precondition(record.nodes.count == beforeCount && choices().count == 1)
            model.reset()
            precondition(model.activeForm == nil)

            // Host the plugin page directly so the fixture never starts a plugin process.
            let page = try JSONDecoder().decode(PluginPage.self, from: Data(#"""
            {"type":"form","fields":[{"id":"columns","type":"columns","label":"","children":[
              {"id":"body","type":"editor","label":"正文"},
              {"id":"group","type":"group","label":"","children":[
                {"id":"mode","type":"select","label":"选择","options":["A","A much longer name for the second option"]},
                {"id":"kind","type":"select","label":"类别","options":["B","C"]}]}]}]}
            """#.utf8))
            let session = PluginUISession(command, model: model)
            session.values["mode"] = ""
            session.focusedField = "mode"
            view = NSHostingView(rootView: PluginFormView(model: model, session: session, page: page)
                .overlayPreferenceValue(LauncherAppMenuAnchorKey.self) { anchor in
                    if let anchor {
                        LauncherAppMenuOverlay(anchor: anchor, isPresented: .constant(false),
                            actions: .standard(app: app, beforeOpen: {}), onWillOpen: {}, onMenuFrameChange: { _ in })
                    }
                })
            panel.contentView = view
            try await capture("plugin-form")
            let pluginChoices = choices().sorted { $0.itemTitles[0] < $1.itemTitles[0] }
            precondition(pluginChoices.count == 2 && pluginChoices.allSatisfy { $0.bounds.size == CGSize(width: 308, height: 32) })
            let mode = pluginChoices[0]
            precondition(mode.selectedIndex == -1, "Unexpected plugin selection \(mode.selectedIndex)")
            precondition(panel.firstResponder === mode,
                         "Initial plugin focus \(String(describing: panel.firstResponder)) for \(String(describing: session.focusedField))")
            mode.openMenu()
            try await Task.sleep(for: .milliseconds(250))
            guard let pluginMenu = picker.activeOverlay?.model else { fatalError("Missing plugin menu") }
            precondition(pluginMenu.searchable && pluginMenu.placement.menuRect.width == 308)
            pluginMenu.onSelect(1)
            try await Task.sleep(for: .milliseconds(240))
            precondition(session.values["mode"] == mode.itemTitles[1] && mode.bounds.width == 308)
            precondition(mode.focusFromKeyboard())
            precondition(FormKeyLoop.move(in: panel, controls: pluginChoices, backwards: false))
            try await Task.sleep(for: .milliseconds(100))
            precondition(panel.firstResponder === pluginChoices[1] && session.focusedField == "kind")
            precondition(FormKeyLoop.move(in: panel, controls: pluginChoices, backwards: true))
            try await Task.sleep(for: .milliseconds(100))
            precondition(panel.firstResponder === mode && session.focusedField == "mode")
        }
        precondition(dismissed == 6)
        let new = QuickActionForm(nil)
        model.activeForm = .quickAction(new)
        new.draft.name = " Mail "
        new.draft.prompt = " Preserve names. "
        new.draft.alias = " maildraft "
        precondition(press(kVK_Return, .command) && model.activeForm == nil && dismissed == 7)
        guard let saved = app.preferences.quickActions.active(new.draft.id) else { throw CocoaError(.coderValueNotFound) }
        precondition(saved.name == "Mail" && saved.prompt == "Preserve names." && saved.alias == "maildraft")
        let editing = QuickActionForm(saved)
        model.activeForm = .quickAction(editing)
        editing.draft.alias = String(repeating: "x", count: 513)
        precondition(press(kVK_Return, .command) && editing.error != nil && model.activeForm != nil)
        editing.draft.alias = "editmail"
        precondition(press(kVK_Return, .command) && app.preferences.quickActions.active(saved.id)?.alias == "editmail")
        let preset = app.preferences.quickActions.actions.first { $0.preset == .rewrite }!
        let rewrite = QuickActionForm(preset)
        model.activeForm = .quickAction(rewrite)
        rewrite.draft.alias = "bad alias"
        precondition(press(kVK_Return, .command) && rewrite.error != nil && model.activeForm != nil)
        rewrite.draft.alias = "editmail"
        precondition(press(kVK_Return, .command) && app.preferences.quickActions.active(preset.id)?.alias == "editmail")
        model.editSnippet(nil, direct: true)
        precondition(press(kVK_Escape) && dismissed == 10)
        precondition(QuickActionBubble.radius == LauncherLayout.shellCornerRadius)

        model.isPresented = true
        model.query = "scrc"
        guard let create = model.results.first(where: { $0.target.identifier == "script-create" }) else {
            throw CocoaError(.coderValueNotFound)
        }
        model.execute(create, action: .open)
        guard case .script(let script) = model.activeForm, !script.direct else { throw CocoaError(.coderValueNotFound) }
        script.draft.title = "Draft"
        func checkTabOrder(_ order: [ScriptForm.Field]) {
            precondition(script.focus == .source)
            for next in order + [.source] {
                precondition(press(kVK_Tab) && script.focus == next)
            }
            for previous in order.reversed() + [.source] {
                precondition(press(kVK_Tab, .shift) && script.focus == previous)
            }
        }
        script.draft.script = "echo OK"
        checkTabOrder([.name, .interpreter, .output, .alias, .hint, .directory])
        script.draft.script = "#!/bin/sh\necho OK"
        checkTabOrder([.name, .output, .alias, .hint, .directory])
        script.draft.argumentPlaceholder = "Value"
        script.draft.script = "#!/usr/bin/env python3\nimport sys\nprint(sys.argv[1])"
        checkTabOrder([.name, .output, .alias, .hint, .directory, .argument])
        script.draft.script = #"printf '%s' "$1""#
        checkTabOrder([.name, .interpreter, .output, .alias, .hint, .directory, .argument])
        script.argument = "a & b"
        script.test()
        for _ in 0..<100 where script.testing { try await Task.sleep(for: .milliseconds(50)) }
        precondition(script.output == "a & b" && app.scriptCommands.isEmpty)
        script.alias = "bad keyword"
        precondition(press(kVK_Return, .command) && script.error != nil && app.scriptCommands.isEmpty)
        script.alias = "scriptdraft"
        precondition(press(kVK_Return, .command) && model.activeForm == nil && model.query == "scrc" && dismissed == 10)
        guard let savedScript = app.scriptCommands.first else { throw CocoaError(.coderValueNotFound) }
        precondition(app.preferences.scriptAliases[savedScript.id.uuidString] == "scriptdraft")
        let direct = ScriptForm(app: app, editing: savedScript, direct: true)
        model.activeForm = .script(direct)
        precondition(direct.argument.isEmpty && direct.alias == "scriptdraft")
        var changed = savedScript
        changed.script = "#!/opt/local/bin/lua -v\nprint(42)"
        try app.scriptStore.upsert(changed)
        precondition(press(kVK_Return, .command) && direct.error != nil)
        precondition(press(kVK_Escape) && dismissed == 11)
        precondition(Keychain.systemOperationCount == 0)
    }
}

import AppKit
@testable import AgentHost
import Contracts
import DirectActions
import LocalStore
import Metal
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
    static func actionMenus(_ app: AppModel, target: URL) async throws {
        NSApp.finishLaunching()
        let local = ModelProfile.local(.codex, model: LocalAIModel("local-fixture"))
        ModelProfileEditorDialog.offlineFixture = ("local-fixture", "synthetic")
        defer {
            ModelProfileEditorDialog.offlineFixture = nil
            ActionMenuMeasurement.record = nil
        }
        app.modelProfileCatalog = ModelProfileCatalog(profiles: [local], activeID: local.id)
        let script = ScriptCommand(title: "提取网址信息", script: "echo OK")
        try app.scriptStore.upsert(script)
        app.preferences.scriptAliases[script.id.uuidString] = "urlp"
        app.reloadScriptCommands()
        app.upsertSnippet(Snippet(name: "工作邮箱", content: "hello@example.com", keyword: ";mail"))
        app.preferences.quicklinks = [Quicklink(name: "项目文档", template: "https://example.com/docs", keyword: "docs")]
        let tabs: [SettingsTab] = [.model, .scriptCommands, .snippets, .quicklinks, .quickActions]
        var frames = [String: CGRect]()
        ActionMenuMeasurement.record = { frames[$0] = $1 }
        var comparisons = [[NSBitmapImageRep]]()
        for scheme in [ColorScheme.light, .dark] {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            app.preferences.appearance = scheme == .dark ? "dark" : "light"
            var normal = [NSBitmapImageRep](), hovered = [NSBitmapImageRep]()
            for tab in tabs {
                app.settingsRouter.selectTab(tab)
                // Hold the page behind the window overlay at a single neutral color.
                // Native glass otherwise picks up different controls behind each row.
                let content = SettingsView(app: app).environment(\.previewRecordActions, true)
                    .overlay { Color(white: scheme == .light ? 0.97 : 0.10).allowsHitTesting(false) }
                let page = mount(content, scheme, width: 608, height: 896)
                defer { SettingsMoreMenuPresenter.shared.dismiss(animated: false); page.close() }
                _ = try await snapshot(page)
                let titles = [tab == .model ? L10n.text("检查模型能力") : L10n.text("编辑"), L10n.text("删除")]
                guard let anchor = descendants(SettingsMoreMenuAnchorView.self, in: page.contentView!)
                    .first(where: { $0.itemTitles == titles }) else { fatalError("Missing \(tab) menu") }
                frames.removeAll()
                anchor.openMenu()
                guard let overlay = SettingsMoreMenuPresenter.shared.activeOverlay,
                      let last = overlay.model.entries.last, last.isSelectable else { fatalError("Menu did not open") }
                let menu = overlay.model
                try await Task.sleep(for: .milliseconds(350))
                let before = try await snapshot(page)
                let rect = menu.placement.menuRect
                let pad = SettingsChoiceLayout.menuPadding
                precondition(pad == 6 && SettingsChoiceLayout.menuCornerRadius == SettingsChoiceLayout.rowCornerRadius + pad)
                let rows = titles.map { frames["row-" + $0]! }
                precondition(menu.menuRows == AgentMenuLayout.rows && rect.width == AgentMenuLayout.width)
                precondition(rows.allSatisfy { $0.height == AgentMenuLayout.rowHeight })
                let icons = titles.map { frames["icon-" + $0]! }
                let texts = titles.map { frames["text-" + $0]! }
                precondition(rows.allSatisfy { $0.minX == pad && rect.width - $0.maxX == pad })
                precondition(rows[0].minY == pad && rect.height - rows[1].maxY == pad)
                precondition(icons.allSatisfy { $0.minX == 16 && $0.size == CGSize(width: 16, height: 16) })
                precondition(texts.allSatisfy { $0.minX == 40 })
                menu.hover(last.id, inSubmenu: false)
                let after = try await snapshot(page)
                precondition(menu.hoveredID == last.id && !menu.keyboardNavigationActive)
                func crop(_ image: NSBitmapImageRep) -> NSBitmapImageRep {
                    let area = CGRect(x: round(rect.minX * 2), y: round(rect.minY * 2),
                                      width: rect.width * 2, height: rect.height * 2)
                    let result = NSBitmapImageRep(cgImage: image.cgImage!.cropping(to: area)!)
                    result.size = rect.size
                    return result
                }
                let a = crop(before), b = crop(after)
                normal.append(menuTile(a, tab: tab, scheme: scheme, hover: false))
                hovered.append(menuTile(b, tab: tab, scheme: scheme, hover: true))
                checkMenuInk(a, b, icons: icons, texts: texts, scheme: scheme, tab: tab)
            }
            comparisons += [normal, hovered]
        }
        try save(comparisons, to: target.appending(path: "menus-unified-light-dark@2x.png"))
        try await quickActionRecords(app, target: target)
    }

    private final class QuickActionConfirmation: AppDialogPresenting {
        var count = 0
        func present(_ alert: NSAlert, for owner: NSWindow?) async -> NSApplication.ModalResponse {
            precondition(owner?.isVisible == false && alert.informativeText == QuickAction.Preset.grammar.title)
            precondition(alert.buttons.map(\.title) == [L10n.text("删除"), L10n.text("取消")])
            precondition(!alert.buttons.contains(where: \.hasDestructiveAction))
            count += 1
            return count == 1 ? .alertSecondButtonReturn : .alertFirstButtonReturn
        }
        func dismiss(_ alert: NSAlert) {}
    }

    private static func quickActionRecords(_ app: AppModel, target: URL) async throws {
        let width = LauncherLayout.toolbarWidth + 32
        var lists = [NSBitmapImageRep](), menus = lists, editors = lists, fields = lists
        func crop(_ image: NSBitmapImageRep, top: CGFloat, height: CGFloat) -> NSBitmapImageRep {
            let area = CGRect(x: 0, y: round(top * 2), width: width * 2, height: height * 2)
            let part = NSBitmapImageRep(cgImage: image.cgImage!.cropping(to: area)!)
            precondition(part.pixelsHigh == Int(height * 2))
            part.size = CGSize(width: width, height: height)
            return part
        }
        app.settingsRouter.selectTab(.quickActions)
        for scheme in [ColorScheme.light, .dark] {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            app.preferences.appearance = scheme == .dark ? "dark" : "light"
            app.preferences.quickActions = QuickActionSettings()
            app.preferences.quickActions.actions.append(QuickAction(name: "邮件润色", prompt: "润色邮件", alias: "mail"))
            let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false,
                                      clipboardTextProvider: { "" })
            app.onOpenLauncherForm = { model.activeForm = $0 }
            let page = mount(SettingsView(app: app).environment(\.previewRecordActions, true),
                             scheme, width: width, height: 880)
            defer { page.close(); app.onOpenLauncherForm = nil }
            let list = try await snapshot(page)
            let root = page.contentView!
            func rect(_ view: NSView) -> CGRect { view.convert(view.bounds, to: root) }
            let buttons = descendants(SettingsMoreMenuAnchorView.self, in: root)
                .sorted { rect($0).midY < rect($1).midY }
            let boxes = frames(page, role: .checkBox)
            let selectors = descendants(SettingsChoiceAnchorView.self, in: root).map(rect)
            let recorders = descendants(HotKeyRecorderField.self, in: root).map(rect)
            let aliases = descendants(NSTextField.self, in: root).filter(\.isEditable).map(rect)
            precondition(buttons.count == app.preferences.quickActions.actions.count)
            let first = rect(buttons[0])
            let rail = width - SettingsMetrics.contentHorizontalPadding - SettingsMetrics.rowHorizontalPadding
            precondition(abs(first.midX + SettingsMetrics.rowActionGlyphSize / 2 - rail) <= 0.5)
            for (index, button) in buttons.enumerated() {
                let more = rect(button)
                func sameRow(_ frame: CGRect) -> Bool { abs(frame.midY - more.midY) < 2 }
                precondition(button.itemTitles == [L10n.text("编辑"), L10n.text("删除")])
                // Each 56 pt row is separated by a one-pixel divider at 2x.
                precondition(abs(more.midY - first.midY - CGFloat(index) * 56.5) <= 0.5 && more.maxX == first.maxX)
                precondition(!(boxes + selectors).contains(where: sameRow))
                let alias = aliases.first(where: sameRow)!, recorder = recorders.first(where: sameRow)!
                precondition(alias.maxX < recorder.minX && recorder.maxX < more.minX)
                print("QUICK ROW", scheme, index, alias, recorder, more)
            }
            let top = first.midY - 116
            lists.append(crop(list, top: 0, height: top.rounded() + 382))
            buttons[1].openMenu()
            let opened = try await snapshot(page)
            guard let menu = SettingsMoreMenuPresenter.shared.activeOverlay?.model else { fatalError("Missing menu") }
            precondition(menu.entries.compactMap(\.title) == buttons[1].itemTitles)
            precondition(menu.entries.compactMap(\.icon) == ["edit-3", "trash"])
            menus.append(crop(opened, top: top, height: 382))
            menu.onInvoke(menu.entries[0].id)
            guard case .quickAction(let form) = model.activeForm, form.draft.preset == .rewrite else {
                fatalError("Edit did not open the selected preset")
            }
            let state = LauncherPresentationState()
            state.isPresented = true
            state.hasExpanded = true
            model.isPresented = true
            let view = LauncherView(model: model, presentation: state)
                .frame(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
                .background(SolidWindowPalette.settingsDialogBackground(scheme),
                            in: RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius))
            let launcher = mount(view, scheme, width: width, height: LauncherLayout.expandedHeight + 32)
            defer { launcher.close() }
            let editor = try await snapshot(launcher)
            editors.append(editor)
            fields.append(crop(editor, top: 0, height: 300))
            precondition(choices(launcher).count == 2)
            let output = descendants(SettingsChoiceAnchorView.self, in: launcher.contentView!).first {
                $0.itemTitles == [L10n.text("预览"), L10n.text("替换", table: .quickActions)]
            }!
            precondition(output.selectedIndex == 0 && output.focusFromKeyboard() && output.showsKeyboardFocusRing)
            output.openMenu()
            guard let choice = SettingsChoicePresenter.shared.activeOverlay?.model else { fatalError("Missing output menu") }
            choice.onSelect(1)
            try await Task.sleep(for: .milliseconds(300))
            precondition(form.draft.replace && !output.showsKeyboardFocusRing)
            precondition(app.preferences.quickActions.active("rewrite")?.replacesSelection == false)
            form.submit(model)
            precondition(app.preferences.quickActions.active("rewrite")?.replacesSelection == true)
            let previous = AppDialog.presenter
            let confirmation = QuickActionConfirmation()
            AppDialog.presenter = confirmation
            defer { AppDialog.presenter = previous }
            for count in 1...2 {
                buttons[0].openMenu()
                guard let actions = SettingsMoreMenuPresenter.shared.activeOverlay?.model else { fatalError("Missing actions") }
                actions.onInvoke(actions.entries.last!.id)
                try await Task.sleep(for: .milliseconds(300))
                precondition(confirmation.count == count)
                precondition((app.preferences.quickActions.active("grammar") == nil) == (count == 2))
            }
        }
        try save([lists, menus, editors], to: target.appending(path: "quick-actions-light-dark@2x.png"))
        try save([menus, fields], to: target.appending(path: "quick-actions-closeup-1to1@2x.png"))
    }

    /// Caption each 2x crop in the comparison sheet without adding labels to the app.
    private static func menuTile(_ image: NSBitmapImageRep, tab: SettingsTab,
                                 scheme: ColorScheme, hover: Bool) -> NSBitmapImageRep {
        let tile = bitmap(CGSize(width: AgentMenuLayout.width + 32, height: 144))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: tile)
        NSColor(white: scheme == .light ? 0.97 : 0.10, alpha: 1).setFill()
        NSRect(origin: .zero, size: tile.size).fill()
        let caption = (tab.title + (hover ? "  /  Hover" : "  /  Default")) as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: ThemeColor.kTextSubtle.nsColor(for: scheme)
        ]
        caption.draw(at: CGPoint(x: floor((tile.size.width - caption.size(withAttributes: attributes).width) / 2),
                                 y: 114), withAttributes: attributes)
        let origin = CGPoint(x: (tile.size.width - image.size.width) / 2, y: 14)
        // Only omit the cut-off shadow outside the menu in the contact sheet.
        let bounds = CGRect(origin: origin, size: image.size)
        let radius = SettingsChoiceLayout.menuCornerRadius
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).addClip()
        NSGraphicsContext.current!.cgContext.draw(image.cgImage!, in: bounds)
        return tile
    }

    private static func checkMenuInk(_ normal: NSBitmapImageRep, _ hovered: NSBitmapImageRep,
                                     icons: [CGRect], texts: [CGRect], scheme: ColorScheme, tab: SettingsTab) {
        // Use the strongest ink in each glyph, ignoring antialiasing coverage at its edges.
        func ink(_ image: NSBitmapImageRep, _ box: CGRect) -> [Int] {
            var best = [Int](), contrast = 0, red = 0
            for y in Int(box.minY * 2)..<Int(box.maxY * 2) {
                for x in Int(box.minX * 2)..<Int(box.maxX * 2) {
                    let color = image.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                    let rgb = [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
                    let strength = scheme == .light ? 255 - rgb[1] : rgb[1]
                    if strength > 60 && rgb[0] > max(rgb[1], rgb[2]) { red += 1 }
                    if strength > contrast { best = rgb; contrast = strength }
                }
            }
            precondition(contrast > 140 && red == 0, "\(tab) \(scheme) \(box) ink=\(best) red=\(red)")
            return best
        }
        for image in [normal, hovered] {
            let colors = (icons + texts).map { ink(image, $0) }
            print("MENU", tab, scheme, image === hovered ? "hover" : "normal", icons.map(\.minX), texts.map(\.minX), colors, "red=0")
            // Match exactly at rest. Only the hover backing changes the composited ink.
            let tolerance = image === hovered ? 2 : 0
            for i in [0, 2] {
                precondition(zip(colors[i], colors[i + 1]).allSatisfy { abs($0 - $1) <= tolerance }, "\(colors)")
            }
            precondition(zip(colors[0], colors[2]).allSatisfy { abs($0 - $1) <= 2 }, "\(colors)")
        }
        let y = Int(icons[1].midY * 2)
        let changed = (0..<normal.pixelsWide).filter {
            let before = normal.colorAt(x: $0, y: y)!.usingColorSpace(.sRGB)!
            let after = hovered.colorAt(x: $0, y: y)!.usingColorSpace(.sRGB)!
            return abs(before.greenComponent - after.greenComponent) * 255 > 5
        }
        precondition(changed.first == 12 && changed.last == normal.pixelsWide - 13, "Hover bounds \(changed)")
    }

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

    private static func checkDialogKeys(_ app: AppModel) async throws {
        let window = SettingsEditingWindow(contentRect: CGRect(x: 0, y: 0, width: 680, height: 580),
                                           styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var closed = false
        let dialog = SettingsDialogOverlay(content: AnyView(ModelProfileEditorDialog(
            app: app, initialProfileID: nil, onSaved: { _ in preconditionFailure() }, close: { closed = true })))
        let root = window.contentView!
        dialog.frame = root.bounds
        root.addSubview(dialog)
        _ = try await snapshot(window)
        let fields = dialog.keyControls
        let inputs = fields.filter { $0 is SettingsChoiceAnchorView || $0 is NSTextField }
        precondition(inputs.first is SettingsChoiceAnchorView && inputs.last is NSTextField, "Dialog fields \(inputs)")
        precondition(fields.filter { $0 is SettingsChoiceAnchorView }.count >= 2)
        func send(_ code: UInt16, backwards: Bool = false) async throws {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: backwards ? .shift : [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code)!
            if SettingsChoicePresenter.shared.activeOverlay != nil { NSApp.sendEvent(event) }
            else { window.sendEvent(event) }
            try await Task.sleep(for: .milliseconds(80))
            precondition(!closed && !window.isVisible && !NSApp.isActive)
        }
        precondition(window.makeFirstResponder(dialog))
        for reverse in [false, true] {
            let order = reverse ? Array(fields.dropLast().reversed()) : fields
            for target in order {
                try await send(48, backwards: reverse)
                precondition(window.firstResponder === target || (target as? NSTextField)?.currentEditor() === window.firstResponder)
            }
        }
        for _ in 0..<fields.firstIndex(of: inputs[0])! { try await send(48) }
        try await send(49)
        precondition(SettingsChoicePresenter.shared.activeOverlay != nil)
        try await send(53)
        try await Task.sleep(for: .milliseconds(300))
        precondition(SettingsChoicePresenter.shared.activeOverlay == nil && window.firstResponder === inputs[0])
        let choice = inputs[0] as! SettingsChoiceAnchorView
        precondition(choice.showsKeyboardFocusRing)
        window.sendEvent(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 8, y: 8), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1)!)
        precondition(!closed && window.firstResponder !== choice && !choice.showsKeyboardFocusRing)
    }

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

    /// NSTextField only reports the inner text area. Locate the painted strokes on both sides.
    private static func fieldEdges(_ field: NSTextField, in root: NSView, image: NSBitmapImageRep) -> CGRect {
        let text = field.convert(field.bounds, to: root)
        let y = Int(text.midY * 2)
        func brightness(_ x: Int) -> CGFloat {
            image.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!.brightnessComponent
        }
        let left = Int(text.minX * 2), right = Int(text.maxX * 2)
        let trailing = (field.placeholderAttributedString?.string ?? field.placeholderString) == "~" ? 152 : 32
        let reference = brightness(left - 32)
        guard let start = (left - 32..<left).first(where: { abs(brightness($0) - reference) > 0.08 }),
              let end = (right..<right + trailing).last(where: { abs(brightness($0) - reference) > 0.08 }) else {
            fatalError("Missing field stroke near \(text)")
        }
        return CGRect(x: CGFloat(start) / 2, y: text.minY, width: CGFloat(end + 1 - start) / 2, height: text.height)
    }

    /// Asky hides the native scroller. Measure the real overlay by comparing the same offset before and after fade.
    private static func checkIndicator(_ scroll: NSScrollView, in window: NSWindow, fields: [CGRect],
                                       visible: NSBitmapImageRep, idle: NSBitmapImageRep) {
        let root = window.contentView!
        let viewport = scroll.convert(scroll.bounds, to: root)
        let native = scroll.verticalScroller.map { $0.convert($0.bounds, to: root) }
        if scroll.hasVerticalScroller, let native {
            precondition(fields.allSatisfy { native.minX >= $0.maxX + 4 })
        }
        let columns = (Int((viewport.maxX - 24) * 2)..<Int(viewport.maxX * 2)).filter { x in
            var count = 0
            for y in max(0, Int(viewport.minY * 2))..<min(visible.pixelsHigh, Int(viewport.maxY * 2)) {
                let a = visible.bitmapData![y * visible.bytesPerRow + x * 4]
                let b = idle.bitmapData![y * idle.bytesPerRow + x * 4]
                if abs(Int(a) - Int(b)) > 8 { count += 1 }
            }
            return count >= 24
        }
        guard let first = columns.first, let last = columns.last else { fatalError("Missing visible thumb \(viewport)") }
        let minX = CGFloat(first) / 2, maxX = CGFloat(last + 1) / 2
        precondition(maxX - minX == ScrollIndicatorStyle.thickness && !fields.isEmpty)
        precondition(viewport.width == LauncherLayout.toolbarWidth && viewport.midX == root.bounds.midX)
        precondition(viewport.maxX - maxX == GlassWindowLayout.edgeInset && !scroll.hasVerticalScroller)
        precondition(fields.allSatisfy { minX >= $0.maxX + 4 }, "Overlap \(fields) vs \(minX)")
        if fields.count == 5 {
            precondition(fields.allSatisfy { $0.maxX == 711 } && minX == 754 && maxX == 758)
            let thumbRows = (0..<visible.pixelsHigh).filter { row in
                let a = visible.bitmapData![row * visible.bytesPerRow + (first + 2) * 4]
                let b = idle.bitmapData![row * idle.bytesPerRow + (first + 2) * 4]
                return abs(Int(a) - Int(b)) > 8
            }
            precondition(CGFloat(thumbRows.first!) / 2 >= viewport.minY + LauncherLayout.secondaryHeaderHeight)
            precondition(CGFloat(thumbRows.last!) / 2 < viewport.maxY - LauncherLayout.actionBarHeight)
        }
        print("INDICATOR", viewport, "native", scroll.hasVerticalScroller, native as Any,
              "fields", fields.map(\.maxX), "thumb", minX, maxX)
    }

    /// Sample both horizontal strokes (including rounded corners) in the composited 2x render.
    /// A fitting left editor must not inherit any opacity or filter from the right viewport.
    private static func checkSticky(_ editor: NSScrollView, in root: NSView, fixed: CGRect, viewport: CGRect,
                                    offset: CGFloat, image: NSBitmapImageRep, reference: NSBitmapImageRep) {
        let rect = editor.convert(editor.bounds, to: root)
        precondition(rect == fixed && rect.maxX < viewport.midX && editor.enclosingScrollView == nil)
        let bottom = viewport.maxY - LauncherLayout.actionBarHeight - LauncherLayout.editorVerticalInset
        let xs = Int(rect.minX * 2)..<Int(rect.maxX * 2)
        for edge in [rect.minY, bottom] {
            let line = Int(edge * 2)
            let rows = (line - 6)..<(line + 6)
            let sample = rows.map { row in
                Int(image.colorAt(x: Int(rect.midX * 2), y: row)!.usingColorSpace(.sRGB)!.brightnessComponent * 255)
            }
            precondition(image.bitsPerPixel == 32 && reference.bitsPerPixel == 32)
            precondition(sample.max()! - sample.min()! > 8, "Missing stroke at \(edge): \(sample)")
            for y in rows {
                let a = image.bitmapData!.advanced(by: y * image.bytesPerRow + xs.lowerBound * 4)
                let b = reference.bitmapData!.advanced(by: y * reference.bytesPerRow + xs.lowerBound * 4)
                precondition(memcmp(a, b, xs.count * 4) == 0, "Changed editor edge at row \(y), offset \(offset)")
            }
        }
        print("STICKY", offset, "editor", rect, "chrome", rect.minY, bottom, "viewport", viewport)
    }

    private static func checkOtherColumns(_ model: LauncherModel, scheme: ColorScheme) async throws {
        let form = SnippetForm(editing: nil)
        let snippet = SnippetFormView(model: model, form: form)
        let single = LauncherFormLayout(error: nil, cancel: {}, submit: {}) {
            PluginFields(nodes: (0..<8).map { PluginPage.Field("item\($0)", "text", "Item \($0)") },
                         focused: .constant(nil), binding: { _ in .constant("") }, submit: {})
        }
        for (index, content) in [AnyView(snippet), AnyView(single)].enumerated() {
            let window = mount(content, scheme, width: LauncherLayout.toolbarWidth, height: 280)
            defer { window.close() }
            _ = try await snapshot(window)
            let root = window.contentView!
            let fields = descendants(NSTextField.self, in: root).filter(\.isEditable)
            let scroll = fields.first!.enclosingScrollView!
            let document = scroll.documentView!
            precondition(document.bounds.height > scroll.contentSize.height)
            if index == 0 {
                let editor = form.editor!.enclosingScrollView!
                let fixed = editor.convert(editor.bounds, to: root)
                let viewport = scroll.convert(scroll.bounds, to: root)
                let overflow = document.bounds.height - viewport.height
                let reference = try compositedSnapshot(window)
                for offset in [0, floor(overflow / 2), overflow] {
                    scroll.contentView.scroll(to: CGPoint(x: 0, y: offset))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    _ = try await snapshot(window)
                    precondition(scroll.documentVisibleRect.minY == offset)
                    checkSticky(editor, in: root, fixed: fixed, viewport: viewport, offset: offset,
                                image: try compositedSnapshot(window), reference: reference)
                    checkBlur(scroll, in: root, expected: ScrollEdgeFade(
                        offset: offset, viewport: viewport.height, total: document.bounds.height,
                        header: LauncherLayout.secondaryHeaderHeight, footer: LauncherLayout.actionBarHeight), split: true)
                }
                scroll.contentView.scroll(to: .zero)
                _ = try await snapshot(window)
            }
            document.scrollToVisible(CGRect(x: 0, y: document.bounds.maxY - 1, width: 1, height: 1))
            let visible = try await snapshot(window)
            try await Task.sleep(for: ScrollIndicatorStyle.fadeDelay)
            let idle = try await snapshot(window)
            // Measure the last plain input above the snippet category picker or final single-column row.
            let ordered = fields.sorted { $0.convert($0.bounds, to: root).midY < $1.convert($1.bounds, to: root).midY }
            let field = fieldEdges(ordered[ordered.count - 2], in: root, image: idle)
            checkIndicator(scroll, in: window, fields: [field], visible: visible, idle: idle)
        }
    }

    private static func checkSharedEdges(_ app: AppModel, scheme: ColorScheme) async throws {
        let header = SettingsMetrics.headerHeight
        let sidebar = SettingsSidebar(app: app, subpageChrome: SettingsSubpageChrome(), updateChrome: {})
        let fixtures: [(AnyView, CGFloat, Bool)] = [
            (AnyView(AskyScrollView { Color.white.frame(height: 600) }), 0, false),
            (AnyView(SearchResultsScrollView { Color.white.frame(height: 600) }), 0, true),
            (AnyView(SettingsScrollView { Color.white.frame(height: 600) }), 0, false),
            (AnyView(SettingsScrollView(topInset: header) { Color.white.frame(height: 600) }), header, false),
            (AnyView(sidebar), SettingsSidebar.headerInset, false)
        ]
        for (fixture, overlap, compact) in fixtures {
            let window = mount(fixture, scheme, width: SettingsMetrics.sidebarWidth, height: 240)
            defer { window.close() }
            let root = window.contentView!
            _ = try await snapshot(window)
            let scroll = descendants(NSScrollView.self, in: root).first { $0.bounds.height == 240 }!
            scroll.contentView.scroll(to: CGPoint(x: 0, y: 40))
            scroll.reflectScrolledClipView(scroll.contentView)
            _ = try await snapshot(window)
            let fade = ScrollEdgeFade(offset: 40, viewport: 240, total: scroll.documentView!.bounds.height,
                                      header: overlap, compact: compact, fadesBottom: overlap == 0)
            precondition(fade.blurSpec.isTopActive && fade.blurSpec.isBottomActive == (overlap == 0))
            checkBlur(scroll, in: root, expected: fade)
            if overlap > 0 { try checkSettingsMask(fade, height: scroll.bounds.height) }
        }
    }

    /// Sample the same mask used by the two Settings viewports. The live layer check
    /// above independently verifies that no filtered strip covers the lower pixels.
    private static func checkSettingsMask(_ fade: ScrollEdgeFade, height: CGFloat) throws {
        precondition(fade.bottom == 0 && fade.blurSpec.bottomFadeHeight == 0 && fade.blurSpec.bottomMaxRadius == 0)
        let renderer = ImageRenderer(content: LinearGradient(stops: fade.stops(height: height),
            startPoint: .top, endPoint: .bottom).frame(width: 2, height: height))
        renderer.scale = 2
        guard let image = renderer.cgImage else { throw CocoaError(.fileReadUnknown) }
        let mask = NSBitmapImageRep(cgImage: image)
        func alpha(_ y: Int) -> CGFloat { mask.colorAt(x: 1, y: y)!.alphaComponent }
        for y in (mask.pixelsHigh - 100)..<mask.pixelsHigh { precondition(alpha(y) == 1) }
        let middle = Int(fade.blurSpec.topFadeEnd)
        precondition(alpha(0) == 0 && alpha(middle) > 0 && alpha(middle) < 1)
        if fade.blurSpec.topFadeEnd == SettingsSidebar.headerInset {
            precondition(alpha(56) > 0 && alpha(144) > alpha(56) && alpha(144) < 1)
        }
        print("SETTINGS MASK", fade.blurSpec.topFadeEnd, "bottom 100 px alpha=1, blur=0")
    }

    private static func checkNativeFade(_ scheme: ColorScheme) async throws {
        let preview = PreviewWrappedText(text: String(repeating: "Preview\n", count: 30))
        let window = mount(preview, scheme, width: 300, height: 120)
        defer { window.close() }
        _ = try await snapshot(window)
        let scroll = descendants(NSScrollView.self, in: window.contentView!).first!
        let clip = scroll.contentView
        // TextKit updates its estimate as new lines enter the viewport.
        // Recompute the end from the actual document after each layout.
        let document = scroll.documentView!
        var end: CGFloat { document.frame.height - clip.bounds.height }
        precondition(end > 80)
        for destination in [{ CGFloat(0) }, { CGFloat(40) }, { end - 1 }, { end }, { CGFloat(0) }] {
            for _ in 0..<5 {
                clip.scroll(to: CGPoint(x: 0, y: destination()))
                scroll.reflectScrolledClipView(clip)
                _ = try await snapshot(window)
                if clip.bounds.minY == destination() { break }
            }
            let offset = clip.bounds.minY
            precondition(offset == destination(), "Native preview offset \(offset) vs \(destination())")
            guard let mask = clip.layer?.mask as? CAGradientLayer, let colors = mask.colors as? [CGColor] else {
                fatalError("Native preview missing clip mask")
            }
            checkBlur(scroll, in: window.contentView!, expected: ScrollEdgeFade(
                offset: offset, viewport: clip.bounds.height, total: document.frame.height))
            precondition(mask.frame == clip.layer!.bounds && scroll.layer?.mask == nil)
            precondition(colors.first?.alpha == (offset > 0 ? 0 : 1))
            precondition(colors.last?.alpha == (end - offset > 1 ? 0 : 1))
        }
        print("PASS native preview fade", scheme)
    }

    private static func checkBlur(_ scroll: NSScrollView, in root: NSView, expected: ScrollEdgeFade, split: Bool = false) {
        let full = scroll.convert(scroll.bounds, to: root)
        let viewport = split ? full.divided(atDistance: full.width / 2, from: .maxXEdge).slice : full
        let hosts = descendants(ScrollEdgeBlurOverlay.EdgeBlurHostView.self, in: root).filter {
            $0.convert($0.bounds, to: root) == viewport
        }
        guard let host = hosts.first else { fatalError("Missing blur host \(viewport)") }
        precondition(hosts.count == 1 && host.spec == expected.blurSpec, "\(host.spec) vs \(expected.blurSpec)")
        precondition(host.hitTest(.zero) == nil && !scroll.layerUsesCoreImageFilters && (scroll.layer?.filters ?? []).isEmpty)
        let layers = (host.layer?.sublayers ?? []).filter { !$0.isHidden && !($0.filters ?? []).isEmpty }
        let spec = host.spec
        precondition(layers.count == [spec.isTopActive, spec.isBottomActive].filter { $0 }.count)
        for layer in layers {
            let top = layer.frame.minY > 0
            let radius = top ? spec.topMaxRadius : spec.bottomMaxRadius
            let filter = layer.filters!.first as! NSObject
            precondition(layer.frame.height == (top ? spec.topFadeEnd : spec.bottomFadeHeight))
            precondition(abs((filter.value(forKey: "inputRadius") as! NSNumber).doubleValue - radius) <= 0.051)
            let mask = filter.value(forKey: "inputMaskImage") as! CGImage
            precondition(mask.height == 128 && mask.width == 1)
            let data = mask.dataProvider!.data!
            let bytes = CFDataGetBytePtr(data)!
            precondition(bytes[3] == (top ? 255 : 0) && bytes[511] == (top ? 0 : 255))
            precondition((94...106).contains(Int(bytes[64 * 4 + 3])))
        }
        print("BLUR", viewport, spec.topMaxRadius, spec.bottomMaxRadius, "layers", layers.count)
    }

    /// Compare the same glyphs and strokes in a fitting document. Restrict the
    /// bottom sample to the trial button, to the left of the fixed action pills.
    private static func checkFadeBand(_ image: NSBitmapImageRep, viewport: CGRect, offset: CGFloat,
                                      reference: NSBitmapImageRep, origin: CGFloat, fade: ScrollEdgeFade, top: Bool) {
        let left = Int(viewport.minX * 2)
        let right = left + (top ? 600 : 152)
        let extent = top ? fade.top : fade.bottom
        let clear = top ? fade.blurSpec.topFadeEnd * 0.06 : fade.blurSpec.bottomFadeHeight * 0.16
        var samples = [Double]()
        for i in 0..<240 {
            let y = top ? Int(viewport.minY * 2) + i : Int(viewport.maxY * 2) - 1 - i
            let refY = y + Int((origin + offset - viewport.minY) * 2)
            func contrast(_ bitmap: NSBitmapImageRep, _ row: Int, _ x: Int) -> Int {
                let bytes = bitmap.bitmapData!.advanced(by: row * bitmap.bytesPerRow)
                return abs(Int(bytes[x * 4]) - Int(bytes[(left - 4) * 4]))
            }
            var base = 0, actual = 0
            for x in left..<right {
                let ink = contrast(reference, refY, x)
                if ink >= 10 {
                    base += ink
                    actual += contrast(image, y, x)
                }
            }
            guard base > 50 else { continue }
            let opacity = Double(actual) / Double(base)
            let distance = (CGFloat(i) / 2 + 0.25 - clear) / max(1, extent - clear)
            let expected = extent == 0 ? 1 : ScrollEdgeFadeCurve.opacity(at: distance, exponent: top ? 1.35 : 1.25)
            precondition(abs(opacity - expected) < (extent == 0 ? 0.05 : 0.11),
                         "Edge top=\(top) offset=\(offset) row=\(i): \(opacity) vs \(expected)")
            samples.append(opacity)
        }
        precondition(samples.count >= 20 && samples.max()! > 0.94)
        if extent > 0 { precondition(samples.min()! < 0.9, "No fade \(samples)") }
        print("EDGE", top ? "top" : "bottom", offset, samples.count, samples.min()!, samples.max()!)
    }

    /// cacheDisplay captures the opacity mask but skips the backdrop filter.
    /// Drive the actual layer tree on a 2x Metal target without ordering the window.
    private static func compositedSnapshot(_ window: NSWindow, includeChrome: Bool = false) throws -> NSBitmapImageRep {
        precondition(!window.isVisible && !NSApp.isActive)
        let root = window.contentView!
        root.displayIfNeeded()
        CATransaction.flush()
        guard let layer = root.layer, let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { throw CocoaError(.featureUnsupported) }
        let width = Int(root.bounds.width * 2), height = Int(root.bounds.height * 2)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor),
              let fence = queue.makeCommandBuffer(),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        let renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue])
        let original = layer.transform, position = layer.position
        defer {
            renderer.layer = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = original
            layer.position = position
            CATransaction.commit()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DMakeScale(2, -2, 1)
        layer.position = CGPoint(x: CGFloat(width) * layer.anchorPoint.x, y: CGFloat(height) * (1 - layer.anchorPoint.y))
        renderer.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        CATransaction.commit()
        renderer.layer = layer
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        fence.commit()
        fence.waitUntilCompleted()
        precondition(fence.status == .completed)
        texture.getBytes(context.data!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let image = NSBitmapImageRep(cgImage: context.makeImage()!)
        image.size = root.bounds.size
        if includeChrome {
            precondition(image.colorAt(x: width - 60, y: height / 2)!.alphaComponent > 0.99, "Empty Settings render")
            // The titlebar is a sibling of the full-size content view.
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                let button = window.standardWindowButton(type)!
                let icon = bitmap(button.bounds.size)
                button.cacheDisplay(in: button.bounds, to: icon)
                NSGraphicsContext.current!.cgContext.draw(icon.cgImage!, in: button.convert(button.bounds, to: nil))
            }
        }
        return image
    }

    static func settingsScrollSamples(_ app: AppModel, target: URL) async throws {
        var backup = [NSBitmapImageRep](), scrolled = [NSBitmapImageRep]()
        app.settingsRouter.selectTab(.backup)
        for scheme in [ColorScheme.light, .dark] {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            app.preferences.appearance = scheme == .dark ? "dark" : "light"
            let window = SettingsWindow.make(app: app)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let root = window.contentView!
            window.setContentSize(NSSize(width: SettingsMetrics.windowWidth, height: 790))
            root.layoutSubtreeIfNeeded()
            _ = try await snapshot(window)
            backup.append(try compositedSnapshot(window, includeChrome: true))
            window.setContentSize(SettingsWindow.initialSize)
            _ = try await snapshot(window)
            guard let split = window.contentViewController?.children.first as? NSSplitViewController else {
                fatalError("Missing settings split")
            }
            let panes = split.splitViewItems.map { item in
                let candidates = descendants(NSScrollView.self, in: item.viewController.view)
                guard let pane = candidates.filter({ !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty })
                    .max(by: { $0.bounds.height < $1.bounds.height }), pane.bounds.height > 500 else {
                    fatalError("Missing scroll view: \(candidates.map { $0.bounds })")
                }
                return pane
            }
            precondition(panes.count == 2, "Expected sidebar and detail")
            let offsets: [CGFloat] = [166, 142]
            for (pane, offset) in zip(panes, offsets) {
                pane.contentView.scroll(to: CGPoint(x: 0, y: offset))
                pane.reflectScrolledClipView(pane.contentView)
            }
            _ = try await snapshot(window)
            for (index, pane) in panes.enumerated() {
                let offset = pane.contentView.bounds.minY
                let total = pane.documentView!.bounds.height
                precondition(offset == offsets[index] && offset + pane.bounds.height < total)
                let fade = ScrollEdgeFade(offset: offset, viewport: pane.bounds.height, total: total,
                    header: index == 0 ? SettingsSidebar.headerInset : SettingsPageLayout.headerHeight, fadesBottom: false)
                checkBlur(pane, in: root, expected: fade)
                try checkSettingsMask(fade, height: pane.bounds.height)
            }
            let sample = try compositedSnapshot(window, includeChrome: true)
            scrolled.append(sample)

            // Move the same icons into the clear interior and compare opaque ink.
            // Ignore the sidebar's stationary background glow and the scroll thumbs.
            for (pane, offset) in zip(panes, offsets) {
                pane.contentView.scroll(to: CGPoint(x: 0, y: offset + 80))
                pane.reflectScrolledClipView(pane.contentView)
            }
            _ = try await snapshot(window)
            let reference = try compositedSnapshot(window)
            for left in [SettingsMetrics.sidebarContentInset, SettingsMetrics.sidebarWidth + 1 +
                         SettingsMetrics.contentHorizontalPadding + SettingsMetrics.rowHorizontalPadding] {
                let x0 = Int(2 * left)
                var matches = 0
                for y in (sample.pixelsHigh - 64)..<sample.pixelsHigh {
                    for x in (x0 + 3)..<(x0 + 29) {
                        let pixel = reference.colorAt(x: x, y: y - 160)!
                        guard pixel.blueComponent - pixel.redComponent > 0.2 else { continue }
                        if sample.colorAt(x: x, y: y) == pixel { matches += 1 }
                    }
                }
                precondition(matches > 100, "Bottom artwork lost contrast at x=\(left): \(matches) matching pixels")
                print("SETTINGS INK", scheme, left, matches, "identical pixels")
            }
        }
        try save([backup], to: target.appending(path: "backup-page-16pt-logos-light-dark@2x.png"))
        try save([scrolled], to: target.appending(path: "settings-scroll-top-bleed-no-bottom-fade-light-dark@2x.png"))
    }

    private static func launcherSample(_ app: AppModel, scheme: ColorScheme) async throws -> NSBitmapImageRep {
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false, clipboardTextProvider: { "" })
        let state = LauncherPresentationState()
        state.isPresented = true
        state.hasExpanded = true
        model.isPresented = true
        model.query = "scr"
        try await Task.sleep(for: .milliseconds(250))
        // Stable groups for the real Launcher result list without indexing the user's applications.
        let commands = ["script-search", "script-history", "script-create", "screenshotArea", "screenshotFullScreen", "screenshotScroll"]
        model.results = commands.map { key in
            let command = AppModel.searchCommands.first { $0.0 == key }!
            return SearchResult(source: .keyword, target: TargetRef(kind: "search-command", identifier: key),
                                title: command.1, actions: [.open], score: 100)
        }
        let applications = [("截图", "Utilities/Screenshot"), ("屏幕共享", "Utilities/Screen Sharing"),
                            ("脚本编辑器", "Utilities/Script Editor"), ("屏幕使用时间", "System Settings"),
                            ("自动操作", "Automator"), ("快捷指令", "Shortcuts")]
        model.results += applications.map { title, path in
            let url = URL(filePath: "/System/Applications/\(path).app")
            return SearchResult(source: .app, target: TargetRef(kind: "app", identifier: url.path),
                                title: title, subtitle: url.deletingLastPathComponent().path, actions: [.open], score: 90)
        }
        model.selection = 4
        let width = LauncherLayout.toolbarWidth, height = LauncherLayout.expandedHeight
        let view = LauncherView(model: model, presentation: state)
            .frame(width: width, height: height)
            .background(SolidWindowPalette.settingsDialogBackground(scheme),
                        in: RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius))
        let window = mount(view, scheme, width: width + 32, height: height + 32)
        defer { window.close() }
        _ = try await snapshot(window)
        let root = window.contentView!
        let scroll = descendants(NSScrollView.self, in: root).first { $0.bounds.height == height }!
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 68))
        scroll.reflectScrolledClipView(scroll.contentView)
        _ = try await snapshot(window)
        precondition(scroll.documentVisibleRect.minY == 68 && model.query == "scr")
        checkBlur(scroll, in: root, expected: ScrollEdgeFade(offset: 68, viewport: height, total: scroll.documentView!.bounds.height,
                                                            header: LauncherLayout.inputHeight, footer: LauncherLayout.actionBarHeight))
        return try compositedSnapshot(window)
    }

    private static func checkScrollFade(_ app: AppModel, script: ScriptCommand, scheme: ColorScheme) async throws
        -> [NSBitmapImageRep] {
        precondition(ScrollEdgeFade(offset: 8, viewport: 120, total: 100) == ScrollEdgeFade())
        precondition(ScrollEdgeFade(offset: -8, viewport: 120, total: 200).top == 0)
        precondition(ScrollEdgeFade(offset: 79, viewport: 120, total: 200).bottom == 0)
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false, clipboardTextProvider: { "" })
        let state = LauncherPresentationState()
        state.isPresented = true
        state.hasExpanded = true
        model.isPresented = true
        let form = ScriptForm(app: app, editing: script, direct: true)
        form.draft.argumentPlaceholder = nil
        model.activeForm = .script(form)
        let width = LauncherLayout.toolbarWidth, height = LauncherLayout.expandedHeight
        let extra: CGFloat = 144
        state.maxShellHeight = height + extra
        let view = LauncherView(model: model, presentation: state)
            .frame(width: width)
            .background(SolidWindowPalette.settingsDialogBackground(scheme),
                        in: RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius))
        let window = mount(view, scheme, width: width + 32, height: state.maxShellHeight + 32)
        defer { window.close() }
        let reference = try await snapshot(window)
        let root = window.contentView!
        let scroll = descendants(NSTextField.self, in: root).first(where: \.isEditable)!.enclosingScrollView!
        let document = scroll.documentView!
        let full = scroll.convert(scroll.bounds, to: root)
        precondition(full.height > document.bounds.height && full.contains(frame("script-test", window)))
        let overflow = document.bounds.height - height
        precondition(overflow >= 40)
        state.maxShellHeight = height
        _ = try await snapshot(window)
        // Return to the real top so the fading thumb is visible in both comparison frames.
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 8))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(100))
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        let normal = try await snapshot(window)
        let viewport = scroll.convert(scroll.bounds, to: root)
        let shell = root.bounds.insetBy(dx: 16, dy: 16 + extra / 2)
        precondition(viewport == shell, "Viewport \(viewport) vs \(shell)")
        let triggers = choices(window)
        precondition(triggers.count == 2 && triggers.allSatisfy {
            $0.minX == shell.midX + 12 && $0.maxX == shell.midX + 320 && $0.height == 32
        }, "Choice edges \(triggers)")
        let names = [L10n.text("解释器"), L10n.text("输出模式")]
        for (title, trigger) in zip(names, triggers) {
            let label = frame("launcher-editor-label-\(title)", window)
            precondition(label.minX == trigger.minX && abs(trigger.minY - label.maxY - 8) <= 1)
        }
        let nameField = descendants(NSTextField.self, in: root).first { $0.stringValue == form.draft.title }!
        let name = fieldEdges(nameField, in: root, image: normal)
        precondition(triggers.allSatisfy { $0.minX == name.minX && $0.maxX == name.maxX })
        print("SELECT", scheme, triggers, "name", name)
        let title = frame("script-code-title", window)
        let label = frame("launcher-editor-label-\(L10n.text("名称"))", window)
        precondition(title.minY == label.minY, "\(title) vs \(label)")
        let editor = form.editor!.enclosingScrollView!
        let code = editor.convert(editor.bounds, to: root)
        precondition(code.height == 330 && code.maxX < viewport.midX)
        var result = [NSBitmapImageRep]()
        let clear = try compositedSnapshot(window)
        for offset in [0, floor(overflow / 2), overflow] {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: offset))
            scroll.reflectScrolledClipView(scroll.contentView)
            let image = offset == 0 ? normal : try await snapshot(window)
            let button = frames(window, id: "script-test").first!
            let footer = shell.maxY - LauncherLayout.actionBarHeight
            precondition(scroll.documentVisibleRect.minY == offset)
            precondition(button.minY < viewport.maxY || offset < overflow)
            precondition(editor.convert(editor.bounds, to: root) == code)
            precondition(frame("launcher-app-menu-button", window).minX == shell.minX + 8)
            precondition(frame("launcher-form-submit", window).maxX == shell.maxX - 8)
            precondition(offset == overflow ? button.maxY < footer : button.maxY > footer)
            let fade = ScrollEdgeFade(offset: offset, viewport: height, total: document.bounds.height,
                                      header: LauncherLayout.secondaryHeaderHeight, footer: LauncherLayout.actionBarHeight)
            precondition(fade.blurSpec.isTopActive == (offset > 0) && fade.blurSpec.isBottomActive == (offset < overflow))
            checkBlur(scroll, in: root, expected: fade, split: true)
            let details = CGRect(x: viewport.midX + 12, y: viewport.minY, width: 308, height: height)
            for top in [true, false] {
                checkFadeBand(image, viewport: details, offset: offset, reference: reference, origin: full.minY, fade: fade, top: top)
            }
            let crop = CGRect(x: 0, y: Int(extra), width: normal.pixelsWide, height: Int((height + 32) * 2))
            let composite = try compositedSnapshot(window)
            checkSticky(editor, in: root, fixed: code, viewport: viewport, offset: offset, image: composite, reference: clear)
            let cropped = NSBitmapImageRep(cgImage: composite.cgImage!.cropping(to: crop)!)
            cropped.size = CGSize(width: width + 32, height: height + 32)
            result.append(cropped)
        }
        return result
    }

    /// Native 2x crops, including the real menu host and the material behind it.
    static func selectSamples(_ app: AppModel, target: URL) async throws {
        NSApp.finishLaunching()
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        var samples = [[NSBitmapImageRep]]()
        let width: CGFloat = 356
        let height: CGFloat = 350
        func crop(_ image: NSBitmapImageRep, left: CGFloat, top: CGFloat, h: CGFloat) -> NSBitmapImageRep {
            let rect = CGRect(x: round(left * 2), y: round(top * 2), width: width * 2, height: h * 2)
            let rep = NSBitmapImageRep(cgImage: image.cgImage!.cropping(to: rect)!)
            precondition(rep.pixelsWide == Int(width * 2) && rep.pixelsHigh == Int(h * 2))
            rep.size = NSSize(width: width, height: h)
            return rep
        }
        for scheme in [ColorScheme.light, .dark] {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            app.preferences.appearance = scheme == .dark ? "dark" : "light"
            app.settingsRouter.selectTab(.general)
            let settings = mount(SettingsView(app: app), scheme, width: 578, height: 710)
            defer { settings.close() }
            _ = try await snapshot(settings)
            let anchor = descendants(SettingsChoiceAnchorView.self, in: settings.contentView!).first {
                $0.itemTitles == ["跟随系统", "浅色", "深色"]
            }!
            anchor.openMenu()
            _ = try await snapshot(settings)
            let presenter = SettingsChoicePresenter.shared
            let menu = presenter.activeOverlay!.model
            precondition(menu.isExpanded && menu.placement.menuRect.minY == menu.triggerRect.maxY + 6)
            let top = crop(try compositedSnapshot(settings), left: menu.triggerRect.maxX - width + 28,
                           top: menu.triggerRect.minY - 35, h: 200)
            presenter.dismiss(animated: false)

            let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false,
                                      clipboardTextProvider: { "" })
            let state = LauncherPresentationState()
            state.isPresented = true
            state.hasExpanded = true
            model.isPresented = true
            let script = ScriptCommand(title: "提取网址信息", script: "echo OK")
            let form = ScriptForm(app: app, editing: script, direct: true)
            model.activeForm = .script(form)
            let view = LauncherView(model: model, presentation: state)
                .frame(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
                .background(SolidWindowPalette.settingsDialogBackground(scheme))
            let launcher = mount(view, scheme, width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
            defer { launcher.close() }
            _ = try await snapshot(launcher)
            let root = launcher.contentView!
            let fields = descendants(SettingsChoiceAnchorView.self, in: root).sorted {
                $0.convert($0.bounds, to: root).minY < $1.convert($1.bounds, to: root).minY
            }
            let first = fields[0].convert(fields[0].bounds, to: root)
            let left = first.midX - width / 2
            let closed = crop(try compositedSnapshot(launcher), left: left, top: first.minY - 36, h: height - top.size.height)
            let pair = bitmap(CGSize(width: width, height: height))
            let context = NSGraphicsContext(bitmapImageRep: pair)!.cgContext
            context.draw(top.cgImage!, in: CGRect(x: 0, y: closed.size.height, width: width, height: top.size.height))
            context.draw(closed.cgImage!, in: CGRect(origin: .zero, size: closed.size))
            var row = [pair]
            for field in fields {
                field.openMenu()
                _ = try await snapshot(launcher)
                let choice = presenter.activeOverlay!.model
                precondition(choice.isExpanded && choice.placement.menuRect.width == 308)
                let menu = choice.placement.menuRect
                let y = max(first.minY - 94, menu.maxY - height + 2)
                row.append(crop(try compositedSnapshot(launcher), left: left, top: max(0, y), h: height))
                presenter.dismiss(animated: false)
            }
            precondition(row.count == 3)
            samples.append(row)
        }
        try save(samples, to: target.appending(path: "native-select-and-launcher-forms-1to1@2x.png"))
    }

    static func polishChecks(_ app: AppModel) async throws {
        NSApp.finishLaunching()
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        let env = ProcessInfo.processInfo.environment
        let language = env["ASKY_LAYOUT_LANGUAGE"]!
        precondition(Bundle.main.preferredLocalizations.first == language, "\(Bundle.main.preferredLocalizations)")
        let target = URL(filePath: env["ASKY_SCRIPT_IMAGES"]!)
        if language == "zh-Hans" { try await pathChecks(app, target: target) }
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
        var comparisons = [[NSBitmapImageRep]](), standard = [[NSBitmapImageRep]]()
        var defaults: [NSBitmapImageRep] = [], forms: [NSBitmapImageRep] = [], dialogs: [NSBitmapImageRep] = []
        var focused: [NSBitmapImageRep] = [], expandedMenus: [NSBitmapImageRep] = []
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
            let samples = try await checkScrollFade(app, script: form.draft, scheme: scheme)
            try await checkOtherColumns(model, scheme: scheme)
            if language == "zh-Hans" {
                try await checkNativeFade(scheme)
                try await checkSharedEdges(app, scheme: scheme)
                standard.append(samples)
                defaults.append(initial)
                let root = launcher.contentView!
                let fields = descendants(NSTextField.self, in: root).filter(\.isEditable)
                precondition(fields.count == 4 && fields.allSatisfy { $0.convert($0.bounds, to: root).minX > root.bounds.midX })
                let scroll = fields.first!.enclosingScrollView!
                let viewport = scroll.convert(scroll.bounds, to: root)
                precondition(scroll.documentVisibleRect.minY == 0)
                let editor = form.editor!.enclosingScrollView!
                precondition(abs(editor.convert(editor.bounds, to: root).maxY - viewport.maxY + 64) <= 1)
                precondition(launcher.makeFirstResponder(form.editor))
                for code: UInt16 in [48, 48, 49] {
                    let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                        windowNumber: launcher.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                        isARepeat: false, keyCode: code)!
                    precondition(FormKeyLoop.handle(key, in: launcher))
                    let image = try await snapshot(launcher)
                    if code == 48 && form.focus == .interpreter {
                        precondition(launcher.firstResponder is SettingsChoiceAnchorView && choices(launcher).map(\.minX) == scriptX)
                        focused.append(image)
                    }
                }
                precondition(SettingsChoicePresenter.shared.activeOverlay?.model.isExpanded == true)
                expandedMenus.append(try await snapshot(launcher))
                SettingsChoicePresenter.shared.dismiss(animated: false)
                precondition(frames(launcher, id: "script-choose-directory").first?.height == 28)
                precondition(launcher.makeFirstResponder(form.editor))
                try await checkDialogKeys(app)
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
            precondition(viewport.width == LauncherLayout.toolbarWidth && argument.enclosingScrollView === scroll)
            precondition(title.maxX < viewport.midX && code.minY > title.maxY && code.maxX < viewport.midX)
            precondition(code.height == 330 && code.maxY == viewport.maxY - 64 && code.minY == viewport.minY + 86, "\(code) \(viewport)")
            let inputs = descendants(NSTextField.self, in: root).filter(\.isEditable)
            precondition(inputs.count == 5 && inputs.allSatisfy { $0.enclosingScrollView === scroll })
            let top = try await snapshot(launcher)
            var edges = inputs.filter { $0 !== argument && $0 !== directory }.map { fieldEdges($0, in: root, image: top) }
            let document = scroll.documentView!
            // The optional argument adds enough travel for both text fields to cross the chrome together.
            let middleOffset = document.bounds.height - viewport.height - LauncherLayout.rowHeight
            precondition(middleOffset > 20)
            scroll.contentView.scroll(to: CGPoint(x: 0, y: middleOffset))
            scroll.reflectScrolledClipView(scroll.contentView)
            _ = try await snapshot(launcher)
            precondition(scroll.documentVisibleRect.minY == middleOffset)
            checkBlur(scroll, in: root, expected: ScrollEdgeFade(
                offset: middleOffset, viewport: viewport.height, total: document.bounds.height,
                header: LauncherLayout.secondaryHeaderHeight, footer: LauncherLayout.actionBarHeight), split: true)
            let nameField = inputs.first { $0.stringValue == form.draft.title }!
            precondition(nameField.convert(nameField.bounds, to: root).midY < viewport.minY + LauncherLayout.secondaryHeaderHeight)
            precondition(frame("script-test", launcher).midY > viewport.maxY - LauncherLayout.actionBarHeight)
            let middle = try compositedSnapshot(launcher)
            comparisons.append([try await launcherSample(app, scheme: scheme), middle])
            document.scrollToVisible(CGRect(x: 0, y: document.bounds.maxY - 1, width: 1, height: 1))
            try await Task.sleep(for: ScrollIndicatorStyle.fadeDelay)
            let bottom = try await snapshot(launcher)
            edges += [directory, argument].map { fieldEdges($0, in: root, image: bottom) }
            let folder = frame("script-choose-directory", launcher)
            precondition(folder.size == CGSize(width: 44, height: 28) && folder.maxX == edges[0].maxX - 8)
            let divider = Int((folder.minX - 9) * 2)
            let row = Int(folder.midY * 2)
            func pixel(_ x: Int, _ y: Int) -> Int { Int(bottom.bitmapData![y * bottom.bytesPerRow + x * 4]) }
            let dividerRows = (row - 23..<row + 23).filter { y in
                abs(pixel(divider, y) - pixel(divider - 2, y)) > 4 && abs(pixel(divider + 1, y) - pixel(divider + 3, y)) > 4
            }
            precondition(dividerRows.count == 36, "Expected 1 × 18 pt directory separator: \(dividerRows)")
            print("DIRECTORY", scheme, folder, "divider", CGFloat(divider) / 2, dividerRows.count / 2)
            let dir = directory.convert(directory.bounds, to: root)
            let arg = argument.convert(argument.bounds, to: root)
            let test = frame("script-test", launcher)
            precondition(arg.minX == dir.minX && arg.minY > dir.maxY && viewport.contains(arg))
            precondition(viewport.contains(test) && test.minY > arg.maxY && test.height == 32, "\(test) \(viewport) \(arg)")
            let cancel = frame("launcher-form-cancel", launcher)
            let submit = frame("launcher-form-submit", launcher)
            let menu = frame("launcher-app-menu-button", launcher)
            let shell = root.bounds.insetBy(dx: (root.bounds.width - LauncherLayout.toolbarWidth) / 2, dy: 0)
            precondition(menu.minX - shell.minX == GlassWindowLayout.edgeInset &&
                         shell.maxX - submit.maxX == GlassWindowLayout.edgeInset, "Menu \(menu) save \(submit)")
            precondition(edges.allSatisfy { abs(test.minX - $0.minX) <= 1 && $0.maxX == shell.midX + 320 },
                         "Fields \(edges) button \(test) save \(submit)")
            precondition(test.width < edges[0].width / 2)
            try await checkHover("trial", test, in: launcher)
            precondition(cancel.minY > test.maxY && submit.minX > cancel.maxX && abs(submit.midY - cancel.midY) <= 1)
            let footer = frames(launcher, role: .button).filter { $0.midX >= cancel.minX && abs($0.midY - cancel.midY) < 2 }
            precondition(footer.count == 2, "Unexpected footer \(footer)")
            form.argument = "https://example.com/docs"
            _ = element("script-test", in: root)!.perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
            for _ in 0..<100 where form.testing { try await Task.sleep(for: .milliseconds(50)) }
            precondition(form.output?.contains("example.com") == true && !form.failed)
            let visible = try await snapshot(launcher)
            forms.append(visible)
            try await Task.sleep(for: ScrollIndicatorStyle.fadeDelay)
            let idle = try await snapshot(launcher)
            checkIndicator(scroll, in: launcher, fields: edges, visible: visible, idle: idle)
            let result = frame("script-test-output", launcher)
            let moved = frame("script-test", launcher)
            precondition(result.maxY <= viewport.maxY - LauncherLayout.actionBarHeight && result.minY > moved.maxY && moved.minY < test.minY, "\(result) \(moved) \(viewport)")
            precondition(editor.convert(editor.bounds, to: root) == code)
            print("SCRIPT", scheme, "code", code, "directory", dir, "argument", arg,
                  "button", test, "after", moved, "output", result, "submit", submit)
            dialogs.append(try await snapshot(dialog))
            try await checkHover("cancel-control", cancel, in: launcher, positive: true)
            try await checkHover("form", frame("launcher-back", launcher), in: launcher)
            try await checkHover("settings", frame("settings-subpage-back", dialog), in: dialog, positive: true)
            model.activeForm = nil
            model.setFilter(.scriptSearch, query: "")
            _ = try await snapshot(launcher)
            try await checkHover("browser", frame("launcher-back", launcher), in: launcher)
            for (index, tab) in [SettingsTab.scriptCommands, .snippets, .quicklinks].enumerated() {
                app.settingsRouter.selectTab(tab)
                let page = mount(SettingsView(app: app).environment(\.previewRecordActions, true),
                                 scheme, width: 608, height: [780, 896, 630][index])
                defer { page.close() }
                _ = try await snapshot(page)
                if tab == .scriptCommands {
                    precondition(frames(page, id: "script-history").isEmpty)
                    try await checkHover("settings-script-import", frame("script-import", page), in: page)
                }
                let root = page.contentView!
                let fields = descendants(NSTextField.self, in: root).filter(\.isEditable)
                let boxes = frames(page, role: .checkBox)
                func field(_ keyword: String) -> CGRect {
                    guard let input = fields.first(where: { $0.stringValue == keyword }) else { fatalError("Missing \(keyword)") }
                    return input.convert(input.bounds, to: root)
                }
                let item = field(["urlp", ";mail", "docs"][index])
                for keyword in [["scr", "scrc", "scrh"], ["sn", "snc", "snm"], ["ql", "qlc"]][index] {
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
                precondition(overlay.model.entries.map(\.isSelectable) == [true, false, true])
                guard case .divider = overlay.model.entries[1].kind else { fatalError("Missing record action divider") }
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
            try save(comparisons, to: target.appending(path: "script-form-vs-launcher-progressive-blur-light-dark@2x.png"))
            try save(standard.flatMap { [[$0[0]], [$0[2]]] },
                     to: target.appending(path: "script-form-sticky-scroll-states-light-dark@2x.png"))
            try save(standard, to: target.appending(path: "script-form-scroll-fade-top-mid-bottom-light-dark@2x.png"))
            try save(standard, to: target.appending(path: "script-form-scroll-fade-standard-light-dark@2x.png"))
            precondition(focused.count == 2 && expandedMenus.count == 2)
            try save([focused, expandedMenus], to: target.appending(path: "script-form-unified-select-focus-and-folder@2x.png"))
            try save([forms], to: target.appending(path: "script-form-hug-btn-and-scrollbar-light-dark@2x.png"))
            try save([defaults, forms], to: target.appending(path: "script-form-right-bottom-testrun-light-dark@2x.png"))
            try save(pages, to: target.appending(path: "self-created-lists-right-menu-light-dark@2x.png"))
            try save([dialogs], to: target.appending(path: "settings-dialogs-aligned-labels-light-dark@2x.png"))
        }
        precondition(app.keychain.isIsolated && Keychain.systemOperationCount == 0)
        print("PASS form polish", language, "isolated system Keychain operations", Keychain.systemOperationCount)
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
    }
}

extension ScriptCommandsRegression {
    static func historyChecks(_ app: AppModel) async throws {
        let history = app.store.scriptRunHistory
        try await history.clear()
        let saved = app.scriptCommands
        let success = ScriptCommand(title: "解析项目路径", script: #"printf 'Project: %s\nRun: %s\n' "$1" "$$""#,
                                    outputMode: .previewPanel, argumentPlaceholder: "项目")
        let failure = ScriptCommand(title: "检查构建结果", script: "echo boom >&2; exit 2")
        let slow = ScriptCommand(title: "读取时间戳", script: "sleep 0.3; date +%s%N")
        try app.scriptStore.replaceAll([success, failure, slow])
        app.reloadScriptCommands()
        let argument = "https://example.com/Asky/Sources/Launcher/ScriptRunHistoryBrowser.swift?mode=preview"
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false, clipboardTextProvider: { "" })
        model.isPresented = true
        var output: ScriptPresentation?
        app.onScriptOutput = { output = $0 }
        defer { app.onScriptOutput = nil }
        func event(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                             context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
        }
        func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            let key = event(code, flags)
            precondition(model.activeForm?.handle(key, model: model) ?? model.handleActionKey(key))
        }
        func wait(_ condition: () -> Bool, line: Int = #line) async throws {
            for _ in 0..<250 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            fatalError("Missing history update at \(line)")
        }
        for item in [success, failure, slow] {
            output = nil
            if item == success {
                model.query = item.title
                guard let index = model.results.firstIndex(where: { $0.title == item.title }) else { fatalError("Root script") }
                model.selection = index
                press(36)
                model.inputText = argument
            } else { model.setFilter(.scriptSearch, query: item.title) }
            press(36)
            press(36)
            let key = ScriptInvocation(id: item.id, argument: item == success ? argument : nil)
            guard let activity = app.desktopScripts[key] else { fatalError("Missing desktop run") }
            precondition(activity.running && !activity.isSlow && !model.scriptActivity.running)
            var appeared = false
            try await wait {
                appeared = appeared || activity.isSlow
                return output != nil
            }
            precondition(appeared == (item == slow))
            if item == success { model.leaveCommand() }
        }
        let records = try await ScriptRunHistoryStore(root: app.store.root).records()
        precondition(records.map(\.scriptID) == [slow.id, failure.id, success.id])
        precondition(records[0].durationMs >= 300 && records[2].durationMs < 180)
        precondition(records[1].exitCode == 2 && records[1].output == "boom\n")
        precondition(records[2].argument == argument && records[2].output.contains(argument))
        for record in records {
            let row = ScriptRunHistoryBrowser.Row(record: record)
            precondition(row.listTitle == record.scriptTitle && row.listSubtitle == nil)
        }
        let backup = try ConfigurationBackupCodec.encode(ConfigurationBackupService.makeBackup(from: app))
        precondition(!String(decoding: backup, as: UTF8.self).contains(records[2].id.uuidString))
        print("RUN ms", records.map(\.durationMs), "exit", records.map(\.exitCode))
        let target = URL(filePath: ProcessInfo.processInfo.environment["ASKY_SCRIPT_IMAGES"] ?? "build")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let state = LauncherPresentationState()
        state.isPresented = true
        state.hasExpanded = true
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var successes: [NSBitmapImageRep] = [], failures: [NSBitmapImageRep] = [], panels: [NSBitmapImageRep] = []
        for scheme in [ColorScheme.light, .dark] {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            app.preferences.appearance = scheme == .dark ? "dark" : "light"
            model.setFilter(.all, query: "scrh")
            guard let entry = model.results.first(where: { $0.target.identifier == "script-history" }) else { fatalError("scrh") }
            precondition(checkCopy(model, row: entry) == .command(.init(.command, "script-history")))
            model.execute(entry, action: .open)
            precondition(model.filter == .scriptHistory)
            let launcher = mount(LauncherView(model: model, presentation: state), scheme,
                                 width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
            defer { launcher.close() }
            try await wait { model.scriptHistoryRows == records }
            for term in ["boom", failure.title] {
                model.inputText = term
                precondition(model.scriptHistoryRows == [records[1]])
            }
            model.inputText = argument
            precondition(model.scriptHistoryRows == [records[2]])
            model.inputText = "unmatched"
            precondition(model.results.isEmpty)
            model.inputText = ""
            model.selection = 2
            successes.append(try await snapshot(launcher))
            checkInformationStripes(successes.last!, scheme: scheme)
            try await checkHover("script-history", frame("launcher-back", launcher), in: launcher)
            model.selection = 1
            precondition(model.selectedRun?.logText == "boom\n" && model.selectedRun?.statusText == "退出码 2")
            precondition(model.scriptRunOperations.allSatisfy { !$0.action().isNegative })
            failures.append(try await snapshot(launcher))
            checkInformationStripes(failures.last!, scheme: scheme)
            let chrome = PreviewChromeState(origin: .launcher)
            chrome.configureScript(title: success.title, text: records[2].output, record: records[2], app: app)
            let view = PreviewWindowChrome(title: success.title, chromeState: chrome, perform: { action in
                precondition(action == .previewCopy)
                board.clearContents()
                if board.setString(chrome.customCopyText!, forType: .string) { chrome.didCopy() }
            }, close: {}) { ScriptPreviewOutput(state: chrome) }
            let panel = mount(view, scheme, width: LauncherLayout.toolbarWidth, height: 300)
            defer { panel.close() }
            panels.append(try await snapshot(panel))
            let rerun = frame("script-preview-rerun", panel)
            let copy = frame("script-preview-copy", panel)
            let close = frame("content-preview-close", panel)
            precondition(rerun.maxX < copy.minX && copy.maxX < close.minX)
            precondition(rerun.midY == copy.midY && copy.midY == close.midY)
            precondition(close.maxX == panel.contentView!.bounds.maxX - GlassWindowLayout.contentInset)
            print("PREVIEW", scheme, rerun, copy, close)
            for id in ["script-preview-rerun", "script-preview-copy"] {
                try await checkHover(id, frame(id, panel), in: panel)
            }
            if scheme == .dark {
                let key = event(15, .command)
                for _ in 0..<2 {
                    precondition(chrome.handleShortcut(key, preview: chrome.shortcut(.launcherPreview), firstResponder: nil,
                                                       perform: { _ in preconditionFailure() }, close: { preconditionFailure() }))
                }
                try await wait { model.scriptHistoryRows.count == 4 && chrome.customCopyText != records[2].output }
                let text = chrome.customCopyText!
                precondition(text.contains(argument) && model.scriptHistoryRows[0].output == text)
                try await wait { descendants(NSTextView.self, in: panel.contentView!).contains { $0.string == text } }
                _ = element("script-preview-copy", in: panel.contentView!)!.perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
                try await wait { chrome.copiedFeedback }
                precondition(board.string(forType: .string) == text && chrome.toast?.message == L10n.text("复制成功"))
                chrome.configure(title: "Preview", text: "Ordinary")
                precondition(chrome.scriptActivity == nil)
                model.selection = 3
                for (index, key) in [event(36), event(15, .command)].enumerated() {
                    precondition(model.handleActionKey(key))
                    try await wait { model.scriptHistoryRows.count == index + 5 && !model.scriptActivity.running }
                    precondition(model.selection == 0 && model.selectedRun?.argument == argument && model.selectedRun?.succeeded == true)
                }
                press(14, .command)
                guard case .script(let form) = model.activeForm, !form.direct, form.original == success else { fatalError("Edit") }
                press(53)
                precondition(model.activeForm == nil && model.filter == .scriptHistory)
                model.selection = 5
                let selectedID = model.selectedRun?.id
                press(14, .command)
                guard case .script(let editor) = model.activeForm else { fatalError("Reopen") }
                editor.draft.script = #"printf 'Edited: %s' "$1""#
                press(36, .command)
                precondition(model.activeForm == nil && model.selectedRun?.id == selectedID)
                press(36)
                try await wait { model.scriptHistoryRows.count == 7 && !model.scriptActivity.running }
                precondition(model.selectedRun?.output == "Edited: " + argument)
                press(51, .control)
                try await wait { model.scriptHistoryRows.count == 6 }
                try app.scriptStore.delete(id: success.id)
                app.reloadScriptCommands()
                precondition(model.primaryLauncherAction == nil && model.selectedRun?.scriptTitle == success.title)
                model.performScriptRunOperation(.clear)
                try await wait { model.results.isEmpty }
            }
        }
        model.setFilter(.scriptSearch, query: failure.title)
        press(4, .command)
        precondition(model.filter == .scriptHistory)
        model.navigateBack()
        precondition(model.filter == .scriptSearch && model.inputText == failure.title)
        var hidden = false
        model.onHide = { hidden = true }
        model.enterLauncherFilter(.scriptHistory, directly: true)
        model.leaveCommand()
        precondition(!hidden && !model.hasScope && model.inputText.isEmpty)
        try save([successes, failures], to: target.appending(path: "launcher-script-history-browser-light-dark@2x.png"))
        try save([panels], to: target.appending(path: "script-output-panel-rerun-light-dark@2x.png"))
        try app.scriptStore.replaceAll(saved)
        app.reloadScriptCommands()
        print("PASS script history, live updates, preview rerun, private clipboard, deletion, navigation")
    }
}

extension ScriptCommandsRegression {
    /// Exercise the real HUD button and browser without ordering a window or changing the active app.
    static func linkedHistoryChecks(_ app: AppModel, target: URL) async throws {
        let history = app.store.scriptRunHistory
        let hud = WindowRoomHUD.shared
        let panel = hud.toastWindow
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false,
                                  clipboardTextProvider: { "" })
        let state = LauncherPresentationState()
        let argument = "release/Asky"
        var opened: UUID?
        app.onOpenScriptHistory = { id in
            guard let id else { preconditionFailure() }
            precondition(hud.current == nil && panel.ignoresMouseEvents && panel.contentView == nil)
            opened = id
            model.openScriptRunHistory(selecting: id)
            model.isPresented = true
            state.hasExpanded = true
            state.isPresented = true
        }
        defer { app.onOpenScriptHistory = nil }
        func wait(_ ready: () -> Bool, line: Int = #line) async throws {
            for _ in 0..<250 {
                if ready() { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            fatalError("Missing linked run at \(line), rows=\(model.scriptHistoryRows.count), selection=\(model.selection), "
                       + "target=\(String(describing: opened)), actual=\(String(describing: model.selectedRun?.id))")
        }
        var captures: [[NSBitmapImageRep]] = []
        for scheme in [ColorScheme.light, .dark] {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            app.preferences.appearance = scheme == .dark ? "dark" : "light"
            let launcher = mount(LauncherView(model: model, presentation: state), scheme,
                                 width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
            defer { launcher.close() }
            for mode in ScriptCommand.OutputMode.allCases {
                let launchFailure = mode == .clipboard || mode == .silent
                let cleared = mode == .silent
                try await history.clear()
                let script = ScriptCommand(title: "每日构建检查", script: "sleep 0.38; echo trace; echo 连接超时 >&2; exit 2",
                    interpreter: .sh, outputMode: mode, argumentPlaceholder: "分支",
                    workingDirectory: launchFailure ? app.store.root.appending(path: "absent").path : nil)
                try app.scriptStore.replaceAll([script])
                app.reloadScriptCommands()
                if mode == .silentToast {
                    state.isPresented = false
                    model.isPresented = false
                } else {
                    model.enterLauncherFilter(.scriptHistory, directly: true, query: "unmatched")
                }
                opened = nil
                precondition(app.runScript(script, argument: argument))
                try await wait { app.desktopScripts.isEmpty }
                let record = try await history.records()[0]
                precondition(record.argument == argument && record.scriptID == script.id)
                if launchFailure {
                    precondition(record.errorMessage != nil && record.exitCode == -1 && hud.current?.message == record.errorMessage)
                } else {
                    precondition(record.exitCode == 2 && record.output == "trace\n连接超时\n")
                    precondition(hud.current?.message == L10n.format("脚本退出码 %d", 2) + ": 连接超时")
                }
                precondition(hud.current?.kind == .error && hud.current?.actionTitle == "查看详情")
                precondition(panel.ignoresMouseEvents && !panel.isKeyWindow && !panel.isVisible && !NSApp.isActive)
                func appendNewer(_ number: Int) async throws {
                    let other = ScriptCommand(title: "同步项目 \(number)", script: "true")
                    try await history.append(ScriptRunRecord(command: other, argument: nil, exitCode: 0,
                        errorMessage: nil, durationMs: 8, startedAt: Date(), output: "done"))
                }
                if cleared { try await history.clear() }
                else { for n in 1...16 { try await appendNewer(n) } }
                let button = ToastActionRegression.check(panel.contentView!, title: "查看详情",
                    context: "Script history \(mode) \(scheme)", desktop: true)
                hud.updateActionPointer(at: CGPoint(x: button.minX + 2, y: button.midY))
                precondition(!panel.ignoresMouseEvents)
                try await click("settings-toast-action", in: panel.contentView!)
                launcher.contentView!.layoutSubtreeIfNeeded()
                precondition(opened == record.id && model.isPresented && state.isPresented && state.hasExpanded)
                precondition(model.filter == .scriptHistory && model.inputText.isEmpty && model.activeForm == nil)
                if cleared {
                    precondition(model.selectedRun == nil && model.selection == 0 && model.scriptHistoryRows.isEmpty)
                    continue
                }
                func visibleRow() async throws -> CGRect {
                    try await Task.sleep(for: .milliseconds(220))
                    launcher.contentView!.layoutSubtreeIfNeeded()
                    let row = frame("plugin-list-" + record.id.uuidString, launcher)
                    precondition(row.minY >= LauncherLayout.inputHeight &&
                                 row.maxY <= LauncherLayout.expandedHeight - LauncherLayout.actionBarHeight)
                    return row
                }
                try await wait { model.selectedRun == record && model.selection == 16 }
                _ = try await visibleRow()
                try await appendNewer(17)
                try await wait { model.selection == 17 && model.selectedRun == record }
                precondition(model.selectedRun?.logText == (record.errorMessage ?? record.output))
                precondition(model.selectedActionResult?.target.identifier == record.id.uuidString)
                let row = try await visibleRow()
                print("HUD → scrh", mode, "id", record.id, "selection", model.selection, "visible", row, "exit", record.exitCode)
                if mode == .previewPanel { captures.append([try compositedSnapshot(launcher)]) }
            }
        }
        try save(captures, to: target.appending(path: "script-error-selected-history-light-dark@2x.png"))
    }
}

private struct PathRows: View {
    @Bindable var app: AppModel
    @FocusState private var focus: String?
    @State private var terminal = "~/Projects"
    @State private var plugin = "~/Projects/Studio"

    var body: some View {
        VStack(spacing: 0) {
            LabeledContent(L10n.text("保存位置")) {
                SettingsOutputDirectoryPicker(title: L10n.text("保存位置"),
                    directory: app.preferences.resolvedScreenshotSaveDirectory,
                    defaultDirectory: .downloadsDirectory) { app.preferences.screenshotSaveDirectoryPath = $0 }
            }.settingsCardRow()
            SettingsCardDivider()
            LabeledContent(L10n.text("生成文件目录")) {
                SettingsOutputDirectoryPicker(title: L10n.text("生成文件目录"),
                    directory: app.settings.resolvedGeneratedFilesDirectory,
                    defaultDirectory: FileCreateTool.defaultOutputDirectory) { app.settings.generatedFilesDirectory = $0 }
            }.settingsCardRow()
            SettingsCardDivider()
            LabeledContent(L10n.text("工作目录")) {
                PathInput(title: L10n.text("工作目录"), text: $terminal, mode: .workingDirectory,
                          focus: $focus, index: "workingDirectory").frame(width: SettingsMetrics.standardInputWidth)
            }.settingsCardRow()
            SettingsCardDivider()
            LabeledContent(L10n.text("插件目录")) {
                PathInput(title: L10n.text("插件目录"), text: $plugin, mode: .pluginDirectory,
                          focus: $focus, index: "plugin").frame(width: SettingsMetrics.standardInputWidth)
            }.settingsCardRow()
        }
        .labeledContentStyle(SettingsLabelStyle())
        .settingsCardSurface()
        .padding(16)
    }
}

extension ScriptCommandsRegression {
    private static func pathChecks(_ app: AppModel, target: URL) async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: base)
            SettingsFileSelectionFixture.pathSelection = nil
            app.preferences.screenshotSaveDirectoryPath = nil
        }
        let file = base.appending(path: "file.txt")
        try Data().write(to: file)
        let initial = await PathInputMode.file.initialDirectory(file.path)
        let missing = await PathInputMode.folder.initialDirectory(base.path + "/new/nested")
        precondition(initial.path == base.path && missing.path == base.path)
        let invalid = await PathInputMode.validatedOutput(file.path + "/child", defaultDirectory: base)
        precondition(invalid == nil && PathInputMode.absolute("~/Projects") == NSHomeDirectory() + "/Projects")
        var images = [NSBitmapImageRep]()
        for scheme in [ColorScheme.light, .dark] {
            let window = mount(PathRows(app: app), scheme, width: 520, height: 258)
            defer { window.close() }
            let root = window.contentView!
            let image = try await snapshot(window)
            images.append(image)
            let buttons = descendants(FormButtonAnchor.Anchor.self, in: root)
            let fields = descendants(NSTextField.self, in: root).filter(\.isEditable)
            precondition(buttons.count == 4 && fields.count == 4)
            let rects = buttons.map { $0.convert($0.bounds, to: root) }
            for (i, rect) in rects.enumerated() {
                let text = fields[i].convert(fields[i].bounds, to: root)
                let inputRight = root.bounds.width - 16 - SettingsMetrics.rowHorizontalPadding
                precondition(rect.width == 28 && rect.height == 28 && inputRight - rect.midX == 16)
                precondition(abs(text.midY - rect.midY) <= 1)
                if i > 0 { precondition(abs(rect.midY - rects[i - 1].midY) == 56.5) }
            }
            guard scheme == .dark else { continue }
            let field = fields[0]
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            precondition(pasteboard.setString("~/My Projects", forType: .string))
            precondition(window.makeFirstResponder(field))
            guard let pasteEditor = field.currentEditor() as? NSTextView else { throw CocoaError(.coderValueNotFound) }
            pasteEditor.selectAll(nil)
            precondition(pasteEditor.readSelection(from: pasteboard, type: .string))
            try await Task.sleep(for: .milliseconds(100))
            window.makeFirstResponder(fields[1])
            _ = try await waitFor("pasted home path") {
                app.preferences.screenshotSaveDirectoryPath == NSHomeDirectory() + "/My Projects" ? true : nil
            }
            let path = base.path + "/new folder"
            let editor = try type(path, into: field)
            try await Task.sleep(for: .milliseconds(100))
            editor.insertNewline(nil)
            try await Task.sleep(for: .milliseconds(180))
            _ = try await waitFor("typed output") { app.preferences.screenshotSaveDirectoryPath == path ? true : nil }
            _ = try type("relative", into: field)
            try await Task.sleep(for: .milliseconds(100))
            window.makeFirstResponder(fields[1])
            try await Task.sleep(for: .milliseconds(150))
            precondition(app.preferences.screenshotSaveDirectoryPath == path && field.stringValue != "relative")
            var selections = 0
            SettingsFileSelectionFixture.pathSelection = { directory, isFile in
                precondition(!isFile && directory.path == base.path)
                selections += 1
                return selections == 1 ? nil : base
            }
            _ = try type(base.path + "/unfinished", into: field)
            try await Task.sleep(for: .milliseconds(100))
            buttons[0].action?()
            try await Task.sleep(for: .milliseconds(150))
            precondition(selections == 1 && app.preferences.screenshotSaveDirectoryPath == path)
            buttons[0].action?()
            _ = try await waitFor("directory selection") { app.preferences.screenshotSaveDirectoryPath == base.path ? true : nil }
            let clear = try type("", into: field)
            try await Task.sleep(for: .milliseconds(100))
            clear.insertNewline(nil)
            _ = try await waitFor("default directory") { app.preferences.screenshotSaveDirectoryPath == nil ? true : nil }
        }
        try save([images], to: target.appending(path: "path-inputs-closeup-1to1@2x.png"))
    }
}

import AgentHost
import AppKit
import SwiftUI
import Contracts
import LocalStore

@MainActor @Observable
private final class PanelState {
    var showing = false
    var mounted = false
}

@MainActor
private final class ComposerDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingSourceOperationMask: NSDragOperation = .copy
    var draggingDestinationWindow: NSWindow?
    var draggingLocation: NSPoint = .zero
    var draggedImageLocation: NSPoint = .zero
    nonisolated var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber = 0
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight = .none
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?,
        classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}

    func drop(into editor: NSTextView) {
        draggingDestinationWindow = editor.window
        draggingLocation = editor.convert(NSPoint(x: editor.bounds.midX, y: editor.bounds.midY), to: nil)
        draggingSequenceNumber += 1
        precondition(editor.draggingEntered(self).contains(.copy))
        precondition(editor.draggingUpdated(self).contains(.copy))
        precondition(editor.prepareForDragOperation(self))
        precondition(editor.performDragOperation(self))
        editor.concludeDragOperation(self)
    }
}

@main @MainActor
enum ComposerModelRegression {
    static func composerButton(in view: NSView, label: String) -> NSObject? {
        var visited = Set<ObjectIdentifier>()
        func find(_ node: NSObject) -> NSObject? {
            guard visited.insert(ObjectIdentifier(node)).inserted else { return nil }
            func read(_ selector: Selector) -> AnyObject? {
                guard node.responds(to: selector) else { return nil }
                return node.perform(selector)?.takeUnretainedValue()
            }
            // The cursor view inherits the same label. Only the SwiftUI button owns the action.
            if read(#selector(NSAccessibilityProtocol.accessibilityLabel)) as? String == label,
               read(#selector(NSAccessibilityProtocol.accessibilityRole)) as? String == NSAccessibility.Role.button.rawValue {
                return node
            }
            for child in read(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [NSObject] ?? [] {
                if let result = find(child) { return result }
            }
            for child in (node as? NSView)?.subviews ?? [] {
                if let result = find(child) { return result }
            }
            return nil
        }
        return find(view)
    }

    static func checkEffortShortcuts(app: AppModel, adjustable: ModelProfile, fixed: ModelProfile) async throws {
        let model = AgentModel(app: app)
        // Check the single-option local case before mounting any view that could probe a provider.
        var single = adjustable.configuration
        single.localProvider = .codex
        single.localEfforts = [.medium]
        app.modelConfiguration = single
        let revision = app.modelConfigurationRevision
        model.stepReasoningEffort(by: 1)
        model.stepReasoningEffort(by: -1)
        precondition(model.reasoningEffort == .medium && app.modelConfigurationRevision == revision)
        precondition(model.effortFeedback == EffortFeedback())

        app.modelProfileCatalog = ModelProfileCatalog(profiles: [adjustable, fixed], activeID: adjustable.id)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.prewarmIfNeeded()
        defer {
            model.prefillDraft("")
            controller.releaseIfIdle()
        }
        let window = controller.window!
        func settle() async throws {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            window.contentView?.layoutSubtreeIfNeeded()
            precondition(NSApp.activationPolicy() == .prohibited && !NSApp.isActive && NSApp.keyWindow == nil)
            precondition(!NSApp.windows.contains(where: \.isVisible) && Keychain.systemOperationCount == 0)
        }
        try await settle()
        guard let editor = window.initialFirstResponder as? ComposerTextView,
              window.makeFirstResponder(editor) else { fatalError("Missing live composer") }
        func triggerValue() -> String? {
            let label = NSLocalizedString("思考强度", comment: "")
            return composerButton(in: window.contentView!, label: label)?.value(forKey: "accessibilityValue") as? String
        }
        func arrow(_ up: Bool, _ flags: NSEvent.ModifierFlags = [.control, .shift], repeatKey: Bool = false) -> NSEvent {
            let key = up ? "\u{f700}" : "\u{f701}"
            return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags.union([.function, .numericPad]),
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: repeatKey,
                keyCode: up ? 126 : 125)!
        }
        func press(_ up: Bool, expecting expected: ReasoningEffort?, repeated: Bool = false) async throws {
            let draft = model.draft
            let selection = editor.selectedRanges
            let revision = app.modelConfigurationRevision
            let previous = model.reasoningEffort
            let feedback = model.effortFeedback
            precondition(window.firstResponder === editor && editor.string == draft)
            window.sendEvent(arrow(up, repeatKey: repeated))
            try await settle()
            precondition(window.firstResponder === editor && editor.string == draft && model.draft == draft)
            precondition(editor.selectedRanges == selection && model.reasoningEffort == expected)
            precondition(app.modelConfigurationRevision == revision + (previous == expected ? 0 : 1))
            if let expected {
                precondition(model.effortFeedback.direction == (up ? 1 : -1))
                precondition(model.effortFeedback.boundaryPulse == feedback.boundaryPulse + (previous == expected ? 1 : 0))
                if previous != expected { precondition(model.effortFeedback.previous == previous) }
                let value = triggerValue()
                precondition(value?.hasSuffix("\n" + expected.localizedTitle) == true, "Unexpected effort label \(String(describing: value))")
            } else {
                precondition(triggerValue() == nil && model.effortFeedback == feedback)
            }
        }
        // DeepSeek skips medium and xhigh. Repeats must stay at both ends without a settings write.
        for draft in ["", "第一行\n第二行\n第三行"] {
            model.prefillDraft(draft)
            try await settle()
            if !draft.isEmpty {
                for up in [true, false] {
                    for flags: NSEvent.ModifierFlags in [[], .shift, .option, .command] {
                        editor.setSelectedRange(NSRange(location: 6, length: 0))
                        window.sendEvent(arrow(up, flags))
                        let range = editor.selectedRange()
                        precondition(flags == .shift ? range.length > 0 : range.length == 0 && range.location != 6)
                        precondition(model.reasoningEffort == .off && editor.string == draft)
                    }
                }
                editor.setSelectedRange(NSRange(location: 2, length: 6))
            }
            try await press(true, expecting: .low)
            try await press(true, expecting: .high)
            try await press(true, expecting: .max)
            try await press(true, expecting: .max, repeated: true)
            try await press(false, expecting: .high)
            try await press(false, expecting: .low)
            try await press(false, expecting: .off)
            try await press(false, expecting: .off, repeated: true)
        }
        model.prefillDraft("正文")
        try await settle()
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        try await press(true, expecting: .low)
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: editor.selectedRange())
        precondition(editor.hasMarkedText())
        let composingFeedback = model.effortFeedback
        for up in [true, false] {
            precondition(!window.performKeyEquivalent(with: arrow(up)))
            precondition(editor.hasMarkedText() && model.reasoningEffort == .low)
            precondition(model.effortFeedback == composingFeedback)
        }
        editor.unmarkText()
        try await settle()

        let coordinator = app.shortcutCoordinator
        for modifiers: UInt32 in [0, 512, 2048, 256] {
            precondition(coordinator.applyLocal(.increaseReasoningEffort, code: 126, modifiers: modifiers,
                                                label: "↑") != .accepted)
        }
        let down = app.preferences.shortcut(.decreaseReasoningEffort)
        precondition(coordinator.applyLocal(.increaseReasoningEffort, code: down.code, modifiers: down.modifiers,
                                            label: down.label) != .accepted)
        precondition(coordinator.applyLocal(.increaseReasoningEffort, code: 126, modifiers: 6144, label: "⌃⌥ ↑") == .accepted)
        precondition(!window.performKeyEquivalent(with: arrow(true)))
        precondition(window.performKeyEquivalent(with: arrow(true, [.control, .option])))
        precondition(model.reasoningEffort == .high)
        precondition(coordinator.resetLocal(.increaseReasoningEffort) == .accepted)
        precondition(window.makeFirstResponder(nil) && window.firstResponder !== editor)
        precondition(window.performKeyEquivalent(with: arrow(true)) && model.reasoningEffort == .max)
        precondition(window.makeFirstResponder(editor))
        await model.switchModel(to: fixed.id)
        try await settle()
        precondition(model.modelCatalog.activeID == fixed.id && model.reasoningEffort == nil)
        try await press(true, expecting: nil)
        try await press(false, expecting: nil)
        print("Offscreen effort shortcuts passed with native selection, IME, remapping, clamping and live labels")
    }

    static func checkEffortTrack(model: AgentModel, profile: ModelProfile) async throws {
        let endpoint = ReasoningEffortMenu.trackWidth - ReasoningEffortMenu.endCapRadius
        for count in [2, 5] {
            var track = ReasoningEffortMenu.Track(count: count, isOff: false, hoveredIndex: nil, thumbCenterX: endpoint)
            // The last detent can already be selected while the thumb is still approaching it.
            track.animatableData = endpoint - 0.5
            precondition(!track.showsStarlight)
            track.animatableData = endpoint
            precondition(track.showsStarlight)
            track.animatableData = endpoint - 0.5
            precondition(!track.showsStarlight)
        }

        var active = profile
        active.configuration.localProvider = .codex
        active.configuration.localEfforts = [.low, .medium, .high, .xhigh, .max]
        active.configuration.reasoningEffort = .xhigh
        let catalog = ModelProfileCatalog(profiles: [active], activeID: active.id)
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        for scheme in [ColorScheme.light, .dark] {
            let menu = ReasoningEffortMenu(model: model, catalog: catalog, active: active, showModels: {})
                .background(Color(white: scheme == .dark ? 0.32 : 0.94))
                .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: menu)
            window.setContentSize(host.fittingSize)
            window.contentView = host
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible)
            let pixels = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: pixels)
            // Sample between detents, away from the thumb and the top highlight.
            let scale = CGFloat(pixels.pixelsHigh) / host.bounds.height
            let y = pixels.pixelsHigh - Int((AgentMenuLayout.padding + AgentMenuLayout.rowHeight / 2) * scale)
            let fill = pixels.colorAt(x: pixels.pixelsWide * 2 / 5, y: y)!.usingColorSpace(.sRGB)!
            let rest = pixels.colorAt(x: pixels.pixelsWide * 17 / 20, y: y)!.usingColorSpace(.sRGB)!
            let level = fill.redComponent
            let contrast = scheme == .dark ? level - rest.redComponent : rest.redComponent - level
            precondition(contrast > 0.3 && abs(level - fill.greenComponent) < 0.03 &&
                         abs(level - fill.blueComponent) < 0.03,
                         "Unexpected \(scheme) effort track fill \(fill) against \(rest)")
        }
    }

    static func checkDrops(editor: NSTextView, chat: AgentModel, root: URL) throws {
        let drag = ComposerDrag()
        let board = drag.draggingPasteboard
        defer { board.releaseGlobally() }
        let draft = chat.draft
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 10, pixelsHigh: 10,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = bitmap.representation(using: .png, properties: [:])!
        let screenshot = root.appending(path: "1Capture_test.png")
        try png.write(to: screenshot)
        let item = NSPasteboardItem()
        item.setString(screenshot.path, forType: .string)
        item.setString(screenshot.absoluteString, forType: .fileURL)
        item.setData(png, forType: .png)
        precondition(board.writeObjects([item]))
        drag.drop(into: editor)
        try FileManager.default.removeItem(at: screenshot)
        precondition(chat.attachments.count == 1 && chat.attachments[0].kind == .image)
        let file = chat.attachments[0]
        let copy = URL(filePath: file.path)
        let contents = try Data(contentsOf: copy)
        precondition(copy.lastPathComponent == screenshot.lastPathComponent && contents == png)
        precondition(chat.attachmentThumbnails[file.id] != nil)

        board.clearContents()
        precondition(board.setData(png, forType: .png))
        drag.drop(into: editor)
        precondition(chat.attachments.map(\.kind) == [.image, .image])
        precondition(editor.string == draft && chat.draft == draft)
        for attachment in chat.attachments { chat.removeAttachment(attachment) }

        board.clearContents()
        precondition(board.setString(screenshot.path, forType: .string))
        drag.drop(into: editor)
        precondition(chat.attachments.isEmpty && editor.string.contains(screenshot.path))
        chat.prefillDraft(draft)
    }

    static func checkAntigravity(_ app: AppModel) async throws {
        let rows = ["gemini-4-neon", "gemini-helium", "gemini-4-carbon", "gemini-4-hydrogen"].flatMap { family in
            ["low", "medium", "high", "xhigh"].compactMap { level -> String? in
                if family == "gemini-4-carbon" && level == "xhigh" { return nil }
                return "\(family)-\(level)\tGemini"
            }
        } + ["gemini-pro-orchestrator-neon\tNeon", "gemini-pro-orchestrator\tCarbon"]
        let models = try AntigravityModels.catalog(Data(rows.joined(separator: "\n").utf8))
        app.localCatalogs[.antigravity] = models
        defer { app.localCatalogs[.antigravity] = nil }
        let profile = ModelProfile.local(.antigravity, model: models.models[0])
        let catalog = ModelProfileCatalog(profiles: [profile], activeID: profile.id)
        app.modelProfileCatalog = catalog
        defer { app.modelProfileCatalog = .init() }
        let model = AgentModel(app: app)
        let choices = model.modelChoices(in: catalog)
        precondition(choices.map { $0.configuration.availableEfforts.count } == [4, 4, 3, 4, 0, 0])
        precondition(choices.allSatisfy { $0.configuration.capabilities.tools == .available })
        precondition(choices[0].menuDetails == "Gemini Neon\nAntigravity")
        precondition(app.configuration(for: choices[4].choiceID)?.reasoningEffort == nil)
        let defaults = models.models.map { ModelProfile.local(.antigravity, model: $0) }
        precondition(defaults.map(\.currentEffort) == [.high, .high, .medium, .medium, nil, nil])
        let menu = ComposerModelMenu()
        menu.open(model: model, trigger: CGRect(x: 350, y: 360, width: 80, height: 28),
                  containerSize: CGSize(width: 524, height: 430))
        let list = menu.choices!
        precondition(list.options.map(\.title) == ["Gemini Neon", "Gemini Helium", "Gemini Carbon",
            "Gemini Hydrogen", "Orchestrator (Neon)", "Orchestrator (Carbon)"])
        precondition(list.options.allSatisfy { $0.image === LocalAIProvider.antigravity.providerIcon })
        let size = CGSize(width: ReasoningEffortMenu.width, height: ReasoningEffortMenu.height)
        for scheme in [ColorScheme.light, .dark] {
            let content = HStack(spacing: 20) {
                SettingsChoiceSurface(isExpanded: true, triggerSize: .zero,
                                      menuSize: list.placement.menuRect.size, alignment: .topLeading) {
                    SettingsChoiceMenuContent(model: list)
                }
                VStack(spacing: 16) {
                    ForEach([0, 2], id: \.self) { index in
                        SettingsChoiceSurface(isExpanded: true, triggerSize: .zero, menuSize: size, alignment: .topLeading) {
                            ReasoningEffortMenu(model: model, catalog: catalog, active: defaults[index], showModels: {})
                        }
                    }
                }
            }
            .padding(24)
            .background(SolidWindowPalette.windowBackground(scheme))
            .environment(\.displayScale, 2)
            .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: content)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host
            try await Task.sleep(for: .milliseconds(350))
            host.layoutSubtreeIfNeeded()
            precondition(!NSApp.isActive && !window.isVisible && Keychain.systemOperationCount == 0)
            if let directory = ProcessInfo.processInfo.environment["ASKY_COMPOSER_EXPORT"] {
                let image = snapshot(host)
                try image.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: directory).appending(path: "antigravity-\(scheme)@2x.png"))
            }
            window.contentView = nil
        }
        await model.switchModel(to: profile.id, name: choices[5].configuration.modelName)
        precondition(model.reasoningEffort == nil && app.modelConfiguration?.modelName == "gemini-pro-orchestrator")
        await model.switchModel(to: profile.id, name: choices[2].configuration.modelName)
        precondition(model.reasoningEffort == .medium)
        print("PASS Antigravity templates, families, pinned quick action and 4/3/0 effort levels")
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated)
        let model = AgentModel(app: app)
        let profiles = ModelProviderPreset.all.flatMap { preset in
            preset.models.map { name in
                ModelProfile(provider: preset.id, configuration: ModelConfiguration(
                    baseURL: URL(string: preset.baseURL)!, modelName: name, credentialRef: "test"))
            }
        }
        if let index = CommandLine.arguments.firstIndex(of: "--effort-layout") {
            try await checkEffortLayout(app: app, profiles: profiles, language: CommandLine.arguments[index + 1])
            return
        }
        try await checkAntigravity(app)
        let glm = profiles.first { $0.provider == "glm" }!
        let fixed = profiles.first { $0.provider == "openai" }!
        let deepSeek = profiles.filter { $0.provider == "deepseek" }
        try await checkEffortShortcuts(app: app, adjustable: deepSeek[0], fixed: fixed)
        try await checkImagePreview(app: app, profile: deepSeek[0], root: root)
        precondition(glm.menuTitle == "GLM 5.3 Flash")
        precondition(deepSeek.map(\.menuTitle) == ["DeepSeek Flash", "DeepSeek V4 Pro"])
        precondition(profiles.first { $0.configuration.modelName == "MiniMax-M3.1-Flash" }?.menuTitle == "MiniMax 3.1 Flash")
        precondition(Set(profiles.map(\.menuTitle)).count == profiles.count)
        var localProfile = glm
        localProfile.configuration.localProvider = .opencode
        localProfile.configuration.modelName = "anthropic/claude-opus-5.6"
        precondition(localProfile.menuTitle == "Opus 5.6")
        localProfile.configuration.modelName = "vendor/unknown-model"
        precondition(localProfile.menuTitle == "vendor/unknown-model")
        localProfile.configuration.localProvider = .claude
        localProfile.configuration.modelName = "claude-opus-5-5"
        precondition(localProfile.menuTitle == "Opus 5.5")
        localProfile.configuration.modelName = "claude-sonnet-4-5-20250929"
        precondition(localProfile.menuTitle == "Sonnet 4.5 20250929")
        localProfile.configuration.localProvider = .codex
        localProfile.configuration.modelName = "gpt-5.6-luna"
        precondition(localProfile.menuTitle == "GPT 5.6 Luna")
        precondition(localProfile.menuDetails == "gpt-5.6-luna\nCodex")
        localProfile.configuration.localProvider = nil
        localProfile.provider = "custom"
        precondition(localProfile.menuTitle == "gpt-5.6-luna")
        // One saved provider must expose every model and keep pins independent of chat.
        app.modelProfileCatalog = ModelProfileCatalog(profiles: [deepSeek[0]], activeID: deepSeek[0].id)
        let single = ComposerModelMenu()
        single.open(model: model, trigger: CGRect(x: 350, y: 360, width: 80, height: 28),
                    containerSize: CGSize(width: 524, height: 430))
        precondition(single.choices?.options.map(\.title) == deepSeek.map(\.menuTitle))
        let defaults = QuickActionSettings()
        let followChat = defaults.modelChoice(for: QuickAction())
        let pinned = deepSeek[0].choiceID
        app.preferences.quickActions.actions[0].profileID = pinned.profileID
        single.choices?.onSelect(1)
        try await Task.sleep(for: .milliseconds(150))
        precondition(app.configuration(for: followChat)?.modelName == deepSeek[1].configuration.modelName)
        precondition(app.preferences.quickActions.actions[0].modelChoice == pinned)
        precondition(app.configuration(for: pinned)?.modelName == deepSeek[0].configuration.modelName)
        precondition(app.modelConfiguration?.modelName == deepSeek[1].configuration.modelName)
        precondition(model.modelCatalog.activeID == pinned.profileID && model.modelCatalog.profiles.count == 1)
        await model.switchModel(to: pinned.profileID, name: "removed")
        precondition(app.modelConfiguration?.modelName == deepSeek[1].configuration.modelName)
        var limitedGLM = glm
        limitedGLM.selectedModels = [glm.configuration.modelName]
        var limitedOpenAI = fixed
        limitedOpenAI.selectedModels = [fixed.configuration.modelName]
        let choices = [limitedGLM, deepSeek[0], limitedOpenAI]
        app.modelProfileCatalog = ModelProfileCatalog(profiles: choices, activeID: glm.id)
        for profile in profiles {
            precondition(profile.providerIcon === NSImage(named: "ModelProvider-" + profile.provider))
            precondition(profile.providerIcon.isTemplate, profile.provider)
        }
        for provider in LocalAIProvider.allCases {
            var local = glm
            local.configuration.localProvider = provider
            precondition(provider.providerIcon === NSImage(named: "ModelProvider-" + provider.rawValue))
            precondition(provider.providerIcon.isTemplate, provider.rawValue)
            precondition(local.providerIcon === provider.providerIcon)
        }
        precondition(model.reasoningEffort == .low)
        try await checkEffortTrack(model: model, profile: glm)
        let size = NSHostingView(rootView: ReasoningEffortPicker(model: model, showing: .constant(false))).fittingSize
        precondition(size.width < 100 && size.height == 28, "Compact picker grew to \(size)")

        let twoRows = AgentMenuLayout.padding * 2 + AgentMenuLayout.rowHeight * 2 + AgentMenuLayout.rowSpacing
        precondition(ReasoningEffortMenu.width == AgentMenuLayout.width && ReasoningEffortMenu.height == twoRows)
        precondition(ComposerCapabilityMentionMenu.height(for: 2) == twoRows)
        func checkModelMenu(_ menu: SettingsChoiceOverlayModel) {
            let count = CGFloat(menu.options.count)
            let rows = count * AgentMenuLayout.rowHeight + (count - 1) * AgentMenuLayout.rowSpacing
            let height = SettingsChoiceLayout.searchHeaderTotalHeight + 4 + rows + AgentMenuLayout.padding
            precondition(menu.menuRows == AgentMenuLayout.rows)
            precondition(menu.placement.menuRect.width >= AgentMenuLayout.width)
            precondition(menu.placement.menuRect.height == ceil(height))
        }

        // Exercise the real menus in a window that is never ordered on screen.
        let morph = MenuMorphRegression()
        morph.observe()
        defer { morph.stop() }
        let state = PanelState()
        let modelMenu = ComposerModelMenu()
        @Bindable var panel = state
        let content = ReasoningEffortPicker(model: model, showing: $panel.showing)
            .padding(24)
            .frame(width: 524, height: 430, alignment: .bottomTrailing)
            .modifier(ReasoningEffortMenuPresentation(
                model: model, showing: $panel.showing, isOverlayMounted: $panel.mounted, modelMenu: modelMenu
            ))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 524, height: 430),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: content)
        window.contentView = host
        func wait() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(450))
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible)
        }
        func anchor(_ view: NSView) -> SettingsChoiceAnchorView? {
            if let choice = view as? SettingsChoiceAnchorView { return choice }
            return view.subviews.lazy.compactMap { anchor($0) }.first
        }
        try await wait()
        precondition(anchor(host) == nil)
        state.showing = true
        try await wait()
        precondition(state.mounted)
        let presenter = SettingsChoicePresenter.shared
        func hasSearchField(_ view: NSView) -> Bool {
            view is NSTextField || view.subviews.contains { hasSearchField($0) }
        }
        func openModels() async throws -> SettingsChoiceOverlayModel {
            precondition(state.mounted && state.showing && anchor(host) == nil)
            let trigger = CGRect(x: host.bounds.width - 24 - size.width, y: host.bounds.height - 24 - size.height,
                                 width: size.width, height: size.height)
            modelMenu.open(model: model, trigger: trigger, containerSize: host.bounds.size)
            try await wait()
            guard let menu = modelMenu.choices else { fatalError("Missing inline model search") }
            precondition(state.mounted && state.showing && presenter.activeOverlay == nil)
            checkModelMenu(menu)
            precondition(menu.placement.menuRect.maxX == host.bounds.width - 24)
            precondition(abs(menu.placement.menuRect.maxY - (host.bounds.height - 24)) <= 1)
            precondition(hasSearchField(host), "Search should be in the original view hierarchy")
            return menu
        }
        func press(_ code: UInt16) {
            NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!)
        }
        precondition(!hasSearchField(host))
        try await morph.close("Effort Escape", in: host, mounted: { state.mounted }) { press(53) }
        state.showing = true
        try await wait()
        press(53)
        try await Task.sleep(for: .milliseconds(24))
        state.showing = true
        try await wait()
        try await morph.close("Effort reopen", in: host, mounted: { state.mounted }) {
            MenuMorphRegression.outside(window)
        }
        state.showing = true
        try await wait()
        let menu = try await openModels()
        precondition(menu.selectedIndex == 0 && menu.searchable && menu.options.allSatisfy { $0.image != nil })
        menu.searchQuery = "openai"
        precondition(menu.filteredOptions.map(\.title) == [fixed.menuTitle])
        menu.searchQuery = "glm-5.3-flash"
        precondition(menu.filteredOptions.map(\.title) == [glm.menuTitle])
        menu.searchQuery = "deepseek"
        precondition(menu.filteredOptions.map(\.title) == deepSeek.map(\.menuTitle))
        press(53)
        try await wait()
        precondition(state.mounted && state.showing && modelMenu.choices == nil)

        let reopened = try await openModels()
        precondition(reopened.searchQuery.isEmpty)
        press(125)
        precondition(reopened.activeSelectionID == 1)
        press(36)
        try await wait()
        precondition(model.modelCatalog.activeID == deepSeek[0].id && model.reasoningEffort == .off && state.mounted)
        precondition(modelMenu.choices == nil)
        model.reasoningEffort = .high
        try await wait()
        let next = try await openModels()
        try await morph.close("Effort to fixed model", in: host, mounted: { state.mounted }) {
            next.onSelect(next.options.count - 1)
        }
        precondition(!state.mounted && !state.showing && model.reasoningEffort == nil && modelMenu.choices == nil)
        anchor(host)!.openMenu()
        try await wait()
        precondition(presenter.activeOverlay?.model.presentation == .morph)
        checkModelMenu(presenter.activeOverlay!.model)
        presenter.activeOverlay!.model.onSelect(1)
        try await wait()
        precondition(model.reasoningEffort == .high && !state.mounted && presenter.activeOverlay == nil)
        state.showing = true
        try await wait()
        _ = try await openModels()
        try await morph.close("Model list outside", in: host, mounted: { state.mounted }) {
            MenuMorphRegression.outside(window)
        }
        morph.stop()
        precondition(!state.mounted && !state.showing && modelMenu.choices == nil && !hasSearchField(host))
        app.activeConversationIDs.insert("busy")
        await model.switchModel(to: fixed.id)
        precondition(model.modelCatalog.activeID == deepSeek[0].id)

        // Change the keyboard gate while the same confirmation dialog remains mounted.
        var confirmations = 0
        func dialog(disabled: Bool) -> some View {
            Color.clear.modifier(ChatDeleteConfirmPresentation(
                isPresented: true, confirmDisabled: disabled,
                onCancel: {}, onConfirm: { confirmations += 1 }))
        }
        let dialogHost = NSHostingView(rootView: dialog(disabled: false))
        window.contentView = dialogHost
        for disabled in [false, true, false] {
            dialogHost.rootView = dialog(disabled: disabled)
            dialogHost.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let before = confirmations
            press(36)
            precondition(confirmations == before + (disabled ? 0 : 1))
        }

        // Exercise the real composer and the add menu without ordering the window on screen.
        let chat = AgentModel(app: app)
        let chatHost = NSHostingView(rootView: AgentView(model: chat).frame(width: 560, height: 680))
        window.setContentSize(NSSize(width: 560, height: 680))
        window.contentView = chatHost
        func settle() async throws {
            chatHost.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            chatHost.layoutSubtreeIfNeeded()
            precondition(!window.isVisible)
        }
        func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            if let result = view as? T { return result }
            return view.subviews.lazy.compactMap { find(type, in: $0) }.first
        }
        try await settle()
        guard let add = find(SettingsMoreMenuAnchorView.self, in: chatHost),
              let editor = find(NSTextView.self, in: chatHost) else { fatalError("Missing composer controls") }
        precondition(add.itemTitles == [NSLocalizedString("上传文件", comment: ""), NSLocalizedString("选择功能", comment: "")])
        let button = add.convert(add.bounds, to: chatHost)
        let scroll = editor.enclosingScrollView!
        precondition(abs(scroll.convert(scroll.bounds, to: chatHost).minX - button.maxX) < 1)
        // Screenshot OCR must append even if the user has selected existing text,
        // and use the live draft after recognition rather than an earlier snapshot.
        let messagesBeforeOCR = chat.items.count
        chat.prefillDraft("保留：先比较 A / B")
        try await settle()
        editor.setSelectedRange(NSRange(location: 0, length: 2))
        let revisionBeforeOCR = chat.composerResetRevision
        precondition(chat.appendScreenshotOCRText("  OCR CHECK 123  "))
        try await settle()
        precondition(editor.string == "保留：先比较 A / B\n\nOCR CHECK 123")
        precondition(chat.draft == editor.string && chat.pendingTextInsertions.isEmpty)
        precondition(chat.composerResetRevision == revisionBeforeOCR)
        let draftWithOCR = chat.draft
        let focusRevision = chat.quoteFocusRevision
        precondition(!chat.appendScreenshotOCRText(nil))
        precondition(!chat.appendScreenshotOCRText(" \n\t "))
        try await settle()
        precondition(chat.draft == draftWithOCR && editor.string == draftWithOCR)
        precondition(chat.quoteFocusRevision == focusRevision && chat.composerResetRevision == revisionBeforeOCR)
        // A later editor edit (while recognition was in progress) is preserved.
        chat.prefillDraft("更新后的草稿")
        try await settle()
        precondition(chat.appendScreenshotOCRText("第二次识别"))
        try await settle()
        precondition(editor.string == "更新后的草稿\n\n第二次识别" && chat.draft == editor.string)
        // Empty composers get no leading separator.
        chat.prefillDraft("")
        try await settle()
        precondition(chat.appendScreenshotOCRText("OCR ONLY"))
        try await settle()
        precondition(editor.string == "OCR ONLY" && chat.draft == editor.string)
        try await settle()
        precondition(chat.items.count == messagesBeforeOCR && !chat.isRunning)
        precondition(editor.string == "OCR ONLY" && chat.pendingTextInsertions.isEmpty)

        // A hidden window with unsent text must not be torn down during OCR.
        let hidden = AgentWindowController(model: AgentModel(app: app), presentation: WindowPresentation())
        hidden.prewarmIfNeeded()
        hidden.model.prefillDraft("隐藏的草稿")
        hidden.releaseIfIdle()
        precondition(hidden.hasLoadedWindow)
        hidden.model.prefillDraft("")
        hidden.releaseIfIdle()
        precondition(!hidden.hasLoadedWindow)

        chat.prefillDraft("🔎Ask后文")
        try await settle()
        try checkDrops(editor: editor, chat: chat, root: root)
        try await settle()
        editor.setSelectedRange(NSRange(location: 5, length: 0))
        window.makeFirstResponder(nil)
        try await settle()
        add.openMenu()
        try await settle()
        let actions = SettingsMoreMenuPresenter.shared
        guard let overlay = actions.activeOverlay else { fatalError("Missing add menu") }
        precondition(overlay.model.menuRows == AgentMenuLayout.rows)
        precondition(overlay.model.placement.menuRect.size == CGSize(width: AgentMenuLayout.width, height: twoRows))
        precondition(overlay.model.entries.compactMap(\.title) == add.itemTitles)
        precondition(overlay.model.entries.compactMap(\.icon) == ["attachment", "at"])
        precondition(chat.draft == "🔎Ask后文")
        overlay.model.onInvoke(1)
        try await settle()
        precondition(actions.activeOverlay == nil && window.firstResponder === editor)
        precondition(editor.string == "🔎Ask@后文" && chat.draft == editor.string)
        precondition(editor.selectedRange() == NSRange(location: 6, length: 0))
        precondition(chat.pendingTextInsertions.isEmpty && chat.capabilityTags.isEmpty)

        // Keep the @ menu at either edge on key repeat, even with more than a page of results.
        func mentionScroll(in view: NSView) -> NSScrollView? {
            if let probe = view as? ScrollIndicatorProbe.ProbeView, let pane = probe.enclosingScrollView,
               abs(pane.bounds.width - (AgentMenuLayout.width - 2 * AgentMenuLayout.padding)) < 1 {
                return pane
            }
            return view.subviews.lazy.compactMap { mentionScroll(in: $0) }.first
        }
        guard let pane = mentionScroll(in: chatHost), let document = pane.documentView else {
            fatalError("Missing @ menu scroll view")
        }
        let bottom = document.bounds.height - pane.documentVisibleRect.height
        precondition(bottom > 0)
        func arrow(_ code: UInt16) {
            editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: true, keyCode: code)!)
        }
        arrow(126)
        try await settle()
        precondition(abs(pane.documentVisibleRect.minY) < 1)
        for _ in chat.availableCapabilityOptions.dropFirst() { arrow(125) }
        try await settle()
        precondition(abs(pane.documentVisibleRect.minY - bottom) < 1)
        arrow(125)
        try await settle()
        precondition(abs(pane.documentVisibleRect.minY - bottom) < 1)
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                            wheel1: -60, wheel2: 0, wheel3: 0)!
        pane.scrollWheel(with: NSEvent(cgEvent: wheel)!)
        try await settle()
        precondition(abs(pane.documentVisibleRect.minY - bottom) < 1)
        precondition(editor.selectedRange() == NSRange(location: 6, length: 0))

        editor.insertText("settings", replacementRange: editor.selectedRange())
        try await settle()
        let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        editor.keyDown(with: enter)
        try await settle()
        precondition(chat.capabilityTags.map(\.source) == [.askySettings])
        precondition(chat.draft == "🔎Ask后文" && editor.string == "🔎Ask\u{fffc}后文")
        precondition(editor.selectedRange() == NSRange(location: 6, length: 0))
        precondition(chat.capabilityTags.first?.utf16Offset == 5)
        let edited = ChatItem(id: "edited", kind: .user, text: chat.draft, capabilityTags: chat.capabilityTags)
        precondition(edited.copyableText == "🔎Ask@" + chat.capabilityTags[0].badgeText + "后文")
        guard let tag = find(ComposerCapabilityTagView.self, in: editor) else { fatalError("Missing inline tag") }
        for offset in [0, 5, 6, editor.string.utf16.count] {
            let caret = editor.firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil)
            precondition(caret.height > 0 && caret.minX.isFinite && caret.minY.isFinite)
        }
        let original = tag.frame
        precondition(original.height == ComposerCapabilityTagChip.height && !tag.rootView.hovering)
        precondition(abs(original.midY - editor.visibleRect.midY) < 1)
        let point = tag.convert(NSPoint(x: tag.bounds.midX, y: tag.bounds.midY), to: nil)
        func crossing(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.enterExitEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
        }
        tag.mouseEntered(with: crossing(.mouseEntered))
        try await settle()
        precondition(tag.rootView.hovering && tag.frame == original)
        tag.mouseExited(with: crossing(.mouseExited))
        try await settle()
        precondition(!tag.rootView.hovering && tag.frame == original)
        precondition(abs(scroll.convert(scroll.bounds, to: chatHost).minX - button.maxX) < 1)
        editor.deleteBackward(nil)
        try await settle()
        precondition(chat.capabilityTags.isEmpty && tag.superview == nil && chat.draft == "🔎Ask后文")

        editor.undoManager?.undo()
        try await settle()
        guard let restored = find(ComposerCapabilityTagView.self, in: editor) else { fatalError("Missing restored tag") }
        precondition(chat.capabilityTags.map(\.source) == [.askySettings] && chat.draft == "🔎Ask后文")
        precondition(chat.capabilityTags.first?.utf16Offset == 5)
        restored.rootView.onRemove()
        try await settle()
        precondition(chat.capabilityTags.isEmpty && editor.string == "🔎Ask后文")

        // A typed @ still ignores email addresses.
        precondition(ComposerMentionMatch.detect(in: "发邮件给 niall@asky.work") == nil)
        precondition(ComposerMentionMatch.detect(in: "帮我查一下 @sn")?.query == "sn")

        // Verify Launcher scoped handoff carries @ capability tags into AgentModel.
        let launcherModel = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: true)
        app.settings.enabledSources.insert(.chrome)
        app.preferences.browserSearchEnabled = false
        precondition(!chat.availableCapabilityOptions.contains { $0.source == .chrome })
        app.preferences.browserSearchEnabled = true
        let chromeOptions = chat.availableCapabilityOptions.filter { $0.source == .chrome }
        precondition(chromeOptions.count == 2)
        let tabs = chromeOptions[0], bookmarks = chromeOptions[1]
        precondition(tabs.id != bookmarks.id && tabs.matches(query: "tabs") && !tabs.matches(query: "bm"))
        precondition(bookmarks.matches(query: "bm") && !bookmarks.matches(query: "tabs"))
        let tabHint = AgentCapabilityCatalog.contextGuidance(for: [tabs.makeTag()], activeSources: [.chrome])
        let markHint = AgentCapabilityCatalog.contextGuidance(for: [bookmarks.makeTag()], activeSources: [.chrome])
        precondition(tabHint.contains("chrome_list_tabs") && !tabHint.contains("chrome_search_bookmarks"))
        precondition(markHint.contains("chrome_search_bookmarks") && !markHint.contains("chrome_list_tabs"))
        launcherModel.inputState.enterBookmarks("")
        precondition(launcherModel.currentAICapabilityTag(includingSelection: false) == bookmarks.makeTag())
        launcherModel.inputState.enterTabs("")
        precondition(launcherModel.currentAICapabilityTag(includingSelection: false) == tabs.makeTag())
        launcherModel.inputState.leaveCommand()
        app.settings.enabledSources.remove(.chrome)
        precondition(!chat.availableCapabilityOptions.contains { $0.source == .chrome })

        var receivedHandoff: AgentDraftHandoff?
        launcherModel.onAskAIHandoff = { receivedHandoff = $0 }
        launcherModel.setFilter(.quickLinks, query: "GitHub")
        launcherModel.submit(.submitToAI)
        precondition(receivedHandoff?.prompt == "GitHub")
        precondition(receivedHandoff?.capabilityTags.first?.source == .quicklinks)
        if let receivedHandoff {
            model.applyLauncherHandoff(receivedHandoff)
            precondition(model.draft == "GitHub" && model.capabilityTags.first?.source == .quicklinks)
        }

        // Verify SnippetForm (New/Edit Snippet) Ask AI handoff carries @Snippets tag + draft context.
        launcherModel.editSnippet(nil, text: "niall@asky.work", direct: true)
        guard let snippetForm = launcherModel.snippetForm else {
            preconditionFailure("Expected SnippetForm")
        }
        snippetForm.draft.name = "工作邮箱"
        snippetForm.draft.keyword = ";mail"
        receivedHandoff = nil
        launcherModel.askAIFromSnippetForm(snippetForm)
        precondition(launcherModel.snippetForm == nil)
        precondition(receivedHandoff?.capabilityTags.first?.source == .snippets)
        precondition(receivedHandoff?.capabilityTags.first?.contextTitle == "工作邮箱")
        precondition(receivedHandoff?.capabilityTags.first?.contextPayload?.contains("niall@asky.work") == true)

        // Reopen a real conversation. The native selectable paragraph must contain both
        // badges, in order, even after Markdown removes formatting before the first one.
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Inline mentions")
        var first = tabs.makeTag()
        var second = bookmarks.makeTag()
        let prefix = "🔎**查看**"
        first.utf16Offset = prefix.utf16.count
        second.utf16Offset = prefix.utf16.count + 1
        let message = prefix + "和的内容"
        _ = try store.append(conversationID: cid, role: "user", text: message,
                             presentation: MessagePresentation(capabilityTags: [first, second]))
        await chat.open(cid)
        try await settle()
        precondition(chat.items.first?.text == message)
        precondition(chat.items.first?.copyableText == prefix + "@" + first.title + "和@" + second.title + "的内容")
        guard let paragraph = find(ChatSelectableTextView.self, in: chatHost) else {
            fatalError("Missing user paragraph")
        }
        precondition(paragraph.string == "🔎查看\u{fffc}和\u{fffc}的内容", paragraph.string)
        paragraph.setSelectedRange(NSRange(location: 0, length: paragraph.string.utf16.count))
        precondition(paragraph.localSelectedContent == "🔎查看@" + first.title + "和@" + second.title + "的内容")
        let legacy = ChatItem(id: "legacy", kind: .user, text: "查看", capabilityTags: [tabs.makeTag()])
        precondition(legacy.copyableText == "@" + first.title + "查看")
        first.utf16Offset = 0
        second.utf16Offset = 0
        let adjacent = ChatItem(id: "pair", kind: .user, text: "\n查看", capabilityTags: [first, second])
        precondition(adjacent.copyableText == "@" + first.title + "@" + second.title + "\n查看")

        precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        print("Offscreen composer model checks passed, compact size \(size)")
    }
}

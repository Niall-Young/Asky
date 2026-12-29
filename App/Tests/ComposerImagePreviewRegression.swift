import AppKit
import Contracts
import SwiftUI
import LocalStore
import Theme
import ToolService

extension ComposerModelRegression {
    private static func checkEffortSize(_ frame: CGRect, effort: ReasoningEffort) {
        let title = effort.localizedTitle
        let text = NSHostingView(rootView: Text(title).font(.system(size: 13)).fixedSize()).fittingSize
        // Full single-line text plus the icon, chevron, two 5 pt gaps and two 7 pt insets.
        let expected = text.width + AgentMenuLayout.iconSize + 11 + 2 * 5 + 2 * 7
        precondition(text.height <= 26 && frame.height == 28 && abs(frame.width - expected) <= 1,
                     "\(title): expected \(expected) × 28, got \(frame)")
    }

    static func checkEffortLayout(app: AppModel, profiles: [ModelProfile], language: String) async throws {
        precondition(Bundle.main.preferredLocalizations.first == language)
        precondition(ComposerMorphMotion.effortAnimation(reduceMotion: true) == nil)
        precondition(ComposerMorphMotion.animation(reduceMotion: true) == nil)
        let previousGlass = SurfaceCompatibility.state.liquidGlassEnabled
        defer { SurfaceCompatibility.state.liquidGlassEnabled = previousGlass }
        SurfaceCompatibility.state.liquidGlassEnabled = false
        var panes: [NSBitmapImageRep] = []
        for scheme in language == "zh-Hans" ? [ColorScheme.light, .dark] : [.light] {
            let glm = profiles.first { $0.provider == "glm" }!
            app.modelProfileCatalog = ModelProfileCatalog(profiles: [glm], activeID: glm.id)
            let model = AgentModel(app: app)
            let draft = "帮我整理一下今天的会议记录"
            model.prefillDraft(draft)
            let previewHeight = AgentLayout.singleLineComposerOuterHeight + AgentLayout.composerBottomPadding
            let size = CGSize(width: 460, height: language == "zh-Hans" ? previewHeight : 124)
            let window = AgentWindow(contentRect: CGRect(origin: .zero, size: size),
                                     styleMask: .borderless, backing: .buffered, defer: false)
            window.model = model
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            var showing = false
            let host = NSHostingView(rootView: Composer(model: model,
                showingReasoningMenu: Binding(get: { showing }, set: { showing = $0 }),
                spaceBelow: 0, compactState: ComposerCompactState())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .background(SolidWindowPalette.windowBackground(scheme))
                .environment(\.colorScheme, scheme))
            window.contentView = host
            defer { window.contentView = nil }
            func settle() async throws {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(350))
                host.layoutSubtreeIfNeeded()
                precondition(NSApp.activationPolicy() == .prohibited && !NSApp.isActive && NSApp.keyWindow == nil)
                precondition(!NSApp.windows.contains(where: \.isVisible) && Keychain.systemOperationCount == 0)
            }
            try await settle()
            let editor = window.initialFirstResponder as! ComposerTextView
            let scroll = editor.enclosingScrollView!
            var selection = NSRange(location: draft.utf16.count, length: 0)
            precondition(window.makeFirstResponder(editor))
            editor.setSelectedRange(selection)
            func button(_ label: String) -> NSObject {
                guard let button = composerButton(in: host, label: L10n.text(label)) else { fatalError(label) }
                return button
            }
            func frame(_ label: String) -> CGRect {
                let value = button(label).value(forKey: "accessibilityFrame") as! NSValue
                return host.convert(window.convertFromScreen(value.rectValue), from: nil)
            }
            func check(_ effort: ReasoningEffort, inline: Bool? = nil) async throws -> CGRect {
                let reflow = inline != nil && editor.isSingleLine != inline
                model.reasoningEffort = effort
                if reflow {
                    // AX reports fractional positions while the AppKit viewport snaps to pixels.
                    for _ in 0..<8 {
                        try await Task.sleep(for: .milliseconds(24))
                        host.layoutSubtreeIfNeeded()
                        let field = host.convert(scroll.bounds, from: scroll)
                        let picker = frame("思考强度")
                        let inside = field.insetBy(dx: 1, dy: 1)
                        let voice = frame("语音输入")
                        precondition(!inside.intersects(picker) && !inside.intersects(frame("添加"))
                                     && picker.maxX <= voice.minX && voice.maxX <= frame("发送消息").minX
                                     && field.width >= editor.singleLineContentWidth(),
                                     "\(language) \(effort) during reflow: \(field) vs \(picker)")
                    }
                }
                try await settle()
                let trigger = frame("思考强度")
                checkEffortSize(trigger, effort: effort)
                let buttons = [frame("添加"), trigger, frame("语音输入"), frame("发送消息")]
                let field = host.convert(scroll.bounds, from: scroll)
                precondition(model.reasoningEffort == effort)
                if let inline {
                    precondition(editor.isSingleLine == inline, "\(language) \(effort), editor \(field), picker \(trigger)")
                }
                precondition(host.bounds.contains(field) && editor.singleLineContentWidth() <= field.width)
                for rect in buttons {
                    precondition(host.bounds.contains(rect) && !rect.intersects(field), "\(rect) vs \(field)")
                }
                for (left, right) in zip(buttons, buttons.dropFirst()) {
                    precondition(left.maxX <= right.minX && abs(left.midY - right.midY) <= 1)
                }
                if editor.isSingleLine {
                    precondition(abs(field.maxX - trigger.minX) <= 1)
                } else {
                    precondition(field.width > trigger.minX && abs(field.midY - trigger.midY) >= 28)
                }
                showing = false
                precondition((button("思考强度") as AnyObject).accessibilityPerformPress?() == true && showing)
                precondition(window.firstResponder === editor && editor.selectedRange() == selection && editor.string == draft)
                return trigger
            }

            var widths: [ReasoningEffort: CGFloat] = [:]
            for effort in [ReasoningEffort.low, .high, .max] {
                widths[effort] = try await check(effort).width
                if language == "zh-Hans", ProcessInfo.processInfo.environment["ASKY_COMPOSER_EXPORT"] != nil {
                    // A 1× offscreen window otherwise upscales cached toolbar glyphs.
                    func redraw(_ layer: CALayer) {
                        if String(describing: Swift.type(of: layer)) == "CGDrawingLayer", layer.contentsScale < 2 {
                            layer.contentsScale = 2
                            layer.setNeedsDisplay()
                            layer.displayIfNeeded()
                        }
                        layer.sublayers?.forEach { redraw($0) }
                    }
                    if let layer = host.layer { redraw(layer) }
                    panes.append(snapshot(host))
                }
            }
            window.setContentSize(CGSize(width: size.width, height: 124))
            for provider in ["minimax", "qwen"] {
                let profile = profiles.first { $0.provider == provider }!
                app.modelProfileCatalog = ModelProfileCatalog(profiles: [profile], activeID: profile.id)
                for effort in profile.configuration.availableEfforts where widths[effort] == nil {
                    widths[effort] = try await check(effort).width
                }
            }
            precondition(widths.count == ReasoningEffort.allCases.count)
            let wide: ReasoningEffort = language == "zh-Hans" ? .max : .off
            precondition(widths[wide]! - widths[.low]! > 12)
            let profile = profiles.first { $0.provider == "deepseek" }!
            app.modelProfileCatalog = ModelProfileCatalog(profiles: [profile], activeID: profile.id)
            selection = NSRange(location: 2, length: 3)
            editor.setSelectedRange(selection)
            _ = try await check(.low, inline: true)
            // Allow 16 pt of editor insets and exactly the 20 pt collapse margin.
            let spare = scroll.bounds.width - editor.singleLineContentWidth() - 36
            window.setContentSize(CGSize(width: host.bounds.width - spare, height: host.bounds.height))
            let low = try await check(.low, inline: true)
            let expanded = try await check(wide, inline: false)
            let restored = try await check(.low, inline: true)
            precondition(low == restored && low.maxX == expanded.maxX)
            precondition(Keychain.systemOperationCount == 0)
            print("Effort layout \(language) \(scheme): \(widths), bidirectional reflow passed, system credential operations = 0")
        }
        if !panes.isEmpty { try export(panes, name: "thinking-effort-compact-light-dark@2x.png") }
    }

    static func checkImagePreview(app: AppModel, profile: ModelProfile, root: URL) async throws {
        typealias Metrics = ComposerCardMetrics
        let radius = Metrics.mediaCardCornerRadius
        precondition(radius == 12 && radius + Metrics.mediaTrayInset == AgentLayout.composerCornerRadius)
        precondition(radius == Metrics.closeBadgeDiameter / 2 + Metrics.closeBadgeInset)
        precondition(radius == Metrics.sourceBadgeCornerRadius + Metrics.sourceBadgeInset)
        precondition(radius == Metrics.countBadgeCornerRadius + Metrics.countBadgeInset)
        precondition(Metrics.innerCornerRadius == 16)
        precondition(Metrics.extraComposerHeight(quoteCount: 0, mediaCount: 1) == 88)
        precondition(Metrics.extraComposerHeight(quoteCount: 1, mediaCount: 1) == 154)
        precondition(Metrics.extraComposerHeight(quoteCount: 0, mediaCount: 1, queuedFollowUpCount: 1) == 154)
        let oldGlass = SurfaceCompatibility.state.liquidGlassEnabled
        defer { SurfaceCompatibility.state.liquidGlassEnabled = oldGlass }
        let draft = "对比这两张截图，帮我整理一下要点"
        let white = root.appending(path: "Notes.png")
        let note = NSTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        let source = NSWindow(contentRect: note.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        source.appearance = NSAppearance(named: .aqua)
        source.contentView = note
        note.backgroundColor = .white
        note.textColor = .black
        note.textContainerInset = NSSize(width: 92, height: 76)
        note.font = .systemFont(ofSize: 26, weight: .medium)
        note.string = "设计评审\n\n快捷键与窗口交互\n附件列表与预览"
        note.layoutSubtreeIfNeeded()
        try snapshot(note).representation(using: .png, properties: [:])!.write(to: white)
        source.contentView = nil
        let launcher = URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "docs/assets/launcher.png")
        let preview = ContentPreviewWindow.quick
        preview.bindShortcuts(to: app)
        var composers: [NSBitmapImageRep] = []
        var galleries: [NSBitmapImageRep] = []
        for scheme in [ColorScheme.light, .dark] {
            SurfaceCompatibility.state.liquidGlassEnabled = false
            app.modelProfileCatalog = ModelProfileCatalog(profiles: [profile], activeID: profile.id)
            let model = AgentModel(app: app)
            model.reasoningEffort = .high
            precondition(model.effortFeedback.direction == 1)
            model.reasoningEffort = .low
            precondition(model.effortFeedback.direction == -1)
            model.reasoningEffort = .high
            model.prefillDraft(draft)
            model.attach(fileURL: white)
            model.attach(fileURL: launcher)
            precondition(model.attachments.count == 2 && model.attachmentThumbnails.count == 2)
            let first = model.attachments[0]
            let second = model.attachments[1]
            model.linkedAttachmentSources[first.id] = LinkedAttachmentSource(
                bundleIdentifier: nil, appName: "Notes", windowTitle: "", stagedFileName: white.lastPathComponent)
            let file = root.appending(path: "Review.txt")
            try Data(draft.utf8).write(to: file)
            model.attach(fileURL: file)
            let document = model.attachments[2]
            // Deliberately collide raw IDs to exercise the tray's separate namespaces.
            let snippet = MessagePastedText(id: first.id, text: String(repeating: "设计评审记录\n快捷键与窗口交互，附件列表与预览。\n", count: 64))
            model.pastedTexts = [snippet]
            let imageID = ComposerTrayItem.attachment(first).id
            let fileID = ComposerTrayItem.attachment(document).id
            let textID = ComposerTrayItem.pastedText(snippet).id
            let window = AgentWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 210),
                                     styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.model = model
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: Composer(model: model, showingReasoningMenu: .constant(false),
                spaceBelow: 0, compactState: ComposerCompactState())
                .frame(width: 560, height: 210, alignment: .bottom)
                .background(SolidWindowPalette.windowBackground(scheme))
                .environment(\.colorScheme, scheme))
            window.contentView = host
            defer { window.contentView = nil }
            func settle(_ view: NSView) async throws {
                for _ in 0..<3 {
                    view.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(110))
                }
                precondition(NSApp.activationPolicy() == .prohibited, "Activation policy changed")
                precondition(!NSApp.isActive && NSApp.keyWindow == nil,
                             "Unexpected activation \(NSApp.isActive), key window \(String(describing: NSApp.keyWindow))")
                precondition(!NSApp.windows.contains(where: \.isVisible) && Keychain.systemOperationCount == 0)
            }
            try await settle(host)
            let editor = window.initialFirstResponder as! ComposerTextView
            precondition(window.makeFirstResponder(editor))
            let selection = NSRange(location: 2, length: scheme == .light ? 5 : 0)
            precondition(editor.string == draft)
            let effortTitle = NSLocalizedString("思考强度", comment: "")
            func buttonFrame(_ label: String) -> CGRect {
                guard let frame = composerButton(in: host, label: label)?.value(forKey: "accessibilityFrame") as? NSValue
                else { fatalError("Missing button frame for \(label)") }
                return host.convert(window.convertFromScreen(frame.rectValue), from: nil)
            }
            let trigger = buttonFrame(effortTitle)
            precondition(trigger.height == 28)
            for effort in [ReasoningEffort.off, .max, .high] {
                model.reasoningEffort = effort
                try await settle(host)
                let frame = buttonFrame(effortTitle)
                checkEffortSize(frame, effort: effort)
                precondition(frame.maxX == trigger.maxX && frame.midY == trigger.midY)
            }
            func key(_ code: UInt16, in target: NSWindow) -> NSEvent {
                let chars = code == 16 ? "y" : ""
                return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: code == 16 ? .command : [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                    context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            }
            func checkNoPreviewShortcut() {
                precondition(!window.performKeyEquivalent(with: key(16, in: window)))
                window.sendEvent(key(16, in: window))
                precondition(!preview.isShowing(from: window) && ContentPreviewWindow.shared.window == nil)
            }
            func close(_ code: UInt16) async throws {
                let panel = preview.window!
                // Force genuine restoration even though an unordered window never takes key status.
                editor.setSelectedRange(NSRange(location: 0, length: 0))
                precondition(window.makeFirstResponder(nil))
                if code == 16 {
                    precondition(panel.performKeyEquivalent(with: key(code, in: panel)))
                } else {
                    panel.sendEvent(key(code, in: panel))
                }
                try await settle(host)
                precondition(!preview.isShowing(from: window), "Preview still owned after \(code)")
                precondition(panel.contentView?.subviews.isEmpty != false, "Preview content still mounted after \(code)")
                precondition(window.firstResponder === editor && editor.selectedRange() == selection)
                precondition(editor.string == draft && model.draft == draft)
                // AppKit only re-arms willClose after ordering a closed window back in.
                // Use a fresh panel for each unordered presentation.
                preview.window = nil
            }

            composers.append(snapshot(host))
            let removeLabel = String(format: NSLocalizedString("删除附件：%@", comment: ""), white.lastPathComponent)
            let fileLabel = String(format: NSLocalizedString("删除附件：%@", comment: ""), file.lastPathComponent)
            let otherImageLabel = String(format: NSLocalizedString("删除附件：%@", comment: ""), launcher.lastPathComponent)
            let textLabel = NSLocalizedString("移除粘贴文本", comment: "")
            let firstFrame = buttonFrame(L10n.text("图片预览"))
            let firstTop = host.isFlipped ? firstFrame.minY : host.bounds.height - firstFrame.maxY
            let shellTop = host.bounds.height - AgentLayout.composerBottomPadding
                - AgentLayout.multilineComposerMinEditorHeight - AgentLayout.multilineComposerEditorBottomPadding
                - AgentLayout.multilineComposerTopPadding - Metrics.extraComposerHeight(quoteCount: 0, mediaCount: 4)
            precondition(firstFrame.minX - AgentLayout.composerEdgeInset == Metrics.mediaTrayInset)
            precondition(firstTop - shellTop == Metrics.mediaTrayInset, "Unexpected tray top \(firstTop) vs \(shellTop)")
            let fileRight = firstFrame.maxX + 2 * (Metrics.mediaCardWidth + 8)
            let textRight = fileRight + 8 + Metrics.pastedTextCardWidth
            func checkBadges(_ expected: String? = nil) {
                for label in [removeLabel, otherImageLabel, fileLabel, textLabel] {
                    if label == expected {
                        let frame = buttonFrame(label)
                        let right = label == textLabel ? textRight : label == fileLabel ? fileRight : firstFrame.maxX
                        let centerY = host.isFlipped ? frame.midY : host.bounds.height - frame.midY
                        precondition(frame.size == CGSize(width: 16, height: 16))
                        precondition(right - frame.midX == radius && centerY - firstTop == radius,
                                     "Misaligned close button \(label): \(frame), card edge \(right), top \(firstTop)")
                    } else {
                        precondition(composerButton(in: host, label: label) == nil, "Unexpected badge: \(label)")
                    }
                }
            }
            checkBadges()
            model.attachmentHover.update(imageID, inside: true)
            try await settle(host)
            let composer = snapshot(host)
            composers.append(composer)
            let badge = buttonFrame(removeLabel)
            checkBadges(removeLabel)
            checkNoPreviewShortcut()
            precondition(buttonFrame(L10n.text("图片预览")).size == CGSize(
                width: ComposerCardMetrics.mediaCardWidth, height: ComposerCardMetrics.mediaCardHeight))
            // Sample the neutral disc away from the white X on the white screenshot.
            let pixel = composer.colorAt(x: Int((badge.midX + 6) * 2),
                y: Int((host.isFlipped ? badge.midY : host.bounds.height - badge.midY) * 2))!.usingColorSpace(.deviceRGB)!
            precondition(pixel.redComponent < 0.8 && abs(pixel.redComponent - pixel.greenComponent) < 0.06 &&
                         abs(pixel.redComponent - pixel.blueComponent) < 0.06, "Unexpected removal color \(pixel)")

            model.attachmentHover.update(fileID, inside: true)
            model.attachmentHover.update(imageID, inside: false)
            try await settle(host)
            checkBadges(fileLabel)
            checkNoPreviewShortcut()
            composers.append(snapshot(host))
            model.attachmentHover.update(textID, inside: true)
            model.attachmentHover.update(fileID, inside: false)
            try await settle(host)
            checkBadges(textLabel)
            checkNoPreviewShortcut()
            composers.append(snapshot(host))
            model.attachmentHover.update(textID, inside: false)
            try await settle(host)
            checkBadges()
            precondition(window.makeFirstResponder(editor))
            editor.setSelectedRange(selection)
            checkNoPreviewShortcut()
            func click(_ label: String) {
                guard let target = composerButton(in: host, label: label) else { fatalError("Missing \(label)") }
                precondition(window.makeFirstResponder(nil))
                precondition((target as AnyObject).accessibilityPerformPress?() == true, "Press failed \(target)")
            }
            click(L10n.text("图片预览"))
            let panel = preview.window!
            panel.appearance = window.appearance
            precondition(preview.isShowing(from: window) && panel.title == white.lastPathComponent)
            precondition((panel.contentView as? LegacySurfaceContainerView)?.effectView.blendingMode == .behindWindow)
            try await settle(panel.contentView!)
            PreviewZoomRegression.check(panel, "composer gallery \(scheme)")
            galleries.append(snapshot(panel.contentView!))
            panel.sendEvent(key(124, in: panel))
            precondition(panel.title == launcher.lastPathComponent)
            panel.sendEvent(key(123, in: panel))
            precondition(panel.title == white.lastPathComponent)
            try await close(16)

            let other = NSTextView(frame: .zero)
            other.string = "另一处选区"
            other.isEditable = false
            host.addSubview(other)
            precondition(window.makeFirstResponder(other))
            other.setSelectedRange(NSRange(location: 0, length: 2))
            SurfaceCompatibility.state.liquidGlassEnabled = true
            model.attachmentHover.update(imageID, inside: true)
            try await settle(host)
            checkNoPreviewShortcut()
            click(L10n.text("图片预览"))
            precondition(preview.isShowing(from: window) && preview.window?.title == white.lastPathComponent)
            model.attachmentHover.update(imageID, inside: false)
            try await settle(preview.window!.contentView!)
            PreviewZoomRegression.check(preview.window!, "composer glass \(scheme)")
            try await close(53)
            other.removeFromSuperview()

            model.attachmentHover.update(imageID, inside: true)
            try await settle(host)
            click(removeLabel)
            try await settle(host)
            precondition(!preview.isShowing(from: window) && model.attachments.map(\.id) == [second.id, document.id])
            model.attachmentHover.update(fileID, inside: true)
            try await settle(host)
            click(fileLabel)
            try await settle(host)
            precondition(model.attachments.map(\.id) == [second.id] && model.pastedTexts == [snippet])
            model.attachmentHover.update(textID, inside: true)
            try await settle(host)
            click(textLabel)
            try await settle(host)
            precondition(model.pastedTexts.isEmpty && model.attachments == [second] && model.draft == draft)
            checkBadges()
            precondition(window.makeFirstResponder(editor))
            editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: selection)
            precondition(!window.performKeyEquivalent(with: key(16, in: window)))
            precondition(editor.hasMarkedText() && !preview.isShowing(from: window))
            editor.unmarkText()
            model.removeAttachment(second)
            precondition(!window.performKeyEquivalent(with: key(16, in: window)))
        }
        try export(composers, name: "ai-composer-attachments-and-effort-light-dark@2x.png")
        try export(galleries, name: "ai-attachment-quick-preview-light-dark@2x.png")
        precondition(Keychain.systemOperationCount == 0)
        print("Offscreen composer previews passed in both themes: click to open, no Command-Y on hover, arrows, removal, IME and selection restoration")
    }

    private static func snapshot(_ view: NSView) -> NSBitmapImageRep {
        let bitmap = bitmap2x(view.bounds.size)
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    private static func bitmap2x(_ size: NSSize) -> NSBitmapImageRep {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
            pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.size = size
        return bitmap
    }

    private static func export(_ panes: [NSBitmapImageRep], name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["ASKY_COMPOSER_EXPORT"] else { return }
        let size = panes[0].size
        let rows = panes.count / 2
        let pair = bitmap2x(NSSize(width: size.width * 2, height: size.height * CGFloat(rows)))
        for (i, pane) in panes.enumerated() {
            precondition(pane.size == size)
            for row in 0..<pane.pixelsHigh {
                let target = pair.bitmapData!.advanced(by: (row + i % rows * pane.pixelsHigh) * pair.bytesPerRow + (i / rows) * pane.pixelsWide * 4)
                target.update(from: pane.bitmapData!.advanced(by: row * pane.bytesPerRow), count: pane.pixelsWide * 4)
            }
        }
        try pair.representation(using: .png, properties: [:])!.write(to: URL(filePath: directory).appending(path: name))
    }
}

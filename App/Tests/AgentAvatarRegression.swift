import AppKit
import Contracts
import LocalStore
import SwiftUI
import Theme

/// Runs entirely offscreen, including the optional picker snapshots. No system input or live chat.
@main @MainActor
enum AgentAvatarRegression {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let selection = AgentAvatarSelection(rawValue: SettingsPreferences().agentAvatar, custom: nil)
        precondition(selection.preset == .chubbyAstronaut)
        precondition(AgentAvatarSelection(rawValue: "unknown", custom: nil) == selection)
        let legacyPreferences = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
        precondition(legacyPreferences.agentAvatar == selection.rawValue)
        try checkCrop()
        precondition(NSImage(named: "AgentAvatarGroupPortrait") != nil)
        for preset in AgentAvatar.allCases {
            let artwork = NSImage(named: preset.assetName)!
            let bitmap = NSBitmapImageRep(data: artwork.tiffRepresentation!)!
            precondition(bitmap.pixelsWide == 512 && bitmap.pixelsHigh == 512)
            _ = try AgentAvatarImage(importing: bitmap.representation(using: .png, properties: [:])!)
            checkFit(AgentAvatarSelection(rawValue: preset.rawValue, custom: nil), width: 80, height: 80)
        }
        checkPortraitFraming()
        try checkThinkingIndicator()

        let image = try AgentAvatarImage(importing: png(2048, 128))
        precondition(image.image.width == 512 && image.image.height == 32)
        let restored = try JSONDecoder().decode(AgentAvatarImage.self, from: JSONEncoder().encode(image))
        precondition(restored == image)
        try reject(Data("fake.png".utf8), .format)
        try reject(Data(repeating: 0, count: AgentAvatarImage.maxBytes + 1), .size)
        try reject(png(127, 128), .dimensions)
        try reject(png(128, 2049), .dimensions)
        try reject(png(128, 128, fill: .opaque), .background)
        try reject(png(128, 128, fill: .hole), .background)
        try reject(png(128, 128, fill: .empty), .background)

        let legacy = AgentAvatarSelection(rawValue: AgentAvatarSelection.customID, custom: restored)
        checkFit(legacy, width: 128, height: 8)
        try checkRemoval(legacy)
        try await checkSettingsPicker()

        if CommandLine.arguments.contains("--snapshots") {
            try renderFullBody()
            try renderPortraits()
            try await render(selection, scheme: .light, name: "light")
            try await render(.init(rawValue: "chubbyAstronaut", custom: nil), scheme: .dark, name: "dark")
            try await render(legacy, scheme: .light, name: "custom")
            try await render(selection, scheme: .dark, name: "custom-dark", uploads: 1)
            try await render(selection, scheme: .light, name: "gallery", uploads: 17)
        }
        try await checkPicker(legacy)
        print("Agent avatar regression passed")
    }

    private static func checkThinkingIndicator() throws {
        precondition(NSImage(named: "AgentThinkingBulb") != nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AgentModel(app: try AppModel(root: root))
        precondition(!model.isGenerating)
        let lane = model.beginResponse(taskID: "test")
        precondition(model.isGenerating)
        for state: AgentTaskState in [.running, .compacting, .awaitingConfirmation, .running, .awaitingInput,
                                      .completed, .cancelled, .failed, .pendingVerification] {
            model.handle(.taskState(taskID: lane.taskID, state), conversationID: lane.conversationID)
            precondition(model.isGenerating == (state == .running || state == .compacting))
        }
        let bottom = AgentLayout.avatarTopInset + AgentLayout.avatarDiameter
            + AgentLayout.avatarTagHeight - AgentLayout.avatarTagOverlap
        precondition(bottom <= AgentLayout.headerHeight)
    }

    private static func checkFit(_ selection: AgentAvatarSelection, width: Int, height: Int) {
        let renderer = ImageRenderer(content: selection.fittedArtwork)
        renderer.proposedSize = ProposedViewSize(width: 128, height: 80)
        let result = renderer.cgImage
        precondition(result?.width == width && result?.height == height, "Distorted avatar: \(selection.rawValue)")
    }

    private static func renderFullBody() throws {
        let lineup = HStack(spacing: 0) {
            ForEach(AgentAvatar.allCases) { preset in
                AgentAvatarSelection(rawValue: preset.rawValue, custom: nil)
                    .fittedArtwork
                    .frame(width: 512, height: 512)
            }
        }
        let bitmap = NSBitmapImageRep(cgImage: ImageRenderer(content: lineup).cgImage!)
        try bitmap.representation(using: .png, properties: [:])!
            .write(to: URL(fileURLWithPath: "build/agent-avatar-fullbody.png"))
    }

    private static func checkPortraitFraming() {
        for scheme in [ColorScheme.light, .dark] {
            // Render the reference through the same color pipeline as the portrait.
            let level = scheme == .dark ? 28.0 / 255 : 1
            let reference = Color(.sRGB, red: level, green: level, blue: level).frame(width: 2, height: 2)
            let expected = NSBitmapImageRep(cgImage: ImageRenderer(content: reference).cgImage!).colorAt(x: 0, y: 0)!
            for preset in AgentAvatar.allCases {
                let selection = AgentAvatarSelection(rawValue: preset.rawValue, custom: nil)
                for size in [40, AgentLayout.avatarDiameter, 100, 144] {
                    let portrait = AgentAvatarPortrait(avatar: selection, size: size)
                        .environment(\.colorScheme, scheme)
                    let renderer = ImageRenderer(content: portrait)
                    renderer.scale = size == 100 ? 1 : 2
                    let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
                    func pixel(_ x: Int, _ y: Int) -> NSColor {
                        bitmap.colorAt(x: x * bitmap.pixelsWide / 100, y: y * bitmap.pixelsHigh / 100)!
                    }
                    // Sample the rendered circle so a brand tint over the palette also fails.
                    let top = pixel(50, 6)
                    precondition(top == expected, "Unexpected \(scheme) backdrop for \(preset) at \(size) pt: \(top)")
                    for x in [8, 92] {
                        precondition(pixel(x, 50) == top, "Expected side margin for \(preset) at \(size) pt, x = \(x)")
                    }
                    precondition(pixel(50, 94) != top, "Expected a bust crop for \(preset) at \(size) pt")
                }
            }
        }
    }

    private static func renderPortraits() throws {
        try renderBadges()
        let portraits = VStack(spacing: 0) {
            ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
                HStack(spacing: 24) {
                    ForEach(AgentAvatar.allCases) { preset in
                        let selection = AgentAvatarSelection(rawValue: preset.rawValue, custom: nil)
                        VStack(spacing: 16) {
                            AgentAvatarPortrait(avatar: selection, size: 144)
                            AgentAvatarPortrait(avatar: selection, size: AgentLayout.avatarDiameter)
                        }
                    }
                }
                .padding(24)
                .background(SolidWindowPalette.windowBackground(scheme))
                .environment(\.colorScheme, scheme)
            }
        }
        let renderer = ImageRenderer(content: portraits)
        renderer.scale = 2
        let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
        try bitmap.representation(using: .png, properties: [:])!
            .write(to: URL(fileURLWithPath: "build/agent-avatar-portraits.png"))
    }

    private static func renderBadges() throws {
        let badges = VStack(spacing: 0) {
            ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
                HStack(spacing: 36) {
                    ForEach(AgentAvatar.allCases) { preset in
                        let selection = AgentAvatarSelection(rawValue: preset.rawValue, custom: nil)
                        VStack(spacing: 24) {
                            AgentAvatarBadge(selection: selection)
                            AgentAvatarBadge(selection: selection, isGenerating: true)
                        }
                    }
                }
                .padding(24)
                .background(SolidWindowPalette.windowBackground(scheme))
                .environment(\.colorScheme, scheme)
            }
        }
        let host = NSHostingView(rootView: badges)
        host.setFrameSize(host.fittingSize)
        let window = NSWindow(contentRect: host.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        precondition(!window.isVisible)
        try bitmap.representation(using: .png, properties: [:])!
            .write(to: URL(fileURLWithPath: "build/agent-avatar-badges.png"))
    }

    private static func checkCrop() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for (width, height) in [(1024, 768), (768, 1024), (128, 2048)] {
            try png(width, height).write(to: file)
            let source = try AgentAvatarImage.source(at: file)
            precondition(source.width == width && source.height == height)
            var crop = AgentAvatarCrop(image: source)
            precondition(crop.rect.midX == CGFloat(width) / 2 && crop.rect.midY == CGFloat(height) / 2)
            let initial = try AgentAvatarImage(cropping: source, to: crop.rect)
            precondition(initial.image.width == min(width, height, 512) && initial.image.width == initial.image.height)
            crop.setZoom(2)
            let closeup = try AgentAvatarImage(cropping: source, to: crop.rect)
            let restored = try JSONDecoder().decode(AgentAvatarImage.self, from: JSONEncoder().encode(closeup))
            precondition(restored == closeup && restored.id == closeup.id)
            crop = crop.dragged(CGSize(width: 10000, height: 10000), in: AgentAvatarCropper.diameter)
            precondition(crop.rect.origin == .zero)
            crop = crop.dragged(CGSize(width: -10000, height: -10000), in: AgentAvatarCropper.diameter)
            precondition(crop.rect.maxX == CGFloat(width) && crop.rect.maxY == CGFloat(height))
            crop.setZoom(100)
            precondition(crop.rect.width >= 32 && crop.rect.width == crop.rect.height)
        }
        try png(512, 512).write(to: file)
        let source = try AgentAvatarImage.source(at: file)
        var zoomedOut = AgentAvatarCrop(image: source)
        zoomedOut.setPercentage("80%")
        precondition(zoomedOut.percentage == "80%" && zoomedOut.rect == CGRect(x: -64, y: -64, width: 640, height: 640))
        let padded = try AgentAvatarImage(cropping: source, to: zoomedOut.rect)
        let decoded = try JSONDecoder().decode(AgentAvatarImage.self, from: JSONEncoder().encode(padded))
        let bitmap = NSBitmapImageRep(cgImage: decoded.image)
        precondition(bitmap.pixelsWide == 512 && bitmap.pixelsHigh == 512)
        for point in [(32, 256), (480, 256), (256, 32), (256, 480)] {
            precondition(bitmap.colorAt(x: point.0, y: point.1)!.alphaComponent == 0)
        }
        precondition(bitmap.colorAt(x: 64, y: 256)!.alphaComponent == 1)
        for invalid in ["", "%", "-10", "75%%", "abc"] { zoomedOut.setPercentage(invalid) }
        precondition(zoomedOut.percentage == "80%")
        zoomedOut.setPercentage("1")
        precondition(zoomedOut.zoom == AgentAvatarCrop.minimumZoom)
        zoomedOut.setPercentage("999")
        precondition(zoomedOut.zoom == zoomedOut.maximumZoom)
        zoomedOut.setPercentage("100")
        precondition(zoomedOut.rect == AgentAvatarCrop(image: source).rect)
        do {
            _ = try AgentAvatarImage(cropping: source, to: CGRect(x: 0, y: 0, width: 32, height: 32))
            preconditionFailure("An empty crop cannot be saved")
        } catch AgentAvatarImage.ImportError.emptyCrop {}
        // Top and bottom have distinct colors to catch a flipped crop after dragging.
        let canvas = CGContext(data: nil, width: 128, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        canvas.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 240, width: 16, height: 16))
        do {
            _ = try AgentAvatarImage(cropping: canvas.makeImage()!, to: CGRect(x: 0, y: 0, width: 128, height: 128))
            preconditionFailure("A subject entirely outside the circle cannot be saved")
        } catch AgentAvatarImage.ImportError.emptyCrop {}
        canvas.fill(CGRect(x: 8, y: 136, width: 112, height: 112))
        canvas.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        canvas.fill(CGRect(x: 8, y: 8, width: 112, height: 112))
        let tall = canvas.makeImage()!
        let diameter = AgentAvatarCropper.diameter
        var small = AgentAvatarCrop(image: tall)
        small.setPercentage("25")
        small = small.dragged(CGSize(width: diameter, height: diameter), in: diameter)
        precondition(small.rect == CGRect(x: -384, y: -256, width: 512, height: 512))
        let shifted = try AgentAvatarImage(cropping: tall, to: small.rect)
        let pixels = NSBitmapImageRep(cgImage: shifted.image)
        precondition(pixels.colorAt(x: 400, y: 192)!.alphaComponent == 0)
        precondition(pixels.colorAt(x: 400, y: 320)!.usingColorSpace(.sRGB)!.redComponent > 0.9)
        precondition(pixels.colorAt(x: 400, y: 400)!.usingColorSpace(.sRGB)!.blueComponent > 0.9)
        for down in [true, false] {
            let drag = CGSize(width: 0, height: down ? diameter / 2 : -diameter / 2)
            let region = AgentAvatarCrop(image: tall).dragged(drag, in: diameter)
            let result = try AgentAvatarImage(cropping: tall, to: region.rect)
            let bitmap = NSBitmapImageRep(cgImage: result.image)
            let pixel = bitmap.colorAt(x: 64, y: 64)!.usingColorSpace(.sRGB)!
            precondition(down ? pixel.redComponent > 0.9 : pixel.blueComponent > 0.9)
            // The source is opaque here, but the point falls outside the crop circle.
            precondition(bitmap.colorAt(x: 10, y: 10)!.alphaComponent == 0)
            precondition(bitmap.colorAt(x: 10, y: 64)!.alphaComponent == 1)
        }
    }

    private static func checkSettingsPicker() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        for query in ["头像", "avatar", "添加伙伴", NSLocalizedString("添加伙伴", comment: "")] {
            precondition(SettingsSearchIndex.search(query, app: app).contains {
                $0.destination == .tab(.agent, highlightID: "agent-avatar")
            })
        }
        func addUpload(_ index: Int) throws {
            let preset = AgentAvatarPicker.lineup[index % 4]
            let bitmap = NSBitmapImageRep(data: NSImage(named: preset.assetName)!.tiffRepresentation!)!
            let side = 360 + (index / 4) * 40
            let rect = CGRect(x: (512 - side) / 2, y: 0, width: side, height: side)
            let item = try AgentAvatarImage(cropping: bitmap.cgImage!, to: rect)
            _ = try app.avatarLibrary.add(item, preserving: nil)
            app.agentAvatar = .init(rawValue: AgentAvatarSelection.customID, custom: item)
        }

        func renderPicker(_ context: AgentAvatarPicker.Context, name: String) async throws -> CGFloat {
            let window = SettingsEditingWindow(contentRect: CGRect(x: 0, y: 0, width: 740, height: 640),
                                               styleMask: .borderless, backing: .buffered, defer: true)
            let row = AgentAvatarSettingsRow(app: app, picker: context)
            let host = NSHostingView(rootView: row)
            host.sizingOptions = []
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(350))
            let overlay = host.subviews.compactMap { $0 as? SettingsDialogOverlay }.first!
            let card = overlay.card
            precondition(!window.isVisible && card.frame.width == AgentAvatarPicker.width)
            precondition(overlay.bounds.contains(card.frame))
            if CommandLine.arguments.contains("--snapshots") {
                let bitmap = card.bitmapImageRepForCachingDisplay(in: card.bounds)!
                card.cacheDisplay(in: card.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!
                    .write(to: URL(fileURLWithPath: "build/agent-avatar-\(name).png"))
            }
            return card.frame.height
        }

        for index in 0..<2 { try addUpload(index) }
        let quickHeight = try await renderPicker(.quickPick, name: "quick-pick")
        let configurationHeight = try await renderPicker(.configure, name: "settings")
        precondition(quickHeight < configurationHeight)
        precondition(AgentAvatarPicker.Context.quickPick.confirmTitle == NSLocalizedString("确定", comment: ""))
        precondition(AgentAvatarPicker.Context.configure.confirmTitle == NSLocalizedString("保存", comment: ""))

        // The fourth row scrolls inside the grid without pushing the action button down.
        for index in 2...8 { try addUpload(index) }
        precondition(app.avatarLibrary.ids(including: nil).count == 9)
        let overflowHeight = try await renderPicker(.quickPick, name: "quick-pick-overflow")
        precondition(overflowHeight == quickHeight + AgentAvatarPicker.rowHeight + AgentAvatarPicker.rowSpacing)
    }

    private static func checkRemoval(_ legacy: AgentAvatarSelection) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = AgentModel(app: app)
        let selection = Binding(get: { model.agentAvatar }, set: { model.agentAvatar = $0 })
        let library = model.avatarLibrary
        let first = legacy.custom!
        let second = try AgentAvatarImage(importing: png(256, 256))
        let fallback = model.agentAvatar
        precondition(fallback.preset == .chubbyAstronaut && fallback.custom == nil)
        precondition(library === app.avatarLibrary)
        precondition(AgentAvatarPicker.Context.chat.removalTarget(for: legacy) == nil)
        precondition(AgentAvatarPicker.Context.quickPick.removalTarget(for: legacy) == nil)
        precondition(AgentAvatarPicker.Context.configure.removalTarget(for: legacy) == first)
        var preset = legacy
        preset.select(.warmCreamCat)
        precondition(AgentAvatarPicker.Context.configure.removalTarget(for: preset) == nil)

        // A backup can restore a portrait with no gallery record.
        model.agentAvatar = legacy
        var draft = AgentAvatarDraft()
        var chat = AgentAvatarDraft(pending: legacy)
        precondition(library.image(id: first.id) == nil)
        try draft.remove(first, selection: selection, library: library)
        try chat.confirm(selection: selection, library: library, close: {})
        precondition(library.ids(including: model.agentAvatar.custom).isEmpty && model.agentAvatar == fallback)
        let reopened = try AppModel(root: root)
        precondition(reopened.agentAvatar == fallback)

        // Removing the pending choice leaves the active portrait and the remaining order intact.
        model.agentAvatar = legacy
        _ = try library.add(second, preserving: first)
        draft.pending = .init(rawValue: AgentAvatarSelection.customID, custom: second)
        chat.pending = draft.pending
        try draft.remove(second, selection: selection, library: library)
        try chat.confirm(selection: selection, library: library, close: {})
        precondition(draft.pending == nil && model.agentAvatar == legacy)
        precondition(library.ids(including: nil) == [first.id])
        precondition(library.image(id: second.id) == nil && library.image(id: first.id) == first)

        // Re-import, delete the active upload, then confirm a different pending upload.
        _ = try library.add(second, preserving: first)
        draft.pending = .init(rawValue: AgentAvatarSelection.customID, custom: second)
        try draft.remove(first, selection: selection, library: library)
        precondition(model.agentAvatar == fallback && draft.pending?.custom == second)
        precondition(library.image(id: first.id) == nil)
        try draft.confirm(selection: selection, library: library, close: {})
        precondition(model.agentAvatar.custom == second && library.ids(including: nil) == [second.id])

        // Neither the current nor the pending preset may bring the deleted portrait back.
        model.agentAvatar.select(.warmCreamCat)
        draft.pending = .init(rawValue: "moonstoneBear", custom: second)
        try draft.remove(second, selection: selection, library: library)
        precondition(model.agentAvatar.preset == .warmCreamCat && model.agentAvatar.custom == nil)
        try draft.confirm(selection: selection, library: library, close: {})
        let saved = AgentModel(app: try AppModel(root: root))
        precondition(saved.agentAvatar.preset == .moonstoneBear && saved.agentAvatar.custom == nil)
        precondition(saved.avatarLibrary.ids(including: saved.agentAvatar.custom).isEmpty)
        precondition(saved.avatarLibrary.image(id: second.id) == nil)
    }

    private static func checkPicker(_ legacy: AgentAvatarSelection) async throws {
        let lineup = AgentAvatarPicker.lineup
        precondition(lineup == [.mutedVioletSprite, .chubbyAstronaut, .moonstoneBear, .warmCreamCat])
        precondition(Set(lineup) == Set(AgentAvatar.allCases))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        app.agentAvatar = legacy
        let model = AgentModel(app: app)
        let selection = Binding(get: { model.agentAvatar }, set: { model.agentAvatar = $0 })
        let library = model.avatarLibrary
        for preset in lineup + [lineup.last!] {
            let before = model.agentAvatar
            var closed = false
            var draft = AgentAvatarDraft()
            draft.pending = .init(rawValue: preset.rawValue, custom: before.custom)
            precondition(model.agentAvatar == before)
            try draft.confirm(selection: selection, library: library, close: { closed = true })
            precondition(closed && model.agentAvatar.preset == preset && model.agentAvatar.custom == legacy.custom)
            let saved = app.store.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self)!
            precondition(saved.agentAvatar == preset.rawValue && saved.customAgentAvatar == legacy.custom)
        }
        let first = legacy.custom!
        precondition(library.ids(including: first) == [first.id])
        var expected = [first.id]
        for side in 180...192 {
            let image = try AgentAvatarImage(importing: png(side, side))
            let ids = try library.add(image, preserving: model.agentAvatar.custom)
            expected.append(image.id)
            precondition(ids == expected)
            model.agentAvatar = .init(rawValue: AgentAvatarSelection.customID, custom: image)
        }
        let last = model.agentAvatar.custom!
        let repeated = try library.add(last, preserving: last)
        precondition(repeated == expected)
        let reopened = try AppModel(root: root)
        let saved = AgentModel(app: reopened)
        precondition(saved.agentAvatar.custom == last && saved.agentAvatar.preset == nil)
        precondition(saved.avatarLibrary.ids(including: last) == expected)
        for id in expected { precondition(saved.avatarLibrary.image(id: id)?.id == id) }
        let bear = NSImage(named: AgentAvatar.moonstoneBear.assetName)!
        let source = NSBitmapImageRep(data: bear.tiffRepresentation!)!.cgImage!
            .cropping(to: CGRect(x: 76, y: 0, width: 360, height: 360))!
        var draft = AgentAvatarDraft(source: source)
        let size = CGSize(width: WindowMetrics.agentWidth, height: WindowMetrics.agentInitialSize.height)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: .borderless, backing: .buffered, defer: true)
        let picker = AgentAvatarPicker(selection: selection, library: library, context: .chat, close: {}, draft: draft)
        let cropHost = NSHostingView(rootView: picker.actionArrowCursor())
        cropHost.sizingOptions = []
        window.contentView = cropHost
        cropHost.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(180))
        let center = NSPoint(x: window.frame.width / 2, y: window.frame.height / 2)
        precondition(ActionArrowCursor.CursorView.cursor(at: center, in: window) == .openHand)
        precondition(ActionArrowCursor.CursorView.cursor(at: CGPoint(x: center.x, y: center.y + 195), in: window) == .arrow)
        func editableField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap { editableField(in: $0) }.first
        }
        guard let field = editableField(in: cropHost) else { fatalError("Missing zoom input") }
        precondition(field.stringValue == "100%" && !window.isVisible)
        precondition(window.makeFirstResponder(field))
        try await Task.sleep(for: .milliseconds(100))
        let editor = field.currentEditor() as! NSTextView
        editor.selectAll(nil)
        editor.deleteBackward(nil)
        try await Task.sleep(for: .milliseconds(100))
        precondition(editor.string.isEmpty && (field.placeholderString ?? "").isEmpty
                     && (field.placeholderAttributedString?.string ?? "").isEmpty, "Cleared zoom input must stay blank")
        editor.insertText("80", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(100))
        window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(150))
        precondition(field.stringValue == "80%" && !window.isVisible, "Zoom input did not commit: " + field.stringValue)
        if CommandLine.arguments.contains("--snapshots") {
            for (scheme, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
                window.appearance = NSAppearance(named: scheme)
                try await Task.sleep(for: .milliseconds(180))
                let bitmap = cropHost.bitmapImageRepForCachingDisplay(in: cropHost.bounds)!
                cropHost.cacheDisplay(in: cropHost.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!
                    .write(to: URL(fileURLWithPath: "build/agent-avatar-crop-\(name).png"))
            }
        }
        try draft.add(AgentAvatarCrop(image: source).rect, to: library, preserving: last)
        precondition(draft.source == nil && model.agentAvatar.custom == last)
        let added = draft.pending!.custom!
        precondition(library.ids(including: nil).last == added.id && library.image(id: added.id) == added)
        // Discarding the draft leaves the original selection intact. Re-select the saved upload.
        draft = AgentAvatarDraft()
        precondition(draft.pending == nil && model.agentAvatar.custom == last)
        draft.pending = .init(rawValue: AgentAvatarSelection.customID, custom: library.image(id: added.id))
        precondition(model.agentAvatar.custom == last)
        var closed = false
        try draft.confirm(selection: selection, library: library, close: { closed = true })
        precondition(closed && model.agentAvatar.custom == added && model.agentAvatar.preset == nil)
        precondition(!window.isVisible)
        precondition(AgentAvatarPicker.galleryHeight(count: 4) == AgentAvatarPicker.rowHeight)
        precondition(AgentAvatarPicker.galleryHeight(count: 5) == 2 * AgentAvatarPicker.rowHeight + AgentAvatarPicker.rowSpacing)
        precondition(AgentAvatarPicker.galleryHeight(count: 12) == AgentAvatarPicker.galleryHeight(count: 40))
    }

    private static func reject(_ data: Data, _ expected: AgentAvatarImage.ImportError) throws {
        do {
            _ = try AgentAvatarImage(importing: data)
            preconditionFailure("Unexpectedly accepted invalid image")
        } catch let error as AgentAvatarImage.ImportError {
            precondition(error == expected)
        }
    }

    private enum Fill { case subject, empty, opaque, hole }

    private static func png(_ width: Int, _ height: Int, fill: Fill = .subject) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(NSColor.systemIndigo.cgColor)
        switch fill {
        case .subject: context.fillEllipse(in: frame.insetBy(dx: 8, dy: 8))
        case .empty: break
        case .opaque: context.fill(frame)
        case .hole:
            context.fill(frame)
            context.clear(frame.insetBy(dx: 24, dy: 24))
        }
        return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    }

    // Synthetic conversation keeps the snapshots free of personal chat history.
    private static func chatBackground(_ scheme: ColorScheme) -> some View {
        let accent = BrandTheme.shared.color.color(for: scheme)
        return VStack(alignment: .leading, spacing: 22) {
            HStack {
                Image(mingCute: "line.2.horizontal", size: 20)
                Spacer()
                AgentAvatarPortrait(avatar: .init(rawValue: "moonstoneBear", custom: nil), size: 56)
                Spacer()
                Image(mingCute: "pin", size: 20)
            }
            ForEach(0..<3) { _ in
                Text("周六去海边，几点出发合适？")
                    .padding(12)
                    .background(accent.opacity(0.19), in: Capsule())
                    .frame(maxWidth: .infinity, alignment: .trailing)
                Text("可以早上八点出发。沿着海岸线向北走，先去灯塔看看，午后再到码头附近的咖啡馆休息。")
                    .lineSpacing(6)
            }
            Spacer(minLength: 0)
            HStack {
                Text("帮我安排一下路线")
                Spacer()
                Circle().fill(accent).frame(width: 36, height: 36)
            }
            .padding(14)
            .background(SolidWindowPalette.windowBackground(scheme), in: Capsule())
            .shadow(color: .black.opacity(0.18), radius: 12)
        }
        .font(.system(size: 15))
        .foregroundStyle(ThemeColor.kText.color(for: scheme))
        .padding(22)
        .background(SolidWindowPalette.windowBackground(scheme))
    }

    private static func render(_ initial: AgentAvatarSelection, scheme: ColorScheme, name: String,
                               uploads: Int = 0) async throws {
        let size = CGSize(width: WindowMetrics.agentWidth, height: WindowMetrics.agentInitialSize.height)
        let windowsBefore = NSApp.windows.filter(\.isVisible).count
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let background = chatBackground(scheme).environment(\.colorScheme, scheme)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = AgentAvatarLibrary(store: try LocalStore(inMemoryWithRoot: root))
        var selection = initial
        for index in 0..<uploads {
            let preset = AgentAvatarPicker.lineup[index % 4]
            let bitmap = NSBitmapImageRep(data: NSImage(named: preset.assetName)!.tiffRepresentation!)!
            let side = 300 + (index / 4) * 42
            let rect = CGRect(x: (512 - side) / 2, y: 0, width: side, height: side)
            let item = try AgentAvatarImage(cropping: bitmap.cgImage!, to: rect)
            _ = try library.add(item, preserving: selection.custom)
            selection = AgentAvatarSelection(rawValue: AgentAvatarSelection.customID, custom: item)
        }
        let picker = background
            .modifier(AgentAvatarPickerPresentation(selection: .constant(selection), isPresented: .constant(true), library: library))
            .clipShape(RoundedRectangle(cornerRadius: AgentLayout.radius, style: .circular))
            .environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: picker)
        host.sizingOptions = []
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(650))
        let dialogWidth = AgentAvatarPicker.width
        let galleryHeight = AgentAvatarPicker.galleryHeight(count: 4 + library.ids(including: selection.custom).count)
        let actionsHeight = 2 * AppDialogLayout.buttonHeight + AppDialogLayout.buttonStackSpacing
        let headerHeight = AgentAvatarPicker.headerHeight
        let dialogHeight = headerHeight + 6 + galleryHeight + 18 + actionsHeight + AppDialogLayout.bottomPadding
        let top = (size.height - dialogHeight) / 2
        precondition(dialogWidth <= 400 && top > 0)
        for point in [NSPoint(x: size.width / 2, y: size.height / 2),
                      NSPoint(x: size.width / 2, y: top + 10), NSPoint(x: 32, y: 100)] {
            precondition(ActionArrowCursor.CursorView.cursor(at: point, in: window) == .arrow)
        }
        for index in AgentAvatarPicker.lineup.indices {
            let offset = (CGFloat(index) - 1.5) / 4
            let portraitX = size.width / 2 + offset * AgentAvatarPicker.groupPortraitWidth
            let galleryX = size.width / 2 + offset * (dialogWidth - 2 * AppDialogLayout.horizontalPadding)
            precondition(host.hitTest(NSPoint(x: portraitX, y: top + headerHeight / 2)) != nil)
            let firstRowY = top + headerHeight + 6 + AgentAvatarPicker.rowHeight / 2
            precondition(host.hitTest(NSPoint(x: galleryX, y: firstRowY)) != nil)
        }
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        precondition(!window.isVisible && NSApp.windows.filter(\.isVisible).count == windowsBefore)
        precondition(host.bounds.size == size && window.frame.size == size)
        let destination = URL(fileURLWithPath: "build/agent-avatar-\(name).png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: destination)
    }
}

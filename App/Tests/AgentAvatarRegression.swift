import AppKit
import Contracts
import SwiftUI
import Theme

/// Runs entirely offscreen, including the optional picker snapshots. No system input or live chat.
@main @MainActor
enum AgentAvatarRegression {
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var selection = AgentAvatarSelection(rawValue: "moonstoneBear", custom: nil)
        precondition(selection.count == 4 && selection.index == 0)
        checkCarousel(selection)
        selection.step(-1)
        precondition(selection.preset == .moonstoneBear)
        selection.step(1)
        precondition(selection.preset == .warmCreamCat)
        selection.step(-1)
        for preset in AgentAvatar.allCases {
            let artwork = NSImage(named: preset.assetName)!
            let bitmap = NSBitmapImageRep(data: artwork.tiffRepresentation!)!
            precondition(bitmap.pixelsWide == 512 && bitmap.pixelsHigh == 512)
            _ = try AgentAvatarImage(importing: bitmap.representation(using: .png, properties: [:])!)
            checkFit(AgentAvatarSelection(rawValue: preset.rawValue, custom: nil), width: 80, height: 80)
        }
        checkPortraitFraming()
        checkProgressiveBlur()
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

        let original = selection
        selection.selectCustom(try AgentAvatarImage(importing: png(128, 128)))
        precondition(selection.count == 5 && selection.index == 4 && original.custom == nil)
        checkCarousel(selection)
        selection.step(1)
        precondition(selection.preset == nil && selection.custom != nil)
        selection.step(-1)
        precondition(selection.preset == .chubbyAstronaut && selection.custom != nil)
        selection.selectCustom(image)
        precondition(selection.count == 5 && selection.custom == image)
        checkFit(selection, width: 128, height: 8)
        selection.removeCustom()
        precondition(selection == original)

        if CommandLine.arguments.contains("--snapshots") {
            try renderFullBody()
            try renderPortraits()
            try render(selection, scheme: .light, name: "first")
            selection.step(selection.count - 1)
            try render(selection, scheme: .light, name: "upload", showingUpload: true)
            try render(selection, scheme: .light, name: "light")
            selection.step(-1)
            try render(selection, scheme: .dark, name: "dark")
            selection.selectCustom(try AgentAvatarImage(importing: png(256, 256)))
            try render(selection, scheme: .light, name: "custom")
        }
        print("Agent avatar regression passed")
    }

    private static func checkThinkingIndicator() throws {
        precondition(NSImage(named: "AgentThinkingBulb") != nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AgentModel(app: try AppModel(root: root))
        precondition(!model.isGenerating)
        model.beginResponse(taskID: "test")
        precondition(model.isGenerating)
        for state: AgentTaskState in [.running, .compacting, .awaitingConfirmation, .running, .awaitingInput,
                                      .completed, .cancelled, .failed, .pendingVerification] {
            model.handle(.taskState(taskID: "test", state), conversationID: "test")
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

    private static func checkCarousel(_ initial: AgentAvatarSelection) {
        var current = initial
        current.step(-current.index)
        for index in 0..<current.count {
            let slots = AvatarCarouselItem.visible(around: current, showingUpload: false)
            precondition(slots.map(\.offset) == (index == 0 ? [0, 1] : [-1, 0, 1]))
            precondition(Set(slots.map(\.id)).count == slots.count)
            precondition(slots.first { $0.offset == 0 }?.avatar == current)
            precondition((slots.last?.avatar == nil) == (index == current.count - 1))
            for slot in slots {
                if let avatar = slot.avatar { precondition(avatar.index == index + slot.offset) }
            }
            current.step(1)
        }
        precondition(current.index == current.count - 1)
        let upload = AvatarCarouselItem.visible(around: current, showingUpload: true)
        precondition(upload.map(\.offset) == [-1, 0])
        precondition(upload[0].avatar == current && upload[1].avatar == nil)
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

    private static func checkProgressiveBlur() {
        // Measure the same vertical edge at three heights, independent of the picker tint.
        let source = HStack(spacing: 0) { Color.black; Color.white }.frame(width: 200, height: 300)
        let input = ImageRenderer(content: source).cgImage!
        let bitmap = NSBitmapImageRep(cgImage: AvatarChatBlur.render(input)!)
        func contrast(_ y: Int) -> CGFloat {
            bitmap.colorAt(x: 103, y: y)!.brightnessComponent - bitmap.colorAt(x: 97, y: y)!.brightnessComponent
        }
        precondition(contrast(24) < contrast(150) && contrast(150) < contrast(276))
        precondition(contrast(276) < 1, "Even the lightest blur should soften the composer")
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

    private static func render(_ selection: AgentAvatarSelection, scheme: ColorScheme, name: String,
                               showingUpload: Bool = false) throws {
        let size = CGSize(width: WindowMetrics.agentWidth, height: WindowMetrics.agentInitialSize.height)
        let windowsBefore = NSApp.windows.filter(\.isVisible).count
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let background = chatBackground(scheme).environment(\.colorScheme, scheme)
        // The upload fixture starts on the last slide, bypassing the presentation modifier.
        let uploadBackdrop: CGImage? = showingUpload
            ? ImageRenderer(content: background.frame(width: size.width, height: size.height))
                .cgImage.flatMap(AvatarChatBlur.render)
            : nil
        let picker = Group {
            if showingUpload {
                background.overlay {
                    AgentAvatarPicker(selection: .constant(selection), chooseFile: { _ in }, close: {},
                                      blurredChat: uploadBackdrop, showingUpload: true)
                }
            } else {
                background.modifier(AgentAvatarPickerPresentation(selection: .constant(selection), isPresented: .constant(true)))
            }
        }
            .clipShape(RoundedRectangle(cornerRadius: AgentLayout.radius, style: .circular))
            .environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: picker)
        host.sizingOptions = []
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.65))
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        precondition(!window.isVisible && NSApp.windows.filter(\.isVisible).count == windowsBefore)
        precondition(host.bounds.size == size && window.frame.size == size)
        let destination = URL(fileURLWithPath: "build/agent-avatar-\(name).png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: destination)
    }
}

import AppKit
import SwiftUI

/// Runs entirely offscreen, including the optional picker snapshots. No system input or live chat.
@main @MainActor
enum AgentAvatarRegression {
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var selection = AgentAvatarSelection(rawValue: "moonstoneBear", custom: nil)
        precondition(selection.count == 4 && selection.index == 0)
        selection.step(-1)
        precondition(selection.preset == .chubbyAstronaut)
        selection.step(1)
        precondition(selection.preset == .moonstoneBear)
        for preset in AgentAvatar.allCases { precondition(NSImage(named: preset.assetName) != nil) }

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
        selection.step(1)
        precondition(selection.preset == .moonstoneBear && selection.custom != nil)
        selection.step(-1)
        precondition(selection.preset == nil)
        selection.selectCustom(image)
        precondition(selection.count == 5 && selection.custom == image)
        selection.removeCustom()
        precondition(selection == original)

        if CommandLine.arguments.contains("--snapshots") {
            selection.step(-1)
            try render(selection, scheme: .light, size: CGSize(width: 1280, height: 800), name: "light")
            selection.step(-1)
            try render(selection, scheme: .dark, size: CGSize(width: 1024, height: 640), name: "dark")
            selection.selectCustom(try AgentAvatarImage(importing: png(256, 256)))
            try render(selection, scheme: .light, size: CGSize(width: 800, height: 600), name: "custom")
        }
        print("Agent avatar regression passed")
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

    private static func render(_ selection: AgentAvatarSelection, scheme: ColorScheme, size: CGSize, name: String) throws {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let picker = AgentAvatarPicker(draft: selection, chooseFile: { _ in }, finish: { _ in })
            .environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: picker)
        host.sizingOptions = []
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        precondition(!window.isVisible)
        let destination = URL(fileURLWithPath: "build/agent-avatar-\(name).png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: destination)
    }
}

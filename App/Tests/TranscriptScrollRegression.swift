import AppKit
import SwiftUI
import LocalStore

/// Check the actual chat margin, including when macOS normally reserves space for a scrollbar.
@main @MainActor
enum TranscriptScrollRegression {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            try await check(appearance)
        }
    }

    private static func check(_ appearance: NSAppearance.Name) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = AgentModel(app: app)
        let store = ConversationStore(app.store)
        let id = try store.create(title: "Transcript")
        for index in 1...16 {
            _ = try store.append(conversationID: id, role: "user", text: "Question \(index)")
            _ = try store.append(conversationID: id, role: "assistant", text: "Reply \(index)")
        }
        model.open(id)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 680),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: AgentView(model: model).background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(900))
        func transcript(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.contentSize.height > 200 { return scroll }
            return view.subviews.lazy.compactMap { transcript(in: $0) }.first
        }
        guard let scroll = transcript(in: host), let document = scroll.documentView else {
            fatalError("Missing transcript")
        }
        let travel = document.bounds.height - scroll.contentSize.height
        precondition(travel > 680 && abs(scroll.contentSize.width - host.bounds.width) < 1)

        func capture(_ state: String) throws -> NSBitmapImageRep {
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && !NSApp.isActive)
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                throw CocoaError(.coderValueNotFound)
            }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to:
                URL(filePath: "build/transcript-\(appearance.rawValue)-\(state).png"))
            return bitmap
        }
        func contrast(_ image: NSBitmapImageRep, y: CGFloat) -> CGFloat {
            let scale = CGFloat(image.pixelsWide) / host.bounds.width
            func brightness(_ inset: CGFloat) -> CGFloat {
                image.colorAt(x: image.pixelsWide - Int(inset * scale), y: Int(y * scale))!
                    .usingColorSpace(.sRGB)!.brightnessComponent
            }
            return abs(brightness(4) - brightness(8))
        }
        func move(to y: CGFloat) async throws {
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            try await Task.sleep(for: .milliseconds(160))
        }
        try await move(to: 0)
        let top = try capture("top")
        precondition((0.03...0.20).contains(contrast(top, y: 115)) && contrast(top, y: 500) < 0.02)
        try await move(to: travel)
        let bottom = try capture("bottom")
        precondition(contrast(bottom, y: 115) < 0.02 && (0.03...0.20).contains(contrast(bottom, y: 590)))
        try await Task.sleep(for: .milliseconds(650))
        let idle = try capture("idle")
        precondition(contrast(idle, y: 590) < 0.02)
        print("Transcript scroll passed (\(appearance.rawValue))")
    }
}

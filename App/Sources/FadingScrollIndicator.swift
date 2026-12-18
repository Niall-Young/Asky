import Combine
import SwiftUI

/// A position hint for overflowing content. Exclude fixed controls from both heights.
struct FadingScrollIndicator: View {
    let offset: CGFloat
    let viewport: CGFloat
    let total: CGFloat
    @Environment(\.colorScheme) private var scheme
    @State private var visible = false

    var body: some View {
        let track = max(0, viewport - 8)
        // Leave room to show movement even when only a few rows overflow.
        let fraction = min(0.85, viewport / total)
        let length = min(track, max(18, track * fraction))
        let progress = min(1, max(0, offset / (total - viewport)))
        Capsule()
            .fill(scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10))
            .frame(width: 4, height: length)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 2)
            .offset(y: 4 + progress * (track - length))
            .opacity(visible ? 1 : 0)
            .onChange(of: offset) { _, _ in visible = true }
            .task(id: offset) {
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                withAnimation(.easeOut(duration: 0.15)) { visible = false }
            }
    }
}

/// Track the clip view independently of the document, which also resizes as text wraps.
struct EditorScrollIndicator: View {
    let editor: NSTextView
    let clip: NSClipView
    @State private var bounds = CGRect.zero
    @State private var total: CGFloat = 0

    var body: some View {
        let center = NotificationCenter.default
        Color.clear
            .overlay(alignment: .top) {
                if bounds.height > 0, total > bounds.height + 0.5 {
                    FadingScrollIndicator(offset: bounds.minY, viewport: bounds.height, total: total)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear(perform: measure)
            .onReceive(center.publisher(for: NSView.boundsDidChangeNotification, object: clip)
                .merge(with: center.publisher(for: NSView.frameDidChangeNotification, object: editor))
                .receive(on: DispatchQueue.main)) { _ in measure() }
    }

    private func measure() {
        bounds = clip.bounds
        total = editor.frame.height
    }
}

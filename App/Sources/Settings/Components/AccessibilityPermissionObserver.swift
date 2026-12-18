import AppKit
import SwiftUI
import ToolService

struct AccessibilityPermissionObserver: ViewModifier {
    @Binding var state: PermissionState?
    var refreshOnChange: Bool = false

    func body(content: Content) -> some View {
        content
            .task(id: refreshOnChange) { await refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await refresh() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                Task { await refresh() }
            }
    }

    private func refresh() async {
        state = await SystemPermissions.state(.accessibility)
    }
}

import AppKit
import SwiftUI

/// Observe the interpolated alpha supplied to SwiftUI, not the target Boolean.
/// Exercise only one menu at a time in an unordered, isolated host.
@MainActor
final class MenuMorphRegression {
    private var trigger: Double?
    private var surface: Double?
    private var endpoints: [(Double?, Double?)] = []
    private var intermediate = false

    func observe() {
        for percent in -5...105 {
            let p = Double(percent) / 100
            let triggerAlpha = MenuMorphOpacity.opacity(.trigger, progress: p)
            let rowsAlpha = MenuMorphOpacity.opacity(.rows, progress: p)
            precondition(triggerAlpha * rowsAlpha == 0, "Overlapping text at \(percent)%")
        }
        MenuMorphOpacity.sample = { [weak self] layer, alpha in
            switch layer {
            case .rows: break
            case .trigger: self?.trigger = alpha
            case .surface:
                self?.surface = alpha
                if alpha > 0 && alpha < 1 { self?.intermediate = true }
            }
        }
        MenuMorphOpacity.willUnmount = { [weak self] in
            guard let self else { return }
            endpoints.append((surface, trigger))
        }
    }

    func stop() {
        MenuMorphOpacity.sample = nil
        MenuMorphOpacity.willUnmount = nil
    }

    func close(_ name: String, in host: NSView, mounted: () -> Bool, action: () -> Void) async throws {
        precondition(host.window?.isVisible == false && !NSApp.isActive && mounted())
        precondition(surface == 1 && trigger == 0, "\(name) did not cover the trigger \(String(describing: surface)), \(String(describing: trigger))")
        endpoints.removeAll()
        intermediate = false
        action()
        for _ in 0..<120 {
            host.layoutSubtreeIfNeeded()
            if !mounted() { break }
            try await Task.sleep(for: .milliseconds(12))
        }
        precondition(!mounted() && host.window?.isVisible == false && !NSApp.isActive, name)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            precondition(intermediate, "\(name) skipped contraction")
            precondition(endpoints.count == 1 && endpoints[0].0 == 0 && endpoints[0].1 == 1,
                         "\(name) before removal \(endpoints)")
        }
        try await Task.sleep(for: .milliseconds(40))
        host.layoutSubtreeIfNeeded()
        precondition(trigger == 1 && !mounted(), "\(name) after removal")
        print("PASS \(name) surface/trigger \(endpoints), intermediate=\(intermediate)")
    }

    static func escape(_ window: NSWindow) {
        key(53, in: window)
    }

    static func key(_ code: UInt16, in window: NSWindow) {
        NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: code)!)
    }

    static func outside(_ window: NSWindow) {
        NSApp.sendEvent(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 4, y: 4),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1)!)
    }
}

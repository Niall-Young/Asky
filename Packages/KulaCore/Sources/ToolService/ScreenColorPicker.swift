import AppKit

extension ToolService {
    @MainActor public private(set) static var isSamplingScreenColor = false

    /// Uses the system sampling UI; cancellation leaves the pasteboard untouched.
    @MainActor
    public static func pickScreenColor(format: ScreenColorFormat = .hex,
                                       shouldCopy: @escaping @MainActor () -> Bool = { true },
                                       onCopy: @escaping @MainActor (ScreenColor) -> Void = { _ in },
                                       completion: @escaping @MainActor (Bool?) -> Void) {
        guard !isSamplingScreenColor else { completion(nil); return }
        isSamplingScreenColor = true
        NSColorSampler().show { color in
            // AppKit guarantees that the selection handler runs on the main thread.
            MainActor.assumeIsolated {
                isSamplingScreenColor = false
                guard let copied = finishSampling(color, format: format, shouldCopy: shouldCopy, onCopy: onCopy)
                else { completion(nil); return }
                if copied { HapticFeedback.perform(.weak) }
                completion(copied)
            }
        }
    }

    @MainActor
    static func finishSampling(_ color: NSColor?, format: ScreenColorFormat, to pasteboard: NSPasteboard = .general,
                               shouldCopy: () -> Bool, onCopy: (ScreenColor) -> Void) -> Bool? {
        guard let color, shouldCopy() else { return nil }
        return copyScreenColor(color, format: format, to: pasteboard, onCopy: onCopy)
    }

    /// Convert the sampled color profile to sRGB before rounding to CSS hex bytes.
    @MainActor
    public static func screenColorHex(_ color: NSColor) -> String? {
        ScreenColor(color)?.formatted(.hex)
    }

    @MainActor
    @discardableResult
    public static func copyScreenColor(_ color: NSColor, format: ScreenColorFormat = .hex,
                                       to pasteboard: NSPasteboard = .general,
                                       onCopy: (ScreenColor) -> Void = { _ in }) -> Bool {
        guard let sample = ScreenColor(color) else { return false }
        pasteboard.clearContents()
        guard pasteboard.setString(sample.formatted(format), forType: .string) else { return false }
        onCopy(sample)
        return true
    }
}

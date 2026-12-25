import AppKit

extension ToolService {
    @MainActor private static var isSamplingScreenColor = false

    /// Uses the system sampling UI; cancellation leaves the pasteboard untouched.
    @MainActor
    public static func pickScreenColor(format: ScreenColorFormat = .hex,
                                       shouldCopy: @escaping @MainActor () -> Bool = { true },
                                       onCopy: @escaping @MainActor (ScreenColor) -> Void = { _ in },
                                       completion: @escaping @MainActor (Bool?) -> Void) {
        guard !isSamplingScreenColor else { return }
        isSamplingScreenColor = true
        NSColorSampler().show { color in
            // AppKit guarantees that the selection handler runs on the main thread.
            MainActor.assumeIsolated {
                isSamplingScreenColor = false
                guard let color, shouldCopy() else { completion(nil); return }
                let copied = copyScreenColor(color, format: format, onCopy: onCopy)
                if copied { HapticFeedback.perform(.weak) }
                completion(copied)
            }
        }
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

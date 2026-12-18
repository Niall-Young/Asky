import AppKit
import Carbon.HIToolbox

@main @MainActor
enum HotKeyRegression {
    static func main() throws {
        _ = NSApplication.shared
        let modifiers = UInt32(controlKey | optionKey | cmdKey | shiftKey)
        for (code, mask) in [(UInt32(kVK_F16), modifiers), (DoubleTapModifier.sentinelKeyCode, UInt32(optionKey))] {
            weak var dropped: HotKey?
            do {
                let owner = try HotKey(keyCode: code, modifiers: mask) {}
                dropped = owner
                precondition(dropped === owner)
            }
            precondition(dropped == nil, "registration retained its owner")
            let reused = try HotKey(keyCode: code, modifiers: mask) {}
            reused.unregister()
            reused.unregister()
        }
        let first = try HotKey(keyCode: UInt32(kVK_F16), modifiers: modifiers) {}
        let second = try HotKey(keyCode: UInt32(kVK_F17), modifiers: modifiers) {}
        first.unregister()
        let replacement = try HotKey(keyCode: UInt32(kVK_F16), modifiers: modifiers) {}
        second.unregister()
        replacement.unregister()
        let fresh = try HotKey(keyCode: UInt32(kVK_F16), modifiers: modifiers) {}
        fresh.unregister()

        // Double-tap registration for the four basic modifier keys only.
        var optionFires = 0
        var commandFires = 0
        var shiftFires = 0
        var controlFires = 0
        let optHK = try HotKey(keyCode: DoubleTapModifier.sentinelKeyCode, modifiers: UInt32(optionKey)) { optionFires += 1 }
        let cmdHK = try HotKey(keyCode: DoubleTapModifier.sentinelKeyCode, modifiers: UInt32(cmdKey)) { commandFires += 1 }
        let shiftHK = try HotKey(keyCode: DoubleTapModifier.sentinelKeyCode, modifiers: UInt32(shiftKey)) { shiftFires += 1 }
        let ctrlHK = try HotKey(keyCode: DoubleTapModifier.sentinelKeyCode, modifiers: UInt32(controlKey)) { controlFires += 1 }

        // Duplicate double-tap modifier must throw alreadyInUse.
        do {
            _ = try HotKey(keyCode: DoubleTapModifier.sentinelKeyCode, modifiers: UInt32(optionKey)) {}
            fatalError("Duplicate double-tap Option must fail with alreadyInUse")
        } catch HotKey.Failure.alreadyInUse {}

        // Multi-modifier or zero-modifier masks are rejected for double-tap sentinel.
        for invalid in [UInt32(0), UInt32(optionKey | cmdKey), UInt32(shiftKey | controlKey)] {
            do {
                _ = try HotKey(keyCode: DoubleTapModifier.sentinelKeyCode, modifiers: invalid) {}
                fatalError("Invalid double-tap modifier mask \(invalid) must fail")
            } catch HotKey.Failure.failed {}
        }

        // Clean double-tap Option fires once; an immediate third tap does not re-fire.
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 1.00)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 1.08)
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 1.20)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 1.28)
        precondition(optionFires == 1, "Clean double-tap Option must fire once")
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 1.38)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 1.44)
        precondition(optionFires == 1, "Third tap must not re-fire immediately")

        // Right-side modifier keys also work for all four basic modifiers.
        HotKey.handleDoubleTapFlagsChanged(flags: .command, keyCode: UInt16(kVK_RightCommand), timestamp: 2.00)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_RightCommand), timestamp: 2.06)
        HotKey.handleDoubleTapFlagsChanged(flags: .command, keyCode: UInt16(kVK_RightCommand), timestamp: 2.18)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_RightCommand), timestamp: 2.24)
        precondition(commandFires == 1, "Double-tap Right Command must fire")

        HotKey.handleDoubleTapFlagsChanged(flags: .shift, keyCode: UInt16(kVK_RightShift), timestamp: 3.00)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_RightShift), timestamp: 3.05)
        HotKey.handleDoubleTapFlagsChanged(flags: .shift, keyCode: UInt16(kVK_Shift), timestamp: 3.16)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Shift), timestamp: 3.22)
        precondition(shiftFires == 1, "Double-tap Shift must fire")

        HotKey.handleDoubleTapFlagsChanged(flags: .control, keyCode: UInt16(kVK_Control), timestamp: 4.00)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Control), timestamp: 4.06)
        HotKey.handleDoubleTapFlagsChanged(flags: .control, keyCode: UInt16(kVK_Control), timestamp: 4.18)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Control), timestamp: 4.24)
        precondition(controlFires == 1, "Double-tap Control must fire")

        // Intervening keyDown (e.g. ⌘C then ⌘V without Accessibility) must NOT trigger double-tap.
        HotKey.handleDoubleTapFlagsChanged(flags: .command, keyCode: UInt16(kVK_Command), timestamp: 5.00, lastInterveningEventTime: 4.50)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Command), timestamp: 5.10, lastInterveningEventTime: 5.04)
        HotKey.handleDoubleTapFlagsChanged(flags: .command, keyCode: UInt16(kVK_Command), timestamp: 5.20, lastInterveningEventTime: 5.04)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Command), timestamp: 5.30, lastInterveningEventTime: 5.24)
        precondition(commandFires == 1, "⌘C followed by ⌘V must not fire double-tap Command")

        // Intervening keyDown between tap 1 and tap 2 cancels tap 1 so tap 2 becomes a fresh tap 1.
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 6.00, lastInterveningEventTime: 5.50)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 6.06, lastInterveningEventTime: 5.50)
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 6.20, lastInterveningEventTime: 6.12)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 6.26, lastInterveningEventTime: 6.12)
        precondition(optionFires == 1, "Key press between taps must prevent firing")

        // Long hold (> 0.40s) and slow gap (> 0.40s) must NOT trigger.
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 7.00)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 7.55)
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 7.65)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 7.72)
        precondition(optionFires == 1, "Long hold must not count as first tap")

        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 9.00)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 9.06)
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 9.60)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 9.66)
        precondition(optionFires == 1, "Gap past maxInterval must not fire")

        // Multi-modifier chord release (⌥+⌘ -> release ⌘ -> release ⌥ -> tap ⌥) must NOT trigger.
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 12.00)
        HotKey.handleDoubleTapFlagsChanged(flags: [.option, .command], keyCode: UInt16(kVK_Command), timestamp: 12.04)
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Command), timestamp: 12.08)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 12.12)
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 12.20)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 12.26)
        precondition(optionFires == 1, "Chord release followed by single tap must not fire")

        // Non-basic modifier (Caps Lock / Fn) cancels pending tap and never registers.
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 15.00)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 15.06)
        HotKey.handleDoubleTapFlagsChanged(flags: .capsLock, keyCode: UInt16(kVK_CapsLock), timestamp: 15.12)
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 15.20)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 15.26)
        precondition(optionFires == 1, "Intervening Caps Lock must cancel pending tap")

        // Unregister and re-register double-tap modifier cleanly.
        optHK.unregister()
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 18.00)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 18.06)
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 18.16)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 18.22)
        precondition(optionFires == 1, "Unregistered double-tap Option must not fire")

        let replacedOpt = try HotKey(keyCode: DoubleTapModifier.sentinelKeyCode, modifiers: UInt32(optionKey)) { optionFires += 10 }
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 20.00)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 20.06)
        HotKey.handleDoubleTapFlagsChanged(flags: .option, keyCode: UInt16(kVK_Option), timestamp: 20.16)
        HotKey.handleDoubleTapFlagsChanged(flags: [], keyCode: UInt16(kVK_Option), timestamp: 20.22)
        precondition(optionFires == 11, "Re-registered double-tap Option must fire new action")

        replacedOpt.unregister()
        cmdHK.unregister()
        shiftHK.unregister()
        ctrlHK.unregister()
        print("Multiple hotkeys, replacement, handler reinstall, and basic-modifier double-tap passed")
    }
}

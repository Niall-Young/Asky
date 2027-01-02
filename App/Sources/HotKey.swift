import Carbon.HIToolbox
import AppKit
import CoreGraphics

/// The four basic modifier keys supported for double-tap global hotkeys.
enum DoubleTapModifier: CaseIterable, Hashable, Sendable {
    case control
    case option
    case shift
    case command

    /// Sentinel virtual keyCode paired with a single Carbon modifier bit in `SettingsPreferences`
    /// and `HotKey(keyCode:modifiers:action:)`. Real macOS hardware keyCodes are `0...127`.
    static let sentinelKeyCode: UInt32 = 0xFFFF

    var carbonModifier: UInt32 {
        switch self {
        case .control: UInt32(controlKey)
        case .option: UInt32(optionKey)
        case .shift: UInt32(shiftKey)
        case .command: UInt32(cmdKey)
        }
    }

    var eventFlag: NSEvent.ModifierFlags {
        switch self {
        case .control: .control
        case .option: .option
        case .shift: .shift
        case .command: .command
        }
    }

    var symbol: String {
        switch self {
        case .control: "⌃"
        case .option: "⌥"
        case .shift: "⇧"
        case .command: "⌘"
        }
    }

    var label: String { "\(symbol) \(symbol)" }

    init?(carbonModifier: UInt32) {
        switch carbonModifier {
        case UInt32(controlKey): self = .control
        case UInt32(optionKey): self = .option
        case UInt32(shiftKey): self = .shift
        case UInt32(cmdKey): self = .command
        default: return nil
        }
    }

    init?(keyCode: UInt32, modifiers: UInt32) {
        guard keyCode == Self.sentinelKeyCode else { return nil }
        self.init(carbonModifier: modifiers)
    }

    init?(hardwareKeyCode: UInt16) {
        switch Int(hardwareKeyCode) {
        case kVK_Control, kVK_RightControl: self = .control
        case kVK_Option, kVK_RightOption: self = .option
        case kVK_Shift, kVK_RightShift: self = .shift
        case kVK_Command, kVK_RightCommand: self = .command
        default: return nil
        }
    }

    init?(label: String) {
        let compact = label.replacingOccurrences(of: " ", with: "")
        guard compact.count == 2 else { return nil }
        switch compact {
        case "⌃⌃": self = .control
        case "⌥⌥": self = .option
        case "⇧⇧": self = .shift
        case "⌘⌘": self = .command
        default: return nil
        }
    }

    func matches(hardwareKeyCode: UInt16?) -> Bool {
        guard let hardwareKeyCode else { return true }
        return Self(hardwareKeyCode: hardwareKeyCode) == self
    }

    static func singleModifier(from flags: NSEvent.ModifierFlags) -> DoubleTapModifier? {
        let masked = flags.intersection([.control, .option, .shift, .command])
        switch masked {
        case .control: return .control
        case .option: return .option
        case .shift: return .shift
        case .command: return .command
        default: return nil
        }
    }
}

/// Pure, deterministic state machine that recognizes a clean double-tap of a single basic modifier key.
/// Rejects long holds, multi-modifier chords, non-basic modifiers (Caps Lock / Fn), and intervening key/mouse events.
struct ModifierDoubleTapDetector: Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        case firstDown(modifier: DoubleTapModifier, downTime: TimeInterval)
        case firstUp(modifier: DoubleTapModifier, firstDownTime: TimeInterval, upTime: TimeInterval)
        case secondDown(modifier: DoubleTapModifier, firstDownTime: TimeInterval, downTime: TimeInterval)
    }

    static let defaultMaxHoldDuration: TimeInterval = 0.40
    static let defaultMaxInterval: TimeInterval = 0.40

    let maxHoldDuration: TimeInterval
    let maxInterval: TimeInterval
    private(set) var phase: Phase = .idle

    init(maxHoldDuration: TimeInterval = Self.defaultMaxHoldDuration,
         maxInterval: TimeInterval = Self.defaultMaxInterval) {
        self.maxHoldDuration = maxHoldDuration
        self.maxInterval = maxInterval
    }

    /// Modifier currently waiting for a second tap (after releasing the first tap) or mid-second tap.
    var pendingModifier: DoubleTapModifier? {
        switch phase {
        case .firstUp(let modifier, _, _), .secondDown(let modifier, _, _): modifier
        case .idle, .firstDown: nil
        }
    }

    var isInSecondPress: Bool {
        if case .secondDown = phase { return true }
        return false
    }

    mutating func cancel() {
        phase = .idle
    }

    /// Process a modifier flags change. Returns the triggered `DoubleTapModifier` on a clean second release.
    @discardableResult
    mutating func handleFlagsChanged(
        flags: NSEvent.ModifierFlags,
        keyCode: UInt16?,
        timestamp: TimeInterval,
        lastInterveningEventTime: TimeInterval? = nil
    ) -> DoubleTapModifier? {
        // Non-basic modifier keys (e.g. Caps Lock, Fn/Globe) always cancel any pending sequence.
        if let keyCode, DoubleTapModifier(hardwareKeyCode: keyCode) == nil {
            phase = .idle
            return nil
        }

        let active = flags.intersection([.control, .option, .shift, .command])
        let single = DoubleTapModifier.singleModifier(from: active)

        func hadInterveningEvent(since startTime: TimeInterval) -> Bool {
            guard let lastInterveningEventTime else { return false }
            return lastInterveningEventTime > startTime + 0.001
        }

        switch phase {
        case .idle:
            if let mod = single, mod.matches(hardwareKeyCode: keyCode) {
                phase = .firstDown(modifier: mod, downTime: timestamp)
            }
            return nil

        case .firstDown(let mod, let downTime):
            if active.isEmpty {
                let hold = timestamp - downTime
                if mod.matches(hardwareKeyCode: keyCode),
                   hold >= 0, hold <= maxHoldDuration,
                   !hadInterveningEvent(since: downTime) {
                    phase = .firstUp(modifier: mod, firstDownTime: downTime, upTime: timestamp)
                } else {
                    phase = .idle
                }
            } else {
                // Another modifier pressed concurrently (e.g. ⌥+⌘ or L+R chord) cancels the tap.
                phase = .idle
            }
            return nil

        case .firstUp(let mod, let firstDownTime, let upTime):
            if let nextMod = single, nextMod.matches(hardwareKeyCode: keyCode) {
                let gap = timestamp - upTime
                if nextMod == mod,
                   gap >= 0, gap <= maxInterval,
                   !hadInterveningEvent(since: firstDownTime) {
                    phase = .secondDown(modifier: mod, firstDownTime: firstDownTime, downTime: timestamp)
                } else {
                    phase = .firstDown(modifier: nextMod, downTime: timestamp)
                }
            } else {
                phase = .idle
            }
            return nil

        case .secondDown(let mod, let firstDownTime, let downTime):
            if active.isEmpty {
                let hold = timestamp - downTime
                let triggered = mod.matches(hardwareKeyCode: keyCode)
                    && hold >= 0 && hold <= maxHoldDuration
                    && !hadInterveningEvent(since: firstDownTime)
                phase = .idle
                return triggered ? mod : nil
            } else {
                phase = .idle
                return nil
            }
        }
    }
}

/// Global hotkey via Carbon `RegisterEventHotKey` for regular combos, or global+local modifier monitoring
/// for basic modifier double-taps (`⌃`, `⌥`, `⇧`, `⌘`) — neither path requires Accessibility permission.
/// Registration fails with `alreadyInUse` when another app (or another Asky slot) already owns the binding.
@MainActor
final class HotKey {
    enum Failure: Error, Equatable { case alreadyInUse, failed(OSStatus), monitorUnavailable }

    private final class WeakBox {
        weak var value: HotKey?
        init(_ value: HotKey) { self.value = value }
    }

    let keyCode: UInt32
    let modifiers: UInt32
    private var registrationID: UInt32?
    private var ref: EventHotKeyRef?
    private var doubleTapModifier: DoubleTapModifier?
    private static var handler: EventHandlerRef?
    private let action: () -> Void
    private let onRelease: (() -> Void)?
    private(set) var pressedSince: TimeInterval?
    private static var holdTask: Task<Void, Never>?
    private static weak var heldModifier: HotKey?
    private static var instances: [UInt32: WeakBox] = [:]
    private static var nextID: UInt32 = 1

    private static var doubleTapInstances: [DoubleTapModifier: WeakBox] = [:]
    private static var doubleTapDetector = ModifierDoubleTapDetector()
    private static var globalDoubleTapMonitor: Any?
    private static var localDoubleTapMonitor: Any?

    init(keyCode: UInt32 = UInt32(kVK_Space), modifiers: UInt32 = UInt32(optionKey),
         onRelease: (() -> Void)? = nil, action: @escaping () -> Void) throws {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.action = action
        self.onRelease = onRelease
        if keyCode == DoubleTapModifier.sentinelKeyCode {
            guard let modifier = DoubleTapModifier(carbonModifier: modifiers) else {
                throw Failure.failed(OSStatus(paramErr))
            }
            guard Self.doubleTapInstances[modifier]?.value == nil else {
                throw Failure.alreadyInUse
            }
            try Self.installDoubleTapMonitorsIfNeeded()
            self.doubleTapModifier = modifier
            Self.doubleTapInstances[modifier] = WeakBox(self)
            return
        }

        let id = Self.nextID
        Self.nextID += 1
        if Self.handler == nil {
            var specs = [kEventHotKeyPressed, kEventHotKeyReleased].map {
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
            }
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var hk = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &hk)
                let id = hk.id
                let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
                MainActor.assumeIsolated {
                    HotKey.doubleTapDetector.cancel()
                    guard let binding = HotKey.instances[id]?.value else { return }
                    if released { binding.release() } else { binding.press() }
                }
                return noErr
            }, specs.count, &specs, nil, &Self.handler)
            guard status == noErr else { throw Failure.failed(status) }
        }
        let reg = RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: OSType(0x4B554C41), id: id),
                                      GetApplicationEventTarget(), 0, &ref)
        guard reg == noErr else {
            if Self.instances.isEmpty, let handler = Self.handler {
                RemoveEventHandler(handler)
                Self.handler = nil
            }
            throw reg == OSStatus(eventHotKeyExistsErr) ? Failure.alreadyInUse : Failure.failed(reg)
        }
        registrationID = id
        Self.instances[id] = WeakBox(self)
    }

    private func press(since time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if onRelease != nil {
            guard pressedSince == nil else { return }
            pressedSince = time
        }
        action()
    }

    func release() {
        if Self.heldModifier === self { Self.heldModifier = nil }
        guard pressedSince != nil else { return }
        pressedSince = nil
        onRelease?()
    }

    isolated deinit { unregister() }

    func unregister() {
        pressedSince = nil
        if Self.heldModifier === self { Self.heldModifier = nil }
        if let modifier = doubleTapModifier {
            if Self.doubleTapDetector.pendingModifier == modifier {
                Self.holdTask?.cancel()
                Self.doubleTapDetector.cancel()
            }
            if let box = Self.doubleTapInstances[modifier], box.value == nil || box.value === self {
                Self.doubleTapInstances.removeValue(forKey: modifier)
            }
            doubleTapModifier = nil
            if Self.doubleTapInstances.isEmpty {
                Self.removeDoubleTapMonitors()
            }
            return
        }
        guard let registrationID else { return }
        self.registrationID = nil
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        Self.instances.removeValue(forKey: registrationID)
        if Self.instances.isEmpty, let handler = Self.handler {
            RemoveEventHandler(handler)
            Self.handler = nil
        }
    }

    /// AppKit can return nil. Never advertise a local-only binding as global.
    static func validateDoubleTapMonitors(global: Bool, local: Bool) throws {
        guard global, local else { throw Failure.monitorUnavailable }
    }

    private static func installDoubleTapMonitorsIfNeeded() throws {
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        if globalDoubleTapMonitor == nil {
            globalDoubleTapMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { event in
                MainActor.assumeIsolated {
                    Self.processDoubleTapEvent(event)
                }
            }
        }
        if localDoubleTapMonitor == nil {
            localDoubleTapMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
                MainActor.assumeIsolated {
                    Self.processDoubleTapEvent(event)
                }
                return event
            }
        }
        do {
            try validateDoubleTapMonitors(global: globalDoubleTapMonitor != nil, local: localDoubleTapMonitor != nil)
        } catch {
            removeDoubleTapMonitors()
            throw error
        }
    }

    private static func removeDoubleTapMonitors() {
        if let monitor = globalDoubleTapMonitor {
            NSEvent.removeMonitor(monitor)
            globalDoubleTapMonitor = nil
        }
        if let monitor = localDoubleTapMonitor {
            NSEvent.removeMonitor(monitor)
            localDoubleTapMonitor = nil
        }
        doubleTapDetector.cancel()
    }

    private static func processDoubleTapEvent(_ event: NSEvent) {
        guard !doubleTapInstances.isEmpty else { return }
        if event.type != .flagsChanged {
            doubleTapDetector.cancel()
            return
        }
        handleDoubleTapFlagsChanged(
            flags: event.modifierFlags,
            keyCode: event.keyCode,
            timestamp: event.timestamp,
            lastInterveningEventTime: Self.latestInterveningEventTime()
        )
    }

    /// Works without Accessibility or Input Monitoring permission by querying session event recency.
    private static func latestInterveningEventTime() -> TimeInterval? {
        let now = ProcessInfo.processInfo.systemUptime
        let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        var minAge: TimeInterval?
        for type in types {
            let age = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type)
            guard age.isFinite, age >= 0 else { continue }
            if let existing = minAge {
                minAge = min(existing, age)
            } else {
                minAge = age
            }
        }
        guard let minAge else { return nil }
        return now - minAge
    }

    static func handleDoubleTapFlagsChanged(
        flags: NSEvent.ModifierFlags,
        keyCode: UInt16?,
        timestamp: TimeInterval,
        lastInterveningEventTime: TimeInterval? = nil
    ) {
        guard !doubleTapInstances.isEmpty else { return }
        holdTask?.cancel()
        holdTask = nil
        if let binding = heldModifier, let modifier = binding.doubleTapModifier {
            if !flags.contains(modifier.eventFlag) {
                heldModifier = nil
                binding.release()
            }
            return
        }
        if let triggered = doubleTapDetector.handleFlagsChanged(
            flags: flags,
            keyCode: keyCode,
            timestamp: timestamp,
            lastInterveningEventTime: lastInterveningEventTime
        ) {
            let binding = doubleTapInstances[triggered]?.value
            binding?.press()
            binding?.release()
        } else if case .secondDown(let modifier, let first, let down) = doubleTapDetector.phase,
                  let binding = doubleTapInstances[modifier]?.value, binding.onRelease != nil {
            let phase = doubleTapDetector.phase
            holdTask = Task { @MainActor [weak binding] in
                try? await Task.sleep(for: .milliseconds(240))
                guard !Task.isCancelled, let binding, doubleTapDetector.phase == phase,
                      (latestInterveningEventTime() ?? 0) <= first + 0.001 else { return }
                doubleTapDetector.cancel()
                heldModifier = binding
                binding.press(since: down)
            }
        }
    }
}

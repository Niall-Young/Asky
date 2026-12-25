import AppKit
import Darwin
import Foundation
import IOKit
import os

/// Multi-trackpad haptic engine that drives every connected `AppleMultitouchDevice`
/// (built-in Force Touch trackpad + external Magic Trackpad) via dynamically resolved
/// `MultitouchSupport` `MTActuator*` symbols, with automatic graceful fallback to
/// `NSHapticFeedbackManager` when private symbols or Force Touch actuators are unavailable.
public enum HapticFeedback {
    public enum Strength: String, Sendable, CaseIterable, Equatable {
        case weak
        case medium
        case strong
        case alignment
        case level
        case generic
    }

    public enum Step: Sendable, Equatable {
        case pulse(Strength)
        case delayMilliseconds(Int)
    }

    public static let maxStepDelayMilliseconds = 500
    public static let maxSequenceSteps = 16

    private static let enabledState = OSAllocatedUnfairLock(initialState: true)

    /// Global toggle allowing tests or user preferences to silence haptic actuation.
    public static var isEnabled: Bool {
        get { enabledState.withLock { $0 } }
        set { enabledState.withLock { $0 = newValue } }
    }

    private typealias MTActuatorCreateFromDeviceIDFunc = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
    private typealias MTActuatorOpenFunc = @convention(c) (CFTypeRef) -> Int32
    private typealias MTActuatorActuateFunc = @convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32

    private final class PrivateMultitouchBridge: @unchecked Sendable {
        static let weakActuationID: Int32 = 3
        static let mediumActuationID: Int32 = 4
        static let strongActuationID: Int32 = 6

        private nonisolated(unsafe) static let frameworkHandle: UnsafeMutableRawPointer? = dlopen(
            "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport",
            RTLD_NOW
        )

        static let shared = PrivateMultitouchBridge()

        let products: [String]
        private let actuators: [CFTypeRef]
        private let actuateFn: MTActuatorActuateFunc?
        private let lock = NSLock()

        var isAvailable: Bool {
            actuateFn != nil && !actuators.isEmpty
        }

        private init() {
            let devices = Self.discoverMultitouchDevices()
            guard let handle = Self.frameworkHandle,
            let createSym = dlsym(handle, "MTActuatorCreateFromDeviceID"),
            let openSym = dlsym(handle, "MTActuatorOpen"),
            let actuateSym = dlsym(handle, "MTActuatorActuate") else {
                self.products = devices.map(\.product)
                self.actuators = []
                self.actuateFn = nil
                return
            }

            let create = unsafeBitCast(createSym, to: MTActuatorCreateFromDeviceIDFunc.self)
            let open = unsafeBitCast(openSym, to: MTActuatorOpenFunc.self)
            let actuate = unsafeBitCast(actuateSym, to: MTActuatorActuateFunc.self)

            var openedRefs: [CFTypeRef] = []
            var openedProducts: [String] = []
            for device in devices {
                guard let candidate = create(device.multitouchID)?.takeRetainedValue() else { continue }
                if open(candidate) == 0 {
                    openedRefs.append(candidate)
                    openedProducts.append(device.product)
                }
            }
            self.products = openedProducts.isEmpty ? devices.map(\.product) : openedProducts
            self.actuators = openedRefs
            self.actuateFn = openedRefs.isEmpty ? nil : actuate
        }

        static func discoverMultitouchDevices() -> [(product: String, multitouchID: UInt64)] {
            var discovered: [(product: String, multitouchID: UInt64)] = []
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(
                kIOMainPortDefault,
                IOServiceMatching("AppleMultitouchDevice"),
                &iterator
            ) == KERN_SUCCESS else {
                return []
            }
            defer { IOObjectRelease(iterator) }

            while true {
                let service = IOIteratorNext(iterator)
                if service == 0 { break }
                defer { IOObjectRelease(service) }
                guard let idNumber = IORegistryEntryCreateCFProperty(
                    service,
                    "Multitouch ID" as CFString,
                    kCFAllocatorDefault,
                    0
                )?.takeRetainedValue() as? NSNumber else {
                    continue
                }
                let product = (IORegistryEntryCreateCFProperty(
                    service,
                    "Product" as CFString,
                    kCFAllocatorDefault,
                    0
                )?.takeRetainedValue() as? String) ?? "AppleMultitouchDevice"
                discovered.append((product: product, multitouchID: idNumber.uint64Value))
            }
            return discovered
        }

        func actuate(_ actuationID: Int32) -> Bool {
            guard let actuateFn, !actuators.isEmpty else { return false }
            lock.lock()
            defer { lock.unlock() }
            var actuatedAny = false
            for ref in actuators where actuateFn(ref, actuationID, 0, 0, 0) == 0 {
                actuatedAny = true
            }
            return actuatedAny
        }
    }

    /// True when `MultitouchSupport` symbols resolved and at least one trackpad actuator opened.
    public static var hasPrivateMultitouchActuator: Bool {
        PrivateMultitouchBridge.shared.isAvailable
    }

    /// Product names of all `AppleMultitouchDevice` entries discovered in IORegistry.
    public static var detectedTrackpadProducts: [String] {
        PrivateMultitouchBridge.shared.products
    }

    /// Parses a comma-separated haptic sequence (e.g. `"weak,30,strong"`), clamping delays to `0...500` ms.
    public static func parseSequence(_ sequence: String) -> [Step] {
        var steps: [Step] = []
        for rawToken in sequence.split(separator: ",") {
            guard steps.count < maxSequenceSteps else { break }
            let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !token.isEmpty else { continue }
            if let rawDelay = Int(token) {
                let clamped = min(max(rawDelay, 0), maxStepDelayMilliseconds)
                if clamped > 0 {
                    steps.append(.delayMilliseconds(clamped))
                }
            } else if let strength = Strength(rawValue: token) {
                steps.append(.pulse(strength))
            } else {
                steps.append(.pulse(.generic))
            }
        }
        return steps
    }

    /// Triggers a single tactile pulse across all connected trackpads, degrading gracefully to AppKit haptics.
    public static func perform(_ strength: Strength) {
        guard isEnabled else { return }
        switch strength {
        case .weak:
            if PrivateMultitouchBridge.shared.actuate(PrivateMultitouchBridge.weakActuationID) { return }
            performAppKitFallback(.alignment)
        case .medium:
            if PrivateMultitouchBridge.shared.actuate(PrivateMultitouchBridge.mediumActuationID) { return }
            performAppKitFallback(.levelChange)
        case .strong:
            if PrivateMultitouchBridge.shared.actuate(PrivateMultitouchBridge.strongActuationID) { return }
            performAppKitFallback(.levelChange)
        case .alignment:
            performAppKitFallback(.alignment)
        case .level:
            performAppKitFallback(.levelChange)
        case .generic:
            performAppKitFallback(.generic)
        }
    }

    /// Executes a comma-separated tactile cadence such as `"weak,25,medium"` or `"weak,30,strong"`.
    public static func performSequence(_ sequence: String) {
        guard isEnabled else { return }
        let steps = parseSequence(sequence)
        guard !steps.isEmpty else { return }
        var accumulatedMs = 0
        for step in steps {
            switch step {
            case .delayMilliseconds(let ms):
                accumulatedMs = min(accumulatedMs + ms, maxStepDelayMilliseconds * maxSequenceSteps)
            case .pulse(let strength):
                if accumulatedMs == 0 {
                    perform(strength)
                } else {
                    let delay = accumulatedMs
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) {
                        perform(strength)
                    }
                }
            }
        }
    }

    private static func performAppKitFallback(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
            }
        } else {
            DispatchQueue.main.async {
                NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
            }
        }
    }
}

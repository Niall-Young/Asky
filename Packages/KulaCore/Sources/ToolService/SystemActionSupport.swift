import AppKit
@preconcurrency import ApplicationServices
import Contracts
import CoreAudio
import CoreBluetooth
import Darwin
import DiskArbitration
import Foundation
@preconcurrency import IOBluetooth
import IOKit.pwr_mgt
import os

/// Errors thrown by native system action operations; messages are localized through `CoreLocalization`.
public struct SystemActionError: LocalizedError, Equatable, Sendable {
    public enum Code: String, Equatable, Sendable {
        case unavailable
        case permissionDenied
        case timedOut
        case failed
    }

    public let code: Code
    public let message: String

    public var errorDescription: String? { message }

    public init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }
}

/// Pure, shell-free process invocation specification.
public struct SystemCommandSpec: Equatable, Sendable {
    public let executablePath: String
    public let arguments: [String]
    public let timeout: TimeInterval

    public init(executablePath: String, arguments: [String], timeout: TimeInterval = 20) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.timeout = timeout
    }
}

public struct SystemCommandOutput: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// Builds shell-free argv specifications for system controls so arguments are directly unit-testable.
public enum SystemCommandBuilder {
    public static func defaultsWriteBool(domain: String, key: String, value: Bool) -> SystemCommandSpec {
        SystemCommandSpec(
            executablePath: "/usr/bin/defaults",
            arguments: ["write", domain, key, "-bool", value ? "true" : "false"]
        )
    }

    public static func killall(_ processName: String) -> SystemCommandSpec {
        SystemCommandSpec(executablePath: "/usr/bin/killall", arguments: [processName])
    }

    public static func appleScript(_ source: String, timeout: TimeInterval = 20) -> SystemCommandSpec {
        SystemCommandSpec(executablePath: "/usr/bin/osascript", arguments: ["-e", source], timeout: timeout)
    }

    public static func darkMode(enabled: Bool) -> SystemCommandSpec {
        appleScript("tell application \"System Events\" to tell appearance preferences to set dark mode to \(enabled ? "true" : "false")")
    }

    public static func readInputVolume() -> SystemCommandSpec {
        appleScript("input volume of (get volume settings)")
    }

    public static func setInputVolume(_ volume: Int) -> SystemCommandSpec {
        let clamped = min(max(volume, 0), 100)
        return appleScript("set volume input volume \(clamped)")
    }

    public static func mediaPlayerState(appName: String) -> SystemCommandSpec {
        appleScript("tell application \(SystemScript.literal(appName)) to get player state as string", timeout: 5)
    }

    public static func mediaPlayerSetPlaying(appName: String, playing: Bool) -> SystemCommandSpec {
        appleScript("tell application \(SystemScript.literal(appName)) to \(playing ? "play" : "pause")")
    }

    public static func mediaPlayerTransport(appName: String, command: MediaTransportCommand) -> SystemCommandSpec {
        let verb: String
        switch command {
        case .playPause: verb = "playpause"
        case .nextTrack: verb = "next track"
        case .previousTrack: verb = "previous track"
        }
        return appleScript("tell application \(SystemScript.literal(appName)) to \(verb)", timeout: 5)
    }

    public static func mediaPlayerNowPlaying(appName: String) -> SystemCommandSpec {
        appleScript(
            """
            tell application \(SystemScript.literal(appName))
                set pState to (player state as string)
                if pState is "stopped" then
                    return "stopped"
                end if
                set tName to ""
                set tArtist to ""
                set tAlbum to ""
                try
                    set tName to (name of current track as string)
                end try
                try
                    set tArtist to (artist of current track as string)
                end try
                try
                    set tAlbum to (album of current track as string)
                end try
                return pState & "\\t" & tName & "\\t" & tArtist & "\\t" & tAlbum
            end tell
            """,
            timeout: 2
        )
    }

    public static func parseNowPlayingOutput(
        _ output: String,
        appName: String,
        bundleIdentifier: String
    ) -> NowPlayingSnapshot? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "stopped" else { return nil }
        let parts = trimmed.components(separatedBy: "\t")
        guard parts.count >= 2 else { return nil }
        let stateRaw = parts[0].lowercased()
        let title = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let artist = parts.count > 2 ? parts[2].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let album = parts.count > 3 ? parts[3].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return NowPlayingSnapshot(
            title: title,
            artist: artist.isEmpty ? nil : artist,
            album: album.isEmpty ? nil : album,
            appName: appName,
            bundleIdentifier: bundleIdentifier,
            isPlaying: stateRaw == "playing"
        )
    }

    public static func readOutputVolumeSettings() -> SystemCommandSpec {
        appleScript(
            """
            set s to get volume settings
            return ((output volume of s) as string) & "," & ((output muted of s) as string)
            """,
            timeout: 5
        )
    }

    public static func parseOutputVolumeSettings(_ output: String) -> (volume: Int, muted: Bool)? {
        let parts = output.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let vol = Int(parts[0].trimmingCharacters(in: .whitespaces)) else { return nil }
        let mutedRaw = parts[1].trimmingCharacters(in: .whitespaces).lowercased()
        guard mutedRaw == "true" || mutedRaw == "false" else { return nil }
        return (min(max(vol, 0), 100), mutedRaw == "true")
    }

    public static func setOutputVolume(_ volume: Int) -> SystemCommandSpec {
        let clamped = min(max(volume, 0), 100)
        if clamped == 0 {
            return appleScript("set volume output volume 0 with output muted", timeout: 5)
        }
        return appleScript("set volume output volume \(clamped) without output muted", timeout: 5)
    }

    public static func setOutputMuted(_ muted: Bool) -> SystemCommandSpec {
        appleScript("set volume \(muted ? "with" : "without") output muted", timeout: 5)
    }

    public static func systemSleep() -> SystemCommandSpec {
        SystemCommandSpec(executablePath: "/usr/bin/pmset", arguments: ["sleepnow"], timeout: 10)
    }

    public static func systemRestart() -> SystemCommandSpec {
        appleScript("tell application \"System Events\" to restart", timeout: 15)
    }

    public static func systemShutDown() -> SystemCommandSpec {
        appleScript("tell application \"System Events\" to shut down", timeout: 15)
    }

    public static func systemLogOut() -> SystemCommandSpec {
        appleScript("tell application \"System Events\" to «event aevtrlgo»", timeout: 15)
    }

    public static func openTrash() -> SystemCommandSpec {
        appleScript(
            """
            tell application "Finder"
                open trash
                activate
            end tell
            """,
            timeout: 10
        )
    }

    public static func dismissNotifications() -> SystemCommandSpec {
        appleScript(
            """
            tell application "System Events"
                if not (exists application process "NotificationCenter") then
                    return "none"
                end if
                tell application process "NotificationCenter"
                    if (count of windows) is 0 then
                        return "none"
                    end if
                    set didClear to false
                    repeat with win in windows
                        try
                            set allGroups to entire contents of win
                            repeat with elem in allGroups
                                try
                                    set actNames to name of actions of elem
                                    repeat with act in actions of elem
                                        set aDesc to (description of act as string)
                                        set aName to (name of act as string)
                                        if aName contains "Close" or aName contains "Clear" or aDesc contains "关闭" or aDesc contains "清除" or aDesc contains "Close" or aDesc contains "Clear" then
                                            perform act
                                            set didClear to true
                                        end if
                                    end repeat
                                end try
                            end repeat
                        end try
                    end repeat
                    if didClear then
                        return "cleared"
                    end if
                    return "none"
                end tell
            end tell
            """,
            timeout: 8
        )
    }

    public static func screenSaver() -> SystemCommandSpec {
        SystemCommandSpec(executablePath: "/usr/bin/open", arguments: ["-a", "ScreenSaverEngine"])
    }

    public static func displaySleep() -> SystemCommandSpec {
        SystemCommandSpec(executablePath: "/usr/bin/pmset", arguments: ["displaysleepnow"])
    }

    public static func highPowerProbe() -> SystemCommandSpec {
        SystemCommandSpec(executablePath: "/usr/bin/pmset", arguments: ["-g", "custom"], timeout: 3)
    }

    public static func lockScreen() -> SystemCommandSpec {
        appleScript("tell application \"System Events\" to keystroke \"q\" using {control down, command down}")
    }

    public static func emptyTrash() -> SystemCommandSpec {
        appleScript(
            """
            with timeout of 3600 seconds
            tell application "Finder"
                if (count of items in trash) is 0 then
                    return "empty"
                end if
                try
                    empty trash
                on error errMsg number errNum
                    if errNum is -128 and (count of items in trash) is 0 then
                        return "empty"
                    end if
                    error errMsg number errNum
                end try
                return "emptied"
            end tell
            end timeout
            """,
            timeout: 3610
        )
    }

    public static func ejectDisk(path: String) -> SystemCommandSpec {
        SystemCommandSpec(executablePath: "/usr/sbin/diskutil", arguments: ["eject", path], timeout: 30)
    }

    public static func parseHighPowerModeOutput(_ output: String) -> (supported: Bool, enabled: Bool) {
        let supported = output.range(of: #"(?m)^\s*(highpowermode|powermode)\s+"#, options: .regularExpression) != nil
        let enabled = output.range(of: #"(?m)^\s*(highpowermode\s+1|powermode\s+2)"#, options: .regularExpression) != nil
        return (supported, enabled)
    }
}

/// The child can write to either stream before it exits. Drain them on independent
/// utility queues, without waiting for EOF from a grandchild that inherited a pipe.
private final class CommandPipe: @unchecked Sendable {
    let pipe = Pipe()
    private let queue = DispatchQueue(label: "app.asky.command.pipe", qos: .utility)
    private let reader: DispatchSourceRead
    private var data = Data() // confined to queue
    private var eof = false // confined to queue

    init() throws {
        let readHandle = pipe.fileHandleForReading
        let fd = readHandle.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw POSIXError(.EIO) }
        reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        reader.setEventHandler { [weak self] in self?.drain() }
        // Keep the descriptor alive until Dispatch has unregistered the read source.
        reader.setCancelHandler { try? readHandle.close() }
        reader.resume()
    }

    private func drain() {
        guard !eof else { return }
        let fd = pipe.fileHandleForReading.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 { data.append(contentsOf: buffer.prefix(count)) }
            else if count < 0 && errno == EINTR { continue }
            else if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { return }
            else {
                eof = true
                reader.cancel()
                return
            }
        }
    }

    func finish() -> String {
        queue.sync {
            if !eof { drain() }
            eof = true
            reader.cancel()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    deinit { reader.cancel() }
}

/// Cancellation may race both launch and normal termination.
private final class CommandProcess: Sendable {
    enum Stop { case cancelled, timedOut }
    let process = Process()
    private let state = OSAllocatedUnfairLock(initialState: (launched: false, stop: Optional<Stop>.none))

    func stop(_ reason: Stop) {
        let running = state.withLock {
            guard $0.stop == nil else { return false }
            $0.stop = reason
            return $0.launched
        }
        if running { terminate() }
    }

    private func terminate() {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { [process] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    func run(_ spec: SystemCommandSpec) throws -> SystemCommandOutput {
        let output = try CommandPipe()
        let error = try CommandPipe()
        process.executableURL = URL(fileURLWithPath: spec.executablePath)
        process.arguments = spec.arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output.pipe
        process.standardError = error.pipe
        guard state.withLock({ $0.stop == nil }) else { throw CancellationError() }
        try process.run()
        if state.withLock({ $0.launched = true; return $0.stop != nil }) { terminate() }
        let timeout = DispatchWorkItem { [weak self] in self?.stop(.timedOut) }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + spec.timeout, execute: timeout)
        process.waitUntilExit()
        timeout.cancel()
        switch state.withLock({ $0.stop }) {
        case .cancelled: throw CancellationError()
        case .timedOut: throw SystemActionError(.timedOut, CoreLocalization.text("操作超时，请重试"))
        case nil: break
        }
        return SystemCommandOutput(exitCode: process.terminationStatus, stdout: output.finish(), stderr: error.finish())
    }
}

public enum SystemActionCommandRunner {
    public static func execute(_ spec: SystemCommandSpec) async throws -> SystemCommandOutput {
        try Task.checkCancellation()
        let child = CommandProcess()
        return try await withTaskCancellationHandler {
            let result = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result { try child.run(spec) })
                }
            }
            try Task.checkCancellation()
            return result
        } onCancel: {
            child.stop(.cancelled)
        }
    }

    @discardableResult
    public static func run(_ spec: SystemCommandSpec, acceptedExitCodes: Set<Int32> = [0]) async throws -> String {
        let output = try await execute(spec)
        guard acceptedExitCodes.contains(output.exitCode) else {
            let reason = output.stderr.isEmpty ? CoreLocalization.text("macOS 拒绝了此操作") : output.stderr
            throw SystemActionError(.failed, reason)
        }
        return output.stdout
    }

    public static func boolPreference(_ domain: String, _ key: String, fallback: Bool = false) -> Bool {
        CFPreferencesAppSynchronize(domain as CFString)
        guard let raw = CFPreferencesCopyAppValue(key as CFString, domain as CFString) else { return fallback }
        if let value = raw as? Bool { return value }
        if let number = raw as? NSNumber { return number.boolValue }
        if let text = raw as? String { return ["1", "true", "yes"].contains(text.lowercased()) }
        return fallback
    }

    public static func globalStringPreference(_ key: String) -> String? {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        return CFPreferencesCopyAppValue(key as CFString, kCFPreferencesAnyApplication) as? String
    }
}

/// CoreAudio default input device mute probe.
enum SystemAudioProbe {
    static func inputMuted() -> Bool? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return nil
        }

        var hasMuteProperty = false
        for element: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
            var muteAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &muteAddress) {
                var muted: UInt32 = 0
                var muteSize = UInt32(MemoryLayout<UInt32>.size)
                if AudioObjectGetPropertyData(deviceID, &muteAddress, 0, nil, &muteSize, &muted) == noErr {
                    hasMuteProperty = true
                    if muted != 0 { return true }
                    break
                }
            }
        }

        for element: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
            var volumeAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &volumeAddress) {
                var scalar: Float32 = 0
                var scalarSize = UInt32(MemoryLayout<Float32>.size)
                if AudioObjectGetPropertyData(deviceID, &volumeAddress, 0, nil, &scalarSize, &scalar) == noErr {
                    return Int((scalar * 100).rounded()) == 0
                }
            }
        }
        return hasMuteProperty ? false : nil
    }

    static func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return nil
        }
        return deviceID
    }

    static func outputMuted() -> Bool? {
        guard let deviceID = defaultOutputDeviceID() else { return nil }
        var hasMuteProperty = false
        for element: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
            var muteAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &muteAddress) {
                var muted: UInt32 = 0
                var muteSize = UInt32(MemoryLayout<UInt32>.size)
                if AudioObjectGetPropertyData(deviceID, &muteAddress, 0, nil, &muteSize, &muted) == noErr {
                    hasMuteProperty = true
                    if muted != 0 { return true }
                    break
                }
            }
        }
        if let vol = outputVolume(), vol == 0 {
            return true
        }
        return hasMuteProperty ? false : nil
    }

    static func outputVolume() -> Int? {
        guard let deviceID = defaultOutputDeviceID() else { return nil }
        var scalars: [Float32] = []
        for element: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
            var volumeAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &volumeAddress) {
                var scalar: Float32 = 0
                var scalarSize = UInt32(MemoryLayout<Float32>.size)
                if AudioObjectGetPropertyData(deviceID, &volumeAddress, 0, nil, &scalarSize, &scalar) == noErr {
                    if element == kAudioObjectPropertyElementMain {
                        return min(max(Int((scalar * 100).rounded()), 0), 100)
                    }
                    scalars.append(scalar)
                }
            }
        }
        guard !scalars.isEmpty else { return nil }
        let avg = scalars.reduce(0, +) / Float32(scalars.count)
        return min(max(Int((avg * 100).rounded()), 0), 100)
    }
}

/// System-wide Bluetooth controller power state toggle via IOBluetooth preference functions.
enum BluetoothPowerControl {
    private typealias GetPowerFn = @convention(c) () -> Int32
    private typealias SetPowerFn = @convention(c) (Int32) -> Void

    private static var handle: UnsafeMutableRawPointer? {
        dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY)
    }

    static func probe() -> SystemActionState {
        guard let h = handle,
              let sym = dlsym(h, "IOBluetoothPreferenceGetControllerPowerState") else {
            return SystemActionState(enabled: false, available: false, known: false)
        }
        let getFn = unsafeBitCast(sym, to: GetPowerFn.self)
        return SystemActionState(enabled: getFn() != 0, available: true, known: true)
    }

    static func setPowered(_ enabled: Bool) throws {
        guard let h = handle,
              let setSym = dlsym(h, "IOBluetoothPreferenceSetControllerPowerState") else {
            throw SystemActionError(.unavailable, CoreLocalization.text("系统版本不支持此操作"))
        }
        let setFn = unsafeBitCast(setSym, to: SetPowerFn.self)
        setFn(enabled ? 1 : 0)
    }
}

/// Triggers macOS native Show Desktop (Exposé desktop reveal) via CoreDock notification.
enum DesktopRevealBridge {
    private typealias SendNotificationFn = @convention(c) (CFString, UnsafeRawPointer?) -> OSStatus

    static func toggleShowDesktop() -> Bool {
        _ = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CoreDockSendNotification") else {
            return false
        }
        let sendFn = unsafeBitCast(sym, to: SendNotificationFn.self)
        return sendFn("com.apple.showdesktop.awake" as CFString, nil) == noErr
    }
}

/// Posts hardware-equivalent HID system-defined media transport keys (Play/Pause, Next, Previous).
enum SystemMediaKeyPoster {
    private static func keyType(for command: MediaTransportCommand) -> Int32 {
        switch command {
        case .playPause: 16     // NX_KEYTYPE_PLAY
        case .nextTrack: 17     // NX_KEYTYPE_NEXT
        case .previousTrack: 18 // NX_KEYTYPE_PREVIOUS
        }
    }

    @MainActor
    static func post(_ command: MediaTransportCommand) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let code = Int(keyType(for: command))
        func postPhase(down: Bool) -> Bool {
            let flags = down ? 0x0a00 : 0x0b00
            let data1 = (code << 16) | flags
            guard let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(flags)),
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )?.cgEvent else {
                return false
            }
            event.post(tap: .cghidEventTap)
            return true
        }
        return postPhase(down: true) && postPhase(down: false)
    }
}

/// Created only when the user enables or runs the headphones action.
@MainActor
private final class BluetoothAccessRequest: NSObject, @preconcurrency CBCentralManagerDelegate {
    private var manager: CBCentralManager?
    private var continuation: CheckedContinuation<Bool, Never>?

    func request() async -> Bool {
        defer { manager = nil }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            manager = CBCentralManager(delegate: self, queue: .main, options: [
                CBCentralManagerOptionShowPowerAlertKey: false
            ])
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state != .unknown, central.state != .resetting else { return }
        continuation?.resume(returning: CBManager.authorization == .allowedAlways)
        continuation = nil
    }
}

public enum BluetoothPermission {
    @MainActor private static var pending: Task<Bool, Never>?

    public static var state: PermissionState {
        // Helper and test bundles may lack the usage description required by macOS.
        guard let usage = Bundle.main.infoDictionary?["NSBluetoothAlwaysUsageDescription"] as? String,
              !usage.isEmpty else { return .restricted }
        return permissionState(for: CBManager.authorization)
    }

    static func permissionState(for authorization: CBManagerAuthorization) -> PermissionState {
        switch authorization {
        case .allowedAlways: .authorized
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .restricted
        }
    }

    @MainActor
    public static func request() async -> Bool {
        if let pending { return await pending.value }
        let current = state
        guard current == .notDetermined else { return current == .authorized }
        let task = Task { await BluetoothAccessRequest().request() }
        pending = task
        defer { pending = nil }
        return await task.value
    }

    @MainActor
    public static func openSettings() -> Bool {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") else {
            return false
        }
        return NSWorkspace.shared.open(url)
    }
}

/// Paired Bluetooth audio device discovery and connect/disconnect control.
enum BluetoothAudioControl {
    static func isAudioDevice(deviceClassMajor: BluetoothDeviceClassMajor, name: String?) -> Bool {
        deviceClassMajor == 4
            || (name ?? "").localizedCaseInsensitiveContains("AirPods")
            || (name ?? "").localizedCaseInsensitiveContains("Beats")
    }

    static func isAudioDevice(_ device: IOBluetoothDevice) -> Bool {
        isAudioDevice(deviceClassMajor: device.deviceClassMajor, name: device.name)
    }

    static var audioDevices: [IOBluetoothDevice] {
        (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).filter(isAudioDevice)
    }

    static var preferred: IOBluetoothDevice? {
        audioDevices.sorted { lhs, rhs in
            if lhs.isConnected() != rhs.isConnected() { return lhs.isConnected() }
            return (lhs.recentAccessDate() ?? .distantPast) > (rhs.recentAccessDate() ?? .distantPast)
        }.first
    }

    static func probe() -> SystemActionState {
        guard let device = preferred else {
            return SystemActionState(enabled: false, available: false, known: true)
        }
        return SystemActionState(
            enabled: device.isConnected(),
            available: true,
            known: true,
            detail: device.name
        )
    }

    private static func isDeviceConnected(address: String?, fallback: IOBluetoothDevice) -> Bool {
        if let address, !address.isEmpty,
           let fresh = audioDevices.first(where: { $0.addressString == address }) {
            return fresh.isConnected()
        }
        return fallback.isConnected()
    }

    static func setConnected(_ enabled: Bool) async throws -> String? {
        // Resolve the IOBluetoothDevice on the main RunLoop so its XPC state stays live.
        let target: (device: IOBluetoothDevice, address: String?, name: String?)? = await MainActor.run {
            guard let device = preferred else { return nil }
            return (device, device.addressString, device.name)
        }
        guard let target else {
            throw SystemActionError(.unavailable, CoreLocalization.text("没有已配对的蓝牙耳机"))
        }
        let device = target.device
        let address = target.address
        let name = target.name
        // openConnection/closeConnection can block synchronously while paging the headset;
        // execute it off MainActor while polling live state back on MainActor.
        let result: IOReturn = await Task.detached(priority: .userInitiated) {
            enabled ? device.openConnection() : device.closeConnection()
        }.value
        guard result == kIOReturnSuccess else {
            throw SystemActionError(.failed, CoreLocalization.format("无法连接蓝牙设备（%@）", String(result)))
        }
        try await waitForConnectionState(
            enabled,
            timeout: .seconds(6),
            isConnected: {
                await MainActor.run {
                    Self.isDeviceConnected(address: address, fallback: device)
                }
            }
        )
        return name
    }

    // IOBluetooth can report success before the same device reflects the new state.
    static func waitForConnectionState(
        _ enabled: Bool,
        timeout: Duration = .seconds(3),
        isConnected: () async -> Bool,
        now: () -> ContinuousClock.Instant = { .now },
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws {
        let deadline = now() + timeout
        while await isConnected() != enabled {
            let remaining = deadline - now()
            guard remaining > .zero else {
                throw SystemActionError(.timedOut, CoreLocalization.text("蓝牙设备状态尚未改变，请重试"))
            }
            try await sleep(min(.milliseconds(100), remaining))
        }
    }
}

/// On-demand IOBluetooth audio connect/disconnect observer active only while a caller holds it.
/// Never registers unless Bluetooth permission is already granted, avoiding unsolicited prompts.
@MainActor
public final class BluetoothAudioObserver: NSObject {
    private let onChange: @MainActor () -> Void
    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotifications: [String: IOBluetoothUserNotification] = [:]
    private var isActive = false

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        super.init()
    }

    public func start() {
        stop()
        guard BluetoothPermission.state == .authorized else { return }
        isActive = true
        connectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(handleConnected(_:device:))
        )
        syncDisconnectRegistrations()
    }

    public func stop() {
        isActive = false
        connectNotification?.unregister()
        connectNotification = nil
        for notification in disconnectNotifications.values {
            notification.unregister()
        }
        disconnectNotifications.removeAll()
    }

    private func syncDisconnectRegistrations() {
        let connectedAudio = BluetoothAudioControl.audioDevices.filter { $0.isConnected() }
        let activeKeys = Set(connectedAudio.compactMap { $0.addressString ?? $0.name }.filter { !$0.isEmpty })
        for (key, notification) in disconnectNotifications where !activeKeys.contains(key) {
            notification.unregister()
            disconnectNotifications.removeValue(forKey: key)
        }
        for device in connectedAudio {
            let key = device.addressString ?? device.name ?? ""
            guard !key.isEmpty, disconnectNotifications[key] == nil else { continue }
            if let notification = device.register(
                forDisconnectNotification: self,
                selector: #selector(handleDisconnected(_:device:))
            ) {
                disconnectNotifications[key] = notification
            }
        }
    }

    private func handleAudioConnectionEvent() {
        guard isActive else { return }
        syncDisconnectRegistrations()
        onChange()
    }

    // IOBluetooth invokes notification selectors on `com.apple.bluetooth.iobluetooth.coordinatorQueue`,
    // so both @objc entry points must be `nonisolated` before hopping to MainActor.
    @objc nonisolated private func handleConnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard BluetoothAudioControl.isAudioDevice(device) else { return }
        Task { @MainActor [weak self] in
            self?.handleAudioConnectionEvent()
        }
    }

    @objc nonisolated private func handleDisconnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard BluetoothAudioControl.isAudioDevice(device) else { return }
        Task { @MainActor [weak self] in
            self?.handleAudioConnectionEvent()
        }
    }

    /// Invoked from tests on a background dispatch queue to verify nonisolated hopping to MainActor.
    nonisolated func receiveBackgroundConnectionEventForTesting() {
        Task { @MainActor [weak self] in
            self?.handleAudioConnectionEvent()
        }
    }
}

/// AX automation for Control Center toggles (Focus, Low Power Mode, High Power Mode).
enum ControlCenterAutomation {
    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &result)
        return result
    }

    private static func descendants(_ root: AXUIElement, depth: Int = 12, match: (AXUIElement) -> Bool) -> AXUIElement? {
        if match(root) { return root }
        guard depth > 0 else { return nil }
        for attr in [kAXChildrenAttribute, kAXWindowsAttribute] {
            let children = value(root, attr) as? [AXUIElement] ?? []
            for child in children {
                if let found = descendants(child, depth: depth - 1, match: match) { return found }
            }
        }
        return nil
    }

    private static func identifier(_ element: AXUIElement) -> String {
        value(element, kAXIdentifierAttribute) as? String ?? ""
    }

    private static func isOn(_ element: AXUIElement) -> Bool {
        (value(element, kAXValueAttribute) as? NSNumber)?.boolValue ?? false
    }

    static func set(menu: String, checkbox: String, enabled: Bool, focus: Bool = false) throws {
        guard AXIsProcessTrusted() else {
            throw SystemActionError(.permissionDenied, CoreLocalization.text("需要辅助功能权限"))
        }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first else {
            throw SystemActionError(.unavailable, CoreLocalization.text("控制中心不可用"))
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard let menuBar = value(root, kAXMenuBarAttribute), CFGetTypeID(menuBar) == AXUIElementGetTypeID() else {
            throw SystemActionError(.unavailable, CoreLocalization.text("无法读取控制中心菜单栏"))
        }
        let bar = unsafeDowncast(menuBar, to: AXUIElement.self)
        guard let item = descendants(bar, match: { identifier($0) == menu }),
              AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else {
            throw SystemActionError(.unavailable, CoreLocalization.text("请先在系统设置中将对应控制项显示在菜单栏"))
        }
        defer { _ = AXUIElementPerformAction(item, kAXPressAction as CFString) }

        var checkboxElement: AXUIElement?
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.05)
            checkboxElement = descendants(root) {
                let id = identifier($0)
                return focus && !enabled ? id.hasPrefix("focus-mode-activity-") && isOn($0) : id == checkbox
            }
            if checkboxElement != nil { break }
        }
        if focus && !enabled && checkboxElement == nil { return }
        guard let target = checkboxElement else {
            throw SystemActionError(.unavailable, CoreLocalization.text("未找到系统开关，请在系统设置中操作"))
        }
        if isOn(target) != enabled {
            guard AXUIElementPerformAction(target, kAXPressAction as CFString) == .success else {
                throw SystemActionError(.failed, CoreLocalization.text("macOS 拒绝切换"))
            }
        }
        Thread.sleep(forTimeInterval: 0.25)
        guard isOn(target) == enabled else {
            throw SystemActionError(.failed, CoreLocalization.text("系统开关未达到目标状态"))
        }
    }
}

/// Optional runtime-checked CoreBrightness bridge for Night Shift and True Tone.
/// Degrades gracefully to unavailable on unsupported hardware or macOS builds.
enum DisplayFeatureBridge {
    enum Feature: Sendable {
        case nightShift
        case trueTone

        var className: String {
            switch self {
            case .nightShift: "CBBlueLightClient"
            case .trueTone: "CBTrueToneClient"
            }
        }
    }

    private static func client(_ feature: Feature) -> NSObject? {
        _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        guard let cls = NSClassFromString(feature.className) else { return nil }
        return makeClient(cls)
    }

    static func makeClient(_ cls: AnyClass) -> NSObject? {
        let selector = NSSelectorFromString("new")
        guard let method = class_getClassMethod(cls, selector) else { return nil }
        typealias New = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
        let create = unsafeBitCast(method_getImplementation(method), to: New.self)
        return create(cls, selector)?.takeRetainedValue() as? NSObject
    }

    private static func boolProperty(_ object: NSObject, _ name: String) -> Bool? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }

    static func state(_ feature: Feature) -> SystemActionState {
        guard let object = client(feature), boolProperty(object, "supported") == true else {
            return SystemActionState(enabled: false, available: false, known: false)
        }
        if feature == .trueTone {
            return SystemActionState(
                enabled: boolProperty(object, "enabled") ?? false,
                available: boolProperty(object, "available") ?? false,
                known: true
            )
        }
        let selector = NSSelectorFromString("getBlueLightStatus:")
        guard object.responds(to: selector) else {
            return SystemActionState(enabled: false, available: false, known: false)
        }
        let bytes = UnsafeMutableRawPointer.allocate(byteCount: 128, alignment: 16)
        defer { bytes.deallocate() }
        bytes.initializeMemory(as: UInt8.self, repeating: 0, count: 128)
        typealias Reader = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
        let read = unsafeBitCast(object.method(for: selector), to: Reader.self)(object, selector, bytes)
        return SystemActionState(
            enabled: bytes.load(fromByteOffset: 1, as: UInt8.self) != 0,
            available: read && bytes.load(fromByteOffset: 32, as: UInt8.self) != 0,
            known: read
        )
    }

    static func set(_ feature: Feature, enabled: Bool) throws {
        guard state(feature).available, let object = client(feature) else {
            throw SystemActionError(.unavailable, CoreLocalization.text("当前显示器不支持此功能"))
        }
        let selector = NSSelectorFromString("setEnabled:")
        guard object.responds(to: selector) else {
            throw SystemActionError(.unavailable, CoreLocalization.text("系统版本不支持此操作"))
        }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Bool
        guard unsafeBitCast(object.method(for: selector), to: Setter.self)(object, selector, enabled) else {
            throw SystemActionError(.failed, CoreLocalization.text("显示器拒绝切换"))
        }
        Thread.sleep(forTimeInterval: 0.2)
        guard state(feature).enabled == enabled else {
            throw SystemActionError(.failed, CoreLocalization.text("显示器状态未改变"))
        }
    }
}

public struct RemovableVolume: Equatable, Sendable {
    public let url: URL
    public let name: String
    public let id: String
    public let isDiskImage: Bool

    public init(url: URL, name: String, id: String, isDiskImage: Bool = false) {
        self.url = url
        self.name = name
        self.id = id
        self.isDiskImage = isDiskImage
    }
}

enum RemovableVolumes {
    static func inventory() -> [RemovableVolume] {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeIsEjectableKey,
            .volumeIsRemovableKey,
            .volumeUUIDStringKey,
        ]
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys),
            options: [.skipHiddenVolumes]
        ) ?? []
        let daSession = DASessionCreate(kCFAllocatorDefault)
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.volumeIsEjectable == true || values.volumeIsRemovable == true else {
                return nil
            }
            var diskImage = false
            if let daSession,
               let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, daSession, url as CFURL),
               let desc = DADiskCopyDescription(disk) as? [String: Any] {
                let model = (desc[kDADiskDescriptionDeviceModelKey as String] as? String) ?? ""
                let proto = (desc[kDADiskDescriptionDeviceProtocolKey as String] as? String) ?? ""
                diskImage = model.caseInsensitiveCompare("Disk Image") == .orderedSame
                    || proto.caseInsensitiveCompare("Virtual Interface") == .orderedSame
            }
            return RemovableVolume(
                url: url,
                name: values.volumeName ?? url.lastPathComponent,
                id: values.volumeUUIDString ?? url.path,
                isDiskImage: diskImage
            )
        }
    }
}

/// Thread-safe IOKit power assertion manager for Keep Awake.
public final class KeepAwakeAssertionController: Sendable {
    public typealias Acquire = @Sendable (String) -> (IOReturn, IOPMAssertionID)
    public typealias Release = @Sendable (IOPMAssertionID) -> IOReturn

    private let state = OSAllocatedUnfairLock<IOPMAssertionID>(initialState: 0)
    private let acquire: Acquire
    private let release: Release

    public init(
        acquire: @escaping Acquire = KeepAwakeAssertionController.systemAcquire,
        release: @escaping Release = KeepAwakeAssertionController.systemRelease
    ) {
        self.acquire = acquire
        self.release = release
    }

    public var isActive: Bool {
        state.withLock { $0 != 0 }
    }

    public func setActive(_ enabled: Bool, reason: String = "Asky keep awake") throws {
        if enabled {
            if isActive { return }
            let (code, assertionID) = acquire(reason)
            guard code == kIOReturnSuccess, assertionID != 0 else {
                throw SystemActionError(.failed, CoreLocalization.text("无法保持唤醒"))
            }
            let duplicate = state.withLock { current -> IOPMAssertionID? in
                if current != 0 { return assertionID }
                current = assertionID
                return nil
            }
            if let duplicate {
                _ = release(duplicate)
            }
        } else {
            releaseIfActive()
        }
    }

    public func releaseIfActive() {
        let activeID = state.withLock { current -> IOPMAssertionID in
            let id = current
            current = 0
            return id
        }
        if activeID != 0 {
            _ = release(activeID)
        }
    }

    public static let systemAcquire: Acquire = { reason in
        var value: IOPMAssertionID = 0
        let code = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &value
        )
        return (code, value)
    }

    public static let systemRelease: Release = { assertionID in
        IOPMAssertionRelease(assertionID)
    }
}

/// Screen blackout and keyboard-lock cleaning helpers.
/// Keyboard cleaning shows a small clickable floating pill so mouse/trackpad can always unlock cleanly.
@MainActor
final class SystemCleaningController {
    private var keyboardTap: CFMachPort?
    private var keyboardSource: CFRunLoopSource?
    private var unlockWindow: NSWindow?
    private var screenWindows: [NSWindow] = []
    private var escapeTimer: Timer?
    private var escapeStart: Date?

    var onScreenStopped: (() -> Void)?
    var onKeyboardStopped: (() -> Void)?

    isolated deinit { stopAll() }

    var keyboardActive: Bool { keyboardTap != nil }
    var screenActive: Bool { !screenWindows.isEmpty }

    func setKeyboard(_ enabled: Bool) throws {
        if !enabled {
            stopKeyboard()
            return
        }
        if keyboardActive { return }
        guard AXIsProcessTrusted() else {
            throw SystemActionError(.permissionDenied, CoreLocalization.text("需要辅助功能权限"))
        }
        let mask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << 14)
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                if type == .tapDisabledByUserInput { return Unmanaged.passUnretained(event) }
                if type == .tapDisabledByTimeout {
                    let owner = Unmanaged<SystemCleaningController>.fromOpaque(context).takeUnretainedValue()
                    MainActor.assumeIsolated {
                        if let tap = owner.keyboardTap {
                            CGEvent.tapEnable(tap: tap, enable: true)
                        }
                    }
                    return Unmanaged.passUnretained(event)
                }
                return nil
            },
            userInfo: context
        ) else {
            throw SystemActionError(.permissionDenied, CoreLocalization.text("无法锁定键盘，请检查辅助功能权限"))
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            throw SystemActionError(.failed, CoreLocalization.text("无法锁定键盘，请检查辅助功能权限"))
        }
        keyboardTap = tap
        installKeyboardSource(source)
        CGEvent.tapEnable(tap: tap, enable: true)
        showKeyboardUnlockPill()
    }

    func installKeyboardSource(_ source: CFRunLoopSource) {
        keyboardSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    func stopKeyboard() {
        if let tap = keyboardTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = keyboardSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        keyboardSource = nil
        keyboardTap = nil
        unlockWindow?.orderOut(nil)
        unlockWindow = nil
    }

    func setScreen(_ enabled: Bool) {
        if !enabled {
            stopScreen()
            return
        }
        if screenActive { return }
        for screen in NSScreen.screens {
            let window = CleaningBlackoutWindow(
                contentRect: screen.frame,
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
            window.backgroundColor = .black
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            let content = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            let title = NSTextField(labelWithString: CoreLocalization.text("屏幕清洁"))
            title.font = .systemFont(ofSize: 22, weight: .medium)
            title.textColor = .white
            let hint = NSTextField(labelWithString: CoreLocalization.text("长按 Esc 退出"))
            hint.textColor = .lightGray
            let stack = NSStackView(views: [title, hint])
            stack.orientation = .vertical
            stack.spacing = 12
            content.addSubview(stack)
            stack.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            ])
            window.contentView = content
            window.makeKeyAndOrderFront(nil)
            screenWindows.append(window)
        }

        startEscapeTimer()
    }

    @discardableResult
    func startEscapeTimer() -> Timer {
        escapeTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if CGEventSource.keyState(.combinedSessionState, key: 53) {
                    if self.escapeStart == nil { self.escapeStart = Date() }
                    if Date().timeIntervalSince(self.escapeStart!) >= 1.2 {
                        self.stopScreen()
                        self.onScreenStopped?()
                    }
                } else {
                    self.escapeStart = nil
                }
            }
        }
        escapeTimer = timer
        return timer
    }

    func stopScreen() {
        escapeTimer?.invalidate()
        escapeTimer = nil
        escapeStart = nil
        screenWindows.forEach { $0.orderOut(nil) }
        screenWindows.removeAll()
    }

    func stopAll() {
        stopKeyboard()
        stopScreen()
    }

    private func showKeyboardUnlockPill() {
        unlockWindow?.orderOut(nil)
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let width: CGFloat = 260
        let height: CGFloat = 46
        let origin = NSPoint(
            x: screen.visibleFrame.midX - width / 2,
            y: screen.visibleFrame.maxY - height - 28
        )
        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: NSSize(width: width, height: height)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let container = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        container.material = .hudWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = height / 2
        container.layer?.masksToBounds = true

        let label = NSTextField(labelWithString: CoreLocalization.text("键盘已锁定"))
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor

        let button = NSButton(
            title: CoreLocalization.text("点击解锁"),
            target: self,
            action: #selector(handleUnlockButtonPressed)
        )
        button.bezelStyle = .rounded
        button.controlSize = .small

        let stack = NSStackView(views: [label, button])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])

        panel.contentView = container
        panel.orderFrontRegardless()
        unlockWindow = panel
    }

    @objc private func handleUnlockButtonPressed() {
        stopKeyboard()
        onKeyboardStopped?()
    }
}

private final class CleaningBlackoutWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) {}
    override func keyUp(with event: NSEvent) {}
    override func cancelOperation(_ sender: Any?) {}
}

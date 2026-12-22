import AppKit
import Contracts
import Foundation
import Intents

/// Running application descriptor used by app-management system actions so filtering rules are unit-testable.
public struct RunningAppCandidate: Equatable, Sendable {
    public let pid: pid_t
    public let bundleIdentifier: String?
    public let isRegular: Bool
    public let localizedName: String?
    public let bundleURL: URL?
    public let isHidden: Bool

    public init(
        pid: pid_t,
        bundleIdentifier: String?,
        isRegular: Bool,
        localizedName: String? = nil,
        bundleURL: URL? = nil,
        isHidden: Bool = false
    ) {
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.isRegular = isRegular
        self.localizedName = localizedName
        self.bundleURL = bundleURL
        self.isHidden = isHidden
    }
}

/// Injectable environment for `SystemActionsController` enabling thorough, side-effect-free unit testing.
public struct SystemActionsEnvironment: Sendable {
    public var runCommand: @Sendable (SystemCommandSpec) throws -> String
    public var boolPreference: @Sendable (String, String, Bool) -> Bool
    public var globalStringPreference: @Sendable (String) -> String?
    public var isLowPowerModeEnabled: @Sendable () -> Bool
    public var inputMuted: @Sendable () -> Bool?
    public var outputMuted: @Sendable () -> Bool?
    public var outputVolume: @Sendable () -> Int?
    public var bluetoothAccess: @Sendable (_ requestIfNeeded: Bool) async -> Bool
    public var probeBluetooth: @Sendable () -> SystemActionState
    public var setBluetoothConnected: @Sendable (Bool) async throws -> String?
    public var probeBluetoothPower: @Sendable () -> SystemActionState
    public var setBluetoothPower: @Sendable (Bool) throws -> Void
    public var probeDisplayFeature: @Sendable (SystemActionID) -> SystemActionState
    public var setDisplayFeature: @Sendable (SystemActionID, Bool) throws -> Void
    public var probeFocusState: @Sendable () -> SystemActionState
    public var setControlCenter: @Sendable (String, String, Bool, Bool) throws -> Void
    public var showDesktop: @MainActor @Sendable () -> Bool
    public var sendMediaKey: @MainActor @Sendable (MediaTransportCommand) -> Bool
    public var isAppInstalled: @Sendable (String) -> Bool
    public var isAppRunning: @Sendable (String) -> Bool
    public var listRemovableVolumes: @Sendable () -> [RemovableVolume]
    public var downloadsDirectory: @Sendable () -> URL?
    public var xcodeDerivedDataDirectory: @Sendable () -> URL
    public var trashItem: @Sendable (URL) throws -> Void
    public var runningApplications: @Sendable () -> [RunningAppCandidate]
    public var terminateApplication: @Sendable (pid_t) -> Bool
    public var hideApplication: @Sendable (pid_t) -> Bool
    public var unhideApplication: @Sendable (pid_t) -> Bool
    public var isApplicationTerminated: @Sendable (pid_t) -> Bool
    public var relaunchApplication: @Sendable (URL) async throws -> Void
    public var sleepDuration: @Sendable (Duration) async throws -> Void
    public var currentPID: @Sendable () -> pid_t
    public var currentBundleIdentifier: @Sendable () -> String?
    public var readPreviousInputVolume: @Sendable () -> Int
    public var savePreviousInputVolume: @Sendable (Int?) -> Void
    public var keepAwake: KeepAwakeAssertionController
    public var isCleanScreenActive: @MainActor @Sendable () -> Bool
    public var setCleanScreen: @MainActor @Sendable (Bool) -> Void
    public var isCleanKeyboardActive: @MainActor @Sendable () -> Bool
    public var setCleanKeyboard: @MainActor @Sendable (Bool) throws -> Void
    public var stopAllCleaning: @MainActor @Sendable () -> Void

    private static let previousInputVolumeKey = "asky.systemActions.previousInputVolume"

    public init(
        runCommand: @escaping @Sendable (SystemCommandSpec) throws -> String,
        boolPreference: @escaping @Sendable (String, String, Bool) -> Bool,
        globalStringPreference: @escaping @Sendable (String) -> String?,
        isLowPowerModeEnabled: @escaping @Sendable () -> Bool,
        inputMuted: @escaping @Sendable () -> Bool?,
        outputMuted: @escaping @Sendable () -> Bool? = { nil },
        outputVolume: @escaping @Sendable () -> Int? = { nil },
        bluetoothAccess: @escaping @Sendable (_ requestIfNeeded: Bool) async -> Bool,
        probeBluetooth: @escaping @Sendable () -> SystemActionState,
        setBluetoothConnected: @escaping @Sendable (Bool) async throws -> String?,
        probeBluetoothPower: @escaping @Sendable () -> SystemActionState = { SystemActionState(enabled: false, available: true, known: true) },
        setBluetoothPower: @escaping @Sendable (Bool) throws -> Void = { _ in },
        probeDisplayFeature: @escaping @Sendable (SystemActionID) -> SystemActionState,
        setDisplayFeature: @escaping @Sendable (SystemActionID, Bool) throws -> Void,
        probeFocusState: @escaping @Sendable () -> SystemActionState,
        setControlCenter: @escaping @Sendable (String, String, Bool, Bool) throws -> Void,
        showDesktop: @escaping @MainActor @Sendable () -> Bool = { true },
        sendMediaKey: @escaping @MainActor @Sendable (MediaTransportCommand) -> Bool = { _ in false },
        isAppInstalled: @escaping @Sendable (String) -> Bool,
        isAppRunning: @escaping @Sendable (String) -> Bool,
        listRemovableVolumes: @escaping @Sendable () -> [RemovableVolume],
        downloadsDirectory: @escaping @Sendable () -> URL?,
        xcodeDerivedDataDirectory: @escaping @Sendable () -> URL,
        trashItem: @escaping @Sendable (URL) throws -> Void,
        runningApplications: @escaping @Sendable () -> [RunningAppCandidate],
        terminateApplication: @escaping @Sendable (pid_t) -> Bool,
        hideApplication: @escaping @Sendable (pid_t) -> Bool = { _ in true },
        unhideApplication: @escaping @Sendable (pid_t) -> Bool = { _ in true },
        isApplicationTerminated: @escaping @Sendable (pid_t) -> Bool = { _ in true },
        relaunchApplication: @escaping @Sendable (URL) async throws -> Void = { _ in },
        sleepDuration: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        currentPID: @escaping @Sendable () -> pid_t,
        currentBundleIdentifier: @escaping @Sendable () -> String?,
        readPreviousInputVolume: @escaping @Sendable () -> Int,
        savePreviousInputVolume: @escaping @Sendable (Int?) -> Void,
        keepAwake: KeepAwakeAssertionController,
        isCleanScreenActive: @escaping @MainActor @Sendable () -> Bool,
        setCleanScreen: @escaping @MainActor @Sendable (Bool) -> Void,
        isCleanKeyboardActive: @escaping @MainActor @Sendable () -> Bool,
        setCleanKeyboard: @escaping @MainActor @Sendable (Bool) throws -> Void,
        stopAllCleaning: @escaping @MainActor @Sendable () -> Void
    ) {
        self.runCommand = runCommand
        self.boolPreference = boolPreference
        self.globalStringPreference = globalStringPreference
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.inputMuted = inputMuted
        self.outputMuted = outputMuted
        self.outputVolume = outputVolume
        self.bluetoothAccess = bluetoothAccess
        self.probeBluetooth = probeBluetooth
        self.setBluetoothConnected = setBluetoothConnected
        self.probeBluetoothPower = probeBluetoothPower
        self.setBluetoothPower = setBluetoothPower
        self.probeDisplayFeature = probeDisplayFeature
        self.setDisplayFeature = setDisplayFeature
        self.probeFocusState = probeFocusState
        self.setControlCenter = setControlCenter
        self.showDesktop = showDesktop
        self.sendMediaKey = sendMediaKey
        self.isAppInstalled = isAppInstalled
        self.isAppRunning = isAppRunning
        self.listRemovableVolumes = listRemovableVolumes
        self.downloadsDirectory = downloadsDirectory
        self.xcodeDerivedDataDirectory = xcodeDerivedDataDirectory
        self.trashItem = trashItem
        self.runningApplications = runningApplications
        self.terminateApplication = terminateApplication
        self.hideApplication = hideApplication
        self.unhideApplication = unhideApplication
        self.isApplicationTerminated = isApplicationTerminated
        self.relaunchApplication = relaunchApplication
        self.sleepDuration = sleepDuration
        self.currentPID = currentPID
        self.currentBundleIdentifier = currentBundleIdentifier
        self.readPreviousInputVolume = readPreviousInputVolume
        self.savePreviousInputVolume = savePreviousInputVolume
        self.keepAwake = keepAwake
        self.isCleanScreenActive = isCleanScreenActive
        self.setCleanScreen = setCleanScreen
        self.isCleanKeyboardActive = isCleanKeyboardActive
        self.setCleanKeyboard = setCleanKeyboard
        self.stopAllCleaning = stopAllCleaning
    }

    static func live(
        keepAwake: KeepAwakeAssertionController = KeepAwakeAssertionController(),
        cleaning: SystemCleaningController
    ) -> SystemActionsEnvironment {
        SystemActionsEnvironment(
            runCommand: { try SystemActionCommandRunner.run($0) },
            boolPreference: { SystemActionCommandRunner.boolPreference($0, $1, fallback: $2) },
            globalStringPreference: { SystemActionCommandRunner.globalStringPreference($0) },
            isLowPowerModeEnabled: { ProcessInfo.processInfo.isLowPowerModeEnabled },
            inputMuted: { SystemAudioProbe.inputMuted() },
            outputMuted: { SystemAudioProbe.outputMuted() },
            outputVolume: { SystemAudioProbe.outputVolume() },
            bluetoothAccess: { requestIfNeeded in
                if requestIfNeeded { return await BluetoothPermission.request() }
                return BluetoothPermission.state == .authorized
            },
            probeBluetooth: { BluetoothAudioControl.probe() },
            setBluetoothConnected: { try await BluetoothAudioControl.setConnected($0) },
            probeBluetoothPower: { BluetoothPowerControl.probe() },
            setBluetoothPower: { try BluetoothPowerControl.setPowered($0) },
            probeDisplayFeature: { id in
                switch id {
                case .nightShift: DisplayFeatureBridge.state(.nightShift)
                case .trueTone: DisplayFeatureBridge.state(.trueTone)
                default: SystemActionState(available: false, known: false)
                }
            },
            setDisplayFeature: { id, enabled in
                switch id {
                case .nightShift: try DisplayFeatureBridge.set(.nightShift, enabled: enabled)
                case .trueTone: try DisplayFeatureBridge.set(.trueTone, enabled: enabled)
                default: throw SystemActionError(.unavailable, CoreLocalization.text("无法执行此系统动作"))
                }
            },
            probeFocusState: {
                let focus = INFocusStatusCenter.default
                guard focus.authorizationStatus == .authorized else {
                    return SystemActionState(enabled: false, available: true, known: false)
                }
                return SystemActionState(enabled: focus.focusStatus.isFocused ?? false, available: true, known: true)
            },
            setControlCenter: { menu, checkbox, enabled, focus in
                try ControlCenterAutomation.set(menu: menu, checkbox: checkbox, enabled: enabled, focus: focus)
            },
            showDesktop: { DesktopRevealBridge.toggleShowDesktop() },
            sendMediaKey: { SystemMediaKeyPoster.post($0) },
            isAppInstalled: { bundleID in
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
            },
            isAppRunning: { bundleID in
                !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
            },
            listRemovableVolumes: { RemovableVolumes.inventory() },
            downloadsDirectory: { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first },
            xcodeDerivedDataDirectory: {
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Developer/Xcode/DerivedData")
            },
            trashItem: { url in
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            },
            runningApplications: {
                NSWorkspace.shared.runningApplications.map {
                    RunningAppCandidate(
                        pid: $0.processIdentifier,
                        bundleIdentifier: $0.bundleIdentifier,
                        isRegular: $0.activationPolicy == .regular,
                        localizedName: $0.localizedName,
                        bundleURL: $0.bundleURL,
                        isHidden: $0.isHidden
                    )
                }
            },
            terminateApplication: { pid in
                NSRunningApplication(processIdentifier: pid)?.terminate() ?? false
            },
            hideApplication: { pid in
                NSRunningApplication(processIdentifier: pid)?.hide() ?? false
            },
            unhideApplication: { pid in
                NSRunningApplication(processIdentifier: pid)?.unhide() ?? false
            },
            isApplicationTerminated: { pid in
                guard let app = NSRunningApplication(processIdentifier: pid) else { return true }
                return app.isTerminated
            },
            relaunchApplication: { url in
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            },
            sleepDuration: { try await Task.sleep(for: $0) },
            currentPID: { ProcessInfo.processInfo.processIdentifier },
            currentBundleIdentifier: { Bundle.main.bundleIdentifier },
            readPreviousInputVolume: {
                UserDefaults.standard.integer(forKey: Self.previousInputVolumeKey)
            },
            savePreviousInputVolume: { value in
                if let value {
                    UserDefaults.standard.set(value, forKey: Self.previousInputVolumeKey)
                } else {
                    UserDefaults.standard.removeObject(forKey: Self.previousInputVolumeKey)
                }
            },
            keepAwake: keepAwake,
            isCleanScreenActive: { cleaning.screenActive },
            setCleanScreen: { cleaning.setScreen($0) },
            isCleanKeyboardActive: { cleaning.keyboardActive },
            setCleanKeyboard: { try cleaning.setKeyboard($0) },
            stopAllCleaning: { cleaning.stopAll() }
        )
    }
}

/// On-demand native macOS system action controller. Zero background timers or persistent observers.
public final class SystemActionsController: Sendable {
    public let env: SystemActionsEnvironment

    public init(environment: SystemActionsEnvironment) {
        self.env = environment
    }

    public static func appsToTerminate(
        from candidates: [RunningAppCandidate],
        frontPID: pid_t?,
        selfPID: pid_t,
        selfBundleID: String?,
        includeFrontmost: Bool = false,
        excludedBundleIDs: Set<String> = []
    ) -> [RunningAppCandidate] {
        let loweredExcluded = Set(excludedBundleIDs.map { $0.lowercased() })
        return candidates.filter { app in
            guard app.isRegular else { return false }
            if app.pid == selfPID { return false }
            if !includeFrontmost, let frontPID, app.pid == frontPID { return false }
            if app.bundleIdentifier == "com.apple.finder" { return false }
            if let selfBundleID, !selfBundleID.isEmpty, app.bundleIdentifier == selfBundleID { return false }
            if app.bundleIdentifier == "app.kulahere.KulaHere" || app.bundleIdentifier == "app.asky.Asky" { return false }
            if let bid = app.bundleIdentifier?.lowercased(), loweredExcluded.contains(bid) { return false }
            return true
        }
    }

    /// Probes active media players (Apple Music / Spotify) on demand without launching closed apps.
    public func probeNowPlaying() async -> NowPlayingSnapshot? {
        let env = self.env
        return await Task.detached(priority: .userInitiated) { () -> NowPlayingSnapshot? in
            let players: [(bundleID: String, appName: String)] = [
                ("com.apple.Music", "Music"),
                ("com.spotify.client", "Spotify"),
            ]
            var pausedFallback: NowPlayingSnapshot?
            for player in players {
                guard env.isAppRunning(player.bundleID),
                      let output = try? env.runCommand(SystemCommandBuilder.mediaPlayerNowPlaying(appName: player.appName)),
                      let snapshot = SystemCommandBuilder.parseNowPlayingOutput(
                          output,
                          appName: player.appName,
                          bundleIdentifier: player.bundleID
                      ) else {
                    continue
                }
                if snapshot.isPlaying {
                    return snapshot
                }
                if pausedFallback == nil {
                    pausedFallback = snapshot
                }
            }
            return pausedFallback
        }.value
    }

    /// Reads current live state strictly on demand for the requested action IDs.
    public func probeStates(for ids: [SystemActionID]) async -> [SystemActionID: SystemActionState] {
        guard !ids.isEmpty else { return [:] }
        var results: [SystemActionID: SystemActionState] = [:]
        var backgroundIDs: [SystemActionID] = []

        for id in ids {
            let action = SystemActionCatalog.action(for: id)
            guard action.isToggle else {
                results[id] = SystemActionState(enabled: false, available: true, known: true)
                continue
            }
            switch id {
            case .cleanScreen:
                let active = await MainActor.run { env.isCleanScreenActive() }
                results[id] = SystemActionState(enabled: active, available: true, known: true)
            case .cleanKeyboard:
                let active = await MainActor.run { env.isCleanKeyboardActive() }
                results[id] = SystemActionState(enabled: active, available: true, known: true)
            case .keepAwake:
                results[id] = SystemActionState(enabled: env.keepAwake.isActive, available: true, known: true)
            case .bluetoothHeadphones:
                // Even pairedDevices() can trigger a privacy prompt while typing a search.
                // Read IOBluetooth state on MainActor so main-RunLoop connection callbacks are reflected.
                if await env.bluetoothAccess(false) {
                    results[id] = await MainActor.run { env.probeBluetooth() }
                } else {
                    results[id] = SystemActionState(known: false)
                }
            default:
                backgroundIDs.append(id)
            }
        }

        if !backgroundIDs.isEmpty {
            let env = self.env
            let probed = await Task.detached(priority: .userInitiated) { () -> [SystemActionID: SystemActionState] in
                var map: [SystemActionID: SystemActionState] = [:]
                for id in backgroundIDs {
                    map[id] = Self.probeSingleBackground(id, env: env)
                }
                return map
            }.value
            for (id, state) in probed {
                results[id] = state
            }
        }
        return results
    }

    private static func probeSingleBackground(_ id: SystemActionID, env: SystemActionsEnvironment) -> SystemActionState {
        switch id {
        case .darkMode:
            return SystemActionState(enabled: env.globalStringPreference("AppleInterfaceStyle") == "Dark")
        case .hideDesktopIcons:
            return SystemActionState(enabled: !env.boolPreference("com.apple.finder", "CreateDesktop", true))
        case .showHiddenFiles:
            return SystemActionState(enabled: env.boolPreference("com.apple.finder", "AppleShowAllFiles", false))
        case .hideDock:
            return SystemActionState(enabled: env.boolPreference("com.apple.dock", "autohide", false))
        case .hideDesktopWidgets:
            let hidden = env.boolPreference("com.apple.WindowManager", "StandardHideWidgets", false)
                && env.boolPreference("com.apple.WindowManager", "StageManagerHideWidgets", false)
            return SystemActionState(enabled: hidden)
        case .stageManager:
            return SystemActionState(enabled: env.boolPreference("com.apple.WindowManager", "GloballyEnabled", false))
        case .nightShift, .trueTone:
            return env.probeDisplayFeature(id)
        case .lowPowerMode:
            return SystemActionState(enabled: env.isLowPowerModeEnabled())
        case .highPowerMode:
            let output = (try? env.runCommand(SystemCommandBuilder.highPowerProbe())) ?? ""
            let parsed = SystemCommandBuilder.parseHighPowerModeOutput(output)
            return SystemActionState(enabled: parsed.enabled, available: parsed.supported, known: parsed.supported)
        case .muteMicrophone:
            let muted = env.inputMuted()
            return SystemActionState(enabled: muted ?? false, available: true, known: muted != nil)
        case .toggleMute:
            if let muted = env.outputMuted() {
                return SystemActionState(enabled: muted, available: true, known: true)
            }
            if let raw = try? env.runCommand(SystemCommandBuilder.readOutputVolumeSettings()),
               let parsed = SystemCommandBuilder.parseOutputVolumeSettings(raw) {
                return SystemActionState(enabled: parsed.muted || parsed.volume == 0, available: true, known: true)
            }
            return SystemActionState(enabled: false, available: true, known: false)
        case .toggleBluetooth:
            return env.probeBluetoothPower()
        case .bluetoothHeadphones:
            return env.probeBluetooth()
        case .musicPlayback:
            return probeMediaPlayer(bundleID: "com.apple.Music", appName: "Music", env: env)
        case .spotifyPlayback:
            return probeMediaPlayer(bundleID: "com.spotify.client", appName: "Spotify", env: env)
        case .focusMode:
            return env.probeFocusState()
        default:
            return SystemActionState(enabled: false, available: true, known: true)
        }
    }

    private static func probeMediaPlayer(bundleID: String, appName: String, env: SystemActionsEnvironment) -> SystemActionState {
        let installed = env.isAppInstalled(bundleID)
        guard installed else {
            return SystemActionState(enabled: false, available: false, known: true)
        }
        guard env.isAppRunning(bundleID) else {
            return SystemActionState(enabled: false, available: true, known: true)
        }
        let state = try? env.runCommand(SystemCommandBuilder.mediaPlayerState(appName: appName))
        return SystemActionState(
            enabled: state?.lowercased() == "playing",
            available: true,
            known: state != nil
        )
    }

    /// Executes a system action or toggles a system state and returns the updated state + localized feedback.
    public func execute(
        _ id: SystemActionID,
        currentState: SystemActionState? = nil,
        frontApplicationPID: pid_t? = nil,
        localizedTitle: String? = nil,
        options: SystemActionExecutionOptions = .init()
    ) async throws -> SystemActionExecutionResult {
        let env = self.env
        let action = SystemActionCatalog.action(for: id)
        let displayTitle = localizedTitle ?? CoreLocalization.text(action.titleKey)

        if id == .bluetoothHeadphones {
            guard await env.bluetoothAccess(true) else {
                throw SystemActionError(.permissionDenied, CoreLocalization.text("需要蓝牙权限"))
            }
        }

        // Determine desired target state for toggles (probe fresh if caller did not supply known state).
        let targetEnabled: Bool
        if action.isToggle {
            if let currentState, currentState.known {
                targetEnabled = !currentState.enabled
            } else {
                let fresh = await probeStates(for: [id])[id]
                targetEnabled = !(fresh?.enabled ?? false)
            }
        } else {
            targetEnabled = true
        }

        // Main-actor UI / app-session / event-tap controls.
        switch id {
        case .showDesktop:
            let ok = await MainActor.run { env.showDesktop() }
            guard ok else {
                throw SystemActionError(.unavailable, CoreLocalization.text("无法执行此系统动作"))
            }
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: CoreLocalization.format("已执行 %@", displayTitle)
            )

        case .cleanScreen:
            await MainActor.run { env.setCleanScreen(targetEnabled) }
            let state = SystemActionState(enabled: targetEnabled, available: true, known: true)
            let msg = targetEnabled
                ? CoreLocalization.format("已开启 %@", displayTitle)
                : CoreLocalization.format("已关闭 %@", displayTitle)
            return SystemActionExecutionResult(state: state, feedbackMessage: msg)

        case .cleanKeyboard:
            try await MainActor.run { try env.setCleanKeyboard(targetEnabled) }
            let state = SystemActionState(enabled: targetEnabled, available: true, known: true)
            let msg = targetEnabled
                ? CoreLocalization.format("已开启 %@", displayTitle)
                : CoreLocalization.format("已关闭 %@", displayTitle)
            return SystemActionExecutionResult(state: state, feedbackMessage: msg)

        case .hideOtherApps:
            let candidates = await MainActor.run { env.runningApplications() }
            let selfPID = env.currentPID()
            let selfBundle = env.currentBundleIdentifier()
            let toHide = candidates.filter { app in
                guard app.isRegular, !app.isHidden else { return false }
                if app.pid == selfPID { return false }
                if let frontApplicationPID, app.pid == frontApplicationPID { return false }
                if let selfBundle, !selfBundle.isEmpty, app.bundleIdentifier == selfBundle { return false }
                if app.bundleIdentifier == "app.kulahere.KulaHere" || app.bundleIdentifier == "app.asky.Asky" { return false }
                return true
            }
            var hiddenCount = 0
            await MainActor.run {
                for app in toHide where env.hideApplication(app.pid) {
                    hiddenCount += 1
                }
            }
            let message = hiddenCount == 0
                ? CoreLocalization.text("没有其他可隐藏的应用")
                : CoreLocalization.format("已隐藏 %d 个应用", hiddenCount)
            return SystemActionExecutionResult(state: SystemActionState(), feedbackMessage: message)

        case .unhideAllApps:
            let candidates = await MainActor.run { env.runningApplications() }
            let toUnhide = candidates.filter { $0.isRegular && $0.isHidden }
            var restoredCount = 0
            await MainActor.run {
                for app in toUnhide where env.unhideApplication(app.pid) {
                    restoredCount += 1
                }
            }
            let message = restoredCount == 0
                ? CoreLocalization.text("当前没有已隐藏的应用")
                : CoreLocalization.format("已恢复 %d 个隐藏应用", restoredCount)
            return SystemActionExecutionResult(state: SystemActionState(), feedbackMessage: message)

        case .restartFrontmostApp:
            let candidates = await MainActor.run { env.runningApplications() }
            let selfPID = env.currentPID()
            let selfBundle = env.currentBundleIdentifier()
            guard let frontPID = frontApplicationPID,
                  let target = candidates.first(where: { $0.pid == frontPID }),
                  target.isRegular,
                  target.pid != selfPID,
                  target.bundleIdentifier != "com.apple.finder",
                  target.bundleIdentifier != selfBundle,
                  target.bundleIdentifier != "app.kulahere.KulaHere",
                  target.bundleIdentifier != "app.asky.Asky",
                  let bundleURL = target.bundleURL else {
                throw SystemActionError(.unavailable, CoreLocalization.text("当前没有可重启的前台应用"))
            }
            let appName = target.localizedName ?? bundleURL.deletingPathExtension().lastPathComponent
            let requested = await MainActor.run { env.terminateApplication(target.pid) }
            guard requested else {
                throw SystemActionError(.failed, CoreLocalization.text("应用未完成退出，已取消重启"))
            }
            var terminated = false
            for _ in 0..<50 {
                if env.isApplicationTerminated(target.pid) {
                    terminated = true
                    break
                }
                try await env.sleepDuration(.milliseconds(100))
            }
            guard terminated else {
                throw SystemActionError(.timedOut, CoreLocalization.text("应用未完成退出，已取消重启"))
            }
            try await env.relaunchApplication(bundleURL)
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: CoreLocalization.format("已重启 %@", appName)
            )

        case .quitOtherApps, .quitAllApps:
            let includeFrontmost = (id == .quitAllApps)
            let candidates = await MainActor.run { env.runningApplications() }
            let toQuit = Self.appsToTerminate(
                from: candidates,
                frontPID: frontApplicationPID,
                selfPID: env.currentPID(),
                selfBundleID: env.currentBundleIdentifier(),
                includeFrontmost: includeFrontmost,
                excludedBundleIDs: options.excludedBundleIdentifiers
            )
            var terminatedCount = 0
            await MainActor.run {
                for app in toQuit {
                    if env.terminateApplication(app.pid) {
                        terminatedCount += 1
                    }
                }
            }
            let message = terminatedCount == 0
                ? CoreLocalization.text("没有其他可关闭的应用")
                : CoreLocalization.format("已关闭 %d 个应用", terminatedCount)
            return SystemActionExecutionResult(state: SystemActionState(), feedbackMessage: message)

        case .playPause, .nextTrack, .previousTrack:
            let mediaCommand: MediaTransportCommand = switch id {
            case .playPause: .playPause
            case .nextTrack: .nextTrack
            default: .previousTrack
            }
            let posted = await MainActor.run { env.sendMediaKey(mediaCommand) }
            if posted {
                return SystemActionExecutionResult(
                    state: SystemActionState(),
                    feedbackMessage: CoreLocalization.format("已执行 %@", displayTitle)
                )
            }
            return try await Task.detached(priority: .userInitiated) {
                let fallbackPlayers: [(bundleID: String, appName: String)] = [
                    ("com.apple.Music", "Music"),
                    ("com.spotify.client", "Spotify"),
                ]
                for player in fallbackPlayers where env.isAppRunning(player.bundleID) {
                    _ = try env.runCommand(SystemCommandBuilder.mediaPlayerTransport(
                        appName: player.appName,
                        command: mediaCommand
                    ))
                    return SystemActionExecutionResult(
                        state: SystemActionState(),
                        feedbackMessage: CoreLocalization.format("已执行 %@", displayTitle)
                    )
                }
                throw SystemActionError(.permissionDenied, CoreLocalization.text("需要辅助功能权限"))
            }.value

        default:
            break
        }

        return try await Task.detached(priority: .userInitiated) {
            try await Self.executeBackground(
                id,
                targetEnabled: targetEnabled,
                displayTitle: displayTitle,
                options: options,
                env: env
            )
        }.value
    }

    private static func readCurrentOutputVolume(env: SystemActionsEnvironment) -> (volume: Int, muted: Bool) {
        if let raw = try? env.runCommand(SystemCommandBuilder.readOutputVolumeSettings()),
           let parsed = SystemCommandBuilder.parseOutputVolumeSettings(raw) {
            return parsed
        }
        let vol = env.outputVolume() ?? 50
        let muted = env.outputMuted() ?? (vol == 0)
        return (vol, muted)
    }

    private static func executeBackground(
        _ id: SystemActionID,
        targetEnabled: Bool,
        displayTitle: String,
        options: SystemActionExecutionOptions,
        env: SystemActionsEnvironment
    ) async throws -> SystemActionExecutionResult {
        func toggleFeedback(_ enabled: Bool, detail: String? = nil) -> SystemActionExecutionResult {
            let message = enabled
                ? CoreLocalization.format("已开启 %@", displayTitle)
                : CoreLocalization.format("已关闭 %@", displayTitle)
            return SystemActionExecutionResult(
                state: SystemActionState(enabled: enabled, available: true, known: true, detail: detail),
                feedbackMessage: message
            )
        }

        switch id {
        case .keepAwake:
            try env.keepAwake.setActive(targetEnabled)
            return toggleFeedback(targetEnabled)

        case .darkMode:
            _ = try env.runCommand(SystemCommandBuilder.darkMode(enabled: targetEnabled))
            return toggleFeedback(targetEnabled)

        case .hideDesktopIcons:
            _ = try env.runCommand(SystemCommandBuilder.defaultsWriteBool(
                domain: "com.apple.finder",
                key: "CreateDesktop",
                value: !targetEnabled
            ))
            _ = try? env.runCommand(SystemCommandBuilder.killall("Finder"))
            return toggleFeedback(targetEnabled)

        case .showHiddenFiles:
            _ = try env.runCommand(SystemCommandBuilder.defaultsWriteBool(
                domain: "com.apple.finder",
                key: "AppleShowAllFiles",
                value: targetEnabled
            ))
            _ = try? env.runCommand(SystemCommandBuilder.killall("Finder"))
            return toggleFeedback(targetEnabled)

        case .hideDock:
            _ = try env.runCommand(SystemCommandBuilder.defaultsWriteBool(
                domain: "com.apple.dock",
                key: "autohide",
                value: targetEnabled
            ))
            _ = try env.runCommand(SystemCommandBuilder.killall("Dock"))
            return toggleFeedback(targetEnabled)

        case .hideDesktopWidgets:
            _ = try env.runCommand(SystemCommandBuilder.defaultsWriteBool(
                domain: "com.apple.WindowManager",
                key: "StandardHideWidgets",
                value: targetEnabled
            ))
            _ = try env.runCommand(SystemCommandBuilder.defaultsWriteBool(
                domain: "com.apple.WindowManager",
                key: "StageManagerHideWidgets",
                value: targetEnabled
            ))
            _ = try env.runCommand(SystemCommandBuilder.killall("Dock"))
            return toggleFeedback(targetEnabled)

        case .stageManager:
            _ = try env.runCommand(SystemCommandBuilder.defaultsWriteBool(
                domain: "com.apple.WindowManager",
                key: "GloballyEnabled",
                value: targetEnabled
            ))
            _ = try env.runCommand(SystemCommandBuilder.killall("Dock"))
            return toggleFeedback(targetEnabled)

        case .nightShift, .trueTone:
            try env.setDisplayFeature(id, targetEnabled)
            return toggleFeedback(targetEnabled)

        case .toggleMute:
            _ = try env.runCommand(SystemCommandBuilder.setOutputMuted(targetEnabled))
            return toggleFeedback(targetEnabled)

        case .volumeUp:
            let current = readCurrentOutputVolume(env: env)
            let base = current.muted ? 0 : current.volume
            let next = min(base + options.volumeStep, 100)
            _ = try env.runCommand(SystemCommandBuilder.setOutputVolume(next))
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: CoreLocalization.format("音量已设为 %d%%", next)
            )

        case .volumeDown:
            let current = readCurrentOutputVolume(env: env)
            let base = current.muted ? 0 : current.volume
            let next = max(base - options.volumeStep, 0)
            _ = try env.runCommand(SystemCommandBuilder.setOutputVolume(next))
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: CoreLocalization.format("音量已设为 %d%%", next)
            )

        case .setVolume, .setVolume0, .setVolume25, .setVolume50, .setVolume75, .setVolume100:
            let rawTarget: Int? = switch id {
            case .setVolume: options.volumePercent
            case .setVolume0: 0
            case .setVolume25: 25
            case .setVolume50: 50
            case .setVolume75: 75
            case .setVolume100: 100
            default: nil
            }
            guard let rawTarget, (0...100).contains(rawTarget) else {
                throw SystemActionError(.unavailable, CoreLocalization.text("请输入 0～100 的音量数值"))
            }
            _ = try env.runCommand(SystemCommandBuilder.setOutputVolume(rawTarget))
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: CoreLocalization.format("音量已设为 %d%%", rawTarget)
            )

        case .muteMicrophone:
            if targetEnabled {
                if let raw = try? env.runCommand(SystemCommandBuilder.readInputVolume()),
                   let current = Int(raw), current > 0 {
                    env.savePreviousInputVolume(current)
                }
                _ = try env.runCommand(SystemCommandBuilder.setInputVolume(0))
            } else {
                let saved = env.readPreviousInputVolume()
                let restore = saved > 0 ? saved : 50
                _ = try env.runCommand(SystemCommandBuilder.setInputVolume(restore))
                env.savePreviousInputVolume(nil)
            }
            return toggleFeedback(targetEnabled)

        case .toggleBluetooth:
            try env.setBluetoothPower(targetEnabled)
            return toggleFeedback(targetEnabled)

        case .bluetoothHeadphones:
            let name = try await env.setBluetoothConnected(targetEnabled)
            return toggleFeedback(targetEnabled, detail: name)

        case .focusMode:
            try env.setControlCenter(
                "com.apple.menuextra.focusmode",
                "focus-mode-activity-com.apple.donotdisturb.mode.default",
                targetEnabled,
                true
            )
            return toggleFeedback(targetEnabled)

        case .lowPowerMode:
            try env.setControlCenter(
                "com.apple.menuextra.battery",
                "energy-mode-low",
                targetEnabled,
                false
            )
            return toggleFeedback(targetEnabled)

        case .highPowerMode:
            let probe = probeSingleBackground(.highPowerMode, env: env)
            guard probe.available else {
                throw SystemActionError(.unavailable, CoreLocalization.text("系统版本不支持此操作"))
            }
            try env.setControlCenter(
                "com.apple.menuextra.battery",
                "energy-mode-high",
                targetEnabled,
                false
            )
            return toggleFeedback(targetEnabled)

        case .musicPlayback:
            guard env.isAppInstalled("com.apple.Music") else {
                throw SystemActionError(.unavailable, CoreLocalization.format("未安装 %@", "Music"))
            }
            _ = try env.runCommand(SystemCommandBuilder.mediaPlayerSetPlaying(appName: "Music", playing: targetEnabled))
            return toggleFeedback(targetEnabled)

        case .spotifyPlayback:
            guard env.isAppInstalled("com.spotify.client") else {
                throw SystemActionError(.unavailable, CoreLocalization.format("未安装 %@", "Spotify"))
            }
            _ = try env.runCommand(SystemCommandBuilder.mediaPlayerSetPlaying(appName: "Spotify", playing: targetEnabled))
            return toggleFeedback(targetEnabled)

        case .screenSaver:
            _ = try env.runCommand(SystemCommandBuilder.screenSaver())
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: CoreLocalization.format("已执行 %@", displayTitle)
            )

        case .displaySleep:
            _ = try env.runCommand(SystemCommandBuilder.displaySleep())
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: CoreLocalization.format("已执行 %@", displayTitle)
            )

        case .lockScreen:
            _ = try env.runCommand(SystemCommandBuilder.lockScreen())
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: CoreLocalization.format("已执行 %@", displayTitle)
            )

        case .sleep:
            _ = try env.runCommand(SystemCommandBuilder.systemSleep())
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: CoreLocalization.format("已执行 %@", displayTitle)
            )

        case .restart:
            _ = try env.runCommand(SystemCommandBuilder.systemRestart())
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: CoreLocalization.format("已执行 %@", displayTitle)
            )

        case .shutDown:
            _ = try env.runCommand(SystemCommandBuilder.systemShutDown())
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: CoreLocalization.format("已执行 %@", displayTitle)
            )

        case .logOut:
            _ = try env.runCommand(SystemCommandBuilder.systemLogOut())
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: CoreLocalization.format("已执行 %@", displayTitle)
            )

        case .openTrash:
            _ = try env.runCommand(SystemCommandBuilder.openTrash())
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: CoreLocalization.format("已执行 %@", displayTitle)
            )

        case .dismissNotifications:
            let outcome = try env.runCommand(SystemCommandBuilder.dismissNotifications())
            let message = outcome == "none"
                ? CoreLocalization.text("当前没有可清除的通知")
                : CoreLocalization.format("已执行 %@", displayTitle)
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: message
            )

        case .emptyTrash:
            let outcome = try env.runCommand(SystemCommandBuilder.emptyTrash())
            let message = outcome == "empty"
                ? CoreLocalization.text("废纸篓已为空")
                : CoreLocalization.format("已执行 %@", displayTitle)
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: message
            )

        case .clearDownloads:
            guard let dir = env.downloadsDirectory() else {
                throw SystemActionError(.unavailable, CoreLocalization.text("无法执行此系统动作"))
            }
            let trashed = try trashDirectoryContents(at: dir, trashItem: env.trashItem)
            let message = trashed == 0
                ? CoreLocalization.text("目录已为空")
                : CoreLocalization.format("已将 %d 项移入废纸篓", trashed)
            return SystemActionExecutionResult(state: SystemActionState(), feedbackMessage: message)

        case .cleanXcodeCache:
            let dir = env.xcodeDerivedDataDirectory()
            let trashed = try trashDirectoryContents(at: dir, trashItem: env.trashItem)
            let message = trashed == 0
                ? CoreLocalization.text("目录已为空")
                : CoreLocalization.format("已将 %d 项移入废纸篓", trashed)
            return SystemActionExecutionResult(state: SystemActionState(), feedbackMessage: message)

        case .ejectDisks:
            let allVolumes = env.listRemovableVolumes()
            let volumes = options.ejectScope == .diskImagesOnly
                ? allVolumes.filter(\.isDiskImage)
                : allVolumes
            guard !volumes.isEmpty else {
                let message = options.ejectScope == .diskImagesOnly
                    ? CoreLocalization.text("当前没有已挂载的磁盘映像")
                    : CoreLocalization.text("当前没有可推出的外置磁盘")
                throw SystemActionError(.unavailable, message)
            }
            for volume in volumes {
                _ = try env.runCommand(SystemCommandBuilder.ejectDisk(path: volume.url.path))
            }
            let feedback = options.ejectScope == .diskImagesOnly
                ? CoreLocalization.format("已推出 %d 个磁盘映像", volumes.count)
                : CoreLocalization.format("已推出 %d 个外置磁盘", volumes.count)
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: feedback
            )

        case .showDesktop, .cleanScreen, .cleanKeyboard, .hideOtherApps, .unhideAllApps,
             .restartFrontmostApp, .quitOtherApps, .quitAllApps, .playPause, .nextTrack, .previousTrack:
            throw SystemActionError(.failed, CoreLocalization.text("无法执行此系统动作"))
        }
    }

    private static func trashDirectoryContents(at directory: URL, trashItem: (URL) throws -> Void) throws -> Int {
        guard FileManager.default.fileExists(atPath: directory.path) else { return 0 }
        let items = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for item in items {
            try trashItem(item)
        }
        return items.count
    }

    /// Releases any active Keep Awake assertion and stops screen/keyboard cleaning.
    public func shutdown() async {
        env.keepAwake.releaseIfActive()
        await MainActor.run {
            env.stopAllCleaning()
        }
    }
}

@MainActor
private enum SystemActionsSharedRuntime {
    static let cleaning = SystemCleaningController()
    static let controller = SystemActionsController(environment: .live(cleaning: cleaning))
}

extension ToolService {
    @MainActor
    public static func probeSystemActionStates(for ids: [SystemActionID]) async -> [SystemActionID: SystemActionState] {
        await SystemActionsSharedRuntime.controller.probeStates(for: ids)
    }

    @MainActor
    public static func probeNowPlaying() async -> NowPlayingSnapshot? {
        await SystemActionsSharedRuntime.controller.probeNowPlaying()
    }

    @MainActor
    public static func currentSystemOutputVolume() -> Int {
        SystemAudioProbe.outputVolume() ?? 50
    }

    @MainActor
    public static func executeSystemAction(
        _ id: SystemActionID,
        currentState: SystemActionState? = nil,
        frontApplicationPID: pid_t? = nil,
        localizedTitle: String? = nil,
        options: SystemActionExecutionOptions = .init()
    ) async throws -> SystemActionExecutionResult {
        try await SystemActionsSharedRuntime.controller.execute(
            id,
            currentState: currentState,
            frontApplicationPID: frontApplicationPID,
            localizedTitle: localizedTitle,
            options: options
        )
    }

    @MainActor
    public static func observeBluetoothAudioChanges(_ onChange: @escaping @MainActor () -> Void) -> BluetoothAudioObserver {
        let observer = BluetoothAudioObserver(onChange: onChange)
        observer.start()
        return observer
    }

    @MainActor
    public static func shutdownSystemActions() async {
        await SystemActionsSharedRuntime.controller.shutdown()
    }
}

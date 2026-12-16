import AppKit
import Contracts
import Foundation
import Intents

/// Running application descriptor used by `quitOtherApps` filtering so protection rules are unit-testable.
public struct RunningAppCandidate: Equatable, Sendable {
    public let pid: pid_t
    public let bundleIdentifier: String?
    public let isRegular: Bool

    public init(pid: pid_t, bundleIdentifier: String?, isRegular: Bool) {
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.isRegular = isRegular
    }
}

/// Injectable environment for `SystemActionsController` enabling thorough, side-effect-free unit testing.
public struct SystemActionsEnvironment: Sendable {
    public var runCommand: @Sendable (SystemCommandSpec) throws -> String
    public var boolPreference: @Sendable (String, String, Bool) -> Bool
    public var globalStringPreference: @Sendable (String) -> String?
    public var isLowPowerModeEnabled: @Sendable () -> Bool
    public var inputMuted: @Sendable () -> Bool?
    public var bluetoothAccess: @Sendable (_ requestIfNeeded: Bool) async -> Bool
    public var probeBluetooth: @Sendable () -> SystemActionState
    public var setBluetoothConnected: @Sendable (Bool) async throws -> String?
    public var probeDisplayFeature: @Sendable (SystemActionID) -> SystemActionState
    public var setDisplayFeature: @Sendable (SystemActionID, Bool) throws -> Void
    public var probeFocusState: @Sendable () -> SystemActionState
    public var setControlCenter: @Sendable (String, String, Bool, Bool) throws -> Void
    public var isAppInstalled: @Sendable (String) -> Bool
    public var isAppRunning: @Sendable (String) -> Bool
    public var listRemovableVolumes: @Sendable () -> [RemovableVolume]
    public var downloadsDirectory: @Sendable () -> URL?
    public var xcodeDerivedDataDirectory: @Sendable () -> URL
    public var trashItem: @Sendable (URL) throws -> Void
    public var runningApplications: @Sendable () -> [RunningAppCandidate]
    public var terminateApplication: @Sendable (pid_t) -> Bool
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
            bluetoothAccess: { requestIfNeeded in
                if requestIfNeeded { return await BluetoothPermission.request() }
                return BluetoothPermission.state == .authorized
            },
            probeBluetooth: { BluetoothAudioControl.probe() },
            setBluetoothConnected: { try await BluetoothAudioControl.setConnected($0) },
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
                        isRegular: $0.activationPolicy == .regular
                    )
                }
            },
            terminateApplication: { pid in
                NSRunningApplication(processIdentifier: pid)?.terminate() ?? false
            },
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
        selfBundleID: String?
    ) -> [RunningAppCandidate] {
        candidates.filter { app in
            guard app.isRegular else { return false }
            if app.pid == selfPID { return false }
            if let frontPID, app.pid == frontPID { return false }
            if app.bundleIdentifier == "com.apple.finder" { return false }
            if let selfBundleID, !selfBundleID.isEmpty, app.bundleIdentifier == selfBundleID { return false }
            if app.bundleIdentifier == "app.kulahere.KulaHere" { return false }
            return true
        }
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
                if await env.bluetoothAccess(false) {
                    backgroundIDs.append(id)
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
        localizedTitle: String? = nil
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

        // Main-actor UI / event-tap controls.
        switch id {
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

        case .quitOtherApps:
            let candidates = await MainActor.run { env.runningApplications() }
            let toQuit = Self.appsToTerminate(
                from: candidates,
                frontPID: frontApplicationPID,
                selfPID: env.currentPID(),
                selfBundleID: env.currentBundleIdentifier()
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

        default:
            break
        }

        return try await Task.detached(priority: .userInitiated) {
            try await Self.executeBackground(
                id,
                targetEnabled: targetEnabled,
                displayTitle: displayTitle,
                env: env
            )
        }.value
    }

    private static func executeBackground(
        _ id: SystemActionID,
        targetEnabled: Bool,
        displayTitle: String,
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
            let volumes = env.listRemovableVolumes()
            guard !volumes.isEmpty else {
                throw SystemActionError(.unavailable, CoreLocalization.text("当前没有可推出的外置磁盘"))
            }
            for volume in volumes {
                _ = try env.runCommand(SystemCommandBuilder.ejectDisk(path: volume.url.path))
            }
            return SystemActionExecutionResult(
                state: SystemActionState(),
                feedbackMessage: CoreLocalization.format("已推出 %d 个外置磁盘", volumes.count)
            )

        case .cleanScreen, .cleanKeyboard, .quitOtherApps:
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
    public static func executeSystemAction(
        _ id: SystemActionID,
        currentState: SystemActionState? = nil,
        frontApplicationPID: pid_t? = nil,
        localizedTitle: String? = nil
    ) async throws -> SystemActionExecutionResult {
        try await SystemActionsSharedRuntime.controller.execute(
            id,
            currentState: currentState,
            frontApplicationPID: frontApplicationPID,
            localizedTitle: localizedTitle
        )
    }

    @MainActor
    public static func shutdownSystemActions() async {
        await SystemActionsSharedRuntime.controller.shutdown()
    }
}

import Contracts
import CoreBluetooth
import Foundation
import IOKit.pwr_mgt
import os
import Testing
@testable import ToolService

struct SystemActionsTests {

    // MARK: - Helpers

    private static func makeMockEnvironment(
        runCommand: @escaping @Sendable (SystemCommandSpec) throws -> String = { _ in "" },
        boolPreference: @escaping @Sendable (String, String, Bool) -> Bool = { _, _, fallback in fallback },
        globalStringPreference: @escaping @Sendable (String) -> String? = { _ in nil },
        isLowPowerModeEnabled: @escaping @Sendable () -> Bool = { false },
        inputMuted: @escaping @Sendable () -> Bool? = { false },
        bluetoothAccess: @escaping @Sendable (Bool) async -> Bool = { _ in true },
        probeBluetooth: @escaping @Sendable () -> SystemActionState = { SystemActionState(enabled: false, available: false, known: true) },
        setBluetoothConnected: @escaping @Sendable (Bool) async throws -> String? = { _ in
            throw SystemActionError(.unavailable, "No paired Bluetooth headphones")
        },
        probeDisplayFeature: @escaping @Sendable (SystemActionID) -> SystemActionState = { _ in
            SystemActionState(enabled: false, available: false, known: false)
        },
        setDisplayFeature: @escaping @Sendable (SystemActionID, Bool) throws -> Void = { _, _ in
            throw SystemActionError(.unavailable, "Unsupported display")
        },
        probeFocusState: @escaping @Sendable () -> SystemActionState = { SystemActionState(enabled: false, available: true, known: false) },
        setControlCenter: @escaping @Sendable (String, String, Bool, Bool) throws -> Void = { _, _, _, _ in
            throw SystemActionError(.permissionDenied, "Accessibility permission required")
        },
        isAppInstalled: @escaping @Sendable (String) -> Bool = { _ in false },
        isAppRunning: @escaping @Sendable (String) -> Bool = { _ in false },
        listRemovableVolumes: @escaping @Sendable () -> [RemovableVolume] = { [] },
        downloadsDirectory: @escaping @Sendable () -> URL? = { nil },
        xcodeDerivedDataDirectory: @escaping @Sendable () -> URL = { FileManager.default.temporaryDirectory.appendingPathComponent("nonexistent-\(UUID())") },
        trashItem: @escaping @Sendable (URL) throws -> Void = { _ in },
        runningApplications: @escaping @Sendable () -> [RunningAppCandidate] = { [] },
        terminateApplication: @escaping @Sendable (pid_t) -> Bool = { _ in true },
        currentPID: @escaping @Sendable () -> pid_t = { 1000 },
        currentBundleIdentifier: @escaping @Sendable () -> String? = { "app.kulahere.KulaHere" },
        readPreviousInputVolume: @escaping @Sendable () -> Int = { 0 },
        savePreviousInputVolume: @escaping @Sendable (Int?) -> Void = { _ in },
        keepAwake: KeepAwakeAssertionController = KeepAwakeAssertionController(
            acquire: { _ in (kIOReturnSuccess, 42) },
            release: { _ in kIOReturnSuccess }
        ),
        stopAllCleaning: @escaping @MainActor @Sendable () -> Void = {}
    ) -> SystemActionsEnvironment {
        SystemActionsEnvironment(
            runCommand: runCommand,
            boolPreference: boolPreference,
            globalStringPreference: globalStringPreference,
            isLowPowerModeEnabled: isLowPowerModeEnabled,
            inputMuted: inputMuted,
            bluetoothAccess: bluetoothAccess,
            probeBluetooth: probeBluetooth,
            setBluetoothConnected: setBluetoothConnected,
            probeDisplayFeature: probeDisplayFeature,
            setDisplayFeature: setDisplayFeature,
            probeFocusState: probeFocusState,
            setControlCenter: setControlCenter,
            isAppInstalled: isAppInstalled,
            isAppRunning: isAppRunning,
            listRemovableVolumes: listRemovableVolumes,
            downloadsDirectory: downloadsDirectory,
            xcodeDerivedDataDirectory: xcodeDerivedDataDirectory,
            trashItem: trashItem,
            runningApplications: runningApplications,
            terminateApplication: terminateApplication,
            currentPID: currentPID,
            currentBundleIdentifier: currentBundleIdentifier,
            readPreviousInputVolume: readPreviousInputVolume,
            savePreviousInputVolume: savePreviousInputVolume,
            keepAwake: keepAwake,
            isCleanScreenActive: { false },
            setCleanScreen: { _ in },
            isCleanKeyboardActive: { false },
            setCleanKeyboard: { _ in },
            stopAllCleaning: stopAllCleaning
        )
    }

    // MARK: - Catalog & Policy

    @Test func catalogCoversAllActionsInGroupOrderAndExcludesOutOfScopeControls() {
        #expect(SystemActionCatalog.all.count == SystemActionID.allCases.count)
        #expect(SystemActionCatalog.all.count == 50)
        let groupedIDs = SystemActionCatalog.grouped().flatMap { $0.actions.map(\.id) }
        #expect(groupedIDs == SystemActionID.allCases)

        let rawIDs = Set(SystemActionCatalog.all.map(\.id.rawValue))
        for excluded in ["feishuAily", "feishu-aily", "clipboard", "frontApp", "hideWindow", "resolution"] {
            #expect(!rawIDs.contains(excluded))
        }

        for action in SystemActionCatalog.all {
            #expect(!action.titleKey.isEmpty)
            #expect(!action.englishTitle.isEmpty)
            #expect(!action.detailKey.isEmpty)
            #expect(!action.sfSymbol.isEmpty)
            #expect(!action.titleKey.hasSuffix("。"))
            #expect(!action.detailKey.hasSuffix("。"))
        }
    }

    @Test func highRiskActionsRequireExplicitConfirmationAndDestructiveMetadata() {
        let expectedConfirmed: Set<SystemActionID> = [
            .restart,
            .shutDown,
            .logOut,
        ]
        let actualConfirmed = Set(SystemActionCatalog.all.filter(\.needsConfirmation).map(\.id))
        #expect(actualConfirmed == expectedConfirmed)

        for id in expectedConfirmed {
            let action = SystemActionCatalog.action(for: id)
            #expect(action.kind == .action)
            #expect(action.supportsConfirmationToggle)
            #expect(action.isDestructiveConfirmation)
            #expect(action.confirmTitleKey?.isEmpty == false)
            #expect(action.confirmMessageKey?.isEmpty == false)
            #expect(action.confirmActionKey?.isEmpty == false)
        }

        let expectedOptInConfirmable: Set<SystemActionID> = [
            .sleep,
            .restartFrontmostApp,
            .ejectDisks,
            .quitOtherApps,
            .quitAllApps,
            .emptyTrash,
            .clearDownloads,
            .cleanXcodeCache,
        ]
        let actualOptInConfirmable = Set(
            SystemActionCatalog.all
                .filter { !$0.needsConfirmation && $0.supportsConfirmationToggle }
                .map(\.id)
        )
        #expect(actualOptInConfirmable == expectedOptInConfirmable)

        for id in expectedOptInConfirmable {
            let action = SystemActionCatalog.action(for: id)
            #expect(action.kind == .action)
            #expect(action.confirmTitleKey?.isEmpty == false)
            #expect(action.confirmMessageKey?.isEmpty == false)
            #expect(action.confirmActionKey?.isEmpty == false)
        }
    }

    // MARK: - Search Matching (Chinese, English, Pinyin, Custom Aliases, Disabling)

    @Test func matcherFindsActionsByChineseEnglishPinyinAndAliases() {
        var actions = SystemActionCatalog.all
        for index in actions.indices {
            switch actions[index].id {
            case .lockScreen: actions[index].defaultSearchAliases = ["锁屏", "sp", "lock"]
            case .muteMicrophone: actions[index].defaultSearchAliases = ["静音麦克风", "mic"]
            default: break
            }
        }
        let matcher = SystemActionMatcher(actions: actions)

        // Examples explicitly called out in Issue #56
        #expect(matcher.match(query: "锁屏").first?.action.id == .lockScreen)
        #expect(matcher.match(query: "lock").contains(where: { $0.action.id == .lockScreen }))
        #expect(matcher.match(query: "sp").first?.action.id == .lockScreen)
        #expect(matcher.match(query: "深色模式").first?.action.id == .darkMode)
        #expect(matcher.match(query: "dark").first?.action.id == .darkMode)
        #expect(matcher.match(query: "ssms").contains(where: { $0.action.id == .darkMode }))
        #expect(matcher.match(query: "隐藏文件").first?.action.id == .showHiddenFiles)
        #expect(matcher.match(query: "hidden").contains(where: { $0.action.id == .showHiddenFiles }))
        #expect(matcher.match(query: "保持唤醒").first?.action.id == .keepAwake)
        #expect(matcher.match(query: "awake").first?.action.id == .keepAwake)
        #expect(matcher.match(query: "bchx").contains(where: { $0.action.id == .keepAwake }))
        #expect(matcher.match(query: "清空废纸篓").first?.action.id == .emptyTrash)
        #expect(matcher.match(query: "trash").first?.action.id == .emptyTrash)
        #expect(matcher.match(query: "静音麦克风").first?.action.id == .muteMicrophone)
        #expect(matcher.match(query: "mic").first?.action.id == .muteMicrophone)
    }

    @Test func matcherRespectsDisabledActionsAndPrioritizesCustomAliases() {
        let matcher = SystemActionMatcher()

        let disabled = matcher.match(query: "dark", disabledIDs: [.darkMode])
        #expect(!disabled.contains(where: { $0.action.id == .darkMode }))

        let custom = matcher.match(query: "zz", customAliases: [.keepAwake: "zz"])
        #expect(custom.first?.action.id == .keepAwake)
        #expect(custom.first?.isExactAlias == true)
    }

    // MARK: - Command Argument Construction & Parsing

    @Test func commandBuilderProducesExactShellFreeArguments() {
        let writeDesktop = SystemCommandBuilder.defaultsWriteBool(
            domain: "com.apple.finder",
            key: "CreateDesktop",
            value: false
        )
        #expect(writeDesktop.executablePath == "/usr/bin/defaults")
        #expect(writeDesktop.arguments == ["write", "com.apple.finder", "CreateDesktop", "-bool", "false"])

        let sleep = SystemCommandBuilder.displaySleep()
        #expect(sleep.executablePath == "/usr/bin/pmset")
        #expect(sleep.arguments == ["displaysleepnow"])

        let saver = SystemCommandBuilder.screenSaver()
        #expect(saver.executablePath == "/usr/bin/open")
        #expect(saver.arguments == ["-a", "ScreenSaverEngine"])

        let eject = SystemCommandBuilder.ejectDisk(path: "/Volumes/My USB Drive")
        #expect(eject.executablePath == "/usr/sbin/diskutil")
        #expect(eject.arguments == ["eject", "/Volumes/My USB Drive"])

        let dark = SystemCommandBuilder.darkMode(enabled: true)
        #expect(dark.executablePath == "/usr/bin/osascript")
        #expect(dark.arguments.count == 2)
        #expect(dark.arguments[0] == "-e")
        #expect(dark.arguments[1].contains("set dark mode to true"))

        // Volume clamping prevents out-of-range input values
        #expect(SystemCommandBuilder.setInputVolume(-10).arguments[1] == "set volume input volume 0")
        #expect(SystemCommandBuilder.setInputVolume(150).arguments[1] == "set volume input volume 100")
    }

    @Test func highPowerModeParserHandlesLegacyAndModernPmsetOutput() {
        let modernOn = "Battery Power:\n powermode 2\n"
        #expect(SystemCommandBuilder.parseHighPowerModeOutput(modernOn) == (true, true))

        let modernNormal = "AC Power:\n powermode 0\n"
        #expect(SystemCommandBuilder.parseHighPowerModeOutput(modernNormal) == (true, false))

        let legacyOn = "AC Power:\n highpowermode 1\n"
        #expect(SystemCommandBuilder.parseHighPowerModeOutput(legacyOn) == (true, true))

        let unsupported = "Battery Power:\n displaysleep 10\n sleep 1\n"
        #expect(SystemCommandBuilder.parseHighPowerModeOutput(unsupported) == (false, false))
    }

    // MARK: - IOPMAssertion Lifecycle

    @Test func keepAwakeAssertionCreatesAndReleasesRealAndMockedAssertions() throws {
        // Real macOS IOKit power assertion create + release
        let live = KeepAwakeAssertionController()
        #expect(!live.isActive)
        try live.setActive(true, reason: "Asky unit test keep awake")
        #expect(live.isActive)
        live.releaseIfActive()
        #expect(!live.isActive)

        // Mocked failure must throw cleanly and stay inactive
        let failing = KeepAwakeAssertionController(
            acquire: { _ in (kIOReturnNotPermitted, 0) },
            release: { _ in kIOReturnSuccess }
        )
        #expect(throws: SystemActionError.self) {
            try failing.setActive(true)
        }
        #expect(!failing.isActive)
    }

    // MARK: - Graceful Degradation on Unavailable Hardware / Permissions / Apps

    @Test func unavailableHardwareAndMissingPermissionsDegradeGracefully() async {
        let executedCommands = OSAllocatedUnfairLock<[SystemCommandSpec]>(initialState: [])
        let env = Self.makeMockEnvironment(
            runCommand: { spec in
                executedCommands.withLock { $0.append(spec) }
                return ""
            },
            isAppInstalled: { _ in false }
        )
        let controller = SystemActionsController(environment: env)

        // Probing uninstalled Spotify/Music must NOT spawn osascript
        let probed = await controller.probeStates(for: [.bluetoothHeadphones, .nightShift, .trueTone, .spotifyPlayback, .musicPlayback])
        #expect(probed[.bluetoothHeadphones]?.available == false)
        #expect(probed[.nightShift]?.available == false)
        #expect(probed[.trueTone]?.available == false)
        #expect(probed[.spotifyPlayback]?.available == false)
        #expect(probed[.musicPlayback]?.available == false)
        #expect(executedCommands.withLock { $0.isEmpty })

        // Executing unavailable controls throws typed errors without faking success
        for id: SystemActionID in [.bluetoothHeadphones, .nightShift, .trueTone, .spotifyPlayback, .musicPlayback, .ejectDisks, .focusMode, .lowPowerMode, .highPowerMode] {
            do {
                _ = try await controller.execute(id)
                Issue.record("Expected \(id.rawValue) to throw when unavailable/unpermitted")
            } catch let error as SystemActionError {
                #expect(!error.message.isEmpty)
            } catch {
                Issue.record("Unexpected error type for \(id.rawValue): \(error)")
            }
        }
    }

    // MARK: - Quit Other Apps Protection & Cleanup Directories

    @Test func quitOtherAppsProtectsFrontAppAskyFinderAndBackgroundApps() async throws {
        let terminated = OSAllocatedUnfairLock<[pid_t]>(initialState: [])
        let candidates = [
            RunningAppCandidate(pid: 1000, bundleIdentifier: "app.kulahere.KulaHere", isRegular: true),
            RunningAppCandidate(pid: 1001, bundleIdentifier: "com.apple.finder", isRegular: true),
            RunningAppCandidate(pid: 1002, bundleIdentifier: "com.apple.Safari", isRegular: true), // front app
            RunningAppCandidate(pid: 1003, bundleIdentifier: "com.apple.Notes", isRegular: true),
            RunningAppCandidate(pid: 1004, bundleIdentifier: "com.apple.Preview", isRegular: true),
            RunningAppCandidate(pid: 1005, bundleIdentifier: "com.example.Agent", isRegular: false),
            RunningAppCandidate(pid: 1006, bundleIdentifier: "app.kulahere.KulaHere.Debug", isRegular: true),
        ]
        let env = Self.makeMockEnvironment(
            runningApplications: { candidates },
            terminateApplication: { pid in
                terminated.withLock { $0.append(pid) }
                return true
            },
            currentPID: { 1000 },
            currentBundleIdentifier: { "app.kulahere.KulaHere" }
        )
        let controller = SystemActionsController(environment: env)
        _ = try await controller.execute(.quitOtherApps, frontApplicationPID: 1002)

        #expect(terminated.withLock { $0 } == [1003, 1004])
    }

    @Test func clearDownloadsAndXcodeCacheTrashDirectoryContentsWithoutTouchingRealUserDirs() async throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("asky-sysaction-test-\(UUID())")
        let downloads = tempRoot.appendingPathComponent("Downloads")
        let derived = tempRoot.appendingPathComponent("DerivedData")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: derived, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fileA = downloads.appendingPathComponent("a.txt")
        let fileB = downloads.appendingPathComponent("b.txt")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)

        let trashed = OSAllocatedUnfairLock<[String]>(initialState: [])
        let env = Self.makeMockEnvironment(
            downloadsDirectory: { downloads },
            xcodeDerivedDataDirectory: { derived },
            trashItem: { url in
                trashed.withLock { $0.append(url.lastPathComponent) }
            }
        )
        let controller = SystemActionsController(environment: env)

        _ = try await controller.execute(.clearDownloads)
        #expect(Set(trashed.withLock { $0 }) == ["a.txt", "b.txt"])

        // Empty DerivedData returns gracefully without throwing
        let emptyResult = try await controller.execute(.cleanXcodeCache)
        #expect(!emptyResult.feedbackMessage.isEmpty)
    }

    @Test func emptyTrashReportsAlreadyEmptyInsteadOfFailingWithFinderCancelError() async throws {
        let spec = SystemCommandBuilder.emptyTrash()
        #expect(spec.arguments.joined(separator: "\n").contains("(count of items in trash) is 0"))

        let trashOutcome = OSAllocatedUnfairLock(initialState: "empty")
        let env = Self.makeMockEnvironment(
            runCommand: { executed in
                #expect(executed == spec)
                return trashOutcome.withLock { $0 }
            }
        )
        let controller = SystemActionsController(environment: env)

        let emptyResult = try await controller.execute(.emptyTrash, localizedTitle: "清空废纸篓")
        #expect(emptyResult.feedbackMessage == CoreLocalization.text("废纸篓已为空"))

        trashOutcome.withLock { $0 = "emptied" }
        let emptiedResult = try await controller.execute(.emptyTrash, localizedTitle: "清空废纸篓")
        #expect(emptiedResult.feedbackMessage == CoreLocalization.format("已执行 %@", "清空废纸篓"))
    }

    @Test func muteMicrophoneSavesAndRestoresInputVolumeAndShutdownReleasesAwake() async throws {
        let commands = OSAllocatedUnfairLock<[SystemCommandSpec]>(initialState: [])
        let savedVolume = OSAllocatedUnfairLock<Int>(initialState: 0)
        let cleaningStopped = OSAllocatedUnfairLock<Bool>(initialState: false)
        let releasedIDs = OSAllocatedUnfairLock<[IOPMAssertionID]>(initialState: [])

        let awakeController = KeepAwakeAssertionController(
            acquire: { _ in (kIOReturnSuccess, 99) },
            release: { id in
                releasedIDs.withLock { $0.append(id) }
                return kIOReturnSuccess
            }
        )

        let env = Self.makeMockEnvironment(
            runCommand: { spec in
                commands.withLock { $0.append(spec) }
                if spec == SystemCommandBuilder.readInputVolume() { return "75" }
                return ""
            },
            readPreviousInputVolume: { savedVolume.withLock { $0 } },
            savePreviousInputVolume: { value in savedVolume.withLock { $0 = value ?? 0 } },
            keepAwake: awakeController,
            stopAllCleaning: { cleaningStopped.withLock { $0 = true } }
        )
        let controller = SystemActionsController(environment: env)

        // Mute saves 75 and sets volume 0
        let muted = try await controller.execute(
            .muteMicrophone,
            currentState: SystemActionState(enabled: false, available: true, known: true)
        )
        #expect(muted.state.enabled == true)
        #expect(savedVolume.withLock { $0 } == 75)

        // Unmute restores 75 and clears saved volume
        let unmuted = try await controller.execute(
            .muteMicrophone,
            currentState: muted.state
        )
        #expect(unmuted.state.enabled == false)
        #expect(savedVolume.withLock { $0 } == 0)
        #expect(commands.withLock { $0 }.contains(SystemCommandBuilder.setInputVolume(75)))

        // Keep awake + shutdown releases assertion and stops cleaning
        let awakeOn = try await controller.execute(
            .keepAwake,
            currentState: SystemActionState(enabled: false, available: true, known: true)
        )
        #expect(awakeOn.state.enabled == true)
        #expect(awakeController.isActive)

        await controller.shutdown()
        #expect(!awakeController.isActive)
        #expect(releasedIDs.withLock { $0 } == [99])
        #expect(cleaningStopped.withLock { $0 } == true)
    }

    @Test func bluetoothAuthorizationDistinguishesFirstRequestFromDenial() {
        #expect(BluetoothPermission.permissionState(for: .notDetermined) == .notDetermined)
        #expect(BluetoothPermission.permissionState(for: .allowedAlways) == .authorized)
        #expect(BluetoothPermission.permissionState(for: .denied) == .denied)
        #expect(BluetoothPermission.permissionState(for: .restricted) == .restricted)
    }

    @Test func bluetoothSearchNeverRequestsAccessOrReadsDevicesWithoutPermission() async {
        let controller = SystemActionsController(environment: Self.makeMockEnvironment(
            bluetoothAccess: { request in
                #expect(!request)
                return false
            },
            probeBluetooth: {
                Issue.record("Search enumerated paired devices without permission")
                return SystemActionState()
            }
        ))
        let states = await controller.probeStates(for: [.bluetoothHeadphones, .darkMode])
        #expect(states[.bluetoothHeadphones] == SystemActionState(known: false))
        #expect(states[.darkMode]?.known == true)
    }

    @Test func bluetoothActionChecksPermissionEvenWithCachedState() async {
        let controller = SystemActionsController(environment: Self.makeMockEnvironment(
            bluetoothAccess: { request in
                #expect(request)
                return false
            },
            setBluetoothConnected: { _ in
                Issue.record("Tried to connect without permission")
                return nil
            }
        ))
        await #expect(throws: SystemActionError.self) {
            try await controller.execute(.bluetoothHeadphones, currentState: SystemActionState())
        }
    }

    @Test func bluetoothActionReadsConnectionAfterFirstGrant() async throws {
        let granted = OSAllocatedUnfairLock(initialState: false)
        let controller = SystemActionsController(environment: Self.makeMockEnvironment(
            bluetoothAccess: { request in
                granted.withLock {
                    if request { $0 = true }
                    return $0
                }
            },
            probeBluetooth: { SystemActionState(enabled: true) },
            setBluetoothConnected: { enabled in
                #expect(!enabled)
                return "Headphones"
            }
        ))
        let result = try await controller.execute(.bluetoothHeadphones, currentState: SystemActionState(known: false))
        #expect(!result.state.enabled)
        #expect(result.state.detail == "Headphones")
    }

    @Test(arguments: [true, false], [Duration.zero, .milliseconds(400), .seconds(3)])
    func bluetoothStopsPollingAsSoonAsStateMatches(enabled: Bool, delay: Duration) async throws {
        let start = ContinuousClock.now
        var elapsed = Duration.zero
        try await BluetoothAudioControl.waitForConnectionState(
            enabled,
            isConnected: { elapsed >= delay ? enabled : !enabled },
            now: { start + elapsed },
            sleep: { interval in
                #expect(interval == .milliseconds(100))
                elapsed += interval
            }
        )
        #expect(elapsed == delay)
    }

    @Test func bluetoothTimesOutWhenStateNeverChanges() async throws {
        let start = ContinuousClock.now
        var elapsed = Duration.zero
        do {
            try await BluetoothAudioControl.waitForConnectionState(
                true,
                isConnected: { false },
                now: { start + elapsed },
                sleep: { elapsed += $0 }
            )
            Issue.record("Reported success while the device was still disconnected")
        } catch let error as SystemActionError {
            #expect(error.code == .timedOut)
            #expect(elapsed == .seconds(3))
        }
    }

    @Test func bluetoothAudioDeviceFilterRecognizesHeadphonesAndAudioClass() {
        #expect(BluetoothAudioControl.isAudioDevice(deviceClassMajor: 4, name: "Sony WH-1000XM5"))
        #expect(BluetoothAudioControl.isAudioDevice(deviceClassMajor: 0, name: "Niall's AirPods Pro"))
        #expect(BluetoothAudioControl.isAudioDevice(deviceClassMajor: 0, name: "Beats Studio"))
        #expect(!BluetoothAudioControl.isAudioDevice(deviceClassMajor: 5, name: "Magic Keyboard"))
    }

    @Test func bluetoothAudioObserverHandlesBackgroundQueueCallbacksWithoutCrashing() async {
        let observer = await MainActor.run {
            BluetoothAudioObserver(onChange: {})
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue(label: "test.iobluetooth.coordinatorQueue").async {
                observer.receiveBackgroundConnectionEventForTesting()
                continuation.resume()
            }
        }
        await MainActor.run { observer.stop() }
    }

    @Test func matcherParsesInlineVolumeArgumentsAndCustomAlias() {
        let matcher = SystemActionMatcher()
        let zhMatch = matcher.match(query: "设置音量 35").first
        #expect(zhMatch?.action.id == .setVolume)
        #expect(zhMatch?.volumeArgument == 35)

        let enMatch = matcher.match(query: "set volume 80%").first
        #expect(enMatch?.action.id == .setVolume)
        #expect(enMatch?.volumeArgument == 80)

        let aliasMatch = matcher.match(query: "sv 60", customAliases: [.setVolume: "sv"]).first
        #expect(aliasMatch?.action.id == .setVolume)
        #expect(aliasMatch?.volumeArgument == 60)

        #expect(SystemActionMatcher.splitTrailingVolumeArgument("设置音量 120") == nil)
    }

    @Test func volumeControlsRespectStepPresetsAndMuteState() async throws {
        let recorded = OSAllocatedUnfairLock<[SystemCommandSpec]>(initialState: [])
        let controller = SystemActionsController(environment: Self.makeMockEnvironment(
            runCommand: { spec in
                recorded.withLock { $0.append(spec) }
                if spec == SystemCommandBuilder.readOutputVolumeSettings() {
                    return "40,false"
                }
                return ""
            }
        ))

        let up = try await controller.execute(.volumeUp, options: .init(volumeStep: 15))
        #expect(up.feedbackMessage.contains("55%"))
        let down = try await controller.execute(.volumeDown, options: .init(volumeStep: 10))
        #expect(down.feedbackMessage.contains("30%"))
        let custom = try await controller.execute(.setVolume, options: .init(volumePercent: 68))
        #expect(custom.feedbackMessage.contains("68%"))
        let preset = try await controller.execute(.setVolume25)
        #expect(preset.feedbackMessage.contains("25%"))
        let mute = try await controller.execute(.toggleMute, currentState: SystemActionState(enabled: false))
        #expect(mute.state.enabled)
    }

    @Test func quitAppsExclusionHideUnhideAndRestartFrontmostApp() async throws {
        let terminated = OSAllocatedUnfairLock<[pid_t]>(initialState: [])
        let relaunched = OSAllocatedUnfairLock<[URL]>(initialState: [])
        let apps = [
            RunningAppCandidate(pid: 1000, bundleIdentifier: "app.kulahere.KulaHere", isRegular: true),
            RunningAppCandidate(pid: 1006, bundleIdentifier: "app.kulahere.KulaHere.Debug", isRegular: true,
                                bundleURL: URL(fileURLWithPath: "/tmp/Debug/Asky.app")),
            RunningAppCandidate(pid: 1001, bundleIdentifier: "com.apple.finder", isRegular: true),
            RunningAppCandidate(
                pid: 2001,
                bundleIdentifier: "com.apple.Safari",
                isRegular: true,
                localizedName: "Safari",
                bundleURL: URL(fileURLWithPath: "/Applications/Safari.app")
            ),
            RunningAppCandidate(
                pid: 2002,
                bundleIdentifier: "com.tinyspeck.slackmacgap",
                isRegular: true,
                localizedName: "Slack",
                bundleURL: URL(fileURLWithPath: "/Applications/Slack.app"),
                isHidden: true
            ),
            RunningAppCandidate(
                pid: 2003,
                bundleIdentifier: "com.spotify.client",
                isRegular: true,
                localizedName: "Spotify",
                bundleURL: URL(fileURLWithPath: "/Applications/Spotify.app")
            ),
        ]

        let env = SystemActionsEnvironment(
            runCommand: { _ in "" },
            boolPreference: { _, _, f in f },
            globalStringPreference: { _ in nil },
            isLowPowerModeEnabled: { false },
            inputMuted: { false },
            bluetoothAccess: { _ in true },
            probeBluetooth: { SystemActionState() },
            setBluetoothConnected: { _ in nil },
            probeDisplayFeature: { _ in SystemActionState() },
            setDisplayFeature: { _, _ in },
            probeFocusState: { SystemActionState() },
            setControlCenter: { _, _, _, _ in },
            isAppInstalled: { _ in true },
            isAppRunning: { _ in true },
            listRemovableVolumes: { [] },
            downloadsDirectory: { nil },
            xcodeDerivedDataDirectory: { FileManager.default.temporaryDirectory },
            trashItem: { _ in },
            runningApplications: { apps },
            terminateApplication: { pid in
                terminated.withLock { $0.append(pid) }
                return true
            },
            hideApplication: { _ in true },
            unhideApplication: { _ in true },
            isApplicationTerminated: { _ in true },
            relaunchApplication: { url in relaunched.withLock { $0.append(url) } },
            sleepDuration: { _ in },
            currentPID: { 1000 },
            currentBundleIdentifier: { "app.kulahere.KulaHere" },
            readPreviousInputVolume: { 0 },
            savePreviousInputVolume: { _ in },
            keepAwake: KeepAwakeAssertionController(
                acquire: { _ in (kIOReturnSuccess, 1) },
                release: { _ in kIOReturnSuccess }
            ),
            isCleanScreenActive: { false },
            setCleanScreen: { _ in },
            isCleanKeyboardActive: { false },
            setCleanKeyboard: { _ in },
            stopAllCleaning: {}
        )

        let controller = SystemActionsController(environment: env)
        _ = try await controller.execute(
            .quitOtherApps,
            frontApplicationPID: 2001,
            options: .init(excludedBundleIdentifiers: ["com.tinyspeck.slackmacgap"])
        )
        #expect(terminated.withLock { $0 } == [2003])

        terminated.withLock { $0.removeAll() }
        _ = try await controller.execute(
            .quitAllApps,
            frontApplicationPID: 2001,
            options: .init(excludedBundleIdentifiers: ["com.tinyspeck.slackmacgap"])
        )
        #expect(Set(terminated.withLock { $0 }) == [2001, 2003])

        await #expect(throws: SystemActionError.self) {
            _ = try await controller.execute(.restartFrontmostApp, frontApplicationPID: 1006)
        }
        let restartResult = try await controller.execute(.restartFrontmostApp, frontApplicationPID: 2001)
        #expect(restartResult.feedbackMessage.contains("Safari"))
        #expect(relaunched.withLock { $0 } == [URL(fileURLWithPath: "/Applications/Safari.app")])

        let hideResult = try await controller.execute(.hideOtherApps, frontApplicationPID: 2001)
        #expect(hideResult.feedbackMessage.contains("2"))

        let unhideResult = try await controller.execute(.unhideAllApps)
        #expect(unhideResult.feedbackMessage.contains("1"))
    }

    @Test func ejectScopeAndNowPlayingProbe() async throws {
        let ejected = OSAllocatedUnfairLock<[String]>(initialState: [])
        let controller = SystemActionsController(environment: Self.makeMockEnvironment(
            runCommand: { spec in
                if spec.executablePath == "/usr/sbin/diskutil" {
                    ejected.withLock { $0.append(spec.arguments.last ?? "") }
                    return ""
                }
                if spec == SystemCommandBuilder.mediaPlayerNowPlaying(appName: "Spotify") {
                    return "playing\tStarboy\tThe Weeknd\tStarboy"
                }
                return ""
            },
            isAppRunning: { $0 == "com.spotify.client" },
            listRemovableVolumes: {
                [
                    RemovableVolume(url: URL(fileURLWithPath: "/Volumes/USB"), name: "USB", id: "1", isDiskImage: false),
                    RemovableVolume(url: URL(fileURLWithPath: "/Volumes/AskyInstaller"), name: "AskyInstaller", id: "2", isDiskImage: true),
                ]
            }
        ))

        _ = try await controller.execute(.ejectDisks, options: .init(ejectScope: .diskImagesOnly))
        #expect(ejected.withLock { $0 } == ["/Volumes/AskyInstaller"])

        let nowPlaying = await controller.probeNowPlaying()
        #expect(nowPlaying?.title == "Starboy")
        #expect(nowPlaying?.artist == "The Weeknd")
        #expect(nowPlaying?.appName == "Spotify")
        #expect(nowPlaying?.isPlaying == true)
    }
}

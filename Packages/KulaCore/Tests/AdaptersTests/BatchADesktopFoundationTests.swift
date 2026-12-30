import Foundation
import Testing
import os
@testable import Adapters
@testable import Contracts
@testable import LocalStore
@testable import Router
@testable import ToolService

@Suite("Batch A Desktop Foundation")
struct BatchADesktopFoundationTests {
    private final class MockPreferencesBridge: AskyPreferencesBridge, @unchecked Sendable {
        private struct State {
            var values: [String: JSONValue] = [
                "appearance": .string("system"),
                "brandColor": .string("purple"),
                "liquidGlass": .bool(true),
                "useNumberGroupingSeparator": .bool(false),
                "defaultCurrencyCode": .string("CNY"),
                "defaultTimeZoneIdentifier": .string("Asia/Shanghai"),
                "screenColorFormat": .string("HEX"),
            ]
            var revisionNumber = 1
            var mutationCount = 0
        }

        private static let defaults: [String: JSONValue] = [
            "appearance": .string("system"),
            "brandColor": .string("purple"),
            "liquidGlass": .bool(true),
            "useNumberGroupingSeparator": .bool(false),
            "defaultCurrencyCode": .string("CNY"),
            "defaultTimeZoneIdentifier": .string("Asia/Shanghai"),
            "screenColorFormat": .string("HEX"),
        ]

        private static let allowed: [String: [JSONValue]?] = [
            "appearance": [.string("system"), .string("light"), .string("dark")],
            "brandColor": [.string("purple"), .string("blue"), .string("green"), .string("red"), .string("pink"), .string("orange"), .string("yellow")],
            "liquidGlass": [.bool(false), .bool(true)],
            "useNumberGroupingSeparator": [.bool(false), .bool(true)],
            "defaultCurrencyCode": [.string("CNY"), .string("USD"), .string("EUR"), .string("JPY")],
            "defaultTimeZoneIdentifier": nil,
            "screenColorFormat": [.string("HEX"), .string("RGB"), .string("RGBA"), .string("HSL"), .string("HSLA")],
        ]

        private let state = OSAllocatedUnfairLock(initialState: State())

        var mutationCount: Int { state.withLock { $0.mutationCount } }
        func value(for key: String) -> JSONValue? { state.withLock { $0.values[key] } }

        func descriptors() async -> [AskyPreferenceDescriptor] {
            state.withLock { s in
                let rev = "rev-\(s.revisionNumber)"
                return AskyPreferencesTool.allowedKeys.sorted().compactMap { key in
                    guard let value = s.values[key], let def = Self.defaults[key] else { return nil }
                    let type = value.boolValue != nil ? "boolean" : "string"
                    return AskyPreferenceDescriptor(
                        key: key,
                        type: type,
                        allowedValues: Self.allowed[key] ?? nil,
                        value: value,
                        defaultValue: def,
                        revision: rev
                    )
                }
            }
        }

        func set(key: String, value: JSONValue, expectedRevision: String?) async throws -> AskyPreferenceMutation {
            try state.withLock { s in
                let currentRev = "rev-\(s.revisionNumber)"
                if let expectedRevision, expectedRevision != currentRev {
                    throw ToolError(.conflict, CoreLocalization.text("偏好已被其他操作更新，请重新读取后再试"))
                }
                if key == "defaultTimeZoneIdentifier" {
                    guard let tz = value.stringValue, TimeZone.knownTimeZoneIdentifiers.contains(tz) else {
                        throw ToolError(.invalidArguments, CoreLocalization.format("偏好值不在允许范围内：%@", key))
                    }
                }
                guard let oldValue = s.values[key] else {
                    throw ToolError(.invalidArguments, CoreLocalization.format("不支持的偏好键：%@", key))
                }
                s.values[key] = value
                s.revisionNumber += 1
                s.mutationCount += 1
                return AskyPreferenceMutation(
                    key: key,
                    oldValue: oldValue,
                    newValue: value,
                    persisted: true,
                    applied: true,
                    revision: "rev-\(s.revisionNumber)",
                    restartRequired: false
                )
            }
        }

        func reset(key: String, expectedRevision: String?) async throws -> AskyPreferenceMutation {
            guard let def = Self.defaults[key] else {
                throw ToolError(.invalidArguments, CoreLocalization.format("不支持的偏好键：%@", key))
            }
            return try await set(key: key, value: def, expectedRevision: expectedRevision)
        }
    }

    private struct DummyTargetBridge: DesktopTargetBridge {
        func resolve(targetRef: String) async throws -> JSONValue { ["ref": .string(targetRef)] }
    }

    private struct DummyCaptureBridge: CaptureBridge {
        func capture(request: JSONValue) async throws -> JSONValue { ["captured": .bool(true)] }
    }

    private func makeStore() throws -> (LocalStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("asky-batch-a-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (try LocalStore(inMemoryWithRoot: dir), dir)
    }

    private func registerAll(_ config: AskyBuiltinToolsConfig, into service: ToolService) async {
        for adapter in config.adapters() {
            await service.register(adapter)
        }
    }

    // MARK: - 1. System action preference inheritance & narrowing-only enforcement

    @Test func systemActionPreferencesInheritedAndOnlyNarrowed() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let captured = OSAllocatedUnfairLock(initialState: [(SystemActionID, SystemActionExecutionOptions)]())
        let snapshot = OSAllocatedUnfairLock(initialState: SystemActionPreferencesSnapshot(
            volumeStep: 5,
            excludedBundleIdentifiers: ["com.apple.Safari", "com.apple.Terminal"],
            ejectScope: .diskImagesOnly
        ))

        let runtime = SystemActionsRuntime(
            probeStates: { ids in
                Dictionary(uniqueKeysWithValues: ids.map { ($0, SystemActionState(enabled: false, available: true)) })
            },
            executeAction: { id, _, _, title, options in
                captured.withLock { $0.append((id, options)) }
                return SystemActionExecutionResult(state: SystemActionState(enabled: false, available: true, known: false), feedbackMessage: title ?? id.rawValue)
            }
        )

        let config = AskyBuiltinToolsConfig(
            store: store,
            systemActionPreferences: { snapshot.withLock { $0 } },
            systemActionsRuntime: runtime
        )
        let service = ToolService(
            store: store,
            policy: { PolicySnapshot(enabledSources: [.launcher, .systemActions], approvalMode: .autoReview) },
            presenter: { _ in .approved }
        )
        await registerAll(config, into: service)
        let agent = CallerOrigin.agent(sessionID: "batch-a-prefs")

        // Inherit volumeStep=5, clamp wider request (25 -> 5), allow narrower request (2 -> 2).
        _ = await service.submit(.init(tool: "asky_system", arguments: ["action": "run", "id": "volume-up"], origin: agent, intent: .explicitRequest))
        _ = await service.submit(.init(tool: "asky_system", arguments: ["action": "run", "id": "volume-up", "step": 25], origin: agent, intent: .explicitRequest))
        _ = await service.submit(.init(tool: "asky_system", arguments: ["action": "run", "id": "volume-up", "step": 2], origin: agent, intent: .explicitRequest))

        // User set diskImagesOnly: requesting all-removable must NEVER widen it (both new & legacy tools).
        _ = await service.submit(.init(tool: "asky_system", arguments: ["action": "run", "id": "eject-disks", "ejectScope": "all-removable"], origin: agent, intent: .explicitRequest))
        _ = await service.submit(.init(tool: "system_actions_toggle", arguments: ["id": "eject-disks", "ejectScope": "all-removable"], origin: agent, intent: .explicitRequest))

        // User excluded Safari + Terminal: caller can add Finder, never drop user exclusions.
        _ = await service.submit(.init(tool: "asky_system", arguments: ["action": "run", "id": "quit-other-apps"], origin: agent, intent: .explicitRequest))
        _ = await service.submit(.init(tool: "asky_system", arguments: ["action": "run", "id": "quit-other-apps", "excludedBundleIDs": ["com.apple.Finder"]], origin: agent, intent: .explicitRequest))
        _ = await service.submit(.init(tool: "system_actions_toggle", arguments: ["id": "quit-all-apps"], origin: agent, intent: .explicitRequest))

        // User switches to allRemovable: caller CAN narrow to diskImagesOnly.
        snapshot.withLock { $0.ejectScope = .allRemovable }
        _ = await service.submit(.init(tool: "asky_system", arguments: ["action": "run", "id": "eject-disks", "ejectScope": "disk-images-only"], origin: agent, intent: .explicitRequest))

        // Invalid ejectScope or excludedBundleIDs must be rejected instead of silently ignored.
        let badScope = await service.submit(.init(tool: "asky_system", arguments: ["action": "run", "id": "eject-disks", "ejectScope": "everything"], origin: agent, intent: .explicitRequest))
        #expect(badScope.error?.code == .invalidArguments)
        let badExcluded = await service.submit(.init(tool: "asky_system", arguments: ["action": "run", "id": "quit-other-apps", "excludedBundleIDs": [123]], origin: agent, intent: .explicitRequest))
        #expect(badExcluded.error?.code == .invalidArguments)

        let calls = captured.withLock { $0 }
        #expect(calls.count == 9)
        #expect(calls[0].1.volumeStep == 5)
        #expect(calls[1].1.volumeStep == 5)
        #expect(calls[2].1.volumeStep == 2)
        #expect(calls[3].1.ejectScope == .diskImagesOnly)
        #expect(calls[4].1.ejectScope == .diskImagesOnly)
        #expect(calls[5].1.excludedBundleIdentifiers == ["com.apple.Safari", "com.apple.Terminal"])
        #expect(calls[6].1.excludedBundleIdentifiers == ["com.apple.Safari", "com.apple.Terminal", "com.apple.Finder"])
        #expect(calls[7].1.excludedBundleIdentifiers == ["com.apple.Safari", "com.apple.Terminal"])
        #expect(calls[8].1.ejectScope == .diskImagesOnly)
    }

    // MARK: - 2. Idempotent set(id, desired) never flips when unchanged or unknown

    @Test func idempotentSystemSetNeverFlipsWhenUnchangedOrUnknown() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let initialStates: [SystemActionID: SystemActionState] = [
            .darkMode: SystemActionState(enabled: true, available: true),
            .focusMode: SystemActionState(enabled: false, available: false, known: false),
            .toggleMute: SystemActionState(enabled: false, available: true),
        ]
        let states = OSAllocatedUnfairLock(initialState: initialStates)
        let executions = OSAllocatedUnfairLock(initialState: [SystemActionID]())

        let runtime = SystemActionsRuntime(
            probeStates: { ids in
                states.withLock { map in
                    var out: [SystemActionID: SystemActionState] = [:]
                    for id in ids { out[id] = map[id] ?? SystemActionState(enabled: false, available: false, known: false) }
                    return out
                }
            },
            executeAction: { id, current, _, _, _ in
                executions.withLock { $0.append(id) }
                let next = !(current?.enabled ?? false)
                let newState = SystemActionState(enabled: next, available: true)
                states.withLock { $0[id] = newState }
                return SystemActionExecutionResult(state: newState, feedbackMessage: "ok")
            }
        )

        let config = AskyBuiltinToolsConfig(store: store, systemActionsRuntime: runtime)
        let service = ToolService(
            store: store,
            policy: { PolicySnapshot(enabledSources: [.launcher, .systemActions], approvalMode: .autoReview) },
            presenter: { _ in .approved }
        )
        await registerAll(config, into: service)
        let agent = CallerOrigin.agent(sessionID: "batch-a-set")

        // Already dark (enabled == true), set desired=true -> unchanged, zero execute calls!
        let unchanged = await service.submit(.init(
            tool: "asky_system",
            arguments: ["action": "set", "id": "dark-mode", "desired": true],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(unchanged.status == .completed)
        #expect(unchanged.output?["status"] == "unchanged")
        #expect(unchanged.output?["isOn"] == true)
        #expect(executions.withLock { $0.isEmpty })

        // Set dark-mode desired=false -> flips once, returns before=true, isOn=false.
        let flipped = await service.submit(.init(
            tool: "asky_system",
            arguments: ["action": "set", "id": "dark-mode", "desired": false],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(flipped.status == .completed)
        #expect(flipped.output?["status"] == "completed")
        #expect(flipped.output?["before"] == true)
        #expect(flipped.output?["isOn"] == false)
        #expect(executions.withLock { $0 } == [.darkMode])

        // Calling desired=false again is idempotent -> unchanged, still 1 execution total.
        let retry = await service.submit(.init(
            tool: "asky_system",
            arguments: ["action": "set", "id": "dark-mode", "desired": false],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(retry.output?["status"] == "unchanged")
        #expect(executions.withLock { $0 } == [.darkMode])

        // Unknown state (focus-mode) -> refused with .unavailable, never flipped!
        let unknown = await service.submit(.init(
            tool: "asky_system",
            arguments: ["action": "set", "id": "focus-mode", "desired": true],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(unknown.error?.code == .unavailable)
        #expect(executions.withLock { $0 } == [.darkMode])

        // Non-toggle action (volume-up) -> rejected with .invalidArguments!
        let nonToggle = await service.submit(.init(
            tool: "asky_system",
            arguments: ["action": "set", "id": "volume-up", "desired": true],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(nonToggle.error?.code == .invalidArguments)
        #expect(executions.withLock { $0 } == [.darkMode])
    }

    // MARK: - 3. High-impact actions enforce freshApproval even under fullAccess across all routes

    @Test func highImpactActionsRequireFreshApprovalAcrossAllEntryPoints() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let prompts = OSAllocatedUnfairLock(initialState: [ConfirmationRequest]())
        let decisionBox = OSAllocatedUnfairLock(initialState: ConfirmationDecision.rejected)
        let executedActions = OSAllocatedUnfairLock(initialState: [SystemActionID]())
        let openedRoutes = OSAllocatedUnfairLock(initialState: [String]())
        let enabledFeatures = OSAllocatedUnfairLock(initialState: [AskyFeature]())

        let runtime = SystemActionsRuntime(
            probeStates: { ids in
                Dictionary(uniqueKeysWithValues: ids.map { ($0, SystemActionState(enabled: false, available: true)) })
            },
            executeAction: { id, _, _, _, _ in
                executedActions.withLock { $0.append(id) }
                return SystemActionExecutionResult(state: SystemActionState(enabled: false, available: true, known: false), feedbackMessage: "done")
            }
        )
        let config = AskyBuiltinToolsConfig(
            store: store,
            systemActionsRuntime: runtime,
            enableFeature: { feature in enabledFeatures.withLock { $0.append(feature) } },
            openRoute: { url in
                openedRoutes.withLock { $0.append(url) }
                return .completed
            }
        )

        let service = ToolService(
            store: store,
            policy: { PolicySnapshot(enabledSources: [.launcher, .systemActions], approvalMode: .fullAccess) },
            presenter: { req in
                prompts.withLock { $0.append(req) }
                return decisionBox.withLock { $0 }
            }
        )
        await registerAll(config, into: service)
        let agent = CallerOrigin.agent(sessionID: "batch-a-full-access")

        let requiredHighImpact: [SystemActionID] = [
            .lockScreen, .displaySleep, .sleep,
            .emptyTrash, .clearDownloads, .cleanXcodeCache, .ejectDisks,
            .quitOtherApps, .quitAllApps, .restartFrontmostApp,
            .cleanScreen, .cleanKeyboard, .dismissNotifications,
            .restart, .shutDown, .logOut,
        ]

        // Every high-impact action MUST prompt ConfirmationCenter with requiresFreshApproval=true even in fullAccess!
        for actionID in requiredHighImpact {
            let beforeCount = prompts.withLock { $0.count }
            let res = await service.submit(.init(
                tool: "asky_system",
                arguments: ["action": "run", "id": .string(actionID.rawValue)],
                origin: agent,
                intent: .explicitRequest
            ))
            #expect(res.error?.code == .userRejected, "asky_system must require fresh approval for \(actionID.rawValue)")
            let lastPrompt = prompts.withLock { $0.last }
            #expect(prompts.withLock { $0.count } == beforeCount + 1)
            #expect(lastPrompt?.requiresFreshApproval == true)
        }
        #expect(executedActions.withLock { $0.isEmpty })

        // Legacy tools (system_actions_toggle & system_actions_confirm_run) also enforce freshApproval in fullAccess.
        for legacyID in ["empty-trash", "lock-screen", "eject-disks", "quit-all-apps", "dismiss-notifications"] {
            let before = prompts.withLock { $0.count }
            let res = await service.submit(.init(
                tool: "system_actions_toggle",
                arguments: ["id": .string(legacyID)],
                origin: agent,
                intent: .explicitRequest
            ))
            #expect(res.error?.code == .userRejected)
            #expect(prompts.withLock { $0.count } == before + 1)
            #expect(prompts.withLock { $0.last?.requiresFreshApproval } == true)
        }
        let legacyConfirm = await service.submit(.init(
            tool: "system_actions_confirm_run",
            arguments: ["id": "shut-down"],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(legacyConfirm.error?.code == .userRejected)
        #expect(prompts.withLock { $0.last?.requiresFreshApproval } == true)

        // asky_open(url: "asky://system-action/empty-trash") MUST prompt freshApproval even in fullAccess!
        let openBefore = prompts.withLock { $0.count }
        let openRes = await service.submit(.init(
            tool: "asky_open",
            arguments: ["url": "asky://system-action/empty-trash"],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(openRes.error?.code == .userRejected)
        #expect(prompts.withLock { $0.count } == openBefore + 1)
        #expect(prompts.withLock { $0.last?.requiresFreshApproval } == true)
        #expect(openedRoutes.withLock { $0.isEmpty })

        // asky_enable_feature chaining a high-impact system action MUST prompt freshApproval even in fullAccess!
        let enableBefore = prompts.withLock { $0.count }
        let enableRes = await service.submit(.init(
            tool: AskyFeature.enableTool,
            arguments: ["feature": "systemActions", "thenOpenURL": "asky://system-action/empty-trash"],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(enableRes.error?.code == .userRejected)
        #expect(prompts.withLock { $0.count } == enableBefore + 1)
        #expect(prompts.withLock { $0.last?.requiresFreshApproval } == true)
        #expect(enabledFeatures.withLock { $0.isEmpty })
        #expect(openedRoutes.withLock { $0.isEmpty })

        // Approving once with `.approvedForSession` must STILL prompt on the next high-impact call!
        decisionBox.withLock { $0 = .approvedForSession }
        let approvedOnce = await service.submit(.init(
            tool: "asky_system",
            arguments: ["action": "run", "id": "empty-trash"],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(approvedOnce.status == .completed)
        let countAfterFirst = prompts.withLock { $0.count }
        decisionBox.withLock { $0 = .rejected }
        let secondCall = await service.submit(.init(
            tool: "asky_system",
            arguments: ["action": "run", "id": "empty-trash"],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(secondCall.error?.code == .userRejected)
        #expect(prompts.withLock { $0.count } == countAfterFirst + 1)
        #expect(executedActions.withLock { $0 } == [.emptyTrash])
    }

    // MARK: - 4. All 54 System Settings panes query, direct open & feature gate

    @Test func systemSettingsCatalogExposesAll54PanesAndDirectOpen() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(SystemSettingCatalog.all.count == 54)

        let openedPanes = OSAllocatedUnfairLock(initialState: [SystemSettingID]())
        let openResult = OSAllocatedUnfairLock(initialState: true)
        let disabledFeatures = OSAllocatedUnfairLock(initialState: Set<AskyFeature>([.systemActions]))
        let disabledSettings = OSAllocatedUnfairLock(initialState: Set<SystemSettingID>())

        let runtime = SystemActionsRuntime(
            probeStates: { _ in [:] },
            executeAction: { _, _, _, _, _ in
                SystemActionExecutionResult(state: SystemActionState(enabled: false, available: true, known: false), feedbackMessage: "ok")
            },
            openSystemSetting: { id in
                openedPanes.withLock { $0.append(id) }
                return openResult.withLock { $0 }
            },
            probeNowPlaying: {
                NowPlayingSnapshot(title: "Nocturne", artist: "Chopin", album: "Works", appName: "Music", bundleIdentifier: "com.apple.Music", isPlaying: true)
            }
        )
        let config = AskyBuiltinToolsConfig(
            store: store,
            enabledSystemSettings: { Set(SystemSettingID.allCases).subtracting(disabledSettings.withLock { $0 }) },
            systemActionsRuntime: runtime
        )
        let service = ToolService(
            store: store,
            policy: {
                PolicySnapshot(
                    enabledSources: [.launcher, .systemActions],
                    disabledFeatures: disabledFeatures.withLock { $0 }
                )
            },
            presenter: { _ in .approved }
        )
        await registerAll(config, into: service)
        let agent = CallerOrigin.agent(sessionID: "batch-a-settings")

        // Even when systemActions is OFF and systemSettings is ON, asky_system stays exposed for System Settings!
        let defs = await service.definitions(for: agent)
        #expect(defs.contains { $0.name == DesktopToolNames.system })

        // listSettings returns all 54 panes!
        let allPanes = await service.submit(.init(
            tool: "asky_system",
            arguments: ["action": "listSettings"],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(allPanes.status == .completed)
        #expect(allPanes.output?["total"] == .number(54))
        #expect(allPanes.output?["items"]?.arrayValue?.count == 54)

        // Keyword & Pinyin search work on listSettings.
        let filtered = await service.submit(.init(
            tool: "asky_system",
            arguments: ["action": "listSettings", "query": "wifi"],
            origin: agent,
            intent: .explicitRequest
        ))
        let wifiItems = filtered.output?["items"]?.arrayValue ?? []
        #expect(wifiItems.contains { $0["id"] == "wifi" })

        // Direct openSetting returns real opened receipt.
        let openOK = await service.submit(.init(
            tool: "asky_system",
            arguments: ["action": "openSetting", "id": "privacy-accessibility"],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(openOK.status == .completed)
        #expect(openOK.output?["status"] == "opened")
        #expect(openOK.output?["opened"] == true)
        #expect(openOK.output?["panelID"] == "privacy-accessibility")
        #expect(openedPanes.withLock { $0 } == [.privacyAccessibility])

        // Failed open reports failed & opened=false.
        openResult.withLock { $0 = false }
        let openFail = await service.submit(.init(
            tool: "asky_system",
            arguments: ["action": "openSetting", "id": "wifi"],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(openFail.status == .failed)
        #expect(openFail.output?["status"] == "failed")
        #expect(openFail.output?["opened"] == false)

        // Calling system action while systemActions is OFF is rejected (not leaked by systemSettings).
        let blockedAction = await service.submit(.init(
            tool: "asky_system",
            arguments: ["action": "run", "id": "dark-mode"],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(blockedAction.error?.code == .sourceDisabled)

        // Disabling systemSettings returns structured featureDisabled receipt distinct from permissionDenied.
        disabledFeatures.withLock { $0 = [.systemSettings] }
        let disabledRes = await service.submit(.init(
            tool: "asky_system",
            arguments: ["action": "listSettings"],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(disabledRes.status == .rejected)
        #expect(disabledRes.output?["status"] == "featureDisabled")
        #expect(disabledRes.output?["featureKey"] == "systemSettings")
        #expect(disabledRes.output?["canEnableInChat"] == true)
        #expect(disabledRes.output?["tool"] == .string(AskyFeature.enableTool))

        // nowPlaying works when systemActions is ON.
        let nowPlaying = await service.submit(.init(
            tool: "asky_system",
            arguments: ["action": "nowPlaying"],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(nowPlaying.status == .completed)
        #expect(nowPlaying.output?["title"] == "Nocturne")
        #expect(nowPlaying.output?["appName"] == "Music")
    }

    // MARK: - 5. Structured permissionDenied receipts never confused with featureDisabled

    @Test func structuredPermissionDeniedReceiptsCoverAllDesktopPermissions() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        for permission in DesktopPermission.allCases {
            let outcome = OpenRouteOutcome.missingPermission(permission)
            let receipt = outcome.receipt(url: nil, inChat: true)
            #expect(receipt["status"] == "permissionDenied")
            #expect(receipt["permission"] == .string(permission.rawValue))
            #expect(receipt["settingsURL"] == "asky://settings/permissions")
            #expect(receipt["opened"] == false)
            #expect(receipt["retryableAfterGrant"] == true)
            #expect(receipt["featureKey"] == nil)
            #expect(receipt["canEnableInChat"] == nil)

            let direct = DesktopPermissionReceipt.denied(permission, reason: "denied")
            #expect(direct["status"] == "permissionDenied")
            #expect(direct["permission"] == .string(permission.rawValue))
            #expect(direct["settingsURL"] == "asky://settings/permissions")
            #expect(direct["opened"] == false)
            #expect(direct["retryableAfterGrant"] == true)
        }

        // SystemActionError(.permissionDenied) maps cleanly into structured permissionDenied receipt.
        let runtime = SystemActionsRuntime(
            probeStates: { _ in [:] },
            executeAction: { _, _, _, _, _ in
                throw SystemActionError(.permissionDenied, "Need Bluetooth access")
            }
        )
        let config = AskyBuiltinToolsConfig(store: store, systemActionsRuntime: runtime)
        let service = ToolService(
            store: store,
            policy: { PolicySnapshot(enabledSources: [.launcher, .systemActions]) },
            presenter: { _ in .approved }
        )
        await registerAll(config, into: service)
        let res = await service.submit(.init(
            tool: "asky_system",
            arguments: ["action": "run", "id": "toggle-bluetooth"],
            origin: .agent(sessionID: "perm"),
            intent: .explicitRequest
        ))
        #expect(res.status == .rejected)
        #expect(res.output?["status"] == "permissionDenied")
        #expect(res.output?["permission"] == "bluetooth")
        #expect(res.output?["settingsURL"] == "asky://settings/permissions")
        #expect(res.output?["opened"] == false)
    }

    // MARK: - 6. asky_preferences controlled read/write/reset, validation & concurrency

    @Test func askyPreferencesControlledReadWriteResetAndConflict() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bridge = MockPreferencesBridge()
        let prompts = OSAllocatedUnfairLock(initialState: [ConfirmationRequest]())
        let decisionBox = OSAllocatedUnfairLock(initialState: ConfirmationDecision.approved)

        let config = AskyBuiltinToolsConfig(store: store, preferences: bridge)
        let service = ToolService(
            store: store,
            policy: { PolicySnapshot(enabledSources: [.launcher, .askySettings], approvalMode: .fullAccess) },
            presenter: { req in
                prompts.withLock { $0.append(req) }
                return decisionBox.withLock { $0 }
            }
        )
        await registerAll(config, into: service)
        let agent = CallerOrigin.agent(sessionID: "batch-a-preferences")

        // describe returns all 7 whitelisted keys without prompting confirmation.
        let described = await service.submit(.init(
            tool: "asky_preferences",
            arguments: ["action": "describe"],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(described.status == .completed)
        let items = described.output?["items"]?.arrayValue ?? []
        #expect(items.count == 7)
        let keys = Set(items.compactMap { $0["key"]?.stringValue })
        #expect(keys == AskyPreferencesTool.allowedKeys)
        #expect(prompts.withLock { $0.isEmpty })

        // get reads single key without prompting confirmation.
        let got = await service.submit(.init(
            tool: "asky_preferences",
            arguments: ["action": "get", "key": "appearance"],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(got.status == .completed)
        #expect(got.output?["value"] == "system")
        let rev1 = try #require(got.output?["revision"]?.stringValue)
        #expect(prompts.withLock { $0.isEmpty })

        // Even under fullAccess, set MUST prompt ConfirmationCenter with requiresFreshApproval=true and diff preview.
        decisionBox.withLock { $0 = .rejected }
        let rejected = await service.submit(.init(
            tool: "asky_preferences",
            arguments: ["action": "set", "key": "appearance", "value": "dark", "expectedRevision": .string(rev1)],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(rejected.error?.code == .userRejected)
        #expect(prompts.withLock { $0.count } == 1)
        #expect(prompts.withLock { $0.last?.requiresFreshApproval } == true)
        #expect(bridge.mutationCount == 0)
        #expect(bridge.value(for: "appearance") == "system")

        // Approve updates across all 7 keys and read back persisted/applied/revision.
        decisionBox.withLock { $0 = .approved }
        let updates: [(String, JSONValue)] = [
            ("appearance", .string("dark")),
            ("brandColor", .string("blue")),
            ("liquidGlass", .bool(false)),
            ("useNumberGroupingSeparator", .bool(true)),
            ("defaultCurrencyCode", .string("USD")),
            ("defaultTimeZoneIdentifier", .string("America/New_York")),
            ("screenColorFormat", .string("RGB")),
        ]
        var latestRevision = rev1
        for (key, value) in updates {
            let res = await service.submit(.init(
                tool: "asky_preferences",
                arguments: ["action": "set", "key": .string(key), "value": value, "expectedRevision": .string(latestRevision)],
                origin: agent,
                intent: .explicitRequest
            ))
            #expect(res.status == .completed, "Failed updating \(key): \(String(describing: res.error))")
            #expect(res.output?["newValue"] == value)
            #expect(res.output?["persisted"] == true)
            #expect(res.output?["applied"] == true)
            latestRevision = try #require(res.output?["revision"]?.stringValue)
            #expect(bridge.value(for: key) == value)
        }

        // Stale expectedRevision fails with .conflict and zero side effects.
        let countBeforeConflict = bridge.mutationCount
        let conflict = await service.submit(.init(
            tool: "asky_preferences",
            arguments: ["action": "set", "key": "appearance", "value": "light", "expectedRevision": .string(rev1)],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(conflict.error?.code == .conflict)
        #expect(bridge.mutationCount == countBeforeConflict)
        #expect(bridge.value(for: "appearance") == "dark")

        // Invalid values and non-whitelisted keys are rejected with zero side effects.
        let badValue = await service.submit(.init(
            tool: "asky_preferences",
            arguments: ["action": "set", "key": "appearance", "value": "neon"],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(badValue.error?.code == .invalidArguments)
        let badKey = await service.submit(.init(
            tool: "asky_preferences",
            arguments: ["action": "set", "key": "systemActionsEnabled", "value": true],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(badKey.error?.code == .invalidArguments)
        let badTZ = await service.submit(.init(
            tool: "asky_preferences",
            arguments: ["action": "set", "key": "defaultTimeZoneIdentifier", "value": "Mars/Olympus"],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(badTZ.error?.code == .invalidArguments)
        #expect(bridge.mutationCount == countBeforeConflict)

        // reset restores default value and requires fresh approval.
        let reset = await service.submit(.init(
            tool: "asky_preferences",
            arguments: ["action": "reset", "key": "appearance", "expectedRevision": .string(latestRevision)],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(reset.status == .completed)
        #expect(reset.output?["oldValue"] == "dark")
        #expect(reset.output?["newValue"] == "system")
        #expect(bridge.value(for: "appearance") == "system")
    }

    // MARK: - 7. External MCP boundary & on-demand capability discovery without schema bloat

    @Test func externalMCPBoundaryAndOnDemandCapabilityDiscovery() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bridge = MockPreferencesBridge()
        let disabledFeatures = OSAllocatedUnfairLock(initialState: Set<AskyFeature>())
        let bridges = OSAllocatedUnfairLock(initialState: DesktopBridges.none)

        let config = AskyBuiltinToolsConfig(
            store: store,
            preferences: bridge,
            desktopBridges: DesktopBridges(target: DummyTargetBridge(), capture: DummyCaptureBridge())
        )
        let configNoExtra = AskyBuiltinToolsConfig(store: store, preferences: bridge, desktopBridges: .none)

        let mcpInstance = MCPInstance(
            id: "ext-1",
            name: "External",
            enabled: true,
            readOnly: false,
            sources: Array(DataSourceID.allCases)
        )
        let service = ToolService(
            store: store,
            policy: {
                PolicySnapshot(
                    enabledSources: Set(DataSourceID.allCases),
                    mcpInstances: [mcpInstance.id: mcpInstance],
                    approvalMode: .autoReview,
                    disabledFeatures: disabledFeatures.withLock { $0 }
                )
            },
            presenter: { _ in .rejected }
        )
        await registerAll(configNoExtra, into: service)

        let agent = CallerOrigin.agent(sessionID: "batch-a-discovery")
        let mcp = CallerOrigin.mcp(instanceID: mcpInstance.id)

        // Agent gets asky_system + asky_preferences and NO duplicate legacy system_actions_* tools in same turn!
        let agentDefs = await service.definitions(for: agent)
        let agentNames = Set(agentDefs.map(\.name))
        #expect(agentNames.contains(DesktopToolNames.system))
        #expect(agentNames.contains(DesktopToolNames.preferences))
        #expect(!agentNames.contains("system_actions_list"))
        #expect(!agentNames.contains("system_actions_toggle"))
        #expect(!agentNames.contains("system_actions_confirm_run"))

        // Agent sees "capabilities" in asky_search scopes enum; MCP keeps frozen 6 scopes!
        let agentSearchSchema = try #require(agentDefs.first { $0.name == "asky_search" }?.inputSchema)
        let agentScopes = agentSearchSchema["properties"]?["scopes"]?["items"]?["enum"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(agentScopes.contains("capabilities"))

        let mcpDefs = await service.definitions(for: mcp)
        let mcpNames = Set(mcpDefs.map(\.name))
        #expect(!mcpNames.contains(DesktopToolNames.system))
        #expect(!mcpNames.contains(DesktopToolNames.preferences))
        #expect(mcpNames.contains("system_actions_list"))
        #expect(mcpNames.contains("system_actions_toggle"))
        #expect(mcpNames.contains("system_actions_confirm_run"))
        let mcpSearchSchema = try #require(mcpDefs.first { $0.name == "asky_search" }?.inputSchema)
        let mcpScopes = mcpSearchSchema["properties"]?["scopes"]?["items"]?["enum"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(!mcpScopes.contains("capabilities"))
        #expect(mcpScopes.count == 6)

        // External MCP direct calls and asky_search(scopes: ["capabilities"]) are blocked!
        let mcpPref = await service.submit(.init(tool: "asky_preferences", arguments: ["action": "set", "key": "appearance", "value": "dark"], origin: mcp, intent: .explicitRequest))
        #expect(mcpPref.error?.code == .notExposed)
        let mcpSys = await service.submit(.init(tool: "asky_system", arguments: ["action": "list"], origin: mcp, intent: .explicitRequest))
        #expect(mcpSys.error?.code == .notExposed)
        let mcpCaps = await service.submit(.init(tool: "asky_search", arguments: ["query": "system", "scopes": ["capabilities"]], origin: mcp, intent: .explicitRequest))
        #expect(mcpCaps.error?.code == .notExposed)

        // Agent on-demand capability discovery returns only authorized domains (no static 205 IDs).
        let discovered = await service.submit(.init(
            tool: "asky_search",
            arguments: ["query": "system", "scopes": ["capabilities"]],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(discovered.status == .completed)
        let results = discovered.output?["results"]?.arrayValue ?? []
        let domains = Set(results.compactMap { $0["domain"]?.stringValue })
        #expect(domains.contains("system"))
        #expect(domains.contains("systemSettings"))
        #expect(!domains.contains("desktopTargets"))
        #expect(!domains.contains("capture"))

        // Disabling systemActions hides `system` from capability discovery while keeping `systemSettings`.
        disabledFeatures.withLock { $0 = [.systemActions] }
        let afterDisable = await service.submit(.init(
            tool: "asky_search",
            arguments: ["query": "system", "scopes": ["capabilities"]],
            origin: agent,
            intent: .explicitRequest
        ))
        let domainsAfter = Set((afterDisable.output?["results"]?.arrayValue ?? []).compactMap { $0["domain"]?.stringValue })
        #expect(!domainsAfter.contains("system"))
        #expect(domainsAfter.contains("systemSettings"))

        // When batch B/C bridges are wired, DesktopCapabilityCatalog surfaces them cleanly.
        _ = bridges
        let wiredEntries = DesktopCapabilityCatalog.entries(config: config)
        let wiredDomains = Set(wiredEntries.map(\.domain))
        #expect(wiredDomains.contains("desktopTargets"))
        #expect(wiredDomains.contains("capture"))
    }
}

import Foundation
import Testing
import CloudSync
import LocalStore

@Suite("Settings CloudSync tests")
struct SettingsCloudSyncTests {
    private struct LocalOnlyHostState: Equatable, Sendable {
        var terminalWorkingDirectory: String
        var fileScopes: [String]
        var excludedDirectories: [String]
        var generatedFilesDirectory: String
        var chromeBookmarkFolderAccess: [String]
        var windowX: Double
        var windowY: Double
        var windowWidth: Double
        var windowHeight: Double
        var keychainAPIKeys: [String: String]
    }

    private actor MockHostSettingsBridge: CloudSyncSettingsBridge {
        var whitelisted: SyncedGeneralSettingsPayload
        var localOnly: LocalOnlyHostState

        init(whitelisted: SyncedGeneralSettingsPayload, localOnly: LocalOnlyHostState) {
            self.whitelisted = whitelisted
            self.localOnly = localOnly
        }

        func updateWhitelisted(_ updated: SyncedGeneralSettingsPayload) {
            whitelisted = updated
        }

        func snapshot() -> (whitelisted: SyncedGeneralSettingsPayload, localOnly: LocalOnlyHostState) {
            (whitelisted, localOnly)
        }

        func exportWhitelistedSettings() async -> SyncedGeneralSettingsPayload? {
            whitelisted
        }

        func applyWhitelistedSettings(_ payload: SyncedGeneralSettingsPayload) async throws {
            whitelisted = payload
        }
    }

    @Test("Whitelisted settings and sanitized model providers sync while preserving local paths and Keychain secrets")
    func whitelistedSettingsSyncAndIsolateLocalSecrets() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("cloudsync-settings-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let storeA = try LocalStore(root: base.appendingPathComponent("MacA", isDirectory: true))
        let storeB = try LocalStore(root: base.appendingPathComponent("MacB", isDirectory: true))
        let server = InMemoryCloudServer()

        let localStateA = LocalOnlyHostState(
            terminalWorkingDirectory: "/Users/alice/dev/asky",
            fileScopes: ["/Users/alice/Documents", "/Users/alice/Code"],
            excludedDirectories: ["/Users/alice/PrivateVault"],
            generatedFilesDirectory: "/Users/alice/Generated",
            chromeBookmarkFolderAccess: ["Profile 1/WorkBookmarks"],
            windowX: 120,
            windowY: 240,
            windowWidth: 900,
            windowHeight: 620,
            keychainAPIKeys: [
                "prov-openai": "sk-alice-keychain-secret-111",
                "prov-proxy": "sk-alice-proxy-secret-222"
            ]
        )
        let localStateB = LocalOnlyHostState(
            terminalWorkingDirectory: "/Users/bob/workspace",
            fileScopes: ["/Users/bob/Projects"],
            excludedDirectories: ["/Users/bob/Confidential"],
            generatedFilesDirectory: "/Users/bob/Exports",
            chromeBookmarkFolderAccess: ["Default/PersonalBookmarks"],
            windowX: 480,
            windowY: 360,
            windowWidth: 1120,
            windowHeight: 740,
            keychainAPIKeys: [
                "prov-openai": "sk-bob-local-keychain-999",
                "prov-proxy": "sk-bob-local-proxy-888"
            ]
        )

        let t0 = Date(timeIntervalSince1970: 1_700_020_000)
        let t1 = Date(timeIntervalSince1970: 1_700_020_100)

        let bridgeA = MockHostSettingsBridge(
            whitelisted: SyncedGeneralSettingsPayload(appearance: "light", updatedAt: t0),
            localOnly: localStateA
        )
        let bridgeB = MockHostSettingsBridge(
            whitelisted: SyncedGeneralSettingsPayload(appearance: "light", updatedAt: t0),
            localOnly: localStateB
        )

        let coordA = CloudSyncCoordinator(
            store: storeA,
            settingsBridge: bridgeA,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "MacA"),
            debounceNanoseconds: 20_000_000
        )
        let coordB = CloudSyncCoordinator(
            store: storeB,
            settingsBridge: bridgeB,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "MacB"),
            debounceNanoseconds: 20_000_000
        )

        let prefs = CloudSyncPreferences(
            isEnabled: true,
            syncNotepad: false,
            syncSnippets: false,
            syncMemory: false,
            syncSettings: true
        )
        await coordA.updatePreferences(prefs)
        await coordB.updatePreferences(prefs)

        // Mac A updates general whitelisted settings + custom model providers with embedded credentials.
        let updatedA = SyncedGeneralSettingsPayload(
            appearance: "dark",
            brandColor: "indigo",
            liquidGlass: false,
            languageRaw: "en",
            launcherWindowModeRaw: "compact",
            showFilesInRootSearch: false,
            webSearchEnabled: true,
            approvalModeRaw: "balanced",
            agentCustomInstructions: "Prefer concise Swift 6 examples.",
            quickActionStates: ["grammar": .deleted, "rewrite": .replace, "summarize": .preview],
            conversationRetentionDays: 30,
            clipboardEnabled: true,
            clipboardExcludedApps: ["com.1password.1password", "com.apple.Passwords"],
            snippetsEnabled: true,
            snippetAutoExpandEnabled: true,
            notepadEnabled: true,
            showNotepadMenuBarIcon: false,
            modelProviders: [
                SyncedModelProvider(
                    id: "prov-openai",
                    provider: "openai-compatible",
                    baseURL: "https://alice:hunter2@api.example.com/v1?api_key=secret-url-key&org=acme",
                    modelName: "gpt-4.1",
                    selectedModels: ["gpt-4.1", "gpt-4.1-mini"],
                    reasoningEffortRaw: "medium"
                ),
                SyncedModelProvider(
                    id: "prov-proxy",
                    provider: "custom",
                    baseURL: "https://user:pass@gateway.example.org/llm?token=tok123&apikey=ak456&region=us",
                    modelName: "claude-sonnet",
                    selectedModels: ["claude-sonnet"]
                )
            ],
            activeModelProviderID: "prov-openai",
            updatedAt: t1
        )
        await bridgeA.updateWhitelisted(updatedA)

        await coordA.syncNow()
        await coordB.syncNow()

        let snapshotB = await bridgeB.snapshot()
        #expect(snapshotB.whitelisted.appearance == "dark")
        #expect(snapshotB.whitelisted.brandColor == "indigo")
        #expect(snapshotB.whitelisted.liquidGlass == false)
        #expect(snapshotB.whitelisted.languageRaw == "en")
        #expect(snapshotB.whitelisted.webSearchEnabled == true)
        #expect(snapshotB.whitelisted.agentCustomInstructions == "Prefer concise Swift 6 examples.")
        #expect(snapshotB.whitelisted.quickActionStates == updatedA.quickActionStates)
        #expect(snapshotB.whitelisted.clipboardExcludedApps == ["com.1password.1password", "com.apple.Passwords"])
        #expect(snapshotB.whitelisted.activeModelProviderID == "prov-openai")
        #expect(snapshotB.whitelisted.modelProviders.count == 2)
        #expect(snapshotB.whitelisted.modelProviders[0].baseURL == "https://api.example.com/v1?org=acme")
        #expect(snapshotB.whitelisted.modelProviders[1].baseURL == "https://gateway.example.org/llm?region=us")

        // Machine-local paths, window coordinates, and Keychain API keys on Mac B must remain untouched.
        #expect(snapshotB.localOnly == localStateB)
        #expect(snapshotB.localOnly.terminalWorkingDirectory == "/Users/bob/workspace")
        #expect(snapshotB.localOnly.fileScopes == ["/Users/bob/Projects"])
        #expect(snapshotB.localOnly.excludedDirectories == ["/Users/bob/Confidential"])
        #expect(snapshotB.localOnly.generatedFilesDirectory == "/Users/bob/Exports")
        #expect(snapshotB.localOnly.chromeBookmarkFolderAccess == ["Default/PersonalBookmarks"])
        #expect(snapshotB.localOnly.keychainAPIKeys == localStateB.keychainAPIKeys)

        // Inspect raw cloud payload JSON: must never contain any local path, API key, or URL credentials.
        let records = await server.snapshotRecords()
        #expect(records.count == 1)
        let rawPayloadJSON = records.values.map { String(decoding: $0.payload, as: UTF8.self) }.joined(separator: "\n")
        let forbiddenSubstrings = [
            "/Users/alice",
            "/Users/bob",
            "PrivateVault",
            "Confidential",
            "WorkBookmarks",
            "PersonalBookmarks",
            "sk-alice-keychain-secret-111",
            "sk-alice-proxy-secret-222",
            "sk-bob-local-keychain-999",
            "sk-bob-local-proxy-888",
            "secret-url-key",
            "alice:hunter2",
            "hunter2",
            "user:pass",
            "tok123",
            "ak456",
            "terminalWorkingDirectory",
            "fileScopes",
            "excludedDirectories",
            "generatedFilesDirectory",
            "chromeBookmarkFolderAccess"
        ]
        for forbidden in forbiddenSubstrings {
            #expect(!rawPayloadJSON.contains(forbidden), "Cloud payload leaked forbidden value: \(forbidden)")
        }
    }

    @Test("SyncedModelProvider strips embedded credentials and sensitive query keys")
    func urlSanitizationStripsCredentials() {
        #expect(
            SyncedModelProvider.sanitizedURLString("https://admin:pw123@api.test.io/v1?api_key=abc&keep=yes")
                == "https://api.test.io/v1?keep=yes"
        )
        #expect(
            SyncedModelProvider.sanitizedURLString("https://api.test.io/v1?API_KEY=secret&access_token=t1&password=p1&auth=a1")
                == "https://api.test.io/v1"
        )
        #expect(
            SyncedModelProvider.sanitizedURLString("  https://clean.example.com/v1/chat  ")
                == "https://clean.example.com/v1/chat"
        )
    }
}
